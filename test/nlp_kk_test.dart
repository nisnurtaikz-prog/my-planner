import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/nlp_ru.dart';
import 'package:my_planner/core/recurrence.dart';
import 'dart:convert';
import 'dart:io';

void main() {
  final now = DateTime(2026, 12, 10, 12);
  ParsedTask parse(String s, {ParseOptions options = const ParseOptions()}) => parseRu(s, now: now, options: options);

  // Actual ONNX results from Pixel 7; two synthetic voices, three phrases.
  final samples = jsonDecode(File('test/fixtures/kazakh_asr_pixel7.json').readAsStringSync()) as List;
  for (final sample in samples) {
    test('device transcript: ${sample['file']}', () {
      final r = parse(sample['text'] as String);
      final memory = (sample['file'] as String).endsWith('-1.wav');
      expect(r.title, memory ? 'Кітап сатып алу' : 'Дәрігерге бару');
      expect(r.time, memory ? isNull : const LocalTime(9, 0));
      expect(r.date, (sample['file'] as String).endsWith('-0.wav')
          ? const LocalDate(2026, 12, 10) : const LocalDate(2026, 12, 11));
    });
  }

  test('Kazakh appointment with spoken time and reminder', () {
    final r = parse('Ертең таңғы сағат тоғызда дәрігерге бару жиырма минут бұрын еске сал');
    expect(r.title, 'Дәрігерге бару');
    expect(r.date, const LocalDate(2026, 12, 11));
    expect(r.time, const LocalTime(9, 0));
    expect(r.reminderOffsets, [20]);
  });
  test('evening and minutes, numeric and spoken', () {
    expect(parse('Кешкі сағат жетіде анама қоңырау шалу').time, const LocalTime(19, 0));
    expect(parse('Бүгін сағат 15:30-да жиналыс').time, const LocalTime(15, 30));
    expect(parse('Сағат он бес отызда жиналыс').time, const LocalTime(15, 30));
    expect(parse('Сағат тоғыз отызда жиналыс').title, 'Жиналыс');
  });
  test('weekday, relative date, repeat and priority', () {
    expect(parse('Жұма күні есеп жіберу').date, const LocalDate(2026, 12, 11));
    expect(parse('Екі күннен кейін кітап алу').date, const LocalDate(2026, 12, 12));
    expect(parse('Күн сайын су ішу').repeat!.freq, Freq.daily);
    final r = parse('Әр дүйсенбі есеп жіберу жоғары басымдық');
    expect(r.repeat!.byWeekday, [1]);
    expect(r.title, 'Есеп жіберу');
    expect(r.priority, 3);
    // Real Pixel 7 output: KSC2 dropped the final қ of «басымдық».
    final cut = parse('Жұмаға сағат он бірде кездесу жоғары басымды');
    expect(cut.title, 'Кездесу');
    expect(cut.priority, 3);
    expect(cut.time, const LocalTime(11, 0));
  });
  test('disabled recognition and removal preserve original text', () {
    const text = 'Ертең сағат тоғызда дәрігерге бару';
    expect(parse(text, options: const ParseOptions(recognize: {})).title, text);
    final r = parse(text, options: const ParseOptions(removeFromTitle: {}));
    expect(r.title, text);
    expect(r.time, const LocalTime(9, 0));
  });
  test('invalid time and ordinary words are not removed', () {
    expect(parse('Сағат 25:70-те жиналыс').time, isNull);
    expect(parse('Бес кітап сатып алу').title, 'Бес кітап сатып алу');
    expect(parse('Еске салма нан алу').noReminder, isTrue);
  });
  test('user phrases: сағат, есте сақтау керек, жазып қой', () {
    final r = parse('Жазып қой: ертең сағат тоғызда дәрігерге бару');
    expect(r.title, 'Дәрігерге бару');
    expect(r.time, const LocalTime(9, 0));
    expect(r.date, const LocalDate(2026, 12, 11));
    expect(parse('Есте сақтау керек: бүгін сағат 18:00-де кітап алу').title, 'Кітап алу');
    expect(parse('Жазып қой').title, 'Жазып қой');
    expect(parse('Оған жазып қой деп айту').title, 'Оған жазып қой деп айту');
    expect(parse('Саға тоғыз да дәрігерге бару').time, const LocalTime(9, 0));
    expect(parse('Саға тоғыз да дәрігерге бару').title, 'Дәрігерге бару');
    expect(parse('Сақтау керек ертең кітап сатып алу').title, 'Кітап сатып алу');
  });
  test('relative time: минуттан / сағаттан / аптадан кейін', () {
    final r = parse('Он минуттан кейін дәрі ішу');
    expect(r.title, 'Дәрі ішу');
    expect(r.date, const LocalDate(2026, 12, 10));
    expect(r.time, const LocalTime(12, 10));
    // Pixel 7 output for the same phrase: ordinal «оныншы».
    expect(parse('оныншы минуттан кейін дәрі ішу').time, const LocalTime(12, 10));
    expect(parse('Жарты сағаттан кейін пешті өшіру').time, const LocalTime(12, 30));
    expect(parse('Екі сағаттан кейін қоңырау шалу').time, const LocalTime(14, 0));
    expect(parse('Бір аптадан кейін есеп жіберу').date, const LocalDate(2026, 12, 17));
  });
  test('dates with Kazakh month names', () {
    final r = parse('Есте сақтау керек, он бесінші желтоқсанда несие төлеу');
    expect(r.title, 'Несие төлеу');
    expect(r.date, const LocalDate(2026, 12, 15));
    expect(parse('Желтоқсанның жиырмасында сыйлық алу').date, const LocalDate(2026, 12, 20));
    expect(parse('5 қаңтарда жиналыс').date, const LocalDate(2027, 1, 5));
    expect(parse('Бесінші желтоқсанда жиналыс').date, const LocalDate(2027, 12, 5)); // already past → next year
    expect(parse('Қазан жуу').title, 'Қазан жуу'); // «қазан» (pot) without a number is not a date
  });
  test('parts of day without сағат', () {
    final r = parse('Ертең таңғы сегізде пойызға билет алу');
    expect(r.title, 'Пойызға билет алу');
    expect(r.time, const LocalTime(8, 0));
    final e = parse('Бейсенбі кешке ағылшын тілі сабағы');
    expect(e.title, 'Ағылшын тілі сабағы');
    expect(e.date, const LocalDate(2026, 12, 17));
    expect(e.time, const LocalTime(18, 0));
    expect(e.evening, isTrue);
    expect(parse('Бүгін кешке нан сатып алу').title, 'Нан сатып алу');
    final m = parse('Әр күні таңертең жүгіру');
    expect(m.title, 'Жүгіру');
    expect(m.time, const LocalTime(9, 0));
    expect(parse('Бүгін түстен кейін хат жазу').time, const LocalTime(13, 0));
    expect(parse('Таңғы ас дайындау').title, 'Таңғы ас дайындау'); // «таңғы ас» is breakfast
    expect(parse('Кешке екі нан алу').time, const LocalTime(18, 0)); // a bare number is not a clock time
  });
  test('Pixel 7 recognition errors accepted only in context', () {
    final tue = parse('әр сексен бір спорт залға бару');
    expect(tue.repeat!.byWeekday, [2]);
    expect(tue.title, 'Спорт залға бару');
    expect(parse('белсенді кешке ағылшын тілі сабағы').date, const LocalDate(2026, 12, 17));
    expect(parse('Белсенді жұмыс істеу').title, 'Белсенді жұмыс істеу');
    expect(parse('Сексен бір кітап').title, 'Сексен бір кітап');
    expect(parse('екі күнен кейін кітап қайтару').date, const LocalDate(2026, 12, 12));
    expect(parse('сәрсенбі күні сағат төкте клиентпен кездесу').time, const LocalTime(4, 0));
    expect(parse('жұма күні сағат күшті есеп тапсыру').time, const LocalTime(3, 0));
    expect(parse('бүрсігіне сағат екі де тіс дәрігеріне бару').date, const LocalDate(2026, 12, 12));
  });
}
