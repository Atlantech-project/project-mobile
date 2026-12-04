import 'package:flutter/foundation.dart';

import '../../../core/errors/app_exception.dart';
import '../../../core/models/port_info.dart';
import '../../../core/router/session_state.dart';
import '../../../core/storage/meta_store.dart';
import '../../../core/utils/app_version_compare.dart';
import 'system_info_api.dart';

/// P-53 port identification (MB-P53): reads `GET /system/info`, keeps the
/// last identity in the meta box and applies the `min_app_version` rule.
class PortService {
  PortService({
    required SystemInfoApi api,
    required MetaStore meta,
    required SessionState session,
    required String appVersion,
  }) : _api = api,
       _meta = meta,
       _session = session,
       _appVersion = appVersion;

  final SystemInfoApi _api;
  final MetaStore _meta;
  final SessionState _session;
  final String _appVersion;

  /// The last identity saved on this device, for an offline start.
  PortInfo? get lastKnown => _meta.port;

  /// Asks the server and blocks the app (P-57) when it is older than
  /// `min_app_version`. Does not save: the port is kept only once the user
  /// confirms it ([confirm]). Throws [AppException]s.
  Future<PortInfo> identify() async {
    final port = await _api.fetch();
    _applyMinVersion(port);
    return port;
  }

  /// The user tapped Continue on P-53: keep the port for later starts.
  Future<void> confirm(PortInfo port) async {
    await _meta.savePort(port);
    _session.markPortIdentified(port);
  }

  /// At start: a port identified before is used right away, so P-53 only
  /// shows on the first launch (or after a port change). Synchronous, so the
  /// router's first redirect already knows.
  void restore() {
    final saved = _meta.port;
    if (saved == null) return;
    _session.markPortIdentified(saved);
    _applyMinVersion(saved);
  }

  /// After start, when a port was restored: refreshes it in the background.
  /// Offline keeps the last known port. If the server now names another port,
  /// P-53 shows again.
  Future<void> refresh() async {
    final saved = _meta.port;
    if (saved == null) return;
    try {
      final port = await identify();
      if (port.portId != saved.portId) {
        // Another port: not saved, P-53 asks the user again.
        _session.forgetPort();
      } else {
        await _meta.savePort(port);
        _session.markPortIdentified(port);
      }
    } on AppException catch (e) {
      debugPrint('PortService: refresh failed, last known port kept ($e)');
    }
  }

  void _applyMinVersion(PortInfo port) {
    if (AppVersionCompare.isBelow(_appVersion, port.minAppVersion)) {
      _session.setUpdateRequired(true, minAppVersion: port.minAppVersion);
    }
  }
}
