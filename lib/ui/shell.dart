import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:share_plus/share_plus.dart';

import '../app_state.dart';
import '../core/dates.dart';
import '../core/focus_review.dart';
import '../core/kanban.dart';
import '../core/model.dart';
import '../core/share_text.dart';
import '../core/project_layout.dart';
import '../core/project_tree.dart';
import '../core/selectors.dart' as sel;
import '../core/selectors.dart' show Folder, folderTitles;
import '../services/home_widgets.dart';
import '../services/notifications.dart';
import 'alarm_screen.dart';
import 'assistant.dart';
import 'calendar.dart';
import 'filter_view.dart';
import 'habits.dart';
import 'kanban.dart';
import 'notif_history.dart';
import 'plans.dart';
import 'pomodoro.dart';
import 'project_editor.dart';
import 'project_filter.dart';
import '../core/task_sort.dart';
import '../data/csv_io.dart';
import 'project_view.dart';
import 'quick_add.dart';
import 'search.dart';
import 'create_button.dart';
import 'selection.dart';
import 'settings.dart';
import 'tags.dart';
import 'task_editor.dart';
import 'task_row.dart';
import 'voice.dart';
import 'voice_models.dart';
import 'tokens.dart';
import 'web_calendars.dart';
import '../core/i18n.dart';

const _icons = {
  Folder.today: LucideIcons.star, // как на референсе
  Folder.plans: LucideIcons.calendar,
  Folder.calendar: LucideIcons.calendarDays, // у референса сетка с точками — у Календаря, пустой лист — у Планов
  Folder.habits: LucideIcons.target,
  Folder.search: LucideIcons.search,
  Folder.pomodoro: LucideIcons.timer,
  Folder.inbox: LucideIcons.inbox,
  Folder.noProject: LucideIcons.shuffle,
  Folder.someday: LucideIcons.rainbow,
  Folder.filter: LucideIcons.listFilter,
  Folder.archive: LucideIcons.history,
  Folder.tags: LucideIcons.tag,
  Folder.trash: LucideIcons.trash2,
};

/// Разделы, у которых уже есть экран, в порядке меню из wiki. Остальные из SPEC §1 появятся позже.
const _ready = [
  Folder.inbox,
  Folder.today,
  Folder.plans,
  Folder.calendar,
  Folder.habits,
  Folder.noProject,
  Folder.someday,
  Folder.filter,
  Folder.archive,
  Folder.tags,
  Folder.trash,
];

/// Оболочка: нижняя панель (Меню | 3 слота | ＋), SPEC §1.
class Shell extends StatefulWidget {
  const Shell(this.app, {super.key});
  final AppState app;
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  late Folder folder = startFolder(widget.app);
  String? projectId;

  AppState get app => widget.app;
  StreamSubscription<NotifTap>? _taps;
  StreamSubscription<Uri?>? _widgetClicks;
  StreamSubscription<List<SharedMediaFile>>? _shared;
  final _sel = Selection();
  sel.TaskFilter? _filter; // фильтр проекта: живёт, пока не ушли из проекта (wiki)
  LocalDate? _planDay; // выбранная вкладка Планов
  // После полуночи вчерашняя вкладка — уже прошлое: тогда сегодня.
  LocalDate get planDay => _planDay == null || _planDay!.isBefore(app.today) ? app.today : _planDay!;
  LocalDate? get _newDate => folder == Folder.plans && projectId == null && plansTabs(app) ? planDay : null;

  /// Сменить раздел/проект; выделение не переживает смену экрана.
  void _go(Folder f, String? pid) => setState(() {
    _sel.clear();
    if (pid != projectId) _filter = null;
    folder = f;
    projectId = pid;
  });

  ProjectLens _lens() => (sort: projectSort(app, projectId!), filter: _filter, today: app.today, templates: showTemplates(app, projectId!));

  Future<void> _editFilter(BuildContext context) async {
    final r = await Navigator.of(context).push<(sel.TaskFilter?,)>(MaterialPageRoute(builder: (_) => ProjectFilterScreen(app, _filter)));
    if (r != null) setState(() => _filter = r.$1);
  }

  @override
  void initState() {
    super.initState();
    // Нажатие на уведомление открывает задачу (SPEC §4): и при запуске из уведомления, и на лету.
    // Будильник поверх блокировки — только экран будильника, без доступа к остальному приложению.
    Future<void> open(NotifTap tap) async {
      if (tap.taskId == payloadModels) {
        if (mounted) await Navigator.of(context).push(MaterialPageRoute(builder: (_) => VoiceModelsScreen(app)));
        return;
      }
      if (tap.alarm && await Notifier.isLocked()) {
        if (mounted) await Navigator.of(context).push(MaterialPageRoute(fullscreenDialog: true, builder: (_) => AlarmScreen(app, tap)));
        return;
      }
      if (tap.alarm) await Notifier.releaseLock(); // не заблокирован — обычный переход к задаче
      final t = app.store.task(tap.taskId);
      if (t != null && mounted) await openTask(context, app, t);
    }

    _taps = Notifier.taps.stream.listen(open);
    pomoOpenProject = (id) => _go(folder, id); // «Детализация» статистики Помодоро
    final launch = Notifier.launchTap;
    Notifier.launchTap = null;
    if (launch != null) WidgetsBinding.instance.addPostFrameCallback((_) => open(launch));
    // Виджеты рабочего стола и ярлыки иконки (res/xml/shortcuts.xml): ＋ — быстрое создание в папку виджета,
    // микрофон — голос (в «Сегодня»), «Статус дня»/привычки — разделы, поиск, планы.
    void fromWidget(Uri? u) {
      if (!mounted || u == null) return;
      Navigator.of(context).popUntil((r) => r.isFirst); // иначе раздел сменится под открытым экраном (настройки, редактор)
      final f = u.queryParameters['folder'] ?? 'today';
      switch (u.host) {
        case 'add':
          final pid = f.startsWith('project:') ? f.substring(8) : null;
          showQuickAdd(context, app, folder: Folder.values.asNameMap()[f] ?? Folder.today, projectId: pid); // с проектом даты нет
        case 'voice':
          startVoice(context, app, folder: Folder.today);
        case 'search':
          _search(context);
        case 'plans' || 'habits' || 'today':
          _go(Folder.values.byName(u.host), null);
      }
    }
    _widgetClicks = HomeWidgets.clicks.listen(fromWidget);
    HomeWidgets.launchUri().then((u) => WidgetsBinding.instance.addPostFrameCallback((_) => fromWidget(u)));
    // Текст из системного меню «Поделиться» (#54) — черновик задачи во Входящих.
    void fromShare(List<SharedMediaFile> l) {
      final text = l.where((m) => m.type == SharedMediaType.text || m.type == SharedMediaType.url).firstOrNull?.path;
      if (!mounted || text == null || text.trim().isEmpty) return;
      ReceiveSharingIntent.instance.reset(); // иначе при пересоздании экрана тот же текст придёт снова
      Navigator.of(context).popUntil((r) => r.isFirst);
      final d = taskFromSharedText(text);
      openTask(context, app, Task(title: d.title, notes: d.notes), draft: true);
    }
    _shared = ReceiveSharingIntent.instance.getMediaStream().listen(fromShare);
    // endOfFrame сам запрашивает кадр: postFrameCallback на холодном старте мог ждать до следующего касания.
    ReceiveSharingIntent.instance.getInitialMedia().then((l) => WidgetsBinding.instance.endOfFrame.then((_) => fromShare(l)));
  }

