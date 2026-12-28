import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../core/app_lock.dart';
import '../core/dates.dart';
import '../core/model.dart' hide Priority;
import '../core/reminders_plan.dart';
import '../core/store.dart';
import '../data/repo.dart';
import 'env.dart';
import '../core/i18n.dart';

const chReminders = 'reminders_v1';
const chAlarms = 'alarms_v1';
const chDownloads = 'downloads_v1';
const payloadModels = 'models'; // тап — экран «Способ голосового ввода»
const actDone = 'done';
const actSnooze = 'snooze';

/// Ответ уведомления, обработанный в UI (переход к задаче / экран будильника).
class NotifTap {
  final String taskId;
  final bool alarm;
  final int? id; // id уведомления — экран будильника снимает его (и звук)
  final String payload;
  NotifTap(this.taskId, this.alarm, {this.id, this.payload = ''});
}

class Notifier {
  static final plugin = FlutterLocalNotificationsPlugin();
  static final taps = StreamController<NotifTap>.broadcast();
  static NotifTap? launchTap;
  static bool _inited = false;
  static String? lastError;

  static Future<void> initTimeZone() async {
    tzdata.initializeTimeZones();
    try {
      final info = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(info.identifier));
    } catch (_) {
      // Неизвестный пояс — остаёмся в UTC-местоположении; «плавающие» задачи считаются через DateTime.
    }
  }

  static Future<void> init({bool background = false}) async {
    if (_inited) return;
    _inited = true;
    await initTimeZone();
    final darwinCat = DarwinNotificationCategory('task', actions: [
      DarwinNotificationAction.plain(actDone, tr('Выполнить')),
      DarwinNotificationAction.plain(actSnooze, tr('Отложить')),
    ]);
    await plugin.initialize(
      settings: InitializationSettings(
        android: const AndroidInitializationSettings('@drawable/ic_stat_notify'),
        iOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
          notificationCategories: [darwinCat],
        ),
      ),
      onDidReceiveNotificationResponse: _onForegroundResponse,
      onDidReceiveBackgroundNotificationResponse: onBackgroundNotificationResponse,
    );
    if (Platform.isAndroid) {
      final a = plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      await a?.createNotificationChannel(AndroidNotificationChannel(chReminders, tr('Напоминания'),
          description: tr('Напоминания о задачах'), importance: Importance.high));
      await a?.createNotificationChannel(AndroidNotificationChannel(chAlarms, tr('Напоминания-будильник'),
          description: tr('Настойчивые напоминания со звуком будильника'),
          importance: Importance.max,
          audioAttributesUsage: AudioAttributesUsage.alarm,
          vibrationPattern: Int64List.fromList([0, 600, 400, 600, 400, 600])));
      await a?.createNotificationChannel(AndroidNotificationChannel(chDownloads, tr('Загрузки'),
          description: tr('Прогресс загрузки моделей голосового ввода'), importance: Importance.low));
    }
    if (!background) {
      final launch = await plugin.getNotificationAppLaunchDetails();
      final r = launch?.notificationResponse;
      if (launch?.didNotificationLaunchApp == true && r?.payload != null) {
        final tap = _parse(r!.payload!, r.id);
        if (r.actionId == null) launchTap = tap;
      }
    }
  }

  static NotifTap _parse(String payload, [int? id]) {
    final parts = payload.split('|');
    return NotifTap(parts.first, parts.length > 2 && parts[2] == 'a', id: id, payload: payload);
  }

  /// Кнопки экрана будильника — те же действия, что в шторке.
  static Future<void> act(NotifTap t, String actionId) => handleAction(NotificationResponse(
      notificationResponseType: NotificationResponseType.selectedNotificationAction, id: t.id, actionId: actionId, payload: t.payload));

  static const _lock = MethodChannel('dev.myplanner/lock');

  /// Телефон заблокирован (экран будильника показан поверх блокировки).
  static Future<bool> isLocked() async => Platform.isAndroid && (await _lock.invokeMethod<bool>('isLocked') ?? false);

  /// Снять показ поверх блокировки; если телефон заблокирован — уйти под экран блокировки.
  static Future<void> releaseLock() async {
    if (Platform.isAndroid) await _lock.invokeMethod('release');
  }

  static Future<void> _onForegroundResponse(NotificationResponse r) async {
    if (r.actionId == actDone || r.actionId == actSnooze) {
      await handleAction(r);
      onDataChanged?.call();
      return;
    }
    if (r.payload == payloadModels) {
      taps.add(NotifTap(payloadModels, false));
      return;
    }
    if (r.payload != null) {
      final repo = await Env.repo();
      final t = _parse(r.payload!, r.id);
      await repo.logReminder(t.taskId, (await repo.load()).task(t.taskId)?.title ?? '', nowMs(), 'opened');
      taps.add(t);
    }
  }

  /// Вызывается UI после фоновых изменений, чтобы перечитать данные.
  static VoidCallback? onDataChanged;

  static Future<void> handleAction(NotificationResponse r) async {
    final payload = r.payload;
    if (payload == null) return;
    final parts = payload.split('|');
    final taskId = parts.first, key = parts.length > 1 ? parts[1] : 'n';
    final repo = await Env.repo();
    final store = await repo.load();
    final title = store.task(taskId)?.title ?? '';
    if (r.actionId == actDone) {
      final mode = ArchiveMode.values.byName(store.setting('archiveMode', 'manual'));
      await repo.setDone(taskId, true, today: LocalDate.today(), archive: mode);
      await repo.logReminder(taskId, title, nowMs(), 'done');
    } else if (r.actionId == actSnooze) {
      final min = int.tryParse(store.setting('snoozeMin', '10')) ?? 10;
      await repo.addSnooze(taskId, '$key@${nowMs()}', nowMs() + min * 60000);
      await repo.logReminder(taskId, title, nowMs(), 'snoozed $min');
    }
    if (r.id != null) await plugin.cancel(id: r.id!);
    await reconcile(repo);
  }

  static int _toUtc(LocalDate d, LocalTime t, String? zone) {
    if (zone != null) {
      try {
        return tz.TZDateTime(tz.getLocation(zone), d.year, d.month, d.day, t.hour, t.minute).millisecondsSinceEpoch;
      } catch (_) {}
    }
    return deviceToUtc(d, t, zone);
  }

  static NotificationDetails _details(PlannedNotification n) {
    final actions = [
      AndroidNotificationAction(actDone, tr('Выполнить'), cancelNotification: true),
      AndroidNotificationAction(actSnooze, tr('Отложить'), cancelNotification: true),
    ];
    final android = n.alarm
        ? AndroidNotificationDetails(chAlarms, tr('Напоминания-будильник'),
            importance: Importance.max,
            priority: Priority.max,
            category: AndroidNotificationCategory.alarm,
            fullScreenIntent: true,
            audioAttributesUsage: AudioAttributesUsage.alarm,
            // FLAG_INSISTENT = 4: звук повторяется, пока уведомление не обработано
            additionalFlags: Int32List.fromList([4]),
            autoCancel: false,
            ongoing: true,
            visibility: NotificationVisibility.public,
            actions: actions)
        : AndroidNotificationDetails(chReminders, tr('Напоминания'),
            importance: Importance.high,
            priority: Priority.high,
            category: AndroidNotificationCategory.reminder,
            visibility: NotificationVisibility.private,
            actions: actions);
    return NotificationDetails(
      android: android,
      iOS: DarwinNotificationDetails(
        categoryIdentifier: 'task',
        interruptionLevel: n.alarm ? InterruptionLevel.timeSensitive : InterruptionLevel.active,
      ),
    );
  }

  static Completer<void>? _running;

  /// Снять ещё не сработавшие, чтобы следующая сверка поставила их заново (сменился текст — скрытие названий).
  static Future<void> rescheduleAll(Repo repo) async {
    final now = nowMs();
    final ids = [for (final e in (await repo.scheduled()).entries) if (e.value.$2 > now) e.key];
    for (final id in ids) {
      await plugin.cancel(id: id);
    }
    await repo.replaceScheduled(ids, const []);
  }

  /// Сверка: отменяет устаревшие, ставит недостающие. Идемпотентна, сериализована.
  static Future<int> reconcile(Repo repo, {Store? store}) async {
    while (_running != null) {
      await _running!.future;
    }
    _running = Completer<void>();
    try {
      final s = store ?? await repo.load();
      final now = nowMs();
      final current = await repo.scheduled();
      // Всё, что было поставлено и уже наступило, — сработало: пишем в историю.
      final fired = <int>[];
      for (final e in current.entries) {
        if (e.value.$2 <= now) {
          fired.add(e.key);
          final row = await repo.db.query('scheduled_notifications', where: 'notif_id = ?', whereArgs: [e.key]);
          final taskId = row.isEmpty ? null : row.first['task_id'] as String?;
          await repo.logReminder(taskId, s.task(taskId ?? '')?.title ?? '', e.value.$2, 'fired');
        }
      }
      for (final id in fired) {
        current.remove(id);
      }
      await repo.replaceScheduled(fired, const []);
      await repo.dropPastSnoozes(now);
      final limit = Platform.isIOS ? 60 : 400; // iOS: не больше 64 ожидающих; оставляем запас
      final plan = planNotifications(s,
          nowUtc: now, limit: limit, snoozes: await repo.snoozes(), toUtc: _toUtc, enabled: s.flag('notificationsEnabled', true), hideTitles: hideNotifTitles(s));
      final diff = diffNotifications(plan, current);
      for (final id in diff.cancel) {
        await plugin.cancel(id: id);
      }
      // Сработавшие уже не в таблице запланированных — снимаем из шторки по активным уведомлениям.
      try {
        final shown = (await plugin.getActiveNotifications()).map((n) => n.id).whereType<int>();
        for (final id in staleShown(s, shown)) {
          await plugin.cancel(id: id);
        }
      } catch (e) {
        debugPrint('active notifications: $e');
      }
      final added = <(int, String, String, int)>[];
      var exactOk = true;
      if (Platform.isAndroid) {
        exactOk = await plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.canScheduleExactNotifications() ?? true;
      }
      for (final n in diff.schedule) {
        try {
          await plugin.zonedSchedule(
            id: n.notifId,
            scheduledDate: tz.TZDateTime.fromMillisecondsSinceEpoch(tz.UTC, n.fireAtUtc),
            notificationDetails: _details(n),
            androidScheduleMode: n.alarm
                ? AndroidScheduleMode.alarmClock
                : (exactOk ? AndroidScheduleMode.exactAllowWhileIdle : AndroidScheduleMode.inexactAllowWhileIdle),
            title: n.title,
            body: n.body,
            payload: '${n.taskId}|${n.key}|${n.alarm ? 'a' : 'n'}',
          );
          added.add((n.notifId, n.key, n.taskId, n.fireAtUtc));
        } catch (e) {
          lastError = '$e';
          debugPrint('schedule failed: $e');
        }
      }
      await repo.replaceScheduled(diff.cancel, added);
      return plan.length;
    } finally {
      final c = _running!;
      _running = null;
      c.complete();
    }
  }

  /// Категории уведомлений (wiki uvedomleniya, «Что делать, если уведомления не приходят»): канал → включён ли в системе.
  /// null — не Android. Пустая карта — разрешения на уведомления нет вовсе.
  static Future<Map<String, bool>?> channelStatus() async {
    if (!Platform.isAndroid) return null;
    final a = plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    if (a == null) return null;
    if (await a.areNotificationsEnabled() != true) return {};
    final chs = await a.getNotificationChannels() ?? const [];
    return {for (final c in chs) c.id: c.importance != Importance.none};
  }

  /// Системный экран уведомлений приложения (там же и категории).
  static Future<void> openSystemSettings() async =>
      plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.openAppNotificationSettings();

  static const _system = MethodChannel('dev.myplanner/system');

  /// Диагностика (Android): разрешение, точные будильники, полный экран, батарея, фон. Ключ → в порядке ли.
  static Future<Map<String, bool>> diagnose() async {
    if (!Platform.isAndroid) return {};
    final a = android!;
    final nat = Map<String, bool>.from(await _system.invokeMethod<Map>('diag') ?? const {});
    return {
      'permission': await a.areNotificationsEnabled() ?? false,
      'exact': await a.canScheduleExactNotifications() ?? false,
      ...nat,
    };
  }

  /// Открыть системный экран исправления: fullScreen | battery | app.
  static Future<void> openSystem(String what) => _system.invokeMethod('open', what);

  static Future<void> showTest({bool alarm = false, int delaySec = 0}) async {
    final n = PlannedNotification('test', 'test', nowMs() + delaySec * 1000, alarm ? tr('Проверка будильника') : tr('Проверочное уведомление'),
        delaySec == 0 ? tr('Уведомления работают') : tr('Запланировано через {0} с', [delaySec]), alarm);
    if (delaySec == 0) {
      await plugin.show(id: 999001, title: n.title, body: n.body, notificationDetails: _details(n), payload: 'test|test|${alarm ? 'a' : 'n'}');
    } else {
      await plugin.zonedSchedule(
        id: 999002,
        scheduledDate: tz.TZDateTime.fromMillisecondsSinceEpoch(tz.UTC, n.fireAtUtc),
        notificationDetails: _details(n),
        androidScheduleMode: alarm ? AndroidScheduleMode.alarmClock : AndroidScheduleMode.exactAllowWhileIdle,
        title: n.title,
        body: n.body,
        payload: 'test|test|${alarm ? 'a' : 'n'}',
      );
    }
  }

  /// Концы интервалов Помодоро: отменить прежние и поставить [ends] (момент UTC, заголовок, текст).
  /// Свой диапазон id, мимо scheduled_notifications; без payload — нажатие просто открывает приложение.
  static Future<void> setPomodoro(List<(int, String, String)> ends) async {
    for (var i = 0; i < 8; i++) {
      await plugin.cancel(id: 999100 + i);
    }
    final exactOk = !Platform.isAndroid || (await android?.canScheduleExactNotifications() ?? true);
    for (var i = 0; i < ends.length && i < 8; i++) {
      final (at, title, body) = ends[i];
      try {
        await plugin.zonedSchedule(
          id: 999100 + i,
          scheduledDate: tz.TZDateTime.fromMillisecondsSinceEpoch(tz.UTC, at),
          notificationDetails: NotificationDetails(
            android: AndroidNotificationDetails(chReminders, tr('Напоминания'),
                importance: Importance.high, priority: Priority.high, category: AndroidNotificationCategory.alarm),
            iOS: DarwinNotificationDetails(interruptionLevel: InterruptionLevel.timeSensitive),
          ),
          androidScheduleMode: exactOk ? AndroidScheduleMode.exactAllowWhileIdle : AndroidScheduleMode.inexactAllowWhileIdle,
          title: title,
          body: body,
        );
      } catch (e) {
        lastError = '$e';
      }
    }
  }

  /// Загрузка модели голоса в шторке (wiki golosovoy-vvod): [percent] — идёт загрузка, null — убрать,
  /// [done] — «готово», тап открывает экран моделей.
  static Future<void> modelDownload(String language, {int? percent, bool done = false}) async {
    const id = 999200;
    try {
      if (percent == null && !done) return await plugin.cancel(id: id);
      await plugin.show(
        id: id,
        title: done ? tr('Модель «{0}» загружена', [language]) : tr('Загрузка модели «{0}»', [language]),
        body: done ? tr('Нажмите, чтобы выбрать способ голосового ввода') : '$percent%',
        payload: payloadModels,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(chDownloads, tr('Загрузки'),
              importance: Importance.low,
              priority: Priority.low,
              onlyAlertOnce: true,
              ongoing: !done,
              autoCancel: done,
              showProgress: !done,
              maxProgress: 100,
              progress: percent ?? 0),
        ),
      );
    } catch (e) {
      lastError = '$e'; // нет разрешения на уведомления — загрузка идёт и без шторки
    }
  }

  static AndroidFlutterLocalNotificationsPlugin? get android =>
      plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  static Future<bool> requestPermission() async {
    if (Platform.isAndroid) return await android?.requestNotificationsPermission() ?? false;
    return await plugin.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()?.requestPermissions(
            alert: true, badge: true, sound: true) ??
        false;
  }
}

/// Действия «Выполнить»/«Отложить» без открытия приложения (отдельный изолят).
@pragma('vm:entry-point')
void onBackgroundNotificationResponse(NotificationResponse r) async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  await Notifier.init(background: true);
  await Notifier.handleAction(r);
}

/// Точка входа для нативного ресивера (смена часового пояса/времени, загрузка, обновление):
/// пересчитывает «плавающие» напоминания без открытия UI.
@pragma('vm:entry-point')
void rescheduleMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  try {
    await Notifier.init(background: true);
    final repo = await Env.repo();
    await repo.materializeAll(LocalDate.today());
    final n = await Notifier.reconcile(repo);
    debugPrint(tr('rescheduleMain: {0}, запланировано {1}', [tz.local.name, n]));
  } finally {
    // Нативный ресивер ждёт этого сигнала, чтобы закрыть движок.
    await const MethodChannel('dev.myplanner/background').invokeMethod('done');
  }
}
