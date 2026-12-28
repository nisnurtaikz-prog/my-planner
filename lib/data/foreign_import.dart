import 'dart:convert';

import 'package:archive/archive.dart';

import '../core/dates.dart';
import 'csv_io.dart';
import 'repo.dart';

/// #70: импорт из чужих приложений по их файлам экспорта; формат узнаётся по содержимому.
/// Todoist (CSV проекта или ZIP-бэкап), TickTick (CSV-бэкап), OmniFocus (CSV), Notion (CSV или ZIP), Evernote (.enex),
/// любая таблица с заголовком; свой формат CSV — со строгой проверкой (csv_io). Things и Microsoft To Do файлов не выгружают.
/// Нераспознанная дата не теряется — уходит строкой в заметку.
Future<(String, int)> importFile(Repo repo, List<int> bytes, String fileName, {required LocalDate today}) async {
  final (format, rows) = parseImportFile(bytes, fileName);
  return (format, await importRows(repo, rows, today: today));
}

(String, List<ImportRow>) parseImportFile(List<int> bytes, String fileName) {
  final o = _Out();
  if (bytes.length > 3 && bytes[0] == 0x50 && bytes[1] == 0x4B) {
    final files = ZipDecoder().decodeBytes(bytes).files.where((f) => f.isFile).toList();
    final names = {for (final f in files) f.name.toLowerCase()};
    for (final f in files) {
      final n = f.name.toLowerCase();
      // Notion кладёт рядом «X.csv» (текущий вид) и «X_all.csv» (вся база) — берём полную.
      if (n.endsWith('.csv') && names.contains(n.replaceFirst(RegExp(r'\.csv$'), '_all.csv'))) continue;
      if (n.endsWith('.csv') || n.endsWith('.enex')) _one(o, f.content as List<int>, f.name, inZip: true);
    }
  } else {
    final own = _one(o, bytes, fileName);
    if (own != null) return ('CSV', own);
  }
  if (o.rows.isEmpty) throw CsvError('В файле не нашлось задач');
  return (o.formats.join(', '), o.rows);
}

/// Строки с Id вида 1, 1.2 — дальше их раскладывает importRows.
class _Out {
  final rows = <ImportRow>[];
  final formats = <String>{};
  final _next = <String, int>{};

  String add(String parent, String type, String name,
      {String description = '', int? priority, String status = '', LocalDate? date, LocalTime? time, LocalDate? deadline,
      List<String> tags = const [], List<(String, bool)> checklist = const []}) {
    final n = _next[parent] = (_next[parent] ?? 0) + 1;
    final id = parent.isEmpty ? '$n' : '$parent.$n';
    final title = name.trim().isEmpty ? 'Без названия' : name.trim();
    rows.add(ImportRow(rows.length + 1, id, type, title, description.trim(), priority, status, date, time, deadline,
        tags: tags, checklist: checklist));
    return id;
  }
}

List<ImportRow>? _one(_Out o, List<int> bytes, String fileName, {bool inZip = false}) {
  String text;
  try {
    text = utf8.decode(bytes);
  } on FormatException {
    throw CsvError('Файл «$fileName» не в кодировке UTF-8');
  }
  if (text.startsWith('﻿')) text = text.substring(1);
  final title = _baseName(fileName);
  if (text.contains('<en-export')) {
    o.formats.add('Evernote');
    _enex(o, text, title);
    return null;
  }
  final first = text.split(RegExp(r'\r?\n')).first;
  final rows = parseCsv(text, sep: !first.contains(',') && first.contains(';') ? ';' : ',');
  if (rows.isEmpty) return null;
  // У TickTick перед заголовком идут строки «Date:», «Version:», «Status:».
  final tt = rows.indexWhere((r) => r.contains('List Name') && r.contains('Title'));
  if (tt >= 0) {
    o.formats.add('TickTick');
    _ticktick(o, rows, tt);
    return null;
  }
  final h = _head(rows.first);
  if (h.contains('content') && h.contains('indent')) {
    o.formats.add('Todoist');
    _todoist(o, rows, title);
  } else if (h.contains('task id') && h.contains('name')) {
    o.formats.add('OmniFocus');
    _omnifocus(o, rows);
  } else if (!inZip && h.contains('name') && h.where((c) => c.isNotEmpty).every((c) => csvColumns.any((k) => k.toLowerCase() == c))) {
    // Свой формат — строгая проверка; внутри ZIP его Id смешались бы с соседними файлами, там — как обычная таблица.
    return readCsvRows(bytes);
  } else {
    o.formats.add('таблица');
    _table(o, rows, title);
  }
  return null;
}

