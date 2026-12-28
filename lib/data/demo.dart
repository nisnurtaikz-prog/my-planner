import '../core/dates.dart';
import '../core/model.dart';
import '../core/recurrence.dart';
import 'repo.dart';

/// Демо-данные (#56): показать разделы на живом примере. Пишутся только в отдельную демо-базу.
/// Напоминаний нет — демо не должно звонить.
Future<void> seedDemo(Repo r, LocalDate today) async {
  LocalDate d(int n) => today.addDays(n);
  Future<Task> task(String title,
      {String? project, String? section, String? parent, LocalDate? date, LocalTime? time, int prio = Priority.medium,
      LocalDate? deadline, String notes = '', bool done = false, bool pinned = false, bool someday = false,
      List<String> tags = const [], List<String> checks = const []}) async {
    final t = Task(
        title: title, notes: notes, projectId: project, sectionId: section, parentId: parent, date: date, time: time,
        priority: prio, deadline: deadline, pinned: pinned, someday: someday);
    await r.saveTask(t, tagIds: tags, checklist: [for (final c in checks) ChecklistItem(taskId: t.id, title: c)]);
    if (done) await r.setDone(t.id, true, today: today);
    return t;
  }

  final home = Tag(title: 'дом', color: 0xFF4CAF50, sort: 1), call = Tag(title: 'звонок', color: 0xFFFF9800, sort: 2);
  for (final t in [home, call]) {
    await r.saveTag(t);
  }

  final work = Project(title: 'Работа', color: 0xFF03A9F4, sort: 1);
  final trip = Project(title: 'Отпуск', color: 0xFFFF5722, icon: '✈️', sort: 2);
  final ideas = Project(title: 'Идеи', kind: ProjectKind.notebook, color: 0xFF9C27B0, sort: 3);
  for (final p in [work, trip, ideas]) {
    await r.saveProject(p);
  }
  final now = Section(projectId: work.id, title: 'В работе', sort: 1), later = Section(projectId: work.id, title: 'Потом', sort: 2);
  await r.saveSection(now);
  await r.saveSection(later);

  // Входящие: без даты и проекта.
  await task('Купить батарейки для пульта', tags: [home.id]);
  await task('Записать идею для подарка');

  // Сегодня, просроченное, вечер.
  await task('Позвонить в банк', date: d(-1), prio: Priority.high, tags: [call.id]);
  await task('Утренняя планёрка', project: work.id, section: now.id, date: today, time: const LocalTime(10, 0), pinned: true);
  await task('Подготовить отчёт', project: work.id, section: now.id, date: today, prio: Priority.high, deadline: d(2),
      notes: 'Цифры за месяц и выводы', checks: ['Собрать данные', 'Сделать графики', 'Отправить руководителю']);
  await task('Тренировка', date: today, time: const LocalTime(19, 30), tags: [home.id]);
  await task('Оплатить интернет', date: today, done: true, tags: [home.id]);

  // Проект с секциями и подзадачами.
  final site = await task('Обновить сайт', project: work.id, section: later.id, date: d(3));
  await task('Новые фото на главную', project: work.id, parent: site.id);
  await task('Проверить формы', project: work.id, parent: site.id, done: true);
  await task('Разобрать почту', project: work.id, section: later.id, prio: Priority.low, someday: true);

  // Планы на неделю вперёд.
  await task('Забронировать гостиницу', project: trip.id, date: d(1), prio: Priority.high, deadline: d(5));
  await task('Собрать чемодан', project: trip.id, date: d(6), checks: ['Документы', 'Зарядки', 'Аптечка']);
  await task('Список мест для прогулок', project: ideas.id, notes: '- набережная\n- старый город\n- рынок');

  // Повтор: каждую неделю в этот же день недели.
  final weekly = await task('Полить цветы', date: today, tags: [home.id]);
  await r.setRepeat(weekly.id, RecurrenceRule(freq: Freq.weekly, start: today, byWeekday: [today.weekday]), today: today);

  // Привычка с отметками за две недели.
  final water = Habit(title: 'Пить воду', description: '8 стаканов', color: 0xFF2196F3, sort: 1);
  final read = Habit(title: 'Читать 20 минут', color: 0xFFFFC107, sort: 2);
  await r.saveHabit(water);
  await r.saveHabit(read);
  for (var i = 1; i <= 14; i++) {
    if (i % 4 != 0) await r.setHabitMark(water.id, d(-i), 1);
    if (i % 2 == 0) await r.setHabitMark(read.id, d(-i), i % 6 == 0 ? 2 : 1);
  }
  await r.materializeAll(today);
}
