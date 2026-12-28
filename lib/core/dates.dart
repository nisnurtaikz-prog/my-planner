import 'i18n.dart';
// Календарные даты без времени и местное время без пояса.
// Задача «на весь день» хранит только LocalDate и никогда не конвертируется между поясами.

class LocalDate implements Comparable<LocalDate> {
  final int year, month, day;
  const LocalDate(this.year, this.month, this.day);

  factory LocalDate.fromDateTime(DateTime d) => LocalDate(d.year, d.month, d.day);
  factory LocalDate.today([DateTime? now]) => LocalDate.fromDateTime(now ?? DateTime.now());

  /// 'YYYY-MM-DD'
  static LocalDate parse(String s) {
    final p = s.split('-');
    if (p.length != 3) throw FormatException('bad date', s);
    final d = LocalDate(int.parse(p[0]), int.parse(p[1]), int.parse(p[2]));
    if (d.month < 1 || d.month > 12 || d.day < 1 || d.day > daysInMonth(d.year, d.month)) {
      throw FormatException('bad date', s);
    }
    return d;
  }

  static LocalDate? tryParse(String? s) {
    if (s == null || s.isEmpty) return null;
    try {
      return parse(s);
    } catch (_) {
      return null;
    }
  }

  // Дни считаем через UTC, чтобы переход на летнее время не ломал арифметику.
  DateTime get _utc => DateTime.utc(year, month, day);
  int get epochDay => _utc.millisecondsSinceEpoch ~/ 86400000;
  static LocalDate fromEpochDay(int d) =>
      LocalDate.fromDateTime(DateTime.fromMillisecondsSinceEpoch(d * 86400000, isUtc: true));

  LocalDate addDays(int n) => fromEpochDay(epochDay + n);
  int daysUntil(LocalDate o) => o.epochDay - epochDay;

  /// Сдвиг на месяцы с прижатием дня к концу месяца (31 янв + 1 мес = 28/29 фев).
  LocalDate addMonths(int n) {
    final m0 = year * 12 + (month - 1) + n;
    final y = m0 ~/ 12, m = m0 % 12 + 1;
    final dim = daysInMonth(y, m);
    return LocalDate(y, m, day > dim ? dim : day);
  }

  /// 1 = понедельник … 7 = воскресенье
  int get weekday => _utc.weekday;
  LocalDate get startOfWeek => addDays(1 - weekday);

  /// Кнопка «Выходной»: ближайшая суббота строго после этого дня.
  LocalDate get nextWeekend => addDays(weekday == 6 ? 7 : (6 - weekday) % 7);

  /// Кнопка «Начало следующего месяца».
  LocalDate get nextMonthStart {
    final n = LocalDate(year, month, 1).addMonths(1);
    return LocalDate(n.year, n.month, 1);
  }

  static bool isLeap(int y) => (y % 4 == 0 && y % 100 != 0) || y % 400 == 0;
  static int daysInMonth(int y, int m) =>
      const [31, 0, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][m - 1] == 0
          ? (isLeap(y) ? 29 : 28)
          : const [31, 0, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][m - 1];

  bool isBefore(LocalDate o) => compareTo(o) < 0;
  bool isAfter(LocalDate o) => compareTo(o) > 0;

  @override
  int compareTo(LocalDate o) => epochDay.compareTo(o.epochDay);
  @override
  bool operator ==(Object o) => o is LocalDate && o.year == year && o.month == month && o.day == day;
  @override
  int get hashCode => Object.hash(year, month, day);
  @override
  String toString() =>
      '${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';

  DateTime at(LocalTime t) => DateTime(year, month, day, t.hour, t.minute);
}

class LocalTime implements Comparable<LocalTime> {
  final int hour, minute;
  const LocalTime(this.hour, this.minute)
      : assert(hour >= 0 && hour < 24),
        assert(minute >= 0 && minute < 60);

  int get minutes => hour * 60 + minute;
  factory LocalTime.fromMinutes(int m) {
    m %= 1440;
    if (m < 0) m += 1440;
    return LocalTime(m ~/ 60, m % 60);
  }

  static LocalTime parse(String s) {
    final p = s.split(':');
    final h = int.parse(p[0]), m = int.parse(p[1]);
    if (h < 0 || h > 23 || m < 0 || m > 59) throw FormatException('bad time', s);
    return LocalTime(h, m);
  }

  static LocalTime? tryParse(String? s) {
    if (s == null || s.isEmpty) return null;
    try {
      return parse(s);
    } catch (_) {
      return null;
    }
  }

  @override
  int compareTo(LocalTime o) => minutes.compareTo(o.minutes);
  @override
  bool operator ==(Object o) => o is LocalTime && o.minutes == minutes;
  @override
  int get hashCode => minutes;
  @override
  String toString() => '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';
}

const ruMonthsGen = [
  'января', 'февраля', 'марта', 'апреля', 'мая', 'июня',
  'июля', 'августа', 'сентября', 'октября', 'ноября', 'декабря'
];
const kkMonths = ['қаңтар', 'ақпан', 'наурыз', 'сәуір', 'мамыр', 'маусым', 'шілде', 'тамыз', 'қыркүйек', 'қазан', 'қараша', 'желтоқсан'];
const ruMonthsNom = [
  'Январь', 'Февраль', 'Март', 'Апрель', 'Май', 'Июнь',
  'Июль', 'Август', 'Сентябрь', 'Октябрь', 'Ноябрь', 'Декабрь'
];
const ruMonthsShort = ['янв', 'фев', 'мар', 'апр', 'мая', 'июн', 'июл', 'авг', 'сент', 'окт', 'нояб', 'дек'];
const ruWeekdaysShort = ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];
const ruWeekdaysFull = ['понедельник', 'вторник', 'среда', 'четверг', 'пятница', 'суббота', 'воскресенье'];

/// «Сегодня», «Завтра», «Вчера», «Пт, 09 окт 2026» — формат вторичной строки задачи.
String humanDate(LocalDate d, LocalDate today) {
  final diff = today.daysUntil(d);
  if (diff == 0) return tr('Сегодня');
  if (diff == 1) return tr('Завтра');
  if (diff == -1) return tr('Вчера');
  final wd = tr(ruWeekdaysShort[d.weekday - 1]);
  final dd = d.day.toString().padLeft(2, '0');
  // На референсе год пишется всегда: «Пт, 09 окт 2026».
  return '$wd, $dd ${tr(ruMonthsShort[d.month - 1])} ${d.year}';
}
