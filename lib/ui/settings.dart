import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../app_state.dart';
import '../core/app_lock.dart';
import '../core/focus_review.dart';
import '../core/dates.dart';
import '../core/model.dart' show OverdueMode;
import '../core/selectors.dart' show Folder, folderTitles;
import '../core/store.dart';
import '../data/backup.dart';
import '../data/csv_io.dart';
import '../data/foreign_import.dart';
import '../data/repo.dart';
import '../services/device_calendars.dart' show DevCalMode;
import '../services/env.dart';
import '../services/home_widgets.dart';
import '../services/notifications.dart';
import 'app_lock.dart';
import 'pomodoro.dart';
import 'shell.dart' show showAllFolders;
import 'tokens.dart';
import 'voice.dart';
import 'voice_models.dart';
import 'web_calendars.dart';
import '../core/i18n.dart';

/// Разделы, которые можно поставить в слоты нижней панели (у них есть экран).
/// Разделы для нижней панели — список из wiki (verkhniy-i-nizhniy-tulbary).
const slotChoices = [Folder.today, Folder.plans, Folder.inbox, Folder.calendar, Folder.habits, Folder.noProject, Folder.someday, Folder.filter, Folder.tags, Folder.search, Folder.pomodoro];
const defaultSlots = <Folder?>[Folder.inbox, Folder.today, Folder.plans]; // порядок как на референсе

/// Три слота; null — пустой (wiki: «до трёх разделов», без них остаются Меню и ＋).
List<Folder?> slotsOf(AppState app) {
  final m = Folder.values.asNameMap();
  final raw = app.store.setting('slots', '').split(',');
  if (raw.length != 3) return defaultSlots;
  return [for (final n in raw) slotChoices.contains(m[n]) ? m[n] : null];
}

/// wiki temy/nastroyki: «Размер шрифта» — множитель поверх системного масштаба.
Map<String, (String, double)> get fontSizes => {'small': (tr('Мелкий'), 0.9), 'medium': (tr('Средний'), 1.0), 'large': (tr('Крупный'), 1.15)};
/// «Стартовый экран» — раздел, открытый при запуске (поиск и Помодоро — не разделы).
const startChoices = [Folder.today, Folder.inbox, Folder.plans, Folder.calendar, Folder.habits, Folder.noProject, Folder.someday, Folder.filter, Folder.tags];
Folder startFolder(AppState app) {
  final f = Folder.values.asNameMap()[app.store.settings['startScreen']];
  return startChoices.contains(f) ? f! : Folder.today;
}

Map<OverdueMode, String> get _overdueTitles => {
  OverdueMode.hide: tr('Скрывать'),
  OverdueMode.show: tr('Показывать'),
  OverdueMode.track: tr('Отслеживать'),
};

Map<ArchiveMode, String> get _archiveTitles => {
  ArchiveMode.immediate: tr('Сразу же'),
  ArchiveMode.daily: tr('Ежедневно (в полночь)'),
  ArchiveMode.manual: tr('Вручную'),
};

