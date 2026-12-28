import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../app_state.dart';
import '../core/dates.dart';
import '../core/model.dart';
import 'selection.dart';
import 'tags.dart';
import 'task_editor.dart';
import 'tokens.dart';
import '../core/i18n.dart';

/// Строка задачи по DESIGN_SYSTEM §3, §5.
class TaskRow extends StatelessWidget {
  const TaskRow(this.app, this.t, {super.key, this.showDate = true, this.draggable = false, this.swipes = true, this.inProject});
  final AppState app;
  final Task t;
  final bool showDate;

  /// Список внутри этого проекта: его название в мете лишнее (как на референсе).
  final String? inProject;

  /// Строка в [ReorderableTasks]: долгое нажатие забирает список (начало перетаскивания).
  final bool draggable;

  /// false — на канбан-доске: горизонтальный свайп листает колонки.
  final bool swipes;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final sel = SelectionScope.maybeOf(context);
    if (sel != null && sel.active) return _row(context, sel); // в режиме выделения свайпов нет
    if (t.isTemplate) return _row(context, sel); // шаблон серии — правило, а не задача: ни выполнить, ни перенести
    // wiki udalenie: действия на свайп можно выключить (Настройки → Интерфейс → Список задач)
    if (!swipes || !app.store.flag('swipes', true)) return _row(context, sel);
    final inTrash = t.deletedAt != null;
    // wiki arkhivirovanie: в Архиве длинный свайп вправо возвращает задачу в активный список
    final unarchive = t.archivedAt != null && !inTrash
        ? SwipeAction(LucideIcons.archiveRestore, tr('Вернуть из архива'), context.accent,
            () => app.run((r) => r.setArchived([t.id], false, today: app.today)))
        : null;
    final done = SwipeAction(LucideIcons.check, t.isDone || t.doneToday ? tr('Вернуть') : tr('Выполнить'), context.accent,
        () => t.doneToday ? app.setDoneToday(t, false) : app.toggleDone(t));
    final del = SwipeAction(LucideIcons.trash2, tr('Удалить'), dangerColor, () => _delete(context));
    final restore = SwipeAction(LucideIcons.rotateCcw, tr('Восстановить'), context.accent, () => app.restore([t.id]));
    final purge = SwipeAction(LucideIcons.trash2, tr('Удалить навсегда'), dangerColor, () => _purge(context));
    return SwipeRow(
      right: inTrash
          ? [restore]
          : [unarchive ?? (t.isNote ? null : done), SwipeAction(LucideIcons.calendar, tr('Дата'), context.accent, () => _date(context))].nonNulls.toList(),
      longRight: inTrash ? restore : unarchive ?? (t.isNote ? null : done),
      left: inTrash ? [purge] : [SwipeAction(LucideIcons.arrowRightLeft, tr('Переместить'), pal.textSecondary, () => _move(context)), del],
      longLeft: inTrash ? purge : del,
      child: _row(context, sel),
    );
  }

  Widget _row(BuildContext context, Selection? sel) {
    final selecting = sel != null && sel.active;
    final picked = selecting && sel.has(t.id);
    final pal = context.pal;
    final s = app.store;
    final closed = !t.isOpen;
    final color = s.colorOf(t);
    final od = overdueDays(t, app.today);
    final mode = app.overdueMode;
    final meta = [
      if (t.isTemplate) s.series[t.seriesId]?.rule.describe() ?? tr('Повтор'),
      // wiki sistemnye-papki: ★ у задач на сегодня в любом разделе и проекте.
      // Просроченная: «Скрывать» — без даты, «Показывать» — дата везде (и в «Сегодня»), «Отслеживать» — плашка у названия.
      if (t.date != null && !t.isTemplate && (od > 0 ? mode == OverdueMode.show : showDate))
        humanDate(t.date!, app.today) + (t.spanEnd == null ? '' : ' – ${humanDate(t.spanEnd!, app.today)}'),
      if (t.time != null) t.endTime != null ? '${t.time} – ${t.endLabel}' : '${t.time}',
      if (t.evening && t.time == null && t.date != null) tr('Вечером'),
      if (s.project(t.projectId) != null && t.projectId != inProject) s.project(t.projectId)!.title,
      if (t.someday && t.date == null) tr('Когда-нибудь'),
    ].join(' / '); // как на референсе: «Сегодня / 15:00 – 18:00 / Проект»
    // ★ — на сегодня, ☾ — сегодня вечером: значок акцентом перед названием (DESIGN_SYSTEM §3)
    final mark = t.isOpen && t.date == app.today ? (t.evening ? Icons.nightlight_round : Icons.star_rounded) : null; // залитые, как на референсе (у Lucide только контур)
    final tags = s.tagsOf(t.id);
    final showMeta = meta.isNotEmpty || t.isInstance || (t.notes.trim().isNotEmpty && !t.encrypted) || (s.reminders[t.id] ?? const []).isNotEmpty;
    return InkWell(
      onTap: selecting ? (t.isTemplate ? null : () => sel.toggle(t.id)) : (t.deletedAt == null ? () => openTask(context, app, t) : null),
      // в оболочке долгое нажатие — групповые действия (wiki: interface), вне её — старое меню; шаблон не выделяется
      onLongPress: draggable || (t.isTemplate && sel != null) ? null : (sel != null ? () => sel.toggle(t.id) : () => _menu(context)),
      child: Container(
        // без меты строка ниже, как на референсе (одна строка названия)
        constraints: BoxConstraints(minHeight: showMeta || tags.isNotEmpty ? Sz.rowMinH : Sz.touch + 2),
        decoration: BoxDecoration(
          color: picked ? context.accent.withValues(alpha: 0.18) : null,
          border: Border(left: BorderSide(color: color != null ? Color(color) : Colors.transparent, width: Sz.stripe)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (selecting)
            Semantics(
              checked: picked,
              child: SizedBox(
                width: Sz.textX - Sz.stripe,
                height: Sz.touch + 2,
                child: Icon(picked ? LucideIcons.circleDot : LucideIcons.circle,
                    color: picked ? context.accent : pal.checkbox, size: Sz.checkbox + 4),
              ),
            )
          else if (t.isNote)
            // wiki notepads: у заметки вместо чекбокса — значок листка
            SizedBox(
                width: Sz.textX - Sz.stripe,
                height: Sz.touch + 2,
                child: Icon(LucideIcons.stickyNote, color: pal.checkbox, size: Sz.checkbox + 4))
          else if (t.isTemplate)
            // wiki povtor-zadach: шаблон узнаётся по иконке повтора слева от названия
            Semantics(
              label: tr('Шаблон повтора'),
              child: SizedBox(
                width: Sz.textX - Sz.stripe,
                height: Sz.touch + 2,
                child: Icon(LucideIcons.repeat, size: Sz.checkbox, color: pal.textSecondary),
              ),
            )
          else
            Semantics(
              label: t.isDone || t.doneToday ? tr('Снять выполнение') : (t.status == TaskStatus.cancelled ? tr('Вернуть в работу') : tr('Выполнить')),
              button: true,
              child: InkResponse(
                radius: Sz.touch / 2,
                onTap: () => t.doneToday ? app.setDoneToday(t, false) : app.toggleDone(t),
                child: SizedBox(width: Sz.textX - Sz.stripe, height: Sz.touch + 2, child: Center(child: _box(context))),
              ),
            ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(0, Sz.rowPadV, 16, Sz.rowPadV),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text.rich(
                    TextSpan(children: [
                      if (od > 0 && mode == OverdueMode.track)
                        WidgetSpan(alignment: PlaceholderAlignment.middle, child: _overduePill(context, od)),
                      if (t.encrypted)
                        WidgetSpan(
                            alignment: PlaceholderAlignment.middle,
                            child: Padding(
                                padding: const EdgeInsets.only(right: 4),
                                child: Icon(LucideIcons.lock, size: 14, color: pal.textSecondary, semanticLabel: tr('Защищена паролем')))),
                      if (mark != null)
                        WidgetSpan(
                            alignment: PlaceholderAlignment.middle,
                            child: Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: Icon(mark, size: 16, color: context.accent))),
                      TextSpan(text: t.title.isEmpty ? tr('Без названия') : t.title),
                    ]),
                    style: Ty.taskTitle.copyWith(
                      // wiki prioritet: высокий — жирный, низкий — менее контрастный.
                      color: closed || t.priority == Priority.low ? pal.textSecondary : pal.text,
                      fontWeight: !closed && t.priority == Priority.high ? FontWeight.w600 : null,
                      decoration: closed ? TextDecoration.lineThrough : null,
                      decorationColor: pal.textSecondary,
                    )),
                if (showMeta)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text.rich(
                        TextSpan(children: [
                          if (t.isInstance)
                            WidgetSpan(
                                alignment: PlaceholderAlignment.middle,
                                child: Padding(
                                    padding: const EdgeInsets.only(right: 4),
                                    child: Icon(LucideIcons.repeat, size: 12, color: _metaColor(context), semanticLabel: tr('Повтор')))),
                          TextSpan(text: meta),
                          // в конце меты, как на референсе: 🔔 — есть напоминание, 📄 — есть описание
                          for (final (on, icon, label) in [
                            ((s.reminders[t.id] ?? const []).isNotEmpty, LucideIcons.bell, tr('Напоминание')),
                            (t.notes.trim().isNotEmpty && !t.encrypted, LucideIcons.fileText, tr('Есть описание')),
                          ])
                            if (on)
                              WidgetSpan(
                                  alignment: PlaceholderAlignment.middle,
                                  child: Padding(
                                      padding: const EdgeInsets.only(left: 8),
                                      child: Icon(icon, size: 12, color: _metaColor(context), semanticLabel: label))),
                        ]),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Ty.taskMeta.copyWith(color: _metaColor(context))),
                  ),
                if (tags.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Wrap(spacing: 6, runSpacing: 4, children: [
                      // Плашка тега: тап — все задачи с ним (wiki tegi).
                      for (final g in tags)
                        InkWell(
                          onTap: selecting ? null : () => openTagTasks(context, app, {g.id}),
                          borderRadius: BorderRadius.circular(6),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: Color(g.color).withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(g.title, style: Ty.taskMeta.copyWith(color: tagTextColor(context, g))),
                          ),
                        ),
                    ]),
                  ),
              ]),
            ),
          ),
          if (t.deadline != null && t.isOpen) _deadline(context),
        ]),
      ),
    );
  }

  /// Обратный отсчёт до крайнего срока справа (wiki: dedlayn); просроченный — красным.
  Widget _deadline(BuildContext context) {
    final c = t.deadline!.isBefore(app.today) ? dangerColor : context.pal.textSecondary;
    return Semantics(
      label: tr('Крайний срок: {0}', [deadlineLeft(app.today, t.deadline!)]),
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(0, Sz.rowPadV + 2, 16, 0),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(LucideIcons.flagTriangleRight, size: 14, color: c),
          const SizedBox(width: 2),
          Text(deadlineLeft(app.today, t.deadline!, short: true), style: Ty.taskMeta.copyWith(color: c)),
        ]),
      ),
    );
  }

  Color _metaColor(BuildContext context) =>
      app.overdueMode == OverdueMode.show && overdueDays(t, app.today) > 0 ? dangerColor : context.pal.textSecondary;

  /// Плашка даты просроченной в режиме «Отслеживать»: цвет по давности.
  Widget _overduePill(BuildContext context, int days) {
    final c = switch (overdueLevel(days)) {
      1 => context.pal.textSecondary,
      2 => const Color(0xFFB59B4C), // жёлто-серый
      _ => const Color(0xFFB8675F), // красно-серый
    };
    return Container(
      margin: const EdgeInsets.only(right: 8),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(color: c.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(6)),
      child: Text(humanDate(t.date!, app.today), style: Ty.taskMeta.copyWith(color: c)),
    );
  }

  Widget _box(BuildContext context) {
    final pal = context.pal;
    final border = priorityColors[t.priority] ?? pal.checkbox;
    final icon = switch (t) {
      _ when t.doneToday => LucideIcons.star,
      _ when t.status == TaskStatus.done => LucideIcons.check,
      _ when t.status == TaskStatus.cancelled => LucideIcons.x,
      _ => null,
    };
    return AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      width: Sz.checkbox,
      height: Sz.checkbox,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Sz.checkboxR),
        border: Border.all(color: icon != null ? pal.textSecondary : border, width: Sz.checkboxStroke),
      ),
      // wiki zakrepit-zadachu: у закреплённой в чекбоксе точка
      child: icon != null
          ? Icon(icon, size: 12, color: context.accent)
          : (t.pinned
              ? Center(child: Container(width: 6, height: 6, decoration: BoxDecoration(color: border, shape: BoxShape.circle)))
              : null),
    );
  }

  Future<void> _menu(BuildContext context) async {
    final canToday = t.isOpen && t.date != null && !t.date!.isAfter(app.today) && !t.isNote;
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (canToday)
            ListTile(leading: const Icon(LucideIcons.star), title: Text(tr('Завершить на сегодня')), onTap: () => Navigator.pop(c, 'today')),
          if (t.doneToday)
            ListTile(leading: const Icon(LucideIcons.rotateCcw), title: Text(tr('Снять «на сегодня»')), onTap: () => Navigator.pop(c, 'untoday')),
          if (t.deletedAt == null)
            ListTile(
                leading: Icon(t.pinned ? LucideIcons.pinOff : LucideIcons.pin),
                title: Text(t.pinned ? tr('Открепить') : tr('Закрепить')),
                onTap: () => Navigator.pop(c, 'pin')),
          ListTile(leading: const Icon(LucideIcons.trash2), title: Text(tr('Удалить')), onTap: () => Navigator.pop(c, 'delete')),
        ]),
      ),
    );
    if (!context.mounted) return;
    switch (choice) {
      case 'today':
        await app.setDoneToday(t, true);
      case 'untoday':
        await app.setDoneToday(t, false);
      case 'pin':
        await app.run((r) => r.saveTask(t.copy()..pinned = !t.pinned));
      case 'delete':
        await _delete(context);
    }
  }

  Future<void> _purge(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        content: Text(tr('Удалить задачу навсегда? Это нельзя отменить.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Отмена'))),
          TextButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('Удалить'))),
        ],
      ),
    );
    if (ok == true) await app.run((r) => r.purge([t.id]));
  }

  Future<void> _delete(BuildContext context) => deleteTasks(context, app, [t]);
  Future<void> _move(BuildContext context) => moveTasks(context, app, [t]);
  Future<void> _date(BuildContext context) => pickDateFor(context, app, [t]);
}

