import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../app_state.dart';
import '../core/dates.dart';
import '../core/model.dart';
import '../core/selectors.dart';
import '../core/task_sort.dart';
import 'task_editor.dart' show askName;
import 'tokens.dart';
import '../core/i18n.dart';

/// Сортировка хранится в настройке `sort:<id проекта | имя раздела>` (wiki: выбранная сортировка остаётся), фильтр — нет.
TaskSort projectSort(AppState app, String projectId) => listSort(app, projectId);

/// wiki povtor-zadach: шаблоны серий видны в проекте; общая настройка «Скрыть шаблоны задач в проектах»
/// (`hideTemplates`), ⋮ проекта переопределяет её для одного проекта (`tpl:<id>`: 1 — показать, 0 — скрыть).
bool showTemplates(AppState app, String projectId) =>
    app.store.flag('tpl:$projectId', !app.store.flag('hideTemplates', false));

/// Пропущенные повторы в «Сегодня» собираются в одну карточку (по умолчанию), ⋮ → «Разгруппировать повторы».
bool groupRepeats(AppState app) => app.store.flag('groupRepeats', true);

/// Варианты и умолчание по разделам (wiki): во «Входящих» нет «по времени», в «Когда-нибудь» — ещё и умной;
/// в «Сегодня» и «Планах» по умолчанию — по времени (как было до выбора сортировки).
const _noTime = {TaskSort.time, TaskSort.timeRev};
List<TaskSort> sortOptions(String key) => switch (key) {
      'inbox' => [for (final k in TaskSort.values) if (!_noTime.contains(k)) k],
      'someday' => [for (final k in TaskSort.values) if (!_noTime.contains(k) && k != TaskSort.smart) k],
      _ => TaskSort.values,
    };
TaskSort _defaultSort(String key) => const {'today', 'plans', 'filter'}.contains(key) ? TaskSort.time : TaskSort.custom;

TaskSort listSort(AppState app, String key) {
  final k = taskSortByName(app.store.setting('sort:$key', _defaultSort(key).name));
  return sortOptions(key).contains(k) ? k : _defaultSort(key);
}

const _sortIcons = {
  TaskSort.custom: LucideIcons.listFilter,
  TaskSort.smart: LucideIcons.sparkles,
  TaskSort.priority: LucideIcons.arrowUpWideNarrow,
  TaskSort.priorityRev: LucideIcons.arrowDownWideNarrow,
  TaskSort.time: LucideIcons.calendarArrowDown,
  TaskSort.timeRev: LucideIcons.calendarArrowUp,
  TaskSort.deadline: LucideIcons.flag,
  TaskSort.deadlineRev: LucideIcons.flagOff,
  TaskSort.alpha: LucideIcons.arrowDownAZ,
  TaskSort.alphaRev: LucideIcons.arrowUpZA,
};

/// [key] — id проекта или имя раздела (inbox, someday, today, plans).
Future<void> pickProjectSort(BuildContext context, AppState app, String key) async {
  final cur = listSort(app, key);
  final r = await showModalBottomSheet<TaskSort>(
    context: context,
    isScrollControlled: true,
    builder: (c) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.8),
        child: ListView(shrinkWrap: true, children: [
          _sheetHead(c, tr('Сортировать')),
          for (final k in sortOptions(key))
            ListTile(
              leading: Icon(_sortIcons[k], color: k == cur ? c.accent : null),
              title: Text(taskSortLabels[k]!, style: TextStyle(color: k == cur ? c.accent : null)),
              trailing: Icon(k == cur ? LucideIcons.circleDot : LucideIcons.circle, color: k == cur ? c.accent : null),
              selected: k == cur,
              onTap: () => Navigator.pop(c, k),
            ),
        ]),
      ),
    ),
  );
  if (r != null && r != cur) await app.setSetting('sort:$key', r.name);
}

List<(TodayGroup, String, IconData)> get _groupItems => [
  (TodayGroup.projects, tr('Группировать по проектам'), LucideIcons.folder),
  (TodayGroup.overdue, tr('Группировать просроченные'), LucideIcons.triangleAlert),
  (TodayGroup.tags, tr('Группировать по тегам'), LucideIcons.tag),
  (TodayGroup.none, tr('Без группировки'), LucideIcons.list),
];

TodayGroup todayGroup(AppState app) => TodayGroup.values.asNameMap()[app.store.setting('todayGroup', 'none')] ?? TodayGroup.none;

