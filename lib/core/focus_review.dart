import 'dates.dart';
import 'model.dart';
import 'project_tree.dart';
import 'store.dart';
import 'i18n.dart';

// Режим фокуса (wiki rezhim-fokusa) и проверка проектов (wiki proverka).
// Всё хранится в настройках: focus, reviewInterval, review:<id>, reviewed:<id>.

/// Снимок, где видны только проект фокуса с подпроектами и их задачи.
/// Для списков разделов; поиск задачи по id и уведомления — по полному снимку.
Store focusView(Store s, String projectId) {
  final ids = projectSubtree(s, projectId);
  return Store(
    tasks: [for (final t in s.tasks) if (ids.contains(t.projectId)) t],
    projects: [for (final p in s.projects) if (ids.contains(p.id)) p],
    sections: [for (final x in s.sections) if (ids.contains(x.projectId)) x],
    tags: s.tags,
    taskTags: s.taskTags,
    checklist: s.checklist,
    reminders: s.reminders,
    series: s.series,
    habits: s.habits,
    habitMarks: s.habitMarks,
    attachments: s.attachments,
    favorites: s.favorites,
    savedFilters: s.savedFilters,
    settings: s.settings,
    columns: s.columns,
    cards: s.cards,
  );
}

/// Интервалы проверки (wiki: 1 неделя, 2 недели, 1 месяц, 6 месяцев, «Никогда»).
Map<String, String> get reviewIntervals => {'1w': tr('1 неделя'), '2w': tr('2 недели'), '1m': tr('1 месяц'), '6m': tr('6 месяцев'), 'never': tr('Никогда')};

/// Интервал проекта: свой или общий; пустое значение `review:<id>` — «как в общих настройках».
String reviewInterval(Store s, String projectId) {
  final own = s.setting('review:$projectId', '');
  return own.isNotEmpty ? own : s.setting('reviewInterval', '1w');
}

LocalDate? lastReview(Store s, String projectId) => LocalDate.tryParse(s.settings['reviewed:$projectId']);

/// Дата следующей проверки; null — «Никогда». Ни разу не проверен — отсчёт от создания.
LocalDate? nextReview(Store s, Project p) {
  final base = lastReview(s, p.id) ?? LocalDate.fromDateTime(DateTime.fromMillisecondsSinceEpoch(p.createdAt));
  return switch (reviewInterval(s, p.id)) {
    '1w' => base.addDays(7),
    '2w' => base.addDays(14),
    '1m' => base.addMonths(1),
    '6m' => base.addMonths(6),
    _ => null,
  };
}

enum ReviewMark { due, done, none }

/// Красный — дата проверки наступила или прошла, зелёный — проверен сегодня, иначе без индикатора.
ReviewMark reviewMark(Store s, Project p, LocalDate today) {
  if (lastReview(s, p.id) == today) return ReviewMark.done;
  final n = nextReview(s, p);
  return n != null && !n.isAfter(today) ? ReviewMark.due : ReviewMark.none;
}

/// Проекты, ждущие проверки, в порядке дерева меню (вложенные — сразу за родителем).
List<Project> reviewQueue(Store s, LocalDate today) {
  final all = {for (final p in s.activeProjects) p.id};
  return [
    for (final r in projectTreeRows(s, all))
      if (reviewMark(s, r.project, today) == ReviewMark.due) r.project,
  ];
}
