import 'dart:convert';

import 'i18n.dart';
import 'model.dart';
import 'store.dart';

/// Место геоуведомления (wiki geonotify): центр, радиус 100 м…5 км, «Когда приду» / «Когда уйду».
class GeoPlace {
  GeoPlace({required this.label, required this.lat, required this.lng, this.radiusM = 200, this.onEnter = true});

  String label;
  double lat, lng;
  int radiusM;
  bool onEnter;

  static const minRadius = 100, maxRadius = 5000;

  Map<String, Object?> toRow() => {'label': label, 'lat': lat, 'lng': lng, 'radius_m': radiusM, 'on_enter': onEnter ? 1 : 0};

  factory GeoPlace.fromRow(Map<String, Object?> r) => GeoPlace(
        label: r['label'] as String,
        lat: (r['lat'] as num).toDouble(),
        lng: (r['lng'] as num).toDouble(),
        radiusM: r['radius_m'] as int,
        onEnter: r['on_enter'] == 1,
      );
}

/// Геозоны для системы: только у живых открытых задач (выполненная, в архиве, в корзине — молчит).
/// [hideTitles] — пароль с «Скрыть названия в уведомлениях» (#50): заголовок как у обычных напоминаний.
List<Map<String, Object?>> activeGeofences(Store s, List<Map<String, Object?>> rows, {bool hideTitles = false}) => [
      for (final r in rows)
        if (s.task(r['task_id'] as String) case final t? when t.status == TaskStatus.open && t.isActive && !t.isTemplate)
          {
            'id': t.id,
            'title': hideTitles ? tr('Напоминание') : t.encrypted ? tr('Защищённая задача') : t.title,
            // Тексты на языке приложения: Geo.kt показывает уведомление без Dart.
            'text': r['on_enter'] == 1 ? tr('Вы пришли: {0}', [r['label']]) : tr('Вы ушли: {0}', [r['label']]),
            'doneText': tr('Выполнить'),
            'snoozeText': tr('Отложить'),
            'lat': r['lat'],
            'lng': r['lng'],
            'radius': r['radius_m'],
            'enter': r['on_enter'] == 1,
          },
    ];

/// Ответ Nominatim `/search?format=jsonv2` → места (радиус и условие — по умолчанию).
List<GeoPlace> parseNominatim(String body) => [
      for (final m in (jsonDecode(body) as List).cast<Map<String, dynamic>>())
        if (double.tryParse('${m['lat']}') case final lat?)
          if (double.tryParse('${m['lon']}') case final lng?) GeoPlace(label: '${m['display_name'] ?? ''}', lat: lat, lng: lng),
    ];