/// ⋮ «Сегодня» → Группировать (wiki segodnya).
Future<void> pickTodayGroup(BuildContext context, AppState app) async {
  final cur = todayGroup(app);
  final r = await showModalBottomSheet<TodayGroup>(
    context: context,
    builder: (c) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        _sheetHead(c, tr('Группировать')),
        for (final (k, label, icon) in _groupItems)
          ListTile(
            leading: Icon(icon, color: k == cur ? c.accent : null),
            title: Text(label, style: TextStyle(color: k == cur ? c.accent : null)),
            trailing: Icon(k == cur ? LucideIcons.circleDot : LucideIcons.circle, color: k == cur ? c.accent : null),
            selected: k == cur,
            onTap: () => Navigator.pop(c, k),
          ),
      ]),
    ),
  );
  if (r != null && r != cur) await app.setSetting('todayGroup', r.name);
}

Widget _sheetHead(BuildContext c, String title, {VoidCallback? done}) => Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 8, 8),
      child: Row(children: [
        IconButton(tooltip: tr('Закрыть'), icon: const Icon(LucideIcons.x), onPressed: () => Navigator.pop(c)),
        Expanded(child: Text(title, textAlign: TextAlign.center, style: Ty.sheetTitle)),
        if (done != null)
          IconButton(tooltip: tr('Готово'), icon: Icon(LucideIcons.check, color: c.accent), onPressed: done)
        else
          const SizedBox(width: 48),
      ]),
    );

/// Шит с флажками; null — закрыли без «Готово».
Future<Set<T>?> _pickMany<T>(BuildContext context, String title, List<(String, T)> items, Set<T> initial) {
  final cur = {...initial};
  var q = '';
  return showModalBottomSheet<Set<T>>(
    context: context,
    isScrollControlled: true,
    builder: (c) => StatefulBuilder(
      builder: (c, set) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.8),
          child: ListView(shrinkWrap: true, padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom), children: [
            _sheetHead(c, title, done: () => Navigator.pop(c, cur)),
            // Списки длиннее статусов (6) — это проекты и теги: с поиском; отмеченное вне поиска не снимается.
            if (items.length > 6)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  decoration: InputDecoration(hintText: tr('Поиск'), prefixIcon: Icon(LucideIcons.search)),
                  onChanged: (s) => set(() => q = s.trim().toLowerCase()),
                ),
              ),
            for (final (label, v) in items.where((e) => e.$1.toLowerCase().contains(q)))
              CheckboxListTile(
                title: Text(label),
                value: cur.contains(v),
                onChanged: (on) => set(() => on == true ? cur.add(v) : cur.remove(v)),
              ),
          ]),
        ),
      ),
    ),
  );
}

List<(String, int)> get _prio => [(tr('Высокий'), Priority.high), (tr('Средний'), Priority.medium), (tr('Низкий'), Priority.low)];
List<(String, String)> get _status => [(tr('Невыполненные'), 'open'), (tr('Выполненные'), 'done'), (tr('Отменённые'), 'cancelled'), (tr('Шаблоны повторов'), 'template')];
// В календаре шаблонов нет (у шаблона нет своей клетки), зато есть архив (wiki calendar).
List<(String, String)> get _calStatus => [(tr('Невыполненные'), 'open'), (tr('Выполненные'), 'done'), (tr('Отменённые'), 'cancelled'), (tr('Архивированные'), 'archived')];
// Общий фильтр (wiki filtr): любые состояния, вплоть до архива и корзины.
List<(String, String)> get _globalStatus => [..._status, (tr('Архивированные'), 'archived'), (tr('Удалённые'), 'deleted')];

const _dateIcons = {
  DateField.start: LucideIcons.calendar,
  DateField.created: LucideIcons.calendarPlus,
  DateField.done: LucideIcons.calendarCheck,
  DateField.deadline: LucideIcons.flag,
};

