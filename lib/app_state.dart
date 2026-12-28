import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import 'core/app_lock.dart';
import 'core/cal_sync.dart';
import 'core/dates.dart';
import 'core/focus_review.dart';
import 'core/ics.dart';
import 'core/model.dart';
import 'core/store.dart';
import 'data/demo.dart';
import 'data/backup.dart';
import 'data/repo.dart';
import 'services/env.dart';
import 'services/device_calendars.dart';
import 'services/geo.dart';
import 'services/home_widgets.dart';
import 'services/notifications.dart';
import 'services/pomodoro.dart';
import 'services/web_calendars.dart';
import 'ui/tokens.dart';

/// Единственный источник состояния UI: снимок [store] + действия.
/// Каждое действие: запись в БД → перечитать снимок → сверить уведомления.
class AppState extends ChangeNotifier with WidgetsBindingObserver {
  AppState._(this.repo, this.store, this.today);

  Repo repo;
  Store store;
  LocalDate today;
  Timer? _midnight;
  Duration _tzOffset = DateTime.now().timeZoneOffset;

  static Future<AppState> start() async {
    final repo = await Env.repo();
    // Upgrade the earlier Kazakh Google-only selection once; the user can
    // still explicitly select Google afterwards in voice settings.
    var initial = await repo.load();
    if (initial.setting('voiceEngine', 'system') == 'system_kk' && !initial.flag('kkKsc2Migrated', false)) {
      await repo.setSetting('voiceEngine', 'kk_ksc2');
      await repo.setSetting('kkKsc2Migrated', '1');
      initial = await repo.load();
    }
    final s = AppState._(repo, initial, LocalDate.today());
    s.demo = await Env.isDemo();
    await s._newDay();
    s.locked = lockEnabled(s.store);
    // Раньше WidgetsApp: кнопка «Назад» на блокировке не должна листать экраны под ней.
    WidgetsBinding.instance.addObserver(s);
    Notifier.onDataChanged = s.reload;
    s._armMidnight();
    s.pomo = Pomodoro(s);
    return s;
  }

  late final Pomodoro pomo;

  /// Буфер «Копировать → Вставить» (wiki copy-paste): задачи или одна секция. Живёт до закрытия приложения.
  ({bool section, List<String> ids})? clip;

  // ---------------- настройки ----------------

  ArchiveMode get archiveMode => ArchiveMode.values.asNameMap()[store.setting('archiveMode', 'manual')] ?? ArchiveMode.manual;
  /// «Тема как в системе» (wiki: temy) — при первой установке включена.
  bool get themeSystem => store.setting('themeSystem', '1') == '1';
  AppTheme get theme => AppTheme.values.asNameMap()[store.setting('theme', 'dark')] ?? AppTheme.dark;
  int get accent => int.tryParse(store.setting('accent', '0')) ?? 0;
  OverdueMode get overdueMode => OverdueMode.values.asNameMap()[store.setting('overdueMode', 'show')] ?? OverdueMode.show;
  LocalTime get eveningStart => LocalTime.tryParse(store.setting('eveningStart', '18:00')) ?? const LocalTime(18, 0);

  Future<void> setSetting(String k, String v) => run((r) => r.setSetting(k, v));

  // ---------------- пароль на приложение ----------------

  /// Показана блокировка (wiki parol-na-prilozhenie). Холодный запуск с паролем — сразу заблокировано.
  bool locked = false;
  /// Идёт системный диалог биометрии: его пауза — не уход из приложения.
  bool authBusy = false;
  DateTime? _leftAt;

  void unlock() {
    locked = false;
    notifyListeners();
  }

  int get _fails => int.tryParse(store.setting('lockFails', '0')) ?? 0;

  DateTime? get pinBlockedUntil {
    final u = lockedUntil(_fails, DateTime.fromMillisecondsSinceEpoch(int.tryParse(store.setting('lockFailAt', '0')) ?? 0));
    return u != null && u.isAfter(DateTime.now()) ? u : null;
  }

  /// Проверка пароля со счётчиком неверных попыток (он переживает перезапуск).
  Future<bool> checkPin(String pin) async {
    if (pinBlockedUntil != null) return false;
    final ok = await pinMatches(store.setting('lockHash', ''), pin);
    if (ok && _fails == 0) return true;
    await repo.setSetting('lockFails', ok ? '0' : '${_fails + 1}');
    if (!ok) await repo.setSetting('lockFailAt', '${DateTime.now().millisecondsSinceEpoch}');
    store = await repo.load();
    notifyListeners();
    return ok;
  }

