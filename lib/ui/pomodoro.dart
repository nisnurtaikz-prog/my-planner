import 'dart:io' show Platform;
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../app_state.dart';
import '../core/dates.dart' show ruMonthsShort, ruWeekdaysShort;
import '../core/model.dart' show nowMs;
import '../core/pomodoro.dart';
import 'tokens.dart';
import '../core/i18n.dart';

const _presets = [5, 10, 15, 20, 25, 30, 45, 60];

/// Открыть таймер; с [taskId] — таймер этой задачи (wiki: «Таймер внутри задачи»).
Future<void> openPomodoro(BuildContext context, AppState app, {String? taskId}) {
  if (taskId != null) app.pomo.setTask(taskId);
  return Navigator.of(context).push(MaterialPageRoute(builder: (_) => PomodoroScreen(app)));
}

/// Экран таймера (pomodoro__selectinterval, pomodoro__timerinsidetask3): Помодоро | Секундомер.
// Плавающее окно поверх приложений — отдельный пункт #42 (⛔).
class PomodoroScreen extends StatefulWidget {
  const PomodoroScreen(this.app, {super.key});
  final AppState app;
  @override
  State<PomodoroScreen> createState() => _PomodoroScreenState();
}

class _PomodoroScreenState extends State<PomodoroScreen> {
  AppState get app => widget.app;
  late bool watchTab = app.pomo.watch.running && !app.pomo.state.running;
  late Future<List<Map<String, Object?>>> _sessions = app.repo.timerSessions();

  @override
  void initState() {
    super.initState();
    app.pomo.sessionsChanged.addListener(_reload);
  }

  void _reload() => setState(() => _sessions = app.repo.timerSessions());

