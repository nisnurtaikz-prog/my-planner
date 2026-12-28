import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/model.dart';
import 'package:my_planner/core/selectors.dart';
import 'package:my_planner/core/store.dart';

void main() {
  final d0 = LocalDate(2026, 12, 9);
  final pa = Project(title: 'A', sort: 2), pb = Project(title: 'B', sort: 1);
  final ta = Tag(title: 'ta', sort: 1), tb = Tag(title: 'tb', sort: 2);
  final late = Task(title: 'late', date: d0.addDays(-1), projectId: pa.id);
  final day = Task(title: 'day', date: d0, projectId: pb.id);
  final eve = Task(title: 'eve', date: d0, time: const LocalTime(19, 0));
  final both = Task(title: 'both', date: d0, projectId: pa.id);
  final s = Store(
    tasks: [late, day, eve, both],
    projects: [pa, pb],
    tags: [ta, tb],
    taskTags: {both.id: [tb.id, ta.id], day.id: [ta.id]},
  );
  List<String> g(TodayGroup m) => [
        for (final x in groupToday(s, today(s, d0, groupOverdue: m == TodayGroup.overdue), m))
          '${x.kind}|${x.title}|${x.tasks.map((t) => t.title).join(',')}',
      ];

  test('без группировки: просроченные в общем списке, вечер отдельно', () {
    expect(g(TodayGroup.none), [
      'main||late,day,both',
      'evening|Сегодня вечером|eve',
    ]);
  });

  test('просроченные — отдельной секцией сверху', () {
    expect(g(TodayGroup.overdue).first, 'overdue|Просроченные|late');
  });

  test('по проектам: «Без проекта» первой, затем по порядку проектов, вечер не выделяется', () {
    expect(g(TodayGroup.projects), [
      'project|Без проекта|eve',
      'project|B|day',
      'project|A|late,both',
    ]);
  });

  test('по тегам: секция первого тега задачи, «Без тега» в конце', () {
    expect(g(TodayGroup.tags), [
      'tag|ta|day',
      'tag|tb|both',
      'tag|Без тега|late,eve',
    ]);
  });
}
