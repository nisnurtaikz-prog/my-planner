import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/services/device_calendars.dart';

void main() {
  test('вхождение «весь день»: полночь UTC → местный день, id с началом для открытия', () {
    final b = DateTime.utc(2026, 12, 14).millisecondsSinceEpoch, e = DateTime.utc(2026, 12, 16).millisecondsSinceEpoch;
    final ev = devEvent({'eventId': '7', 'calId': '3', 'title': 'Отпуск', 'location': '', 'notes': '', 'begin': b, 'end': e, 'allDay': true}, 1);
    expect((ev.start, ev.end, ev.allDay, ev.calId, ev.id), (DateTime(2026, 12, 14), DateTime(2026, 12, 16), true, 'dev:3', 'dev:7@$b'));
  });

  test('вхождение со временем — местное время', () {
    final b = DateTime(2026, 12, 14, 10, 30);
    final ev = devEvent({'eventId': '1', 'calId': '2', 'title': 'Встреча', 'location': 'Офис', 'notes': 'x',
        'begin': b.millisecondsSinceEpoch, 'end': b.add(const Duration(hours: 1)).millisecondsSinceEpoch, 'allDay': false}, 5);
    expect((ev.start, ev.end.hour, ev.location, ev.color), (b, 11, 'Офис', 5));
  });

  test('настройки: по умолчанию отключено, круговой путь, битая строка', () {
    expect(DevCalCfg.decode(''), isEmpty);
    expect(DevCalCfg.decode('{oops'), isEmpty);
    final m = DevCalCfg.decode(DevCalCfg.encode({'3': DevCalCfg(mode: DevCalMode.view, color: 9), '4': DevCalCfg()}));
    expect((m['3']!.mode, m['3']!.color, m['4']!.mode, m['4']!.color), (DevCalMode.view, 9, DevCalMode.off, null));
    expect(DevCalCfg.decode('{"5":{"mode":"будущий"}}')['5']!.mode, DevCalMode.off); // неизвестный режим — отключен
  });
}
