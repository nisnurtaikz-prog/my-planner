import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../app_state.dart';
import '../core/dates.dart';
import '../core/model.dart';
import '../core/selectors.dart' as sel;
import '../core/task_sort.dart';
import 'project_filter.dart';
import 'selection.dart';
import 'task_row.dart';
import 'tokens.dart';
import 'web_calendars.dart';
import '../core/i18n.dart';

/// wiki plans: на телефоне по умолчанию — вкладки по дням; значок в шапке переключает на вид по секциям.
bool plansTabs(AppState app) => app.store.setting('plansView', 'tabs') != 'sections';

// shortcut: свёрнутые секции помнятся до перезапуска — ключи-даты каждый день сдвигаются, хранить в настройках незачем.
final _collapsed = <LocalDate>{};

int Function(Task, Task) _cmp(AppState app) => taskComparator(listSort(app, 'plans'), app.today);

List<Task> _dayTasks(AppState app, LocalDate day) => sel.plansForDay(app.view, day)..sort(_cmp(app));

List<sel.PlanSection> _sections(AppState app) {
  final cmp = _cmp(app);
  return [
    for (final p in sel.planSections(app.view, app.today))
      // Дни показываем и пустыми — в них можно перетащить задачу; месяцы и год — только непустые.
      if (p.isDay || p.tasks.isNotEmpty) p..tasks.sort(cmp),
  ];
}

/// Задачи Планов в порядке показа (для «Выбрать все»).
List<Task> plansVisible(AppState app, LocalDate day) => plansTabs(app)
    ? _dayTasks(app, day)
    : [for (final p in _sections(app)) if (!_collapsed.contains(p.from)) ...p.tasks];

class PlansView extends StatelessWidget {
  const PlansView(this.app, {super.key, required this.day, required this.onDay});
  final AppState app;
  final LocalDate day; // выбранная вкладка; «+» создаёт задачу на неё
  final ValueChanged<LocalDate> onDay;

  @override
  Widget build(BuildContext context) => plansTabs(app) ? _Tabs(app, day: day, onDay: onDay) : _Sections(app);
}

/// Заголовок секции дня: «9  сегодня  ср», месяца: «Январь», года: «2027»; справа счётчик.
Widget _header(BuildContext context, AppState app, sel.PlanSection p, {bool? open, VoidCallback? onTap}) {
  final pal = context.pal;
  final d = p.from;
  final label = !p.isDay
      ? (p.to == null ? '${d.year}' : tr(ruMonthsNom[d.month - 1]))
      : (switch (app.today.daysUntil(d)) { 0 => tr('сегодня'), 1 => tr('завтра'), _ => null });
  return Material(
    color: pal.surface,
    child: InkWell(
      onTap: onTap,
      child: Semantics(
        button: onTap != null,
        expanded: open,
        child: Container(
          height: Sz.eveningH,
          padding: const EdgeInsets.fromLTRB(Sz.titleX, 0, 16, 0),
          child: Row(children: [
            if (p.isDay) ...[Text('${d.day}', style: Ty.section.copyWith(color: pal.text)), const SizedBox(width: 12)],
            if (label != null) ...[Text(label, style: Ty.section.copyWith(color: pal.text, fontWeight: FontWeight.w700)), const SizedBox(width: 12)],
            if (p.isDay) Text(tr(ruWeekdaysShort[d.weekday - 1]).toLowerCase(), style: Ty.section.copyWith(color: pal.text)),
            const Spacer(),
            if (p.tasks.isNotEmpty) Text('${p.tasks.length}', style: Ty.body.copyWith(color: pal.textSecondary)),
            if (open != null) ...[
              const SizedBox(width: 12),
              Icon(open ? LucideIcons.chevronDown : LucideIcons.chevronRight, color: pal.textSecondary),
            ],
          ]),
        ),
      ),
    ),
  );
}

Widget _taskRow(AppState app, Task t, {bool showDate = true, bool draggable = false}) => Column(
      key: ValueKey(t.id),
      mainAxisSize: MainAxisSize.min,
      children: [TaskRow(app, t, showDate: showDate, draggable: draggable), const Divider(indent: Sz.textX)],
    );

/// Вкладки по дням: неделя на экране, точка — есть задачи, свайп — другая неделя, тап по месяцу — календарь.
class _Tabs extends StatefulWidget {
  const _Tabs(this.app, {required this.day, required this.onDay});
  final AppState app;
  final LocalDate day;
  final ValueChanged<LocalDate> onDay;
  @override
  State<_Tabs> createState() => _TabsState();
}

class _TabsState extends State<_Tabs> {
  AppState get app => widget.app;
  LocalDate get _week0 => app.today.startOfWeek; // страница 0 — текущая неделя, назад не листается
  int _pageOf(LocalDate d) => _week0.daysUntil(d.startOfWeek) ~/ 7;
  late final _pages = PageController(initialPage: _pageOf(widget.day));
  late int _page = _pageOf(widget.day);

