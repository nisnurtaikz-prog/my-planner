import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../app_state.dart';
import '../core/dates.dart';
import '../core/model.dart';
import '../core/nlp_ru.dart';
import '../core/selectors.dart' show Folder;
import '../services/offline_asr.dart';
import '../services/kazakh_asr.dart';
import '../services/assistant.dart';
import 'assistant.dart';
import 'quick_draft.dart';
import 'task_editor.dart';
import 'tokens.dart';
import 'voice_models.dart';
import '../core/i18n.dart';

/// Голосовой ввод (wiki: golosovoy-vvod): системный движок `speech_to_text` или локальная модель sherpa-onnx
/// (настройка `voiceEngine`: 'system' или id из [asrModels]).
/// Два режима (SPEC §5): удержание «＋» — отпустить = сохранить сказанное, увести палец влево = отменить;
/// без удержания (микрофон в быстром создании) — говорить и нажать «Готово». В обоих конец фразы ловит и сам распознаватель.

/// Группы параметров из настроек (wiki: «Распознавать [параметр]» / «Удаление [параметра] из названия»).
Map<String, (String, String, Set<ParamKind>)> get voiceGroups => {
  'date': (tr('даты'), tr('дату'), {ParamKind.date, ParamKind.time, ParamKind.duration, ParamKind.repeat}),
  'reminder': (tr('напоминания'), tr('напоминание'), {ParamKind.reminder}),
  'project': (tr('проекта'), tr('проект'), {ParamKind.project}),
  'tag': (tr('тега'), tr('теги'), {ParamKind.tag}),
  'priority': (tr('приоритета'), tr('приоритет'), {ParamKind.priority}),
};

ParseOptions voiceOptions(AppState app) {
  final s = app.store;
  if (!s.flag('voiceParse', true)) return ParseOptions(recognize: const {}, eveningStart: app.eveningStart);
  final rec = <ParamKind>{ParamKind.command}, del = <ParamKind>{ParamKind.command};
  for (final MapEntry(:key, :value) in voiceGroups.entries) {
    if (!s.flag('voiceRec_$key', true)) continue;
    rec.addAll(value.$3);
    if (s.flag('voiceDel_$key', true)) del.addAll(value.$3);
  }
  return ParseOptions(recognize: rec, removeFromTitle: del, eveningStart: app.eveningStart);
}

final _stt = SpeechToText();
// initialize() запоминает обработчики только при первом вызове — направляем их в текущий экран.
void Function(SpeechRecognitionError)? _onError;
void Function(String)? _onStatus;

Future<bool> _initStt() async =>
    await _stt.initialize(onError: (e) => _onError?.call(e), onStatus: (s) => _onStatus?.call(s)) && _stt.isAvailable;

/// Есть ли на устройстве системное распознавание (для экрана выбора способа).
Future<bool> systemVoiceAvailable() async {
  try {
    return await _initStt();
  } catch (_) {
    return false;
  }
}

/// Экран записи — слой Overlay, а не маршрут: Navigator.push отменил бы касание, и «＋» не узнал бы, что палец
/// отпустили или увели. «Назад» ловится через PopEntry текущего маршрута. Завершится, когда экран записи закроется.
/// [onText] — сказанное отдать вызывающему (чат ассистента), а не создавать задачу; heard — все варианты
/// распознавания, send = false — «Изменить».
Future<void> startVoice(BuildContext context, AppState app,
    {Folder? folder, String? projectId, LocalDate? date, bool hold = false, void Function(String text, List<String> heard, bool send)? onText}) {
  final nav = Navigator.of(context), route = ModalRoute.of(context);
  final done = Completer<void>();
  final back = _BackEntry();
  late final OverlayEntry entry;
  void close() {
    if (done.isCompleted) return;
    entry.remove();
    // Снять сразу нельзя: если закрыли по «Назад», то, пока событие ещё обрабатывается, система получает
    // «Flutter больше не перехватывает Назад» и сворачивает приложение (проверено на Pixel 7).
    Future<void>.delayed(const Duration(milliseconds: 500), () => route?.unregisterPopEntry(back));
    done.complete();
  }

  entry = OverlayEntry(builder: (_) => _VoiceScreen(app, folder, projectId, date, hold, nav, close, onText));
  back.onBack = () => _live?._cancel();
  route?.registerPopEntry(back);
  nav.overlay!.insert(entry);
  return done.future;
}

