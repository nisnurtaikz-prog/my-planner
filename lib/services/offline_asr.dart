import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:archive/archive.dart' show BZip2Decoder, TarDecoder;
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as so;

/// Локальная модель распознавания (wiki: golosovoy-vvod → «Офлайн-распознавание»).
class AsrModel {
  const AsrModel({required this.id, required this.language, required this.name, required this.url, required this.sha256, required this.bytes});
  final String id; // значение настройки voiceEngine
  final String language;
  final String name; // техническое имя (папка в архиве)
  final String url;
  final String sha256;
  final int bytes;
}

/// shortcut: пока только русская модель; остальные языки из wiki — тем же способом, когда понадобятся.
const asrModels = [
  AsrModel(
    id: 'ru',
    language: 'Русский',
    name: 'sherpa-onnx-streaming-zipformer-small-ru-vosk-int8-2025-08-16', // Vosk, Apache-2.0
    url: 'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/'
        'sherpa-onnx-streaming-zipformer-small-ru-vosk-int8-2025-08-16.tar.bz2',
    sha256: '6ba68a01ff3c5445aaf2d61e9b97b026f1149dcc9049d11af3f44f55176341d8',
    bytes: 24110855,
  ),
];

AsrModel? asrModel(String id) => asrModels.where((m) => m.id == id).firstOrNull;

const _files = ['encoder.int8.onnx', 'decoder.onnx', 'joiner.int8.onnx', 'tokens.txt'];

/// Скачивание, хранение и распознавание. Модели — в каталоге поддержки приложения (удаляются вместе с данными).
class OfflineAsr {
  OfflineAsr._();

  static Future<Directory> _root() async => Directory(p.join((await getApplicationSupportDirectory()).path, 'asr'));
  static Future<Directory> dirOf(AsrModel m) async => Directory(p.join((await _root()).path, m.id));

  static Future<bool> isReady(AsrModel m) async {
    final d = await dirOf(m);
    for (final f in _files) {
      if (!File(p.join(d.path, f)).existsSync()) return false;
    }
    return true;
  }

  /// Сколько места занимают скачанные модели.
  static Future<int> usedBytes() async {
    final r = await _root();
    if (!r.existsSync()) return 0;
    var n = 0;
    await for (final e in r.list(recursive: true)) {
      if (e is File) n += await e.length();
    }
    return n;
  }

  static const _system = MethodChannel('dev.myplanner/system');

  /// Свободное место на устройстве и лимитная (мобильная) ли сеть; null — не Android или канал недоступен.
  static Future<({int free, bool metered})?> storage() async {
    if (!Platform.isAndroid) return null;
    try {
      final m = await _system.invokeMapMethod<String, Object?>('storage');
      return (free: (m?['free'] as num?)?.toInt() ?? 0, metered: m?['metered'] == true);
    } catch (_) {
      return null;
    }
  }

  /// Сколько места нужно на загрузку: архив (.part) и распакованная модель рядом — с запасом.
  static int needBytes(AsrModel m) => m.bytes * 3;

  /// Скачать и распаковать. [progress] — 0..1. Отмена — [token].cancel(). Ошибки — [AsrError] с текстом для человека.
  static Future<void> download(AsrModel m, {void Function(double)? progress, CancelToken? token}) async {
    final root = await _root();
    await root.create(recursive: true);
    final tmp = File(p.join(root.path, '${m.id}.part'));
    final client = http.Client();
    token?._onCancel = client.close;
    try {
      final res = await client.send(http.Request('GET', Uri.parse(m.url)));
      if (res.statusCode != 200) throw AsrError('Сервер ответил ${res.statusCode}');
      final total = res.contentLength ?? m.bytes;
      final sink = tmp.openWrite();
      var got = 0;
      try {
        await for (final chunk in res.stream) {
          sink.add(chunk);
          got += chunk.length;
          progress?.call(math.min(got / total, 1));
        }
      } finally {
        await sink.close();
      }
      final bytes = await tmp.readAsBytes();
      final hash = await Sha256().hash(bytes);
      final hex = hash.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      if (hex != m.sha256) throw AsrError('Файл модели повреждён');
      final dir = await dirOf(m);
      final staging = Directory('${dir.path}.new');
      if (staging.existsSync()) await staging.delete(recursive: true);
      await _extractIn(bytes, staging.path);
      // атомарная замена: полуготовая модель никогда не выглядит готовой
      if (dir.existsSync()) await dir.delete(recursive: true);
      await staging.rename(dir.path);
    } on SocketException {
      throw AsrError('Нет сети');
    } on http.ClientException {
      if (token?.cancelled ?? false) throw const AsrCancelled();
      throw AsrError('Нет сети');
    } on FileSystemException catch (e) {
      throw AsrError(e.osError?.errorCode == 28 ? 'Недостаточно места' : 'Не удалось сохранить: ${e.message}');
    } finally {
      client.close();
      if (tmp.existsSync()) await tmp.delete();
    }
  }

