import 'dates.dart';
import 'model.dart';

/// Двусторонняя синхронизация задач с календарём телефона (#60, wiki integraciya-s-google-kalendaryami, режим
/// «Синхронизация»). Здесь только решение «что сделать» — чистая функция [planCalSync]; выполняет AppState.
///
/// Связь задача ↔ событие ([CalLink]) хранит отпечатки обеих сторон на момент прошлой синхронизации: изменилась та
/// сторона, чей отпечаток другой. Изменились обе — побеждает задача (shortcut: Android не отдаёт время изменения
/// события; синхронизация идёт сразу после каждой правки задачи, так что окно конфликта — секунды).
/// Повторяющиеся события в задачи не превращаются (решение 2026-12-14: только просмотр); из серии задач в календарь
/// уходит ближайшее открытое вхождение — обычным событием.

enum CalDone { keep, delete, check }

/// Настройки синхронизации одного календаря (wiki «Настройки синхронизации»).
class CalSyncCfg {
  String? projectId; // null — все проекты; после сохранения не меняется (wiki)
  String? folderId; // куда класть задачи из календаря при «Все проекты»; null — Входящие
  int durationMin; // длительность события у задачи без длительности
  bool noTimeAllDay; // задачи без времени: true — событие на весь день, false — не синхронизировать
  CalDone done;
  String? tagId; // тег задачам из календаря

  CalSyncCfg({this.projectId, this.folderId, this.durationMin = 60, this.noTimeAllDay = true, this.done = CalDone.keep, this.tagId});

  Map<String, Object?> toJson() =>
      {'project': projectId, 'folder': folderId, 'dur': durationMin, 'allDay': noTimeAllDay, 'done': done.name, 'tag': tagId};

  factory CalSyncCfg.fromJson(Map j) => CalSyncCfg(
        projectId: j['project'] as String?,
        folderId: j['folder'] as String?,
        durationMin: (j['dur'] as int?) ?? 60,
        noTimeAllDay: (j['allDay'] as bool?) ?? true,
        done: CalDone.values.asNameMap()[j['done']] ?? CalDone.keep,
        tagId: j['tag'] as String?,
      );

  /// Проект новой задачи из календаря: она должна попасть в область синхронизации, иначе событие тут же удалится.
  String? get newTaskProject => projectId ?? folderId;
}

/// Поля события, которые синхронизируем. Время — мс; у «весь день» — полночь UTC (как в CalendarContract).
class EvData {
  final String title, notes;
  final int start, end;
  final bool allDay;
  const EvData(this.title, this.notes, this.start, this.end, this.allDay);
  String get fp => '$title\u0001$notes\u0001$start\u0001$end\u0001${allDay ? 1 : 0}';
}

class CalEvent {
  final String id;
  final EvData data;
  final bool recurring;
  const CalEvent(this.id, this.data, {this.recurring = false});
}

class CalLink {
  final String taskId, calId, eventId, taskFp, eventFp;
  const CalLink(this.taskId, this.calId, this.eventId, this.taskFp, this.eventFp);
}

sealed class CalOp {}

class CreateEvent extends CalOp {
  final Task task;
  final EvData data;
  CreateEvent(this.task, this.data);
}

class UpdateEvent extends CalOp {
  final String eventId;
  final Task task;
  final EvData data;
  UpdateEvent(this.eventId, this.task, this.data);
}

class DeleteEvent extends CalOp {
  final String eventId, taskId;
  DeleteEvent(this.eventId, this.taskId);
}

/// Новая задача [task] из события (id задачи уже выбран); [taskFp] — отпечаток её проекции.
class CreateTask extends CalOp {
  final CalEvent event;
  final Task task;
  final String taskFp;
  CreateTask(this.event, this.task, this.taskFp);
}

class UpdateTask extends CalOp {
  final CalEvent event;
  final Task task; // уже изменённая копия
  final String taskFp;
  UpdateTask(this.event, this.task, this.taskFp);
}

/// Событие удалили в календаре: задача — в Корзину ([trash]) или только забыть связь.
class LostEvent extends CalOp {
  final String taskId;
  final bool trash;
  LostEvent(this.taskId, this.trash);
}

const _check = '✅ ';

/// Задача → событие. null — задача не синхронизируется с этим календарём.
EvData? taskToEvent(Task t, CalSyncCfg cfg) {
  final d = t.date;
  if (d == null) return null;
  final title = '${t.status == TaskStatus.done && cfg.done == CalDone.check ? _check : ''}${t.title}';
  final tm = t.time;
  if (tm == null) {
    if (!cfg.noTimeAllDay) return null;
    final s = DateTime.utc(d.year, d.month, d.day), e = t.spanEnd ?? d;
    return EvData(title, t.notes, s.millisecondsSinceEpoch, DateTime.utc(e.year, e.month, e.day + 1).millisecondsSinceEpoch, true);
  }
  final s = DateTime(d.year, d.month, d.day, tm.hour, tm.minute);
  final et = t.endTime;
  final dur = t.durationMin ?? (et != null && et.minutes > tm.minutes ? et.minutes - tm.minutes : cfg.durationMin);
  return EvData(title, t.notes, s.millisecondsSinceEpoch, s.add(Duration(minutes: dur)).millisecondsSinceEpoch, false);
}

