import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../app_state.dart';
import '../core/model.dart';
import '../core/selectors.dart' as sel;
import '../core/tag_tree.dart';
import 'task_row.dart';
import 'tokens.dart';
import '../core/i18n.dart';

/// Цвет названия и значка тега: «без цвета» — обычный текст и серый значок.
Color tagTextColor(BuildContext context, Tag t) => t.color == tagNoColor ? context.pal.text : Color(t.color);

/// Раздел «Теги» (wiki: tegi, panel-tegov): поиск, дерево, свайпы, выделение, вложение перетаскиванием.
class TagsView extends StatefulWidget {
  const TagsView(this.app, {super.key});
  final AppState app;
  @override
  State<TagsView> createState() => _TagsViewState();
}

class _TagsViewState extends State<TagsView> {
  final _q = TextEditingController();
  final _expanded = <String>{};
  final _picked = <String>{};
  bool _dragging = false;
  Offset? _down; // где палец коснулся строки — «удержал без движения» = выделение
  AppState get app => widget.app;

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  void _toggle(String id) => setState(() => _picked.contains(id) ? _picked.remove(id) : _picked.add(id));

  Future<void> _nest(String child, String? parent) async {
    final t = app.store.tag(child);
    if (t == null || t.parentId == parent || !canNestTag(app.store, child, parent)) return;
    HapticFeedback.mediumImpact();
    if (parent != null) setState(() => _expanded.add(parent));
    await app.run((r) => r.saveTag(t..parentId = parent));
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final rows = tagRows(app.store, _expanded, _q.text);
    _picked.removeWhere((id) => app.store.tag(id) == null);
    final selecting = _picked.isNotEmpty;
    return PopScope(
      canPop: !selecting,
      onPopInvokedWithResult: (popped, _) => popped ? null : setState(_picked.clear),
      child: Column(children: [
        if (selecting)
          SizedBox(
            height: 56,
            child: Row(children: [
              IconButton(tooltip: tr('Снять выделение'), icon: const Icon(LucideIcons.x), onPressed: () => setState(_picked.clear)),
              Expanded(child: Text(tr('Выбрано: {0}', [_picked.length]), style: Ty.body.copyWith(color: pal.text))),
              TextButton(
                onPressed: () => setState(() => _picked.addAll([for (final r in rows) r.tag.id])),
                child: Text(tr('Выбрать все')),
              ),
            ]),
          )
        else
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            // Пока тянут тег, на месте поиска — зона «на верхний уровень» той же высоты (список не сдвигается).
            child: SizedBox(height: 56, child: _dragging ? _topZone(context) : TextField(
              controller: _q,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: tr('Начать поиск по тегам'),
                prefixIcon: const Icon(LucideIcons.search),
                suffixIcon: _q.text.isEmpty
                    ? null
                    : IconButton(tooltip: tr('Очистить'), icon: const Icon(LucideIcons.x), onPressed: () => setState(_q.clear)),
                filled: true,
                fillColor: pal.surfaceHigh,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(Sz.cardR), borderSide: BorderSide.none),
              ),
            )),
          ),
        Expanded(
          child: rows.isEmpty
              ? Center(
                  child: Text(app.store.tags.isEmpty ? tr('Тегов пока нет — нажмите ＋') : tr('Ничего не найдено'),
                      style: Ty.body.copyWith(color: pal.textSecondary)))
              : ListView.builder(
                  padding: const EdgeInsets.only(bottom: 96),
                  keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                  itemCount: rows.length,
                  itemBuilder: (c, i) => _row(c, rows[i], selecting),
                ),
        ),
        if (selecting) _bar(context),
      ]),
    );
  }

  Widget _topZone(BuildContext context) => DragTarget<String>(
        onWillAcceptWithDetails: (d) => app.store.tag(d.data)?.parentId != null,
        onAcceptWithDetails: (d) => _nest(d.data, null),
        builder: (c, cand, _) => Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(Sz.cardR),
            border: Border.all(color: cand.isEmpty ? c.pal.textSecondary : c.accent, width: 1.5),
          ),
          child: Text(tr('Сюда — на верхний уровень'), style: Ty.caption.copyWith(color: c.pal.textSecondary)),
        ),
      );

  Widget _bar(BuildContext context) {
    final ids = _picked.toList();
    return Material(
      color: context.pal.surface,
      // справа место под ＋ оболочки
      child: Padding(padding: const EdgeInsets.only(right: Sz.fab + 16), child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
        TextButton.icon(
          icon: const Icon(LucideIcons.listChecks),
          label: Text(tr('Задачи')),
          onPressed: () => openTagTasks(context, app, ids.toSet()),
        ),
        if (ids.length == 1)
          TextButton.icon(
            icon: const Icon(LucideIcons.pencil),
            label: Text(tr('Редактировать тег')),
            onPressed: () => editTag(context, app, app.store.tag(ids.single)),
          ),
        IconButton(
          tooltip: tr('Удалить'),
          icon: const Icon(LucideIcons.trash2, color: dangerColor),
          onPressed: () async {
            if (await deleteTags(context, app, ids)) setState(_picked.clear);
          },
        ),
      ])),
    );
  }

  Widget _row(BuildContext context, TagRow r, bool selecting) {
    final pal = context.pal;
    final t = r.tag;
    final picked = _picked.contains(t.id);
    Widget tile(bool highlight) => Container(
          constraints: const BoxConstraints(minHeight: 56),
          color: picked || highlight ? context.accent.withValues(alpha: 0.18) : null,
          padding: EdgeInsets.only(left: 18.0 + 24 * r.depth),
          child: Row(children: [
            Icon(LucideIcons.tag, color: t.color == tagNoColor ? pal.textSecondary : Color(t.color), size: Sz.icon),
            const SizedBox(width: 14),
            Expanded(
              child: Text(t.title, maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: Ty.taskTitle.copyWith(color: tagTextColor(context, t))),
            ),
            if (r.count > 0) Text('${r.count}', style: Ty.body.copyWith(color: pal.textSecondary)),
            if (r.hasChildren)
              IconButton(
                tooltip: _expanded.contains(t.id) ? tr('Свернуть') : tr('Развернуть'),
                icon: Icon(_expanded.contains(t.id) ? LucideIcons.chevronDown : LucideIcons.chevronRight, color: pal.textSecondary),
                onPressed: () => setState(() => _expanded.contains(t.id) ? _expanded.remove(t.id) : _expanded.add(t.id)),
              )
            else
              const SizedBox(width: 16),
          ]),
        );

    if (selecting) {
      return InkWell(onTap: () => _toggle(t.id), onLongPress: () => _toggle(t.id), child: tile(false));
    }
    final open = InkWell(onTap: () => openTagTasks(context, app, {t.id}), child: tile(false));
    // Удержать без движения — выделение, удержать и потянуть на другой тег — вложить (wiki tegi).
    final drag = LongPressDraggable<String>(
      data: t.id,
      hapticFeedbackOnStart: true,
      onDragStarted: () => setState(() => _dragging = true),
      onDragEnd: (_) => setState(() => _dragging = false),
      feedback: Material(
        elevation: 6,
        color: pal.surfaceHigh,
        child: SizedBox(width: MediaQuery.sizeOf(context).width, child: tile(false)),
      ),
      childWhenDragging: Opacity(opacity: 0.4, child: tile(false)),
      child: open,
    );
    // Снаружи Draggable: на время перетаскивания его child подменяется, а Listener должен дожить до отпускания.
    final held = Listener(
      onPointerDown: (e) => _down = e.position,
      onPointerUp: (e) {
        if (_dragging && _down != null && (e.position - _down!).distance < 24) _toggle(t.id);
      },
      child: drag,
    );
    final target = DragTarget<String>(
      onWillAcceptWithDetails: (d) => d.data != t.id && app.store.tag(d.data)?.parentId != t.id && canNestTag(app.store, d.data, t.id),
      onAcceptWithDetails: (d) => _nest(d.data, t.id),
      builder: (c, cand, _) => cand.isEmpty ? held : tile(true),
    );
    if (!app.store.flag('swipes', true)) return target;
    final fav = app.store.isFavorite('tag', t.id);
    // wiki tegi: вправо — «Редактировать» и «Избранное», влево — «Удалить»
    return SwipeRow(
      key: ValueKey('tag-${t.id}'),
      right: [
        SwipeAction(LucideIcons.pencil, tr('Редактировать'), context.accent, () => editTag(context, app, t)),
        SwipeAction(fav ? LucideIcons.starOff : LucideIcons.star, fav ? tr('Удалить из избранного') : tr('Избранное'), context.accent,
            () => app.run((r) => r.setFavorite('tag', t.id, !fav))),
      ],
      left: [SwipeAction(LucideIcons.trash2, tr('Удалить'), dangerColor, () => deleteTags(context, app, [t.id]))],
      child: target,
    );
  }
}

