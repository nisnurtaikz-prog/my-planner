import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../app_state.dart';
import '../core/assistant_tools.dart';
import '../core/model.dart';
import '../data/repo.dart';
import 'chatgpt_auth.dart';

/// Действие ассистента в чате: подпись и как его отменить.
class AssistantAction {
  AssistantAction(this.label, this.undo);
  final String label;
  final Future<void> Function(Repo r) undo;
  bool undone = false;
}

/// Ответ на одно сообщение пользователя: текст и действия, которые ассистент успел сделать.
class AssistantReply {
  AssistantReply(this.text, this.actions);
  final String text;
  final List<AssistantAction> actions;
}

class AssistantError implements Exception {
  AssistantError(this.message, {this.status, this.done = const []});
  final String message;
  final int? status; // HTTP-код ответа сервера
  final List<AssistantAction> done; // что успели сделать до ошибки
  @override
  String toString() => message;
}

/// Провайдер модели. Groq — по умолчанию: бесплатный тариф и самый быстрый ответ (2–4 с против минут у Gemini).
enum AiProvider {
  chatgpt('ChatGPT (подписка)', 'Вход в аккаунт ChatGPT с планом Go, Plus, Pro или Business — без API-ключа. '
      'Запросы расходуют лимит вашей подписки.'),
  groq('Groq', 'Ключ в GroqCloud — console.groq.com, бесплатный тариф с лимитом запросов в минуту и в день. '
      'Самый быстрый ответ.'),
  gemini('Gemini (Google)', 'Ключ в Google AI Studio — aistudio.google.com. Бесплатный тариф: Google может использовать '
      'запросы для улучшения своих продуктов.'),
  claude('Claude (Anthropic)', 'Ключ в Console Anthropic — platform.claude.com, оплата по использованию.');

  const AiProvider(this.title, this.hint);
  final String title, hint;
}

/// Вызов инструмента, который запросила модель.
class _Call {
  _Call(this.id, this.name, this.args);
  final String? id;
  final String name;
  final Map<String, Object?> args;
}

/// Ход модели: текст и вызовы. Свой ответ провайдер уже положил в историю — в своём формате, целиком.
class _Turn {
  _Turn(this.text, this.calls);
  final String text;
  final List<_Call> calls;
}

/// Формат запросов конкретного API. История — в его собственном формате: ответы модели хранятся целиком
/// (thinking-блоки Claude, thoughtSignature Gemini), иначе следующий шаг с инструментами API отклонит.
abstract class _Backend {
  final history = <Map<String, Object?>>[];
  void addUser(String text);
  Future<_Turn> step(http.Client c, String key, String system);
  void addResults(List<(_Call, String, bool)> results);
}

/// Чат с моделью по HTTP (официального SDK для Dart нет ни у Anthropic, ни у Google).
/// Ключи — только в защищённом хранилище телефона, в базу и бэкапы не попадают.
class Assistant {
  Assistant(this.app, {http.Client? client}) : _http = client ?? http.Client();
  final AppState app;
  final http.Client _http;
  _Backend? _b;
  AiProvider? _bFor;

  static const _storage = FlutterSecureStorage();
  static String _keyName(AiProvider p) => switch (p) {
        AiProvider.chatgpt => ChatGptAuth.tokensKey, // ключа нет — запись входа
        AiProvider.claude => 'anthropicApiKey',
        AiProvider.gemini => 'geminiApiKey',
        AiProvider.groq => 'groqApiKey',
      };
  static Future<String?> readKey(AiProvider p) => _storage.read(key: _keyName(p));
  static Future<void> writeKey(AiProvider p, String? k) => k == null || k.trim().isEmpty
      ? _storage.delete(key: _keyName(p))
      : _storage.write(key: _keyName(p), value: k.trim());

  AiProvider get provider => AiProvider.values.asNameMap()[app.store.setting('aiProvider', 'groq')] ?? AiProvider.groq;

  static const _maxSteps = 10; // шагов с инструментами на одно сообщение — от зацикливания

  AiProvider? _fallback; // Groq упёрся в лимит — до нового чата отвечает Gemini

  /// Кто отвечает сейчас.
  AiProvider get active => _fallback ?? provider;

  final _undone = <String>[]; // отменённое кнопкой — модель узнаёт со следующим сообщением

  Future<void> undo(AssistantAction a) async {
    await app.run(a.undo);
    a.undone = true;
    _undone.add(a.label);
  }

