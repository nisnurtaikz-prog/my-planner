import 'date_filter.dart';
import 'dates.dart';
import 'model.dart';

export 'date_filter.dart';
import 'store.dart';
import 'i18n.dart';

/// Правила системных разделов (wiki: sistemnye-papki, segodnya, plans, bez-projekta,
/// nachalo-vechera, arkhivirovanie). Чистые функции — покрыты тестами.

enum Folder { inbox, today, plans, noProject, someday, archive, trash, calendar, habits, tags, filter, favorites, search, pomodoro }

Map<Folder, String> get folderTitles => {
  Folder.inbox: tr('Входящие'),
  Folder.today: tr('Сегодня'),
  Folder.plans: tr('Планы'),
  Folder.calendar: tr('Календарь'),
  Folder.habits: tr('Привычки'),
  Folder.noProject: tr('Без проекта'),
  Folder.someday: tr('Когда-нибудь'),
  Folder.filter: tr('Фильтр'),
  Folder.tags: tr('Теги'),
  Folder.archive: tr('Архив'),
  Folder.trash: tr('Корзина'),
  Folder.favorites: tr('Избранное'),
  Folder.search: tr('Поиск'),
  Folder.pomodoro: tr('Помодоро'),
};

bool _visible(Task t) => t.deletedAt == null && t.archivedAt == null && !t.isTemplate;

/// Шаблоны серий тоже бывают видны в проектах (настройка «Скрыть шаблоны задач в проектах»).
bool _liveOrTemplate(Task t) => t.deletedAt == null && t.archivedAt == null;

int compareTasks(Task a, Task b) {
  if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
  final s = a.sort.compareTo(b.sort);
  if (s != 0) return s;
  return a.createdAt.compareTo(b.createdAt);
}

/// По времени: сначала с временем по возрастанию, потом без времени по ручному порядку.
int compareByTime(Task a, Task b) {
  if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
  final ad = a.date, bd = b.date;
  if (ad != null && bd != null && ad != bd) return ad.compareTo(bd);
  final at = a.time, bt = b.time;
  if (at != null && bt != null) return at.compareTo(bt);
  if (at != null) return -1;
  if (bt != null) return 1;
  return compareTasks(a, b);
}

/// Входящие: без даты, без проекта, не «когда-нибудь», верхний уровень.
List<Task> inbox(Store s) => s.tasks
    .where((t) => _visible(t) && t.projectId == null && t.date == null && !t.someday && t.parentId == null && !t.isNote)
    .toList()
  ..sort(compareTasks);

bool isEvening(Task t, LocalTime eveningStart) => t.evening || (t.time != null && t.time!.compareTo(eveningStart) >= 0);

class TodayView {
  final List<Task> overdue; // просроченные (если включена группировка просроченных)
  final List<Task> main;
  final List<Task> evening;
  final List<Task> archivedToday;
  TodayView(this.overdue, this.main, this.evening, this.archivedToday);
}

/// Сегодня: дата ≤ сегодня (невыполненные просроченные остаются), выполненные сегодня —
/// пока не заархивированы, «завершено на сегодня», экземпляры повторов на сегодня.
TodayView today(Store s, LocalDate today, {LocalTime eveningStart = const LocalTime(18, 0), bool groupOverdue = false, int? startOfTodayMs}) {
  final overdue = <Task>[], main = <Task>[], evening = <Task>[], arch = <Task>[];
  for (final t in s.tasks) {
    if (t.deletedAt != null || t.isTemplate || t.isNote) continue;
    if (t.archivedAt != null) {
      if (startOfTodayMs != null && t.archivedAt! >= startOfTodayMs && !archivedWithProject(s, t)) arch.add(t);
      continue;
    }
    final d = t.date;
    if (d == null || d.isAfter(today)) continue;
    final last = t.spanEnd ?? d; // многодневная просрочена только после последнего дня
    final isOverdue = last.isBefore(today) && t.status == TaskStatus.open && !t.doneToday;
    // Выполненные в прошлые дни, но не заархивированные, остаются в своём дне, не в «Сегодня».
    if (last.isBefore(today) && !isOverdue && !t.doneToday) continue;
    if (groupOverdue && isOverdue) {
      overdue.add(t);
    } else if (isEvening(t, eveningStart)) {
      evening.add(t);
    } else {
      main.add(t);
    }
  }
  overdue.sort(compareByTime);
  main.sort(compareByTime);
  evening.sort(compareByTime);
  arch.sort((a, b) => b.archivedAt!.compareTo(a.archivedAt!));
  return TodayView(overdue, main, evening, arch);
}

