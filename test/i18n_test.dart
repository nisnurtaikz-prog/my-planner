import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/i18n.dart';
import 'package:my_planner/core/i18n_kk.dart';
import 'package:my_planner/core/widget_data.dart';

/// Все tr('…') в lib — значения строк Dart после склейки смежных литералов.
Set<String> trKeys() {
  final call = RegExp(r"""\btr\(\s*((?:'(?:[^'\\\n]|\\.)*'\s*)+)""");
  final lit = RegExp(r"""'((?:[^'\\\n]|\\.)*)'""");
  String unescape(String s) => s.replaceAllMapped(RegExp(r'\\(.)'), (m) => m[1] == 'n' ? '\n' : m[1]!);
  return {
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')))
      for (final m in call.allMatches(f.readAsStringSync())) [for (final l in lit.allMatches(m[1]!)) unescape(l[1]!)].join(),
  };
}

void main() {
  test('у каждой строки интерфейса есть казахский перевод с теми же подстановками', () {
    final keys = trKeys();
    expect(keys.length, greaterThan(900));
    expect(keys.where((k) => !kk.containsKey(k)), isEmpty);
    final ph = RegExp(r'\{\d\}');
    for (final MapEntry(:key, :value) in kk.entries) {
      expect(ph.allMatches(value).map((m) => m[0]).toSet(), ph.allMatches(key).map((m) => m[0]).toSet(), reason: key);
    }
  });

  test('названия дней и месяцев переводятся', () {
    for (final w in [...ruWeekdaysShort, ...ruWeekdaysFull, ...ruMonthsShort, ...ruMonthsNom, ...ruMonthsGen]) {
      expect(kk.containsKey(w), isTrue, reason: w);
    }
  });

  test('виджеты: каждый текст из Kotlin приходит переведённым', () {
    final kt = File('android/app/src/main/kotlin/dev/myplanner/my_planner/TaskListWidget.kt').readAsStringSync();
    final used = {for (final m in RegExp(r'tr\([^"\n]*"([^"]+)"\)').allMatches(kt)) m[1]!};
    expect(used, widgetTexts.toSet());
    expect(widgetTexts.where((t) => !kk.containsKey(t)), isEmpty);
  });

  test('tr: подстановки и откат на русский', () {
    lang = 'kk';
    expect(tr('В архив: {0}', [2]), 'Мұрағатқа: 2');
    expect(tr('строки нет в словаре'), 'строки нет в словаре');
    expect(humanDate(const LocalDate(2026, 12, 18), const LocalDate(2026, 12, 15)), 'Жм, 18 жел 2026');
    lang = 'ru';
    expect(tr('В архив: {0}', [2]), 'В архив: 2');
    expect(humanDate(const LocalDate(2026, 12, 16), const LocalDate(2026, 12, 15)), 'Завтра');
  });
}