  @override
  void dispose() {
    app.pomo.sessionsChanged.removeListener(_reload);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    Widget tab(String t, bool on, VoidCallback tap) => InkWell(
          onTap: tap,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 6),
            margin: const EdgeInsets.only(right: 18),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: on ? pomodoroColor : Colors.transparent, width: 3))),
            child: Text(t, style: Ty.title.copyWith(color: on ? pal.text : pal.textSecondary)),
          ),
        );
    return Scaffold(
      appBar: AppBar(
        backgroundColor: pal.bg,
        surfaceTintColor: Colors.transparent,
        titleSpacing: 0,
        title: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            tab(tr('Помодоро'), !watchTab, () => setState(() => watchTab = false)),
            tab(tr('Секундомер'), watchTab, () => setState(() => watchTab = true)),
          ]),
        ),
        actions: [
          if (Platform.isAndroid)
            IconButton(tooltip: tr('Плавающий таймер'), icon: const Icon(LucideIcons.pictureInPicture2), onPressed: _float),
          IconButton(
            tooltip: tr('Статистика'),
            icon: const Icon(LucideIcons.chartColumn),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => PomodoroStatsScreen(app))),
          ),
        ],
      ),
      body: SafeArea(child: ListenableBuilder(listenable: app.pomo, builder: (c, _) => _body(c))),
    );
  }

  /// wiki: при первом запуске приложение предлагает разрешить работу поверх других приложений.
  Future<void> _float() async {
    if (await app.pomo.showFloat(watchTab: watchTab) || !mounted) return;
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr('Плавающий таймер')),
        content: Text(tr('Разрешите приложению работать поверх других приложений, затем снова нажмите кнопку таймера.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Отмена'))),
          TextButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('В настройки'))),
        ],
      ),
    );
    if (go == true) await app.pomo.requestFloatPermission();
  }

  Widget _body(BuildContext context) {
    final pal = context.pal;
    final p = app.pomo;
    final now = nowMs();
    final s = p.state, w = p.watch;
    final cfg = p.cfg;
    final task = p.taskId == null ? null : app.store.task(p.taskId!);
    final color = watchTab || s.isWork ? pomodoroColor : pomodoroBreakColor;
    final running = watchTab ? w.running : s.running;
    final total = cfg.ms(s.phase);
    final fraction = watchTab ? (w.elapsed(now) % 60000) / 60000 : 1 - s.left(now) / total;
    final started = watchTab ? w.elapsed(now) > 0 : s.running || s.left(now) < total;

    return Column(children: [
      if (task != null)
        Container(
          margin: const EdgeInsets.fromLTRB(8, 8, 8, 0),
          decoration: BoxDecoration(color: pal.surfaceHigh, borderRadius: BorderRadius.circular(Sz.cardR)),
          child: Row(children: [
            const SizedBox(width: Sz.touch),
            Expanded(
              child: Text(task.title, textAlign: TextAlign.center, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: Ty.button.copyWith(color: pal.text)),
            ),
            IconButton(tooltip: tr('Таймер без задачи'), icon: const Icon(LucideIcons.x), onPressed: () => p.setTask(null)),
          ]),
        ),
      if (!watchTab && !started)
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 20, 8, 0),
          child: Row(children: [
            for (final m in {..._presets, cfg.workMin}.toList()..sort())
              Expanded(child: _Preset(m, selected: m == cfg.workMin, onTap: () => p.preset(m))),
          ]),
        ),
      Expanded(
        child: Center(
          child: LayoutBuilder(builder: (c, box) {
            final side = min(min(box.maxWidth - 64, box.maxHeight - 16), 340.0);
            return SizedBox.square(
              dimension: side,
              child: CustomPaint(
                painter: _Ring(color, fraction.clamp(0.0, 1.0), started),
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Semantics(
                    liveRegion: false,
                    label: watchTab ? tr('Прошло') : (s.isWork ? tr('Работа, осталось') : tr('Перерыв, осталось')),
                    child: FittedBox(
                      child: Text(
                        watchTab ? fmtClock(w.elapsed(now), up: false) : fmtClock(s.left(now)),
                        style: const TextStyle(fontFamily: 'Inter', fontSize: 64, fontWeight: FontWeight.w500)
                            .copyWith(color: color, fontFeatures: const [FontFeature.tabularFigures()]),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (task != null) _taskStats(context, task.id) else if (!watchTab) _cycleDots(s, cfg, color),
                ]),
              ),
            );
          }),
        ),
      ),
      if (started)
        TextButton.icon(
          onPressed: watchTab ? p.watchReset : p.stop,
          icon: Icon(LucideIcons.circleStop, color: pal.textSecondary),
          label: Text(watchTab ? tr('Остановить') : (s.isWork ? tr('Остановить таймер') : tr('Пропустить перерыв')),
              style: Ty.button.copyWith(color: pal.textSecondary)),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
        child: Row(children: [
          SizedBox(
            width: Sz.touch,
            child: watchTab
                ? null
                : IconButton(tooltip: tr('Настройки Помодоро'), icon: const Icon(LucideIcons.settings), onPressed: () => showPomodoroSettings(context, app)),
          ),
          const Spacer(),
          Semantics(
            button: true,
            label: running ? tr('Пауза') : tr('Запустить'),
            child: InkResponse(
              onTap: watchTab ? p.watchToggle : p.toggle,
              radius: 40,
              child: Container(
                width: 52, // референс: ~48 pt, обводка тоньше
                height: 52,
                decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: color, width: 2.5)),
                child: Icon(running ? LucideIcons.pause : LucideIcons.play, color: color, size: 24),
              ),
            ),
          ),
          const Spacer(),
          IconButton(tooltip: tr('Сбросить этот таймер'), icon: const Icon(LucideIcons.rotateCcw), onPressed: watchTab ? p.watchReset : p.reset),
        ]),
      ),
    ]);
  }

  /// Кружки серии до длинного перерыва.
  Widget _cycleDots(PomoState s, PomoConfig cfg, Color color) {
    final every = cfg.longEvery;
    final filled = s.phase == PomoPhase.longBreak ? every : s.done % every;
    return Semantics(
      label: tr('Завершено {0} из {1}', [filled, every]),
      child: Wrap(spacing: 10, children: [
        for (var i = 0; i < min(every, 12); i++)
          Container(
            width: 14,
            height: 14,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: i < filled ? color : null,
              border: Border.all(color: color, width: 2),
            ),
          ),
      ]),
    );
  }

  /// «1 ● 6 мин»: завершённые помидорки и всё время по задаче (статистика задачи не сбрасывается).
  Widget _taskStats(BuildContext context, String taskId) => FutureBuilder(
        future: _sessions,
        builder: (c, snap) {
          final t = sumSessions(snap.data ?? const [], taskId: taskId);
          return Row(mainAxisSize: MainAxisSize.min, children: [
            Text('${t.pomos}', style: Ty.button.copyWith(color: context.pal.text)),
            const Padding(padding: EdgeInsets.symmetric(horizontal: 8), child: Icon(Icons.circle, size: 10, color: pomodoroColor)),
            Text(fmtDuration(t.sec), style: Ty.button.copyWith(color: context.pal.text)),
          ]);
        },
      );
}

