import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/dates.dart';
import '../core/recurrence.dart';
import 'tokens.dart';
import '../core/i18n.dart';

/// Расширенная настройка повтора (wiki: povtor-zadach → «Настроить»). Возвращает правило или null (назад).
Future<RecurrenceRule?> editRepeat(BuildContext context, RecurrenceRule initial, LocalDate today) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => RepeatEditor(initial, today)));

class RepeatEditor extends StatefulWidget {
  const RepeatEditor(this.initial, this.today, {super.key});
  final RecurrenceRule initial;
  final LocalDate today;
  @override
  State<RepeatEditor> createState() => _RepeatEditorState();
}

class _RepeatEditorState extends State<RepeatEditor> {
  late Freq freq;
  late int interval;
  late LocalDate start;
  late Set<int> weekdays;
  late Set<int> monthDays;
  late bool byOrdinal;
  late int ordinal; // 1..4, -1 — последний
  late int ordWd;
  late int month;
  late EndType endType;
  late int count;
  late LocalDate until;
  late bool after;

  @override
  void initState() {
    super.initState();
    final r = widget.initial;
    freq = r.freq;
    interval = r.interval;
    start = r.start;
    weekdays = {...(r.byWeekday.isEmpty ? [start.weekday] : r.byWeekday)};
    monthDays = {...(r.byMonthDay.isEmpty ? [start.day] : r.byMonthDay)};
    byOrdinal = r.ordinal != null;
    ordinal = r.ordinal ?? ((start.day - 1) ~/ 7 + 1).clamp(1, 4);
    ordWd = r.ordinalWeekday ?? start.weekday;
    month = r.month ?? start.month;
    endType = r.endType;
    count = r.count ?? 10;
    until = r.until ?? start.addDays(30);
    after = r.afterCompletion;
  }

  bool get _monthly => freq == Freq.monthly || freq == Freq.yearly;

  RecurrenceRule get _rule => RecurrenceRule(
        freq: freq,
        interval: interval,
        start: start,
        byWeekday: freq == Freq.weekly ? (weekdays.toList()..sort()) : const [],
        byMonthDay: _monthly && !byOrdinal ? (monthDays.toList()..sort()) : const [],
        ordinal: _monthly && byOrdinal ? ordinal : null,
        ordinalWeekday: _monthly && byOrdinal ? ordWd : null,
        month: freq == Freq.yearly ? month : null,
        endType: endType,
        count: endType == EndType.count ? count : null,
        until: endType == EndType.until ? until : null,
        afterCompletion: after,
      );

  Future<LocalDate?> _date(LocalDate base) async {
    final t = widget.today;
    final p = await showDatePicker(
      context: context,
      initialDate: DateTime(base.year, base.month, base.day),
      firstDate: DateTime(t.year - 5),
      lastDate: DateTime(t.year + 10),
    );
    return p == null ? null : LocalDate.fromDateTime(p);
  }

