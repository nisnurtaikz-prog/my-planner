import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/cal_sync.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/kanban.dart';
import 'package:my_planner/core/i18n.dart';
import 'package:my_planner/core/model.dart';
import 'package:my_planner/core/project_tree.dart';
import 'package:my_planner/core/recurrence.dart';
import 'package:my_planner/core/reminders_plan.dart';
import 'package:my_planner/core/selectors.dart' as sel;
import 'package:my_planner/core/store.dart';
import 'package:my_planner/data/backup.dart';
import 'package:my_planner/data/repo.dart';
import 'package:my_planner/data/schema.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  late Directory dir;
  late Repo repo;
  final today = LocalDate.today();

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('planner_test');
    repo = await Repo.open(p.join(dir.path, 'db.sqlite'), factory: factory);
  });
  tearDown(() async {
    await repo.db.close();
    await dir.delete(recursive: true);
  });

  test('миграции: версия схемы = числу миграций', () async {
    expect(await repo.schemaVersion, migrations.length);
  });

  test('язык ставится при чтении базы — и в фоне, без экранов', () async {
    addTearDown(() => lang = 'ru');
    await repo.setSetting('lang', 'kk');
    await repo.load();
    expect(lang, 'kk');
  });

  test('журнал уведомлений хранит 30 дней', () async {
    const day = 86400000, now = 100 * day;
    await repo.logReminder(null, 'old', now - 31 * day, 'fired');
    await repo.logReminder(null, 'edge', now - 29 * day, 'fired');
    await repo.logReminder(null, 'new', now, 'done');
    expect([for (final r in await repo.reminderLog()) r['title']], ['new', 'edge']);
  });

  test('удаление тега: снимается у задач, вложенные поднимаются на уровень удалённого', () async {
    final a = Tag(title: 'A'), b = Tag(title: 'B', parentId: a.id), c = Tag(title: 'C', parentId: b.id);
    for (final x in [a, b, c]) {
      await repo.saveTag(x);
    }
    final t = Task(title: 'x');
    await repo.saveTask(t, tagIds: [b.id, c.id]);
    await repo.deleteTags([b.id]);
    final s = await repo.load();
    expect(s.tags.map((x) => x.id), unorderedEquals([a.id, c.id]));
    expect(s.tag(c.id)!.parentId, a.id);
    expect(s.taskTags[t.id], [c.id]);
  });

  test('миграция v2: «Без приоритета» становится средним', () async {
    final path = p.join(dir.path, 'old.sqlite');
    final old = await factory.openDatabase(path,
        options: OpenDatabaseOptions(version: 1, onCreate: (db, _) async {
          for (final sql in migrations[0]) {
            await db.execute(sql);
          }
        }));
    await old.insert('tasks', {'id': 'a', 'priority': 0, 'created_at': 0, 'updated_at': 0});
    await old.insert('tasks', {'id': 'b', 'priority': 3, 'created_at': 0, 'updated_at': 0});
    await old.close();
    final r = await Repo.open(path, factory: factory);
    final rows = await r.db.query('tasks', columns: ['priority'], orderBy: 'id');
    await r.db.close();
    expect([for (final m in rows) m['priority']], [Priority.medium, Priority.high]);
    expect(Task().priority, Priority.medium);
  });

  test('повторное сохранение привычки/проекта/тега не стирает зависимые строки', () async {
    final h = Habit(title: 'Бег');
    await repo.saveHabit(h);
    await repo.setHabitMark(h.id, today, 1);
    final pr = Project(title: 'Дом', color: 0xFF4CAF50);
    await repo.saveProject(pr);
    final tag = Tag(title: 'важно');
    await repo.saveTag(tag);
    final t = Task(title: 'x', projectId: pr.id);
    await repo.saveTask(t, tagIds: [tag.id]);

    await repo.saveHabit(h..title = 'Бег утром');
    await repo.saveProject(pr..title = 'Дом и сад');
    await repo.saveTag(tag..title = 'очень');
    final s = await repo.load();
    expect(s.habitMarks[h.id]![today], 1);
    expect(s.task(t.id)!.projectId, pr.id);
    expect(s.taskTags[t.id], [tag.id]);
    expect(s.habits.single.title, 'Бег утром');
  });

  test('задача сохраняется после перезапуска (закрыть/открыть БД)', () async {
    final t = Task(title: 'Купить молоко', date: today, time: const LocalTime(10, 0));
    await repo.saveTask(t, tagIds: [], reminders: [Reminder(taskId: t.id, offsetMin: 15)]);
    await repo.db.close();
    repo = await Repo.open(p.join(dir.path, 'db.sqlite'), factory: factory);
    final s = await repo.load();
    expect(s.task(t.id)!.title, 'Купить молоко');
    expect(s.task(t.id)!.time, const LocalTime(10, 0));
    expect(s.reminders[t.id]!.single.offsetMin, 15);
  });

  test('системные разделы: Входящие / Без проекта / Когда-нибудь / Сегодня', () async {
    final pr = Project(title: 'Дом');
    await repo.saveProject(pr);
    final inbox = Task(title: 'inbox');
    final noProj = Task(title: 'noproj', date: today.addDays(3));
    final some = Task(title: 'some', someday: true);
    final todayT = Task(title: 'today', date: today, projectId: pr.id);
    final overdue = Task(title: 'overdue', date: today.addDays(-2));
    final evening = Task(title: 'evening', date: today, time: const LocalTime(19, 30));
    for (final t in [inbox, noProj, some, todayT, overdue, evening]) {
      await repo.saveTask(t);
    }
    final s = await repo.load();
    expect(sel.inbox(s).map((t) => t.title), ['inbox']);
    expect(sel.noProject(s).map((t) => t.title).toSet(), {'noproj', 'some', 'overdue', 'evening'});
    expect(sel.someday(s).map((t) => t.title), ['some']);
    final tv = sel.today(s, today, groupOverdue: true);
    expect(tv.overdue.map((t) => t.title), ['overdue']);
    expect(tv.main.map((t) => t.title), ['today']);
    expect(tv.evening.map((t) => t.title), ['evening']);
  });

  test('повтор: 60 экземпляров, повторная генерация не создаёт дублей', () async {
    final t = Task(title: 'Зарядка', date: today, time: const LocalTime(7, 0));
    await repo.saveTask(t, reminders: [Reminder(taskId: t.id, offsetMin: 5)]);
    await repo.setRepeat(t.id, RecurrenceRule(freq: Freq.daily, start: today), today: today);
    await repo.materializeAll(today);
    await repo.materializeAll(today);
    final s = await repo.load();
    final inst = s.tasks.where((x) => x.isInstance).toList();
    expect(inst.length, 60);
    expect(inst.map((x) => x.occurrenceDate).toSet().length, 60);
    // У каждого экземпляра своё напоминание; уведомления не дублируются
    final plan = planNotifications(s, nowUtc: DateTime.now().toUtc().millisecondsSinceEpoch);
    expect(plan.map((x) => x.key).toSet().length, plan.length);
    expect(plan.map((x) => x.fireAtUtc).toSet().length, plan.length);
  });

  test('повтор многодневного шаблона: каждый экземпляр на те же дни, правка шаблона меняет длину', () async {
    final t = Task(title: 'Командировка', date: today, endDate: today.addDays(2));
    await repo.saveTask(t);
    await repo.setRepeat(t.id, RecurrenceRule(freq: Freq.weekly, start: today.addDays(1)), today: today);
    var s = await repo.load();
    expect((s.task(t.id)!.date, s.task(t.id)!.spanEnd), (today.addDays(1), today.addDays(3)));
    final inst = s.tasks.where((x) => x.isInstance).toList();
    expect(inst, isNotEmpty);
    for (final i in inst) {
      expect(i.spanEnd, i.date!.addDays(2));
    }
    // Шаблон на 1 день дольше — будущие экземпляры тоже.
    final tpl = s.task(t.id)!..endDate = s.task(t.id)!.date!.addDays(3);
    await repo.saveTask(tpl);
    s = await repo.load();
    for (final i in s.tasks.where((x) => x.isInstance)) {
      expect(i.spanEnd, i.date!.addDays(3));
    }
  });

  test('перенос экземпляра не ломает серию и не перегенерируется', () async {
    final t = Task(title: 'Отчёт', date: today);
    await repo.saveTask(t);
    await repo.setRepeat(t.id, RecurrenceRule(freq: Freq.weekly, start: today), today: today);
    var s = await repo.load();
    final first = s.tasks.where((x) => x.isInstance).reduce((a, b) => a.date!.isBefore(b.date!) ? a : b);
    first.date = today.addDays(2);
    await repo.saveTask(first);
    await repo.materializeAll(today);
    s = await repo.load();
    final moved = s.task(first.id)!;
    expect(moved.detached, isTrue);
    expect(moved.occurrenceDate, today);
    // На исходную дату новый экземпляр не появился
    expect(s.tasks.where((x) => x.isInstance && x.date == today), isEmpty);
    // Остальные экземпляры на месте
    expect(s.tasks.where((x) => x.isInstance).length, 60);
    // Изменение шаблона не трогает перенесённый экземпляр
    final tpl = s.task(t.id)!..title = 'Отчёт v2';
    await repo.saveTask(tpl);
    s = await repo.load();
    expect(s.task(first.id)!.title, 'Отчёт');
    expect(s.tasks.where((x) => x.isInstance && !x.detached).every((x) => x.title == 'Отчёт v2'), isTrue);
  });

  test('повтор «после завершения»: следующий экземпляр только после выполнения', () async {
    final t = Task(title: 'Полить цветы', date: today);
    await repo.saveTask(t);
    await repo.setRepeat(t.id, RecurrenceRule(freq: Freq.daily, interval: 3, start: today, afterCompletion: true), today: today);
    var s = await repo.load();
    final inst = s.tasks.where((x) => x.isInstance).toList();
    expect(inst.length, 1);
    await repo.setDone(inst.single.id, true, today: today);
    s = await repo.load();
    final open = s.tasks.where((x) => x.isInstance && x.status == TaskStatus.open).toList();
    expect(open.single.date, today.addDays(3));
  });

  test('«после выполнения» + «N раз»: после N экземпляров повтор кончается; снятие отметки убирает следующий', () async {
    final t = Task(title: 'Курс', date: today);
    await repo.saveTask(t);
    await repo.setRepeat(t.id,
        RecurrenceRule(freq: Freq.daily, start: today, endType: EndType.count, count: 2, afterCompletion: true), today: today);
    List<Task> inst(Store s) => s.tasks.where((x) => x.isInstance).toList();
    final first = inst(await repo.load()).single;
    await repo.setDone(first.id, true, today: today);
    var s = await repo.load();
    expect(inst(s).length, 2);
    // Сняли отметку — созданный выполнением следующий экземпляр исчез, открыт ровно один.
    await repo.setDone(first.id, false, today: today);
    s = await repo.load();
    expect(inst(s).map((x) => x.id), [first.id]);
    await repo.setDone(first.id, true, today: today);
    final second = inst(await repo.load()).firstWhere((x) => x.status == TaskStatus.open);
    await repo.setDone(second.id, true, today: today);
    s = await repo.load();
    expect(inst(s).length, 2);
    expect(inst(s).where((x) => x.status == TaskStatus.open), isEmpty);
  });

  test('очистка корзины после удаления серии не стирает восстановленный экземпляр', () async {
    final t = Task(title: 'Полив', date: today);
    await repo.saveTask(t);
    await repo.setRepeat(t.id, RecurrenceRule(freq: Freq.daily, start: today), today: today);
    final sid = (await repo.load()).task(t.id)!.seriesId!;
    final inst = (await repo.load()).tasks.firstWhere((x) => x.isInstance);
    await repo.deleteSeries(sid);
    await repo.restore([inst.id]);
    await repo.emptyTrash();
    final s = await repo.load();
    expect(s.tasks.map((x) => x.id), [inst.id]);
    expect(s.task(inst.id)!.seriesId, isNull); // серии больше нет — обычная задача
    expect(await repo.db.query('series'), isEmpty);
  });

  test('«Снять повтор» удаляет серию: materializeAll больше не плодит копии', () async {
    final t = Task(title: 'Зарядка', date: today);
    await repo.saveTask(t);
    await repo.setRepeat(t.id, RecurrenceRule(freq: Freq.daily, start: today), today: today);
    await repo.removeRepeat(t.id, today: today);
    expect(await repo.db.query('series'), isEmpty);
    expect(await repo.materializeAll(today.addDays(90)), 0);
    expect((await repo.load()).tasks.length, 1);
  });

  test('выполнение задачи убирает её напоминания из плана; смена времени меняет момент', () async {
    final tomorrow = today.addDays(1);
    final t = Task(title: 'Встреча', date: tomorrow, time: const LocalTime(10, 0));
    final r = Reminder(taskId: t.id, offsetMin: 15);
    await repo.saveTask(t, reminders: [r]);
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    var plan = planNotifications(await repo.load(), nowUtc: now);
    expect(plan.single.fireAtUtc, DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 9, 45).toUtc().millisecondsSinceEpoch);
    final current = {plan.single.notifId: (plan.single.key, plan.single.fireAtUtc)};

    t.time = const LocalTime(11, 0);
    await repo.saveTask(t);
    plan = planNotifications(await repo.load(), nowUtc: now);
    final d1 = diffNotifications(plan, current);
    expect(d1.cancel, [plan.single.notifId]); // старое отменяется
    expect(d1.schedule.single.fireAtUtc, DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 10, 45).toUtc().millisecondsSinceEpoch);

    await repo.setDone(t.id, true, today: today);
    plan = planNotifications(await repo.load(), nowUtc: now);
    expect(plan, isEmpty);
    expect(diffNotifications(plan, current).cancel, current.keys.toList());
  });

  test('Q12: убрали время → напоминания по началу удалены, по крайнему сроку остались', () async {
    final t = Task(title: 'Отчёт', date: today.addDays(1), time: const LocalTime(10, 0), deadline: today.addDays(3));
    await repo.saveTask(t, reminders: [
      Reminder(taskId: t.id, offsetMin: 15),
      Reminder(taskId: t.id, anchor: ReminderAnchor.deadline, offsetMin: 1440),
    ]);
    t.time = null;
    await repo.saveTask(t);
    expect((await repo.load()).reminders[t.id]!.map((r) => r.anchor), [ReminderAnchor.deadline]);
  });

  test('удаление в корзину и восстановление с подзадачами', () async {
    final parent = Task(title: 'Родитель');
    await repo.saveTask(parent);
    final child = Task(title: 'Ребёнок', parentId: parent.id);
    await repo.saveTask(child);
    await repo.softDelete([parent.id]);
    var s = await repo.load();
    expect(s.task(child.id)!.deletedAt, isNotNull);
    expect(sel.trash(s).map((t) => t.id), [parent.id]);
    await repo.restore([parent.id]);
    s = await repo.load();
    expect(s.task(child.id)!.deletedAt, isNull);
  });

  test('циклы во вложенности запрещены, перенос родителя переносит детей', () async {
    final a = Task(title: 'A');
    await repo.saveTask(a);
    final b = Task(title: 'B', parentId: a.id);
    await repo.saveTask(b);
    expect(() => repo.moveTask(a.id, setParent: true, parentId: b.id), throwsA(isA<CycleError>()));
    final pr = Project(title: 'Работа');
    await repo.saveProject(pr);
    await repo.moveTask(a.id, projectId: pr.id);
    final s = await repo.load();
    expect(s.task(b.id)!.projectId, pr.id);

    final p1 = Project(title: 'P1');
    await repo.saveProject(p1);
    final p2 = Project(title: 'P2', parentId: p1.id);
    await repo.saveProject(p2);
    p1.parentId = p2.id;
    expect(() => repo.saveProject(p1), throwsA(isA<CycleError>()));
  });

  // wiki zavershit-zadachu: поведение по режимам архивации. `today` — новый день, отметка была вчера.
  Future<Task> doneYesterday() async {
    final t = Task(title: 'Чтение', date: today.addDays(-1));
    await repo.saveTask(t);
    await repo.setDoneToday(t.id, true, today: today.addDays(-1));
    return t;
  }

  test('завершить на сегодня, «Ежедневно»: на следующий день активна с текущей датой', () async {
    final t = await doneYesterday();
    await repo.rollover(today, ArchiveMode.daily);
    final x = (await repo.load()).task(t.id)!;
    expect(x.doneToday, isFalse);
    expect(x.date, today);
  });

  test('завершить на сегодня, «Вручную»: просрочена с исходной датой, архивация даёт текущую', () async {
    final t = await doneYesterday();
    await repo.rollover(today, ArchiveMode.manual);
    var x = (await repo.load()).task(t.id)!;
    expect(x.isOpen, isTrue);
    expect(x.date, today.addDays(-1));
    await repo.archiveCompleted(today: today);
    x = (await repo.load()).task(t.id)!;
    expect((x.date, x.archivedAt, x.doneTodayExpired), (today, null, false));
  });

  test('завершить на сегодня: архивация в тот же день переносит на завтра; «Сразу же» — сразу', () async {
    final a = Task(title: 'A', date: today);
    final b = Task(title: 'B', date: today);
    await repo.saveTask(a);
    await repo.saveTask(b);
    await repo.setDoneToday(a.id, true, today: today);
    await repo.setArchived([a.id], true, today: today);
    await repo.setDoneToday(b.id, true, today: today, archive: ArchiveMode.immediate);
    final s = await repo.load();
    for (final x in [s.task(a.id)!, s.task(b.id)!]) {
      expect((x.date, x.archivedAt, x.doneToday), (today.addDays(1), null, false));
    }
  });

  test('восстановление копии снимает связи с календарём у задач, которых нет в копии', () async {
    final keep = Task(title: 'Была');
    await repo.saveTask(keep);
    final b = Backup(repo, await Directory(p.join(dir.path, 'files')).create());
    final zip = await b.export(appVersion: 'test');
    final later = Task(title: 'Новая');
    await repo.saveTask(later);
    await repo.setCalLink(CalLink(keep.id, 'c', 'e1', 'a', 'b'));
    await repo.setCalLink(CalLink(later.id, 'c', 'e2', 'a', 'b'));
    await b.restore(zip);
    expect((await repo.calLinks()).map((l) => l.taskId), [keep.id]);
  });

  test('резервная копия восстанавливается; битая — отклоняется без изменений', () async {
    final files = await Directory(p.join(dir.path, 'files')).create();
    final t = Task(title: 'В бэкапе', date: today);
    await repo.saveTask(t, tagIds: [], checklist: [ChecklistItem(taskId: t.id, title: 'пункт')]);
    final b = Backup(repo, files);
    final zip = await b.export(appVersion: 'test');

    await repo.softDelete([t.id]);
    await repo.saveTask(Task(title: 'После бэкапа'));
    final rows = await b.restore(zip);
    expect(rows, greaterThan(0));
    var s = await repo.load();
    expect(s.tasks.map((x) => x.title), ['В бэкапе']);
    expect(s.checklist[t.id]!.single.title, 'пункт');

    final broken = List<int>.from(zip)..[zip.length ~/ 2] ^= 0xff;
    await expectLater(b.restore(broken), throwsA(isA<BackupError>()));
    s = await repo.load();
    expect(s.tasks.map((x) => x.title), ['В бэкапе']); // данные не тронуты
  });

  test('дубль копии в общую папку: последние 10; сбой дубля не отменяет копию', () async {
    final b = Backup(repo, Directory(p.join(dir.path, 'files')));
    final bd = Directory(p.join(dir.path, 'backups'));
    final pub = Directory(p.join(dir.path, 'Download', 'Мой планировщик'));
    await repo.saveTask(Task(title: 'В копии'));
    for (var i = 0; i < 12; i++) {
      await b.saveTo(bd, DateTime(2026, 12, 10, 8, i), appVersion: 't', mirror: pub);
    }
    final names = [for (final f in await Backup.list(pub)) p.basename(f.path)];
    expect(names.length, backupKeep);
    expect(names.first, 'planner-2026-12-10-0811.zip');
    // Общая папка недоступна (на её месте файл) — локальная копия всё равно создаётся.
    final blocked = await File(p.join(dir.path, 'blocked')).create();
    final f = await b.saveTo(bd, DateTime(2026, 12, 11, 9, 0), appVersion: 't', mirror: Directory(blocked.path));
    expect(await f.exists(), isTrue);
  });

  test('копии: пустая база не дублируется в общую папку, копии демо не вытесняют обычные', () async {
    final b = Backup(repo, Directory(p.join(dir.path, 'files')));
    final bd = Directory(p.join(dir.path, 'backups')), pub = Directory(p.join(dir.path, 'pub'));
    final scanned = <String>[];
    Backup.onMirrored = (f) => scanned.add(p.basename(f));
    addTearDown(() => Backup.onMirrored = null);
    expect(await b.daily(bd, DateTime(2026, 12, 1, 9, 0), appVersion: 't', mirror: pub), isNotNull);
    expect(await Backup.list(pub), isEmpty);
    await repo.saveTask(Task(title: 'Есть что хранить'));
    await b.daily(bd, DateTime(2026, 12, 2, 9, 0), appVersion: 't', mirror: pub);
    expect(scanned, ['planner-2026-12-02-0900.zip']); // о пустой, которой в папке нет, системе не сообщаем
    for (var i = 0; i < 12; i++) {
      await b.saveTo(bd, DateTime(2026, 12, 3, 9, i), appVersion: 't', mirror: pub, prefix: demoPrefix);
    }
    expect([for (final f in await Backup.list(pub)) p.basename(f.path)], ['planner-2026-12-02-0900.zip']);
    expect((await Backup.list(bd)).length, 2);
    expect((await Backup.list(pub, prefix: demoPrefix)).length, backupKeep);
    // копия демо того же дня не отменяет ежедневную
    expect(await b.daily(bd, DateTime(2026, 12, 3, 10, 0), appVersion: 't', mirror: pub), isNotNull);
  });

  test('копии на устройстве: ежедневная — раз в день, хранятся последние 10', () async {
    final b = Backup(repo, Directory(p.join(dir.path, 'files')));
    final bd = Directory(p.join(dir.path, 'backups'));
    await repo.saveTask(Task(title: 'В копии'));
    expect(await b.daily(bd, DateTime(2026, 12, 9, 9, 30), appVersion: 't'), isNotNull);
    expect(await b.daily(bd, DateTime(2026, 12, 9, 18, 0), appVersion: 't'), isNull);
    for (var i = 0; i < 12; i++) {
      await b.saveTo(bd, DateTime(2026, 12, 10, 8, i), appVersion: 't');
    }
    final names = [for (final f in await Backup.list(bd)) p.basename(f.path)];
    expect(names.length, backupKeep);
    expect(names.first, 'planner-2026-12-10-0811.zip');
    expect(names.last, 'planner-2026-12-10-0802.zip');
    await repo.saveTask(Task(title: 'После копии'));
    await b.restore(await File(p.join(bd.path, names.first)).readAsBytes());
    expect((await repo.load()).tasks.map((x) => x.title), ['В копии']);
  });

  test('поиск: минимум 3 символа, ищет в описании и чек-листе', () async {
    final t = Task(title: 'Купить', notes: 'хлеб и молоко');
    await repo.saveTask(t, checklist: [ChecklistItem(taskId: t.id, title: 'сыр гауда')]);
    final s = await repo.load();
    expect(sel.search(s, 'хл'), isEmpty);
    expect(sel.search(s, 'молок').single.id, t.id);
    expect(sel.search(s, 'гауда').single.id, t.id);
  });
  test('поиск внутри страницы: только среди задач страницы, корзина тоже ищется', () async {
    final a = Task(title: 'Билеты на поезд'), b = Task(title: 'Билеты в кино');
    await repo.saveTask(a);
    await repo.saveTask(b);
    await repo.softDelete([b.id]);
    final s = await repo.load();
    expect(sel.search(s, 'билет').map((t) => t.id), [a.id]); // глобальный — без корзины
    expect(sel.searchIn(s, sel.trash(s), 'билет').map((t) => t.id), [b.id]);
    expect(sel.searchIn(s, [s.task(a.id)!], 'кино'), isEmpty);
  });
  test('удаление секции: задачи в корзину, «Отменить» возвращает всё; из корзины — в проект без секции', () async {
    final pr = Project(title: 'Отпуск');
    await repo.saveProject(pr);
    final sec = Section(projectId: pr.id, title: 'Документы');
    await repo.saveSection(sec);
    final t = Task(title: 'Паспорт', projectId: pr.id, sectionId: sec.id);
    await repo.saveTask(t);
    final kid = Task(title: 'Фото', projectId: pr.id, parentId: t.id);
    await repo.saveTask(kid);

    final ids = await repo.deleteSection(sec.id);
    expect(ids.toSet(), {t.id, kid.id});
    var s = await repo.load();
    expect(s.sections, isEmpty);
    expect(s.task(t.id)!.deletedAt, isNotNull);

    await repo.restoreSection(sec.id, ids);
    s = await repo.load();
    expect(s.sections.single.id, sec.id);
    expect(s.task(t.id)!.deletedAt, isNull);
    expect(s.task(t.id)!.sectionId, sec.id);

    await repo.deleteSection(sec.id);
    await repo.restore([t.id]);
    s = await repo.load();
    expect((s.task(t.id)!.deletedAt, s.task(t.id)!.sectionId, s.task(t.id)!.projectId), (null, null, pr.id));
  });

  test('избранное: порядок, перестановка, удалённое скрыто, снятие', () async {
    final pr = Project(title: 'P'), t = Task(title: 'T'), g = Tag(title: 'G');
    await repo.saveProject(pr);
    await repo.saveTask(t);
    await repo.saveTag(g);
    final sec = Section(projectId: pr.id, title: 'S');
    await repo.saveSection(sec);
    for (final (ty, id) in [('task', t.id), ('project', pr.id), ('section', sec.id), ('tag', g.id)]) {
      await repo.setFavorite(ty, id, true);
    }
    expect(sel.favoriteItems(await repo.load()).map((f) => f.title), ['T', 'P', 'S', 'G']);

    await repo.reorderFavorites(['tag:${g.id}', 'task:${t.id}', 'project:${pr.id}', 'section:${sec.id}']);
    expect(sel.favoriteItems(await repo.load()).map((f) => f.title), ['G', 'T', 'P', 'S']);

    await repo.softDelete([t.id]);
    await repo.deleteSection(sec.id);
    await repo.setFavorite('tag', g.id, false);
    expect(sel.favoriteItems(await repo.load()).map((f) => f.title), ['P']);
  });

  test('подзадачи: восстановление и вложение по wiki, запрет циклов', () async {
    final a = Task(title: 'A'), b = Task(title: 'B', parentId: a.id), c = Task(title: 'C');
    for (final x in [a, b, c]) {
      await repo.saveTask(x);
    }
    // удалили ребёнка, родитель жив → восстановление сохраняет связь
    await repo.softDelete([b.id]);
    await repo.restore([b.id]);
    expect((await repo.load()).task(b.id)!.parentId, a.id);
    // удалили родителя (с ребёнком), восстановили сначала ребёнка → отдельная задача
    await repo.softDelete([a.id]);
    await repo.restore([b.id]);
    var s = await repo.load();
    expect((s.task(b.id)!.parentId, s.task(b.id)!.deletedAt), (null, null));
    expect(s.task(a.id)!.deletedAt, isNotNull);
    await repo.restore([a.id]);
    s = await repo.load();
    // куда можно вложить A: не в себя и не в своих потомков
    await repo.moveTask(c.id, parentId: a.id, setParent: true);
    s = await repo.load();
    expect(sel.nestTargets(s, {a.id}).map((t) => t.title), ['B']);
    expect(sel.nestTargets(s, {c.id}).map((t) => t.title).toSet(), {'A', 'B'});
    expect(() => repo.moveTask(a.id, parentId: c.id, setParent: true), throwsA(isA<CycleError>()));
  });

  test('вложенные проекты: удаление с детьми, восстановление по wiki, дерево, циклы', () async {
    final a = Project(title: 'A'), b = Project(title: 'B', parentId: a.id), c = Project(title: 'C', parentId: b.id);
    for (final x in [a, b, c]) {
      await repo.saveProject(x);
    }
    final tb = Task(title: 'tb', projectId: b.id);
    await repo.saveTask(tb);
    var s = await repo.load();
    expect(projectTreeRows(s, {}).map((r) => r.project.title), ['A']);
    expect(projectTreeRows(s, {a.id, b.id}).map((r) => (r.project.title, r.depth)), [('A', 0), ('B', 1), ('C', 2)]);
    expect(canNestProject(s, a.id, c.id), isFalse);
    expect(canNestProject(s, c.id, null), isTrue);
    await expectLater(repo.saveProject(a..parentId = c.id), throwsA(isA<CycleError>()));
    a.parentId = null;
    // удалили ребёнка — родитель жив; восстановили — связь на месте
    await repo.setProjectState(c.id, deleted: true);
    await repo.restoreProject(c.id);
    expect((await repo.load()).project(c.id)!.parentId, b.id);
    // удалили родителя — уходят B и C с задачами
    await Future<void>.delayed(const Duration(milliseconds: 3));
    await repo.setProjectState(a.id, deleted: true);
    s = await repo.load();
    expect(trashProjects(s).map((p) => p.title).toSet(), {'A', 'B', 'C'});
    expect(s.task(tb.id)!.deletedAt, isNotNull);
    // восстановили родителя — вернулись все и задачи
    await repo.restoreProject(a.id);
    s = await repo.load();
    expect([for (final x in [a, b, c]) s.project(x.id)!.deletedAt], [null, null, null]);
    expect(s.task(tb.id)!.deletedAt, isNull);
    // ребёнок раньше родителя — связь рвётся
    await Future<void>.delayed(const Duration(milliseconds: 3));
    await repo.setProjectState(a.id, deleted: true);
    await repo.restoreProject(b.id);
    s = await repo.load();
    expect((s.project(b.id)!.parentId, s.project(c.id)!.deletedAt), (null, null));
    // удалить навсегда — вместе с задачами
    await repo.purgeProject(b.id);
    s = await repo.load();
    expect((s.project(b.id), s.project(c.id), s.task(tb.id)), (null, null, null));
  });

  test('архив проектов: с подпроектами, старый архив задач не трогается, пауза повтора, удаление архивного', () async {
    final a = Project(title: 'A'), b = Project(title: 'B', parentId: a.id);
    await repo.saveProject(a);
    await repo.saveProject(b);
    final open = Task(title: 'open', projectId: b.id), old = Task(title: 'old', projectId: a.id), gone = Task(title: 'gone', projectId: a.id);
    final rep = Task(title: 'rep', projectId: a.id, date: today);
    for (final t in [open, old, gone, rep]) {
      await repo.saveTask(t);
    }
    await repo.setRepeat(rep.id, RecurrenceRule(freq: Freq.daily, start: today), today: today);
    await repo.materializeAll(today);
    await repo.setDone(old.id, true, today: today);
    await repo.setArchived([old.id], true, today: today);
    await repo.softDelete([gone.id]);
    await Future<void>.delayed(const Duration(milliseconds: 3));

    await repo.setProjectState(a.id, archived: true);
    var s = await repo.load();
    expect(archivedProjects(s).map((p) => p.title), ['A']); // B уехал вместе с A
    expect(s.activeProjects, isEmpty);
    expect(s.task(open.id)!.archivedAt, isNotNull);
    expect(sel.archive(s).map((t) => t.title), ['old']); // задачи проекта — не в архиве задач
    expect(s.task(gone.id)!.archivedAt, isNull); // корзину не трогаем
    // повтор на паузе: экземпляры не досоздаются
    final before = s.tasks.where((t) => t.isInstance).length;
    expect(await repo.materializeAll(today.addDays(100)), 0);

    await repo.setProjectState(a.id, archived: false);
    s = await repo.load();
    expect((s.project(a.id)!.archivedAt, s.project(b.id)!.archivedAt, s.task(open.id)!.archivedAt), (null, null, null));
    expect(s.task(old.id)!.archivedAt, isNotNull); // был в архиве до проекта — там и остался
    expect(s.tasks.where((t) => t.isInstance).length, before);

    // удаление архивного проекта: проект в корзину, ранее заархивированные задачи — в архиве задач
    await Future<void>.delayed(const Duration(milliseconds: 3));
    await repo.setProjectState(a.id, archived: true);
    await repo.setProjectState(a.id, deleted: true);
    s = await repo.load();
    expect((s.project(a.id)!.archivedAt, s.project(a.id)!.deletedAt != null), (null, true));
    expect(s.task(open.id)!.deletedAt, isNotNull);
    expect((s.task(old.id)!.deletedAt, s.task(old.id)!.archivedAt != null), (null, true));
    // задача, удалённая до проекта, не воскресает вместе с ним
    await repo.restoreProject(a.id);
    s = await repo.load();
    expect((s.task(open.id)!.deletedAt, s.task(gone.id)!.deletedAt != null), (null, true));
  });

  test('копировать/вставить: задачи с подзадачами и чек-листом, секция, секция → проект', () async {
    final a = Project(title: 'A'), b = Project(title: 'B');
    await repo.saveProject(a);
    await repo.saveProject(b);
    final sec = Section(projectId: a.id, title: 'Шаблон');
    await repo.saveSection(sec);
    final t = Task(title: 't', projectId: a.id, sectionId: sec.id);
    await repo.saveTask(t, checklist: [ChecklistItem(taskId: t.id, title: 'c')]);
    final k = Task(title: 'k', projectId: a.id, parentId: t.id);
    await repo.saveTask(k);
    final r = Task(title: 'r', projectId: a.id, sectionId: sec.id);
    await repo.saveTask(r);
    await repo.setRepeat(r.id, RecurrenceRule(freq: Freq.daily, start: today), today: today);

    // Ребёнок вместе с родителем не дублируется; повтор не переносится.
    final ids = await repo.pasteTasks([t.id, k.id, r.id], projectId: b.id);
    var s = await repo.load();
    expect(ids.length, 2);
    final ct = s.task(ids[0])!, cr = s.task(ids[1])!;
    expect((ct.projectId, ct.sectionId, ct.title), (b.id, null, 't'));
    expect(s.tasks.where((x) => x.parentId == ct.id && x.projectId == b.id).length, 1);
    expect(s.checklist[ct.id]?.length, 1);
    expect((cr.seriesId, cr.isTemplate), (null, false));

    // Секция: новая секция в B, шаблон повтора → одна разовая копия, экземпляры не копируются.
    final ns = await repo.pasteSection(sec.id, b.id);
    s = await repo.load();
    final inNs = s.tasks.where((x) => x.sectionId == ns && x.deletedAt == null).toList();
    expect(inNs.map((x) => x.title).toSet(), {'t', 'r'});
    expect(inNs.every((x) => x.seriesId == null), true);

    // Секция → проект: задачи (с подзадачей) уходят в новый проект, секция исчезает.
    final pid = await repo.sectionToProject(sec.id);
    s = await repo.load();
    expect(s.project(pid)!.title, 'Шаблон');
    expect(s.sections.any((x) => x.id == sec.id), false);
    expect((s.task(t.id)!.projectId, s.task(t.id)!.sectionId, s.task(k.id)!.projectId), (pid, null, pid));
  });

  test('связи с календарём телефона: запись, замена, удаление, wipe (#60)', () async {
    await repo.setCalLink(const CalLink('t1', 'c', 'e1', 'a', 'b'));
    await repo.setCalLink(const CalLink('t1', 'c', 'e2', 'a2', 'b2'));
    await repo.setCalLink(const CalLink('t2', 'c', 'e3', 'x', 'y'));
    expect([for (final l in await repo.calLinks()) '${l.taskId}:${l.eventId}:${l.eventFp}'], unorderedEquals(['t1:e2:b2', 't2:e3:y']));
    await repo.dropCalLink('t2');
    expect((await repo.calLinks()).single.taskId, 't1');
    await repo.wipe();
    expect(await repo.calLinks(), isEmpty);
  });

  test('копия задачи забирает место (#49)', () async {
    final t = Task(title: 'Гео');
    await repo.saveTask(t);
    await repo.setGeo(t.id, {'label': 'Дом', 'lat': 43.2, 'lng': 76.9, 'radius_m': 200, 'on_enter': 0});
    final copy = await repo.duplicate(t.id);
    final g = await repo.geoFor(copy);
    expect((g!['label'], g['radius_m'], g['on_enter']), ('Дом', 200, 0));
    expect(await repo.geoFor(t.id), isNotNull);
  });

  test('вложения: копия в папку, лимит 20, копия задачи делит файл, удаление и чистка', () async {
    final files = await Directory(p.join(dir.path, 'files')).create();
    final src = await File(p.join(dir.path, 'Отчёт.PDF')).writeAsString('abc');
    final t = Task(title: 'С файлом');
    await repo.saveTask(t);
    final a = await repo.attachFile(t.id, src, files);
    expect((a.name, a.size, await File(a.path).readAsString(), p.dirname(a.path)), ('Отчёт.PDF', 3, 'abc', files.path));
    expect((a.ext, a.isImage), ('pdf', false));

    final copy = await repo.duplicate(t.id);
    var s = await repo.load();
    expect(s.attachments[copy]!.single.path, a.path); // тот же файл, не дубль

    await repo.deleteAttachment(a.id);
    expect(await File(a.path).exists(), true); // копия ещё ссылается
    await repo.deleteAttachment(s.attachments[copy]!.single.id);
    expect(await File(a.path).exists(), false);

    for (var i = 0; i < maxAttachments; i++) {
      await repo.attachFile(t.id, src, files);
    }
    await expectLater(repo.attachFile(t.id, src, files), throwsA(isA<AttachError>()));

    await repo.purge([t.id]); // строки удалены каскадом, файлы остались
    await File(p.join(files.path, 'чужой.txt')).writeAsString('x');
    expect(await repo.sweepFiles(files), maxAttachments + 1);
    expect(await files.list().isEmpty, true);
  });

  test('сортировка и размер файлов', () {
    Attachment at(String n, int c) => Attachment(taskId: 't', path: n, name: n, createdAt: c);
    final xs = [at('b.png', 1), at('A.txt', 3), at('c.doc', 2)];
    expect(sortAttachments(xs, AttachSort.az).map((e) => e.name), ['A.txt', 'b.png', 'c.doc']);
    expect(sortAttachments(xs, AttachSort.za).map((e) => e.name), ['c.doc', 'b.png', 'A.txt']);
    expect(sortAttachments(xs, AttachSort.added).map((e) => e.name), ['b.png', 'c.doc', 'A.txt']);
    expect(xs.first.isImage, true);
    expect([fileSizeLabel(505), fileSizeLabel(274842), fileSizeLabel(2306867)], ['505 Б', '268,4 КБ', '2,2 МБ']);
  });

  test('канбан: стандартные колонки, перенос, удаление колонки, подзадачи на доске не видны', () async {
    final pr = Project(title: 'P');
    await repo.saveProject(pr);
    await repo.ensureBoard(pr.id);
    await repo.ensureBoard(pr.id); // повторно — без дублей
    var s = await repo.load();
    expect(boardColumns(s, pr.id).map((c) => c.title), ['Новые', 'В работе', 'Готово']);

    await repo.addColumn(pr.id, 'На контроле', 2);
    s = await repo.load();
    final cols = boardColumns(s, pr.id);
    expect(cols.map((c) => c.title), ['Новые', 'В работе', 'На контроле', 'Готово']);

    final a = Task(title: 'a', projectId: pr.id), sub = Task(title: 'sub', projectId: pr.id, parentId: a.id);
    await repo.saveTask(a);
    await repo.saveTask(sub);
    s = await repo.load();
    expect(cardColumn(s, pr.id, a.id), cols.first.id); // без привязки — в первой
    expect(columnTasks(s, pr.id, cols.first.id, [a, sub]).map((t) => t.title), ['a']);

    await repo.setCard(pr.id, a.id, cols[2].id);
    await repo.setCard(pr.id, a.id, cols[3].id); // повторный перенос заменяет привязку
    s = await repo.load();
    expect(cardColumn(s, pr.id, a.id), cols[3].id);
    expect(columnTasks(s, pr.id, cols.first.id, [a]), isEmpty);
  });

  test('канбан: удалённая колонка отдаёт задачи первой, доска «Сегодня» независима, удаление проекта чистит доску', () async {
    final pr = Project(title: 'P');
    await repo.saveProject(pr);
    await repo.ensureBoard(pr.id);
    await repo.ensureBoard(todayBoard);
    final t = Task(title: 't', projectId: pr.id);
    await repo.saveTask(t);
    var s = await repo.load();
    final cols = boardColumns(s, pr.id), tcols = boardColumns(s, todayBoard);
    await repo.setCard(pr.id, t.id, cols[1].id);
    await repo.setCard(todayBoard, t.id, tcols[2].id);
    s = await repo.load();
    expect(cardColumn(s, pr.id, t.id), cols[1].id);
    expect(cardColumn(s, todayBoard, t.id), tcols[2].id);

    await repo.reorderColumns([cols[0].id, cols[2].id, cols[1].id]);
    await repo.renameColumn(cols[1].id, 'Делаю');
    await repo.deleteColumn(cols[1].id);
    s = await repo.load();
    expect(boardColumns(s, pr.id).map((c) => c.title), ['Новые', 'Готово']);
    expect(cardColumn(s, pr.id, t.id), cols[0].id);
    expect(cardColumn(s, todayBoard, t.id), tcols[2].id);

    await repo.purgeProject(pr.id);
    s = await repo.load();
    expect(boardColumns(s, pr.id), isEmpty);
    expect(boardColumns(s, todayBoard).length, 3);
  });

  test('«Забыл пароль»: wipe стирает задачи, проекты и настройки, база остаётся рабочей', () async {
    final pr = Project(title: 'Дом');
    await repo.saveProject(pr);
    await repo.saveTask(Task(title: 'Секрет', projectId: pr.id));
    await repo.setSetting('lockHash', 'x:y');
    await repo.wipe();
    final s = await repo.load();
    expect(s.tasks, isEmpty);
    expect(s.projects, isEmpty);
    expect(s.setting('lockHash', ''), '');
    await repo.saveTask(Task(title: 'Новая'));
    expect((await repo.load()).tasks.single.title, 'Новая');
  });
}