/// Таймер в разделах (Настройки → Помодоро → «Выводить таймер в разделах»): полоска над нижней панелью,
/// пока помодоро или секундомер начат. Тап — экран таймера, кнопка — пауза/продолжить.
class PomodoroMiniBar extends StatelessWidget {
  const PomodoroMiniBar(this.app, {super.key});
  final AppState app;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app, app.pomo]),
        builder: (context, _) {
          final p = app.pomo, s = p.state, w = p.watch, now = nowMs();
          final pomoStarted = s.running || s.left(now) < p.cfg.ms(s.phase);
          final watch = !pomoStarted && (w.running || w.elapsed(now) > 0);
          if (!app.store.flag('pomoInSections', true) || !(pomoStarted || watch)) return const SizedBox.shrink();
          final running = watch ? w.running : s.running;
          final color = watch || s.isWork ? pomodoroColor : pomodoroBreakColor;
          final title = app.store.task(p.taskId ?? '')?.title ?? (watch ? tr('Секундомер') : (s.isWork ? tr('Помодоро') : tr('Перерыв')));
          final pal = context.pal;
          return Material(
            color: pal.surfaceHigh,
            child: InkWell(
              onTap: () => openPomodoro(context, app),
              child: SizedBox(
                height: 44,
                child: Row(children: [
                  const SizedBox(width: Sz.titleX),
                  Icon(watch ? LucideIcons.timer : LucideIcons.clock, size: 18, color: color),
                  const SizedBox(width: 10),
                  Text(watch ? fmtClock(w.elapsed(now), up: false) : fmtClock(s.left(now)),
                      style: Ty.button.copyWith(color: color, fontFeatures: const [FontFeature.tabularFigures()])),
                  const SizedBox(width: 12),
                  Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: Ty.body.copyWith(color: pal.text))),
                  IconButton(
                    tooltip: running ? tr('Пауза') : tr('Запустить'),
                    icon: Icon(running ? LucideIcons.pause : LucideIcons.play, color: color),
                    onPressed: watch ? p.watchToggle : p.toggle,
                  ),
                ]),
              ),
            ),
          );
        },
      );
}

class _Preset extends StatelessWidget {
  const _Preset(this.min, {required this.selected, required this.onTap});
  final int min;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = selected ? pomodoroColor : context.pal.textSecondary;
    return Semantics(
      button: true,
      selected: selected,
      label: tr('{0} минут', [min]),
      child: InkResponse(
        onTap: onTap,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          // как на референсе: кружок растёт с длиной интервала (5 мин — 12, 60 мин — 30)
          SizedBox(
            height: 30,
            child: Center(
              child: Container(
                width: 12 + 18 * ((min.clamp(5, 60) - 5) / 55),
                height: 12 + 18 * ((min.clamp(5, 60) - 5) / 55),
                decoration: BoxDecoration(shape: BoxShape.circle, color: selected ? pomodoroColor : null, border: Border.all(color: c, width: 1.5)),
                child: selected ? const FittedBox(child: Padding(padding: EdgeInsets.all(4), child: Icon(LucideIcons.check, color: Colors.white))) : null,
              ),
            ),
          ),
          const SizedBox(height: 8),
          ExcludeSemantics(child: Text('$min', style: Ty.button.copyWith(color: c))),
        ]),
      ),
    );
  }
}

