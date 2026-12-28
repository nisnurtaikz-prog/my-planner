import 'package:timezone/timezone.dart' as tz;

import 'dates.dart';
import 'recurrence.dart';

/// Веб-календари (#61, wiki integraciya-s-web-kalendaryami): разбор iCal (RFC 5545) и развёртка повторов.
/// Только чтение. shortcut: повторы — то, что умеет [RecurrenceRule] (BYSETPOS, BYHOUR, «каждый пн месяца» и т. п.
/// показываются одним первым событием); пояса Windows («Russian Standard Time») считаются местным временем.

/// Время «как в файле»: дата, минуты от полуночи (null — весь день), пояс ('UTC', TZID или null — местное).
class IcsTime {
  final LocalDate date;
  final int? min;
  final String? zone;
  const IcsTime(this.date, this.min, this.zone);
}

class IcsEvent {
  final String uid, title, location, notes;
  final IcsTime start;
  final Duration duration; // для событий со временем
  final int days; // для «весь день»: сколько дней, ≥ 1
  final RecurrenceRule? rule;
  final Set<LocalDate> exdates; // даты (в поясе события) отменённых и перенесённых экземпляров
  IcsEvent({
    required this.uid,
    required this.title,
    this.location = '',
    this.notes = '',
    required this.start,
    this.duration = Duration.zero,
    this.days = 1,
    this.rule,
    Set<LocalDate>? exdates,
  }) : exdates = exdates ?? {};
  bool get allDay => start.min == null;
}

/// Событие на экране: местное время, цвет и id календаря.
class WebEvent {
  final String id, calId, title, location, notes;
  final DateTime start, end; // end у «весь день» — полночь после последнего дня
  final bool allDay;
  final int color;
  const WebEvent(this.id, this.calId, this.title, this.location, this.notes, this.start, this.end, this.allDay, this.color);
}

class _Prop {
  final String name, value;
  final Map<String, String> params;
  _Prop(this.name, this.params, this.value);
}

List<String> _unfold(String s) {
  final out = <String>[];
  for (final l in s.split(RegExp(r'\r?\n'))) {
    if ((l.startsWith(' ') || l.startsWith('\t')) && out.isNotEmpty) {
      out.last += l.substring(1);
    } else if (l.isNotEmpty) {
      out.add(l);
    }
  }
  return out;
}

_Prop? _prop(String line) {
  var quoted = false;
  for (var i = 0; i < line.length; i++) {
    final c = line[i];
    if (c == '"') quoted = !quoted;
    if (c == ':' && !quoted) {
      final head = line.substring(0, i).split(';');
      final params = <String, String>{};
      for (final p in head.skip(1)) {
        final k = p.indexOf('=');
        if (k > 0) params[p.substring(0, k).toUpperCase()] = p.substring(k + 1).replaceAll('"', '');
      }
      return _Prop(head.first.toUpperCase(), params, line.substring(i + 1));
    }
  }
  return null;
}

String _text(String v) => v.replaceAllMapped(RegExp(r'\\([nN,;\\])'), (m) => m[1]!.toLowerCase() == 'n' ? '\n' : m[1]!).trim();

final _dt = RegExp(r'^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})\d{2}(Z?))?$');

LocalDate? _date(String v) {
  final m = RegExp(r'^(\d{4})(\d{2})(\d{2})').firstMatch(v.trim());
  return m == null ? null : LocalDate.tryParse('${m[1]}-${m[2]}-${m[3]}');
}

IcsTime? _time(_Prop? p) {
  if (p == null) return null;
  final m = _dt.firstMatch(p.value.trim());
  final d = _date(p.value);
  if (m == null || d == null) return null;
  if (m[4] == null) return IcsTime(d, null, null);
  final zone = m[6] == 'Z' ? 'UTC' : p.params['TZID']?.replaceFirst(RegExp(r'^/'), '');
  return IcsTime(d, int.parse(m[4]!) * 60 + int.parse(m[5]!), zone);
}

Duration? _duration(String v) {
  final m = RegExp(r'^([+-])?P(?:(\d+)W)?(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?$').firstMatch(v.trim());
  if (m == null) return null;
  int n(int i) => int.tryParse(m[i] ?? '') ?? 0;
  final d = Duration(days: n(2) * 7 + n(3), hours: n(4), minutes: n(5), seconds: n(6));
  return m[1] == '-' ? Duration.zero : d;
}

/// Момент начала: время в поясе события → местное.
DateTime icsInstant(LocalDate d, int min, String? zone) {
  final h = min ~/ 60, mi = min % 60;
  if (zone == 'UTC') return DateTime.utc(d.year, d.month, d.day, h, mi).toLocal();
  if (zone != null) {
    try {
      final t = tz.TZDateTime(tz.getLocation(zone), d.year, d.month, d.day, h, mi);
      return DateTime.fromMillisecondsSinceEpoch(t.millisecondsSinceEpoch);
    } catch (_) {} // неизвестный пояс или база поясов не загружена — как местное
  }
  return DateTime(d.year, d.month, d.day, h, mi);
}

