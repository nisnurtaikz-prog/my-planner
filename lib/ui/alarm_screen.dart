import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../app_state.dart';
import '../core/dates.dart';
import '../services/notifications.dart';
import 'tokens.dart';
import '../core/i18n.dart';

/// Экран будильника поверх экрана блокировки (wiki uvedomleniya: «Уведомление-будильник»).
/// Только Выполнить / Отложить / Закрыть — задачи и остальное приложение без разблокировки недоступны.
class AlarmScreen extends StatelessWidget {
  const AlarmScreen(this.app, this.tap, {super.key});
  final AppState app;
  final NotifTap tap;

  Future<void> _close(BuildContext context, [String? action]) async {
    if (action != null) {
      await Notifier.act(tap, action);
      await app.reload();
    } else if (tap.id != null) {
      await Notifier.plugin.cancel(id: tap.id!); // снять уведомление — смолкнет и звук
    }
    if (context.mounted) Navigator.of(context).pop();
    await Notifier.releaseLock();
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final t = app.store.task(tap.taskId);
    final snooze = app.store.setting('snoozeMin', '10');
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close(context);
      },
      child: Scaffold(
        backgroundColor: pal.bg,
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(children: [
              const Spacer(),
              Icon(LucideIcons.alarmClock, size: 64, color: context.accent),
              const SizedBox(height: 16),
              StreamBuilder(
                stream: Stream.periodic(const Duration(seconds: 1)),
                builder: (_, _) {
                  final now = TimeOfDay.now();
                  return Text('${LocalTime(now.hour, now.minute)}', style: Ty.title.copyWith(fontSize: 56, color: pal.text));
                },
              ),
              const SizedBox(height: 16),
              Text(t == null ? tr('Проверка будильника') : (t.title.isEmpty ? tr('Без названия') : t.title),
                  textAlign: TextAlign.center, style: Ty.title.copyWith(color: pal.text)),
              if (t?.time != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(tr('Начало в {0}', [t!.time]), style: Ty.body.copyWith(color: pal.textSecondary)),
                ),
              const Spacer(),
              if (t != null) ...[
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    icon: const Icon(LucideIcons.check),
                    label: Text(tr('Выполнить')),
                    onPressed: () => _close(context, actDone),
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    icon: const Icon(LucideIcons.alarmClockPlus),
                    label: Text(tr('Отложить на {0} мин', [snooze])),
                    onPressed: () => _close(context, actSnooze),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              SizedBox(
                width: double.infinity,
                child: TextButton(onPressed: () => _close(context), child: Text(tr('Закрыть'))),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
