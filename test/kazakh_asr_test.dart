import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/services/kazakh_asr.dart';

void main() {
  test('два распознавателя: первым Google, обрывок в шуме — казахская модель', () {
    expect(mergeHeard(['жұма күні', 'жұма күн'], 'жи жиырма күні'), ['жұма күні', 'жи жиырма күні', 'жұма күні', 'жұма күн']);
    expect(mergeHeard(['ға'], 'бүрсігүні сағат екіде').first, 'бүрсігүні сағат екіде');
    expect(mergeHeard([], 'ертең'), ['ертең']);
    expect(mergeHeard(['ертең'], ''), ['ертең', 'ертең']);
    expect(mergeHeard([], ''), isEmpty);
  });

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
    final t = speechOnly(all, [(16000, 32000)]);
    expect([t.first, t.length], [11200, 16000 + 9600]);
    expect(speechOnly(all, [(1000, 63000)]).length, 64000);
    expect(speechOnly(all, const []), same(all));
    // длинная пауза внутри фразы вырезана, соседние куски не повторяют звук
    final two = speechOnly(all, [(5000, 10000), (40000, 50000)]);
    expect([two.first, two.length], [200, 14600 + 19600]);
    expect(two[14600], 35200);
    expect(speechOnly(all, [(5000, 10000), (12000, 20000)]).length, 24800 - 200);
  });
  test('click is not speech; continuous phrase is bounded', () {
    expect((SpeechGate()..add(chunk(0.5, 160))).hasSpeech, isFalse);
    expect((SpeechGate()..add(chunk(0.03, 400000))).shouldFinish, isTrue);
  });
}