/// Кольцо из 120 делений; сплошная дуга — прошедшая часть.
class _Ring extends CustomPainter {
  _Ring(this.color, this.fraction, this.started);
  final Color color;
  final double fraction;
  final bool started;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2;
    final tick = Paint()
      ..color = color.withValues(alpha: 0.75)
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 120; i++) {
      final a = i * 2 * pi / 120 - pi / 2;
      final d = Offset(cos(a), sin(a));
      canvas.drawLine(c + d * (r - 10), c + d * r, tick);
    }
    if (started && fraction > 0) {
      canvas.drawArc(
        Rect.fromCircle(center: c, radius: r - 5),
        -pi / 2,
        fraction * 2 * pi,
        false,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 8
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  @override
  bool shouldRepaint(_Ring o) => o.color != color || o.fraction != fraction || o.started != started;
}

String fmtDuration(int sec) {
  final h = sec ~/ 3600, m = sec % 3600 ~/ 60;
  return h > 0 ? tr('{0} ч {1} мин', [h, m]) : tr('{0} мин', [m]);
}

// ---------------- настройки ----------------

/// Настройки Помодоро (pomodoro__changeinterval1): шестерёнка таймера и Настройки → Помодоро.
Future<void> showPomodoroSettings(BuildContext context, AppState app) => showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (c) => ListenableBuilder(
        listenable: app,
        builder: (c, _) {
          final cfg = app.pomo.cfg;
          Widget num(String key, String title, int v) => ListTile(
                title: Text(title),
                trailing: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  decoration: BoxDecoration(color: c.pal.surfaceHigh, borderRadius: BorderRadius.circular(8)),
                  child: Text('$v', style: Ty.button),
                ),
                onTap: () async {
                  final n = await _askNumber(c, title, v);
                  if (n == null || n == v) return;
                  await app.setSetting(key, '$n');
                  app.pomo.configChanged();
                },
              );
          return ListView(shrinkWrap: true, children: [
            Padding(padding: const EdgeInsets.all(16), child: Text(tr('Помодоро'), style: Ty.sheetTitle)),
            num('pomoWork', tr('Период работы, мин'), cfg.workMin),
            num('pomoShort', tr('Короткий перерыв, мин'), cfg.shortMin),
            num('pomoLong', tr('Длинный перерыв, мин'), cfg.longMin),
            num('pomoEvery', tr('Длинный перерыв каждые, помодоро'), cfg.longEvery),
            SwitchListTile(
              title: Text(tr('Автоматически начинать следующий период')),
              value: cfg.autoNext,
              onChanged: (v) async {
                await app.setSetting('pomoAuto', v ? '1' : '0');
                app.pomo.configChanged();
              },
            ),
            SwitchListTile(
              title: Text(tr('Выводить таймер в разделах')),
              subtitle: Text(tr('Если таймер включён, он будет выводиться во всех разделах приложения')),
              value: app.store.flag('pomoInSections', true),
              onChanged: (v) => app.setSetting('pomoInSections', v ? '1' : '0'),
            ),
            if (Platform.isAndroid)
              SwitchListTile(
                title: Text(tr('Плавающий таймер по умолчанию')),
                subtitle: Text(tr('Окошко таймера поверх приложений появляется при каждом запуске')),
                value: app.store.flag('pomoFloat', false),
                onChanged: (v) => app.setSetting('pomoFloat', v ? '1' : '0'),
              ),
            SwitchListTile(
              title: Text(tr('Не выключать экран во время работы таймера')),
              value: app.store.flag('pomoKeepOn', false),
              onChanged: (v) async {
                await app.setSetting('pomoKeepOn', v ? '1' : '0');
                app.pomo.keepScreen();
              },
            ),
            ListTile(
              title: Text(tr('Статистика Помодоро')),
              trailing: const Icon(LucideIcons.chevronRight),
              onTap: () => Navigator.of(c).push(MaterialPageRoute(builder: (_) => PomodoroStatsScreen(app))),
            ),
            const SizedBox(height: 12),
          ]);
        },
      ),
    );

Future<int?> _askNumber(BuildContext context, String title, int v) {
  final ctl = TextEditingController(text: '$v');
  return showDialog<int>(
    context: context,
    builder: (c) {
      void ok() => Navigator.pop(c, int.tryParse(ctl.text)?.clamp(1, 600));
      return AlertDialog(
        title: Text(title),
        content: TextField(controller: ctl, autofocus: true, keyboardType: TextInputType.number, onSubmitted: (_) => ok()),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: Text(tr('Отменить'))),
          TextButton(onPressed: ok, child: Text(tr('Готово'))),
        ],
      );
    },
  );
}

// ---------------- статистика ----------------

/// Переход из «Детализации» в проект: задаёт оболочка (Shell), чтобы не тянуть её сюда.
void Function(String projectId)? pomoOpenProject;

/// «Помодоро и время» (wiki statistika-pomodoro): карточки Сегодня ⇄ За всё время, график помидорок
/// Неделя/Месяц (⋮ — линия часов), «Время на задачи»: период, фильтр по проектам и тегам, Дни/Часы, детализация.
class PomodoroStatsScreen extends StatefulWidget {
  const PomodoroStatsScreen(this.app, {super.key});
  final AppState app;
  @override
  State<PomodoroStatsScreen> createState() => _PomodoroStatsScreenState();
}

class _PomodoroStatsScreenState extends State<PomodoroStatsScreen> {
  AppState get app => widget.app;
  bool allTime = false;
  bool pomoMonth = false;
  late bool hoursLine = app.store.flag('pomoStatsLine', false);
  StatPeriod period = StatPeriod.week;
  DateTimeRange? custom;
  bool byHour = false;
  final projects = <String>{}, tags = <String>{};
  late final _rows = app.repo.timerSessions();

  (DateTime, DateTime) get _range {
    if (period == StatPeriod.custom && custom != null) {
      final e = custom!.end;
      return (custom!.start, DateTime(e.year, e.month, e.day + 1));
    }
    return periodRange(period, DateTime.now());
  }