List<String> _head(List<String> r) => [for (final c in r) c.trim().toLowerCase()];

String Function(String) _cols(List<String> head, List<String> r) => (c) {
      final i = head.indexOf(c);
      return i >= 0 && i < r.length ? r[i].trim() : '';
    };

/// Имя проекта из имени файла: без папок, расширения, «_all» и хеша Notion.
String _baseName(String fileName) => fileName
    .split(RegExp(r'[/\\]'))
    .last
    .replaceFirst(RegExp(r'\.[^.]*$'), '')
    .replaceFirst(RegExp(r'_all$'), '')
    .replaceFirst(RegExp(r'\s+[0-9a-f]{32}$'), '')
    .trim();

List<String> _split(String s) => [for (final t in s.split(RegExp('[,，]'))) if (t.trim().isNotEmpty) t.trim().replaceFirst('#', '')];

String _join(Iterable<String> parts) => parts.where((p) => p.trim().isNotEmpty).join('\n');

/// Дата и время; нераспознанное — строкой в lost.
(LocalDate?, LocalTime?) _dt(String raw, List<String> lost, String label, {bool allDay = false}) {
  if (raw.trim().isEmpty) return (null, null);
  final w = parseWhen(raw);
  if (w == null) {
    lost.add('$label: ${raw.trim()}');
    return (null, null);
  }
  return (w.$1, allDay ? null : w.$2);
}

const _months = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];

