// Device-only probe: reads public test WAVs from the app's external files
// directory, never opens or modifies planner.db. Build with --target this file.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as so;
import 'package:my_planner/services/kazakh_asr.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MaterialApp(home: Scaffold(body: Center(child: Text('Проверка казахской модели…')))));
  final results = <Map<String, Object>>[];
  try {
    final dir = await KazakhAsr.prepare();
    so.initBindings();
    final root = Directory('${(await getExternalStorageDirectory())!.path}/asr-test');
    final files = root.listSync().whereType<File>().where((f) => f.path.endsWith('.wav')).toList()..sort((a, b) => a.path.compareTo(b.path));
    for (final file in files) {
      final wave = so.readWave(file.path);
      if (wave.sampleRate != 16000) throw StateError('Expected 16 kHz: ${file.path}');
      final clock = Stopwatch()..start();
      // Как в приложении (KazakhSession): Silero по кускам записи, затем речь ±0.3 с — бенч меряет то, что услышит пользователь.
      final vad = KazakhVad(dir);
      for (var k = 0; k < wave.samples.length; k += 1600) {
        vad.accept(Float32List.sublistView(wave.samples, k, math.min(k + 1600, wave.samples.length)));
      }
      final speech = vad.trim(wave.samples);
      vad.free();
      final text = await KazakhAsr.transcribe(dir, speech);
      final result = <String, Object>{'file': file.uri.pathSegments.last, 'text': text,
        'audioSeconds': wave.samples.length / 16000, 'speechSeconds': speech.length / 16000,        'elapsedMs': clock.elapsedMilliseconds};
      results.add(result);
      // ignore: avoid_print
      print('KAZAKH_ASR_PROBE ${jsonEncode(result)}');
    }
    await File('${root.path}/results.json').writeAsString(jsonEncode(results));
    runApp(MaterialApp(home: Scaffold(body: SafeArea(child: SingleChildScrollView(child: Text(const JsonEncoder.withIndent('  ').convert(results)))))));
  } catch (e, st) {
    // ignore: avoid_print
    print('KAZAKH_ASR_PROBE_ERROR $e\n$st');
    runApp(MaterialApp(home: Scaffold(body: Center(child: Text('$e')))));
  }
}