  /// Скачать один файл в [out] с проверкой SHA-256 на лету (без чтения в память); [onBytes] — пришедшие байты.
  /// Пишет во временный файл и переименовывает: недокачанный файл никогда не лежит под своим именем.
  static Future<void> fetchFile(String url, File out, String sha256, {void Function(int)? onBytes, CancelToken? token}) async {
    final tmp = File('${out.path}.part');
    final client = http.Client();
    token?._onCancel = client.close;
    try {
      final res = await client.send(http.Request('GET', Uri.parse(url)));
      if (res.statusCode != 200) throw AsrError('Сервер ответил ${res.statusCode}');
      final hash = Sha256().newHashSink();
      final sink = tmp.openWrite();
      try {
        await for (final chunk in res.stream) {
          sink.add(chunk);
          hash.add(chunk);
          onBytes?.call(chunk.length);
        }
      } finally {
        await sink.close();
      }
      hash.close();
      final hex = (await hash.hash()).bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      if (hex != sha256) throw AsrError('Файл модели повреждён');
      if (out.existsSync()) await out.delete();
      await tmp.rename(out.path);
    } on SocketException {
      throw AsrError('Нет сети');
    } on http.ClientException {
      if (token?.cancelled ?? false) throw const AsrCancelled();
      throw AsrError('Нет сети');
    } on FileSystemException catch (e) {
      throw AsrError(e.osError?.errorCode == 28 ? 'Недостаточно места' : 'Не удалось сохранить: ${e.message}');
    } finally {
      client.close();
      if (tmp.existsSync()) await tmp.delete();
    }
  }

  // Отдельная функция: замыкание для Isolate.run захватывает только свои аргументы.
  static Future<void> _extractIn(Uint8List bz2, String out) => Isolate.run(() => _extract(bz2, out));

  static void _extract(Uint8List bz2, String out) {
    final tar = TarDecoder().decodeBytes(BZip2Decoder().decodeBytes(bz2));
    Directory(out).createSync(recursive: true);
    for (final f in tar.files) {
      final name = p.basename(f.name);
      if (f.isFile && _files.contains(name)) File(p.join(out, name)).writeAsBytesSync(f.content);
    }
    for (final f in _files) {
      if (!File(p.join(out, f)).existsSync()) throw AsrError('В архиве нет $f');
    }
  }

  static Future<void> delete(AsrModel m) async {
    if (_loaded?.$1 == m.id) {
      _loaded!.$2.free();
      _loaded = null;
    }
    final d = await dirOf(m);
    if (d.existsSync()) await d.delete(recursive: true);
  }

  static Future<void> deleteAll() async {
    for (final m in asrModels) {
      await delete(m);
    }
  }

  static bool _bound = false;
  static (String, so.OnlineRecognizer)? _loaded;

  /// Распознаватель держим между сессиями: загрузка модели занимает ~секунду («Загружаю локальную модель»).
  static Future<so.OnlineRecognizer> recognizer(AsrModel m) async {
    if (_loaded?.$1 == m.id) return _loaded!.$2;
    _loaded?.$2.free();
    _loaded = null;
    if (!_bound) {
      so.initBindings();
      _bound = true;
    }
    final d = (await dirOf(m)).path;
    final r = so.OnlineRecognizer(so.OnlineRecognizerConfig(
      model: so.OnlineModelConfig(
        transducer: so.OnlineTransducerModelConfig(
          encoder: p.join(d, 'encoder.int8.onnx'),
          decoder: p.join(d, 'decoder.onnx'),
          joiner: p.join(d, 'joiner.int8.onnx'),
        ),
        tokens: p.join(d, 'tokens.txt'),
        numThreads: 2,
        debug: false,
      ),
      // конец фразы: 1,2 с тишины после речи; 8 с без речи отсекает экран голоса
      rule2MinTrailingSilence: 1.2,
    ));
    _loaded = (m.id, r);
    return r;
  }
}

