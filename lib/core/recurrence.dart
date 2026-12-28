import 'dates.dart';
import 'i18n.dart';

enum Freq { daily, weekly, monthly, yearly }

enum EndType { never, count, until }

/// Правило повтора (подмножество RFC 5545, достаточное для базы знаний):
/// каждые N дней/недель/месяцев/лет, дни недели, числа месяца (31 = последний день),
/// N-й (или последний, -1) день недели месяца, окончание по количеству или дате,
/// режим «следующая задача только после завершения текущей».
class RecurrenceRule {
  final Freq freq;
  final int interval;
  final LocalDate start;
  final List<int> byWeekday; // 1..7 для weekly
  final List<int> byMonthDay; // 1..31 для monthly/yearly
  final int? ordinal; // 1..4 или -1 (последний) — вместе с ordinalWeekday
  final int? ordinalWeekday; // 1..7
  final int? month; // для yearly
  final EndType endType;
  final int? count;
  final LocalDate? until;
  final bool afterCompletion;

  const RecurrenceRule({
    required this.freq,
    this.interval = 1,
    required this.start,
    this.byWeekday = const [],
    this.byMonthDay = const [],
    this.ordinal,
    this.ordinalWeekday,
    this.month,
    this.endType = EndType.never,
    this.count,
    this.until,
    this.afterCompletion = false,
  }) : assert(interval >= 1);

  RecurrenceRule copyWith({LocalDate? start, bool? afterCompletion}) => RecurrenceRule(
        freq: freq,
        interval: interval,
        start: start ?? this.start,
        byWeekday: byWeekday,
        byMonthDay: byMonthDay,
        ordinal: ordinal,
        ordinalWeekday: ordinalWeekday,
        month: month,
        endType: endType,
        count: count,
        until: until,
        afterCompletion: afterCompletion ?? this.afterCompletion,
      );

  Map<String, dynamic> toJson() => {
        'freq': freq.name,
        'interval': interval,
        'start': start.toString(),
        if (byWeekday.isNotEmpty) 'byWeekday': byWeekday,
        if (byMonthDay.isNotEmpty) 'byMonthDay': byMonthDay,
        if (ordinal != null) 'ordinal': ordinal,
        if (ordinalWeekday != null) 'ordinalWeekday': ordinalWeekday,
        if (month != null) 'month': month,
        'endType': endType.name,
        if (count != null) 'count': count,
        if (until != null) 'until': until.toString(),
        if (afterCompletion) 'afterCompletion': true,
      };

  factory RecurrenceRule.fromJson(Map<String, dynamic> j) => RecurrenceRule(
        freq: Freq.values.byName(j['freq'] as String),
        interval: (j['interval'] as int?) ?? 1,
        start: LocalDate.parse(j['start'] as String),
        byWeekday: ((j['byWeekday'] as List?) ?? const []).cast<int>(),
        byMonthDay: ((j['byMonthDay'] as List?) ?? const []).cast<int>(),
        ordinal: j['ordinal'] as int?,
        ordinalWeekday: j['ordinalWeekday'] as int?,
        month: j['month'] as int?,
        endType: EndType.values.byName((j['endType'] as String?) ?? 'never'),
        count: j['count'] as int?,
        until: LocalDate.tryParse(j['until'] as String?),
        afterCompletion: (j['afterCompletion'] as bool?) ?? false,
      );

  /// Человекочитаемое описание: «Еженедельно (чт)», «Каждые 3 дня», «Ежемесячно (28 числа)».
  String describe() => [
        _base(),
        if (endType == EndType.count && count != null) '$count ${_pl(count!, tr('раз'), tr('раза'), tr('раз'))}',
        if (endType == EndType.until && until != null) tr('до {0} {1} {2}', [until!.day, tr(ruMonthsShort[until!.month - 1]), until!.year]),
        if (afterCompletion) tr('после выполнения'),
      ].join(', ');

  String _base() {
    String every(String one, String few, String many, String single) =>
        interval == 1 ? single : tr('Каждые {0} {1}', [interval, _pl(interval, one, few, many)]);
    switch (freq) {
      case Freq.daily:
        return every(tr('день'), tr('дня'), tr('дней'), tr('Ежедневно'));
      case Freq.weekly:
        final days = (byWeekday.isEmpty ? [start.weekday] : byWeekday)
            .map((d) => tr(ruWeekdaysShort[d - 1]).toLowerCase())
            .join(', ');
        return '${every(tr('неделю'), tr('недели'), tr('недель'), tr('Еженедельно'))} ($days)';
      case Freq.monthly:
        return '${every(tr('месяц'), tr('месяца'), tr('месяцев'), tr('Ежемесячно'))} (${_monthPart()})';
      case Freq.yearly:
        final m = month ?? start.month;
        final part = ordinal != null
            ? _ordinalText()
            : '${(byMonthDay.isEmpty ? [start.day] : byMonthDay).join(', ')} ${tr(ruMonthsShort[m - 1])}.';
        return '${every(tr('год'), tr('года'), tr('лет'), tr('Ежегодно'))} ($part)';
    }
  }

  String _monthPart() {
    if (ordinal != null) return _ordinalText();
    final days = byMonthDay.isEmpty ? [start.day] : byMonthDay;
    if (days.length == 1 && days.first == 31) return tr('последний день');
    return tr('{0} числа', [days.join(', ')]);
  }

