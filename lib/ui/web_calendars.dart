import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:permission_handler/permission_handler.dart' show openAppSettings;

import '../app_state.dart';
import '../core/dates.dart';
import '../core/ics.dart';
import '../core/model.dart';
import '../core/cal_sync.dart';
import '../services/device_calendars.dart';
import '../services/web_calendars.dart';
import 'tokens.dart';
import '../core/i18n.dart';

/// Веб-календари (#61, wiki integraciya-s-web-kalendaryami): подключение по iCal-ссылке, только просмотр.

/// Плашка события в сетке Календаря — задача-пустышка; по ней находим само событие.
final webOf = Expando<WebEvent>();

List<Task> webTasksOn(List<WebEvent> evs, LocalDate d) => [
      for (final e in evs)
        if (eventOnDay(e, d) case final p?)
          _mark(
            Task(
              id: '${e.id}@$d',
              title: e.title,
              date: d,
              time: p.min == null ? null : LocalTime.fromMinutes(p.min!),
              durationMin: p.min == null || p.dur <= 0 ? null : p.dur,
            ),
            e,
          ),
    ];

Task _mark(Task t, WebEvent e) {
  webOf[t] = e;
  return t;
}

String _d(DateTime x) => '${x.day} ${tr(ruMonthsGen[x.month - 1])}${x.year != DateTime.now().year ? ' ${x.year}' : ''}';
String _t(DateTime x) => '${LocalTime(x.hour, x.minute)}';

/// «10 декабря, 10:00–11:00», «10 – 12 декабря» и т. п.
String webWhen(WebEvent e) {
  if (e.allDay) {
    final last = DateTime(e.end.year, e.end.month, e.end.day - 1);
    return last.isAfter(e.start) ? tr('{0} – {1}, весь день', [_d(e.start), _d(last)]) : tr('{0}, весь день', [_d(e.start)]);
  }
  if (e.end == e.start) return '${_d(e.start)}, ${_t(e.start)}';
  final sameDay = e.end.difference(DateTime(e.start.year, e.start.month, e.start.day)) <= const Duration(days: 1);
  return sameDay ? '${_d(e.start)}, ${_t(e.start)}–${_t(e.end)}' : '${_d(e.start)}, ${_t(e.start)} – ${_d(e.end)}, ${_t(e.end)}';
}

/// Карточка события: только просмотр.
Future<void> showWebEvent(BuildContext context, AppState app, WebEvent e) {
  if (e.calId.startsWith(devCalPrefix)) return DeviceCalendars.open(e); // wiki: открывается в Google Календаре
  final cal = app.webCals.where((c) => c.id == e.calId).firstOrNull;
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    builder: (c) {
      final pal = c.pal;
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.8),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(Sz.titleX, 20, Sz.titleX, 24),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(padding: const EdgeInsets.only(top: 6, right: 12), child: _Dot(Color(e.color))),
                Expanded(child: SelectableText(e.title.isEmpty ? tr('Без названия') : e.title, style: Ty.sheetTitle.copyWith(color: pal.text))),
              ]),
              const SizedBox(height: 12),
              _line(c, LucideIcons.clock, webWhen(e)),
              if (e.location.isNotEmpty) _line(c, LucideIcons.mapPin, e.location),
              if (cal != null) _line(c, LucideIcons.calendar, cal.name),
              if (e.notes.isNotEmpty) ...[
                const SizedBox(height: 8),
                SelectableText(e.notes, style: Ty.body.copyWith(color: pal.text)),
              ],
              const SizedBox(height: 16),
              Text(tr('Событие веб-календаря — только просмотр'), style: Ty.caption.copyWith(color: pal.textSecondary)),
            ]),
          ),
        ),
      );
    },
  );
}

Widget _line(BuildContext c, IconData icon, String text) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, size: 18, color: c.pal.textSecondary),
        const SizedBox(width: 10),
        Expanded(child: SelectableText(text, style: Ty.body.copyWith(color: c.pal.text))),
      ]),
    );

class _Dot extends StatelessWidget {
  const _Dot(this.color, {this.size = 14});
  final Color color;
  final double size;
  @override
  Widget build(BuildContext context) =>
      Container(width: size, height: size, decoration: BoxDecoration(color: color, shape: BoxShape.circle));
}

/// Блок событий дня вверху «Сегодня» и «Планов» (wiki): тёмный фон, цветной ярлык календаря;
/// прошедшие — серые, идущие сейчас — жирные. Больше двух — «Показать ещё N».
class WebEventsBlock extends StatefulWidget {
  const WebEventsBlock(this.app, this.day, {super.key});
  final AppState app;
  final LocalDate day;
  @override
  State<WebEventsBlock> createState() => _WebEventsBlockState();
}

