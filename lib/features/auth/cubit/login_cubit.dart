import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/errors/app_exception.dart';
import '../../../core/models/field_user.dart';
import '../../../core/models/outbox_event.dart';
import '../../../core/router/session_state.dart';
import '../../sync/data/outbox_repository.dart';
import '../data/auth_repository.dart';

enum LoginMode { signIn, changePassword }

/// Why a field is not valid.
enum LoginFieldError {
  required,
  tooShort,
  lettersAndNumbers,
  mismatch,

  /// The new password equals the current one.
  sameAsCurrent,

  /// The server refused the current password.
  wrongCurrent,
}

/// The message above the form (Figma "State feedback").
enum LoginFeedback {
  none,
  signingIn,
  invalidCredentials,

  /// 401 on a signed-in request: the same user must sign in again.
  sessionExpired,
  accountDisabled,

  /// 403 `DEVICE_REVOKED`: the admin locked this tablet.
  deviceLocked,
  tooManyAttempts,
  serverError,
}

class LoginState {
  const LoginState({
    this.mode = LoginMode.signIn,
    this.feedback = LoginFeedback.none,
    this.submitting = false,
    this.usernameError,
    this.passwordError,
    this.confirmError,
    this.currentError,
    this.fixedUsername,
    this.pendingEvents = 0,
    this.pendingOwner,
    this.waitSeconds = 0,
  });

  final LoginMode mode;
  final LoginFeedback feedback;
  final bool submitting;
  final LoginFieldError? usernameError;

  /// Sign-in: the password. Password change: the new password.
  final LoginFieldError? passwordError;
  final LoginFieldError? confirmError;

  /// Password change: the current password.
  final LoginFieldError? currentError;

  /// Set after a session expired: only this user may sign in to send the
  /// events they saved.
  final String? fixedUsername;

  /// Unsent Outbox events of [pendingOwner] on this device.
  final int pendingEvents;
  final String? pendingOwner;

  /// 429: seconds left before the next try (`Retry-After`). The button is
  /// disabled while it is above zero.
  final int waitSeconds;

  LoginState copyWith({
    LoginMode? mode,
    LoginFeedback? feedback,
    bool? submitting,
    LoginFieldError? usernameError,
    LoginFieldError? passwordError,
    LoginFieldError? confirmError,
    LoginFieldError? currentError,
    int? waitSeconds,
    bool clearErrors = false,
  }) => LoginState(
    mode: mode ?? this.mode,
    feedback: feedback ?? this.feedback,
    submitting: submitting ?? this.submitting,
    usernameError: clearErrors ? null : (usernameError ?? this.usernameError),
    passwordError: clearErrors ? null : (passwordError ?? this.passwordError),
    confirmError: clearErrors ? null : (confirmError ?? this.confirmError),
    currentError: clearErrors ? null : (currentError ?? this.currentError),
    fixedUsername: fixedUsername,
    pendingEvents: pendingEvents,
    pendingOwner: pendingOwner,
    waitSeconds: waitSeconds ?? this.waitSeconds,
  );
}

/// P-52 Tablet Login (MB-P52), including the password change on a first
/// sign-in or when the server asks for it.
class LoginCubit extends Cubit<LoginState> {
  LoginCubit(this._auth, this._outbox, this._session)
    : super(const LoginState()) {
    reset();
  }

  final AuthRepository _auth;
  final OutboxRepository _outbox;
  final SessionState _session;

  /// The user whose password must change before the session starts.
  FieldUser? _changingFor;
  Timer? _waitTimer;

