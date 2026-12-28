import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../app_state.dart';
import '../core/dates.dart';
import '../core/geo.dart';
import '../core/model.dart';
import '../core/share_text.dart';
import '../core/recurrence.dart';
import '../core/tag_tree.dart';
import '../core/task_crypto.dart';
import '../data/repo.dart' show AttachError;
import '../services/env.dart';
import '../services/geo.dart';
import 'date_sheet.dart';
import 'geo_picker.dart';
import 'pomodoro.dart';
import 'repeat_editor.dart';
import 'task_row.dart';
import 'md_field.dart';
import 'tokens.dart';
import '../core/i18n.dart';

/// Открыть полный редактор. [draft] — ещё не сохранённая задача (из быстрого создания ⤢).
/// Для черновика можно передать уже разобранные теги, напоминания и повтор.
Future<void> openTask(BuildContext context, AppState app, Task task,
        {bool draft = false, List<String>? tagIds, List<Reminder>? reminders, RecurrenceRule? rule}) =>
    Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => TaskEditor(app, task, draft: draft, tagIds: tagIds, reminders: reminders, rule: rule)));

/// Черновик подзадачи в полном редакторе. Q13: подзадача живёт в проекте родителя.
Future<void> openSubtaskDraft(BuildContext context, AppState app, Task parent) =>
    openTask(context, app, Task(parentId: parent.id, projectId: parent.projectId, sectionId: parent.sectionId), draft: true);

/// Полный редактор задачи (SPEC §1). Правки копятся локально и сохраняются одной транзакцией при выходе.
// shortcut: нет произвольного интервала напоминания и полного шита повторов —
// добавить вместе с соответствующими экранами.
class TaskEditor extends StatefulWidget {
  const TaskEditor(this.app, this.task, {super.key, this.draft = false, this.tagIds, this.reminders, this.rule});
  final AppState app;
  final Task task;
  final bool draft;
  final List<String>? tagIds;
  final List<Reminder>? reminders;
  final RecurrenceRule? rule;
  @override
  State<TaskEditor> createState() => _TaskEditorState();
}

