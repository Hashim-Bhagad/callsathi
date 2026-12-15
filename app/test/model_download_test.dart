import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi/platform/model_download.dart';
import 'package:callsathi/platform/model_files.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

/// First-run model download (SPEC "Delivery", FINAL_PLAN 8 "Delivery"),
/// against a loopback server, so it runs offline.
void main() {
  final body = Uint8List.fromList(List<int>.generate(300000, (i) => (i * 31 + 7) & 0xff));
  final hash = sha256.convert(body).toString();
  late HttpServer server;
  late Directory dir;
  late File dest;
  final ranges = <String?>[];
  var honourRange = true;
  int? cutAt;

  setUp(() async {
    ranges.clear();
    honourRange = true;
    cutAt = null;
    dir = Directory.systemTemp.createTempSync('model_download_test');
    dest = File('${dir.path}/xlsr-aasist-indic-v0.1-int8.onnx');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final range = req.headers.value(HttpHeaders.rangeHeader);
      ranges.add(range);
      final res = req.response;
      var from = 0;
      if (range != null && honourRange) {
        from = int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
        if (from >= body.length) {
          res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          await res.close();
          return;
        }
        res.statusCode = HttpStatus.partialContent;
        res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $from-${body.length - 1}/${body.length}');
      }
      res.contentLength = body.length - from;
      if (cutAt != null) {
        // Send the headers and part of the file, then drop the connection.
        final socket = await res.detachSocket();
        socket.add(body.sublist(from, cutAt));
        await socket.flush();
        socket.destroy();
        return;
      }
      res.add(body.sublist(from));
      await res.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    dir.deleteSync(recursive: true);
  });

  Uri url() => Uri.parse('http://127.0.0.1:${server.port}/xlsr.onnx');

  test('downloads, checks SHA-256, moves the file in place and reports progress', () async {
    final progress = <ModelDownloadProgress>[];
    final file = await ModelDownload.fetch(url: url(), sha256Hex: hash, dest: dest, onProgress: progress.add);
    expect(file.path, dest.path);
    expect(dest.readAsBytesSync(), body);
    expect(File('${dest.path}.part').existsSync(), isFalse);
    expect(File('${dest.path}.sha256.json').readAsStringSync(), contains(hash), reason: 'no second hash on load');
    expect(progress.first.receivedBytes, 0);
    expect(progress.last.receivedBytes, body.length);
    expect(progress.last.fraction, 1.0);
    expect(progress.length, lessThanOrEqualTo(102), reason: 'about every 1%');
    expect(ranges, [null]);
  });

  test('resumes from the part file with a Range request', () async {
    File('${dest.path}.part').writeAsBytesSync(body.sublist(0, 120000));
    final progress = <ModelDownloadProgress>[];
    await ModelDownload.fetch(url: url(), sha256Hex: hash, dest: dest, onProgress: progress.add);
    expect(ranges, ['bytes=120000-']);
    expect(progress.first.receivedBytes, 120000);
    expect(progress.first.totalBytes, body.length);
    expect(dest.readAsBytesSync(), body);
  });

  test('a dropped connection keeps the part file, and the next try finishes it', () async {
    cutAt = 100000;
    await expectLater(
      ModelDownload.fetch(url: url(), sha256Hex: hash, dest: dest),
      throwsA(isA<ModelDownloadException>()),
    );
    expect(dest.existsSync(), isFalse);
    final part = File('${dest.path}.part');
    expect(part.existsSync(), isTrue);
    expect(part.lengthSync(), greaterThan(0));
    final kept = part.lengthSync();
    cutAt = null;
    await ModelDownload.fetch(url: url(), sha256Hex: hash, dest: dest);
    expect(ranges.last, 'bytes=$kept-');
    expect(dest.readAsBytesSync(), body);
  });

  test('a server that ignores Range starts over', () async {
    honourRange = false;
    File('${dest.path}.part').writeAsBytesSync(List<int>.filled(5000, 1));
    await ModelDownload.fetch(url: url(), sha256Hex: hash, dest: dest);
    expect(dest.readAsBytesSync(), body);
  });

  test('a complete part file (416) is checked and used', () async {
    File('${dest.path}.part').writeAsBytesSync(body);
    await ModelDownload.fetch(url: url(), sha256Hex: hash, dest: dest);
    expect(dest.readAsBytesSync(), body);
  });

  test('a wrong hash deletes the part file and never installs the model', () async {
    final wrong = 'a' * 64;
    await expectLater(
      ModelDownload.fetch(url: url(), sha256Hex: wrong, dest: dest),
      throwsA(isA<ModelDownloadException>().having((e) => e.message, 'message', contains('SHA-256'))),
    );
    expect(dest.existsSync(), isFalse);
    expect(File('${dest.path}.part').existsSync(), isFalse);
  });

  test('no download without a pinned hash and an https URL', () async {
    await expectLater(
      ModelDownload.fetch(url: url(), sha256Hex: '', dest: dest),
      throwsA(isA<ModelDownloadException>()),
    );
    expect(ranges, isEmpty);
    expect(ModelDownload.isConfigured('', hash), isFalse);
    expect(ModelDownload.isConfigured('http://example.com/x.onnx', hash), isFalse);
    expect(ModelDownload.isConfigured('https://huggingface.co/x/resolve/main/x.onnx', ''), isFalse);
    expect(ModelDownload.isConfigured('https://huggingface.co/x/resolve/main/x.onnx', hash), isTrue);
    // Builds pin the int8 file on Hugging Face to a commit (never a branch,
    // so the file cannot change under the app) and to its SHA-256.
    expect(ModelDownload.configured, isTrue);
    expect(
      ModelDownload.xlsrUrl,
      matches(RegExp(r'^https://huggingface\.co/[^/]+/[^/]+/resolve/[0-9a-f]{40}/xlsr-aasist-indic-v0\.1-int8\.onnx$')),
    );
    expect(ModelFiles.expectedXlsrSha256, 'b2bc16f41eee06a4a345bdd549d6ec85f3945695f28660447181668ba2511f65');
  });

  group('Wi-Fi rule (the file is ${ModelDownload.xlsrMegabytes} MB)', () {
    Future<File?> ensure({required bool wifi, bool allowMobileData = false, File? existing}) =>
        ModelDownload.ensureFile(
          url: url(),
          sha256Hex: hash,
          existing: () async => existing,
          target: () async => dest,
          allowMobileData: allowMobileData,
          onUnmeteredNetwork: () async => wifi,
        );

    test('off Wi-Fi it waits and sends no request', () async {
      await expectLater(ensure(wifi: false), throwsA(isA<ModelDownloadNeedsWifi>()));
      expect(ranges, isEmpty);
      expect(dest.existsSync(), isFalse);
    });

    test('on Wi-Fi it downloads', () async {
      final file = await ensure(wifi: true);
      expect(file!.readAsBytesSync(), body);
    });

    test('off Wi-Fi it downloads once the User allows mobile data', () async {
      final file = await ensure(wifi: false, allowMobileData: true);
      expect(file!.readAsBytesSync(), body);
    });

    test('a model already on the phone needs no network at all', () async {
      final have = File('${dir.path}/have.onnx')..writeAsBytesSync([1]);
      var asked = false;
      final file = await ModelDownload.ensureFile(
        url: url(),
        sha256Hex: hash,
        existing: () async => have,
        target: () async => dest,
        allowMobileData: false,
        onUnmeteredNetwork: () async => asked = true,
      );
      expect(file, isNull);
      expect(asked, isFalse);
      expect(ranges, isEmpty);
    });
  });
}