/// Шит условия по дате: готовые варианты (гибкая), период по календарю (жёсткая), N дней от сегодня (произвольная).
Future<DateCond?> _pickDate(BuildContext context, DateField field, DateCond? cur) => showModalBottomSheet<DateCond>(
      context: context,
      isScrollControlled: true,
      builder: (c) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.85),
          child: ListView(shrinkWrap: true, children: [
            _sheetHead(c, dateFieldLabels[field]!),
            for (final p in presetsFor(field))
              ListTile(
                title: Text(datePresetLabels[p]!),
                trailing: cur?.preset == p ? Icon(LucideIcons.check, color: c.accent) : null,
                onTap: () => Navigator.pop(c, DateCond.preset(p)),
              ),
            const Divider(),
            ListTile(
              leading: const Icon(LucideIcons.calendarRange),
              title: Text(tr('Период по календарю…')),
              subtitle: cur?.from != null ? Text(cur!.label) : null,
              onTap: () async {
                final now = DateTime.now();
                final r = await showDateRangePicker(
                  context: c,
                  firstDate: DateTime(now.year - 10),
                  lastDate: isPastField(field) ? now : DateTime(now.year + 10),
                  initialDateRange: cur?.from == null
                      ? null
                      : DateTimeRange(start: DateTime(cur!.from!.year, cur.from!.month, cur.from!.day), end: DateTime(cur.to!.year, cur.to!.month, cur.to!.day)),
                );
                if (r != null && c.mounted) Navigator.pop(c, DateCond.range(LocalDate.fromDateTime(r.start), LocalDate.fromDateTime(r.end)));
              },
            ),
            ListTile(
              leading: const Icon(LucideIcons.calendarClock),
              title: Text(tr('Относительно сегодня…')),
              subtitle: cur?.back != null ? Text(cur!.label) : null,
              onTap: () async {
                final r = await _askRelative(c, isPastField(field), cur);
                if (r != null && c.mounted) Navigator.pop(c, r);
              },
            ),
          ]),
        ),
      ),
    );

Future<DateCond?> _askRelative(BuildContext context, bool pastOnly, DateCond? cur) {
  final back = TextEditingController(text: '${cur?.back ?? 7}');
  final fwd = TextEditingController(text: '${cur?.fwd ?? 7}');
  int? n(TextEditingController c) {
    final v = int.tryParse(c.text.trim());
    return v != null && v >= 0 && v <= 3650 ? v : null;
  }
  // Контроллеры не освобождаем вручную, как в askName: dispose сразу после закрытия ронял диалог.
  return showDialog<DateCond>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(tr('Период от сегодня')),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: back, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr('Дней назад'))),
        if (!pastOnly) TextField(controller: fwd, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr('Дней вперёд'))),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: Text(tr('Отменить'))),
        TextButton(
          onPressed: () {
            final b = n(back), w = pastOnly ? 0 : n(fwd);
            if (b != null && w != null) Navigator.pop(c, DateCond.relative(b, w));
          },
          child: Text(tr('Готово')),
        ),
      ],
    ),
  );
}

/// Экран «Фильтр в Проекте» / «Фильтр в Календаре» ([calendar]: проекты вместо дат — дату задаёт сам календарь) /
/// общий «Фильтр» ([global]: проекты и даты, все статусы, кнопка «В избранное»).
/// Возвращает новый фильтр (пустой → null) или ничего, если вышли «Назад».
class ProjectFilterScreen extends StatefulWidget {
  const ProjectFilterScreen(this.app, this.initial, {super.key, this.calendar = false, this.global = false});
  final AppState app;
  final TaskFilter? initial;
  final bool calendar, global;

  @override
  State<ProjectFilterScreen> createState() => _ProjectFilterScreenState();
}

class _ProjectFilterScreenState extends State<ProjectFilterScreen> {
  late var f = widget.initial ?? const TaskFilter();

  TaskFilter _with({Set<String>? projects, Set<String>? tags, Set<int>? prio, Set<String>? st, bool? notes, bool clearNotes = false, Map<DateField, DateCond>? dates}) =>
      TaskFilter(
        projectIds: projects ?? f.projectIds,
        tagIds: tags ?? f.tagIds,
        priorities: prio ?? f.priorities,
        statuses: st ?? f.statuses,
        notes: clearNotes ? null : (notes ?? f.notes),
        dates: dates ?? f.dates,
      );

  String _names<T>(List<(String, T)> items, Set<T> sel) => [for (final (l, v) in items) if (sel.contains(v)) l].join(', ');