  /// Настройка пароля; если от неё зависит текст уведомлений — переставить уже запланированные.
  Future<void> setLock(String k, String v) async {
    final before = hideNotifTitles(store);
    await repo.setSetting(k, v);
    store = await repo.load();
    if (hideNotifTitles(store) != before) await Notifier.rescheduleAll(repo);
    await reload();
  }

  /// «Забыл пароль»: стереть данные на устройстве (пароль — тоже настройка), вложения и копии.
  Future<void> forgetPassword() async {
    await repo.wipe();
    for (final d in [await Env.filesDir(), await Env.backupsDir(), await Env.webcalDir()]) {
      try {
        await d.delete(recursive: true);
      } catch (_) {}
    }
    _leftAt = null;
    locked = false;
    await _newDay();
  }

  @override
  Future<bool> didPopRoute() async => locked;

  // ---------------- демо-режим (#56) ----------------

  /// Показываем демо-базу; свои данные лежат нетронутыми в основной.
  bool demo = false;

  /// Вид (тема, акцент, шрифт) переносится в демо, остальные настройки — свои у каждой базы.
  static const _lookKeys = ['theme', 'themeSystem', 'accent', 'fontSize', 'brightCalendar'];

  Future<void> setDemo(bool on) async {
    final look = {for (final k in _lookKeys) if (store.settings[k] != null) k: store.settings[k]!};
    // Напоминания своих задач на время демо снимаем, при возврате сверка поставит их заново.
    if (on) await Notifier.rescheduleAll(repo);
    // В демо могли вести настоящие задачи: сначала копия, не вышла — исключение, и демо не стирается.
    if (!on) {
      await Backup(repo, await Env.filesDir()).saveTo(await Env.mainBackupsDir(), DateTime.now(),
          appVersion: '1.0.0', mirror: await Env.publicBackupsDir(demo: true), prefix: demoPrefix);
    }
    repo = await Env.setDemo(on);
    demo = on;
    if (on) {
      await seedDemo(repo, LocalDate.today());
      for (final e in look.entries) {
        await repo.setSetting(e.key, e.value);
      }
    }
    store = await repo.load();
    // Демо могли показывать чужому человеку — к своим данным снова через пароль.
    locked = !on && lockEnabled(store);
    _leftAt = null;
    await _newDay();
  }

  // ---------------- фокус и проверка ----------------

  /// Проект в фокусе (wiki rezhim-fokusa); удалён или в архиве — фокуса нет.
  String? get focusId {
    final p = store.project(store.setting('focus', ''));
    return p != null && p.deletedAt == null && p.archivedAt == null ? p.id : null;
  }

  Store? _view;
  Store? _viewOf;

  /// Снимок для списков разделов: при фокусе — только проект фокуса с подпроектами.
  Store get view {
    final f = focusId;
    if (f == null) return store;
    if (!identical(_viewOf, store)) {
      _viewOf = store;
      _view = focusView(store, f);
    }
    return _view!;
  }

  /// Идёт проверка проектов (wiki proverka) — живёт до «Закончить» или закрытия приложения.
  bool reviewing = false;

  void setReviewing(bool v) {
    reviewing = v;
    notifyListeners();
  }

  Future<void> markReviewed(String projectId) => setSetting('reviewed:$projectId', '$today');

  // ---------------- веб-календари (#61) ----------------

  /// Разобранные файлы по id календаря; файлы лежат в [Env.webcalDir].
  final _web = <String, List<IcsEvent>>{};
  Future<void>? _webSync;
  ((LocalDate, LocalDate, Store), List<WebEvent>)? _webMemo;

  List<WebCal> get webCals => WebCal.decode(store.setting('webCals', ''));
  Future<void> saveWebCals(List<WebCal> l) => setSetting('webCals', WebCal.encode(l));

  Future<File> _webFile(String id) async => File(p.join((await Env.webcalDir()).path, '$id.ics'));

  /// События включённых календарей, пересекающие дни [from, to).
  List<WebEvent> webEventsIn(LocalDate from, LocalDate to) {
    final key = (from, to, store);
    if (_webMemo?.$1 == key) return _webMemo!.$2;
    final a = DateTime(from.year, from.month, from.day), b = DateTime(to.year, to.month, to.day);
    final out = [
      for (final c in webCals)
        if (c.on && _web[c.id] != null) ...expandIcs(_web[c.id]!, a, b, calId: c.id, color: c.color),
      ..._devIn(from, to, a, b),
    ]..sort(compareWebEvents);
    _webMemo = (key, out);
    return out;
  }

  void _webChanged() {
    _webMemo = null;
    notifyListeners();
  }