  void reset() {
    _undone.clear();
    _b = null;
    _fallback = null;
  }

  /// Groq исчерпал лимит — то же сообщение уходит в Gemini (если есть его ключ); сделанное до лимита он не повторяет.
  Future<AssistantReply> send(String message) async {
    final told = _undone.length;
    final text = undoneText(message, _undone);
    try {
      final r = await _send(active, text);
      _undone.removeRange(0, told); // при ошибке ход в историю не попал — скажем в следующий раз
      return r;
    } on AssistantError catch (e) {
      if (e.status != 429 || active != AiProvider.groq || await readKey(AiProvider.gemini) == null) return _partial(e, const []);
      _fallback = AiProvider.gemini;
      try {
        final r = await _send(AiProvider.gemini, handoffText(text, [for (final a in e.done) a.label]));
        _undone.removeRange(0, told);
        return AssistantReply('Лимит Groq исчерпан — отвечает Gemini.\n${r.text}', [...e.done, ...r.actions]);
      } on AssistantError catch (g) {
        return _partial(g, e.done);
      }
    }
  }

  /// Ошибка посреди хода: сделанное — в ответе (с «Отменить»), иначе ошибка как есть.
  AssistantReply _partial(AssistantError e, List<AssistantAction> before) {
    final done = [...before, ...e.done];
    if (done.isEmpty) throw e;
    return AssistantReply('Не удалось договорить (${e.message}), но кое-что сделано:', done);
  }

  Future<AssistantReply> _send(AiProvider p, String text) async {
    final key = p == AiProvider.chatgpt ? await ChatGptAuth.accessToken(_http) : await readKey(p);
    if (key == null) throw AssistantError('Требуется настройка: укажите API-ключ');
    if (_b == null || _bFor != p) {
      _b = switch (p) {
        AiProvider.chatgpt => _ChatGpt(),
        AiProvider.claude => _Claude(),
        AiProvider.gemini => _Gemini(),
        AiProvider.groq => _Groq(),
      };
      _bFor = p;
    }
    final b = _b!;
    final before = b.history.length;
    b.addUser(text);
    final actions = <AssistantAction>[];
    try {
      for (var step = 0; step < _maxSteps; step++) {
        final turn = await b.step(_http, key, assistantSystem(app.today));
        if (turn.calls.isEmpty) return AssistantReply(turn.text, actions);
        // Все результаты — одним сообщением; ошибка инструмента — ответ модели, а не обрыв чата.
        final results = <(_Call, String, bool)>[];
        for (final c in turn.calls) {
          try {
            final (r, a) = await _runTool(c.name, c.args);
            if (a != null) actions.add(a);
            results.add((c, r, false));
          } on FormatException catch (e) {
            results.add((c, 'Ошибка: ${e.message}', true));
          } on AssistantError catch (e) {
            results.add((c, 'Ошибка: ${e.message}', true));
          }
        }
        b.addResults(results);
      }
      throw AssistantError('Слишком много шагов — попробуйте разбить просьбу');
    } catch (e) {
      // Недоделанный ход в историю не идёт: следующий запрос начнётся с чистого места. Сделанное — в ошибке.
      b.history.removeRange(before, b.history.length);
      if (actions.isEmpty) rethrow;
      throw e is AssistantError
          ? AssistantError(e.message, status: e.status, done: actions)
          : AssistantError('$e', done: actions);
    }
  }

  Task _task(String? id) {
    final t = id == null ? null : app.store.task(id);
    if (t == null || !assistantVisible(t)) throw AssistantError('задача $id не найдена');
    return t;
  }

  /// Все задачи проверяются до действия: неизвестный id — ошибка модели, ничего не тронуто.
  List<Task> _tasks(Map<String, Object?> input) {
    final ids = (input['ids'] as List?)?.cast<String>() ?? const [];
    if (ids.isEmpty) return tasksByNames(app.store, input['tasks'] as String? ?? '');
    return [for (final id in ids.toSet()) _task(id)];
  }

  static Task _single(List<Task> ts) =>
      ts.length == 1 ? ts.single : throw const FormatException('update_task меняет одну задачу — вызови для каждой отдельно');

  static String _titles(List<Task> ts) => ts.map((t) => '«${t.title}»').join(', ');

