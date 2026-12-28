import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/model.dart';
import 'package:my_planner/core/project_layout.dart';
import 'package:my_planner/core/store.dart';

void main() {
  final p = Project(title: 'P');
  final a = Section(projectId: p.id, title: 'A', sort: 0);
  final b = Section(projectId: p.id, title: 'B', sort: 1);
  final r1 = Task(title: 'r1', projectId: p.id, sort: 0);
  final a1 = Task(title: 'a1', projectId: p.id, sectionId: a.id, sort: 0);
  final a2 = Task(title: 'a2', projectId: p.id, sectionId: a.id, sort: 1);
  final b1 = Task(title: 'b1', projectId: p.id, sectionId: b.id, sort: 0);
  final s = Store(tasks: [r1, a1, a2, b1], projects: [p], sections: [b, a]);

  String show(List<ProjectRow> rows) => rows.map((r) => r.task?.title ?? '[${r.section!.title}]').join(' ');

  test('строки: без секции сверху, секции по порядку, свёрнутая — только заголовок', () {
    expect(show(projectRows(s, p.id, {})), 'r1 [A] a1 a2 [B] b1');
    expect(show(projectRows(s, p.id, {a.id})), 'r1 [A] [B] b1');
  });

  test('задача, перетащенная под другой заголовок, уходит в его секцию', () {
    final rows = projectRows(s, p.id, {});
    // a1 (индекс 2) → сразу после [B] (после удаления a1 индекс [B] = 3)
    final d = dropInProject(s, p.id, rows, 2, 4, {}) as TaskDrop;
    expect((d.taskId, d.sectionId), (a1.id, b.id));
    expect(d.order, [a1.id, b1.id]);
    // b1 → в самый верх: без секции, перед r1
    final up = dropInProject(s, p.id, rows, 5, 0, {}) as TaskDrop;
    expect(up.sectionId, isNull);
    expect(up.order, [b1.id, r1.id]);
  });

  test('в свёрнутую секцию — в конец; заголовок — порядок секций', () {
    final rows = projectRows(s, p.id, {a.id}); // r1 [A] [B] b1
    final d = dropInProject(s, p.id, rows, 3, 2, {a.id}) as TaskDrop;
    expect(d.sectionId, a.id);
    expect(d.order, [a1.id, a2.id, b1.id]);
    final sd = dropInProject(s, p.id, rows, 2, 1, {a.id}) as SectionDrop;
    expect(sd.order, [b.id, a.id]);
  });

  group('подпроекты на странице родителя', () {
    final k = Project(title: 'K', parentId: p.id);
    final ks = Section(projectId: k.id, title: 'KS', sort: 0);
    final k1 = Task(title: 'k1', projectId: k.id, sort: 0);
    final k2 = Task(title: 'k2', projectId: k.id, sectionId: ks.id, sort: 0);
    final s2 = Store(tasks: [r1, a1, a2, b1, k1, k2], projects: [p, k], sections: [b, a, ks]);
    String show2(List<ProjectRow> rows) =>
        rows.map((r) => r.task?.title ?? (r.sub != null ? '<${r.sub!.title}>' : '[${r.section!.title}]')).join(' ');

    test('без subs — как раньше; свёрнутый — строка; раскрытый — задачи всех секций', () {
      expect(show2(projectRows(s2, p.id, {})), 'r1 [A] a1 a2 [B] b1');
      expect(show2(projectRows(s2, p.id, {}, null, {})), 'r1 [A] a1 a2 [B] b1 <K>');
      expect(show2(projectRows(s2, p.id, {}, null, {k.id})), 'r1 [A] a1 a2 [B] b1 <K> k1 k2');
    });

    test('задача родителя → в раскрытый подпроект, в секцию соседа', () {
      final rows = projectRows(s2, p.id, {}, null, {k.id}); // r1 [A] a1 a2 [B] b1 <K> k1 k2
      final d = dropInProject(s2, p.id, rows, 0, 8, {}) as TaskDrop; // r1 → после k2
      expect((d.projectId, d.sectionId), (k.id, ks.id));
      expect(d.order, [k1.id, k2.id, r1.id]);
      final top = dropInProject(s2, p.id, rows, 0, 6, {}) as TaskDrop; // r1 → сразу под <K>, перед k1
      expect((top.projectId, top.sectionId), (k.id, null));
    });

    test('в свёрнутый — в конец без секции; из подпроекта — обратно в секцию родителя', () {
      final rows = projectRows(s2, p.id, {}, null, {}); // r1 [A] a1 a2 [B] b1 <K>
      final d = dropInProject(s2, p.id, rows, 0, 6, {}) as TaskDrop;
      expect((d.projectId, d.sectionId), (k.id, null));
      expect(d.order, [k1.id, r1.id]);
      final open = projectRows(s2, p.id, {}, null, {k.id});
      final back = dropInProject(s2, p.id, open, 7, 6, {}) as TaskDrop; // k1 → после b1, перед <K>
      expect((back.projectId, back.sectionId), (null, b.id));
      expect(back.order, [b1.id, k1.id]);
      final sd = dropInProject(s2, p.id, open, 4, 1, {}) as SectionDrop; // [B] наверх: строка подпроекта не секция
      expect(sd.order, [b.id, a.id]);
    });
  });
}