/// Список с ручным порядком (wiki: sortirovka-i-filtr-v-proekte, vlozhennye-zadachi): удержать и потянуть.
/// Удержание без движения — выделение (как обычное долгое нажатие), перестановка выделение снимает.
class ReorderableTasks extends StatelessWidget {
  const ReorderableTasks(this.app, this.tasks, {super.key, this.shrink = false, this.padding});
  final AppState app;
  final List<Task> tasks;
  final bool shrink; // внутри другого списка (подзадачи в редакторе)
  final EdgeInsets? padding;

  @override
  Widget build(BuildContext context) {
    final sel = SelectionScope.maybeOf(context);
    return ReorderableListView.builder(
      shrinkWrap: shrink,
      physics: shrink ? const NeverScrollableScrollPhysics() : null,
      padding: padding,
      buildDefaultDragHandles: false,
      itemCount: tasks.length,
      onReorderStart: (i) {
        HapticFeedback.mediumImpact();
        if (sel != null && !sel.has(tasks[i].id)) sel.toggle(tasks[i].id);
      },
      onReorderItem: (from, to) {
        if (to == from) return; // отпустили на месте — остаётся выделение
        tasks.insert(to, tasks.removeAt(from)); // сразу, не дожидаясь перечитывания БД
        sel?.clear();
        app.run((r) => r.reorder([for (final t in tasks) t.id]));
      },
      itemBuilder: (_, i) => ReorderableDelayedDragStartListener(
        key: ValueKey(tasks[i].id),
        index: i,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TaskRow(app, tasks[i], draggable: true),
          const Divider(indent: Sz.textX),
        ]),
      ),
    );
  }
}

