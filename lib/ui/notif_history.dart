import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../app_state.dart';
import '../core/dates.dart';
import '../services/notifications.dart';
import 'task_editor.dart';
import 'tokens.dart';
import '../core/i18n.dart';

/// История уведомлений (SPEC: тулбар меню → колокольчик): сработавшие напоминания и что с ними сделали.
/// Пишется в `reminder_log` сверкой (сработало) и обработчиками действий (открыто/выполнено/отложено).
class NotifHistoryScreen extends StatefulWidget {
  const NotifHistoryScreen(this.app, {super.key});
  final AppState app;
  @override
  State<NotifHistoryScreen> createState() => _NotifHistoryScreenState();
}

class _NotifHistoryScreenState extends State<NotifHistoryScreen> {
  List<Map<String, Object?>>? _rows;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    // Сверка дописывает в журнал всё, что уже сработало с прошлого раза.
    try {
      await Notifier.reconcile(widget.app.repo);
    } catch (e) {
      Notifier.lastError = '$e';
    }
    final rows = await widget.app.repo.reminderLog();
    if (mounted) setState(() => _rows = rows);
  }

  static (String, IconData) _action(String? a) => switch (a?.split(' ')) {
    ['done'] => (tr('Выполнено'), LucideIcons.check),
    ['snoozed', final m] => (tr('Отложено на {0} мин', [m]), LucideIcons.clock),
    ['opened'] => (tr('Открыто'), LucideIcons.externalLink),
    _ => (tr('Сработало'), LucideIcons.bell),
  };

  @override
  Widget build(BuildContext context) {
    final pal = context.pal, app = widget.app, rows = _rows;
    final items = <Widget>[];
    LocalDate? day;
    for (final r in rows ?? const <Map<String, Object?>>[]) {
      final at = DateTime.fromMillisecondsSinceEpoch(r['fired_at'] as int);
      final d = LocalDate.fromDateTime(at);
      if (d != day) {
        day = d;
        items.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(Sz.textX, 16, Sz.textX, 4),
            child: Text(humanDate(d, app.today), style: Ty.section.copyWith(color: pal.textSecondary)),
          ),
        );
      }
      final (label, icon) = _action(r['action'] as String?);
      final task = app.store.task(r['task_id'] as String? ?? '');
      final title = task?.title ?? (r['title'] as String);
      final hm = '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
      items.add(
        ListTile(
          leading: Icon(icon, color: pal.textSecondary),
          title: Text(title.isEmpty ? tr('Без названия') : title, style: Ty.body.copyWith(color: pal.text)),
          subtitle: Text('$label · $hm'),
          // Задача могла быть удалена — тогда строка только для истории.
          onTap: task == null ? null : () => openTask(context, app, task),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Уведомления'), style: Ty.title.copyWith(color: pal.text)),
        actions: [
          if (items.isNotEmpty)
            PopupMenuButton<String>(
              icon: const Icon(LucideIcons.ellipsisVertical),
              itemBuilder: (_) => [PopupMenuItem(value: 'clear', child: Text(tr('Очистить историю')))],
              onSelected: (_) async {
                await app.repo.clearReminderLog();
                await _load();
              },
            ),
        ],
      ),
      body: rows == null
          ? const Center(child: CircularProgressIndicator())
          : items.isEmpty
          ? Center(
              child: Text(tr('Уведомлений пока не было'), style: Ty.body.copyWith(color: pal.textSecondary)),
            )
          : ListView(padding: const EdgeInsets.only(bottom: 32), children: items),
    );
  }
}
