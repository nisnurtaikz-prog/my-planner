part of 'nlp_ru.dart';

const _kkUnits = {'нөл': 0, 'бір': 1, 'екі': 2, 'үш': 3, 'төрт': 4, 'бес': 5, 'алты': 6, 'жеті': 7, 'сегіз': 8, 'тоғыз': 9};
const _kkTens = {'он': 10, 'жиырма': 20, 'отыз': 30, 'қырық': 40, 'елу': 50};
const _kkNumber = r'(?:\d{1,2}|(?:он|жиырма|отыз|қырық|елу)(?:\s+(?:бір|екі|үш|төрт|бес|алты|жеті|сегіз|тоғыз))?|нөл|бір|екі|үш|төрт|бес|алты|жеті|сегіз|тоғыз)';
const _kkSuffix = r'(?:\s*[-–]?(?:да|де|та|те|ға|ге|қа|ке))?';
const _kkDays = {'дүйсенбі': 1, 'сейсенбі': 2, 'сәрсенбі': 3, 'бейсенбі': 4, 'жұма': 5, 'сенбі': 6, 'жексенбі': 7};
// KSC2 on Pixel 7 hears «сейсенбі» as «сексен бір/біз/бес» and «бейсенбі» as
// «белсенді» (a real word): accepted only after «әр» / before a day-part word.
const _kkDayWord = r'(дүйсенбі|сейсенбі|сәрсенбі|бейсенбі|жұма|жексенбі|сенбі|белсенді(?=\s+(?:күні|кешке|кешкі|таңертең|таңғы|сағат)))';
const _kkRepeatDay = r'(дүйсенбі|сейсенбі|сәрсенбі|бейсенбі|жұма|жексенбі|сенбі|сексен(?:\s+(?:бір|біз|бес))?)';
// Ordinal / possessive endings on a day number: «бесінші», «оныншы», «жиырмасында», «он бесінде».
const _kkOrd = r'(?:ыншы|інші|ншы|нші|сыншы|сінші|ында|інде|нда|нде|сында|сінде|ы|і|сы|сі)?';

int _kkDay(String w) => w.startsWith('сексен') ? 2 : w == 'белсенді' ? 4 : _kkDays[w]!;
int _kkValue(String s) => int.tryParse(s) ?? s.split(RegExp(r'\s+')).fold(0, (n, w) => n + (_kkUnits[w] ?? _kkTens[w] ?? 0));

