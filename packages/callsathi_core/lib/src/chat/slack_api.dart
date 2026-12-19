/// Slack's Web API, only the few read methods CallSathi uses, with the User's
/// own token: it sees what the User sees and cannot write. No Slack package
/// for Dart covers sign-in from a phone (PKCE) with token renewal, so this is
/// the Dart team's `http` and nothing else.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

/// Slack answered `ok: false`. [code] is Slack's own short code.
class SlackError implements Exception {
  const SlackError(this.code);
  final String code;

  /// The sign-in has ended: the User has to connect again.
  bool get signedOut => const {
    'invalid_auth', 'not_authed', 'token_revoked', 'account_inactive', 'invalid_refresh_token', 'no_permission', //
  }.contains(code);

  bool get tokenExpired => code == 'token_expired';

  @override
  String toString() => 'SlackError($code)';
}

/// Slack asked for a pause (HTTP 429).
class SlackRateLimited implements Exception {
  const SlackRateLimited(this.retryAfter);
  final Duration retryAfter;
  @override
  String toString() => 'SlackRateLimited(${retryAfter.inSeconds}s)';
}

/// Slack could not be reached, or its answer was not readable.
class SlackUnreachable implements Exception {
  const SlackUnreachable(this.cause);
  final String cause;
  @override
  String toString() => 'SlackUnreachable($cause)';
}

/// The one-time secret pair of a PKCE sign-in (RFC 7636, S256) and the
/// `state` value that ties Slack's reply to this request.
class SlackSignInRequest {
  SlackSignInRequest({required this.clientId, Random? random, this.webBase = 'https://slack.com'})
    : verifier = _token(random ?? Random.secure(), 48),
      state = _token(random ?? Random.secure(), 24);

  final String clientId;
  final String webBase;
  final String verifier;
  final String state;

  /// The app's own link that Slack returns to; it must match the Slack app's
  /// redirect URL exactly.
  static const redirectScheme = 'callsathislack';
  static const redirectUri = '$redirectScheme://oauth';

  /// Read only. No email scope: people are matched by phone number, then by
  /// name with the User's yes.
  static const scopes = [
    'channels:read', 'groups:read', 'im:read', 'mpim:read', //
    'channels:history', 'groups:history', 'im:history', 'mpim:history', //
    'users:read',
  ];

  String get challenge => base64Url.encode(sha256.convert(ascii.encode(verifier)).bytes).replaceAll('=', '');

  Uri get authorizeUrl => Uri.parse('$webBase/oauth/v2/authorize').replace(
    queryParameters: {
      'client_id': clientId,
      'scope': '',
      'user_scope': scopes.join(','),
      'redirect_uri': redirectUri,
      'state': state,
      'code_challenge': challenge,
      'code_challenge_method': 'S256',
    },
  );

  /// The `code` in Slack's reply. Throws [SlackError] when the User said no
  /// or the reply does not belong to this request.
  String codeFrom(Uri reply) {
    final q = reply.queryParameters;
    if (q['error'] case final e?) throw SlackError(e);
    final code = q['code'];
    if (q['state'] != state || code == null || code.isEmpty) throw const SlackError('bad_reply');
    return code;
  }

  static String _token(Random r, int bytes) =>
      base64Url.encode(List.generate(bytes, (_) => r.nextInt(256))).replaceAll('=', '');
}

/// The User's Slack tokens. With PKCE Slack always rotates them: the access
/// token lasts 12 hours and each refresh token works once.
class SlackTokens {
  const SlackTokens({required this.clientId, required this.access, this.refresh, this.expiresAtMs});
  final String clientId;
  final String access;
  final String? refresh;
  final int? expiresAtMs;

  Map<String, Object?> toJson() => {'client': clientId, 'access': access, 'refresh': refresh, 'expires': expiresAtMs};
  factory SlackTokens.fromJson(Map<String, Object?> j) => SlackTokens(
    clientId: j['client']! as String,
    access: j['access']! as String,
    refresh: j['refresh'] as String?,
    expiresAtMs: j['expires'] as int?,
  );

