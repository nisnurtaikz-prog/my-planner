import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../app_state.dart';
import '../core/model.dart';
import '../core/selectors.dart' show nestTargets;
import 'project_view.dart';
import 'date_sheet.dart';
import 'task_editor.dart';
import 'tokens.dart';
import '../core/i18n.dart';

/// Выбранные задачи (режим групповых действий, wiki: interface). Пусто — режим выключен.
class Selection extends ValueNotifier<Set<String>> {
  Selection() : super(const {});
  bool get active => value.isNotEmpty;
  bool has(String id) => value.contains(id);
  void toggle(String id) => value = value.contains(id) ? ({...value}..remove(id)) : {...value, id};
  void set(Iterable<String> ids) => value = ids.toSet();
  void clear() => value = const {};
}

/// Даёт [TaskRow] доступ к выделению. Вне оболочки (поиск, подзадачи) его нет — там старое долгое нажатие.
class SelectionScope extends InheritedNotifier<Selection> {
  const SelectionScope({super.key, required Selection sel, required super.child}) : super(notifier: sel);
  static Selection? maybeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<SelectionScope>()?.notifier;
}

/// Шапка режима выделения: «‹ Выбрано: N · Выбрать все».
AppBar selectionAppBar(BuildContext context, Selection sel, List<String> visible) {
  final pal = context.pal;
  return AppBar(
    toolbarHeight: Sz.topBar,
    backgroundColor: pal.bg,
    surfaceTintColor: Colors.transparent,
    leading: IconButton(tooltip: tr('Выйти из выделения'), icon: const Icon(LucideIcons.arrowLeft), onPressed: sel.clear),
    title: Text(tr('Выбрано: {0}', [sel.value.length]), style: Ty.title.copyWith(color: pal.text)),
    actions: [
      TextButton(onPressed: () => sel.set(visible), child: Text(tr('Выбрать все'), style: TextStyle(color: context.accent))),
      const SizedBox(width: 4),
    ],
  );
}

/// Нижняя панель режима выделения: 📅 ⇄ 🗑 ⋮ (в корзине — восстановить и удалить навсегда).
class SelectionBar extends StatelessWidget {
  const SelectionBar(this.app, this.sel, {super.key, required this.openProject});
  final AppState app;
  final Selection sel;
  final void Function(String projectId) openProject;

  List<Task> get _tasks => [for (final id in sel.value) if (app.store.task(id) case final t? when !t.isTemplate) t];

