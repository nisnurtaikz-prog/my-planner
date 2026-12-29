import 'dart:convert';

import 'dates.dart';
import 'model.dart';
import 'store.dart';

/// AI-ассистент (wiki osnovnoe-ob-ai-assistante): инструменты для модели (Claude, Gemini) и их чистая часть — без Flutter и базы,
/// чтобы проверять тестом. Запись в базу делает services/assistant.dart.

const _date = {'type': 'string', 'description': 'Дата YYYY-MM-DD'};
const _time = {'type': 'string', 'description': 'Время HH:MM, 24 часа'};

const _taskFields = {
  'title': {'type': 'string'},
  'notes': {'type': 'string', 'description': 'Описание (Markdown)'},
  'date': _date,
  'time': _time,
  'end_date': {'type': 'string', 'description': 'Последний день многодневной задачи YYYY-MM-DD (только без времени)'},
  'priority': {'type': 'integer', 'description': '0 нет, 1 низкий, 2 средний, 3 высокий'},
  'project_id': {'type': 'string', 'description': 'id проекта из list_projects; пусто — Входящие'},
};

const assistantTools = [
  {
    'name': 'find_tasks',
    'description': 'Найти задачи пользователя: когда спрашивают про планы, расписание, что на сегодня/неделю, что просрочено. '
        'Чтобы изменить, выполнить или удалить задачу по названию, find_tasks не нужен — передай название в task/tasks.',
    'input_schema': {
      'type': 'object',
      'properties': {
        'query': {'type': 'string', 'description': 'Часть названия или описания; несколько задач — через запятую, одним вызовом'},
        'date_from': _date,
        'date_to': _date,
        'project_id': {'type': 'string'},
        'include_done': {'type': 'boolean', 'description': 'Включить выполненные и отменённые'},
      },
    },
  },
  {
    'name': 'create_task',
    'description': 'Создать задачу. Без даты — во Входящие.',
    'input_schema': {
      'type': 'object',
      'properties': _taskFields,
      'required': ['title'],
    },
  },
  {
    'name': 'update_task',
    'description': 'Изменить одну задачу: id или task (название). Передай только меняемые поля. clear_date — убрать дату и время.',
    'input_schema': {
      'type': 'object',
      'properties': {
        'id': {'type': 'string'},
        'task': {'type': 'string', 'description': 'Название задачи, если id неизвестен (без окончания падежа)'},
        ..._taskFields,
        'clear_date': {'type': 'boolean'},
        'clear_time': {'type': 'boolean'},
      },
    },
  },
  {
    'name': 'complete_task',
    'description': 'Отметить задачи выполненными.',
    'input_schema': {
      'type': 'object',
      'properties': {
        'ids': {'type': 'array', 'items': {'type': 'string'}, 'description': 'id задач, если известны'},
        'tasks': {'type': 'string', 'description': 'Иначе названия через запятую (без окончаний падежа) — все задачи одним вызовом'},
      },
    },
  },
  {
    'name': 'delete_task',
    'description': 'Переместить задачи в корзину. Только по явной просьбе пользователя.',
    'input_schema': {
      'type': 'object',
      'properties': {
        'ids': {'type': 'array', 'items': {'type': 'string'}, 'description': 'id задач, если известны'},
        'tasks': {'type': 'string', 'description': 'Иначе названия через запятую (без окончаний падежа) — все задачи одним вызовом'},
      },
    },
  },
  {
    'name': 'list_projects',
    'description': 'Список проектов с id.',
    'input_schema': {'type': 'object', 'properties': {}},
  },
  {
    'name': 'create_project',
    'description': 'Создать проект.',
    'input_schema': {
      'type': 'object',
      'properties': {'title': {'type': 'string'}},
      'required': ['title'],
    },
  },
];

