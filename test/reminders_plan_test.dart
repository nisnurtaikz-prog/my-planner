import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/model.dart';
import 'package:my_planner/core/reminders_plan.dart';
import 'package:my_planner/core/store.dart';

void main() {
  test('staleShown: снимаем показанные уведомления удалённых и выполненных задач', () {
    final alive = Task(title: 'жива');
    final deleted = Task(title: 'удалена', deletedAt: 1);
    final done = Task(title: 'выполнена', status: TaskStatus.done);
    final rs = {for (final t in [alive, deleted, done]) t.id: [Reminder(taskId: t.id)]};
    final s = Store(tasks: [alive, deleted, done], reminders: rs);
    final id = {for (final e in rs.entries) e.key: stableId(e.value.first.id)};
    const unknown = 999001; // тест-уведомление, помодоро, отложенное — не наше дело
    expect(staleShown(s, [id[alive.id]!, id[deleted.id]!, id[done.id]!, unknown]), [id[deleted.id], id[done.id]]);
  });
}
