import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/dart.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import 'assistant.dart';

/// «Войти через ChatGPT»: ассистент работает за счёт подписки пользователя, без API-ключа и нашего сервера.
/// Путь для open-source приложений: developers.openai.com/siwc/token-sharing-open-source (2026-12).
/// OAuth + PKCE, ответ браузера ловит локальный сервер 127.0.0.1. Токены — только в защищённом хранилище.
class ChatGptAuth {
  static const usageUrl = 'https://chatgpt.com/settings/usage';
  static const tokensKey = 'chatgptTokens'; // есть запись — вход выполнен
  static const _clientKey = 'chatgptClient'; // регистрация у OpenAI; переживает выход
  static const _hostKey = 'chatgptHostId';
  static const _issuer = 'https://auth.openai.com';
  static const _resource = 'https://api.openai.com/v1';
  static const _planScope = 'chatgpt.tokens.use.direct';
  static const _storage = FlutterSecureStorage();
  static const _system = MethodChannel('dev.myplanner/system');

  static HttpServer? _server;
  static Future<String>? _refreshing;

  static Future<Map<String, Object?>?> _read(String key) async {
    final s = await _storage.read(key: key);
    return s == null ? null : (jsonDecode(s) as Map).cast<String, Object?>();
  }

  static Future<void> browse(String url) async {
    if (await _system.invokeMethod<bool>('browse', url) != true) throw AssistantError('Не найден браузер');
  }

  /// Прервать ожидание браузера.
  static Future<void> cancel() async {
    final s = _server;
    _server = null;
    await s?.close(force: true);
  }

  /// [other] — другой аккаунт: новая регистрация вместо сохранённой.
  static Future<void> signIn(http.Client c, {bool other = false}) async {
    await cancel();
    final server = _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    try {
      final known = other ? null : await _read(_clientKey);
      var host = await _storage.read(key: _hostKey);
      if (host == null) await _storage.write(key: _hostKey, value: host = 'urn:uuid:${_uuid4()}');
      final state = _random(), nonce = _random(), verifier = _random();
      final redirect = 'http://127.0.0.1:${server.port}/auth/callback';
      await browse(Uri.parse('$_issuer/api/accounts/authorize').replace(queryParameters: {
        'client_id': known?['clientId'] as String? ?? 'dynamic_agent_client',
        if (known == null) 'agent_name_hint': 'My Planner',
        'ext_agent_host_id': host,
        if (known?['email'] case final String e) 'login_hint': e,
        // в прошлый раз подписку не разрешили — спросить согласие снова
        if (known?['noPlan'] == true) 'prompt': 'consent',
        'response_type': 'code',
        'redirect_uri': redirect,
        'scope': 'openid profile email offline_access resource.invoke $_planScope',
        'resource': _resource,
        'state': state,
        'nonce': nonce,
        'code_challenge_method': 'S256',
        'code_challenge': pkceChallenge(verifier),
      }).toString());

      final cb = await _callback(server, state).timeout(const Duration(minutes: 10),
          onTimeout: () => throw AssistantError('Время входа вышло — попробуйте ещё раз'));
      unawaited(_system.invokeMethod('toFront').catchError((Object _) => null));
      if (cb['error'] case final e?) {
        throw AssistantError(e == 'access_denied' ? 'Вход отменён' : 'ChatGPT не разрешил вход: ${cb['error_description'] ?? e}');
      }
      final clientId = cb['client_id'] ?? known?['clientId'] as String?;
      if (clientId == null || cb['code'] == null || (known != null && clientId != known['clientId'])) {
        throw AssistantError('ChatGPT не завершил регистрацию — попробуйте ещё раз (пришло: ${cb.keys.join(', ')})');
      }

      // Пока поверх браузер, Android не пускает приложение в сеть. Код одноразовый — тратим его, когда сеть уже есть.
      await _resumed();
      final jwks = await retry(() => _jwks(c));
      final t = await _token(c, {
        'grant_type': 'authorization_code',
        'client_id': clientId,
        'code': cb['code']!,
        'code_verifier': verifier,
        'redirect_uri': redirect,
        'resource': _resource,
      });
      final claims = verifyIdToken(t['id_token'] as String? ?? '', jwks, clientId: clientId, nonce: nonce, now: DateTime.now());
      if (known != null && claims['sub'] != known['sub']) throw AssistantError('Это другой аккаунт — выберите «Другой аккаунт ChatGPT»');
      final plan = (t['scope'] as String? ?? '').split(' ').contains(_planScope);
      await _storage.write(
        key: _clientKey,
        value: jsonEncode({'clientId': clientId, 'sub': claims['sub'], 'email': claims['email'], if (!plan) 'noPlan': true}),
      );
      if (!plan) throw AssistantError('Использование подписки не разрешено. Войдите ещё раз и включите доступ к плану ChatGPT');
      await _save(clientId, t);
    } finally {
      if (identical(_server, server)) _server = null;
      await server.close(force: true);
    }
  }

