import 'dates.dart';
import 'model.dart';
import 'project_tree.dart';
import 'selectors.dart';
import 'store.dart';
import 'task_sort.dart';

/// Строка экрана проекта: заголовок секции (`task == null`, `sub == null`), заголовок подпроекта (`task == null`, `sub`)
/// или задача (`section` — её секция, null — без секции; `sub` — подпроект, в котором она лежит).
typedef ProjectRow = ({Section? section, Task? task, Project? sub});

List<Section> sectionsOf(Store s, String projectId) =>
    s.sections.where((x) => x.projectId == projectId && x.deletedAt == null).toList()..sort((a, b) => a.sort.compareTo(b.sort));

/// Вид проекта: сортировка, фильтр, показ шаблонов серий (wiki povtor-zadach: «Скрыть шаблоны задач в проектах»).
/// Пользовательская без фильтра — единственный вид, где можно перетаскивать задачи.
typedef ProjectLens = ({TaskSort sort, TaskFilter? filter, LocalDate? today, bool templates});

List<Task> sectionTasks(Store s, String projectId, String? sectionId, [ProjectLens? v]) {
  final f = v?.filter;
  // фильтр по статусу решает сам («Шаблоны повторов»), иначе — настройка показа
  final tpl = f != null && f.statuses.isNotEmpty ? f.wantsTemplates : v?.templates ?? false;
  var list = projectTasks(s, projectId, sectionId: sectionId, includeTemplates: tpl);
  if (f != null) list = list.where((t) => f.matches(s, t, v!.today!)).toList();
  if (v != null && v.sort != TaskSort.custom) list.sort(taskComparator(v.sort, v.today!));
  return list;
}

/// Сначала задачи без секции, потом секции по порядку; у свёрнутых — только заголовок.
/// [subs] — показать подпроекты под задачами (wiki vlozhennye-proekty): в наборе — раскрытые, их задачи сразу под строкой.
List<ProjectRow> projectRows(Store s, String projectId, Set<String> collapsed, [ProjectLens? v, Set<String>? subs]) => [
  for (final t in sectionTasks(s, projectId, null, v)) (section: null, task: t, sub: null),
  for (final sec in sectionsOf(s, projectId)) ...[
    (section: sec, task: null, sub: null),
    if (!collapsed.contains(sec.id))
      for (final t in sectionTasks(s, projectId, sec.id, v)) (section: sec, task: t, sub: null),
  ],
  if (subs != null)
    for (final k in projectChildren(s, projectId)) ...[
      (section: null, task: null, sub: k),
      if (subs.contains(k.id))
        for (final r in projectRows(s, k.id, const {}, v)) if (r.task != null) (section: r.section, task: r.task, sub: k),
    ],
];

sealed class ProjectDrop {}

/// Задача попала в секцию [sectionId] (null — без секции); [order] — новый порядок задач этой секции.
/// [projectId] — подпроект, если задачу опустили в него; null — текущий проект.
class TaskDrop extends ProjectDrop {
  TaskDrop(this.taskId, this.sectionId, this.order, {this.projectId});
  final String taskId;
  final String? sectionId;
  final List<String> order;
  final String? projectId;
}

/// Заголовок переставлен: [order] — новый порядок секций.
class SectionDrop extends ProjectDrop {
  SectionDrop(this.order);
  final List<String> order;
}

/// Перестановка строки [from] на место [to] (индекс уже после удаления, как в ReorderableListView).
/// Задача уходит в секцию ближайшего заголовка выше; в свёрнутую — в конец.
ProjectDrop dropInProject(Store s, String projectId, List<ProjectRow> rows, int from, int to, Set<String> collapsed) {
  final list = [...rows];
  final moved = list.removeAt(from);
  list.insert(to, moved);
  if (moved.task == null) return SectionDrop([for (final r in list) if (r.task == null && r.sub == null) r.section!.id]);

  final id = moved.task!.id;
  Section? sec;
  for (var i = to - 1; i >= 0; i--) {
    if (list[i].task == null) {
      if (list[i].sub case final k?) return _dropInSub(s, list, to, i, k, id);
      sec = list[i].section;
      break;
    }
  }
  if (sec != null && collapsed.contains(sec.id)) {
    return TaskDrop(id, sec.id, [for (final t in sectionTasks(s, projectId, sec.id)) if (t.id != id) t.id, id]);
  }
  // Задачи группы — от заголовка (или начала) до следующего заголовка.
  var start = 0;
  if (sec != null) start = list.indexWhere((r) => r.task == null && r.section!.id == sec!.id) + 1;
  final order = <String>[];
  for (var i = start; i < list.length && list[i].task != null; i++) {
    order.add(list[i].task!.id);
  }
  return TaskDrop(id, sec?.id, order);
}

/// Задача под строкой подпроекта [header]: уходит в подпроект, в секцию соседа сверху (или снизу), иначе — без секции.
/// Свёрнутый подпроект — в конец его задач без секции.
TaskDrop _dropInSub(Store s, List<ProjectRow> list, int to, int header, Project k, String id) {
  final group = <ProjectRow>[];
  for (var i = header + 1; i < list.length && list[i].task != null; i++) {
    group.add(list[i]);
  }
  final at = to - header - 1;
  if (group.length == 1) {
    return TaskDrop(id, null, [for (final t in sectionTasks(s, k.id, null)) if (t.id != id) t.id, id], projectId: k.id);
  }
  final near = at > 0 ? group[at - 1] : group[at + 1];
  return TaskDrop(id, near.section?.id, [for (final r in group) r.task!.id], projectId: k.id);
}
