import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/model.dart';
import 'package:my_planner/data/csv_io.dart';
import 'package:my_planner/data/repo.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  late Directory dir;
  late Repo repo;
  final today = LocalDate(2026, 12, 10);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('csv_test');
    repo = await Repo.open(p.join(dir.path, 'db.sqlite'), factory: databaseFactoryFfi);
  });
  tearDown(() async {
    await repo.db.close();
    await dir.delete(recursive: true);
  });

  test('parseCsv: кавычки, "" и перевод строки в ячейке, CRLF', () {
    expect(parseCsv('a,"b,""c""\nd"\r\n\r\nx,y'), [
      ['a', 'b,"c"\nd'],
      ['x', 'y'],
    ]);
    final rows = [['1', 'a,"b"', 'с\nтекстом']];
    expect(parseCsv(toCsv(rows)), rows);
  });

  test('импорт: иерархия, типы, приоритет, статус, даты', () async {
    const csv = '﻿Id,Type,Name,Description,Priority,Status,Date,Deadline\n'
        '1,project,Ремонт,Описание,,,,\n'
        '1.1,section,Кухня,,,,,\n'
        '1.1.1,task,Плитка,"купить, уложить",1,,2026-12-31 18:30,2027-01-10\n'
        '1.1.1.1,task,Клей,,0,—,,\n'
        '1.2,project,Ванная,,,,,\n'
        '1.2.1,,Смеситель,,3,x,,\n'
        '1.3,task,Замер,,,.,,\n'
        '2,section,Без родителя,,,,,\n'
        '1.1.2,section,Секция в секции,,,,,\n';
    expect(await importCsv(repo, utf8.encode(csv), today: today), 9);
    final s = await repo.load();
    final remont = s.projects.firstWhere((x) => x.title == 'Ремонт');
    expect(remont.description, 'Описание');
    expect(s.projects.firstWhere((x) => x.title == 'Ванная').parentId, remont.id);
    expect(s.projects.where((x) => x.title == 'Без родителя'), hasLength(1), reason: 'секция без проекта → проект');
    final kitchen = s.sections.single;
    expect((kitchen.title, kitchen.projectId), ('Кухня', remont.id));
    Task t(String n) => s.tasks.firstWhere((x) => x.title == n);
    expect(t('Плитка').notes, 'купить, уложить');
    expect((t('Плитка').sectionId, t('Плитка').projectId, t('Плитка').priority), (kitchen.id, remont.id, Priority.high));
    expect((t('Плитка').date, t('Плитка').time, t('Плитка').deadline), (LocalDate(2026, 12, 31), const LocalTime(18, 30), LocalDate(2027, 1, 10)));
    expect((t('Клей').parentId, t('Клей').pinned, t('Клей').status), (t('Плитка').id, true, TaskStatus.done));
    expect((t('Смеситель').priority, t('Смеситель').status), (Priority.low, TaskStatus.cancelled));
    expect(t('Замер').date, today);
    expect(t('Секция в секции').sectionId, kitchen.id, reason: 'секция в секции → задача');
  });

  test('импорт без Id — плоский список во «Входящие»; «;» вместо запятой', () async {
    await importCsv(repo, utf8.encode('Name;Priority\nA;1\nB;\n'), today: today);
    final ts = (await repo.load()).tasks.toList()..sort((a, b) => a.sort.compareTo(b.sort));
    expect([for (final x in ts) (x.title, x.projectId, x.parentId)], [('A', null, null), ('B', null, null)]);
  });

  test('ошибка в строке — ничего не импортируется', () async {
    for (final bad in ['Title\nA\n', 'Name,Date\nA,2026-12-01\nB,31.12.2026\n', 'Id,Name\n1,A\n1,B\n', 'Name,Type\nA,folder\n']) {
      await expectLater(importCsv(repo, utf8.encode(bad), today: today), throwsA(isA<CsvError>()), reason: bad);
    }
    await expectLater(importCsv(repo, latin1.encode('Name\nÄ\n'), today: today), throwsA(isA<CsvError>()));
    expect((await repo.load()).tasks, isEmpty);
  });

  test('экспорт проекта → импорт даёт ту же структуру', () async {
    const csv = 'Id,Type,Name,Description,Priority,Status,Date,Deadline\n'
        '1,project,P,d,,,,\n'
        '1.1,project,Sub,,,,,\n'
        '1.1.1,task,S1,,,,,\n'
        '1.2,task,T,"n, ""q""",0,,2026-12-31 09:05,2027-01-01\n'
        '1.2.1,task,T1,,3,x,,\n'
        '1.3,section,Sec,,,,,\n'
        '1.3.1,task,X,,1,—,2026-12-20,\n';
    await importCsv(repo, utf8.encode(csv), today: today);
    final pid = (await repo.load()).projects.firstWhere((x) => x.title == 'P').id;
    expect(await exportProjectCsv(repo.db, pid), csv.trim().replaceAll('\n', '\r\n'));
  });
}
