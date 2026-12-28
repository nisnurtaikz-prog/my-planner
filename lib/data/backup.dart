import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' hide Sha256;
import 'package:cryptography/cryptography.dart' show Sha256;
import 'package:path/path.dart' as p;

import '../core/dates.dart';
import 'repo.dart';
import 'schema.dart';

class BackupError implements Exception {
  final String message;
  BackupError(this.message);
  @override
  String toString() => message;
}

const backupFormat = 'my_planner_backup';
const backupPrefix = 'planner-', demoPrefix = 'demo-';

/// Wiki: на устройстве хранятся последние 10 копий.
const backupKeep = 10;

/// Имя копии: planner-ГГГГ-ММ-ДД-ЧЧММ.zip — по имени сортируется по времени.
/// Копии демо ([demoPrefix]) хранятся отдельно: в счёт обычных не идут и их не вытесняют.
String backupName(DateTime d, {String prefix = backupPrefix}) =>
    '$prefix${LocalDate.fromDateTime(d)}-${LocalTime(d.hour, d.minute).toString().replaceAll(':', '')}.zip';


/// Резервная копия: ZIP { data.json, files/<имя> }. data.json содержит SHA-256 таблиц.
class Backup {
  final Repo repo;
  final Directory filesDir; // где лежат вложения
  Backup(this.repo, this.filesDir);

  /// Файл появился в общей папке: Android надо попросить его проиндексировать, иначе в окне выбора файла его не видно.
  static void Function(String path)? onMirrored;

  Future<List<int>> export({required String appVersion}) async {
    final tables = <String, List<Map<String, Object?>>>{};
    for (final t in backupTables) {
      tables[t] = await repo.db.query(t);
    }
    final body = jsonEncode(tables);
    final hash = await Sha256().hash(utf8.encode(body));
    final data = jsonEncode({
      'format': backupFormat,
      'schema': await repo.schemaVersion,
      'app': appVersion,
      'created': DateTime.now().toUtc().toIso8601String(),
      'sha256': base64Encode(hash.bytes),
      'tables': tables,
    });
    final arc = Archive();
    final bytes = utf8.encode(data);
    arc.addFile(ArchiveFile('data.json', bytes.length, bytes));
    for (final row in tables['attachments']!) {
      final f = File(row['path'] as String);
      if (await f.exists()) {
        final b = await f.readAsBytes();
        arc.addFile(ArchiveFile('files/${p.basename(f.path)}', b.length, b));
      }
    }
    return ZipEncoder().encode(arc);
  }

  /// Копии в папке устройства, новые сверху.
  static Future<List<File>> list(Directory dir, {String prefix = backupPrefix}) async {
    if (!await dir.exists()) return [];
    final fs = [
      await for (final f in dir.list())
        if (f is File && p.basename(f.path).startsWith(prefix) && f.path.endsWith('.zip')) f
    ]..sort((a, b) => p.basename(b.path).compareTo(p.basename(a.path)));
    return fs;
  }

  /// Сохранить копию в папку устройства и оставить [backupKeep] последних.
  /// [mirror] — дубль в общую папку, переживающую удаление приложения; её сбой копию не отменяет.
  Future<File> saveTo(Directory dir, DateTime now, {required String appVersion, Directory? mirror, String prefix = backupPrefix}) async {
    await dir.create(recursive: true);
    final f = File(p.join(dir.path, backupName(now, prefix: prefix)));
    await f.writeAsBytes(await export(appVersion: appVersion), flush: true);
    for (final old in (await list(dir, prefix: prefix)).skip(backupKeep)) {
      await old.delete();
    }
    if (mirror != null) {
      try {
        await mirror.create(recursive: true);
        final pub = await f.copy(p.join(mirror.path, p.basename(f.path)));
        onMirrored?.call(pub.path);
        for (final old in (await list(mirror, prefix: prefix)).skip(backupKeep)) {
          await old.delete();
        }
      } catch (_) {} // нет доступа к общей папке (Android 10 и ниже) — остаётся копия в папке приложения
    }
    return f;
  }

  /// Ежедневная копия при запуске: если за сегодня копии ещё нет.
  Future<File?> daily(Directory dir, DateTime now, {required String appVersion, Directory? mirror}) async {
    final today = 'planner-${LocalDate.fromDateTime(now)}-';
    if ((await list(dir)).any((f) => p.basename(f.path).startsWith(today))) return null;
    // Пустая база (сразу после переустановки) в общую папку не идёт — иначе за 10 дней вытеснит хорошие копии.
    return saveTo(dir, now, appVersion: appVersion, mirror: await _empty() ? null : mirror);
  }

