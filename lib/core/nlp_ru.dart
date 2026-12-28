import 'dates.dart';
import 'recurrence.dart';

part 'nlp_kk.dart';

/// Разбор русской фразы в параметры задачи. Чистая функция, не знает о БД и речи.
/// Работает и для голосового ввода (числа словами), и для клавиатуры.

enum ParamKind { date, time, duration, project, tag, priority, reminder, repeat, command }

class Span {
  final int start, end; // в исходном тексте
  final ParamKind kind;
  const Span(this.start, this.end, this.kind);
  @override
  String toString() => '$kind[$start,$end)';
}

class NamedRef {
  final String id, title;
  const NamedRef(this.id, this.title);
}

class ParseOptions {
  /// Какие параметры распознавать и какие удалять из названия (настройки голосового ввода).
  final Set<ParamKind> recognize;
  final Set<ParamKind> removeFromTitle;
  final LocalTime eveningStart;
  const ParseOptions({
    this.recognize = const {...ParamKind.values},
    this.removeFromTitle = const {...ParamKind.values},
    this.eveningStart = const LocalTime(18, 0),
  });
}

class ParsedTask {
  String title = '';
  LocalDate? date;
  LocalTime? time;
  LocalTime? endTime;
  int? durationMin;
  bool evening = false;
  String? projectId;
  final List<String> tagIds = [];
  int? priority;
  final List<int> reminderOffsets = [];
  bool alarm = false;
  bool noReminder = false;
  bool inbox = false;
  bool someday = false;
  RecurrenceRule? repeat;
  final List<Span> spans = [];

  bool get hasParams =>
      date != null ||
      time != null ||
      durationMin != null ||
      projectId != null ||
      tagIds.isNotEmpty ||
      priority != null ||
      reminderOffsets.isNotEmpty ||
      noReminder ||
      inbox ||
      someday ||
      repeat != null;

  @override
  String toString() =>
      'ParsedTask(title: $title, date: $date, time: $time, end: $endTime, dur: $durationMin, project: $projectId, '
      'tags: $tagIds, prio: $priority, rem: $reminderOffsets, alarm: $alarm, noRem: $noReminder, '
      'inbox: $inbox, someday: $someday, repeat: ${repeat?.toJson()})';
}

// ---------- нормализация числительных ----------

const _units = {
  'ноль': 0, 'один': 1, 'одна': 1, 'одну': 1, 'одного': 1, 'два': 2, 'две': 2, 'двух': 2, 'три': 3, 'трёх': 3,
  'трех': 3, 'четыре': 4, 'четырёх': 4, 'четырех': 4, 'пять': 5, 'пяти': 5, 'шесть': 6, 'шести': 6, 'семь': 7,
  'семи': 7, 'восемь': 8, 'восьми': 8, 'девять': 9, 'девяти': 9,
};
const _teens = {
  'десять': 10, 'десяти': 10, 'одиннадцать': 11, 'одиннадцати': 11, 'двенадцать': 12, 'двенадцати': 12,
  'тринадцать': 13, 'тринадцати': 13, 'четырнадцать': 14, 'четырнадцати': 14, 'пятнадцать': 15, 'пятнадцати': 15,
  'шестнадцать': 16, 'шестнадцати': 16, 'семнадцать': 17, 'семнадцати': 17, 'восемнадцать': 18,
  'восемнадцати': 18, 'девятнадцать': 19, 'девятнадцати': 19,
};
const _tens = {
  'двадцать': 20, 'двадцати': 20, 'тридцать': 30, 'тридцати': 30, 'сорок': 40, 'сорока': 40, 'пятьдесят': 50,
  'пятидесяти': 50,
};
const _ordUnits = {
  'первого': 1, 'второго': 2, 'третьего': 3, 'четвёртого': 4, 'четвертого': 4, 'пятого': 5, 'шестого': 6,
  'седьмого': 7, 'восьмого': 8, 'девятого': 9,
};
const _ordTeens = {
  'десятого': 10, 'одиннадцатого': 11, 'двенадцатого': 12, 'тринадцатого': 13, 'четырнадцатого': 14,
  'пятнадцатого': 15, 'шестнадцатого': 16, 'семнадцатого': 17, 'восемнадцатого': 18, 'девятнадцатого': 19,
  'двадцатого': 20, 'тридцатого': 30,
};

class _Seg {
  final int ns, ne, os, oe;
  const _Seg(this.ns, this.ne, this.os, this.oe);
}