const _wd = ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];
const _unsupported = {'BYSETPOS', 'BYWEEKNO', 'BYYEARDAY', 'BYHOUR', 'BYMINUTE', 'BYSECOND'};

/// RRULE → [RecurrenceRule]; null — правило вне поддерживаемого (тогда событие показывается один раз).
RecurrenceRule? icsRule(String v, LocalDate start) {
  final m = <String, String>{};
  for (final kv in v.split(';')) {
    final i = kv.indexOf('=');
    if (i > 0) m[kv.substring(0, i).toUpperCase()] = kv.substring(i + 1);
  }
  var freq = const {'DAILY': Freq.daily, 'WEEKLY': Freq.weekly, 'MONTHLY': Freq.monthly, 'YEARLY': Freq.yearly}[m['FREQ']];
  if (freq == null || m.keys.any(_unsupported.contains)) return null;
  final interval = int.tryParse(m['INTERVAL'] ?? '') ?? 1;
  if (interval < 1) return null;
  final byWd = <int>[];
  int? ord, ordWd;
  for (final d in (m['BYDAY'] ?? '').split(',').where((s) => s.isNotEmpty)) {
    final x = RegExp(r'^([+-]?\d+)?(MO|TU|WE|TH|FR|SA|SU)$').firstMatch(d.trim().toUpperCase());
    if (x == null) return null;
    final wd = _wd.indexOf(x[2]!) + 1;
    if (x[1] == null) {
      byWd.add(wd);
      continue;
    }
    final o = int.parse(x[1]!);
    if (ord != null || o == 0 || o < -1 || o > 4) return null;
    ord = o;
    ordWd = wd;
  }
  if (ord != null && (byWd.isNotEmpty || freq == Freq.weekly || freq == Freq.daily)) return null;
  if (freq == Freq.daily && byWd.isNotEmpty) {
    if (interval != 1) return null;
    freq = Freq.weekly; // «по будням» = еженедельно пн–пт
  }
  if ((freq == Freq.monthly || freq == Freq.yearly) && byWd.isNotEmpty) return null;
  final byMd = <int>[];
  for (final s in (m['BYMONTHDAY'] ?? '').split(',').where((s) => s.isNotEmpty)) {
    final n = int.tryParse(s);
    if (n == null || n == 0 || n < -1 || n > 31) return null;
    byMd.add(n == -1 ? 31 : n); // 31 в RecurrenceRule — последний день месяца
  }
  if (byMd.isNotEmpty && (freq == Freq.daily || freq == Freq.weekly)) return null;
  final months = (m['BYMONTH'] ?? '').split(',').where((s) => s.isNotEmpty).toList();
  if (months.length > 1 || (months.isNotEmpty && freq != Freq.yearly)) return null;
  final month = months.isEmpty ? null : int.tryParse(months.first);
  final count = int.tryParse(m['COUNT'] ?? '');
  final until = m['UNTIL'] == null ? null : _date(m['UNTIL']!);
  return RecurrenceRule(
    freq: freq,
    interval: interval,
    start: start,
    byWeekday: byWd,
    byMonthDay: byMd,
    ordinal: ord,
    ordinalWeekday: ordWd,
    month: month,
    endType: count != null ? EndType.count : (until != null ? EndType.until : EndType.never),
    count: count,
    until: until,
  );
}

/// Название календаря из файла (X-WR-CALNAME), если есть.
String? icsName(String text) {
  for (final l in _unfold(text)) {
    final p = _prop(l);
    if (p?.name == 'X-WR-CALNAME' && p!.value.trim().isNotEmpty) return _text(p.value);
    if (p?.name == 'BEGIN' && p!.value.toUpperCase() == 'VEVENT') break;
  }
  return null;
}

/// События файла. Отменённые и отклонённые владельцем не попадают; перенесённый экземпляр (RECURRENCE-ID)
/// заменяет плановый.
List<IcsEvent> parseIcs(String text) {
  final out = <IcsEvent>[];
  final moved = <String, Set<LocalDate>>{};
  String? owner; // у Google X-WR-CALNAME основного календаря — адрес владельца
  Map<String, _Prop>? ev;
  var multi = <String, List<_Prop>>{};
  var nested = 0; // VALARM внутри VEVENT: его DURATION/DESCRIPTION не наши
  for (final line in _unfold(text)) {
    final p = _prop(line);
    if (p == null) continue;
    final v = p.value.trim().toUpperCase();
    if (p.name == 'BEGIN') {
      if (ev != null) {
        nested++;
      } else if (v == 'VEVENT') {
        ev = {};
        multi = {};
      }
      continue;
    }
    if (p.name == 'END') {
      if (nested > 0) {
        nested--;
      } else if (v == 'VEVENT' && ev != null) {
        _build(ev, multi, owner, out, moved);
        ev = null;
      }
      continue;
    }
    if (ev == null) {
      if (p.name == 'X-WR-CALNAME') owner = _text(p.value).toLowerCase();
      continue;
    }
    if (nested > 0) continue;
    if (p.name == 'EXDATE' || p.name == 'ATTENDEE') {
      (multi[p.name] ??= []).add(p);
    } else {
      ev.putIfAbsent(p.name, () => p);
    }
  }
  for (final e in out) {
    if (e.rule != null) e.exdates.addAll(moved[e.uid] ?? const {});
  }
  return out;
}