  @override
  void dispose() {
    _taps?.cancel();
    _widgetClicks?.cancel();
    _shared?.cancel();
    _sel.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _sel,
    builder: (context, _) => PopScope(
      canPop: !_sel.active,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _sel.clear();
      },
      child: _sel.active ? _selecting(context) : _normal(context),
    ),
  );

  Widget _selecting(BuildContext context) => Scaffold(
    appBar: selectionAppBar(context, _sel, [for (final t in _visible() ?? const <Task>[]) t.id]),
    body: _mainBody(context),
    bottomNavigationBar: SelectionBar(app, _sel, openProject: (id) => _go(folder, id)),
  );

  // Одно дерево для обоих режимов: иначе список пересоздаётся и перетаскивание, начатое удержанием, обрывается.
  Widget _mainBody(BuildContext context) => SafeArea(
        bottom: false,
        child: Column(children: [
          ListenableBuilder(listenable: app, builder: (c, _) => _banner(c)),
          Expanded(child: _pullToArchive(context, _bodyBuilder())),
        ]),
      );

  Widget _bodyBuilder() => SelectionScope(
    sel: _sel,
    child: ListenableBuilder(listenable: app, builder: (c, _) => _body(c)),
  );

  Widget _normal(BuildContext context) {
    final pal = context.pal;
    // Проект удалили (меню, редактор) — уходим в раздел, иначе пустой экран без выхода.
    final proj = app.store.project(projectId);
    if (projectId != null && (proj == null || proj.deletedAt != null || proj.archivedAt != null)) projectId = null;
    final title = proj != null && projectId != null ? proj.title : folderTitles[folder]!;
    final ownHeader = folder == Folder.calendar && projectId == null; // у календаря своя шапка
    return Scaffold(
      appBar: ownHeader
          ? null
          : AppBar(
              toolbarHeight: Sz.topBar,
              backgroundColor: pal.bg,
              surfaceTintColor: Colors.transparent,
              titleSpacing: Sz.titleX,
              // wiki sozdanie-proekta (способ 3): тап по названию проекта — редактирование.
              title: projectId == null
                  ? Text(title, style: Ty.title.copyWith(color: pal.text))
                  : InkWell(
                      onTap: () => editProject(context, app, proj),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        projectIcon(proj!),
                        const SizedBox(width: 10),
                        Flexible(child: Text(title, overflow: TextOverflow.ellipsis, style: Ty.title.copyWith(color: pal.text))),
                      ]),
                    ),
              actions: [
                LangButton(app),
                // wiki poisk: поиск внутри текущей страницы — проекта или папки со списком задач.
                if (_visible() != null)
                  IconButton(
                    tooltip: tr('Поиск на странице'),
                    icon: const Icon(LucideIcons.search),
                    onPressed: () => _search(context, page: (title, _pageTasks)),
                  ),
                if (folder == Folder.today && projectId == null)
                  PopupMenuButton<String>(
                    icon: const Icon(LucideIcons.ellipsisVertical),
                    onSelected: (v) async {
                      if (v == 'sort') return pickProjectSort(context, app, 'today');
                      if (v == 'group') return pickTodayGroup(context, app);
                      if (v == 'view') return pickView(context, app, todayBoard);
                      if (v == 'repeats') return app.setSetting('groupRepeats', groupRepeats(app) ? '0' : '1');
                      if (v == 'plan') {
                        await SharePlus.instance.share(ShareParams(text: dayPlanText(app.today, _todayView(app).all)));
                        return;
                      }
                      final n = await app.archiveCompleted();
                      if (context.mounted) _snack(context, n == 0 ? tr('Нечего архивировать') : tr('В архив: {0}', [n]));
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(value: 'sort', child: Text(tr('Сортировать'))),
                      PopupMenuItem(value: 'group', child: Text(tr('Группировать'))),
                      PopupMenuItem(value: 'view', child: Text(tr('Вид'))),
                      // wiki povtor-zadach: пропущенные повторы одной задачи — одна карточка
                      PopupMenuItem(value: 'repeats', child: Text(groupRepeats(app) ? tr('Разгруппировать повторы') : tr('Группировать повторы'))),
                      PopupMenuItem(value: 'archive', child: Text(tr('Архивировать выполненные'))),
                      PopupMenuItem(value: 'plan', child: Text(tr('Поделиться планом дня'))),
                    ],
                  ),
                if (folder == Folder.plans && projectId == null)
                  IconButton(
                    tooltip: plansTabs(app) ? tr('По секциям') : tr('По дням'),
                    icon: Icon(plansTabs(app) ? LucideIcons.list : LucideIcons.calendar, color: context.accent),
                    onPressed: () => app.setSetting('plansView', plansTabs(app) ? 'sections' : 'tabs'),
                  ),
                if (projectId == null)
                  if (const {Folder.inbox: 'inbox', Folder.someday: 'someday', Folder.plans: 'plans'}[folder] case final key?)
                  PopupMenuButton<String>(
                    icon: const Icon(LucideIcons.ellipsisVertical),
                    onSelected: (_) => pickProjectSort(context, app, key),
                    itemBuilder: (_) => [PopupMenuItem(value: 'sort', child: Text(tr('Сортировать')))],
                  ),
                // wiki filtr: иконка с числом выбранных параметров открывает настройки
                if (folder == Folder.filter && projectId == null) ...[
                  IconButton(
                    tooltip: tr('Настроить фильтр'),
                    onPressed: () => editGlobalFilter(context, app),
                    icon: Badge(
                      isLabelVisible: globalFilter(app) != null,
                      label: Text('${globalFilter(app)?.activeCount ?? 0}'),
                      child: Icon(LucideIcons.listFilter, color: context.accent),
                    ),
                  ),
                  PopupMenuButton<String>(
                    icon: const Icon(LucideIcons.ellipsisVertical),
                    onSelected: (v) async {
                      if (v == 'sort') return pickProjectSort(context, app, 'filter');
                      final f = globalFilter(app);
                      if (f == null) return _snack(context, tr('Сначала выберите параметры фильтра'));
                      await saveFilterToFavorites(context, app, f);
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(value: 'sort', child: ListTile(leading: Icon(LucideIcons.arrowDownUp), title: Text(tr('Сортировать')))),
                      PopupMenuItem(value: 'fav', child: ListTile(leading: Icon(LucideIcons.star), title: Text(tr('Добавить в избранное')))),
                    ],
                  ),
                ],
                if (projectId != null && _filter != null)
                  IconButton(
                    tooltip: tr('Фильтр: {0}', [_filter!.activeCount]),
                    onPressed: () => _editFilter(context),
                    icon: Badge(
                      label: Text('${_filter!.activeCount}'),
                      child: Icon(LucideIcons.listFilter, color: context.accent),
                    ),
                  ),
                if (projectId != null)
                  PopupMenuButton<String>(
                    icon: const Icon(LucideIcons.ellipsisVertical),
                    onSelected: (v) => switch (v) {
                      'sort' => pickProjectSort(context, app, projectId!),
                      'filter' => _editFilter(context),
                      'view' => pickView(context, app, projectId!),
                      'archive' => app.archiveCompleted(projectId: projectId).then((n) {
                          if (context.mounted) _snack(context, n == 0 ? tr('Нечего архивировать') : tr('В архив: {0}', [n]));
                        }),
                      'fav' => app.run((r) => r.setFavorite('project', projectId!, !app.store.isFavorite('project', projectId!))),
                      'edit' => editProject(context, app, app.store.project(projectId)),
                      'sub' => editProject(context, app, null, parentId: projectId),
                      'delete' => deleteProject(context, app, app.store.project(projectId)!).then((ok) => ok ? _go(folder, null) : null),
                      'archiveProject' => _archiveProject(context, projectId!),
                      'convert' => _convertProject(context, projectId!),
                      'paste' => _paste(context, projectId!),
                      'csv' => _exportCsv(context, projectId!),
                      'share' => SharePlus.instance.share(ShareParams(text: projectShareText(app.store, projectId!))),
                      'templates' => app.setSetting('tpl:$projectId', showTemplates(app, projectId!) ? '0' : '1'),
                      'focus' => _toggleFocus(projectId!),
                      'review' => pickReview(context, app, projectId!),
                      _ => createSection(context, app, projectId!),
                    },
                    itemBuilder: (_) {
                      final pr = app.store.project(projectId);
                      final noun = projectNoun(pr);
                      return [
                      PopupMenuItem(value: 'edit', child: ListTile(leading: const Icon(LucideIcons.pencil), title: Text(tr('Редактировать {0}', [noun])))),
                      PopupMenuItem(value: 'sort', child: ListTile(leading: Icon(LucideIcons.arrowDownUp), title: Text(tr('Сортировать')))),
                      PopupMenuItem(value: 'filter', child: ListTile(leading: Icon(LucideIcons.listFilter), title: Text(tr('Фильтр')))),
                      PopupMenuItem(value: 'view', child: ListTile(leading: Icon(LucideIcons.squareKanban), title: Text(tr('Вид')))),
                      PopupMenuItem(value: 'section', child: ListTile(leading: Icon(LucideIcons.layers), title: Text(tr('Новая секция')))),
                      if (app.clip != null)
                        PopupMenuItem(value: 'paste', child: ListTile(leading: Icon(LucideIcons.clipboardPaste), title: Text(tr('Вставить')))),
                      PopupMenuItem(value: 'archive', child: ListTile(leading: Icon(LucideIcons.listChecks), title: Text(tr('Архивировать выполненные')))),
                      PopupMenuItem(
                          value: 'templates',
                          child: ListTile(
                              leading: const Icon(LucideIcons.repeat),
                              title: Text(showTemplates(app, projectId!) ? tr('Скрыть шаблоны повторов') : tr('Показать шаблоны повторов')))),
                      PopupMenuItem(
                          value: 'fav',
                          child: ListTile(
                              leading: const Icon(LucideIcons.star),
                              title: Text(app.store.isFavorite('project', projectId!) ? tr('Удалить из избранного') : tr('Добавить в избранное')))),
                      PopupMenuItem(value: 'sub', child: ListTile(leading: Icon(LucideIcons.folderPlus), title: Text(tr('Новый подпроект')))),
                      PopupMenuItem(
                          value: 'focus',
                          child: ListTile(leading: const Icon(LucideIcons.focus), title: Text(app.focusId == projectId ? tr('Убрать фокус') : tr('Фокус')))),
                      PopupMenuItem(
                          value: 'review',
                          child: ListTile(
                              leading: const Icon(LucideIcons.clipboardCheck),
                              title: Text(tr('Проверка')),
                              subtitle: Text(reviewIntervals[reviewInterval(app.store, projectId!)] ?? ''))),
                      PopupMenuItem(
                          value: 'convert',
                          child: ListTile(
                              leading: Icon(pr?.kind == ProjectKind.notebook ? LucideIcons.folder : LucideIcons.stickyNotes),
                              title: Text(pr?.kind == ProjectKind.notebook ? tr('Конвертировать в проект') : tr('Конвертировать в блокнот')))),
                      PopupMenuItem(value: 'share', child: ListTile(leading: Icon(LucideIcons.share2), title: Text(tr('Поделиться списком')))),
                      PopupMenuItem(value: 'csv', child: ListTile(leading: Icon(LucideIcons.fileSpreadsheet), title: Text(tr('Экспорт шаблона в CSV')))),
                      PopupMenuItem(value: 'archiveProject', child: ListTile(leading: const Icon(LucideIcons.archive), title: Text(tr('Архивировать {0}', [noun])))),
                      PopupMenuItem(value: 'delete', child: ListTile(leading: const Icon(LucideIcons.trash2), title: Text(tr('Удалить {0}', [noun])))),
                    ];
                    },
                  ),
                if (folder == Folder.habits && projectId == null)
                  PopupMenuButton<String>(
                    icon: const Icon(LucideIcons.ellipsisVertical),
                    onSelected: (_) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => HabitArchiveScreen(app))),
                    itemBuilder: (_) => [PopupMenuItem(value: 'archive', child: Text(tr('Архив привычек')))],
                  ),
                if (folder == Folder.archive && projectId == null)
                  PopupMenuButton<String>(
                    icon: const Icon(LucideIcons.ellipsisVertical),
                    onSelected: (v) => _clearArchive(context, projects: v == 'projects'),
                    itemBuilder: (_) => [
                      PopupMenuItem(value: 'tasks', child: Text(tr('Очистить архив'))),
                      PopupMenuItem(value: 'projects', child: Text(tr('Очистить архив проектов'))),
                    ],
                  ),
                if (folder == Folder.trash && projectId == null)
                  PopupMenuButton<String>(
                    icon: const Icon(LucideIcons.ellipsisVertical),
                    onSelected: (_) async {
                      final ok = await showDialog<bool>(
                        context: context,
                        builder: (c) => AlertDialog(
                          title: Text(tr('Очистить корзину?')),
                          content: Text(tr('Задачи будут удалены навсегда, восстановить их будет нельзя.')),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Отменить'))),
                            TextButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('Очистить'))),
                          ],
                        ),
                      );
                      if (ok == true) await app.run((r) => r.emptyTrash());
                    },
                    itemBuilder: (_) => [PopupMenuItem(value: 'empty', child: Text(tr('Очистить корзину')))],
                  ),
                const SizedBox(width: 4),
              ],
            ),
      body: _mainBody(context),
      // Без tooltip: Tooltip сам забирает долгое нажатие, а оно — голосовой ввод.
      floatingActionButton: Semantics(
        label: tr('Создать задачу'),
        hint: tr('Удерживайте для голосового ввода'),
        child: GestureDetector(
          onLongPressStart: (_) => startVoice(context, app, folder: folder, projectId: projectId, date: _newDate, hold: true),
          // Экран записи — слой поверх, касание остаётся у «＋»: отпустить = сохранить, влево = отменить.
          onLongPressMoveUpdate: (e) => e.offsetFromOrigin.dx < -100 ? voiceCancelHold() : null,
          onLongPressEnd: (_) => voiceRelease(),
          child: CreateButton(
            onPressed: () => switch (projectId == null ? folder : null) {
              Folder.habits => createHabit(context, app),
              Folder.tags => editTag(context, app, null),
              _ => showQuickAdd(context, app, folder: folder, projectId: projectId, date: _newDate),
            },
          ),
        ),
      ),
      bottomNavigationBar: Column(mainAxisSize: MainAxisSize.min, children: [
        PomodoroMiniBar(app),
        Container(
        color: pal.surface,
        child: SafeArea(
          top: false,
          child: SizedBox(
            height: Sz.bottomBar,
            child: Row(
              children: [
                _NavItem(LucideIcons.menu, tr('Меню'), false, () => _openMenu(context)),
                for (final f in slotsOf(app))
                  if (f == null)
                    const Spacer() // пустой слот держит место, чтобы панель не разъезжалась
                  else
                  _NavItem(_icons[f]!, folderTitles[f]!, f == folder && projectId == null, () {
                    if (f == Folder.search) {
                      _search(context); // поиск — отдельный экран, не раздел
                      return;
                    }
                    if (f == Folder.pomodoro) {
                      openPomodoro(context, app);
                      return;
                    }
                    _go(f, null);
                  }, onLongPress: () => _snack(context, tr('Кнопки панели: Настройки → Интерфейс'))),
                const SizedBox(width: Sz.fab + 24), // место под FAB
              ],
            ),
          ),
        ),
      ),
      ]),
    );
  }

  // ---------------- фокус и проверка (wiki rezhim-fokusa, proverka) ----------------

  Future<void> _toggleFocus(String pid) => app.setSetting('focus', app.focusId == pid ? '' : pid);

  /// Начать проверку: открыть первый проект, ждущий проверки.
  void _startReview(BuildContext context) {
    final q = reviewQueue(app.store, app.today);
    if (q.isEmpty) return _snack(context, tr('Все проекты проверены'));
    app.setReviewing(true);
    _go(folder, q.first.id);
  }

  /// Соседний в очереди проверки ([step] ±1); текущий не в очереди — первый.
  void _reviewStep(int step, {bool skipCurrent = false}) {
    final q = [for (final p in reviewQueue(app.store, app.today)) if (!skipCurrent || p.id != projectId) p.id];
    if (q.isEmpty) return;
    final i = q.indexOf(projectId ?? '');
    _go(folder, i < 0 ? q.first : q[(i + step) % q.length]);
  }

  Future<void> _reviewed(BuildContext context) async {
    final pid = projectId!;
    final rest = reviewQueue(app.store, app.today).where((p) => p.id != pid).toList();
    await app.markReviewed(pid);
    if (!context.mounted) return;
    if (rest.isEmpty) {
      app.setReviewing(false);
      return _snack(context, tr('Проверка закончена: все проекты проверены'));
    }
    _go(folder, rest.first.id);
  }

  Widget _banner(BuildContext context) {
    final pal = context.pal;
    Widget bar(List<Widget> rows) => Container(
          width: double.infinity,
          color: context.accent.withValues(alpha: 0.18),
          padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
          child: Column(mainAxisSize: MainAxisSize.min, children: rows),
        );
    if (app.reviewing) {
      final q = reviewQueue(app.store, app.today);
      final p = app.store.project(projectId);
      final last = p == null ? null : lastReview(app.store, p.id);
      final next = p == null ? null : nextReview(app.store, p);
      String d(LocalDate x) => '${x.day.toString().padLeft(2, '0')}.${x.month.toString().padLeft(2, '0')}.${x.year % 100}'; // как в wiki: 10.02.23
      final info = p == null
          ? tr('Откройте проект для проверки')
          : tr('Последняя: {0}{1}', [last == null ? tr('не было') : d(last), next == null ? '' : tr(' · следующая: {0}', [d(next)])]);
      return bar([
        Row(children: [
          Icon(LucideIcons.clipboardCheck, size: 20, color: context.accent),
          const SizedBox(width: 12),
          Expanded(child: Text(q.isEmpty ? tr('Проверка: всё проверено') : tr('Проверка: осталось {0}', [q.length]), style: Ty.body.copyWith(color: pal.text))),
          TextButton(onPressed: () => app.setReviewing(false), child: Text(tr('Закончить'))),
        ]),
        Row(children: [
          Expanded(child: Text(info, maxLines: 2, overflow: TextOverflow.ellipsis, style: Ty.caption.copyWith(color: pal.textSecondary))),
          IconButton(tooltip: tr('Предыдущий'), icon: const Icon(LucideIcons.chevronUp), onPressed: q.isEmpty ? null : () => _reviewStep(-1)),
          IconButton(tooltip: tr('Следующий'), icon: const Icon(LucideIcons.chevronDown), onPressed: q.isEmpty ? null : () => _reviewStep(1)),
          TextButton.icon(
            onPressed: p == null ? null : () => _reviewed(context),
            icon: const Icon(LucideIcons.check, size: 18),
            label: Text(tr('Проверено')),
          ),
        ]),
      ]);
    }
    final f = app.store.project(app.focusId);
    if (f == null) return const SizedBox.shrink();
    return bar([
      Row(children: [
        Icon(LucideIcons.focus, size: 20, color: context.accent),
        const SizedBox(width: 12),
        Expanded(
          child: Text(tr('Вы в фокусе на «{0}»', [f.title]), maxLines: 1, overflow: TextOverflow.ellipsis, style: Ty.body.copyWith(color: pal.text)),
        ),
        TextButton(onPressed: () => app.setSetting('focus', ''), child: Text(tr('Убрать фокус'))),
      ]),
    ]);
  }

  /// Задачи текущего экрана в порядке показа (для «Выбрать все»); null — экран не список задач.
  List<Task>? _visible() {
    final s = app.store;
    if (projectId != null) {
      return [for (final r in projectRows(s, projectId!, collapsedSections(s), _lens())) if (r.task case final t? when !t.isTemplate) t];
    }
    return switch (folder) {
      Folder.today => _todayView(app).all,
      Folder.plans => plansVisible(app, planDay),
      Folder.inbox => sel.inbox(app.view)..sort(taskComparator(listSort(app, 'inbox'), app.today)),
      Folder.noProject => sel.noProject(app.view),
      Folder.someday => sel.someday(app.view)..sort(taskComparator(listSort(app, 'someday'), app.today)),
      Folder.archive => sel.archive(s),
      Folder.trash => sel.trash(s),
      Folder.filter => filterTasks(app),
      _ => null,
    };
  }

  /// Задачи страницы для поиска: в проекте — и в свёрнутых секциях.
  List<Task> _pageTasks() => projectId == null
      ? _visible() ?? const []
      : [for (final r in projectRows(app.store, projectId!, const {}, _lens())) if (r.task case final t? when !t.isTemplate) t];

  Widget _body(BuildContext context) {
    if (projectId != null) {
      final subs = ProjectExtras(app, projectId!,
          open: (id) => _go(folder, id), add: (id) => showQuickAdd(context, app, folder: folder, projectId: id));
      final Widget inner;
      if (isKanban(app, projectId!)) {
        final s = app.store, lens = _lens(), pid = projectId!;
        inner = KanbanBoard(app, pid,
            [
              (key: '', title: null, tasks: sectionTasks(s, pid, null, lens)),
              for (final sec in sectionsOf(s, pid)) (key: sec.id, title: sec.title, tasks: sectionTasks(s, pid, sec.id, lens)),
            ],
            key: ValueKey('board:$pid'),
            footer: subs,
            addTask: (col, lane) => showQuickAdd(context, app,
                folder: folder, projectId: pid, sectionId: lane.isEmpty ? null : lane, card: (board: pid, columnId: col)));
      } else if (projectRows(app.store, projectId!, const {}, (sort: TaskSort.custom, filter: null, today: app.today, templates: showTemplates(app, projectId!)), openSubs(app.store)).isEmpty && archivedInProject(app.store, projectId!).isEmpty) {
        inner = _Empty(app.store.project(projectId)?.kind == ProjectKind.notebook ? tr('В блокноте пока нет заметок') : tr('В проекте пока нет задач'));
      } else if (_filter != null && projectRows(app.store, projectId!, const {}, _lens()).every((r) => r.task == null)) {
        inner = _Empty(tr('Нет задач по фильтру'));
      } else {
        inner = ProjectView(app, projectId!,
            key: ValueKey(projectId), // иначе при переходе проект→проект остаётся кэш строк прежнего
            lens: _lens(),
            openProject: (id) => _go(folder, id),
            addTask: (sec, {projectId}) =>
                showQuickAdd(context, app, folder: folder, projectId: projectId ?? this.projectId, sectionId: sec));
      }
      final desc = app.store.project(projectId)?.description.trim() ?? '';
      if (desc.isEmpty) return inner;
      return Column(children: [ProjectDescription(desc), Expanded(child: inner)]);
    }
    return switch (folder) {
      Folder.today => isKanban(app, todayBoard)
          ? KanbanBoard(app, todayBoard,
              [
                for (final g in _todayView(app).groups)
                  (key: 'today:${g.kind}:${g.tagId ?? g.projectId ?? g.title}', title: g.kind == 'main' ? null : g.title, tasks: g.tasks),
              ],
              key: const ValueKey('board:today'),
              addTask: (col, _) => showQuickAdd(context, app, folder: Folder.today, card: (board: todayBoard, columnId: col)))
          : _Today(app),
      Folder.plans => PlansView(app, day: planDay, onDay: (d) => setState(() => _planDay = d)),
      Folder.calendar => CalendarView(app),
      Folder.habits => HabitsView(app),
      Folder.tags => TagsView(app),
      Folder.inbox => _TaskList(app, _visible()!, empty: tr('Входящие пусты'), reorder: listSort(app, 'inbox') == TaskSort.custom),
      Folder.noProject => _TaskList(app, _visible()!, empty: tr('Нет задач без проекта')),
      Folder.someday => _TaskList(app, _visible()!, empty: tr('Нет задач «когда-нибудь»'), reorder: listSort(app, 'someday') == TaskSort.custom),
      Folder.archive => _archive(context),
      Folder.trash => _trash(context),
      Folder.filter => FilterView(app),
      _ => const SizedBox.shrink(),
    };
  }

  /// wiki arkhivirovanie: потянуть список вниз — архивировать выполненные (в проекте — только его).
  Widget _pullToArchive(BuildContext context, Widget child) {
    const lists = {Folder.today, Folder.plans, Folder.inbox, Folder.noProject, Folder.someday};
    if (projectId == null && !lists.contains(folder)) return child;
    return RefreshIndicator(
      notificationPredicate: (n) => !_sel.active && n.metrics.axis == Axis.vertical,
      onRefresh: () async {
        final n = await app.archiveCompleted(projectId: projectId);
        if (context.mounted) _snack(context, n == 0 ? tr('Нечего архивировать') : tr('В архив: {0}', [n]));
      },
      child: child,
    );
  }

  /// «Вставить» из ⋮ проекта: копии задач (без секции) или секции целиком; буфер остаётся — можно вставить ещё раз.
  /// wiki shablony-proektov: шаблон проекта в CSV; загрузить обратно — Настройки → «Импорт из файла».
  Future<void> _exportCsv(BuildContext context, String projectId) async {
    try {
      final csv = await exportProjectCsv(app.repo.db, projectId);
      final title = app.store.project(projectId)?.title ?? 'project';
      final name = '${title.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')}.csv';
      // BOM — чтобы Excel открыл кириллицу как UTF-8.
      final uri = await FilePicker.saveFile(fileName: name, bytes: Uint8List.fromList(utf8.encode('﻿$csv')), mimeType: 'text/csv');
      if (uri != null && context.mounted) _snack(context, tr('Шаблон сохранён'));
    } catch (e) {
      if (context.mounted) _snack(context, tr('Ошибка: {0}', [e]));
    }
  }

  Future<void> _paste(BuildContext context, String projectId) async {
    final c = app.clip;
    if (c == null) return;
    if (c.section) {
      await app.run((r) => r.pasteSection(c.ids.single, projectId));
      if (context.mounted) _snack(context, tr('Секция вставлена'));
    } else {
      final n = (await app.run((r) => r.pasteTasks(c.ids, projectId: projectId))).length;
      if (context.mounted) _snack(context, n == 0 ? tr('Нечего вставить') : tr('Вставлено: {0}', [n]));
    }
  }

  /// wiki notepads: проект ⇄ блокнот; уже созданные записи не меняют тип, меняется только тип новых.
  Future<void> _convertProject(BuildContext context, String id) async {
    final p = app.store.project(id)!;
    p.kind = p.kind == ProjectKind.notebook ? ProjectKind.project : ProjectKind.notebook;
    await app.run((r) => r.saveProject(p));
    if (context.mounted) _snack(context, p.kind == ProjectKind.notebook ? tr('Теперь это блокнот: новые записи — заметки') : tr('Теперь это проект: новые записи — задачи'));
  }

  Future<void> _archiveProject(BuildContext context, String id) async {
    final p = app.store.project(id)!;
    await app.run((r) => r.setProjectState(id, archived: true));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(tr('«{0}» в архиве', [p.title])),
      persist: false,
      action: SnackBarAction(label: tr('Отменить'), onPressed: () => app.run((r) => r.setProjectState(id, archived: false))),
    ));
  }

  /// «Очистить архив» — задачи в корзину; «Очистить архив проектов» — проекты в корзину (их архивные задачи остаются).
  Future<void> _clearArchive(BuildContext context, {required bool projects}) async {
    final ps = archivedProjects(app.store);
    final ts = sel.archive(app.store);
    if (projects ? ps.isEmpty : ts.isEmpty) return _snack(context, tr('Архив пуст'));
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(projects ? tr('Очистить архив проектов?') : tr('Очистить архив?')),
        content: Text(projects ? tr('Проекты ({0}) попадут в корзину.', [ps.length]) : tr('Задачи ({0}) попадут в корзину.', [ts.length])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Отменить'))),
          TextButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('Очистить'))),
        ],
      ),
    );
    if (ok != true) return;
    await app.run((r) async {
      if (!projects) {
        await r.softDelete([for (final t in ts) t.id]);
        return;
      }
      for (final p in ps) {
        await r.setProjectState(p.id, deleted: true);
      }
    });
  }

  /// Архив: вкладки Задачи / Проекты (wiki arkhiv-proektov).
  Widget _archive(BuildContext context) {
    final pal = context.pal;
    final ps = archivedProjects(app.store);
    return DefaultTabController(
      length: 2,
      child: Column(children: [
        TabBar(tabs: [Tab(text: tr('Задачи')), Tab(text: tr('Проекты'))]),
        Expanded(
          child: TabBarView(children: [
            _TaskList(app, _visible()!, empty: tr('Архив пуст')),
            if (ps.isEmpty)
              _Empty(tr('Архив проектов пуст'))
            else
              ListView(padding: const EdgeInsets.only(bottom: 96), children: [
                for (final p in ps)
                  ListTile(
                    leading: projectIcon(p),
                    title: Text(p.title, style: Ty.body.copyWith(color: pal.text)),
                    subtitle: Text(tr('Задач: {0}', [app.store.tasks.where((t) => t.projectId == p.id && t.archivedAt == p.archivedAt && t.parentId == null).length]),
                        style: Ty.caption.copyWith(color: pal.textSecondary)),
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton(
                        tooltip: tr('Восстановить из архива'),
                        icon: Icon(LucideIcons.archiveRestore, color: context.accent),
                        onPressed: () => app.run((r) => r.setProjectState(p.id, archived: false)),
                      ),
                      IconButton(
                        tooltip: tr('Удалить проект'),
                        icon: const Icon(LucideIcons.trash2, color: dangerColor),
                        onPressed: () => deleteProject(context, app, p),
                      ),
                    ]),
                  ),
              ]),
          ]),
        ),
      ]),
    );
  }

  /// Корзина: сверху удалённые проекты (wiki vlozhennye-proekty), ниже задачи.
  Widget _trash(BuildContext context) {
    final ps = trashProjects(app.store);
    final list = _TaskList(app, _visible()!, empty: ps.isEmpty ? tr('Корзина пуста') : tr('Задач в корзине нет'));
    if (ps.isEmpty) return list;
    final pal = context.pal;
    return Column(children: [
      ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.35),
        child: ListView(shrinkWrap: true, children: [
          for (final p in ps)
            ListTile(
              leading: projectIcon(p),
              title: Text(p.title, style: Ty.body.copyWith(color: pal.text)),
              subtitle: Text(app.store.project(p.parentId) == null ? tr('Проект') : tr('Проект в «{0}»', [app.store.project(p.parentId)!.title]),
                  style: Ty.caption.copyWith(color: pal.textSecondary)),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(
                  tooltip: tr('Восстановить'),
                  icon: Icon(LucideIcons.undo2, color: context.accent),
                  onPressed: () => app.run((r) => r.restoreProject(p.id)),
                ),
                IconButton(
                  tooltip: tr('Удалить навсегда'),
                  icon: const Icon(LucideIcons.trash2, color: dangerColor),
                  onPressed: () async {
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (c) => AlertDialog(
                        title: Text(tr('Удалить «{0}» навсегда?', [p.title])),
                        content: Text(tr('Вложенные проекты и задачи удалятся без возможности восстановления.')),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr('Отменить'))),
                          TextButton(onPressed: () => Navigator.pop(c, true), child: Text(tr('Удалить'))),
                        ],
                      ),
                    );
                    if (ok == true) await app.run((r) => r.purgeProject(p.id));
                  },
                ),
              ]),
            ),
        ]),
      ),
      const Divider(),
      Expanded(child: list),
    ]);
  }

  Future<void> _openMenu(BuildContext context) async {
    final r = await showModalBottomSheet<(Folder?, String?)>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (c) => _Menu(app, current: projectId == null ? folder : null, review: () => _startReview(context)),
    );
    if (r == null || !context.mounted) return;
    if (r.$1 == Folder.search) return _search(context);
    if (r.$1 == Folder.pomodoro) return openPomodoro(context, app);
    _go(r.$1 ?? folder, r.$2);
  }

  Future<void> _search(BuildContext context, {(String, List<Task> Function())? page}) async {
    final pid = await openSearch(context, app, page: page);
    if (pid != null) _go(folder, pid);
  }
}