class _Norm {
  final String text; // нормализованный, в нижнем регистре
  final List<_Seg> segs; // соответствие участков нормализованного и исходного текста
  _Norm(this.text, this.segs);

  int toOrig(int p, {required bool isEnd}) {
    for (final s in segs) {
      if (p >= s.ns && p <= s.ne) {
        if (s.ne - s.ns == s.oe - s.os) return s.os + (p - s.ns);
        return isEnd ? (p == s.ns ? s.os : s.oe) : (p == s.ne ? s.oe : s.os);
      }
    }
    return p;
  }
}

final _wordRe = RegExp(r'[\p{L}ё]+|\d+|[^\p{L}\d]+', unicode: true);

_Norm _normalize(String orig) {
  final out = StringBuffer();
  final segs = <_Seg>[];
  final toks = _wordRe.allMatches(orig).toList();
  var i = 0;
  void emitRaw(int os, int oe) {
    final s = orig.substring(os, oe).toLowerCase().replaceAll('ё', 'е');
    final ns = out.length;
    out.write(s);
    segs.add(_Seg(ns, out.length, os, oe));
  }

  void emitNum(int value, int os, int oe) {
    final ns = out.length;
    out.write(value.toString());
    segs.add(_Seg(ns, out.length, os, oe));
  }

  String low(int k) => toks[k].group(0)!.toLowerCase();

  while (i < toks.length) {
    final w = low(i);
    // Составные: «двадцать пять», «тридцать первого»
    if (_tens.containsKey(w)) {
      var v = _tens[w]!;
      var end = i;
      if (i + 2 < toks.length && toks[i + 1].group(0)!.trim().isEmpty) {
        final n = low(i + 2);
        final u = _units[n] ?? _ordUnits[n];
        if (u != null && u > 0) {
          v += u;
          end = i + 2;
        }
      }
      emitNum(v, toks[i].start, toks[end].end);
      i = end + 1;
      continue;
    }
    final single = _units[w] ?? _teens[w] ?? _ordUnits[w] ?? _ordTeens[w];
    if (single != null) {
      emitNum(single, toks[i].start, toks[i].end);
      i++;
      continue;
    }
    emitRaw(toks[i].start, toks[i].end);
    i++;
  }
  return _Norm(out.toString(), segs);
}

// ---------- шаблоны ----------

const _b = r'(?<![\p{L}\d])';
const _e = r'(?![\p{L}\d])';
// В Dart (семантика JS) \w — только ASCII даже с unicode: true, поэтому подменяем на \p{L}.
RegExp _re(String p, {bool endBoundary = true}) =>
    RegExp('$_b(?:${p.replaceAll(r'\w', r'[\p{L}\d]')})${endBoundary ? _e : ''}', unicode: true);

const _monthAbbr = r'янв|фев|мар|апр|июн|июл|авг|сент?|окт|ноя|дек';
final _monthWord =
    '(январ[ья]|феврал[ья]|марта?|апрел[ья]|ма[йя]|июн[ья]|июл[ья]|августа?|сентябр[ья]|октябр[ья]|ноябр[ья]|декабр[ья]|$_monthAbbr)';
const _mon3 = ['янв', 'фев', 'мар', 'апр', 'май', 'июн', 'июл', 'авг', 'сен', 'окт', 'ноя', 'дек'];
/// Номер месяца по любой форме слова («апреля», «апреле», «апр»); 0 — не месяц.
int _monthIndex(String w) {
  if (w.startsWith('ма') && !w.startsWith('мар')) return 5;
  return _mon3.indexOf(w.length < 3 ? w : w.substring(0, 3)) + 1;
}

const _wdStems = {
  'понедельник': 1, 'пн': 1, 'вторник': 2, 'вт': 2, 'сред': 3, 'ср': 3, 'четверг': 4, 'чт': 4,
  'пятниц': 5, 'пт': 5, 'суббот': 6, 'сб': 6, 'воскресень': 7, 'вс': 7,
  'monday': 1, 'tuesday': 2, 'wednesday': 3, 'thursday': 4, 'friday': 5, 'saturday': 6, 'sunday': 7,
};
const _wdWord = r'(понедельник[аи]?|вторник[аи]?|сред[ауые]|четверг[аи]?|пятниц[ауые]|суббот[ауые]|воскресень[еяю]|'
    r'пн|вт|ср|чт|пт|сб|вс|monday|tuesday|wednesday|thursday|friday|saturday|sunday)';
