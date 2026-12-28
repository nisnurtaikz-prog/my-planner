import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../app_state.dart';
import '../core/kanban.dart';
import '../core/model.dart';
import 'project_view.dart' show collapsedSections;
import 'task_editor.dart';
import 'task_row.dart';
import 'tokens.dart';
import '../core/i18n.dart';

/// Дорожка доски: секция проекта или группа «Сегодня». [title] null — без заголовка (задачи вне секций).
typedef Lane = ({String key, String? title, List<Task> tasks});

bool isKanban(AppState app, String board) =>
    board == todayBoard ? app.store.setting('todayView', 'list') == 'kanban' : app.store.project(board)?.view == 'kanban';

/// ⋮ → «Вид»: Список | Канбан. В проекте вид хранится в самом проекте, у «Сегодня» — в настройке.
Future<void> pickView(BuildContext context, AppState app, String board) async {
  final cur = isKanban(app, board);
  final pal = context.pal;
  Widget item(BuildContext c, IconData icon, String label, bool on, bool kanban) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
    child: Material(
      color: pal.surface,
      borderRadius: BorderRadius.circular(Sz.cardR),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        leading: Icon(icon, color: on ? c.accent : pal.text),
        title: Text(label, style: Ty.body.copyWith(color: on ? c.accent : pal.text)),
        trailing: Icon(LucideIcons.chevronRight, color: pal.textSecondary),
        onTap: () => Navigator.pop(c, kanban),
      ),
    ),
  );
  final kanban = await showModalBottomSheet<bool>(
    context: context,
    builder: (c) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(tr('Вид'), style: Ty.sheetTitle),
          ),
          item(c, LucideIcons.list, tr('Список'), !cur, false),
          item(c, LucideIcons.squareKanban, tr('Канбан'), cur, true),
        ],
      ),
    ),
  );
  if (kanban == null || kanban == cur) return;
  if (board == todayBoard) return app.setSetting('todayView', kanban ? 'kanban' : 'list');
  final p = app.store.project(board)!;
  p.view = kanban ? 'kanban' : 'list';
  await app.run((r) => r.saveProject(p));
}

/// Канбан-доска: одна колонка на экран, свайп — соседняя. Удержание задачи — сверху появляются колонки, куда её бросить.
class KanbanBoard extends StatefulWidget {
  const KanbanBoard(this.app, this.board, this.lanes, {super.key, required this.addTask, this.footer});
  final AppState app;
  final String board;
  final List<Lane> lanes;
  final Widget? footer; // подпроекты, «Задачи в архиве» — под первой колонкой
  final void Function(String columnId, String laneKey) addTask;

  @override
  State<KanbanBoard> createState() => _KanbanBoardState();
}

class _KanbanBoardState extends State<KanbanBoard> {
  final _pages = PageController();
  int _page = 0;
  bool _dragging = false;

  AppState get app => widget.app;

  @override
  void initState() {
    super.initState();
    // Первое включение (или копия без колонок) — стандартные колонки.
    if (boardColumns(app.store, widget.board).isEmpty) app.run((r) => r.ensureBoard(widget.board));
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _goTo(int i) => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (_pages.hasClients) _pages.animateToPage(i, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
  });

