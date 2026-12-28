import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/dates.dart';
import 'tokens.dart';
import '../core/i18n.dart';

/// Выбор в шите «Дата и время». date == null и !someday — «без даты».
typedef DateChoice = ({LocalDate? date, bool someday, bool evening, LocalTime? time});

/// Шит «Дата и время» (wiki: data, vremya; референс data-01-2026): быстрые кнопки, календарь,
/// «Сбросить дату», строка «Время» ([withTime]), Отменить/Сохранить. Возвращает null при отмене.
Future<DateChoice?> showDateSheet(BuildContext context, LocalDate today, DateChoice init,
        {bool allowSomeday = true, bool allowReset = true, bool withTime = false}) =>
    showModalBottomSheet<DateChoice>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _DateSheet(today, init, allowSomeday, allowReset, withTime),
    );

class _DateSheet extends StatefulWidget {
  const _DateSheet(this.today, this.init, this.allowSomeday, this.allowReset, this.withTime);
  final LocalDate today;
  final DateChoice init;
  final bool allowSomeday, allowReset, withTime;

  @override
  State<_DateSheet> createState() => _DateSheetState();
}

class _DateSheetState extends State<_DateSheet> {
  late DateChoice v = widget.init;

  void _set(LocalDate? d, {bool someday = false, bool evening = false}) => setState(() {
        // «Вечером» и «Когда-нибудь» снимают точное время; у «без даты» времени нет.
        v = (date: d, someday: someday, evening: evening, time: d == null || evening ? null : v.time);
      });

  @override
  Widget build(BuildContext context) {
    final pal = context.pal, acc = context.accent, today = widget.today;
    final quick = [
      (LucideIcons.star, tr('Сегодня'), v.date == today && !v.evening, () => _set(today)),
      (LucideIcons.moon, tr('Вечером'), v.date == today && v.evening, () => _set(today, evening: true)),
      (LucideIcons.sun, tr('Завтра'), v.date == today.addDays(1), () => _set(today.addDays(1))),
      (LucideIcons.armchair, tr('Выходной'), v.date == today.nextWeekend, () => _set(today.nextWeekend)),
      (LucideIcons.calendarDays, tr('След. месяц'), v.date == today.nextMonthStart, () => _set(today.nextMonthStart)),
      if (widget.allowSomeday) (LucideIcons.rainbow, tr('Когда-нибудь'), v.someday, () => _set(null, someday: true)),
    ];
    final first = DateTime(today.year - 5), last = DateTime(today.year + 10);
    return SafeArea(
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            IconButton(tooltip: tr('Закрыть'), icon: const Icon(LucideIcons.x), onPressed: () => Navigator.pop(context)),
            Expanded(child: Text(tr('Дата и время'), textAlign: TextAlign.center, style: Ty.sheetTitle.copyWith(color: pal.text))),
            IconButton(tooltip: tr('Сохранить'), icon: Icon(LucideIcons.check, color: acc), onPressed: () => Navigator.pop(context, v)),
          ]),
          SizedBox(
            height: 76,
            child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 8), children: [
              for (final (icon, label, on, tap) in quick)
                Semantics(
                  selected: on,
                  button: true,
                  child: InkWell(
                    onTap: tap,
                    borderRadius: BorderRadius.circular(Sz.cardR),
                    child: SizedBox(
                      width: 104,
                      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                        Icon(icon, color: on ? acc : pal.textSecondary),
                        const SizedBox(height: 6),
                        Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: Ty.caption.copyWith(color: on ? acc : pal.textSecondary)),
                      ]),
                    ),
                  ),
                ),
            ]),
          ),
          CalendarDatePicker(
            key: ValueKey(v.date), // выбор кнопкой — пересоздать, чтобы показать месяц новой даты
            initialDate: v.date == null ? null : DateTime(v.date!.year, v.date!.month, v.date!.day),
            currentDate: DateTime(today.year, today.month, today.day),
            firstDate: first,
            lastDate: last,
            onDateChanged: (d) => _set(LocalDate.fromDateTime(d)),
          ),
          if (widget.allowReset && (v.date != null || v.someday))
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Material(
                color: pal.surfaceHigh,
                borderRadius: BorderRadius.circular(Sz.cardR),
                child: ListTile(
                  title: Text(tr('Сбросить дату'), style: Ty.body.copyWith(color: pal.text)),
                  trailing: const Icon(LucideIcons.x),
                  onTap: () => _set(null),
                ),
              ),
            ),
          if (widget.withTime && v.date != null)
            ListTile(
              leading: Icon(LucideIcons.clock, color: v.time != null ? acc : pal.textSecondary),
              title: Text(v.time == null ? tr('Время') : tr('Время  {0}', [v.time]), style: Ty.body.copyWith(color: pal.text)),
              trailing: v.time == null
                  ? null
                  : IconButton(tooltip: tr('Убрать время'), icon: const Icon(LucideIcons.x, size: Sz.iconSmall),
                      onPressed: () => setState(() => v = (date: v.date, someday: false, evening: v.evening, time: null))),
              onTap: () async {
                final cur = v.time ?? const LocalTime(9, 0);
                final p = await showTimePicker(context: context, initialTime: TimeOfDay(hour: cur.hour, minute: cur.minute));
                if (p != null) setState(() => v = (date: v.date, someday: false, evening: false, time: LocalTime(p.hour, p.minute)));
              },
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Row(children: [
              Expanded(
                child: FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: pal.surfaceHigh, foregroundColor: pal.text, minimumSize: const Size.fromHeight(48)),
                  onPressed: () => Navigator.pop(context),
                  child: Text(tr('Отменить')),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: acc, minimumSize: const Size.fromHeight(48)),
                  onPressed: () => Navigator.pop(context, v),
                  child: Text(tr('Сохранить')),
                ),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// Шит «Крайний срок» (референс deadline-01/02): ✕, заголовок, календарь; тап по дню сразу выбирает.
/// Прошедшие дни недоступны (кроме уже стоящего просроченного срока).
Future<LocalDate?> showDeadlineSheet(BuildContext context, LocalDate today, LocalDate? current) {
  final init = current ?? today;
  final first = current != null && current.isBefore(today) ? current : today;
  return showModalBottomSheet<LocalDate>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (c) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          IconButton(tooltip: tr('Закрыть'), icon: const Icon(LucideIcons.x), onPressed: () => Navigator.pop(c)),
          Expanded(child: Text(tr('Крайний срок'), textAlign: TextAlign.center, style: Ty.sheetTitle.copyWith(color: c.pal.text))),
          const SizedBox(width: Sz.touch),
        ]),
        CalendarDatePicker(
          initialDate: DateTime(init.year, init.month, init.day),
          currentDate: DateTime(today.year, today.month, today.day),
          firstDate: DateTime(first.year, first.month, first.day),
          lastDate: DateTime(today.year + 10),
          onDateChanged: (d) => Navigator.pop(c, LocalDate.fromDateTime(d)),
        ),
      ]),
    ),
  );
}