const _enPart = {'morning': 'утром', 'noon': 'в полдень', 'evening': 'вечером', 'tonight': 'ночью', 'midnight': 'в полночь'};
int _wd(String w) {
  for (final e in _wdStems.entries) {
    if (e.key.length <= 2 ? w == e.key : w.startsWith(e.key)) return e.value;
  }
  return 0;
}

int? _unitMinutes(String u) {
  if (u.startsWith('мин')) return 1;
  if (u.startsWith('час') || u == 'ч') return 60;
  if (u.startsWith('дн') || u.startsWith('ден') || u == 'день') return 1440;
  if (u.startsWith('недел')) return 10080;
  return null;
}

const _unitWord = r'(минут[уы]?|мин|час(?:а|ов)?|ч|дн(?:я|ей)|день|недел[июь]|неделю)';

class _Ctx {
  final _Norm n;
  final List<bool> used;
  final ParsedTask r;
  final ParseOptions opt;
  _Ctx(this.n, this.r, this.opt) : used = List.filled(n.text.length, false);

  /// Находит первое совпадение, не пересекающееся с уже занятыми участками.
  RegExpMatch? find(RegExp re) {
    for (final m in re.allMatches(n.text)) {
      var free = true;
      for (var i = m.start; i < m.end; i++) {
        if (used[i]) {
          free = false;
          break;
        }
      }
      if (free) return m;
    }
    return null;
  }

  void take(int s, int e, ParamKind k) {
    for (var i = s; i < e; i++) {
      used[i] = true;
    }
    r.spans.add(Span(n.toOrig(s, isEnd: false), n.toOrig(e, isEnd: true), k));
  }

  bool on(ParamKind k) => opt.recognize.contains(k);
}

LocalTime? _hm(int h, int m, String? qual) {
  if (qual != null) {
    if (qual.startsWith('утр')) {
      if (h == 12) h = 0;
    } else if (qual.startsWith('дн') || qual.startsWith('веч') || qual.startsWith('пп')) {
      if (h < 12) h += 12;
    } else if (qual.startsWith('ноч')) {
      if (h == 12) h = 0;
    }
  }
  if (h < 0 || h > 23 || m < 0 || m > 59) return null;
  return LocalTime(h, m);
}

