import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../app_state.dart';
import '../core/dates.dart';
import '../core/model.dart';
import '../core/nlp_ru.dart';
import '../core/selectors.dart' show Folder;
import 'date_sheet.dart';
import 'task_editor.dart' show pickProjectSection, pickTags;
import 'quick_draft.dart';
import 'tokens.dart';
import '../core/i18n.dart';

/// Итог шита: черновик (null — пользователь выбрал голос) и «открыть полный редактор».
typedef QuickAddResult = ({Draft? draft, bool expand});

/// Быстрое создание (wiki raspoznavanie-dat, референс raspoznavanie-dat-01): распознанное подсвечивается в поле,
/// под полем — чипы с ✕ (снять распознавание этого параметра, текст останется в названии), 📅 — дата вручную,
/// после чего дата из текста больше не распознаётся.
class QuickAddSheet extends StatefulWidget {
  const QuickAddSheet(this.app, {super.key, this.folder, this.projectId, this.date});
  final AppState app;
  final Folder? folder;
  final String? projectId;
  final LocalDate? date;

  @override
  State<QuickAddSheet> createState() => _QuickAddSheetState();
}

class _QuickAddSheetState extends State<QuickAddSheet> {
  final _ctl = _HighlightController();
  final _off = <ParamKind>{};
  DateChoice? _manual;
  bool _noRem = false;
  (String?, String?)? _project; // проект/секция, выбранные кнопкой (сильнее распознанного)
  final _tags = <String>[]; // теги, выбранные кнопкой
  late Draft _d = _make();

  AppState get app => widget.app;

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  Draft _make() {
    final d = makeDraft(app, _ctl.text,
        folder: widget.folder,
        projectId: widget.projectId,
        date: widget.date,
        options: keyboardOptions(app, off: _off, manualDate: _manual != null),
        manual: _manual,
        reminders: !_noRem);
    if (_project case final p?) {
      d.task
        ..projectId = p.$1
        ..sectionId = p.$2;
    }
    for (final id in _tags) {
      if (!d.tagIds.contains(id)) d.tagIds.add(id);
    }
    return d;
  }

  Future<void> _pickProject() async {
    final r = await pickProjectSection(context, app, tr('Проект'));
    if (r != null) _change(() => _project = r.$1);
  }

  Future<void> _pickTags() async {
    final ids = await pickTags(context, app, [..._d.tagIds]);
    _change(() => _tags
      ..clear()
      ..addAll(ids));
  }

  void _update() => setState(() {
        _d = _make();
        // makeDraft разбирает обрезанный текст — сдвигаем на ведущие пробелы
        final shift = _ctl.text.length - _ctl.text.trimLeft().length;
        _ctl.ranges = [for (final s in _d.parsed.spans) (s.start + shift, s.end + shift)];
      });

  void _change(VoidCallback f) {
    f();
    _update();
  }

  void _send({bool expand = false}) {
    if (_ctl.text.trim().isEmpty && !expand) return Navigator.pop(context);
    Navigator.pop<QuickAddResult>(context, (draft: _make(), expand: expand));
  }

  Future<void> _pickDate() async {
    final t = _d.task;
    final r = await showDateSheet(context, app.today,
        _manual ?? (date: t.date, someday: t.someday, evening: t.evening, time: t.time), withTime: true);
    if (r != null) _change(() => _manual = r);
  }