  /// Фильтр применяется к таймерам задач выбранных проектов/тегов (wiki), общий таймер отпадает.
  bool _pass(Map<String, Object?> r) {
    if (projects.isEmpty && tags.isEmpty) return true;
    final t = app.store.task(r['task_id'] as String? ?? '');
    if (t == null) return false;
    return projects.contains(t.projectId) || app.store.tagsOf(t.id).any((g) => tags.contains(g.id));
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return Scaffold(
      appBar: AppBar(title: Text(tr('Помодоро и время'), style: Ty.title.copyWith(color: pal.text))),
      body: FutureBuilder(
        future: _rows,
        builder: (c, snap) {
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final rows = snap.data!;
          final d = DateTime.now();
          final today = DateTime(d.year, d.month, d.day);
          final sum = allTime ? sumSessions(rows) : sumSessions(rows, since: today.millisecondsSinceEpoch);
          return ListView(padding: const EdgeInsets.all(16), children: [
            Row(children: [
              Expanded(child: _Card(pomodoroColor, '${sum.pomos}', allTime ? tr('Всего помодоро') : tr('Сегодня помодоро'), _flip)),
              const SizedBox(width: 12),
              Expanded(child: _Card(focusTimeColor, fmtDuration(sum.sec), allTime ? tr('Всего в фокусе') : tr('Сегодня в фокусе'), _flip)),
            ]),
            const SizedBox(height: 16),
            _pomoBlock(context, rows, today),
            const SizedBox(height: 16),
            _timeBlock(context, rows),
          ]);
        },
      ),
    );
  }

  void _flip() => setState(() => allTime = !allTime);

