import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core/i18n.dart';

/// Подписка на веб-календарь (#61). Список хранится в настройке `webCals` — на этом устройстве (wiki).
class WebCal {
  String id, url, name;
  int color;
  bool on; // статус «Просмотр»
  int fetchedAt; // мс; 0 — ещё не скачан
  String error; // последняя ошибка обновления, '' — нет

  WebCal({required this.id, required this.url, this.name = '', required this.color, this.on = true, this.fetchedAt = 0, this.error = ''});

  Map<String, Object> toJson() => {'id': id, 'url': url, 'name': name, 'color': color, 'on': on, 'fetchedAt': fetchedAt, 'error': error};

  factory WebCal.fromJson(Map<String, dynamic> j) => WebCal(
        id: j['id'] as String,
        url: j['url'] as String,
        name: (j['name'] as String?) ?? '',
        color: (j['color'] as int?) ?? 0xFF2196F3,
        on: (j['on'] as bool?) ?? true,
        fetchedAt: (j['fetchedAt'] as int?) ?? 0,
        error: (j['error'] as String?) ?? '',
      );

  static List<WebCal> decode(String raw) {
    if (raw.isEmpty) return [];
    try {
      return [for (final j in jsonDecode(raw) as List) WebCal.fromJson((j as Map).cast<String, dynamic>())];
    } catch (_) {
      return []; // битая настройка — как без календарей
    }
  }

  static String encode(List<WebCal> l) => jsonEncode([for (final c in l) c.toJson()]);
}

class WebCalError implements Exception {
  final String message;
  WebCalError(this.message);
  @override
  String toString() => message;
}

/// Ссылка из поля ввода: пробелы по краям (wiki: частая ошибка), webcal:// → https://.
Uri normalizeCalUrl(String raw) {
  var s = raw.trim();
  if (s.toLowerCase().startsWith('webcal://')) s = 'https://${s.substring(9)}';
  final u = Uri.tryParse(s);
  if (u == null || !(u.scheme == 'https' || u.scheme == 'http') || u.host.isEmpty) {
    throw WebCalError(tr('Это не ссылка. Нужен адрес вида https://…/calendar.ics'));
  }
  return u;
}

/// Скачать файл календаря; ошибка — понятным текстом.
Future<String> downloadIcs(Uri url) async {
  final http.Response r;
  try {
    r = await http.get(url).timeout(const Duration(seconds: 30));
  } catch (_) {
    throw WebCalError(tr('Не удалось скачать: нет сети или сервер недоступен'));
  }
  if (r.statusCode != 200) throw WebCalError(tr('Сервер ответил {0} — проверьте ссылку и доступ к календарю', [r.statusCode]));
  final body = utf8.decode(r.bodyBytes, allowMalformed: true);
  if (!body.contains('BEGIN:VCALENDAR')) throw WebCalError(tr('По ссылке не календарь в формате iCal'));
  return body;
}
