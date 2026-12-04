import '../../../core/models/field_user.dart';

/// Sign-in and sign-out. Throws [AppException]s. The port identity
/// (`GET /system/info`) lives in `PortService` (MB-P53).
// TODO(MB-P52): real `login`, `changePassword` and `logout` (MB-P58).
abstract interface class AuthRepository {
  /// `POST /auth/mobile/login`. Throws [ForbiddenException] with
  /// `PASSWORD_CHANGE_REQUIRED` on a first login.
  Future<FieldUser> login({required String username, required String password});

  /// `POST /auth/change-password`.
  Future<FieldUser> changePassword(String newPassword);

  /// `POST /auth/logout` when online; offline only the token is deleted.
  Future<void> logout();
}
