/// Port identity from `GET /system/info` (CT-04). MB-P53 keeps the last one
/// in the meta box, so an offline start still knows its port.
class PortInfo {
  const PortInfo({
    required this.portId,
    required this.portName,
    this.portCode,
    this.licenseMode = LicenseMode.full,
    this.tokenWarningDaysLeft,
    this.minAppVersion,
  });

  /// `port_id`. Kept as a string, whatever JSON type the server sends.
  final String portId;
  final String portName;

  /// Shown as the port identifier, e.g. `PORT-ALX`. Can be `null` (PortHub).
  final String? portCode;

  /// `SETUP`, `FULL` or `READ_ONLY`. READ_ONLY is deferred (DEC-54).
  final LicenseMode licenseMode;

  /// Always `null` for now (DEC-54).
  final int? tokenWarningDaysLeft;

  /// The lowest app version the port accepts (`x.y.z`).
  final String? minAppVersion;

  /// The `system/info` body, also the meta box record. Throws
  /// [FormatException] when the identity is missing.
  factory PortInfo.fromJson(Map<String, Object?> json) {
    final id = json['port_id'];
    final name = json['port_name'];
    if (id == null || name is! String || name.trim().isEmpty) {
      throw const FormatException('system/info: no port identity');
    }
    final code = json['port_code'];
    final days = json['token_warning_days_left'];
    final minVersion = json['min_app_version'];
    return PortInfo(
      portId: '$id',
      portName: name,
      portCode: code is String && code.isNotEmpty ? code : null,
      licenseMode: LicenseMode.fromCode(json['license_mode']),
      tokenWarningDaysLeft: days is num ? days.toInt() : null,
      minAppVersion: minVersion is String && minVersion.isNotEmpty
          ? minVersion
          : null,
    );
  }

  Map<String, Object?> toJson() => {
    'port_id': portId,
    'port_name': portName,
    'port_code': portCode,
    'license_mode': licenseMode.code,
    'token_warning_days_left': tokenWarningDaysLeft,
    'min_app_version': minAppVersion,
  };
}

/// `license_mode` (CT-04). READ_ONLY is deferred (DEC-54).
enum LicenseMode {
  /// The port is not provisioned yet: nobody can sign in.
  setup('SETUP'),
  full('FULL'),
  readOnly('READ_ONLY');

  const LicenseMode(this.code);

  final String code;

  /// An unknown or missing value counts as [full].
  static LicenseMode fromCode(Object? code) => LicenseMode.values.firstWhere(
    (m) => m.code == code,
    orElse: () => LicenseMode.full,
  );
}