/// Интервал проверки проекта: свой или «как в настройках».
Future<void> pickReview(BuildContext context, AppState app, String pid) async {
  final global = reviewIntervals[app.store.setting('reviewInterval', '1w')]!;
  final r = await pickFrom<String>(context, tr('Проверка проекта'), [
    (tr('Как в настройках ({0})', [global]), ''),
    for (final e in reviewIntervals.entries) (e.value, e.key),
  ]);
  if (r != null) await app.setSetting('review:$pid', r.$1);
}

void _snack(BuildContext context, String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

class _NavItem extends StatelessWidget {
  const _NavItem(this.icon, this.label, this.selected, this.onTap, {this.onLongPress});
  final VoidCallback? onLongPress;
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = selected ? context.accent : context.pal.textSecondary;
    return Expanded(
      child: InkResponse(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Semantics(
          selected: selected,
          button: true,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: Sz.icon, color: c),
              const SizedBox(height: 4),
              Text(
                label,
                style: Ty.navLabel.copyWith(color: c),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Разделы, закреплённые в меню (wiki: interface — булавка в ⋮ «Все разделы»; Настройки → Интерфейс → Меню).
const _defaultMenu = [Folder.inbox, Folder.today, Folder.plans, Folder.calendar, Folder.habits];

List<Folder> menuFolders(AppState app) {
  final m = Folder.values.asNameMap();
  final raw = app.store.setting('menuFolders', '');
  if (raw.isEmpty) return _defaultMenu;
  return [for (final f in _ready) if (raw.split(',').contains(f.name) && m[f.name] != null) f];
}

Future<void> _togglePin(AppState app, Folder f) {
  final cur = menuFolders(app).toSet();
  if (!cur.remove(f)) cur.add(f);
  // Пустая строка = значения по умолчанию, поэтому «ничего не закреплено» пишем как '-'.
  return app.setSetting('menuFolders', cur.isEmpty ? '-' : [for (final x in _ready) if (cur.contains(x)) x.name].join(','));
}

/// Все разделы с булавками. Возвращает раздел, если по нему нажали.
Future<Folder?> showAllFolders(BuildContext context, AppState app) => showModalBottomSheet<Folder>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (c) => ListenableBuilder(
    listenable: app,
    builder: (c, _) {
      final pinned = menuFolders(app);
      return ListView(shrinkWrap: true, padding: const EdgeInsets.symmetric(vertical: 8), children: [
        for (final f in _ready)
          ListTile(
            leading: Icon(_icons[f]),
            title: Text(folderTitles[f]!),
            onTap: () => Navigator.pop(c, f),
            trailing: IconButton(
              tooltip: pinned.contains(f) ? tr('Открепить из меню') : tr('Закрепить в меню'),
              icon: Icon(pinned.contains(f) ? LucideIcons.pin : LucideIcons.pinOff,
                  color: pinned.contains(f) ? c.accent : c.pal.textSecondary),
              onPressed: () => _togglePin(app, f),
            ),
          ),
      ]);
    },
  ),
);

class _Menu extends StatefulWidget {
  const _Menu(this.app, {required this.review, this.current});
  final AppState app;
  final Folder? current; // открытый раздел — подсвечен, как на референсе
  final VoidCallback review; // начать проверку проектов
  @override
  State<_Menu> createState() => _MenuState();
}

class _MenuState extends State<_Menu> {
  String q = '';
  bool _dragging = false;
  Offset? _down; // где палец коснулся проекта — «удержал без движения» = меню проекта
  AppState get app => widget.app;

  Set<String> get _expanded => app.store.setting('menuProjectsExpanded', '').split(',').where((x) => x.isNotEmpty).toSet();
  Future<void> _setExpanded(Set<String> e) => app.setSetting('menuProjectsExpanded', e.join(',')).then((_) => mounted ? setState(() {}) : null);

  /// Вложить проект перетаскиванием (wiki vlozhennye-proekty); [parent] null — на верхний уровень.
  Future<void> _nest(String child, String? parent) async {
    final p = app.store.project(child);
    if (p == null || p.parentId == parent || !canNestProject(app.store, child, parent)) return;
    HapticFeedback.mediumImpact();
    if (parent != null) await _setExpanded({..._expanded, parent});
    await app.run((r) => r.saveProject(p..parentId = parent));
    if (mounted) setState(() {});
  }

  Future<void> _projectMenu(BuildContext context, Project p) async {
    final r = await pickFrom<String>(context, p.title, [
      (tr('Редактировать {0}', [projectNoun(p)]), 'edit'),
      (tr('Новый подпроект'), 'sub'),
      (app.focusId == p.id ? tr('Убрать фокус') : tr('Фокус'), 'focus'),
      (tr('Проверка: {0}', [reviewIntervals[reviewInterval(app.store, p.id)]]), 'review'),
      (tr('Удалить {0}', [projectNoun(p)]), 'delete'),
    ]);
    if (r == null || !context.mounted) return;
    switch (r.$1) {
      case 'edit':
        await editProject(context, app, p);
      case 'sub':
        await editProject(context, app, null, parentId: p.id);
      case 'focus':
        await app.setSetting('focus', app.focusId == p.id ? '' : p.id);
      case 'review':
        await pickReview(context, app, p.id);
      default:
        await deleteProject(context, app, p);
    }
    if (mounted) setState(() {});
  }

  Widget _projectTile(BuildContext context, ProjectTreeRow r, Set<String> expanded) {
    final pal = context.pal;
    final p = r.project;
    Widget tile(bool highlight) => Container(
          constraints: const BoxConstraints(minHeight: 52),
          color: highlight ? context.accent.withValues(alpha: 0.18) : null,
          padding: EdgeInsets.only(left: 16.0 + 24 * r.depth),
          child: Row(children: [
            Stack(clipBehavior: Clip.none, children: [
              projectIcon(p),
              // wiki proverka: красный — пора проверить, зелёный — проверен сегодня
              if (app.reviewing)
                if (switch (reviewMark(app.store, p, app.today)) { ReviewMark.due => dangerColor, ReviewMark.done => Colors.green, _ => null }
                    case final c?)
                  Positioned(
                    right: -3,
                    top: -3,
                    child: Container(width: 8, height: 8, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
                  ),
            ]),
            const SizedBox(width: 16),
            Expanded(child: Text(p.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: Ty.body.copyWith(color: pal.text))),
            if (r.hasChildren)
              IconButton(
                tooltip: expanded.contains(p.id) ? tr('Свернуть') : tr('Развернуть'),
                icon: Icon(expanded.contains(p.id) ? LucideIcons.chevronDown : LucideIcons.chevronRight, color: pal.textSecondary),
                onPressed: () => _setExpanded(expanded.contains(p.id) ? ({...expanded}..remove(p.id)) : {...expanded, p.id}),
              )
            else
              const SizedBox(width: 48),
          ]),
        );
    final open = InkWell(onTap: () => Navigator.pop(context, (null, p.id)), child: tile(false));
    // Удержать и потянуть на проект — вложить; удержать без движения — меню проекта.
    final drag = LongPressDraggable<String>(
      data: p.id,
      hapticFeedbackOnStart: true,
      onDragStarted: () => setState(() => _dragging = true),
      onDragEnd: (_) => setState(() => _dragging = false),
      feedback: Material(
        elevation: 6,
        color: pal.surfaceHigh,
        child: SizedBox(width: MediaQuery.sizeOf(context).width, child: tile(false)),
      ),
      childWhenDragging: Opacity(opacity: 0.4, child: tile(false)),
      child: open,
    );
    final held = Listener(
      onPointerDown: (e) => _down = e.position,
      onPointerUp: (e) {
        if (_dragging && _down != null && (e.position - _down!).distance < 24) _projectMenu(context, p);
      },
      child: drag,
    );
    return DragTarget<String>(
      key: ValueKey('menu-project-${p.id}'),
      onWillAcceptWithDetails: (d) => d.data != p.id && app.store.project(d.data)?.parentId != p.id && canNestProject(app.store, d.data, p.id),
      onAcceptWithDetails: (d) => _nest(d.data, p.id),
      builder: (c, cand, _) => cand.isEmpty ? held : tile(true),
    );
  }

  int? _count(Folder f) {
    final n = switch (f) {
      Folder.inbox => sel.inbox(app.view).where((t) => t.isOpen).length,
      Folder.today => _todayView(app).all.where((t) => t.isOpen && t.archivedAt == null).length,
      _ => 0,
    };
    return n == 0 ? null : n;
  }

  Widget _folder(BuildContext context, Folder f) => ListTile(
    selected: f == widget.current,
    selectedTileColor: context.pal.surfaceHigh,
    selectedColor: context.accent,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    leading: Icon(_icons[f]),
    title: Text(folderTitles[f]!, style: Ty.body.copyWith(color: context.pal.text)),
    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
      // wiki otslezhivanie-prosrochennykh-zadach: «Отслеживать» — счётчик просроченных у «Сегодня»
      if (f == Folder.today && app.overdueMode == OverdueMode.track)
        if (app.view.tasks.where((t) => t.deletedAt == null && t.archivedAt == null && overdueDays(t, app.today) > 0).length
            case final n when n > 0)
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Text('$n', style: Ty.body.copyWith(color: dangerColor)),
          ),
      if (_count(f) != null) Text('${_count(f)}', style: Ty.body.copyWith(color: context.pal.textSecondary)),
    ]),
    onTap: () => Navigator.pop(context, (f, null)),
  );

  String? _favRemove; // элемент «Избранного», у которого после долгого нажатия видна 🗑

  static const _favIcons = {
    'task': LucideIcons.squareCheck,
    'project': LucideIcons.folder,
    'section': LucideIcons.layers,
    'tag': LucideIcons.tag,
    'filter': LucideIcons.listFilter,
  };

  void _openFav(BuildContext context, sel.Fav f) {
    switch (f.type) {
      case 'project':
        Navigator.pop(context, (null, f.id));
      case 'section':
        final pid = app.store.sections.where((x) => x.id == f.id).firstOrNull?.projectId;
        Navigator.pop(context, (null, pid));
      case 'task':
        Navigator.pop(context);
        openTask(context, app, app.store.task(f.id)!);
      case 'tag':
        Navigator.pop(context);
        openTagTasks(context, app, {f.id}); // wiki: тег открывает задачи с ним
      case 'filter': // сохранённый фильтр становится текущим в разделе «Фильтр»
        app.setSetting('filter', app.store.savedFilters[f.id]!.query);
        Navigator.pop(context, (Folder.filter, null));
    }
  }

  /// Блок «Избранное» (wiki izbrannoe): тап — открыть, ручка — порядок, долгое нажатие — 🗑.
  List<Widget> _favorites(BuildContext context) {
    final favs = sel.favoriteItems(app.store);
    if (favs.isEmpty) return const [];
    final pal = context.pal;
    String key(sel.Fav f) => '${f.type}:${f.id}';
    return [
      const Divider(indent: Sz.textX),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: Text(tr('Избранное'), style: Ty.caption.copyWith(color: pal.textSecondary)),
      ),
      ReorderableListView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        buildDefaultDragHandles: false,
        itemCount: favs.length,
        onReorderItem: (from, to) async {
          final l = [for (final f in favs) key(f)];
          l.insert(to, l.removeAt(from));
          await app.run((r) => r.reorderFavorites(l));
          if (mounted) setState(() {});
        },
        itemBuilder: (c, i) {
          final f = favs[i];
          final k = key(f);
          final tag = f.type == 'tag' ? app.store.tag(f.id) : null;
          final proj = f.type == 'project' ? app.store.project(f.id) : null;
          return ListTile(
            key: ValueKey(k),
            leading: proj != null ? projectIcon(proj) : Icon(_favIcons[f.type], color: tag != null ? Color(tag.color) : null),
            title: Text(f.title, style: Ty.body.copyWith(color: pal.text), maxLines: 1, overflow: TextOverflow.ellipsis),
            onTap: () => _favRemove == k ? setState(() => _favRemove = null) : _openFav(context, f),
            onLongPress: () => setState(() => _favRemove = k),
            trailing: _favRemove == k
                ? IconButton(
                    tooltip: tr('Удалить из избранного'),
                    icon: const Icon(LucideIcons.trash2, color: dangerColor),
                    onPressed: () async {
                      await app.run((r) => f.type == 'filter' ? r.deleteFilter(f.id) : r.setFavorite(f.type, f.id, false));
                      if (mounted) setState(() => _favRemove = null);
                    },
                  )
                : ReorderableDragStartListener(
                    index: i,
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Icon(LucideIcons.gripVertical, color: pal.textSecondary, semanticLabel: tr('Перетащить')),
                    ),
                  ),
          );
        },
      ),
    ];
  }

  Widget _project(BuildContext context, Project p) => ListTile(
    leading: projectIcon(p),
    title: Text(p.title, style: Ty.body.copyWith(color: context.pal.text)),
    onTap: () => Navigator.pop(context, (null, p.id)),
  );

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final expanded = _expanded;
    final open = app.store.setting('menuProjectsOpen', '1') == '1';
    final query = q.trim().toLowerCase();
    void go(Folder f) => Navigator.pop(context, (f, null));
    Widget tool(IconData icon, String tip, VoidCallback onTap, {bool active = false}) => Expanded(
      child: IconButton(tooltip: tip, icon: Icon(icon, color: active ? context.accent : pal.textSecondary), onPressed: onTap),
    );
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 1, // на референсе меню во всю высоту
      builder: (c, scroll) => Column(children: [
        Expanded(
          child: ListView(controller: scroll, children: [
            Center(
              child: Container(
                margin: const EdgeInsets.symmetric(vertical: 8),
                width: 36,
                height: 4,
                decoration: BoxDecoration(color: pal.divider, borderRadius: BorderRadius.circular(2)),
              ),
            ),
            Card(
              color: pal.surfaceHigh,
              margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: ListTile(
                leading: CircleAvatar(backgroundColor: context.accent, foregroundColor: Colors.white, child: Text(app.demo ? tr('Д') : tr('Л'))),
                title: Text(app.demo ? tr('Демо-режим') : tr('Локально'), style: Ty.body.copyWith(color: pal.text)),
                subtitle: Text(app.demo ? tr('Примеры, ваши данные не тронуты') : tr('Данные на телефоне'), style: Ty.caption.copyWith(color: pal.textSecondary)),
                trailing: IconButton(
                  tooltip: tr('Настройки'),
                  icon: const Icon(LucideIcons.settings),
                  onPressed: () {
                    Navigator.pop(context);
                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => SettingsScreen(app)));
                  },
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: TextField(
                onChanged: (v) => setState(() => q = v),
                decoration: InputDecoration(
                  prefixIcon: const Icon(LucideIcons.search),
                  hintText: tr('Поиск разделов и проектов'),
                  filled: true,
                  fillColor: pal.surfaceHigh,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                ),
              ),
            ),
            if (query.isNotEmpty) ...[
              // Поиск идёт по всем разделам, в том числе не закреплённым.
              for (final f in _ready)
                if (folderTitles[f]!.toLowerCase().contains(query)) _folder(context, f),
              for (final p in app.view.activeProjects)
                if (p.title.toLowerCase().contains(query)) _project(context, p),
            ] else ...[
              for (final f in menuFolders(app)) _folder(context, f),
              ..._favorites(context),
              const Divider(indent: Sz.textX),
              DragTarget<String>(
                onWillAcceptWithDetails: (d) => app.store.project(d.data)?.parentId != null,
                onAcceptWithDetails: (d) => _nest(d.data, null),
                builder: (c, cand, _) => ListTile(
                tileColor: cand.isEmpty ? null : context.accent.withValues(alpha: 0.18),
                leading: const Icon(LucideIcons.layoutGrid),
                title: Text(_dragging ? tr('Сюда — на верхний уровень') : tr('Мои проекты и списки'), style: Ty.body.copyWith(color: pal.text)),
                onTap: () => app.setSetting('menuProjectsOpen', open ? '0' : '1').then((_) => setState(() {})),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  IconButton(
                    tooltip: tr('Новый проект'),
                    icon: Icon(LucideIcons.plus, color: context.accent),
                    onPressed: () async {
                      await editProject(context, app, null);
                      if (mounted) setState(() {});
                    },
                  ),
                  Icon(open ? LucideIcons.chevronDown : LucideIcons.chevronRight, color: pal.textSecondary),
                ]),
              )),
              if (open) for (final r in projectTreeRows(app.view, expanded)) _projectTile(context, r, expanded),
            ],
          ]),
        ),
        // Тулбар меню (wiki: verkhniy-i-nizhniy-tulbary): поиск, помодоро, уведомления, все разделы.
        SafeArea(
          top: false,
          child: Row(children: [
            tool(LucideIcons.menu, tr('Закрыть меню'), () => Navigator.pop(context), active: true),
            tool(LucideIcons.search, tr('Поиск'), () => go(Folder.search)),
            tool(LucideIcons.botMessageSquare, tr('AI-ассистент'), () {
              Navigator.pop(context);
              Navigator.of(context).push(MaterialPageRoute(builder: (_) => AssistantScreen(app)));
            }),
            tool(LucideIcons.timer, tr('Помодоро'), () => go(Folder.pomodoro)),
            tool(LucideIcons.clipboardCheck, tr('Проверка проектов'), () {
              Navigator.pop(context);
              widget.review();
            }, active: app.reviewing),
            // wiki uvedomleniya: перечёркнутый колокольчик — уведомления в приложении выключены
            tool(app.store.flag('notificationsEnabled', true) ? LucideIcons.bell : LucideIcons.bellOff, tr('Уведомления'), () {
              Navigator.pop(context);
              Navigator.of(context).push(MaterialPageRoute(builder: (_) => NotifHistoryScreen(app)));
            }),
            tool(LucideIcons.ellipsisVertical, tr('Все разделы'), () async {
              final f = await showAllFolders(context, app);
              if (f != null && context.mounted) go(f);
            }),
          ]),
        ),
      ]),
    );
  }
}