class _BackEntry extends PopEntry<Object?> {
  VoidCallback? onBack;
  @override
  final ValueNotifier<bool> canPopNotifier = ValueNotifier(false);
  @override
  void onPopInvokedWithResult(bool didPop, Object? result) => didPop ? null : onBack?.call();
}

/// Палец, державший «＋», отпущен: сказанное сохраняется; если ещё ничего не сказано — запись идёт дальше.
void voiceRelease() => _live?._release();

/// Палец увели влево, не отпуская «＋», — отмена.
void voiceCancelHold() => _live?._cancel();

_VoiceScreenState? _live;

class _VoiceScreen extends StatefulWidget {
  const _VoiceScreen(this.app, this.folder, this.projectId, this.date, this.hold, this.nav, this.close, this.onText);
  final void Function(String text, List<String> heard, bool send)? onText;
  final bool hold;
  final NavigatorState nav;
  final VoidCallback close;
  final AppState app;
  final Folder? folder;
  final String? projectId;
  final LocalDate? date;
  @override
  State<_VoiceScreen> createState() => _VoiceScreenState();
}

class _VoiceScreenState extends State<_VoiceScreen> {
  String _text = '';
  List<String> _heard = const []; // все варианты распознавания — модель выберет верный
  String? _message; // «Мы вас не расслышали :(» и т.п.; экран закроется сам
  double _level = 0;
  bool _finished = false, _restarting = false, _stopping = false;
  late bool _hold = widget.hold; // палец ещё на «＋»
  bool _loadingModel = false, _needSetup = false;
  bool _micReadySignalled = false;
  bool _toAssistant = false;
  String? _confirm; // распознанное для ассистента: показать перед отправкой
  OfflineSession? _off;
  KazakhSession? _kk;
  Timer? _close, _silence;
  final _clock = Stopwatch()..start();

  @override
  void initState() {
    super.initState();
    _live = this;
    _start();
  }

  @override
  void dispose() {
    if (_live == this) _live = null;
    _close?.cancel();
    _stopOffline();
    if (_stt.isListening) _stt.cancel();
    super.dispose();
  }

  /// One cue per dictation, only after the recorder actually starts. System
  /// recognition can restart after silence; those retries must not buzz again.
  void _micReady() {
    if (!mounted || _finished || _stopping || _micReadySignalled) return;
    setState(() {
      _micReadySignalled = true;
      _loadingModel = false;
    });
    _clock.reset();
    unawaited(HapticFeedback.vibrate().catchError((Object _) {}));
  }

  Future<void> _start() async {
    // По умолчанию голос идёт AI-ассистенту: одну запись слушают казахская модель и Google (kk — берёт и русские слова),
    // верную фразу собирает ассистент. Модель не скачана или Android старше 13 — только Google.
    // Без ключа ассистента — прежний ввод с выбранным способом.
    final ai = Assistant(widget.app);
    _toAssistant = widget.onText != null ||
        (widget.app.store.flag('voiceAssistant', true) && await Assistant.readKey(ai.provider) != null);
    if (!mounted) return;
    if (_toAssistant) {
      final both = await KazakhAsr.isReady() && await GoogleAsr.available();
      if (!mounted) return;
      if (both) return _startKazakh(withGoogle: true);
    } else {
      // модель ещё не скачана — как с любой нескачанной: системное распознавание или «Настройте голосовой ввод!»
      if (widget.app.store.setting('voiceEngine', 'system') == KazakhAsr.engine && await KazakhAsr.isReady()) return _startKazakh();
      final chosen = asrModel(widget.app.store.setting('voiceEngine', 'system'));
      if (chosen != null && await OfflineAsr.isReady(chosen)) return _startOffline(chosen);
    }
    _onError = _error;
    _onStatus = _status;
    final ok = await systemVoiceAvailable();
    if (!mounted) return;
    if (!ok) {
      // системы нет — выручает любая скачанная модель, иначе ведём в настройки (wiki: «Настройте голосовой ввод!»)
      for (final m in asrModels) {
        if (await OfflineAsr.isReady(m)) return _startOffline(m);
      }
      if (mounted) setState(() => _needSetup = true);
      return;
    }
    await _listen();
  }

