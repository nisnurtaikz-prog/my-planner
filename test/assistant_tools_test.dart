import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/assistant_tools.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/model.dart';
import 'package:my_planner/core/store.dart';

void main() {
  test('голос: варианты распознавания — модели, без повторов и не больше четырёх', () {
    expect(voiceText('Ертең нан ал', const []), 'Ертең нан ал');
    expect(voiceText('Ертең нан ал', ['ертең нан ал', ' ']), 'Ертең нан ал');
    expect(voiceText('Ертең нан ал', ['ертең нан ал', 'ертең нанал', 'ертең нан ал']),
        'Ертең нан ал\n\n(Надиктовано голосом. Другие варианты распознавания этой же фразы: «ертең нанал».)');
    expect('«'.allMatches(voiceText('a', ['b', 'c', 'd', 'e', 'f'])).length, 4);
  });

  final mon = LocalDate(2026, 12, 14), wed = LocalDate(2026, 12, 16);
  final p = Project(title: 'Ремонт');
  final paint = Task(title: 'Купить краску', date: mon, projectId: p.id);
  final trip = Task(title: 'Командировка', date: mon, endDate: wed);
  final done = Task(title: 'Сдано', date: mon, status: TaskStatus.done);
  final secret = Task(title: 'Скрыто', date: mon, encrypted: true);
  final later = Task(title: 'Позвонить маме', notes: 'про краску', date: LocalDate(2026, 12, 20));
  final s = Store(tasks: [paint, trip, done, secret, later], projects: [p]);
  List<String> find(Map<String, Object?> q) => findTasks(s, q).map((t) => t.title).toList();

  test('системная подсказка: календарь двух недель с днями недели', () {
    final sys = assistantSystem(mon);
    expect(sys, contains('понедельник/дүйсенбі 2026-12-14, вторник/сейсенбі 2026-12-15'));
    expect(sys, contains('четверг/бейсенбі 2026-12-17'));
    expect(sys, contains('воскресенье/жексенбі 2026-12-27.'));
    // со вторника: «эта неделя» до воскресенья, «келесі сәрсенбі» — только в следующей
    final tue = assistantSystem(LocalDate(2026, 12, 15));
    expect(tue, contains('Эта неделя: вторник/сейсенбі 2026-12-15, среда/сәрсенбі 2026-12-16'));
    expect(tue, contains('воскресенье/жексенбі 2026-12-20.\nСледующая неделя (келесі апта): понедельник/дүйсенбі 2026-12-21'));
    expect(tue, contains('среда/сәрсенбі 2026-12-23'));
    expect(tue, contains('воскресенье/жексенбі 2026-12-27.'));
  });

  test('find_tasks: название в падеже находит задачу', () {
    expect(find({'query': 'командировку'}), ['Командировка']);
    expect(find({'query': 'звонок маме'}), ['Позвонить маме']);
    expect(find({'query': 'Краской'}), ['Купить краску', 'Позвонить маме']);
    expect(find({'query': 'самолёт'}), isEmpty);
  });

  test('find_tasks: несколько названий — выполненная находится для своего названия', () {
    expect(find({'query': 'Командировка, Сдано'}), ['Командировка', 'Сдано']);
    expect(find({'query': 'Командировка, Сдано, самолёт'}), ['Командировка', 'Сдано']);
  });

  test('delete/complete принимают список ids во всех форматах', () {
    final g = geminiFunctions().firstWhere((f) => f['name'] == 'delete_task')['parameters'] as Map;
    expect((g['properties'] as Map)['ids'], containsPair('items', {'type': 'STRING'}));
    expect((g['properties'] as Map)['ids'], containsPair('type', 'ARRAY'));
    final o = (openAiTools().firstWhere((f) => (f['function'] as Map)['name'] == 'complete_task')['function'] as Map)['parameters'] as Map;
    expect((o['properties'] as Map)['tasks'], containsPair('type', ['string', 'null']));
    expect((o['properties'] as Map)['ids'], containsPair('type', ['array', 'null']));
  });

  test('tasksByNames: по названию в падеже, несколько — ошибка с кандидатами, точное совпадение побеждает', () {
    List<String> by(String n) => tasksByNames(s, n).map((t) => t.title).toList();
    expect(by('командировку, Сдано'), ['Командировка', 'Сдано']);
    expect(() => by('краску'), throwsA(isA<FormatException>().having((e) => e.message, 'm', contains('Позвонить маме'))));
    expect(() => by('самолёт'), throwsA(isA<FormatException>().having((e) => e.message, 'm', contains('не найдена'))));
    expect(() => by(' , '), throwsFormatException);
    final dup = Store(tasks: [Task(title: 'Отчёт', date: mon), Task(title: 'Отчёт сдать', date: mon)]);
    expect(tasksByNames(dup, 'отчёт').single.title, 'Отчёт');
  });

  test('find_tasks с сегодня: просроченные вместе с сегодняшними и помечены', () {
    final st = Store(tasks: [
      Task(title: 'Старая', date: mon),
      Task(title: 'Идёт', date: mon, endDate: wed),
      Task(title: 'Сделана', date: mon, status: TaskStatus.done),
      Task(title: 'Сегодня', date: wed),
      Task(title: 'Позже', date: wed.addDays(1)),
    ]);
    List<(Object?, Object?)> f(LocalDate from, LocalDate to) =>
        [for (final t in findTasksJson(st, {'date_from': '$from', 'date_to': '$to'}, wed)) (t['title'], t['overdue'])];
    expect(f(wed, wed), [('Старая', true), ('Идёт', null), ('Сегодня', null)]);
    expect(f(wed.addDays(1), wed.addDays(1)), [('Позже', null)]); // на другой день просроченных нет
    expect(f(mon, wed), [('Старая', true), ('Идёт', null), ('Сегодня', null)]); // без повторов
  });

  test('find_tasks: казахские окончания', () {
    final kz = Store(tasks: [Task(title: 'Кездесу ұйымдастыру', date: mon), Task(title: 'Жиналыс', date: mon)]);
    List<String> f(String q) => findTasks(kz, {'query': q}).map((t) => t.title).toList();
    expect(f('кездесулерді'), ['Кездесу ұйымдастыру']);
    expect(f('жиналысқа'), ['Жиналыс']);
    expect(f('кездесуді ұйымдастыруды'), ['Кездесу ұйымдастыру']);
    expect(f('жолға'), isEmpty);
    expect(assistantSystem(mon), contains('вторник/сейсенбі 2026-12-15'));
  });

  test('find_tasks: открытые, без задач под паролем; период ловит идущую многодневную', () {
    expect(find({}), ['Купить краску', 'Командировка', 'Позвонить маме']);
    expect(find({'include_done': true}), contains('Сдано'));
    expect(find({'query': 'сдано'}), ['Сдано']); // по названию среди открытых нет — ищет и среди выполненных
    expect(find({'query': 'краск'}), ['Купить краску', 'Позвонить маме']); // открытые нашлись — выполненные не нужны
    expect(find({'date_from': '$wed', 'date_to': '$wed'}), ['Командировка']);
    expect(find({'query': 'КРАСК'}), ['Купить краску', 'Позвонить маме']); // и в описании
    expect(find({'project_id': p.id}), ['Купить краску']);
    expect(find({'query': 'командировка, маме ;'}), ['Командировка', 'Позвонить маме']); // несколько — через запятую
  });

  test('taskJson: проект названием, многодневная с концом', () {
    expect(taskJson(s, paint)['project'], 'Ремонт');
    expect(taskJson(s, trip)['end_date'], '$wed');
    // дата словами — готовая, модель её не пересчитывает
    expect(taskJson(s, trip)['day'], 'понедельник, 14 декабря / 14 желтоқсан, дүйсенбі');
    expect(taskJson(s, trip)['end_day'], 'среда, 16 декабря / 16 желтоқсан, сәрсенбі');
  });

  test('applyTaskFields: поля, время делает однодневной, кривой ввод — FormatException', () {
    final t = applyTaskFields(Task(), {'title': ' Зарядка ', 'date': '$mon', 'time': '07:30', 'priority': 3});
    expect((t.title, t.date, t.time, t.priority), ('Зарядка', mon, const LocalTime(7, 30), 3));
    final span = applyTaskFields(Task(title: 'x'), {'date': '$mon', 'end_date': '$wed'});
    expect(span.spanEnd, wed);
    expect(applyTaskFields(span, {'time': '10:00'}).endDate, isNull);
    expect(applyTaskFields(trip, {'clear_date': true}).date, isNull);
    final moved = applyTaskFields(trip, {'date': '$wed'}); // перенос сохраняет длительность
    expect((moved.date, moved.spanEnd), (wed, wed.addDays(2)));
    expect(applyTaskFields(paint, {'project_id': ''}).projectId, isNull);
    expect(() => applyTaskFields(Task(), {'title': 'x', 'date': '14.12'}), throwsFormatException);
    expect(() => applyTaskFields(Task(), {'title': 'x', 'time': '10:00'}), throwsFormatException); // время без даты
    expect(() => applyTaskFields(Task(), {'title': ' '}), throwsFormatException);
    expect(paint.title, 'Купить краску'); // исходная задача не тронута — она нужна для «Отменить»
  });

  test('dropRepeat: двойной ответ — один, обычный не трогает', () {
    expect(dropRepeat('Нет просроченных задач.Нет просроченных задач.'), 'Нет просроченных задач.');
    expect(dropRepeat('Готово.\n\nГотово.'), 'Готово.');
    expect(dropRepeat(' Zr1 создана '), 'Zr1 создана');
    expect(dropRepeat('да-да'), 'да-да');
    expect(dropRepeat('ок ок'), 'ок');
    expect(
      dropRepeat('Тапсырма « ««»\n\nThe answer seems garbled. We need to respond in user\'s language. '
          'Let\'s produce final.Тапсырма 5 бармақ 23 желтоқсанға ауыстырылды.'),
      'Тапсырма 5 бармақ 23 желтоқсанға ауыстырылды.',
    );
    expect(dropRepeat("Now answer."), "Now answer.");
    expect(
      dropRepeat('Тапсырма «Шелпек» және «Бау\n\nТізім\n\nNeed to correct. The response should be concise, short, '
          'in Kazakh or Russian. No weird formatting.Тапсырма «Шелпек» және «Бауырсақ» аяқталды.'),
      'Тапсырма «Шелпек» және «Бауырсақ» аяқталды.',
    );
    expect(
      dropRepeat('Жұмыс күні: жұма,\n18 железобет тұт. Тұт **?**...\n\nWait, we need correct output: Should be in Kazakh, '
          'simple text. Probably: "Курмашпен встреча 18 желтоқсан, 15:00 уақытында жасалды."Курмашпен встреча 18 '
          'желтоқсан, 15:00-де жасалды.'),
      'Курмашпен встреча 18 желтоқсан, 15:00-де жасалды.',
    );
    expect(dropRepeat('Задача «Zoom call with team» создана.'), 'Задача «Zoom call with team» создана.');
  });

  test('openAiTools: те же инструменты и схемы, обёртка function', () {
    final ts = openAiTools();
    expect(ts.map((t) => (t['function'] as Map)['name']), assistantTools.map((t) => t['name']));
    expect(ts.every((t) => t['type'] == 'function'), isTrue);
    final cr = (ts.firstWhere((t) => (t['function'] as Map)['name'] == 'create_task')['function'] as Map)['parameters'] as Map;
    final props = cr['properties'] as Map;
    expect((props['title'] as Map)['type'], 'string'); // обязательное — без null
    expect((props['end_date'] as Map)['type'], ['string', 'null']);
    expect(cr['required'], ['title']);
  });

  test('geminiFunctions: те же инструменты, типы OpenAPI, без parameters у инструмента без полей', () {
    final fs = geminiFunctions();
    expect(fs.map((f) => f['name']), assistantTools.map((t) => t['name']));
    final create = fs.firstWhere((f) => f['name'] == 'create_task')['parameters'] as Map;
    expect(create['type'], 'OBJECT');
    expect((create['properties'] as Map)['priority'], {'type': 'INTEGER', 'description': '0 нет, 1 низкий, 2 средний, 3 высокий'});
    expect(create['required'], ['title']);
    expect(fs.firstWhere((f) => f['name'] == 'list_projects').containsKey('parameters'), isFalse);
  });
}