/// Группировка «Сегодня» (wiki segodnya, ⋮ → Группировать). По умолчанию — без группировки.
enum TodayGroup { none, overdue, projects, tags }

class TaskGroup {
  const TaskGroup(this.kind, this.title, this.tasks, {this.projectId, this.tagId});
  final String kind; // main, overdue, evening, project, tag, archived
  final String title; // у main — пусто (без заголовка)
  final List<Task> tasks;
  final String? projectId, tagId;
}

/// Секции «Сегодня» из готового [TodayView] (списки уже отсортированы — порядок внутри секций сохраняется).
/// Без группировки и «просроченные» — основной список и «Сегодня вечером»; по проектам/тегам вечер не выделяется
/// (wiki: отдельная секция вечера — у «Без группировки»). Задачи в архиве — всегда внизу.
/// По тегам — секция первого тега задачи, «Без тега» — в конце.
List<TaskGroup> groupToday(Store s, TodayView v, TodayGroup g) {
  final out = <TaskGroup>[];
  if (g == TodayGroup.none || g == TodayGroup.overdue) {
    if (v.overdue.isNotEmpty) out.add(TaskGroup('overdue', tr('Просроченные'), v.overdue));
    if (v.main.isNotEmpty) out.add(TaskGroup('main', '', v.main));
    if (v.evening.isNotEmpty) out.add(TaskGroup('evening', tr('Сегодня вечером'), v.evening));
  } else {
    final all = [...v.overdue, ...v.main, ...v.evening];
    final by = <String?, List<Task>>{};
    for (final t in all) {
      final key = g == TodayGroup.projects
          ? (s.project(t.projectId) == null ? null : t.projectId)
          : s.tagsOf(t.id).firstOrNull?.id;
      (by[key] ??= []).add(t);
    }
    if (g == TodayGroup.projects) {
      if (by[null] case final l?) out.add(TaskGroup('project', tr('Без проекта'), l));
      final ps = [...s.projects]..sort((a, b) => a.sort.compareTo(b.sort));
      for (final p in ps) {
        if (by[p.id] case final l?) out.add(TaskGroup('project', p.title, l, projectId: p.id));
      }
    } else {
      final ts = [...s.tags]..sort((a, b) => a.sort.compareTo(b.sort));
      for (final tg in ts) {
        if (by[tg.id] case final l?) out.add(TaskGroup('tag', tg.title, l, tagId: tg.id));
      }
      if (by[null] case final l?) out.add(TaskGroup('tag', tr('Без тега'), l));
    }
  }
  if (v.archivedToday.isNotEmpty) out.add(TaskGroup('archived', tr('Задачи в архиве'), v.archivedToday));
  return out;
}

/// Планы: все задачи с датой (включая экземпляры), на конкретный день.
List<Task> plansForDay(Store s, LocalDate day) =>
    s.tasks.where((t) => _visible(t) && t.onDay(day) && !t.isNote).toList()..sort(compareByTime);

/// Секция вида «по секциям» в Планах: день, месяц текущего года или весь следующий год ([to] == null — без конца).
class PlanSection {
  PlanSection(this.from, this.to, this.tasks);
  final LocalDate from;
  final LocalDate? to;
  final List<Task> tasks;
  bool get isDay => from == to;
  bool contains(LocalDate d) => !d.isBefore(from) && (to == null || !d.isAfter(to!));

  /// Дата задачи после перетаскивания сюда: своя секция — не меняется, иначе — первый день секции.
  LocalDate dropDate(LocalDate? current) => current != null && contains(current) ? current : from;
}