class _TaskEditorState extends State<TaskEditor> {
  AppState get app => widget.app;
  late Task t;
  late List<String> tagIds;
  late List<Reminder> reminders;
  late List<ChecklistItem> checklist;
  RecurrenceRule? rule;
  late bool _saved = !widget.draft; // есть ли задача в БД
  bool _gone = false; // удалена — не сохранять при выходе
  late String _baseline;
  final title = TextEditingController();
  final notes = MarkdownController();
  final _notesFocus = FocusNode();
  final _checkCtl = <String, TextEditingController>{};
  String? _newCheck; // только что добавленный пункт получает фокус
  final _checkFocus = <String, FocusNode>{}; // свой узел на пункт: общий узел при смене поля отцепляется
  bool _checkOpen = false; // wiki: блок чек-листа по умолчанию свёрнут
  Set<String>? _checkSel; // режим выделения пунктов
  bool _noteChecklist = false; // в заметке блок показывается по «Больше параметров»
  GeoPlace? _geo; // пишется в БД сразу (как файлы), а не при выходе
  // Пароль открытой зашифрованной задачи (#51): живёт только в памяти редактора. Пока null —
  // заметка и чек-лист скрыты, в БД у задачи пустые notes и чек-лист, содержимое — в encBlob.
  String? _pass;
  bool get _locked => t.encrypted && _pass == null;
  final _passCtl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load(widget.task);
    app.repo.geoFor(widget.task.id).then((r) {
      if (r != null && mounted) setState(() => _geo = GeoPlace.fromRow(r));
    });
    if (widget.draft) {
      tagIds = [...?widget.tagIds];
      reminders = [...?widget.reminders];
      rule = widget.rule;
      _baseline = ''; // черновик сохраняется всегда, если есть название
    }
  }

  void _load(Task src) {
    final s = app.store;
    // Открытая зашифрованная задача после действия из ⋮: в БД содержимое зашифровано — оставляем открытый текст из редактора.
    final keepPlain = src.encrypted && _pass != null;
    t = src.copy();
    title.text = t.title;
    tagIds = [for (final x in s.tagsOf(t.id)) x.id];
    reminders = [for (final r in s.reminders[t.id] ?? const <Reminder>[]) Reminder.fromMap(r.toMap())];
    if (!keepPlain) {
      notes.text = t.notes;
      _setChecklist([for (final c in s.checklist[t.id] ?? const <ChecklistItem>[]) ChecklistItem.fromMap(c.toMap())]);
    }
    rule = t.isTemplate ? s.series[t.seriesId]?.rule : null;
    _baseline = _snapshot();
  }

  void _setChecklist(List<ChecklistItem> items) {
    checklist = checklistDoneLast(items);
    _checkSel = null;
    for (final c in _checkCtl.values) {
      c.dispose();
    }
    _checkCtl
      ..clear()
      ..addAll({for (final c in checklist) c.id: TextEditingController(text: c.title)});
  }

  /// Отпечаток всего, что сохраняет редактор: сохраняем только при изменениях
  /// (лишнее сохранение экземпляра пометило бы его «изменённым вручную»).
  String _snapshot() {
    _syncText();
    final m = t.toMap()..remove('updated_at');
    return jsonEncode([
      m,
      tagIds,
      [for (final r in reminders) r.toMap()],
      [for (final c in checklist) c.toMap()..remove('sort')],
      rule?.copyWith(start: t.date ?? rule!.start).toJson(),
    ]);
  }

  void _syncText() {
    t.title = title.text.trim();
    t.notes = notes.text;
    for (final c in checklist) {
      c.title = _checkCtl[c.id]?.text ?? c.title;
    }
  }

  @override
  void dispose() {
    title.dispose();
    notes.dispose();
    _passCtl.dispose();
    _notesFocus.dispose();
    for (final f in _checkFocus.values) {
      f.dispose();
    }
    for (final c in _checkCtl.values) {
      c.dispose();
    }
    super.dispose();
  }

  // ---------------- сохранение ----------------

  Future<void> _save() async {
    if (_gone) return;
    _syncText();
    checklist.removeWhere((c) => c.title.trim().isEmpty); // пустой пункт не сохраняем
    final snap = _snapshot();
    if (snap == _baseline) return;
    if (!_saved && t.title.isEmpty && checklist.isEmpty && t.notes.trim().isEmpty) return; // пустой черновик
    final before = app.store.task(t.id);
    final oldReminders = [for (final r in app.store.reminders[t.id] ?? const <Reminder>[]) Reminder.fromMap(r.toMap())];
    final oldRule = before?.isTemplate == true ? app.store.series[before!.seriesId]?.rule : null;
    final messenger = ScaffoldMessenger.of(context);
    try {
      var (toSave, cl) = (t, checklist);
      if (t.encrypted && _pass != null) {
        toSave = t.copy()
          ..notes = ''
          ..encBlob = await sealTask(_pass!, t.notes, checklist);
        cl = const [];
      }
      await app.saveTask(toSave, tagIds: tagIds, reminders: reminders, checklist: cl);
      _saved = true;
      final want = rule?.copyWith(start: t.date);
      if (jsonEncode(want?.toJson()) != jsonEncode(oldRule?.toJson())) {
        if (want != null) {
          await app.run((r) => r.setRepeat(t.id, want, today: app.today));
        } else if (oldRule != null) {
          await app.run((r) => r.removeRepeat(t.id, today: app.today));
        }
      }
      if (mounted) _baseline = _snapshot(); // после выхода контроллеры уже освобождены
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(tr('Не удалось сохранить: {0}', [e]))));
      return;
    }
    // Q12: время убрали → напоминания по началу удалены; «Отменить» возвращает время и их.
    final lostStart = oldReminders.where((r) => r.anchor == ReminderAnchor.start).isNotEmpty;
    if (before?.time != null && t.time == null && lostStart) {
      final (oldTime, oldEnd, id) = (before!.time, before.endTime, t.id);
      messenger.showSnackBar(SnackBar(
        persist: false, // с action Flutter по умолчанию держит снекбар вечно
        content: Text(tr('Время убрано — напоминания удалены')),
        action: SnackBarAction(
          label: tr('Отменить'),
          onPressed: () {
            final cur = app.store.task(id)?.copy();
            if (cur == null) return;
            app.saveTask(cur
              ..time = oldTime
              ..endTime = oldEnd, reminders: oldReminders);
          },
        ),
      ));
    }
  }

  /// Действие из ⋮ пишет в БД напрямую: сначала сохраняем правки, потом перечитываем задачу.
  Future<void> _act(Future<void> Function() fn) async {
    if (!_saved) {
      _baseline = '';
      await _save();
      if (!_saved) return;
    } else {
      await _save();
    }
    await fn();
    final fresh = app.store.task(t.id);
    if (fresh != null && mounted) setState(() => _load(fresh));
  }

  // ---------------- UI ----------------

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return PopScope(
      canPop: _checkSel == null,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _save();
        } else {
          _exitCheckSel();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: pal.bg,
          surfaceTintColor: Colors.transparent,
          leading: _checkSel == null
              ? Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Center(
                    child: TextButton.icon(
                      style: TextButton.styleFrom(
                          backgroundColor: pal.surface,
                          foregroundColor: pal.textSecondary,
                          padding: const EdgeInsets.fromLTRB(8, 0, 12, 0),
                          minimumSize: const Size(0, 36),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))),
                      onPressed: () => Navigator.maybePop(context),
                      icon: const Icon(LucideIcons.chevronLeft, size: 18),
                      label: Text(tr('Назад')),
                    ),
                  ),
                )
              : TextButton(onPressed: _exitCheckSel, child: Text(tr('Отмена'))),
          leadingWidth: 112,
          actions: [
            Center(
              child: Container(
                width: 40,
                height: 36,
                margin: const EdgeInsets.only(right: 8),
                decoration: BoxDecoration(color: pal.surface, borderRadius: BorderRadius.circular(8)),
                child: _moreMenu(context),
              ),
            ),
          ],
        ),
        // Панель форматирования — под списком: тело поднимается над клавиатурой, и панель оказывается прямо над ней.
        body: Column(children: [
          Expanded(child: ListenableBuilder(
          listenable: app,
          builder: (c, _) => ListView(padding: const EdgeInsets.only(bottom: 48), children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (!t.isNote)
                  Padding(
                    padding: const EdgeInsets.only(top: 14, right: 12),
                    child: Icon(
                      t.isDone ? LucideIcons.squareCheck : (t.doneToday ? LucideIcons.star : LucideIcons.square),
                      size: Sz.iconSmall,
                      color: priorityColors[t.priority] ?? pal.checkbox,
                    ),
                  ),
                Expanded(
                  child: TextField(
                    controller: title,
                    autofocus: widget.draft && title.text.isEmpty,
                    maxLines: null,
                    textCapitalization: TextCapitalization.sentences,
                    style: Ty.title.copyWith(color: pal.text),
                    decoration: InputDecoration(hintText: tr('Название'), border: InputBorder.none),
                  ),
                ),
              ]),
            ),
            if (_locked) _lockRow(context),
            if (!_locked) Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                controller: notes
                  ..dim = pal.textSecondary
                  ..accent = context.accent,
                focusNode: _notesFocus,
                maxLines: null,
                style: Ty.body.copyWith(color: pal.text),
                decoration: InputDecoration(hintText: tr('Описание'), border: InputBorder.none),
              ),
            ),
            if (!_locked) _card(context, _checklist(context)),
            _card(context, [_row(context, LucideIcons.folder, _projectLabel(), onTap: t.parentId == null ? _pickProject : null)]),
            if (!t.isNote || t.priority != Priority.medium)
              _card(context, [_row(context, LucideIcons.circleAlert, Priority.labels[t.priority], onTap: _pickPriority,
                color: priorityColors[t.priority])]),
            _card(context, [
            _row(context, LucideIcons.calendarClock, _dateLabel(), onTap: _pickDate,
                empty: t.date == null && !t.someday,
                color: t.date != null || t.someday ? context.accent : null,
                onClear: t.date != null || t.someday ? () => setState(_clearDate) : null),
            if (t.date != null && t.time == null && !t.isNote)
              _row(context, LucideIcons.calendarRange, t.spanEnd == null ? tr('Несколько дней') : tr('До {0}', [humanDate(t.spanEnd!, app.today)]),
                  onTap: _pickEndDate, empty: t.spanEnd == null, onClear: t.spanEnd != null ? () => setState(() => t.endDate = null) : null),
            if (t.date != null)
              _row(context, LucideIcons.clock, t.time == null ? tr('Время') : '${t.time}', onTap: _pickTime, empty: t.time == null,
                  onClear: t.time != null ? () => setState(_clearTime) : null),
            if (t.time != null)
              _row(context, LucideIcons.clock4, _endLabel(), onTap: _pickEnd, empty: t.effectiveDuration == null,
                  onClear: t.effectiveDuration != null ? () => setState(() => t..endTime = null..durationMin = null) : null),
            _row(context, LucideIcons.bell, reminders.isEmpty ? tr('Напомнить') : _remindersLabel(), onTap: _editReminders, empty: reminders.isEmpty),
            if (!t.isNote && !t.isTemplate)
              _row(context, LucideIcons.mapPin,
                  _geo == null ? tr('Место') : '${_geo!.onEnter ? tr('Когда приду') : tr('Когда уйду')} · ${radiusLabel(_geo!.radiusM)} · ${_geo!.label}',
                  onTap: _pickGeo, empty: _geo == null, onClear: _geo == null ? null : () => _setGeo(null)),
            if (!t.isNote && !t.isInstance)
              _row(context, LucideIcons.repeat, rule?.describe() ?? tr('Повторять'), onTap: _pickRepeat, empty: rule == null,
                  onClear: rule != null ? () => setState(() => rule = null) : null),
            if (t.isInstance)
              _row(context, LucideIcons.repeat, app.store.series[t.seriesId]?.rule.describe() ?? tr('Повтор'),
                  onTap: _openTemplate),
            _row(context, LucideIcons.flagTriangleRight,
                t.deadline == null ? tr('Крайний срок') : '${t.deadline!.day} ${tr(ruMonthsShort[t.deadline!.month - 1])} ${t.deadline!.year} · ${deadlineLeft(app.today, t.deadline!)}',
                onTap: _pickDeadline,
                empty: t.deadline == null,
                color: t.deadline != null && t.deadline!.isBefore(app.today) ? dangerColor : null,
                onClear: t.deadline != null ? () => setState(_clearDeadline) : null),
            ]),
            _card(context, [_row(context, LucideIcons.tag, tagIds.isEmpty ? tr('Теги') : tagIds.map((id) => '#${app.store.tag(id)?.title ?? ''}').join(' '),
                onTap: _pickTags, empty: tagIds.isEmpty)]),
            _card(context, _subtasks(context)),
            _card(context, _files(context)),
            if (_saved) _stamps(context),
          ]),
          )),
          ListenableBuilder(
            listenable: _notesFocus,
            builder: (_, _) => _notesFocus.hasFocus ? MdToolbar(notes) : const SizedBox.shrink(),
          ),
        ]),
      ),
    );
  }

  // ---------------- пароль (wiki parol-dlya-zadach) ----------------

  /// Поле «* * * *» с двойной галочкой вместо заметки и чек-листа закрытой задачи.
  Widget _lockRow(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 4, 8),
        child: Row(children: [
          Icon(LucideIcons.lock, size: Sz.iconSmall, color: context.accent),
          const SizedBox(width: 16),
          Expanded(
            child: TextField(
              controller: _passCtl,
              obscureText: true,
              textAlign: TextAlign.center,
              decoration: const InputDecoration(hintText: '* * * *'),
              onSubmitted: _unlock,
            ),
          ),
          IconButton(
            tooltip: tr('Расшифровать'),
            icon: Icon(LucideIcons.checkCheck, color: context.accent),
            onPressed: () => _unlock(_passCtl.text),
          ),
        ]),
      );

  Future<String?> _askPass(String caption) async {
    final r = await showModalBottomSheet<String>(context: context, isScrollControlled: true, builder: (_) => _PassSheet(caption));
    return r == null || r.isEmpty ? null : r;
  }

  void _wrongPass() => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Неверный пароль'))));

  Future<void> _unlock(String p) async {
    if (p.isEmpty) return;
    final s = await unsealTask(p, t.encBlob ?? '', t.id);
    if (!mounted) return;
    if (s == null) {
      _passCtl.clear();
      return _wrongPass();
    }
    final dirty = _snapshot() != _baseline;
    setState(() {
      _pass = p;
      _passCtl.clear();
      notes.text = s.notes;
      _setChecklist(s.checklist);
      if (!dirty) _baseline = _snapshot(); // открытие — не правка
    });
  }

  /// wiki: первый пароль запоминается как основной; другой — уточняем, новый он или опечатка.
  Future<void> _setPass() async {
    final p = await _askPass(tr('Установить пароль'));
    if (p == null || !mounted) return;
    final rec = app.store.setting('taskPassCheck', '');
    if (rec.isNotEmpty && !await passMatches(rec, p)) {
      if (!mounted) return;
      final fresh = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(tr('Пароль отличается от прежнего')),
          content: Text(tr('Использовать новый пароль для этой и следующих задач или вы ошиблись при вводе старого?')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Ввести заново'))),
            TextButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('Новый пароль'))),
          ],
        ),
      );
      if (fresh == null) return;
      if (!fresh) return _setPass();
    }
    if (rec.isEmpty || !await passMatches(rec, p)) await app.setSetting('taskPassCheck', await passCheckRecord(p));
    if (!mounted) return;
    setState(() {
      _pass = p;
      t.encrypted = true;
    });
    await _act(() async {});
  }

  Future<void> _removePass() async {
    final p = await _askPass(tr('Снять пароль'));
    if (p == null) return;
    final s = await unsealTask(p, t.encBlob ?? '', t.id);
    if (!mounted) return;
    if (s == null) return _wrongPass();
    setState(() {
      if (_pass == null) {
        notes.text = s.notes;
        _setChecklist(s.checklist);
      } // уже открыта — в редакторе свежее, чем в шифре
      _pass = null;
      t
        ..encrypted = false
        ..encBlob = null;
    });
    await _act(() async {});
  }

  // ---------------- место (wiki geonotify) ----------------

  Future<void> _pickGeo() async {
    final messenger = ScaffoldMessenger.of(context);
    if (!await GeoService.ensurePermission()) {
      messenger.showSnackBar(SnackBar(
        content: Text(tr('Нужен доступ к геолокации: «Разрешить в любом режиме» и точное местоположение')),
        action: SnackBarAction(label: tr('Настройки'), onPressed: GeoService.openSettings),
      ));
      return;
    }
    if (!mounted) return;
    final r = await pickGeo(context, _geo);
    if (r != null) await _setGeo(r.$1);
  }

  Future<void> _setGeo(GeoPlace? g) => _act(() async {
        await app.run((r) => r.setGeo(t.id, g?.toRow()));
        if (mounted) setState(() => _geo = g);
      });

  /// Группа параметров на карточке, как на референсе: фон surface, радиус 10, разделители от текста.
  Widget _card(BuildContext context, List<Widget> rows) {
    if (rows.isEmpty) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(color: context.pal.surface, borderRadius: BorderRadius.circular(10)),
      child: Material(
        type: MaterialType.transparency,
        child: Column(children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) const Divider(indent: 56, height: 1),
            rows[i],
          ],
        ]),
      ),
    );
  }

  /// «Создана … | Изменена …» внизу (референс: mobile-task-details).
  Widget _stamps(BuildContext context) {
    String f(int ms) {
      final d = DateTime.fromMillisecondsSinceEpoch(ms);
      String two(int x) => x.toString().padLeft(2, '0');
      return '${two(d.day)}.${two(d.month)}.${d.year}, ${two(d.hour)}:${two(d.minute)}';
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Text(tr('Создана {0}   |   Изменена {1}', [f(t.createdAt), f(t.updatedAt)]),
          textAlign: TextAlign.center, style: Ty.taskMeta.copyWith(color: context.pal.textSecondary)),
    );
  }

  Widget _row(BuildContext context, IconData icon, String text,
      {VoidCallback? onTap, VoidCallback? onClear, Color? color, bool empty = false}) {
    final pal = context.pal;
    return ListTile(
      leading: Icon(icon, size: Sz.iconSmall, color: color ?? pal.textSecondary),
      // незаполненный параметр — серым, как на референсе
      title: Text(text, style: Ty.body.copyWith(color: onTap == null || empty ? pal.textSecondary : pal.text)),
      trailing: onClear == null
          ? null
          : IconButton(tooltip: tr('Очистить'), icon: const Icon(LucideIcons.x, size: Sz.iconSmall), onPressed: onClear),
      onTap: onTap,
    );
  }

  // ---------------- чек-лист ----------------

  void _addCheck() => setState(() {
        final c = ChecklistItem(taskId: t.id);
        checklist.insert(checklist.where((x) => !x.done).length, c); // над выполненными
        _newCheck = c.id;
        _checkCtl[c.id] = TextEditingController();
        _checkOpen = true;
        _focusCheck(c.id);
      });

  // autofocus не отнимает фокус у соседнего поля — просим явно после кадра.
  void _focusCheck(String id) =>
      WidgetsBinding.instance.addPostFrameCallback((_) => _checkFocus[id]?.requestFocus());

  void _exitCheckSel() => setState(() => _checkSel = null);

  /// wiki: chek-list — заголовок со счётчиком, свёрнут по умолчанию, «+», перетаскивание,
  /// выполненные вниз, долгое нажатие — выделение (Удалить / Выполнить / Выбрать все).
  List<Widget> _checklist(BuildContext context) {
    final pal = context.pal;
    final sel = _checkSel;
    if (t.isNote && checklist.isEmpty && !_noteChecklist) {
      return [_row(context, LucideIcons.listChecks, tr('Больше параметров'), onTap: () => setState(() => _noteChecklist = true))];
    }
    final done = checklist.where((c) => c.done).length;
    final header = ListTile(
      leading: Icon(LucideIcons.listChecks, size: Sz.iconSmall, color: context.accent),
      title: Text(sel != null || checklist.isEmpty ? tr('Чек-лист') : tr('Чек-лист ({0}/{1} выполнено)', [done, checklist.length]),
          style: Ty.body.copyWith(color: pal.text)),
      trailing: sel != null
          ? TextButton(
              onPressed: () => setState(() => _checkSel = {for (final c in checklist) c.id}),
              child: Text(tr('Выбрать все')))
          : Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(tooltip: tr('Добавить пункт'), icon: const Icon(LucideIcons.plus, size: Sz.iconSmall), onPressed: _addCheck),
              if (checklist.isNotEmpty)
                IconButton(
                  tooltip: _checkOpen ? tr('Свернуть') : tr('Развернуть'),
                  icon: Icon(_checkOpen ? LucideIcons.chevronUp : LucideIcons.chevronDown, size: Sz.iconSmall),
                  onPressed: () => setState(() => _checkOpen = !_checkOpen),
                ),
            ]),
      onTap: checklist.isEmpty ? _addCheck : () => setState(() => _checkOpen = !_checkOpen),
    );
    if (checklist.isEmpty || !_checkOpen && sel == null) return [header];
    Widget item(int i) {
      final c = checklist[i];
      final picked = sel?.contains(c.id) ?? false;
      final style = Ty.body.copyWith(
        color: c.done ? pal.textSecondary : pal.text,
        decoration: c.done ? TextDecoration.lineThrough : null,
      );
      void toggleSel() => setState(() {
            final s = {...?_checkSel};
            if (!s.remove(c.id)) s.add(c.id);
            _checkSel = s.isEmpty ? null : s;
          });
      final body = Container(
        color: picked ? context.accent.withValues(alpha: 0.15) : null,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(children: [
          if (sel != null)
            RadioGroup<bool>(
              groupValue: picked,
              onChanged: (_) => toggleSel(),
              child: const Radio<bool>(value: true, toggleable: true),
            )
          else
            Checkbox(
              value: c.done,
              onChanged: (v) => setState(() {
                c.done = v ?? false;
                checklist = checklistDoneLast(checklist);
              }),
            ),
          Expanded(
            // Поле ввода — только у редактируемого пункта: у TextField своё долгое нажатие (выделение текста).
            child: c.id == _newCheck && sel == null
                ? TextField(
                    controller: _checkCtl[c.id],
                    focusNode: _checkFocus[c.id] ??= FocusNode(),
                    maxLines: null,
                    style: style,
                    onTapOutside: (_) => setState(() => _newCheck = null),
                    decoration: InputDecoration(border: InputBorder.none, hintText: tr('Пункт')),
                  )
                : InkWell(
                    onLongPress: sel == null ? () => setState(() {
                          _checkSel = {c.id};
                          _newCheck = null;
                        }) : null,
                    onTap: sel != null
                        ? toggleSel
                        : () => setState(() {
                              _newCheck = c.id;
                              _focusCheck(c.id);
                            }),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text(_checkCtl[c.id]?.text ?? c.title, style: style),
                    ),
                  ),
          ),
          ReorderableDragStartListener(
            index: i,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Icon(LucideIcons.gripHorizontal, size: Sz.iconSmall, color: pal.textSecondary),
            ),
          ),
        ]),
      );
      if (sel != null || c.id == _newCheck || !app.store.flag('swipes', true)) return KeyedSubtree(key: ValueKey(c.id), child: body);
      // wiki interface: свайп вправо — выполнить пункт, влево — удалить
      final check = SwipeAction(LucideIcons.check, c.done ? tr('Вернуть') : tr('Выполнить'), context.accent, () async => setState(() {
            c.done = !c.done;
            checklist = checklistDoneLast(checklist);
          }));
      final del = SwipeAction(LucideIcons.trash2, tr('Удалить'), dangerColor, () async => setState(() {
            checklist.remove(c);
            _checkCtl.remove(c.id)?.dispose();
            _checkFocus.remove(c.id)?.dispose();
          }));
      return SwipeRow(key: ValueKey(c.id), right: [check], left: [del], longRight: check, longLeft: del, child: body);
    }

    return [
      header,
      ReorderableListView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        buildDefaultDragHandles: false,
        itemCount: checklist.length,
        onReorderItem: (from, to) => setState(() {
          checklist.insert(to, checklist.removeAt(from));
          checklist = checklistDoneLast(checklist); // выполненный не поднять над невыполненными
        }),
        itemBuilder: (_, i) => item(i),
      ),
      if (sel != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
          child: Row(children: [
            Expanded(child: Text(tr('Выбрано: {0}', [sel.length]), style: Ty.body.copyWith(color: pal.textSecondary))),
            TextButton.icon(
              icon: const Icon(LucideIcons.trash2, size: Sz.iconSmall),
              label: Text(tr('Удалить')),
              onPressed: () => setState(() {
                checklist.removeWhere((c) => sel.contains(c.id));
                for (final id in sel) {
                  _checkCtl.remove(id)?.dispose();
                  _checkFocus.remove(id)?.dispose();
                }
                _checkSel = null;
              }),
            ),
            TextButton.icon(
              icon: const Icon(LucideIcons.checkCheck, size: Sz.iconSmall),
              label: Text(tr('Выполнить')),
              onPressed: () => setState(() {
                for (final c in checklist) {
                  if (sel.contains(c.id)) c.done = true;
                }
                checklist = checklistDoneLast(checklist);
                _checkSel = null;
              }),
            ),
          ]),
        ),
    ];
  }

  // ---------------- проект ----------------

  String _projectLabel() {
    final p = app.store.project(t.projectId);
    if (p == null) return tr('Без проекта');
    final sec = app.store.sections.where((s) => s.id == t.sectionId).firstOrNull;
    return sec == null ? p.title : '${p.title} / ${sec.title}';
  }

  Future<void> _pickProject() async {
    final r = await pickProjectSection(context, app, tr('Проект'));
    if (r == null) return;
    setState(() {
      t.projectId = r.$1.$1;
      t.sectionId = r.$1.$2;
    });
  }

  Future<void> _pickPriority() async {
    final r = await pickFrom<int>(context, tr('Приоритет'), [for (var i = 3; i >= 1; i--) (Priority.labels[i], i)]);
    if (r != null) setState(() => t.priority = r.$1);
  }

  // ---------------- дата и время ----------------

  String _dateLabel() {
    if (t.date != null) return humanDate(t.date!, app.today) + (t.evening && t.time == null ? tr(', вечером') : '');
    return t.someday ? tr('Когда-нибудь') : tr('Дата');
  }

  String _endLabel() {
    final d = t.effectiveDuration;
    if (d == null) return tr('Окончание');
    final end = LocalTime.fromMinutes((t.time!.minutes + d) % 1440);
    final h = d ~/ 60, m = d % 60;
    return tr('Окончание {0} ({1})', [end, [if (h > 0) tr('{0} ч', [h]), if (m > 0 || h == 0) tr('{0} мин', [m])].join(' ')]);
  }

  void _clearDate() {
    t
      ..date = null
      ..someday = false
      ..evening = false;
    _clearTime();
    rule = null; // повтор без даты невозможен
  }

  void _clearTime() {
    t
      ..time = null
      ..endTime = null
      ..durationMin = null;
    reminders.removeWhere((r) => r.anchor == ReminderAnchor.start); // Q4: по началу только со временем
  }

  Future<void> _pickDate() async {
    final r = await showDateSheet(context, app.today, (date: t.date, someday: t.someday, evening: t.evening, time: t.time),
        allowSomeday: !t.isNote, withTime: true);
    if (r == null) return;
    setState(() {
      if (r.date == null) {
        _clearDate();
        t.someday = r.someday;
        return;
      }
      final span = t.spanEnd == null ? null : t.spanEnd!.epochDay - t.date!.epochDay; // перенос сохраняет число дней
      t
        ..endDate = span == null ? null : r.date!.addDays(span)
        ..date = r.date
        ..someday = false
        ..evening = r.evening;
      _setTime(r.time);
    });
  }

  /// Последний день многодневной задачи (без времени).
  Future<void> _pickEndDate() async {
    final first = t.date!.addDays(1), cur = t.spanEnd ?? first;
    final p = await showDatePicker(
      context: context,
      helpText: tr('Последний день'),
      initialDate: DateTime(cur.year, cur.month, cur.day),
      firstDate: DateTime(first.year, first.month, first.day),
      lastDate: DateTime(first.year + 10),
    );
    if (p != null) setState(() => t.endDate = LocalDate.fromDateTime(p));
  }

  Future<void> _pickTime() async {
    final cur = t.time ?? const LocalTime(9, 0);
    final p = await showTimePicker(context: context, initialTime: TimeOfDay(hour: cur.hour, minute: cur.minute));
    if (p != null) setState(() => _setTime(LocalTime(p.hour, p.minute)));
  }

  /// Новое время начала: сдвигает окончание с сохранением длительности, снимает «Вечером».
  void _setTime(LocalTime? time) {
    if (time == null) {
      if (t.time != null) _clearTime();
      return;
    }
    final had = t.time != null;
    final dur = t.effectiveDuration;
    t
      ..time = time
      ..endDate = null // со временем задача однодневная
      ..evening = false;
    if (t.endTime != null && dur != null) t.endTime = LocalTime.fromMinutes((time.minutes + dur) % 1440);
    // «Создавать уведомление автоматически» (SPEC §4) при первой установке времени.
    if (!had && app.store.flag('autoReminder', true) && !reminders.any((r) => r.anchor == ReminderAnchor.start)) {
      reminders.add(Reminder(taskId: t.id, alarm: app.store.flag('alarmDefault', false)));
    }
  }

  Future<void> _pickEnd() async {
    final cur = LocalTime.fromMinutes((t.time!.minutes + (t.effectiveDuration ?? 60)) % 1440);
    final p = await showTimePicker(
        context: context, helpText: tr('Окончание'), initialTime: TimeOfDay(hour: cur.hour, minute: cur.minute));
    if (p == null) return;
    setState(() => t
      ..endTime = LocalTime(p.hour, p.minute)
      ..durationMin = null);
  }

  Future<void> _pickDeadline() async {
    final d = await showDeadlineSheet(context, app.today, t.deadline);
    if (d == null) return;
    setState(() {
      t.deadline = d;
      // Автоуведомление за 1 день до срока (wiki: dedlayn), как автонапоминание по времени.
      if (app.store.flag('autoReminder', true) && !reminders.any((r) => r.anchor == ReminderAnchor.deadline)) {
        reminders.add(Reminder(taskId: t.id, anchor: ReminderAnchor.deadline, offsetMin: 1440));
      }
    });
  }

  void _clearDeadline() {
    t.deadline = null;
    reminders.removeWhere((r) => r.anchor == ReminderAnchor.deadline); // без срока они не сработают
  }

  // ---------------- напоминания ----------------

  String _remindersLabel() => reminders
      .map((r) => '${Reminder.label(r.offsetMin)}${r.anchor == ReminderAnchor.deadline ? tr(' (срок)') : ''}${r.alarm ? ' ⏰' : ''}')
      .join(', ');

  /// Без дублей: то же смещение от того же якоря второй раз не добавляется.
  void _addReminder(ReminderAnchor a, int m) {
    if (reminders.length >= 5 || reminders.any((r) => r.anchor == a && r.offsetMin == m)) return;
    reminders.add(Reminder(taskId: t.id, anchor: a, offsetMin: m, alarm: app.store.flag('alarmDefault', false)));
  }

  /// «За N минут/часов/дней» — до 30 дней.
  Future<int?> _askOffset(BuildContext context) {
    final ctl = TextEditingController(text: '10');
    var unit = 1;
    return showDialog<int>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) {
          int? value() => switch (int.tryParse(ctl.text.trim())) { final n? when n > 0 && n * unit <= 30 * 1440 => n * unit, _ => null };
          return AlertDialog(
            title: Text(tr('Напомнить за')),
            content: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                controller: ctl,
                autofocus: true,
                keyboardType: TextInputType.number,
                onChanged: (_) => set(() {}),
                decoration: InputDecoration(errorText: value() == null ? tr('От 1 и не больше 30 дней') : null),
              ),
              const SizedBox(height: 12),
              SegmentedButton<int>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(value: 1, label: Text(tr('мин'))),
                  ButtonSegment(value: 60, label: Text(tr('часов'))),
                  ButtonSegment(value: 1440, label: Text(tr('дней'))),
                ],
                selected: {unit},
                onSelectionChanged: (v) => set(() => unit = v.first),
              ),
            ]),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c), child: Text(tr('Отмена'))),
              TextButton(onPressed: value() == null ? null : () => Navigator.pop(c, value()), child: Text(tr('Добавить'))),
            ],
          );
        },
      ),
    );
  }

  Future<void> _editReminders() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (c) => StatefulBuilder(builder: (c, set) {
        void upd(VoidCallback f) {
          set(f);
          setState(() {});
        }

        final canAdd = reminders.length < 5 && (t.time != null || t.deadline != null);
        return SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(padding: const EdgeInsets.all(16), child: Text(tr('Напоминания'), style: Ty.sheetTitle)),
            if (t.time == null && t.deadline == null)
              Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(tr('Укажите время или крайний срок, чтобы добавить напоминание')),
              ),
            for (final r in reminders)
              ListTile(
                title: Text('${Reminder.label(r.offsetMin)}${r.anchor == ReminderAnchor.deadline ? tr(' до крайнего срока') : ''}'),
                leading: IconButton(
                  tooltip: r.alarm ? tr('Будильник: вкл') : tr('Будильник: выкл'),
                  icon: Icon(r.alarm ? LucideIcons.alarmClock : LucideIcons.bell, color: r.alarm ? c.accent : null),
                  onPressed: () => upd(() => r.alarm = !r.alarm),
                ),
                trailing: IconButton(
                  tooltip: tr('Удалить'),
                  icon: const Icon(LucideIcons.x),
                  onPressed: () => upd(() => reminders.remove(r)),
                ),
              ),
            if (canAdd)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: Wrap(spacing: 8, runSpacing: 8, children: [
                  if (t.time != null)
                    for (final m in const [0, 5, 15, 30, 60, 1440])
                      ActionChip(
                        label: Text(Reminder.label(m)),
                        onPressed: () => upd(() => _addReminder(ReminderAnchor.start, m)),
                      ),
                  if (t.deadline != null)
                    ActionChip(
                      label: Text(tr('За 1 день до срока')),
                      onPressed: () => upd(() => _addReminder(ReminderAnchor.deadline, 1440)),
                    ),
                  // wiki uvedomleniya: произвольный интервал (от начала, а без времени — от крайнего срока)
                  ActionChip(
                    avatar: const Icon(LucideIcons.slidersHorizontal, size: 16),
                    label: Text(tr('Свой интервал…')),
                    onPressed: () async {
                      final m = await _askOffset(c);
                      if (m != null) upd(() => _addReminder(t.time != null ? ReminderAnchor.start : ReminderAnchor.deadline, m));
                    },
                  ),
                ]),
              ),
          ]),
        );
      }),
    );
  }

  // ---------------- повтор ----------------

  /// Метка пункта «Настроить…» в шите повторов (сравнивается по ссылке).
  static final _custom = RecurrenceRule(freq: Freq.daily, start: LocalDate(2000, 1, 1));

  Future<void> _pickRepeat() async {
    final d = t.date ?? app.today;
    final r = await pickFrom<RecurrenceRule?>(context, tr('Повторять'), [
      (tr('Не повторять'), null),
      (tr('Ежедневно'), RecurrenceRule(freq: Freq.daily, start: d)),
      (tr('По будням'), RecurrenceRule(freq: Freq.weekly, start: d, byWeekday: const [1, 2, 3, 4, 5])),
      (tr('Еженедельно ({0})', [tr(ruWeekdaysShort[d.weekday - 1]).toLowerCase()]), RecurrenceRule(freq: Freq.weekly, start: d)),
      (tr('Ежемесячно ({0} числа)', [d.day]), RecurrenceRule(freq: Freq.monthly, start: d)),
      (tr('Ежегодно ({0} {1}.)', [d.day, tr(ruMonthsShort[d.month - 1])]), RecurrenceRule(freq: Freq.yearly, start: d)),
      (tr('Настроить…'), _custom),
    ]);
    if (r == null) return;
    var picked = r.$1;
    if (identical(picked, _custom)) {
      if (!mounted) return;
      picked = await editRepeat(context, rule?.copyWith(start: d) ?? RecurrenceRule(freq: Freq.weekly, start: d), app.today);
      if (picked == null) return;
    }
    setState(() {
      rule = picked;
      if (picked != null) {
        t
          ..date = picked.start // дата начала повторов = дата задачи (при сохранении start берётся из неё)
          ..someday = false;
      }
    });
  }

  Future<void> _openTemplate() async {
    final tpl = app.store.series[t.seriesId]?.templateId;
    final task = tpl == null ? null : app.store.task(tpl);
    if (task == null) return;
    await _save();
    if (mounted) await openTask(context, app, task);
  }

  // ---------------- теги ----------------

  Future<void> _pickTags() async {
    await pickTags(context, app, tagIds, onChange: () => setState(() {}));
  }

  // ---------------- подзадачи ----------------

  List<Widget> _subtasks(BuildContext context) {
    final pal = context.pal;
    final kids = _saved ? app.store.childrenOf(t.id) : const <Task>[];
    return [
      if (kids.isNotEmpty) ReorderableTasks(app, kids, shrink: true),
      ListTile(
        leading: Icon(LucideIcons.plus, size: Sz.iconSmall, color: pal.textSecondary),
        title: Text(tr('Добавить подзадачу'), style: Ty.body.copyWith(color: pal.textSecondary)),
        onTap: _addSubtask,
      ),
    ];
  }

  /// wiki: «+» в блоке «Подзадачи» — отдельный экран создания со всеми параметрами; новая встаёт в конец.
  Future<void> _addSubtask() async {
    await _act(() async {}); // родитель должен быть в БД
    if (!_saved || !mounted) return;
    await openSubtaskDraft(context, app, t);
    if (mounted) setState(() {});
  }

  // ---------------- файлы (wiki prikreplenie-faylov) ----------------

  /// У экземпляра повтора файлы общие с шаблоном (wiki: файл шаблона доступен в задачах по нему).
  String get _fileOwner => t.isInstance ? app.store.series[t.seriesId]?.templateId ?? t.id : t.id;

  List<Widget> _files(BuildContext context) {
    final pal = context.pal;
    final sort = AttachSort.values.byName(app.store.setting('attachSort', AttachSort.added.name));
    final big = app.store.flag('attachBig', false);
    final all = sortAttachments(app.store.attachments[_fileOwner] ?? const [], sort);
    final images = [for (final a in all) if (a.isImage) a];
    final docs = [for (final a in all) if (!a.isImage) a];
    Widget thumb(Attachment a) => GestureDetector(
          onTap: () => _openFile(a),
          onLongPress: () => _fileMenu(a),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: Image.file(File(a.path),
                width: big ? double.infinity : 120,
                height: big ? null : 120,
                fit: big ? BoxFit.fitWidth : BoxFit.cover,
                cacheWidth: big ? null : 360,
                errorBuilder: (_, _, _) => Container(width: 120, height: 120, color: pal.surface, child: const Icon(LucideIcons.imageOff))),
          ),
        );
    final pics = Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: big
          ? Column(children: [for (final a in images) Padding(padding: const EdgeInsets.only(bottom: 8), child: thumb(a))])
          : Wrap(spacing: 8, runSpacing: 8, children: [for (final a in images) thumb(a)]),
    );
    final list = [
      for (final a in docs)
        ListTile(
          dense: true,
          leading: Container(
            width: 28,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(border: Border.all(color: pal.textSecondary), borderRadius: BorderRadius.circular(4)),
            child: Text(a.ext.length > 4 ? a.ext.substring(0, 4) : a.ext, style: TextStyle(fontSize: 9, color: pal.textSecondary)),
          ),
          title: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: Ty.body.copyWith(color: pal.text)),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            Text(fileSizeLabel(a.size), style: Ty.body.copyWith(color: pal.textSecondary)),
            IconButton(tooltip: tr('Действия'), icon: const Icon(LucideIcons.ellipsis), onPressed: () => _fileMenu(a)),
          ]),
          onTap: () => _openFile(a),
        ),
    ];
    return [
      ListTile(
        leading: Icon(LucideIcons.paperclip, size: Sz.iconSmall, color: all.isEmpty ? pal.textSecondary : context.accent),
        title: Text(all.isEmpty ? tr('Файлы') : tr('Файлы · {0}', [all.length]), style: Ty.body.copyWith(color: all.isEmpty ? pal.textSecondary : pal.text)),
        onTap: _pickFiles,
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          IconButton(tooltip: tr('Прикрепить файл'), icon: const Icon(LucideIcons.plus, size: Sz.iconSmall), onPressed: _pickFiles),
          if (all.isNotEmpty)
            PopupMenuButton<String>(
              tooltip: tr('Вид и сортировка'),
              icon: const Icon(LucideIcons.ellipsisVertical, size: Sz.iconSmall),
              onSelected: (v) => v == 'big' ? app.setSetting('attachBig', big ? '0' : '1') : app.setSetting('attachSort', v),
              itemBuilder: (_) => [
                for (final (v, l) in [(AttachSort.az, tr('А–Я')), (AttachSort.za, tr('Я–А')), (AttachSort.added, tr('По времени добавления'))])
                  CheckedPopupMenuItem(value: v.name, checked: sort == v, child: Text(l)),
                if (images.isNotEmpty) const PopupMenuDivider(),
                if (images.isNotEmpty) PopupMenuItem(value: 'big', child: Text(big ? tr('Маленькие превью') : tr('Большие превью'))),
              ],
            ),
        ]),
      ),
      // Как в приложении: маленькие превью над списком, большие — под ним.
      if (images.isNotEmpty && !big) pics,
      ...list,
      if (images.isNotEmpty && big) pics,
    ];
  }

  Future<void> _pickFiles() async {
    final messenger = ScaffoldMessenger.of(context);
    final picked = await FilePicker.pickFiles();
    if (picked.isEmpty) return;
    final dir = await Env.filesDir();
    await _act(() async {
      for (final f in picked) {
        if (f.path == null) continue;
        try {
          await app.run((r) => r.attachFile(_fileOwner, File(f.path!), dir, name: f.name));
        } on AttachError catch (e) {
          messenger.showSnackBar(SnackBar(content: Text('$e')));
          break;
        } on FileSystemException catch (e) {
          messenger.showSnackBar(SnackBar(content: Text(tr('Не удалось прикрепить «{0}»: {1}', [f.name, e.message]))));
        }
      }
    });
  }

  Future<void> _openFile(Attachment a) async {
    final messenger = ScaffoldMessenger.of(context);
    final r = await OpenFilex.open(a.path);
    if (r.type != ResultType.done) messenger.showSnackBar(SnackBar(content: Text(tr('Не удалось открыть: {0}', [r.message]))));
  }

  Future<void> _fileMenu(Attachment a) async {
    final v = await showModalBottomSheet<String>(
      context: context,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(title: Text(a.name, style: Ty.sheetTitle), subtitle: Text(fileSizeLabel(a.size))),
          ListTile(leading: const Icon(LucideIcons.externalLink), title: Text(tr('Открыть')), onTap: () => Navigator.pop(c, 'open')),
          ListTile(leading: const Icon(LucideIcons.share2), title: Text(tr('Поделиться')), onTap: () => Navigator.pop(c, 'share')),
          ListTile(
              leading: const Icon(LucideIcons.trash2, color: dangerColor),
              title: Text(tr('Удалить'), style: TextStyle(color: dangerColor)),
              onTap: () => Navigator.pop(c, 'delete')),
        ]),
      ),
    );
    if (!mounted) return;
    switch (v) {
      case 'open':
        await _openFile(a);
      case 'share':
        // Файл хранится под id; делимся копией с настоящим именем (fileNameOverrides Android не учитывает).
        final tmp = await Directory(p.join((await getTemporaryDirectory()).path, 'share')).create(recursive: true);
        final f = await File(a.path).copy(p.join(tmp.path, a.name));
        await SharePlus.instance.share(ShareParams(files: [XFile(f.path)]));
      case 'delete':
        final ok = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: Text(tr('Удалить «{0}»?', [a.name])),
            content: Text(tr('Удалённый файл восстановить нельзя.')),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Отмена'))),
              TextButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('Удалить'))),
            ],
          ),
        );
        if (ok == true) await app.run((r) => r.deleteAttachment(a.id));
    }
  }

  // ---------------- ⋮ ----------------

  Widget _moreMenu(BuildContext context) {
    final canToday = t.isOpen && t.date != null && !t.date!.isAfter(app.today) && !t.isNote;
    final fav = app.store.isFavorite('task', t.id);
    return PopupMenuButton<String>(
      icon: const Icon(LucideIcons.ellipsisVertical),
      onSelected: (v) => _onMenu(context, v),
      itemBuilder: (_) => [
        if (!t.isNote) PopupMenuItem(value: 'done', child: Text(t.isDone ? tr('Вернуть в работу') : tr('Завершить'))),
        if (canToday) PopupMenuItem(value: 'today', child: Text(tr('Завершить на сегодня'))),
        if (t.doneToday) PopupMenuItem(value: 'untoday', child: Text(tr('Снять «на сегодня»'))),
        if (!t.isNote)
          PopupMenuItem(value: 'cancel', child: Text(t.status == TaskStatus.cancelled ? tr('Вернуть отменённую') : tr('Отменить задачу'))),
        PopupMenuItem(value: 'move', child: Text(tr('Перенести'))),
        PopupMenuItem(value: 'archive', child: Text(t.archivedAt != null ? tr('Вернуть из архива') : tr('В архив'))),
        PopupMenuItem(value: 'pin', child: Text(t.pinned ? tr('Открепить') : tr('Закрепить'))),
        PopupMenuItem(value: 'fav', child: Text(fav ? tr('Удалить из избранного') : tr('Добавить в избранное'))),
        PopupMenuItem(value: 'kind', child: Text(t.isNote ? tr('Сделать задачей') : tr('Сделать заметкой'))),
        PopupMenuItem(value: 'pomodoro', child: Text(tr('Помодоро'))),
        if (!t.encrypted) PopupMenuItem(value: 'setPass', child: Text(tr('Задать новый пароль'))),
        if (_locked) PopupMenuItem(value: 'decrypt', child: Text(tr('Расшифровать'))),
        if (t.encrypted) PopupMenuItem(value: 'removePass', child: Text(tr('Снять пароль'))),
        if (_saved) PopupMenuItem(value: 'copy', child: Text(tr('Копировать'))),
        PopupMenuItem(value: 'share', child: Text(tr('Поделиться'))),
        if (t.isInstance) PopupMenuItem(value: 'template', child: Text(tr('Перейти к шаблону'))),
        PopupMenuItem(value: 'delete', child: Text(tr('Удалить'))),
        if (t.seriesId != null) PopupMenuItem(value: 'deleteSeries', child: Text(tr('Удалить шаблон и все его задачи'))),
      ],
    );
  }

  Future<void> _onMenu(BuildContext context, String v) async {
    final id = t.id;
    final today = app.today;
    switch (v) {
      case 'done':
        await _act(() => app.toggleDone(app.store.task(id)!));
      case 'today':
        await _act(() => app.setDoneToday(app.store.task(id)!, true));
      case 'untoday':
        await _act(() => app.setDoneToday(app.store.task(id)!, false));
      case 'cancel':
        final c = t.status != TaskStatus.cancelled;
        await _act(() => app.run((r) => r.setCancelled(id, c)));
      case 'move':
        await _pickProject();
      case 'archive':
        final a =t.archivedAt == null;
        await _act(() => app.run((r) => r.setArchived([id], a, today: today)));
      case 'pin':
        setState(() => t.pinned = !t.pinned);
      case 'fav':
        final f = !app.store.isFavorite('task', id);
        await _act(() => app.run((r) => r.setFavorite('task', id, f)));
      case 'kind':
        setState(() {
          t.kind = t.isNote ? TaskKind.task : TaskKind.note;
          if (t.isNote) {
            rule = null; // Q11: у заметки нет повтора
            t.someday = false;
          }
        });
      case 'setPass':
        await _setPass();
      case 'decrypt':
        final p = await _askPass(tr('Расшифровать'));
        if (p != null) await _unlock(p);
      case 'removePass':
        await _removePass();
      case 'pomodoro':
        await _save(); // таймер пишет сессии с task_id — задача должна быть в БД
        if (app.store.task(id) != null && context.mounted) await openPomodoro(context, app, taskId: id);
      case 'copy':
        await _save();
        app.clip = (section: false, ids: [id]);
        if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Скопировано. Вставить — ⋮ проекта'))));
      case 'share':
        await SharePlus.instance.share(ShareParams(text: taskShareText(t, checklist, app.store.childrenOf(id))));
      case 'template':
        await _openTemplate();
      case 'deleteSeries':
        final sid = t.seriesId!;
        final ok = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: Text(tr('Удалить серию?')),
            content: Text(tr('Шаблон и все задачи повтора переместятся в корзину.')),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Отменить'))),
              TextButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('Удалить'))),
            ],
          ),
        );
        if (ok != true) return;
        _gone = true;
        await app.run((r) => r.deleteSeries(sid));
        if (context.mounted) Navigator.of(context).pop();
      case 'delete':
        final messenger = ScaffoldMessenger.of(context);
        if (_saved) {
          await _save();
          final ids = await app.softDelete([id]);
          messenger.showSnackBar(SnackBar(
            persist: false,
            content: Text(tr('Задача перемещена в корзину')),
            action: SnackBarAction(label: tr('Отменить'), onPressed: () => app.restore(ids)),
          ));
        }
        _gone = true;
        if (context.mounted) Navigator.of(context).pop();
    }
  }
}

