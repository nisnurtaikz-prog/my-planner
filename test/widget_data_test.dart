import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/model.dart';
import 'package:my_planner/core/store.dart';
import 'package:my_planner/core/widget_data.dart';

void main() {
  final day = LocalDate(2026, 12, 10);
  final p = Project(title: 'Дом');
  final sec = Section(projectId: p.id, title: 'S', sort: 0);
  final inS = Task(title: 'в секции', projectId: p.id, sectionId: sec.id);
  final top = Task(title: 'без секции', projectId: p.id);
  final doneP = Task(title: 'готово', projectId: p.id, status: TaskStatus.done);
  final inb = Task(title: 'входящая');
  final dated = Task(title: 'сегодня', date: day);
  final h1 = Habit(title: 'бег'), h2 = Habit(title: 'чтение'), h3 = Habit(title: 'старая', archivedAt: 1);
  final s = Store(
    tasks: [inS, top, doneP, inb, dated],
    projects: [p],
    sections: [sec],
    habits: [h1, h2, h3],
    habitMarks: {h1.id: {day: 1}, h2.id: {day: 2}},
  );
  List<String> titles(String f) => widgetList(s, day, f).tasks.map((t) => t.title).toList();

  test('папки списка: сегодня, входящие, без проекта, проект (без секции сверху, без выполненных)', () {
    expect(titles('today'), ['сегодня']);
    expect(titles('inbox'), ['входящая']);
    expect(titles('noProject'), ['сегодня']);
    expect(widgetList(s, day, 'project:${p.id}').title, 'Дом');
    expect(titles('project:${p.id}'), ['без секции', 'в секции']);
  });

  test('пропавший проект — «Сегодня»', () {
    final r = widgetList(s, day, 'project:нет');
    expect((r.title, r.folder), ('Сегодня', 'today'));
  });

  test('статус дня: частичная отметка и архивная привычка', () {
    expect(dayStatus(s, day), (tasks: 1, habits: 1));
  });

  test('подпись строки: многодневная идёт — «до …», не просрочена; после конца — красная дата начала', () {
    final span = Task(title: 'Отпуск', date: LocalDate(2026, 12, 8), endDate: LocalDate(2026, 12, 12));
    expect(widgetRowTime(span, day), (time: 'до 12 дек', late: false));
    expect(widgetRowTime(span, LocalDate(2026, 12, 13)), (time: '08 дек', late: true));
    expect(widgetRowTime(Task(date: day, time: const LocalTime(9, 30)), day), (time: '09:30', late: false));
    expect(widgetRowTime(Task(date: LocalDate(2026, 12, 9)), day), (time: '09 дек', late: true));
    expect(widgetRowTime(Task(), day), (time: '', late: false));
  });
}