  /// Reads the session again: expired session, account disabled, device
  /// locked, password change required, unsent events.
  void reset() {
    final last = _session.lastUser;
    final pending = last == null
        ? 0
        : _outbox.events
              .where(
                (e) =>
                    e.userId == last.userId &&
                    (e.status == OutboxStatus.pending ||
                        e.status == OutboxStatus.sending),
              )
              .length;
    final expired = _session.sessionExpired && last != null;
    final mustChange = _session.passwordChangeRequired && _session.user != null;
    _changingFor = mustChange ? _session.user : null;
    emit(
      LoginState(
        mode: mustChange ? LoginMode.changePassword : LoginMode.signIn,
        feedback: mustChange
            ? LoginFeedback.none
            : expired
            ? LoginFeedback.sessionExpired
            : _session.deviceRevoked
            ? LoginFeedback.deviceLocked
            : _session.accountDisabled
            ? LoginFeedback.accountDisabled
            : LoginFeedback.none,
        fixedUsername: expired ? last.username : null,
        pendingEvents: pending,
        pendingOwner: pending > 0 ? last?.username : null,
        waitSeconds: state.waitSeconds,
      ),
    );
  }

  Future<void> signIn(String username, String password) async {
    if (state.submitting || state.waitSeconds > 0) return;
    final user = state.fixedUsername ?? username.trim();
    final userError = user.isEmpty ? LoginFieldError.required : null;
    final passError = password.isEmpty ? LoginFieldError.required : null;
    if (userError != null || passError != null) {
      emit(
        state.copyWith(
          clearErrors: true,
          usernameError: userError,
          passwordError: passError,
          feedback: _keepSessionFeedback,
        ),
      );
      return;
    }
    emit(
      state.copyWith(
        clearErrors: true,
        submitting: true,
        feedback: LoginFeedback.signingIn,
      ),
    );
    await _run(() async {
      final result = await _auth.login(username: user, password: password);
      if (isClosed) return;
      if (result.mustChangePassword) {
        // First sign-in: the session starts after the password change.
        _changingFor = result.user;
        emit(
          state.copyWith(
            mode: LoginMode.changePassword,
            submitting: false,
            feedback: LoginFeedback.none,
          ),
        );
      } else {
        _signedIn(result.user);
      }
    });
  }

  Future<void> changePassword(
    String currentPassword,
    String newPassword,
    String confirm,
  ) async {
    if (state.submitting || state.waitSeconds > 0) return;
    final user = _changingFor;
    if (user == null) return;
    final currentError = currentPassword.isEmpty
        ? LoginFieldError.required
        : null;
    LoginFieldError? newError;
    if (newPassword.isEmpty) {
      newError = LoginFieldError.required;
    } else if (newPassword.length < 8) {
      newError = LoginFieldError.tooShort;
    } else if (!RegExp('[A-Za-z]').hasMatch(newPassword) ||
        !RegExp('[0-9]').hasMatch(newPassword)) {
      newError = LoginFieldError.lettersAndNumbers;
    } else if (newPassword == currentPassword) {
      newError = LoginFieldError.sameAsCurrent;
    }
    final confirmError = confirm.isEmpty
        ? LoginFieldError.required
        : confirm != newPassword
        ? LoginFieldError.mismatch
        : null;
    if (currentError != null || newError != null || confirmError != null) {
      emit(
        state.copyWith(
          clearErrors: true,
          currentError: currentError,
          passwordError: newError,
          confirmError: confirmError,
          feedback: LoginFeedback.none,
        ),
      );
      return;
    }
    emit(
      state.copyWith(
        clearErrors: true,
        submitting: true,
        feedback: LoginFeedback.none,
      ),
    );
    await _run(() async {
      final updated = await _auth.changePassword(
        user: user,
        currentPassword: currentPassword,
        newPassword: newPassword,
      );
      if (isClosed) return;
      _changingFor = null;
      _signedIn(updated);
    });
  }

  void _signedIn(FieldUser user) {
    emit(state.copyWith(submitting: false, feedback: LoginFeedback.none));
    // The router moves on to My Tasks (or P-20 for a non-field role).
    _session.signIn(user.role, user: user);
  }

  LoginFeedback get _keepSessionFeedback =>
      state.feedback == LoginFeedback.sessionExpired
      ? LoginFeedback.sessionExpired
      : LoginFeedback.none;

