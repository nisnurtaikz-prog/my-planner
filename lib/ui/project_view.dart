import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../app_state.dart';
import '../core/model.dart';
import '../core/project_layout.dart';
import '../core/project_tree.dart';
import '../core/selectors.dart' as sel;
import '../core/store.dart';
import '../core/task_sort.dart';
import 'project_editor.dart';
import 'selection.dart';
import 'task_editor.dart';
import 'task_row.dart';
import 'tokens.dart';
import '../core/i18n.dart';

/// Свёрнутые секции (wiki: sektsii) — в настройке, чтобы переживали перезапуск.
Set<String> collapsedSections(Store s) => s.setting('collapsedSections', '').split(',').where((x) => x.isNotEmpty).toSet();

/// Раскрытые подпроекты на странице родителя; null — подпроекты не выводить (Настройки → «Подпроекты в списке»).
Set<String>? openSubs(Store s) =>
    s.flag('showSubprojects', true) ? s.setting('openSubs', '').split(',').where((x) => x.isNotEmpty).toSet() : null;

/// Экран проекта: задачи без секции, затем секции. Одним списком, чтобы задачу можно было перетащить в другую секцию.
class ProjectView extends StatefulWidget {
  const ProjectView(this.app, this.projectId, {super.key, required this.lens, required this.addTask, required this.openProject});
  final AppState app;
  final String projectId;
  final ProjectLens lens;
  /// [projectId] null — текущий проект.
  final void Function(String? sectionId, {String? projectId}) addTask;
  final void Function(String id) openProject;

  @override
  State<ProjectView> createState() => _ProjectViewState();
}

class _ProjectViewState extends State<ProjectView> {
  Store? _store;
  late List<ProjectRow> _rows;
  late Set<String> _collapsed;
  ProjectLens? _lens;

  AppState get app => widget.app;
  // Перетаскивать задачи можно только в ручном порядке и без фильтра: иначе sort перезапишется по чужому порядку.
  bool get _canDrag => widget.lens.sort == TaskSort.custom && widget.lens.filter == null;