/// Главная функция разбора.
ParsedTask parseRu(
  String input, {
  required DateTime now,
  List<NamedRef> projects = const [],
  List<NamedRef> tags = const [],
  ParseOptions options = const ParseOptions(),
}) {
  final r = ParsedTask();
  final n = _normalize(input);
  final c = _Ctx(n, r, options);
  final today = LocalDate.fromDateTime(now);
  _parseKazakh(c, now);

  // ---- команды ----
  if (c.on(ParamKind.command)) {
    var m = c.find(_re(r'во входящие|в инбокс'));
    if (m != null) {
      r.inbox = true;
      c.take(m.start, m.end, ParamKind.command);
    }
    m = c.find(_re(r'когда[\s-]?нибудь|когда[\s-]?то потом'));
    if (m != null) {
      r.someday = true;
      c.take(m.start, m.end, ParamKind.command);
    }
    m = c.find(_re(r'без напоминани[яй]|не напоминать|без уведомлени[яй]'));
    if (m != null) {
      r.noReminder = true;
      c.take(m.start, m.end, ParamKind.command);
    }
  }

  // ---- приоритет ----
  if (c.on(ParamKind.priority)) {
    final m = c.find(_re(
        r'(высок\w*|средн\w*|низк\w*|без)\s+приоритет\w*|приоритет\w*\s+(высок\w*|средн\w*|низк\w*)|(очень\s+)?важн(о|ая|ое)|срочн(о|ая)'));
    if (m != null) {
      final s = m.group(0)!;
      r.priority = s.contains('высок') || s.contains('важн') || s.contains('срочн')
          ? 3
          : s.contains('средн')
              ? 2
              : s.contains('низк')
                  ? 1
                  : 2; // «без приоритета» = по умолчанию
      c.take(m.start, m.end, ParamKind.priority);
    }
  }

  // ---- напоминание ----
  if (c.on(ParamKind.reminder) && !r.noReminder) {
    // «напомни (мне) за 20 минут», «за полчаса», «за час», «за день»
    for (var guard = 0; guard < 5; guard++) {
      final m = c.find(_re(r'(напомн\w*\s+(?:мне\s+)?)?за\s+(?:(\d+)\s+' +
          _unitWord +
          r'|(полчаса|полтора\s+часа|час|день|сутки|неделю))(\s+до\s+начала)?'));
      if (m == null) break;
      // «за» без «напомни» считаем напоминанием только если явно сказано «напомни» где-то во фразе
      final hasVerb = m.group(1) != null || RegExp('напомн|уведом|будильник').hasMatch(n.text);
      if (!hasVerb) break;
      int? mins;
      if (m.group(2) != null) {
        final u = _unitMinutes(m.group(3)!);
        if (u != null) mins = int.parse(m.group(2)!) * u;
      } else {
        final w = m.group(4)!;
        mins = w == 'полчаса'
            ? 30
            : w.startsWith('полтора')
                ? 90
                : w == 'час'
                    ? 60
                    : w == 'неделю'
                        ? 10080
                        : 1440;
      }
      if (mins != null && !r.reminderOffsets.contains(mins)) r.reminderOffsets.add(mins);
      c.take(m.start, m.end, ParamKind.reminder);
    }
    final alarm = c.find(_re(r'(с\s+)?будильник\w*|разбуди(\s+меня)?|поставь будильник'));
    if (alarm != null) {
      r.alarm = true;
      c.take(alarm.start, alarm.end, ParamKind.reminder);
    }
    final atStart = c.find(_re(r'напомн\w*(\s+мне)?(\s+(во время|вовремя|в момент начала|когда начнется))?'));
    if (atStart != null) {
      if (r.reminderOffsets.isEmpty) r.reminderOffsets.add(0);
      c.take(atStart.start, atStart.end, ParamKind.reminder);
    }
    if (r.alarm && r.reminderOffsets.isEmpty) r.reminderOffsets.add(0);
  }

  // ---- проект ----
  if (c.on(ParamKind.project) && projects.isNotEmpty) {
    final m = c.find(_re(r'(?:в\s+)?(?:проект[еау]?|списо?к[еа]?|папк[еуи])\s+', endBoundary: false));
    if (m != null) {
      final hit = _matchName(n.text, m.end, projects);
      if (hit != null) {
        r.projectId = hit.$1.id;
        c.take(m.start, hit.$2, ParamKind.project);
      }
    }
  }

  // ---- теги ----
  if (c.on(ParamKind.tag) && tags.isNotEmpty) {
    for (var guard = 0; guard < 3; guard++) {
      final m = c.find(_re(r'(?:с\s+)?(?:тег(?:ом|ами|и)?|метк(?:ой|ами|и)?)\s+', endBoundary: false));
      if (m == null) break;
      var pos = m.end;
      var end = -1;
      // Несколько тегов подряд: «с тегами ретроспектива планерка полезно»
      while (true) {
        final hit = _matchName(n.text, pos, tags);
        if (hit == null) break;
        if (!r.tagIds.contains(hit.$1.id)) r.tagIds.add(hit.$1.id);
        end = hit.$2;
        final sp = RegExp(r'[\s,]+(и\s+)?').matchAsPrefix(n.text, end);
        if (sp == null) break;
        pos = sp.end;
      }
      if (end < 0) break;
      c.take(m.start, end, ParamKind.tag);
    }
    for (final m in RegExp(r'#([\p{L}\d_]+)', unicode: true).allMatches(n.text)) {
      for (final t in tags) {
        if (t.title.toLowerCase().replaceAll('ё', 'е') == m.group(1)) {
          if (!r.tagIds.contains(t.id)) r.tagIds.add(t.id);
          c.take(m.start, m.end, ParamKind.tag);
        }
      }
    }
  }

  // ---- повтор ----
  if (c.on(ParamKind.repeat)) _parseRepeat(c, today);

  // ---- дата/время/длительность ----
  if (c.on(ParamKind.date) || c.on(ParamKind.time) || c.on(ParamKind.duration)) _parseDateTime(c, now, today);

  // Время без даты → сегодня (как в базе знаний: «встреча в 13:40» — сегодня).
  if (r.time != null && r.date == null && r.repeat == null) r.date = today;
  if (r.repeat != null) r.date ??= r.repeat!.start;

  // wiki golosovoy-vvod: «во входящие» — без проекта, даты и напоминаний; «когда-нибудь» — без даты.
  if (r.inbox || r.someday) {
    r.date = r.time = r.endTime = null;
    r.durationMin = null;
    r.evening = false;
    r.repeat = null;
    r.reminderOffsets.clear();
    r.alarm = false;
  }
  if (r.inbox) r.projectId = null;

  // ---- название ----
  r.title = _buildTitle(input, r.spans.where((s) => options.removeFromTitle.contains(s.kind)).toList());
  return r;
}

