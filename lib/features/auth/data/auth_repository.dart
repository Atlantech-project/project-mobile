import '../../../core/models/field_user.dart';

/// The answer of a sign-in.
class LoginResult {
  const LoginResult({required this.user, this.mustChangePassword = false});

  final FieldUser user;

  /// First sign-in with a temporary password (CT-04): the token is saved so
  /// the password change can be sent, but the session only starts after
  /// [AuthRepository.changePassword].
  final bool mustChangePassword;
}

/// Sign-in, password change and sign-out. Throws [AppException]s. The port
/// identity (`GET /system/info`) lives in `PortService` (MB-P53).
abstract interface class AuthRepository {
  /// Reads the saved session at app start (before the first route), so a
  /// signed-in user stays signed in after a restart.
  Future<void> restoreSession();

  /// `POST /auth/mobile/login`. Saves the token; saves the user too unless
  /// [LoginResult.mustChangePassword].
  Future<LoginResult> login({
    required String username,
    required String password,
  });

  /// `POST /auth/change-password` with the token of this device. Saves
  /// [user] as the signed-in user and returns it with the server's profile.
  Future<FieldUser> changePassword({
    required FieldUser user,
    required String currentPassword,
    required String newPassword,
  });

  /// Signs out on this device (MB-P58). [online]: `POST /auth/logout` first
  /// to revoke the token; offline only the local token is deleted. Never
  /// throws, and never touches the Outbox.
  Future<void> logout({required bool online});
}
