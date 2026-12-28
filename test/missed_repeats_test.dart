import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/model.dart';
import 'package:my_planner/core/selectors.dart';

void main() {
  final d0 = LocalDate(2026, 12, 9);
  Task inst(String sid, int day, {TaskStatus st = TaskStatus.open}) =>
      Task(title: '$sid$day', seriesId: sid, date: d0.addDays(day), status: st);

  String show(List<Collapsed> l) => l.map((c) => c.isCard ? '[${c.tasks.map((t) => t.title).join(',')}]' : c.task.title).join(' ');

  test('2+ пропущенных одной серии — карточка на месте первого, по дате; сегодняшний отдельно', () {
    final plain = Task(title: 'p', date: d0.addDays(-1));
    final list = [inst('a', -1), plain, inst('a', -3), inst('a', 0), inst('b', -2), inst('a', -2, st: TaskStatus.done)];
    expect(show(collapseMissedRepeats(list, d0)), '[a-3,a-1] p a0 b-2 a-2');
  });

  test('один пропущенный — обычная строка', () {
    expect(show(collapseMissedRepeats([inst('a', -1), inst('a', 0)], d0)), 'a-1 a0');
  });
}
