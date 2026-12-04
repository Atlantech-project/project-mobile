import '../router/session_state.dart';

/// The signed-in field user, built from the `user` of
/// `POST /auth/mobile/login` (CT-04, `UserProfile`). MB-P52 saves user id,
/// role, name and `terminal_ids`; the server sends no username, so it is the
/// one the user typed.
class FieldUser {
  const FieldUser({
    required this.userId,
    required this.username,
    required this.displayName,
    required this.role,
    this.terminalIds = const [],
  });

  /// The server's integer `id`, kept as text: it is the Outbox `user_id`.
  final String userId;
  final String username;
  final String displayName;
  final FieldRole role;

  /// The terminal of a terminal role; empty for every other role.
  final List<int> terminalIds;

  /// From the server's `UserProfile`. A missing or unknown role becomes
  /// [FieldRole.unsupported] (P-20). Throws [FormatException] when a
  /// required field is missing.
  factory FieldUser.fromApi(
    Map<String, Object?> json, {
    required String username,
  }) {
    final id = json['id'];
    final name = json['name'];
    if (id is! num || name is! String) {
      throw const FormatException('UserProfile without id or name');
    }
    final terminals = json['terminal_ids'];
    return FieldUser(
      userId: '${id.toInt()}',
      username: username,
      displayName: name,
      role: roleFromServer(json['role'] as String?),
      terminalIds: [
        if (terminals is List)
          for (final t in terminals)
            if (t is num) t.toInt(),
      ],
    );
  }

  /// The server role code (CT-03 `role`) as the app's field role. Web roles
  /// and `null` (no active role) only see P-20.
  static FieldRole roleFromServer(String? code) => switch (code) {
    'MARINE_PILOT' => FieldRole.marinePilot,
    'TUG_MASTER' => FieldRole.tugMaster,
    'TERMINAL_SUPERVISOR' => FieldRole.ctSupervisor,
    _ => FieldRole.unsupported,
  };

  /// The session record in the meta box (MB-F3). The role is kept by its
  /// Dart name: it is a device-only value.
  Map<String, Object?> toJson() => {
    'user_id': userId,
    'username': username,
    'display_name': displayName,
    'role': role.name,
    'terminal_ids': terminalIds,
  };

  /// Reads the meta box record. Throws on a record of an older layout; the
  /// caller treats that as no session.
  factory FieldUser.fromJson(Map<String, Object?> json) => FieldUser(
    userId: json['user_id']! as String,
    username: json['username']! as String,
    displayName: json['display_name']! as String,
    role: FieldRole.values.asNameMap()[json['role']] ?? FieldRole.unsupported,
    terminalIds: List<int>.from(json['terminal_ids']! as List),
  );
}
