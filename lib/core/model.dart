import 'dart:convert';
import 'dart:math';

import 'dates.dart';
import 'recurrence.dart';
import 'i18n.dart';

final _rnd = Random.secure();

/// UUID v4 — устойчивые ID, пригодные для будущей синхронизации.
String newId() {
  final b = List<int>.generate(16, (_) => _rnd.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
}

int nowMs() => DateTime.now().toUtc().millisecondsSinceEpoch;

enum TaskStatus { open, done, cancelled }

enum TaskKind { task, note }

/// 1 — низкий, 2 — средний (по умолчанию), 3 — высокий; 0 — только в данных до схемы v2
class Priority {
  static const none = 0, low = 1, medium = 2, high = 3;
  static List<String> get labels => [tr('Без приоритета'), tr('Низкий приоритет'), tr('Средний приоритет'), tr('Высокий приоритет')];
}

class Task {
  String id;
  TaskKind kind;
  String title;
  String notes; // Markdown
  String? projectId;
  String? sectionId;
  String? parentId;
  TaskStatus status;
  bool doneToday; // «Завершить на сегодня»
  // Режим «Вручную»: день прошёл, задача просрочена; при архивации получит текущую дату (done_today = 2).
  bool doneTodayExpired;
  int priority;
  LocalDate? date;
  LocalDate? endDate; // последний день многодневной задачи (только без времени), см. spanEnd
  LocalTime? time;
  LocalTime? endTime;
  int? durationMin; // если задана без endTime (например «на час»)
  LocalDate? deadline;
  bool someday;
  bool evening; // явное «Вечером» без времени
  bool pinned;
  double sort;
  String? seriesId; // экземпляр или шаблон серии
  LocalDate? occurrenceDate; // плановая дата экземпляра (ключ серии)
  bool isTemplate;
  bool detached; // экземпляр изменён вручную
  String? timeZone; // null — плавающее местное время
  bool encrypted;
  String? encBlob; // base64 шифротекста {title, notes, checklist}
  int? completedAt, archivedAt, deletedAt;
  int createdAt, updatedAt;

  Task({
    String? id,
    this.kind = TaskKind.task,
    this.title = '',
    this.notes = '',
    this.projectId,
    this.sectionId,
    this.parentId,
    this.status = TaskStatus.open,
    this.doneToday = false,
    this.doneTodayExpired = false,
    this.priority = Priority.medium,
    this.date,
    this.endDate,
    this.time,
    this.endTime,
    this.durationMin,
    this.deadline,
    this.someday = false,
    this.evening = false,
    this.pinned = false,
    this.sort = 0,
    this.seriesId,
    this.occurrenceDate,
    this.isTemplate = false,
    this.detached = false,
    this.timeZone,
    this.encrypted = false,
    this.encBlob,
    this.completedAt,
    this.archivedAt,
    this.deletedAt,
    int? createdAt,
    int? updatedAt,
  })  : id = id ?? newId(),
        createdAt = createdAt ?? nowMs(),
        updatedAt = updatedAt ?? nowMs();

  bool get isDone => status == TaskStatus.done;
  bool get isOpen => status == TaskStatus.open && !doneToday;
  bool get isNote => kind == TaskKind.note;
  bool get isInstance => seriesId != null && !isTemplate;
  bool get isActive => deletedAt == null && archivedAt == null;

  /// Последний день многодневной задачи (wiki calendar: «Весь день» протягиванием); null — задача на один день.
  /// Конец не позже начала или задача со временем — однодневная.
  LocalDate? get spanEnd => date != null && time == null && endDate != null && endDate!.isAfter(date!) ? endDate : null;

  /// Задача приходится на день [d] (с учётом многодневности).
  /// Сколько дней после старта длится многодневная (0 — однодневная): копии и экземпляры повторов сдвигают конец вместе с датой.
  int get spanDays => spanEnd == null ? 0 : date!.daysUntil(spanEnd!);

  /// Конец для той же длительности, если задача начнётся [d].
  LocalDate? endFor(LocalDate d) => spanDays == 0 ? null : d.addDays(spanDays);

  /// Перенос на [d] с сохранением длительности многодневной; без даты — без конца.
  void moveTo(LocalDate? d) {
    endDate = d == null ? null : endFor(d);
    date = d;
  }

  bool onDay(LocalDate d) => date == d || (spanEnd != null && d.isAfter(date!) && !d.isAfter(spanEnd!));

  /// Длительность в минутах (из endTime или durationMin).
  int? get effectiveDuration {
    if (time != null && endTime != null) {
      var d = endTime!.minutes - time!.minutes;
      if (d <= 0) d += 1440;
      return d;
    }
    return durationMin;
  }

  /// Окончание для показа; «(+1)», если оно на следующий день (конец ≤ начала, см. effectiveDuration).
  String get endLabel =>
      time != null && endTime != null && endTime!.minutes <= time!.minutes ? '$endTime (+1)' : '${endTime ?? ''}';

  Map<String, Object?> toMap() => {
        'id': id,
        'kind': kind.name,
        'title': title,
        'notes': notes,
        'project_id': projectId,
        'section_id': sectionId,
        'parent_id': parentId,
        'status': status.name,
        'done_today': doneToday ? 1 : (doneTodayExpired ? 2 : 0),
        'priority': priority,
        'date': date?.toString(),
        'end_date': endDate?.toString(),
        'time': time?.toString(),
        'end_time': endTime?.toString(),
        'duration_min': durationMin,
        'deadline': deadline?.toString(),
        'someday': someday ? 1 : 0,
        'evening': evening ? 1 : 0,
        'pinned': pinned ? 1 : 0,
        'sort': sort,
        'series_id': seriesId,
        'occurrence_date': occurrenceDate?.toString(),
        'is_template': isTemplate ? 1 : 0,
        'detached': detached ? 1 : 0,
        'time_zone': timeZone,
        'encrypted': encrypted ? 1 : 0,
        'enc_blob': encBlob,
        'completed_at': completedAt,
        'archived_at': archivedAt,
        'deleted_at': deletedAt,
        'created_at': createdAt,
        'updated_at': updatedAt,
      };

  factory Task.fromMap(Map<String, Object?> m) => Task(
        id: m['id'] as String,
        kind: TaskKind.values.byName(m['kind'] as String? ?? 'task'),
        title: m['title'] as String? ?? '',
        notes: m['notes'] as String? ?? '',
        projectId: m['project_id'] as String?,
        sectionId: m['section_id'] as String?,
        parentId: m['parent_id'] as String?,
        status: TaskStatus.values.byName(m['status'] as String? ?? 'open'),
        doneToday: (m['done_today'] as int? ?? 0) == 1,
        doneTodayExpired: (m['done_today'] as int? ?? 0) == 2,
        priority: m['priority'] as int? ?? Priority.medium,
        date: LocalDate.tryParse(m['date'] as String?),
        endDate: LocalDate.tryParse(m['end_date'] as String?),
        time: LocalTime.tryParse(m['time'] as String?),
        endTime: LocalTime.tryParse(m['end_time'] as String?),
        durationMin: m['duration_min'] as int?,
        deadline: LocalDate.tryParse(m['deadline'] as String?),
        someday: (m['someday'] as int? ?? 0) == 1,
        evening: (m['evening'] as int? ?? 0) == 1,
        pinned: (m['pinned'] as int? ?? 0) == 1,
        sort: (m['sort'] as num? ?? 0).toDouble(),
        seriesId: m['series_id'] as String?,
        occurrenceDate: LocalDate.tryParse(m['occurrence_date'] as String?),
        isTemplate: (m['is_template'] as int? ?? 0) == 1,
        detached: (m['detached'] as int? ?? 0) == 1,
        timeZone: m['time_zone'] as String?,
        encrypted: (m['encrypted'] as int? ?? 0) == 1,
        encBlob: m['enc_blob'] as String?,
        completedAt: m['completed_at'] as int?,
        archivedAt: m['archived_at'] as int?,
        deletedAt: m['deleted_at'] as int?,
        createdAt: m['created_at'] as int?,
        updatedAt: m['updated_at'] as int?,
      );

  Task copy() => Task.fromMap(toMap());
}

enum ProjectKind { project, notebook }

class Project {
  String id;
  ProjectKind kind;
  String title;
  String description;
  String? parentId;
  int color; // ARGB
  String? icon; // эмодзи вместо значка папки (wiki sozdanie-proekta)
  double sort;
  String view; // list | kanban
  int? archivedAt, deletedAt;
  int createdAt, updatedAt;

  Project({
    String? id,
    this.kind = ProjectKind.project,
    this.title = '',
    this.description = '',
    this.parentId,
    this.color = 0xFF03A9F4,
    this.icon,
    this.sort = 0,
    this.view = 'list',
    this.archivedAt,
    this.deletedAt,
    int? createdAt,
    int? updatedAt,
  })  : id = id ?? newId(),
        createdAt = createdAt ?? nowMs(),
        updatedAt = updatedAt ?? nowMs();

  Map<String, Object?> toMap() => {
        'id': id,
        'kind': kind.name,
        'title': title,
        'description': description,
        'parent_id': parentId,
        'color': color,
        'icon': icon,
        'sort': sort,
        'view': view,
        'archived_at': archivedAt,
        'deleted_at': deletedAt,
        'created_at': createdAt,
        'updated_at': updatedAt,
      };

  factory Project.fromMap(Map<String, Object?> m) => Project(
        id: m['id'] as String,
        kind: ProjectKind.values.byName(m['kind'] as String? ?? 'project'),
        title: m['title'] as String? ?? '',
        description: m['description'] as String? ?? '',
        parentId: m['parent_id'] as String?,
        color: m['color'] as int? ?? 0xFF03A9F4,
        icon: m['icon'] as String?,
        sort: (m['sort'] as num? ?? 0).toDouble(),
        view: m['view'] as String? ?? 'list',
        archivedAt: m['archived_at'] as int?,
        deletedAt: m['deleted_at'] as int?,
        createdAt: m['created_at'] as int?,
        updatedAt: m['updated_at'] as int?,
      );
}

class Section {
  String id, projectId, title;
  double sort;
  int? deletedAt;
  Section({String? id, required this.projectId, this.title = '', this.sort = 0, this.deletedAt})
      : id = id ?? newId();
  Map<String, Object?> toMap() =>
      {'id': id, 'project_id': projectId, 'title': title, 'sort': sort, 'deleted_at': deletedAt};
  factory Section.fromMap(Map<String, Object?> m) => Section(
      id: m['id'] as String,
      projectId: m['project_id'] as String,
      title: m['title'] as String? ?? '',
      sort: (m['sort'] as num? ?? 0).toDouble(),
      deletedAt: m['deleted_at'] as int?);
}

/// Колонка канбан-доски; [board] — id проекта или 'today'.
class BoardColumn {
  String id, board, title;
  double sort;
  BoardColumn({String? id, required this.board, required this.title, this.sort = 0}) : id = id ?? newId();
  Map<String, Object?> toMap() => {'id': id, 'board': board, 'title': title, 'sort': sort};
  factory BoardColumn.fromMap(Map<String, Object?> m) => BoardColumn(
      id: m['id'] as String, board: m['board'] as String, title: m['title'] as String, sort: (m['sort'] as num).toDouble());
}

/// «Без цвета» у тега (крестик в палитре).
const tagNoColor = 0xFF9E9E9E;

class Tag {
  String id, title;
  int color;
  double sort;
  String? parentId; // вложенный тег (wiki tegi: перетаскивание на другой тег)
  Tag({String? id, required this.title, this.color = tagNoColor, this.sort = 0, this.parentId}) : id = id ?? newId();
  Map<String, Object?> toMap() => {'id': id, 'title': title, 'color': color, 'sort': sort, 'parent_id': parentId};
  factory Tag.fromMap(Map<String, Object?> m) => Tag(
      id: m['id'] as String,
      title: m['title'] as String,
      color: m['color'] as int? ?? tagNoColor,
      sort: (m['sort'] as num? ?? 0).toDouble(),
      parentId: m['parent_id'] as String?);
}

class ChecklistItem {
  String id, taskId, title;
  bool done;
  double sort;
  ChecklistItem({String? id, required this.taskId, this.title = '', this.done = false, this.sort = 0})
      : id = id ?? newId();
  Map<String, Object?> toMap() => {'id': id, 'task_id': taskId, 'title': title, 'done': done ? 1 : 0, 'sort': sort};
  factory ChecklistItem.fromMap(Map<String, Object?> m) => ChecklistItem(
      id: m['id'] as String,
      taskId: m['task_id'] as String,
      title: m['title'] as String? ?? '',
      done: (m['done'] as int? ?? 0) == 1,
      sort: (m['sort'] as num? ?? 0).toDouble());
}

/// Выполненные пункты чек-листа — вниз, порядок внутри групп сохраняется (wiki: chek-list).
List<ChecklistItem> checklistDoneLast(List<ChecklistItem> l) => [...l.where((c) => !c.done), ...l.where((c) => c.done)];

enum ReminderAnchor { start, deadline }

class Reminder {
  String id, taskId;
  ReminderAnchor anchor;
  int offsetMin; // минут ДО якоря (0 = во время)
  bool alarm;
  Reminder({String? id, required this.taskId, this.anchor = ReminderAnchor.start, this.offsetMin = 0, this.alarm = false})
      : id = id ?? newId();
  Map<String, Object?> toMap() =>
      {'id': id, 'task_id': taskId, 'anchor': anchor.name, 'offset_min': offsetMin, 'alarm': alarm ? 1 : 0};
  factory Reminder.fromMap(Map<String, Object?> m) => Reminder(
      id: m['id'] as String,
      taskId: m['task_id'] as String,
      anchor: ReminderAnchor.values.byName(m['anchor'] as String? ?? 'start'),
      offsetMin: m['offset_min'] as int? ?? 0,
      alarm: (m['alarm'] as int? ?? 0) == 1);

  static String label(int offsetMin) {
    if (offsetMin == 0) return tr('Во время');
    if (offsetMin % 1440 == 0) {
      final d = offsetMin ~/ 1440;
      return tr('За {0}', [d == 1 ? tr('1 день') : '$d ${plural(d, tr('день'), tr('дня'), tr('дней'))}']);
    }
    if (offsetMin % 60 == 0) {
      final h = offsetMin ~/ 60;
      return tr('За {0} {1}', [h, plural(h, tr('час'), tr('часа'), tr('часов'))]);
    }
    return tr('За {0} мин', [offsetMin]);
  }
}

String plural(int n, String one, String few, String many) {
  final m10 = n % 10, m100 = n % 100;
  if (m10 == 1 && m100 != 11) return one;
  if (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14)) return few;
  return many;
}