  @override
  Widget build(BuildContext context) {
    final ts = _tasks;
    final inTrash = ts.isNotEmpty && ts.every((t) => t.deletedAt != null);
    Widget btn(IconData i, String label, Future<void> Function() run) => Expanded(
      child: IconButton(tooltip: label, icon: Icon(i, color: context.pal.textSecondary), onPressed: () => _do(context, run)),
    );
    return Container(
      color: context.pal.surface,
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: Sz.bottomBar,
          child: Row(
            children: inTrash
                ? [
                    btn(LucideIcons.rotateCcw, tr('Восстановить'), () => app.restore(ts.map((t) => t.id).toList())),
                    btn(LucideIcons.trash2, tr('Удалить навсегда'), () => _purge(context, ts)),
                  ]
                : [
                    btn(LucideIcons.calendar, tr('Дата'), () => pickDateFor(context, app, ts)),
                    btn(LucideIcons.move, tr('Переместить'), () => moveTasks(context, app, ts)),
                    btn(LucideIcons.trash2, tr('Удалить'), () => deleteTasks(context, app, ts)),
                    btn(LucideIcons.ellipsisVertical, tr('Ещё'), () => _more(context, ts)),
                  ],
          ),
        ),
      ),
    );
  }

  /// Действие и выход из режима. Отмена выбора в шите — режим остаётся (действие ничего не сделало).
  Future<void> _do(BuildContext context, Future<void> Function() run) async {
    final before = app.store;
    try {
      await run();
    } catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Не удалось: {0}', [e]))));
      return;
    }
    if (!identical(before, app.store)) sel.clear(); // store меняется только после записи
  }

  Future<void> _purge(BuildContext context, List<Task> ts) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        content: Text(tr('Удалить навсегда ({0})? Это нельзя отменить.', [ts.length])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Отмена'))),
          TextButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('Удалить'))),
        ],
      ),
    );
    if (ok == true) await app.run((r) => r.purge(ts.map((t) => t.id).toList()));
  }

  Future<void> _more(BuildContext context, List<Task> ts) async {
    final tasks = ts.where((t) => !t.isNote).toList();
    final allDone = tasks.isNotEmpty && tasks.every((t) => t.isDone);
    final allPinned = ts.every((t) => t.pinned);
    final allArchived = ts.every((t) => t.archivedAt != null);
    final canToday = tasks.where((t) => t.isOpen && t.date != null && !t.date!.isAfter(app.today)).toList();
    final projects = ts.map((t) => t.projectId).toSet();
    final r = await pickFrom<String>(context, tr('Выбрано: {0}', [ts.length]), [
      if (tasks.isNotEmpty) (allDone ? tr('Вернуть в работу') : tr('Готово'), 'done'),
      if (canToday.isNotEmpty) (tr('Завершить на сегодня'), 'today'),
      (allPinned ? tr('Открепить') : tr('Закрепить'), 'pin'),
      // wiki arkhivirovanie: массовая архивация — через выделение
      (allArchived ? tr('Вернуть из архива') : tr('В архив'), 'archive'),
      if (ts.length == 1) (tr('Новая подзадача'), 'sub'),
      (tr('Вложить в задачу…'), 'nest'),
      if (tasks.isNotEmpty) (tr('Установить приоритет'), 'priority'),
      (tr('Теги'), 'tags'),
      // у заметки нет повтора (Q11) — серии не конвертируем
      if (tasks.isNotEmpty && ts.every((t) => t.seriesId == null)) (tr('Конвертировать в заметку'), 'note'),
      if (tasks.length < ts.length) (tr('Конвертировать в задачу'), 'task'),
      if (projects.length == 1 && projects.first != null && ts.every((t) => t.parentId == null))
        (tr('Объединить в секцию'), 'section'),
      if (projects.length == 1 && projects.first != null) (tr('Перейти к проекту'), 'project'),
      // wiki povtor-zadach: «Если вы видите только экземпляр задачи, … выберите „Перейти к шаблону“»
      if (ts.length == 1 && ts.single.isInstance) (tr('Перейти к шаблону'), 'template'),
      (tr('Копировать'), 'copy'),
    ]);
    if (r == null || !context.mounted) return;
    final today = app.today;
    switch (r.$1) {
      case 'done':
        await app.run((r) async {
          for (final t in tasks) {
            await r.setDone(t.id, !allDone, today: today, archive: app.archiveMode);
          }
        });
      case 'today':
        await app.run((r) async {
          for (final t in canToday) {
            await r.setDoneToday(t.id, true, today: today, archive: app.archiveMode);
          }
        });
      case 'archive':
        await app.run((r) => r.setArchived([for (final t in ts) t.id], !allArchived, today: today));
      case 'pin':
        await _saveAll(ts, (n) => n.pinned = !allPinned);
      case 'priority':
        final p = await pickFrom<int>(context, tr('Приоритет'), [for (var i = 3; i >= 1; i--) (Priority.labels[i], i)]);
        if (p != null) await _saveAll(tasks, (n) => n.priority = p.$1);
      case 'tags':
        final add = await pickTags(context, app, []);
        if (add.isEmpty) return;
        await app.run((r) async {
          for (final t in ts) {
            await r.saveTask(t.copy(), tagIds: {...app.store.tagsOf(t.id).map((x) => x.id), ...add}.toList());
          }
        });
      case 'note':
        await _saveAll(tasks, (n) => n
          ..kind = TaskKind.note
          ..someday = false);
      case 'task':
        await _saveAll(ts.where((t) => t.isNote).toList(), (n) => n.kind = TaskKind.task);
      case 'section':
        if (await createSection(context, app, projects.first!, taskIds: [for (final t in ts) t.id])) sel.clear();
      case 'project':
        openProject(projects.first!);
        sel.clear();
      case 'template':
        final tpl = app.store.task(app.store.series[ts.single.seriesId]?.templateId ?? '');
        sel.clear();
        if (tpl != null) await openTask(context, app, tpl);
      case 'sub':
        await openSubtaskDraft(context, app, ts.single);
      case 'nest':
        final parent = await pickNestTarget(context, app, {for (final t in ts) t.id});
        if (parent == null) return;
        await app.run((r) async {
          for (final t in ts) {
            await r.moveTask(t.id, parentId: parent.id, setParent: true);
          }
        });
      case 'copy':
        app.clip = (section: false, ids: [for (final t in ts) t.id]);
        sel.clear();
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Скопировано: {0}. Вставить — ⋮ проекта', [ts.length]))));
    }
  }

  Future<void> _saveAll(List<Task> ts, void Function(Task n) edit) => app.run((r) async {
    for (final t in ts) {
      final n = t.copy();
      edit(n);
      await r.saveTask(n);
    }
  });
}