/// Настройки (SPEC §1). shortcut: одним списком с заголовками групп; подэкраны — когда появятся
/// синхронизация, голос, пароль, календари.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen(this.app, {super.key});
  final AppState app;

  /// Корень как на референсе: карточки разделов по категориям, раздел — отдельная страница.
  static Map<String, List<(String, IconData)>> get _categories => {
    tr('Общие'): [
      (tr('Общие'), LucideIcons.settings),
      (tr('Темы и оформление'), LucideIcons.palette),
      (tr('Интерфейс'), LucideIcons.monitorCog),
      (tr('Уведомления'), LucideIcons.bell),
      (tr('Виджеты'), LucideIcons.layoutGrid),
    ],
    tr('Функции'): [
      (tr('Помодоро'), LucideIcons.timer),
      (tr('Календари'), LucideIcons.calendar),
      (tr('Резервное копирование'), LucideIcons.upload),
      (tr('Импорт'), LucideIcons.download),
    ],
    tr('Ввод'): [
      (tr('Голосовой ввод'), LucideIcons.audioLines),
      (tr('Ввод с клавиатуры'), LucideIcons.keyboard),
    ],
    '': [(tr('О приложении'), LucideIcons.info)],
  };

  /// Плоский список [_items], разрезанный по заголовкам [_Group].
  Map<String, List<Widget>> _sections(BuildContext context) {
    final out = <String, List<Widget>>{};
    var cur = '';
    for (final w in _items(context)) {
      if (w is _Group) {
        cur = w.text;
      } else {
        (out[cur] ??= []).add(w);
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(tr('Настройки'), style: Ty.title.copyWith(color: context.pal.text))),
        body: ListenableBuilder(listenable: app, builder: (c, _) {
          final have = _sections(c).keys.toSet();
          final known = {for (final l in _categories.values) for (final e in l) e.$1};
          return ListView(padding: const EdgeInsets.only(bottom: 32), children: [
            for (final MapEntry(key: cat, value: list) in {
              ..._categories,
              // группа, которой нет в раскладке, не теряется
              tr('Прочее'): [for (final g in have) if (!known.contains(g) && g.isNotEmpty) (g, LucideIcons.ellipsis)],
            }.entries)
              if (list.any((e) => have.contains(e.$1))) ...[
                if (cat.isNotEmpty) _Group(cat) else const SizedBox(height: 16),
                _SettingsCard([
                  for (final (title, icon) in list)
                    if (have.contains(title))
                      ListTile(
                        leading: Icon(icon, size: Sz.iconSmall, color: c.pal.textSecondary),
                        title: Text(title, style: Ty.body.copyWith(color: c.pal.text)),
                        trailing: Icon(LucideIcons.chevronRight, size: 18, color: c.pal.textSecondary),
                        onTap: () => Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => _section(have.toList().indexOf(title)))),
                      ),
                ]),
              ],
          ]);
        }),
      );

  /// Раздел — по номеру, а не по названию: загруженная копия может сменить язык при открытой странице.
  Widget _section(int i) => ListenableBuilder(
      listenable: app,
      builder: (c, _) {
        final e = _sections(c).entries.elementAt(i);
        return Scaffold(
          appBar: AppBar(title: Text(e.key, style: Ty.title.copyWith(color: c.pal.text))),
          body: ListView(padding: const EdgeInsets.only(bottom: 32), children: e.value),
        );
      });

  List<Widget> _items(BuildContext context) {
    final s = app.store;
    final slots = slotsOf(app);
    return [
      _Group(tr('Темы и оформление')),
      // Как на референсе (mob-nastroyki-prilozheniya-temy): плитки тем с «A», квадраты акцентов, ниже «как в системе».
      _ThemeCard(app),
      SwitchListTile(
        title: Text(tr('Тема как в системе')),
        subtitle: Text(tr('Космос ⇄ Светлая, Тёмная и Обычная ⇄ Серая')),
        value: app.themeSystem,
        onChanged: (v) => app.setSetting('themeSystem', v ? '1' : '0'),
      ),
      SwitchListTile(
        title: Text(tr('Яркие цвета в Календаре')),
        subtitle: Text(tr('Плашки задач без приглушения')),
        value: app.store.flag('brightCalendar', false),
        onChanged: (v) => app.setSetting('brightCalendar', v ? '1' : '0'),
      ),
      ListTile(
        title: Text(tr('Размер шрифта')),
        subtitle: Text(fontSizes[app.store.settings['fontSize']]?.$1 ?? tr('Средний')),
        onTap: () => _choose(context, tr('Размер шрифта'), {for (final e in fontSizes.entries) e.key: e.value.$1},
            fontSizes.containsKey(app.store.settings['fontSize']) ? app.store.settings['fontSize']! : 'medium',
            (v) => app.setSetting('fontSize', v)),
      ),
      ListTile(
        title: Text(tr('Стартовый экран')),
        subtitle: Text(folderTitles[startFolder(app)]!),
        onTap: () => _choose(context, tr('Стартовый экран'), {for (final f in startChoices) f.name: folderTitles[f]!},
            startFolder(app).name, (v) => app.setSetting('startScreen', v)),
      ),
      _Group(tr('Интерфейс')),
      ListTile(
        title: Text(tr('Разделы в меню')),
        subtitle: Text(tr('Закрепите булавкой то, что показывать в меню')),
        onTap: () => showAllFolders(context, app),
      ),
      for (var i = 0; i < 3; i++)
        ListTile(
          title: Text(tr('Кнопка {0} нижней панели', [i + 1])),
          subtitle: Text(slots[i] == null ? tr('Не выбрано') : folderTitles[slots[i]]!),
          onTap: () => _choose(
              context,
              tr('Кнопка {0}', [i + 1]),
              {'none': tr('Не выбрано'), for (final f in slotChoices) f.name: folderTitles[f]!},
              slots[i]?.name ?? 'none', (v) {
            final next = [...slots];
            final f = Folder.values.asNameMap()[v];
            final j = f == null ? -1 : next.indexOf(f);
            if (j >= 0) next[j] = next[i]; // раздел уже в другом слоте — меняем местами
            next[i] = f;
            return app.setSetting('slots', next.map((x) => x?.name ?? 'none').join(','));
          }),
        ),
      ListTile(
        title: Text(tr('Просроченные задачи')),
        subtitle: Text(_overdueTitles[app.overdueMode]!),
        onTap: () => _choose(context, tr('Просроченные задачи'), {for (final m in OverdueMode.values) m.name: _overdueTitles[m]!},
            app.overdueMode.name, (v) => app.setSetting('overdueMode', v)),
      ),
      // wiki interface/udalenie: «Настройки → Интерфейс → Список задач»
      _flag('swipes', true, tr('Действия на свайп'), tr('Свайпы по задачам, тегам и пунктам чек-листа')),
      // wiki vlozhennye-proekty: «Настройки → Интерфейс → Список задач → Подпроекты в списке»
      _flag('showSubprojects', true, tr('Подпроекты в списке'), tr('Подпроекты под задачами на странице проекта')),
      _Group(tr('Общие')),
      // wiki povtor-zadach: «Меню → Настройки → Общие → Скрыть шаблоны задач в проектах»
      _flag('hideTemplates', false, tr('Скрыть шаблоны задач в проектах'), tr('Шаблоны повторяющихся задач не видны в списках проектов')),
      ListTile(
        title: Text(tr('Архивировать выполненные')),
        subtitle: Text(_archiveTitles[app.archiveMode]!),
        onTap: () => _choose(context, tr('Архивировать выполненные'), {for (final m in ArchiveMode.values) m.name: _archiveTitles[m]!},
            app.archiveMode.name, (v) => app.setSetting('archiveMode', v)),
      ),
      ListTile(
        title: Text(tr('Начало вечера')),
        subtitle: Text('${app.eveningStart}'),
        onTap: () async {
          final e = app.eveningStart;
          final p = await showTimePicker(context: context, initialTime: TimeOfDay(hour: e.hour, minute: e.minute));
          if (p != null) await app.setSetting('eveningStart', '${LocalTime(p.hour, p.minute)}');
        },
      ),
      // wiki proverka: общий интервал проверки; свой у проекта — ⋮ проекта → «Проверка»
      ListTile(
        title: Text(tr('Интервал проверки проектов')),
        subtitle: Text(reviewIntervals[s.setting('reviewInterval', '1w')]!),
        onTap: () => _choose(context, tr('Интервал проверки проектов'), reviewIntervals, s.setting('reviewInterval', '1w'),
            (v) => app.setSetting('reviewInterval', v)),
      ),
      // wiki parol-na-prilozhenie: «Общие настройки → Пароль»
      ListTile(
        title: Text(tr('Пароль')),
        subtitle: Text(lockEnabled(s) ? tr('Включён') : tr('Выключен')),
        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => PasswordScreen(app))),
      ),
      _Group(tr('Уведомления')),
      _flag('notificationsEnabled', true, tr('Получать уведомления')),
      ListTile(
        title: Text(tr('Категории уведомлений')),
        subtitle: Text(tr('Напоминания и напоминания-будильник')),
        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NotifCategoriesScreen())),
      ),
      ListTile(
        title: Text(tr('Системные настройки уведомлений')),
        onTap: Notifier.openSystemSettings,
      ),
      _flag('autoReminder', true, tr('Создавать уведомление автоматически'), tr('При установке времени задачи')),
      _flag('alarmDefault', false, tr('Будильник по умолчанию')),
      ListTile(
        title: Text(tr('Отложить на')),
        subtitle: Text(tr('{0} мин', [s.setting('snoozeMin', '10')])),
        onTap: () => _choose(context, tr('Отложить на'), {for (final m in const [5, 10, 15, 30, 60]) '$m': tr('{0} мин', [m])},
            s.setting('snoozeMin', '10'), (v) => app.setSetting('snoozeMin', v)),
      ),
      ListTile(
        title: Text(tr('Диагностика уведомлений')),
        subtitle: Text(tr('Если не приходят: разрешения, батарея, проверочное уведомление')),
        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => NotifDiagnosticsScreen(app))),
      ),
      // wiki android-widgets: папка «Списка задач», тема и прозрачность (общие для всех виджетов).
      if (Platform.isAndroid) ...[
        _Group(tr('Виджеты')),
        ListTile(
          title: Text(tr('Установить виджет')),
          subtitle: Text(tr('Добавить на рабочий стол без поиска в меню виджетов')),
          onTap: () => _choose(context, tr('Установить виджет'), HomeWidgets.titles, '', HomeWidgets.pin),
        ),
        ListTile(
          title: Text(tr('Папка в «Списке задач»')),
          subtitle: Text(_widgetFolders(s)[s.setting('widgetFolder', 'today')] ?? tr('Сегодня')),
          onTap: () => _choose(context, tr('Папка в «Списке задач»'), _widgetFolders(s), s.setting('widgetFolder', 'today'),
              (v) => app.setSetting('widgetFolder', v)),
        ),
        ListTile(
          title: Text(tr('Тема виджетов')),
          subtitle: Text(_widgetThemes[s.setting('widgetTheme', 'system')]!),
          onTap: () => _choose(context, tr('Тема виджетов'), _widgetThemes, s.setting('widgetTheme', 'system'),
              (v) => app.setSetting('widgetTheme', v)),
        ),
        ListTile(
          title: Text(tr('Прозрачность фона')),
          subtitle: Text('${s.setting('widgetAlpha', '5')} %'),
          onTap: () => _choose(context, tr('Прозрачность фона'), {for (final p in ['0', '5', '20', '40', '60', '80']) p: '$p %'},
              s.setting('widgetAlpha', '5'), (v) => app.setSetting('widgetAlpha', v)),
        ),
      ],
      // wiki raspoznavanie-dat: «Удаление даты из названия» виден, когда распознавание включено.
      _Group(tr('Ввод с клавиатуры')),
      _flag('kbParseDate', true, tr('Распознавать дату')),
      if (s.flag('kbParseDate', true))
        _flag('kbDelDate', true, tr('Удаление даты из названия'), tr('Если настройка включена, распознанная дата в названии не сохраняется.')),
      _Group(tr('Голосовой ввод')),
      ListTile(
        title: Text(tr('Голосовой ввод')),
        subtitle: Text(s.flag('voiceAssistant', true)
            ? tr('AI-ассистент · запасной: {0}', [voiceEngineLabel(app)])
            : '${voiceEngineLabel(app)} · ${s.flag('voiceParse', true) ? tr('распознавание параметров') : tr('без распознавания параметров')}'),
        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => VoiceSettingsScreen(app))),
      ),
      _Group(tr('Помодоро')),
      ListTile(
        title: Text(tr('Интервалы и статистика')),
        subtitle: Text(tr('{0} / {1} / {2} мин', [app.pomo.cfg.workMin, app.pomo.cfg.shortMin, app.pomo.cfg.longMin])),
        onTap: () => showPomodoroSettings(context, app),
      ),
      _Group(tr('Календари')),
      ListTile(
        title: Text(tr('Подключение календарей')),
        subtitle: Text(switch (app.webCals.length + app.devCalCfg.values.where((c) => c.mode != DevCalMode.off).length) {
          0 => tr('Google Календарь и веб-календари по ссылке iCal'),
          final n => tr('Подключено: {0}', [n]),
        }),
        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => WebCalsScreen(app))),
      ),
      _Group(tr('Резервное копирование')),
      _flag('autoBackup', true, tr('Включить резервирование'), tr('Ежедневная копия при запуске, хранятся последние {0}; дубль — в «Загрузки/Мой планировщик»', [backupKeep])),
      ListTile(
        leading: const Icon(LucideIcons.download),
        title: Text(tr('Создать копию')),
        subtitle: Text(tr('В папку приложения и в «Загрузки/Мой планировщик»')),
        onTap: () => _guard(context, () async {
          await Backup(app.repo, await Env.filesDir())
              .saveTo(await Env.backupsDir(), DateTime.now(), appVersion: '1.0.0', mirror: await Env.publicBackupsDir());
        }, tr('Копия создана')),
      ),
      ListTile(
        leading: const Icon(LucideIcons.save),
        title: Text(tr('Сохранить копию в файл')),
        subtitle: Text(tr('Выбрать место, например «Документы» или облако')),
        onTap: () => _guard(context, () async {
          final bytes = await Backup(app.repo, await Env.filesDir()).export(appVersion: '1.0.0');
          final uri = await FilePicker.saveFile(fileName: backupName(DateTime.now()), bytes: Uint8List.fromList(bytes), mimeType: 'application/zip');
          if (uri == null) throw const _Cancelled();
        }, tr('Копия сохранена')),
      ),
      ListTile(
        leading: const Icon(LucideIcons.upload),
        title: Text(tr('Загрузить копию')),
        subtitle: Text(tr('Текущие данные будут заменены')),
        onTap: () => _restore(context),
      ),
      _Group(tr('Импорт')),
      ListTile(
        leading: const Icon(LucideIcons.fileSpreadsheet),
        title: Text(tr('Импорт из файла')),
        subtitle: Text(tr('CSV (Id, Type, Name, Description, Priority, Status, Date, Deadline), экспорт Todoist, TickTick, '
            'OmniFocus, Notion (CSV или ZIP), Evernote (.enex); кодировка UTF-8')),
        onTap: () => _importCsv(context),
      ),
      _Group(tr('О приложении')),
      SwitchListTile(
        title: Text(tr('Демо-данные')),
        subtitle: Text(app.demo
            ? tr('Показаны примеры. Выключите — вернутся ваши данные, демо сотрётся')
            : tr('Примеры задач, проектов и привычек в отдельной базе. Ваши данные не меняются, их напоминания не приходят, пока демо включено')),
        value: app.demo,
        onChanged: (v) async {
          if (!v && !await _confirmDemoOff(context)) return;
          if (!context.mounted) return;
          await _guard(context, () => app.setDemo(v), v ? tr('Демо-режим включён') : tr('Ваши данные снова на месте. Копия демо — в списке «Загрузить копию»'));
        },
      ),
    ];
  }

  Widget _flag(String key, bool def, String title, [String? subtitle]) => SwitchListTile(
        title: Text(title),
        subtitle: subtitle == null ? null : Text(subtitle),
        value: app.store.flag(key, def),
        onChanged: (v) => app.setSetting(key, v ? '1' : '0'),
      );

  Future<void> _importCsv(BuildContext context) async {
    final m = ScaffoldMessenger.of(context);
    try {
      final f = await FilePicker.pickFile();
      if (f == null) return;
      final (format, n) = await importFile(app.repo, await f.readAsBytes(), f.name, today: LocalDate.today());
      await app.refreshAll();
      m.showSnackBar(SnackBar(content: Text(tr('{0}: импортировано записей — {1}', [format, n]))));
    } catch (e) {
      m.showSnackBar(SnackBar(content: Text(e is CsvError ? e.message : tr('Ошибка: {0}', [e]))));
    }
  }

  Future<bool> _confirmDemoOff(BuildContext context) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(tr('Выключить демо?')),
          content: Text(tr('Всё, что есть в демо, сотрётся — и задачи, которые вы добавили сами. Перед этим сохранится копия: '
              'её можно вернуть через «Загрузить копию».')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Отмена'))),
            TextButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('Выключить демо'))),
          ],
        ),
      ) ??
      false;

  Future<void> _restore(BuildContext context) async {
    final files = [
      ...await Backup.list(await Env.backupsDir()),
      ...await Backup.list(await Env.mainBackupsDir(), prefix: demoPrefix),
    ];
    if (!context.mounted) return;
    // null — «Из файла…»; отмена диалога — false.
    final Object? pick = await showDialog<Object>(
      context: context,
      builder: (c) => SimpleDialog(
        title: Text(tr('Загрузить копию')),
        children: [
          for (final f in files)
            SimpleDialogOption(onPressed: () => Navigator.pop(c, f), child: Text(_backupLabel(f))),
          if (files.isEmpty) Padding(padding: EdgeInsets.symmetric(horizontal: 24, vertical: 8), child: Text(tr('На устройстве копий нет'))),
          SimpleDialogOption(onPressed: () => Navigator.pop(c, 'file'), child: Text(tr('Из файла…'))),
        ],
      ),
    );
    if (pick == null || !context.mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr('Восстановить из копии?')),
        content: Text(tr('Все текущие задачи, проекты и настройки будут заменены данными из файла.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Отменить'))),
          TextButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('Восстановить'))),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    await _guard(context, () async {
      final List<int> bytes;
      if (pick is File) {
        bytes = await pick.readAsBytes();
      } else {
        final f = await FilePicker.pickFile();
        if (f == null) throw const _Cancelled();
        bytes = await f.readAsBytes();
      }
      await Backup(app.repo, await Env.filesDir()).restore(bytes);
      await app.refreshAll();
    }, tr('Данные восстановлены'));
  }
}