  Future<(String, AssistantAction?)> _runTool(String name, Map<String, Object?> input) async {
    final s = app.store;
    switch (name) {
      case 'find_tasks':
        return (jsonEncode(findTasksJson(s, input, app.today)), null);
      case 'list_projects':
        final ps = s.projects.where((p) => p.deletedAt == null && p.archivedAt == null);
        return (jsonEncode([for (final p in ps) {'id': p.id, 'title': p.title}]), null);
      case 'create_task':
        final t = applyTaskFields(Task(), input);
        _checkProject(t.projectId);
        await app.run((r) => r.saveTask(t));
        return (jsonEncode(taskJson(app.store, t)), AssistantAction('Создал «${t.title}»', (r) => r.softDelete([t.id])));
      case 'update_task':
        final old = input['id'] != null ? _task(input['id'] as String?) : _single(tasksByNames(s, input['task'] as String? ?? ''));
        final t = applyTaskFields(old, input);
        _checkProject(t.projectId);
        await app.run((r) => r.saveTask(t));
        return (jsonEncode(taskJson(app.store, t)), AssistantAction('Изменил «${t.title}»', (r) => r.saveTask(old)));
      case 'complete_task':
        final ts = _tasks(input);
        await app.run((r) async {
          for (final t in ts) {
            await r.setDone(t.id, true, today: app.today, archive: app.archiveMode);
          }
        });
        return (
          'ok: ${ts.length}',
          AssistantAction('Выполнил ${_titles(ts)}', (r) async {
            for (final t in ts) {
              await r.setDone(t.id, false, today: app.today);
            }
          }),
        );
      case 'delete_task':
        final ts = _tasks(input);
        final ids = await app.softDelete([for (final t in ts) t.id]);
        return ('ok: ${ts.length}', AssistantAction('Удалил ${_titles(ts)}', (r) => r.restore(ids)));
      case 'create_project':
        final title = (input['title'] as String?)?.trim() ?? '';
        if (title.isEmpty) throw const FormatException('пустое название');
        final p = Project(title: title);
        await app.run((r) => r.saveProject(p));
        return (jsonEncode({'id': p.id, 'title': p.title}), AssistantAction('Создал проект «$title»', (r) => r.setProjectState(p.id, deleted: true)));
    }
    throw AssistantError('неизвестный инструмент $name');
  }

  void _checkProject(String? id) {
    if (id == null) return;
    final p = app.store.project(id);
    if (p == null || p.deletedAt != null) throw AssistantError('проект $id не найден — возьми id из list_projects');
  }
}

/// Сообщение с пометкой, что пользователь отменил кнопкой: иначе модель считает свои действия в силе.
String undoneText(String text, List<String> undone) => undone.isEmpty
    ? text
    : '(Пользователь отменил кнопкой: ${undone.join('; ')}. Этих изменений больше нет, всё как до них.)\n\n$text';

/// Просьба для запасной модели, когда часть уже сделала первая: без этого Gemini создаст те же задачи второй раз.
String handoffText(String text, List<String> done) => done.isEmpty
    ? text
    : '$text\n\n(Часть этой просьбы уже выполнена: ${done.join('; ')}. Это не повторяй — сделай только остальное.)';

Future<Map<String, Object?>> _post(http.Client c, Uri url, Map<String, String> headers, Object body) async {
  final http.Response r;
  try {
    r = await c
        .post(url, headers: {'content-type': 'application/json', ...headers}, body: jsonEncode(body))
        .timeout(const Duration(minutes: 3));
  } on TimeoutException {
    throw AssistantError('Нет ответа от сервера');
  } catch (_) {
    throw AssistantError('Нет связи с сервером');
  }
  return _json(r);
}

Map<String, Object?> _json(http.Response r) {
  final Map<String, Object?> json;
  try {
    json = (jsonDecode(utf8.decode(r.bodyBytes)) as Map).cast<String, Object?>();
  } on FormatException {
    throw AssistantError('Ошибка сервера: HTTP ${r.statusCode}');
  }
  if (r.statusCode == 200) return json;
  final msg = ((json['error'] as Map?)?['message'] as String?) ?? 'HTTP ${r.statusCode}';
  throw AssistantError(status: r.statusCode, switch (r.statusCode) {
    401 => 'Неверный API-ключ',
    400 when msg.contains('API key not valid') => 'Неверный API-ключ',
    400 when msg.contains('location is not supported') => 'Сервис недоступен в вашем регионе',
    403 => 'Ключ без доступа: $msg',
    429 => rateLimitMessage(msg),
    503 || 529 => 'Сервер перегружен, попробуйте позже',
    _ => msg,
  });
}

