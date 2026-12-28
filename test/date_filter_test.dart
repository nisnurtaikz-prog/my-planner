import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/model.dart';
import 'package:my_planner/core/project_layout.dart';
import 'package:my_planner/core/selectors.dart';
import 'package:my_planner/core/store.dart';
import 'package:my_planner/core/task_sort.dart';

void main() {
  const today = LocalDate(2026, 12, 8); // вторник
  final p = Project(title: 'P');
  int ms(LocalDate d) => DateTime(d.year, d.month, d.day, 12).millisecondsSinceEpoch;
  final tasks = [
    Task(title: 'Сегодня', projectId: p.id, date: today, createdAt: ms(today.addDays(-10))),
    Task(title: 'Вс', projectId: p.id, date: const LocalDate(2026, 12, 13), deadline: const LocalDate(2026, 12, 20), createdAt: ms(today)),
    Task(title: 'След. месяц', projectId: p.id, date: const LocalDate(2027, 1, 31), createdAt: ms(today)),
    Task(title: 'Без даты', projectId: p.id, createdAt: ms(today)),
    Task(title: 'Когда', projectId: p.id, someday: true, createdAt: ms(today)),
    Task(title: 'Сделано вчера', projectId: p.id, status: TaskStatus.done, completedAt: ms(today.addDays(-1)), createdAt: ms(today)),
    Task(title: 'Шаблон', projectId: p.id, date: today, isTemplate: true, seriesId: 's1', createdAt: ms(today)),
  ];
  final s = Store(tasks: tasks, projects: [p]);

  List<String> by(TaskFilter f) => [for (final r in projectRows(s, p.id, {}, (sort: TaskSort.alpha, filter: f, today: today, templates: false))) r.task!.title];
  TaskFilter start(DateCond c) => TaskFilter(dates: {DateField.start: c});

  test('гибкие варианты даты старта', () {
    expect(by(start(const DateCond.preset(DatePreset.today))), ['Сегодня']);
    expect(by(start(const DateCond.preset(DatePreset.thisWeek))), ['Вс', 'Сегодня']); // пн 7 – вс 13
    expect(by(start(const DateCond.preset(DatePreset.nextMonth))), ['След. месяц']);
    expect(by(start(const DateCond.preset(DatePreset.none))), ['Без даты', 'Сделано вчера']);
    expect(by(start(const DateCond.preset(DatePreset.someday))), ['Когда']);
  });

  test('жёсткий период и произвольный относительно сегодня', () {
    expect(by(start(const DateCond.range(LocalDate(2026, 12, 9), LocalDate(2026, 12, 31)))), ['Вс']);
    expect(by(start(const DateCond.relative(0, 5))), ['Вс', 'Сегодня']);
    expect(by(start(const DateCond.relative(3, 0))), ['Сегодня']);
  });

  test('создание, выполнение, крайний срок; поля складываются по «И»', () {
    expect(by(const TaskFilter(dates: {DateField.created: DateCond.relative(30, 0)})).length, 6);
    expect(by(const TaskFilter(dates: {DateField.created: DateCond.preset(DatePreset.today)})), isNot(contains('Сегодня')));
    expect(by(const TaskFilter(dates: {DateField.done: DateCond.preset(DatePreset.yesterday)})), ['Сделано вчера']);
    expect(by(const TaskFilter(dates: {DateField.deadline: DateCond.preset(DatePreset.none)})), isNot(contains('Вс')));
    expect(
        by(const TaskFilter(dates: {
          DateField.start: DateCond.preset(DatePreset.thisWeek),
          DateField.deadline: DateCond.relative(0, 30),
        })),
        ['Вс']);
  });

  test('шаблоны видны только при статусе «Шаблоны»', () {
    expect(by(const TaskFilter()), isNot(contains('Шаблон')));
    expect(by(const TaskFilter(statuses: {'template'})), ['Шаблон']);
    expect(by(const TaskFilter(statuses: {'template', 'done'})), ['Сделано вчера', 'Шаблон']);
  });

  test('JSON туда-обратно', () {
    const f = TaskFilter(statuses: {'template'}, dates: {
      DateField.start: DateCond.preset(DatePreset.thisWeek),
      DateField.created: DateCond.range(LocalDate(2026, 1, 1), LocalDate(2026, 2, 1)),
      DateField.deadline: DateCond.relative(2, 7),
    });
    final g = TaskFilter.fromJson(f.toJson());
    expect(g.dates, f.dates);
    expect(g.activeCount, 4);
  });

  test('у прошедших полей нет будущих вариантов', () {
    expect(presetsFor(DateField.done), isNot(contains(DatePreset.tomorrow)));
    expect(presetsFor(DateField.created), isNot(contains(DatePreset.none)));
    expect(presetsFor(DateField.start), contains(DatePreset.someday));
  });

  test('раздел «Фильтр»: по умолчанию активные, статусы открывают архив и корзину, проекты', () {
    final q = Project(title: 'Q');
    final all = [
      ...tasks,
      Task(title: 'Входящая', createdAt: ms(today)),
      Task(title: 'В архиве', projectId: q.id, archivedAt: ms(today), createdAt: ms(today)),
      Task(title: 'Удалена', projectId: q.id, deletedAt: ms(today), createdAt: ms(today)),
      Task(title: 'Повтор 1', projectId: q.id, seriesId: 's2', date: today, createdAt: ms(today)),
      Task(title: 'Повтор 2', projectId: q.id, seriesId: 's2', date: today.addDays(1), createdAt: ms(today)),
    ];
    final st = Store(tasks: all, projects: [p, q]);
    List<String> f(TaskFilter x) => [for (final t in filterView(st, x, today)) t.title]..sort();
    expect(f(const TaskFilter()), ['Без даты', 'Вс', 'Входящая', 'Когда', 'Повтор 1', 'Сегодня', 'След. месяц']);
    expect(f(const TaskFilter(statuses: {'archived', 'deleted'})), ['В архиве', 'Удалена']);
    expect(f(TaskFilter(projectIds: {q.id})), ['Повтор 1']);
    expect(f(const TaskFilter(projectIds: {''})), ['Входящая']); // «Без проекта»
    expect(f(TaskFilter(projectIds: {p.id}, statuses: const {'done', 'template'})), ['Сделано вчера', 'Шаблон']);
  });
}
