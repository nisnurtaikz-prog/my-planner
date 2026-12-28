import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/focus_review.dart';
import 'package:my_planner/core/model.dart';
import 'package:my_planner/core/selectors.dart' as sel;
import 'package:my_planner/core/store.dart';

void main() {
  final today = LocalDate(2026, 12, 9);
  int ms(LocalDate d) => DateTime(d.year, d.month, d.day).millisecondsSinceEpoch;

  test('фокус: только проект с подпроектами', () {
    final a = Project(title: 'A'), sub = Project(title: 'Sub', parentId: a.id), b = Project(title: 'B');
    final s = Store(projects: [a, sub, b], tasks: [
      Task(title: 'a', projectId: a.id, date: today),
      Task(title: 'sub', projectId: sub.id, date: today),
      Task(title: 'b', projectId: b.id, date: today),
      Task(title: 'inbox', date: today),
    ]);
    final v = focusView(s, a.id);
    expect(sel.today(v, today).main.map((t) => t.title).toSet(), {'a', 'sub'});
    expect(v.activeProjects.map((p) => p.title).toSet(), {'A', 'Sub'});
  });

  test('проверка: красный по сроку, зелёный сегодня, «Никогда» — без индикатора', () {
    final old = Project(title: 'old', createdAt: ms(today.addDays(-7)));
    final fresh = Project(title: 'fresh', createdAt: ms(today.addDays(-6)));
    final done = Project(title: 'done', createdAt: ms(today.addDays(-30)));
    final never = Project(title: 'never', createdAt: ms(today.addDays(-400)));
    final month = Project(title: 'month', createdAt: ms(today.addDays(-400)));
    final s = Store(projects: [old, fresh, done, never, month], settings: {
      'reviewed:${done.id}': '$today',
      'review:${never.id}': 'never',
      'review:${month.id}': '1m',
      'reviewed:${month.id}': '${today.addMonths(-1).addDays(1)}',
    });
    expect(reviewMark(s, old, today), ReviewMark.due);
    expect(reviewMark(s, fresh, today), ReviewMark.none);
    expect(reviewMark(s, done, today), ReviewMark.done);
    expect(reviewMark(s, never, today), ReviewMark.none);
    expect(reviewMark(s, month, today), ReviewMark.none);
    expect(reviewQueue(s, today).map((p) => p.title), ['old']);
    // Общий интервал «2 недели» — 7 дней ещё рано.
    final s2 = Store(projects: [old], settings: {'reviewInterval': '2w'});
    expect(reviewMark(s2, old, today), ReviewMark.none);
  });
}