class _TaskList extends StatelessWidget {
  const _TaskList(this.app, this.tasks, {required this.empty, this.reorder = false});
  final AppState app;
  final List<Task> tasks;
  final String empty;
  final bool reorder; // ручной порядок — только там, где сортировка ручная (не по времени/дате удаления)

  @override
  Widget build(BuildContext context) {
    if (tasks.isEmpty) return _Empty(empty);
    if (reorder) return ReorderableTasks(app, tasks, padding: const EdgeInsets.only(bottom: 96));
    return ListView.separated(
      padding: const EdgeInsets.only(bottom: 96),
      itemCount: tasks.length,
      separatorBuilder: (_, _) => const Divider(indent: Sz.textX),
      itemBuilder: (_, i) => TaskRow(app, tasks[i], key: ValueKey(tasks[i].id)),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: Ty.body.copyWith(color: context.pal.textSecondary),
      ),
    ),
  );
}

class _Today extends StatelessWidget {
  const _Today(this.app);
  final AppState app;

  static const _icons = {
    'overdue': LucideIcons.triangleAlert,
    'evening': LucideIcons.moon,
    'archived': LucideIcons.archive,
    'project': LucideIcons.folder,
    'tag': LucideIcons.tag,
  };

  @override
  Widget build(BuildContext context) {
    final groups = _todayView(app).groups;
    final empty = tr('На сегодня всё. Нажмите «＋», чтобы добавить задачу');
    final events = app.webEventsIn(app.today, app.today.addDays(1)).isNotEmpty;
    if (groups.isEmpty && !events) return _Empty(empty);
    final grouped = groupRepeats(app);
    return ListView(
      padding: const EdgeInsets.only(bottom: 96),
      children: [
        // wiki: события веб-календарей — отдельным блоком вверху списка.
        WebEventsBlock(app, app.today),
        if (groups.isEmpty) Padding(padding: const EdgeInsets.all(32), child: _Empty(empty)),
        for (final g in groups) ...[
          if (g.kind == 'evening')
            // как на референсе: справа счётчик и стрелка, тап сворачивает секцию
            _Header(g.title, _icons[g.kind]!,
                count: g.tasks.length,
                collapsed: app.store.flag('eveningCollapsed', false),
                onTap: () => app.setSetting('eveningCollapsed', app.store.flag('eveningCollapsed', false) ? '0' : '1'))
          else if (g.kind != 'main')
            _Header(g.title, _icons[g.kind]!,
                // wiki segodnya: тап по названию секции тега — задача с этим тегом
                onTap: g.kind == 'tag' ? () => showQuickAdd(context, app, folder: Folder.today, tagId: g.tagId) : null),
          if (!(g.kind == 'evening' && app.store.flag('eveningCollapsed', false)))
          for (final c in grouped ? sel.collapseMissedRepeats(g.tasks, app.today) : [for (final t in g.tasks) sel.Collapsed([t])]) ...[
            c.isCard
                ? MissedRepeatsCard(app, c.tasks, key: ValueKey('missed:${c.task.seriesId}'))
                : TaskRow(app, c.task, key: ValueKey(c.task.id)),
            const Divider(indent: Sz.textX),
          ],
        ],
      ],
    );
  }
}