/// Дата для одной или нескольких задач (свайп строки, групповая панель).
Future<void> pickDateFor(BuildContext context, AppState app, List<Task> ts) async {
  final series = ts.any((t) => t.seriesId != null); // повтор без даты невозможен
  final one = ts.length == 1 ? ts.first : null;
  final r = await showDateSheet(context, app.today,
      (date: one?.date, someday: one?.someday ?? false, evening: one?.evening ?? false, time: null),
      allowSomeday: !series && ts.every((t) => !t.isNote), allowReset: !series);
  if (r == null || (series && r.date == null)) return;
  await app.run((repo) async {
    for (final t in ts) {
      final n = t.copy()
        ..moveTo(r.date)
        ..someday = r.someday
        ..evening = r.evening;
      if (r.date == null || r.evening) {
        n
          ..time = null
          ..endTime = null; // напоминания по началу снимет saveTask (Q12)
      }
      await repo.saveTask(n);
    }
  });
}

/// Перенос в проект/секцию; перенос выносит подзадачу из родителя.
Future<void> moveTasks(BuildContext context, AppState app, List<Task> ts) async {
  final r = await pickProjectSection(context, app, tr('Переместить'));
  if (r == null) return;
  await app.run((repo) async {
    for (final t in ts) {
      await repo.saveTask(t.copy()
        ..projectId = r.$1.$1
        ..sectionId = r.$1.$2
        ..parentId = null);
    }
  });
}

/// В корзину со снекбаром «Отменить».
Future<void> deleteTasks(BuildContext context, AppState app, List<Task> ts) async {
  final messenger = ScaffoldMessenger.of(context);
  final ids = await app.softDelete(ts.map((t) => t.id).toList());
  messenger.showSnackBar(SnackBar(
    persist: false,
    content: Text(ts.length == 1 ? tr('Задача перемещена в корзину') : tr('В корзину: {0}', [ts.length])),
    action: SnackBarAction(label: tr('Отменить'), onPressed: () => app.restore(ids)),
  ));
}

/// Выбор родителя для вложения (wiki vlozhennye-zadachi: «перетащите в другую задачу» — у нас выбором из списка,
/// потому что перетаскивание в списках уже занято ручным порядком). Поиск по названию.
Future<Task?> pickNestTarget(BuildContext context, AppState app, Set<String> ids) {
  final all = nestTargets(app.store, ids);
  var q = '';
  return showModalBottomSheet<Task>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (c) => StatefulBuilder(
      builder: (c, set) {
        final l = all.where((t) => t.title.toLowerCase().contains(q.trim().toLowerCase())).toList();
        return Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom),
          child: SizedBox(
            height: MediaQuery.sizeOf(c).height * 0.7,
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: TextField(
                  autofocus: true,
                  onChanged: (v) => set(() => q = v),
                  decoration: InputDecoration(prefixIcon: Icon(LucideIcons.search), hintText: tr('Вложить в задачу')),
                ),
              ),
              Expanded(
                child: l.isEmpty
                    ? Center(child: Text(tr('Нет подходящих задач'), style: Ty.body.copyWith(color: c.pal.textSecondary)))
                    : ListView.builder(
                        itemCount: l.length,
                        itemBuilder: (_, i) {
                          final t = l[i];
                          final p = app.store.project(t.projectId)?.title;
                          final parent = t.parentId == null ? null : app.store.task(t.parentId!)?.title;
                          final sub = [?p, ?parent].join(' / ');
                          return ListTile(
                            title: Text(t.title.isEmpty ? tr('Без названия') : t.title),
                            subtitle: sub.isEmpty ? null : Text(sub),
                            onTap: () => Navigator.pop(c, t),
                          );
                        },
                      ),
              ),
            ]),
          ),
        );
      },
    ),
  );
}
