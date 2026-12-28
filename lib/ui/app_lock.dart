import 'dart:async';

import 'package:flutter/material.dart';
import 'package:local_auth/local_auth.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../app_state.dart';
import '../core/app_lock.dart';
import 'tokens.dart';
import '../core/i18n.dart';

/// Экран ввода 4 цифр (wiki parol-na-prilozhenie): заголовок, точки, клавиатура 3×4.
/// Без Navigator и Tooltip — живёт и поверх приложения (MaterialApp.builder).
class PinPad extends StatefulWidget {
  const PinPad({super.key, required this.title, required this.onDone, this.error, this.corner, this.extra, this.enabled = true});
  final String title;
  final String? error;
  final Future<void> Function(String pin) onDone;
  final Widget? corner; // слева от нуля: «Забыл пароль»
  final Widget? extra; // под точками: кнопка биометрии
  final bool enabled;

  @override
  State<PinPad> createState() => _PinPadState();
}

class _PinPadState extends State<PinPad> {
  var _pin = '';

  Future<void> _tap(String d) async {
    if (!widget.enabled || _pin.length >= pinLength) return;
    setState(() => _pin += d);
    if (_pin.length == pinLength) {
      final pin = _pin;
      await widget.onDone(pin);
      if (mounted) setState(() => _pin = '');
    }
  }

  Widget _key(BuildContext c, String d) => Padding(
        padding: const EdgeInsets.all(10),
        child: Material(
          color: c.pal.surface,
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => _tap(d),
            child: SizedBox(width: 72, height: 64, child: Center(child: Text(d, style: TextStyle(fontSize: 30, color: c.pal.text)))),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    return Column(children: [
      const Spacer(flex: 3),
      Text(widget.title, textAlign: TextAlign.center, style: Ty.title.copyWith(fontSize: 26, color: pal.text)),
      const SizedBox(height: 20),
      Semantics(
        label: tr('Введено {0} из {1}', [_pin.length, pinLength]),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          for (var i = 0; i < pinLength; i++)
            Container(
              width: 12,
              height: 12,
              margin: const EdgeInsets.symmetric(horizontal: 9),
              decoration: BoxDecoration(shape: BoxShape.circle, color: i < _pin.length ? context.accent : pal.surfaceHigh),
            ),
        ]),
      ),
      SizedBox(
        height: 48,
        child: Center(child: Text(widget.error ?? '', style: Ty.taskMeta.copyWith(color: Colors.redAccent))),
      ),
      ?widget.extra,
      const Spacer(flex: 2),
      for (final row in const [['1', '2', '3'], ['4', '5', '6'], ['7', '8', '9']])
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [for (final d in row) _key(context, d)]),
      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        SizedBox(width: 92, height: 84, child: Center(child: widget.corner)),
        _key(context, '0'),
        SizedBox(
          width: 92,
          height: 84,
          child: Semantics(
            label: tr('Стереть'),
            button: true,
            child: InkResponse(
              onTap: _pin.isEmpty ? null : () => setState(() => _pin = _pin.substring(0, _pin.length - 1)),
              child: Icon(LucideIcons.delete, color: pal.textSecondary, size: 30),
            ),
          ),
        ),
      ]),
      const SizedBox(height: 24),
    ]);
  }
}

/// Пауза после неверных попыток: «Повторите через N с»; null — можно вводить.
String? _pauseText(AppState app) {
  final u = app.pinBlockedUntil;
  return u == null ? null : tr('Слишком много попыток. Повторите через {0} с', [u.difference(DateTime.now()).inSeconds + 1]);
}

