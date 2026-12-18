/// [ResearchSearchClient] over the Worker's `POST /research/search`, with
/// dart:io HttpClient and the same proxy configuration as the other cloud
/// calls: CLOUD_BASE_URL for the origin and the app token (the
/// FIREWORKS_API_KEY define, which public builds set to the app token) as a
/// Bearer credential. Never logs the query, the body or the token.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../data/api_keys.dart';
import 'contract.dart';

class WorkerResearchClient implements ResearchSearchClient {
  WorkerResearchClient({required this.baseUrl, required this.token, HttpClient Function()? client, this.timeout = cutoff})
    : _client = client ?? (() => HttpClient()..connectionTimeout = const Duration(seconds: 10));

  /// From the build's dart defines, like CloudClients.
  factory WorkerResearchClient.fromConfig() => WorkerResearchClient(
    baseUrl: const String.fromEnvironment('CLOUD_BASE_URL').replaceFirst(RegExp(r'/+$'), ''),
    token: ApiKeys.fireworks,
  );

  /// The design's cut-off for one search.
  static const cutoff = Duration(seconds: 20);
  static const maxResponseBytes = 256 * 1024;

  final String baseUrl;
  final String token;
  final Duration timeout;
  final HttpClient Function() _client;

  /// Only the Worker can search; provider URLs never take this route.
  bool get configured => baseUrl.isNotEmpty && token.isNotEmpty;

  @override
  Future<ResearchResponse> search(ResearchQuery query, String publicText) async {
    if (!configured) throw const ResearchException(ResearchFailure.disabled);
    final http = _client();
    try {
      return await _send(http, query, publicText).timeout(timeout);
    } on ResearchException {
      rethrow;
    } on TimeoutException {
      throw const ResearchException(ResearchFailure.offline);
    } on SocketException {
      throw const ResearchException(ResearchFailure.offline);
    } on HttpException {
      throw const ResearchException(ResearchFailure.offline);
    } on HandshakeException {
      throw const ResearchException(ResearchFailure.offline);
    } on FormatException {
      throw const ResearchException(ResearchFailure.busy);
    } finally {
      http.close(force: true);
    }
  }

  Future<ResearchResponse> _send(HttpClient http, ResearchQuery query, String publicText) async {
    final request = await http.postUrl(Uri.parse('$baseUrl/research/search'));
    request.followRedirects = false;
    request.headers
      ..set(HttpHeaders.authorizationHeader, 'Bearer $token')
      ..contentType = ContentType.json;
    request.add(utf8.encode(jsonEncode({...query.toJson(), 'query': publicText})));
    final response = await request.close();
    final body = await _readBounded(response);
    return interpret(response.statusCode, response.headers.value(HttpHeaders.retryAfterHeader), body);
  }

  static Future<String> _readBounded(HttpClientResponse response) async {
    final bytes = <int>[];
    await for (final chunk in response) {
      bytes.addAll(chunk);
      if (bytes.length > maxResponseBytes) throw const FormatException('research response too large');
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  /// Maps one Worker answer to a response or a [ResearchException].
  static ResearchResponse interpret(int status, String? retryAfter, String body) {
    Map<String, dynamic>? json;
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) json = decoded.cast<String, dynamic>();
    } on FormatException {
      json = null;
    }
    final code = json?['code'] as String?;
    final error = (json?['error'] as String? ?? '').toLowerCase();
    final wait = _retryAfter(retryAfter);

    if (status == 200) {
      if (json == null) throw const FormatException('research response');
      return ResearchResponse.parse(json);
    }
    if (status == 401 || status == 403) throw const ResearchException(ResearchFailure.auth);
    if (status == 429) {
      if (code == 'quota' || error.contains('daily limit')) throw const ResearchException(ResearchFailure.quota);
      throw ResearchException(ResearchFailure.busy, retryAfter: wait);
    }
    if (code == 'disabled' || status == 404) throw const ResearchException(ResearchFailure.disabled);
    if (status == 400 || status == 413 || status == 422) throw const ResearchException(ResearchFailure.refused);
    if (status >= 500) throw ResearchException(ResearchFailure.busy, retryAfter: wait);
    throw const ResearchException(ResearchFailure.refused);
  }

  static Duration? _retryAfter(String? v) {
    final s = int.tryParse(v?.trim() ?? '');
    if (s == null || s < 0) return null;
    return Duration(seconds: s.clamp(0, 3600));
  }
}