  String _ordinalText() {
    final wd = ordinalWeekday ?? start.weekday;
    // род: ср, пт, сб — женский; вс — средний; остальные — мужской
    final g = (wd == 3 || wd == 5 || wd == 6) ? 1 : (wd == 7 ? 2 : 0);
    final ord = [
      [tr('первый'), tr('второй'), tr('третий'), tr('четвёртый'), tr('последний')],
      [tr('первая'), tr('вторая'), tr('третья'), tr('четвёртая'), tr('последняя')],
      [tr('первое'), tr('второе'), tr('третье'), tr('четвёртое'), tr('последнее')],
    ];
    final o = ord[g][ordinal == -1 ? 4 : (ordinal! - 1).clamp(0, 3)];
    return '$o ${tr(ruWeekdaysFull[wd - 1])}';
  }

  static String _pl(int n, String one, String few, String many) {
    final m10 = n % 10, m100 = n % 100;
    if (m10 == 1 && m100 != 11) return one;
    if (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14)) return few;
    return many;
  }
}

/// Все даты серии по порядку, начиная с rule.start, не позже [maxDate],
/// не более [limit] штук; учитывает окончание по количеству/дате.
List<LocalDate> occurrences(RecurrenceRule r, {required LocalDate maxDate, int limit = 60}) {
  final out = <LocalDate>[];
  final hardEnd = r.endType == EndType.until && r.until != null && r.until!.isBefore(maxDate) ? r.until! : maxDate;
  final maxCount = r.endType == EndType.count ? (r.count ?? 1) : 1 << 30;
  var produced = 0; // считаем от начала серии, даже если limit режет
  // Защита от бесконечного цикла при вырожденных правилах.
  for (var k = 0; k < 5000; k++) {
    final batch = _period(r, k);
    if (batch == null) break;
    var periodStart = batch.$1;
    if (periodStart.isAfter(hardEnd)) break;
    for (final d in batch.$2) {
      if (d.isBefore(r.start)) continue;
      if (d.isAfter(hardEnd)) return out;
      if (produced >= maxCount) return out;
      produced++;
      out.add(d);
      if (out.length >= limit) return out;
    }
  }
  return out;
}

/// Даты периода k (k-й день/неделя/месяц/год с шагом interval) и начало периода.
(LocalDate, List<LocalDate>)? _period(RecurrenceRule r, int k) {
  switch (r.freq) {
    case Freq.daily:
      final d = r.start.addDays(k * r.interval);
      return (d, [d]);
    case Freq.weekly:
      final ws = r.start.startOfWeek.addDays(7 * k * r.interval);
      final days = (r.byWeekday.isEmpty ? [r.start.weekday] : (r.byWeekday.toSet().toList()..sort()));
      return (ws, [for (final wd in days) ws.addDays(wd - 1)]);
    case Freq.monthly:
      final m0 = r.start.year * 12 + r.start.month - 1 + k * r.interval;
      final y = m0 ~/ 12, m = m0 % 12 + 1;
      return (LocalDate(y, m, 1), _daysInMonth(r, y, m));
    case Freq.yearly:
      final y = r.start.year + k * r.interval;
      final m = r.month ?? r.start.month;
      return (LocalDate(y, 1, 1), _daysInMonth(r, y, m));
  }
}

List<LocalDate> _daysInMonth(RecurrenceRule r, int y, int m) {
  final dim = LocalDate.daysInMonth(y, m);
  if (r.ordinal != null) {
    final wd = r.ordinalWeekday ?? r.start.weekday;
    if (r.ordinal == -1) {
      var d = LocalDate(y, m, dim);
      while (d.weekday != wd) {
        d = d.addDays(-1);
      }
      return [d];
    }
    var d = LocalDate(y, m, 1);
    while (d.weekday != wd) {
      d = d.addDays(1);
    }
    d = d.addDays(7 * (r.ordinal! - 1));
    return d.month == m ? [d] : [];
  }
  final days = r.byMonthDay.isEmpty ? [r.start.day] : r.byMonthDay;
  // 31 (и любое число больше длины месяца) прижимается к последнему дню — как в базе знаний.
  final set = {for (final d in days) d > dim ? dim : d}.toList()..sort();
  return [for (final d in set) LocalDate(y, m, d)];
}

/// Следующая дата для режима «только после завершения текущей»:
/// правило переякоряется на дату завершения, берётся первая дата строго после неё.
LocalDate? nextAfterCompletion(RecurrenceRule r, LocalDate completedOn) {
  final anchored = RecurrenceRule(
    freq: r.freq,
    interval: r.interval,
    start: completedOn,
    byWeekday: r.byWeekday.isEmpty && r.freq == Freq.weekly ? [r.start.weekday] : r.byWeekday,
    byMonthDay: r.byMonthDay.isEmpty && (r.freq == Freq.monthly || r.freq == Freq.yearly) ? [r.start.day] : r.byMonthDay,
    ordinal: r.ordinal,
    ordinalWeekday: r.ordinalWeekday,
    month: r.month ?? (r.freq == Freq.yearly ? r.start.month : null),
  );
  final list = r.freq == Freq.daily
      ? [completedOn.addDays(r.interval)]
      : occurrences(anchored, maxDate: completedOn.addDays(366 * r.interval + 31), limit: 400);
  for (final d in list) {
    // Для weekly/monthly «следующий период» — с учётом интервала от периода завершения.
    if (d.isAfter(completedOn)) {
      if (r.endType == EndType.until && r.until != null && d.isAfter(r.until!)) return null;
      return d;
    }
  }
  return null;
}