  @override
  Widget build(BuildContext context) {
    // Пересчёт только при новом снимке: после перетаскивания держим свой порядок, пока БД не перечитана.
    if (!identical(_store, app.store) || _lens != widget.lens) {
      _store = app.store;
      _lens = widget.lens;
      _collapsed = collapsedSections(app.store);
      _rows = projectRows(app.store, widget.projectId, _collapsed, widget.lens, openSubs(app.store));
    }
    final sel = SelectionScope.maybeOf(context);
    final archived = archivedInProject(app.store, widget.projectId);
    return ReorderableListView.builder(
      padding: const EdgeInsets.only(bottom: 96),
      // wiki zavershit-zadachu: завершённые попадают в «Задачи в архиве» внутри проекта.
      footer: Column(mainAxisSize: MainAxisSize.min, children: [
        if (archived.isNotEmpty)
          ListTile(
              title: Text(tr('Задачи в архиве'), style: Ty.body.copyWith(color: context.pal.textSecondary)),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                Text('${archived.length}', style: Ty.body.copyWith(color: context.pal.textSecondary)),
                const SizedBox(width: 8),
                Icon(LucideIcons.chevronRight, color: context.pal.textSecondary),
              ]),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => ArchivedTasksScreen(app, title: app.store.project(widget.projectId)?.title ?? '', projectId: widget.projectId))),
            ),
      ]),
      buildDefaultDragHandles: false,
      itemCount: _rows.length,
      onReorderStart: (i) {
        HapticFeedback.mediumImpact();
        final t = _rows[i].task;
        if (t != null && _rows[i].sub != null) return; // задачу подпроекта выделять нечем: группа действует в текущем проекте
        if (t != null && !t.isTemplate && sel != null && !sel.has(t.id)) sel.toggle(t.id);
      },
      onReorderItem: (from, to) {
        if (to == from) return; // отпустили на месте — остаётся выделение
        final drop = dropInProject(app.store, widget.projectId, _rows, from, to, _collapsed);
        setState(() => _rows.insert(to, _rows.removeAt(from)));
        sel?.clear();
        switch (drop) {
          case SectionDrop(:final order):
            app.run((r) => r.reorderSections(order));
          case TaskDrop(:final taskId, :final sectionId, :final order, :final projectId):
            app.run((r) async {
              await r.moveTask(taskId, projectId: projectId ?? widget.projectId, sectionId: sectionId);
              await r.reorder(order);
            });
        }
      },
      itemBuilder: (_, i) {
        final row = _rows[i];
        final t = row.task;
        // Порядок секций можно менять при любой сортировке — он от неё не зависит.
        if (t == null && row.sub != null) {
          // Строку подпроекта не перетаскивают: порядок проектов — в меню.
          return KeyedSubtree(key: ValueKey('p:${row.sub!.id}'), child: _subHeader(context, row.sub!));
        }
        return ReorderableDelayedDragStartListener(
          key: ValueKey(t?.id ?? 's:${row.section!.id}'),
          index: i,
          enabled: t == null || _canDrag,
          child: t != null
              ? Column(mainAxisSize: MainAxisSize.min, children: [
                  TaskRow(app, t, draggable: _canDrag, inProject: widget.projectId),
                  const Divider(indent: Sz.textX),
                ])
              : _header(context, row.section!),
        );
      },
    );
  }

  Widget _header(BuildContext context, Section sec) {
    final pal = context.pal;
    final count = sectionTasks(app.store, widget.projectId, sec.id, widget.lens).length;
    final open = !_collapsed.contains(sec.id);
    return Material(
      color: pal.surface,
      child: InkWell(
        // В пустой секции нечего сворачивать — сразу меню (как в wiki).
        onTap: count == 0 ? () => _menu(context, sec) : () => _toggle(sec.id),
        child: Semantics(
          button: true,
          expanded: count == 0 ? null : open,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
            child: Row(children: [
              IconButton(
                tooltip: tr('Меню секции'),
                icon: Icon(LucideIcons.ellipsisVertical, color: context.accent),
                onPressed: () => _menu(context, sec),
              ),
              Expanded(child: Text(sec.title, style: Ty.taskTitle.copyWith(color: pal.text))),
              if (count > 0) Text('$count', style: Ty.body.copyWith(color: pal.textSecondary)),
              const SizedBox(width: 8),
              Icon(open ? LucideIcons.chevronDown : LucideIcons.chevronRight, color: pal.textSecondary),
            ]),
          ),
        ),
      ),
    );
  }

  /// Подпроект (wiki vlozhennye-proekty): тап — развернуть задачи, удержание — меню.
  Widget _subHeader(BuildContext context, Project k) {
    final pal = context.pal;
    final open = openSubs(app.store)?.contains(k.id) ?? false;
    final count = sel.projectTasks(app.store, k.id, includeTemplates: false).where((t) => t.isOpen && t.parentId == null).length;
    return Material(
      color: pal.surface,
      child: InkWell(
        onTap: () {
          final o = {...?openSubs(app.store)};
          if (!o.remove(k.id)) o.add(k.id);
          app.setSetting('openSubs', o.join(','));
        },
        onLongPress: () => _subMenu(context, k),
        child: Semantics(
          button: true,
          expanded: open,
          label: tr('Подпроект'),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
            child: Row(children: [
              projectIcon(k),
              const SizedBox(width: 12),
              Expanded(child: Text(k.title, style: Ty.taskTitle.copyWith(color: pal.text))),
              if (count > 0) Text('$count', style: Ty.body.copyWith(color: pal.textSecondary)),
              const SizedBox(width: 8),
              Icon(open ? LucideIcons.chevronDown : LucideIcons.chevronRight, color: pal.textSecondary),
            ]),
          ),
        ),
      ),
    );
  }

  Future<void> _subMenu(BuildContext context, Project k) async {
    final r = await pickFrom<String>(context, k.title, [
      (tr('Добавить задачу'), 'add'),
      (tr('Создать секцию'), 'section'),
      (tr('Создать подпроект'), 'sub'),
      (tr('Перейти в подпроект'), 'go'),
    ]);
    if (r == null || !context.mounted) return;
    switch (r.$1) {
      case 'add':
        widget.addTask(null, projectId: k.id);
      case 'section':
        await createSection(context, app, k.id);
      case 'sub':
        await editProject(context, app, null, parentId: k.id);
      default:
        widget.openProject(k.id);
    }
  }

  Future<void> _toggle(String id) {
    final c = {..._collapsed};
    if (!c.remove(id)) c.add(id);
    return app.setSetting('collapsedSections', c.join(','));
  }

  Future<void> _menu(BuildContext context, Section sec) async {
    final r = await pickFrom<String>(context, sec.title, [
      (tr('Добавить задачу'), 'add'),
      (tr('Переименовать'), 'rename'),
      (tr('Копировать'), 'copy'),
      (tr('Конвертировать в проект'), 'convert'),
      (app.store.isFavorite('section', sec.id) ? tr('Удалить из избранного') : tr('Добавить в избранное'), 'fav'),
      (tr('Удалить'), 'delete'),
    ]);
    if (r == null || !context.mounted) return;
    switch (r.$1) {
      case 'add':
        widget.addTask(sec.id);
      case 'rename':
        final name = await askName(context, tr('Переименовать секцию'), initial: sec.title, action: tr('Сохранить'));
        if (name == null || name.trim().isEmpty) return;
        await app.run((r) => r.saveSection(Section(id: sec.id, projectId: sec.projectId, title: name.trim(), sort: sec.sort)));
      case 'copy':
        app.clip = (section: true, ids: [sec.id]);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Секция скопирована. Вставить — ⋮ проекта'))));
      case 'convert':
        await app.run((r) => r.sectionToProject(sec.id));
        if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('«{0}» теперь проект', [sec.title]))));
      case 'fav':
        await app.run((r) => r.setFavorite('section', sec.id, !app.store.isFavorite('section', sec.id)));
      case 'delete':
        final messenger = ScaffoldMessenger.of(context);
        final ids = await app.run((r) => r.deleteSection(sec.id));
        messenger.showSnackBar(SnackBar(
          content: Text(ids.isEmpty ? tr('Секция удалена') : tr('Секция и задачи ({0}) — в корзине', [ids.length])),
          persist: false,
          action: SnackBarAction(label: tr('Отменить'), onPressed: () => app.run((r) => r.restoreSection(sec.id, ids))),
        ));
    }
  }
}

