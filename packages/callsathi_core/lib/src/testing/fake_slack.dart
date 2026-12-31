/// A small Slack in memory, answering the Web API methods CallSathi uses the
/// way Slack documents them: for tests and the offline demo.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../chat/slack_api.dart';
import '../chat/slack_session.dart';

class FakeSlackTokenStore implements SlackTokenStore {
  FakeSlackTokenStore([this.tokens]);
  SlackTokens? tokens;
  @override
  Future<SlackTokens?> read() async => tokens;
  @override
  Future<void> write(SlackTokens? t) async => tokens = t;
}

class FakeSlack {
  FakeSlack({this.me = 'UME'}) {
    addUser(me, 'The User');
  }

  final String me;
  final users = <String, Map<String, Object?>>{};
  final channels = <String, Map<String, Object?>>{};
  final messages = <String, List<Map<String, Object?>>>{};

  /// Every request: method and body fields.
  final calls = <({String method, Map<String, String> args, String? token})>[];

  int nowMs = 0;
  int _token = 0;
  String access = 'xoxe.xoxp-0';
  String refresh = 'xoxe-0';
  bool revoked = false;
  bool expired = false;

  /// The next answers are "wait this many seconds" (HTTP 429).
  int rateLimits = 0;
  bool offline = false;

  int? replyPageSize;

  /// The one method that cannot be reached.
  String? down;

  late final client = MockClient(_answer);
  late final api = SlackApi(client: client);

  void addUser(String id, String name, {String? phone, bool bot = false}) => users[id] = {
    'id': id,
    'name': name.toLowerCase().replaceAll(' ', '.'),
    'is_bot': bot,
    'profile': {'real_name': name, 'display_name': '', 'phone': phone ?? ''},
  };

  void addChannel(String id, String name) => channels[id] = {'id': id, 'name': name, 'is_private': false};
  void addDm(String id, String user) => channels[id] = {'id': id, 'user': user, 'is_im': true};

  /// Posts and returns the message's time id.
  String post(String channel, String user, String text, int atMs, {String? thread, String? subtype}) {
    final ts = msToSlackTs(atMs);
    (messages[channel] ??= []).add({
      'type': 'message', 'ts': ts, 'user': user, 'text': text, 'thread_ts': ?thread, 'subtype': ?subtype, //
      if (thread != null) 'parent_user_id': _find(channel, thread)!['user'],
    });
    if (thread != null) {
      final p = _find(channel, thread)!;
      p['thread_ts'] = thread;
      p['reply_count'] = (p['reply_count'] as int? ?? 0) + 1;
      p['latest_reply'] = ts;
    }
    return ts;
  }

  void edit(String channel, String ts, String text, int atMs) => _find(channel, ts)!
    ..['text'] = text
    ..['edited'] = {'user': 'x', 'ts': msToSlackTs(atMs)};

  void delete(String channel, String ts) => messages[channel]!.removeWhere((m) => m['ts'] == ts);

  Map<String, Object?>? _find(String channel, String ts) {
    for (final m in messages[channel] ?? const []) {
      if (m['ts'] == ts) return m;
    }
    return null;
  }

  /// The browser's part of the sign-in: the reply link Slack would open.
  Uri approve(Uri authorize, {bool deny = false}) {
    final q = authorize.queryParameters;
    _challenge = q['code_challenge'];
    return Uri.parse(q['redirect_uri']!).replace(
      queryParameters: {if (deny) 'error': 'access_denied' else 'code': 'the-code', 'state': q['state']!},
    );
  }

  String? _challenge;

  http.Response _json(Map<String, Object?> j, [int status = 200, Map<String, String> headers = const {}]) =>
      http.Response.bytes(utf8.encode(jsonEncode(j)), status, headers: {'content-type': 'application/json; charset=utf-8', ...headers});
  http.Response _error(String e) => _json({'ok': false, 'error': e});

  Map<String, Object?> _newTokens() {
    _token++;
    revoked = expired = false;
    return {
      'access_token': access = 'xoxe.xoxp-$_token',
      'refresh_token': refresh = 'xoxe-$_token',
      'expires_in': 43200,
      'token_type': 'user',
    };
  }

  Future<http.Response> _answer(http.Request r) async {
    final method = r.url.pathSegments.last;
    final args = r.bodyFields;
    final token = r.headers['authorization']?.replaceFirst('Bearer ', '');
    calls.add((method: method, args: args, token: token));
    if (offline || method == down) throw http.ClientException('no network');
    if (rateLimits > 0) {
      rateLimits--;
      return _json({'ok': false, 'error': 'ratelimited'}, 429, {'retry-after': '30'});
    }
    if (method == 'oauth.v2.access') {
      if (args['grant_type'] == 'refresh_token') {
        if (args['refresh_token'] != refresh) return _error('invalid_refresh_token');
        return _json({'ok': true, ..._newTokens(), 'team': {'id': 'T1', 'name': 'Demo'}});
      }
      final made = base64Url.encode(sha256.convert(ascii.encode(args['code_verifier']!)).bytes).replaceAll('=', '');
      if (args['code'] != 'the-code' || made != _challenge) return _error('invalid_code');
      return _json({
        'ok': true,
        'authed_user': {'id': me, ..._newTokens()},
        'team': {'id': 'T1', 'name': 'Demo'},
      });
    }
    if (revoked || token == null) return _error('token_revoked');
    if (expired || token != access) return _error('token_expired');
    switch (method) {
      case 'auth.revoke':
        revoked = true;
        return _json({'ok': true, 'revoked': true});
      case 'auth.test':
        return _json({'ok': true, 'url': 'https://demo.slack.com/', 'user_id': me, 'team_id': 'T1'});
      case 'users.conversations':
        return _json({'ok': true, 'channels': channels.values.toList()});
      case 'users.list':
        return _json({'ok': true, 'members': users.values.toList()});
      case 'users.info':
        final u = users[args['user']];
        return u == null ? _error('user_not_found') : _json({'ok': true, 'user': u});
      case 'conversations.history':
        if (!channels.containsKey(args['channel'])) return _error('channel_not_found');
        return _page([
          for (final m in messages[args['channel']] ?? const <Map<String, Object?>>[])
            if (m['thread_ts'] == null || m['thread_ts'] == m['ts'] || m['subtype'] == 'thread_broadcast')
              if ((m['ts']! as String).compareTo(args['oldest']!) > 0) m,
        ].reversed.toList(), args);
      case 'conversations.replies':
        return _page([
          for (final m in messages[args['channel']] ?? const <Map<String, Object?>>[])
            if (m['ts'] == args['ts'] || (m['thread_ts'] == args['ts'] && (m['ts']! as String).compareTo(args['oldest']!) > 0)) m,
        ], args, pageSize: replyPageSize);
    }
    return _error('unknown_method');
  }

  /// As Slack answers: a channel newest first, a thread oldest first.
  http.Response _page(List<Map<String, Object?>> list, Map<String, String> args, {int? pageSize}) {
    final from = int.tryParse(args['cursor'] ?? '') ?? 0, size = pageSize ?? int.parse(args['limit']!);
    final to = from + size < list.length ? from + size : list.length;
    return _json({
      'ok': true,
      'messages': list.sublist(from, to),
      'has_more': to < list.length,
      'response_metadata': {'next_cursor': to < list.length ? '$to' : ''},
    });
  }
}
