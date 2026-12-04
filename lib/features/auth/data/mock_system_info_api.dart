// DEV-ONLY (Flutter Screens): used while `AppConfig.useMockData` is on.
import '../../../core/mock/mock_backend.dart';
import '../../../core/models/port_info.dart';
import 'system_info_api.dart';

class MockSystemInfoApi implements SystemInfoApi {
  MockSystemInfoApi(this._backend);

  final MockBackend _backend;

  @override
  Future<PortInfo> fetch() => _backend.identifyPort();
}