class Series {
  String id;
  String templateId;
  RecurrenceRule rule;
  LocalDate? generatedUntil;
  Series({String? id, required this.templateId, required this.rule, this.generatedUntil}) : id = id ?? newId();
  Map<String, Object?> toMap() => {
        'id': id,
        'template_id': templateId,
        'rule': jsonEncode(rule.toJson()),
        'generated_until': generatedUntil?.toString(),
      };
  factory Series.fromMap(Map<String, Object?> m) => Series(
      id: m['id'] as String,
      templateId: m['template_id'] as String,
      rule: RecurrenceRule.fromJson(jsonDecode(m['rule'] as String) as Map<String, dynamic>),
      generatedUntil: LocalDate.tryParse(m['generated_until'] as String?));
}

class Habit {
  String id, title, description;
  int color;
  List<int> weekdays; // 1..7, пусто = каждый день
  double sort;
  int? archivedAt;
  int createdAt;
  Habit(
      {String? id,
      required this.title,
      this.description = '',
      this.color = 0xFF4CAF50,
      List<int>? weekdays,
      this.sort = 0,
      this.archivedAt,
      int? createdAt})
      : id = id ?? newId(),
        weekdays = weekdays ?? [],
        createdAt = createdAt ?? nowMs();
  Map<String, Object?> toMap() => {
        'id': id,
        'title': title,
        'description': description,
        'color': color,
        'weekdays': weekdays.join(','),
        'sort': sort,
        'archived_at': archivedAt,
        'created_at': createdAt,
      };
  factory Habit.fromMap(Map<String, Object?> m) => Habit(
      id: m['id'] as String,
      title: m['title'] as String,
      description: m['description'] as String? ?? '',
      color: m['color'] as int? ?? 0xFF4CAF50,
      weekdays: (m['weekdays'] as String? ?? '').split(',').where((s) => s.isNotEmpty).map(int.parse).toList(),
      sort: (m['sort'] as num? ?? 0).toDouble(),
      archivedAt: m['archived_at'] as int?,
      createdAt: m['created_at'] as int?);
  bool scheduledOn(LocalDate d) => weekdays.isEmpty || weekdays.contains(d.weekday);
}

