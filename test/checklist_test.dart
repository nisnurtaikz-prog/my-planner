import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/model.dart';

void main() {
  test('выполненные пункты уходят вниз, порядок внутри групп сохраняется', () {
    ChecklistItem c(String t, bool d) => ChecklistItem(taskId: 'x', title: t, done: d);
    final l = [c('a', true), c('b', false), c('c', true), c('d', false)];
    expect(checklistDoneLast(l).map((e) => e.title), ['b', 'd', 'a', 'c']);
  });
}
