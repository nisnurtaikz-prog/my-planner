import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/model.dart';
import 'package:my_planner/core/selectors.dart' as sel;
import 'package:my_planner/core/store.dart';

void main() {
  final home = Project(title: 'Путешествия', color: 0);
  final gone = Project(title: 'Путешествие старое', color: 0)..deletedAt = 1;
  final s = Store(
    projects: [home, gone],
    sections: [
      Section(projectId: home.id, title: 'Путеводители'),
      Section(projectId: gone.id, title: 'Путевые заметки'),
      Section(projectId: 'нет-такого', title: 'Путь сирота'),
    ],
    tags: [Tag(title: 'путь'), Tag(title: 'дом')],
  );

  test('меньше 3 символов — пусто', () {
    expect(sel.searchProjects(s, 'Пу'), isEmpty);
    expect(sel.searchTags(s, '  пу '), isEmpty);
  });

  test('регистр не важен; удалённые проекты и их секции не находятся', () {
    expect(sel.searchProjects(s, 'ПУТЕШ').map((p) => p.title), ['Путешествия']);
    expect(sel.searchSections(s, 'пут').map((x) => x.title), ['Путеводители']);
    expect(sel.searchTags(s, 'путь').map((t) => t.title), ['путь']);
  });
}