class SwipeAction {
  const SwipeAction(this.icon, this.label, this.color, this.run);
  final IconData icon;
  final String label;
  final Color color;
  final Future<void> Function() run;
}

/// Свайпы строки (wiki: interface): короткий — открыть кнопки, длинный (> половины ширины) — сразу действие.
class SwipeRow extends StatefulWidget {
  const SwipeRow({super.key, required this.child, required this.right, required this.left, this.longRight, this.longLeft});
  final Widget child;
  final List<SwipeAction> right, left; // right — открываются свайпом вправо (слева от строки)
  final SwipeAction? longRight, longLeft;
  @override
  State<SwipeRow> createState() => _SwipeRowState();
}

class _SwipeRowState extends State<SwipeRow> with SingleTickerProviderStateMixin {
  static const _btn = 64.0;
  late final _c = AnimationController.unbounded(vsync: this);
  double _w = 1;

  double get _v => _c.value;
  SwipeAction? get _long => _v > 0 ? widget.longRight : widget.longLeft;
  bool get _past => _long != null && _v.abs() > _w / 2;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _close() => _c.animateTo(0, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);

  void _update(DragUpdateDetails d) {
    final was = _past;
    var v = _v + d.delta.dx;
    if (widget.right.isEmpty && v > 0 || widget.left.isEmpty && v < 0) v = 0;
    _c.value = v.clamp(-_w, _w);
    if (was != _past) HapticFeedback.selectionClick();
  }

