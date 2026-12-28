import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart' show Sha256;

import 'store.dart';
import 'i18n.dart';

/// Пароль на приложение (wiki parol-na-prilozhenie): 4 цифры, хранится солёный SHA-256 в настройке `lockHash`.
Map<String, String> get lockDelays => {'0': tr('Всегда'), '1': tr('1 минуту'), '5': tr('5 минут'), '10': tr('10 минут'), '30': tr('30 минут'), '60': tr('60 минут')};
const lockDelayDefault = '1';
const pinLength = 4;

/// Сколько неверных попыток подряд до паузы и на сколько пауза (растёт с каждой пятёркой).
const lockMaxFails = 5;
Duration lockPause(int fails) => Duration(seconds: 30 * (fails ~/ lockMaxFails));

/// «соль:хэш» для настройки `lockHash`.
Future<String> pinRecord(String pin, {Random? rnd}) async {
  final r = rnd ?? Random.secure();
  final salt = base64Encode(List.generate(16, (_) => r.nextInt(256)));
  return '$salt:${await _hash(salt, pin)}';
}

Future<bool> pinMatches(String record, String pin) async {
  final i = record.indexOf(':');
  return i > 0 && await _hash(record.substring(0, i), pin) == record.substring(i + 1);
}

Future<String> _hash(String salt, String pin) async => base64Encode((await Sha256().hash(utf8.encode('$salt$pin'))).bytes);

/// Нужно ли спросить пароль при возврате: [leftAt] — когда ушли из приложения (null — холодный запуск).
bool needsLock({required bool enabled, DateTime? leftAt, required DateTime now, required int delayMin}) =>
    enabled && (leftAt == null || now.difference(leftAt) >= Duration(minutes: delayMin));

/// До какого момента ввод заблокирован после [fails] неверных попыток подряд; null — можно вводить.
DateTime? lockedUntil(int fails, DateTime lastFail) =>
    fails > 0 && fails % lockMaxFails == 0 ? lastFail.add(lockPause(fails)) : null;

bool lockEnabled(Store s) => s.setting('lockHash', '').isNotEmpty;
/// «Скрыть содержимое уведомлений» и «Скрывать задачи в виджетах» действуют, только пока стоит пароль.
bool hideNotifTitles(Store s) => lockEnabled(s) && s.flag('lockHideNotif', false);
bool hideWidgetTitles(Store s) => lockEnabled(s) && s.flag('lockHideWidget', false);
String get hiddenText => tr('Контент скрыт');
