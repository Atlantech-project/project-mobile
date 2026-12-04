import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/errors/app_exception.dart';
import '../../../core/models/port_info.dart';
import '../data/port_service.dart';

/// P-53 states from the Figma frames. READ_ONLY frames are deferred (DEC-54).
enum PortStatus {
  loading,

  /// "Server identity loaded". With [PortState.fromCache], the server did
  /// not answer and the last known port is shown instead.
  loaded,

  /// "Server unavailable": no answer and no port saved on this device.
  unavailable,

  /// The server answers 503 or `license_mode` is `SETUP`: the port is not
  /// provisioned yet.
  notReady,

  /// "Identity verification failed": online, but no valid identity.
  verificationFailed,

  /// "Connected port appears incorrect": the user said it is not their port.
  incorrect,
}

class PortState {
  const PortState({
    this.status = PortStatus.loading,
    this.port,
    this.fromCache = false,
  });

  final PortStatus status;
  final PortInfo? port;

  /// [port] is the last known one, read from the device (offline start).
  final bool fromCache;

  bool get canContinue => status == PortStatus.loaded && port != null;
}

/// P-53 Port Identification (MB-P53).
class PortCubit extends Cubit<PortState> {
  PortCubit(this._ports) : super(const PortState());

  final PortService _ports;

  Future<void> load() async {
    emit(const PortState());
    try {
      // Also applies `min_app_version`: the router then shows P-57.
      final port = await _ports.identify();
      if (isClosed) return;
      emit(
        PortState(
          status: port.licenseMode == LicenseMode.setup
              ? PortStatus.notReady
              : PortStatus.loaded,
          port: port,
        ),
      );
    } on NetworkException {
      _offline();
    } on UntrustedServerException {
      // Not the port network: same as offline.
      _offline();
    } on ServiceUnavailableException {
      if (!isClosed) emit(const PortState(status: PortStatus.notReady));
    } on AppException {
      if (!isClosed) {
        emit(const PortState(status: PortStatus.verificationFailed));
      }
    }
  }

  /// Offline fallback: the last known port, if this device has one.
  void _offline() {
    if (isClosed) return;
    final saved = _ports.lastKnown;
    emit(
      saved == null
          ? const PortState(status: PortStatus.unavailable)
          : PortState(status: PortStatus.loaded, port: saved, fromCache: true),
    );
  }

  void markIncorrect() => emit(
    PortState(
      status: PortStatus.incorrect,
      port: state.port,
      fromCache: state.fromCache,
    ),
  );

  /// Saves the port and marks it identified. The screen then moves on to
  /// sign-in.
  Future<void> confirm() async {
    final port = state.port;
    if (!state.canContinue || port == null) return;
    await _ports.confirm(port);
  }
}
