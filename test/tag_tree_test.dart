import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/model.dart';
import 'package:my_planner/core/store.dart';
import 'package:my_planner/core/tag_tree.dart';

void main() {
  final work = Tag(title: 'Работа', sort: 0);
  final calls = Tag(title: 'Звонки', sort: 1, parentId: work.id);
  final mail = Tag(title: 'Почта', sort: 2, parentId: calls.id);
  final home = Tag(title: 'Дом', sort: 3);
  final a = Task(title: 'a'), b = Task(title: 'b', status: TaskStatus.done), c = Task(title: 'c');
  final s = Store(
    tags: [work, calls, mail, home],
    tasks: [a, b, c],
    taskTags: {
      a.id: [calls.id],
      b.id: [calls.id],
      c.id: [home.id],
    },
  );

  List<String> titles(List<TagRow> r) => [for (final x in r) '${'  ' * x.depth}${x.tag.title}'];

  test('дерево: дети только у развёрнутых', () {
    expect(titles(tagRows(s, {})), ['Работа', 'Дом']);
    expect(titles(tagRows(s, {work.id})), ['Работа', '  Звонки', 'Дом']);
    expect(titles(tagRows(s, {work.id, calls.id})), ['Работа', '  Звонки', '    Почта', 'Дом']);
    expect(tagRows(s, {}).first.hasChildren, isTrue);
    expect(tagRows(s, {}).last.hasChildren, isFalse);
  });

  test('счётчик — открытые задачи; поиск — плоский список', () {
    expect(tagRows(s, {work.id}).firstWhere((r) => r.tag == calls).count, 1);
    expect(titles(tagRows(s, {}, 'поч')), ['Почта']);
  });

  test('вложение: нельзя в себя и в потомка', () {
    expect(canNestTag(s, work.id, mail.id), isFalse);
    expect(canNestTag(s, work.id, work.id), isFalse);
    expect(canNestTag(s, mail.id, home.id), isTrue);
    expect(canNestTag(s, mail.id, null), isTrue);
    expect(tagSubtree(s, work.id), {work.id, calls.id, mail.id});
  });

  test('случайный цвет — из палитры', () {
    expect(tagPalette, contains(randomTagColor()));
  });
}
