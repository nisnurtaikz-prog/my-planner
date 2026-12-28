import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../app_state.dart';
import '../core/dates.dart';
import '../core/day_layout.dart';
import '../core/ics.dart' show WebEvent;
import '../core/model.dart';
import '../core/selectors.dart' show TaskFilter;
import 'project_filter.dart';
import 'task_editor.dart';
import 'task_row.dart';
import 'tokens.dart';
import 'web_calendars.dart';
import '../core/i18n.dart';

enum CalMode { day, three, week, month } // three — «Несколько дней» (2–7, настройка calDays); имя оставлено ради сохранённых настроек

const _minH = 24.0, _maxH = 160.0; // высота часа при масштабе щипком (wiki: масштаб сетки)
const _gutter = 48.0;

String _daysLabel(int n) => '$n ${plural(n, tr('день'), tr('дня'), tr('дней'))}';

/// Календарь (wiki calendar). Многодневная задача видна плашкой в «Весь день» каждого своего дня.
/// shortcut: плашка не тянется одной полосой через дни — нужна отдельная раскладка дорожек «Весь день».
class CalendarView extends StatefulWidget {
  const CalendarView(this.app, {super.key});
  final AppState app;
  @override
  State<CalendarView> createState() => _CalendarViewState();
}

class _CalendarViewState extends State<CalendarView> {
  AppState get app => widget.app;
  late LocalDate anchor = app.today;

  CalMode get mode => CalMode.values.asNameMap()[app.store.setting('calMode', 'day')] ?? CalMode.day;
  bool get hideWeekends => app.store.flag('calHideWeekends', false);
  int get nDays => (int.tryParse(app.store.setting('calDays', '3')) ?? 3).clamp(2, 7);

  /// Фильтр живёт в настройке: wiki не говорит, что он сбрасывается при уходе из календаря.
  TaskFilter? get filter {
    final raw = app.store.setting('calFilter', '');
    if (raw.isEmpty) return null;
    try {
      return TaskFilter.fromJson((jsonDecode(raw) as Map).cast<String, dynamic>());
    } catch (_) {
      return null; // битая настройка — как без фильтра
    }
  }

  String _modeTitle(CalMode m) => switch (m) {
        CalMode.day => tr('День'),
        CalMode.three => _daysLabel(nDays),
        CalMode.week => tr('Неделя'),
        CalMode.month => tr('Месяц'),
      };

  bool _weekend(LocalDate d) => d.weekday >= 6;

  /// Дни для сетки по часам. В режиме «День» выходные не скрываются (wiki).
  List<LocalDate> get _days {
    switch (mode) {
      case CalMode.day:
        return [anchor];
      case CalMode.three:
        final out = <LocalDate>[];
        for (var d = anchor; out.length < nDays; d = d.addDays(1)) {
          if (!hideWeekends || !_weekend(d)) out.add(d);
        }
        return out;
      case CalMode.week:
      case CalMode.month:
        final s = anchor.startOfWeek;
        return [for (var i = 0; i < 7; i++) if (!hideWeekends || !_weekend(s.addDays(i))) s.addDays(i)];
    }
  }

  void _shift(int dir) => setState(() {
        anchor = switch (mode) {
          CalMode.day => anchor.addDays(dir),
          CalMode.three => dir > 0 ? _days.last.addDays(1) : anchor.addDays(-nDays),
          CalMode.week => anchor.addDays(7 * dir),
          CalMode.month => LocalDate(anchor.year, anchor.month, 1).addMonths(dir),
        };
        if (hideWeekends && mode == CalMode.three) {
          while (_weekend(anchor)) {
            anchor = anchor.addDays(dir);
          }
        }
      });

  DateTime _dt(LocalDate d) => DateTime(d.year, d.month, d.day);

