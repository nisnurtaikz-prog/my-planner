import 'dates.dart';
import 'model.dart';
import 'project_layout.dart';
import 'selectors.dart';
import 'store.dart';
import 'i18n.dart';

/// Данные виджетов рабочего стола (wiki android-widgets), без Flutter — чтобы проверять тестом.

/// Папка «Списка задач» (настройка `widgetFolder`): today | inbox | noProject | project:<id>.
/// Проект пропал (удалён, в архиве) — «Сегодня».
({String title, List<Task> tasks, String folder}) widgetList(Store s, LocalDate day, String folder,
    {LocalTime eveningStart = const LocalTime(18, 0)}) {
  final today = (title: folderTitles[Folder.today]!, tasks: widgetToday(s, day, eveningStart: eveningStart), folder: 'today');
  if (folder == 'inbox') return (title: folderTitles[Folder.inbox]!, tasks: inbox(s).where((t) => t.isOpen).toList(), folder: folder);
  if (folder == 'noProject') {
    return (title: folderTitles[Folder.noProject]!, tasks: noProject(s).where((t) => t.isOpen).toList(), folder: folder);
  }
  if (folder.startsWith('project:')) {
    final p = s.project(folder.substring(8));
    if (p == null || p.deletedAt != null || p.archivedAt != null) return today;
    final tasks = [
      for (final sec in [null, ...sectionsOf(s, p.id).map((x) => x.id)])
        ...projectTasks(s, p.id, sectionId: sec, includeTemplates: false).where((t) => t.isOpen && !t.isNote),
    ];
    return (title: p.title, tasks: tasks, folder: folder);
  }
  return today;
}

/// Постоянные тексты виджетов (WidgetStyle.tr в TaskListWidget.kt): Kotlin получает их уже переведёнными.
const widgetTexts = [
  'Выполнить', 'Отметить привычку', 'На сегодня всё выполнено', 'Новая задача', 'Голосовой ввод', //
  'На сегодня все выполнено. Так держать!', 'Задачи: {0}', 'Привычки: {0}', 'Привычки', 'Нет привычек',
];

/// «Статус дня»: сколько задач «Сегодня» и привычек ещё не выполнено (частичная отметка — не выполнена).
({int tasks, int habits}) dayStatus(Store s, LocalDate day, {LocalTime eveningStart = const LocalTime(18, 0)}) => (
      tasks: widgetToday(s, day, eveningStart: eveningStart).length,
      habits: s.habits.where((h) => h.archivedAt == null && s.habitMarks[h.id]?[day] != 1).length,
    );

/// Подпись строки «Списка задач»: сегодня — время старта, идущая многодневная — «до 16 дек»,
/// другой день — дата («08 дек»); late — просрочена (многодневная — только после последнего дня).
({String time, bool late}) widgetRowTime(Task t, LocalDate day) {
  String short(LocalDate d) => '${d.day.toString().padLeft(2, '0')} ${tr(ruMonthsShort[d.month - 1])}';
  final d = t.date;
  if (d == null) return (time: '', late: false);
  final end = t.spanEnd;
  if (end != null && t.onDay(day)) return (time: tr('до {0}', [short(end)]), late: false);
  return (time: d == day ? t.time?.toString() ?? '' : short(d), late: (end ?? d).isBefore(day));
}