  @override
  Widget build(BuildContext context) {
    final cols = boardColumns(app.store, widget.board);
    if (cols.isEmpty) return const Center(child: CircularProgressIndicator());
    final pal = context.pal;
    // Полоса поверх доски, а не в Column: вставка в Column пересоздала бы PageView и оборвала перетаскивание.
    return Stack(
      children: [
        Column(
          children: [
            Expanded(
              child: PageView.builder(
                controller: _pages,
                itemCount: cols.length,
                onPageChanged: (i) => setState(() => _page = i),
                itemBuilder: (_, i) => _column(context, cols, i),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < cols.length; i++)
                    Container(
                      width: 8,
                      height: 8,
                      margin: const EdgeInsets.symmetric(horizontal: 4),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: i == _page ? context.accent : pal.textSecondary.withValues(alpha: 0.4),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
        if (_dragging) Positioned(top: 0, left: 0, right: 0, child: _dropStrip(context, cols)),
      ],
    );
  }

  /// Куда бросить задачу: все колонки доски.
  Widget _dropStrip(BuildContext context, List<BoardColumn> cols) => Container(
    color: context.pal.surface,
    padding: const EdgeInsets.all(8),
    width: double.infinity,
    child: Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final c in cols)
          DragTarget<String>(
            onAcceptWithDetails: (d) {
              HapticFeedback.selectionClick();
              app.run((r) => r.setCard(widget.board, d.data, c.id));
            },
            builder: (context, over, _) =>
                Chip(label: Text(c.title), backgroundColor: over.isNotEmpty ? context.accent.withValues(alpha: 0.3) : null),
          ),
      ],
    ),
  );

  Widget _column(BuildContext context, List<BoardColumn> cols, int i) {
    final col = cols[i];
    final pal = context.pal;
    final collapsed = collapsedSections(app.store);
    final lanes = [for (final l in widget.lanes) (lane: l, tasks: columnTasks(app.store, widget.board, col.id, l.tasks))];
    return Column(
      children: [
        InkWell(
          // wiki: удержание заголовка — режим «Изменить порядок колонок»
          onLongPress: cols.length > 3 ? () => _reorder(context, cols) : null,
          child: SizedBox(
            height: Sz.topBar,
            child: Row(
              children: [
                const SizedBox(width: Sz.titleX),
                Expanded(
                  child: Text(
                    col.title,
                    overflow: TextOverflow.ellipsis,
                    style: Ty.title.copyWith(color: pal.text),
                  ),
                ),
                IconButton(tooltip: tr('Новая задача'), icon: const Icon(LucideIcons.plus), onPressed: () => widget.addTask(col.id, '')),
                // как на референсе: всплывающее меню у «⋯» с иконками
                PopupMenuButton<String>(
                  tooltip: tr('Меню колонки'),
                  icon: const Icon(LucideIcons.ellipsis),
                  onSelected: (v) => _menu(context, cols, i, v),
                  itemBuilder: (_) {
                    PopupMenuItem<String> item(String v, IconData icon, String label) =>
                        PopupMenuItem(value: v, child: ListTile(leading: Icon(icon), title: Text(label)));
                    return [
                      item('add', LucideIcons.squarePen, tr('Новая задача')),
                      if (i != cols.length - 1) item('right', LucideIcons.betweenVerticalEnd, tr('Добавить колонку справа')),
                      if (i != 0) item('left', LucideIcons.betweenVerticalStart, tr('Добавить колонку слева')),
                      item('rename', LucideIcons.pencilLine, tr('Переименовать')),
                      // wiki: «Новые» и «Готово» удалить нельзя
                      if (i != 0 && i != cols.length - 1) item('delete', LucideIcons.trash2, tr('Удалить')),
                    ];
                  },
                ),
              ],
            ),
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.only(bottom: 96),
            children: [
              for (final (:lane, :tasks) in lanes)
                if (lane.title == null || tasks.isNotEmpty) ...[
                  if (lane.title != null) _laneHeader(context, lane, tasks.length, !collapsed.contains(lane.key)),
                  if (lane.title == null || !collapsed.contains(lane.key))
                    for (final t in tasks) _card(context, t),
                ],
              if (i == 0 && widget.footer != null) widget.footer!,
            ],
          ),
        ),
      ],
    );
  }

  Widget _laneHeader(BuildContext context, Lane lane, int count, bool open) {
    final pal = context.pal;
    return Material(
      color: pal.surface,
      child: InkWell(
        onTap: () {
          final c = collapsedSections(app.store);
          if (!c.remove(lane.key)) c.add(lane.key);
          app.setSetting('collapsedSections', c.join(','));
        },
        child: Semantics(
          button: true,
          expanded: open,
          child: SizedBox(
            height: Sz.eveningH,
            child: Row(
              children: [
                const SizedBox(width: Sz.titleX),
                Expanded(
                  child: Text(
                    lane.title!,
                    overflow: TextOverflow.ellipsis,
                    style: Ty.section.copyWith(color: pal.text),
                  ),
                ),
                Text('$count', style: Ty.body.copyWith(color: pal.textSecondary)),
                const SizedBox(width: 8),
                Icon(open ? LucideIcons.chevronDown : LucideIcons.chevronRight, color: pal.textSecondary),
                const SizedBox(width: 16),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _card(BuildContext context, Task t) {
    final w = MediaQuery.sizeOf(context).width;
    final row = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // долгое нажатие — перетаскиванию, горизонтальный свайп — листанию колонок
        TaskRow(app, t, key: ValueKey(t.id), draggable: true, swipes: false),
        const Divider(indent: Sz.textX),
      ],
    );
    return LongPressDraggable<String>(
      data: t.id,
      onDragStarted: () {
        HapticFeedback.mediumImpact();
        setState(() => _dragging = true);
      },
      onDragEnd: (_) => setState(() => _dragging = false),
      feedback: Material(
        elevation: 6,
        color: context.pal.surface,
        borderRadius: BorderRadius.circular(Sz.cardR),
        child: Container(
          width: w * 0.85,
          padding: const EdgeInsets.all(16),
          child: Text(
            t.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Ty.taskTitle.copyWith(color: context.pal.text),
          ),
        ),
      ),
      childWhenDragging: Opacity(opacity: 0.4, child: row),
      child: row,
    );
  }

  Future<void> _menu(BuildContext context, List<BoardColumn> cols, int i, String action) async {
    final col = cols[i];
    switch (action) {
      case 'add':
        widget.addTask(col.id, '');
      case 'right' || 'left':
        final name = await askName(context, tr('Новая колонка'));
        if (name == null || name.trim().isEmpty) return;
        final at = action == 'right' ? i + 1 : i;
        await app.run((x) => x.addColumn(widget.board, name.trim(), at));
        _goTo(at);
      case 'rename':
        final name = await askName(context, tr('Переименовать колонку'), initial: col.title, action: tr('Сохранить'));
        if (name == null || name.trim().isEmpty) return;
        await app.run((x) => x.renameColumn(col.id, name.trim()));
      case 'delete':
        final messenger = ScaffoldMessenger.of(context);
        await app.run((x) => x.deleteColumn(col.id));
        if (_page >= cols.length - 1) _goTo(cols.length - 2);
        messenger.showSnackBar(SnackBar(content: Text(tr('Колонка удалена, задачи — в «{0}»', [cols.first.title]))));
    }
  }

  /// «Изменить порядок колонок»: первая и последняя на месте.
  Future<void> _reorder(BuildContext context, List<BoardColumn> cols) async {
    HapticFeedback.mediumImpact();
    final mid = cols.sublist(1, cols.length - 1);
    final order = await showModalBottomSheet<List<BoardColumn>>(
      context: context,
      isScrollControlled: true,
      builder: (c) => _ReorderSheet(cols.first, mid, cols.last),
    );
    if (order == null) return;
    await app.run((r) => r.reorderColumns([cols.first.id, for (final c in order) c.id, cols.last.id]));
  }
}

class _ReorderSheet extends StatefulWidget {
  const _ReorderSheet(this.first, this.mid, this.last);
  final BoardColumn first, last;
  final List<BoardColumn> mid;
  @override
  State<_ReorderSheet> createState() => _ReorderSheetState();
}

class _ReorderSheetState extends State<_ReorderSheet> {
  late final _mid = [...widget.mid];

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    Widget tile(BoardColumn c, {Key? key, int? index}) => Padding(
      key: key,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Material(
        color: pal.surface,
        borderRadius: BorderRadius.circular(Sz.cardR),
        child: ListTile(
          leading: Icon(LucideIcons.squareKanban, color: index == null ? pal.textSecondary : pal.text),
          title: Text(c.title, style: Ty.body.copyWith(color: index == null ? pal.textSecondary : pal.text)),
          trailing: index == null
              ? null
              : ReorderableDragStartListener(
                  index: index,
                  child: Icon(LucideIcons.menu, color: pal.textSecondary),
                ),
        ),
      ),
    );
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                IconButton(tooltip: tr('Отменить'), icon: const Icon(LucideIcons.x), onPressed: () => Navigator.pop(context)),
                Expanded(
                  child: Text(tr('Изменить порядок колонок'), textAlign: TextAlign.center, style: Ty.sheetTitle),
                ),
                IconButton(tooltip: tr('Сохранить'), icon: const Icon(LucideIcons.check), onPressed: () => Navigator.pop(context, _mid)),
              ],
            ),
            tile(widget.first),
            Flexible(
              child: ReorderableListView(
                shrinkWrap: true,
                buildDefaultDragHandles: false,
                onReorderItem: (a, b) => setState(() => _mid.insert(b, _mid.removeAt(a))),
                children: [for (var i = 0; i < _mid.length; i++) tile(_mid[i], key: ValueKey(_mid[i].id), index: i)],
              ),
            ),
            tile(widget.last),
          ],
        ),
      ),
    );
  }
}