/// Explicit planning phrases only. Spans refer back to the original dictation,
/// so ordinary Kazakh text and disabled parameters remain in the task title.
void _parseKazakh(_Ctx c, DateTime now) {
  final r = c.r;
  final today = LocalDate.fromDateTime(now);
  if (c.on(ParamKind.command)) {
    // Dictation preamble, not part of the task. Never remove a phrase in the
    // middle (e.g. "оған жазып қой деп айту") or an otherwise empty command.
    final preamble = c.find(_re(r'жазып\s+қой(?:шы)?|(?:есте\s+)?сақтау\s+керек'));
    if (preamble != null) {
      final before = c.n.text.substring(0, preamble.start).trim();
      final after = c.n.text.substring(preamble.end).replaceAll(RegExp(r'^[\s,:—–-]+'), '').trim();
      if (before.isEmpty && after.isNotEmpty) c.take(preamble.start, preamble.end, ParamKind.command);
    }
    final m = c.find(_re(r'еске салма|ескертпе'));
    if (m != null) { r.noReminder = true; c.take(m.start, m.end, ParamKind.command); }
  }
  if (c.on(ParamKind.reminder) && !r.noReminder) {
    final m = c.find(_re('($_kkNumber)\\s+(минут|сағат|күн)\\s+бұрын\\s+(?:еске\\s+сал|ескерт)'));
    if (m != null) {
      r.reminderOffsets.add(_kkValue(m[1]!) * (m[2] == 'сағат' ? 60 : m[2] == 'күн' ? 1440 : 1));
      c.take(m.start, m.end, ParamKind.reminder);
    }
  }
  if (c.on(ParamKind.priority)) {
    // KSC2 can drop the final қ («басымды»), like the т in «сағат».
    final m = c.find(_re(r'(жоғары|орташа|төмен)\s+(?:басымдық?|приоритет)'));
    if (m != null) {
      r.priority = m[1] == 'жоғары' ? 3 : m[1] == 'төмен' ? 1 : 2;
      c.take(m.start, m.end, ParamKind.priority);
    }
  }
  if (c.on(ParamKind.repeat)) {
    final daily = c.find(_re(r'күн сайын|әр күн(?:і)?'));
    if (daily != null) {
      r.repeat = RecurrenceRule(freq: Freq.daily, start: today);
      c.take(daily.start, daily.end, ParamKind.repeat);
    } else {
      final m = c.find(_re('әр\\s+$_kkRepeatDay(?:\\s+сайын)?'));
      if (m != null) {
        final wd = _kkDay(m[1]!);
        final start = today.addDays((wd - today.weekday + 7) % 7);
        r.repeat = RecurrenceRule(freq: Freq.weekly, start: start, byWeekday: [wd]);
        c.take(m.start, m.end, ParamKind.repeat);
      }
    }
  }
  if (c.on(ParamKind.date) && c.on(ParamKind.time)) {
    // «он минуттан кейін», «жарты сағаттан кейін»; KSC2 may say «оныншы» for «он».
    final m = c.find(_re('(жарты|$_kkNumber)(?:ыншы|інші|ншы|нші)?\\s+(минут|сағат)(?:тан|тен)\\s+кейін'));
    if (m != null) {
      final n = m[1] == 'жарты' ? 0.5 : _kkValue(m[1]!).toDouble();
      final t = now.add(Duration(minutes: (n * (m[2] == 'сағат' ? 60 : 1)).round()));
      r.date = LocalDate.fromDateTime(t);
      r.time = LocalTime(t.hour, t.minute);
      c.take(m.start, m.end, ParamKind.date);
    }
  }
  if (c.on(ParamKind.date)) {
    // «бүрсігүні» is in the shared word list; these are KSC2 renderings of it.
    final after2 = c.find(_re(r'бүрс[үі]г[үі](?:не|ні)'));
    if (after2 != null) {
      r.date = today.addDays(2);
      c.take(after2.start, after2.end, ParamKind.date);
    }
    // KSC2 often writes «күнен» for «күннен».
    final relative = c.find(_re('($_kkNumber)\\s+(күн|апта)(?:нен|ен|дан)\\s+кейін'));
    final month = c.find(_re('($_kkNumber)$_kkOrd\\s+(${kkMonths.join('|')})\\w*'))
        ?? c.find(_re('(${kkMonths.join('|')})(?:ның|нің|дың|дің|тың|тің)\\s+($_kkNumber)$_kkOrd'));
    if (relative != null) {
      r.date = today.addDays(_kkValue(relative[1]!) * (relative[2] == 'апта' ? 7 : 1));
      c.take(relative.start, relative.end, ParamKind.date);
    } else if (month != null) {
      final first = kkMonths.contains(month[1]);
      final d = _kkValue(first ? month[2]! : month[1]!), mo = kkMonths.indexOf(first ? month[1]! : month[2]!) + 1;
      if (d >= 1 && d <= LocalDate.daysInMonth(today.year, mo)) {
        var date = LocalDate(today.year, mo, d);
        if (date.isBefore(today)) date = LocalDate(today.year + 1, mo, d.clamp(1, LocalDate.daysInMonth(today.year + 1, mo)));
        r.date = date;
        c.take(month.start, month.end, ParamKind.date);
      }
    } else {
      final m = c.find(_re('(?:келесі\\s+)?$_kkDayWord(?:ге|ға|де|да)?(?:\\s+күні)?'));
      if (m != null) {
        final wd = _kkDay(m[1]!);
        var delta = (wd - today.weekday + 7) % 7;
        if (delta == 0) delta = 7;
        r.date = today.addDays(delta);
        c.take(m.start, m.end, ParamKind.date);
      }
    }
  }
  if (c.on(ParamKind.time)) {
    // The KSC2 model can omit the final т in "сағат". Accept this only
    // immediately before an explicit clock value, without rewriting the text.
    // Without «сағат» a day-part needs the locative ending («таңғы сегізде»):
    // «кешке екі нан» is two loaves, not 14:00. KSC2 also hears «үште» as «күшті», «төртте» as «төкте».
    final m = c.find(_re('(?:(таңертең|таңғы|кешкі|кешке|түскі|түнгі)?\\s*сағат?\\s+($_kkNumber|күшті|күштей|күште|төкте)'
            '(?::(\\d{2})|\\s+($_kkNumber)(?:\\s+минут)?)?$_kkSuffix)'
            '|(?:(таңертең|таңғы|кешкі|кешке|түскі|түнгі)\\s+($_kkNumber)\\s*(?:да|де|та|те))'));
    if (m != null && m[5] != null) {
      var h = _kkValue(m[6]!);
      if ((m[5] == 'кешкі' || m[5] == 'кешке' || m[5] == 'түскі') && h < 12) h += 12;
      if (m[5] == 'түнгі' && h == 12) h = 0;
      if (h <= 23) {
        r.time = LocalTime(h, 0);
        c.take(m.start, m.end, ParamKind.time);
      }
    } else if (m != null) {
      var h = m[2]!.startsWith('күш') ? 3 : m[2] == 'төкте' ? 4 : _kkValue(m[2]!);
      final minute = m[3] != null ? int.parse(m[3]!) : m[4] != null ? _kkValue(m[4]!) : 0;
      if ((m[1] == 'кешкі' || m[1] == 'кешке' || m[1] == 'түскі') && h < 12) h += 12;
      if (m[1] == 'түнгі' && h == 12) h = 0;
      if (h <= 23 && minute <= 59) {
        r.time = LocalTime(h, minute);
        c.take(m.start, m.end, ParamKind.time);
      }
    }
    // Day part alone, as Russian «утром» / «днём» / «вечером».
    final part = c.find(_re(r'таңертең|кешке|түстен\s+кейін'));
    if (part != null) {
      if (part[0] == 'кешке') {
        r.time ??= c.opt.eveningStart;
        r.evening = true;
      } else {
        r.time ??= part[0] == 'таңертең' ? const LocalTime(9, 0) : const LocalTime(13, 0);
      }
      c.take(part.start, part.end, ParamKind.time);
    }
  }
}
