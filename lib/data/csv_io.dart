import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../core/dates.dart';
import '../core/model.dart';
import 'repo.dart';

/// Импорт/экспорт CSV (wiki import-iz-csv, shablony-proektov):
/// столбцы Id, Type, Name, Description, Priority, Status, Date, Deadline; обязателен только Name.
class CsvError implements Exception {
  final String message;
  CsvError(this.message);
  @override
  String toString() => message;
}

const csvColumns = ['Id', 'Type', 'Name', 'Description', 'Priority', 'Status', 'Date', 'Deadline'];

/// RFC 4180: кавычки, "" внутри кавычек, переводы строк в ячейке, CRLF.
List<List<String>> parseCsv(String text, {String sep = ','}) {
  final rows = <List<String>>[];
  var row = <String>[];
  final cell = StringBuffer();
  var quoted = false;
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (quoted) {
      if (c == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          cell.write('"');
          i++;
        } else {
          quoted = false;
        }
      } else {
        cell.write(c);
      }
    } else if (c == '"') {
      quoted = true;
    } else if (c == sep) {
      row.add(cell.toString());
      cell.clear();
    } else if (c == '\n' || c == '\r') {
      if (c == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
      row.add(cell.toString());
      cell.clear();
      rows.add(row);
      row = <String>[];
    } else {
      cell.write(c);
    }
  }
  if (cell.isNotEmpty || row.isNotEmpty) rows.add(row..add(cell.toString()));
  return rows.where((r) => r.any((c) => c.trim().isNotEmpty)).toList();
}

String _cell(String v) => RegExp(r'[",\r\n]').hasMatch(v) ? '"${v.replaceAll('"', '""')}"' : v;

String toCsv(List<List<String>> rows) => rows.map((r) => r.map(_cell).join(',')).join('\r\n');

/// Строка импорта после проверки (и CSV, и чужие форматы — см. foreign_import.dart).
/// priority: 0 закреплена, 1 высокий, 3 низкий, иначе обычный; status: '' открыта, '—' выполнена, 'x' отменена, '.' в работе.
class ImportRow {
  final int line;
  final String id, name;
  String description, type;
  final int? priority;
  final String status;
  final LocalDate? date, deadline;
  final LocalTime? time;
  final List<String> tags;
  final List<(String, bool)> checklist;
  ImportRow(this.line, this.id, this.type, this.name, this.description, this.priority, this.status, this.date, this.time, this.deadline,
      {this.tags = const [], this.checklist = const []});
}

List<ImportRow> readCsvRows(List<int> bytes) {
  String text;
  try {
    text = utf8.decode(bytes);
  } on FormatException {
    throw CsvError('Файл не в кодировке UTF-8 — сохраните CSV в UTF-8');
  }
  if (text.startsWith('﻿')) text = text.substring(1);
  final first = text.split(RegExp(r'\r?\n')).first;
  // Excel с русской локалью сохраняет CSV через «;».
  final sep = !first.contains(',') && first.contains(';') ? ';' : ',';
  final rows = parseCsv(text, sep: sep);
  if (rows.isEmpty) throw CsvError('Файл пустой');
  final head = [for (final h in rows.first) h.trim().toLowerCase()];
  int col(String n) => head.indexOf(n.toLowerCase());
  final iName = col('Name');
  if (iName < 0) throw CsvError('Нет обязательного столбца Name');
  final iId = col('Id'), iType = col('Type'), iDesc = col('Description'), iPri = col('Priority');
  final iStatus = col('Status'), iDate = col('Date'), iDl = col('Deadline');

  final out = <ImportRow>[];
  final ids = <String>{};
  for (var n = 1; n < rows.length; n++) {
    final r = rows[n];
    final line = n + 1;
    String at(int i) => i >= 0 && i < r.length ? r[i].trim() : '';
    final name = at(iName);
    if (name.isEmpty) throw CsvError('Строка $line: пустое Name');
    final id = at(iId);
    if (id.isNotEmpty && !RegExp(r'^\d+(\.\d+)*$').hasMatch(id)) throw CsvError('Строка $line: Id «$id» — нужен вид 1, 1.1, 1.1.1');
    if (id.isNotEmpty && !ids.add(id)) throw CsvError('Строка $line: Id «$id» повторяется');
    final type = at(iType).toLowerCase().isEmpty ? 'task' : at(iType).toLowerCase();
    if (!const ['project', 'section', 'task'].contains(type)) throw CsvError('Строка $line: Type «${at(iType)}» — нужно project, section или task');
    final ps = at(iPri);
    final pri = ps.isEmpty ? null : int.tryParse(ps);
    if (ps.isNotEmpty && (pri == null || pri < 0 || pri > 3)) throw CsvError('Строка $line: Priority «$ps» — нужно 0–3');
    // Тире: «—» по wiki, но таблицы часто дают «-» или «–».
    final st = at(iStatus).replaceAll(RegExp('[-–]'), '—').toLowerCase();
    if (!const ['', 'x', 'х', '—', '.'].contains(st)) throw CsvError('Строка $line: Status «${at(iStatus)}» — нужно x, — или .');
    final ds = at(iDate).split(RegExp(r'\s+|T'));
    final date = at(iDate).isEmpty ? null : LocalDate.tryParse(ds.first);
    if (at(iDate).isNotEmpty && date == null) throw CsvError('Строка $line: Date «${at(iDate)}» — нужен ГГГГ-ММ-ДД');
    final time = ds.length > 1 ? LocalTime.tryParse(ds[1]) : null;
    if (ds.length > 1 && time == null) throw CsvError('Строка $line: время «${ds[1]}» — нужен ЧЧ:ММ');
    final dl = at(iDl).isEmpty ? null : LocalDate.tryParse(at(iDl));
    if (at(iDl).isNotEmpty && dl == null) throw CsvError('Строка $line: Deadline «${at(iDl)}» — нужен ГГГГ-ММ-ДД');
    out.add(ImportRow(line, id, type, name, at(iDesc), pri, st, date, time, dl));
  }
  if (out.isEmpty) throw CsvError('В файле нет строк кроме заголовка');
  return out;
}

