import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import '../core/cal_sync.dart';
import '../core/ics.dart' show WebEvent;

/// Календари телефона (#60, wiki integraciya-s-google-kalendaryami): Google-аккаунт телефона синхронизирует их сам,
/// мы читаем системный календарь (Android, DeviceCal.kt). Режим и цвет — в настройке `devCals`, на этом устройстве.
enum DevCalMode { off, view, sync }

class DevCalendar {
  final String id, name, account, accountType;
  final int color; // цвет из Google
  final bool writable, primary;
  const DevCalendar(this.id, this.name, this.account, this.accountType, this.color, this.writable, this.primary);

  factory DevCalendar.fromMap(Map m) => DevCalendar(m['id'] as String, m['name'] as String, m['account'] as String,
      m['accountType'] as String, m['color'] as int, m['writable'] as bool, m['primary'] as bool);
}

/// Выбор пользователя для одного календаря. Нет записи — «Отключен» (wiki: по умолчанию).
class DevCalCfg {
  DevCalMode mode;
  int? color; // null — цвет из Google
  CalSyncCfg? sync; // настройки «Синхронизации»; null — ещё не настроена (или отключали — wiki: настроить заново)
  DevCalCfg({this.mode = DevCalMode.off, this.color, this.sync});

  static Map<String, DevCalCfg> decode(String raw) {
    if (raw.isEmpty) return {};
    try {
      return {
        for (final e in (jsonDecode(raw) as Map).entries)
          e.key as String: DevCalCfg(
            mode: DevCalMode.values.asNameMap()[(e.value as Map)['mode']] ?? DevCalMode.off,
            color: (e.value as Map)['color'] as int?,
            sync: switch ((e.value as Map)['sync']) { final Map j => CalSyncCfg.fromJson(j), _ => null },
          ),
      };
    } catch (_) {
      return {}; // битая настройка — всё отключено
    }
  }

  static String encode(Map<String, DevCalCfg> m) =>
      jsonEncode({
        for (final e in m.entries)
          e.key: {
            'mode': e.value.mode.name,
            if (e.value.color != null) 'color': e.value.color,
            if (e.value.sync != null) 'sync': e.value.sync!.toJson(),
          },
      });
}

/// Префикс id календаря в [WebEvent.calId] — отличает события телефона от веб-календарей.
const devCalPrefix = 'dev:';

/// Вхождение из DeviceCal.instances → событие на экране. У «весь день» начало и конец — полночь UTC.
WebEvent devEvent(Map m, int color) {
  final allDay = m['allDay'] as bool;
  DateTime t(String k) {
    final ms = m[k] as int;
    if (!allDay) return DateTime.fromMillisecondsSinceEpoch(ms);
    final u = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    return DateTime(u.year, u.month, u.day);
  }

  return WebEvent('$devCalPrefix${m['eventId']}@${m['begin']}', '$devCalPrefix${m['calId']}', m['title'] as String,
      m['location'] as String, m['notes'] as String, t('begin'), t('end'), allDay, color);
}

class DeviceCalendars {
  static const _ch = MethodChannel('dev.myplanner/devcal');

  static bool get supported => Platform.isAndroid;

  static Future<bool> granted() async => supported && await Permission.calendarFullAccess.isGranted;

  static Future<bool> request() async => supported && (await Permission.calendarFullAccess.request()).isGranted;

  static Future<List<DevCalendar>> calendars() async =>
      [for (final m in await _ch.invokeListMethod<Map>('calendars') ?? <Map>[]) DevCalendar.fromMap(m)];

  /// Сырые вхождения (Map) в [from, to) у календарей [ids].
  static Future<List<Map>> instances(DateTime from, DateTime to, List<String> ids) async =>
      await _ch.invokeListMethod<Map>('instances', {
        'from': from.millisecondsSinceEpoch,
        'to': to.millisecondsSinceEpoch,
        'ids': ids,
      }) ??
      [];

  /// События календаря для синхронизации (см. DeviceCal.events).
  static Future<List<CalEvent>> events(String calId, DateTime since, List<String> ids) async => [
        for (final m in await _ch.invokeListMethod<Map>('events', {'calId': calId, 'since': since.millisecondsSinceEpoch, 'ids': ids}) ?? <Map>[])
          CalEvent(m['id'] as String, EvData(m['title'] as String, m['notes'] as String, m['start'] as int, m['end'] as int, m['allDay'] as bool),
              recurring: m['recurring'] as bool),
      ];

  static Map<String, Object> _data(EvData d) => {'title': d.title, 'notes': d.notes, 'start': d.start, 'end': d.end, 'allDay': d.allDay};

  static Future<String> insert(String calId, EvData d) async => (await _ch.invokeMethod<String>('insert', {'calId': calId, 'data': _data(d)}))!;
  static Future<void> update(String id, EvData d) => _ch.invokeMethod('update', {'id': id, 'data': _data(d)});
  static Future<void> delete(String id) => _ch.invokeMethod('delete', {'id': id});

  /// Событие [e] из [devEvent] — открыть в приложении календаря.
  static Future<void> open(WebEvent e) {
    final [eventId, begin] = e.id.substring(devCalPrefix.length).split('@');
    final b = int.parse(begin); // как в системе: у «весь день» — полночь UTC
    return _ch.invokeMethod('open', {'eventId': eventId, 'begin': b, 'end': b + e.end.difference(e.start).inMilliseconds});
  }
}
