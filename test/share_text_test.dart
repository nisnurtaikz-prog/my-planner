import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/model.dart';
import 'package:my_planner/core/share_text.dart';
import 'package:my_planner/core/store.dart';

void main() {
  test('задача: название, дата, заметка, чек-лист, подзадачи', () {
    final t = Task(title: 'Купить', notes: ' молоко \n', date: LocalDate(2026, 12, 12), time: LocalTime(15, 0), deadline: LocalDate(2026, 12, 20));
    final c = [ChecklistItem(taskId: t.id, title: 'хлеб'), ChecklistItem(taskId: t.id, title: 'сыр', done: true)];
    final k = Task(title: 'чек', status: TaskStatus.done);
    expect(taskShareText(t, c, [k]),
        'Купить\n12 декабря 2026, 15:00 · дедлайн 20 декабря 2026\n\nмолоко\n\n☐ хлеб\n☑ сыр\n\n• ✓ чек');
    expect(taskShareText(Task(title: 'X'), const []), 'X');
  });

  test('проект: задачи без секции, секции, подзадачи, подпроект', () {
    final p = Project(title: 'P');
    final sub = Project(title: 'Sub', parentId: p.id);
    final sec = Section(projectId: p.id, title: 'A');
    final r1 = Task(title: 'r1', projectId: p.id, sort: 0, date: LocalDate(2026, 1, 5));
    final r2 = Task(title: 'r2', projectId: p.id, sort: 1, parentId: r1.id);
    final a1 = Task(title: 'a1', projectId: p.id, sectionId: sec.id);
    final s1 = Task(title: 's1', projectId: sub.id);
    final s = Store(tasks: [r1, r2, a1, s1], projects: [p, sub], sections: [sec]);
    expect(projectShareText(s, p.id), 'P\n• r1 — 5 января 2026\n  • r2\n\nA:\n• a1\n\n## Sub\n• s1');
  });

  test('принятый текст: первая строка — название, остальное — заметка', () {
    expect(taskFromSharedText('  Позвонить\nномер 123\nдо обеда '), (title: 'Позвонить', notes: 'номер 123\nдо обеда'));
    expect(taskFromSharedText('https://x.ru'), (title: 'https://x.ru', notes: ''));
  });

  test('план дня: дата, группы распечатки, отметки, пустой день', () {
    final day = LocalDate(2026, 12, 10); // четверг
    final tasks = [
      Task(title: 'обед', time: LocalTime(13, 0)),
      Task(title: 'отчёт', priority: Priority.high, status: TaskStatus.done),
      Task(title: 'зал', priority: Priority.low, doneToday: true),
      Task(title: 'звонок', pinned: true, priority: Priority.low, status: TaskStatus.cancelled),
      Task(title: 'почта', priority: Priority.none),
    ];
    expect(dayPlanText(day, tasks),
        'План на 10 декабря 2026, четверг\n\nЗакреплённые:\n× звонок\n\nВысокий приоритет:\n✓ отчёт\n\n'
        'Обычные:\n☐ 13:00 обед\n☐ почта\n\nНизкий приоритет:\n• зал');
    expect(dayPlanText(day, const []), 'План на 10 декабря 2026, четверг\nЗадач нет');
  });
}