/// Диалог «Удалить тег?» и удаление. true — удалили.
Future<bool> deleteTags(BuildContext context, AppState app, List<String> ids) async {
  final one = ids.length == 1 ? app.store.tag(ids.single)?.title : null;
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(one != null ? tr('Удалить тег «{0}»?', [one]) : tr('Удалить теги ({0})?', [ids.length])),
      content: Text(tr('Тег пропадёт у всех задач, где он был. Вложенные теги останутся.')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Отменить'))),
        TextButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('Удалить'))),
      ],
    ),
  );
  if (ok != true) return false;
  await app.run((r) => r.deleteTags(ids));
  return true;
}

/// Задачи с тегами (и вложенными в них) из всех проектов и разделов.
Future<void> openTagTasks(BuildContext context, AppState app, Set<String> tagIds) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => TagTasksScreen(app, tagIds)));

class TagTasksScreen extends StatelessWidget {
  const TagTasksScreen(this.app, this.tagIds, {super.key});
  final AppState app;
  final Set<String> tagIds;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app,
        builder: (c, _) {
          final s = app.store;
          final tags = [for (final id in tagIds) ?s.tag(id)];
          final all = {for (final t in tags) ...tagSubtree(s, t.id)};
          final l = sel.byTags(s, all);
          return Scaffold(
            appBar: AppBar(
              title: Text(tags.map((t) => '#${t.title}').join(' '), style: Ty.title.copyWith(color: c.pal.text)),
              actions: [
                if (tags.length == 1)
                  PopupMenuButton<String>(
                    icon: const Icon(LucideIcons.ellipsisVertical),
                    onSelected: (_) => editTag(c, app, tags.single),
                    itemBuilder: (_) => [PopupMenuItem(value: 'edit', child: Text(tr('Редактировать тег')))],
                  ),
              ],
            ),
            body: l.isEmpty
                ? Center(child: Text(tr('Нет задач с этим тегом'), style: Ty.body.copyWith(color: c.pal.textSecondary)))
                : ListView.separated(
                    itemCount: l.length,
                    separatorBuilder: (_, _) => const Divider(indent: Sz.textX),
                    itemBuilder: (_, i) => TaskRow(app, l[i], key: ValueKey(l[i].id)),
                  ),
          );
        },
      );
}

