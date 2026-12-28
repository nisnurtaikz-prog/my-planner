/// Помодоро и секундомер (wiki: pomodoro, statistika-pomodoro). Чистая логика на отметках времени
/// (мс UTC): остаток считается от [PomoState.endsAt], поэтому таймер «идёт» и пока приложение спит.
library;

import 'dart:math';

enum PomoPhase { work, shortBreak, longBreak }

class PomoConfig {
  final int workMin, shortMin, longMin, longEvery;
  final bool autoNext;
  const PomoConfig({this.workMin = 25, this.shortMin = 5, this.longMin = 15, this.longEvery = 4, this.autoNext = false});

  int ms(PomoPhase p) => 60000 * switch (p) { PomoPhase.work => workMin, PomoPhase.shortBreak => shortMin, PomoPhase.longBreak => longMin };
}

/// Отрезок работы для статистики: [completed] — интервал отработан целиком.
typedef FocusSpan = ({int start, int end, bool completed});

class PomoState {
  final PomoPhase phase;
  final int done; // завершённых рабочих интервалов в текущей серии
  final int? endsAt; // не null — идёт отсчёт
  final int leftMs; // остаток, пока стоит
  final int? spanStart; // начало текущего отрезка отсчёта

  const PomoState(this.phase, this.done, this.endsAt, this.leftMs, this.spanStart);
  factory PomoState.initial(PomoConfig c, {int done = 0}) => PomoState(PomoPhase.work, done, null, c.ms(PomoPhase.work), null);

  bool get running => endsAt != null;
  bool get isWork => phase == PomoPhase.work;
  int left(int now) => running ? max(0, endsAt! - now) : leftMs;

  PomoState start(int now) => running ? this : PomoState(phase, done, now + leftMs, leftMs, now);

  /// Пауза: остаток замораживается, отработанный кусок работы — в статистику.
  (PomoState, FocusSpan?) pause(int now) =>
      running ? (PomoState(phase, done, null, left(now), null), _span(now)) : (this, null);

  /// «Стоп» (wiki): во время работы интервал начинается заново, во время отдыха — сразу следующий рабочий.
  (PomoState, FocusSpan?) stop(int now, PomoConfig c) => (PomoState.initial(c, done: done), running ? _span(now) : null);

  /// «Сбросить этот таймер»: серия с нуля.
  (PomoState, FocusSpan?) reset(int now, PomoConfig c) => (PomoState.initial(c), running ? _span(now) : null);

  FocusSpan? _span(int now) =>
      isWork && spanStart != null && now > spanStart! ? (start: spanStart!, end: min(now, endsAt!), completed: false) : null;

  /// Прокрутить все интервалы, закончившиеся к [now]. Длинный перерыв — после каждого [PomoConfig.longEvery]-го.
  (PomoState, List<FocusSpan>) advance(int now, PomoConfig c) {
    var s = this;
    final spans = <FocusSpan>[];
    while (s.running && now >= s.endsAt!) {
      final end = s.endsAt!;
      var done = s.done;
      PomoPhase next;
      if (s.isWork) {
        spans.add((start: s.spanStart ?? end - c.ms(PomoPhase.work), end: end, completed: true));
        done++;
        next = done % max(1, c.longEvery) == 0 ? PomoPhase.longBreak : PomoPhase.shortBreak;
      } else {
        next = PomoPhase.work;
      }
      final dur = c.ms(next);
      s = c.autoNext ? PomoState(next, done, end + dur, dur, end) : PomoState(next, done, null, dur, null);
    }
    return (s, spans);
  }

  /// Будущие концы интервалов (для уведомлений): момент и фаза, которая закончится.
  List<(int, PomoPhase)> upcoming(PomoConfig c, {int limit = 8}) {
    final out = <(int, PomoPhase)>[];
    var s = this;
    while (s.running && out.length < limit) {
      out.add((s.endsAt!, s.phase));
      s = s.advance(s.endsAt!, c).$1;
    }
    return out;
  }

  Map<String, Object?> toJson() => {'p': phase.index, 'd': done, 'e': endsAt, 'l': leftMs, 's': spanStart};
  static PomoState fromJson(Map<String, dynamic> j) =>
      PomoState(PomoPhase.values[j['p'] as int], j['d'] as int, j['e'] as int?, j['l'] as int, j['s'] as int?);
}

class WatchState {
  final int? since; // не null — идёт
  final int accMs;
  const WatchState([this.since, this.accMs = 0]);

  bool get running => since != null;
  int elapsed(int now) => accMs + (running ? now - since! : 0);
  WatchState start(int now) => running ? this : WatchState(now, accMs);
  (WatchState, FocusSpan?) pause(int now) =>
      running ? (WatchState(null, elapsed(now)), now > since! ? (start: since!, end: now, completed: false) : null) : (this, null);