void _build(Map<String, _Prop> ev, Map<String, List<_Prop>> multi, String? owner, List<IcsEvent> out, Map<String, Set<LocalDate>> moved) {
  final uid = ev['UID']?.value.trim() ?? '';
  final recId = ev['RECURRENCE-ID'] == null ? null : _date(ev['RECURRENCE-ID']!.value);
  if (recId != null) (moved[uid] ??= {}).add(recId);
  if (ev['STATUS']?.value.trim().toUpperCase() == 'CANCELLED') return;
  final declined = owner != null &&
      (multi['ATTENDEE'] ?? const []).any((a) => a.value.toLowerCase().contains(owner) && a.params['PARTSTAT']?.toUpperCase() == 'DECLINED');
  if (declined) return;
  final start = _time(ev['DTSTART']);
  if (start == null) return;
  final end = _time(ev['DTEND']);
  final dur = ev['DURATION'] == null ? null : _duration(ev['DURATION']!.value);
  var days = 1;
  var duration = Duration.zero;
  if (start.min == null) {
    days = end != null ? start.date.daysUntil(end.date) : (dur?.inDays ?? 1);
    if (days < 1) days = 1;
  } else if (end != null && end.min != null) {
    duration = icsInstant(end.date, end.min!, end.zone).difference(icsInstant(start.date, start.min!, start.zone));
    if (duration.isNegative) duration = Duration.zero;
  } else if (dur != null) {
    duration = dur;
  }
  final ex = <LocalDate>{
    for (final p in multi['EXDATE'] ?? const <_Prop>[])
      for (final s in p.value.split(',')) ?_date(s),
  };
  out.add(IcsEvent(
    uid: uid,
    title: _text(ev['SUMMARY']?.value ?? ''),
    location: _text(ev['LOCATION']?.value ?? ''),
    notes: _text(ev['DESCRIPTION']?.value ?? ''),
    start: start,
    duration: duration,
    days: days,
    rule: recId != null || ev['RRULE'] == null ? null : icsRule(ev['RRULE']!.value, start.date),
    exdates: ex,
  ));
}

/// Экземпляры событий, пересекающие [from, to), по порядку: сначала «весь день», потом по началу.
List<WebEvent> expandIcs(List<IcsEvent> evs, DateTime from, DateTime to, {String calId = '', int color = 0}) {
  final out = <WebEvent>[];
  for (final e in evs) {
    // shortcut: occurrences перебирает не больше 5000 периодов от начала — ежедневное событие старше ~13 лет обрывается.
    final dates = e.rule == null
        ? [e.start.date]
        : occurrences(e.rule!, maxDate: LocalDate.fromDateTime(to).addDays(1), limit: 1 << 20).where((d) => !e.exdates.contains(d));
    for (final d in dates) {
      final s = e.allDay ? DateTime(d.year, d.month, d.day) : icsInstant(d, e.start.min!, e.start.zone);
      final en = e.allDay ? DateTime(d.year, d.month, d.day + e.days) : s.add(e.duration);
      if (!s.isBefore(to)) continue;
      if (!en.isAfter(from) && s.isBefore(from)) continue;
      out.add(WebEvent('$calId|${e.uid}|${s.millisecondsSinceEpoch}', calId, e.title, e.location, e.notes, s, en, e.allDay, color));
    }
  }
  return out..sort(compareWebEvents);
}

int compareWebEvents(WebEvent a, WebEvent b) =>
    a.allDay != b.allDay ? (a.allDay ? -1 : 1) : (a.start != b.start ? a.start.compareTo(b.start) : a.title.compareTo(b.title));

/// Часть события в дне [d]: null — не пересекает; min == null — занимает весь день (или «весь день» в файле).
({int? min, int dur})? eventOnDay(WebEvent e, LocalDate d) {
  final ds = DateTime(d.year, d.month, d.day), de = DateTime(d.year, d.month, d.day + 1);
  if (!e.start.isBefore(de) || (!e.end.isAfter(ds) && e.start.isBefore(ds))) return null;
  if (e.allDay) return (min: null, dur: 0);
  final s = e.start.isBefore(ds) ? ds : e.start;
  final en = e.end.isAfter(de) ? de : e.end;
  if (s == ds && en == de) return (min: null, dur: 0);
  return (min: s.hour * 60 + s.minute, dur: en.difference(s).inMinutes);
}
