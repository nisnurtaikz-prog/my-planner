import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../core/i18n.dart';
import '../core/model.dart' show nowMs;
import '../core/pomodoro.dart';
import '../ui/tokens.dart' show pomodoroColor, pomodoroBreakColor;
import 'notifications.dart';

/// Живой таймер Помодоро и секундомер: один на приложение, работает и при закрытом экране таймера.
/// Состояние сохраняется в настройке `pomoState`, поэтому переживает перезапуск приложения.
class Pomodoro extends ChangeNotifier {
  Pomodoro(this.app) {
    final raw = app.store.setting('pomoState', '');
    if (raw.isNotEmpty) {
      try {
        final j = jsonDecode(raw) as Map<String, dynamic>;
        state = PomoState.fromJson(j);
        watch = WatchState.fromJson(j);
        taskId = j['t'] as String?;
      } catch (_) {} // битая запись — начинаем с нуля
    }
    _float.setMethodCallHandler((call) async {
      if (call.method != 'action') return;
      if (call.arguments == 'toggle') floatWatch ? watchToggle() : toggle();
      if (call.arguments == 'stop') floatWatch ? watchReset() : stop();
    });
    tick();
  }

  final AppState app;
  late PomoState state = PomoState.initial(cfg);
  WatchState watch = const WatchState();
  String? taskId;
  Timer? _ticker;

  PomoConfig get cfg {
    int n(String k, int d) => (int.tryParse(app.store.setting(k, '$d')) ?? d).clamp(1, 600);
    return PomoConfig(
      workMin: n('pomoWork', 25),
      shortMin: n('pomoShort', 5),
      longMin: n('pomoLong', 15),
      longEvery: n('pomoEvery', 4),
      autoNext: app.store.flag('pomoAuto', false),
    );
  }

  bool get anyRunning => state.running || watch.running;

  /// Догнать закончившиеся интервалы (вызывается каждую секунду и при возврате в приложение).
  void tick() {
    final (s, spans) = state.advance(nowMs(), cfg);
    if (spans.isNotEmpty || s.phase != state.phase) {
      state = s;
      _commit(spans, 'pomodoro');
    }
    _ticker?.cancel();
    _ticker = anyRunning ? Timer(const Duration(milliseconds: 1000), tick) : null;
    notifyListeners();
  }

  void toggle() {
    final now = nowMs();
    if (state.running) {
      final (s, span) = state.pause(now);
      state = s;
      _commit([?span], 'pomodoro');
    } else {
      state = state.start(now);
      _autoFloat(false);
      _commit(const [], 'pomodoro');
    }
  }

  void stop() => _apply(state.stop(nowMs(), cfg));
  void reset() => _apply(state.reset(nowMs(), cfg));

  /// Пресет над таймером: запоминается в настройках, таймер останавливается на новом значении.
  Future<void> preset(int min) async {
    await app.setSetting('pomoWork', '$min');
    _apply(state.stop(nowMs(), cfg));
  }

  /// Изменились настройки Помодоро: стоящий таймер берёт новую длительность, у идущего — новые уведомления.
  void configChanged() {
    if (!state.running) state = PomoState(state.phase, state.done, null, cfg.ms(state.phase), null);
    _commit(const [], 'pomodoro');
  }

  void _apply((PomoState, FocusSpan?) r) {
    state = r.$1;
    _commit([?r.$2], 'pomodoro');
  }

  /// Таймер для задачи (wiki: «Таймер внутри задачи»). Смена задачи завершает текущие отрезки.
  void setTask(String? id) {
    if (id == taskId) return;
    final now = nowMs();
    _write([?state.pause(now).$2], 'pomodoro');
    _write([?watch.pause(now).$2], 'stopwatch');
    taskId = id;
    state = PomoState.initial(cfg);
    watch = const WatchState();
    _commit(const [], 'pomodoro');
  }