/// Блокировка поверх всего приложения: пароль, биометрия, «Забыл пароль» (стирает данные).
class LockScreen extends StatefulWidget {
  const LockScreen(this.app, {super.key});
  final AppState app;

  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> {
  String? _error;
  bool _forgot = false;
  Timer? _tick;

  AppState get app => widget.app;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (app.pinBlockedUntil != null || _error != null) setState(() {});
    });
    if (app.store.flag('lockBio', false)) WidgetsBinding.instance.addPostFrameCallback((_) => _bio());
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  // shortcut: тема окна не AppCompat — на Android 8 и ниже диалог биометрии может упасть; если нужны старые телефоны — добавить appcompat и LaunchTheme.
  Future<void> _bio() async {
    if (app.authBusy) return;
    app.authBusy = true; // системный диалог уводит приложение в паузу — не считать это уходом
    try {
      if (await LocalAuthentication().authenticate(localizedReason: tr('Разблокировать приложение'), biometricOnly: true)) app.unlock();
    } catch (_) {
      // нет биометрии или отказ — остаётся пароль
    } finally {
      app.authBusy = false;
    }
  }

  Future<void> _check(String pin) async {
    if (await app.checkPin(pin)) return app.unlock();
    if (mounted) setState(() => _error = _pauseText(app) ?? tr('Неверный пароль'));
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final pause = _pauseText(app);
    if (pause == null && _error != null && _error!.startsWith(tr('Слишком'))) _error = null;
    return Material(
      color: pal.bg,
      child: SafeArea(
        child: _forgot
            ? Padding(
                padding: const EdgeInsets.all(24),
                child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Text(tr('Сбросить пароль?'), textAlign: TextAlign.center, style: Ty.title.copyWith(color: pal.text)),
                  const SizedBox(height: 12),
                  Text(tr('Пароль сбросится, а все задачи, проекты, привычки, вложения и копии на этом устройстве будут удалены. '
                      'Копии, сохранённые в файл, останутся — их можно загрузить в настройках.'),
                      textAlign: TextAlign.center, style: TextStyle(color: pal.textSecondary)),
                  const SizedBox(height: 24),
                  FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
                    onPressed: () async {
                      await app.forgetPassword();
                    },
                    child: Text(tr('Удалить данные и сбросить')),
                  ),
                  TextButton(onPressed: () => setState(() => _forgot = false), child: Text(tr('Отмена'))),
                ]),
              )
            : PinPad(
                title: tr('Здравствуйте!'),
                error: pause ?? _error,
                enabled: pause == null,
                onDone: _check,
                extra: app.store.flag('lockBio', false)
                    ? Semantics(
                        label: tr('Биометрия'),
                        button: true,
                        child: InkResponse(onTap: _bio, child: Icon(LucideIcons.fingerprint, size: 36, color: context.accent)),
                      )
                    : null,
                corner: InkResponse(
                  onTap: () => setState(() => _forgot = true),
                  child: Text(tr('Забыл\nпароль'), textAlign: TextAlign.center, style: TextStyle(color: pal.textSecondary)),
                ),
              ),
      ),
    );
  }
}

/// Есть ли на телефоне записанные отпечаток или лицо.
Future<bool> bioAvailable() async {
  try {
    final a = LocalAuthentication();
    return await a.canCheckBiometrics && (await a.getAvailableBiometrics()).isNotEmpty;
  } catch (_) {
    return false;
  }
}

/// «Придумайте пароль» → «Повторите пароль». Возвращает 4 цифры или null (назад).
Future<String?> askNewPin(BuildContext context) => Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => const _NewPin()));

class _NewPin extends StatefulWidget {
  const _NewPin();
  @override
  State<_NewPin> createState() => _NewPinState();
}

class _NewPinState extends State<_NewPin> {
  String? _first, _error;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(),
        body: PinPad(
          title: _first == null ? tr('Придумайте пароль') : tr('Повторите пароль'),
          error: _error,
          onDone: (pin) async {
            if (_first == null) {
              return setState(() {
                _first = pin;
                _error = null;
              });
            }
            if (pin == _first) return Navigator.pop(context, pin);
            setState(() {
              _first = null;
              _error = tr('Пароли не совпадают');
            });
          },
        ),
      );
}

/// Проверка текущего пароля перед сменой или выключением; те же паузы, что и на блокировке.
Future<bool> askCurrentPin(BuildContext context, AppState app) async =>
    await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => _CurrentPin(app))) ?? false;

class _CurrentPin extends StatefulWidget {
  const _CurrentPin(this.app);
  final AppState app;
  @override
  State<_CurrentPin> createState() => _CurrentPinState();
}

class _CurrentPinState extends State<_CurrentPin> {
  String? _error;

  @override
  Widget build(BuildContext context) {
    final pause = _pauseText(widget.app);
    return Scaffold(
      appBar: AppBar(),
      body: PinPad(
        title: tr('Введите текущий пароль'),
        error: pause ?? _error,
        enabled: pause == null,
        onDone: (pin) async {
          if (await widget.app.checkPin(pin)) {
            if (context.mounted) Navigator.pop(context, true);
            return;
          }
          if (mounted) setState(() => _error = _pauseText(widget.app) ?? tr('Неверный пароль'));
        },
      ),
    );
  }
}
