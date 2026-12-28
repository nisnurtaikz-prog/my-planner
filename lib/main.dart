import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show LicenseRegistry, LicenseEntryWithLineBreaks;
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'app_state.dart';
import 'core/i18n.dart';
import 'data/backup.dart';
import 'services/env.dart';
import 'services/home_widgets.dart';
import 'services/notifications.dart';
import 'ui/app_lock.dart';
import 'ui/settings.dart' show fontSizes;
import 'ui/shell.dart';
import 'ui/tokens.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(['Kazakh ASR: akuzdeuov/whisper-base.kk (ISSAI KSC2)'],
        await rootBundle.loadString('assets/licenses/kazakh-asr-apache-2.0.txt'));
    yield LicenseEntryWithLineBreaks(['OpenAI Whisper'], await rootBundle.loadString('assets/licenses/whisper-mit.txt'));
  });
  final props = await rootBundle.loadString('app.properties');
  final name = RegExp(r'^app\.name=(.*)$', multiLine: true).firstMatch(props)?.group(1)?.trim() ?? '';
  try {
    await Notifier.init();
  } catch (e) {
    Notifier.lastError = '$e'; // без уведомлений приложение всё равно должно открыться
  }
  final app = await AppState.start();
  HomeWidgets.init().catchError((_) => null);
  runApp(PlannerApp(app, title: name));
  // Android 13+: без разрешения напоминания не показываются. Системный диалог — один раз.
  Notifier.requestPermission().catchError((_) => false);
  // Файлы задач, удалённых навсегда, остаются на диске — убираем при запуске.
  () async {
    await app.repo.sweepFiles(await Env.filesDir());
  }().catchError((_) {});
  if (Platform.isAndroid) {
    Backup.onMirrored = (path) => const MethodChannel('dev.myplanner/system').invokeMethod<void>('scan', path).catchError((_) {});
  }
  // Ежедневная копия при запуске (wiki: rezervnoe-kopirovanie); сбой копии не мешает работе.
  if (app.store.flag('autoBackup', true)) {
    () async {
      await Backup(app.repo, await Env.filesDir())
          .daily(await Env.backupsDir(), DateTime.now(), appVersion: '1.0.0', mirror: await Env.publicBackupsDir());
    }().catchError((_) => null);
  }
}

// Та же ThemeData, пока настройки вида не менялись: новая (Tokens без ==) на каждый notify запускала
// 200-мс анимацию темы с перерисовкой всего дерева — подтормаживание после любого действия.
final _themes = <(AppTheme, int, bool), ThemeData>{};
ThemeData _theme(AppTheme t, int accent, bool bright) => _themes[(t, accent, bright)] ??= buildTheme(t, accent, brightCalendar: bright);

class PlannerApp extends StatelessWidget {
  const PlannerApp(this.app, {super.key, required this.title});
  final AppState app;
  final String title;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app,
        builder: (_, _) {
          lang = app.store.setting('lang', 'ru'); // до сборки дерева: tr() читает его в build
          return MaterialApp(
          title: title,
          debugShowCheckedModeBanner: false,
          // Как в системе: тема меняется парой вместе с режимом телефона (systemPair).
          theme: _theme(app.themeSystem ? systemPair(app.theme, Brightness.light) : app.theme, app.accent, app.store.flag('brightCalendar', false)),
          darkTheme: _theme(app.themeSystem ? systemPair(app.theme, Brightness.dark) : app.theme, app.accent, app.store.flag('brightCalendar', false)),
          themeMode: app.themeSystem ? ThemeMode.system : ThemeMode.light,
          locale: Locale(lang),
          supportedLocales: const [Locale('ru'), Locale('kk')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          builder: (c, child) {
            final mq = MediaQuery.of(c);
            final k = fontSizes[app.store.settings['fontSize']]?.$2 ?? 1.0;
            // Блокировка паролем: приложение под ней живо (Offstage), но не рисуется и не читается TalkBack.
            return MediaQuery(
              data: mq.copyWith(textScaler: TextScaler.linear(mq.textScaler.scale(1) * k)),
              child: Stack(children: [Offstage(offstage: app.locked, child: child!), if (app.locked) LockScreen(app)]),
            );
          },
          home: Shell(app),
        );
        },
      );
}