/// Шит ввода пароля задачи: ✕ · заголовок · ✓ (wiki parol-dlya-zadach). Контроллер живёт со своим шитом:
/// освободить его сразу после pop нельзя — шит ещё анимируется и перестраивается.
class _PassSheet extends StatefulWidget {
  const _PassSheet(this.caption);
  final String caption;
  @override
  State<_PassSheet> createState() => _PassSheetState();
}

class _PassSheetState extends State<_PassSheet> {
  final ctl = TextEditingController();

  @override
  void dispose() {
    ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 16),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Row(children: [
                IconButton(tooltip: tr('Закрыть'), icon: const Icon(LucideIcons.x), onPressed: () => Navigator.pop(context)),
                Expanded(child: Text(widget.caption, textAlign: TextAlign.center, style: Ty.title)),
                IconButton(
                    tooltip: tr('Готово'),
                    icon: Icon(LucideIcons.check, color: context.accent),
                    onPressed: () => Navigator.pop(context, ctl.text)),
              ]),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: TextField(
                  controller: ctl,
                  autofocus: true,
                  obscureText: true,
                  decoration: InputDecoration(hintText: tr('Пароль')),
                  onSubmitted: (v) => Navigator.pop(context, v),
                ),
              ),
            ]),
          ),
        ),
      );
}

