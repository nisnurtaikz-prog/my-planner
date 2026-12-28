import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../app_state.dart';
import '../core/model.dart';
import '../core/selectors.dart';
import '../core/task_sort.dart';
import 'project_filter.dart';
import 'task_row.dart';
import 'tokens.dart';
import '../core/i18n.dart';

/// Общий фильтр (wiki filtr) хранится в настройке `filter` — переживает уход из раздела и перезапуск.
TaskFilter? globalFilter(AppState app) {
  final raw = app.store.setting('filter', '');
  if (raw.isEmpty) return null;
  try {
    final f = TaskFilter.fromJson((jsonDecode(raw) as Map).cast<String, dynamic>());
    return f.activeCount == 0 ? null : f;
  } catch (_) {
    return null; // битая настройка — просто без фильтра
  }
}

Future<void> setGlobalFilter(AppState app, TaskFilter? f) => app.setSetting('filter', f == null ? '' : jsonEncode(f.toJson()));

/// Задачи раздела «Фильтр» в выбранной сортировке.
List<Task> filterTasks(AppState app) =>
    filterView(app.view, globalFilter(app) ?? const TaskFilter(), app.today)..sort(taskComparator(listSort(app, 'filter'), app.today));

/// Экран настроек; «Назад» — без изменений (wiki).
Future<void> editGlobalFilter(BuildContext context, AppState app) async {
  final r = await Navigator.of(context).push<(TaskFilter?,)>(MaterialPageRoute(builder: (_) => ProjectFilterScreen(app, globalFilter(app), global: true)));
  if (r != null) await setGlobalFilter(app, r.$1);
}

/// Плашки выбранных параметров: ключ в JSON фильтра → подпись.
List<(String, String, IconData)> get _chips => [
  ('p', tr('Проекты'), LucideIcons.folder),
  ('t', tr('Теги'), LucideIcons.tag),
  ('pr', tr('Приоритет'), LucideIcons.circleAlert),
  ('d.start', tr('Дата старта'), LucideIcons.calendar),
  ('d.created', tr('Дата создания'), LucideIcons.calendarPlus),
  ('d.done', tr('Дата выполнения'), LucideIcons.calendarCheck),
  ('d.deadline', tr('Крайний срок'), LucideIcons.flag),
  ('s', tr('Статус'), LucideIcons.circleCheck),
  ('n', tr('Задачи / заметки'), LucideIcons.notebookPen),
];

bool _has(Map<String, dynamic> j, String k) => switch (k.split('.')) {
      ['d', final f] => (j['d'] as Map?)?.containsKey(f) ?? false,
      _ => j[k] is List ? (j[k] as List).isNotEmpty : j.containsKey(k),
    };

TaskFilter _without(TaskFilter f, String k) {
  final j = f.toJson();
  if (k.startsWith('d.')) {
    (j['d'] as Map).remove(k.substring(2));
  } else {
    j.remove(k);
  }
  return TaskFilter.fromJson(j);
}

/// Раздел «Фильтр»: плашки над списком (тап — изменить, ✕ — сбросить) и задачи.
class FilterView extends StatelessWidget {
  const FilterView(this.app, {super.key});
  final AppState app;

  @override
  Widget build(BuildContext context) {
    final f = globalFilter(app);
    final tasks = filterTasks(app);
    final j = f?.toJson() ?? const {};
    final pal = context.pal;
    return Column(children: [
      if (f != null)
        SizedBox(
          height: 52,
          child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6), children: [
            for (final (k, label, icon) in _chips)
              if (_has(j, k))
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: InputChip(
                    avatar: Icon(icon, size: 18, color: context.accent),
                    label: Text(label),
                    onPressed: () => editGlobalFilter(context, app),
                    onDeleted: () {
                      final n = _without(f, k);
                      setGlobalFilter(app, n.activeCount == 0 ? null : n);
                    },
                    deleteButtonTooltipMessage: tr('Сбросить: {0}', [label]),
                  ),
                ),
          ]),
        ),
      Expanded(
        child: tasks.isEmpty
            ? Center(
                child: Text(f == null ? tr('Активных задач нет') : tr('Нет задач по фильтру'),
                    style: Ty.body.copyWith(color: pal.textSecondary)),
              )
            : ListView.separated(
                padding: const EdgeInsets.only(bottom: 96),
                itemCount: tasks.length,
                separatorBuilder: (_, _) => const Divider(indent: Sz.textX),
                itemBuilder: (_, i) => TaskRow(app, tasks[i], key: ValueKey(tasks[i].id)),
              ),
      ),
    ]);
  }
}