  /// Иконка календаря / название месяца: дата (в текущем режиме) или, с тумблером «Другой период», период до 7 дней.
  Future<void> _go() async {
    final r = await showDialog<Object>(
      context: context,
      builder: (c) => AlertDialog(
        contentPadding: const EdgeInsets.only(top: 8),
        content: SizedBox(
          width: 360,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            SwitchListTile(title: Text(tr('Другой период')), value: false, onChanged: (_) => Navigator.pop(c, 'range')),
            CalendarDatePicker(
              initialDate: _dt(anchor),
              firstDate: DateTime(app.today.year - 10),
              lastDate: DateTime(app.today.year + 10),
              onDateChanged: (d) => Navigator.pop(c, d),
            ),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(c), child: Text(tr('Отменить')))],
      ),
    );
    if (r is DateTime) setState(() => anchor = LocalDate.fromDateTime(r));
    if (r == 'range' && mounted) await _pickRange();
  }

  Future<void> _pickRange() async {
    final len = mode == CalMode.three ? nDays : 1;
    final r = await showDateRangePicker(
      context: context,
      helpText: tr('Другой период'),
      firstDate: DateTime(app.today.year - 10),
      lastDate: DateTime(app.today.year + 10),
      initialDateRange: DateTimeRange(start: _dt(anchor), end: _dt(anchor.addDays(len - 1))),
    );
    if (r == null || !mounted) return;
    final from = LocalDate.fromDateTime(r.start);
    var n = from.daysUntil(LocalDate.fromDateTime(r.end)) + 1;
    if (n > 7) {
      n = 7; // wiki: период не длиннее 7 дней, начало остаётся
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Период — не больше 7 дней'))));
    }
    setState(() => anchor = from);
    if (n == 1) return app.setSetting('calMode', CalMode.day.name); // одна дата — режим «День»
    await app.setSetting('calDays', '$n');
    await app.setSetting('calMode', CalMode.three.name);
  }

  Future<void> _pickDays() async {
    final r = await pickFrom<int>(context, tr('Несколько дней'), [for (var n = 2; n <= 7; n++) (_daysLabel(n), n)]);
    if (r != null) await app.setSetting('calDays', '${r.$1}');
  }

  Future<void> _editFilter() async {
    final r = await Navigator.of(context).push<(TaskFilter?,)>(
        MaterialPageRoute(builder: (_) => ProjectFilterScreen(app, filter, calendar: true)));
    if (r != null) await app.setSetting('calFilter', r.$1 == null ? '' : jsonEncode(r.$1!.toJson()));
  }

  void _openDay(LocalDate d) {
    setState(() => anchor = d);
    app.setSetting('calMode', CalMode.day.name);
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final f = filter;
    return Column(children: [
      SizedBox(
        height: Sz.topBar,
        child: Row(children: [
          const SizedBox(width: Sz.titleX),
          Expanded(
            child: GestureDetector(
              onTap: _go,
              child: Text('${tr(ruMonthsNom[anchor.month - 1])} ${anchor.year}', style: Ty.title.copyWith(color: pal.text)),
            ),
          ),
          if (anchor != app.today)
            IconButton(
              tooltip: tr('Сегодня'),
              icon: Icon(LucideIcons.star, color: context.accent),
              onPressed: () => setState(() => anchor = app.today),
            ),
          if (f != null)
            IconButton(
              tooltip: tr('Фильтр: {0}', [f.activeCount]),
              onPressed: _editFilter,
              icon: Badge(label: Text('${f.activeCount}'), child: Icon(LucideIcons.listFilter, color: context.accent)),
            ),
          // wiki: иконка календаря с сегодняшним числом — переход к дате или свой период.
          IconButton(
            tooltip: tr('Перейти к дате'),
            onPressed: _go,
            icon: Stack(alignment: Alignment.center, children: [
              Icon(LucideIcons.calendar, color: context.accent, size: 26),
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('${app.today.day}', style: Ty.caption.copyWith(color: context.accent, fontSize: 10, fontWeight: FontWeight.w700)),
              ),
            ]),
          ),
          PopupMenuButton<String>(
            icon: const Icon(LucideIcons.ellipsisVertical),
            onSelected: (v) => v == 'filter' ? _editFilter() : app.setSetting('calHideWeekends', hideWeekends ? '0' : '1'),
            itemBuilder: (_) => [
              PopupMenuItem(value: 'filter', child: Text(tr('Фильтр'))),
              PopupMenuItem(value: 'w', enabled: mode != CalMode.day, child: Text(hideWeekends ? tr('Показать выходные') : tr('Скрыть выходные'))),
            ],
          ),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(children: [
          for (final m in CalMode.values)
            Expanded(
              child: Semantics(
                selected: m == mode,
                button: true,
                child: InkWell(
                  borderRadius: BorderRadius.circular(Sz.cardR),
                  // Повторный тап по «N дней» — выбрать число дней (wiki: от 2 до 7).
                  onTap: () => m == CalMode.three && mode == m ? _pickDays() : app.setSetting('calMode', m.name),
                  child: Container(
                    height: Sz.buttonH,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: m == mode ? pal.surfaceHigh : null,
                      borderRadius: BorderRadius.circular(Sz.cardR),
                    ),
                    child: Text(_modeTitle(m), style: Ty.body.copyWith(color: pal.text)),
                  ),
                ),
              ),
            ),
        ]),
      ),
      const SizedBox(height: 4),
      Expanded(
        child: GestureDetector(
          // Листание периодов свайпом по горизонтали; вертикаль остаётся прокрутке сетки.
          onHorizontalDragEnd: (d) {
            final v = d.primaryVelocity ?? 0;
            if (v.abs() > 300) _shift(v < 0 ? 1 : -1);
          },
          child: mode == CalMode.month
              ? _Month(app, anchor, hideWeekends, f, (d) => setState(() => anchor = d))
              : _Grid(app, _days, _openDay, f),
        ),
      ),
    ]);
  }
}