class _WebEventsBlockState extends State<WebEventsBlock> {
  bool open = false;
  static const _max = 2;

  @override
  Widget build(BuildContext context) {
    final d = widget.day;
    final evs = [for (final e in widget.app.webEventsIn(d, d.addDays(1))) if (eventOnDay(e, d) != null) e];
    if (evs.isEmpty) return const SizedBox.shrink();
    final pal = context.pal;
    final now = DateTime.now();
    final more = evs.length - _max;
    return Container(
      color: Color.alphaBlend(Colors.black.withValues(alpha: 0.18), pal.bg),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final e in open ? evs : evs.take(_max)) _row(context, e, now),
        if (more > 0)
          InkWell(
            onTap: () => setState(() => open = !open),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(Sz.textX, 8, 16, 8),
              child: Row(children: [
                Text(open ? tr('Свернуть') : tr('Показать ещё {0} {1}', [more, plural(more, tr('событие'), tr('события'), tr('событий'))]),
                    style: Ty.body.copyWith(color: context.accent)),
                const SizedBox(width: 6),
                Icon(open ? LucideIcons.chevronUp : LucideIcons.chevronDown, size: 18, color: context.accent),
              ]),
            ),
          ),
      ]),
    );
  }

  Widget _row(BuildContext context, WebEvent e, DateTime now) {
    final pal = context.pal;
    final past = !e.end.isAfter(now) && !(e.end == e.start && e.start.isAfter(now));
    final current = !e.allDay && !e.start.isAfter(now) && e.end.isAfter(now);
    final meta = [
      if (e.allDay) tr('Весь день') else e.end == e.start ? _t(e.start) : '${_t(e.start)}–${_t(e.end)}',
      if (e.location.isNotEmpty) e.location,
    ].join(' · ');
    return InkWell(
      onTap: () => showWebEvent(context, widget.app, e),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: Sz.textX, child: Padding(padding: const EdgeInsets.only(top: 4), child: Center(child: _Dot(Color(e.color))))),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                e.title.isEmpty ? tr('Без названия') : e.title,
                style: Ty.taskTitle.copyWith(
                  color: past ? pal.textSecondary : pal.text,
                  fontWeight: current ? FontWeight.w700 : null,
                ),
              ),
              Text(meta, style: Ty.taskMeta.copyWith(color: pal.textSecondary)),
            ]),
          ),
          const SizedBox(width: 16),
        ]),
      ),
    );
  }
}

// ---------------- Настройки → Подключение календарей ----------------