  void _end(DragEndDetails _) {
    if (_past) {
      final a = _long!;
      _close();
      a.run();
      return;
    }
    final n = (_v > 0 ? widget.right : widget.left).length;
    final target = _v.abs() > 40 ? _v.sign * n * _btn : 0.0;
    _c.animateTo(target, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
  }

  @override
  Widget build(BuildContext context) {
    final bg = Theme.of(context).scaffoldBackgroundColor;
    final hint = Theme.of(context).colorScheme.surfaceContainerHighest;
    return Semantics(
      customSemanticsActions: {
        for (final a in {...widget.right, ...widget.left}) CustomSemanticsAction(label: a.label): () => a.run(),
      },
      child: LayoutBuilder(builder: (context, box) {
        _w = box.maxWidth;
        return GestureDetector(
          onHorizontalDragUpdate: _update,
          onHorizontalDragEnd: _end,
          child: AnimatedBuilder(
            animation: _c,
            child: widget.child,
            builder: (context, child) {
              final v = _v;
              final hot = _past;
              final acts = v > 0 ? widget.right : widget.left;
              return Stack(children: [
                if (v != 0)
                  Positioned.fill(
                    child: ColoredBox(
                      color: hot ? _long!.color : hint,
                      child: Align(
                        alignment: v > 0 ? Alignment.centerLeft : Alignment.centerRight,
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          for (final a in acts)
                            SizedBox(
                              width: _btn,
                              child: InkResponse(
                                onTap: () {
                                  _close();
                                  a.run();
                                },
                                child: Tooltip(
                                  message: a.label,
                                  child: Icon(a.icon, color: hot ? Colors.white : a.color),
                                ),
                              ),
                            ),
                        ]),
                      ),
                    ),
                  ),
                Transform.translate(
                  offset: Offset(v, 0),
                  child: Stack(children: [
                    ColoredBox(color: bg, child: child),
                    // открытая строка: тап закрывает, а не открывает задачу
                    if (v != 0) Positioned.fill(child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: _close)),
                  ]),
                ),
              ]);
            },
          ),
        );
      }),
    );
  }
}

