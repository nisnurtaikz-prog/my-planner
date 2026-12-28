import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:my_planner/services/offline_asr.dart';

void main() {
  test('fetchFile: верный хеш — файл на месте, неверный — ни файла, ни .part', () async {
    final body = List<int>.generate(300000, (i) => i % 251);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((r) => r.response
      ..add(body)
      ..close());
    final dir = await Directory.systemTemp.createTemp('fetch');
    final url = 'http://127.0.0.1:${server.port}/m';
    final sha = (await Sha256().hash(body)).bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    try {
      var got = 0;
      final ok = File('${dir.path}/ok.bin');
      await OfflineAsr.fetchFile(url, ok, sha, onBytes: (n) => got += n);
      expect(await ok.readAsBytes(), body);
      expect(got, body.length);

      final bad = File('${dir.path}/bad.bin');
      await expectLater(OfflineAsr.fetchFile(url, bad, '0' * 64), throwsA(isA<AsrError>()));
      expect(bad.existsSync(), isFalse);
      expect(File('${bad.path}.part').existsSync(), isFalse);
    } finally {
      await server.close(force: true);
      await dir.delete(recursive: true);
    }
  });
}