List<Task> archivedInProject(Store s, String projectId) => sel.archive(s).where((t) => t.projectId == projectId).toList();

/// Архив одного проекта (вход — «Задачи в архиве» внизу проекта). Своё выделение: «Вернуть из архива» группой.
class ArchivedTasksScreen extends StatefulWidget {
  const ArchivedTasksScreen(this.app, {super.key, required this.title, required this.projectId});
  final AppState app;
  final String title;
  final String projectId;

  @override
  State<ArchivedTasksScreen> createState() => _ArchivedTasksScreenState();
}

class _ArchivedTasksScreenState extends State<ArchivedTasksScreen> {
  final _s = Selection();

  @override
  void dispose() {
    _s.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([_s, widget.app]),
        builder: (context, _) {
          final l = archivedInProject(widget.app.store, widget.projectId);
          return PopScope(
            canPop: !_s.active,
            onPopInvokedWithResult: (popped, _) {
              if (!popped) _s.clear();
            },
            child: Scaffold(
              appBar: _s.active
                  ? selectionAppBar(context, _s, [for (final t in l) t.id])
                  : AppBar(title: Text(tr('Архив: {0}', [widget.title]))),
              bottomNavigationBar: _s.active
                  ? SelectionBar(widget.app, _s, openProject: (_) => Navigator.pop(context))
                  : null,
              body: l.isEmpty
                  ? Center(child: Text(tr('Архив пуст'), style: Ty.body.copyWith(color: context.pal.textSecondary)))
                  : SelectionScope(
                      sel: _s,
                      child: ListView.separated(
                        itemCount: l.length,
                        separatorBuilder: (_, _) => const Divider(indent: Sz.textX),
                        itemBuilder: (_, i) => TaskRow(widget.app, l[i], key: ValueKey(l[i].id)),
                      ),
                    ),
            ),
          );
        },
      );
}

