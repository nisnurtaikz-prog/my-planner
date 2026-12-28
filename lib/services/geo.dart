import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';

import '../core/app_lock.dart';
import '../core/geo.dart';
import '../core/store.dart';
import '../data/repo.dart';

/// Геоуведомления (wiki geonotify): зоны ставит нативный Geo.kt, здесь — синхронизация, доступ и адреса.
class GeoService {
  static const _ch = MethodChannel('dev.myplanner/geo');

  /// Отдать системе актуальный список зон. Вызывается после каждого изменения данных.
  /// shortcut: задача, выполненная кнопкой обычного напоминания (фоновый изолят), снимается с геозоны при следующем открытии приложения.
  static Future<void> sync(Repo repo, Store s) async {
    if (!Platform.isAndroid) return;
    // «Отложить» в геоуведомлении — на столько же, сколько у обычных напоминаний.
    final snooze = int.tryParse(s.setting('snoozeMin', '10')) ?? 10;
    try {
      await _ch.invokeMethod('sync',
          jsonEncode([for (final z in activeGeofences(s, await repo.allGeo(), hideTitles: hideNotifTitles(s))) {...z, 'snooze': snooze}]));
    } catch (_) {}
  }

  /// Wiki: точная геолокация «в любом режиме». Сначала «при использовании», затем «всегда» (Android 11+ — экран настроек).
  static Future<bool> ensurePermission() async {
    if (!(await Permission.locationWhenInUse.request()).isGranted) return false;
    return (await Permission.locationAlways.request()).isGranted;
  }

  static void openSettings() => openAppSettings();

  static Future<Position?> here() async {
    try {
      return await Geolocator.getCurrentPosition(locationSettings: const LocationSettings(timeLimit: Duration(seconds: 15)));
    } catch (_) {
      return Geolocator.getLastKnownPosition();
    }
  }

  // Nominatim: без ключа, не чаще 1 запроса в секунду и с понятным User-Agent (политика OSM).
  static const _ua = {'User-Agent': 'my_planner/1.0 (Flutter)', 'Accept-Language': 'ru'};

  static Future<List<GeoPlace>> search(String q) async {
    final r = await http.get(
        Uri.https('nominatim.openstreetmap.org', '/search', {'q': q, 'format': 'jsonv2', 'limit': '8'}), headers: _ua);
    if (r.statusCode != 200) throw 'HTTP ${r.statusCode}';
    return parseNominatim(utf8.decode(r.bodyBytes));
  }

  /// Адрес точки на карте; нет сети — координаты.
  static Future<String> address(double lat, double lng) async {
    final fallback = '${lat.toStringAsFixed(5)}, ${lng.toStringAsFixed(5)}';
    try {
      final r = await http.get(
          Uri.https('nominatim.openstreetmap.org', '/reverse', {'lat': '$lat', 'lon': '$lng', 'format': 'jsonv2', 'zoom': '18'}),
          headers: _ua);
      if (r.statusCode != 200) return fallback;
      final name = (jsonDecode(utf8.decode(r.bodyBytes)) as Map)['display_name'];
      return name is String && name.isNotEmpty ? name : fallback;
    } catch (_) {
      return fallback;
    }
  }
}