/// Даты из файлов экспорта: ISO с поясом и без (2024-01-10T09:00:00+0000, 20240110T090000Z), «January 10, 2024 9:00 AM»
/// и диапазоны Notion («… → …», берём начало), 10.01.2024. Время с поясом переводится в местное.
(LocalDate, LocalTime?)? parseWhen(String raw) {
  final s = raw.split('→').first.replaceAll(RegExp(r'\(.*?\)'), '').trim();
  LocalTime? tm(String? h, String? m, [String? ap]) {
    if (h == null || m == null) return null;
    var hh = int.parse(h);
    final mm = int.parse(m);
    if (ap != null) hh = hh % 12 + (ap.toLowerCase() == 'pm' ? 12 : 0);
    return hh < 24 && mm < 60 ? LocalTime(hh, mm) : null;
  }

  var m = RegExp(r'^(\d{4})-?(\d{2})-?(\d{2})(?:[T ](\d{2}):?(\d{2})(?::?\d{2}(?:\.\d+)?)?)?\s*(Z|[+-]\d{2}:?\d{2})?$').firstMatch(s);
  if (m != null) {
    final (y, mo, d) = (int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
    final tz = m[6];
    if (m[4] != null && tz != null) {
      var dt = DateTime.utc(y, mo, d, int.parse(m[4]!), int.parse(m[5]!));
      if (tz != 'Z') {
        final digits = tz.substring(1).replaceAll(':', '');
        final off = Duration(hours: int.parse(digits.substring(0, 2)), minutes: int.parse(digits.substring(2)));
        dt = tz.startsWith('-') ? dt.add(off) : dt.subtract(off);
      }
      final l = dt.toLocal();
      return (LocalDate.fromDateTime(l), LocalTime(l.hour, l.minute));
    }
    return _ok(y, mo, d, tm(m[4], m[5]));
  }
  m = RegExp(r'^([a-z]{3})[a-z]*\.? (\d{1,2}),? (\d{4})(?:,? (\d{1,2}):(\d{2}) ?([ap]m)?)?$', caseSensitive: false).firstMatch(s);
  if (m != null) {
    final mo = _months.indexOf(m[1]!.toLowerCase()) + 1;
    return mo == 0 ? null : _ok(int.parse(m[3]!), mo, int.parse(m[2]!), tm(m[4], m[5], m[6]));
  }
  m = RegExp(r'^(\d{1,2})\.(\d{1,2})\.(\d{4})(?: (\d{1,2}):(\d{2}))?$').firstMatch(s);
  if (m != null) return _ok(int.parse(m[3]!), int.parse(m[2]!), int.parse(m[1]!), tm(m[4], m[5]));
  return null;
}

(LocalDate, LocalTime?)? _ok(int y, int m, int d, LocalTime? t) {
  final dt = DateTime(y, m, d);
  return dt.month == m && dt.day == d ? (LocalDate(y, m, d), t) : null;
}

final _label = RegExp(r'(?<=^|\s)@([\p{L}\p{N}_-]+)', unicode: true);

/// Todoist «Экспорт как шаблон»: TYPE (task/section/note), CONTENT, PRIORITY 1–4 (1 — p1), INDENT 1–5, DATE, DEADLINE;
/// метки — «@метка» в названии. Файл — один проект.
void _todoist(_Out o, List<List<String>> rows, String project) {
  final h = _head(rows.first);
  final root = o.add('', 'project', project);
  var parent = root;
  final stack = <String>[]; // последняя задача каждого уровня отступа
  for (final r in rows.skip(1)) {
    final at = _cols(h, r);
    final content = at('content');
    switch (at('type').toLowerCase()) {
      case 'section':
        parent = o.add(root, 'section', content);
        stack.clear();
      case 'task':
        final indent = (int.tryParse(at('indent')) ?? 1).clamp(1, stack.length + 1);
        stack.removeRange(indent - 1, stack.length);
        final lost = <String>[];
        final (d, t) = _dt(at('date'), lost, 'Срок');
        final (dl, _) = _dt(at('deadline'), lost, 'Дедлайн');
        final p = int.tryParse(at('priority'));
        stack.add(o.add(stack.isEmpty ? parent : stack.last, 'task', content.replaceAll(_label, '').replaceAll(RegExp(r'\s+'), ' '),
            description: _join([at('description'), ...lost]),
            priority: p == 1 || p == 2 ? 1 : null,
            date: d,
            time: t,
            deadline: dl,
            tags: [for (final m in _label.allMatches(content)) m[1]!]));
      case 'note' when stack.isNotEmpty:
        final last = o.rows.last;
        last.description = _join([last.description, content]);
    }
  }
}

/// TickTick «Резервная копия» (CSV): папка → проект, список → подпроект (Inbox — во «Входящие»), колонка → секция,
/// parentId — подзадача; пункты чек-листа в Content начинаются с ▫ (открыт) и ▪ (отмечен).
void _ticktick(_Out o, List<List<String>> rows, int headAt) {
  final h = _head(rows[headAt]);
  final folders = <String, String>{}, lists = <String, String>{}, sections = <String, String>{}, ids = <String, String>{};

  String home(String Function(String) at) {
    final folder = at('folder name'), list = at('list name'), column = at('column name');
    if (folder.isEmpty && (list.isEmpty || list.toLowerCase() == 'inbox')) return '';
    final lid = lists.putIfAbsent('$folder\u0000$list', () {
      final f = folder.isEmpty ? '' : folders.putIfAbsent(folder, () => o.add('', 'project', folder));
      return o.add(f, 'project', list.isEmpty ? folder : list);
    });
    return column.isEmpty ? lid : sections.putIfAbsent('$lid\u0000$column', () => o.add(lid, 'section', column));
  }

  void add(List<String> r, String? parent) {
    final at = _cols(h, r);
    final lost = <String>[];
    final start = at('start date');
    final (d, t) = _dt(start.isNotEmpty ? start : at('due date'), lost, 'Срок', allDay: at('is all day').toLowerCase() == 'true');
    final desc = <String>[], checklist = <(String, bool)>[];
    for (final line in at('content').split('\n')) {
      if (line.startsWith('▫') || line.startsWith('▪')) {
        checklist.add((line.substring(1).trim(), line.startsWith('▪')));
      } else {
        desc.add(line);
      }
    }
    ids[at('taskid')] = o.add(parent ?? home(at), 'task', at('title'),
        description: _join([...desc, ...lost]),
        priority: switch (at('priority')) { '5' => 1, '1' => 3, _ => null },
        status: switch (at('status')) { '1' || '2' => '—', '-1' => 'x', _ => '' },
        date: d,
        time: t,
        tags: _split(at('tags')),
        checklist: checklist);
  }

  // Родитель раньше подзадачи, даже если в файле наоборот; потерянный родитель — задача на своём месте.
  var pending = [for (final r in rows.skip(headAt + 1)) if (_cols(h, r)('title').isNotEmpty || _cols(h, r)('taskid').isNotEmpty) r];
  while (pending.isNotEmpty) {
    final next = <List<String>>[];
    for (final r in pending) {
      final pid = _cols(h, r)('parentid');
      if (pid.isEmpty) {
        add(r, null);
      } else if (ids.containsKey(pid)) {
        add(r, ids[pid]);
      } else {
        next.add(r);
      }
    }
    if (next.length == pending.length) {
      for (final r in next) {
        add(r, null);
      }
      break;
    }
    pending = next;
  }
}

/// OmniFocus «Экспорт → CSV»: Task ID уже вложенный (1, 1.2), Type Project/Folder/Action, Flagged — высокий приоритет,
/// Start Date — дата, Due Date — дедлайн, Completion Date — выполнена, Context/Tags — теги.
void _omnifocus(_Out o, List<List<String>> rows) {
  final h = _head(rows.first);
  final ids = <String, String>{};
  for (final r in rows.skip(1)) {
    final at = _cols(h, r);
    final type = at('type').toLowerCase();
    if (type == 'context') continue;
    final ofId = at('task id');
    final dot = ofId.lastIndexOf('.');
    final parent = dot < 0 ? '' : ids[ofId.substring(0, dot)] ?? '';
    final lost = <String>[];
    final (d, t) = _dt(at('start date'), lost, 'Начало');
    final (dl, _) = _dt(at('due date'), lost, 'Срок');
    final status = at('status').toLowerCase();
    ids[ofId] = o.add(parent, type == 'action' ? 'task' : 'project', at('name'),
        description: _join([at('notes'), ...lost]),
        priority: const ['1', 'true', 'yes'].contains(at('flagged').toLowerCase()) ? 1 : null,
        status: status == 'dropped' ? 'x' : at('completion date').isNotEmpty || status == 'completed' ? '—' : '',
        date: d,
        time: t,
        deadline: dl,
        tags: {..._split(at('context')), ..._split(at('tags'))}.toList());
  }
}

/// Любая таблица (Notion и др.): название — столбец Name/Title/Название или первый; Status/Done, Date/Due/Срок,
/// Tags, Priority — по смыслу; остальные непустые столбцы — строками «Столбец: значение» в заметку.
void _table(_Out o, List<List<String>> rows, String project) {
  final h = _head(rows.first);
  int find(List<String> names) => h.indexWhere(names.contains);
  final iTitle = [find(const ['name', 'title', 'название', 'задача', 'task']), 0].firstWhere((i) => i >= 0);
  final iStatus = find(const ['status', 'статус', 'done', 'готово', 'completed', 'выполнено']);
  // Точное имя, иначе «…due…»/«…срок…» — не «Date Created».
  final iDate = [find(const ['date', 'due', 'due date', 'дата', 'срок', 'deadline']), h.indexWhere((c) => c.contains('due') || c.contains('срок'))]
      .firstWhere((i) => i >= 0, orElse: () => -1);
  final iTags = find(const ['tags', 'теги', 'метки', 'labels']);
  final iPri = find(const ['priority', 'приоритет']);
  final used = {iTitle, iStatus, iDate, iTags, iPri};
  final root = o.add('', 'project', project.isEmpty ? 'Импорт' : project);
  for (final r in rows.skip(1)) {
    String at(int i) => i >= 0 && i < r.length ? r[i].trim() : '';
    if (at(iTitle).isEmpty) continue;
    final lost = <String>[];
    final (d, t) = _dt(at(iDate), lost, iDate < 0 ? '' : rows.first[iDate].trim());
    final st = at(iStatus).toLowerCase(), pr = at(iPri).toLowerCase();
    o.add(root, 'task', at(iTitle),
        description: _join([
          for (var i = 0; i < r.length; i++)
            if (!used.contains(i) && at(i).isNotEmpty && i < rows.first.length) '${rows.first[i].trim()}: ${at(i)}',
          ...lost,
        ]),
        priority: const ['high', 'высок', 'urgent', 'сроч'].any(pr.contains) ? 1 : const ['low', 'низк'].any(pr.contains) ? 3 : null,
        status: const ['done', 'completed', 'complete', 'yes', 'true', 'x', 'готово', 'выполнено', 'сделано', 'да'].contains(st)
            ? '—'
            : const ['cancelled', 'canceled', 'отменено'].contains(st)
                ? 'x'
                : '',
        date: d,
        time: t,
        tags: _split(at(iTags)));
  }
}

String _ent(String s) => s.replaceAllMapped(RegExp(r'&(#x[0-9a-f]+|#\d+|amp|lt|gt|quot|apos|nbsp);', caseSensitive: false), (m) {
      final e = m[1]!.toLowerCase();
      if (e.startsWith('#x')) return String.fromCharCode(int.parse(e.substring(2), radix: 16));
      if (e.startsWith('#')) return String.fromCharCode(int.parse(e.substring(1)));
      return const {'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'", 'nbsp': ' '}[e]!;
    });

/// Evernote .enex: заметка → задача в проекте с именем файла (блокнота); текст — в заметку, `<en-todo>` — чек-лист,
/// теги — теги, напоминание — дата и время, отметка напоминания — выполнена.
void _enex(_Out o, String xml, String project) {
  final root = o.add('', 'project', project.isEmpty ? 'Evernote' : project);
  for (final n in RegExp(r'<note>([\s\S]*?)</note>').allMatches(xml)) {
    final body = n[1]!;
    String tag(String t) => _ent(RegExp('<$t>([\\s\\S]*?)</$t>').firstMatch(body)?[1] ?? '').trim();
    final content = (RegExp(r'<content>\s*(?:<!\[CDATA\[)?([\s\S]*?)(?:\]\]>)?\s*</content>').firstMatch(body)?[1] ?? '')
        .replaceAll(RegExp(r'<br\s*/?>|</(div|p|li|h\d|tr)>', caseSensitive: false), '\n');
    final desc = <String>[], checklist = <(String, bool)>[];
    for (final line in content.split('\n')) {
      final todo = RegExp(r'<en-todo([^>]*)>').firstMatch(line);
      final text = _ent(line.replaceAll(RegExp(r'<[^>]*>'), '')).trim();
      if (text.isEmpty) continue;
      if (todo != null) {
        checklist.add((text, todo[1]!.contains('checked="true"')));
      } else {
        desc.add(text);
      }
    }
    final lost = <String>[];
    final (d, t) = _dt(tag('reminder-time'), lost, 'Напоминание');
    o.add(root, 'task', tag('title'),
        description: _join([...desc, ...lost]),
        status: tag('reminder-done-time').isNotEmpty ? '—' : '',
        date: d,
        time: t,
        tags: [for (final m in RegExp(r'<tag>([\s\S]*?)</tag>').allMatches(body)) _ent(m[1]!).trim()],
        checklist: checklist);
  }
}
