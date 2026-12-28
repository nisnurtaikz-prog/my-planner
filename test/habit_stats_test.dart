import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/habit_stats.dart';

void main() {
  const today = LocalDate(2026, 12, 8);
  LocalDate ago(int n) => today.addDays(-n);

  test('серия: частично = 0,5, пустое сегодня не обрывает, пропуск обрывает', () {
    final m = {ago(1): 1, ago(2): 2, ago(3): 1, ago(5): 1, ago(6): 1, ago(7): 1, ago(8): 1};
    final s = habitStats(m, today);
    expect(s.current, 2.5);
    expect(s.max, 4);
    expect(s.total, 6.5);
    expect(fmtScore(s.current), '2,5');
    expect(fmtScore(s.max), '4');
  });

  test('отмеченное сегодня входит в серию; будущее не считается', () {
    final s = habitStats({today: 1, ago(1): 1, today.addDays(1): 1}, today);
    expect(s.current, 2);
    expect(s.total, 2);
  });

  test('процент: только дни с появления привычки', () {
    expect(habitPercent({today: 1, ago(1): 2}, today, 7, ago(1)), 75);
    expect(habitPercent({}, today, 30, today), 0);
    // отметки задним числом раньше даты создания тоже учитываются
    expect(habitPercent({ago(3): 1}, today, 7, today), 25);
  });
}
