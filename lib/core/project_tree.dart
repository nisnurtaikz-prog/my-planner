import 'model.dart';
import 'store.dart';

/// Строка дерева проектов в меню (wiki vlozhennye-proekty): отступ по глубине, стрелка у родителя.
typedef ProjectTreeRow = ({Project project, int depth, bool hasChildren});

/// Активные дети проекта ([parentId] null — верхний уровень), по порядку.
List<Project> projectChildren(Store s, String? parentId) {
  final active = s.activeProjects;
  final ids = {for (final p in active) p.id};
  // Родитель в архиве/корзине или потерян — проект показываем наверху, иначе его не найти.
  return [for (final p in active) if ((ids.contains(p.parentId) ? p.parentId : null) == parentId) p];
}

/// Проект и все вложенные в него (активные).
Set<String> projectSubtree(Store s, String id) {
  final out = <String>{id};
  for (final c in projectChildren(s, id)) {
    if (!out.contains(c.id)) out.addAll(projectSubtree(s, c.id));
  }
  return out;
}

/// Можно ли вложить [child] в [parent] (null — верхний уровень): не в себя и не в своего потомка.
bool canNestProject(Store s, String child, String? parent) => parent == null || !s.projectWouldCycle(child, parent);

/// Дерево для меню: дети — только у развёрнутых.
List<ProjectTreeRow> projectTreeRows(Store s, Set<String> expanded) {
  final out = <ProjectTreeRow>[];
  void walk(String? parent, int depth) {
    for (final p in projectChildren(s, parent)) {
      final kids = projectChildren(s, p.id).isNotEmpty;
      out.add((project: p, depth: depth, hasChildren: kids));
      if (kids && expanded.contains(p.id)) walk(p.id, depth + 1);
    }
  }

  walk(null, 0);
  return out;
}

/// Корзина: все удалённые проекты — дочерний можно восстановить раньше родителя (wiki vlozhennye-proekty).
List<Project> trashProjects(Store s) => s.projects.where((p) => p.deletedAt != null).toList()
  ..sort((a, b) => b.deletedAt!.compareTo(a.deletedAt!));

/// Архив проектов (wiki arkhiv-proektov): верхние архивные — вложенные уехали вместе с родителем.
List<Project> archivedProjects(Store s) => s.projects
    .where((p) => p.deletedAt == null && p.archivedAt != null && s.project(p.parentId)?.archivedAt != p.archivedAt)
    .toList()
  ..sort((a, b) => b.archivedAt!.compareTo(a.archivedAt!));