  Future<bool> _empty() async {
    for (final t in const ['tasks', 'projects', 'habits']) {
      if ((await repo.db.query(t, limit: 1)).isNotEmpty) return false;
    }
    return true;
  }

  /// Проверяет целостность до каких-либо изменений; затем атомарно заменяет данные.
  Future<int> restore(List<int> zipBytes) async {
    late final Archive arc;
    try {
      arc = ZipDecoder().decodeBytes(zipBytes, verify: true);
    } catch (e) {
      throw BackupError('Файл повреждён или не является резервной копией');
    }
    final dataFile = arc.findFile('data.json');
    if (dataFile == null) throw BackupError('В архиве нет data.json');
    final Map<String, dynamic> data;
    try {
      data = jsonDecode(utf8.decode(dataFile.content as List<int>)) as Map<String, dynamic>;
    } catch (_) {
      throw BackupError('data.json повреждён');
    }
    if (data['format'] != backupFormat) throw BackupError('Неизвестный формат резервной копии');
    final schema = data['schema'] as int? ?? 0;
    final current = await repo.schemaVersion;
    if (schema > current) throw BackupError('Копия создана более новой версией приложения (схема $schema > $current)');
    final tables = (data['tables'] as Map).cast<String, dynamic>();
    final hash = await Sha256().hash(utf8.encode(jsonEncode(tables)));
    if (base64Encode(hash.bytes) != data['sha256']) throw BackupError('Контрольная сумма не совпадает — копия повреждена');

    // Структура: только известные таблицы и колонки.
    final columns = <String, Set<String>>{};
    for (final t in backupTables) {
      columns[t] = {for (final r in await repo.db.rawQuery('PRAGMA table_info($t)')) r['name'] as String};
    }
    for (final e in tables.entries) {
      if (!columns.containsKey(e.key)) throw BackupError('Неизвестная таблица ${e.key}');
      for (final row in (e.value as List)) {
        for (final k in (row as Map).keys) {
          if (!columns[e.key]!.contains(k)) throw BackupError('Неизвестная колонка ${e.key}.$k');
        }
      }
    }

    // Файлы вложений распаковываем во временную папку, переносим только после успешной транзакции.
    final tmp = await Directory(p.join(filesDir.parent.path, 'restore_tmp')).create(recursive: true);
    for (final f in arc.files) {
      if (f.isFile && f.name.startsWith('files/')) {
        final name = p.basename(f.name);
        if (name.contains('..') || name.isEmpty) continue;
        await File(p.join(tmp.path, name)).writeAsBytes(f.content as List<int>);
      }
    }

    var rows = 0;
    try {
      await repo.db.transaction((tx) async {
        await tx.execute('PRAGMA defer_foreign_keys = ON');
        for (final t in backupTables.reversed) {
          await tx.delete(t);
        }
        for (final t in backupTables) {
          for (final row in (tables[t] as List? ?? const [])) {
            final m = Map<String, Object?>.from(row as Map);
            if (t == 'attachments') m['path'] = p.join(filesDir.path, p.basename(m['path'] as String));
            await tx.insert(t, m);
            rows++;
          }
        }
        // Связи с задачами, которых нет в копии, иначе синхронизация удалит настоящие события календаря.
        await tx.delete('cal_links', where: 'task_id NOT IN (SELECT id FROM tasks)');
        // Копия до схемы v2 могла принести «Без приоритета».
        if (schema < 2) await tx.execute(migrations[1].single);
        if (schema < 8) await tx.execute(migrations[7].single);
        final bad = await tx.rawQuery('PRAGMA foreign_key_check');
        if (bad.isNotEmpty) throw BackupError('Нарушены связи данных (${bad.length}) — восстановление отменено');
      });
    } catch (e) {
      await tmp.delete(recursive: true);
      if (e is BackupError) rethrow;
      throw BackupError('Ошибка восстановления: $e — данные не изменены');
    }
    await filesDir.create(recursive: true);
    await for (final f in tmp.list()) {
      if (f is File) await f.copy(p.join(filesDir.path, p.basename(f.path)));
    }
    await tmp.delete(recursive: true);
    return rows;
  }
}
