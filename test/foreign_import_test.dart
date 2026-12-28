import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/model.dart';
import 'package:my_planner/data/csv_io.dart';
import 'package:my_planner/data/foreign_import.dart';
import 'package:my_planner/data/repo.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

List<int> b(String s) => utf8.encode(s);
Map<String, ImportRow> byName(List<ImportRow> rows) => {for (final r in rows) r.name: r};

void main() {
  test('parseWhen: ISO, пояс, Notion, Evernote, точки', () {
    expect(parseWhen('2024-01-10'), (const LocalDate(2024, 1, 10), null));
    expect(parseWhen('2024-01-10 15:30'), (const LocalDate(2024, 1, 10), const LocalTime(15, 30)));
    final utc = DateTime.utc(2024, 1, 10, 9).toLocal();
    expect(parseWhen('2024-01-10T09:00:00+0000'), (LocalDate.fromDateTime(utc), LocalTime(utc.hour, utc.minute)));
    expect(parseWhen('20240110T090000Z'), parseWhen('2024-01-10T09:00:00Z'));
    expect(parseWhen('2024-01-10T14:00:00+05:00'), parseWhen('2024-01-10T09:00:00Z'));
    expect(parseWhen('January 10, 2024 9:05 PM (GMT+5)'), (const LocalDate(2024, 1, 10), const LocalTime(21, 5)));
    expect(parseWhen('Jan 10, 2024 → January 12, 2024'), (const LocalDate(2024, 1, 10), null));
    expect(parseWhen('10.01.2024'), (const LocalDate(2024, 1, 10), null));
    expect(parseWhen('every day'), isNull);
    expect(parseWhen('2024-02-30'), isNull);
  });

  test('Todoist: секции, отступы, приоритет, метки, комментарий, словесный срок', () {
    const csv = 'TYPE,CONTENT,DESCRIPTION,PRIORITY,INDENT,AUTHOR,RESPONSIBLE,DATE,DATE_LANG,TIMEZONE,DURATION,DURATION_UNIT,DEADLINE,DEADLINE_LANG\n'
        'task,Купить @дом молоко,жирное,1,1,,,2024-01-10,en,,,,,\n'
        'task,Пакет,,4,2,,,every day,en,,,,2024-01-20,en\n'
        'note,Не забыть,,,,,,,,,,,,\n'
        ',,,,,,,,,,,,,\n'
        'section,Работа,,,,,,,,,,,,\n'
        'task,Отчёт,,2,1,,,,,,,,,\n';
    final (fmt, rows) = parseImportFile(b(csv), 'Дом.csv');
    expect(fmt, 'Todoist');
    final m = byName(rows);
    expect(m['Дом']!.type, 'project');
    expect(m['Купить молоко']!.id, '1.1');
    expect(m['Купить молоко']!.tags, ['дом']);
    expect(m['Купить молоко']!.priority, 1);
    expect(m['Купить молоко']!.date, const LocalDate(2024, 1, 10));
    expect(m['Пакет']!.id, '1.1.1');
    expect(m['Пакет']!.priority, isNull);
    expect(m['Пакет']!.deadline, const LocalDate(2024, 1, 20));
    expect(m['Пакет']!.description, 'Срок: every day\nНе забыть');
    expect(m['Работа']!.type, 'section');
    expect(m['Отчёт']!.id, '${m['Работа']!.id}.1');
  });

  test('TickTick: шапка, папка/список/колонка, Inbox, подзадача раньше родителя, чек-лист, статус', () {
    const csv = '"Date: 2024-01-10+0000"\n"Version: 7.1"\n"Status: \n0 Normal\n1 Completed\n2 Archived"\n'
        '"Folder Name","List Name","Title","Kind","Tags","Content","Is Check list","Start Date","Due Date","Reminder","Repeat",'
        '"Priority","Status","Created Time","Completed Time","Order","Timezone","Is All Day","Is Floating","Column Name",'
        '"Column Order","View Mode","taskId","parentId"\n'
        '"Работа","Проект","Под","TEXT","","","N","","","","","0","0","","","","","","","Колонка","","","t2","t1"\n'
        '"Работа","Проект","Главная","CHECKLIST","a, #b","описание\n▫раз\n▪два","Y","2024-01-10T00:00:00+0000","","","",'
        '"5","2","","","","","true","","Колонка","","","t1",""\n'
        '"","Inbox","Входящая","TEXT","","","N","","","","","1","-1","","","","","","","","","","t3",""\n';
    final (fmt, rows) = parseImportFile(b(csv), 'backup.csv');
    expect(fmt, 'TickTick');
    final m = byName(rows);
    expect(m['Работа']!.type, 'project');
    expect(m['Проект']!.id, '${m['Работа']!.id}.1');
    expect(m['Колонка']!.type, 'section');
    final main = m['Главная']!;
    expect(main.id.startsWith('${m['Колонка']!.id}.'), isTrue);
    expect(main.checklist, [('раз', false), ('два', true)]);
    expect(main.description, 'описание');
    expect(main.tags, ['a', 'b']);
    expect((main.priority, main.status, main.time), (1, '—', null));
    expect(m['Под']!.id.startsWith('${main.id}.'), isTrue);
    expect(m['Входящая']!.id, isNot(contains('.')));
    expect((m['Входящая']!.priority, m['Входящая']!.status), (3, 'x'));
  });

  test('OmniFocus: вложенные Task ID, флаг, выполнена, дедлайн, теги', () {
    const csv = 'Task ID,Type,Name,Status,Project,Context,Start Date,Due Date,Completion Date,Duration,Flagged,Notes,Tags\n'
        '1,Project,Сад,active,,,,,,,0,,\n'
        '1.1,Action,Полить,active,Сад,Дом,2024-01-10 08:00:00,2024-01-11,,,1,водой,Утро\n'
        '1.1.1,Action,Шланг,completed,Сад,,,,2024-01-09,,0,,\n'
        '2,Action,Входящее,dropped,,,,,,,0,,\n';
    final (fmt, rows) = parseImportFile(b(csv), 'of.csv');
    expect(fmt, 'OmniFocus');
    final m = byName(rows);
    expect(m['Сад']!.type, 'project');
    final w = m['Полить']!;
    expect((w.id, w.priority, w.date, w.time, w.deadline, w.description),
        ('1.1', 1, const LocalDate(2024, 1, 10), const LocalTime(8, 0), const LocalDate(2024, 1, 11), 'водой'));
    expect(w.tags, ['Дом', 'Утро']);
    expect((m['Шланг']!.id, m['Шланг']!.status), ('1.1.1', '—'));
    expect((m['Входящее']!.id, m['Входящее']!.status), ('2', 'x'));
  });

  test('Notion в ZIP: берём _all.csv, имя без хеша, статус, дата, прочие столбцы в заметку', () {
    const all = 'Name,Status,Due Date,Tags,Priority,Assignee\nЗадача 1,Done,"January 10, 2024",x,High,Аня\nЗадача 2,Not started,,,Low,\n';
    final zip = Archive()
      ..addFile(ArchiveFile.bytes('Tasks 0123456789abcdef0123456789abcdef.csv', b('Name\nтолько вид\n')))
      ..addFile(ArchiveFile.bytes('Tasks 0123456789abcdef0123456789abcdef_all.csv', b(all)))
      ..addFile(ArchiveFile.bytes('Tasks/Задача 1.md', b('# x')));
    final (fmt, rows) = parseImportFile(ZipEncoder().encode(zip), 'export.zip');
    expect(fmt, 'таблица');
    final m = byName(rows);
    expect(m.keys, ['Tasks', 'Задача 1', 'Задача 2']);
    final t = m['Задача 1']!;
    expect((t.status, t.date, t.priority, t.description), ('—', const LocalDate(2024, 1, 10), 1, 'Assignee: Аня'));
    expect(t.tags, ['x']);
    expect((m['Задача 2']!.status, m['Задача 2']!.priority), ('', 3));
  });

  test('Evernote: текст, чек-лист, теги, напоминание, сущности', () {
    const enex = '<?xml version="1.0" encoding="UTF-8"?>\n<en-export><note><title>Покупки &amp; дела</title>'
        '<content><![CDATA[<?xml version="1.0"?><!DOCTYPE en-note SYSTEM "x"><en-note><div>Список:</div>'
        '<div><en-todo checked="true"/>хлеб</div><div><en-todo/>сыр &lt;твёрдый&gt;</div></en-note>]]></content>'
        '<created>20240101T120000Z</created><tag>дом</tag><tag>еда</tag>'
        '<note-attributes><reminder-time>20240110T090000Z</reminder-time></note-attributes></note></en-export>';
    final (fmt, rows) = parseImportFile(b(enex), 'Мой блокнот.enex');
    expect(fmt, 'Evernote');
    final t = byName(rows)['Покупки & дела']!;
    expect(rows.first.name, 'Мой блокнот');
    expect(t.description, 'Список:');
    expect(t.checklist, [('хлеб', true), ('сыр <твёрдый>', false)]);
    expect(t.tags, ['дом', 'еда']);
    expect((t.date, t.time), parseWhen('20240110T090000Z'));
  });

  test('свой формат CSV — строгая проверка как раньше', () {
    final (fmt, rows) = parseImportFile(b('Id,Type,Name\n1,project,P\n1.1,task,T\n'), 'x.csv');
    expect((fmt, rows.length), ('CSV', 2));
    expect(() => parseImportFile(b('Id,Name\nbad,T\n'), 'x.csv'), throwsA(isA<CsvError>()));
    expect(() => parseImportFile([0xff, 0xfe, 0x41], 'x.csv'), throwsA(isA<CsvError>()));
  });

  group('запись в базу', () {
    sqfliteFfiInit();
    late Directory dir;
    late Repo repo;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('foreign_test');
      repo = await Repo.open(p.join(dir.path, 'db.sqlite'), factory: databaseFactoryFfi);
    });
    tearDown(() async {
      await repo.db.close();
      await dir.delete(recursive: true);
    });

    test('чек-лист и теги сохраняются, существующий тег переиспользуется', () async {
      await repo.saveTag(Tag(title: 'Дом'));
      const enex = '<en-export><note><title>N</title><content><![CDATA[<en-note><div><en-todo checked="true"/>a</div></en-note>]]>'
          '</content><tag>дом</tag><tag>новый</tag></note></en-export>';
      final (_, n) = await importFile(repo, b(enex), 'B.enex', today: const LocalDate(2026, 12, 10));
      expect(n, 2);
      final s = await repo.load();
      final t = s.tasks.single;
      expect(s.projects.single.title, 'B');
      expect(t.projectId, s.projects.single.id);
      final items = await repo.db.query('checklist_items', where: 'task_id = ?', whereArgs: [t.id]);
      expect([for (final i in items) (i['title'], i['done'])], [('a', 1)]);
      final tags = await repo.db.rawQuery('SELECT g.title FROM task_tags tt JOIN tags g ON g.id = tt.tag_id WHERE tt.task_id = ? ORDER BY g.title', [t.id]);
      expect([for (final g in tags) g['title']], ['Дом', 'новый']);
      expect((await repo.db.query('tags')).length, 2);
    });
  });
}