class AsrError implements Exception {
  AsrError(this.message);
  final String message;
  @override
  String toString() => message;
}

class AsrCancelled implements Exception {
  const AsrCancelled();
}

class CancelToken {
  bool cancelled = false;
  void Function()? _onCancel;
  void cancel() {
    cancelled = true;
    _onCancel?.call();
  }
}

/// Одна сессия диктовки: микрофон 16 кГц → модель. Текст и уровень звука — колбэками.
class OfflineSession {
  OfflineSession(this._r);
  final so.OnlineRecognizer _r;
  final _mic = AudioRecorder();
  late final so.OnlineStream _s = _r.createStream();
  StreamSubscription<Uint8List>? _sub;
  int? _odd; // нечётный байт с прошлого куска

  Future<bool> hasPermission() => _mic.hasPermission();

  /// [onText] — текущая гипотеза; [onEnd] — модель услышала конец фразы; [onLevel] — уровень в дБ (≈ −2..10, как у системы).
  Future<void> start({required void Function(String) onText, required void Function() onEnd, void Function(double)? onLevel}) async {
    final audio = await _mic.startStream(const RecordConfig(
      encoder: AudioEncoder.pcm16bits,
      sampleRate: 16000,
      numChannels: 1,
      // источник Android, настроенный под распознавание речи (без обработки под звонки)
      androidConfig: AndroidRecordConfig(audioSource: AndroidAudioSource.voiceRecognition),
    ));
    var last = '';
    _sub = audio.listen((bytes) {
      if (bytes.isEmpty) return;
      final samples = pcm16ToFloat(bytes, carry: _odd);
      _odd = bytes.length.isOdd ^ (_odd != null) ? bytes.last : null;
      if (samples.isEmpty) return;
      onLevel?.call(levelDb(samples));
      _s.acceptWaveform(samples: samples, sampleRate: 16000);
      while (_r.isReady(_s)) {
        _r.decode(_s);
      }
      final text = _r.getResult(_s).text.trim();
      if (text != last) onText(last = text);
      if (_r.isEndpoint(_s)) {
        if (isPhrase(text)) {
          onEnd();
        } else {
          // тишина или шум («а», «и») — не фраза, слушаем дальше
          _r.reset(_s);
          if (last.isNotEmpty) onText(last = '');
        }
      }
    });
  }

  /// Остановить микрофон и дораспознать уже записанное (отпустили «＋»): итоговый текст.
  Future<String> finish() async {
    await _sub?.cancel();
    _sub = null;
    try {
      await _mic.stop();
    } catch (_) {}
    _s.inputFinished();
    while (_r.isReady(_s)) {
      _r.decode(_s);
    }
    return _r.getResult(_s).text.trim();
  }

  Future<void> close() async {
    await _sub?.cancel();
    _sub = null;
    try {
      await _mic.stop();
    } catch (_) {}
    await _mic.dispose();
    _s.free();
  }
}

/// Достаточно ли текста, чтобы считать его фразой: модель превращает шум комнаты в «а», «и», «э».
@visibleForTesting
bool isPhrase(String text) => text.replaceAll(RegExp(r'[^\p{L}]', unicode: true), '').length >= 3;

/// PCM 16 бит LE → [-1, 1]. [carry] — младший байт, оставшийся от прошлого куска.
Float32List pcm16ToFloat(Uint8List bytes, {int? carry}) {
  final src = carry == null ? bytes : (Uint8List(bytes.length + 1)..[0] = carry..setRange(1, bytes.length + 1, bytes));
  final n = src.length ~/ 2;
  final bd = ByteData.sublistView(src);
  final out = Float32List(n);
  for (var i = 0; i < n; i++) {
    out[i] = bd.getInt16(i * 2, Endian.little) / 32768;
  }
  return out;
}

/// Громкость куска в «дБ» той же шкалы, что у системного распознавания (тишина ≈ −2, крик ≈ 10).
double levelDb(Float32List s) {
  var sum = 0.0;
  for (final v in s) {
    sum += v * v;
  }
  final rms = math.sqrt(sum / s.length);
  final db = 20 * math.log(math.max(rms, 1e-5)) / math.ln10; // −100..0
  return ((db + 60) / 4).clamp(-2, 10).toDouble(); // −68 дБ → −2, −20 дБ → 10
}
