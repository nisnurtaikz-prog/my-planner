import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/model.dart';
import 'package:my_planner/core/project_layout.dart';
import 'package:my_planner/core/selectors.dart';
import 'package:my_planner/core/store.dart';
import 'package:my_planner/core/task_sort.dart';

void main() {
  const today = LocalDate(2026, 12, 8);
  final p = Project(title: 'P');
  var n = 0;
  Task t(String title, {LocalDate? date, LocalTime? time, int prio = Priority.medium, LocalDate? deadline, bool someday = false, bool pinned = false}) =>
      Task(title: title, projectId: p.id, date: date, time: time, priority: prio, deadline: deadline, someday: someday, pinned: pinned, sort: (n++).toDouble());

  final tasks = [
    t('Без даты'),
    t('Когда', someday: true),
    t('Будущее', date: today.addDays(2)),
    t('Просрочено', date: today.addDays(-1)),
    t('Сегодня со временем', date: today, time: const LocalTime(9, 0), prio: Priority.high),
    t('Сегодня низкий', date: today, prio: Priority.low),
    t('Высокий без даты', prio: Priority.high),
    t('Сегодня высокий', date: today, prio: Priority.high),
    t('Закреплено', pinned: true),
  ];
  final s = Store(tasks: tasks, projects: [p]);

  List<String> sorted(TaskSort k, [TaskFilter? f]) =>
      [for (final r in projectRows(s, p.id, {}, (sort: k, filter: f, today: today, templates: false))) r.task!.title];

  test('умная: закреплённые, высокий без даты, сегодня (приоритет, без времени выше), просроченные, будущие, без даты, когда-нибудь', () {
    expect(sorted(TaskSort.smart), [
      'Закреплено',
      'Высокий без даты',
      'Сегодня высокий',
      'Сегодня со временем',
      'Сегодня низкий',
      'Просрочено',
      'Будущее',
      'Без даты',
      'Когда',
    ]);
  });

  test('по времени и обратно', () {
    final fwd = sorted(TaskSort.time);
    expect(fwd.sublist(0, 4), ['Закреплено', 'Просрочено', 'Сегодня со временем', 'Сегодня низкий']);
    expect(fwd.last, 'Когда');
    final rev = sorted(TaskSort.timeRev);
    expect(rev.sublist(0, 2), ['Закреплено', 'Когда']);
    expect(rev.last, 'Просрочено');
  });

  test('приоритет: по убыванию и обратно; алфавит; пользовательская = ручной порядок', () {
    expect(sorted(TaskSort.priority).sublist(1, 4), ['Сегодня со временем', 'Высокий без даты', 'Сегодня высокий']);
    expect(sorted(TaskSort.priorityRev)[1], 'Сегодня низкий');
    expect(sorted(TaskSort.priorityRev).last, 'Сегодня высокий');
    expect(sorted(TaskSort.alpha).sublist(1, 3), ['Без даты', 'Будущее']);
    expect(sorted(TaskSort.custom).sublist(0, 3), ['Закреплено', 'Без даты', 'Когда']);
  });

  test('дедлайн: сначала с дедлайном по дате, потом без — по дате', () {
    final a = t('A', deadline: today.addDays(5));
    final b = t('B', deadline: today.addDays(1));
    final c = t('C', date: today);
    final ss = Store(tasks: [c, a, b], projects: [p]);
    List<String> by(TaskSort k) => [for (final r in projectRows(ss, p.id, {}, (sort: k, filter: null, today: today, templates: false))) r.task!.title];
    expect(by(TaskSort.deadline), ['B', 'A', 'C']);
    expect(by(TaskSort.deadlineRev), ['A', 'B', 'C']);
  });

  test('фильтр по приоритету оставляет только подходящие', () {
    expect(sorted(TaskSort.custom, const TaskFilter(priorities: {Priority.low})), ['Сегодня низкий']);
  });

  test('закреплённая сверху в «Сегодня» и во «Входящих», даже без времени', () {
    Task x(String title, {LocalDate? date, LocalTime? time, bool pinned = false}) =>
        Task(title: title, date: date, time: time, pinned: pinned, sort: (n++).toDouble());
    final st = Store(tasks: [
      x('С утра', date: today, time: const LocalTime(8, 0)),
      x('Пин', date: today, pinned: true),
      x('Вход', pinned: false),
      x('Вход пин', pinned: true),
    ]);
    expect(today_(st).map((t) => t.title), ['Пин', 'С утра']);
    expect(inbox(st).map((t) => t.title), ['Вход пин', 'Вход']);
  });
}

List<Task> today_(Store s) => today(s, const LocalDate(2026, 12, 8)).main;