class WebCalsScreen extends StatelessWidget {
  const WebCalsScreen(this.app, {super.key});
  final AppState app;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: Text(tr('Подключение календарей'), style: Ty.title.copyWith(color: context.pal.text)),
          actions: [
            IconButton(
              tooltip: tr('Обновить'),
              icon: const Icon(LucideIcons.refreshCw),
              onPressed: () => _refresh(context),
            ),
          ],
        ),
        body: ListenableBuilder(
          listenable: app,
          builder: (c, _) {
            final pal = c.pal;
            final cals = app.webCals;
            return ListView(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(Sz.titleX, 8, Sz.titleX, 8),
                child: Text(
                  tr('Веб-календари по ссылке в формате iCal: события видны в «Сегодня», «Планах» и «Календаре», '
                  'изменить их нельзя. Подписки хранятся на этом устройстве. Google Календарь проще подключить ниже — без ссылки.'),
                  style: Ty.body.copyWith(color: pal.textSecondary),
                ),
              ),
              ListTile(
                leading: Icon(LucideIcons.plus, color: c.accent),
                title: Text(tr('Добавить веб-календарь')),
                onTap: () => showModalBottomSheet(context: c, isScrollControlled: true, builder: (_) => _AddSheet(app)),
              ),
              for (final cal in cals) _tile(c, cal),
              ListTile(
                leading: Icon(LucideIcons.circleQuestionMark, color: pal.textSecondary),
                title: Text(tr('Где найти ссылку на календарь?')),
                onTap: () => showCalHelp(c),
              ),
              if (DeviceCalendars.supported) ..._device(c),
            ]);
          },
        ),
      );

  /// Календари телефона (#60): Google и другие аккаунты, добавленные в телефон.
  List<Widget> _device(BuildContext context) {
    final pal = context.pal;
    final head = Padding(
      padding: const EdgeInsets.fromLTRB(Sz.titleX, 24, Sz.titleX, 4),
      child: Text(tr('Календари телефона'), style: Ty.caption.copyWith(color: context.accent)),
    );
    if (!app.devGranted) {
      return [
        head,
        ListTile(
          leading: Icon(LucideIcons.calendarPlus2, color: context.accent),
          title: Text(tr('Подключить Google Календарь')),
          subtitle: Text(tr('Календари аккаунтов, добавленных в телефон. Нужен доступ к календарю')),
          onTap: () async {
            if (!await DeviceCalendars.request()) await openAppSettings();
            await app.devRefresh();
          },
        ),
      ];
    }
    final cfg = app.devCalCfg;
    final byAcc = <String, List<DevCalendar>>{};
    for (final c in app.devCalendars) {
      byAcc.putIfAbsent(c.account, () => []).add(c);
    }
    return [
      head,
      if (byAcc.isEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(Sz.titleX, 4, Sz.titleX, 8),
          child: Text(tr('В телефоне нет календарей. Добавьте аккаунт Google в настройках Android.'), style: Ty.body.copyWith(color: pal.textSecondary)),
        ),
      for (final MapEntry(key: acc, value: cals) in byAcc.entries) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(Sz.titleX, 12, Sz.titleX, 0),
          child: Text(acc, style: Ty.caption.copyWith(color: pal.textSecondary)),
        ),
        for (final c in cals)
          ListTile(
            contentPadding: const EdgeInsets.only(left: 4, right: 16),
            leading: IconButton(
              tooltip: tr('Цвет календаря'),
              icon: _Dot(Color(app.devColor(c.id)), size: 20),
              onPressed: () async {
                final col = await _pickColor(context, Color(app.devColor(c.id)));
                if (col == null) return;
                final m = app.devCalCfg;
                await app.saveDevCalCfg(m..[c.id] = ((m[c.id] ?? DevCalCfg())..color = col.toARGB32()));
              },
            ),
            title: Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: cfg[c.id]?.mode == DevCalMode.sync && app.calSyncError.isNotEmpty
                ? Text(app.calSyncError, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: dangerColor))
                : null,
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              if (cfg[c.id]?.mode == DevCalMode.sync)
                IconButton(
                  tooltip: tr('Настройки синхронизации'),
                  icon: const Icon(LucideIcons.settings),
                  onPressed: () => _setupSync(context, c, cfg[c.id]!.sync),
                ),
              DropdownButton<DevCalMode>(
                value: cfg[c.id]?.mode ?? DevCalMode.off,
                underline: const SizedBox.shrink(),
                items: [
                  DropdownMenuItem(value: DevCalMode.off, child: Text(tr('Отключен'))),
                  DropdownMenuItem(value: DevCalMode.view, child: Text(tr('Просмотр'))),
                  // Только чтение (праздники, чужие календари) — синхронизировать некуда.
                  DropdownMenuItem(value: DevCalMode.sync, enabled: c.writable, child: Text(tr('Синхронизация'),
                      style: c.writable ? null : TextStyle(color: pal.textSecondary))),
                ],
                onChanged: (v) async {
                  final m = app.devCalCfg;
                  final cur = m[c.id] ?? DevCalCfg();
                  if (v == DevCalMode.sync && cur.sync == null) return _setupSync(context, c, null);
                  // Отключили — настройки синхронизации сбрасываются (wiki: проект меняют, отключив и настроив заново).
                  await app.saveDevCalCfg(m..[c.id] = (cur..mode = v!..sync = v == DevCalMode.off ? null : cur.sync));
                },
              ),
            ]),
          ),
      ],
    ];
  }

  Future<void> _setupSync(BuildContext context, DevCalendar c, CalSyncCfg? cur) async {
    final res = await showModalBottomSheet<CalSyncCfg>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _SyncSheet(app, c, cur),
    );
    if (res == null) return;
    final m = app.devCalCfg;
    await app.saveDevCalCfg(m..[c.id] = ((m[c.id] ?? DevCalCfg())..mode = DevCalMode.sync..sync = res));
  }

  Future<void> _refresh(BuildContext context) async {
    final m = ScaffoldMessenger.of(context);
    unawaited(app.devRefresh());
    await app.syncWeb(force: true);
    final bad = app.webCals.where((c) => c.on && c.error.isNotEmpty).length;
    m.showSnackBar(SnackBar(content: Text(bad == 0 ? tr('Календари обновлены') : tr('Не обновлено: {0}', [bad]))));
  }

  Widget _tile(BuildContext context, WebCal c) {
    final pal = context.pal;
    final at = DateTime.fromMillisecondsSinceEpoch(c.fetchedAt);
    final status = c.error.isNotEmpty
        ? c.error
        : c.fetchedAt == 0
            ? tr('Ещё не загружен')
            : tr('Обновлён {0} в {1}', [humanDate(LocalDate.fromDateTime(at), LocalDate.today()).toLowerCase(), _t(at)]);
    return ListTile(
      contentPadding: const EdgeInsets.only(left: 4, right: 0),
      leading: IconButton(
        tooltip: tr('Цвет календаря'),
        icon: _Dot(Color(c.color), size: 20),
        onPressed: () async {
          final col = await _pickColor(context, Color(c.color));
          if (col != null) await app.updateWebCal(c..color = col.toARGB32());
        },
      ),
      title: Text(c.name.isEmpty ? c.url : c.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(status, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: c.error.isNotEmpty ? dangerColor : pal.textSecondary)),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        Semantics(
          label: tr('Просмотр'),
          child: Switch(value: c.on, onChanged: (v) async {
            await app.updateWebCal(c..on = v);
            if (v) await app.syncWeb();
          }),
        ),
        PopupMenuButton<String>(
          icon: const Icon(LucideIcons.ellipsisVertical),
          onSelected: (v) async {
            if (v == 'del') {
              final ok = await showDialog<bool>(
                context: context,
                builder: (d) => AlertDialog(
                  title: Text(tr('Удалить календарь?')),
                  content: Text(tr('«{0}» пропадёт из приложения. В самом веб-календаре ничего не изменится.', [c.name])),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(d, false), child: Text(tr('Отменить'))),
                    TextButton(onPressed: () => Navigator.pop(d, true), child: Text(tr('Удалить'))),
                  ],
                ),
              );
              if (ok == true) await app.deleteWebCal(c.id);
            } else {
              await app.updateWebCal(c..fetchedAt = 0);
              await app.syncWeb(force: true);
            }
          },
          itemBuilder: (_) => [
            PopupMenuItem(value: 'sync', child: Text(tr('Обновить'))),
            PopupMenuItem(value: 'del', child: Text(tr('Удалить'))),
          ],
        ),
      ]),
    );
  }
}

