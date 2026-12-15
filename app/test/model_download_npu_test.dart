import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi/platform/model_download.dart';
import 'package:callsathi/platform/model_files.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

/// The NPU model's two-file download against a loopback server, so it runs
/// offline. No TestWidgetsFlutterBinding here: it would answer every HTTP
/// request with 400.
void main() {
  group('NPU folder download (loopback server)', () {
    final onnxBody = utf8.encode('EPContext ./model.bin');
    final binBody = Uint8List.fromList(List<int>.generate(200000, (i) => (i * 13 + 1) & 0xff));
    final onnxHash = sha256.convert(onnxBody).toString();
    final binHash = sha256.convert(binBody).toString();
    late HttpServer server;
    late Directory dir;
    late Directory folder;
    final served = <String>[];

    setUp(() async {
      served.clear();
      dir = Directory.systemTemp.createTempSync('npu_download_test');
      folder = Directory('${dir.path}/${ModelFiles.npuDirName}');
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        served.add(req.uri.path);
        final body = req.uri.path.endsWith('model.bin') ? binBody : onnxBody;
        req.response.contentLength = body.length;
        req.response.add(body);
        await req.response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
      dir.deleteSync(recursive: true);
    });

    List<ModelPart> parts() => [
      ModelPart(
        url: Uri.parse('http://127.0.0.1:${server.port}/npu/model.onnx'),
        sha256Hex: onnxHash,
        target: () async => File('${folder.path}/model.onnx'),
      ),
      ModelPart(
        url: Uri.parse('http://127.0.0.1:${server.port}/npu/model.bin'),
        sha256Hex: binHash,
        target: () async => File('${folder.path}/model.bin'),
      ),
    ];

    Future<bool> matches(File f, String hex) async =>
        f.existsSync() && sha256.convert(f.readAsBytesSync()).toString() == hex;

    test('both files land in one folder under their own names, each hash-checked', () async {
      final progress = <ModelDownloadProgress>[];
      final onnx = await ModelDownload.ensureFolder(
        parts: parts(),
        existing: () async => null,
        matches: matches,
        allowMobileData: false,
        onUnmeteredNetwork: () async => true,
        onProgress: progress.add,
      );
      expect(onnx!.path, '${folder.path}/model.onnx');
      expect(File('${folder.path}/model.onnx').readAsBytesSync(), onnxBody);
      expect(File('${folder.path}/model.bin').readAsBytesSync(), binBody);
      expect(served, ['/npu/model.onnx', '/npu/model.bin']);
      expect(progress.last.receivedBytes, onnxBody.length + binBody.length);
      expect(progress.last.totalBytes, onnxBody.length + binBody.length);
      for (var i = 1; i < progress.length; i++) {
        expect(progress[i].receivedBytes, greaterThanOrEqualTo(progress[i - 1].receivedBytes), reason: 'no jump back');
      }
    });

    test('off Wi-Fi it waits and sends no request', () async {
      await expectLater(
        ModelDownload.ensureFolder(
          parts: parts(),
          existing: () async => null,
          matches: matches,
          allowMobileData: false,
          onUnmeteredNetwork: () async => false,
        ),
        throwsA(isA<ModelDownloadNeedsWifi>()),
      );
      expect(served, isEmpty);
    });

    test('a part already on the phone is not fetched again', () async {
      folder.createSync(recursive: true);
      File('${folder.path}/model.bin').writeAsBytesSync(binBody);
      await ModelDownload.ensureFolder(
        parts: parts(),
        existing: () async => null,
        matches: matches,
        allowMobileData: true,
        onUnmeteredNetwork: () async => false,
      );
      expect(served, ['/npu/model.onnx']);
    });

    test('a wrong model.bin fails its SHA-256 check and is not kept', () async {
      final bad = parts();
      bad[1] = ModelPart(url: bad[1].url, sha256Hex: '0' * 64, target: bad[1].target);
      await expectLater(
        ModelDownload.ensureFolder(
          parts: bad,
          existing: () async => null,
          matches: matches,
          allowMobileData: true,
          onUnmeteredNetwork: () async => true,
        ),
        throwsA(isA<ModelDownloadException>()),
      );
      expect(File('${folder.path}/model.bin').existsSync(), isFalse);
    });
  });
}
