import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../utils/uuid_v4.dart';

/// Who is calling: the app version and this device's id. Read once at start.
class ClientInfo {
  const ClientInfo({required this.appVersion, required this.deviceId});

  static const _channel = MethodChannel('io.atlantech.mobile/device');
  static const _fallbackKey = 'device_id_fallback';

  /// The version name from pubspec (`1.0.0`), compared with
  /// `min_app_version`.
  final String appVersion;

  /// Sent as `X-Device-Id` on every request (the server answers 422 without
  /// it). Android `ANDROID_ID`: stable for this app on this device, survives
  /// a reinstall signed with the same key. When the platform does not answer,
  /// a UUID made once and kept in secure storage.
  final String deviceId;

  static Future<ClientInfo> load(FlutterSecureStorage secureStorage) async {
    final package = await PackageInfo.fromPlatform();
    String? deviceId;
    try {
      deviceId = await _channel.invokeMethod<String>('getDeviceId');
    } on PlatformException catch (e) {
      debugPrint('ClientInfo: no ANDROID_ID ($e)');
    } on MissingPluginException catch (e) {
      debugPrint('ClientInfo: no ANDROID_ID ($e)');
    }
    if (deviceId == null || deviceId.isEmpty) {
      deviceId = await _fallbackId(secureStorage);
    }
    return ClientInfo(appVersion: package.version, deviceId: deviceId);
  }

  static Future<String> _fallbackId(FlutterSecureStorage storage) async {
    try {
      final saved = await storage.read(key: _fallbackKey);
      if (saved != null && saved.isNotEmpty) return saved;
      final created = uuidV4();
      await storage.write(key: _fallbackKey, value: created);
      return created;
    } on Exception catch (e) {
      // Not saved: this run still sends an id.
      debugPrint('ClientInfo: fallback id not stored ($e)');
      return uuidV4();
    }
  }
}
