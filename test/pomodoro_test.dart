import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/pomodoro.dart';

const m = 60000;

void main() {
  const c = PomoConfig(workMin: 25, shortMin: 5, longMin: 15, longEvery: 2);

  test('старт, пауза, продолжение — остаток не теряется, отработанное в статистику', () {
    var s = PomoState.initial(c).start(0);
    expect(s.left(10 * m), 15 * m);
    final (p, span) = s.pause(10 * m);
    expect(p.running, isFalse);
    expect(p.left(99 * m), 15 * m);
    expect(span, (start: 0, end: 10 * m, completed: false));
    s = p.start(20 * m);
    expect(s.endsAt, 35 * m);
  });

  test('без автостарта: работа → короткий → работа → длинный (каждые 2)', () {
    var s = PomoState.initial(c).start(0);
    var (n, spans) = s.advance(25 * m, c);
    expect(spans.single, (start: 0, end: 25 * m, completed: true));
    expect((n.phase, n.running, n.done, n.leftMs), (PomoPhase.shortBreak, false, 1, 5 * m));
    (n, spans) = n.start(30 * m).advance(35 * m, c);
    expect(spans, isEmpty); // отдых не считается
    expect(n.phase, PomoPhase.work);
    (n, spans) = n.start(40 * m).advance(65 * m, c);
    expect((n.phase, n.done), (PomoPhase.longBreak, 2));
  });

  test('автостарт: проспали несколько интервалов — всё догоняется, концы считаются от плана', () {
    const auto = PomoConfig(workMin: 25, shortMin: 5, longMin: 15, longEvery: 2, autoNext: true);
    final (s, spans) = PomoState.initial(auto).start(0).advance(61 * m, auto);
    // 0–25 работа, 25–30 отдых, 30–55 работа, 55–70 длинный
    expect(spans.map((e) => (e.start, e.end)), [(0, 25 * m), (30 * m, 55 * m)]);
    expect((s.phase, s.endsAt, s.done), (PomoPhase.longBreak, 70 * m, 2));
    expect(PomoState.initial(auto).start(0).upcoming(auto, limit: 3).map((e) => e.$1), [25 * m, 30 * m, 55 * m]);
  });

  test('стоп: в работе — интервал заново (кусок в статистику), в отдыхе — сразу к работе', () {
    final (w, span) = PomoState.initial(c).start(0).stop(3 * m, c);
    expect((w.phase, w.leftMs, w.running), (PomoPhase.work, 25 * m, false));
    expect(span!.end, 3 * m);
    final brk = PomoState(PomoPhase.shortBreak, 1, 10 * m, 5 * m, 5 * m);
    final (b, bs) = brk.stop(6 * m, c);
    expect((b.phase, b.done, bs), (PomoPhase.work, 1, null));
  });

  test('секундомер и сводка', () {
    final (w, span) = const WatchState().start(1000).pause(61000);
    expect(w.elapsed(999999), 60000);
    expect(span!.end - span.start, 60000);
    final rows = [
      {'started_at': 10, 'task_id': 'a', 'kind': 'pomodoro', 'completed': 1, 'duration_sec': 1500},
      {'started_at': 20, 'task_id': null, 'kind': 'stopwatch', 'completed': 0, 'duration_sec': 60},
      {'started_at': 5, 'task_id': 'a', 'kind': 'pomodoro', 'completed': 0, 'duration_sec': 100},
    ];
    expect(sumSessions(rows), (pomos: 1, sec: 1660));
    expect(sumSessions(rows, taskId: 'a', since: 10), (pomos: 1, sec: 1500));
    expect(fmtClock(45 * m), '45:00');
    expect(fmtClock(1001), '00:02');
    expect(fmtClock(3723000, up: false), '1:02:03');
  });

  test('периоды статистики — границы как на референсе (сегодня 29 авг 2025)', () {
    final t = DateTime(2025, 8, 29, 14);
    expect(periodRange(StatPeriod.week, t), (DateTime(2025, 8, 23), DateTime(2025, 8, 30)));
    expect(periodRange(StatPeriod.month, t).$1, DateTime(2025, 7, 30));
    expect(periodRange(StatPeriod.quarter, t).$1, DateTime(2025, 5, 29));
    expect(periodRange(StatPeriod.year, t).$1, DateTime(2024, 8, 29));
    expect(periodRange(StatPeriod.yesterday, t), (DateTime(2025, 8, 28), DateTime(2025, 8, 29)));
  });

  test('столбцы: дни / недели / месяцы; суммы по столбцам и по часам', () {
    final (wf, wt) = periodRange(StatPeriod.week, DateTime(2025, 8, 29));
    expect(bucketStarts(wf, wt).length, 7);
    final (qf, qt) = periodRange(StatPeriod.quarter, DateTime(2025, 8, 29));
    expect(bucketStarts(qf, qt).length, 14); // 93 дня — недели
    final (yf, yt) = periodRange(StatPeriod.year, DateTime(2025, 8, 29));
    expect(bucketStarts(yf, yt).length, 13); // 29 авг 2024 … 29 авг 2025
    Map<String, Object?> r(DateTime at, int sec) => {'started_at': at.millisecondsSinceEpoch, 'duration_sec': sec, 'kind': 'pomodoro', 'completed': 1};
    final rows = [r(DateTime(2025, 8, 23, 9), 60), r(DateTime(2025, 8, 29, 9, 30), 120), r(DateTime(2025, 8, 30), 999), r(DateTime(2025, 8, 1), 5)];
    final days = bucketStarts(wf, wt);
    expect(sumBuckets(rows, days, wt), [60, 0, 0, 0, 0, 0, 120]);
    expect(sumBuckets(rows, days, wt, byHour: true)[9], 180);
    expect(pomosByDay(rows, days), [1, 0, 0, 0, 0, 0, 1]);
  });
}