  @override
  Widget build(BuildContext context) {
    final tags = [for (final t in widget.app.store.tags) (t.title, t.id)];
    final projects = [(tr('Без проекта'), ''), for (final p in widget.app.store.activeProjects) (p.title, p.id)];
    final status = widget.global ? _globalStatus : widget.calendar ? _calStatus : _status;
    Widget row(IconData icon, String title, String value, VoidCallback onTap, VoidCallback onClear) => Card(
          margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: ListTile(
            leading: Icon(icon),
            title: Text(title),
            subtitle: value.isEmpty ? null : Text(value, style: TextStyle(color: context.accent)),
            trailing: value.isEmpty ? null : IconButton(tooltip: tr('Сбросить: {0}', [title]), icon: const Icon(LucideIcons.x), onPressed: onClear),
            onTap: onTap,
          ),
        );
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.global ? tr('Фильтр') : widget.calendar ? tr('Фильтр в Календаре') : tr('Фильтр в Проекте')),
        actions: [
          IconButton(
            tooltip: tr('Сбросить всё'),
            icon: const Icon(LucideIcons.rotateCcw),
            onPressed: f.activeCount == 0 ? null : () => setState(() => f = const TaskFilter()),
          ),
        ],
      ),
      body: ListView(children: [
        if (widget.calendar || widget.global)
          row(LucideIcons.folder, tr('Проекты'), _names(projects, f.projectIds), () async {
            final r = await _pickMany(context, tr('Проекты'), projects, f.projectIds);
            if (r != null) setState(() => f = _with(projects: r));
          }, () => setState(() => f = _with(projects: {}))),
        row(LucideIcons.tag, tr('Теги'), _names(tags, f.tagIds), () async {
          if (tags.isEmpty) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Тегов пока нет'))));
            return;
          }
          final r = await _pickMany(context, tr('Теги'), tags, f.tagIds);
          if (r != null) setState(() => f = _with(tags: r));
        }, () => setState(() => f = _with(tags: {}))),
        row(LucideIcons.circleAlert, tr('Приоритет'), _names(_prio, f.priorities), () async {
          final r = await _pickMany(context, tr('Приоритет'), _prio, f.priorities);
          if (r != null) setState(() => f = _with(prio: r));
        }, () => setState(() => f = _with(prio: {}))),
        if (!widget.calendar)
        for (final k in DateField.values)
          row(_dateIcons[k]!, dateFieldLabels[k]!, f.dates[k]?.label ?? '', () async {
            final r = await _pickDate(context, k, f.dates[k]);
            if (r != null) setState(() => f = _with(dates: {...f.dates, k: r}));
          }, () => setState(() => f = _with(dates: {...f.dates}..remove(k)))),
        row(LucideIcons.circleCheck, tr('Статус'), _names(status, f.statuses), () async {
          final r = await _pickMany(context, tr('Статус'), status, f.statuses);
          if (r != null) setState(() => f = _with(st: r));
        }, () => setState(() => f = _with(st: {}))),
        row(LucideIcons.notebookPen, tr('Задачи / заметки'), switch (f.notes) { null => '', true => tr('Заметки'), false => tr('Задачи') }, () async {
          final r = await showModalBottomSheet<bool>(
            context: context,
            builder: (c) => SafeArea(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                _sheetHead(c, tr('Задачи / заметки')),
                ListTile(title: Text(tr('Задачи')), onTap: () => Navigator.pop(c, false)),
                ListTile(title: Text(tr('Заметки')), onTap: () => Navigator.pop(c, true)),
              ]),
            ),
          );
          if (r != null) setState(() => f = _with(notes: r));
        }, () => setState(() => f = _with(clearNotes: true))),
      ]),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(children: [
            if (widget.global) ...[
              Expanded(
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                  onPressed: f.activeCount == 0
                      ? null
                      : () async {
                          if (await saveFilterToFavorites(context, widget.app, f) && context.mounted) Navigator.pop(context, (f,));
                        },
                  child: Text(tr('В избранное')),
                ),
              ),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: FilledButton(
                style: FilledButton.styleFrom(backgroundColor: context.accent, minimumSize: const Size.fromHeight(48)),
                onPressed: () => Navigator.pop(context, (f.activeCount == 0 ? null : f,)),
                child: Text(tr('Применить')),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// wiki filtr: «В избранное» — назвать фильтр, он появится в «Избранном» меню. false — передумали.
Future<bool> saveFilterToFavorites(BuildContext context, AppState app, TaskFilter f) async {
  final name = (await askName(context, tr('Добавить в избранное'), action: tr('Сохранить')))?.trim();
  if (name == null || name.isEmpty) return false;
  await app.run((r) => r.saveFilter(name, jsonEncode(f.toJson())));
  if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('«{0}» в избранном', [name]))));
  return true;
}