  Widget _block(BuildContext context, List<Widget> children) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: context.pal.surface, borderRadius: BorderRadius.circular(Sz.cardR)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
      );

  Widget _pomoBlock(BuildContext context, List<Map<String, Object?>> rows, DateTime today) {
    final n = pomoMonth ? 30 : 7;
    final days = [for (var i = n - 1; i >= 0; i--) DateTime(today.year, today.month, today.day - i)];
    final pomos = pomosByDay(rows, days);
    final secs = sumBuckets(rows, days, DateTime(today.year, today.month, today.day + 1));
    return _block(context, [
      Row(children: [
        Expanded(child: Text(tr('Помодоро'), style: Ty.sheetTitle.copyWith(color: context.pal.text))),
        PopupMenuButton<String>(
          icon: const Icon(LucideIcons.ellipsisVertical),
          onSelected: (_) {
            setState(() => hoursLine = !hoursLine);
            app.setSetting('pomoStatsLine', hoursLine ? '1' : '0');
          },
          itemBuilder: (_) => [PopupMenuItem(value: 'line', child: Text(hoursLine ? tr('Скрыть время работы') : tr('Показать время работы')))],
        ),
      ]),
      _BarChart(
        values: [for (final p in pomos) p.toDouble()],
        labels: [for (final d in days) '${tr(ruWeekdaysShort[d.weekday - 1])}\n${_dm(d)}'],
        valueText: (i) => '${pomos[i]}',
        semantic: (i) => tr('{0}: помидорок {1}{2}', [_dm(days[i]), pomos[i], hoursLine ? ', ${_h(secs[i])}' : '']),
        color: pomodoroColor,
        showValues: true,
        line: hoursLine ? [for (final s in secs) s / 3600] : null,
        lineText: (i) => _h(secs[i]),
      ),
      const SizedBox(height: 12),
      SegmentedButton<bool>(
        segments: [ButtonSegment(value: false, label: Text(tr('Неделя'))), ButtonSegment(value: true, label: Text(tr('Месяц')))],
        selected: {pomoMonth},
        showSelectedIcon: false,
        onSelectionChanged: (v) => setState(() => pomoMonth = v.first),
      ),
    ]);
  }

  Widget _timeBlock(BuildContext context, List<Map<String, Object?>> all) {
    final pal = context.pal;
    final (from, to) = _range;
    final lo = from.millisecondsSinceEpoch, hi = to.millisecondsSinceEpoch;
    final rows = [for (final r in all) if ((r['started_at'] as int) >= lo && (r['started_at'] as int) < hi && _pass(r)) r];
    final starts = bucketStarts(from, to);
    final secs = sumBuckets(rows, starts, to, byHour: byHour);
    final days = to.difference(from).inDays;
    final step = days <= 31 ? 'd' : (days <= 100 ? 'w' : 'm');
    String label(int i) => byHour
        ? '$i'
        : switch (step) {
            'd' => '${tr(ruWeekdaysShort[starts[i].weekday - 1])}\n${_dm(starts[i])}',
            'w' => _dm(starts[i]),
            _ => '${tr(ruMonthsShort[starts[i].month - 1])}\n${starts[i].year % 100}',
          };
    return _block(context, [
      Text(tr('Время на задачи'), style: Ty.sheetTitle.copyWith(color: pal.text)),
      const SizedBox(height: 12),
      Row(children: [
        Expanded(
          child: Material(
            color: pal.surfaceHigh,
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => _pickPeriod(context),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                child: Text.rich(TextSpan(children: [
                  TextSpan(text: '${_periodNames[period]}  ', style: Ty.body.copyWith(color: pal.text)),
                  TextSpan(text: _rangeText(from, to), style: Ty.body.copyWith(color: pal.textSecondary)),
                ])),
              ),
            ),
          ),
        ),
        IconButton(
          tooltip: tr('Фильтр'),
          onPressed: () => _pickFilter(context),
          icon: Badge(
            isLabelVisible: projects.length + tags.length > 0,
            label: Text('${projects.length + tags.length}'),
            child: Icon(LucideIcons.listFilter, color: context.accent),
          ),
        ),
      ]),
      if (projects.isNotEmpty || tags.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Wrap(spacing: 6, runSpacing: 6, children: [
            for (final id in projects)
              InputChip(
                label: Text(app.store.project(id)?.title ?? '—'),
                onDeleted: () => setState(() => projects.remove(id)),
              ),
            for (final id in tags)
              InputChip(
                label: Text('#${app.store.tag(id)?.title ?? '—'}'),
                onDeleted: () => setState(() => tags.remove(id)),
              ),
          ]),
        ),
      const SizedBox(height: 8),
      _BarChart(
        values: [for (final s in secs) s / 3600],
        labels: [for (var i = 0; i < secs.length; i++) label(i)],
        valueText: (i) => _h(secs[i]),
        semantic: (i) => '${byHour ? tr('{0} ч', [i]) : label(i).replaceAll('\n', ' ')}: ${_h(secs[i])}',
        color: focusTimeColor,
        // Неделя и месяц — часы под столбцами; квартал и год — только по нажатию (wiki).
        showValues: byHour || step == 'd',
        toEnd: !byHour, // часы — с 0 ч, дни — к свежим
      ),
      const SizedBox(height: 12),
      SegmentedButton<bool>(
        segments: [ButtonSegment(value: false, label: Text(tr('Дни'))), ButtonSegment(value: true, label: Text(tr('Часы')))],
        selected: {byHour},
        showSelectedIcon: false,
        onSelectionChanged: (v) => setState(() => byHour = v.first),
      ),
      _details(context, rows),
    ]);
  }

  /// «Детализация»: время по проектам и тегам, общий таймер, удалённые записи.
  Widget _details(BuildContext context, List<Map<String, Object?>> rows) {
    final pal = context.pal;
    final byProject = <String?, int>{}, byTag = <String, int>{};
    var general = 0, deleted = 0, noProject = 0;
    for (final r in rows) {
      final sec = r['duration_sec'] as int;
      final id = r['task_id'] as String?;
      final t = id == null ? null : app.store.task(id);
      if (id == null) {
        general += sec;
      } else if (t == null) {
        deleted += sec;
      } else {
        if (t.projectId == null) {
          noProject += sec;
        } else {
          byProject.update(t.projectId, (v) => v + sec, ifAbsent: () => sec);
        }
        for (final g in app.store.tagsOf(t.id)) {
          byTag.update(g.id, (v) => v + sec, ifAbsent: () => sec);
        }
      }
    }
    Widget row(Widget lead, String title, int sec, {VoidCallback? onTap}) => ListTile(
          contentPadding: EdgeInsets.zero,
          leading: lead,
          title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: Text(fmtDuration(sec), style: Ty.body.copyWith(color: pal.textSecondary)),
          onTap: onTap,
        );
    final projectsSorted = byProject.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final tagsSorted = byTag.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final empty = rows.isEmpty;
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: EdgeInsets.zero,
        title: Text(tr('Детализация'), style: Ty.button.copyWith(color: pal.text)),
        children: [
          if (empty) Padding(padding: const EdgeInsets.all(8), child: Text(tr('За этот период пусто'), style: Ty.body.copyWith(color: pal.textSecondary))),
          for (final e in projectsSorted)
            row(const Icon(LucideIcons.folder), app.store.project(e.key)?.title ?? tr('Проект удалён'), e.value, onTap: () {
              Navigator.of(context).popUntil((r) => r.isFirst);
              pomoOpenProject?.call(e.key!);
            }),
          if (noProject > 0) row(const Icon(LucideIcons.inbox), tr('Без проекта'), noProject),
          for (final e in tagsSorted) row(const Icon(LucideIcons.hash), app.store.tag(e.key)?.title ?? '—', e.value),
          if (general > 0) row(const Icon(LucideIcons.timer), tr('Общий таймер'), general),
          if (deleted > 0)
            row(const Icon(LucideIcons.trash2), tr('Удалённые записи'), deleted,
                onTap: () => ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(tr('Задачи удалены навсегда, их просмотр недоступен'))))),
        ],
      ),
    );
  }

  static Map<StatPeriod, String> get _periodNames => {
    StatPeriod.today: tr('Сегодня'),
    StatPeriod.yesterday: tr('Вчера'),
    StatPeriod.week: tr('Неделя'),
    StatPeriod.month: tr('Месяц'),
    StatPeriod.quarter: tr('Квартал'),
    StatPeriod.year: tr('Год'),
    StatPeriod.custom: tr('Период'),
  };

  /// «23–29 авг», «30 июл–29 авг», «29 авг 2024–29 авг 2025»; [to] — исключительно.
  static String _rangeText(DateTime from, DateTime to) {
    final last = DateTime(to.year, to.month, to.day - 1);
    String dm(DateTime d, {bool year = false}) => '${d.day} ${tr(ruMonthsShort[d.month - 1])}${year ? ' ${d.year}' : ''}';
    if (last == from) return dm(from);
    final y = from.year != last.year;
    if (!y && from.month == last.month) return '${from.day}–${dm(last)}';
    return '${dm(from, year: y)}–${dm(last, year: y)}';
  }

  Future<void> _pickPeriod(BuildContext context) async {
    final r = await showModalBottomSheet<StatPeriod>(
      context: context,
      useSafeArea: true,
      builder: (c) => RadioGroup<StatPeriod>(
        groupValue: period,
        onChanged: (v) => Navigator.pop(c, v),
        child: ListView(shrinkWrap: true, children: [
          Padding(padding: const EdgeInsets.all(16), child: Text(tr('Период'), textAlign: TextAlign.center, style: Ty.sheetTitle)),
          for (final p in StatPeriod.values.where((p) => p != StatPeriod.custom))
            RadioListTile<StatPeriod>(
              value: p,
              controlAffinity: ListTileControlAffinity.trailing,
              title: Text.rich(TextSpan(children: [
                TextSpan(text: '${_periodNames[p]}  '),
                TextSpan(
                    text: _rangeText(periodRange(p, DateTime.now()).$1, periodRange(p, DateTime.now()).$2),
                    style: TextStyle(color: c.pal.textSecondary)),
              ])),
            ),
          ListTile(
            title: Text(tr('Другой период')),
            trailing: const Icon(LucideIcons.chevronRight),
            onTap: () => Navigator.pop(c, StatPeriod.custom),
          ),
          const SizedBox(height: 12),
        ]),
      ),
    );
    if (r == null || !context.mounted) return;
    if (r != StatPeriod.custom) return setState(() => period = r);
    final now = DateTime.now();
    final range = await showDateRangePicker(
      context: context,
      helpText: tr('Другой период'),
      firstDate: DateTime(now.year - 10),
      lastDate: now,
      initialDateRange: custom,
    );
    if (range == null || !context.mounted) return;
    var start = range.start;
    final maxStart = DateTime(range.end.year - 1, range.end.month, range.end.day);
    if (start.isBefore(maxStart)) {
      start = maxStart; // wiki: диапазон до 1 года
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Период — не больше года'))));
    }
    setState(() {
      period = StatPeriod.custom;
      custom = DateTimeRange(start: start, end: range.end);
    });
  }

  Future<void> _pickFilter(BuildContext context) async {
    final ps = {...projects}, ts = {...tags};
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => Column(children: [
          Row(children: [
            IconButton(tooltip: tr('Закрыть'), icon: const Icon(LucideIcons.x), onPressed: () => Navigator.pop(c)),
            Expanded(child: Text(tr('Фильтр'), textAlign: TextAlign.center, style: Ty.sheetTitle)),
            TextButton(onPressed: () => set(() => ps..clear()..addAll(ts..clear())), child: Text(tr('Сбросить'))),
          ]),
          Expanded(
            child: ListView(children: [
              Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 4), child: Text(tr('Проекты'), style: Ty.button)),
              for (final p in app.store.activeProjects)
                CheckboxListTile(
                  value: ps.contains(p.id),
                  title: Text(p.title),
                  onChanged: (v) => set(() => v! ? ps.add(p.id) : ps.remove(p.id)),
                ),
              if (app.store.tags.isNotEmpty) Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 4), child: Text(tr('Теги'), style: Ty.button)),
              for (final g in app.store.tags)
                CheckboxListTile(
                  value: ts.contains(g.id),
                  title: Text('#${g.title}'),
                  onChanged: (v) => set(() => v! ? ts.add(g.id) : ts.remove(g.id)),
                ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: SizedBox(width: double.infinity, child: FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('Применить')))),
          ),
        ]),
      ),
    );
    if (ok != true) return;
    setState(() {
      projects..clear()..addAll(ps);
      tags..clear()..addAll(ts);
    });
  }

  static String _dm(DateTime d) => '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}';
  static String _h(int sec) => sec == 0 ? '0' : sec < 60 ? tr('<1м') : (sec < 3600 ? tr('{0}м', [(sec / 60).round()]) : tr('{0}ч', [(sec / 3600).toStringAsFixed(1)]));
}