Future<Color?> _pickColor(BuildContext context, Color current) => showModalBottomSheet<Color>(
      context: context,
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Wrap(spacing: 14, runSpacing: 14, children: [
            for (final col in pickColors)
              Semantics(
                button: true,
                selected: col == current,
                label: tr('Цвет'),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => Navigator.pop(c, col),
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: col,
                      shape: BoxShape.circle,
                      border: col == current ? Border.all(color: c.pal.text, width: 3) : null,
                    ),
                  ),
                ),
              ),
          ]),
        ),
      ),
    );

/// Подсказка по wiki: где взять iCal-ссылку.
Future<void> showCalHelp(BuildContext context) => showDialog(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr('Где найти ссылку')),
        content: SingleChildScrollView(
          child: Text(
            tr('Google Календарь (в браузере): ⚙ → Настройки → нужный календарь в «Настройках моих календарей» → '
            '«Интеграция календаря» → «Закрытый адрес в формате iCal». В общедоступном адресе Google скрывает названия событий. '
            'Календарь «Дни рождения» ссылки не даёт. У каждого календаря своя ссылка — подключайте по отдельности.\n\n'
            'Яндекс Календарь: ⚙ у названия календаря → вкладка «Экспорт» → ссылка iCal.\n\n'
            'Outlook: ⚙ → Все параметры → Календарь → Общие календари → «Публикация календаря», '
            'разрешение «Может просматривать все сведения» → «Опубликовать» → ссылка ICS.\n\n'
            'Не подключается? Откройте ссылку в браузере в режиме инкогнито — должен скачаться файл .ics. '
            'И проверьте, что в начале и в конце ссылки нет пробелов.'),
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: Text(tr('Понятно')))],
      ),
    );

class _AddSheet extends StatefulWidget {
  const _AddSheet(this.app);
  final AppState app;
  @override
  State<_AddSheet> createState() => _AddSheetState();
}

