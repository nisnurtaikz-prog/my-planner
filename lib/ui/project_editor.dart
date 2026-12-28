import 'dart:math';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../app_state.dart';
import '../core/model.dart';
import '../core/project_tree.dart';
import '../core/store.dart';
import '../data/repo.dart';
import 'md_field.dart';
import 'tags.dart';
import 'task_editor.dart';
import 'tokens.dart';
import '../core/i18n.dart';

/// Значок проекта: эмодзи, если задано, иначе папка (у блокнота — стопка листков) цвета проекта.
Widget projectIcon(Project p, {double size = Sz.icon}) => p.icon?.isNotEmpty == true
    ? SizedBox(width: size + 4, child: Text(p.icon!, textAlign: TextAlign.center, style: TextStyle(fontSize: size * 0.9)))
    : Icon(p.kind == ProjectKind.notebook ? LucideIcons.stickyNotes : LucideIcons.folder, color: Color(p.color), size: size);

/// «проект» / «блокнот» — для подписей меню (wiki notepads: «Редактировать блокнот» и т. п.).
String projectNoun(Project? p) => p?.kind == ProjectKind.notebook ? tr('блокнот') : tr('проект');

/// Экран проекта (wiki sozdanie-proekta): новый — [parentId] задаёт «Находится в проекте».
Future<void> editProject(BuildContext context, AppState app, Project? p, {String? parentId}) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => ProjectEditor(app, p, parentId: parentId)));

/// «Удалить проект?» — с вложенными и задачами в корзину. true — удалили.
Future<bool> deleteProject(BuildContext context, AppState app, Project p) async {
  final kids = projectSubtree(app.store, p.id).length - 1;
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(tr('Удалить {0} «{1}»?', [projectNoun(p), p.title])),
      content: Text(kids > 0
          ? tr('Вложенные проекты ({0}) и все задачи тоже попадут в корзину.', [kids])
          : tr('Задачи проекта попадут в корзину.')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Отменить'))),
        TextButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('Удалить'))),
      ],
    ),
  );
  if (ok != true) return false;
  await app.run((r) => r.setProjectState(p.id, deleted: true));
  return true;
}

class ProjectEditor extends StatefulWidget {
  const ProjectEditor(this.app, this.project, {super.key, this.parentId});
  final AppState app;
  final Project? project;
  final String? parentId;
  @override
  State<ProjectEditor> createState() => _ProjectEditorState();
}

class _ProjectEditorState extends State<ProjectEditor> {
  AppState get app => widget.app;
  Store get s => app.store;
  late final Project p = widget.project != null
      ? Project.fromMap(widget.project!.toMap())
      : Project(parentId: widget.parentId, color: pickColors[Random().nextInt(pickColors.length)].toARGB32());
  late final _title = TextEditingController(text: p.title);
  late final _desc = MarkdownController()..text = p.description;
  final _descFocus = FocusNode();
  bool _gone = false;
  bool get _isNew => widget.project == null;

  @override
  void dispose() {
    _title.dispose();
    _desc.dispose();
    _descFocus.dispose();
    super.dispose();
  }