/// Цвет плашки: проект — его цвет, иначе акцент; приглушённый фон и яркая полоса слева (wiki).
Color _blockColor(BuildContext context, AppState app, Task t) {
  final c = app.store.colorOf(t);
  return c != null ? Color(c) : context.accent;
}

class _Block extends StatelessWidget {
  const _Block(this.app, this.t, {this.compact = false});
  final AppState app;
  final Task t;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    // Событие веб-календаря (#61): цвет календаря, сплошной фон и жирный шрифт — отличается от задач (wiki).
    final we = webOf[t];
    final c = we != null ? Color(we.color) : _blockColor(context, app, t);
    final closed = we == null && !t.isOpen;
    final icon = we != null
        ? null
        : t.isNote
        ? LucideIcons.stickyNote
        : t.doneToday
            ? LucideIcons.star
            : t.isInstance
                ? LucideIcons.repeat
                : (t.pinned ? LucideIcons.pin : null);
    return Opacity(
      opacity: closed ? 0.5 : 1,
      child: Semantics(
        button: true,
        label: t.title,
        child: GestureDetector(
          onTap: () => we != null ? showWebEvent(context, app, we) : openTask(context, app, t),
          child: Container(
            margin: const EdgeInsets.all(1),
            padding: EdgeInsets.symmetric(horizontal: compact ? 3 : 6, vertical: compact ? 0 : 2),
            decoration: BoxDecoration(
              color: we != null || context.tok.brightCalendar ? c : c.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(4),
              border: Border(left: BorderSide(color: c, width: 3)),
            ),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (icon != null && !compact) Padding(padding: const EdgeInsets.only(top: 2, right: 3), child: Icon(icon, size: 12, color: pal.text)),
              Expanded(
                child: Text(
                  t.title.isEmpty ? tr('Без названия') : t.title,
                  overflow: TextOverflow.clip,
                  maxLines: compact ? 1 : null,
                  style: Ty.caption.copyWith(
                    fontSize: compact ? 11 : null,
                    height: compact ? 1.3 : null,
                    color: we == null ? pal.text : (c.computeLuminance() > 0.5 ? Colors.black : Colors.white),
                    fontWeight: we != null || t.priority == Priority.high ? FontWeight.w600 : null,
                    decoration: t.isDone ? TextDecoration.lineThrough : null,
                  ),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

// ---------------- сетка по часам (День / 3 дня / Неделя) ----------------

class _Grid extends StatefulWidget {
  const _Grid(this.app, this.days, this.openDay, this.filter);
  final AppState app;
  final List<LocalDate> days;
  final void Function(LocalDate) openDay;
  final TaskFilter? filter;
  @override
  State<_Grid> createState() => _GridState();
}

/// Перетаскивание в сетке: плашка (move/top/bottom), новая задача ([task] == null, тянем конец вниз)
/// или задача из «Весь день» ([allDay]: время — там, где палец в сетке).
class _Drag {
  _Drag(this.task, this.day, this.start, this.end, this.edge, this.scroll0, {this.allDay = false});
  final Task? task;
  final int day; // индекс колонки
  final int start, end;
  final DragEdge edge;
  final double scroll0; // прокрутка на старте: автопрокрутка у края сдвигает время под пальцем
  final bool allDay;
  Offset delta = Offset.zero;
  Offset? global; // где палец сейчас
}

String _span(int s, int e) {
  final d = e - s;
  final dur = [if (d >= 60) tr('{0} ч', [d ~/ 60]), if (d % 60 > 0) tr('{0} мин', [d % 60])].join(' ');
  return '${LocalTime.fromMinutes(s)}–${LocalTime.fromMinutes(e)} · $dur';
}

class _GridState extends State<_Grid> {
  AppState get app => widget.app;
  late double h = (double.tryParse(app.store.setting('calHourH', '56')) ?? 56).clamp(_minH, _maxH);
  // Открываемся за час до текущего времени.
  late final scroll = ScrollController(initialScrollOffset: math.max(0, DateTime.now().hour - 1) * h);

  // Щипок: считаем сами по указателям — ScaleGestureRecognizer проигрывает прокрутке.
  final _ptrs = <int, Offset>{};
  double? _pinchDist;
  double _pinchH = 0, _focusMin = 0, _focusY = 0;

  _Drag? _drag;
  (int, int)? _range; // «Весь день» протягиванием: колонка начала и колонка под пальцем
  double _colW = 1;
  final _vpKey = GlobalKey(); // видимая часть сетки — для автопрокрутки и сброса из «Весь день»
  Timer? _auto;

  @override
  void dispose() {
    _auto?.cancel();
    scroll.dispose();
    super.dispose();
  }

  Rect? _vp() {
    final box = _vpKey.currentContext?.findRenderObject() as RenderBox?;
    return box == null || !box.hasSize ? null : box.localToGlobal(Offset.zero) & box.size;
  }

  void _dragStart(_Drag d) {
    HapticFeedback.mediumImpact();
    setState(() => _drag = d);
    _auto?.cancel();
    _auto = Timer.periodic(const Duration(milliseconds: 16), (_) => _autoScroll());
  }

  void _dragMove(LongPressMoveUpdateDetails e) => setState(() => _drag
    ?..delta = e.offsetFromOrigin
    ..global = e.globalPosition);

  void _dragStop() {
    _auto?.cancel();
    _auto = null;
    if (mounted) setState(() => _drag = null);
  }

  /// Палец у верхнего/нижнего края сетки — прокручиваем, тем быстрее, чем ближе к краю.
  void _autoScroll() {
    final d = _drag, vp = _vp(), y = _drag?.global?.dy;
    if (d == null || vp == null || y == null || !scroll.hasClients) return;
    final step = autoScrollStep(y, vp.top, vp.bottom);
    if (step == 0) return;
    final o = (scroll.offset + step).clamp(0.0, scroll.position.maxScrollExtent);
    if (o == scroll.offset) return;
    scroll.jumpTo(o);
    setState(() {});
  }

  double _dist() {
    final p = _ptrs.values.take(2).toList();
    return math.max((p[0] - p[1]).distance, 30);
  }

  void _pinchStart() {
    final p = _ptrs.values.take(2).toList();
    _focusY = (p[0].dy + p[1].dy) / 2;
    _focusMin = (scroll.offset + _focusY) / h * 60;
    setState(() {
      _pinchDist = _dist();
      _pinchH = h;
    });
  }

  void _pinchMove() {
    final nh = (_pinchH * _dist() / _pinchDist!).clamp(_minH, _maxH);
    if (nh == h) return;
    setState(() => h = nh);
    // Время под пальцами остаётся на месте.
    final view = scroll.position.viewportDimension;
    scroll.jumpTo((_focusMin / 60 * h - _focusY).clamp(0, math.max(0, 24 * h - view)));
  }

  void _pinchEnd() {
    setState(() => _pinchDist = null);
    app.setSetting('calHourH', h.toStringAsFixed(1));
  }

  Future<void> _create(LocalDate d, int start, [int? end]) async {
    final t = Task(date: d, time: LocalTime.fromMinutes(start), endTime: end == null ? null : LocalTime.fromMinutes(end));
    final rem = app.store.flag('autoReminder', true) ? [Reminder(taskId: t.id, alarm: app.store.flag('alarmDefault', false))] : <Reminder>[];
    await openTask(context, app, t, draft: true, reminders: rem);
  }

  int _minAt(double dy) => snap5((dy / h * 60).round());

  /// Куда встанет перетаскиваемое: колонка, начало, конец; null — задача «Весь день» ещё не над сеткой.
  ({int day, int start, int end})? _target(_Drag d) {
    final day = d.edge == DragEdge.move ? (d.day + (d.delta.dx / _colW).round()).clamp(0, widget.days.length - 1) : d.day;
    if (d.allDay) {
      final vp = _vp(), g = d.global;
      if (vp == null || g == null || g.dy < vp.top) return null;
      final dur = (d.task!.effectiveDuration ?? minBlockMin).clamp(minDragMin, lastMin);
      final s = snap5(((g.dy - vp.top + scroll.offset) / h * 60).round()).clamp(0, lastMin - dur);
      return (day: day, start: s, end: s + dur);
    }
    final dMin = ((d.delta.dy + scroll.offset - d.scroll0) / h * 60).round();
    if (d.task == null) return (day: d.day, start: d.start, end: snap5(d.start + dMin).clamp(d.start + minDragMin, lastMin));
    final s = dragSpan(d.start, d.end, dMin, d.edge);
    return (day: day, start: s.start, end: s.end);
  }

  void _dragEnd() {
    final d = _drag;
    if (d == null) return;
    final tg = _target(d);
    _dragStop();
    if (tg == null) {
      // «Весь день» отпустили не над сеткой — перенос по дням (многодневная едет целиком).
      final n = _allDayShift(d);
      if (n != 0) app.run((r) => r.saveTask(shiftDays(d.task!, n)));
      return;
    }
    final day = widget.days[tg.day];
    if (d.task == null) {
      _create(day, tg.start, tg.end);
      return;
    }
    if (tg.day == d.day && tg.start == d.start && tg.end == d.end) return; // отпустили на месте
    app.run((r) => r.saveTask(applySpan(d.task!, day, tg.start, tg.end, d.edge)));
  }

  /// На сколько дней сдвинется задача «Весь день» — колонка под пальцем минус колонка захвата.
  int _allDayShift(_Drag d) => (d.day + (d.delta.dx / _colW).round()).clamp(0, widget.days.length - 1) - d.day;

  Widget _ghost(BuildContext context, _Drag d, ({int day, int start, int end}) tg) {
    final c = d.task == null ? context.accent : _blockColor(context, app, d.task!);
    return IgnorePointer(
      child: Container(
        margin: const EdgeInsets.all(1),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: c.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: c, width: 2),
        ),
        child: Text(
          '${d.task == null ? tr('Новая задача') : d.task!.title}\n${_span(tg.start, tg.end)}',
          overflow: TextOverflow.clip,
          style: Ty.caption.copyWith(color: context.pal.text, fontSize: 11),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final days = widget.days;
    final web = app.webEventsIn(days.first, days.last.addDays(1));
    final perDay = {for (final d in days) d: [...webTasksOn(web, d), ...calendarDay(app.view, d, filter: widget.filter, today: app.today)]};
    final compact = days.length > 3;
    final now = DateTime.now();
    final drag = _drag;
    final tg = drag == null ? null : _target(drag);
    return Column(children: [
      // Шапка дней + «Весь день».
      Container(
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: pal.divider))),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const SizedBox(width: _gutter),
          for (final (di, d) in days.indexed)
            Expanded(
              child: Column(children: [
                InkWell(
                  onTap: days.length > 1 ? () => widget.openDay(d) : null,
                  child: SizedBox(
                    height: 44,
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Text(tr(ruWeekdaysShort[d.weekday - 1]).toLowerCase(), style: Ty.caption.copyWith(color: pal.textSecondary)),
                      _DayNum(d, d == app.today),
                    ]),
                  ),
                ),
                _allDayZone(context, perDay[d]!.where((t) => t.time == null).toList(), di, d, compact),
              ]),
            ),
        ]),
      ),
      Expanded(
        child: Listener(
          onPointerDown: (e) {
            _ptrs[e.pointer] = e.localPosition;
            if (_ptrs.length == 2 && _drag == null) _pinchStart();
          },
          onPointerMove: (e) {
            if (!_ptrs.containsKey(e.pointer)) return;
            _ptrs[e.pointer] = e.localPosition;
            if (_pinchDist != null && _ptrs.length >= 2) _pinchMove();
          },
          onPointerUp: (e) {
            _ptrs.remove(e.pointer);
            if (_pinchDist != null && _ptrs.length < 2) _pinchEnd();
          },
          onPointerCancel: (e) {
            _ptrs.remove(e.pointer);
            if (_pinchDist != null && _ptrs.length < 2) _pinchEnd();
          },
          child: SingleChildScrollView(
            key: _vpKey,
            controller: scroll,
            physics: _pinchDist != null || _drag != null ? const NeverScrollableScrollPhysics() : null,
            child: SizedBox(
              height: 24 * h,
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(
                  width: _gutter,
                  child: Stack(children: [
                    for (var i = 1; i < 24; i++)
                      Positioned(
                        top: i * h - 8,
                        right: 6,
                        child: Text('${i.toString().padLeft(2, '0')}:00', style: Ty.caption.copyWith(color: pal.textSecondary, fontSize: 11)),
                      ),
                  ]),
                ),
                for (final (di, d) in days.indexed)
                  Expanded(
                    child: LayoutBuilder(builder: (c, box) {
                      _colW = box.maxWidth;
                      final slots = layoutDay(perDay[d]!);
                      return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        // Тап — черновик на это время (шаг 15 мин), удержать и протянуть вниз — задача нужной длины.
                        onTapUp: (e) => _create(d, ((e.localPosition.dy / h * 60) ~/ 15 * 15).clamp(0, 1425)),
                        onLongPressStart: (e) {
                          final s = _minAt(e.localPosition.dy).clamp(0, lastMin - minDragMin);
                          _dragStart(_Drag(null, di, s, s + minDragMin, DragEdge.bottom, scroll.offset));
                        },
                        onLongPressMoveUpdate: _dragMove,
                        onLongPressEnd: (_) => _dragEnd(),
                        onLongPressCancel: _dragStop,
                        child: Stack(children: [
                          for (var i = 0; i < 24; i++)
                            Positioned(top: i * h, left: 0, right: 0, child: Divider(height: 1, color: pal.divider)),
                          Positioned(top: 0, bottom: 0, left: 0, child: VerticalDivider(width: 1, color: pal.divider)),
                          for (final s in slots) _slot(context, s, di, box.maxWidth, compact),
                          if (d == app.today)
                            Positioned(
                              top: (now.hour * 60 + now.minute) / 60 * h,
                              left: 0,
                              right: 0,
                              child: Container(height: 2, color: dangerColor),
                            ),
                          if (drag != null && tg != null && tg.day == di)
                            Positioned(
                              top: tg.start / 60 * h,
                              height: math.max((tg.end - tg.start) / 60 * h, 32),
                              left: 0,
                              right: 0,
                              child: _ghost(context, drag, tg),
                            ),
                        ]),
                      );
                    }),
                  ),
              ]),
            ),
          ),
        ),
      ),
    ]);
  }

  /// Плашка в сетке: тап — карточка; удержать и тянуть — перенос (день и время), за верхний/нижний край — длительность.
  Widget _slot(BuildContext context, Slot s, int di, double w, bool compact) {
    final bh = math.max((s.end - s.start) / 60 * h, 18.0);
    final dragging = _drag?.task?.id == s.task.id;
    if (webOf[s.task] != null) {
      // Событие веб-календаря не переносится — только просмотр.
      return Positioned(top: s.start / 60 * h, height: bh, left: w / s.cols * s.col, width: w / s.cols, child: _Block(app, s.task, compact: compact));
    }
    return Positioned(
      top: s.start / 60 * h,
      height: bh,
      left: w / s.cols * s.col,
      width: w / s.cols,
      child: Opacity(
        opacity: dragging ? 0.3 : 1,
        child: GestureDetector(
          onLongPressStart: (e) {
            final y = e.localPosition.dy;
            final edge = bh < 36 ? DragEdge.move : (y < 12 ? DragEdge.top : (y > bh - 12 ? DragEdge.bottom : DragEdge.move));
            _dragStart(_Drag(s.task, di, s.start, s.end, edge, scroll.offset));
          },
          onLongPressMoveUpdate: _dragMove,
          onLongPressEnd: (_) => _dragEnd(),
          onLongPressCancel: _dragStop,
          child: _Block(app, s.task, compact: compact),
        ),
      ),
    );
  }

  bool _shiftCovers(_Drag d, int di) {
    final t = d.task!, from = t.date!.addDays(_allDayShift(d)), day = widget.days[di];
    return !day.isBefore(from) && !day.isAfter((t.spanEnd ?? t.date!).addDays(_allDayShift(d)));
  }

  /// «Весь день» колонки. В «Неделе» и «N днях» зажать свободное место и протянуть по дням — задача на эти дни (wiki).
  Widget _allDayZone(BuildContext context, List<Task> l, int di, LocalDate d, bool compact) {
    final col = Column(children: _allDay(context, l, di, d, compact));
    final days = widget.days;
    if (days.length < 2) return col;
    final r = _range;
    final dr = _drag;
    // Подсветка: протягивание новой задачи или куда встанет переносимая «Весь день» (пока палец не над сеткой).
    final on = r != null && di >= math.min(r.$1, r.$2) && di <= math.max(r.$1, r.$2) ||
        dr != null && dr.allDay && _target(dr) == null && _shiftCovers(dr, di);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPressStart: (_) {
        HapticFeedback.mediumImpact();
        setState(() => _range = (di, di));
      },
      onLongPressMoveUpdate: (e) => setState(() => _range = (di, (di + (e.offsetFromOrigin.dx / _colW).round()).clamp(0, days.length - 1))),
      onLongPressEnd: (_) {
        final r = _range!;
        setState(() => _range = null);
        final (a, b) = (math.min(r.$1, r.$2), math.max(r.$1, r.$2));
        openTask(context, app, Task(date: days[a], endDate: b > a ? days[b] : null), draft: true);
      },
      onLongPressCancel: () => setState(() => _range = null),
      child: Container(
        width: double.infinity, // пустая колонка иначе нулевой ширины — не за что зажать
        constraints: BoxConstraints(minHeight: MediaQuery.textScalerOf(context).scale(22)),
        // Всегда с цветом: смена null ↔ цвет перестраивает дерево и обрывает жест на плашке внутри.
        color: on ? context.accent.withValues(alpha: 0.25) : Colors.transparent,
        child: col,
      ),
    );
  }

  /// Задачи без времени: до двух плашек, остальное — «+N» (тап открывает день).
  /// Удержать и потянуть в сетку — задача получает время; потянуть вбок по «Весь день» — перенос по дням
  /// (кроме событий веб-календаря).
  List<Widget> _allDay(BuildContext context, List<Task> l, int di, LocalDate d, bool compact) {
    const max = 2;
    Widget block(Task t) {
      final b = _Block(widget.app, t, compact: compact);
      if (webOf[t] != null) return b;
      return Opacity(
        opacity: _drag?.task?.id == t.id ? 0.3 : 1,
        child: GestureDetector(
          onLongPressStart: (e) => _dragStart(_Drag(t, di, 0, 0, DragEdge.move, scroll.offset, allDay: true)..global = e.globalPosition),
          onLongPressMoveUpdate: _dragMove,
          onLongPressEnd: (_) => _dragEnd(),
          onLongPressCancel: _dragStop,
          child: b,
        ),
      );
    }

    return [
      for (final t in l.take(l.length > max ? max - 1 : max)) SizedBox(height: MediaQuery.textScalerOf(context).scale(22), child: block(t)),
      if (l.length > max)
        InkWell(
          onTap: () => widget.openDay(d),
          child: SizedBox(
            height: MediaQuery.textScalerOf(context).scale(22),
            child: Center(child: Text('+${l.length - max + 1}', style: Ty.caption.copyWith(color: context.accent))),
          ),
        ),
      const SizedBox(height: 2),
    ];
  }
}

