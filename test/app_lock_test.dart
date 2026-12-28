import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/app_lock.dart';
import 'package:my_planner/core/dates.dart';
import 'package:my_planner/core/model.dart';
import 'package:my_planner/core/reminders_plan.dart';
import 'package:my_planner/core/store.dart';

void main() {
  test('пароль: солёный хэш, верный и неверный PIN, разная соль', () async {
    final a = await pinRecord('1234', rnd: Random(1));
    final b = await pinRecord('1234', rnd: Random(2));
    expect(a, isNot(contains('1234')));
    expect(a, isNot(b));
    expect(await pinMatches(a, '1234'), isTrue);
    expect(await pinMatches(a, '1235'), isFalse);
    expect(await pinMatches('', '1234'), isFalse);
  });

  test('когда спрашивать пароль: выключен, холодный запуск, «Всегда», до и после задержки', () {
    final now = DateTime(2026, 12, 9, 12);
    expect(needsLock(enabled: false, now: now, delayMin: 1), isFalse);
    expect(needsLock(enabled: true, now: now, delayMin: 1), isTrue);
    expect(needsLock(enabled: true, leftAt: now.subtract(const Duration(seconds: 1)), now: now, delayMin: 0), isTrue);
    expect(needsLock(enabled: true, leftAt: now.subtract(const Duration(seconds: 59)), now: now, delayMin: 1), isFalse);
    expect(needsLock(enabled: true, leftAt: now.subtract(const Duration(minutes: 1)), now: now, delayMin: 1), isTrue);
  });

  test('пауза после 5 неверных попыток растёт', () {
    final t = DateTime(2026, 12, 9);
    expect(lockedUntil(4, t), isNull);
    expect(lockedUntil(5, t), t.add(const Duration(seconds: 30)));
    expect(lockedUntil(6, t), isNull);
    expect(lockedUntil(10, t), t.add(const Duration(seconds: 60)));
  });

  test('скрытие названий действует только при включённом пароле', () {
    Store s(Map<String, String> m) => Store(settings: m);
    expect(hideNotifTitles(s({'lockHideNotif': '1'})), isFalse);
    expect(hideNotifTitles(s({'lockHideNotif': '1', 'lockHash': 'a:b'})), isTrue);
    expect(hideWidgetTitles(s({'lockHash': 'a:b'})), isFalse);
  });

  test('план уведомлений со скрытием не показывает название', () {
    final d = DateTime.now().add(const Duration(days: 1));
    final t = Task(title: 'Секрет', date: LocalDate(d.year, d.month, d.day), time: const LocalTime(10, 0));
    final s = Store(tasks: [t], reminders: {t.id: [Reminder(taskId: t.id)]});
    final now = DateTime.now().millisecondsSinceEpoch;
    expect(planNotifications(s, nowUtc: now).single.title, 'Секрет');
    expect(planNotifications(s, nowUtc: now, hideTitles: true).single.title, 'Напоминание');
  });
}