/// wiki plans: сегодня, завтра и ещё 12 дней (по секции на день), затем месяцы до конца года, затем следующий год.
/// shortcut: секция года забирает и все более поздние даты — отдельной «позже» в wiki нет.
List<PlanSection> planSections(Store s, LocalDate today) {
  final out = [for (var i = 0; i < 14; i++) PlanSection(today.addDays(i), today.addDays(i), [])];
  for (var m = today.addDays(14); m.year == today.year; m = m.nextMonthStart) {
    out.add(PlanSection(m, LocalDate(m.year, m.month, LocalDate.daysInMonth(m.year, m.month)), []));
  }
  out.add(PlanSection(LocalDate(today.year + 1, 1, 1), null, []));
  for (final t in s.tasks) {
    var d = t.date;
    if (!_visible(t) || d == null || t.isNote) continue;
    if (d.isBefore(today) && t.onDay(today)) d = today; // идущая многодневная — в «Сегодня» Планов
    if (d.isBefore(today)) continue;
    out.firstWhere((p) => p.contains(d!)).tasks.add(t);
  }
  return out;
}

/// Сколько задач по дням (для точек под датами и счётчиков секций).
Map<LocalDate, int> plansCounts(Store s, LocalDate from, LocalDate to) {
  final m = <LocalDate, int>{};
  for (final t in s.tasks) {
    final d = t.date;
    if (!_visible(t) || d == null || t.isNote || t.status != TaskStatus.open) continue;
    for (var x = d; !x.isAfter(t.spanEnd ?? d) && !x.isAfter(to); x = x.addDays(1)) {
      if (!x.isBefore(from)) m[x] = (m[x] ?? 0) + 1;
    }
  }
  return m;
}

/// Без проекта: с датой или «когда-нибудь», без проекта.
List<Task> noProject(Store s) => s.tasks
    .where((t) => _visible(t) && t.projectId == null && (t.date != null || t.someday) && t.parentId == null && !t.isNote)
    .toList()
  ..sort(compareByTime);

/// Когда-нибудь: без точной даты со статусом «когда-нибудь».
List<Task> someday(Store s) =>
    s.tasks.where((t) => _visible(t) && t.someday && t.date == null && t.parentId == null).toList()..sort(compareTasks);

/// Задача ушла в архив вместе с проектом (та же отметка) — она в «Архив → Проекты», не в архиве задач.
bool archivedWithProject(Store s, Task t) => t.archivedAt != null && t.archivedAt == s.project(t.projectId)?.archivedAt;

List<Task> archive(Store s) =>
    s.tasks.where((t) => t.deletedAt == null && t.archivedAt != null && t.parentId == null && !archivedWithProject(s, t)).toList()
      ..sort((a, b) => b.archivedAt!.compareTo(a.archivedAt!));

/// Корзина: удалённые верхнего уровня (дети восстанавливаются вместе с родителем).
List<Task> trash(Store s) => s.tasks
    .where((t) => t.deletedAt != null && (t.parentId == null || s.task(t.parentId!)?.deletedAt == null))
    .toList()
  ..sort((a, b) => b.deletedAt!.compareTo(a.deletedAt!));

List<Task> projectTasks(Store s, String projectId, {String? sectionId, bool includeTemplates = true}) => s.tasks
    .where((t) =>
        (includeTemplates ? _liveOrTemplate(t) : _visible(t)) &&
        t.projectId == projectId &&
        t.parentId == null &&
        t.sectionId == sectionId &&
        // Экземпляры серии не дублируем в проекте рядом с шаблоном — только ближайший невыполненный.
        !(t.isInstance && !_isNearestInstance(s, t)))
    .toList()
  ..sort(compareTasks);

bool _isNearestInstance(Store s, Task t) {
  Task? best;
  for (final x in s.tasks) {
    if (x.seriesId == t.seriesId && x.isInstance && _visible(x) && x.status == TaskStatus.open && x.date != null) {
      if (best == null || x.date!.isBefore(best.date!)) best = x;
    }
  }
  return best?.id == t.id;
}

List<Task> byTags(Store s, Set<String> tagIds) => s.tasks
    .where((t) => _visible(t) && (s.taskTags[t.id] ?? const []).any(tagIds.contains))
    .toList()
  ..sort(compareByTime);

/// Поиск: минимум 3 символа, по названию, описанию и чек-листу (зашифрованные — не ищем).
List<Task> search(Store s, String q) => searchIn(s, s.tasks.where((t) => t.deletedAt == null), q);