class _DayNum extends StatelessWidget {
  const _DayNum(this.d, this.today);
  final LocalDate d;
  final bool today;
  @override
  Widget build(BuildContext context) => Container(
        width: 24,
        height: 24,
        alignment: Alignment.center,
        decoration: today ? BoxDecoration(color: context.accent, shape: BoxShape.circle) : null,
        child: Text('${d.day}', style: Ty.caption.copyWith(color: today ? Colors.white : context.pal.text, fontWeight: FontWeight.w600)),
      );
}

// ---------------- месяц ----------------

class _Month extends StatelessWidget {
  const _Month(this.app, this.selected, this.hideWeekends, this.filter, this.onSelect);
  final AppState app;
  final LocalDate selected;
  final bool hideWeekends;
  final TaskFilter? filter;
  final void Function(LocalDate) onSelect;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final first = LocalDate(selected.year, selected.month, 1);
    final start = first.startOfWeek;
    final last = first.addMonths(1).addDays(-1);
    final weeks = (start.daysUntil(last) ~/ 7) + 1;
    final wds = [for (var i = 1; i <= 7; i++) if (!hideWeekends || i < 6) i];
    final dayTasks = calendarDay(app.view, selected, filter: filter, today: app.today);
    final web = app.webEventsIn(start, start.addDays(weeks * 7));
    return Column(children: [
      Row(children: [
        for (final w in wds)
          Expanded(
            child: Center(
                child: Text(tr(ruWeekdaysShort[w - 1]).toUpperCase(),
                    // референс: день недели сегодняшнего столбца — акцентом
                    style: Ty.caption.copyWith(color: w == app.today.weekday ? context.accent : pal.textSecondary, fontSize: 11))),
          ),
      ]),
      for (var r = 0; r < weeks; r++)
        Row(children: [
          for (final w in wds) Expanded(child: _cell(context, start.addDays(r * 7 + w - 1), selected.month, web)),
        ]),
      Divider(color: pal.divider),
      WebEventsBlock(app, selected, key: ValueKey('web:$selected')),
      Expanded(
        child: dayTasks.isEmpty
            ? Center(child: Text(tr('Нет задач на {0}', [humanDate(selected, app.today).toLowerCase()]), style: Ty.body.copyWith(color: pal.textSecondary)))
            : ListView.separated(
                padding: const EdgeInsets.only(bottom: 96),
                itemCount: dayTasks.length,
                separatorBuilder: (_, _) => const Divider(indent: Sz.textX),
                itemBuilder: (_, i) => TaskRow(app, dayTasks[i], key: ValueKey(dayTasks[i].id), showDate: false),
              ),
      ),
    ]);
  }

  Widget _cell(BuildContext context, LocalDate d, int month, List<WebEvent> web) {
    final pal = context.pal;
    final l = [...webTasksOn(web, d), ...calendarDay(app.view, d, filter: filter, today: app.today)];
    const max = 3;
    final isSel = d == selected;
    return Semantics(
      button: true,
      selected: isSel,
      label: tr('{0} {1}, задач: {2}', [d.day, tr(ruMonthsGen[d.month - 1]), l.length]),
      child: InkWell(
        onTap: () => onSelect(d),
        child: Container(
          height: MediaQuery.textScalerOf(context).scale(92), // плашки растут с «Размером шрифта»
          decoration: BoxDecoration(
            color: isSel ? pal.surfaceHigh : null,
            border: Border.all(color: pal.divider, width: 0.5),
          ),
          child: Opacity(
            opacity: d.month == month ? 1 : 0.4,
            child: Column(children: [
              Padding(padding: const EdgeInsets.symmetric(vertical: 2), child: _DayNum(d, d == app.today)),
              for (final t in l.take(l.length > max ? max - 1 : max))
                SizedBox(height: MediaQuery.textScalerOf(context).scale(16), child: IgnorePointer(child: _Block(app, t, compact: true))),
              if (l.length > max)
                Text('+${l.length - max + 1}', style: Ty.caption.copyWith(color: context.accent, fontSize: 11)),
            ]),
          ),
        ),
      ),
    );
  }
}
