import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as so;

import 'offline_asr.dart' show AsrCancelled, CancelToken, OfflineAsr, pcm16ToFloat, levelDb;

/// Kazakh-only Whisper-base fine-tuned on ISSAI KSC2. See docs/kazakh-asr.md.
/// Weights (~153 МБ) are downloaded on request from a public release, so the APK stays small;
/// after that dictation needs neither Google nor a server.
class KazakhAsr {
  static const engine = 'kk_ksc2';
  static const _url = 'https://github.com/nisnurtaikz-prog/kk-asr-model/releases/download/v1/';
  // Same as build/kk-asr/mobile/manifest.json (tool/prepare_kazakh_asr.py --publish).
  static const files = {
    'decoder.int8.onnx': (bytes: 130874904, sha256: '2ab93b7337a363e63764aaba1e33af3d87f5fe88cf8c76ff29d8291bc9c197bf'),
    'encoder.int8.onnx': (bytes: 29104816, sha256: '191fe6481bfa281c97a54a033a9d83ae63f5bbdedab52186de447c4013b37de2'),
    'silero_vad.onnx': (bytes: 643854, sha256: '9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6'),
    'tokens.txt': (bytes: 866987, sha256: 'febeed8e568f92d9ca984580bc2e6b605b867dc5ba4486f9646de381b44a8226'),
  };
  static final int bytes = files.values.fold(0, (n, f) => n + f.bytes);

  static Future<Directory> _dir() async =>
      Directory(p.join((await getApplicationSupportDirectory()).path, 'asr', 'kk-ksc2-v1'));

  /// Every file was verified by SHA-256 when downloaded (or, before v1, copied from the APK) —
  /// the stamp plus sizes is enough; re-hashing 160 МБ cost ~3 s on the UI isolate.
  static Future<bool> isReady() async {
    final dir = (await _dir()).path;
    if (!File(p.join(dir, '.verified')).existsSync()) return false;
    for (final MapEntry(:key, :value) in files.entries) {
      final f = File(p.join(dir, key));
      if (!f.existsSync() || f.lengthSync() != value.bytes) return false;
    }
    return true;
  }

  static Future<String> prepare() async {
    if (!await isReady()) throw StateError('Казахская модель не скачана');
    return (await _dir()).path;
  }

  /// Download missing files; [progress] — 0..1. Errors are [AsrError], cancel — [AsrCancelled].
  static Future<void> download({void Function(double)? progress, CancelToken? token}) async {
    final dir = await _dir();
    await dir.create(recursive: true);
    final stamp = File(p.join(dir.path, '.verified'));
    if (stamp.existsSync()) await stamp.delete();
    var got = 0;
    for (final MapEntry(:key, :value) in files.entries) {
      final f = File(p.join(dir.path, key));
      // докачка после обрыва: файл под своим именем появляется только после проверки хеша
      if (f.existsSync() && f.lengthSync() == value.bytes) {
        got += value.bytes;
        continue;
      }
      if (token?.cancelled ?? false) throw const AsrCancelled();
      await OfflineAsr.fetchFile('$_url$key', f, value.sha256, token: token, onBytes: (n) {
        got += n;
        progress?.call(math.min(got / bytes, 1));
      });
    }
    await stamp.writeAsString('kk-ksc2-v1', flush: true);
  }

  static Future<void> delete() async {
    final dir = await _dir();
    if (dir.existsSync()) await dir.delete(recursive: true);
  }

  /// Native decoding is CPU-heavy; all model creation/decoding/freeing happens
  /// in one worker isolate. Cancelling the screen never frees an active pointer.
  static Future<String> transcribe(String dir, Float32List samples) =>
      Isolate.run(() => _decode(dir, samples));

  static String _decode(String dir, Float32List samples) {
    if (samples.isEmpty) return '';
    so.initBindings();
    final r = so.OfflineRecognizer(so.OfflineRecognizerConfig(
      model: so.OfflineModelConfig(
        whisper: so.OfflineWhisperModelConfig(
          encoder: p.join(dir, 'encoder.int8.onnx'),
          decoder: p.join(dir, 'decoder.int8.onnx'),
          // Default tail padding (1000 frames). 3000 plus 0.5 s of leading silence only
          // masked the empty results fixed in the decoder (tool/prepare_kazakh_asr.py);
          // with that fix they cost accuracy: 140-file bench, docs/kazakh-asr.md.
          language: 'kk', task: 'transcribe',
        ),
        tokens: p.join(dir, 'tokens.txt'), numThreads: 2, modelType: 'whisper',
      ),
    ));
    try {
      final stream = r.createStream();
      try {
        // Kazakh uses many subword tokens. The default tokens/second budget
        // can cut a valid short phrase in the middle of its final word.
        stream.setOption(key: 'max_tokens_per_second', value: '30');
        stream.setOption(key: 'max_context_tokens', value: '440');
        stream.acceptWaveform(samples: samples, sampleRate: 16000);
        r.decode(stream);
        final text = r.getResult(stream).text.trim();
        if (!usableTranscript(text)) return '';
        return text;
      } finally {
        stream.free();
      }
    } finally {
      r.free();
    }
  }
}