/// Ищет самое длинное имя из списка, начинающееся с позиции [pos].
/// Допускает падежные окончания: «в проекте Доме» ~ «Дом», «работу» ~ «Работа».
(NamedRef, int)? _matchName(String text, int pos, List<NamedRef> refs) {
  (NamedRef, int)? best;
  for (final ref in refs) {
    final words = ref.title.toLowerCase().replaceAll('ё', 'е').split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) continue;
    var p = pos;
    var ok = true;
    for (var wi = 0; wi < words.length; wi++) {
      final w = words[wi];
      final m = RegExp(r'[\p{L}\d]+', unicode: true).matchAsPrefix(text, p);
      if (m == null) {
        ok = false;
        break;
      }
      final t = m.group(0)!;
      final stem = w.length > 4 ? w.substring(0, w.length - 2) : (w.length > 3 ? w.substring(0, w.length - 1) : w);
      final good = t == w || (t.startsWith(stem) && (t.length - w.length).abs() <= 2);
      if (!good) {
        ok = false;
        break;
      }
      p = m.end;
      if (wi < words.length - 1) {
        final sp = RegExp(r'\s+').matchAsPrefix(text, p);
        if (sp == null) {
          ok = false;
          break;
        }
        p = sp.end;
      }
    }
    if (ok && (best == null || p > best.$2)) best = (ref, p);
  }
  return best;
}

void _parseRepeat(_Ctx c, LocalDate today) {
  final r = c.r;
  RegExpMatch? m;
  // «каждый понедельник», «каждую среду и пятницу», «по понедельникам и средам»
  m = c.find(_re('(?:кажд\\w+|по)\\s+($_wdWord|понедельникам|вторникам|средам|четвергам|пятницам|субботам|воскресеньям)'
      '((?:\\s*,\\s*|\\s+и\\s+)(?:$_wdWord|понедельникам|вторникам|средам|четвергам|пятницам|субботам|воскресеньям))*'));
  if (m != null) {
    final days = <int>{};
    for (final w in RegExp(r'[\p{L}]+', unicode: true).allMatches(m.group(0)!)) {
      final d = _wd(w.group(0)!);
      if (d > 0) days.add(d);
    }
    if (days.isNotEmpty) {
      final sorted = days.toList()..sort();
      var start = today;
      while (!sorted.contains(start.weekday)) {
        start = start.addDays(1);
      }
      r.repeat = RecurrenceRule(freq: Freq.weekly, start: start, byWeekday: sorted);
      c.take(m.start, m.end, ParamKind.repeat);
      return;
    }
  }
  m = c.find(_re(r'по будням|каждый будний день|по рабочим дням'));
  if (m != null) {
    var start = today;
    while (start.weekday > 5) {
      start = start.addDays(1);
    }
    r.repeat = RecurrenceRule(freq: Freq.weekly, start: start, byWeekday: const [1, 2, 3, 4, 5]);
    c.take(m.start, m.end, ParamKind.repeat);
    return;
  }
  m = c.find(_re(r'по выходным|каждые выходные'));
  if (m != null) {
    var start = today;
    while (start.weekday < 6) {
      start = start.addDays(1);
    }
    r.repeat = RecurrenceRule(freq: Freq.weekly, start: start, byWeekday: const [6, 7]);
    c.take(m.start, m.end, ParamKind.repeat);
    return;
  }
  m = c.find(_re(r'кажд\w+\s+(\d+)\s+(дн(?:я|ей)|недел[иь]|месяц(?:а|ев)?|год(?:а)?|лет)'));
  if (m != null) {
    final k = int.parse(m.group(1)!);
    final u = m.group(2)!;
    final f = u.startsWith('д') ? Freq.daily : u.startsWith('н') ? Freq.weekly : u.startsWith('м') ? Freq.monthly : Freq.yearly;
    r.repeat = RecurrenceRule(freq: f, interval: k.clamp(1, 100), start: today);
    c.take(m.start, m.end, ParamKind.repeat);
    return;
  }
  m = c.find(_re(r'ежедневно|каждый день|каждое утро|каждый вечер|еженедельно|каждую неделю|ежемесячно|каждый месяц|ежегодно|каждый год'));
  if (m != null) {
    final s = m.group(0)!;
    final f = s.contains('нед')
        ? Freq.weekly
        : s.contains('месяц') || s.contains('месяч')
            ? Freq.monthly
            : s.contains('год')
                ? Freq.yearly
                : Freq.daily;
    r.repeat = RecurrenceRule(freq: f, start: today);
    if (s.contains('утро')) r.time ??= const LocalTime(9, 0);
    if (s.contains('вечер')) r.time ??= c.opt.eveningStart;
    c.take(m.start, m.end, ParamKind.repeat);
  }
}