/// «planner-2026-12-09-0930.zip» → «09.12.2026, 09:30»; копия демо — с пометкой.
String _backupLabel(File f) {
  final m = RegExp(r'(planner|demo)-(\d{4})-(\d\d)-(\d\d)-(\d\d)(\d\d)').firstMatch(f.path);
  return m == null ? f.uri.pathSegments.last : '${m[4]}.${m[3]}.${m[2]}, ${m[5]}:${m[6]}${m[1] == 'demo' ? ' · ${tr('Демо')}' : ''}';
}

class _Cancelled implements Exception {
  const _Cancelled();
}

/// Выполнить действие и сообщить результат снекбаром; отмену выбора файла молча игнорируем.
Future<void> _guard(BuildContext context, Future<void> Function() fn, String done) async {
  final m = ScaffoldMessenger.of(context);
  try {
    await fn();
    m.showSnackBar(SnackBar(content: Text(done)));
  } on _Cancelled {
    return;
  } catch (e) {
    m.showSnackBar(SnackBar(content: Text(tr('Ошибка: {0}', [e]))));
  }
}

/// «Пароль» (wiki parol-na-prilozhenie). shortcut: нет «Скрывать привычки в виджетах» — виджета привычек нет; появится — добавить.
class PasswordScreen extends StatelessWidget {
  const PasswordScreen(this.app, {super.key});
  final AppState app;