/// Экран тега: новый (null) — «Сохранить» слева вверху; существующий — «Назад» сохраняет, ⋮ → Удалить.
Future<void> editTag(BuildContext context, AppState app, Tag? tag) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => TagEditor(app, tag)));

class TagEditor extends StatefulWidget {
  const TagEditor(this.app, this.tag, {super.key});
  final AppState app;
  final Tag? tag;
  @override
  State<TagEditor> createState() => _TagEditorState();
}

class _TagEditorState extends State<TagEditor> {
  late final _title = TextEditingController(text: widget.tag?.title ?? '');
  late int _color = widget.tag?.color ?? randomTagColor();
  bool _deleted = false;
  bool get _isNew => widget.tag == null;

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _title.text.trim().replaceFirst(RegExp('^#'), '');
    if (name.isEmpty || _deleted) return;
    final t = widget.tag;
    if (t != null && t.title == name && t.color == _color) return;
    await widget.app.run((r) => r.saveTag((t ?? Tag(title: name, sort: _nextSort()))
      ..title = name
      ..color = _color));
  }

  double _nextSort() => widget.app.store.tags.fold<double>(-1, (m, x) => x.sort > m ? x.sort : m) + 1;

  Future<void> _custom() async {
    final v = await askHexColor(context, _color);
    if (v != null) setState(() => _color = v);
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final custom = !tagPalette.contains(_color) && _color != tagNoColor;
    Widget cell(Widget child, {required VoidCallback onTap, Color? color, Gradient? gradient, required String label, bool on = false}) =>
        Semantics(
          label: label,
          selected: on,
          button: true,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(8),
            child: Container(
              decoration: BoxDecoration(color: color, gradient: gradient, borderRadius: BorderRadius.circular(8)),
              child: child,
            ),
          ),
        );
    const check = Icon(LucideIcons.check, color: Colors.black87);
    return PopScope(
      onPopInvokedWithResult: (popped, _) {
        if (popped && !_isNew) _save();
      },
      child: Scaffold(
        appBar: AppBar(
          leadingWidth: _isNew ? 140 : null,
          leading: _isNew
              ? TextButton.icon(
                  icon: const Icon(LucideIcons.check),
                  label: Text(tr('Сохранить')),
                  onPressed: () async {
                    await _save();
                    if (context.mounted) Navigator.pop(context);
                  },
                )
              : null,
          actions: [
            if (!_isNew)
              PopupMenuButton<String>(
                icon: const Icon(LucideIcons.ellipsisVertical),
                onSelected: (v) async {
                  final id = widget.tag!.id;
                  if (v == 'fav') {
                    await widget.app.run((r) => r.setFavorite('tag', id, !widget.app.store.isFavorite('tag', id)));
                    return;
                  }
                  if (await deleteTags(context, widget.app, [widget.tag!.id])) {
                    _deleted = true;
                    if (context.mounted) Navigator.pop(context);
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                      value: 'fav',
                      child: ListTile(
                          leading: const Icon(LucideIcons.star),
                          title: Text(widget.app.store.isFavorite('tag', widget.tag!.id) ? tr('Удалить из избранного') : tr('Добавить в избранное')))),
                  PopupMenuItem(value: 'delete', child: ListTile(leading: Icon(LucideIcons.trash2), title: Text(tr('Удалить')))),
                ],
              ),
          ],
        ),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          TextField(
            controller: _title,
            autofocus: _isNew,
            style: Ty.title.copyWith(fontSize: 26, fontWeight: FontWeight.w600, color: pal.text),
            decoration: InputDecoration(hintText: tr('Название тега'), border: InputBorder.none),
            textCapitalization: TextCapitalization.sentences,
          ),
          const SizedBox(height: 12),
          Container(
            decoration: BoxDecoration(color: pal.surface, borderRadius: BorderRadius.circular(Sz.cardR)),
            padding: const EdgeInsets.only(bottom: 12),
            child: Column(children: [
              ListTile(
                leading: Icon(Icons.circle, size: 28, color: Color(_color)),
                title: Text(tr('Цвет')),
                trailing: const Icon(LucideIcons.chevronRight),
                onTap: _custom,
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: GridView.count(
                  crossAxisCount: 8,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 6,
                  crossAxisSpacing: 6,
                  children: [
                    for (final v in tagPalette)
                      cell(_color == v ? check : const SizedBox.expand(),
                          color: Color(v), label: tr('Цвет'), on: _color == v, onTap: () => setState(() => _color = v)),
                    cell(custom ? check : const SizedBox.expand(),
                        gradient: const SweepGradient(colors: [
                          Colors.red, Colors.yellow, Colors.green, Colors.cyan, Colors.blue, Colors.purple, Colors.red, //
                        ]),
                        label: tr('Свой цвет'),
                        on: custom,
                        onTap: _custom),
                    cell(Icon(LucideIcons.x, color: _color == tagNoColor ? context.accent : pal.textSecondary),
                        color: pal.surfaceHigh, label: tr('Без цвета'), on: _color == tagNoColor, onTap: () => setState(() => _color = tagNoColor)),
                  ],
                ),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// Диалог «Свой цвет» (HEX). null — отменили.
Future<int?> askHexColor(BuildContext context, int initial) async {
    final ctl = TextEditingController(text: initial.toRadixString(16).substring(2).toUpperCase());
    final v = await showDialog<int>(
      context: context,
      builder: (c) => StatefulBuilder(builder: (c, set) {
        final parsed = parseHexColor(ctl.text);
        return AlertDialog(
          title: Text(tr('Свой цвет')),
          content: TextField(
            controller: ctl,
            autofocus: true,
            maxLength: 7,
            buildCounter: (_, {required currentLength, required isFocused, maxLength}) => null,
            onChanged: (_) => set(() {}),
            decoration: InputDecoration(
              prefixText: '#',
              hintText: 'RRGGBB',
              errorText: parsed == null && ctl.text.isNotEmpty ? tr('Шесть знаков 0–9, A–F') : null,
              suffixIcon: Icon(Icons.circle, color: parsed != null ? Color(parsed) : Colors.transparent),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: Text(tr('Отменить'))),
            TextButton(onPressed: parsed == null ? null : () => Navigator.pop(c, parsed), child: Text(tr('Готово'))),
          ],
        );
      }),
    );
    // ctl не освобождаем: поле диалога ещё живёт в анимации закрытия.
  return v;
}

/// «1E88E5» / «#1e88e5» → ARGB; иначе null.
int? parseHexColor(String s) {
  final h = s.trim().replaceFirst('#', '');
  if (!RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(h)) return null;
  return 0xFF000000 | int.parse(h, radix: 16);
}