  List<(String, VoidCallback)> _chips() {
    final t = _d.task, p = _d.parsed, s = app.store;
    bool has(ParamKind k) => p.spans.any((x) => x.kind == k);
    String time() => t.time == null ? '' : '${t.time}${t.endTime != null ? '–${t.endLabel}' : ''}';
    final m = _manual;
    return [
      if (m != null)
        (
          [m.someday ? tr('Когда-нибудь') : (m.date == null ? tr('Без даты') : humanDate(m.date!, app.today)), if (m.time != null) '${m.time}']
              .join(', '),
          () => _manual = null,
        )
      else ...[
        if (has(ParamKind.date) && t.date != null) (humanDate(t.date!, app.today), () => _off.add(ParamKind.date)),
        if (has(ParamKind.time) && t.time != null) (time(), () => _off.addAll({ParamKind.time, ParamKind.duration})),
        if (has(ParamKind.duration) && t.durationMin != null) (tr('{0} мин', [t.durationMin]), () => _off.add(ParamKind.duration)),
        if (_d.rule != null) (_d.rule!.describe(), () => _off.add(ParamKind.repeat)),
      ],
      if (has(ParamKind.command))
        (
          [if (p.inbox) tr('Во входящие'), if (p.someday) tr('Когда-нибудь'), if (p.noReminder) tr('Без напоминания')].join(', '),
          () => _off.add(ParamKind.command),
        ),
      if (has(ParamKind.project) && t.projectId != null)
        (s.project(t.projectId!)?.title ?? tr('Проект'), () => _off.add(ParamKind.project)),
      if (has(ParamKind.tag))
        (
          [for (final id in _d.tagIds) '#${s.tags.where((x) => x.id == id).firstOrNull?.title ?? ''}'].join(' '),
          () => _off.add(ParamKind.tag),
        ),
      if (has(ParamKind.priority)) (Priority.labels[t.priority], () => _off.add(ParamKind.priority)),
      if (_d.reminders.isNotEmpty)
        (
          tr('Напомнить: {0}', [_d.reminders.map((r) => Reminder.label(r.offsetMin).toLowerCase()).join(', ')]),
          () => _noRem = true,
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal, accent = context.accent;
    _ctl.color = accent.withValues(alpha: 0.25);
    final chips = _chips();
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 8, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Как на референсе (mobile-quick-add): поле и «развернуть», под ним чипы, внизу панель параметров и ➤.
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _ctl,
                      autofocus: true,
                      textCapitalization: TextCapitalization.sentences,
                      style: Ty.taskTitle,
                      decoration: InputDecoration(hintText: _d.task.isNote ? tr('Новая заметка') : tr('Новая задача')),
                      onChanged: (_) => _update(),
                      onSubmitted: (_) => _send(),
                    ),
                  ),
                  IconButton(
                    tooltip: tr('Открыть полный редактор'),
                    icon: const Icon(LucideIcons.maximize2),
                    onPressed: () => _send(expand: true),
                  ),
                ],
              ),
              if (chips.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8, right: 8),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final (label, remove) in chips)
                        InputChip(
                          label: Text(label, style: TextStyle(color: pal.textSecondary)),
                          onDeleted: () => _change(remove),
                          deleteButtonTooltipMessage: tr('Не распознавать'),
                        ),
                    ],
                  ),
                ),
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(children: [
                  IconButton(
                    tooltip: tr('Дата и время'),
                    icon: Icon(LucideIcons.calendar, color: _d.task.date != null || _d.task.someday ? accent : null),
                    onPressed: _pickDate,
                  ),
                  IconButton(
                    tooltip: tr('Теги'),
                    icon: Icon(LucideIcons.tag, color: _d.tagIds.isNotEmpty ? accent : null),
                    onPressed: _pickTags,
                  ),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                      style: TextButton.styleFrom(foregroundColor: pal.textSecondary),
                      onPressed: _pickProject,
                      icon: Icon(_d.task.projectId == null ? LucideIcons.shuffle : LucideIcons.folder, size: Sz.iconSmall),
                      label: Text(app.store.project(_d.task.projectId)?.title ?? tr('Без проекта'),
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                    ),
                  ),
                  // Голос без удержания (SPEC §5: доступный способ): говорить и нажать «Готово».
                  IconButton(
                    tooltip: tr('Голосовой ввод'),
                    icon: const Icon(LucideIcons.mic),
                    onPressed: () => Navigator.pop<QuickAddResult>(context, (draft: null, expand: false)),
                  ),
                  IconButton(
                    tooltip: tr('Сохранить'),
                    icon: Icon(LucideIcons.sendHorizontal, color: accent),
                    onPressed: _send,
                  ),
                ]),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Поле с подсветкой распознанных участков (фон акцентного цвета, как на референсе).
class _HighlightController extends TextEditingController {
  List<(int, int)> ranges = const [];
  Color color = Colors.transparent;

  @override
  TextSpan buildTextSpan({required BuildContext context, TextStyle? style, required bool withComposing}) {
    final t = text;
    final sorted = [...ranges]..sort((a, b) => a.$1.compareTo(b.$1));
    final out = <TextSpan>[];
    var pos = 0;
    for (final (s, e) in sorted) {
      if (s < pos || e > t.length || s >= e) continue;
      if (s > pos) out.add(TextSpan(text: t.substring(pos, s)));
      out.add(TextSpan(text: t.substring(s, e), style: TextStyle(backgroundColor: color)));
      pos = e;
    }
    if (out.isEmpty) return super.buildTextSpan(context: context, style: style, withComposing: withComposing);
    if (pos < t.length) out.add(TextSpan(text: t.substring(pos)));
    return TextSpan(style: style, children: out);
  }
}