/// Новая секция в конце проекта; [taskIds] — сразу переложить в неё («Объединить в секцию»).
Future<bool> createSection(BuildContext context, AppState app, String projectId, {List<String> taskIds = const []}) async {
  final name = await askName(context, tr('Новая секция'));
  if (name == null || name.trim().isEmpty) return false;
  final last = sectionsOf(app.store, projectId).lastOrNull;
  final sec = Section(projectId: projectId, title: name.trim(), sort: (last?.sort ?? -1) + 1);
  await app.run((r) async {
    await r.saveSection(sec);
    for (final id in taskIds) {
      await r.moveTask(id, projectId: projectId, sectionId: sec.id);
    }
  });
  return true;
}

/// Описание проекта под названием (wiki opisanie-proekta): три строки, тап — целиком.
class ProjectDescription extends StatelessWidget {
  const ProjectDescription(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return InkWell(
      onTap: () => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (c) => SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: SelectableText(text, style: Ty.body.copyWith(color: pal.text)),
        ),
      ),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(Sz.titleX, 0, 16, 12),
        child: Text(text, maxLines: 3, overflow: TextOverflow.ellipsis, style: Ty.body.copyWith(color: pal.textSecondary)),
      ),
    );
  }
}

/// Подпроекты на странице родителя (wiki vlozhennye-proekty): тап — перейти, удержание — меню.
class ProjectExtras extends StatelessWidget {
  const ProjectExtras(this.app, this.projectId, {super.key, required this.open, required this.add});
  final AppState app;
  final String projectId;
  final void Function(String id) open, add;

  @override
  Widget build(BuildContext context) {
    final kids = projectChildren(app.store, projectId);
    if (kids.isEmpty || openSubs(app.store) == null) return const SizedBox.shrink();
    final pal = context.pal;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Text(tr('Подпроекты'), style: Ty.caption.copyWith(color: pal.textSecondary)),
      ),
      for (final k in kids)
        ListTile(
          leading: projectIcon(k),
          title: Text(k.title, style: Ty.body.copyWith(color: pal.text)),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            Text('${sel.projectTasks(app.store, k.id, includeTemplates: false).where((t) => t.isOpen && t.parentId == null).length}',
                style: Ty.body.copyWith(color: pal.textSecondary)),
            const SizedBox(width: 8),
            Icon(LucideIcons.chevronRight, color: pal.textSecondary),
          ]),
          onTap: () => open(k.id),
          onLongPress: () async {
            final r = await pickFrom<String>(context, k.title, [
              (tr('Добавить задачу'), 'add'),
              (tr('Создать секцию'), 'section'),
              (tr('Создать подпроект'), 'sub'),
              (tr('Перейти в подпроект'), 'go'),
            ]);
            if (r == null || !context.mounted) return;
            switch (r.$1) {
              case 'add':
                add(k.id);
              case 'section':
                await createSection(context, app, k.id);
              case 'sub':
                await editProject(context, app, null, parentId: k.id);
              default:
                open(k.id);
            }
          },
        ),
    ]);
  }
}