/// Событие → поля задачи (копия [t]). Длительность пишется, только если отличается от длительности по умолчанию.
Task eventToTask(Task t, EvData e, CalSyncCfg cfg) {
  final n = t.copy()
    ..title = e.title.startsWith(_check) ? e.title.substring(_check.length) : e.title
    ..notes = e.notes;
  if (e.allDay) {
    final u = DateTime.fromMillisecondsSinceEpoch(e.start, isUtc: true);
    final last = DateTime.fromMillisecondsSinceEpoch(e.end, isUtc: true).subtract(const Duration(days: 1)); // конец события исключительный
    n
      ..date = LocalDate(u.year, u.month, u.day)
      ..endDate = last.isAfter(u) ? LocalDate(last.year, last.month, last.day) : null
      ..time = null
      ..endTime = null
      ..durationMin = null;
  } else {
    final s = DateTime.fromMillisecondsSinceEpoch(e.start);
    final dur = ((e.end - e.start) / 60000).round();
    n
      ..date = LocalDate(s.year, s.month, s.day)
      ..endDate = null
      ..time = LocalTime(s.hour, s.minute)
      ..endTime = null
      ..durationMin = dur > 0 && dur != cfg.durationMin ? dur : null;
  }
  return n;
}

/// Что сделать для календаря [calId]. [tasks] — все задачи; [claimed] — задачи, уже связанные с другими календарями
/// (задача синхронизируется только с одним); [newId] — id для новых задач.
List<CalOp> planCalSync({
  required String calId,
  required CalSyncCfg cfg,
  required List<Task> tasks,
  required List<CalEvent> events,
  required List<CalLink> links,
  required Set<String> claimed,
  required String Function() newId,
}) {
  final byId = {for (final t in tasks) t.id: t};
  final evById = {for (final e in events) e.id: e};
  final linkedTasks = {for (final l in links) l.taskId};
  final linkedEvents = {for (final l in links) l.eventId};

  // Из серии — только ближайшее открытое вхождение.
  final nextOfSeries = <String, Task>{};
  for (final t in tasks) {
    final s = t.seriesId;
    if (s == null || t.isTemplate || t.status != TaskStatus.open || t.deletedAt != null || t.date == null) continue;
    final cur = nextOfSeries[s];
    if (cur == null || t.date!.isBefore(cur.date!)) nextOfSeries[s] = t;
  }

  EvData? scoped(Task t) {
    if (t.kind != TaskKind.task || t.isTemplate || t.deletedAt != null || t.archivedAt != null || t.encrypted) return null;
    if (cfg.projectId != null && t.projectId != cfg.projectId) return null;
    switch (t.status) {
      case TaskStatus.cancelled:
        return null;
      case TaskStatus.done:
        if (cfg.done == CalDone.delete || !linkedTasks.contains(t.id)) return null; // старые выполненные не выгружаем
      case TaskStatus.open:
        if (t.seriesId != null && nextOfSeries[t.seriesId]?.id != t.id) return null;
    }
    return taskToEvent(t, cfg);
  }

  // Пропали разом все связанные события — скорее календарь очистили или пересоздали (смена аккаунта), чем удалили
  // каждое руками: задачи не трогаем, только забываем связи.
  final wiped = links.length >= 2 && links.every((l) => !evById.containsKey(l.eventId));
  final ops = <CalOp>[];
  for (final l in links) {
    final t = byId[l.taskId];
    final e = evById[l.eventId];
    if (e == null) {
      ops.add(LostEvent(l.taskId, !wiped && t != null && t.deletedAt == null && t.status == TaskStatus.open));
      continue;
    }
    final p = t == null ? null : scoped(t);
    if (p == null) {
      ops.add(DeleteEvent(e.id, l.taskId));
      continue;
    }
    if (p.fp != l.taskFp) {
      ops.add(UpdateEvent(e.id, t!, p));
    } else if (e.data.fp != l.eventFp) {
      final n = eventToTask(t!, e.data, cfg);
      // Событие не совпадает с видом задачи (галочка выполненной, длительность по умолчанию) — пустой отпечаток:
      // следующая синхронизация допишет событие.
      final pf = scoped(n)?.fp;
      ops.add(UpdateTask(e, n, pf == e.data.fp ? pf! : ''));
    }
  }
  for (final t in tasks) {
    if (linkedTasks.contains(t.id) || claimed.contains(t.id)) continue;
    if (scoped(t) case final p?) ops.add(CreateEvent(t, p));
  }
  for (final e in events) {
    if (linkedEvents.contains(e.id) || e.recurring || (e.data.allDay && !cfg.noTimeAllDay)) continue;
    final t = eventToTask(Task(id: newId(), title: '', projectId: cfg.newTaskProject), e.data, cfg);
    ops.add(CreateTask(e, t, taskToEvent(t, cfg)?.fp ?? ''));
  }
  return ops;
}
