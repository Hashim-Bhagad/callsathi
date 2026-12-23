/// [ResearchSearchClient] over the Worker's `POST /research/search`, with
/// dart:io HttpClient and the same proxy configuration as the other cloud
/// calls: CLOUD_BASE_URL for the origin and the app token (the
/// FIREWORKS_API_KEY define, which public builds set to the app token) as a
/// Bearer credential. The body is core's [ResearchRequest.toJson]; answers go
/// through [ResearchSearchResponse.decode] and [ResearchFailure.fromHttp].
/// Never logs the query, the body or the token.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../data/api_keys.dart';
import 'contract.dart';

class WorkerResearchClient implements ResearchSearchClient {
  WorkerResearchClient({
    required this.baseUrl,
    required this.token,
    HttpClient Function()? client,
    this.timeout = cutoff,
  }) : _client = client ?? (() => HttpClient()..connectionTimeout = const Duration(seconds: 10));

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
  Future<ResearchSearchResponse> search(ResearchRequest request) async {
    if (!configured) throw const ResearchException(ResearchProblem.disabled);
    final http = _client();
    try {
      return await _send(http, request).timeout(timeout);
    } on ResearchException {
      rethrow;
    } on TimeoutException {
      throw const ResearchException(ResearchProblem.offline);
    } on SocketException {
      throw const ResearchException(ResearchProblem.offline);
    } on HttpException {
      throw const ResearchException(ResearchProblem.offline);
    } on HandshakeException {
      throw const ResearchException(ResearchProblem.offline);
    } finally {
      http.close(force: true);
    }
  }

  Future<ResearchSearchResponse> _send(HttpClient http, ResearchRequest request) async {
    final req = await http.postUrl(Uri.parse('$baseUrl/research/search'));
    req.followRedirects = false;
    req.headers
      ..set(HttpHeaders.authorizationHeader, 'Bearer $token')
      ..contentType = ContentType.json;
    req.add(utf8.encode(jsonEncode(request.toJson())));
    final response = await req.close();
    final body = await _readBounded(response);
    return interpret(response.statusCode, response.headers.value(HttpHeaders.retryAfterHeader), body);
  }

  static Future<String> _readBounded(HttpClientResponse response) async {
    final bytes = <int>[];
    await for (final chunk in response) {
      bytes.addAll(chunk);
      if (bytes.length > maxResponseBytes) throw const ResearchException(ResearchProblem.badAnswer);
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  /// One Worker answer: core decodes a 200 and reads every other status.
  static ResearchSearchResponse interpret(int status, String? retryAfter, String body) {
    if (status == 200) {
      try {
        return ResearchSearchResponse.decode(body);
      } on Object {
        throw const ResearchException(ResearchProblem.badAnswer);
      }
    }
    final failure = ResearchFailure.fromHttp(status, body, retryAfter: retryAfter);
    final wait = failure.retryAfter;
    throw ResearchException(
      ResearchProblem.fromFailure(failure, status: status),
      retryAfter: wait == null || wait.isNegative
          ? null
          : (wait > const Duration(hours: 1) ? const Duration(hours: 1) : wait),
    );
  }
}
