/// The User's Slack sign-in: the stored tokens, renewed when they run out.
library;

import 'dart:async';

import '../memory/database.dart';
import '../memory/tx.dart';
import '../ports/ports.dart';
import 'slack_api.dart';

/// Where the tokens live (Android Keystore in the app). Never in Memory, so
/// they are in no query, export or log.
abstract interface class SlackTokenStore {
  Future<SlackTokens?> read();
  Future<void> write(SlackTokens? tokens);
}

/// One short lock over every engine (app, Guard, workmanager), kept in Memory:
/// a Slack refresh token works once, so two engines must never renew together,
/// and one check at a time reads the channels.
class MemoryLease {
  MemoryLease(this._m, this._name, {this._clock = const SystemClock()});
  final MemoryDatabase _m;
  final String _name;
  final Clock _clock;
  static int _seq = 0;

  String get _key => 'lease:$_name';

  /// Null when another engine holds it.
  String? take(Duration time) => inTx(_m, () {
    final now = _clock.nowMs();
    final held = _m.getMeta(_key)?.split('|');
    final until = held == null || held.length != 2 ? 0 : int.tryParse(held[0]) ?? 0;
    // A lease far in the future was left by a changed clock.
    if (until > now && until - now <= const Duration(minutes: 30).inMilliseconds) return null;
    final token = '$now-${identityHashCode(this)}-${_seq++}';
    _m.setMeta(_key, '${now + time.inMilliseconds}|$token');
    return token;
  });

  bool renew(String token, Duration time) => inTx(_m, () {
    if (!(_m.getMeta(_key)?.endsWith('|$token') ?? false)) return false;
    _m.setMeta(_key, '${_clock.nowMs() + time.inMilliseconds}|$token');
    return true;
  });

  void release(String token) => inTx(_m, () {
    if (_m.getMeta(_key)?.endsWith('|$token') ?? false) _m.setMeta(_key, null);
  });
}

class SlackSession {
  SlackSession({
    required this.api,
    required this.store,
    required MemoryDatabase memory,
    this._clock = const SystemClock(),
    this._wait = const Duration(milliseconds: 300),
  }) : _lease = MemoryLease(memory, 'slack_renew', clock: _clock);

  final SlackApi api;
  final SlackTokenStore store;
  final Clock _clock;
  final Duration _wait;
  final MemoryLease _lease;

  static const _early = Duration(minutes: 5);

  /// Runs [call] with a working token. A token Slack calls expired is renewed
  /// once and the call made again.
  Future<T> run<T>(Future<T> Function(String token) call) async {
    final tokens = await _fresh();
    try {
      return await call(tokens.access);
    } on SlackError catch (e) {
      if (!e.tokenExpired) rethrow;
      return call((await _fresh(after: tokens.access)).access);
    }
  }

  bool _usable(SlackTokens t, String? after) =>
      t.access != after &&
      (t.refresh == null || t.expiresAtMs == null || t.expiresAtMs! - _clock.nowMs() > _early.inMilliseconds);

  Future<SlackTokens> _fresh({String? after}) async {
    for (var i = 0; i < 100; i++) {
      final t = await store.read();
      if (t == null) throw const SlackError('not_authed');
      if (_usable(t, after)) return t;
      if (t.refresh == null) throw const SlackError('invalid_auth');
      final lease = _lease.take(const Duration(seconds: 30));
      if (lease == null) {
        // Another engine is renewing it: read what it saves.
        await Future<void>.delayed(_wait);
        continue;
      }
      try {
        final again = await store.read();
        if (again == null) throw const SlackError('not_authed');
        if (_usable(again, after)) return again;
        final renewed = await api.renew(again, nowMs: _clock.nowMs());
        if (await store.read() == null) {
          // Disconnected meanwhile: leave nothing behind.
          await api.revoke(renewed.access).catchError((Object _) {});
          throw const SlackError('not_authed');
        }
        await store.write(renewed);
        return renewed;
      } finally {
        _lease.release(lease);
      }
    }
    throw const SlackUnreachable('renew busy');
  }

  /// Ends the sign-in at Slack and forgets the tokens. The tokens go even
  /// when Slack cannot be reached. Returns whether Slack confirmed it.
  Future<bool> signOut() async {
    final t = await store.read();
    await store.write(null);
    if (t == null) return true;
    try {
      await api.revoke(t.access);
      return true;
    } on SlackError catch (e) {
      return e.signedOut || e.tokenExpired;
    } on Object {
      return false;
    }
  }
}