  @override
  void didUpdateWidget(_Tabs old) {
    super.didUpdateWidget(old);
    final p = _pageOf(widget.day);
    if (widget.day != old.day && p != _page && _pages.hasClients) _pages.jumpToPage(p);
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    final p = await showDatePicker(
      context: context,
      initialDate: DateTime(widget.day.year, widget.day.month, widget.day.day),
      firstDate: DateTime(app.today.year, app.today.month, app.today.day),
      lastDate: DateTime(app.today.year + 10),
    );
    if (p != null) widget.onDay(LocalDate.fromDateTime(p));
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final monday = _week0.addDays(_page * 7);
    // Месяц — выбранного дня, если он на этой неделе, иначе — четверга недели (у недели на стыке — месяц большинства дней).
    final shown = _pageOf(widget.day) == _page ? widget.day : monday.addDays(3);
    final tasks = _dayTasks(app, widget.day);
    return Column(children: [
      Align(
        alignment: Alignment.centerLeft,
        child: InkWell(
          onTap: _pick,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Sz.titleX, 8, 12, 8),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text('${tr(ruMonthsNom[shown.month - 1])} ${shown.year}', style: Ty.section.copyWith(color: pal.text)),
              const SizedBox(width: 8),
              Icon(LucideIcons.chevronDown, color: pal.textSecondary),
            ]),
          ),
        ),
      ),
      SizedBox(
        height: 72,
        child: PageView.builder(
          controller: _pages,
          onPageChanged: (p) => setState(() => _page = p),
          itemBuilder: (_, w) {
            final from = _week0.addDays(w * 7);
            final counts = sel.plansCounts(app.view, from, from.addDays(6));
            return Row(children: [for (var i = 0; i < 7; i++) Expanded(child: _dayTab(context, from.addDays(i), counts))]);
          },
        ),
      ),
      Expanded(
        child: ListView(
          padding: const EdgeInsets.only(bottom: 96),
          children: [
            _header(context, app, sel.PlanSection(widget.day, widget.day, tasks)),
            WebEventsBlock(app, widget.day, key: ValueKey('web:${widget.day}')),
            if (tasks.isEmpty)
              Padding(
                padding: const EdgeInsets.all(32),
                child: Text(tr('На этот день задач нет'), textAlign: TextAlign.center, style: Ty.body.copyWith(color: pal.textSecondary)),
              ),
            for (final t in tasks) _taskRow(app, t),
          ],
        ),
      ),
    ]);
  }

  Widget _dayTab(BuildContext context, LocalDate d, Map<LocalDate, int> counts) {
    final pal = context.pal;
    final past = d.isBefore(app.today);
    final picked = d == widget.day;
    final color = past ? pal.textSecondary : pal.text;
    return Semantics(
      selected: picked,
      button: !past,
      label: '${humanDate(d, app.today)}${(counts[d] ?? 0) > 0 ? tr(', есть задачи') : ''}',
      excludeSemantics: true,
      child: InkWell(
        onTap: past ? null : () => widget.onDay(d),
        child: Container(
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: picked ? context.accent : Colors.transparent, width: 3)),
          ),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Text(tr(ruWeekdaysShort[d.weekday - 1]), style: Ty.caption.copyWith(color: color)),
            const SizedBox(height: 4),
            Row(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const SizedBox(width: 8),
              Text('${d.day}', style: Ty.section.copyWith(color: color)),
              Container(
                width: 5,
                height: 5,
                margin: const EdgeInsets.only(left: 3),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: (counts[d] ?? 0) > 0 ? pal.textSecondary : Colors.transparent,
                ),
              ),
            ]),
          ]),
        ),
      ),
    );
  }
}

/// Вид по секциям: дни, месяцы до конца года, следующий год. Перетаскивание задачи в другую секцию меняет её дату.
/// shortcut: события веб-календарей (#61) здесь не показаны — только во вкладках по дням; добавить строками секций, если попросят.
class _Sections extends StatefulWidget {
  const _Sections(this.app);
  final AppState app;
  @override
  State<_Sections> createState() => _SectionsState();
}

typedef _Row = ({sel.PlanSection sec, Task? task});

class _SectionsState extends State<_Sections> {
  AppState get app => widget.app;
  Object? _store;
  late List<_Row> _rows;

  void _rebuild() {
    _store = app.store;
    _rows = [
      for (final p in _sections(app)) ...[
        (sec: p, task: null),
        if (!_collapsed.contains(p.from)) for (final t in p.tasks) (sec: p, task: t),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    // Пересчёт только при новом снимке: после перетаскивания держим свой порядок, пока БД не перечитана.
    if (!identical(_store, app.store)) _rebuild();
    final selection = SelectionScope.maybeOf(context);
    return ReorderableListView.builder(
      padding: const EdgeInsets.only(bottom: 96),
      buildDefaultDragHandles: false,
      itemCount: _rows.length,
      onReorderStart: (i) {
        HapticFeedback.mediumImpact();
        final t = _rows[i].task;
        if (t != null && selection != null && !selection.has(t.id)) selection.toggle(t.id);
      },
      onReorderItem: (from, to) {
        if (to == from) return; // отпустили на месте — остаётся выделение
        final row = _rows.removeAt(from);
        // Секция — по ближайшему заголовку выше; выше самого первого — тоже первая.
        final sec = _rows.take(to).lastWhere((r) => r.task == null, orElse: () => _rows.first).sec;
        _rows.insert(to, row);
        setState(() {});
        selection?.clear();
        final t = row.task!;
        final date = sec.dropDate(t.date);
        if (date == t.date) return;
        app.run((r) => r.saveTask(t.copy()
          ..moveTo(date)
          ..someday = false));
      },
      itemBuilder: (_, i) {
        final r = _rows[i];
        final t = r.task;
        return ReorderableDelayedDragStartListener(
          key: ValueKey(t?.id ?? 'h:${r.sec.from}'),
          index: i,
          enabled: t != null,
          child: t != null
              ? _taskRow(app, t, draggable: true)
              : _header(context, app, r.sec, open: !_collapsed.contains(r.sec.from), onTap: () {
                  if (!_collapsed.remove(r.sec.from)) _collapsed.add(r.sec.from);
                  setState(_rebuild);
                }),
        );
      },
    );
  }
}