/// Groq пишет, какой лимит кончился и когда повторить («… per day (RPD) … try again in 14m24s») — показываем это.
String rateLimitMessage(String msg) {
  final wait = RegExp(r'try again in ((?:[\d.]+[hms])+)').firstMatch(msg)?.group(1)?.replaceAllMapped(
        RegExp(r'([\d.]+)([hms])'),
        (m) => '${m[1]!.split('.').first} ${const {'h': 'ч', 'm': 'мин', 's': 'с'}[m[2]]} ',
      );
  final what = msg.contains('per day') ? 'Дневной лимит запросов исчерпан' : 'Лимит запросов исчерпан';
  return wait == null ? '$what, попробуйте позже' : '$what, повторите через ${wait.trim()}';
}

class _Claude extends _Backend {
  @override
  void addUser(String text) => history.add({'role': 'user', 'content': text});

  @override
  Future<_Turn> step(http.Client c, String key, String system) async {
    final res = await _post(
      c,
      Uri.parse('https://api.anthropic.com/v1/messages'),
      {'x-api-key': key, 'anthropic-version': '2026-10-21', 'anthropic-beta': 'server-side-fallback-2026-07-01'},
      {
        'model': 'claude-opus-5-5',
        'max_tokens': 16000,
        'output_config': {'effort': 'medium'},
        'fallbacks': 'default', // отказ классификатора — повтор на запасной модели внутри того же запроса
        'cache_control': {'type': 'ephemeral'},
        'system': system,
        'tools': assistantTools,
        'messages': history,
      },
    );
    final content = (res['content'] as List).cast<Map<String, Object?>>();
    final stop = res['stop_reason'];
    if (stop == 'refusal') throw AssistantError('Модель отказалась отвечать на этот запрос');
    if (stop == 'max_tokens') throw AssistantError('Ответ оборвался: слишком длинный');
    history.add({'role': 'assistant', 'content': content});
    return _Turn(
      content.where((b) => b['type'] == 'text').map((b) => b['text'] as String).join('\n').trim(),
      [
        if (stop == 'tool_use')
          for (final u in content.where((b) => b['type'] == 'tool_use'))
            _Call(u['id'] as String, u['name'] as String, (u['input'] as Map).cast<String, Object?>()),
      ],
    );
  }

  @override
  void addResults(List<(_Call, String, bool)> results) => history.add({
        'role': 'user',
        'content': [
          for (final (c, out, err) in results) {'type': 'tool_result', 'tool_use_id': c.id, 'content': out, if (err) 'is_error': true},
        ],
      });
}

class _Gemini extends _Backend {
  // 3.8-flash отвечал ~2 мин; lite — быстрее, умеет инструменты и thinkingLevel low (aistudio.google.com, 2026-12)
  static const model = 'gemini-3.5-flash-lite';

  @override
  void addUser(String text) => history.add({
        'role': 'user',
        'parts': [
          {'text': text},
        ],
      });

  @override
  Future<_Turn> step(http.Client c, String key, String system) async {
    final res = await _post(
      c,
      Uri.parse('https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent'),
      {'x-goog-api-key': key},
      {
        'systemInstruction': {
          'parts': [
            {'text': system},
          ],
        },
        'tools': [
          {'functionDeclarations': geminiFunctions()},
        ],
        'contents': history,
        // Дефолт medium думал ~2.5 мин на простом запросе; для чата с задачами хватает low.
        'generationConfig': {
          'thinkingConfig': {'thinkingLevel': 'low'},
        },
      },
    );
    final block = (res['promptFeedback'] as Map?)?['blockReason'];
    if (block != null) throw AssistantError('Запрос отклонён фильтром ($block)');
    final cand = ((res['candidates'] as List?) ?? const []).cast<Map<String, Object?>>().firstOrNull;
    final content = (cand?['content'] as Map?)?.cast<String, Object?>();
    final parts = ((content?['parts'] as List?) ?? const []).cast<Map<String, Object?>>();
    final finish = cand?['finishReason'];
    if (finish == 'MAX_TOKENS') throw AssistantError('Ответ оборвался: слишком длинный');
    if (parts.isEmpty) throw AssistantError(finish == 'SAFETY' ? 'Ответ отклонён фильтром' : 'Пустой ответ модели');
    // Ответ модели — как есть: thoughtSignature в частях обязателен на следующем шаге с инструментами.
    history.add({'role': 'model', 'parts': parts});
    return _Turn(
      parts.where((p) => p['text'] is String && p['thought'] != true).map((p) => p['text'] as String).join('\n').trim(),
      [
        for (final p in parts)
          if (p['functionCall'] is Map)
            _Call((p['functionCall'] as Map)['id'] as String?, (p['functionCall'] as Map)['name'] as String,
                (((p['functionCall'] as Map)['args'] as Map?) ?? const {}).cast<String, Object?>()),
      ],
    );
  }