/// Импорт одной транзакцией: ошибка в любой строке — ничего не меняется. Возвращает число строк.
/// Вложенность по Id: «1.2» лежит в «1». Нарушение правил (секция в секции, проект в задаче) — строка становится задачей;
/// секция без проекта — проектом. Строки без Id и с несуществующим родителем — верхний уровень (задачи — во «Входящие»).
Future<int> importCsv(Repo repo, List<int> bytes, {required LocalDate today}) async => importRows(repo, readCsvRows(bytes), today: today);

Future<int> importRows(Repo repo, List<ImportRow> rows, {required LocalDate today}) async {
  final byId = {for (final r in rows) if (r.id.isNotEmpty) r.id: r};
  ImportRow? parentOf(ImportRow r) {
    final i = r.id.lastIndexOf('.');
    return i < 0 ? null : byId[r.id.substring(0, i)];
  }

  // Родители раньше детей, даже если в файле наоборот; при равной глубине — порядок файла.
  int depth(ImportRow r) => '.'.allMatches(r.id).length;
  final ordered = [...rows]..sort((a, b) => depth(a) != depth(b) ? depth(a) - depth(b) : a.line - b.line);
  for (final r in ordered) {
    final p = parentOf(r);
    if (p == null) {
      if (r.type == 'section') r.type = 'project';
    } else if (p.type != 'project' && r.type != 'task') {
      r.type = 'task';
    }
  }

  await repo.db.transaction((tx) async {
    num maxOf(List<Map<String, Object?>> q) => (q.first['m'] as num?) ?? 0;
    var taskSort = maxOf(await tx.rawQuery('SELECT MAX(sort) AS m FROM tasks')) + 1;
    var projSort = maxOf(await tx.rawQuery('SELECT MAX(sort) AS m FROM projects')) + 1;
    var secSort = 0.0;
    var tagSort = maxOf(await tx.rawQuery('SELECT MAX(sort) AS m FROM tags')) + 1;
    final tagIds = {
      for (final t in await tx.query('tags')) (t['title'] as String).toLowerCase(): t['id'] as String
    };
    final projectIds = <ImportRow, String>{}, sectionIds = <ImportRow, (String, String)>{}, tasks = <ImportRow, Task>{};
    for (final r in ordered) {
      final p = parentOf(r);
      switch (r.type) {
        case 'project':
          final pr = Project(title: r.name, description: r.description, parentId: p == null ? null : projectIds[p], sort: (projSort++).toDouble());
          await tx.insert('projects', pr.toMap());
          projectIds[r] = pr.id;
        case 'section':
          final pid = projectIds[p]!;
          final s = Section(projectId: pid, title: r.name, sort: secSort++);
          await tx.insert('sections', s.toMap());
          sectionIds[r] = (pid, s.id);
        default:
          final parentTask = tasks[p];
          final t = Task(
            title: r.name,
            notes: r.description,
            projectId: parentTask?.projectId ?? projectIds[p] ?? sectionIds[p]?.$1,
            sectionId: parentTask?.sectionId ?? sectionIds[p]?.$2,
            parentId: parentTask?.id,
            priority: switch (r.priority) { 1 => Priority.high, 3 => Priority.low, _ => Priority.medium },
            pinned: r.priority == 0,
            status: switch (r.status) { 'x' || 'х' => TaskStatus.cancelled, '—' => TaskStatus.done, _ => TaskStatus.open },
            // «В работе» — каждый день в «Сегодня», пока не выполнена: у нас так ведёт себя просроченная задача с датой.
            date: r.date ?? (r.status == '.' ? today : null),
            time: r.time,
            deadline: r.deadline,
            sort: (taskSort++).toDouble(),
          );
          if (t.status != TaskStatus.open) t.completedAt = nowMs();
          await tx.insert('tasks', t.toMap());
          tasks[r] = t;
          for (final (i, (title, done)) in r.checklist.indexed) {
            await tx.insert('checklist_items', ChecklistItem(taskId: t.id, title: title, done: done, sort: i.toDouble()).toMap());
          }
          for (final name in r.tags) {
            final tagId = tagIds[name.toLowerCase()] ??= await () async {
              final tag = Tag(title: name, sort: (tagSort++).toDouble());
              await tx.insert('tags', tag.toMap());
              return tag.id;
            }();
            await tx.insert('task_tags', {'task_id': t.id, 'tag_id': tagId}, conflictAlgorithm: ConflictAlgorithm.ignore);
          }
      }
    }
  });
  return rows.length;
}

