import 'dates.dart';
import 'model.dart';
import 'store.dart';
import 'i18n.dart';

/// Одно уведомление, которое должно стоять в системе.
class PlannedNotification {
  final String key; // устойчивый ключ: id напоминания или 'snooze:<id>'
  final String taskId;
  final int fireAtUtc;
  final String title;
  final String body;
  final bool alarm;
  const PlannedNotification(this.key, this.taskId, this.fireAtUtc, this.title, this.body, this.alarm);

  /// Стабильный 31-битный id для системы (FNV-1a).
  int get notifId => stableId(key);

  @override
  String toString() => 'PN($key @$fireAtUtc)';
}

int stableId(String s) {
  var h = 0x811c9dc5;
  for (final c in s.codeUnits) {
    h ^= c;
    h = (h * 0x01000193) & 0xffffffff;
  }
  return h & 0x7fffffff;
}

/// Перевод местных даты+времени в момент UTC. По умолчанию — «плавающее» время в поясе устройства.
typedef ToUtc = int Function(LocalDate d, LocalTime t, String? timeZone);
int deviceToUtc(LocalDate d, LocalTime t, String? _) =>
    DateTime(d.year, d.month, d.day, t.hour, t.minute).toUtc().millisecondsSinceEpoch;

/// Время срабатывания уведомления о дедлайне (дедлайн — дата без времени). Предположение: 09:00.
const deadlineReminderTime = LocalTime(9, 0);

bool _eligible(Task t) =>
    t.deletedAt == null && t.archivedAt == null && !t.isTemplate && t.status == TaskStatus.open && !t.doneToday;

/// Желаемый набор уведомлений: ближайшие [limit] штук в окне [now, now+horizon].
/// Прошедшие не ставим (кроме отложенных, которые ещё в будущем).
List<PlannedNotification> planNotifications(
  Store s, {
  required int nowUtc,
  int limit = 400,
  Duration horizon = const Duration(days: 60),
  Map<String, int> snoozes = const {}, // reminder_key -> fire_at
  ToUtc toUtc = deviceToUtc,
  bool enabled = true,
  bool hideTitles = false, // пароль на приложение: «Скрыть содержимое уведомлений»
}) {
  if (!enabled) return const [];
  final end = nowUtc + horizon.inMilliseconds;
  final out = <PlannedNotification>[];
  final byTask = {for (final t in s.tasks) t.id: t};

  for (final t in s.tasks) {
    if (!_eligible(t)) continue;
    // Защищённая задача не раскрывает текст на экране блокировки.
    final title = hideTitles ? tr('Напоминание') : t.encrypted ? tr('Защищённая задача') : (t.title.isEmpty ? tr('Без названия') : t.title);
    for (final r in s.reminders[t.id] ?? const <Reminder>[]) {
      int? anchor;
      if (r.anchor == ReminderAnchor.start && t.date != null && t.time != null) {
        // Q4: напоминание по началу требует времени; без него не срабатывает.
        anchor = toUtc(t.date!, t.time!, t.timeZone);
      } else if (r.anchor == ReminderAnchor.deadline && t.deadline != null) {
        anchor = toUtc(t.deadline!, deadlineReminderTime, t.timeZone);
      }
      if (anchor == null) continue;
      final fire = anchor - r.offsetMin * 60000;
      if (fire <= nowUtc || fire > end) continue;
      out.add(PlannedNotification(r.id, t.id, fire, title, _body(t, r), r.alarm));
    }
  }
  snoozes.forEach((key, fire) {
    final taskId = key.split('|').first;
    final t = byTask[taskId];
    if (t == null || !_eligible(t) || fire <= nowUtc) return;
    final title = hideTitles ? tr('Напоминание') : t.encrypted ? tr('Защищённая задача') : t.title;
    out.add(PlannedNotification('snooze:$key', t.id, fire, title, tr('Отложенное напоминание'), false));
  });
  out.sort((a, b) => a.fireAtUtc.compareTo(b.fireAtUtc));
  return out.length > limit ? out.sublist(0, limit) : out;
}

/// Уже показанные уведомления, чья задача больше не ждёт напоминания (удалена, выполнена, в архиве).
/// shortcut: отложенные и удалённые навсегда не опознаются по id и остаются в шторке; если мешает — хранить id показанных.
List<int> staleShown(Store s, Iterable<int> shownIds) {
  final taskByNotif = {for (final e in s.reminders.entries) for (final r in e.value) stableId(r.id): e.key};
  final out = <int>[];
  for (final id in shownIds) {
    final taskId = taskByNotif[id];
    if (taskId == null) continue;
    final t = s.task(taskId);
    if (t == null || !_eligible(t)) out.add(id);
  }
  return out;
}

String _body(Task t, Reminder r) {
  if (r.anchor == ReminderAnchor.deadline) return tr('Крайний срок {0}', [t.deadline]);
  final time = t.time == null ? '' : (t.endTime != null ? '${t.time} – ${t.endLabel}' : '${t.time}');
  final when = r.offsetMin == 0 ? tr('Сейчас') : Reminder.label(r.offsetMin);
  return time.isEmpty ? when : '$when · $time';
}

/// Разница желаемого и фактически поставленного: что отменить, что поставить.
class NotificationDiff {
  final List<int> cancel;
  final List<PlannedNotification> schedule;
  NotificationDiff(this.cancel, this.schedule);
}

/// [current]: notif_id -> (key, fireAt). Перепланируем, если изменился момент.
NotificationDiff diffNotifications(List<PlannedNotification> desired, Map<int, (String, int)> current) {
  final want = {for (final p in desired) p.notifId: p};
  final cancel = <int>[];
  final schedule = <PlannedNotification>[];
  current.forEach((id, v) {
    final w = want[id];
    if (w == null || w.fireAtUtc != v.$2 || w.key != v.$1) cancel.add(id);
  });
  for (final p in desired) {
    final c = current[p.notifId];
    if (c == null || c.$2 != p.fireAtUtc || c.$1 != p.key) schedule.add(p);
  }
  return NotificationDiff(cancel, schedule);
}
