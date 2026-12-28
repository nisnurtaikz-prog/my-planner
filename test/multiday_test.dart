import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/cal_sync.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/day_layout.dart';
import 'package:my_planner/core/model.dart';
import 'package:my_planner/core/selectors.dart' as sel;
import 'package:my_planner/core/store.dart';

/// Многодневные задачи (wiki calendar: «Весь день» протягиванием по дням).
void main() {
  const mon = LocalDate(2026, 12, 14), wed = LocalDate(2026, 12, 16);
  Task span() => Task(title: 'Отпуск', date: mon, endDate: wed);

  test('spanEnd: только без времени и с концом позже начала', () {
    expect(span().spanEnd, wed);
    expect((span()..time = const LocalTime(9, 0)).spanEnd, isNull);
    expect(Task(date: wed, endDate: mon).spanEnd, isNull);
    expect([for (var i = -1; i < 4; i++) span().onDay(mon.addDays(i))], [false, true, true, true, false]);
  });

  test('сохраняется в карте задачи', () => expect(Task.fromMap(span().toMap()).endDate, wed));

  test('календарь: на каждом дне; в сетку со временем — однодневная', () {
    final s = Store(tasks: [span()]);
    expect([for (var i = 0; i < 4; i++) calendarDay(s, mon.addDays(i)).length], [1, 1, 1, 0]);
    final moved = applySpan(span(), wed, 600, 630, DragEdge.move);
    expect((moved.endDate, moved.spanEnd), (null, null));
  });

  test('«Сегодня» и Планы: идущая — не просрочена и в сегодняшнем дне; после конца — просрочена', () {
    final s = Store(tasks: [span()]);
    final tue = mon.addDays(1);
    final tv = sel.today(s, tue, groupOverdue: true);
    expect((tv.overdue.length, tv.main.length), (0, 1));
    expect(overdueDays(span(), tue), 0);
    expect(overdueDays(span(), wed.addDays(2)), 2);
    expect(sel.today(s, wed.addDays(1), groupOverdue: true).overdue.length, 1);
    expect(sel.planSections(s, tue).first.tasks.length, 1);
    expect(sel.plansCounts(s, mon, mon.addDays(6)), {mon: 1, tue: 1, wed: 1});
  });

  test('календарь телефона: событие на весь день на 3 дня и обратно', () {
    final cfg = CalSyncCfg();
    final ev = taskToEvent(span(), cfg)!;
    expect((ev.allDay, ev.end - ev.start), (true, 3 * 86400000));
    final back = eventToTask(Task(), ev, cfg);
    expect((back.date, back.endDate), (mon, wed));
    expect(eventToTask(Task(), taskToEvent(Task(date: mon), cfg)!, cfg).endDate, isNull);
  });
}