/// Шит тегов (+ создание). Меняет [tagIds] на месте и возвращает его.
Future<List<String>> pickTags(BuildContext context, AppState app, List<String> tagIds, {VoidCallback? onChange}) async {
  final ctl = TextEditingController();
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (c) => StatefulBuilder(builder: (c, set) {
      Future<void> add() async {
        final name = ctl.text.trim().replaceFirst(RegExp('^#'), '');
        if (name.isEmpty) return;
        final found = app.store.tags.where((x) => x.title.toLowerCase() == name.toLowerCase()).firstOrNull;
        final tag = found ?? Tag(title: name, color: randomTagColor());
        if (found == null) await app.run((r) => r.saveTag(tag));
        ctl.clear();
        set(() => tagIds.contains(tag.id) ? null : tagIds.add(tag.id));
        onChange?.call();
      }

      return Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom),
        child: SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(padding: const EdgeInsets.all(16), child: Text(tr('Теги'), style: Ty.sheetTitle)),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Wrap(spacing: 8, runSpacing: 8, children: [
                for (final tag in app.store.tags)
                  FilterChip(
                    label: Text(tag.title),
                    selected: tagIds.contains(tag.id),
                    onSelected: (v) {
                      set(() => v ? tagIds.add(tag.id) : tagIds.remove(tag.id));
                      onChange?.call();
                    },
                  ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 16),
              child: TextField(
                controller: ctl,
                decoration: InputDecoration(
                  hintText: tr('Новый тег'),
                  suffixIcon: IconButton(tooltip: tr('Добавить тег'), icon: const Icon(LucideIcons.plus), onPressed: add),
                ),
                onSubmitted: (_) => add(),
              ),
            ),
          ]),
        ),
      );
    }),
  );
  // ctl не освобождаем: поле шита ещё живёт в анимации закрытия (assert _dependents.isEmpty).
  return tagIds;
}