  Widget _flag(String key, String title, String subtitle) => SwitchListTile(
        title: Text(title),
        subtitle: Text(subtitle),
        value: app.store.flag(key, false),
        onChanged: (v) => app.setLock(key, v ? '1' : '0'),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(tr('Пароль'), style: Ty.title.copyWith(color: context.pal.text))),
        body: ListenableBuilder(
          listenable: app,
          builder: (c, _) {
            final s = app.store;
            final on = lockEnabled(s);
            return ListView(children: [
              SwitchListTile(
                title: Text(tr('Установить пароль')),
                subtitle: Text(tr('Защитите доступ к приложению паролем')),
                value: on,
                onChanged: (v) async {
                  if (v) {
                    final pin = await askNewPin(c);
                    if (pin != null) await app.setLock('lockHash', await pinRecord(pin));
                  } else if (await askCurrentPin(c, app)) {
                    await app.setLock('lockHash', '');
                  }
                },
              ),
              if (on) ...[
                ListTile(
                  title: Text(tr('Изменить пароль')),
                  trailing: const Icon(LucideIcons.chevronRight),
                  onTap: () async {
                    if (!await askCurrentPin(c, app) || !c.mounted) return;
                    final pin = await askNewPin(c);
                    if (pin != null) await app.setLock('lockHash', await pinRecord(pin));
                  },
                ),
                _Group(tr('Настройки пароля')),
                ListTile(
                  title: Text(tr('Запрашивать пароль через')),
                  subtitle: Text(tr('{0} · пароль не будет запрашиваться после разблокировки в течение выбранного времени',
                      [lockDelays[s.setting('lockDelay', lockDelayDefault)] ?? lockDelays[lockDelayDefault]])),
                  onTap: () => _choose(c, tr('Запрашивать пароль через'), lockDelays, s.setting('lockDelay', lockDelayDefault),
                      (v) => app.setLock('lockDelay', v)),
                ),
                SwitchListTile(
                  title: Text(tr('Использовать биометрию')),
                  subtitle: Text(tr('Отпечаток пальца или лицо для разблокировки')),
                  value: s.flag('lockBio', false),
                  onChanged: (v) async {
                    if (v && !await bioAvailable()) {
                      if (c.mounted) {
                        ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(tr('На телефоне не настроены отпечаток или лицо'))));
                      }
                      return;
                    }
                    await app.setLock('lockBio', v ? '1' : '0');
                  },
                ),
                _flag('lockHideNotif', tr('Скрыть содержимое уведомлений'), tr('Названия задач не будут показаны в уведомлениях')),
                _flag('lockHideWidget', tr('Скрывать задачи в виджетах'), tr('Вместо названий задач в виджете — «{0}»', [hiddenText])),
              ],
            ]);
          },
        ),
      );
}

