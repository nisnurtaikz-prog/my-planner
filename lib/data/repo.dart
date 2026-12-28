import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../core/cal_sync.dart' show CalLink;
import '../core/dates.dart';
import '../core/i18n.dart';
import '../core/model.dart';
import '../core/recurrence.dart';
import '../core/store.dart';
import 'schema.dart';

class CycleError implements Exception {
  final String message;
  CycleError(this.message);
  @override
  String toString() => message;
}

class AttachError implements Exception {
  final String message;
  AttachError(this.message);
  @override
  String toString() => message;
}

/// Wiki prikreplenie-faylov: не более 20 файлов на задачу.
const maxAttachments = 20;

/// Режим архивации выполненных (wiki: arkhivirovanie).
enum ArchiveMode { immediate, daily, manual }

class Repo {
  final Database db;
  Repo(this.db);

  static Future<Repo> open(String path, {DatabaseFactory? factory}) async {
    final f = factory ?? databaseFactory;
    final db = await f.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: migrations.length,
        onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
        onCreate: (db, v) => _migrate(db, 0, v),
        onUpgrade: _migrate,
      ),
    );
    return Repo(db);
  }

  static Future<void> _migrate(Database db, int from, int to) async {
    // Каждая версия — в одной транзакции sqflite (onCreate/onUpgrade уже в транзакции).
    for (var v = from; v < to; v++) {
      for (final sql in migrations[v]) {
        await db.execute(sql);
      }
    }
  }

  Future<int> get schemaVersion async => (await db.rawQuery('PRAGMA user_version')).first.values.first as int;

  // ---------------- чтение ----------------

  Future<Store> load() async {
    final tasks = (await db.query('tasks')).map(Task.fromMap).toList();
    final projects = (await db.query('projects')).map(Project.fromMap).toList();
    final sections = (await db.query('sections', where: 'deleted_at IS NULL', orderBy: 'sort')).map(Section.fromMap).toList();
    final tags = (await db.query('tags', orderBy: 'sort, title')).map(Tag.fromMap).toList();
    final taskTags = <String, List<String>>{};
    for (final r in await db.query('task_tags')) {
      (taskTags[r['task_id'] as String] ??= []).add(r['tag_id'] as String);
    }
    final checklist = <String, List<ChecklistItem>>{};
    for (final r in await db.query('checklist_items', orderBy: 'sort')) {
      final c = ChecklistItem.fromMap(r);
      (checklist[c.taskId] ??= []).add(c);
    }
    final reminders = <String, List<Reminder>>{};
    for (final r in await db.query('reminders', orderBy: 'offset_min')) {
      final x = Reminder.fromMap(r);
      (reminders[x.taskId] ??= []).add(x);
    }
    final series = {for (final r in await db.query('series')) r['id'] as String: Series.fromMap(r)};
    final habits = (await db.query('habits', orderBy: 'sort')).map(Habit.fromMap).toList();
    final marks = <String, Map<LocalDate, int>>{};
    for (final r in await db.query('habit_marks')) {
      (marks[r['habit_id'] as String] ??= {})[LocalDate.parse(r['date'] as String)] = r['state'] as int;
    }
    final att = <String, List<Attachment>>{};
    for (final r in await db.query('attachments', orderBy: 'created_at')) {
      final a = Attachment.fromMap(r);
      (att[a.taskId] ??= []).add(a);
    }
    final fav = {
      for (final r in await db.query('favorites', orderBy: 'sort')) '${r['entity_type']}:${r['entity_id']}': r['id'] as String
    };
    final saved = {
      for (final r in await db.query('saved_filters')) r['id'] as String: (title: r['title'] as String, query: r['query'] as String)
    };
    final settings = {for (final r in await db.query('settings')) r['k'] as String: r['v'] as String};
    lang = settings['lang'] ?? 'ru'; // здесь, а не в UI: виджеты и напоминания обновляются и в фоне, без экранов
    final columns = <String, List<BoardColumn>>{};
    for (final r in await db.query('board_columns', orderBy: 'sort')) {
      final c = BoardColumn.fromMap(r);
      (columns[c.board] ??= []).add(c);
    }
    final cards = <String, Map<String, String>>{};
    for (final r in await db.query('board_cards')) {
      (cards[r['board'] as String] ??= {})[r['task_id'] as String] = r['column_id'] as String;
    }
    return Store(
      tasks: tasks,
      projects: projects,
      sections: sections,
      tags: tags,
      taskTags: taskTags,
      checklist: checklist,
      reminders: reminders,
      series: series,
      habits: habits,
      habitMarks: marks,
      attachments: att,
      favorites: fav,
      savedFilters: saved,
      settings: settings,
      columns: columns,
      cards: cards,
    );
  }

  // ---------------- настройки ----------------

  /// «Забыл пароль»: все данные пользователя, как после установки. Запланированные уведомления снимет сверка.
  Future<void> wipe() => db.transaction((tx) async {
        await tx.execute('PRAGMA defer_foreign_keys = ON');
        for (final t in backupTables.reversed) {
          await tx.delete(t);
        }
        await tx.delete('cal_links');
      });

  Future<void> setSetting(String k, String v) =>
      db.insert('settings', {'k': k, 'v': v}, conflictAlgorithm: ConflictAlgorithm.replace);

  // ---------------- задачи ----------------

  Future<double> _nextSort(DatabaseExecutor ex) async {
    final r = await ex.rawQuery('SELECT MAX(sort) AS m FROM tasks');
    return ((r.first['m'] as num?) ?? 0).toDouble() + 1;
  }

  /// Создание/обновление задачи со связанными данными одной транзакцией.
  /// null в списке = не трогать.
  Future<Task> saveTask(Task t,
      {List<String>? tagIds, List<Reminder>? reminders, List<ChecklistItem>? checklist, bool markDetached = true}) {
    return db.transaction((tx) async {
      if (t.parentId != null) {
        final store = await _parentChain(tx, t.parentId!);
        if (store.contains(t.id)) throw CycleError('Задача не может быть вложена сама в себя');
      }
      final existing = await tx.query('tasks', columns: ['id'], where: 'id = ?', whereArgs: [t.id]);
      t.updatedAt = nowMs();
      if (existing.isEmpty) {
        if (t.sort == 0) t.sort = await _nextSort(tx);
        await tx.insert('tasks', t.toMap());
      } else {
        if (t.isInstance && markDetached) t.detached = true;
        await tx.update('tasks', t.toMap(), where: 'id = ?', whereArgs: [t.id]);
      }
      await _writeRelations(tx, t.id, tagIds: tagIds, reminders: reminders, checklist: checklist);
      // Q12: без времени напоминания по началу не живут; «Отменить» в UI пересохраняет прежний список.
      if (t.time == null) await tx.delete('reminders', where: "task_id = ? AND anchor = 'start'", whereArgs: [t.id]);
      // Вложенные задачи живут в проекте родителя.
      await _syncChildrenProject(tx, t);
      if (t.isTemplate && t.seriesId != null) await _propagateTemplate(tx, t);
      return t;
    });
  }

  /// Сохранить строку по id. Не INSERT OR REPLACE: REPLACE — это DELETE+INSERT, и внешние ключи
  /// (ON DELETE CASCADE / SET NULL) стирают отметки привычки, теги задач, привязку задач к проекту.
  static Future<void> _upsert(DatabaseExecutor ex, String table, Map<String, Object?> row) async {
    if (await ex.update(table, row, where: 'id = ?', whereArgs: [row['id']]) == 0) await ex.insert(table, row);
  }

  Future<Set<String>> _parentChain(DatabaseExecutor ex, String start) async {
    final seen = <String>{};
    String? cur = start;
    while (cur != null && seen.add(cur)) {
      final r = await ex.query('tasks', columns: ['parent_id'], where: 'id = ?', whereArgs: [cur]);
      cur = r.isEmpty ? null : r.first['parent_id'] as String?;
    }
    return seen;
  }

  Future<void> _syncChildrenProject(DatabaseExecutor ex, Task parent) async {
    final kids = await ex.query('tasks', columns: ['id', 'project_id'], where: 'parent_id = ?', whereArgs: [parent.id]);
    for (final k in kids) {
      if (k['project_id'] != parent.projectId) {
        await ex.update('tasks', {'project_id': parent.projectId, 'updated_at': nowMs()},
            where: 'id = ?', whereArgs: [k['id']]);
      }
      await _syncChildrenProject(ex, Task(id: k['id'] as String, projectId: parent.projectId));
    }
  }

  Future<void> _writeRelations(DatabaseExecutor ex, String taskId,
      {List<String>? tagIds, List<Reminder>? reminders, List<ChecklistItem>? checklist}) async {
    if (tagIds != null) {
      await ex.delete('task_tags', where: 'task_id = ?', whereArgs: [taskId]);
      for (final id in tagIds.toSet()) {
        await ex.insert('task_tags', {'task_id': taskId, 'tag_id': id});
      }
    }
    if (reminders != null) {
      await ex.delete('reminders', where: 'task_id = ?', whereArgs: [taskId]);
      for (final r in reminders.take(5)) {
        r.taskId = taskId;
        await ex.insert('reminders', r.toMap(), conflictAlgorithm: ConflictAlgorithm.replace);
      }
    }
    if (checklist != null) {
      await ex.delete('checklist_items', where: 'task_id = ?', whereArgs: [taskId]);
      for (var i = 0; i < checklist.length; i++) {
        final c = checklist[i]
          ..taskId = taskId
          ..sort = i.toDouble();
        await ex.insert('checklist_items', c.toMap(), conflictAlgorithm: ConflictAlgorithm.replace);
      }
    }
  }

  /// Выполнить / снять выполнение. Учитывает серии «после завершения» и режим архива.
  Future<void> setDone(String id, bool done, {required LocalDate today, ArchiveMode archive = ArchiveMode.manual}) {
    return db.transaction((tx) async {
      final row = await tx.query('tasks', where: 'id = ?', whereArgs: [id]);
      if (row.isEmpty) return;
      final t = Task.fromMap(row.first);
      final now = nowMs();
      t.status = done ? TaskStatus.done : TaskStatus.open;
      t.doneToday = false;
      t.doneTodayExpired = false;
      t.completedAt = done ? now : null;
      if (done && archive == ArchiveMode.immediate) t.archivedAt = now;
      if (!done) t.archivedAt = null; // снятие отметки возвращает задачу из архива (wiki: arkhivirovanie)
      t.updatedAt = now;
      await tx.update('tasks', t.toMap(), where: 'id = ?', whereArgs: [id]);
      if (t.seriesId != null) {
        final s = await tx.query('series', where: 'id = ?', whereArgs: [t.seriesId]);
        if (s.isNotEmpty) {
          final series = Series.fromMap(s.first);
          final rule = series.rule;
          if (rule.afterCompletion && done) {
            final made = Sqflite.firstIntValue(await tx.rawQuery(
                'SELECT COUNT(*) FROM tasks WHERE series_id = ? AND is_template = 0', [series.id]))!;
            final next = nextAfterCompletion(rule, today);
            final exhausted = rule.endType == EndType.count && made >= (rule.count ?? 1);
            if (next != null && !exhausted) await _insertInstance(tx, series, next);
          } else if (rule.afterCompletion) {
            // Отметку сняли — экземпляр, созданный выполнением, больше не нужен (иначе два открытых).
            await tx.delete('tasks',
                where: "series_id = ? AND is_template = 0 AND detached = 0 AND status = 'open' AND id != ? AND date > ?",
                whereArgs: [series.id, t.id, (t.date ?? today).toString()]);
          }
        }
      }
    });
  }

  Future<void> setCancelled(String id, bool cancelled) => db.update(
      'tasks', {'status': cancelled ? 'cancelled' : 'open', 'done_today': 0, 'updated_at': nowMs()},
      where: 'id = ?', whereArgs: [id]);

  /// «Завершить на сегодня»: звёздочка в чекбоксе, завтра снова активна.
  /// wiki zavershit-zadachu: в режиме «Сразу же» дата сразу ставится на следующий день.
  Future<void> setDoneToday(String id, bool v, {required LocalDate today, ArchiveMode archive = ArchiveMode.manual}) =>
      db.update(
          'tasks',
          v && archive == ArchiveMode.immediate
              ? {'done_today': 0, 'date': today.addDays(1).toString(), 'updated_at': nowMs()}
              : {'done_today': v ? 1 : 0, 'updated_at': nowMs()},
          where: 'id = ?',
          whereArgs: [id]);

  /// Архивация «завершённых на сегодня» не архивирует их, а переносит дату (wiki zavershit-zadachu):
  /// завершена сегодня → завтра; день уже прошёл (режим «Вручную») → сегодня.
  Future<void> _archiveDoneToday(DatabaseExecutor ex, LocalDate today, {String? projectId, List<String>? ids}) async {
    final scope = projectId != null ? ' AND project_id = ?' : (ids != null ? ' AND id IN (${List.filled(ids.length, '?').join(',')})' : '');
    final args = projectId != null ? [projectId] : (ids ?? const []);
    final now = nowMs();
    await ex.update('tasks', {'done_today': 0, 'date': today.addDays(1).toString(), 'updated_at': now},
        where: 'done_today = 1 AND deleted_at IS NULL$scope', whereArgs: args);
    await ex.update('tasks', {'done_today': 0, 'date': today.toString(), 'updated_at': now},
        where: 'done_today = 2 AND deleted_at IS NULL$scope', whereArgs: args);
  }

  /// Мягкое удаление вместе с потомками (в корзину). Возвращает id всех затронутых.
  Future<List<String>> softDelete(List<String> ids) => db.transaction((tx) async {
        final all = <String>{};
        for (final id in ids) {
          all.add(id);
          all.addAll(await _descendantIds(tx, id));
        }
        final now = nowMs();
        for (final id in all) {
          await tx.update('tasks', {'deleted_at': now, 'updated_at': now}, where: 'id = ? AND deleted_at IS NULL', whereArgs: [id]);
        }
        return all.toList();
      });

  Future<void> restore(List<String> ids) => db.transaction((tx) async {
        for (final id in ids) {
          final all = [id, ...await _descendantIds(tx, id)];
          for (final x in all) {
            await tx.update('tasks', {'deleted_at': null, 'updated_at': nowMs()}, where: 'id = ?', whereArgs: [x]);
          }
          // Если проект удалён/исчез — восстанавливаем во «Входящие»/«Без проекта».
          final r = await tx.rawQuery(
              'SELECT t.project_id, p.deleted_at FROM tasks t LEFT JOIN projects p ON p.id = t.project_id WHERE t.id = ?', [id]);
          if (r.isNotEmpty && r.first['project_id'] != null && r.first['deleted_at'] != null) {
            await tx.update('tasks', {'project_id': null, 'section_id': null}, where: 'id = ?', whereArgs: [id]);
          }
          // wiki: восстановили подзадачу раньше родителя — связь рвётся, иначе её не будет видно.
          await tx.rawUpdate(
              'UPDATE tasks SET parent_id = NULL WHERE id = ? AND parent_id IN (SELECT id FROM tasks WHERE deleted_at IS NOT NULL)', [id]);
          // Секция удалена — задача возвращается в проект без секции, иначе её не будет видно.
          await tx.rawUpdate(
              'UPDATE tasks SET section_id = NULL WHERE id = ? AND section_id IN (SELECT id FROM sections WHERE deleted_at IS NOT NULL)', [id]);
        }
      });

  /// Удалить навсегда. Повторной генерации удалённого экземпляра не будет: серия досоздаёт только даты
  /// после generated_until (надгробие нужно лишь пока экземпляр в корзине — при смене правила).
  Future<void> purge(List<String> ids) => db.transaction((tx) async {
        for (final id in ids) {
          await tx.delete('tasks', where: 'id = ?', whereArgs: [id]);
        }
      });

  Future<void> emptyTrash() => db.transaction((tx) async {
        await tx.delete('tasks', where: 'deleted_at IS NOT NULL');
        await tx.delete('projects', where: 'deleted_at IS NOT NULL');
        await tx.delete('sections', where: 'deleted_at IS NOT NULL');
        // Осиротевшие серии. series_id задач — ON DELETE CASCADE: сначала отвязываем выжившие экземпляры
        // (например, восстановленный из корзины), иначе удаление серии сотрёт и их.
        const orphans = 'SELECT id FROM series WHERE template_id NOT IN (SELECT id FROM tasks)';
        await tx.update('tasks', {'series_id': null, 'updated_at': nowMs()}, where: 'series_id IN ($orphans)');
        await tx.delete('series', where: 'id IN ($orphans)');
      });

  Future<void> setArchived(List<String> ids, bool archived, {required LocalDate today}) => db.transaction((tx) async {
        final now = nowMs();
        if (archived && ids.isNotEmpty) {
          final r = await tx.query('tasks', columns: ['id'],
              where: 'done_today IN (1,2) AND id IN (${List.filled(ids.length, '?').join(',')})', whereArgs: ids);
          final dt = [for (final x in r) x['id'] as String];
          if (dt.isNotEmpty) await _archiveDoneToday(tx, today, ids: dt);
          ids = [for (final id in ids) if (!dt.contains(id)) id];
        }
        for (final id in ids) {
          for (final x in [id, ...await _descendantIds(tx, id)]) {
            await tx.update('tasks', {'archived_at': archived ? now : null, 'updated_at': now}, where: 'id = ?', whereArgs: [x]);
          }
        }
      });

  /// Архивировать все выполненные/отменённые (жест «потянуть вниз», пункт меню).
  Future<int> archiveCompleted({required LocalDate today, String? projectId}) => db.transaction((tx) async {
        await _archiveDoneToday(tx, today, projectId: projectId);
        return tx.update('tasks', {'archived_at': nowMs()},
            where: "archived_at IS NULL AND deleted_at IS NULL AND status IN ('done','cancelled')${projectId != null ? ' AND project_id = ?' : ''}",
            whereArgs: projectId != null ? [projectId] : null);
      });

  Future<List<String>> _descendantIds(DatabaseExecutor ex, String id) async {
    final out = <String>[];
    final queue = [id];
    while (queue.isNotEmpty) {
      final cur = queue.removeLast();
      for (final r in await ex.query('tasks', columns: ['id'], where: 'parent_id = ?', whereArgs: [cur])) {
        final k = r['id'] as String;
        if (!out.contains(k)) {
          out.add(k);
          queue.add(k);
        }
      }
    }
    return out;
  }

  /// Перемещение задачи (с потомками) в проект/секцию/под родителя. Циклы запрещены.
  Future<void> moveTask(String id, {String? projectId, String? sectionId, String? parentId, bool setParent = false}) =>
      db.transaction((tx) async {
        if (setParent && parentId != null) {
          if (parentId == id || (await _descendantIds(tx, id)).contains(parentId)) {
            throw CycleError('Нельзя вложить задачу в её же подзадачу');
          }
          final p = await tx.query('tasks', columns: ['project_id'], where: 'id = ?', whereArgs: [parentId]);
          if (p.isNotEmpty) projectId = p.first['project_id'] as String?;
        }
        final vals = <String, Object?>{'project_id': projectId, 'section_id': sectionId, 'updated_at': nowMs()};
        if (setParent) vals['parent_id'] = parentId;
        await tx.update('tasks', vals, where: 'id = ?', whereArgs: [id]);
        for (final k in await _descendantIds(tx, id)) {
          await tx.update('tasks', {'project_id': projectId, 'updated_at': nowMs()}, where: 'id = ?', whereArgs: [k]);
        }
      });

  Future<void> reorder(List<String> idsInOrder) => db.transaction((tx) async {
        for (var i = 0; i < idsInOrder.length; i++) {
          await tx.update('tasks', {'sort': i.toDouble()}, where: 'id = ?', whereArgs: [idsInOrder[i]]);
        }
      });

  /// Копия задачи с подзадачами, чек-листом, тегами, напоминаниями и местом.
  Future<String> duplicate(String id, {String? newParentId, bool keepParent = true}) => db.transaction((tx) async {
        Future<String> copy(String srcId, String? parent) async {
          final r = await tx.query('tasks', where: 'id = ?', whereArgs: [srcId]);
          final t = Task.fromMap(r.first);
          final n = t.copy()
            ..id = newId()
            ..parentId = parent
            ..seriesId = null
            ..occurrenceDate = null
            ..isTemplate = false
            ..detached = false
            ..status = TaskStatus.open
            ..completedAt = null
            ..archivedAt = null
            ..createdAt = nowMs()
            ..sort = t.sort + 0.5;
          await tx.insert('tasks', n.toMap());
          final tags = (await tx.query('task_tags', where: 'task_id = ?', whereArgs: [srcId])).map((e) => e['tag_id'] as String).toList();
          final rem = (await tx.query('reminders', where: 'task_id = ?', whereArgs: [srcId])).map((e) => Reminder.fromMap(e)..id = newId()).toList();
          final cl = (await tx.query('checklist_items', where: 'task_id = ?', whereArgs: [srcId]))
              .map((e) => ChecklistItem.fromMap(e)..id = newId())
              .toList();
          await _writeRelations(tx, n.id, tagIds: tags, reminders: rem, checklist: cl);
          for (final g in await tx.query('geo_reminders', where: 'task_id = ?', whereArgs: [srcId])) {
            await tx.insert('geo_reminders', {...g, 'task_id': n.id});
          }
          // Файл не дублируется — копия ссылается на тот же (wiki prikreplenie-faylov).
          for (final a in await tx.query('attachments', where: 'task_id = ?', whereArgs: [srcId])) {
            await tx.insert('attachments', {...a, 'id': newId(), 'task_id': n.id});
          }
          for (final k in await tx.query('tasks', columns: ['id'], where: 'parent_id = ? AND deleted_at IS NULL', whereArgs: [srcId])) {
            await copy(k['id'] as String, n.id);
          }
          return n.id;
        }

        final src = await tx.query('tasks', columns: ['parent_id'], where: 'id = ?', whereArgs: [id]);
        return copy(id, keepParent ? src.first['parent_id'] as String? : newParentId);
      });

  /// «Вставить» (wiki copy-paste): копии задач в проект/секцию. Повтор не переносится — копия разовая.
  /// Задача, чей предок тоже в списке, копируется вместе с ним, а не второй раз.
  Future<List<String>> pasteTasks(List<String> ids, {String? projectId, String? sectionId}) async {
    final set = ids.toSet();
    final out = <String>[];
    for (final id in ids) {
      final r = await db.query('tasks', columns: ['parent_id'], where: 'id = ? AND deleted_at IS NULL', whereArgs: [id]);
      if (r.isEmpty) continue; // удалена после копирования
      var p = r.first['parent_id'] as String?;
      var nested = false;
      while (p != null && !nested) {
        nested = set.contains(p);
        p = (await db.query('tasks', columns: ['parent_id'], where: 'id = ?', whereArgs: [p])).firstOrNull?['parent_id'] as String?;
      }
      if (nested) continue;
      final n = await duplicate(id, keepParent: false);
      await moveTask(n, projectId: projectId, sectionId: sectionId);
      out.add(n);
    }
    return out;
  }

  /// Задачи секции верхнего уровня для копирования: без экземпляров повторов (шаблон даст одну разовую копию).
  Future<List<String>> _sectionTaskIds(DatabaseExecutor ex, String sectionId) async => [
        for (final r in await ex.query('tasks',
            columns: ['id'],
            where: 'section_id = ? AND parent_id IS NULL AND deleted_at IS NULL AND archived_at IS NULL AND (series_id IS NULL OR is_template = 1)',
            whereArgs: [sectionId],
            orderBy: 'sort'))
          r['id'] as String
      ];

  /// Вставить скопированную секцию в проект: новая секция в конце и копии её задач.
  Future<String> pasteSection(String sectionId, String projectId) async {
    final src = Section.fromMap((await db.query('sections', where: 'id = ?', whereArgs: [sectionId])).first);
    final m = (await db.rawQuery('SELECT MAX(sort) AS m FROM sections WHERE project_id = ?', [projectId])).first['m'] as num?;
    final s = Section(projectId: projectId, title: src.title, sort: (m ?? -1) + 1.0);
    await saveSection(s);
    await pasteTasks(await _sectionTaskIds(db, sectionId), projectId: projectId, sectionId: s.id);
    return s.id;
  }

  /// «Конвертировать в проект» (wiki shablony-proektov): секция → проект верхнего уровня с её задачами.
  Future<String> sectionToProject(String sectionId) async {
    final src = Section.fromMap((await db.query('sections', where: 'id = ?', whereArgs: [sectionId])).first);
    final p = Project(title: src.title);
    await saveProject(p);
    for (final r in await db.query('tasks', columns: ['id'], where: 'section_id = ? AND parent_id IS NULL', whereArgs: [sectionId])) {
      await moveTask(r['id'] as String, projectId: p.id);
    }
    // Подзадачи с отметкой секции (если есть) — тоже в новый проект, без секции.
    await db.update('tasks', {'section_id': null, 'project_id': p.id}, where: 'section_id = ?', whereArgs: [sectionId]);
    await db.delete('sections', where: 'id = ?', whereArgs: [sectionId]);
    return p.id;
  }

  // ---------------- серии повторов ----------------

  /// Назначить/изменить повтор. Задача становится шаблоном, экземпляры генерируются.
  Future<void> setRepeat(String taskId, RecurrenceRule rule, {required LocalDate today}) => db.transaction((tx) async {
        final r = await tx.query('tasks', where: 'id = ?', whereArgs: [taskId]);
        final t = Task.fromMap(r.first);
        Series series;
        if (t.seriesId != null) {
          final s = await tx.query('series', where: 'id = ?', whereArgs: [t.seriesId]);
          series = Series.fromMap(s.first)..rule = rule;
          // Пересоздаём будущие неизменённые невыполненные экземпляры.
          await tx.delete('tasks',
              where: "series_id = ? AND is_template = 0 AND detached = 0 AND status = 'open' AND deleted_at IS NULL AND date >= ?",
              whereArgs: [series.id, today.toString()]);
          series.generatedUntil = today.addDays(-1);
          if (series.generatedUntil!.isBefore(rule.start)) series.generatedUntil = null;
          await tx.update('series', series.toMap(), where: 'id = ?', whereArgs: [series.id]);
        } else {
          series = Series(templateId: t.id, rule: rule);
          await tx.insert('series', series.toMap());
        }
        t
          ..seriesId = series.id
          ..isTemplate = true
          ..endDate = t.endFor(rule.start)
          ..date = rule.start
          ..updatedAt = nowMs();
        await tx.update('tasks', t.toMap(), where: 'id = ?', whereArgs: [t.id]);
        await _materialize(tx, series, today);
      });

  /// Снять повтор: шаблон становится обычной задачей на дату ближайшего экземпляра,
  /// будущие неизменённые экземпляры удаляются, выполненные/изменённые остаются отдельными задачами.
  Future<void> removeRepeat(String templateId, {required LocalDate today}) => db.transaction((tx) async {
        final r = await tx.query('tasks', where: 'id = ?', whereArgs: [templateId]);
        final t = Task.fromMap(r.first);
        if (t.seriesId == null) return;
        final next = await tx.query('tasks',
            columns: ['date'],
            where: "series_id = ? AND is_template = 0 AND status = 'open' AND deleted_at IS NULL AND date >= ?",
            whereArgs: [t.seriesId, today.toString()],
            orderBy: 'date',
            limit: 1);
        await tx.delete('tasks',
            where: "series_id = ? AND is_template = 0 AND detached = 0 AND status = 'open' AND date >= ?",
            whereArgs: [t.seriesId, today.toString()]);
        final sid = t.seriesId!;
        await tx.update('tasks', {'series_id': null, 'occurrence_date': null}, where: 'series_id = ?', whereArgs: [sid]);
        t
          ..seriesId = null
          ..isTemplate = false
          ..date = next.isEmpty ? t.date : LocalDate.parse(next.first['date'] as String);
        await tx.update('tasks', t.toMap(), where: 'id = ?', whereArgs: [t.id]);
        await tx.delete('series', where: 'id = ?', whereArgs: [sid]);
      });

  /// «Удалить шаблон и все его задачи».
  Future<void> deleteSeries(String seriesId) => db.transaction((tx) async {
        final now = nowMs();
        await tx.update('tasks', {'deleted_at': now}, where: 'series_id = ? AND deleted_at IS NULL', whereArgs: [seriesId]);
      });

  /// Догенерировать экземпляры всех серий (вызывается при старте и при смене дня).
  Future<int> materializeAll(LocalDate today) => db.transaction((tx) async {
        var n = 0;
        for (final r in await tx.query('series')) {
          n += await _materialize(tx, Series.fromMap(r), today);
        }
        return n;
      });

  Future<int> _materialize(DatabaseExecutor tx, Series s, LocalDate today) async {
    final tpl = await tx.query('tasks', where: 'id = ?', whereArgs: [s.templateId]);
    // Шаблон в архиве (архив проекта) — повтор на паузе (wiki arkhiv-proektov).
    if (tpl.isEmpty || tpl.first['deleted_at'] != null || tpl.first['archived_at'] != null) return 0;
    if (s.rule.afterCompletion) {
      // Ровно один открытый экземпляр; если серии ещё нет экземпляров — первый на дату старта.
      final open = await tx.query('tasks',
          columns: ['id'], where: "series_id = ? AND is_template = 0 AND status = 'open' AND deleted_at IS NULL", whereArgs: [s.id]);
      final any = await tx.query('tasks', columns: ['id'], where: 'series_id = ? AND is_template = 0', whereArgs: [s.id], limit: 1);
      if (open.isEmpty && any.isEmpty) return await _insertInstance(tx, s, s.rule.start) ? 1 : 0;
      return 0;
    }
    final maxDate = today.addDays(730); // не более 2 лет вперёд
    final all = occurrences(s.rule, maxDate: maxDate, limit: 100000);
    // 60 ближайших начиная с сегодня (прошедшие до generatedUntil уже созданы ранее).
    final from = s.generatedUntil?.addDays(1);
    // Прошлые даты не досоздаём: серия начинается с сегодняшнего дня (или даты старта).
    final upcoming = all.where((d) => !d.isBefore(today)).take(60).toList();
    final targets = upcoming.where((d) => from == null || !d.isBefore(from)).toList();
    var n = 0;
    for (final d in targets) {
      if (await _insertInstance(tx, s, d)) n++;
    }
    if (upcoming.isNotEmpty) {
      final last = upcoming.last;
      if (s.generatedUntil == null || last.isAfter(s.generatedUntil!)) {
        s.generatedUntil = last;
        await tx.update('series', {'generated_until': last.toString()}, where: 'id = ?', whereArgs: [s.id]);
      }
    }
    return n;
  }

  Future<bool> _insertInstance(DatabaseExecutor tx, Series s, LocalDate d) async {
    final tpl = Task.fromMap((await tx.query('tasks', where: 'id = ?', whereArgs: [s.templateId])).first);
    final inst = tpl.copy()
      ..id = newId()
      ..isTemplate = false
      ..detached = false
      ..endDate = tpl.endFor(d) // многодневный шаблон — каждый экземпляр на те же N дней
      ..date = d
      ..occurrenceDate = d
      ..status = TaskStatus.open
      ..doneToday = false
      ..doneTodayExpired = false
      ..completedAt = null
      ..archivedAt = null
      ..createdAt = nowMs();
    // Дедлайн экземпляра сдвигается вместе с датой.
    if (tpl.deadline != null && tpl.date != null) inst.deadline = d.addDays(tpl.date!.daysUntil(tpl.deadline!));
    final id = await tx.insert('tasks', inst.toMap(), conflictAlgorithm: ConflictAlgorithm.ignore);
    if (id == 0) return false; // уже есть (уникальный ключ серия+дата)
    final check = await tx.query('tasks', columns: ['id'], where: 'id = ?', whereArgs: [inst.id]);
    if (check.isEmpty) return false;
    final tags = (await tx.query('task_tags', where: 'task_id = ?', whereArgs: [tpl.id])).map((e) => e['tag_id'] as String).toList();
    final rem = (await tx.query('reminders', where: 'task_id = ?', whereArgs: [tpl.id])).map((e) => Reminder.fromMap(e)..id = newId()).toList();
    final cl = (await tx.query('checklist_items', where: 'task_id = ?', whereArgs: [tpl.id]))
        .map((e) => ChecklistItem.fromMap(e)
          ..id = newId()
          ..done = false)
        .toList();
    await _writeRelations(tx, inst.id, tagIds: tags, reminders: rem, checklist: cl);
    return true;
  }

  /// Изменение шаблона применяется к будущим невыполненным неизменённым экземплярам.
  Future<void> _propagateTemplate(DatabaseExecutor tx, Task tpl) async {
    final today = LocalDate.today().toString();
    final insts = await tx.query('tasks',
        where: "series_id = ? AND is_template = 0 AND detached = 0 AND status = 'open' AND deleted_at IS NULL AND date >= ?",
        whereArgs: [tpl.seriesId, today]);
    final tags = (await tx.query('task_tags', where: 'task_id = ?', whereArgs: [tpl.id])).map((e) => e['tag_id'] as String).toList();
    final rem = (await tx.query('reminders', where: 'task_id = ?', whereArgs: [tpl.id])).map(Reminder.fromMap).toList();
    for (final r in insts) {
      final i = Task.fromMap(r);
      i
        ..title = tpl.title
        ..notes = tpl.notes
        ..projectId = tpl.projectId
        ..sectionId = tpl.sectionId
        ..priority = tpl.priority
        ..time = tpl.time
        ..endTime = tpl.endTime
        ..durationMin = tpl.durationMin
        ..evening = tpl.evening
        ..endDate = tpl.endFor(i.date!)
        ..updatedAt = nowMs();
      await tx.update('tasks', i.toMap(), where: 'id = ?', whereArgs: [i.id]);
      await _writeRelations(tx, i.id,
          tagIds: tags, reminders: [for (final x in rem) Reminder(taskId: i.id, anchor: x.anchor, offsetMin: x.offsetMin, alarm: x.alarm)]);
    }
  }

  // ---------------- суточный перекат ----------------

  /// Вызывается при старте и при смене даты: «завершённые на сегодня» снова активны
  /// (wiki zavershit-zadachu), в режиме «Ежедневно» выполненные уходят в архив.
  /// Звёздочка ставится только на дату «сегодня» или раньше, поэтому вчерашняя отметка = date < today.
  Future<void> rollover(LocalDate today, ArchiveMode mode) => db.transaction((tx) async {
        final startOfToday = DateTime(today.year, today.month, today.day).toUtc().millisecondsSinceEpoch;
        // «Вручную»: остаётся с исходной датой и видна как просроченная; дату даст архивация.
        // Остальные режимы: дата обновляется на текущую.
        await tx.update('tasks',
            mode == ArchiveMode.manual
                ? {'done_today': 2, 'updated_at': nowMs()}
                : {'done_today': 0, 'date': today.toString(), 'updated_at': nowMs()},
            where: 'done_today = 1 AND deleted_at IS NULL AND (date IS NULL OR date < ?)', whereArgs: [today.toString()]);
        if (mode == ArchiveMode.daily) {
          await tx.update('tasks', {'archived_at': nowMs()},
              where: "archived_at IS NULL AND deleted_at IS NULL AND status IN ('done','cancelled') AND completed_at < ?",
              whereArgs: [startOfToday]);
        }
      });

  // ---------------- проекты, секции, теги ----------------

  Future<void> saveProject(Project p) => db.transaction((tx) async {
        // Запрет цикла во вложенности проектов.
        String? cur = p.parentId;
        final seen = <String>{};
        while (cur != null && seen.add(cur)) {
          if (cur == p.id) throw CycleError('Проект не может быть вложен сам в себя');
          final r = await tx.query('projects', columns: ['parent_id'], where: 'id = ?', whereArgs: [cur]);
          cur = r.isEmpty ? null : r.first['parent_id'] as String?;
        }
        p.updatedAt = nowMs();
        if (p.sort == 0) {
          final r = await tx.rawQuery('SELECT MAX(sort) AS m FROM projects');
          p.sort = ((r.first['m'] as num?) ?? 0).toDouble() + 1;
        }
        await _upsert(tx, 'projects', p.toMap());
      });

  /// Удаление/архив проекта распространяется на вложенные проекты и их задачи (wiki arkhiv-proektov).
  /// Задачи получают ту же отметку, что и проект: возврат из архива снимает только её, а задачи,
  /// заархивированные раньше, остаются в архиве задач. В корзину задачи из архива не попадают.
  /// Удаление архивного проекта сначала возвращает его из архива.
  Future<void> setProjectState(String id, {bool? deleted, bool? archived}) => db.transaction((tx) async {
        final ids = <String>[id];
        for (var i = 0; i < ids.length; i++) {
          for (final r in await tx.query('projects', columns: ['id'], where: 'parent_id = ?', whereArgs: [ids[i]])) {
            ids.add(r['id'] as String);
          }
        }
        final now = nowMs();
        Future<void> unarchive() async {
          for (final pid in ids) {
            final r = await tx.query('projects', columns: ['archived_at'], where: 'id = ?', whereArgs: [pid]);
            final ts = r.firstOrNull?['archived_at'] as int?;
            if (ts == null) continue;
            await tx.update('projects', {'archived_at': null, 'updated_at': now}, where: 'id = ?', whereArgs: [pid]);
            await tx.update('tasks', {'archived_at': null, 'updated_at': now},
                where: 'project_id = ? AND archived_at = ?', whereArgs: [pid, ts]);
          }
        }

        if (archived == false || deleted == true) await unarchive();
        for (final pid in ids) {
          if (archived == true) {
            await tx.update('projects', {'archived_at': now, 'updated_at': now}, where: 'id = ? AND archived_at IS NULL', whereArgs: [pid]);
            await tx.update('tasks', {'archived_at': now, 'updated_at': now},
                where: 'project_id = ? AND archived_at IS NULL AND deleted_at IS NULL', whereArgs: [pid]);
          }
          if (deleted == true) {
            await tx.update('projects', {'deleted_at': now, 'updated_at': now}, where: 'id = ?', whereArgs: [pid]);
            await tx.update('tasks', {'deleted_at': now, 'updated_at': now},
                where: 'project_id = ? AND archived_at IS NULL AND deleted_at IS NULL', whereArgs: [pid]);
          }
        }
      });

  /// Проект и всё, что удалено вместе с ним (та же отметка deleted_at), — из корзины (wiki vlozhennye-proekty).
  /// Родитель ещё в корзине — связь рвётся, проект встаёт на верхний уровень.
  Future<void> restoreProject(String id) => db.transaction((tx) async {
        final r = await tx.query('projects', columns: ['deleted_at'], where: 'id = ?', whereArgs: [id]);
        final ts = r.isEmpty ? null : r.first['deleted_at'] as int?;
        if (ts == null) return;
        final ids = <String>[id];
        for (var i = 0; i < ids.length; i++) {
          for (final c in await tx.query('projects', columns: ['id'], where: 'parent_id = ? AND deleted_at = ?', whereArgs: [ids[i], ts])) {
            ids.add(c['id'] as String);
          }
        }
        final now = nowMs();
        for (final pid in ids) {
          await tx.update('projects', {'deleted_at': null, 'updated_at': now}, where: 'id = ?', whereArgs: [pid]);
          await tx.update('tasks', {'deleted_at': null, 'updated_at': now}, where: 'project_id = ? AND deleted_at = ?', whereArgs: [pid, ts]);
        }
        await tx.rawUpdate(
            'UPDATE projects SET parent_id = NULL WHERE id = ? AND parent_id IN (SELECT id FROM projects WHERE deleted_at IS NOT NULL)', [id]);
      });

  /// Удалить навсегда: проект, вложенные и их задачи.
  Future<void> purgeProject(String id) => db.transaction((tx) async {
        final ids = <String>[id];
        for (var i = 0; i < ids.length; i++) {
          for (final c in await tx.query('projects', columns: ['id'], where: 'parent_id = ?', whereArgs: [ids[i]])) {
            ids.add(c['id'] as String);
          }
        }
        for (final pid in ids.reversed) {
          await tx.delete('tasks', where: 'project_id = ?', whereArgs: [pid]);
          await tx.delete('board_columns', where: 'board = ?', whereArgs: [pid]);
          await tx.delete('projects', where: 'id = ?', whereArgs: [pid]);
        }
      });

  Future<void> reorderProjects(List<String> idsInOrder) => db.transaction((tx) async {
        for (var i = 0; i < idsInOrder.length; i++) {
          await tx.update('projects', {'sort': i + 1.0}, where: 'id = ?', whereArgs: [idsInOrder[i]]);
        }
      });

  // ---------------- канбан ----------------

  /// При первом включении доски — три стандартные колонки (wiki kanban-v-proektax).
  Future<void> ensureBoard(String board) => db.transaction((tx) async {
        if ((await tx.query('board_columns', where: 'board = ?', whereArgs: [board], limit: 1)).isNotEmpty) return;
        final names = ['Новые', 'В работе', 'Готово'];
        for (var i = 0; i < names.length; i++) {
          await tx.insert('board_columns', BoardColumn(board: board, title: names[i], sort: i.toDouble()).toMap());
        }
      });

  /// Новая колонка на место [at] (0 — первой). Первая и последняя стоят на месте — это решает экран.
  Future<void> addColumn(String board, String title, int at) => db.transaction((tx) async {
        final ids = [for (final r in await tx.query('board_columns', columns: ['id'], where: 'board = ?', whereArgs: [board], orderBy: 'sort')) r['id'] as String];
        final c = BoardColumn(board: board, title: title);
        await tx.insert('board_columns', c.toMap());
        ids.insert(at.clamp(0, ids.length), c.id);
        for (var i = 0; i < ids.length; i++) {
          await tx.update('board_columns', {'sort': i.toDouble()}, where: 'id = ?', whereArgs: [ids[i]]);
        }
      });

  Future<void> renameColumn(String id, String title) => db.update('board_columns', {'title': title}, where: 'id = ?', whereArgs: [id]);

  /// Задачи колонки уходят в первую: их строки board_cards удаляются каскадом.
  Future<void> deleteColumn(String id) => db.delete('board_columns', where: 'id = ?', whereArgs: [id]);

  Future<void> reorderColumns(List<String> idsInOrder) => db.transaction((tx) async {
        for (var i = 0; i < idsInOrder.length; i++) {
          await tx.update('board_columns', {'sort': i.toDouble()}, where: 'id = ?', whereArgs: [idsInOrder[i]]);
        }
      });

  Future<void> setCard(String board, String taskId, String columnId) => db.insert(
      'board_cards', {'board': board, 'task_id': taskId, 'column_id': columnId},
      conflictAlgorithm: ConflictAlgorithm.replace);

  Future<void> saveSection(Section s) => _upsert(db, 'sections', s.toMap());
  Future<void> reorderSections(List<String> idsInOrder) => db.transaction((tx) async {
        for (var i = 0; i < idsInOrder.length; i++) {
          await tx.update('sections', {'sort': i.toDouble()}, where: 'id = ?', whereArgs: [idsInOrder[i]]);
        }
      });

  /// Секция — в удалённые, её задачи (с подзадачами) — в корзину. Возвращает id задач для [restoreSection].
  Future<List<String>> deleteSection(String id) => db.transaction((tx) async {
        final now = nowMs();
        final all = <String>{};
        for (final r in await tx.query('tasks', columns: ['id'], where: 'section_id = ? AND deleted_at IS NULL', whereArgs: [id])) {
          all
            ..add(r['id'] as String)
            ..addAll(await _descendantIds(tx, r['id'] as String));
        }
        for (final x in all) {
          await tx.update('tasks', {'deleted_at': now, 'updated_at': now}, where: 'id = ? AND deleted_at IS NULL', whereArgs: [x]);
        }
        await tx.update('sections', {'deleted_at': now}, where: 'id = ?', whereArgs: [id]);
        return all.toList();
      });

  /// «Отменить» после [deleteSection].
  Future<void> restoreSection(String id, List<String> taskIds) => db.transaction((tx) async {
        await tx.update('sections', {'deleted_at': null}, where: 'id = ?', whereArgs: [id]);
        for (final x in taskIds) {
          await tx.update('tasks', {'deleted_at': null, 'updated_at': nowMs()}, where: 'id = ?', whereArgs: [x]);
        }
      });

  Future<void> saveTag(Tag t) => _upsert(db, 'tags', t.toMap());
  /// Удаляет теги у всех задач (task_tags — каскадом), вложенные выходят на уровень выше удалённого.
  Future<void> deleteTags(List<String> ids) => db.transaction((tx) async {
        for (final id in ids) {
          final parent = (await tx.query('tags', columns: ['parent_id'], where: 'id = ?', whereArgs: [id])).firstOrNull?['parent_id'];
          await tx.update('tags', {'parent_id': parent}, where: 'parent_id = ?', whereArgs: [id]);
          await tx.delete('tags', where: 'id = ?', whereArgs: [id]);
        }
      });

  Future<void> setFavorite(String type, String id, bool fav) async {
    if (fav) {
      await db.insert('favorites', {'id': newId(), 'entity_type': type, 'entity_id': id, 'sort': nowMs().toDouble()},
          conflictAlgorithm: ConflictAlgorithm.ignore);
    } else {
      await db.delete('favorites', where: 'entity_type = ? AND entity_id = ?', whereArgs: [type, id]);
    }
  }

  /// Сохранённый фильтр сразу попадает в «Избранное» (wiki filtr); [query] — TaskFilter в JSON.
  Future<String> saveFilter(String title, String query) async {
    final id = newId();
    await db.transaction((tx) async {
      await tx.insert('saved_filters', {'id': id, 'title': title, 'query': query, 'sort': nowMs().toDouble()});
      await tx.insert('favorites', {'id': newId(), 'entity_type': 'filter', 'entity_id': id, 'sort': nowMs().toDouble()});
    });
    return id;
  }

  /// Фильтр живёт только в «Избранном»: убрали оттуда — удаляем совсем.
  Future<void> deleteFilter(String id) => db.transaction((tx) async {
        await tx.delete('favorites', where: 'entity_type = ? AND entity_id = ?', whereArgs: ['filter', id]);
        await tx.delete('saved_filters', where: 'id = ?', whereArgs: [id]);
      });

  /// Новый порядок «Избранного»; ключи — "type:id".
  Future<void> reorderFavorites(List<String> keys) => db.transaction((tx) async {
        for (var i = 0; i < keys.length; i++) {
          final k = keys[i], c = k.indexOf(':');
          await tx.update('favorites', {'sort': i.toDouble()},
              where: 'entity_type = ? AND entity_id = ?', whereArgs: [k.substring(0, c), k.substring(c + 1)]);
        }
      });

  // ---------------- привычки ----------------

  Future<void> saveHabit(Habit h) => _upsert(db, 'habits', h.toMap());
  Future<void> deleteHabit(String id) => db.delete('habits', where: 'id = ?', whereArgs: [id]);
  Future<void> clearHabit(String id) => db.delete('habit_marks', where: 'habit_id = ?', whereArgs: [id]);

  /// Состояния: 0 пусто → 1 выполнено → 2 частично → 0 (wiki: treker-privychek).
  Future<void> setHabitMark(String habitId, LocalDate d, int state) => state == 0
      ? db.delete('habit_marks', where: 'habit_id = ? AND date = ?', whereArgs: [habitId, d.toString()])
      : db.insert('habit_marks', {'habit_id': habitId, 'date': d.toString(), 'state': state},
          conflictAlgorithm: ConflictAlgorithm.replace);

  // ---------------- вложения, таймеры, журнал ----------------

  Future<void> addAttachment(Attachment a) => db.insert('attachments', a.toMap());

  /// Прикрепить файл (wiki prikreplenie-faylov): копия в [dir] под уникальным именем, не больше [maxAttachments] на задачу.
  Future<Attachment> attachFile(String taskId, File src, Directory dir, {String? name}) async {
    final n = Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM attachments WHERE task_id = ?', [taskId]))!;
    if (n >= maxAttachments) throw AttachError('Не больше $maxAttachments файлов на задачу');
    name ??= p.basename(src.path);
    final a = Attachment(taskId: taskId, path: '', name: name, size: await src.length());
    a.path = p.join(dir.path, '${a.id}${p.extension(name)}'); // имя уникально: бэкап хранит файлы по имени
    await addAttachment(a); // строка раньше файла: иначе sweepFiles может удалить только что скопированный
    try {
      await src.copy(a.path);
    } catch (_) {
      await db.delete('attachments', where: 'id = ?', whereArgs: [a.id]);
      rethrow;
    }
    return a;
  }

  /// Удалить вложение. Файл удаляется, только если на него не ссылается копия задачи (wiki: копия делит файл).
  Future<void> deleteAttachment(String id) async {
    final r = await db.query('attachments', columns: ['path'], where: 'id = ?', whereArgs: [id]);
    if (r.isEmpty) return;
    final path = r.first['path'] as String;
    await db.delete('attachments', where: 'id = ?', whereArgs: [id]);
    final left = await db.query('attachments', columns: ['id'], where: 'path = ?', whereArgs: [path], limit: 1);
    if (left.isEmpty && await File(path).exists()) await File(path).delete();
  }

  /// Удалить файлы [dir], на которые не ссылается ни одно вложение (остаются после «Удалить навсегда»). Возвращает число.
  Future<int> sweepFiles(Directory dir) async {
    if (!await dir.exists()) return 0;
    final used = {for (final r in await db.query('attachments', columns: ['path'])) p.basename(r['path'] as String)};
    var n = 0;
    await for (final f in dir.list()) {
      if (f is File && !used.contains(p.basename(f.path))) {
        await f.delete();
        n++;
      }
    }
    return n;
  }

  Future<void> addTimerSession(
          {String? taskId, required String kind, required int startedAt, required int endedAt, required bool completed}) =>
      db.insert('timer_sessions', {
        'id': newId(),
        'task_id': taskId,
        'kind': kind,
        'started_at': startedAt,
        'ended_at': endedAt,
        'duration_sec': ((endedAt - startedAt) / 1000).round(),
        'completed': completed ? 1 : 0,
      });

  Future<List<Map<String, Object?>>> timerSessions({int? since}) =>
      db.query('timer_sessions', where: since != null ? 'started_at >= ?' : null, whereArgs: since != null ? [since] : null, orderBy: 'started_at DESC');

  /// Журнал хранит 30 дней: старше — удаляется при каждой записи.
  Future<void> logReminder(String? taskId, String title, int firedAt, String? action) async {
    await db.insert('reminder_log', {'task_id': taskId, 'title': title, 'fired_at': firedAt, 'action': action});
    await db.delete('reminder_log', where: 'fired_at < ?', whereArgs: [firedAt - 30 * 86400000]);
  }

  Future<List<Map<String, Object?>>> reminderLog({int limit = 200}) => db.query('reminder_log', orderBy: 'fired_at DESC', limit: limit);
  Future<void> clearReminderLog() => db.delete('reminder_log');

  Future<Map<String, int>> snoozes() async =>
      {for (final r in await db.query('snoozes')) r['reminder_key'] as String: r['fire_at'] as int};
  Future<void> addSnooze(String taskId, String key, int fireAt) => db.insert(
      'snoozes', {'reminder_key': '$taskId|$key', 'task_id': taskId, 'fire_at': fireAt},
      conflictAlgorithm: ConflictAlgorithm.replace);
  Future<void> dropPastSnoozes(int now) => db.delete('snoozes', where: 'fire_at < ?', whereArgs: [now - 86400000]);

  Future<Map<int, (String, int)>> scheduled() async => {
        for (final r in await db.query('scheduled_notifications'))
          r['notif_id'] as int: (r['reminder_key'] as String, r['fire_at'] as int)
      };
  Future<void> replaceScheduled(List<int> removed, List<(int, String, String, int)> added) => db.transaction((tx) async {
        for (final id in removed) {
          await tx.delete('scheduled_notifications', where: 'notif_id = ?', whereArgs: [id]);
        }
        for (final a in added) {
          await tx.insert('scheduled_notifications', {'notif_id': a.$1, 'reminder_key': a.$2, 'task_id': a.$3, 'fire_at': a.$4},
              conflictAlgorithm: ConflictAlgorithm.replace);
        }
      });

  // ---------------- гео ----------------

  Future<Map<String, Object?>?> geoFor(String taskId) async {
    final r = await db.query('geo_reminders', where: 'task_id = ?', whereArgs: [taskId]);
    return r.isEmpty ? null : r.first;
  }

  Future<List<Map<String, Object?>>> allGeo() => db.query('geo_reminders');
  // ---------------- календарь телефона (#60) ----------------

  Future<List<CalLink>> calLinks() async => [
        for (final r in await db.query('cal_links'))
          CalLink(r['task_id'] as String, r['cal_id'] as String, r['event_id'] as String, r['task_fp'] as String, r['event_fp'] as String),
      ];

  Future<void> setCalLink(CalLink l) => db.insert(
      'cal_links', {'task_id': l.taskId, 'cal_id': l.calId, 'event_id': l.eventId, 'task_fp': l.taskFp, 'event_fp': l.eventFp},
      conflictAlgorithm: ConflictAlgorithm.replace);

  Future<void> dropCalLink(String taskId) => db.delete('cal_links', where: 'task_id = ?', whereArgs: [taskId]);

  Future<void> setGeo(String taskId, Map<String, Object?>? v) => v == null
      ? db.delete('geo_reminders', where: 'task_id = ?', whereArgs: [taskId])
      : db.insert('geo_reminders', {...v, 'task_id': taskId}, conflictAlgorithm: ConflictAlgorithm.replace);
}
