import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/nlp_ru.dart';
import 'package:my_planner/core/recurrence.dart';

void main() {
  // Понедельник, 7 декабря 2026, 11:20
  final now = DateTime(2026, 12, 7, 11, 20);
  final today = LocalDate.fromDateTime(now);
  const projects = [NamedRef('p-home', 'Дом'), NamedRef('p-work', 'Работа'), NamedRef('p-eng', 'Выучить английский')];
  const tags = [NamedRef('t-plan', 'Планерка'), NamedRef('t-retro', 'Ретроспектива'), NamedRef('t-use', 'Полезно')];

  ParsedTask p(String s, [ParseOptions o = const ParseOptions()]) =>
      parseRu(s, now: now, projects: projects, tags: tags, options: o);

  test('пример из ТЗ: всё распознано, название чистое', () {
    final r = p('Позвонить мастеру завтра в десять утра, в проект Дом, высокий приоритет, напомни за двадцать минут');
    expect(r.title, 'Позвонить мастеру');
    expect(r.date, today.addDays(1));
    expect(r.time, const LocalTime(10, 0));
    expect(r.projectId, 'p-home');
    expect(r.priority, 3);
    expect(r.reminderOffsets, [20]);
  });

  test('пример из базы знаний с тегом', () {
    final r = p('Созвон с командой завтра в 15:00 в проект Работа с тегом планерка высокий приоритет напомни за 30 минут');
    expect(r.title, 'Созвон с командой');
    expect(r.date, today.addDays(1));
    expect(r.time, const LocalTime(15, 0));
    expect(r.projectId, 'p-work');
    expect(r.tagIds, ['t-plan']);
    expect(r.priority, 3);
    expect(r.reminderOffsets, [30]);
  });

  test('несколько тегов подряд', () {
    final r = p('Созвон с командой завтра в 15:00 с тегами ретроспектива планерка полезно');
    expect(r.tagIds, ['t-retro', 't-plan', 't-use']);
    expect(r.title, 'Созвон с командой');
  });

  test('несуществующий проект не создаётся и остаётся в названии', () {
    final r = p('Купить хлеб в проект Магазин');
    expect(r.projectId, isNull);
    expect(r.title, 'Купить хлеб в проект Магазин');
  });

  test('через полчаса', () {
    final r = p('Выключить духовку через полчаса');
    expect(r.title, 'Выключить духовку');
    expect(r.date, today);
    expect(r.time, const LocalTime(11, 50));
  });

  test('через два часа и через 3 дня', () {
    expect(p('Проверить почту через два часа').time, const LocalTime(13, 20));
    expect(p('Вынести мусор через 3 дня').date, today.addDays(3));
  });

  test('послезавтра', () {
    final r = p('Оплатить интернет послезавтра');
    expect(r.date, today.addDays(2));
    expect(r.time, isNull);
    expect(r.title, 'Оплатить интернет');
  });

  test('казахские дни: бүгін, ертең, бүрсігүні', () {
    final r = p('Нан сатып алу ертең');
    expect(r.date, today.addDays(1));
    expect(r.title, 'Нан сатып алу');
    expect(p('Анама қоңырау шалу бүгін').date, today);
    expect(p('Бүрсігүні дәрігерге бару').date, today.addDays(2));
  });

  test('каждый понедельник — еженедельный повтор', () {
    final r = p('Планёрка каждый понедельник в 9:30');
    expect(r.repeat!.freq, Freq.weekly);
    expect(r.repeat!.byWeekday, [1]);
    expect(r.time, const LocalTime(9, 30));
    expect(r.title, 'Планёрка');
  });

  test('по вторникам и четвергам', () {
    final r = p('Тренировка по вторникам и четвергам вечером');
    expect(r.repeat!.byWeekday, [2, 4]);
    expect(r.time, const LocalTime(18, 0));
    expect(r.title, 'Тренировка');
  });

  test('каждые 3 дня', () {
    final r = p('Поливать цветы каждые три дня');
    expect(r.repeat!.freq, Freq.daily);
    expect(r.repeat!.interval, 3);
    expect(r.title, 'Поливать цветы');
  });

  test('без напоминания', () {
    final r = p('Позвонить маме завтра в 10 без напоминания');
    expect(r.noReminder, isTrue);
    expect(r.reminderOffsets, isEmpty);
    expect(r.title, 'Позвонить маме');
  });

  test('когда-нибудь и во входящие', () {
    expect(p('Прочитать книгу когда-нибудь').someday, isTrue);
    expect(p('Прочитать книгу когда-нибудь').title, 'Прочитать книгу');
    expect(p('Идея для статьи во входящие').inbox, isTrue);
  });

  test('диапазон времени даёт окончание', () {
    final r = p('Совещание с 11 до 12');
    expect(r.time, const LocalTime(11, 0));
    expect(r.endTime, const LocalTime(12, 0));
    expect(r.date, today);
  });

  test('длительность «на час» и «на 20 минут» не путается со временем', () {
    final r = p('Пробежка завтра в 7 утра на час');
    expect(r.time, const LocalTime(7, 0));
    expect(r.durationMin, 60);
    expect(r.endTime, const LocalTime(8, 0));
    final r2 = p('Медитация на 20 минут');
    expect(r2.time, isNull);
    expect(r2.durationMin, 20);
  });

  test('конкретная дата и время из таблицы базы знаний', () {
    final r = p('Встреча 15 апреля 2027 в 13:40');
    expect(r.date, const LocalDate(2027, 4, 15));
    expect(r.time, const LocalTime(13, 40));
  });

  test('день недели → ближайший, 12:00; утром → 09:00', () {
    final r = p('Отчёт в пятницу');
    expect(r.date, const LocalDate(2026, 12, 11));
    expect(r.time, const LocalTime(12, 0));
    final r2 = p('Отчёт вторник утром');
    expect(r2.date, const LocalDate(2026, 12, 8));
    expect(r2.time, const LocalTime(9, 0));
  });

  test('ночью → завтра 00:00; в 7 вечера → 19:00', () {
    final r = p('Проверить сервер ночью');
    expect(r.date, today.addDays(1));
    expect(r.time, const LocalTime(0, 0));
    expect(p('Ужин в 7 вечера').time, const LocalTime(19, 0));
  });

  test('будильник ставит напоминание во время', () {
    final r = p('Подъём завтра в 6 утра будильник');
    expect(r.alarm, isTrue);
    expect(r.reminderOffsets, [0]);
  });

  test('выключенное распознавание проекта оставляет текст', () {
    final r = p('Созвон в проект Работа',
        const ParseOptions(recognize: {ParamKind.date, ParamKind.time, ParamKind.tag, ParamKind.priority, ParamKind.reminder}));
    expect(r.projectId, isNull);
    expect(r.title, 'Созвон в проект Работа');
  });

  test('«не удалять из названия» сохраняет параметр в тексте', () {
    final r = p('Созвон с командой с тегом планерка',
        const ParseOptions(removeFromTitle: {ParamKind.date, ParamKind.time, ParamKind.project}));
    expect(r.tagIds, ['t-plan']);
    expect(r.title, 'Созвон с командой с тегом планерка');
  });

  test('числительные в названии не портятся', () {
    final r = p('Купить один арбуз завтра');
    expect(r.title, 'Купить один арбуз');
    expect(r.date, today.addDays(1));
  });

  test('проект с падежным окончанием и из двух слов', () {
    expect(p('Слова в проекте выучить английский').projectId, 'p-eng');
    expect(p('Отчёт в проект работу').projectId, 'p-work');
  });

  test('«сегодня утром» — время не теряется', () {
    final r = p('Зарядка сегодня утром');
    expect(r.title, 'Зарядка');
    expect(r.date, today);
    expect(r.time, const LocalTime(9, 0));
  });

  test('месяц словом, сокращением и «15 апр»', () {
    for (final s in ['Отпуск апрель', 'Отпуск в апреле', 'Отпуск апр']) {
      final r = p(s);
      expect(r.date, const LocalDate(2027, 4, 1), reason: s);
      expect(r.time, const LocalTime(12, 0), reason: s);
      expect(r.title, 'Отпуск', reason: s);
    }
    expect(p('Налог 15 апр').date, const LocalDate(2027, 4, 15));
    expect(p('Подарок в мае').date, const LocalDate(2027, 5, 1));
  });

  test('«эта среда» не оставляет «Эта» в названии', () {
    final r = p('Отчёт эта среда');
    expect(r.date, const LocalDate(2026, 12, 9));
    expect(r.title, 'Отчёт');
  });

  test('английские слова распознаются', () {
    final r = p('Встреча tomorrow morning');
    expect(r.date, today.addDays(1));
    expect(r.time, const LocalTime(9, 0));
    expect(r.title, 'Встреча');
    expect(p('Отчёт next friday').date, const LocalDate(2026, 12, 18));
    expect(p('Звонок today in the evening').time, const LocalTime(18, 0));
  });

  test('«во входящие» — без проекта, даты и напоминаний; «когда-нибудь» — без даты', () {
    final r = p('Идея во входящие завтра в 10 напомни за час в проект Работа');
    expect(r.inbox, isTrue);
    expect([r.date, r.time, r.projectId], [null, null, null]);
    expect(r.reminderOffsets, isEmpty);
    expect(r.title, 'Идея');
    final s = p('Прочитать книгу когда-нибудь в субботу');
    expect([s.date, s.time], [null, null]);
  });

  test('клавиатура: дата выключена — остальное распознаётся, дата в названии; «не удалять» — дата и в названии', () {
    const dateKinds = {ParamKind.date, ParamKind.time, ParamKind.duration, ParamKind.repeat};
    final off = p('Позвонить маме завтра в 18:00 высокий приоритет',
        ParseOptions(recognize: {...ParamKind.values}..removeAll(dateKinds)));
    expect([off.date, off.time], [null, null]);
    expect(off.priority, 3);
    expect(off.title, 'Позвонить маме завтра в 18:00');
    final keep = p('Позвонить маме завтра в 18:00', ParseOptions(removeFromTitle: {...ParamKind.values}..removeAll(dateKinds)));
    expect(keep.date, today.addDays(1));
    expect(keep.time, const LocalTime(18, 0));
    expect(keep.title, 'Позвонить маме завтра в 18:00');
  });

  test('снятое время (✕ на чипе) не распознаётся, дата остаётся', () {
    final r = p('Позвонить маме завтра в 18:00', ParseOptions(recognize: {...ParamKind.values}..removeAll({ParamKind.time, ParamKind.duration})));
    expect(r.date, today.addDays(1));
    expect(r.time, isNull);
    expect(r.title, 'Позвонить маме в 18:00');
    expect(p('Отчёт в пятницу', ParseOptions(recognize: {...ParamKind.values}..remove(ParamKind.time))).time, isNull);
  });

  test('спаны указывают на исходный текст', () {
    const s = 'Позвонить завтра в десять';
    final r = p(s);
    final covered = r.spans.map((x) => s.substring(x.start, x.end)).join('|');
    expect(covered, contains('завтра'));
    expect(covered, contains('в десять'));
  });
}