  /// Never the tokens themselves.
  @override
  String toString() => 'SlackTokens(expires: $expiresAtMs)';
}

class SlackSignIn {
  const SlackSignIn({required this.tokens, required this.teamId, required this.teamName, required this.userId});
  final SlackTokens tokens;
  final String teamId;
  final String teamName;
  final String userId;
}

enum SlackChannelType {
  channel('channel'),
  privateChannel('private_channel'),
  group('group'),
  dm('dm');

  const SlackChannelType(this.wire);
  final String wire;
  static SlackChannelType fromWire(String w) => values.firstWhere((v) => v.wire == w);
}

class SlackChannel {
  const SlackChannel({required this.id, required this.name, required this.type, this.otherUserId});
  final String id;
  final String name;
  final SlackChannelType type;
  final String? otherUserId;
}

class SlackUser {
  const SlackUser({required this.id, required this.name, this.otherNames = const [], this.phone, this.isBot = false});
  final String id;
  final String name;
  final List<String> otherNames;
  final String? phone;
  final bool isBot;
}

class SlackMessage {
  const SlackMessage({
    required this.ts,
    required this.text,
    this.userId,
    this.threadTs,
    this.parentUserId,
    this.editedTs,
    this.latestReply,
    this.replyCount = 0,
    this.isPlain = true,
  });

  /// Slack's id and time in one: "1512085950.000216".
  final String ts;
  final String text;
  final String? userId;
  final String? threadTs;
  final String? parentUserId;
  final String? editedTs;
  final String? latestReply;
  final int replyCount;

  /// Written by a person: not a bot, a join notice and the like.
  final bool isPlain;

  int get sentAtMs => slackTsToMs(ts);

  factory SlackMessage.fromJson(Map<String, dynamic> j) {
    const plain = {null, 'thread_broadcast', 'file_share', 'me_message'};
    return SlackMessage(
      ts: j['ts'] as String,
      text: j['text'] as String? ?? '',
      userId: j['user'] as String?,
      threadTs: j['thread_ts'] as String?,
      parentUserId: j['parent_user_id'] as String?,
      editedTs: (j['edited'] as Map?)?['ts'] as String?,
      latestReply: j['latest_reply'] as String?,
      replyCount: (j['reply_count'] as num?)?.toInt() ?? 0,
      isPlain: plain.contains(j['subtype']) && j['bot_id'] == null && j['user'] != null,
    );
  }
}

int slackTsToMs(String ts) => ((double.tryParse(ts) ?? 0) * 1000).floor();

String msToSlackTs(int ms) => '${ms ~/ 1000}.${(ms % 1000).toString().padLeft(3, '0')}000';

/// Orders two Slack times. The whole seconds have 10 digits until 2286, so
/// text order is time order.
bool slackTsAfter(String a, String? b) => b == null || a.compareTo(b) > 0;

class SlackPage {
  const SlackPage(this.messages, {required this.complete});

  /// Oldest first.
  final List<SlackMessage> messages;

  /// Everything since the asked time is here.
  final bool complete;
}

class SlackApi {
  SlackApi({http.Client? client, this.base = 'https://slack.com', this.timeout = const Duration(seconds: 15)})
    : _http = client ?? http.Client();

  final http.Client _http;

  /// Slack, or the stand-in used in tests.
  final String base;
  final Duration timeout;

  void close() => _http.close();

  Future<Map<String, dynamic>> _call(String method, Map<String, String> args, {String? token}) async {
    final http.Response res;
    try {
      res = await _http
          .post(Uri.parse('$base/api/$method'), headers: {'authorization': ?(token == null ? null : 'Bearer $token')}, body: args)
          .timeout(timeout);
    } on TimeoutException {
      throw const SlackUnreachable('timeout');
    } on Exception catch (e) {
      throw SlackUnreachable('${e.runtimeType}');
    }
    if (res.statusCode == 429) {
      throw SlackRateLimited(Duration(seconds: int.tryParse(res.headers['retry-after'] ?? '') ?? 60));
    }
    final Map<String, dynamic> j;
    try {
      j = (jsonDecode(utf8.decode(res.bodyBytes)) as Map).cast();
    } on Object {
      throw SlackUnreachable('http ${res.statusCode}');
    }
    if (j['ok'] == true) return j;
    final code = j['error'] as String? ?? 'unknown';
    if (code == 'ratelimited') throw const SlackRateLimited(Duration(seconds: 60));
    throw SlackError(code);
  }