/// Поиск внутри страницы (wiki poisk): те же правила, но только среди задач [tasks].
List<Task> searchIn(Store s, Iterable<Task> tasks, String q) {
  final query = q.trim().toLowerCase();
  if (query.length < 3) return const [];
  return tasks.where((t) {
    if (t.title.toLowerCase().contains(query)) return true;
    if (!t.encrypted && t.notes.toLowerCase().contains(query)) return true;
    return !t.encrypted && (s.checklist[t.id] ?? const []).any((c) => c.title.toLowerCase().contains(query));
  }).toList()
    ..sort(compareByTime);
}

/// Глобальный поиск по проектам, секциям и тегам — по названию, те же ≥3 символа.
List<T> _byTitle<T>(Iterable<T> items, String q, String Function(T) title) {
  final query = q.trim().toLowerCase();
  if (query.length < 3) return const [];
  return items.where((x) => title(x).toLowerCase().contains(query)).toList();
}

List<Project> searchProjects(Store s, String q) =>
    _byTitle(s.projects.where((p) => p.deletedAt == null), q, (p) => p.title);
List<Section> searchSections(Store s, String q) => _byTitle(
    s.sections.where((x) => x.deletedAt == null && s.project(x.projectId) != null && s.project(x.projectId)!.deletedAt == null), q, (x) => x.title);
List<Tag> searchTags(Store s, String q) => _byTitle(s.tags, q, (t) => t.title);

/// Строка списка: задача или карточка пропущенных повторов одной серии (wiki povtor-zadach).
class Collapsed {
  Collapsed(this.tasks);
  final List<Task> tasks; // у карточки — по дате, от ранних
  Task get task => tasks.first;
  bool get isCard => tasks.length > 1;
}

/// Два и больше просроченных открытых экземпляра одной серии сворачиваются в карточку на месте первого из них.
List<Collapsed> collapseMissedRepeats(List<Task> list, LocalDate today) {
  final bySeries = <String, List<Task>>{};
  for (final t in list) {
    if (t.isInstance && t.isOpen && t.date != null && t.date!.isBefore(today)) (bySeries[t.seriesId!] ??= []).add(t);
  }
  final out = <Collapsed>[];
  final seen = <String>{};
  for (final t in list) {
    final g = t.isInstance ? bySeries[t.seriesId] : null;
    if (g == null || g.length < 2 || !g.contains(t)) {
      out.add(Collapsed([t]));
    } else if (seen.add(t.seriesId!)) {
      out.add(Collapsed([...g]..sort((a, b) => a.date!.compareTo(b.date!))));
    }
  }
  return out;
}

/// Фильтр (раздел «Фильтр», календарь, проект).
class TaskFilter {
  final Set<String> projectIds;
  final Set<String> tagIds;
  final Set<int> priorities;
  final Set<String> statuses; // open, done, cancelled, archived, template, deleted
  final bool? notes; // null — и задачи и заметки
  final Map<DateField, DateCond> dates;
  const TaskFilter({this.projectIds = const {}, this.tagIds = const {}, this.priorities = const {}, this.statuses = const {}, this.notes, this.dates = const {}});

  int get activeCount =>
      (projectIds.isEmpty ? 0 : 1) + (tagIds.isEmpty ? 0 : 1) + (priorities.isEmpty ? 0 : 1) + (statuses.isEmpty ? 0 : 1) + (notes == null ? 0 : 1) + dates.length;

  bool get wantsTemplates => statuses.contains('template');

  bool matches(Store s, Task t, LocalDate today) {
    if (projectIds.isNotEmpty && !projectIds.contains(t.projectId ?? '')) return false;
    if (tagIds.isNotEmpty && !(s.taskTags[t.id] ?? const []).any(tagIds.contains)) return false;
    if (priorities.isNotEmpty && !priorities.contains(t.priority)) return false;
    if (statuses.isNotEmpty) {
      final st = t.deletedAt != null ? 'deleted' : t.isTemplate ? 'template' : t.archivedAt != null ? 'archived' : t.status.name;
      if (!statuses.contains(st)) return false;
    }
    if (notes != null && t.isNote != notes) return false;
    for (final e in dates.entries) {
      if (!e.value.matches(e.key, t, today)) return false;
    }
    return true;
  }

