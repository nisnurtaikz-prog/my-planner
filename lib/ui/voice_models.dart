import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../app_state.dart';
import '../services/notifications.dart';
import '../services/offline_asr.dart';
import '../services/kazakh_asr.dart';
import 'tokens.dart';
import 'voice.dart' show systemVoiceAvailable;
import '../core/i18n.dart';

/// Загрузки живут дольше экрана: ушли из настроек — модель докачивается, вернулись — видим прогресс.
/// Прогресс дублируется в шторке (wiki), «готово» — уведомлением с переходом на экран моделей.
class _Downloads extends ChangeNotifier {
  final progress = <String, double>{};
  final tokens = <String, CancelToken>{};
  final errors = <String, String>{};

  /// [id] — ключ загрузки (id модели), [label] — для шторки, [run] — сама загрузка.
  Future<bool> start(String id, String label, Future<void> Function(void Function(double) progress, CancelToken token) run) async {
    if (tokens.containsKey(id)) return false;
    final token = tokens[id] = CancelToken();
    errors.remove(id);
    progress[id] = 0;
    notifyListeners();
    unawaited(Notifier.modelDownload(label, percent: 0));
    var shown = 0;
    var ok = false;
    try {
      await run((v) {
        progress[id] = v;
        if ((v * 100).floor() != shown) {
          shown = (v * 100).floor();
          notifyListeners();
          if (!token.cancelled) unawaited(Notifier.modelDownload(label, percent: shown));
        }
      }, token);
      return ok = true;
    } on AsrCancelled {
      return false;
    } catch (e) {
      if (!token.cancelled) errors[id] = '$e';
      return false;
    } finally {
      tokens.remove(id);
      progress.remove(id);
      notifyListeners();
      await Notifier.modelDownload(label, done: ok);
    }
  }

  void cancelAll() {
    for (final t in tokens.values) {
      t.cancel();
    }
  }
}

final _downloads = _Downloads();

String _mb(int bytes) => bytes >= 1 << 30
    ? tr('{0} ГБ', [(bytes / (1 << 30)).toStringAsFixed(1)])
    : tr('{0} МБ', [(bytes / 1048576).toStringAsFixed(bytes < 10 * 1048576 ? 1 : 0)]);

Future<bool> _confirm(BuildContext context, String title, String text, String ok) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Отмена'))),
          TextButton(onPressed: () => Navigator.pop(c, true), child: Text(ok)),
        ],
      ),
    ) ==
    true;

/// Системное распознавание Google на казахском (kk_KZ), запасной вариант.
const systemKk = 'system_kk';

/// Подпись выбранного способа для настроек.
String voiceEngineLabel(AppState app) {
  final id = app.store.setting('voiceEngine', 'system');
  if (id == KazakhAsr.engine) return tr('Қазақша · офлайн (KSC2)');
  if (id == systemKk) return tr('Системный голосовой ввод: Қазақша');
  final m = asrModel(id);
  return m == null ? tr('Системный голосовой ввод') : tr('Локальная модель: {0}', [m.language]);
}

/// Настройки → Голосовой ввод → Способ голосового ввода (wiki: golosovoy-vvod, «Офлайн-распознавание»).
class VoiceModelsScreen extends StatefulWidget {
  const VoiceModelsScreen(this.app, {super.key});
  final AppState app;
  @override
  State<VoiceModelsScreen> createState() => _VoiceModelsScreenState();
}

