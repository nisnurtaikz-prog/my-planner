import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/ics.dart';
import 'package:timezone/data/latest.dart' as tzdata;

const _ics = '''BEGIN:VCALENDAR
VERSION:2.0
X-WR-CALNAME:me@example.com
BEGIN:VEVENT
UID:allday
DTSTART;VALUE=DATE:20261210
DTEND;VALUE=DATE:20261212
SUMMARY:Конференция\\, день 1
DESCRIPTION:строка1\\nстрока
 2
END:VEVENT
BEGIN:VEVENT
UID:utc
DTSTART:20261210T070000Z
DTEND:20261210T080000Z
SUMMARY:Созвон
LOCATION:Zoom
BEGIN:VALARM
TRIGGER:-PT15M
DURATION:PT5H
DESCRIPTION:alarm
END:VALARM
END:VEVENT
BEGIN:VEVENT
UID:msk
DTSTART;TZID=Europe/Moscow:20261210T100000
DURATION:PT30M
SUMMARY:Москва
END:VEVENT
BEGIN:VEVENT
UID:weekly
DTSTART:20261207T090000
DTEND:20261207T100000
RRULE:FREQ=WEEKLY;BYDAY=MO,WE;COUNT=6
EXDATE:20261209T090000
SUMMARY:Планёрка
END:VEVENT
BEGIN:VEVENT
UID:weekly
RECURRENCE-ID:20261214T090000
DTSTART:20261214T150000
DTEND:20261214T160000
SUMMARY:Планёрка (перенос)
END:VEVENT
BEGIN:VEVENT
UID:cancel
DTSTART:20261210T120000
STATUS:CANCELLED
SUMMARY:Отменено
END:VEVENT
BEGIN:VEVENT
UID:declined
DTSTART:20261210T130000
ATTENDEE;CN=Me;PARTSTAT=DECLINED:mailto:me@example.com
ATTENDEE;PARTSTAT=ACCEPTED:mailto:boss@example.com
SUMMARY:Отклонено
END:VEVENT
BEGIN:VEVENT
UID:monthly
DTSTART;VALUE=DATE:20261225
RRULE:FREQ=MONTHLY;BYDAY=-1FR
SUMMARY:Последняя пятница
END:VEVENT
BEGIN:VEVENT
UID:night
DTSTART:20261210T230000
DTEND:20261211T010000
SUMMARY:Ночью
END:VEVENT
END:VCALENDAR''';

void main() {
  setUpAll(tzdata.initializeTimeZones);

  final evs = parseIcs(_ics.replaceAll('\n', '\r\n'));
  List<WebEvent> range(LocalDate a, LocalDate b) =>
      expandIcs(evs, DateTime(a.year, a.month, a.day), DateTime(b.year, b.month, b.day), calId: 'c', color: 7);

  test('разбор: склейка строк, экранирование, VALARM не мешает, отменённые и отклонённые скрыты', () {
    expect(icsName(_ics), 'me@example.com');
    expect(evs.map((e) => e.uid), ['allday', 'utc', 'msk', 'weekly', 'weekly', 'monthly', 'night']);
    final a = evs.first;
    expect(a.title, 'Конференция, день 1');
    expect(a.notes, 'строка1\nстрока2');
    expect((a.allDay, a.days), (true, 2));
    expect(evs[1].duration, const Duration(hours: 1));
    expect(evs[1].location, 'Zoom');
    expect(evs[2].duration, const Duration(minutes: 30));
  });

  test('пояса: UTC и TZID переводятся в местное время', () {
    final l = range(LocalDate(2026, 12, 10), LocalDate(2026, 12, 11));
    final utc = l.firstWhere((e) => e.title == 'Созвон');
    expect(utc.start, DateTime.utc(2026, 12, 10, 7).toLocal());
    final msk = l.firstWhere((e) => e.title == 'Москва');
    expect(msk.start.toUtc(), DateTime.utc(2026, 12, 10, 7)); // Москва UTC+3
    expect(msk.end.difference(msk.start), const Duration(minutes: 30));
    expect(l.first.allDay, true); // «весь день» — первыми
  });

  test('повтор: дни недели, COUNT, EXDATE, перенесённый экземпляр', () {
    final l = range(LocalDate(2026, 12, 1), LocalDate(2027, 1, 1)).where((e) => e.title.startsWith('Планёрка')).toList();
    // 6 штук: 7, 9, 14, 16, 21, 23 — 9-е исключено, 14-е перенесено на 15:00
    expect([for (final e in l) '${e.start.day} ${e.start.hour}'], ['7 9', '14 15', '16 9', '21 9', '23 9']);
    expect(l[1].title, 'Планёрка (перенос)');
  });

  test('повтор: последняя пятница месяца', () {
    final l = range(LocalDate(2027, 1, 1), LocalDate(2027, 3, 1)).where((e) => e.title == 'Последняя пятница');
    expect([for (final e in l) e.start.day], [29, 26]);
  });

  test('часть события в дне: весь день, через полночь, вне дня', () {
    final l = range(LocalDate(2026, 12, 10), LocalDate(2026, 12, 12));
    final night = l.firstWhere((e) => e.title == 'Ночью');
    expect(eventOnDay(night, LocalDate(2026, 12, 10)), (min: 23 * 60, dur: 60));
    expect(eventOnDay(night, LocalDate(2026, 12, 11)), (min: 0, dur: 60));
    expect(eventOnDay(night, LocalDate(2026, 12, 12)), null);
    final conf = l.firstWhere((e) => e.allDay);
    expect(eventOnDay(conf, LocalDate(2026, 12, 11))?.min, null);
    expect(eventOnDay(conf, LocalDate(2026, 12, 12)), null);
  });

  test('правила вне поддерживаемого — null, будни — еженедельно', () {
    final d = LocalDate(2026, 12, 7);
    expect(icsRule('FREQ=MONTHLY;BYDAY=MO,TU;BYSETPOS=-1', d), null);
    expect(icsRule('FREQ=HOURLY', d), null);
    expect(icsRule('FREQ=DAILY;BYDAY=MO,TU,WE,TH,FR', d)?.byWeekday, [1, 2, 3, 4, 5]);
    expect(icsRule('FREQ=MONTHLY;BYMONTHDAY=-1;UNTIL=20270601T000000Z', d)?.until, LocalDate(2027, 6, 1));
  });
}
