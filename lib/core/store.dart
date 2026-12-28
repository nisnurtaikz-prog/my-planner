import 'dates.dart';
import 'model.dart';

/// Снимок всех данных в памяти. Пересобирается после каждой записи (личный планировщик —
/// тысячи строк, полная перезагрузка занимает миллисекунды и исключает рассинхрон кэшей).
class Store {
  final List<Task> tasks;
  final List<Project> projects;
  final List<Section> sections;
  final List<Tag> tags;
  final Map<String, List<String>> taskTags; // task_id -> tag_ids
  final Map<String, List<ChecklistItem>> checklist;
  final Map<String, List<Reminder>> reminders;
  final Map<String, Series> series;
  final List<Habit> habits;
  final Map<String, Map<LocalDate, int>> habitMarks; // habit_id -> date -> 0/1/2
  final Map<String, List<Attachment>> attachments;
  final Map<String, String> favorites; // "type:id" -> favorite id
  final Map<String, ({String title, String query})> savedFilters; // id -> название и TaskFilter в JSON (wiki filtr)
  final Map<String, String> settings;
  final Map<String, List<BoardColumn>> columns; // board -> колонки по порядку
  final Map<String, Map<String, String>> cards; // board -> task_id -> column_id

  Store({
    this.tasks = const [],
    this.projects = const [],
    this.sections = const [],
    this.tags = const [],
    this.taskTags = const {},
    this.checklist = const {},
    this.reminders = const {},
    this.series = const {},
    this.habits = const [],
    this.habitMarks = const {},
    this.attachments = const {},
    this.favorites = const {},
    this.savedFilters = const {},
    this.settings = const {},
    this.columns = const {},
    this.cards = const {},
  }) {
    for (final t in tasks) {
      _taskById[t.id] = t;
      if (t.parentId != null) (_children[t.parentId!] ??= []).add(t);
    }
    for (final p in projects) {
      _projectById[p.id] = p;
    }
    for (final t in tags) {
      _tagById[t.id] = t;
    }
  }

  final Map<String, Task> _taskById = {};
  final Map<String, List<Task>> _children = {};
  final Map<String, Project> _projectById = {};
  final Map<String, Tag> _tagById = {};

  Task? task(String id) => _taskById[id];
  Project? project(String? id) => id == null ? null : _projectById[id];
  Tag? tag(String id) => _tagById[id];
  List<Task> childrenOf(String id) =>
      (_children[id] ?? const []).where((t) => t.deletedAt == null).toList()..sort((a, b) => a.sort.compareTo(b.sort));
  List<Tag> tagsOf(String taskId) => [for (final id in taskTags[taskId] ?? const <String>[]) if (_tagById[id] != null) _tagById[id]!];
  bool isFavorite(String type, String id) => favorites.containsKey('$type:$id');

  String setting(String k, String def) => settings[k] ?? def;
  bool flag(String k, bool def) => (settings[k] ?? (def ? '1' : '0')) == '1';

  /// Цвет полоски задачи — цвет её проекта (у вложенных задач — проекта родителя).
  int? colorOf(Task t) => project(t.projectId)?.color;

  List<Project> get activeProjects =>
      projects.where((p) => p.deletedAt == null && p.archivedAt == null).toList()..sort((a, b) => a.sort.compareTo(b.sort));

  /// Проверка цикла: можно ли сделать [parentId] родителем [projectId].
  bool projectWouldCycle(String projectId, String? parentId) {
    var cur = parentId;
    for (var guard = 0; cur != null && guard < 1000; guard++) {
      if (cur == projectId) return true;
      cur = _projectById[cur]?.parentId;
    }
    return false;
  }

  bool taskWouldCycle(String taskId, String? parentId) {
    var cur = parentId;
    for (var guard = 0; cur != null && guard < 1000; guard++) {
      if (cur == taskId) return true;
      cur = _taskById[cur]?.parentId;
    }
    return false;
  }

  /// Все потомки задачи (рекурсивно), включая удалённые — для каскадных операций.
  List<Task> descendants(String id) {
    final out = <Task>[];
    void walk(String pid) {
      for (final c in _children[pid] ?? const <Task>[]) {
        out.add(c);
        walk(c.id);
      }
    }

    walk(id);
    return out;
  }

  List<Project> descendantProjects(String id) {
    final out = <Project>[];
    void walk(String pid) {
      for (final p in projects.where((p) => p.parentId == pid)) {
        out.add(p);
        walk(p.id);
      }
    }

    walk(id);
    return out;
  }
}