  /// Кэш с диска (база могла смениться: демо, восстановление копии), затем обновление устаревших.
  Future<void> _webStart() async {
    _web.clear();
    for (final c in webCals) {
      try {
        final f = await _webFile(c.id);
        if (await f.exists()) {
          final text = await f.readAsString();
          _web[c.id] = await Isolate.run(() => parseIcs(text));
        }
      } catch (_) {} // битый кэш — скачается заново
    }
    _webChanged();
    await devRefresh();
    await syncWeb();
  }

  /// Подключить по ссылке: сначала скачиваем — нерабочая ссылка не добавляется. Ошибка — [WebCalError].
  Future<void> addWebCal(String raw, int color) async {
    final url = normalizeCalUrl(raw);
    final text = await downloadIcs(url);
    final c = WebCal(id: newId(), url: '$url', name: icsName(text) ?? url.host, color: color, fetchedAt: DateTime.now().millisecondsSinceEpoch);
    await (await _webFile(c.id)).writeAsString(text);
    _web[c.id] = await Isolate.run(() => parseIcs(text));
    await saveWebCals([...webCals, c]);
    _webChanged();
  }

  Future<void> deleteWebCal(String id) async {
    await saveWebCals([for (final c in webCals) if (c.id != id) c]);
    _web.remove(id);
    final f = await _webFile(id);
    if (await f.exists()) await f.delete();
    _webChanged();
  }

  /// Изменить подписку (цвет, «Просмотр»).
  Future<void> updateWebCal(WebCal c) => saveWebCals([for (final x in webCals) x.id == c.id ? c : x]);

