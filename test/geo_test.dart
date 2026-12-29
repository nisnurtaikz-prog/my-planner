import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/core/geo.dart';
import 'package:my_planner/core/i18n.dart';
import 'package:my_planner/core/model.dart';
import 'package:my_planner/core/store.dart';

void main() {
  test('геозоны только у открытых живых задач', () {
    final open = Task(title: 'Купить хлеб');
    final done = Task(title: 'done', status: TaskStatus.done);
    final trash = Task(title: 'trash', deletedAt: 1);
    final arch = Task(title: 'arch', archivedAt: 1);
    final s = Store(tasks: [open, done, trash, arch]);
    Map<String, Object?> row(Task t, {int enter = 1}) =>
        {'task_id': t.id, 'label': 'Магазин', 'lat': 43.2, 'lng': 76.9, 'radius_m': 300, 'on_enter': enter};
    final g = activeGeofences(s, [row(open, enter: 0), row(done), row(trash), row(arch), {...row(open), 'task_id': 'нет'}]);
    expect(g, [
      {'id': open.id, 'title': 'Купить хлеб', 'text': 'Вы ушли: Магазин', 'doneText': 'Выполнить', 'snoozeText': 'Отложить', 'lat': 43.2, 'lng': 76.9, 'radius': 300, 'enter': false},
    ]);
  });

  test('скрытые названия: заголовок «Напоминание»', () {
    final t = Task(title: 'Секрет');
    final row = {'task_id': t.id, 'label': 'Дом', 'lat': 1.0, 'lng': 2.0, 'radius_m': 100, 'on_enter': 1};
    final g = activeGeofences(Store(tasks: [t]), [row], hideTitles: true);
    expect(g.single['title'], 'Напоминание');
  });

  test('геоуведомление на языке приложения', () {
    lang = 'kk';
    addTearDown(() => lang = 'ru');
    final t = Task(title: 'Секрет');
    final row = {'task_id': t.id, 'label': 'Үй', 'lat': 1.0, 'lng': 2.0, 'radius_m': 100, 'on_enter': 1};
    final z = activeGeofences(Store(tasks: [t]), [row], hideTitles: true).single;
    expect([z['title'], z['text'], z['doneText'], z['snoozeText']], ['Еске салу', 'Сіз келдіңіз: Үй', 'Орындау', 'Кейінге қалдыру']);
  });

  test('место ↔ строка БД', () {
    final p = GeoPlace(label: 'Дом', lat: 1.5, lng: 2.5, radiusM: 5000, onEnter: false);
    final back = GeoPlace.fromRow({...p.toRow(), 'task_id': 'x'});
    expect([back.label, back.lat, back.lng, back.radiusM, back.onEnter], ['Дом', 1.5, 2.5, 5000, false]);
  });

  test('разбор ответа Nominatim, битые координаты пропускаются', () {
    const body = '[{"lat":"43.238","lon":"76.945","display_name":"Абая, Алматы"},{"lat":"x","lon":"1"}]';
    final r = parseNominatim(body);
    expect(r.length, 1);
    expect([r[0].label, r[0].lat, r[0].lng, r[0].radiusM, r[0].onEnter], ['Абая, Алматы', 43.238, 76.945, 200, true]);
  });
}