class Attachment {
  String id, taskId, path, name, mime;
  int size, createdAt;
  Attachment(
      {String? id,
      required this.taskId,
      required this.path,
      required this.name,
      this.mime = '',
      this.size = 0,
      int? createdAt})
      : id = id ?? newId(),
        createdAt = createdAt ?? nowMs();
  Map<String, Object?> toMap() =>
      {'id': id, 'task_id': taskId, 'path': path, 'name': name, 'mime': mime, 'size': size, 'created_at': createdAt};
  String get ext => name.contains('.') ? name.substring(name.lastIndexOf('.') + 1).toLowerCase() : '';
  bool get isImage => const {'jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'heic'}.contains(ext);
  factory Attachment.fromMap(Map<String, Object?> m) => Attachment(
      id: m['id'] as String,
      taskId: m['task_id'] as String,
      path: m['path'] as String,
      name: m['name'] as String,
      mime: m['mime'] as String? ?? '',
      size: m['size'] as int? ?? 0,
      createdAt: m['created_at'] as int?);
}

/// Сортировка файлов задачи (wiki prikreplenie-faylov): А‑Я, Я‑А, по времени добавления.
enum AttachSort { az, za, added }

List<Attachment> sortAttachments(List<Attachment> xs, AttachSort s) {
  final r = [...xs];
  int byName(Attachment a, Attachment b) => a.name.toLowerCase().compareTo(b.name.toLowerCase());
  switch (s) {
    case AttachSort.az:
      r.sort(byName);
    case AttachSort.za:
      r.sort((a, b) => byName(b, a));
    case AttachSort.added:
      r.sort((a, b) => a.createdAt.compareTo(b.createdAt));
  }
  return r;
}

/// Размер как в приложении: 505 Б, 268,4 КБ, 2,2 МБ.
String fileSizeLabel(int b) {
  String f(double v) => v.toStringAsFixed(1).replaceAll('.', ',');
  if (b < 1024) return tr('{0} Б', [b]);
  if (b < 1024 * 1024) return tr('{0} КБ', [f(b / 1024)]);
  return tr('{0} МБ', [f(b / 1024 / 1024)]);
}

/// Как показывать просроченные (wiki otslezhivanie-prosrochennykh-zadach): скрывать / показывать дату / отслеживать.
enum OverdueMode { hide, show, track }

/// На сколько дней просрочена задача (0 — не просрочена): открытая, с датой в прошлом; не заметка и не шаблон.
int overdueDays(Task t, LocalDate today) {
  final last = t.spanEnd ?? t.date; // многодневная просрочена после последнего дня
  return last == null || !t.isOpen || t.isTemplate || t.isNote || !last.isBefore(today) ? 0 : last.daysUntil(today);
}

/// Цвет плашки в режиме «Отслеживать»: 1 — серый (1–2 дня), 2 — жёлто-серый (3–4), 3 — красно-серый (5+).
int overdueLevel(int days) => days <= 0 ? 0 : days <= 2 ? 1 : days <= 4 ? 2 : 3;

/// Обратный отсчёт до крайнего срока (wiki: dedlayn). [short] — для правого края строки задачи.
String deadlineLeft(LocalDate today, LocalDate deadline, {bool short = false}) {
  final d = today.daysUntil(deadline);
  if (d == 0) return tr('сегодня');
  final n = d.abs();
  if (short) return tr('{0}{1} д', [d < 0 ? '−' : '', n]);
  final days = '$n ${plural(n, tr('день'), tr('дня'), tr('дней'))}';
  return d > 0 ? tr('осталось {0}', [days]) : tr('просрочен на {0}', [days]);
}