void _parseDateTime(_Ctx c, DateTime now, LocalDate today) {
  final r = c.r;
  // у каждого вида свой переключатель: ✕ на чипе «18:00» не должен трогать «завтра»
  final onD = c.on(ParamKind.date), onT = c.on(ParamKind.time), onDur = c.on(ParamKind.duration);
  RegExpMatch? m;

  // «сейчас»
  m = !onD ? null : c.find(_re(r'прямо сейчас|сейчас|right now|now'));
  if (m != null) {
    r.date = today;
    r.time = LocalTime(now.hour, now.minute);
    c.take(m.start, m.end, ParamKind.date);
  }

  // «через полчаса», «через 2 часа», «через 3 дня», «через неделю», «через месяц»
  m = !onD ? null : c.find(_re(r'(?:через|спустя|после)\s+(?:(\d+)\s+(минут[уы]?|мин|час(?:а|ов)?|дн(?:я|ей)|день|недел[июь]|месяц(?:а|ев)?)|(полчаса|полтора\s+часа|час|день|неделю|месяц|год))'));
  if (m != null) {
    final k = m.group(1) != null ? int.parse(m.group(1)!) : 1;
    final u = m.group(2) ?? m.group(3)!;
    if (u == 'полчаса' || u.startsWith('мин') || u.startsWith('час') || u.startsWith('полтора')) {
      final mins = u == 'полчаса' ? 30 : u.startsWith('полтора') ? 90 : u.startsWith('мин') ? k : k * 60;
      final t = now.add(Duration(minutes: mins));
      r.date = LocalDate.fromDateTime(t);
      r.time = LocalTime(t.hour, t.minute);
    } else if (u.startsWith('д') || u == 'день') {
      r.date = today.addDays(k);
    } else if (u.startsWith('нед')) {
      r.date = today.addDays(7 * k);
    } else if (u.startsWith('месяц')) {
      r.date = today.addMonths(k);
    } else if (u == 'год') {
      r.date = today.addMonths(12);
    }
    c.take(m.start, m.end, ParamKind.date);
  }

  // «сегодня», «завтра», «послезавтра», «вчера» (английские и казахские — распознаются при любом языке)
  m = !onD
      ? null
      : c.find(_re(r'послезавтра|завтра|сегодня|вчера|day after tomorrow|tomorrow|today|yesterday|бүрсігүні|ертең|бүгін|кеше'));
  if (m != null) {
    final s = m.group(0)!;
    r.date = s == 'послезавтра' || s == 'day after tomorrow' || s == 'бүрсігүні'
        ? today.addDays(2)
        : s == 'завтра' || s == 'tomorrow' || s == 'ертең'
            ? today.addDays(1)
            : s == 'вчера' || s == 'yesterday' || s == 'кеше'
                ? today.addDays(-1)
                : today;
    c.take(m.start, m.end, ParamKind.date);
  }

  // «15 апреля 2025», «15-го мая»
  m = !onD ? null : c.find(_re('(\\d{1,2})(?:-?го)?\\s+$_monthWord(?:\\s+(\\d{4})(?:\\s+года?)?)?'));
  if (m != null) {
    final d = int.parse(m.group(1)!);
    final mo = _monthIndex(m.group(2)!);
    var y = m.group(3) != null ? int.parse(m.group(3)!) : today.year;
    if (mo > 0 && d >= 1 && d <= LocalDate.daysInMonth(y, mo)) {
      var date = LocalDate(y, mo, d);
      if (m.group(3) == null && date.isBefore(today)) date = LocalDate(y + 1, mo, d.clamp(1, LocalDate.daysInMonth(y + 1, mo)));
      r.date = date;
      c.take(m.start, m.end, ParamKind.date);
    }
  }

  // «15.04», «15.04.2025»
  m = !onD ? null : c.find(_re(r'(\d{1,2})\.(\d{1,2})(?:\.(\d{2,4}))?'));
  if (m != null) {
    final d = int.parse(m.group(1)!), mo = int.parse(m.group(2)!);
    var y = m.group(3) != null ? int.parse(m.group(3)!) : today.year;
    if (y < 100) y += 2000;
    if (mo >= 1 && mo <= 12 && d >= 1 && d <= LocalDate.daysInMonth(y, mo)) {
      r.date = LocalDate(y, mo, d);
      c.take(m.start, m.end, ParamKind.date);
    }
  }

  // «в понедельник», «в эту среду», «в следующую пятницу», «вторник утром»
  m = !onD ? null : c.find(_re('(?:(?:в|во|on)\\s+)?(?:(эт\\w*|следующ\\w+|ближайш\\w+|next|this)\\s+)?$_wdWord'));
  if (m != null && r.repeat == null) {
    final wd = _wd(m.group(2)!);
    if (wd > 0) {
      var d = today.addDays(1);
      while (d.weekday != wd) {
        d = d.addDays(1);
      }
      final q = m.group(1);
      // «следующая пятница» — пятница следующей недели, если ближайшая на этой неделе
      if (q != null && (q.startsWith('следующ') || q == 'next') && d.startOfWeek == today.startOfWeek) d = d.addDays(7);
      r.date = d;
      // База знаний: «в понедельник» → ближайший понедельник, 12:00 (время уточняется дальше).
      if (onT) r.time ??= const LocalTime(12, 0);
      c.take(m.start, m.end, ParamKind.date);
    }
  }

  // «апрель», «в апреле», «апр» → 1 апреля 12:00 ближайшего апреля
  m = !onD ? null : c.find(_re('(?:в\\s+)?(январ[ье]|феврал[ье]|марте?|апрел[ье]|ма[йе]|июн[ье]|июл[ье]|августе?|сентябр[ье]|октябр[ье]|'
      'ноябр[ье]|декабр[ье]|$_monthAbbr)'));
  if (m != null && r.date == null) {
    final mo = _monthIndex(m.group(1)!);
    var y = today.year;
    if (mo < today.month) y++;
    r.date = mo == today.month ? today : LocalDate(y, mo, 1);
    if (onT) r.time ??= const LocalTime(12, 0);
    c.take(m.start, m.end, ParamKind.date);
  }

  // Диапазон «с 11 до 12», «с 11:30 до 13»
  m = !onT ? null : c.find(_re(r'с\s+(\d{1,2})(?:[:.\s](\d{2}))?(?:\s+час\w*)?\s+до\s+(\d{1,2})(?:[:.\s](\d{2}))?(?:\s+час\w*)?(?:\s+(утра|дня|вечера|ночи))?'));
  if (m != null) {
    final q = m.group(5);
    final a = _hm(int.parse(m.group(1)!), int.tryParse(m.group(2) ?? '') ?? 0, q);
    final b = _hm(int.parse(m.group(3)!), int.tryParse(m.group(4) ?? '') ?? 0, q);
    if (a != null && b != null) {
      r.time = a;
      var end = b;
      // «с 7 до 9 вечера» — оба вечерние; «с 11 до 1» — 13:00
      if (end.minutes <= a.minutes && end.hour + 12 < 24) end = LocalTime(end.hour + 12, end.minute);
      r.endTime = end;
      c.take(m.start, m.end, ParamKind.time);
    }
  }

  // Время «в 10», «в 10:30», «в 10 30», «в 10 часов 30 минут», «в 7 вечера», «в час дня»
  if (r.endTime == null) {
    // «на» не берём: «на 20 минут» — это длительность, а не время.
    m = !onT ? null : c.find(_re(r'(?:в|к)\s+(\d{1,2})(?:[:.](\d{2})|\s+(\d{2})(?!\s*(?:минут|мин|час|дн|недел))|\s+час\w*(?:\s+(\d{1,2})\s+минут\w*)?)?(?:\s+(утра|дня|вечера|ночи))?'));
    if (m != null) {
      final h = int.parse(m.group(1)!);
      final mm = int.tryParse(m.group(2) ?? m.group(3) ?? m.group(4) ?? '') ?? 0;
      final t = _hm(h, mm, m.group(5));
      if (t != null) {
        r.time = t;
        c.take(m.start, m.end, ParamKind.time);
      }
    }
    m = !onT ? null : c.find(_re(r'в\s+час\s+(дня|ночи)'));
    if (m != null) {
      r.time = m.group(1) == 'дня' ? const LocalTime(13, 0) : const LocalTime(1, 0);
      c.take(m.start, m.end, ParamKind.time);
    }
    m = !onT ? null : c.find(_re(r'(\d{1,2}):(\d{2})'));
    if (m != null && r.time == null) {
      final t = _hm(int.parse(m.group(1)!), int.parse(m.group(2)!), null);
      if (t != null) {
        r.time = t;
        c.take(m.start, m.end, ParamKind.time);
      }
    }
  }

  // Части суток: утром 09:00, в полдень 12:00, вечером = «Начало вечера», в полночь 00:00, ночью → завтра 00:00
  // «сегодня» уже съедено выше: раньше «сегодня утром» целиком пересекалось с ним, и «утром» терялось.
  m = !onT ? null : c.find(_re(r'(утром|в полдень|днем|вечером|в полночь|этой ночью|ночью|(?:in the |this )?morning|(?:at )?noon|'
      r'(?:in the |this )?evening|tonight|(?:at )?midnight)'));
  if (m != null) {
    final s = _enPart[m.group(1)!.replaceAll(RegExp(r'^(in the|this|at) '), '')] ?? m.group(1)!;
    if (s == 'утром') {
      r.time ??= const LocalTime(9, 0);
      if (r.time == const LocalTime(12, 0)) r.time = const LocalTime(9, 0);
    } else if (s == 'в полдень') {
      r.time = const LocalTime(12, 0);
    } else if (s == 'днем') {
      r.time ??= const LocalTime(13, 0); // предположение: в базе знаний «днём» не описано
    } else if (s == 'вечером') {
      if (r.time == null || r.time == const LocalTime(12, 0)) r.time = c.opt.eveningStart;
      r.evening = true;
    } else if (s == 'в полночь') {
      r.time = const LocalTime(0, 0);
    } else {
      r.date = (r.date ?? today).addDays(r.date == null ? 1 : 0);
      r.time = const LocalTime(0, 0);
    }
    c.take(m.start, m.end, ParamKind.time);
  }

  // Длительность «на час», «на 2 часа», «на полчаса», «на 45 минут», «на полтора часа»
  m = !onDur ? null : c.find(_re(r'(?:на|в течение)\s+(?:(\d+)\s+(минут[уы]?|мин|час(?:а|ов)?)|(полчаса|полтора\s+часа|час))'));
  if (m != null) {
    final mins = m.group(1) != null
        ? int.parse(m.group(1)!) * (m.group(2)!.startsWith('мин') ? 1 : 60)
        : m.group(3) == 'полчаса'
            ? 30
            : m.group(3)!.startsWith('полтора')
                ? 90
                : 60;
    r.durationMin = mins;
    if (r.time != null) r.endTime = LocalTime.fromMinutes(r.time!.minutes + mins);
    c.take(m.start, m.end, ParamKind.duration);
  }
}

String _buildTitle(String input, List<Span> spans) {
  final cut = List<bool>.filled(input.length, false);
  for (final s in spans) {
    for (var i = s.start; i < s.end && i < input.length; i++) {
      cut[i] = true;
    }
  }
  final b = StringBuffer();
  for (var i = 0; i < input.length; i++) {
    b.write(cut[i] ? ' ' : input[i]);
  }
  var t = b.toString();
  t = t.replaceAllMapped(RegExp(r'\s+([,.;!?])'), (m) => m[1]!);
  t = t.replaceAllMapped(RegExp(r'([,;])(\s*[,;])+'), (m) => m[1]!);
  t = t.replaceAll(RegExp(r'\s+'), ' ').trim();
  // Висячие предлоги/союзы и знаки на краях: «Позвонить мастеру, в» → «Позвонить мастеру»
  for (var k = 0; k < 3; k++) {
    t = t.replaceAll(RegExp(r'(^|\s)(в|во|на|к|и|с|до|за)\s*$', unicode: true), '').trim();
    t = t.replaceAll(RegExp(r'^[\s,.;:—–-]+|[\s,;:—–-]+$'), '').trim();
  }
  if (t.isEmpty) return t;
  return t[0].toUpperCase() + t.substring(1);
}
