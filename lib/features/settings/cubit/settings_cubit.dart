import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/errors/app_exception.dart';
import '../../../core/models/outbox_event.dart';
import '../../../core/network/connection_cubit.dart';
import '../../../core/router/session_state.dart';
import '../../auth/data/auth_repository.dart';
import '../../sync/data/outbox_repository.dart';

class SettingsState {
  const SettingsState({
    this.loading = true,
    this.online = true,
    this.unsent = const [],
    this.loggingOut = false,
  });

  /// Figma "Loading": the first read of the local settings.
  final bool loading;
  final bool online;

  /// The signed-in user's PENDING or SENDING events. Log Out keeps them.
  final List<OutboxEvent> unsent;
  final bool loggingOut;

  SettingsState copyWith({
    bool? loading,
    bool? online,
    List<OutboxEvent>? unsent,
    bool? loggingOut,
  }) => SettingsState(
    loading: loading ?? this.loading,
    online: online ?? this.online,
    unsent: unsent ?? this.unsent,
    loggingOut: loggingOut ?? this.loggingOut,
  );
}

/// P-58 Settings & Session. Everything here is read-only except Log Out.
class SettingsCubit extends Cubit<SettingsState> {
  SettingsCubit(this._auth, this._outbox, this._session, this._connection)
    : super(SettingsState(online: _connection.state)) {
    _subs = [
      _outbox.changes.listen((_) => _read()),
      _connection.stream.listen((_) => _read()),
    ];
  }

  final AuthRepository _auth;
  final OutboxRepository _outbox;
  final SessionState _session;
  final ConnectionCubit _connection;
  late final List<StreamSubscription<void>> _subs;

  /// Everything shown is already on the device: the user and port were read
  /// from storage at start (MB-P52, MB-P53), the device from `ClientInfo`.
  void load() {
    emit(state.copyWith(loading: false));
    _read();
  }

  /// DEV-ONLY (Flutter Screens): shows the Figma "Loading" state for a
  /// moment.
  Future<void> previewLoading() async {
    emit(state.copyWith(loading: true));
    await Future<void>.delayed(const Duration(seconds: 2));
    if (!isClosed) load();
  }

  void _read() {
    if (isClosed) return;
    final userId = _session.user?.userId;
    emit(
      state.copyWith(
        online: _connection.state,
        unsent: [
          for (final e in _outbox.events)
            if (e.userId == userId &&
                (e.status == OutboxStatus.pending ||
                    e.status == OutboxStatus.sending))
              e,
        ],
      ),
    );
  }

  /// Ends the session on this device (MB-P58): `POST /auth/logout` when
  /// online, the local token only when offline. Pending events stay, owned
  /// by the same user (DEC-41); the Outbox is never cleared here.
  // TODO(MB-F4B): when another user signs in, drop the previous user's task
  // and notification cache (their Outbox events stay).
  Future<void> logout() async {
    if (state.loggingOut) return;
    emit(state.copyWith(loggingOut: true));
    try {
      await _auth.logout(online: _connection.state);
    } on AppException {
      // The repository signs out locally whatever the server says.
    }
    _session.signOut(byUser: true);
  }

  @override
  Future<void> close() async {
    for (final s in _subs) {
      await s.cancel();
    }
    return super.close();
  }
}
