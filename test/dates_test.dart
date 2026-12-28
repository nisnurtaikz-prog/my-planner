import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/model.dart';

void main() {
  test('«Выходной» — ближайшая суббота строго после дня', () {
    // 2026-12-07 — понедельник
    for (var i = 0; i < 7; i++) {
      final d = const LocalDate(2026, 12, 7).addDays(i);
      final w = d.nextWeekend;
      expect(w.weekday, 6);
      expect(d.daysUntil(w), inInclusiveRange(1, 7));
    }
    expect(const LocalDate(2026, 12, 12).nextWeekend, const LocalDate(2026, 12, 19)); // суббота → следующая
    expect(const LocalDate(2026, 12, 13).nextWeekend, const LocalDate(2026, 12, 19)); // воскресенье
  });

  test('«Начало следующего месяца» — через конец года и с 31-го', () {
    expect(const LocalDate(2026, 12, 31).nextMonthStart, const LocalDate(2027, 1, 1));
    expect(const LocalDate(2026, 1, 31).nextMonthStart, const LocalDate(2026, 2, 1));
  });

  test('обратный отсчёт до крайнего срока', () {
    const today = LocalDate(2026, 12, 8);
    expect(deadlineLeft(today, today), 'сегодня');
    expect(deadlineLeft(today, today.addDays(1)), 'осталось 1 день');
    expect(deadlineLeft(today, today.addDays(7)), 'осталось 7 дней');
    expect(deadlineLeft(today, today.addDays(-2)), 'просрочен на 2 дня');
    expect(deadlineLeft(today, today.addDays(21), short: true), '21 д');
    expect(deadlineLeft(today, today.addDays(-3), short: true), '−3 д');
  });

  test('просрочка: дни и уровень плашки (wiki otslezhivanie-prosrochennykh-zadach)', () {
    final d0 = LocalDate(2026, 12, 9);
    int od(LocalDate? d, {bool done = false, bool note = false, bool tpl = false, bool dt = false}) => overdueDays(
        Task(title: 'x', date: d, kind: note ? TaskKind.note : TaskKind.task, isTemplate: tpl, doneToday: dt)
          ..status = done ? TaskStatus.done : TaskStatus.open,
        d0);
    expect(od(d0.addDays(-3)), 3);
    expect([od(d0), od(null), od(d0.addDays(1))], [0, 0, 0]);
    expect([od(d0.addDays(-1), done: true), od(d0.addDays(-1), note: true), od(d0.addDays(-1), tpl: true), od(d0.addDays(-1), dt: true)],
        [0, 0, 0, 0]);
    expect([for (final n in [0, 1, 2, 3, 4, 5, 30]) overdueLevel(n)], [0, 1, 1, 2, 2, 3, 3]);
  });
}