/// Выбор проекта/секции: `((projectId, sectionId),)`, null — закрыли.
Future<((String?, String?),)?> pickProjectSection(BuildContext context, AppState app, String title) {
  final s = app.store;
  return pickFrom<(String?, String?)>(context, title, [
    (tr('Без проекта'), (null, null)),
    for (final p in s.activeProjects) ...[
      (p.title, (p.id, null)),
      for (final sec in s.sections.where((x) => x.projectId == p.id && x.deletedAt == null)) ('    ${sec.title}', (p.id, sec.id)),
    ],
  ]);
}

/// Простой шит-список. null — закрыли без выбора; иначе `(значение,)` (значение само может быть null).
/// Диалог ввода названия (проект, секция).
Future<String?> askName(BuildContext context, String title, {String initial = '', String? action}) {
  final ctl = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: ctl,
        autofocus: true,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(hintText: tr('Название')),
        onSubmitted: (v) => Navigator.pop(c, v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: Text(tr('Отменить'))),
        TextButton(onPressed: () => Navigator.pop(c, ctl.text), child: Text(action ?? tr('Создать'))),
      ],
    ),
  );
}

Future<(T,)?> pickFrom<T>(BuildContext context, String title, List<(String, T)> items) => showModalBottomSheet<(T,)>(
      context: context,
      isScrollControlled: true,
      builder: (c) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.7),
          child: ListView(shrinkWrap: true, children: [
            Padding(padding: const EdgeInsets.all(16), child: Text(title, style: Ty.sheetTitle)),
            for (final (label, value) in items) ListTile(title: Text(label), onTap: () => Navigator.pop(c, (value,))),
          ]),
        ),
      ),
    );