/// Reject degenerate decoder loops instead of saving them as a task.
bool usableTranscript(String text) {
  final compact = text.toLowerCase().replaceAll(RegExp(r'\s+'), '');
  return compact.isNotEmpty && !RegExp(r'(.{1,24})\1{4,}', unicode: true).hasMatch(compact);
}

/// Conservative endpoint detection: 2 s pause, up to 25 s per phrase.
/// Silence alone must not be passed to Whisper (which can hallucinate text).
/// [isSpeech] is Silero VAD in the app; the energy threshold is the fallback
/// (and the tests): background noise above it kept recording until the 25 s cap.
class SpeechGate {
  SpeechGate([this.isSpeech]);
  final bool Function(Float32List)? isSpeech;
  int samples = 0, voiced = 0, trailing = 0;
  bool get hasSpeech => voiced >= 3200;
  // Silero already holds speech 0.5 s past the last voiced window: 1.5 + 0.5 = 2 s pause.
  bool get shouldFinish => (hasSpeech && trailing >= (isSpeech == null ? 32000 : 24000)) || samples >= 400000;
  bool get timedOut => !hasSpeech && samples >= 160000;

  void add(Float32List chunk) {
    if (chunk.isEmpty) return;
    samples += chunk.length;
    var power = 0.0;
    for (final v in chunk) { power += v * v; }
    if (isSpeech?.call(chunk) ?? math.sqrt(power / chunk.length) >= 0.008) {
      voiced += chunk.length;
      trailing = 0;
    } else {
      trailing += chunk.length;
    }
  }
}

/// Silero VAD (bundled silero_vad.onnx). Runs on the UI isolate: one 32 ms
/// window costs well under a millisecond. Also trims silence around the phrase.
class KazakhVad {
  KazakhVad(String dir) {
    so.initBindings();
    _vad = so.VoiceActivityDetector(
      config: so.VadModelConfig(
        sileroVad: so.SileroVadModelConfig(model: p.join(dir, 'silero_vad.onnx'), maxSpeechDuration: 25),
        debug: false,
      ),
      bufferSizeInSeconds: 30,
    );
  }
  so.VoiceActivityDetector? _vad;
  final _spans = <(int, int)>[];

  /// True while Silero is inside speech (it ends 0.5 s after the last voiced window).
  bool accept(Float32List chunk) {
    final vad = _vad;
    if (vad == null) return false;
    vad.acceptWaveform(chunk);
    _drain(vad);
    return vad.isDetected();
  }

  void _drain(so.VoiceActivityDetector vad) {
    while (!vad.isEmpty()) {
      final s = vad.front();
      _spans.add((s.start, s.start + s.samples.length));
      vad.pop();
    }
  }

  /// Only the detected speech, see [speechOnly]; the whole recording if none.
  Float32List trim(Float32List all) {
    final vad = _vad;
    if (vad != null) { vad.flush(); _drain(vad); }
    return speechOnly(all, _spans);
  }

  void free() { _vad?.free(); _vad = null; }
}

/// Speech spans plus 0.3 s each side. Long pauses inside the phrase are cut too:
/// after ~1.5 s of silence both Google and Whisper lost everything said before it.
Float32List speechOnly(Float32List all, List<(int, int)> spans) {
  if (spans.isEmpty) return all;
  const pad = 4800;
  final out = <double>[];
  var at = 0; // neighbouring margins must not repeat audio
  for (final (first, last) in spans) {
    final end = math.min(all.length, last + pad), start = math.min(math.max(at, first - pad), end);
    out.addAll(Float32List.sublistView(all, start, end));
    at = end;
  }
  return Float32List.fromList(out);
}

/// Системное распознавание готовой записи (GoogleAsr.kt): Android 13+, нужен интернет.
class GoogleAsr {
  static const _system = MethodChannel('dev.myplanner/system');

  static Future<bool> available() async {
    try {
      return await _system.invokeMethod<bool>('canRecognize') ?? false;
    } catch (_) {
      return false; // iOS: канала нет
    }
  }

