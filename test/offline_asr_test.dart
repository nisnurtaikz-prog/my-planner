import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/services/offline_asr.dart';

void main() {
  test('PCM16 LE → float, с переносом нечётного байта', () {
    // 0x4000 = 16384 → 0.5; 0xC000 = −16384 → −0.5
    expect(pcm16ToFloat(Uint8List.fromList([0x00, 0x40, 0x00, 0xC0])), [0.5, -0.5]);
    // кусок разрезан посреди отсчёта: младший байт пришёл раньше
    expect(pcm16ToFloat(Uint8List.fromList([0x40]), carry: 0x00), [0.5]);
    expect(pcm16ToFloat(Uint8List.fromList([0x00, 0x40, 0x00])), [0.5]); // хвост отбрасывается здесь, его несёт сессия
  });

  test('уровень: тишина у нижней границы, громко — у верхней', () {
    expect(levelDb(Float32List(1600)), -2);
    expect(levelDb(Float32List(1600)..fillRange(0, 1600, 0.5)), 10);
    final mid = levelDb(Float32List(1600)..fillRange(0, 1600, 0.01)); // −40 дБ
    expect(mid, closeTo(5, 0.01));
  });

  test('шум из одной-двух букв — не фраза', () {
    expect(isPhrase(''), isFalse);
    expect(isPhrase('а'), isFalse);
    expect(isPhrase('а и'), isFalse);
    expect(isPhrase('чай'), isTrue);
    expect(isPhrase('купить хлеб'), isTrue);
  });

  test('у каждой модели есть sha256 и размер', () {
    for (final m in asrModels) {
      expect(m.sha256, hasLength(64));
      expect(m.bytes, greaterThan(0));
    }
  });
}