/// Открытые просроченные экземпляры серии [seriesId] по дате — содержимое карточки пропущенных повторов.
List<Task> missedOf(AppState app, String seriesId) => app.store.tasks
    .where((x) =>
        x.seriesId == seriesId && x.isInstance && x.deletedAt == null && x.archivedAt == null && x.isOpen && x.date!.isBefore(app.today))
    .toList()
  ..sort((a, b) => a.date!.compareTo(b.date!));

/// Карточка пропущенных повторов (wiki povtor-zadach): тап — список, удержание — выполнить/отменить/удалить разом.
class MissedRepeatsCard extends StatelessWidget {
  const MissedRepeatsCard(this.app, this.tasks, {super.key});
  final AppState app;
  final List<Task> tasks;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final t = tasks.first;
    return InkWell(
      onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => MissedRepeatsScreen(app, t.seriesId!, t.title))),
      onLongPress: () => _actions(context),
      child: Container(
        constraints: const BoxConstraints(minHeight: Sz.rowMinH),
        child: Row(children: [
          SizedBox(width: Sz.textX, height: Sz.touch + 2, child: Icon(LucideIcons.history, size: Sz.checkbox, color: dangerColor)),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(0, Sz.rowPadV, 16, Sz.rowPadV),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(t.title.isEmpty ? tr('Без названия') : t.title, style: Ty.taskTitle.copyWith(color: pal.text)),
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(tr('Пропущено повторов: {0} · с {1}', [tasks.length, humanDate(t.date!, app.today)]),
                      style: Ty.taskMeta.copyWith(color: dangerColor)),
                ),
              ]),
            ),
          ),
          Padding(padding: const EdgeInsets.only(right: 16), child: Icon(LucideIcons.chevronRight, size: 20, color: pal.textSecondary)),
        ]),
      ),
    );
  }

  Future<void> _actions(BuildContext context) async {
    HapticFeedback.mediumImpact();
    final r = await pickFrom<String>(context, tr('Пропущенные повторы: {0}', [tasks.length]), [
      (tr('Выполнить все'), 'done'),
      (tr('Отменить все'), 'cancel'),
      (tr('Удалить все'), 'delete'),
    ]);
    if (r == null || !context.mounted) return;
    switch (r.$1) {
      case 'done':
        await app.run((repo) async {
          for (final t in tasks) {
            await repo.setDone(t.id, true, today: app.today, archive: app.archiveMode);
          }
        });
      case 'cancel':
        await app.run((repo) async {
          for (final t in tasks) {
            await repo.setCancelled(t.id, true);
          }
        });
      case 'delete':
        await deleteTasks(context, app, tasks);
    }
  }
}

/// Все пропущенные повторы одной задачи.
class MissedRepeatsScreen extends StatelessWidget {
  const MissedRepeatsScreen(this.app, this.seriesId, this.title, {super.key});
  final AppState app;
  final String seriesId, title;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app,
        builder: (c, _) {
          final l = missedOf(app, seriesId);
          return Scaffold(
            appBar: AppBar(title: Text(title.isEmpty ? tr('Без названия') : title, style: Ty.title.copyWith(color: c.pal.text))),
            body: l.isEmpty
                ? Center(child: Text(tr('Пропущенных повторов нет'), style: Ty.body.copyWith(color: c.pal.textSecondary)))
                : ListView.separated(
                    itemCount: l.length,
                    separatorBuilder: (_, _) => const Divider(indent: Sz.textX),
                    itemBuilder: (_, i) => TaskRow(app, l[i], key: ValueKey(l[i].id)),
                  ),
          );
        },
      );
}
