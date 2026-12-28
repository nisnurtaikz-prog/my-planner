import 'model.dart';
import 'store.dart';

/// Доска «Сегодня» — своя, не связана с досками проектов (wiki kanban-v-segodnya).
const todayBoard = 'today';

List<BoardColumn> boardColumns(Store s, String board) => s.columns[board] ?? const [];

/// Колонка задачи на доске: своя, иначе первая («Новые»). null — у доски ещё нет колонок.
String? cardColumn(Store s, String board, String taskId) {
  final cols = boardColumns(s, board);
  if (cols.isEmpty) return null;
  final c = s.cards[board]?[taskId];
  return cols.any((x) => x.id == c) ? c : cols.first.id;
}

/// Задачи колонки в порядке [tasks]; подзадачи и шаблоны повторов на доске не показываются.
List<Task> columnTasks(Store s, String board, String columnId, List<Task> tasks) =>
    [for (final t in tasks) if (!t.isTemplate && t.parentId == null && cardColumn(s, board, t.id) == columnId) t];