  SlackTokens _tokens(Map<String, dynamic> j, String clientId, int nowMs, {String? oldRefresh}) {
    // A first sign-in nests the User's token; a renewal answers it flat.
    final user = (j['authed_user'] as Map?)?.cast<String, dynamic>();
    final t = user?['access_token'] is String ? user! : j;
    final access = t['access_token'];
    if (access is! String) throw const SlackError('no_token');
    final expires = (t['expires_in'] as num?)?.toInt();
    return SlackTokens(
      clientId: clientId,
      access: access,
      refresh: t['refresh_token'] as String? ?? oldRefresh,
      expiresAtMs: expires == null ? null : nowMs + expires * 1000,
    );
  }

  Future<SlackSignIn> finishSignIn(SlackSignInRequest request, String code, {required int nowMs}) async {
    final j = await _call('oauth.v2.access', {
      'client_id': request.clientId,
      'code': code,
      'code_verifier': request.verifier,
      'redirect_uri': SlackSignInRequest.redirectUri,
    });
    final tokens = _tokens(j, request.clientId, nowMs);
    final team = (j['team'] as Map?)?.cast<String, dynamic>();
    final userId = (j['authed_user'] as Map?)?['id'] as String?;
    if (team?['id'] is! String || userId == null) throw const SlackError('bad_reply');
    return SlackSignIn(
      tokens: tokens,
      teamId: team!['id'] as String,
      teamName: team['name'] as String? ?? 'Slack',
      userId: userId,
    );
  }

  Future<SlackTokens> renew(SlackTokens old, {required int nowMs}) async {
    final j = await _call('oauth.v2.access', {
      'client_id': old.clientId,
      'grant_type': 'refresh_token',
      'refresh_token': old.refresh ?? '',
    });
    return _tokens(j, old.clientId, nowMs, oldRefresh: old.refresh);
  }

  Future<void> revoke(String token) => _call('auth.revoke', const {}, token: token);

  /// The workspace's web address, for links to a message.
  Future<String?> workspaceUrl(String token) async => (await _call('auth.test', const {}, token: token))['url'] as String?;

  /// The conversations the User is in. Direct messages have no name of their
  /// own; [SlackChannel.name] is then the other person's id.
  Future<List<SlackChannel>> channels(String token) async {
    final out = <SlackChannel>[];
    String? cursor;
    for (var page = 0; page < 10; page++) {
      final j = await _call('users.conversations', {
        'types': 'public_channel,private_channel,mpim,im',
        'exclude_archived': 'true',
        'limit': '200',
        'cursor': ?cursor,
      }, token: token);
      for (final c in (j['channels'] as List? ?? const []).cast<Map<dynamic, dynamic>>()) {
        final other = c['user'] as String?;
        final type = c['is_im'] == true
            ? SlackChannelType.dm
            : c['is_mpim'] == true
            ? SlackChannelType.group
            : c['is_private'] == true
            ? SlackChannelType.privateChannel
            : SlackChannelType.channel;
        if (type == SlackChannelType.dm && (other == null || other == 'USLACKBOT')) continue;
        out.add(
          SlackChannel(
            id: c['id'] as String,
            name: type == SlackChannelType.dm ? other! : c['name'] as String? ?? 'channel',
            type: type,
            otherUserId: type == SlackChannelType.dm ? other : null,
          ),
        );
      }
      cursor = _next(j);
      if (cursor == null) break;
    }
    return out;
  }

  Future<SlackUser> user(String token, String id) async =>
      _user(((await _call('users.info', {'user': id}, token: token))['user'] as Map).cast());