  @override
  void addResults(List<(_Call, String, bool)> results) => history.add({
        'role': 'user',
        'parts': [
          for (final (c, out, err) in results)
            {
              'functionResponse': {
                'name': c.name,
                if (c.id != null) 'id': c.id,
                'response': {err ? 'error' : 'result': out},
              },
            },
        ],
      });
}

/// Groq — API в формате OpenAI Chat Completions.
class _Groq extends _Backend {
  static const model = 'openai/gpt-oss-120b'; // есть в бесплатном тарифе, умеет инструменты (console.groq.com/docs, 2026-12)

  @override
  void addUser(String text) => history.add({'role': 'user', 'content': text});

  @override
  Future<_Turn> step(http.Client c, String key, String system) async {
    final res = await _post(
      c,
      Uri.parse('https://api.groq.com/openai/v1/chat/completions'),
      {'authorization': 'Bearer $key'},
      {
        'model': model,
        'messages': [
          {'role': 'system', 'content': system},
          ...history,
        ],
        'tools': openAiTools(),
        // include_reasoning: false не ставить — рассуждения тогда протекают в content (ответ задваивается).
        // low терял шаги (из трёх удалений делал два, слова просьбы попадали в поиск); medium — 1–3 с.
        'reasoning_effort': 'medium',
      },
    );
    final choice = ((res['choices'] as List?) ?? const []).cast<Map<String, Object?>>().firstOrNull;
    final msg = (choice?['message'] as Map?)?.cast<String, Object?>();
    if (msg == null) throw AssistantError('Пустой ответ модели');
    if (choice!['finish_reason'] == 'length') throw AssistantError('Ответ оборвался: слишком длинный');
    final calls = ((msg['tool_calls'] as List?) ?? const []).cast<Map<String, Object?>>();
    history.add({'role': 'assistant', 'content': msg['content'], if (calls.isNotEmpty) 'tool_calls': calls});
    return _Turn(dropRepeat(msg['content'] as String? ?? ''), [
      for (final t in calls)
        _Call(t['id'] as String, (t['function'] as Map)['name'] as String, _args((t['function'] as Map)['arguments'])),
    ]);
  }

  /// Аргументы приходят JSON-строкой; null — «поле не передано»; кривые — пустые, инструмент сам ответит ошибкой.
  static Map<String, Object?> _args(Object? raw) {
    try {
      return (jsonDecode(raw as String? ?? '{}') as Map).cast<String, Object?>()..removeWhere((_, v) => v == null);
    } catch (_) {
      return {};
    }
  }

  @override
  void addResults(List<(_Call, String, bool)> results) => history.addAll([
        for (final (c, out, _) in results) {'role': 'tool', 'tool_call_id': c.id, 'content': out},
      ]);
}

/// Подписка ChatGPT — Responses API: только потоком и без хранения на сервере (siwc preview-limitations, 2026-12).
class _ChatGpt extends _Backend {
  String? _model;

  /// Первая из видимых моделей аккаунта: список и его порядок у каждого плана свои.
  Future<String> _pickModel(http.Client c, String key) async {
    final http.Response r;
    try {
      r = await c.get(Uri.parse('https://api.openai.com/v1/models'), headers: {'authorization': 'Bearer $key'}).timeout(const Duration(seconds: 30));
    } catch (_) {
      throw AssistantError('Нет связи с сервером');
    }
    if (r.statusCode != 200) throw chatGptError(r.statusCode, utf8.decode(r.bodyBytes, allowMalformed: true));
    final m = (((jsonDecode(utf8.decode(r.bodyBytes)) as Map)['models'] as List?) ?? const []).cast<Map>().where((m) => m['visibility'] == 'list');
    return m.firstOrNull?['slug'] as String? ?? (throw AssistantError('ChatGPT не дал ни одной модели для этого аккаунта'));
  }

  @override
  void addUser(String text) => history.add({'role': 'user', 'content': text});