  /// true — сохранили (или нечего сохранять).
  Future<bool> _save() async {
    if (_gone) return true;
    final name = _title.text.trim();
    if (name.isEmpty) return !_isNew; // у существующего пустое название не затираем
    p
      ..title = name
      ..description = _desc.text;
    final old = widget.project;
    if (old != null && (p.toMap()..remove('updated_at')).toString() == (old.toMap()..remove('updated_at')).toString()) return true;
    try {
      await app.run((r) => r.saveProject(p));
      return true;
    } on CycleError catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      return false;
    }
  }

  Future<void> _pickIcon() async {
    final ctl = TextEditingController(text: p.icon ?? '');
    final v = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr('Эмодзи проекта')),
        content: TextField(
          controller: ctl,
          autofocus: true,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 32),
          decoration: const InputDecoration(hintText: '🏠'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, ''), child: Text(tr('Убрать'))),
          TextButton(onPressed: () => Navigator.pop(c, ctl.text), child: Text(tr('Готово'))),
        ],
      ),
    );
    // ctl не освобождаем: поле диалога ещё живёт в анимации закрытия (assert _dependents.isEmpty).
    if (v == null) return;
    final t = v.trim();
    setState(() => p.icon = t.isEmpty ? null : t.characters.first); // одна графема: эмодзи из нескольких кодовых точек
  }

  Future<void> _pickParent() async {
    final banned = _isNew ? <String>{} : projectSubtree(s, p.id);
    final r = await pickFrom<String?>(context, tr('Находится в проекте'), [
      (tr('Нет (верхний уровень)'), null),
      for (final x in s.activeProjects)
        if (!banned.contains(x.id)) (x.title, x.id),
    ]);
    if (r != null) setState(() => p.parentId = r.$1);
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final parent = s.project(p.parentId);
    Widget card(List<Widget> children) => Container(
          margin: const EdgeInsets.only(top: 12),
          decoration: BoxDecoration(color: pal.surface, borderRadius: BorderRadius.circular(Sz.cardR)),
          child: Column(children: children),
        );
    return PopScope(
      onPopInvokedWithResult: (popped, _) {
        if (popped && !_isNew) _save();
      },
      child: Scaffold(
        appBar: AppBar(
          leadingWidth: 140,
          leading: TextButton.icon(
            icon: const Icon(LucideIcons.check),
            label: Text(tr('Сохранить')),
            onPressed: () async {
              if (await _save() && context.mounted) {
                _gone = true; // уже сохранено — PopScope не сохраняет второй раз
                Navigator.pop(context);
              }
            },
          ),
          actions: [
            if (!_isNew)
              PopupMenuButton<String>(
                icon: const Icon(LucideIcons.ellipsisVertical),
                onSelected: (v) async {
                  if (v == 'fav') {
                    await app.run((r) => r.setFavorite('project', p.id, !s.isFavorite('project', p.id)));
                  } else if (await deleteProject(context, app, widget.project!)) {
                    _gone = true;
                    if (context.mounted) Navigator.pop(context);
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                      value: 'fav',
                      child: ListTile(
                          leading: const Icon(LucideIcons.star),
                          title: Text(s.isFavorite('project', p.id) ? tr('Удалить из избранного') : tr('Добавить в избранное')))),
                  PopupMenuItem(value: 'delete', child: ListTile(leading: const Icon(LucideIcons.trash2), title: Text(tr('Удалить {0}', [projectNoun(p)])))),
                ],
              ),
          ],
        ),
        body: Column(children: [
          Expanded(
            child: ListenableBuilder(
              listenable: app,
              builder: (c, _) => ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 32), children: [
                Row(children: [
                  IconButton(tooltip: tr('Эмодзи'), onPressed: _pickIcon, icon: projectIcon(p, size: 30)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _title,
                      autofocus: _isNew,
                      textCapitalization: TextCapitalization.sentences,
                      style: Ty.title.copyWith(fontSize: 26, fontWeight: FontWeight.w600, color: pal.text),
                      decoration: InputDecoration(hintText: tr('Название {0}', [p.kind == ProjectKind.notebook ? tr('блокнота') : tr('проекта')]), border: InputBorder.none),
                    ),
                  ),
                ]),
                Container(
                  margin: const EdgeInsets.only(top: 8),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  decoration: BoxDecoration(color: pal.surface, borderRadius: BorderRadius.circular(Sz.cardR)),
                  child: TextField(
                    controller: _desc
                      ..dim = pal.textSecondary
                      ..accent = context.accent,
                    focusNode: _descFocus,
                    maxLines: null,
                    minLines: 2,
                    style: Ty.body.copyWith(color: pal.text),
                    decoration: InputDecoration(hintText: tr('Описание'), border: InputBorder.none),
                  ),
                ),
                card([
                  ListTile(
                    leading: Icon(Icons.circle, size: 28, color: Color(p.color)),
                    title: Text(tr('Цвет')),
                    trailing: const Icon(LucideIcons.chevronRight),
                    onTap: () async {
                      final v = await askHexColor(context, p.color);
                      if (v != null) setState(() => p.color = v);
                    },
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    child: Wrap(spacing: 6, runSpacing: 6, children: [
                      for (final col in pickColors)
                        Semantics(
                          label: tr('Цвет'),
                          selected: p.color == col.toARGB32(),
                          button: true,
                          child: InkWell(
                            onTap: () => setState(() => p.color = col.toARGB32()),
                            borderRadius: BorderRadius.circular(8),
                            child: Container(
                              width: 36,
                              height: 36,
                              decoration: BoxDecoration(color: col, borderRadius: BorderRadius.circular(8)),
                              child: p.color == col.toARGB32() ? const Icon(LucideIcons.check, color: Colors.black87) : null,
                            ),
                          ),
                        ),
                    ]),
                  ),
                ]),
                card([
                  ListTile(
                    leading: const Icon(LucideIcons.folderTree),
                    title: Text(tr('Находится в проекте')),
                    subtitle: Text(parent?.title ?? tr('Нет')),
                    trailing: p.parentId == null
                        ? null
                        : IconButton(
                            tooltip: tr('На верхний уровень'),
                            icon: const Icon(LucideIcons.x, size: Sz.iconSmall),
                            onPressed: () => setState(() => p.parentId = null)),
                    onTap: _pickParent,
                  ),
                  SwitchListTile(
                    secondary: const Icon(LucideIcons.notebookPen),
                    title: Text(tr('Блокнот')),
                    subtitle: Text(tr('Включите, чтобы создавать в этом списке по умолчанию заметки, а не задачи')),
                    value: p.kind == ProjectKind.notebook,
                    onChanged: (v) => setState(() => p.kind = v ? ProjectKind.notebook : ProjectKind.project),
                  ),
                ]),
                if (!_isNew) _subprojects(context),
              ]),
            ),
          ),
          ListenableBuilder(
            listenable: _descFocus,
            builder: (_, _) => _descFocus.hasFocus ? MdToolbar(_desc) : const SizedBox.shrink(),
          ),
        ]),
      ),
    );
  }

  /// Подпроекты: порядок перетаскиванием, тап — их экран, «Новый подпроект».
  Widget _subprojects(BuildContext context) {
    final pal = context.pal;
    final kids = projectChildren(s, p.id);
    return Container(
      margin: const EdgeInsets.only(top: 12),
      decoration: BoxDecoration(color: pal.surface, borderRadius: BorderRadius.circular(Sz.cardR)),
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Align(alignment: Alignment.centerLeft, child: Text(tr('Подпроекты'), style: Ty.caption.copyWith(color: pal.textSecondary))),
        ),
        ReorderableListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          itemCount: kids.length,
          onReorderItem: (from, to) {
            final l = [for (final k in kids) k.id];
            l.insert(to, l.removeAt(from));
            app.run((r) => r.reorderProjects(l));
          },
          itemBuilder: (c, i) => ListTile(
            key: ValueKey(kids[i].id),
            leading: projectIcon(kids[i]),
            title: Text(kids[i].title),
            onTap: () => editProject(context, app, kids[i]),
            trailing: ReorderableDragStartListener(
              index: i,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Icon(LucideIcons.gripVertical, color: pal.textSecondary, semanticLabel: tr('Перетащить')),
              ),
            ),
          ),
        ),
        ListTile(
          leading: Icon(LucideIcons.plus, color: context.accent),
          title: Text(tr('Новый подпроект'), style: TextStyle(color: context.accent)),
          onTap: () => editProject(context, app, null, parentId: p.id),
        ),
      ]),
    );
  }
}