({List<sel.TaskGroup> groups, List<Task> all}) _todayView(AppState app) {
  final today = app.today;
  final start = DateTime(today.year, today.month, today.day).millisecondsSinceEpoch;
  final mode = todayGroup(app);
  final v = sel.today(app.view, today, eveningStart: app.eveningStart, groupOverdue: mode == sel.TodayGroup.overdue, startOfTodayMs: start);
  final cmp = taskComparator(listSort(app, 'today'), today);
  for (final l in [v.overdue, v.main, v.evening]) {
    l.sort(cmp);
  }
  final groups = sel.groupToday(app.store, v, mode);
  return (groups: groups, all: [for (final g in groups) ...g.tasks]);
}

class _Header extends StatelessWidget {
  const _Header(this.text, this.icon, {this.onTap, this.count, this.collapsed});
  final String text;
  final IconData icon;
  final VoidCallback? onTap;
  final int? count;
  final bool? collapsed; // null — секция не сворачивается
  @override
  Widget build(BuildContext context) => InkWell(onTap: onTap, child: Container(
    height: Sz.eveningH,
    color: context.pal.surface,
    padding: const EdgeInsets.only(left: 12),
    child: Row(
      children: [
        Icon(icon, size: 22, color: context.accent),
        const SizedBox(width: 6),
        Expanded(child: Text(text, overflow: TextOverflow.ellipsis, style: Ty.section.copyWith(color: context.pal.text))),
        if (collapsed != null) ...[
          if (count != null) Text('$count', style: Ty.section.copyWith(color: context.pal.textSecondary)),
          const SizedBox(width: 12),
          Icon(collapsed! ? LucideIcons.chevronRight : LucideIcons.chevronDown, size: 20, color: context.pal.textSecondary,
              semanticLabel: collapsed! ? tr('Развернуть') : tr('Свернуть')),
          const SizedBox(width: 16),
        ] else if (onTap != null) ...[Icon(LucideIcons.plus, size: 20, color: context.pal.textSecondary), const SizedBox(width: 16)],
      ],
    ),
  ));
}