  /// Everyone in the workspace (for the names of direct messages).
  Future<Map<String, SlackUser>> users(String token) async {
    final out = <String, SlackUser>{};
    String? cursor;
    for (var page = 0; page < 10; page++) {
      final j = await _call('users.list', {'limit': '200', 'cursor': ?cursor}, token: token);
      for (final u in (j['members'] as List? ?? const [])) {
        final user = _user((u as Map).cast());
        out[user.id] = user;
      }
      cursor = _next(j);
      if (cursor == null) break;
    }
    return out;
  }

  static SlackUser _user(Map<String, dynamic> u) {
    final p = (u['profile'] as Map?)?.cast<String, dynamic>() ?? const {};
    String? text(Object? v) => v is String && v.trim().isNotEmpty ? v.trim() : null;
    final names = {?text(p['real_name']), ?text(u['real_name']), ?text(p['display_name']), ?text(u['name'])}.toList();
    return SlackUser(
      id: u['id'] as String,
      name: names.firstOrNull ?? 'Someone',
      otherNames: names.skip(1).toList(),
      phone: text(p['phone']),
      isBot: u['is_bot'] == true || u['id'] == 'USLACKBOT',
    );
  }

  /// Messages after [oldest], at most [maxPages] pages of 200.
  Future<SlackPage> history(String token, String channel, {required String oldest, int maxPages = 5}) =>
      _messages('conversations.history', token, {'channel': channel, 'oldest': oldest}, maxPages);

  /// A thread's replies after [oldest] (Slack adds the first message too).
  Future<SlackPage> replies(String token, String channel, String threadTs, {required String oldest, int maxPages = 2}) =>
      _messages('conversations.replies', token, {'channel': channel, 'ts': threadTs, 'oldest': oldest}, maxPages);

  Future<SlackPage> _messages(String method, String token, Map<String, String> args, int maxPages) async {
    final out = <SlackMessage>[];
    String? cursor;
    var complete = false;
    for (var page = 0; page < maxPages && !complete; page++) {
      final j = await _call(method, {...args, 'limit': '200', 'cursor': ?cursor}, token: token);
      for (final m in (j['messages'] as List? ?? const [])) {
        if (m is Map && m['ts'] is String) out.add(SlackMessage.fromJson(m.cast()));
      }
      cursor = _next(j);
      complete = cursor == null;
    }
    out.sort((a, b) => a.ts.compareTo(b.ts));
    return SlackPage(out, complete: complete);
  }

  static String? _next(Map<String, dynamic> j) {
    final c = (j['response_metadata'] as Map?)?['next_cursor'];
    return c is String && c.isNotEmpty ? c : null;
  }
}

/// Slack's markup as plain text: "<@U1>" becomes "@Amit", a link its label.
String slackPlainText(String text, String? Function(String userId) nameOf) => text
    .replaceAllMapped(RegExp(r'<([^<>]+)>'), (m) {
      final body = m[1]!;
      final bar = body.indexOf('|');
      final target = bar < 0 ? body : body.substring(0, bar);
      final label = bar < 0 ? null : body.substring(bar + 1);
      if (target.startsWith('@')) return '@${nameOf(target.substring(1)) ?? label ?? 'someone'}';
      if (target.startsWith('#')) return '#${label ?? 'channel'}';
      if (target.startsWith('!')) return label ?? '@${target.substring(1).split('^').first}';
      return label ?? target;
    })
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&amp;', '&')
    .trim();

Set<String> slackMentions(String text) => {for (final m in RegExp(r'<@([A-Z0-9]+)').allMatches(text)) m[1]!};

String slackPermalink(String workspaceUrl, String channel, String ts, {String? threadTs}) {
  final root = workspaceUrl.endsWith('/') ? workspaceUrl : '$workspaceUrl/';
  final link = '${root}archives/$channel/p${ts.replaceAll('.', '')}';
  return threadTs == null || threadTs == ts ? link : '$link?thread_ts=$threadTs&cid=$channel';
}