/// Столбики с подписями; [showValues] — числа над всеми, иначе — над выбранным (тап/удержание).
/// Не влезают — прокрутка вбок, к концу (свежие дни справа). [line] — линия поверх (часы работы).
class _BarChart extends StatefulWidget {
  const _BarChart({
    required this.values,
    required this.labels,
    required this.valueText,
    required this.semantic,
    required this.color,
    required this.showValues,
    this.line,
    this.lineText,
    this.toEnd = true,
  });
  final List<double> values;
  final List<String> labels;
  final String Function(int) valueText, semantic;
  final Color color;
  final bool showValues;
  final List<double>? line;
  final String Function(int)? lineText;
  final bool toEnd;
  @override
  State<_BarChart> createState() => _BarChartState();
}

class _BarChartState extends State<_BarChart> {
  int? selected;
  static const _h = 140.0;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final v = widget.values;
    final top = v.fold(0.0, max);
    final line = widget.line;
    final lineTop = line == null ? 0.0 : line.fold(0.0, max);
    return LayoutBuilder(builder: (c, box) {
      final slot = max(box.maxWidth / max(1, v.length), 40.0);
      final chart = SizedBox(
        width: slot * v.length,
        child: Stack(children: [
          Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            for (var i = 0; i < v.length; i++)
              SizedBox(
                width: slot,
                child: Semantics(
                  button: true,
                  label: widget.semantic(i),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => setState(() => selected = selected == i ? null : i),
                    onLongPress: () => setState(() => selected = i),
                    child: ExcludeSemantics(
                      child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                        SizedBox(
                          height: 18,
                          child: widget.showValues || selected == i
                              ? FittedBox(
                                  child: Text(widget.valueText(i),
                                      style: Ty.caption.copyWith(color: selected == i ? pal.text : widget.color, fontWeight: FontWeight.w600)))
                              : null,
                        ),
                        Container(
                          height: top == 0 ? 2 : 2 + (_h - 2) * v[i] / top,
                          margin: const EdgeInsets.symmetric(horizontal: 4),
                          decoration: BoxDecoration(
                            color: widget.color.withValues(alpha: selected == null || selected == i ? 0.9 : 0.35),
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                        const SizedBox(height: 6),
                        SizedBox(
                          height: 30,
                          child: FittedBox(
                            child: Text(widget.labels[i], textAlign: TextAlign.center, style: Ty.caption.copyWith(color: pal.textSecondary)),
                          ),
                        ),
                      ]),
                    ),
                  ),
                ),
              ),
          ]),
          if (line != null && lineTop > 0)
            Positioned(
              left: 0,
              right: 0,
              top: 18,
              height: _h,
              child: IgnorePointer(child: CustomPaint(painter: _Line(line, lineTop, slot, focusTimeColor))),
            ),
        ]),
      );
      return SingleChildScrollView(key: ValueKey(widget.toEnd), scrollDirection: Axis.horizontal, reverse: widget.toEnd, child: chart);
    });
  }
}

class _Line extends CustomPainter {
  _Line(this.values, this.top, this.slot, this.color);
  final List<double> values;
  final double top, slot;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final pts = [for (var i = 0; i < values.length; i++) Offset(slot * (i + 0.5), size.height * (1 - values[i] / top))];
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2.5
      ..style = PaintingStyle.stroke;
    canvas.drawPath(Path()..addPolygon(pts, false), paint);
    for (final p in pts) {
      canvas.drawCircle(p, 4, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_Line o) => o.values != values || o.top != top || o.slot != slot;
}

class _Card extends StatelessWidget {
  const _Card(this.color, this.value, this.label, this.onTap);
  final Color color;
  final String value, label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
        color: color,
        borderRadius: BorderRadius.circular(Sz.cardR),
        child: InkWell(
          borderRadius: BorderRadius.circular(Sz.cardR),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(value, style: Ty.sheetTitle.copyWith(color: Colors.white)),
              const SizedBox(height: 4),
              Text(label, style: Ty.caption.copyWith(color: Colors.white)),
            ]),
          ),
        ),
      );
}
