import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/recurrence.dart';

void main() {
  const d = LocalDate.new;

  test('ежедневно каждые 3 дня', () {
    final r = RecurrenceRule(freq: Freq.daily, interval: 3, start: d(2026, 12, 1));
    expect(occurrences(r, maxDate: d(2026, 12, 10)), [d(2026, 12, 1), d(2026, 12, 4), d(2026, 12, 7), d(2026, 12, 10)]);
  });

  test('каждые 2 недели по вт и чт, старт в среду', () {
    final r = RecurrenceRule(freq: Freq.weekly, interval: 2, start: d(2026, 12, 2), byWeekday: [2, 4]);
    expect(occurrences(r, maxDate: d(2026, 12, 31)),
        [d(2026, 12, 3), d(2026, 12, 15), d(2026, 12, 17), d(2026, 12, 29), d(2026, 12, 31)]);
  });

  test('31 число = последний день месяца', () {
    final r = RecurrenceRule(freq: Freq.monthly, start: d(2027, 1, 31), byMonthDay: [31]);
    expect(occurrences(r, maxDate: d(2027, 5, 31)),
        [d(2027, 1, 31), d(2027, 2, 28), d(2027, 3, 31), d(2027, 4, 30), d(2027, 5, 31)]);
  });

  test('високосный год: 29 февраля', () {
    final r = RecurrenceRule(freq: Freq.monthly, start: d(2028, 1, 31), byMonthDay: [31]);
    expect(occurrences(r, maxDate: d(2028, 2, 29)), [d(2028, 1, 31), d(2028, 2, 29)]);
  });

  test('вторая среда месяца и последняя суббота', () {
    final r = RecurrenceRule(freq: Freq.monthly, start: d(2026, 12, 1), ordinal: 2, ordinalWeekday: 3);
    expect(occurrences(r, maxDate: d(2027, 2, 28)), [d(2026, 12, 9), d(2027, 1, 13), d(2027, 2, 10)]);
    final last = RecurrenceRule(freq: Freq.monthly, start: d(2026, 12, 1), ordinal: -1, ordinalWeekday: 6);
    expect(occurrences(last, maxDate: d(2027, 1, 31)), [d(2026, 12, 26), d(2027, 1, 30)]);
  });

  test('ежегодно 10 апреля', () {
    final r = RecurrenceRule(freq: Freq.yearly, start: d(2026, 4, 10));
    expect(occurrences(r, maxDate: d(2028, 12, 31)), [d(2026, 4, 10), d(2027, 4, 10), d(2028, 4, 10)]);
  });

  test('окончание по количеству и по дате', () {
    final c = RecurrenceRule(freq: Freq.daily, start: d(2026, 12, 1), endType: EndType.count, count: 3);
    expect(occurrences(c, maxDate: d(2027, 12, 1)).length, 3);
    final u = RecurrenceRule(freq: Freq.weekly, start: d(2026, 12, 1), endType: EndType.until, until: d(2026, 12, 20));
    expect(occurrences(u, maxDate: d(2027, 12, 1)), [d(2026, 12, 1), d(2026, 12, 8), d(2026, 12, 15)]);
  });

  test('лимит 60 экземпляров', () {
    final r = RecurrenceRule(freq: Freq.daily, start: d(2026, 1, 1));
    expect(occurrences(r, maxDate: d(2028, 1, 1)).length, 60);
  });

  test('после завершения: следующая дата от даты завершения', () {
    final r = RecurrenceRule(freq: Freq.daily, interval: 3, start: d(2026, 12, 1), afterCompletion: true);
    expect(nextAfterCompletion(r, d(2026, 12, 5)), d(2026, 12, 8));
    final w = RecurrenceRule(freq: Freq.weekly, start: d(2026, 12, 7), byWeekday: [1], afterCompletion: true);
    expect(nextAfterCompletion(w, d(2026, 12, 9)), d(2026, 12, 14));
  });

  test('json туда-обратно', () {
    final r = RecurrenceRule(
        freq: Freq.monthly, interval: 2, start: d(2026, 12, 1), ordinal: -1, ordinalWeekday: 5, endType: EndType.count, count: 4);
    final back = RecurrenceRule.fromJson(r.toJson());
    expect(back.toJson(), r.toJson());
    expect(r.describe(), 'Каждые 2 месяца (последняя пятница), 4 раза');
  });

  test('описание пресетов как на референсе', () {
    expect(RecurrenceRule(freq: Freq.weekly, start: d(2026, 8, 27)).describe(), 'Еженедельно (чт)');
    expect(RecurrenceRule(freq: Freq.monthly, start: d(2026, 8, 28)).describe(), 'Ежемесячно (28 числа)');
    expect(RecurrenceRule(freq: Freq.daily, start: d(2026, 8, 28)).describe(), 'Ежедневно');
    expect(RecurrenceRule(freq: Freq.daily, interval: 3, start: d(2026, 8, 28), endType: EndType.count, count: 5).describe(),
        'Каждые 3 дня, 5 раз');
    expect(
        RecurrenceRule(freq: Freq.daily, start: d(2026, 8, 28), endType: EndType.until, until: d(2026, 12, 31), afterCompletion: true)
            .describe(),
        'Ежедневно, до 31 дек 2026, после выполнения');
  });

  test('арифметика дат не ломается на переходе времени', () {
    expect(d(2026, 3, 28).addDays(2), d(2026, 3, 30));
    expect(d(2026, 10, 24).addDays(2), d(2026, 10, 26));
    expect(d(2027, 1, 31).addMonths(1), d(2027, 2, 28));
    expect(d(2026, 12, 7).weekday, 1);
  });
}