  void watchToggle() {
    final now = nowMs();
    if (watch.running) {
      final (w, span) = watch.pause(now);
      watch = w;
      _commit([?span], 'stopwatch');
    } else {
      watch = watch.start(now);
      _autoFloat(true);
      _commit(const [], 'stopwatch');
    }
  }

  void watchReset() {
    final (_, span) = watch.pause(nowMs());
    watch = const WatchState();
    _commit([?span], 'stopwatch');
  }

  void _write(List<FocusSpan> spans, String kind) {
    for (final s in spans) {
      unawaited(app.repo.addTimerSession(taskId: taskId, kind: kind, startedAt: s.start, endedAt: s.end, completed: s.completed));
    }
  }

  /// Записать отрезки, сохранить состояние, переставить уведомления и перерисовать.
  void _commit(List<FocusSpan> spans, String kind) {
    _write(spans, kind);
    unawaited(app.repo.setSetting('pomoState', jsonEncode({...state.toJson(), ...watch.toJson(), 't': taskId})));
    final title = app.store.task(taskId ?? '')?.title;
    final c = cfg;
    unawaited(Notifier.setPomodoro([
      for (final (at, phase) in state.upcoming(c))
        phase == PomoPhase.work
            ? (at, 'Помодоро завершён', [?title, 'Время отдохнуть'].join(' — '))
            : (at, 'Перерыв окончен', [?title, 'Пора за работу'].join(' — ')),
    ]).catchError((Object e) => Notifier.lastError = '$e'));
    if (spans.isNotEmpty) sessionsChanged.value++;
    keepScreen();
    unawaited(_float.invokeMethod('update', _floatData()).catchError((_) {}));
    _ticker?.cancel();
    _ticker = null;
    tick();
  }

  bool? _keptOn;

  /// «Не выключать экран во время работы таймера» (Настройки → Помодоро, `pomoKeepOn`).
  void keepScreen() {
    final on = anyRunning && app.store.flag('pomoKeepOn', false);
    if (on == _keptOn) return;
    _keptOn = on;
    unawaited(_system.invokeMethod('keepOn', on).catchError((_) {})); // нет канала (тесты, iOS) — не важно
  }

  static const _system = MethodChannel('dev.myplanner/system');
  static const _float = MethodChannel('dev.myplanner/float');

  /// Плавающее окно показывает секундомер (иначе — Помодоро): какой таймер запустили или открыли последним.
  bool floatWatch = false;

  Map<String, Object?> _floatData() => {
        'watch': floatWatch,
        'running': floatWatch ? watch.running : state.running,
        'endsAt': state.endsAt,
        'left': state.leftMs,
        'since': watch.since,
        'acc': watch.accMs,
        'done': state.done,
        'every': cfg.longEvery,
        'color': (floatWatch || state.isWork ? pomodoroColor : pomodoroBreakColor).toARGB32(),
        // подписи кнопок для TalkBack
        'pauseText': tr('Пауза'),
        'stopText': tr('Остановить'),
        'openText': tr('Открыть приложение'),
        'closeText': tr('Закрыть окно'),
      };

  /// Кнопка «Плавающий таймер». false — нет разрешения «Поверх других приложений».
  Future<bool> showFloat({required bool watchTab}) async {
    floatWatch = watchTab;
    try {
      return await _float.invokeMethod<bool>('show', _floatData()) ?? false;
    } on MissingPluginException {
      return true; // не Android — кнопки и так нет
    }
  }

  Future<void> requestFloatPermission() => _float.invokeMethod('request');

  /// «Плавающий таймер по умолчанию»: окно появляется при каждом запуске таймера (если разрешено).
  void _autoFloat(bool watchTab) {
    floatWatch = watchTab;
    if (app.store.flag('pomoFloat', false)) unawaited(_float.invokeMethod('show', _floatData()).catchError((_) => false));
  }

  /// Счётчик для экранов статистики: меняется после записи новых сессий.
  final sessionsChanged = ValueNotifier(0);

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }
}