/// Те же инструменты в формате Gemini: functionDeclarations, типы схемы — OpenAPI (STRING, OBJECT…),
/// у инструмента без параметров parameters нет вовсе.
List<Map<String, Object?>> geminiFunctions() => [
      for (final t in assistantTools)
        {
          'name': t['name'],
          'description': t['description'],
          if (((t['input_schema'] as Map)['properties'] as Map).isNotEmpty) 'parameters': _geminiSchema(t['input_schema'] as Map),
        },
    ];

/// Инструменты в формате OpenAI (Groq). gpt-oss шлёт null в непереданных полях, а Groq сверяет аргументы
/// со схемой строго — необязательным полям разрешаем null (исполнитель такие поля отбрасывает).
List<Map<String, Object?>> openAiTools() => [
      for (final t in assistantTools)
        {
          'type': 'function',
          'function': {'name': t['name'], 'description': t['description'], 'parameters': _nullable(t['input_schema'] as Map)},
        },
    ];

Map<String, Object?> _nullable(Map s) {
  final req = (s['required'] as List?) ?? const [];
  return {
    ...s.cast<String, Object?>(),
    'properties': {
      for (final p in (s['properties'] as Map).entries)
        p.key as String: req.contains(p.key) ? p.value : {...(p.value as Map).cast<String, Object?>(), 'type': [(p.value as Map)['type'], 'null']},
    },
  };
}

Map<String, Object?> _geminiSchema(Map s) => {
      for (final e in s.entries)
        e.key as String: switch (e.key) {
          'type' => (e.value as String).toUpperCase(),
          'properties' => {for (final p in (e.value as Map).entries) p.key as String: _geminiSchema(p.value as Map)},
          'items' => _geminiSchema(e.value as Map),
          _ => e.value,
        },
    };

const _kkWeekdays = ['дүйсенбі', 'сейсенбі', 'сәрсенбі', 'бейсенбі', 'жұма', 'сенбі', 'жексенбі'];

String assistantSystem(LocalDate today) => '''
Ты — ассистент в приложении-планировщике «Мой планировщик» на телефоне пользователя.
Управляешь его задачами и проектами через инструменты и отвечаешь на любые вопросы.
Сегодня ${ruWeekdaysFull[today.weekday - 1]}, $today.
Правила:
- Пользователь пишет по-казахски, по-русски или вперемешку («Встречаны четвергке перенести ет»). Отвечай на его языке, коротко: это экран телефона. Простой текст без Markdown (никаких *, **, #); списки — «• ».
  Даты в ответе — словами, и только так, как в полях day/end_day ответа инструмента (русская или казахская половина —
  по языку ответа); сам из 2026-12-15 день недели и число не выводи.
- id задач бери только из ответов инструментов, не выдумывай, и не показывай id пользователю. Изменить/выполнить/удалить
  задачу по названию — сразу update_task/complete_task/delete_task с task/tasks, без find_tasks. Подходит несколько — уточни, какую.
- Название задачи в сообщении стоит в падеже («Якездесуді», «Яполку») — в инструменты пиши его без окончания.
- Изменения применяются сразу, у пользователя есть кнопка «Отменить» — не переспрашивай для обычных действий.
- Выполни все действия из сообщения, не только первое. Не отвечай «не могу», не попробовав инструменты:
  переименование, перенос, приоритет — update_task.
- Задача с днём без явного «создай/қос/жаңа/новую» («Встречаны четвергке қой», «поставь отчёт на среду») — это перенос:
  update_task с task; создавай, только если ответ «не найдена». Не создавай дубль существующей задачи.
- Удаляй только по явной просьбе.
- overdue: true — срок задачи прошёл, но она не сделана и висит в «Сегодня». На вопрос о сегодняшнем дне назови и такие,
  отдельно: «просрочено» / «мерзімі өткен».
- Сообщение часто надиктовано голосом (казахский и русский вперемешку) и распознано с ошибками: слово заменено похожим
  по звучанию, окончания съедены, вместо ә/і/ү/ұ/қ/ғ/ң/ө/һ — русские буквы. Сначала восстанови сказанное по звучанию,
  смыслу и вариантам распознавания, если они приложены: варианты — одна и та же фраза, а не несколько просьб.
  Их дают два распознавателя: один знает только казахский и русские слова коверкает, другой путает казахские — бери из
  каждого то, что складывается в осмысленную просьбу.
  В названия задач пиши восстановленные слова грамотно. Задача с таким названием не найдена — find_tasks и возьми
  похожую по звучанию; для удаления и выполнения, если не уверен, сначала уточни.
- Если и после этого фраза бессвязна, не похожа на просьбу
  или непонятно, что сделать («Елтингейт, Ньеба», «Сегодня у нас есть гребень»), — ничего не создавай и не меняй,
  коротко переспроси на языке пользователя. Набор случайных слов — не название задачи.
- Дата или время, сказанные один раз на несколько задач («Ертең A және B қос», «в пятницу X и Y»), — у каждой из них.
- Многодневная задача — только без времени (date + end_date).
- Относительные даты («завтра», «в пятницу», «по четверг») бери из календаря ниже, не считай в уме.
  «В пятницу» — ближайшая впереди; «в следующую пятницу», «келесі жұма», «следующий жұмаға» —
  пятница следующей недели (недели — с понедельника).
Календарь. Эта неделя: ${_days(today, 0, 8 - today.weekday)}.
Следующая неделя (келесі апта): ${_days(today, 8 - today.weekday, 15 - today.weekday)}.''';