Map<String, String> get _widgetThemes => {'system': tr('Как в системе'), 'light': tr('Светлая'), 'dark': tr('Тёмная')};

Map<String, String> _widgetFolders(Store s) => {
      'today': folderTitles[Folder.today]!,
      'inbox': folderTitles[Folder.inbox]!,
      'noProject': folderTitles[Folder.noProject]!,
      for (final p in s.activeProjects) 'project:${p.id}': p.title,
    };

Future<void> _choose(BuildContext context, String title, Map<String, String> options, String current,
    Future<void> Function(String) onPick) async {
  final v = await showModalBottomSheet<String>(
    context: context,
    builder: (c) => SafeArea(
      child: ListView(shrinkWrap: true, children: [
        Padding(padding: const EdgeInsets.all(16), child: Text(title, style: Ty.sheetTitle)),
        for (final e in options.entries)
          ListTile(
            title: Text(e.value),
            trailing: e.key == current ? Icon(LucideIcons.check, color: c.accent) : null,
            onTap: () => Navigator.pop(c, e.key),
          ),
      ]),
    ),
  );
  if (v != null && v != current) await onPick(v);
}

/// Карточка группы строк: фон surface, радиус 10, разделители от текста (DESIGN_SYSTEM: карточки настроек).
class _ThemeCard extends StatelessWidget {
  const _ThemeCard(this.app);
  final AppState app;

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      padding: const EdgeInsets.fromLTRB(14, 14, 0, 14),
      decoration: BoxDecoration(color: pal.surface, borderRadius: BorderRadius.circular(10)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(tr('Настроить тему'), style: Ty.body.copyWith(color: pal.text)),
        const SizedBox(height: 12),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [for (final t in AppTheme.values) _tile(context, t)]),
        ),
        const SizedBox(height: 14),
        Text(tr('Акцентный цвет'), style: Ty.caption.copyWith(color: pal.textSecondary)),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            for (var i = 0; i < 8; i++)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Semantics(
                  label: tr('Акцент {0}', [i + 1]),
                  selected: app.accent == i,
                  button: true,
                  child: InkWell(
                    onTap: () => app.setSetting('accent', '$i'),
                    borderRadius: BorderRadius.circular(6),
                    child: Container(
                      width: 46,
                      height: 46,
                      decoration: BoxDecoration(color: palettes[app.theme]!.accents[i], borderRadius: BorderRadius.circular(6)),
                      child: app.accent == i ? const Icon(LucideIcons.check, color: Colors.white, size: 20) : null,
                    ),
                  ),
                ),
              ),
          ]),
        ),
      ]),
    );
  }

  /// Мини-превью темы: её фон, две полоски акцента/текста и «A».
  Widget _tile(BuildContext context, AppTheme t) {
    final p = palettes[t]!;
    final on = app.theme == t;
    return Padding(
      padding: const EdgeInsets.only(right: 10),
      child: Semantics(
        label: tr('Тема {0}', [themeTitles[t]]),
        selected: on,
        button: true,
        child: InkWell(
          onTap: () => app.setSetting('theme', t.name),
          borderRadius: BorderRadius.circular(8),
          child: Column(children: [
            Container(
              width: 76,
              height: 82,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: p.bg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: on ? context.accent : context.pal.divider, width: on ? 2 : 1),
              ),
              child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Expanded(
                  child: Column(mainAxisAlignment: MainAxisAlignment.end, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Container(height: 7, width: 26, decoration: BoxDecoration(color: p.accents[0], borderRadius: BorderRadius.circular(2))),
                    const SizedBox(height: 4),
                    Container(height: 7, width: 18, decoration: BoxDecoration(color: p.surfaceHigh, borderRadius: BorderRadius.circular(2))),
                  ]),
                ),
                Text('A', style: TextStyle(color: p.text, fontSize: 30, height: 1)),
              ]),
            ),
            const SizedBox(height: 6),
            Text(themeTitles[t]!, style: Ty.caption.copyWith(color: context.pal.textSecondary)),
          ]),
        ),
      ),
    );
  }
}