  Future<void> _startKazakh({bool withGoogle = false}) async {
    setState(() => _loadingModel = true);
    final session = KazakhSession(withGoogle: withGoogle);
    _kk = session;
    try {
      await session.start(
        onLevel: (v) => mounted && !_finished ? setState(() => _level = v) : null,
        onEnd: _finishNow,
        onError: (e) { if (mounted && !_finished) _fail(e, 5); },
      );
      _micReady();
    } catch (e) {
      if (mounted && !_finished) _fail(tr('Не удалось запустить казахский ввод: {0}', [e]), 5);
    }
  }

  Future<void> _startOffline(AsrModel m) async {
    setState(() => _loadingModel = true);
    final OfflineSession s;
    try {
      s = OfflineSession(await OfflineAsr.recognizer(m));
    } catch (e) {
      if (mounted) _fail(tr('Не удалось загрузить локальную модель: {0}', [e]), 4);
      return;
    }
    if (!mounted || _finished) return;
    _off = s;
    if (!await s.hasPermission()) return _fail(tr('Нет доступа к микрофону'), 3);
    if (!mounted || _finished) return;
    await s.start(
      onText: (t) => mounted && !_finished ? setState(() => _text = t) : null,
      onEnd: _done,
      onLevel: (l) => mounted && !_finished ? setState(() => _level = l) : null,
    );
    _micReady();
    if (!mounted || _finished) return;
    _silence = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!_finished && _text.isEmpty && _clock.elapsed > const Duration(seconds: 8)) _fail(tr('Мы вас не расслышали :('), 3);
    });
  }

  void _stopOffline() {
    _silence?.cancel();
    final kk = _kk;
    _kk = null;
    unawaited(kk?.close());
    final s = _off;
    _off = null;
    s?.close();
  }

  Future<void> _listen() async {
    final kk = _toAssistant || widget.app.store.setting('voiceEngine', 'system') == systemKk;
    await _stt.listen(
      onResult: (r) {
        if (!mounted || _finished) return;
        // Google сразу шлёт пустой «финальный» результат, а сессия продолжает слушать — его пропускаем.
        if (r.recognizedWords.trim().isEmpty) return;
        _heard = [for (final a in r.alternates) a.recognizedWords];
        setState(() => _text = r.recognizedWords);
        if (r.finalResult) _done();
      },
      onSoundLevelChange: (l) => mounted ? setState(() => _level = l) : null,
      listenOptions: SpeechListenOptions(
        localeId: kk ? 'kk_KZ' : 'ru_RU',
        partialResults: true,
        cancelOnError: true,
        listenMode: ListenMode.dictation,
        // Без pauseFor: его таймер в плагине обрывает фразу, а Google шлёт промежуточные результаты раз в ~5 с.
        listenFor: const Duration(seconds: 60),
      ),
    );
    if (_stt.isListening) _micReady();
  }

  void _status(String s) {
    if (s == SpeechToText.listeningStatus) _micReady();
    // «done» без финального результата и без ошибки — берём то, что успели услышать.
    if (s == SpeechToText.doneStatus && mounted && !_finished && _message == null) _done();
  }

  void _error(SpeechRecognitionError e) {
    if (!mounted || _finished) return;
    if (e.errorMsg.contains('network')) return _fail(tr('Проверьте интернет соединение'), 3);
    if (_text.trim().isNotEmpty) return _done();
    _deaf();
  }

  /// Google закрывает микрофон через ~1 с тишины — человек не успевает начать. Слушаем снова, пока не прошло 8 с.
  Future<void> _deaf() async {
    if (_clock.elapsed > const Duration(seconds: 8)) return _fail(tr('Мы вас не расслышали :('), 3);
    if (_restarting) return;
    _restarting = true;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    _restarting = false;
    if (mounted && !_finished && !_stt.isListening) await _listen();
  }

  void _fail(String m, int sec) {
    _finished = true;
    _stopOffline();
    setState(() => _message = m);
    _close = Timer(Duration(seconds: sec), widget.close);
  }

  void _done() {
    if (_finished) return;
    if (_text.trim().isEmpty) {
      _deaf();
      return;
    }
    _finished = true;
    _stopOffline();
    // локальная модель пишет строчными — заглавная первая буква, как у системного ввода
    final text = _text.trim();
    final title = text[0].toUpperCase() + text.substring(1);
    // Ассистент действует сразу — сперва показать, что распознано: ошибку распознавания можно поправить или отменить.
    if (_toAssistant) {
      if (_stt.isListening) _stt.cancel(); // экран ещё открыт — микрофон больше не нужен
      return setState(() => _confirm = title);
    }
    widget.close();
    widget.nav.push(
      PageRouteBuilder(
        pageBuilder: (_, _, _) => _ResultScreen(widget.app, title, widget.folder, widget.projectId, widget.date),
        transitionsBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
      ),
    );
  }

  void _deliver(bool send) {
    final t = _confirm;
    if (t == null) return;
    _confirm = null;
    widget.close();
    if (widget.onText case final f?) return f(t, _heard, send);
    widget.nav.push(MaterialPageRoute(builder: (_) => AssistantScreen(widget.app, initial: t, heard: _heard, autoSend: send)));
  }

  void _release() {
    if (!mounted || _finished) return;
    setState(() => _hold = false);
    if (_text.trim().isNotEmpty || (_kk?.gate.hasSpeech ?? false)) _finishNow();
  }

  /// Закончить сейчас («Готово» или отпустили «＋»), не дожидаясь паузы.
  Future<void> _finishNow() async {
    if (_finished || _stopping || (_text.trim().isEmpty && _kk == null)) return;
    _stopping = true;
    final kk = _kk;
    if (kk != null) {
      setState(() {});
      try {
        final text = await kk.finish();
        if (!mounted || _finished) return;
        if (text.isEmpty) return _fail(tr('Мы вас не расслышали. Попробуйте ещё раз.'), 4);
        _text = text;
        _heard = kk.heard;
        _done();
      } catch (e) {
        if (mounted && !_finished) _fail(tr('Ошибка распознавания: {0}', [e]), 5);
      }
      return;
    }
    final off = _off;
    if (off != null) {
      final t = await off.finish();
      if (t.isNotEmpty) _text = t;
      if (mounted) _done();
      return;
    }
    // Система отдаст финальный результат (→ _done), а промежуточный текст мог отстать — ждём его недолго.
    await _stt.stop();
    Timer(const Duration(milliseconds: 1500), () => mounted ? _done() : null);
  }

  void _cancel() {
    _finished = true;
    _stopOffline();
    _stt.cancel();
    widget.close();
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    if (_needSetup) return _setup(context);
    if (_confirm != null) return _confirmView(context);
    return Scaffold(
      backgroundColor: pal.bg.withValues(alpha: 0.96),
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        // Смахнуть влево — отменить (wiki).
        onHorizontalDragEnd: (d) => (d.primaryVelocity ?? 0) < -300 ? _cancel() : null,
        child: SafeArea(
          child: Column(
            children: [
              Align(
                alignment: Alignment.topLeft,
                child: IconButton(tooltip: tr('Отменить'), icon: const Icon(LucideIcons.x), onPressed: _cancel),
              ),
              Expanded(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 32),
                    child: Text(
                      _message ?? (_loadingModel || !_micReadySignalled
                          ? tr('Подготавливаю микрофон…\nДождитесь вибрации')
                          : (_stopping && _kk != null ? (_toAssistant ? tr('Распознаю речь…') : tr('Распознаю казахскую речь…'))
                          : (_text.isEmpty ? (_toAssistant ? tr('Слушаю — скажите ассистенту\nАссистентке айтыңыз') : _kk != null ? tr('Слушаю — говорите по-казахски\nҚазақша сөйлеңіз') : tr('Слушаю — говорите!')) : _text))),
                      textAlign: TextAlign.center,
                      style: Ty.title.copyWith(color: _text.isEmpty || _message != null ? pal.textSecondary : pal.text),
                    ),
                  ),
                ),
              ),
              if ((_loadingModel || !_micReadySignalled || (_stopping && _kk != null)) && _message == null)
                const Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator())
              else if (_message == null)
                _Wave(_level, context.accent),
              if (!_hold && _micReadySignalled && !_loadingModel && _message == null)
                Padding(
                  padding: const EdgeInsets.only(top: 24),
                  child: FilledButton.icon(
                    onPressed: (_text.trim().isEmpty && _kk == null) || _stopping ? null : _finishNow,
                    icon: const Icon(LucideIcons.check),
                    label: Text(tr('Готово')),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
                child: Text(_hold ? tr('Отпустите, чтобы сохранить · влево — отменить') : tr('Смахните влево, чтобы отменить'),
                    style: Ty.caption.copyWith(color: pal.textSecondary)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

extension on _VoiceScreenState {
  /// Распознанное для ассистента: через 3 с уходит само; «Изменить» — в поле чата без отправки.
  Widget _confirmView(BuildContext context) {
    final pal = context.pal;
    return Scaffold(
      backgroundColor: pal.bg.withValues(alpha: 0.96),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(children: [
            Expanded(
              child: Center(
                child: Text(_confirm!, textAlign: TextAlign.center, style: Ty.title.copyWith(color: pal.text)),
              ),
            ),
            Text(tr('Отправляю ассистенту…'), style: Ty.caption.copyWith(color: pal.textSecondary)),
            const SizedBox(height: 8),
            TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: const Duration(seconds: 3),
              onEnd: () => _deliver(true),
              builder: (_, v, _) => LinearProgressIndicator(value: v, color: context.accent, backgroundColor: pal.divider),
            ),
            const SizedBox(height: 24),
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              TextButton(onPressed: _cancel, child: Text(tr('Отмена'))),
              OutlinedButton(onPressed: () => _deliver(false), child: Text(tr('Изменить'))),
              FilledButton(onPressed: () => _deliver(true), child: Text(tr('Отправить'))),
            ]),
          ]),
        ),
      ),
    );
  }

  /// Нет ни системного распознавания, ни скачанной модели (wiki: «Настройте голосовой ввод!»).
  Widget _setup(BuildContext context) {
    final pal = context.pal;
    return Scaffold(
      backgroundColor: pal.bg.withValues(alpha: 0.96),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Text(tr('Настройте голосовой ввод!'), textAlign: TextAlign.center, style: Ty.title.copyWith(color: pal.text)),
            const SizedBox(height: 16),
            Text(
              tr('Системное распознавание речи на устройстве недоступно. Скачайте локальную модель — '
              'она работает без интернета.'),
              textAlign: TextAlign.center,
              style: Ty.body.copyWith(color: pal.textSecondary),
            ),
            const SizedBox(height: 24),
            FilledButton(
              onPressed: () {
                widget.close();
                widget.nav.push(MaterialPageRoute(builder: (_) => VoiceModelsScreen(widget.app)));
              },
              child: Text(tr('В настройки')),
            ),
            TextButton(onPressed: widget.close, child: Text(tr('Закрыть'))),
          ]),
        ),
      ),
    );
  }
}

