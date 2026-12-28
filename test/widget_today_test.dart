import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/model.dart';
import 'package:my_planner/core/selectors.dart';
import 'package:my_planner/core/store.dart';

void main() {
  test('виджет: только невыполненные на сегодня и просроченные, вечер в конце', () {
    final d0 = LocalDate(2026, 12, 9);
    final s = Store(tasks: [
      Task(title: 'eve', date: d0, time: const LocalTime(19, 0)),
      Task(title: 'late', date: d0.addDays(-1)),
      Task(title: 'day', date: d0, time: const LocalTime(9, 0)),
      Task(title: 'done', date: d0, status: TaskStatus.done),
      Task(title: 'todayOnly', date: d0, doneToday: true),
      Task(title: 'tomorrow', date: d0.addDays(1)),
      Task(title: 'inbox'),
    ]);
    expect(widgetToday(s, d0).map((t) => t.title), ['late', 'day', 'eve']);
  });
}
