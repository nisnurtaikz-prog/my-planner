import '../app_state.dart';
import '../core/dates.dart';
import '../core/model.dart';
import '../core/nlp_ru.dart';
import '../core/recurrence.dart';
import '../core/selectors.dart' show Folder;
import 'date_sheet.dart' show DateChoice;

/// Черновик задачи из фразы: общий для быстрого создания с клавиатуры и голосового ввода.
class Draft {
  Draft(this.task, this.parsed, this.tagIds, this.reminders, this.rule);
  final Task task;
  final ParsedTask parsed;
  final List<String> tagIds;
  final List<Reminder> reminders;
  RecurrenceRule? rule;

  Future<void> save(AppState app) async {
    await app.saveTask(task, tagIds: tagIds, reminders: reminders);
    if (rule != null) await app.run((r) => r.setRepeat(task.id, rule!, today: app.today));
  }
}

/// Что входит в «дату» для переключателей распознавания (как группа «дата» у голоса).
const dateKinds = {ParamKind.date, ParamKind.time, ParamKind.duration, ParamKind.repeat};

/// Настройки → Ввод с клавиатуры (wiki raspoznavanie-dat): «Распознавать дату», «Удаление даты из названия».
/// [off] — параметры, снятые крестиком на чипе; [manualDate] — дата выбрана вручную, её больше не распознаём.
ParseOptions keyboardOptions(AppState app, {Set<ParamKind> off = const {}, bool manualDate = false}) {
  final s = app.store;
  final rec = {...ParamKind.values}..removeAll(off);
  if (manualDate || !s.flag('kbParseDate', true)) rec.removeAll(dateKinds);
  final del = {...ParamKind.values};
  if (!s.flag('kbDelDate', true)) del.removeAll(dateKinds);
  return ParseOptions(recognize: rec, removeFromTitle: del, eveningStart: app.eveningStart);
}

/// [manual] — дата/время из шита «Дата и время» вместо распознанных; [reminders] = false — без напоминаний (✕ на чипе).
Draft makeDraft(AppState app, String text,
    {Folder? folder, String? projectId, LocalDate? date, ParseOptions? options, DateChoice? manual, bool reminders = true}) {
  final s = app.store;
  text = text.trim();
  final p = parseRu(
    text,
    now: DateTime.now(),
    projects: [for (final x in s.activeProjects) NamedRef(x.id, x.title)],
    tags: [for (final x in s.tags) NamedRef(x.id, x.title)],
    options: options ?? ParseOptions(eveningStart: app.eveningStart),
  );
  // Раздел задаёт дату по умолчанию: в «Сегодня» — сегодня, в Планах — выбранный день ([date]), во «Входящих» — без даты.
  final defaultDate = date ?? (folder == Folder.today && projectId == null ? app.today : null);
  final t = Task(
    title: p.title.isEmpty ? text : p.title,
    date: p.someday || p.inbox ? null : (p.date ?? (p.time != null ? app.today : defaultDate)),
    time: p.time,
    endTime: p.endTime,
    durationMin: p.durationMin,
    evening: p.evening,
    priority: p.priority ?? Priority.medium,
    projectId: p.inbox ? null : (p.projectId ?? projectId ?? app.focusId), // при фокусе новая задача — в его проект, иначе пропадёт из вида
  );
  // wiki bez-projekta: созданная в «Без проекта» без даты получает «Когда-нибудь» (иначе ушла бы во Входящие).
  final somedayHere = folder == Folder.someday || (folder == Folder.noProject && t.projectId == null && !p.inbox);
  t.someday = t.date == null && (p.someday || somedayHere);
  if (manual != null) {
    t
      ..date = manual.date
      ..someday = manual.someday
      ..evening = manual.evening
      ..time = manual.time;
  }
  // wiki sozdanie-proekta: в блокноте по умолчанию создаются заметки.
  if (s.project(t.projectId)?.kind == ProjectKind.notebook) t.kind = TaskKind.note;
  // Q4: напоминание по началу только при заданном времени. Без «напомни» во фразе — «Во время», если включено
  // «Создавать уведомление автоматически»; «Будильник по умолчанию» — для любого (wiki uvedomleniya).
  final alarm = p.alarm || s.flag('alarmDefault', false);
  final offsets = p.reminderOffsets.isEmpty && s.flag('autoReminder', true) ? [0] : p.reminderOffsets;
  final rems = !reminders || p.noReminder || t.time == null
      ? <Reminder>[]
      : [for (final m in offsets) Reminder(taskId: t.id, offsetMin: m, alarm: alarm)];
  return Draft(t, p, [...p.tagIds], rems, manual != null ? null : p.repeat);
}
