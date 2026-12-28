import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/services/assistant.dart';
import 'package:my_planner/services/chatgpt_auth.dart';

// Токен и ключ сгенерированы для теста (node crypto, закрытый ключ не сохранён).
const _jwks = {
  'keys': [
    {'kid': 'k1', 'kty': 'RSA', 'e': 'AQAB', 'n': '0wCiC4V7eo99HtjXmiefOj93nsTCAxYRgR75Hehgfie_hbtSIaiF9-FomR25kkVMRLTAXcVdpKl0DzcHe-2J9H01bBEZdS2WYPpMPs_RIdSMkQAx5Brdq1Yg-9Z-XaoKgKdG1XPUm9xBiPoCXgddqJXnZmGe-TmeLDVLfJjYvnqeTdHNaqhgmZOCCTnGncynBXTN_yFFGJAHdiUnkhkUrLzk0jlPhclc1zlO6PKpW0rCXmJszSjqcPaZBNXV7rY5pQOnf9i6bZhkP0HjhERe1xE9yPXXcglSQvT3ojpQjg5TOx_iuSmjt5g53blMd0Hz3KKh5Ii-9e40fCAv7hiaNQ'},
  ],
};
const _jwt = 'eyJhbGciOiJSUzI1NiIsImtpZCI6ImsxIn0.eyJpc3MiOiJodHRwczovL2F1dGgub3BlbmFpLmNvbSIsImF1ZCI6Im9haWFwcF8xIiwibm9uY2UiOiJOIiwic3ViIjoidXNlcjEiLCJlbWFpbCI6ImFAZXhhbXBsZS5jb20iLCJleHAiOjE4MDAwMDAwMDB9.E1M981dAV4jRZGBIk2GW89C-BkPcxkC5PihquSGeWDntp-KJ70iYKtpAgtFEIsE8Kh76fEH8VWoC58n3CPBn80D8RpXDmnuqFbmFPXS9uVNP9BXOwJp190FzBo9dO4LFdFdD7jNSTIkzQOPChzq_KhoDtQyP2e4tlIAsyYXZZRp5CaOqh_gDTR1hyKuD8YWOkTLtVlyo3YbDA0dPWqeDOmWr7Bq1ZLrQPlWKE3delpgwNWayXvfomutDT6l4GGV_-372njrhZDz9qSaa3bIn6i6gAjwmpYIcNiz_z4aOZ4Qqrc03X_0v0w6h-iFVf0f71i0XLYY5_Xepy2USThsh_A';

Map<String, Object?> _verify({String jwt = _jwt, String client = 'oaiapp_1', String nonce = 'N', int now = 1799999000}) =>
    verifyIdToken(jwt, _jwks, clientId: client, nonce: nonce, now: DateTime.fromMillisecondsSinceEpoch(now * 1000));

Stream<String> _sse(List<Map<String, Object?>> events) =>
    Stream.fromIterable([for (final e in events) ...['event: ${e['type']}', 'data: ${jsonEncode(e)}', '']]);

Matcher _error(String part) => throwsA(isA<AssistantError>().having((e) => e.message, 'message', contains(part)));

void main() {
  test('PKCE S256 — пример из RFC 7636', () {
    expect(pkceChallenge('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk'), 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM');
  });

  test('ID-токен: верный принят, подменённый, чужой и просроченный — нет', () {
    expect(_verify()['sub'], 'user1');
    final [h, p, s] = _jwt.split('.');
    final forged = base64Url.encode(utf8.encode(utf8.decode(base64Url.decode(base64Url.normalize(p))).replaceAll('user1', 'user2'))).replaceAll('=', '');
    expect(() => _verify(jwt: '$h.$forged.$s'), _error('неверное подтверждение'));
    expect(() => _verify(client: 'oaiapp_2'), _error('неверное подтверждение'));
    expect(() => _verify(nonce: 'M'), _error('неверное подтверждение'));
    expect(() => _verify(now: 1800000301), _error('неверное подтверждение'));
    expect(() => _verify(jwt: ''), _error('неверное подтверждение'));
  });

  test('поток: части ответа только после response.completed', () async {
    const call = {'type': 'function_call', 'call_id': 'c1', 'namespace': 'planner', 'name': 'create_task', 'arguments': '{"title":"A"}'};
    const done = {'type': 'response.output_item.done', 'item': call};
    expect(await responseItems(_sse([done, {'type': 'response.completed'}])), [call]);
    expect(responseItems(_sse([done])), _error('оборвался'));
    expect(
      responseItems(_sse([
        done,
        {
          'type': 'response.failed',
          'response': {
            'error': {'code': 'subscription_sharing_usage_limit_exceeded', 'message': 'x'},
          },
        },
      ])),
      _error('Лимит подписки ChatGPT исчерпан'),
    );
  });

  test('ошибки до потока: {"detail"} и не JSON', () {
    expect(chatGptError(403, '{"detail":"region"}').message, 'ChatGPT отказал в доступе: region');
    expect(chatGptError(401, '<html>').message, contains('войдите заново'));
  });

  test('повтор: сеть появилась с третьей попытки; не появилась — ошибка', () async {
    var n = 0;
    Future<int> f() async => ++n < 3 ? throw AssistantError('Нет связи') : n;
    expect(await retry(f, pause: Duration.zero), 3);
    n = -10;
    await expectLater(retry(f, pause: Duration.zero), _error('Нет связи'));
    expect(n, -4);
  });
}