  @override
  Future<_Turn> step(http.Client c, String key, String system) async {
    final req = http.Request('POST', Uri.parse('https://api.openai.com/v1/responses'))
      ..headers.addAll({'authorization': 'Bearer $key', 'content-type': 'application/json'})
      ..body = jsonEncode({
        'model': _model ??= await _pickModel(c, key),
        'instructions': system,
        'input': history,
        'tools': [
          {
            'type': 'namespace',
            'name': 'planner',
            'description': 'Задачи и проекты пользователя',
            'tools': [
              for (final t in assistantTools)
                {'type': 'function', 'name': t['name'], 'description': t['description'], 'parameters': t['input_schema'], 'strict': false},
            ],
          },
        ],
        'reasoning': {'effort': 'low'},
        // без хранения на сервере рассуждения возвращаем сами, иначе следующий шаг с инструментами их не найдёт
        'include': ['reasoning.encrypted_content'],
        'store': false,
        'stream': true,
      });
    final List<Map<String, Object?>> items;
    try {
      items = await () async {
        final r = await c.send(req);
        if (r.statusCode != 200) throw chatGptError(r.statusCode, await r.stream.bytesToString());
        return responseItems(r.stream.transform(utf8.decoder).transform(const LineSplitter()));
      }()
          .timeout(const Duration(minutes: 3));
    } on AssistantError {
      rethrow;
    } on TimeoutException {
      throw AssistantError('Нет ответа от сервера');
    } catch (_) {
      throw AssistantError('Нет связи с сервером');
    }
    history.addAll(items);
    return _Turn(
      [
        for (final m in items.where((i) => i['type'] == 'message'))
          for (final p in (m['content'] as List).cast<Map>()) p['text'] ?? p['refusal'] ?? '',
      ].join('\n').trim(),
      [
        for (final f in items.where((i) => i['type'] == 'function_call'))
          _Call(f['call_id'] as String, f['name'] as String, _Groq._args(f['arguments'])),
      ],
    );
  }

  @override
  void addResults(List<(_Call, String, bool)> results) => history.addAll([
        for (final (c, out, _) in results) {'type': 'function_call_output', 'call_id': c.id, 'output': out},
      ]);
}

/// Готовые части ответа из потока событий. Успех — только response.completed: оборванный поток не выполняем.
Future<List<Map<String, Object?>>> responseItems(Stream<String> lines) async {
  final items = <Map<String, Object?>>[];
  await for (final l in lines) {
    if (!l.startsWith('data:') || l.endsWith('[DONE]')) continue;
    final e = (jsonDecode(l.substring(5)) as Map).cast<String, Object?>();
    switch (e['type']) {
      case 'response.output_item.done':
        items.add((e['item'] as Map).cast<String, Object?>());
      case 'response.completed':
        return items;
      case 'response.incomplete':
        throw AssistantError('Ответ оборвался: слишком длинный');
      case 'response.failed':
        throw chatGptError(200, jsonEncode(e['response']));
      case 'error':
        throw chatGptError(200, jsonEncode({'error': e['error'] ?? e}));
    }
  }
  throw AssistantError('Ответ оборвался — попробуйте ещё раз');
}

/// Ошибки подписки приходят и ответом HTTP ({"detail"} или {"error"}), и событием в потоке.
AssistantError chatGptError(int status, String body) {
  Object? err, detail;
  try {
    final j = jsonDecode(body) as Map;
    err = j['error'];
    detail = j['detail'];
  } catch (_) {/* не JSON */}
  final code = err is Map ? err['code'] : null;
  final msg = (err is Map ? err['message'] : null) ?? detail ?? 'HTTP $status';
  return AssistantError(status: status, switch (code) {
    'subscription_sharing_usage_limit_exceeded' => 'Лимит подписки ChatGPT исчерпан. Посмотреть и изменить его — «Управлять» под чатом',
    'subscription_sharing_user_not_eligible' => 'Этот аккаунт ChatGPT не может использовать подписку в приложениях',
    'subscription_sharing_usage_unavailable' || 'subscription_sharing_user_unavailable' => 'ChatGPT временно недоступен, попробуйте позже',
    'subscription_sharing_invalid_user' => 'ChatGPT не принял вход — войдите заново',
    _ => switch (status) {
        401 => 'ChatGPT не принял вход — войдите заново',
        403 => 'ChatGPT отказал в доступе: $msg',
        429 => 'Лимит запросов исчерпан, попробуйте позже',
        503 => 'ChatGPT временно недоступен, попробуйте позже',
        _ => 'Ошибка ChatGPT: $msg',
      },
  });
}