/// Волна из столбиков; Android отдаёт уровень примерно от −2 до 10 дБ.
class _Wave extends StatelessWidget {
  const _Wave(this.level, this.color);
  final double level;
  final Color color;
  @override
  Widget build(BuildContext context) {
    final k = ((level + 2) / 12).clamp(0.05, 1.0);
    return SizedBox(
      height: 80,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < 9; i++)
            AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              margin: const EdgeInsets.symmetric(horizontal: 3),
              width: 6,
              height: 8 + 72 * k * (0.4 + 0.6 * math.sin((i + 1) * math.pi / 10)),
              decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3)),
            ),
        ],
      ),
    );
  }
}

/// Экран результата: распознанный текст с подсветкой, задача и параметры, автосохранение через 5 с.
class _ResultScreen extends StatefulWidget {
  const _ResultScreen(this.app, this.text, this.folder, this.projectId, this.date);
  final AppState app;
  final String text;
  final Folder? folder;
  final String? projectId;
  final LocalDate? date;
  @override
  State<_ResultScreen> createState() => _ResultScreenState();
}

class _ResultScreenState extends State<_ResultScreen> with SingleTickerProviderStateMixin {
  late Draft d = makeDraft(widget.app, widget.text, folder: widget.folder, projectId: widget.projectId, date: widget.date, options: voiceOptions(widget.app));
  late final _auto = AnimationController(vsync: this, duration: const Duration(seconds: 5))
    ..addStatusListener((s) => s == AnimationStatus.completed ? _save() : null)
    ..forward();
  bool _saving = false;
  // wiki: в первые три распознавания — подсказка про отключение разбора.
  late final int _hints = int.tryParse(app.store.settings['voiceHints'] ?? '') ?? 0;
  late final bool _showHint = _hints < 3 && app.store.flag('voiceParse', true);

