import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/day_layout.dart';
import 'package:my_planner/core/model.dart';

Task at(String time, {String? end, String id = ''}) =>
    Task(title: id, date: const LocalDate(2026, 12, 8), time: LocalTime.parse(time), endTime: LocalTime.tryParse(end));

void main() {
  test('непересекающиеся — каждая во всю ширину', () {
    final s = layoutDay([at('09:00', end: '10:00'), at('10:00', end: '11:00')]);
    expect(s.map((x) => (x.col, x.cols)), [(0, 1), (0, 1)]);
  });

  test('пересекающиеся встают рядом, свободная колонка переиспользуется', () {
    final s = layoutDay([
      at('09:00', end: '11:00', id: 'a'),
      at('09:30', end: '10:00', id: 'b'),
      at('10:00', end: '10:30', id: 'c'),
    ]);
    final m = {for (final x in s) x.task.title: (x.col, x.cols)};
    expect(m, {'a': (0, 2), 'b': (1, 2), 'c': (1, 2)});
  });

  test('без длительности — полчаса; без времени — не в сетке', () {
    final s = layoutDay([at('23:50'), Task(title: 'весь день', date: const LocalDate(2026, 12, 8))]);
    expect(s.length, 1);
    expect((s.first.start, s.first.end), (23 * 60 + 50, 1440));
  });

  test('перетаскивание: шаг 5 минут, границы дня, минимум 15 минут', () {
    expect(dragSpan(540, 600, 23, DragEdge.move), (start: 565, end: 625));
    expect(dragSpan(540, 600, -9999, DragEdge.move), (start: 0, end: 60));
    expect(dragSpan(540, 600, 9999, DragEdge.move), (start: 1375, end: 1435));
    expect(dragSpan(540, 600, 58, DragEdge.top), (start: 585, end: 600)); // не короче 15 минут
    expect(dragSpan(540, 600, 12, DragEdge.bottom), (start: 540, end: 610));
    expect(dragSpan(1430, 1440, 30, DragEdge.bottom), (start: 1430, end: 1435)); // у полуночи не падает
    expect(dragSpan(1430, 1440, 0, DragEdge.move), (start: 1420, end: 1435));
  });

  test('applySpan: перенос сохраняет вид длительности, растягивание задаёт конец', () {
    const d = LocalDate(2026, 12, 10);
    final hour = Task(title: 'h', date: const LocalDate(2026, 12, 8), time: LocalTime.parse('09:00'), durationMin: 60, evening: true);
    final moved = applySpan(hour, d, 600, 660, DragEdge.move);
    expect((moved.date, moved.time, moved.endTime, moved.durationMin, moved.evening), (d, LocalTime.parse('10:00'), null, 60, false));
    final res = applySpan(hour, d, 540, 630, DragEdge.bottom);
    expect((res.endTime, res.durationMin), (LocalTime.parse('10:30'), null));
    final withEnd = applySpan(at('09:00', end: '10:00'), d, 600, 660, DragEdge.move);
    expect(withEnd.endTime, LocalTime.parse('11:00'));
  });

  test('autoScrollStep: у краёв сетки крутим, над сеткой и в середине — нет', () {
    expect(autoScrollStep(50, 100, 700), 0); // палец ещё в «Весь день»
    expect(autoScrollStep(100, 100, 700), -autoScrollMax); // у самого верха — быстрее всего
    expect(autoScrollStep(124, 100, 700), -autoScrollMax / 2);
    expect(autoScrollStep(400, 100, 700), 0);
    expect(autoScrollStep(676, 100, 700), autoScrollMax / 2);
    expect(autoScrollStep(900, 100, 700), autoScrollMax); // ниже сетки — не быстрее максимума
  });

  test('applySpan из «Весь день»: задача без времени получает время и сохраняет длительность', () {
    const d = LocalDate(2026, 12, 10);
    final allDay = Task(title: 'a', date: d, durationMin: 45);
    final n = applySpan(allDay, d, 600, 645, DragEdge.move);
    expect((n.time, n.endTime, n.durationMin), (LocalTime.parse('10:00'), null, 45));
  });

  test('shiftDays: многодневная едет целиком, однодневная — просто дата', () {
    final mon = LocalDate(2026, 12, 14), wed = LocalDate(2026, 12, 16);
    final span = shiftDays(Task(title: 'Отпуск', date: mon, endDate: wed), 2);
    expect((span.date, span.spanEnd), (LocalDate(2026, 12, 16), LocalDate(2026, 12, 18)));
    final one = shiftDays(Task(date: wed), -1);
    expect((one.date, one.endDate), (LocalDate(2026, 12, 15), null));
  });
}