  /// Скачать включённые календари: [force] — все, иначе старше 30 минут или без кэша.
  /// Нет сети — остаются прежние события, ошибка видна в настройках.
  Future<void> syncWeb({bool force = false}) async {
    while (_webSync != null) {
      await _webSync;
    }
    final done = Completer<void>();
    _webSync = done.future;
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      final res = <String, ({int at, String error})>{};
      for (final c in webCals) {
        if (!c.on || (!force && _web.containsKey(c.id) && now - c.fetchedAt < 30 * 60000)) continue;
        try {
          final text = await downloadIcs(Uri.parse(c.url));
          final evs = await Isolate.run(() => parseIcs(text));
          await (await _webFile(c.id)).writeAsString(text);
          _web[c.id] = evs;
          res[c.id] = (at: now, error: '');
        } catch (e) {
          res[c.id] = (at: c.fetchedAt, error: '$e');
        }
      }
      if (res.isEmpty) return;
      // Список перечитываем: пока качали, могли поменять цвет или удалить календарь.
      await repo.setSetting('webCals', WebCal.encode([
        for (final c in webCals)
          if (res[c.id] case final r?) (c..fetchedAt = r.at..error = r.error) else c,
      ]));
      store = await repo.load();
      _webChanged();
    } finally {
      _webSync = null;
      done.complete();
    }
  }

  // ---------------- календари телефона (#60) ----------------

  Map<String, DevCalCfg> get devCalCfg => DevCalCfg.decode(store.setting('devCals', ''));
  Future<void> saveDevCalCfg(Map<String, DevCalCfg> m) async {
    await setSetting('devCals', DevCalCfg.encode(m));
    await devRefresh();
  }

  /// Календари телефона (пусто — нет доступа или не Android) и есть ли доступ.
  List<DevCalendar> devCalendars = [];
  bool devGranted = false;
  List<Map> _devRaw = []; // вхождения включённых календарей за [_devRange)
  (LocalDate, LocalDate)? _devRange;
  Future<void>? _devLoad;

  int devColor(String calId) =>
      devCalCfg[calId]?.color ?? devCalendars.where((c) => c.id == calId).firstOrNull?.color ?? 0xFF2196F3;

  Iterable<WebEvent> _devIn(LocalDate from, LocalDate to, DateTime a, DateTime b) {
    final r = _devRange;
    if (devGranted && _devLoad == null && (r == null || from.isBefore(r.$1) || r.$2.isBefore(to))) {
      // Вне загруженного окна (листают Календарь) — догружаем с запасом, пока показываем что есть.
      final lo = r == null || from.isBefore(r.$1) ? from.addDays(-92) : r.$1, hi = r == null || r.$2.isBefore(to) ? to.addDays(92) : r.$2;
      unawaited(devRefresh(lo, hi));
    }
    final cfg = devCalCfg;
    return [
      for (final m in _devRaw)
        // В «Синхронизации» обычные события уже стали задачами — показываем только повторяющиеся.
        if (cfg[m['calId']]?.mode != DevCalMode.sync || m['recurring'] == true)
          if (devEvent(m, devColor(m['calId'] as String)) case final e when e.start.isBefore(b) && (e.end.isAfter(a) || !e.start.isBefore(a))) e,
    ];
  }

  /// Перечитать календари и события (запуск, возврат в приложение, смена режима). Ошибки — как «нет событий».
  Future<void> devRefresh([LocalDate? from, LocalDate? to]) async {
    while (_devLoad != null) {
      await _devLoad;
    }
    final done = Completer<void>();
    _devLoad = done.future;
    try {
      devGranted = await DeviceCalendars.granted();
      devCalendars = devGranted ? await DeviceCalendars.calendars() : [];
      final cfg = devCalCfg;
      final ids = [for (final c in devCalendars) if ((cfg[c.id]?.mode ?? DevCalMode.off) != DevCalMode.off) c.id];
      final lo = from ?? _devRange?.$1 ?? today.addDays(-62), hi = to ?? _devRange?.$2 ?? today.addDays(200);
      _devRaw = ids.isEmpty ? [] : await DeviceCalendars.instances(DateTime(lo.year, lo.month, lo.day), DateTime(hi.year, hi.month, hi.day), ids);
      _devRange = (lo, hi);
    } catch (_) {
      _devRaw = [];
    } finally {
      _devLoad = null;
      done.complete();
    }
    _webChanged();
    _scheduleCalSync();
  }

  // ---------------- синхронизация с календарём телефона (#60, этап 2) ----------------

  Timer? _calTimer;
  bool _calBusy = false;
  String calSyncError = ''; // последняя ошибка, '' — нет (видна в настройках календарей)

  bool get _calSyncOn => devGranted && devCalCfg.values.any((c) => c.mode == DevCalMode.sync && c.sync != null);

  /// После любой записи в базу и при возврате в приложение; пачка правок — одна синхронизация.
  void _scheduleCalSync() {
    if (!_calSyncOn) return;
    _calTimer?.cancel();
    _calTimer = Timer(const Duration(seconds: 2), () => unawaited(calSync()));
  }

  Future<void> calSync() async {
    if (_calBusy) return _scheduleCalSync();
    _calBusy = true;
    var changed = false;
    try {
      devCalendars = await DeviceCalendars.calendars(); // свежий список: пропавший календарь — не «все события удалены»
      final cfg = devCalCfg;
      // Календари с конкретным проектом — раньше «Всех проектов»: задача достаётся первому подходящему.
      final cals = [
        for (final c in devCalendars)
          if (c.writable && cfg[c.id]?.mode == DevCalMode.sync && cfg[c.id]?.sync != null) c,
      ]..sort((x, y) => (cfg[x.id]!.sync!.projectId == null ? 1 : 0) - (cfg[y.id]!.sync!.projectId == null ? 1 : 0));
      if (cals.isEmpty) return;
      final known = {for (final c in devCalendars) c.id};
      final links = await repo.calLinks();
      for (final l in links) {
        if (!known.contains(l.calId)) await repo.dropCalLink(l.taskId); // календарь пропал с телефона
      }
      final claimed = {for (final l in links) if (known.contains(l.calId)) l.taskId};
      final since = DateTime(today.year, today.month, today.day - 30); // старые события задачами не делаем
      for (final c in cals) {
        final sc = cfg[c.id]!.sync!;
        final mine = [for (final l in links) if (l.calId == c.id) l];
        final evs = await DeviceCalendars.events(c.id, since, [for (final l in mine) l.eventId]);
        final ops = planCalSync(
          calId: c.id, cfg: sc, tasks: store.tasks, events: evs, links: mine,
          claimed: claimed.difference({for (final l in mine) l.taskId}), newId: newId,
        );
        for (final op in ops) {
          switch (op) {
            case CreateEvent(:final task, :final data):
              final id = await DeviceCalendars.insert(c.id, data);
              await repo.setCalLink(CalLink(task.id, c.id, id, data.fp, data.fp));
              claimed.add(task.id);
            case UpdateEvent(:final eventId, :final task, :final data):
              await DeviceCalendars.update(eventId, data);
              await repo.setCalLink(CalLink(task.id, c.id, eventId, data.fp, data.fp));
            case DeleteEvent(:final eventId, :final taskId):
              await DeviceCalendars.delete(eventId);
              await repo.dropCalLink(taskId);
            case CreateTask(:final event, :final task, :final taskFp):
              final tag = sc.tagId;
              await repo.saveTask(task, tagIds: tag != null && store.tag(tag) != null ? [tag] : null);
              await repo.setCalLink(CalLink(task.id, c.id, event.id, taskFp, event.data.fp));
              changed = true;
            case UpdateTask(:final event, :final task, :final taskFp):
              await repo.saveTask(task);
              await repo.setCalLink(CalLink(task.id, c.id, event.id, taskFp, event.data.fp));
              changed = true;
            case LostEvent(:final taskId, :final trash):
              if (trash) {
                await repo.softDelete([taskId]);
                changed = true;
              }
              await repo.dropCalLink(taskId);
          }
        }
      }
      calSyncError = '';
    } catch (e) {
      calSyncError = '$e';
    } finally {
      _calBusy = false;
    }
    if (changed) await reload(); // следующая синхронизация после неё ничего не найдёт — петли нет
  }

  // ---------------- действия ----------------

  /// Выполнить запись и обновить всё зависимое. Ошибку пробрасываем — UI покажет снекбар.
  Future<T> run<T>(Future<T> Function(Repo r) action) async {
    final res = await action(repo);
    await reload();
    return res;
  }

  Future<void> reload() async {
    store = await repo.load();
    notifyListeners();
    HomeWidgets.push(store, today);
    GeoService.sync(repo, store);
    _scheduleCalSync();
    // Сверка — десятки вызовов в нативку: UI её не ждёт (иначе старт и закрытие редактора висят на ней).
    // Без store: внутри очереди читает свежую базу, чтобы запоздавшая сверка не поставила устаревшее.
    // Ошибка не роняет UI — видна в диагностике (Notifier.lastError).
    unawaited(Notifier.reconcile(repo).then((_) {}, onError: (Object e) => Notifier.lastError = '$e'));
  }

  /// Чекбокс: открытая → выполнена, выполненная → открыта, отменённая → снова в работе (а не «выполнена»).
  Future<void> toggleDone(Task t) => t.status == TaskStatus.cancelled
      ? run((r) => r.setCancelled(t.id, false))
      : run((r) => r.setDone(t.id, t.status != TaskStatus.done, today: today, archive: archiveMode));

  Future<void> setDoneToday(Task t, bool v) => run((r) => r.setDoneToday(t.id, v, today: today, archive: archiveMode));

  Future<int> archiveCompleted({String? projectId}) => run((r) => r.archiveCompleted(today: today, projectId: projectId));

  Future<Task> saveTask(Task t, {List<String>? tagIds, List<Reminder>? reminders, List<ChecklistItem>? checklist}) =>
      run((r) => r.saveTask(t, tagIds: tagIds, reminders: reminders, checklist: checklist));

  Future<List<String>> softDelete(List<String> ids) => run((r) => r.softDelete(ids));
  Future<void> restore(List<String> ids) => run((r) => r.restore(ids));

  // ---------------- смена дня и пояса ----------------

  /// Полный пересчёт после замены данных (восстановление из копии).
  Future<void> refreshAll() => _newDay();

  Future<void> _newDay() async {
    today = LocalDate.today();
    await repo.rollover(today, archiveMode);
    await repo.materializeAll(today);
    await reload();
    unawaited(_webStart());
  }

  void _armMidnight() {
    _midnight?.cancel();
    final now = DateTime.now();
    final next = DateTime(now.year, now.month, now.day + 1);
    _midnight = Timer(next.difference(now) + const Duration(seconds: 1), () async {
      await _newDay();
      _armMidnight();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.hidden || s == AppLifecycleState.paused) {
      if (!locked && !authBusy) _leftAt ??= DateTime.now();
      return;
    }
    if (s != AppLifecycleState.resumed) return;
    if (_leftAt != null &&
        needsLock(enabled: lockEnabled(store), leftAt: _leftAt, now: DateTime.now(),
            delayMin: int.tryParse(store.setting('lockDelay', lockDelayDefault)) ?? 1)) {
      locked = true;
      notifyListeners();
    }
    _leftAt = null;
    pomo.tick(); // интервалы, закончившиеся в фоне, — в статистику
    // Пока приложение спало, мог смениться день (таймер не тикает в фоне) или пояс (перелёт).
    () async {
      final offset = DateTime.now().timeZoneOffset;
      if (offset != _tzOffset) {
        _tzOffset = offset;
        await Notifier.initTimeZone();
      }
      if (LocalDate.today() != today) {
        await _newDay();
      } else {
        await reload();
        unawaited(syncWeb());
        unawaited(devRefresh());
      }
      _armMidnight();
    }();
  }

  @override
  void dispose() {
    _midnight?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