/// Быстрое создание: строка + разбор русской фразы («завтра в 10 купить хлеб #дом»).
Future<void> showQuickAdd(BuildContext context, AppState app,
    {Folder? folder, String? projectId, String? sectionId, String? tagId, LocalDate? date, ({String board, String columnId})? card}) async {
  final res = await showModalBottomSheet<QuickAddResult>(
    context: context,
    isScrollControlled: true,
    builder: (c) => QuickAddSheet(app, folder: folder, projectId: projectId, date: date),
  );
  if (res == null) return;
  final (:draft, :expand) = res;
  if (draft == null) {
    // shortcut: секция и тег, из которых открыто быстрое создание, голосу не передаются; добавить в startVoice, если понадобится.
    if (context.mounted) await startVoice(context, app, folder: folder, projectId: projectId, date: date);
    return;
  }
  final d = draft;
  if (sectionId != null && d.task.projectId == projectId) d.task.sectionId = sectionId; // фраза не увела в другой проект
  if (tagId != null && !d.tagIds.contains(tagId)) d.tagIds.add(tagId);
  if (expand) {
    if (context.mounted) {
      await openTask(context, app, d.task, draft: true, tagIds: d.tagIds, reminders: d.reminders, rule: d.rule);
    }
    return;
  }
  try {
    await d.save(app);
    // shortcut: через ⤢ (полный редактор) задача попадает в первую колонку; передать card в openTask, если понадобится.
    if (card != null) await app.run((r) => r.setCard(card.board, d.task.id, card.columnId));
  } catch (e) {
    if (context.mounted) _snack(context, tr('Не удалось сохранить: {0}', [e]));
  }
}

/// Язык интерфейса в шапке: переключатель «РУС | ҚАЗ», активный залит. Сохраняется в настройке 'lang'.
class LangButton extends StatelessWidget {
  const LangButton(this.app, {super.key});
  final AppState app;

  Widget _seg(BuildContext context, String code, String label) {
    final on = lang == code;
    return Semantics(
      selected: on,
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: on ? null : () => app.setSetting('lang', code),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(color: on ? context.accent : null, borderRadius: BorderRadius.circular(12)),
          child: Text(label,
              style: Ty.caption.copyWith(
                  fontWeight: FontWeight.w700,
                  color: on ? Colors.white : context.pal.textSecondary)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.symmetric(horizontal: 4),
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
            border: Border.all(color: context.pal.divider),
            borderRadius: BorderRadius.circular(14)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [_seg(context, 'ru', 'РУС'), _seg(context, 'kk', 'ҚАЗ')]),
      );
}