class _SettingsCard extends StatelessWidget {
  const _SettingsCard(this.rows);
  final List<Widget> rows;
  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.symmetric(horizontal: 12),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(color: context.pal.surface, borderRadius: BorderRadius.circular(10)),
        child: Material(
          type: MaterialType.transparency,
          child: Column(children: [
            for (var i = 0; i < rows.length; i++) ...[if (i > 0) const Divider(indent: 56, height: 1), rows[i]],
          ]),
        ),
      );
}

class _Group extends StatelessWidget {
  const _Group(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
        child: Text(text, style: Ty.caption.copyWith(color: context.pal.textSecondary)), // референс: подписи групп серые
      );
}

/// wiki uvedomleniya: категории; выключенная в системе — красной рамкой и «Перейти в настройки».
class NotifCategoriesScreen extends StatefulWidget {
  const NotifCategoriesScreen({super.key});
  @override
  State<NotifCategoriesScreen> createState() => _NotifCategoriesState();
}

class _NotifCategoriesState extends State<NotifCategoriesScreen> {
  Map<String, bool>? _st;
  bool _loaded = false;
  // после возврата из системных настроек статус мог поменяться
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onResume: _load);
    _load();
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final st = await Notifier.channelStatus();
    if (mounted) {
      setState(() {
        _st = st;
        _loaded = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final st = _st;
    return Scaffold(
      appBar: AppBar(title: Text(tr('Категории уведомлений'), style: Ty.title.copyWith(color: context.pal.text))),
      body: !_loaded
          ? const SizedBox()
          : ListView(padding: const EdgeInsets.all(16), children: [
              if (st == null) Text(tr('Категории есть только на Android')),
              if (st != null && st.isEmpty) ...[
                Text(tr('Уведомления для приложения запрещены в системе.')),
                const SizedBox(height: 8),
                FilledButton(onPressed: Notifier.openSystemSettings, child: Text(tr('Перейти в настройки'))),
              ],
              if (st != null && st.isNotEmpty)
                for (final (id, title, sub) in [
                  (chReminders, tr('Напоминания'), tr('Обычные уведомления о задачах')),
                  (chAlarms, tr('Напоминания-будильник'), tr('Настойчивые, со звуком будильника')),
                  (chDownloads, tr('Загрузки'), tr('Прогресс загрузки моделей голосового ввода')),
                ])
                  Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: st[id] == false ? dangerColor : context.pal.textSecondary.withValues(alpha: 0.3)),
                    ),
                    child: ListTile(
                      title: Text(title),
                      subtitle: Text(st[id] == false ? tr('Выключено в настройках телефона') : sub),
                      trailing: st[id] == false
                          ? TextButton(onPressed: Notifier.openSystemSettings, child: Text(tr('Перейти в настройки')))
                          : Icon(LucideIcons.check, color: context.accent),
                    ),
                  ),
            ]),
    );
  }
}

