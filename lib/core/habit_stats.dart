import 'dates.dart';

/// Статистика привычки по отметкам (wiki: treker-privychek): выполнено = 1, частично = 0,5,
/// пусто прерывает серию.
/// Тап по отметке (wiki treker-privychek): 0 пусто → 1 выполнено → 2 частично → 0. Общая для экрана и виджета.
int nextMark(int? s) => switch (s) { 1 => 2, 2 => 0, _ => 1 };

double markWeight(int? state) => switch (state) { 1 => 1.0, 2 => 0.5, _ => 0.0 };

class HabitStats {
  final double current, max, total;
  const HabitStats(this.current, this.max, this.total);
}

HabitStats habitStats(Map<LocalDate, int> marks, LocalDate today) {
  double total = 0, max = 0, run = 0;
  LocalDate? prev;
  for (final d in marks.keys.where((d) => !d.isAfter(today)).toList()..sort()) {
    final w = markWeight(marks[d]);
    if (w == 0) continue;
    total += w;
    run = prev != null && prev.daysUntil(d) == 1 ? run + w : w;
    if (run > max) max = run;
    prev = d;
  }
  // Текущая серия: сегодняшний день ещё идёт, поэтому пустое «сегодня» серию не обрывает.
  double current = 0;
  var d = marks[today] == null ? today.addDays(-1) : today;
  while (markWeight(marks[d]) > 0) {
    current += markWeight(marks[d]);
    d = d.addDays(-1);
  }
  return HabitStats(current, max, total);
}

/// Процент выполнения за последние [days] дней по сегодня. Дни до появления привычки
/// (создание или первая отметка) не считаются, чтобы новая привычка не начинала с 3%.
int habitPercent(Map<LocalDate, int> marks, LocalDate today, int days, LocalDate created) {
  var start = today.addDays(1 - days);
  final first = marks.keys.fold<LocalDate>(created, (a, b) => b.isBefore(a) ? b : a);
  if (start.isBefore(first)) start = first;
  final n = start.daysUntil(today) + 1;
  if (n <= 0) return 0;
  double sum = 0;
  for (var i = 0; i < n; i++) {
    sum += markWeight(marks[start.addDays(i)]);
  }
  return (sum * 100 / n).round();
}

/// «5», «4,5» — серии и счёт с половинками.
String fmtScore(double v) => v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(1).replaceAll('.', ',');
