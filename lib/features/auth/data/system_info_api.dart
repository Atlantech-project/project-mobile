import '../../../core/errors/app_exception.dart';
import '../../../core/models/port_info.dart';
import '../../../core/network/api_contract.dart';
import '../../../core/network/dio_client.dart';

/// `GET /system/info` (CT-04): the port identity. Throws [AppException]s.
abstract interface class SystemInfoApi {
  Future<PortInfo> fetch();
}

/// The real call. No token, and the server never answers it with 426.
class DioSystemInfoApi implements SystemInfoApi {
  DioSystemInfoApi(this._client);

  final DioClient _client;

  @override
  Future<PortInfo> fetch() async {
    final response = await _client.get<Object?>(
      ApiPaths.systemInfo,
      authenticated: false,
    );
    var body = response.data;
    // Tolerate a `{"data": {...}}` envelope.
    if (body is Map && body['data'] is Map) body = body['data'];
    if (body is! Map) {
      throw ServerException(statusCode: response.statusCode);
    }
    try {
      return PortInfo.fromJson(Map<String, Object?>.from(body));
    } on FormatException {
      // Online, but no valid identity: P-53 "verification failed".
      throw ServerException(statusCode: response.statusCode);
    }
  }
}
