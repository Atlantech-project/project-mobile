// DEV-ONLY (Flutter Screens): used while `AppConfig.useMockData` is on.
// Nothing is saved, so every start begins signed out.
import '../../../core/mock/mock_backend.dart';
import '../../../core/models/field_user.dart';
import 'auth_repository.dart';

class MockAuthRepository implements AuthRepository {
  MockAuthRepository(this._backend);

  final MockBackend _backend;

  @override
  Future<void> restoreSession() async {}

  @override
  Future<LoginResult> login({
    required String username,
    required String password,
  }) async {
    final (user, mustChange) = await _backend.login(username, password);
    return LoginResult(user: user, mustChangePassword: mustChange);
  }

  @override
  Future<FieldUser> changePassword({
    required FieldUser user,
    required String currentPassword,
    required String newPassword,
  }) => _backend.changePassword(currentPassword, newPassword);

  @override
  Future<void> logout({required bool online}) => _backend.logout();
}
