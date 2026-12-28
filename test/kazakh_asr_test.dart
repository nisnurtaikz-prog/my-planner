import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/services/kazakh_asr.dart';

void main() {
  test('decoder loops do not become tasks', () {
    expect(usableTranscript('афафафафафафафафафаф'), isFalse);
    expect(usableTranscript('жазып қой жазып қой жазып қой жазып қой жазып қой'), isFalse);
    expect(usableTranscript('ертең сағат тоғызда дәрігерге бару'), isTrue);
    expect(usableTranscript(''), isFalse);
  });
  Float32List chunk(double amplitude, int count) => Float32List(count)..fillRange(0, count, amplitude);
  test('silence times out without recognition', () {
    final gate = SpeechGate()..add(chunk(0, 160000));
    expect(gate.timedOut, isTrue);
    expect(gate.hasSpeech, isFalse);
  });
  test('brief pause keeps recording; two seconds ends the phrase', () {
    final gate = SpeechGate()..add(chunk(0.03, 8000))..add(chunk(0, 16000));
    expect(gate.hasSpeech, isTrue);
    expect(gate.shouldFinish, isFalse);
    gate.add(chunk(0, 16000));
    expect(gate.shouldFinish, isTrue);
  });
  test('VAD decides instead of energy; trim keeps 0.3 s margins', () {
    final loudNoise = SpeechGate((_) => false)..add(chunk(0.05, 160000));
    expect(loudNoise.hasSpeech, isFalse);
    expect(loudNoise.timedOut, isTrue);
    final vad = SpeechGate((c) => c.first > 0)..add(chunk(0.03, 8000))..add(chunk(0, 16000));
    expect(vad.shouldFinish, isFalse);
    vad.add(chunk(0, 8000)); // + Silero's own 0.5 s hangover = 2 s
    expect(vad.shouldFinish, isTrue);
    final all = Float32List.fromList(List.generate(64000, (i) => i.toDouble()));
    final t = trimSpan(all, 16000, 32000);
    expect([t.first, t.length], [11200, 16000 + 9600]);
    expect(trimSpan(all, 1000, 63000).length, 64000);
    expect(trimSpan(all, null, null), same(all));
  });
  test('click is not speech; continuous phrase is bounded', () {
    expect((SpeechGate()..add(chunk(0.5, 160))).hasSpeech, isFalse);
    expect((SpeechGate()..add(chunk(0.03, 400000))).shouldFinish, isTrue);
  });
}