  Map<String, dynamic> toJson() => {
        'p': projectIds.toList(),
        't': tagIds.toList(),
        'pr': priorities.toList(),
        's': statuses.toList(),
        if (notes != null) 'n': notes,
        if (dates.isNotEmpty) 'd': {for (final e in dates.entries) e.key.name: e.value.toJson()},
      };
  factory TaskFilter.fromJson(Map<String, dynamic> j) => TaskFilter(
        projectIds: {...(j['p'] as List? ?? const []).cast<String>()},
        tagIds: {...(j['t'] as List? ?? const []).cast<String>()},
        priorities: {...(j['pr'] as List? ?? const []).cast<int>()},
        statuses: {...(j['s'] as List? ?? const []).cast<String>()},
        notes: j['n'] as bool?,
        dates: {
          for (final e in ((j['d'] as Map?) ?? const {}).entries)
            if (DateField.values.asNameMap()[e.key] case final f?)
              if (DateCond.fromJson((e.value as Map).cast<String, dynamic>()) case final c?) f: c,
        },
      );
}

/// Раздел «Фильтр» (wiki filtr): без выбранного статуса — только невыполненные («все активные задачи»);
/// статусы открывают выполненные, отменённые, шаблоны, архив и корзину. У серии — ближайший экземпляр, как в проекте.
List<Task> filterView(Store s, TaskFilter f, LocalDate today) {
  final g = f.statuses.isNotEmpty
      ? f
      : TaskFilter(projectIds: f.projectIds, tagIds: f.tagIds, priorities: f.priorities, statuses: const {'open'}, notes: f.notes, dates: f.dates);
  return s.tasks.where((t) => g.matches(s, t, today) && !(t.isInstance && t.isOpen && _visible(t) && !_isNearestInstance(s, t))).toList()
    ..sort(compareByTime);
}

/// Элемент «Избранного» (wiki izbrannoe): type — task | project | section | tag | filter.
typedef Fav = ({String type, String id, String title});

/// Избранное в порядке пользователя; удалённое скрыто.
/// shortcut: строки удалённых навсегда задач/тегов остаются в таблице favorites (не видны) — чистить, если начнут мешать.
List<Fav> favoriteItems(Store s) {
  final out = <Fav>[];
  for (final key in s.favorites.keys) {
    final i = key.indexOf(':');
    final type = key.substring(0, i), id = key.substring(i + 1);
    final title = switch (type) {
      'task' => switch (s.task(id)) { final t? when t.deletedAt == null => t.title.isEmpty ? tr('Без названия') : t.title, _ => null },
      'project' => switch (s.project(id)) { final p? when p.deletedAt == null => p.title, _ => null },
      'section' => switch (s.sections.where((x) => x.id == id).firstOrNull) {
          final x? when x.deletedAt == null && s.project(x.projectId)?.deletedAt == null && s.project(x.projectId) != null => x.title,
          _ => null,
        },
      'tag' => s.tag(id)?.title,
      'filter' => s.savedFilters[id]?.title,
      _ => null,
    };
    if (title != null) out.add((type: type, id: id, title: title));
  }
  return out;
}

/// Куда можно вложить задачи [ids] (wiki vlozhennye-zadachi): живые открытые задачи любого проекта,
/// кроме самих [ids] и их потомков (запрет циклов).
List<Task> nestTargets(Store s, Set<String> ids) => s.tasks
    .where((t) =>
        _visible(t) &&
        t.isOpen &&
        !(t.isInstance && !_isNearestInstance(s, t)) && // у серии — только ближайший экземпляр, как в проекте
        !ids.contains(t.id) &&
        !ids.any((id) => s.taskWouldCycle(id, t.id)))
    .toList()
  ..sort(compareTasks);

/// Виджет «Список задач» на рабочем столе (wiki android-widgets): невыполненные задачи «Сегодня» —
/// просроченные, дневные, вечерние; выполненные в виджете не показываются.
List<Task> widgetToday(Store s, LocalDate day, {LocalTime eveningStart = const LocalTime(18, 0)}) {
  final v = today(s, day, eveningStart: eveningStart);
  return [...v.main, ...v.evening].where((t) => t.isOpen).toList();
}
