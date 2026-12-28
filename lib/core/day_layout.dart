import 'dart:math' as math;

import 'dates.dart';
import 'model.dart';
import 'selectors.dart' show compareByTime, TaskFilter;
import 'store.dart';

/// Задачи и заметки дня для календаря (Q11: заметка с датой видна в Календаре).
/// С фильтром (wiki: «Фильтр в Календаре») архивные видны, только если в статусе выбраны архивированные.
List<Task> calendarDay(Store s, LocalDate day, {TaskFilter? filter, LocalDate? today}) => s.tasks
    .where((t) =>
        t.deletedAt == null &&
        !t.isTemplate &&
        t.onDay(day) &&
        (t.archivedAt == null || (filter?.statuses.contains('archived') ?? false)) &&
        (filter == null || filter.matches(s, t, today ?? day)))
    .toList()
  ..sort(compareByTime);

/// Что тянем у плашки: целиком или за край (wiki: время меняется шагами по 5 минут).
enum DragEdge { move, top, bottom }

const minDragMin = 15; // короче плашку растянуть нельзя
const lastMin = 1435; // 24:00 не выразить LocalTime — последний шаг дня 23:55

int snap5(int m) => (m / 5).round() * 5;

/// Новые начало и конец плашки [start]–[end] после сдвига на [dMin] минут.
({int start, int end}) dragSpan(int start, int end, int dMin, DragEdge edge) {
  final dur = (end - start).clamp(minDragMin, lastMin); // плашка у полуночи бывает длиннее остатка дня
  switch (edge) {
    case DragEdge.move:
      final s = snap5(start + dMin).clamp(0, lastMin - dur);
      return (start: s, end: s + dur);
    case DragEdge.top:
      return (start: snap5(start + dMin).clamp(0, math.max(0, end - minDragMin)), end: end);
    case DragEdge.bottom:
      return (start: start, end: snap5(end + dMin).clamp(math.min(start + minDragMin, lastMin), lastMin));
  }
}

/// Задача после перетаскивания. Перенос сохраняет то, как задана длительность (конец, «на час» или никак);
/// растягивание задаёт конец явно.
Task applySpan(Task t, LocalDate date, int start, int end, DragEdge edge) {
  final n = t.copy()
    ..date = date
    ..someday = false
    ..evening = false
    ..endDate = null // со временем задача однодневная
    ..time = LocalTime.fromMinutes(start);
  if (edge != DragEdge.move || t.endTime != null) {
    n
      ..endTime = LocalTime.fromMinutes(end)
      ..durationMin = null;
  }
  return n;
}

/// Перенос задачи «Весь день» на [n] дней: многодневная едет целиком, число дней сохраняется.
Task shiftDays(Task t, int n) {
  final end = t.spanEnd;
  return t.copy()
    ..date = t.date!.addDays(n)
    ..endDate = end?.addDays(n)
    ..someday = false;
}

const autoScrollZone = 48.0, autoScrollMax = 14.0; // px от края сетки, px за кадр

/// Шаг автопрокрутки сетки за кадр, когда палец [y] у края [top]–[bottom]: <0 вверх, >0 вниз, 0 — стоим.
/// Над сеткой (палец ещё в «Весь день») не крутим; ниже сетки — максимальная скорость.
double autoScrollStep(double y, double top, double bottom) {
  if (y < top) return 0;
  if (y < top + autoScrollZone) return -(top + autoScrollZone - y) / autoScrollZone * autoScrollMax;
  if (y > bottom - autoScrollZone) return math.min(y - (bottom - autoScrollZone), autoScrollZone) / autoScrollZone * autoScrollMax;
  return 0;
}

/// Плашка в сетке дня: минуты от полуночи и колонка среди пересекающихся.
class Slot {
  final Task task;
  final int start, end; // минуты, end > start
  int col = 0, cols = 1;
  Slot(this.task, this.start, this.end);
}

const minBlockMin = 30; // без длительности — полчаса (предположение, в wiki не указано)

/// Раскладка задач со временем: пересекающиеся встают рядом, ширина делится внутри кластера.
List<Slot> layoutDay(List<Task> tasks) {
  final slots = [
    for (final t in tasks)
      if (t.time != null)
        Slot(t, t.time!.minutes, (t.time!.minutes + (t.effectiveDuration ?? minBlockMin).clamp(15, 1440)).clamp(0, 1440)),
  ]..sort((a, b) => a.start != b.start ? a.start.compareTo(b.start) : b.end.compareTo(a.end));
  var cluster = <Slot>[];
  var clusterEnd = -1;
  void close() {
    final n = cluster.fold(0, (m, s) => s.col + 1 > m ? s.col + 1 : m);
    for (final s in cluster) {
      s.cols = n;
    }
    cluster = [];
  }

  for (final s in slots) {
    if (s.start >= clusterEnd) close();
    // Первая колонка, где предыдущая плашка уже закончилась.
    var col = 0;
    while (cluster.any((o) => o.col == col && o.end > s.start)) {
      col++;
    }
    s.col = col;
    cluster.add(s);
    if (s.end > clusterEnd) clusterEnd = s.end;
  }
  close();
  return slots;
}
