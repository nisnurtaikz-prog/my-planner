import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/cal_sync.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/model.dart';

void main() {
  final d = LocalDate(2026, 12, 20);
  var n = 0;
  String nid() => 'new${n++}';

  List<CalOp> plan(CalSyncCfg cfg, List<Task> tasks, List<CalEvent> evs, List<CalLink> links, {Set<String> claimed = const {}}) =>
      planCalSync(calId: 'c', cfg: cfg, tasks: tasks, events: evs, links: links, claimed: claimed, newId: nid);

  CalLink link(Task t, CalEvent e, CalSyncCfg cfg) => CalLink(t.id, 'c', e.id, taskToEvent(t, cfg)!.fp, e.data.fp);

  test('задача → событие: время и длительность, без времени — весь день или пропуск, без даты — нет', () {
    final cfg = CalSyncCfg(durationMin: 30);
    final t = Task(title: 'Встреча', date: d, time: const LocalTime(10, 0));
    final e = taskToEvent(t, cfg)!;
    expect((e.allDay, e.end - e.start, DateTime.fromMillisecondsSinceEpoch(e.start).hour), (false, 30 * 60000, 10));
    expect(taskToEvent(t..durationMin = 90, cfg)!.end - e.start, 90 * 60000);
    final all = taskToEvent(Task(title: 'Весь', date: d), cfg)!;
    expect((all.allDay, all.start, all.end - all.start), (true, DateTime.utc(2026, 12, 20).millisecondsSinceEpoch, 86400000));
    expect(taskToEvent(Task(title: 'x', date: d), CalSyncCfg(noTimeAllDay: false)), isNull);
    expect(taskToEvent(Task(title: 'x'), cfg), isNull);
  });

  test('событие → задача и обратно — тот же отпечаток (нет вечного пинг-понга)', () {
    final cfg = CalSyncCfg();
    for (final t in [Task(title: 'A', notes: 'n', date: d, time: const LocalTime(9, 15), durationMin: 45), Task(title: 'B', date: d)]) {
      final ev = taskToEvent(t, cfg)!;
      expect(taskToEvent(eventToTask(Task(title: ''), ev, cfg), cfg)!.fp, ev.fp);
    }
  });

  test('новые: задачи в календарь, события в задачи (проект/папка), повторы и чужие задачи — нет', () {
    final cfg = CalSyncCfg(folderId: 'inbox2', noTimeAllDay: false);
    final t = Task(title: 'T', date: d, time: const LocalTime(8, 0));
    final mine = Task(title: 'Другой календарь', date: d, time: const LocalTime(8, 0));
    final ev = CalEvent('e1', taskToEvent(Task(title: 'E', date: d, time: const LocalTime(12, 0)), cfg)!);
    final rec = CalEvent('e2', ev.data, recurring: true);
    final allDay = CalEvent('e3', taskToEvent(Task(title: 'W', date: d), CalSyncCfg())!);
    final ops = plan(cfg, [t, mine, Task(title: 'Без даты'), Task(title: 'Заметка', kind: TaskKind.note, date: d, time: const LocalTime(1, 0))],
        [ev, rec, allDay], [], claimed: {mine.id});
    expect(ops.whereType<CreateEvent>().map((o) => o.task.id), [t.id]);
    final ct = ops.whereType<CreateTask>().single;
    expect((ct.event.id, ct.task.title, ct.task.projectId, ct.task.time), ('e1', 'E', 'inbox2', const LocalTime(12, 0)));
    expect(ops.length, 2);
    // Синхронизация с проектом: новая задача — в этот проект, задачи других проектов не выгружаются.
    final p = plan(CalSyncCfg(projectId: 'work', folderId: 'x'), [t], [ev], []);
    expect((p.whereType<CreateEvent>().length, p.whereType<CreateTask>().single.task.projectId), (0, 'work'));
  });

  test('правки: задача → событие, событие → задача, обе — побеждает задача, без изменений — ничего', () {
    final cfg = CalSyncCfg();
    final t = Task(title: 'T', date: d, time: const LocalTime(8, 0));
    final e = CalEvent('e', taskToEvent(t, cfg)!);
    final l = link(t, e, cfg);
    expect(plan(cfg, [t], [e], [l]), isEmpty);

    final t2 = t.copy()..title = 'T2';
    expect(plan(cfg, [t2], [e], [l]).single, isA<UpdateEvent>().having((o) => o.data.title, 'title', 'T2'));

    final moved = CalEvent('e', taskToEvent(t.copy()..time = const LocalTime(15, 30)..title = 'Из календаря', cfg)!);
    final up = plan(cfg, [t], [moved], [l]).single as UpdateTask;
    expect((up.task.id, up.task.title, up.task.time, up.taskFp), (t.id, 'Из календаря', const LocalTime(15, 30), moved.data.fp));

    expect(plan(cfg, [t2], [moved], [l]).single, isA<UpdateEvent>());
  });

  test('удаления: событие удалено → задача в Корзину; задача удалена или ушла из области → событие удаляется', () {
    final cfg = CalSyncCfg(projectId: 'work');
    final t = Task(title: 'T', projectId: 'work', date: d, time: const LocalTime(8, 0));
    final e = CalEvent('e', taskToEvent(t, cfg)!);
    final l = link(t, e, cfg);
    expect(plan(cfg, [t], [], [l]).single, isA<LostEvent>().having((o) => o.trash, 'trash', true));
    final t2 = Task(title: 'T2', projectId: 'work', date: d, time: const LocalTime(9, 0));
    final e2 = CalEvent('e2', taskToEvent(t2, cfg)!);
    final both = [l, link(t2, e2, cfg)];
    expect(plan(cfg, [t, t2], [e2], both).whereType<LostEvent>().single.trash, true);
    expect(plan(cfg, [t, t2], [], both).map((o) => (o as LostEvent).trash), [false, false]); // пропали все — не в Корзину
    expect(plan(cfg, [t.copy()..status = TaskStatus.done], [], [l]).single, isA<LostEvent>().having((o) => o.trash, 'trash', false));
    expect(plan(cfg, [t.copy()..deletedAt = 1], [e], [l]).single, isA<DeleteEvent>());
    expect(plan(cfg, [], [e], [l]).single, isA<DeleteEvent>()); // стёрта насовсем
    expect(plan(cfg, [t.copy()..projectId = 'home'], [e], [l]).single, isA<DeleteEvent>());
    expect(plan(cfg, [t.copy()..date = null], [e], [l]).single, isA<DeleteEvent>());
  });

  test('выполненные: оставить, удалить, галочка в названии; старые выполненные не выгружаются', () {
    final t = Task(title: 'T', date: d, time: const LocalTime(8, 0));
    final done = t.copy()..status = TaskStatus.done;
    for (final (mode, expectOp) in [(CalDone.keep, null), (CalDone.delete, DeleteEvent), (CalDone.check, UpdateEvent)]) {
      final cfg = CalSyncCfg(done: mode);
      final e = CalEvent('e', taskToEvent(t, cfg)!);
      final ops = plan(cfg, [done], [e], [link(t, e, cfg)]);
      expect(ops.map((o) => o.runtimeType), expectOp == null ? isEmpty : [expectOp]);
      if (mode == CalDone.check) expect((ops.single as UpdateEvent).data.title, '✅ T');
      expect(plan(cfg, [done], [], []), isEmpty);
    }
    // Выполненную переименовали в календаре без галочки: задача меняется, событию галочка вернётся следующим проходом.
    {
      final cfg = CalSyncCfg(done: CalDone.check);
      final e = CalEvent('e', taskToEvent(done, cfg)!);
      final renamed = CalEvent('e', EvData('Новое', e.data.notes, e.data.start, e.data.end, false));
      final up = plan(cfg, [done], [renamed], [link(done, e, cfg)]).single as UpdateTask;
      expect((up.task.title, up.taskFp), ('Новое', ''));
      final again = plan(cfg, [up.task], [renamed], [CalLink(done.id, 'c', 'e', up.taskFp, renamed.data.fp)]).single as UpdateEvent;
      expect(again.data.title, '✅ Новое');
    }
    // Галочку, пришедшую из календаря, в название задачи не переносим.
    final cfg = CalSyncCfg(done: CalDone.check);
    expect(eventToTask(t, taskToEvent(done, cfg)!, cfg).title, 'T');
  });

  test('серия: в календарь — только ближайшее открытое вхождение, шаблон — нет', () {
    Task occ(int day, {TaskStatus st = TaskStatus.open}) =>
        Task(title: 'S', seriesId: 's', date: LocalDate(2026, 12, day), time: const LocalTime(7, 0), status: st);
    final tpl = occ(1)..isTemplate = true;
    final a = occ(19, st: TaskStatus.done), b = occ(21), c = occ(22);
    final ops = plan(CalSyncCfg(), [tpl, a, b, c], [], []);
    expect(ops.whereType<CreateEvent>().map((o) => o.task.id), [b.id]);
  });
}
