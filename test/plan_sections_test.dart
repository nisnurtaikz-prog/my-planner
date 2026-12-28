import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/model.dart';
import 'package:my_planner/core/selectors.dart';
import 'package:my_planner/core/store.dart';

void main() {
  final d0 = LocalDate(2026, 12, 9);

  test('14 дней, остаток декабря, следующий год (и позже)', () {
    final late = Task(title: 'late', date: d0.addDays(-1));
    final t0 = Task(title: 't0', date: d0);
    final t13 = Task(title: 't13', date: d0.addDays(13));
    final dec = Task(title: 'dec', date: LocalDate(2026, 12, 30));
    final y = Task(title: 'y', date: LocalDate(2028, 3, 1));
    final note = Task(title: 'note', date: d0, kind: TaskKind.note);
    final s = Store(tasks: [late, t0, t13, dec, y, note]);
    final p = planSections(s, d0);
    expect(p.length, 16); // 14 дней + декабрь (23–31) + 2027
    expect(p[0].tasks.map((t) => t.title), ['t0']);
    expect(p[13].tasks.map((t) => t.title), ['t13']);
    expect((p[14].from, p[14].to), (LocalDate(2026, 12, 23), LocalDate(2026, 12, 31)));
    expect(p[14].tasks.map((t) => t.title), ['dec']);
    expect(p[15].from, LocalDate(2027, 1, 1));
    expect(p[15].tasks.map((t) => t.title), ['y']);
  });

  test('конец года: месяцев нет, дни заходят в январь', () {
    final p = planSections(Store(tasks: [Task(title: 'j', date: LocalDate(2027, 1, 5))]), LocalDate(2026, 12, 25));
    expect(p.length, 15);
    expect(p[11].tasks.map((t) => t.title), ['j']); // 25 дек + 11 = 5 янв — секция дня, не года
  });

  test('перетаскивание: своя секция — дата та же, чужая — первый день', () {
    final p = planSections(Store(tasks: []), d0);
    expect(p[14].dropDate(LocalDate(2026, 12, 28)), LocalDate(2026, 12, 28));
    expect(p[14].dropDate(d0), LocalDate(2026, 12, 23));
    expect(p[2].dropDate(null), d0.addDays(2));
  });
}
