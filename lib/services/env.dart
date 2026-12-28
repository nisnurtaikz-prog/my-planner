import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import '../data/repo.dart';

/// Общие пути и открытие БД — одинаково для UI и фоновых изолятов.
/// Демо-режим (#56): своя база и свои папки файлов и копий; признак — файл рядом с базой,
/// чтобы его видели и фоновые изоляты (уведомления, виджеты).
class Env {
  static Repo? _repo;

  static Future<File> _demoFlag() async => File(p.join(await getDatabasesPath(), 'demo.on'));
  static Future<bool> isDemo() async => (await _demoFlag()).exists();
  static Future<String> _prefix() async => await isDemo() ? 'demo_' : '';
  static Future<String> _dbPath(String prefix) async => p.join(await getDatabasesPath(), '${prefix}planner.db');

  static Future<Repo> repo() async {
    final path = await _dbPath(await _prefix());
    if (_repo?.db.path != path) {
      await _repo?.db.close();
      _repo = await Repo.open(path);
    }
    return _repo!;
  }

  /// Включить — свежая пустая демо-база; выключить — вернуть свою и стереть всё демо.
  static Future<Repo> setDemo(bool on) async {
    final flag = await _demoFlag();
    if (on) {
      await deleteDatabase(await _dbPath('demo_'));
      await flag.create();
      return repo();
    }
    if (await flag.exists()) await flag.delete();
    final r = await repo();
    await deleteDatabase(await _dbPath('demo_'));
    final docs = (await getApplicationDocumentsDirectory()).path;
    for (final d in ['demo_files', 'demo_backups', 'demo_webcal']) {
      final dir = Directory(p.join(docs, d));
      if (await dir.exists()) await dir.delete(recursive: true);
    }
    return r;
  }

  static Future<Directory> filesDir() async {
    final d = Directory(p.join((await getApplicationDocumentsDirectory()).path, '${await _prefix()}files'));
    return d.create(recursive: true);
  }

  /// Копии «в папке приложения» (wiki: удаляются вместе с приложением).
  static Future<Directory> backupsDir() async =>
      Directory(p.join((await getApplicationDocumentsDirectory()).path, '${await _prefix()}backups')).create(recursive: true);

  /// Папка обычных копий даже при включённом демо: туда — копия демо перед его стиранием.
  static Future<Directory> mainBackupsDir() async =>
      Directory(p.join((await getApplicationDocumentsDirectory()).path, 'backups')).create(recursive: true);

  /// Дубль копий в «Загрузках»: переживает удаление приложения. Демо-режим не дублируется, кроме копии перед выключением ([demo]).
  /// shortcut: путь основного пользователя Android; на 10 и ниже запись в него не пройдёт (копия останется только в приложении).
  static Future<Directory?> publicBackupsDir({bool demo = false}) async =>
      Platform.isAndroid && (demo || !await isDemo()) ? Directory('/storage/emulated/0/Download/Мой планировщик') : null;

  /// Скачанные .ics веб-календарей (#61) — кэш на случай офлайна.
  static Future<Directory> webcalDir() async =>
      Directory(p.join((await getApplicationDocumentsDirectory()).path, '${await _prefix()}webcal')).create(recursive: true);

  static Future<Directory> modelsDir() async {
    final d = Directory(p.join((await getApplicationSupportDirectory()).path, 'speech_models'));
    return d.create(recursive: true);
  }
}
