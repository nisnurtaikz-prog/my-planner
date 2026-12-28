import 'dates.dart';
import 'model.dart';
import 'i18n.dart';

/// Фильтр по датам (wiki filtr, sortirovka-i-filtr-v-proekte): четыре поля, у каждого три режима —
/// жёсткий (период по календарю), гибкий (готовый вариант), произвольный (N дней назад и вперёд от сегодня).
enum DateField { start, created, done, deadline }

Map<DateField, String> get dateFieldLabels => {
  DateField.start: tr('Дата старта'),
  DateField.created: tr('Дата создания'),
  DateField.done: tr('Дата выполнения'),
  DateField.deadline: tr('Крайний срок'),
};

/// У создания и выполнения — только прошедшие и текущие даты.
bool isPastField(DateField f) => f == DateField.created || f == DateField.done;

enum DatePreset { today, tomorrow, yesterday, thisWeek, nextWeek, lastWeek, thisMonth, nextMonth, lastMonth, none, someday }

Map<DatePreset, String> get datePresetLabels => {
  DatePreset.today: tr('Сегодня'),
  DatePreset.tomorrow: tr('Завтра'),
  DatePreset.yesterday: tr('Вчера'),
  DatePreset.thisWeek: tr('Эта неделя'),
  DatePreset.nextWeek: tr('Следующая неделя'),
  DatePreset.lastWeek: tr('Прошлая неделя'),
  DatePreset.thisMonth: tr('Этот месяц'),
  DatePreset.nextMonth: tr('Следующий месяц'),
  DatePreset.lastMonth: tr('Прошлый месяц'),
  DatePreset.none: tr('Без даты'),
  DatePreset.someday: tr('Когда-нибудь'),
};

/// Варианты, которые имеют смысл для поля.
List<DatePreset> presetsFor(DateField f) => [
      for (final p in DatePreset.values)
        if (!(isPastField(f) && const {DatePreset.tomorrow, DatePreset.nextWeek, DatePreset.nextMonth, DatePreset.someday}.contains(p)) &&
            !(f == DateField.created && p == DatePreset.none) && // дата создания есть всегда
            !(f == DateField.deadline && p == DatePreset.someday))
          p,
    ];

/// Ровно один режим: [preset], либо [from]..[to], либо [back]/[fwd] дней от сегодня.
class DateCond {
  final DatePreset? preset;
  final LocalDate? from, to;
  final int? back, fwd;
  const DateCond.preset(DatePreset this.preset) : from = null, to = null, back = null, fwd = null;
  const DateCond.range(LocalDate this.from, LocalDate this.to) : preset = null, back = null, fwd = null;
  const DateCond.relative(int this.back, int this.fwd) : preset = null, from = null, to = null;

  String get label {
    if (preset != null) return datePresetLabels[preset]!;
    if (from != null) return '${_d(from!)} – ${_d(to!)}';
    return tr('−{0} … +{1} дн.', [back, fwd]);
  }

  static String _d(LocalDate d) => '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}';

  Map<String, dynamic> toJson() => preset != null
      ? {'p': preset!.name}
      : from != null
          ? {'f': '$from', 't': '$to'}
          : {'b': back, 'w': fwd};

  static DateCond? fromJson(Map<String, dynamic> j) {
    if (j['p'] case final String p) return DatePreset.values.asNameMap()[p] == null ? null : DateCond.preset(DatePreset.values.byName(p));
    if (LocalDate.tryParse(j['f'] as String?) case final f?) {
      final t = LocalDate.tryParse(j['t'] as String?);
      return t == null ? null : DateCond.range(f, t);
    }
    if (j['b'] case final int b) return DateCond.relative(b, j['w'] as int? ?? 0);
    return null;
  }

  @override
  bool operator ==(Object o) => o is DateCond && o.preset == preset && o.from == from && o.to == to && o.back == back && o.fwd == fwd;
  @override
  int get hashCode => Object.hash(preset, from, to, back, fwd);

  bool matches(DateField field, Task t, LocalDate today) {
    final v = dateOf(field, t);
    switch (preset) {
      case DatePreset.none:
        return v == null && !(field == DateField.start && t.someday);
      case DatePreset.someday:
        return field == DateField.start && t.someday && t.date == null;
      default:
    }
    if (v == null) return false;
    final (a, b) = _range(today);
    return !v.isBefore(a) && !v.isAfter(b);
  }

  (LocalDate, LocalDate) _range(LocalDate t) {
    if (from != null) return from!.isAfter(to!) ? (to!, from!) : (from!, to!);
    if (preset == null) return (t.addDays(-back!), t.addDays(fwd!));
    final w = t.startOfWeek, m = LocalDate(t.year, t.month, 1);
    LocalDate monthEnd(LocalDate s) => LocalDate(s.year, s.month, LocalDate.daysInMonth(s.year, s.month));
    return switch (preset!) {
      DatePreset.today => (t, t),
      DatePreset.tomorrow => (t.addDays(1), t.addDays(1)),
      DatePreset.yesterday => (t.addDays(-1), t.addDays(-1)),
      DatePreset.thisWeek => (w, w.addDays(6)),
      DatePreset.nextWeek => (w.addDays(7), w.addDays(13)),
      DatePreset.lastWeek => (w.addDays(-7), w.addDays(-1)),
      DatePreset.thisMonth => (m, monthEnd(m)),
      DatePreset.nextMonth => (m.addMonths(1), monthEnd(m.addMonths(1))),
      DatePreset.lastMonth => (m.addMonths(-1), monthEnd(m.addMonths(-1))),
      DatePreset.none || DatePreset.someday => throw StateError('no range'),
    };
  }
}

LocalDate? _ms(int? ms) => ms == null ? null : LocalDate.fromDateTime(DateTime.fromMillisecondsSinceEpoch(ms));

LocalDate? dateOf(DateField f, Task t) => switch (f) {
      DateField.start => t.date,
      DateField.created => _ms(t.createdAt),
      DateField.done => t.status == TaskStatus.done ? _ms(t.completedAt) : null,
      DateField.deadline => t.deadline,
    };