  static Future<void> _resumed() async {
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) return;
    final done = Completer<void>();
    final l = AppLifecycleListener(onResume: () {
      if (!done.isCompleted) done.complete();
    });
    try {
      await done.future.timeout(const Duration(minutes: 10), onTimeout: () => throw AssistantError('Время входа вышло — попробуйте ещё раз'));
    } finally {
      l.dispose();
    }
  }

  static Future<Map<String, String>> _callback(HttpServer server, String state) async {
    await for (final req in server) {
      final q = req.uri.queryParameters;
      final ours = req.uri.path == '/auth/callback' && q['state'] == state;
      req.response
        ..statusCode = ours ? 200 : 404
        ..headers.contentType = ContentType.html
        ..write(ours
            ? '<!doctype html><meta name="viewport" content="width=device-width"><body style="font:18px sans-serif;padding:2em">'
                'Готово — вернитесь в планировщик.<br><br>Дайын — жоспарлағышқа оралыңыз.'
            : '');
      await req.response.close();
      if (ours) return q;
    }
    throw AssistantError('Вход отменён');
  }

  /// Действующий токен; истекающий обновляется. Токен обновления одноразовый — параллельные запросы ждут одного обновления.
  static Future<String> accessToken(http.Client c) async {
    if (_refreshing case final r?) return r;
    final t = await _read(tokensKey);
    if (t == null) throw AssistantError('Требуется настройка: войдите через ChatGPT');
    if (DateTime.now().millisecondsSinceEpoch < (t['expiresAt'] as int) - 60000) return t['access'] as String;
    return _refreshing ??= _refresh(c, t).whenComplete(() {
      _refreshing = null;
    });
  }

  static Future<String> _refresh(http.Client c, Map<String, Object?> t) async {
    final clientId = t['clientId'] as String;
    try {
      final n = await _token(c, {
        'grant_type': 'refresh_token',
        'client_id': clientId,
        'refresh_token': t['refresh'] as String,
        'resource': _resource,
      });
      await _save(clientId, n, oldRefresh: t['refresh'] as String);
      return n['access_token'] as String;
    } on _TokenError catch (e) {
      if (!_deadToken.contains(e.code)) rethrow; // сбой сети или сервера — вход не теряем
      await _storage.delete(key: tokensKey);
      throw AssistantError('Вход в ChatGPT истёк — войдите заново');
    }
  }

  static const _deadToken = {
    'invalid_grant', 'invalid_refresh_token', 'token_expired', 'refresh_token_expired', 'refresh_token_invalidated', 'refresh_token_reused', //
  };

  static Future<void> _save(String clientId, Map<String, Object?> t, {String? oldRefresh}) => _storage.write(
        key: tokensKey,
        value: jsonEncode({
          'clientId': clientId,
          'access': t['access_token'],
          'refresh': t['refresh_token'] ?? oldRefresh,
          'expiresAt': DateTime.now().millisecondsSinceEpoch + (t['expires_in'] as num? ?? 3600).toInt() * 1000,
        }),
      );

  /// Выход: отзыв у OpenAI и удаление с телефона. false — на телефоне вышли, но отзыв не подтверждён.
  static Future<bool> signOut(http.Client c) async {
    try {
      await _refreshing;
    } catch (_) {/* обновление не удалось — выходим с тем, что есть */}
    final t = await _read(tokensKey);
    if (t == null) return true;
    var revoked = false;
    try {
      final r = await c.post(Uri.parse('$_issuer/api/accounts/oauth/revoke'),
          body: {'token': t['refresh'], 'token_type_hint': 'refresh_token', 'client_id': t['clientId']}).timeout(const Duration(seconds: 15));
      revoked = r.statusCode == 200;
    } catch (_) {/* нет сети */}
    await _storage.delete(key: tokensKey);
    return revoked;
  }

  static Future<Map<String, Object?>> _token(http.Client c, Map<String, String> form) async {
    final http.Response r;
    try {
      r = await c.post(Uri.parse('$_issuer/api/accounts/oauth/token'), body: form).timeout(const Duration(seconds: 30));
    } catch (_) {
      throw AssistantError('Нет связи с ChatGPT');
    }
    Map<String, Object?> j = const {};
    try {
      j = (jsonDecode(utf8.decode(r.bodyBytes)) as Map).cast<String, Object?>();
    } catch (_) {/* не JSON — покажем код HTTP */}
    if (r.statusCode == 200 && j['access_token'] is String) return j;
    final e = j['error'];
    throw _TokenError(e is Map ? e['code'] as String? : e as String?, r.statusCode);
  }

  static Future<Map<String, Object?>> _jwks(http.Client c) async {
    try {
      final r = await c.get(Uri.parse('$_issuer/.well-known/jwks.json')).timeout(const Duration(seconds: 30));
      return (jsonDecode(r.body) as Map).cast<String, Object?>();
    } catch (_) {
      throw AssistantError('Нет связи с ChatGPT');
    }
  }

  static String _random() {
    final r = Random.secure();
    return _b64([for (var i = 0; i < 32; i++) r.nextInt(256)]);
  }

  static String _uuid4() {
    final r = Random.secure();
    final b = [for (var i = 0; i < 16; i++) r.nextInt(256)];
    b[6] = b[6] & 0x0f | 0x40;
    b[8] = b[8] & 0x3f | 0x80;
    final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }
}