  AppState get app => widget.app;

  @override
  void initState() {
    super.initState();
    if (_showHint) app.setSetting('voiceHints', '${_hints + 1}');
  }

  @override
  void dispose() {
    _auto.dispose();
    super.dispose();
  }

  void _stay() => _auto.isAnimating ? setState(_auto.stop) : null;

  Future<void> _save({bool openSettings = false}) async {
    if (_saving) return;
    _saving = true;
    _auto.stop();
    final nav = Navigator.of(context), messenger = ScaffoldMessenger.of(context);
    try {
      await d.save(app);
      nav.pop();
      messenger.showSnackBar(SnackBar(content: Text(tr('Задача «{0}» создана', [d.task.title]))));
      if (openSettings) nav.push(MaterialPageRoute(builder: (_) => VoiceSettingsScreen(app)));
    } catch (e) {
      _saving = false;
      messenger.showSnackBar(SnackBar(content: Text(tr('Не удалось сохранить: {0}', [e]))));
    }
  }

  Future<void> _edit() async {
    _auto.stop();
    final nav = Navigator.of(context);
    // Редактор сам сохранит черновик при выходе; экран результата больше не нужен.
    nav.pop();
    await openTask(nav.context, app, d.task, draft: true, tagIds: d.tagIds, reminders: d.reminders, rule: d.rule);
  }