/// Диагностика уведомлений (SPEC §2 «Уведомления (+диагностика)», wiki uvedomleniya «Что делать, если уведомления не
/// приходят»): каждая проверка — в порядке ли и кнопка исправления; сверка с системой; проверочные уведомления.
class NotifDiagnosticsScreen extends StatefulWidget {
  const NotifDiagnosticsScreen(this.app, {super.key});
  final AppState app;
  @override
  State<NotifDiagnosticsScreen> createState() => _NotifDiagnosticsState();
}

class _NotifDiagnosticsState extends State<NotifDiagnosticsScreen> {
  Map<String, bool>? _d;
  Map<String, bool>? _channels;
  int _planned = 0, _inSystem = 0;
  int? _next;
  late final AppLifecycleListener _life; // после возврата из системных настроек статусы могли поменяться

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onResume: _load);
    _load();
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final d = await Notifier.diagnose(), ch = await Notifier.channelStatus();
    final sch = await widget.app.repo.scheduled();
    final pending = {for (final p in await Notifier.plugin.pendingNotificationRequests()) p.id};
    final now = DateTime.now().millisecondsSinceEpoch;
    final future = sch.entries.where((e) => e.value.$2 > now);
    if (!mounted) return;
    setState(() {
      _d = d;
      _channels = ch;
      _planned = future.length;
      _inSystem = future.where((e) => pending.contains(e.key)).length;
      _next = future.isEmpty ? null : future.map((e) => e.value.$2).reduce((a, b) => a < b ? a : b);
    });
  }

  Future<void> _fix(Future<void> Function() fn) async {
    try {
      await fn();
    } catch (e) {
      Notifier.lastError = '$e';
    }
    await _load();
  }

  Widget _check(bool ok, String title, String okText, String badText, Future<void> Function() fix) => ListTile(
        leading: Icon(ok ? LucideIcons.circleCheck : LucideIcons.circleAlert, color: ok ? context.accent : dangerColor),
        title: Text(title),
        subtitle: Text(ok ? okText : badText),
        trailing: ok ? null : TextButton(onPressed: () => _fix(fix), child: Text(tr('Исправить'))),
      );

  @override
  Widget build(BuildContext context) {
    final app = widget.app, d = _d, ch = _channels;
    final on = app.store.flag('notificationsEnabled', true);
    String at(int ms) {
      final t = DateTime.fromMillisecondsSinceEpoch(ms);
      return '${humanDate(LocalDate.fromDateTime(t), app.today)}, ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Диагностика уведомлений'), style: Ty.title.copyWith(color: context.pal.text)),
        actions: [IconButton(tooltip: tr('Обновить'), icon: const Icon(LucideIcons.refreshCw), onPressed: _load)],
      ),
      body: d == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.only(bottom: 32), children: [
              _check(on, tr('Уведомления в приложении'), tr('Включены'), tr('Выключены в настройках приложения'),
                  () => app.setSetting('notificationsEnabled', '1')),
              if (d.isNotEmpty) ...[
                _check(d['permission']!, tr('Разрешение на уведомления'), tr('Выдано'), tr('Запрещено в системе'), () async {
                  if (!await Notifier.requestPermission()) await Notifier.openSystemSettings();
                }),
                _check(ch != null && ch.isNotEmpty && ch[chReminders] != false && ch[chAlarms] != false, tr('Категории уведомлений'), tr('Все включены'),
                    tr('Есть выключенные в системе'), () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NotifCategoriesScreen()))),
                _check(d['exact']!, tr('Точное время'), tr('Напоминания приходят минута в минуту'), tr('Могут опаздывать'),
                    () async => Notifier.android?.requestExactAlarmsPermission()),
                _check(d['fullScreen'] ?? true, tr('Будильник на весь экран'), tr('Разрешено'), tr('Будильник придёт обычным уведомлением'),
                    () => Notifier.openSystem('fullScreen')),
                _check(d['battery'] ?? true, tr('Экономия заряда'), tr('Приложение не ограничено'),
                    tr('Система может задерживать напоминания — снимите ограничение'), () => Notifier.openSystem('battery')),
                _check(d['background'] ?? true, tr('Работа в фоне'), tr('Разрешена'), tr('Ограничена в настройках приложения'),
                    () => Notifier.openSystem('app')),
              ],
              _check(_inSystem == _planned, tr('Запланировано'), _planned == 0 ? tr('Предстоящих напоминаний нет') : tr('{0}, ближайшее — {1}', [_planned, at(_next!)]),
                  tr('Поставлено в системе {0} из {1} — пересчитать', [_inSystem, _planned]), () async {
                await Notifier.reconcile(app.repo);
              }),
              if (Notifier.lastError != null)
                ListTile(
                  leading: const Icon(LucideIcons.triangleAlert, color: dangerColor),
                  title: Text(tr('Последняя ошибка')),
                  subtitle: Text(Notifier.lastError!),
                  trailing: IconButton(
                      tooltip: tr('Скрыть'), icon: const Icon(LucideIcons.x), onPressed: () => setState(() => Notifier.lastError = null)),
                ),
              _Group(tr('Проверка')),
              ListTile(
                leading: const Icon(LucideIcons.bell),
                title: Text(tr('Проверочное уведомление')),
                subtitle: Text(tr('Придёт через 10 секунд — можно свернуть приложение')),
                onTap: () => _guard(context, () => Notifier.showTest(delaySec: 10), tr('Ждите уведомление через 10 с')),
              ),
              ListTile(
                leading: const Icon(LucideIcons.alarmClock),
                title: Text(tr('Проверочный будильник')),
                subtitle: Text(tr('Через 10 секунд, со звуком будильника')),
                onTap: () => _guard(context, () => Notifier.showTest(alarm: true, delaySec: 10), tr('Будильник через 10 с')),
              ),
            ]),
    );
  }
}
