import 'package:dio/dio.dart';

import '../api_contract.dart';

/// Sends this device's id on every request, which names the device token on
/// the server (CT-04). It is never empty: see `ClientInfo.deviceId`.
class DeviceIdInterceptor extends Interceptor {
  DeviceIdInterceptor(this._deviceId);

  final String _deviceId;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    options.headers[ApiHeaders.deviceId] = _deviceId;
    handler.next(options);
  }
}