  void _undoParse() {
    _stay();
    setState(
      () => d = makeDraft(
        app,
        widget.text,
        folder: widget.folder,
        projectId: widget.projectId,
        date: widget.date,
        options: ParseOptions(recognize: const {}, eveningStart: app.eveningStart),
      ),
    );
  }

  void _change(VoidCallback f) {
    _stay();
    setState(f);
  }

  List<(String, IconData, VoidCallback)> _chips() {
    final t = d.task, s = app.store;
    return [
      if (t.date != null)
        (
          [
            humanDate(t.date!, app.today),
            if (t.time != null) '${t.time}${t.endTime != null ? '–${t.endLabel}' : ''}',
            if (t.durationMin != null) tr('{0} мин', [t.durationMin]),
          ].join(', '),
          LucideIcons.calendar,
          // Q12: без времени напоминания по началу теряют смысл.
          () => _change(() {
            t
              ..date = null
              ..time = null
              ..endTime = null
              ..durationMin = null
              ..evening = false;
            d.reminders.clear();
          }),
        ),
      if (t.someday) (tr('Когда-нибудь'), LucideIcons.clock, () => _change(() => t.someday = false)),
      if (t.projectId != null && t.projectId != widget.projectId)
        (s.project(t.projectId!)?.title ?? tr('Проект'), LucideIcons.folder, () => _change(() => t.projectId = widget.projectId)),
      for (final id in d.tagIds)
        ('#${s.tags.where((x) => x.id == id).firstOrNull?.title ?? ''}', LucideIcons.tag, () => _change(() => d.tagIds.remove(id))),
      if (t.priority != Priority.medium) (Priority.labels[t.priority], LucideIcons.flag, () => _change(() => t.priority = Priority.medium)),
      for (final r in [...d.reminders])
        ('${Reminder.label(r.offsetMin)}${r.alarm ? ' ⏰' : ''}', LucideIcons.bell, () => _change(() => d.reminders.remove(r))),
      if (d.rule != null) (d.rule!.describe(), LucideIcons.repeat, () => _change(() => d.rule = null)),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal, accent = context.accent;
    final chips = _chips();
    return Scaffold(
      backgroundColor: pal.bg,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _stay,
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(tr('Распознано'), style: Ty.caption.copyWith(color: pal.textSecondary)),
              const SizedBox(height: 6),
              Text.rich(_highlight(widget.text, d.parsed.spans, pal.text, accent), style: Ty.body),
              const SizedBox(height: 20),
              Card(
                color: pal.surface,
                margin: EdgeInsets.zero,
                child: InkWell(
                  onTap: _edit,
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(d.task.title, style: Ty.taskTitle.copyWith(color: pal.text)),
                        if (chips.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final (label, icon, remove) in chips)
                                InputChip(
                                  avatar: Icon(icon, size: 16),
                                  label: Text(label),
                                  onPressed: _edit,
                                  onDeleted: remove,
                                  deleteButtonTooltipMessage: tr('Убрать'),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              if (d.parsed.hasParams || d.parsed.spans.isNotEmpty)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(onPressed: _undoParse, child: Text(tr('Отменить распознавание'))),
                ),
              if (_showHint)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(LucideIcons.settings, color: pal.textSecondary),
                  title: Text(tr('Отключить распознавание параметров можно в Настройках'),
                      style: Ty.caption.copyWith(color: pal.textSecondary)),
                  onTap: () => _save(openSettings: true),
                ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: Row(
            children: [
              IconButton(tooltip: tr('Отменить'), icon: const Icon(LucideIcons.x), onPressed: () => Navigator.pop(context)),
              Expanded(
                child: AnimatedBuilder(
                  animation: _auto,
                  builder: (_, _) => Text(
                    _auto.isAnimating ? tr('Коснитесь, чтобы остаться') : '',
                    textAlign: TextAlign.center,
                    style: Ty.caption.copyWith(color: pal.textSecondary),
                  ),
                ),
              ),
              SizedBox(
                width: 56,
                height: 56,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    AnimatedBuilder(
                      animation: _auto,
                      builder: (_, _) => SizedBox.expand(
                        child: CircularProgressIndicator(value: _auto.value, strokeWidth: 3, color: accent, backgroundColor: pal.divider),
                      ),
                    ),
                    IconButton(
                      tooltip: tr('Сохранить'),
                      icon: Icon(LucideIcons.check, color: accent),
                      onPressed: _save,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

TextSpan _highlight(String text, List<Span> spans, Color base, Color accent) {
  final sorted = [...spans]..sort((a, b) => a.start.compareTo(b.start));
  final out = <TextSpan>[];
  var pos = 0;
  for (final s in sorted) {
    if (s.start < pos || s.end > text.length) continue; // пересечения пропускаем
    if (s.start > pos) out.add(TextSpan(text: text.substring(pos, s.start)));
    out.add(
      TextSpan(
        text: text.substring(s.start, s.end),
        style: TextStyle(color: accent, fontWeight: FontWeight.w600),
      ),
    );
    pos = s.end;
  }
  if (pos < text.length) out.add(TextSpan(text: text.substring(pos)));
  return TextSpan(
    style: TextStyle(color: base),
    children: out,
  );
}

/// Настройки → Голосовой ввод (wiki): способ, общий переключатель разбора, по два переключателя на параметр.
class VoiceSettingsScreen extends StatelessWidget {
  const VoiceSettingsScreen(this.app, {super.key});
  final AppState app;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(tr('Голосовой ввод'), style: Ty.title.copyWith(color: context.pal.text)),
    ),
    body: ListenableBuilder(
      listenable: app,
      builder: (c, _) {
        final s = app.store;
        final on = s.flag('voiceParse', true);
        Widget flag(String key, String title, {bool enabled = true}) => SwitchListTile(
          title: Text(title),
          value: s.flag(key, true),
          onChanged: enabled ? (v) => app.setSetting(key, v ? '1' : '0') : null,
        );
        return ListView(
          children: [
            SwitchListTile(
              title: Text(tr('Голосом — AI-ассистенту')),
              subtitle: Text(tr('Удержание «＋»: сказанное распознают Google и казахская модель (если скачана), а '
                  'ассистент выбирает верное и выполняет — создаст, перенесёт, удалит. Нужны вход в ассистента и интернет; иначе — обычный ввод ниже.')),
              value: s.flag('voiceAssistant', true),
              onChanged: (v) => app.setSetting('voiceAssistant', v ? '1' : '0'),
            ),
            ListTile(
              title: Text(tr('Способ голосового ввода')),
              subtitle: Text(voiceEngineLabel(app)),
              trailing: const Icon(LucideIcons.chevronRight),
              onTap: () => Navigator.push(c, MaterialPageRoute(builder: (_) => VoiceModelsScreen(app))),
            ),
            flag('voiceParse', tr('Распознавание параметров в названии задачи')),
            if (on)
              for (final MapEntry(:key, value: (gen, acc, _)) in voiceGroups.entries) ...[
                const Divider(),
                flag('voiceRec_$key', tr('Распознавать {0}', [acc])),
                flag('voiceDel_$key', tr('Удаление {0} из названия', [gen]), enabled: s.flag('voiceRec_$key', true)),
              ],
          ],
        );
      },
    ),
  );
}
