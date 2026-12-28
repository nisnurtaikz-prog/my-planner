import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/widgets.dart';
import 'package:home_widget/home_widget.dart';

import '../core/app_lock.dart';
import '../core/dates.dart';
import '../core/habit_stats.dart';
import '../core/i18n.dart';
import '../core/model.dart';
import '../core/store.dart';
import '../core/widget_data.dart';
import '../data/repo.dart';
import 'env.dart';
import 'notifications.dart';

/// Виджеты рабочего стола Android (wiki android-widgets): «Список задач», «Голосовой ввод», «Статус дня», «Все привычки».
/// Данные — JSON в SharedPreferences плагина home_widget, рисуют нативные виджеты в TaskListWidget.kt.
/// Вид (Настройки → Виджеты): `widgetFolder` — папка списка, `widgetTheme` — system|light|dark, `widgetAlpha` — прозрачность 0…80 %.
/// shortcut: настройки общие для всех виджетов, а не у каждого свои (как в wiki) — для своих нужен нативный экран настройки.
class HomeWidgets {
  static const _names = ['TaskListWidget', 'VoiceWidget', 'DayStatusWidget', 'HabitsWidget'];

  /// Виджеты для «Настройки → Виджеты → Установить виджет» (wiki: экран установки из приложения).
  static Map<String, String> get titles => {
    'TaskListWidget': tr('Список задач'),
    'VoiceWidget': tr('Голосовой ввод'),
    'DayStatusWidget': tr('Статус дня'),
    'HabitsWidget': tr('Все привычки'),
  };

  /// Системный диалог «Добавить на главный экран» (Android 8+, если лаунчер умеет).
  static Future<void> pin(String name) => HomeWidget.requestPinWidget(qualifiedAndroidName: 'dev.myplanner.my_planner.$name');

  /// Снимок для всех виджетов. Ошибка виджета не должна мешать приложению.
  static Future<void> push(Store s, LocalDate day) async {
    if (!Platform.isAndroid) return;
    try {
      final evening = LocalTime.tryParse(s.setting('eveningStart', '18:00')) ?? const LocalTime(18, 0);
      final hide = hideWidgetTitles(s);
      final list = widgetList(s, day, s.setting('widgetFolder', 'today'), eveningStart: evening);
      final items = [
        for (final t in list.tasks)
          {
            'id': t.id,
            'title': hide ? hiddenText : t.title,
            'time': widgetRowTime(t, day).time,
            'late': widgetRowTime(t, day).late,
          },
      ];
      final st = dayStatus(s, day, eveningStart: evening);
      final habits = [
        for (final h in s.habits.where((h) => h.archivedAt == null))
          {'id': h.id, 'title': hide ? hiddenText : h.title, 'color': h.color, 'state': s.habitMarks[h.id]?[day] ?? 0},
      ];
      await HomeWidget.saveWidgetData<String>('texts', jsonEncode({for (final t in widgetTexts) t: tr(t)}));
      await HomeWidget.saveWidgetData<String>('today', jsonEncode(items));
      await HomeWidget.saveWidgetData<String>('listTitle', list.title);
      await HomeWidget.saveWidgetData<String>('listFolder', list.folder);
      await HomeWidget.saveWidgetData<String>('theme', s.setting('widgetTheme', 'system'));
      await HomeWidget.saveWidgetData<int>('alpha', int.tryParse(s.setting('widgetAlpha', '5')) ?? 5);
      await HomeWidget.saveWidgetData<String>('statusDate', '${tr(ruWeekdaysFull[day.weekday - 1])}, ${day.day} ${tr(ruMonthsGen[day.month - 1])}');
      await HomeWidget.saveWidgetData<int>('statusTasks', st.tasks);
      await HomeWidget.saveWidgetData<int>('statusHabits', st.habits);
      await HomeWidget.saveWidgetData<String>('habits', jsonEncode(habits));
      for (final n in _names) {
        await HomeWidget.updateWidget(qualifiedAndroidName: 'dev.myplanner.my_planner.$n');
      }
    } catch (_) {}
  }

  /// Ссылка, с которой открыли приложение из виджета: myplanner://add или myplanner://voice.
  static Future<Uri?> launchUri() async => Platform.isAndroid ? HomeWidget.initiallyLaunchedFromHomeWidget() : null;
  static Stream<Uri?> get clicks => Platform.isAndroid ? HomeWidget.widgetClicked : const Stream.empty();

  static Future<void> init() async {
    if (Platform.isAndroid) await HomeWidget.registerInteractivityCallback(widgetAction);
  }
}

/// Галочка в виджете (myplanner://done?id=…) и кружок привычки (myplanner://habit?id=…): без открытия приложения (отдельный изолят).
@pragma('vm:entry-point')
Future<void> widgetAction(Uri? uri) async {
  final id = uri?.queryParameters['id'];
  if ((uri?.host != 'done' && uri?.host != 'habit') || id == null) return;
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  final repo = await Env.repo();
  var store = await repo.load();
  final day = LocalDate.today();
  if (uri!.host == 'habit') {
    await repo.setHabitMark(id, day, nextMark(store.habitMarks[id]?[day]));
    return HomeWidgets.push(await repo.load(), day);
  }
  if (store.task(id)?.status == TaskStatus.open) {
    final mode = ArchiveMode.values.asNameMap()[store.setting('archiveMode', 'manual')] ?? ArchiveMode.manual;
    await repo.setDone(id, true, today: day, archive: mode);
    store = await repo.load();
  }
  await HomeWidgets.push(store, day);
  // Напоминания выполненной задачи снять сразу, а не при следующем открытии приложения.
  await Notifier.init(background: true);
  await Notifier.reconcile(repo, store: store);
}