  /// Все варианты фразы; не вышло — пусто: остаётся вариант локальной модели.
  static Future<List<String>> recognize(Float32List samples) async {
    final pcm = Int16List.fromList([for (final v in samples) (v * 32767).round().clamp(-32768, 32767)]);
    try {
      return await _system.invokeListMethod<String>('recognize', pcm.buffer.asUint8List()) ?? const [];
    } catch (_) {
      return const [];
    }
  }
}

/// Варианты двух распознавателей, первый — на экран. Обычно это Google: он знает и русские слова. Но в шуме он отдаёт
/// обрывок («ға» вместо целой фразы) — тогда первой идёт локальная модель.
List<String> mergeHeard(List<String> google, String kazakh) => [
      if (google.isNotEmpty && google.first.length * 2 >= kazakh.length) google.first,
      if (kazakh.isNotEmpty) kazakh,
      ...google,
    ];

class KazakhSession {
  /// [withGoogle] — ту же запись слушает и Google: ошибаются они по-разному, варианты обоих — в [heard].
  KazakhSession({this.withGoogle = false});
  final bool withGoogle;
  List<String> heard = const [];
  final _mic = AudioRecorder();
  KazakhVad? _vad;
  SpeechGate gate = SpeechGate(); // replaced by the Silero gate before audio starts
  final _chunks = <Float32List>[];
  StreamSubscription<Uint8List>? _sub;
  int? _odd;
  bool _closed = false, _ended = false;
  Future<String>? _result;
  Future<void>? _closing;
  Future<void>? _starting;
  late String _dir;

  Future<void> start({required void Function(double) onLevel, required void Function() onEnd,
      required void Function(String) onError}) => _starting = _start(onLevel, onEnd, onError);

  Future<void> _start(void Function(double) onLevel, void Function() onEnd, void Function(String) onError) async {
    if (!await _mic.hasPermission()) throw StateError('Нет доступа к микрофону');
    _dir = await KazakhAsr.prepare();
    if (_closed) return;
    try {
      _vad = KazakhVad(_dir);
    } catch (_) {
      _vad = null; // energy gate still works without Silero
    }
    gate = SpeechGate(_vad?.accept);
    final audio = await _mic.startStream(const RecordConfig(
      encoder: AudioEncoder.pcm16bits, sampleRate: 16000, numChannels: 1,
      androidConfig: AndroidRecordConfig(audioSource: AndroidAudioSource.voiceRecognition),
    ));
    if (_closed) { await _mic.stop(); return; }
    _sub = audio.listen((bytes) {
      if (_closed || _ended || bytes.isEmpty) return;
      final chunk = pcm16ToFloat(bytes, carry: _odd);
      _odd = bytes.length.isOdd ^ (_odd != null) ? bytes.last : null;
      if (chunk.isEmpty) return;
      _chunks.add(chunk);
      gate.add(chunk);
      onLevel(levelDb(chunk));
      if (gate.shouldFinish || gate.timedOut) {
        _ended = true;
        onEnd();
      }
    }, onError: (Object e) { if (!_closed) onError('Ошибка микрофона: $e'); });
  }

  Future<String> finish() => _result ??= _finish();

  Future<String> _finish() async {
    _ended = true;
    await _sub?.cancel();
    _sub = null;
    await _mic.stop();
    if (_closed || !gate.hasSpeech) return '';
    final all = Float32List(_chunks.fold<int>(0, (n, c) => n + c.length));
    var offset = 0;
    for (final c in _chunks) { all.setRange(offset, offset + c.length, c); offset += c.length; }
    _chunks.clear();
    final speech = _vad?.trim(all) ?? all;
    if (!withGoogle) return KazakhAsr.transcribe(_dir, speech);
    Object? failed;
    final local = KazakhAsr.transcribe(_dir, speech).catchError((Object e) {
      failed = e;
      return '';
    });
    final online = GoogleAsr.recognize(speech), kazakh = await local;
    // Локальный вариант уже есть — плохую сеть долго не ждём.
    final google = await online.timeout(const Duration(seconds: 3), onTimeout: () => const []);
    if (google.isEmpty && failed != null) throw failed!;
    heard = mergeHeard(google, kazakh);
    return heard.firstOrNull ?? '';
  }

  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    _closed = true;
    try { await _starting; } catch (_) {}
    await _sub?.cancel();
    _sub = null;
    // Wait for stop/decoding before disposing the recorder.
    try { await _result; } catch (_) {}
    try { await _mic.stop(); } catch (_) {}
    await _mic.dispose();
    _vad?.free();
    _chunks.clear();
  }
}
