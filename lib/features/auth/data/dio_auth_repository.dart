import 'package:flutter/foundation.dart';

import '../../../core/config/app_config.dart';
import '../../../core/errors/app_exception.dart';
import '../../../core/models/field_user.dart';
import '../../../core/network/api_contract.dart';
import '../../../core/network/dio_client.dart';
import '../../../core/network/token_store.dart';
import '../../../core/router/session_state.dart';
import '../../../core/storage/meta_store.dart';
import 'auth_repository.dart';

/// The real sign-in (MB-P52, CT-04). `X-Device-Id` and `X-App-Version` come
/// from the interceptors; the Bearer token from [TokenStore].
class DioAuthRepository implements AuthRepository {
  DioAuthRepository({
    required DioClient client,
    required TokenStore tokens,
    required MetaStore meta,
    required SessionState session,
  }) : _client = client,
       _tokens = tokens,
       _meta = meta,
       _session = session;

  final DioClient _client;
  final TokenStore _tokens;
  final MetaStore _meta;
  final SessionState _session;

  @override
  Future<void> restoreSession() async {
    final token = await _tokens.read();
    final user = _meta.sessionUser;
    if (user != null && token != null) {
      // Still signed in. A 401 on the next request expires the session.
      _session.signIn(user.role, user: user);
    } else if (user != null) {
      // The token was cleared (401, disabled, locked): the same user signs
      // in again before their events are sent.
      _session.restoreExpired(user);
    } else {
      // A first sign-in that never finished its password change.
      if (token != null) await _tokens.clear();
      final last = _meta.lastUser;
      if (last != null) _session.restoreLastUser(last);
    }
  }

  @override
  Future<LoginResult> login({
    required String username,
    required String password,
  }) async {
    final response = await _client.post<Object?>(
      ApiPaths.mobileLogin,
      authenticated: false,
      data: {
        'username': username,
        'password': password,
        'platform': AppConfig.platform,
      },
    );
    final body = _map(response.data, response.statusCode);
    final token = body['token'];
    final profile = body['user'];
    if (token is! String || token.isEmpty || profile is! Map) {
      throw ServerException(statusCode: response.statusCode);
    }
    final user = _user(profile, username, response.statusCode);
    final mustChange = profile['must_change_password'] == true;

    await _tokens.save(token);
    // `expires_at` is only the value at sign-in: each use moves it, so the
    // app relies on 401 and never expires the session itself (CT-04).
    final expiresAt = body['expires_at'];
    await _meta.saveTokenExpiresAt(expiresAt is String ? expiresAt : null);
    if (!mustChange) await _meta.saveSessionUser(user);
    return LoginResult(user: user, mustChangePassword: mustChange);
  }

  @override
  Future<FieldUser> changePassword({
    required FieldUser user,
    required String currentPassword,
    required String newPassword,
  }) async {
    final response = await _client.post<Object?>(
      ApiPaths.changePassword,
      data: {
        'current_password': currentPassword,
        'new_password': newPassword,
        'new_password_confirmation': newPassword,
      },
    );
    // The token of this request stays valid; the user's other tokens are
    // revoked by the server (CT-04 v1.2).
    final body = _map(response.data, response.statusCode);
    final updated = _user(body, user.username, response.statusCode);
    await _meta.saveSessionUser(updated);
    return updated;
  }

  @override
  Future<void> logout({required bool online}) async {
    if (online) {
      try {
        // 204, Bearer, `Idempotency-Key` from the interceptor (CT-04).
        await _client.post<Object?>(ApiPaths.logout, keepSessionOn401: true);
      } on AppException catch (e) {
        // Offline, timeout, 401 (already revoked) or a server error: the
        // device signs out anyway.
        debugPrint('AuthRepository: logout call failed, local only ($e)');
      }
    }
    await _tokens.clear();
    // Keeps `lastUser`: their Outbox events stay theirs (same-user rule).
    await _meta.clearSessionUser();
  }

  Map<String, Object?> _map(Object? data, int? status) {
    var body = data;
    if (body is Map && body['data'] is Map) body = body['data'];
    if (body is! Map) throw ServerException(statusCode: status);
    return Map<String, Object?>.from(body);
  }

  FieldUser _user(Map<dynamic, dynamic> profile, String username, int? status) {
    try {
      return FieldUser.fromApi(
        Map<String, Object?>.from(profile),
        username: username,
      );
    } on FormatException {
      throw ServerException(statusCode: status);
    }
  }
}
