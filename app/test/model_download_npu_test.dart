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

    List<ModelPart> parts({bool sizes = true}) => [
      ModelPart(
        url: Uri.parse('http://127.0.0.1:${server.port}/npu/model.onnx'),
        sha256Hex: onnxHash,
        target: () async => File('${folder.path}/model.onnx'),
        expectedBytes: sizes ? onnxBody.length : null,
      ),
      ModelPart(
        url: Uri.parse('http://127.0.0.1:${server.port}/npu/model.bin'),
        sha256Hex: binHash,
        target: () async => File('${folder.path}/model.bin'),
        expectedBytes: sizes ? binBody.length : null,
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

    // Finding 12.
    test('progress has one total from the start, so the bar never jumps back', () async {
      final progress = <ModelDownloadProgress>[];
      await ModelDownload.ensureFolder(
        parts: parts(),
        existing: () async => null,
        matches: matches,
        allowMobileData: true,
        onUnmeteredNetwork: () async => true,
        onProgress: progress.add,
      );
      final total = onnxBody.length + binBody.length;
      expect(progress.map((p) => p.totalBytes).toSet(), {total});
      for (var i = 1; i < progress.length; i++) {
        expect(progress[i].fraction!, greaterThanOrEqualTo(progress[i - 1].fraction!));
      }
      expect(progress.first.fraction, lessThan(0.01), reason: 'model.onnx alone is not 100%');
    });

    // Finding 6.
    test('Wi-Fi is checked again before model.bin', () async {
      var asks = 0;
      await expectLater(
        ModelDownload.ensureFolder(
          parts: parts(),
          existing: () async => null,
          matches: matches,
          allowMobileData: false,
          onUnmeteredNetwork: () async => ++asks == 1,
        ),
        throwsA(isA<ModelDownloadNeedsWifi>()),
      );
      expect(served, ['/npu/model.onnx'], reason: 'the 645 MB file never starts on mobile data');
    });

    // Finding 7.
    test('too little free space stops before any request', () async {
      await expectLater(
        ModelDownload.ensureFolder(
          parts: parts(),
          existing: () async => null,
          matches: matches,
          allowMobileData: true,
          onUnmeteredNetwork: () async => true,
          freeBytes: () async => ModelDownload.headroomBytes,
        ),
        throwsA(isA<ModelDownloadNoSpace>().having((e) => e.message, 'message', contains('MB free'))),
      );
      expect(served, isEmpty);
    });

    test('enough free space downloads', () async {
      final onnx = await ModelDownload.ensureFolder(
        parts: parts(),
        existing: () async => null,
        matches: matches,
        allowMobileData: true,
        onUnmeteredNetwork: () async => true,
        freeBytes: () async => ModelDownload.headroomBytes + onnxBody.length + binBody.length,
      );
      expect(onnx, isNotNull);
    });

    test('a file system error becomes a download error, not a raw exception', () async {
      // The model folder's place is taken by a file, so the folder cannot be made.
      dir.createSync(recursive: true);
      File(folder.path).writeAsStringSync('in the way');
      await expectLater(
        ModelDownload.fetch(url: parts()[0].url, sha256Hex: onnxHash, dest: File('${folder.path}/model.onnx')),
        throwsA(isA<ModelDownloadException>().having((e) => e.message, 'message', contains('Could not save'))),
      );
    });
  });

  // Finding 8.
  test('a hash cache of the wrong JSON shape is recomputed, not thrown', () async {
    final d = Directory.systemTemp.createTempSync('sha_cache_test');
    try {
      final f = File('${d.path}/model.bin')..writeAsBytesSync([1, 2, 3]);
      File('${f.path}.sha256.json').writeAsStringSync('null');
      expect(await ModelFiles.sha256Of(f.path), sha256.convert([1, 2, 3]).toString());
      File('${f.path}.sha256.json').writeAsStringSync('[1, 2]');
      expect(await ModelFiles.sha256Of(f.path), sha256.convert([1, 2, 3]).toString());
    } finally {
      d.deleteSync(recursive: true);
    }
  });

  // Recheck H1: a real ENOSPC. On Linux every write to /dev/full fails with
  // errno 28, so a .part that links there plays a full disk.
  group('a full disk while saving', () {
    late HttpServer server;
    late Directory dir;
    final body = Uint8List.fromList(List<int>.generate(3 << 20, (i) => i & 0xff));
    final hash = sha256.convert(body).toString();

    setUp(() async {
      dir = Directory.systemTemp.createTempSync('enospc_test');
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        req.response.contentLength = body.length;
        req.response.add(body);
        await req.response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
      dir.deleteSync(recursive: true);
    });

    test('ends with an out-of-space error and removes the part file, never hangs', () async {
      final dest = File('${dir.path}/model.bin');
      final part = Link('${dest.path}.part')..createSync('/dev/full');
      await expectLater(
        ModelDownload.fetch(
          url: Uri.parse('http://127.0.0.1:${server.port}/m'),
          sha256Hex: hash,
          dest: dest,
        ).timeout(const Duration(seconds: 20)),
        throwsA(isA<ModelDownloadException>().having((e) => e.message, 'message', contains('ran out of space'))),
      );
      expect(part.existsSync(), isFalse, reason: 'the part file goes, so the phone is not left full');
    }, skip: File('/dev/full').existsSync() ? false : 'needs /dev/full (Linux)');
  });

  // Recheck L8.
  group('byte math', () {
    test('a part file larger than the model counts as nothing left, never as negative', () {
      final d = Directory.systemTemp.createTempSync('clamp_test');
      try {
        final dest = File('${d.path}/model.bin');
        File('${dest.path}.part').writeAsBytesSync(List<int>.filled(500, 1));
        expect(ModelDownload.remainingBytes(dest, 300), 0);
        expect(ModelDownload.remainingBytes(dest, 800), 300);
        expect(ModelDownload.remainingBytes(File('${d.path}/none.bin'), 800), 800);
      } finally {
        d.deleteSync(recursive: true);
      }
    });

    test('progress never reads over 100%', () {
      expect(const ModelDownloadProgress(receivedBytes: 900, totalBytes: 600).fraction, 1.0);
    });

    test('the pinned sizes apply only to the pinned files', () {
      expect(ModelFiles.npuOnnxPinned, isTrue);
      expect(ModelFiles.npuBinPinned, isTrue);
    });
  });
}