  Future<void> _run(Future<void> Function() call) async {
    try {
      await call();
    } on ForbiddenException catch (e) {
      if (isClosed) return;
      emit(
        state.copyWith(
          submitting: false,
          feedback: e.isAccountDisabled
              ? LoginFeedback.accountDisabled
              : e.isDeviceRevoked
              ? LoginFeedback.deviceLocked
              : LoginFeedback.serverError,
        ),
      );
    } on UnauthorizedException {
      if (isClosed) return;
      if (state.mode == LoginMode.changePassword) {
        // The token was refused during the change: start over.
        _changingFor = null;
        emit(
          state.copyWith(
            mode: LoginMode.signIn,
            submitting: false,
            feedback: LoginFeedback.serverError,
          ),
        );
      } else {
        emit(
          state.copyWith(
            submitting: false,
            feedback: LoginFeedback.invalidCredentials,
          ),
        );
      }
    } on ValidationException catch (e) {
      if (isClosed) return;
      _validationFailed(e);
    } on TooManyAttemptsException catch (e) {
      if (isClosed) return;
      _startWait(e.retryAfter);
    } on NetworkException {
      // Offline: the screen shows the connection notice.
      if (!isClosed) {
        emit(state.copyWith(submitting: false, feedback: _keepSessionFeedback));
      }
    } on UpgradeRequiredException {
      // 426: the router shows P-57.
      if (!isClosed) emit(state.copyWith(submitting: false));
    } on AppException {
      if (!isClosed) {
        emit(
          state.copyWith(
            submitting: false,
            feedback: LoginFeedback.serverError,
          ),
        );
      }
    }
  }

  /// 422 on the password change: the server's field keys (CT-03).
  void _validationFailed(ValidationException e) {
    if (state.mode != LoginMode.changePassword) {
      emit(
        state.copyWith(submitting: false, feedback: LoginFeedback.serverError),
      );
      return;
    }
    final current = e.fieldErrors['current_password'] ?? const [];
    final fresh = e.fieldErrors['new_password'] ?? const [];
    LoginFieldError? newError;
    if (fresh.contains('validation.different')) {
      newError = LoginFieldError.sameAsCurrent;
    } else if (fresh.contains('validation.confirmed')) {
      newError = LoginFieldError.mismatch;
    } else if (fresh.isNotEmpty) {
      newError = LoginFieldError.lettersAndNumbers;
    }
    final currentError = current.isNotEmpty
        ? LoginFieldError.wrongCurrent
        : null;
    emit(
      state.copyWith(
        clearErrors: true,
        submitting: false,
        currentError: currentError,
        passwordError: newError,
        feedback: currentError == null && newError == null
            ? LoginFeedback.serverError
            : LoginFeedback.none,
      ),
    );
  }

  /// 429: counts down `Retry-After` (60 s when the server sent none).
  void _startWait(Duration? retryAfter) {
    _waitTimer?.cancel();
    final seconds = (retryAfter ?? const Duration(seconds: 60)).inSeconds;
    emit(
      state.copyWith(
        submitting: false,
        feedback: LoginFeedback.tooManyAttempts,
        waitSeconds: seconds < 1 ? 1 : seconds,
      ),
    );
    _waitTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (isClosed) {
        timer.cancel();
        return;
      }
      final left = state.waitSeconds - 1;
      if (left <= 0) {
        timer.cancel();
        emit(
          state.copyWith(
            waitSeconds: 0,
            feedback: state.feedback == LoginFeedback.tooManyAttempts
                ? _keepSessionFeedbackAfterWait
                : state.feedback,
          ),
        );
      } else {
        emit(state.copyWith(waitSeconds: left));
      }
    });
  }

  LoginFeedback get _keepSessionFeedbackAfterWait => state.fixedUsername != null
      ? LoginFeedback.sessionExpired
      : LoginFeedback.none;

  @override
  Future<void> close() {
    _waitTimer?.cancel();
    return super.close();
  }
}
