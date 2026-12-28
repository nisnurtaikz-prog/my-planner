import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/model.dart';
import 'package:my_planner/data/demo.dart';
import 'package:my_planner/data/repo.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  test('демо: разделы заполнены, напоминаний нет', () async {
    final dir = await Directory.systemTemp.createTemp('planner_demo');
    final repo = await Repo.open(p.join(dir.path, 'demo.db'), factory: databaseFactoryFfi);
    final today = LocalDate.today();
    await seedDemo(repo, today);
    final s = await repo.load();
    final live = s.tasks.where((t) => !t.isTemplate).toList();
    expect(live.where((t) => t.date == null && t.projectId == null && !t.someday), isNotEmpty, reason: 'Входящие');
    expect(live.where((t) => t.date == today), isNotEmpty, reason: 'Сегодня');
    expect(live.where((t) => t.date != null && t.date!.compareTo(today) < 0 && t.status == TaskStatus.open), isNotEmpty, reason: 'просрочено');
    expect(live.where((t) => t.date != null && t.date!.compareTo(today) > 0), isNotEmpty, reason: 'Планы');
    expect(live.where((t) => t.parentId != null), isNotEmpty, reason: 'подзадачи');
    expect(s.series, isNotEmpty);
    expect(s.projects.length, 3);
    expect(s.sections.length, 2);
    expect(s.habits.length, 2);
    expect(s.habitMarks.values.expand((m) => m.values), isNotEmpty);
    expect(s.checklist.values.expand((c) => c), isNotEmpty);
    expect(s.reminders.values.expand((r) => r), isEmpty);
    await repo.db.close();
    await dir.delete(recursive: true);
  });
}
