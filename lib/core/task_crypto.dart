import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';

import 'model.dart';

/// Пароль для задач (wiki parol-dlya-zadach): заметка и чек-лист шифруются AES-256-GCM,
/// ключ — PBKDF2-HMAC-SHA256 из пароля с солью на каждую запись. Название остаётся открытым.
/// Формат `enc_blob`: `v1:<соль b64>:<nonce+шифротекст+mac b64>`.
const _iterations = 60000;
final _aes = AesGcm.with256bits();

Future<SecretKey> _key(String password, List<int> salt) =>
    Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: _iterations, bits: 256)
        .deriveKeyFromPassword(password: password, nonce: salt);

Future<String> _seal(String password, Object? payload, Random rnd) async {
  final salt = List.generate(16, (_) => rnd.nextInt(256));
  final box = await _aes.encrypt(utf8.encode(jsonEncode(payload)),
      secretKey: await _key(password, salt), nonce: List.generate(12, (_) => rnd.nextInt(256)));
  return 'v1:${base64Encode(salt)}:${base64Encode(box.concatenation())}';
}

/// null — неверный пароль или испорченная запись.
Future<Object?> _open(String password, String blob) async {
  final p = blob.split(':');
  if (p.length != 3 || p[0] != 'v1') return null;
  try {
    final box = SecretBox.fromConcatenation(base64Decode(p[2]), nonceLength: 12, macLength: 16);
    final clear = await _aes.decrypt(box, secretKey: await _key(password, base64Decode(p[1])));
    return (jsonDecode(utf8.decode(clear)) as Map)['v'];
  } on SecretBoxAuthenticationError {
    return null;
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  }
}

typedef TaskSecret = ({String notes, List<ChecklistItem> checklist});

Future<String> sealTask(String password, String notes, List<ChecklistItem> checklist, {Random? rnd}) => _seal(
    password,
    {
      'v': {
        'notes': notes,
        'checklist': [for (final c in checklist) {'id': c.id, 'title': c.title, 'done': c.done}],
      }
    },
    rnd ?? Random.secure());

/// Расшифровать содержимое задачи [taskId]; null — пароль не подошёл.
Future<TaskSecret?> unsealTask(String password, String blob, String taskId) async {
  final v = await _open(password, blob);
  if (v is! Map) return null;
  var i = 0;
  return (
    notes: v['notes'] as String? ?? '',
    checklist: [
      for (final c in (v['checklist'] as List? ?? const []).cast<Map>())
        ChecklistItem(id: c['id'] as String?, taskId: taskId, title: c['title'] as String? ?? '', done: c['done'] == true, sort: (i++).toDouble()),
    ],
  );
}

/// «Основной» пароль (wiki: приложение запоминает первый и сверяет следующие) — храним не сам пароль,
/// а зашифрованную им пустышку в настройке `taskPassCheck`.
Future<String> passCheckRecord(String password, {Random? rnd}) => _seal(password, {'v': true}, rnd ?? Random.secure());
Future<bool> passMatches(String record, String password) async => await _open(password, record) == true;
