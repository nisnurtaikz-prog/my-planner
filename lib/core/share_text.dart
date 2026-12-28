import 'dates.dart';
import 'model.dart';
import 'project_layout.dart';
import 'project_tree.dart';
import 'store.dart';
import 'i18n.dart';

/// «Поделиться» (#54): задача и проект простым текстом для мессенджеров. Даты абсолютные — получатель прочтёт позже.
String _day(LocalDate d) => '${d.day} ${tr(ruMonthsGen[d.month - 1])} ${d.year}';

String _when(Task t) => [
      if (t.someday) tr('когда-нибудь'),
      if (t.date != null) [_day(t.date!), if (t.time != null) '${t.time}'].join(', '),
      if (t.deadline != null) tr('дедлайн {0}', [_day(t.deadline!)]),
    ].join(' · ');

String _mark(Task t) => t.isDone ? '✓ ' : t.status == TaskStatus.cancelled ? '✗ ' : '';

String taskShareText(Task t, List<ChecklistItem> checklist, [List<Task> subtasks = const []]) => [
      '${_mark(t)}${t.title}',
      if (_when(t).isNotEmpty) _when(t),
      if (t.notes.trim().isNotEmpty) '\n${t.notes.trim()}',
      if (checklist.isNotEmpty) '',
      for (final c in checklist) '${c.done ? '☑' : '☐'} ${c.title}',
      if (subtasks.isNotEmpty) '',
      for (final k in subtasks) '• ${_mark(k)}${k.title}',
    ].join('\n');

String projectShareText(Store s, String projectId) {
  final out = <String>[];
  void task(Task t, String indent) {
    final w = _when(t);
    out.add('$indent• ${_mark(t)}${t.title}${w.isEmpty ? '' : ' — $w'}');
    for (final k in s.childrenOf(t.id)) {
      task(k, '$indent  ');
    }
  }

  void project(String pid, int level) {
    out.add('${'#' * level} ${s.project(pid)?.title ?? ''}');
    for (final t in sectionTasks(s, pid, null)) {
      task(t, '');
    }
    for (final sec in sectionsOf(s, pid)) {
      out.add('\n${sec.title}:');
      for (final t in sectionTasks(s, pid, sec.id)) {
        task(t, '');
      }
    }
    for (final k in projectChildren(s, pid)) {
      out.add('');
      project(k.id, level + 1);
    }
  }

  project(projectId, 1);
  return out.join('\n').substring(2); // без «# » у самого проекта
}

/// Текст из системного меню «Поделиться»: первая строка — название, остальное — заметка.
({String title, String notes}) taskFromSharedText(String text) {
  final s = text.trim();
  final i = s.indexOf('\n');
  return i < 0 ? (title: s, notes: '') : (title: s.substring(0, i).trim(), notes: s.substring(i + 1).trim());
}

/// План дня (#55, wiki raspechatat-plan-na-den): дата с днём недели, затем закреплённые, высокий, обычные, низкий
/// приоритет — как на распечатке. Отметки как на бумаге: ✓ выполнена, • завершена на сегодня, × отменена, ☐ открыта.
String dayPlanText(LocalDate day, List<Task> tasks) {
  String mark(Task t) => t.isDone ? '✓' : t.doneToday ? '•' : t.status == TaskStatus.cancelled ? '×' : '☐';
  final groups = <String, List<Task>>{tr('Закреплённые'): [], tr('Высокий приоритет'): [], tr('Обычные'): [], tr('Низкий приоритет'): []};
  for (final t in tasks) {
    groups[t.pinned ? tr('Закреплённые') : t.priority == Priority.high ? tr('Высокий приоритет') : t.priority == Priority.low ? tr('Низкий приоритет') : tr('Обычные')]!.add(t);
  }
  return [
    tr('План на {0}, {1}', [_day(day), tr(ruWeekdaysFull[day.weekday - 1])]),
    for (final e in groups.entries)
      if (e.value.isNotEmpty) ...['', '${e.key}:', for (final t in e.value) '${mark(t)} ${t.time == null ? '' : '${t.time} '}${t.title}'],
    if (tasks.isEmpty) tr('Задач нет'),
  ].join('\n');
}
