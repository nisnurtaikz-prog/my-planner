import 'dates.dart';
import 'model.dart';
import 'selectors.dart' show compareTasks;
import 'i18n.dart';

/// Сортировка списка задач (wiki: sortirovka-i-filtr-v-proekte). Закреплённые — всегда сверху.
enum TaskSort { custom, smart, priority, priorityRev, time, timeRev, deadline, deadlineRev, alpha, alphaRev }

Map<TaskSort, String> get taskSortLabels => {
  TaskSort.custom: tr('Пользовательская'),
  TaskSort.smart: tr('Умная'),
  TaskSort.priority: tr('По приоритету'),
  TaskSort.priorityRev: tr('Обратно приоритету'),
  TaskSort.time: tr('По времени'),
  TaskSort.timeRev: tr('Обратно времени'),
  TaskSort.deadline: tr('По дедлайну'),
  TaskSort.deadlineRev: tr('Обратно дедлайну'),
  TaskSort.alpha: tr('По алфавиту'),
  TaskSort.alphaRev: tr('Обратно алфавиту'),
};

TaskSort taskSortByName(String n) => TaskSort.values.where((x) => x.name == n).firstOrNull ?? TaskSort.custom;

int _title(Task a, Task b) => a.title.toLowerCase().compareTo(b.title.toLowerCase());

int _prioRank(Task t) => t.priority;

/// Без времени — выше задач со временем (как в «Умной»).
int _timeNoneFirst(Task a, Task b) {
  if (a.time == b.time) return 0;
  if (a.time == null) return -1;
  if (b.time == null) return 1;
  return a.time!.compareTo(b.time!);
}

/// Без дедлайна — выше, остальные по ближайшему.
int _deadlineNoneFirst(Task a, Task b) {
  if (a.deadline == b.deadline) return 0;
  if (a.deadline == null) return -1;
  if (b.deadline == null) return 1;
  return a.deadline!.compareTo(b.deadline!);
}

/// Блок по дате для «По времени»: просроченные, сегодня, будущие, без даты, когда-нибудь.
int _timeBlock(Task t, LocalDate today) {
  final d = t.date;
  if (d == null) return t.someday ? 4 : 3;
  if (d.isBefore(today)) return 0;
  return d == today ? 1 : 2;
}

/// Блок «Умной»: высокий без даты, сегодня, просроченные, будущие, без даты, когда-нибудь.
int _smartBlock(Task t, LocalDate today) {
  final d = t.date;
  if (d == null) {
    if (t.someday) return 5;
    return t.priority == Priority.high ? 0 : 4;
  }
  if (d == today) return 1;
  return d.isBefore(today) ? 2 : 3;
}

int _smart(Task a, Task b, LocalDate today) {
  final ba = _smartBlock(a, today), bb = _smartBlock(b, today);
  if (ba != bb) return ba.compareTo(bb);
  int c;
  if (ba == 0) {
    c = _deadlineNoneFirst(a, b);
    return c != 0 ? c : _title(a, b);
  }
  if (ba == 2 || ba == 3) {
    c = a.date!.compareTo(b.date!);
    if (c != 0) return c;
  }
  c = _prioRank(b).compareTo(_prioRank(a));
  if (c != 0) return c;
  c = _timeNoneFirst(a, b);
  if (c != 0) return c;
  c = _deadlineNoneFirst(a, b);
  return c != 0 ? c : _title(a, b);
}

int _time(Task a, Task b, LocalDate today) {
  final c = _timeBlock(a, today).compareTo(_timeBlock(b, today));
  if (c != 0) return c;
  if (a.date != null && b.date != null && a.date != b.date) return a.date!.compareTo(b.date!);
  // Внутри дня — сначала со временем.
  if ((a.time == null) != (b.time == null)) return a.time == null ? 1 : -1;
  if (a.time != null && a.time != b.time) return a.time!.compareTo(b.time!);
  return 0;
}

int _deadline(Task a, Task b, bool rev) {
  if ((a.deadline == null) != (b.deadline == null)) return a.deadline == null ? 1 : -1;
  if (a.deadline != null && a.deadline != b.deadline) {
    final c = a.deadline!.compareTo(b.deadline!);
    return rev ? -c : c;
  }
  // Одинаковый дедлайн или его нет — по дате и времени, затем приоритету и названию.
  if ((a.date == null) != (b.date == null)) return a.date == null ? 1 : -1;
  if (a.date != null && a.date != b.date) return a.date!.compareTo(b.date!);
  if ((a.time == null) != (b.time == null)) return a.time == null ? 1 : -1;
  if (a.time != null && a.time != b.time) return a.time!.compareTo(b.time!);
  final c = _prioRank(b).compareTo(_prioRank(a));
  return c != 0 ? c : _title(a, b);
}

int Function(Task, Task) taskComparator(TaskSort sort, LocalDate today) {
  int key(Task a, Task b) => switch (sort) {
        TaskSort.custom => 0,
        TaskSort.smart => _smart(a, b, today),
        TaskSort.priority => _prioRank(b).compareTo(_prioRank(a)),
        TaskSort.priorityRev => a.priority.compareTo(b.priority),
        TaskSort.time => _time(a, b, today),
        TaskSort.timeRev => _time(b, a, today),
        TaskSort.deadline => _deadline(a, b, false),
        TaskSort.deadlineRev => _deadline(a, b, true),
        TaskSort.alpha => _title(a, b),
        TaskSort.alphaRev => _title(b, a),
      };
  return (a, b) {
    if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
    final c = key(a, b);
    return c != 0 ? c : compareTasks(a, b); // при равенстве — ручной порядок, стабильно
  };
}