/// Сказанное голосом для модели: Google отдаёт несколько вариантов фразы, и верный по-казахски — часто не первый.
String voiceText(String text, List<String> heard) {
  final seen = {text.toLowerCase()};
  final other = [for (final h in heard.map((h) => h.trim())) if (h.isNotEmpty && seen.add(h.toLowerCase())) h].take(4);
  return other.isEmpty ? text : '$text\n\n(Надиктовано голосом. Другие варианты распознавания этой же фразы: ${other.map((h) => '«$h»').join('; ')}.)';
}

String _days(LocalDate today, int from, int to) => [for (var i = from; i < to; i++) today.addDays(i)]
    .map((d) => '${ruWeekdaysFull[d.weekday - 1]}/${_kkWeekdays[d.weekday - 1]} $d')
    .join(', ');

/// Задачи под паролем ассистенту не видны вовсе — шифротекст и заглушки не уходят наружу.
bool assistantVisible(Task t) => t.deletedAt == null && !t.isTemplate && !t.encrypted && !t.isNote;

/// Дата словами для ответа: пересказывая 2026-12-16 сама, модель путала день недели и число.
String dayText(LocalDate d) => '${ruWeekdaysFull[d.weekday - 1]}, ${d.day} ${ruMonthsGen[d.month - 1]} / '
    '${d.day} ${kkMonths[d.month - 1]}, ${_kkWeekdays[d.weekday - 1]}';

Map<String, Object?> taskJson(Store s, Task t) => {
      'id': t.id,
      'title': t.title,
      if (t.notes.isNotEmpty) 'notes': t.notes.length > 300 ? '${t.notes.substring(0, 300)}…' : t.notes,
      if (t.date != null) ...{'date': '${t.date}', 'day': dayText(t.date!)},
      if (t.spanEnd != null) ...{'end_date': '${t.spanEnd}', 'end_day': dayText(t.spanEnd!)},
      if (t.time != null) 'time': '${t.time}',
      if (t.priority > 0) 'priority': t.priority,
      if (t.projectId != null) 'project': s.project(t.projectId!)?.title,
      if (t.status != TaskStatus.open) 'status': t.status.name,
      if (t.seriesId != null) 'repeating': true,
    };