class _TokenError extends AssistantError {
  _TokenError(this.code, int status) : super('ChatGPT не выдал доступ (${code ?? 'HTTP $status'})', status: status);
  final String? code;
}

String _b64(List<int> b) => base64Url.encode(b).replaceAll('=', '');
List<int> _unb64(String s) => base64Url.decode(base64Url.normalize(s));
List<int> _sha256(String s) => const DartSha256().hashSync(ascii.encode(s)).bytes;
BigInt _big(List<int> b) => BigInt.parse(b.map((x) => x.toRadixString(16).padLeft(2, '0')).join(), radix: 16);

/// Повтор безопасного запроса: после возврата на экран сеть появляется не мгновенно.
Future<T> retry<T>(Future<T> Function() f, {int times = 6, Duration pause = const Duration(seconds: 1)}) async {
  for (var i = 1;; i++) {
    try {
      return await f();
    } on AssistantError {
      if (i == times) rethrow;
      await Future<void>.delayed(pause);
    }
  }
}

String pkceChallenge(String verifier) => _b64(_sha256(verifier));

/// Проверка ID-токена: подпись RS256 ключом OpenAI, издатель, получатель, nonce, срок. Возвращает claims.
Map<String, Object?> verifyIdToken(String jwt, Map<String, Object?> jwks,
    {required String clientId, required String nonce, required DateTime now}) {
  var failed = 'формат'; // какая проверка не прошла — в текст ошибки, сам токен туда не попадает
  try {
    final [h, p, s] = jwt.split('.');
    final head = jsonDecode(utf8.decode(_unb64(h))) as Map;
    final claims = (jsonDecode(utf8.decode(_unb64(p))) as Map).cast<String, Object?>();
    final key = (jwks['keys'] as List).cast<Map>().firstWhere((k) => k['kid'] == head['kid'] && k['kty'] == 'RSA');
    final aud = claims['aud'];
    final checks = {
      'подпись': head['alg'] == 'RS256' &&
          _rs256('$h.$p', _unb64(s), _big(_unb64(key['n'] as String)), _big(_unb64(key['e'] as String))),
      'издатель': claims['iss'] == ChatGptAuth._issuer,
      'получатель': aud == clientId || aud is List && aud.contains(clientId),
      'nonce': claims['nonce'] == nonce,
      'пользователь': claims['sub'] is String,
      // 5 минут — на сбитые часы телефона
      'срок': now.millisecondsSinceEpoch ~/ 1000 < (claims['exp'] as num) + 300,
    };
    failed = [for (final c in checks.entries) if (!c.value) c.key].join(', ');
    if (failed.isEmpty) return claims;
  } catch (_) {/* кривой токен — та же ошибка */}
  throw AssistantError('ChatGPT прислал неверное подтверждение входа ($failed)');
}

/// RSASSA-PKCS1-v1_5 + SHA-256: сравнивается весь блок целиком, а не разбирается — подделать дополнение нельзя.
bool _rs256(String signed, List<int> sig, BigInt n, BigInt e) {
  const sha256Info = [0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01, 0x05, 0x00, 0x04, 0x20];
  final size = (n.bitLength + 7) ~/ 8;
  if (size < 256 || sig.length != size) return false;
  final tail = [0, ...sha256Info, ..._sha256(signed)];
  return _big(sig).modPow(e, n) == _big([0, 1, ...List.filled(size - 2 - tail.length, 0xff), ...tail]);
}
