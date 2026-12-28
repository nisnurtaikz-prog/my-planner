// Оценка казахского ASR: dart run tool/kk_bench_score.dart <refs.json> <results.json>
// WER/CER по нормализованному тексту; для команд — совпадает ли разбор задачи с разбором эталона.
import 'dart:convert';
import 'dart:io';
import 'package:my_planner/core/nlp_ru.dart';

String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();

int edits<T>(List<T> a, List<T> b) {
  var prev = List<int>.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final cur = [i, ...List.filled(b.length, 0)];
    for (var j = 1; j <= b.length; j++) {
      cur[j] = [prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)].reduce((x, y) => x < y ? x : y);
    }
    prev = cur;
  }
  return prev.last;
}

String params(ParsedTask p) => [p.date, p.time, p.repeat?.freq, p.repeat?.byWeekday, p.priority, p.reminderOffsets.join(',')].join(' | ');
String sig(ParsedTask p) => '${p.title.toLowerCase()} | ${params(p)}';

void main(List<String> args) {
  final refs = {for (final r in jsonDecode(File(args[0]).readAsStringSync()) as List) r['file']: r};
  final res = jsonDecode(File(args[1]).readAsStringSync()) as List;
  final now = DateTime(2026, 12, 10, 12);
  // 3-й аргумент: зафиксированные ожидания (разбор эталонов), чтобы сравнивать разные версии парсера с одной планкой.
  final fixed = args.length > 2 ? File(args[2]) : null;
  final expected = fixed != null && fixed.existsSync() ? Map<String, String>.from(jsonDecode(fixed.readAsStringSync()) as Map) : <String, String>{};
  final agg = <String, List<num>>{}; // группа → [словОшибок, слов, буквОшибок, букв, n, разборОк, сек аудио, мс, параметрыОк]
  final bad = <String>[];
  for (final r in res) {
    final ref = refs[r['file']];
    if (ref == null) continue;
    final group = '${ref['kind']}/${ref['cond']}';
    final a = norm(ref['text'] as String), h = norm(r['text'] as String);
    final g = agg.putIfAbsent(group, () => [0, 0, 0, 0, 0, 0, 0, 0, 0]);
    g[0] += edits(a.split(' '), h.isEmpty ? <String>[] : h.split(' '));
    g[1] += a.split(' ').length;
    g[2] += edits(a.replaceAll(' ', '').split(''), h.replaceAll(' ', '').split(''));
    g[3] += a.replaceAll(' ', '').length;
    g[4] += 1;
    g[6] += r['audioSeconds'] as num;
    g[7] += r['elapsedMs'] as num;
    if (ref['kind'] == 'cmd') {
      final pw = parseRu(ref['text'] as String, now: now), pg = parseRu(r['text'] as String, now: now);
      if ((expected[ref['text']] ??= params(pw)) == params(pg)) g[8] += 1;
      final want = sig(pw), got = sig(pg);
      if (want == got) {
        g[5] += 1;
      } else {
        bad.add('${r['file']}\n  сказано: ${ref['text']}\n  услышал: ${r['text']}\n  ждали:   $want\n  вышло:   $got');
      }
    } else if (a != h) {
      bad.add('${r['file']}\n  эталон:  $a\n  услышал: $h');
    }
  }
  print('группа            n   WER    CER   разбор параметры  RTF');
  agg.forEach((k, g) => print('${k.padRight(16)} ${g[4].toString().padLeft(3)}  ${(100 * g[0] / g[1]).toStringAsFixed(1).padLeft(5)}% ${(100 * g[2] / g[3]).toStringAsFixed(1).padLeft(5)}%  '
      '${k.startsWith('cmd') ? '${g[5]}/${g[4]}'.padLeft(6) : '     —'}  ${k.startsWith('cmd') ? '${g[8]}/${g[4]}'.padLeft(8) : '       —'}  ${(g[7] / 1000 / g[6]).toStringAsFixed(2)}'));
  if (fixed != null && !fixed.existsSync()) fixed.writeAsStringSync(const JsonEncoder.withIndent(' ').convert(expected));
  print('\n--- расхождения ---');
  bad.forEach(print);
}