/// find_tasks: по умолчанию только открытые; по названию среди открытых ничего — ищет и среди выполненных
/// (модель не всегда догадывается повторить с include_done). Период — задачи, идущие хотя бы в один его день. Не больше 50.
List<Task> findTasks(Store s, Map<String, Object?> q) {
  final terms = ((q['query'] as String?) ?? '').split(RegExp('[,;]')).map((s) => s.trim()).where((s) => s.isNotEmpty);
  if (q['include_done'] == true || terms.isEmpty) return _find(s, q, q['include_done'] == true);
  // Запасной поиск среди выполненных — по каждому названию отдельно, чтобы модель не тратила лишний шаг.
  final byId = <String, Task>{};
  for (final term in terms) {
    final tq = {...q, 'query': term};
    final r = _find(s, tq, false);
    for (final t in r.isEmpty ? _find(s, tq, true) : r) {
      byId[t.id] = t;
    }
  }
  return byId.values.take(50).toList();
}

/// Ответ find_tasks. Период с сегодняшнего дня — как раздел «Сегодня»: вместе с просроченными (overdue).
List<Map<String, Object?>> findTasksJson(Store s, Map<String, Object?> q, LocalDate today) {
  bool overdue(Task t) =>
      t.date != null && (t.spanEnd ?? t.date!).isBefore(today) && t.status == TaskStatus.open && !t.doneToday;
  final found = [
    if (_parseDate(q['date_from']) == today)
      ...findTasks(s, {...q, 'date_from': null, 'date_to': '${today.addDays(-1)}'}).where(overdue),
    ...findTasks(s, q),
  ];
  return [for (final t in found) {...taskJson(s, t), if (overdue(t)) 'overdue': true}];
}

/// Слова без окончаний: модель пишет название в падеже («перенеси Яполку», «звонок маме»).
/// shortcut: грубое отсечение 1–2 букв, не стеммер — если начнёт ловить лишнее, взять настоящий стеммер.
Iterable<String> _words(String term) => term.split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
String _stem(String w) => w.length > 4
    ? w.substring(0, w.length - 2)
    : w.length > 3
        ? w.substring(0, 3)
        : w;

/// Задачи по названиям без отдельного find_tasks: каждый вызов модели на счету (у бесплатного Groq — 100 в сутки).
/// Каждое название — ровно одна задача (при нескольких — точное совпадение названия), иначе ошибка с кандидатами.
List<Task> tasksByNames(Store s, String names) {
  final out = <Task>[];
  for (final n in names.split(RegExp('[,;]')).map((e) => e.trim()).where((e) => e.isNotEmpty)) {
    var r = findTasks(s, {'query': n});
    if (r.length > 1) {
      final exact = r.where((t) => t.title.toLowerCase() == n.toLowerCase()).toList();
      if (exact.length == 1) r = exact;
    }
    if (r.isEmpty) throw FormatException('задача «$n» не найдена');
    if (r.length > 1) {
      throw FormatException('«$n»: подходит несколько, уточни у пользователя: ${jsonEncode([for (final t in r.take(10)) taskJson(s, t)])}');
    }
    out.add(r.single);
  }
  if (out.isEmpty) throw const FormatException('не указаны задачи: нужен id/ids или task/tasks');
  return out;
}

List<Task> _find(Store s, Map<String, Object?> q, bool done) {
  final terms = ((q['query'] as String?) ?? '').toLowerCase().split(RegExp('[,;]')).map((s) => s.trim()).where((s) => s.isNotEmpty);
  final from = _parseDate(q['date_from']), to = _parseDate(q['date_to']);
  final pid = q['project_id'] as String?;
  return s.tasks.where((t) {
    if (!assistantVisible(t) || t.archivedAt != null) return false;
    if (!done && t.status != TaskStatus.open) return false;
    if (pid != null && t.projectId != pid) return false;
    final hay = '${t.title}\n${t.notes}'.toLowerCase();
    if (terms.isNotEmpty) {
      final words = hay.split(RegExp(r'[^\p{L}\p{N}]+', unicode: true)).where((h) => h.length >= 3);
      // Слово подходит по основе (рус.) или начинается со слова названия (каз. окончания длиннее: «кездесулерді»).
      bool hit(String w, String stem) => hay.contains(stem) || words.any(w.startsWith);
      if (!terms.any((term) => _words(term).every((w) => hit(w, _stem(w))))) return false;
    }
    if (from != null || to != null) {
      final d = t.date;
      if (d == null) return false;
      final end = t.spanEnd ?? d;
      if (from != null && end.isBefore(from)) return false;
      if (to != null && d.isAfter(to)) return false;
    }
    return true;
  }).take(50).toList();
}

