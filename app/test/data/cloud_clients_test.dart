import 'package:callsathi/data/cloud_clients.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // CI runs this once with the default hosts and again with the HTTPS Worker.
  const configured = String.fromEnvironment('CLOUD_BASE_URL');
  final origin = configured.isEmpty ? null : Uri.parse(configured).origin;

  test('chat, direct and off-thread embeddings use the same inference endpoint', () {
    final client = CloudClients.fireworks();
    addTearDown(client.close);
    final embeddings = CloudClients.embeddings(client);
    final spawned = embeddings.spawn();
    addTearDown(spawned.close);

    expect(CloudClients.usesCustomBase, configured.isNotEmpty);
    expect(client.baseUrl, '${origin ?? 'https://api.fireworks.ai'}/inference/v1');
    expect(embeddings.direct, same(client));
    expect(spawned.baseUrl, client.baseUrl);
  });

  test('batch, voice Ask and realtime use the Sarvam origin with matching TLS', () {
    final batch = CloudClients.sarvamBatch();
    final voice = CloudClients.sarvamTranslate();
    final realtime = CloudClients.sarvamRealtime(clock: const SystemClock());
    addTearDown(batch.close);
    addTearDown(voice.close);
    addTearDown(realtime.dispose);

    final base = Uri.parse(origin ?? 'https://api.sarvam.ai');
    expect(batch.baseUrl, base.origin);
    expect(voice.baseUrl, base.origin);
    final uri = realtime.buildUri(languageCode: 'hi-IN', keyterms: ['test term']);
    expect(uri.scheme, base.scheme == 'https' ? 'wss' : 'ws');
    expect(uri.authority, base.authority);
    expect(uri.path, '/speech-to-text-realtime/ws');
    expect(uri.queryParameters['keyterms'], '["test term"]');
  });

  test('only the Worker has a backup for speech-to-text', () {
    final backup = CloudClients.sttBackup();
    addTearDown(() => backup?.close());
    expect(backup?.baseUrl, origin);
  });
}