class _AddSheetState extends State<_AddSheet> {
  final _ctrl = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.app.addWebCal(_ctrl.text, pickColors[Random().nextInt(pickColors.length)].toARGB32());
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 12, 8, 16),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              IconButton(tooltip: tr('Закрыть'), icon: const Icon(LucideIcons.x), onPressed: () => Navigator.pop(context)),
              Expanded(
                child: Text(tr('Введи ссылку на веб-календарь'), textAlign: TextAlign.center, style: Ty.sheetTitle.copyWith(color: pal.text)),
              ),
              IconButton(tooltip: tr('Сохранить'), icon: Icon(LucideIcons.check, color: context.accent), onPressed: _busy ? null : _save),
            ]),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const SizedBox(height: 12),
                Text(tr('Подключите веб-календарь в iCal формате:'), style: Ty.body.copyWith(color: pal.text)),
                const SizedBox(height: 10),
                TextField(
                  controller: _ctrl,
                  autofocus: true,
                  enabled: !_busy,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _save(),
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: pal.surfaceHigh,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(Sz.cardR), borderSide: BorderSide.none),
                    hintText: 'https://…/basic.ics',
                    errorText: _error,
                    errorMaxLines: 3,
                  ),
                ),
                if (_busy) const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator()),
                const SizedBox(height: 8),
                TextButton(onPressed: () => showCalHelp(context), child: Text(tr('Где найти ссылку на календарь?'))),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Настройки «Синхронизации» (wiki): проект — только при первой настройке, дальше заблокирован.
class _SyncSheet extends StatefulWidget {
  const _SyncSheet(this.app, this.cal, this.cur);
  final AppState app;
  final DevCalendar cal;
  final CalSyncCfg? cur;
  @override
  State<_SyncSheet> createState() => _SyncSheetState();
}

class _SyncSheetState extends State<_SyncSheet> {
  late final CalSyncCfg c = widget.cur == null ? CalSyncCfg() : CalSyncCfg.fromJson(widget.cur!.toJson());

  Widget _pick<T>(String label, T value, Map<T, String> items, ValueChanged<T>? onChanged) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: DropdownButtonFormField<T>(
          initialValue: items.containsKey(value) ? value : items.keys.first,
          isExpanded: true,
          decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
          items: [for (final e in items.entries) DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis))],
          onChanged: onChanged == null ? null : (v) => setState(() => onChanged(v as T)),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final store = widget.app.store;
    final projects = {for (final p in store.activeProjects) p.id as String?: p.title};
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 16, 20, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(tr('Синхронизация: {0}', [widget.cal.name]), style: Ty.sheetTitle.copyWith(color: pal.text)),
            const SizedBox(height: 4),
            Text(tr('События календаря становятся задачами и наоборот. Повторяющиеся события — только просмотр.'),
                style: Ty.caption.copyWith(color: pal.textSecondary)),
            const SizedBox(height: 12),
            _pick<String?>(tr('Проект, с которым синхронизировать'), c.projectId, {null: tr('Все проекты'), ...projects},
                widget.cur == null ? (v) => c.projectId = v : null),
            if (widget.cur == null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(tr('Проект нельзя изменить после сохранения — только отключить и настроить заново.'),
                    style: Ty.caption.copyWith(color: pal.textSecondary)),
              ),
            if (c.projectId == null)
              _pick<String?>(tr('Папка для задач, созданных в календаре'), c.folderId, {null: tr('Входящие'), ...projects}, (v) => c.folderId = v),
            _pick<int>(tr('Длительность события'), c.durationMin,
                {for (final m in const [15, 30, 45, 60, 90, 120]) m: m < 60 ? tr('{0} мин', [m]) : m % 60 == 0 ? tr('{0} ч', [m ~/ 60]) : tr('{0} ч {1} мин', [m ~/ 60, m % 60])},
                (v) => c.durationMin = v),
            _pick<bool>(tr('Задачи без времени'), c.noTimeAllDay,
                {true: tr('Синхронизировать как события на весь день'), false: tr('Не синхронизировать')}, (v) => c.noTimeAllDay = v),
            _pick<CalDone>(tr('Выполненные задачи'), c.done,
                {CalDone.keep: tr('Оставить в календаре'), CalDone.delete: tr('Удалить из календаря'), CalDone.check: tr('Отметить галочкой в названии')},
                (v) => c.done = v),
            _pick<String?>(tr('Тег для задач из календаря'), c.tagId, {null: tr('Без тега'), for (final t in store.tags) t.id: t.title},
                (v) => c.tagId = v),
            const SizedBox(height: 12),
            FilledButton(onPressed: () => Navigator.pop(context, c), child: Text(tr('Сохранить'))),
          ]),
        ),
      ),
    );
  }
}
