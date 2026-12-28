import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/model.dart';
import 'package:my_planner/core/task_crypto.dart';

void main() {
  test('заметка и чек-лист: шифруются и открываются только своим паролем', () async {
    final sw = Stopwatch()..start();
    final blob = await sealTask('секрет1', 'Пин 1234', [
      ChecklistItem(id: 'a', taskId: 't', title: 'Бинт', done: true),
      ChecklistItem(id: 'b', taskId: 't', title: 'Йод'),
    ]);
    // ignore: avoid_print
    print('seal: ${sw.elapsedMilliseconds} мс');
    expect(blob, startsWith('v1:'));
    expect(blob.contains('Пин'), isFalse);

    final s = await unsealTask('секрет1', blob, 't');
    expect(s!.notes, 'Пин 1234');
    expect([for (final c in s.checklist) (c.id, c.title, c.done, c.taskId)], [('a', 'Бинт', true, 't'), ('b', 'Йод', false, 't')]);

    expect(await unsealTask('секрет2', blob, 't'), isNull);
    expect(await unsealTask('секрет1', 'мусор', 't'), isNull);
    expect(await unsealTask('секрет1', 'v1:AAAA:AAAA', 't'), isNull);
    // Соль и nonce свои у каждой записи.
    expect(await sealTask('секрет1', 'Пин 1234', const []), isNot(await sealTask('секрет1', 'Пин 1234', const [])));
  });

  test('основной пароль сверяется без хранения пароля', () async {
    final r = await passCheckRecord('qwerty');
    expect(r.contains('qwerty'), isFalse);
    expect(await passMatches(r, 'qwerty'), isTrue);
    expect(await passMatches(r, 'qwertY'), isFalse);
    expect(await passMatches('', 'qwerty'), isFalse);
  });
}