  @override
  Widget build(BuildContext context) {
    final rule = _rule;
    final next = occurrences(rule, maxDate: start.addDays(366 * 5 * interval), limit: 5);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Повтор')),
        actions: [
          IconButton(
            tooltip: tr('Готово'),
            icon: const Icon(LucideIcons.check),
            onPressed: next.isEmpty ? null : () => Navigator.pop(context, rule),
          ),
        ],
      ),
      body: ListView(padding: const EdgeInsets.symmetric(vertical: 8), children: [
        _pad(SegmentedButton<Freq>(
          showSelectedIcon: false,
          segments: [
            ButtonSegment(value: Freq.daily, label: Text(tr('День'))),
            ButtonSegment(value: Freq.weekly, label: Text(tr('Неделя'))),
            ButtonSegment(value: Freq.monthly, label: Text(tr('Месяц'))),
            ButtonSegment(value: Freq.yearly, label: Text(tr('Год'))),
          ],
          selected: {freq},
          onSelectionChanged: (s) => setState(() => freq = s.first),
        )),
        _pad(Row(children: [
          Text(tr('Каждые')),
          const Spacer(),
          _Stepper(interval, 1, 100, (v) => setState(() => interval = v), label: tr('Интервал')),
          SizedBox(width: 72, child: Text(_unit(), textAlign: TextAlign.end)),
        ])),
        if (freq == Freq.weekly)
          _pad(Wrap(spacing: 6, runSpacing: 6, children: [
            for (var wd = 1; wd <= 7; wd++)
              FilterChip(
                label: Text(tr(ruWeekdaysShort[wd - 1])),
                selected: weekdays.contains(wd),
                // хотя бы один день остаётся выбранным
                onSelected: (v) => setState(() => v ? weekdays.add(wd) : (weekdays.length > 1 ? weekdays.remove(wd) : null)),
              ),
          ])),
        if (freq == Freq.yearly)
          _pad(Row(children: [
            Text(tr('Месяц')),
            const Spacer(),
            DropdownButton<int>(
              value: month,
              items: [for (var m = 1; m <= 12; m++) DropdownMenuItem(value: m, child: Text(tr(ruMonthsNom[m - 1])))],
              onChanged: (v) => setState(() => month = v!),
            ),
          ])),
        if (_monthly) ...[
          _pad(Wrap(spacing: 8, children: [
            ChoiceChip(label: Text(tr('По числам')), selected: !byOrdinal, onSelected: (_) => setState(() => byOrdinal = false)),
            ChoiceChip(label: Text(tr('По дню недели')), selected: byOrdinal, onSelected: (_) => setState(() => byOrdinal = true)),
          ])),
          if (!byOrdinal) _dayGrid() else _ordinalRow(),
        ],
        const Divider(),
        ListTile(
          leading: const Icon(LucideIcons.calendar),
          title: Text(tr('Начало')),
          trailing: Text(humanDate(start, widget.today)),
          onTap: () async {
            final d = await _date(start);
            if (d != null) setState(() => start = d);
          },
        ),
        _pad(Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text(tr('Окончание')),
          for (final (e, l) in [(EndType.never, tr('Никогда')), (EndType.count, tr('После N раз')), (EndType.until, tr('Дата'))])
            ChoiceChip(label: Text(l), selected: endType == e, onSelected: (_) => setState(() => endType = e)),
        ])),
        if (endType == EndType.count)
          _pad(Row(children: [
            Text(tr('Повторов')),
            const Spacer(),
            _Stepper(count, 1, 999, (v) => setState(() => count = v), label: tr('Количество повторов')),
          ])),
        if (endType == EndType.until)
          ListTile(
            leading: const Icon(LucideIcons.calendarX),
            title: Text(tr('Повторять до')),
            trailing: Text(humanDate(until, widget.today)),
            onTap: () async {
              final d = await _date(until);
              if (d != null) setState(() => until = d);
            },
          ),
        SwitchListTile(
          title: Text(tr('Создавать новую задачу только при окончании текущей')),
          value: after,
          onChanged: (v) => setState(() => after = v),
        ),
        const Divider(),
        _pad(Text(rule.describe(), style: Ty.taskTitle)),
        _pad(Text(
          next.isEmpty
              ? tr('Нет ни одной даты — измените правило')
              : tr('Ближайшие: {0}', [next.map((d) => humanDate(d, widget.today)).join('; ')]),
          style: Ty.taskMeta.copyWith(color: next.isEmpty ? dangerColor : context.pal.textSecondary),
        )),
      ]),
    );
  }

  String _unit() => switch (freq) {
        Freq.daily => _pl(tr('день'), tr('дня'), tr('дней')),
        Freq.weekly => _pl(tr('неделю'), tr('недели'), tr('недель')),
        Freq.monthly => _pl(tr('месяц'), tr('месяца'), tr('месяцев')),
        Freq.yearly => _pl(tr('год'), tr('года'), tr('лет')),
      };

  String _pl(String one, String few, String many) {
    final m10 = interval % 10, m100 = interval % 100;
    if (m10 == 1 && m100 != 11) return one;
    if (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14)) return few;
    return many;
  }

  Widget _dayGrid() => _pad(Wrap(spacing: 4, runSpacing: 4, children: [
        for (var d = 1; d <= 31; d++)
          SizedBox(
            width: 44,
            height: 44,
            child: Semantics(
              label: d == 31 ? tr('31 — последний день месяца') : tr('{0} число', [d]),
              selected: monthDays.contains(d),
              button: true,
              child: InkResponse(
                onTap: () => setState(() => monthDays.contains(d)
                    ? (monthDays.length > 1 ? monthDays.remove(d) : null)
                    : monthDays.add(d)),
                child: Container(
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: monthDays.contains(d) ? context.accent : null,
                  ),
                  child: Text('$d', style: TextStyle(color: monthDays.contains(d) ? Colors.white : null)),
                ),
              ),
            ),
          ),
      ]));

  Widget _ordinalRow() => _pad(Row(children: [
        DropdownButton<int>(
          value: ordinal,
          items: [
            for (final (v, l) in [(1, tr('Первый')), (2, tr('Второй')), (3, tr('Третий')), (4, tr('Четвёртый')), (-1, tr('Последний'))])
              DropdownMenuItem(value: v, child: Text(l)),
          ],
          onChanged: (v) => setState(() => ordinal = v!),
        ),
        const SizedBox(width: 16),
        DropdownButton<int>(
          value: ordWd,
          items: [for (var wd = 1; wd <= 7; wd++) DropdownMenuItem(value: wd, child: Text(tr(ruWeekdaysFull[wd - 1])))],
          onChanged: (v) => setState(() => ordWd = v!),
        ),
      ]));

  Widget _pad(Widget w) => Padding(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8), child: w);
}

/// − N + для небольших чисел.
class _Stepper extends StatelessWidget {
  const _Stepper(this.value, this.min, this.max, this.onChanged, {required this.label});
  final int value, min, max;
  final ValueChanged<int> onChanged;
  final String label;

  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton(
          tooltip: tr('Меньше'),
          icon: const Icon(LucideIcons.minus),
          onPressed: value > min ? () => onChanged(value - 1) : null,
        ),
        Semantics(label: label, value: '$value', child: SizedBox(width: 36, child: Text('$value', textAlign: TextAlign.center))),
        IconButton(
          tooltip: tr('Больше'),
          icon: const Icon(LucideIcons.plus),
          onPressed: value < max ? () => onChanged(value + 1) : null,
        ),
      ]);
}