/// «Экспорт шаблона в CSV»: проект с подпроектами, секциями и задачами (без удалённых, архивных и экземпляров повторов).
Future<String> exportProjectCsv(DatabaseExecutor db, String projectId) async {
  final out = <List<String>>[csvColumns];
  String pri(Map<String, Object?> t) => (t['pinned'] as int? ?? 0) == 1
      ? '0'
      : switch (t['priority']) { Priority.high => '1', Priority.low => '3', _ => '' };
  String st(Object? s) => switch (s) { 'cancelled' => 'x', 'done' => '—', _ => '' };
  Future<List<Map<String, Object?>>> tasksWhere(String where, List<Object?> args) => db.query('tasks',
      where: '$where AND deleted_at IS NULL AND archived_at IS NULL AND (series_id IS NULL OR is_template = 1)', whereArgs: args, orderBy: 'sort');

  Future<void> task(Map<String, Object?> t, String id) async {
    final date = [t['date'], t['time']].whereType<String>().join(' ');
    out.add([id, 'task', t['title'] as String, t['notes'] as String, pri(t), st(t['status']), date, t['deadline'] as String? ?? '']);
    var n = 0;
    for (final k in await tasksWhere('parent_id = ?', [t['id']])) {
      await task(k, '$id.${++n}');
    }
  }

  Future<void> project(String pid, String id) async {
    final p = (await db.query('projects', where: 'id = ?', whereArgs: [pid])).first;
    out.add([id, 'project', p['title'] as String, p['description'] as String, '', '', '', '']);
    var n = 0;
    for (final k in await db.query('projects', where: 'parent_id = ? AND deleted_at IS NULL AND archived_at IS NULL', whereArgs: [pid], orderBy: 'sort')) {
      await project(k['id'] as String, '$id.${++n}');
    }
    for (final t in await tasksWhere('project_id = ? AND section_id IS NULL AND parent_id IS NULL', [pid])) {
      await task(t, '$id.${++n}');
    }
    for (final s in await db.query('sections', where: 'project_id = ? AND deleted_at IS NULL', whereArgs: [pid], orderBy: 'sort')) {
      final sid = '$id.${++n}';
      out.add([sid, 'section', s['title'] as String, '', '', '', '', '']);
      var m = 0;
      for (final t in await tasksWhere('section_id = ? AND parent_id IS NULL', [s['id']])) {
        await task(t, '$sid.${++m}');
      }
    }
  }

  await project(projectId, '1');
  return toCsv(out);
}
