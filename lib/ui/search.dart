import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../app_state.dart';
import '../core/model.dart';
import '../core/selectors.dart' as sel;
import 'tags.dart';
import 'task_row.dart';
import 'tokens.dart';
import '../core/i18n.dart';

/// Глобальный поиск (wiki: poisk): задачи, проекты, секции, теги; от 3 символов.
/// С [page] — поиск внутри текущей страницы (её задачи), откуда можно перейти к глобальному.
/// Возвращает id проекта, если пользователь выбрал проект или секцию, — оболочка его откроет.
Future<String?> openSearch(BuildContext context, AppState app, {(String, List<Task> Function())? page}) =>
    Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => SearchScreen(app, page: page)));

class SearchScreen extends StatefulWidget {
  const SearchScreen(this.app, {super.key, this.page});
  final AppState app;
  final (String, List<Task> Function())? page; // название страницы и её задачи (пересчёт при каждом изменении)
  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _ctl = TextEditingController();
  late var _page = widget.page;
  AppState get app => widget.app;

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_page case (final title, final tasks)?) return _pageSearch(context, title, tasks);
    final pal = context.pal;
    return DefaultTabController(
      length: 4,
      child: ListenableBuilder(
        listenable: app,
        builder: (c, _) {
          final s = app.view, q = _ctl.text; // при фокусе — только его проект (wiki rezhim-fokusa)
          final tasks = sel.search(s, q);
          final projects = sel.searchProjects(s, q);
          final sections = sel.searchSections(s, q);
          final tags = sel.searchTags(s, q);
          Tab tab(String label, bool found) => Tab(
                child: Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(label),
                  if (found) // точка — во вкладке есть результаты (как на референсе)
                    Container(
                      width: 6,
                      height: 6,
                      margin: const EdgeInsets.only(left: 3),
                      decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle),
                    ),
                ]),
              );
          return Scaffold(
            appBar: AppBar(
              backgroundColor: pal.bg,
              surfaceTintColor: Colors.transparent,
              titleSpacing: 0,
              title: _field(c, tr('Поиск')),
              actions: [
                if (q.isNotEmpty)
                  IconButton(
                    tooltip: tr('Очистить'),
                    icon: const Icon(LucideIcons.x),
                    onPressed: () => setState(_ctl.clear),
                  ),
              ],
              bottom: TabBar(
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                labelStyle: Ty.section,
                labelColor: pal.text,
                unselectedLabelColor: pal.textSecondary,
                indicatorColor: c.accent,
                dividerColor: pal.divider,
                tabs: [
                  tab(tr('Задачи'), tasks.isNotEmpty),
                  tab(tr('Проекты'), projects.isNotEmpty),
                  tab(tr('Секции'), sections.isNotEmpty),
                  tab(tr('Теги'), tags.isNotEmpty),
                ],
              ),
            ),
            body: TabBarView(children: [
              _list(c, tasks.length, (i) => TaskRow(app, tasks[i], key: ValueKey(tasks[i].id))),
              _list(c, projects.length, (i) {
                final p = projects[i];
                return ListTile(
                  leading: Icon(LucideIcons.folder, color: Color(p.color)),
                  title: Text(p.title, style: Ty.body.copyWith(color: pal.text)),
                  subtitle: p.archivedAt != null ? Text(tr('В архиве')) : null,
                  onTap: () => Navigator.pop(c, p.id),
                );
              }),
              _list(c, sections.length, (i) {
                final x = sections[i];
                final p = s.project(x.projectId)!;
                return ListTile(
                  leading: const Icon(LucideIcons.rows3),
                  title: Text(x.title, style: Ty.body.copyWith(color: pal.text)),
                  subtitle: Text('/ ${p.title}'),
                  onTap: () => Navigator.pop(c, p.id),
                );
              }),
              _list(c, tags.length, (i) {
                final t = tags[i];
                return ListTile(
                  leading: Icon(LucideIcons.tag, color: Color(t.color)),
                  title: Text(t.title, style: Ty.body.copyWith(color: tagTextColor(c, t))),
                  trailing: Text('${sel.byTags(s, {t.id}).length}', style: Ty.caption.copyWith(color: pal.textSecondary)),
                  onTap: () => openTagTasks(c, app, {t.id}),
                );
              }),
            ]),
          );
        },
      ),
    );
  }

  Widget _field(BuildContext context, String hint) => TextField(
        controller: _ctl,
        autofocus: true,
        style: Ty.taskTitle.copyWith(color: context.pal.text),
        decoration: InputDecoration(hintText: hint),
        textInputAction: TextInputAction.search,
        onChanged: (_) => setState(() {}),
      );

  /// Поиск внутри страницы: одна лента задач и переход «Искать везде» с тем же запросом.
  Widget _pageSearch(BuildContext context, String title, List<Task> Function() tasks) => ListenableBuilder(
        listenable: app,
        builder: (c, _) {
          final found = sel.searchIn(app.store, tasks(), _ctl.text);
          return Scaffold(
            appBar: AppBar(
              backgroundColor: c.pal.bg,
              surfaceTintColor: Colors.transparent,
              titleSpacing: 0,
              title: _field(c, tr('Поиск: {0}', [title])),
              actions: [
                if (_ctl.text.isNotEmpty) IconButton(tooltip: tr('Очистить'), icon: const Icon(LucideIcons.x), onPressed: () => setState(_ctl.clear)),
              ],
            ),
            body: Column(children: [
              ListTile(
                leading: Icon(LucideIcons.search, color: c.accent),
                title: Text(tr('Искать везде'), style: Ty.body.copyWith(color: c.accent)),
                onTap: () => setState(() => _page = null),
              ),
              const Divider(height: 1),
              Expanded(child: _list(c, found.length, (i) => TaskRow(app, found[i], key: ValueKey(found[i].id)))),
            ]),
          );
        },
      );

  Widget _list(BuildContext context, int n, Widget Function(int) item) {
    if (n == 0) {
      final short = _ctl.text.trim().length < 3;
      return Center(
        child: Text(short ? tr('Введите минимум 3 символа') : tr('Ничего не найдено'),
            style: Ty.body.copyWith(color: context.pal.textSecondary)),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.only(bottom: 32),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      itemCount: n,
      separatorBuilder: (_, _) => const Divider(indent: Sz.textX),
      itemBuilder: (_, i) => item(i),
    );
  }
}