/// Поля из create_task/update_task поверх [t]. Кривая дата или время — FormatException, Claude увидит ошибку.
Task applyTaskFields(Task t, Map<String, Object?> f) {
  final n = t.copy();
  if (f['title'] is String) n.title = (f['title'] as String).trim();
  if (f['notes'] is String) n.notes = f['notes'] as String;
  if (f['priority'] is int) n.priority = (f['priority'] as int).clamp(0, 3);
  if (f.containsKey('project_id')) {
    final p = f['project_id'] as String?;
    n.projectId = p == null || p.isEmpty ? null : p;
    n.sectionId = null;
  }
  if (f['clear_date'] == true) {
    n
      ..date = null
      ..endDate = null
      ..time = null
      ..endTime = null;
  }
  if (f['date'] != null) {
    n
      ..moveTo(_parseDate(f['date']) ?? (throw FormatException('date: ожидается YYYY-MM-DD', f['date'])))
      ..someday = false;
  }
  if (f['clear_time'] == true) {
    n
      ..time = null
      ..endTime = null;
  }
  if (f['time'] != null) {
    n.time = LocalTime.tryParse('${f['time']}') ?? (throw FormatException('time: ожидается HH:MM', f['time']));
    n.endTime = null;
  }
  if (f['end_date'] != null) {
    n.endDate = _parseDate(f['end_date']) ?? (throw FormatException('end_date: ожидается YYYY-MM-DD', f['end_date']));
  }
  if (n.time != null) n.endDate = null; // со временем задача однодневная
  if (n.time != null && n.date == null) throw const FormatException('время без даты');
  if (n.title.isEmpty) throw const FormatException('пустое название');
  return n;
}

final _english = RegExp(r"[A-Za-z][A-Za-z']*(?:[ ,:;-]+[A-Za-z][A-Za-z']*){2,}");
final _quoted = RegExp(r'«[^«»\n]*»');

LocalDate? _parseDate(Object? v) => v is String ? LocalDate.tryParse(v) : null;

/// gpt-oss на Groq иногда отдаёт ответ дважды подряд («X.X.») — оставляем один экземпляр.
/// Ещё в ответ протекают английские рассуждения, а ответ — в конце («…No weird formatting.Тапсырма…»,
/// «…Probably: "X."X.»). Ответ пользователю — по-русски/казахски, поэтому английская фраза из 3+ слов вне «…» —
/// протечка: берём хвост после последней такой фразы (и после последней ").
/// shortcut: английский ответ из 3+ слов вне «» тоже обрежется — понадобятся английские ответы, искать иначе.
String dropRepeat(String s) {
  var t = s.trim();
  final masked = t.replaceAllMapped(_quoted, (m) => '«${'_' * (m[0]!.length - 2)}»');
  final leak = _english.allMatches(masked).lastOrNull;
  if (leak != null) {
    var tail = t.substring(leak.end);
    final q = tail.lastIndexOf('"');
    if (q >= 0) tail = tail.substring(q + 1);
    tail = tail.replaceFirst(RegExp(r'^[\s.:!?,;"]+'), '').trim();
    if (tail.isNotEmpty) t = tail;
  }
  final h = t.length ~/ 2;
  for (var k = h - 2; k <= h + 2; k++) {
    if (k <= 0 || k >= t.length) continue;
    final a = t.substring(0, k).trim();
    if (a.isNotEmpty && a == t.substring(k).trim()) return a;
  }
  return t;
}
