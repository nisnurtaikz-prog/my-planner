import 'dart:math';

import 'model.dart';
import 'selectors.dart';
import 'store.dart';

/// Палитра тега по референсу (wiki tegi: экран тега, 14 цветов + свой + «без цвета»).
const tagPalette = [
  0xFFF44336, 0xFFE91E63, 0xFF9C27B0, 0xFF673AB7, 0xFF3F51B5, 0xFF03A9F4, 0xFF00BCD4, //
  0xFF009688, 0xFF4CAF50, 0xFFCDDC39, 0xFFFFEB3B, 0xFFFFC107, 0xFFFF5722, 0xFF795548,
];

/// Новому тегу сразу назначается случайный цвет (wiki tegi).
int randomTagColor([Random? r]) => tagPalette[(r ?? Random()).nextInt(tagPalette.length)];

typedef TagRow = ({Tag tag, int depth, bool hasChildren, int count});

List<Tag> _children(Store s, String? parentId) => [for (final t in s.tags) if (t.parentId == parentId) t];

/// Тег и все вложенные в него.
Set<String> tagSubtree(Store s, String id) {
  final out = <String>{id};
  for (final c in _children(s, id)) {
    if (!out.contains(c.id)) out.addAll(tagSubtree(s, c.id));
  }
  return out;
}

/// Можно ли вложить [child] в [parent] (null — верхний уровень): не в себя и не в своего потомка.
bool canNestTag(Store s, String child, String? parent) => parent == null || !tagSubtree(s, child).contains(parent);

/// Открытые задачи с тегом (счётчик в разделе «Теги»).
int tagCount(Store s, String id) => byTags(s, {id}).where((t) => t.isOpen).length;

/// Строки раздела «Теги»: дерево, дети — только у развёрнутых. С запросом — плоский список совпадений.
List<TagRow> tagRows(Store s, Set<String> expanded, [String query = '']) {
  final q = query.trim().toLowerCase();
  if (q.isNotEmpty) {
    return [
      for (final t in s.tags)
        if (t.title.toLowerCase().contains(q)) (tag: t, depth: 0, hasChildren: false, count: tagCount(s, t.id)),
    ];
  }
  final ids = {for (final t in s.tags) t.id};
  final out = <TagRow>[];
  void walk(String? parent, int depth) {
    for (final t in _children(s, parent)) {
      final kids = _children(s, t.id).isNotEmpty;
      out.add((tag: t, depth: depth, hasChildren: kids, count: tagCount(s, t.id)));
      if (kids && expanded.contains(t.id)) walk(t.id, depth + 1);
    }
  }

  walk(null, 0);
  // Родитель потерян (не должно быть, но данные из копии) — показываем на верхнем уровне.
  for (final t in s.tags) {
    if (t.parentId != null && !ids.contains(t.parentId)) {
      out.add((tag: t, depth: 0, hasChildren: false, count: tagCount(s, t.id)));
    }
  }
  return out;
}