class _VoiceModelsScreenState extends State<VoiceModelsScreen> {
  AppState get app => widget.app;
  Set<String> _ready = {};
  bool _kkReady = false;
  bool _system = false;
  int _used = 0;
  int? _free; // null — неизвестно (не Android)
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _downloads.addListener(_onDownloads);
    _refresh();
  }

  @override
  void dispose() {
    _downloads.removeListener(_onDownloads);
    super.dispose();
  }

  void _onDownloads() {
    if (mounted) _refresh();
  }

  Future<void> _refresh() async {
    final ready = {for (final m in asrModels) if (await OfflineAsr.isReady(m)) m.id};
    final kkReady = await KazakhAsr.isReady();
    final used = await OfflineAsr.usedBytes();
    final system = _loaded ? _system : await systemVoiceAvailable();
    final st = await OfflineAsr.storage();
    if (!mounted) return;
    setState(() {
      _ready = ready;
      _kkReady = kkReady;
      _used = used;
      _free = st?.free;
      _system = system;
      _loaded = true;
    });
  }

  String get _engine => app.store.setting('voiceEngine', 'system');
  Future<void> _select(String id) => app.setSetting('voiceEngine', id);

  /// Проверки места и мобильной сети, затем загрузка. true — скачано.
  Future<bool> _fetch(String id, String label, int bytes, int need,
      Future<void> Function(void Function(double) progress, CancelToken token) run) async {
    if (_downloads.tokens.containsKey(id)) return false;
    // wiki: мало места — «Недостаточно места» с «Повторить»; мобильная сеть — предупреждение о трафике.
    final st = await OfflineAsr.storage();
    if (st != null && st.free < need) {
      _downloads.errors[id] = tr('Недостаточно места: нужно {0}, свободно {1}', [_mb(need), _mb(st.free)]);
      if (mounted) setState(() {});
      return false;
    }
    if (st != null && st.metered && mounted &&
        !await _confirm(context, tr('Загрузка по мобильной сети'),
            tr('Загрузка модели «{0}» может израсходовать {1} мобильного трафика.', [label, _mb(bytes)]), tr('Загрузить'))) {
      return false;
    }
    if (!await _downloads.start(id, label, run)) return false;
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Модель «{0}» загружена', [label]))));
    return true;
  }

  Future<void> _download(AsrModel m) async {
    if (!await _fetch(m.id, m.language, m.bytes, OfflineAsr.needBytes(m), (pr, t) => OfflineAsr.download(m, progress: pr, token: t))) return;
    // без системного распознавания выбирать больше нечего — сразу включаем скачанную модель
    if (!_system && asrModel(_engine) == null) await _select(m.id);
  }

  /// Казахская модель KSC2 — по запросу; скачали — сразу выбираем её (ради неё и качали).
  Future<void> _downloadKk() async {
    if (await _fetch(KazakhAsr.engine, 'Қазақша', KazakhAsr.bytes, KazakhAsr.bytes + (50 << 20),
        (pr, t) => KazakhAsr.download(progress: pr, token: t))) {
      await _select(KazakhAsr.engine);
    }
  }

  Future<void> _delete(AsrModel m) async {
    await OfflineAsr.delete(m);
    if (_engine == m.id) await _select('system'); // удалили выбранную — назад к системному
    await _refresh();
  }

  Future<void> _cancelAll() async {
    if (await _confirm(context, tr('Отменить загрузку?'), tr('Все текущие загрузки моделей будут остановлены.'), tr('Отменить загрузку'))) {
      _downloads.cancelAll();
    }
  }

  Future<void> _deleteAll() async {
    if (!await _confirm(context, tr('Удалить все модели?'), tr('Скачанные модели будут удалены с устройства.'), tr('Удалить'))) return;
    await OfflineAsr.deleteAll();
    await KazakhAsr.delete();
    await _select('system');
    await _refresh();
  }

  void _help() => showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(tr('Локальные модели')),
      content: Text(
        tr('Локальная модель распознаёт речь прямо на телефоне — без интернета и без сервисов Google. '
        'Скачайте модель нужного языка и выберите её. Модели занимают десятки мегабайт; '
        'при очистке данных приложения они удаляются.'),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(c), child: Text(tr('Понятно')))],
    ),
  );

  void _showError(String label, String error, VoidCallback retry) => showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(tr('Не удалось загрузить «{0}»', [label])),
      content: Text(error),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: Text(tr('Закрыть'))),
        TextButton(
          onPressed: () {
            Navigator.pop(c);
            retry();
          },
          child: Text(tr('Повторить')),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final engine = _engine;
    Widget head(String t) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Text(t, style: Ty.caption.copyWith(color: pal.textSecondary)),
    );
    Widget picked(bool on) => on ? Icon(LucideIcons.check, color: context.accent) : const SizedBox(width: 24);
    final available = asrModels.where((m) => !_ready.contains(m.id)).toList();
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Способ голосового ввода'), style: Ty.title.copyWith(color: pal.text)),
        actions: [
          IconButton(tooltip: tr('Справка'), icon: const Icon(LucideIcons.circleQuestionMark), onPressed: _help),
          ListenableBuilder(
            listenable: _downloads,
            builder: (c, _) => PopupMenuButton<String>(
              icon: const Icon(LucideIcons.ellipsisVertical),
              onSelected: (v) => v == 'cancel' ? _cancelAll() : _deleteAll(),
              itemBuilder: (_) => [
                if (_downloads.tokens.isNotEmpty) PopupMenuItem(value: 'cancel', child: Text(tr('Отменить загрузку'))),
                PopupMenuItem(value: 'deleteAll', enabled: _ready.isNotEmpty || _kkReady, child: Text(tr('Удалить все модели'))),
              ],
            ),
          ),
        ],
      ),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : ListenableBuilder(
              listenable: Listenable.merge([app, _downloads]),
              builder: (c, _) => ListView(children: [
                head(tr('Загруженные')),
                if (_kkReady)
                  ListTile(
                    title: Text(tr('Қазақша · офлайн')),
                    subtitle: Text(engine == KazakhAsr.engine ? tr('Выбрано · модель на данных ISSAI KSC2') : tr('Модель на данных ISSAI KSC2 · без интернета')),
                    leading: picked(engine == KazakhAsr.engine),
                    onTap: () => _select(KazakhAsr.engine),
                  ),
                if (_system) ...[
                  ListTile(
                    title: Text(tr('Системный голосовой ввод')),
                    subtitle: Text(engine == 'system' ? tr('Русский · выбрано') : tr('Русский')),
                    leading: picked(engine == 'system'),
                    onTap: () => _select('system'),
                  ),
                  ListTile(
                    title: Text(tr('Системный голосовой ввод')),
                    subtitle: Text(engine == systemKk ? tr('Қазақша · выбрано') : tr('Қазақша · нужен интернет или офлайн-пакет «Казахский» в Google')),
                    leading: picked(engine == systemKk),
                    onTap: () => _select(systemKk),
                  ),
                ],
                for (final m in asrModels.where((m) => _ready.contains(m.id)))
                  ListTile(
                    leading: picked(engine == m.id),
                    title: Text(m.language),
                    subtitle: Text('${engine == m.id ? tr('Выбрано · ') : ''}${_mb(m.bytes)} · ${m.name}'),
                    onTap: () => _select(m.id),
                    trailing: PopupMenuButton<String>(
                      icon: const Icon(LucideIcons.ellipsisVertical),
                      onSelected: (v) => v == 'select' ? _select(m.id) : _delete(m),
                      itemBuilder: (_) => [
                        if (engine != m.id) PopupMenuItem(value: 'select', child: Text(tr('Выбрать'))),
                        PopupMenuItem(value: 'delete', child: Text(tr('Удалить'))),
                      ],
                    ),
                  ),
                if (!_system && _ready.isEmpty && !_kkReady)
                  ListTile(
                    title: Text(tr('Нет доступных способов'), style: TextStyle(color: pal.textSecondary)),
                    subtitle: Text(tr('Системное распознавание недоступно — скачайте локальную модель')),
                  ),
                head(tr('Доступная память устройства')),
                if (_free case final free?)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      // доля моделей от «модели + свободно»; минимум 2 %, чтобы полоска была видна
                      child: LinearProgressIndicator(
                        value: free + _used == 0 ? 0 : (_used / (free + _used)).clamp(_used > 0 ? 0.02 : 0, 1),
                        minHeight: 8,
                        color: context.accent,
                        backgroundColor: pal.divider,
                      ),
                    ),
                  ),
                ListTile(
                  title: Text(tr('Занято моделями: {0}', [_mb(_used)])),
                  subtitle: _free == null ? null : Text(tr('Свободно: {0}', [_mb(_free!)])),
                ),
                if (available.isNotEmpty || !_kkReady) head(tr('Доступны для загрузки')),
                if (!_kkReady)
                  _tile(KazakhAsr.engine, tr('Қазақша · офлайн'), KazakhAsr.bytes, _downloadKk,
                      onError: (e) => _showError(tr('Қазақша · офлайн'), e, _downloadKk)),
                for (final m in available) _tile(m.id, m.language, m.bytes, () => _download(m), onError: (e) => _showError(m.language, e, () => _download(m))),
              ]),
            ),
    );
  }

  Widget _tile(String id, String title, int bytes, VoidCallback download, {required void Function(String) onError}) {
    final p = _downloads.progress[id];
    final err = _downloads.errors[id];
    return ListTile(
      title: Text(title),
      subtitle: Text(p != null ? tr('Загрузка… {0}%', [(p * 100).floor()]) : _mb(bytes)),
      onTap: p == null ? download : null,
      trailing: switch ((p, err)) {
        (final double v, _) => Row(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(width: 24, height: 24, child: CircularProgressIndicator(value: v, strokeWidth: 3)),
          IconButton(tooltip: tr('Отменить загрузку'), icon: const Icon(LucideIcons.x), onPressed: () => _downloads.tokens[id]?.cancel()),
        ]),
        (_, final String e) => IconButton(
          tooltip: tr('Ошибка загрузки'),
          icon: Icon(LucideIcons.circleAlert, color: dangerColor),
          onPressed: () => onError(e),
        ),
        _ => IconButton(tooltip: tr('Скачать'), icon: const Icon(LucideIcons.download), onPressed: download),
      },
    );
  }
}