  Map<String, Object?> toJson() => {'w': since, 'a': accMs};
  static WatchState fromJson(Map<String, dynamic> j) => WatchState(j['w'] as int?, j['a'] as int? ?? 0);
}

/// Сводка по строкам `timer_sessions`: завершённые помидорки и секунды в фокусе (помодоро + секундомер).
({int pomos, int sec}) sumSessions(Iterable<Map<String, Object?>> rows, {int? since, int? until, String? taskId}) {
  var pomos = 0, sec = 0;
  for (final r in rows) {
    final at = r['started_at'] as int;
    if (since != null && at < since) continue;
    if (until != null && at >= until) continue;
    if (taskId != null && r['task_id'] != taskId) continue;
    sec += r['duration_sec'] as int;
    if (r['kind'] == 'pomodoro' && r['completed'] == 1) pomos++;
  }
  return (pomos: pomos, sec: sec);
}

/// Периоды графика «Время на задачи» (statistika-pomodoro__statistika-pomodoro-04).
enum StatPeriod { today, yesterday, week, month, quarter, year, custom }

/// [from, to) в полночах. Границы — как на референсе: неделя 23–29 авг, месяц 30 июл–29 авг,
/// квартал 29 мая–29 авг, год 29 авг 2024–29 авг 2025 (при «сегодня» 29 авг 2025).
(DateTime, DateTime) periodRange(StatPeriod p, DateTime today) {
  final d = DateTime(today.year, today.month, today.day);
  final end = DateTime(d.year, d.month, d.day + 1);
  return switch (p) {
    StatPeriod.today || StatPeriod.custom => (d, end),
    StatPeriod.yesterday => (DateTime(d.year, d.month, d.day - 1), d),
    StatPeriod.week => (DateTime(d.year, d.month, d.day - 6), end),
    StatPeriod.month => (DateTime(d.year, d.month - 1, d.day + 1), end),
    StatPeriod.quarter => (DateTime(d.year, d.month - 3, d.day), end),
    StatPeriod.year => (DateTime(d.year - 1, d.month, d.day), end),
  };
}

/// Начала столбцов: до 31 дня — по дням, до 100 (квартал) — по неделям, дальше — по месяцам (от [from]).
List<DateTime> bucketStarts(DateTime from, DateTime to) {
  final days = DateTime.utc(to.year, to.month, to.day).difference(DateTime.utc(from.year, from.month, from.day)).inDays;
  final out = <DateTime>[];
  for (var i = 0, s = from; s.isBefore(to); i++) {
    out.add(s);
    s = days <= 31
        ? DateTime(from.year, from.month, from.day + i + 1)
        : days <= 100
            ? DateTime(from.year, from.month, from.day + 7 * (i + 1))
            : DateTime(from.year, from.month + i + 1, from.day);
  }
  return out;
}

/// Секунды по столбцам [starts] (последний кончается в [to]); с [byHour] — 24 столбца по часу начала.
/// shortcut: отрезок целиком относится к часу/дню начала — сессии через полночь не делятся.
List<int> sumBuckets(Iterable<Map<String, Object?>> rows, List<DateTime> starts, DateTime to, {bool byHour = false}) {
  final out = List.filled(byHour ? 24 : starts.length, 0);
  if (starts.isEmpty) return out;
  final lo = starts.first.millisecondsSinceEpoch, hi = to.millisecondsSinceEpoch;
  final edges = [for (final s in starts.skip(1)) s.millisecondsSinceEpoch];
  for (final r in rows) {
    final at = r['started_at'] as int;
    if (at < lo || at >= hi) continue;
    final i = byHour ? DateTime.fromMillisecondsSinceEpoch(at).hour : edges.where((e) => e <= at).length;
    out[i] += r['duration_sec'] as int;
  }
  return out;
}

/// Помидорки по дням [starts] (сутки от каждой даты).
List<int> pomosByDay(Iterable<Map<String, Object?>> rows, List<DateTime> days) => [
      for (final d in days)
        sumSessions(rows, since: d.millisecondsSinceEpoch, until: DateTime(d.year, d.month, d.day + 1).millisecondsSinceEpoch).pomos,
    ];

/// «45:00», «1:02:03». Обратный отсчёт округляем вверх (00:00 — только в конце), секундомер — вниз.
String fmtClock(int ms, {bool up = true}) {
  final t = up ? (ms / 1000).ceil() : ms ~/ 1000;
  final h = t ~/ 3600, m = t % 3600 ~/ 60, s = t % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
}
