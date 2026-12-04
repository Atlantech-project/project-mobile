import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:get_it/get_it.dart';

import '../../features/auth/data/auth_repository.dart';
import '../../features/auth/data/dio_auth_repository.dart';
import '../../features/auth/data/mock_auth_repository.dart';
import '../../features/auth/data/mock_system_info_api.dart';
import '../../features/auth/data/port_service.dart';
import '../../features/auth/data/system_info_api.dart';
import '../../features/notifications/data/mock_notifications_repository.dart';
import '../../features/notifications/data/notifications_repository.dart';
import '../../features/sync/data/local_outbox_repository.dart';
import '../../features/sync/data/outbox_repository.dart';
import '../../features/tasks/data/mock_tasks_repository.dart';
import '../../features/tasks/data/tasks_repository.dart';
import '../config/app_config.dart';
import '../mock/mock_backend.dart';
import '../mock/mock_event_sender.dart';
import '../network/client_info.dart';
import '../network/connection_cubit.dart';
import '../network/dio_client.dart';
import '../network/interceptors/app_version_interceptor.dart';
import '../network/interceptors/auth_interceptor.dart';
import '../network/interceptors/device_id_interceptor.dart';
import '../network/interceptors/forbidden_interceptor.dart';
import '../network/interceptors/idempotency_interceptor.dart';
import '../network/root_ca.dart';
import '../network/token_store.dart';
import '../router/app_router.dart';
import '../router/session_state.dart';
import '../storage/device_class.dart';
import '../storage/encryption_key_store.dart';
import '../storage/entity_cache.dart';
import '../storage/local_storage.dart';
import '../storage/meta_store.dart';
import '../storage/outbox_store.dart';
import '../storage/secure_token_store.dart';
import '../sync/event_sender.dart';
import '../sync/sync_engine.dart';

final getIt = GetIt.instance;

/// Registers every shared object. Call once from `main()`, before `runApp`.
Future<void> setupInjection() async {
  const secureStorage = FlutterSecureStorage();
  final clientInfo = await ClientInfo.load(secureStorage);
  final securityContext = await RootCa.securityContext();
  final storage = await _openStorage(secureStorage);

  getIt
    ..registerSingleton<ClientInfo>(clientInfo)
    ..registerSingleton<LocalStorage>(storage)
    ..registerSingleton<OutboxStore>(storage.outbox)
    ..registerSingleton<TaskCache>(storage.tasks)
    ..registerSingleton<NotificationCache>(storage.notifications)
    ..registerSingleton<MetaStore>(storage.meta)
    ..registerLazySingleton<SessionState>(SessionState.new)
    ..registerLazySingleton<TokenStore>(() => SecureTokenStore(secureStorage))
    ..registerLazySingleton<DioClient>(
      () => DioClient(
        securityContext: securityContext,
        interceptors: [
          AuthInterceptor(getIt<TokenStore>(), getIt<SessionState>()),
          AppVersionInterceptor(clientInfo.appVersion, getIt<SessionState>()),
          ForbiddenInterceptor(getIt<TokenStore>(), getIt<SessionState>()),
          DeviceIdInterceptor(clientInfo.deviceId),
          IdempotencyInterceptor(),
        ],
      ),
    )
    ..registerLazySingleton<ConnectionCubit>(
      () => ConnectionCubit(
        checkConnection: AppConfig.useMockData
            // DEV-ONLY (Flutter Screens): the mock backend decides.
            ? () async => getIt<MockBackend>().online
            : getIt<DioClient>().checkConnection,
      ),
    )
    ..registerLazySingleton<AppRouter>(() => AppRouter(getIt<SessionState>()));

  _registerRepositories();

  // MB-F4A: events the app stopped sending go back to PENDING, and answered
  // events older than 30 days are deleted.
  final engine = getIt<SyncEngine>();
  await engine.recoverOnStart();
  await engine.purge();

  // P-53: a port identified before is used right away (offline too).
  getIt<PortService>().restore();
  // P-52: a signed-in user stays signed in after a restart.
  await getIt<AuthRepository>().restoreSession();

  // MB-F4A: a cycle after every passing connection check (the change to
  // online and the 30 s re-check), and one now for events left from the last
  // run (the cycle checks the server first).
  engine.watchConnection(getIt<ConnectionCubit>().checks);
  unawaited(engine.syncNow());
}

/// Opens the encrypted boxes (MB-F3) and detects the device class on the
/// first start. Runs before anything reads storage.
Future<LocalStorage> _openStorage(FlutterSecureStorage secureStorage) async {
  final storage = await LocalStorage.open(EncryptionKeyStore(secureStorage));
  if (storage.meta.deviceClass == null) {
    await storage.meta.saveDeviceClass(detectDeviceClass());
  }
  return storage;
}

/// Repositories. Each MB task swaps its mock for the real one here.
void _registerRepositories() {
  // DEV-ONLY (Flutter Screens): every repository runs on the mock backend.
  final backend = MockBackend(
    getIt<SessionState>(),
    getIt<OutboxStore>(),
    syncSource: getIt<MetaStore>().deviceClass!,
  );
  getIt
    ..registerSingleton<MockBackend>(backend)
    // MB-F4A: the Outbox is on Hive in both modes.
    ..registerLazySingleton<SyncEngine>(
      () => SyncEngine(
        store: getIt<OutboxStore>(),
        session: getIt<SessionState>(),
        sender: AppConfig.useMockData
            ? MockEventSender(backend)
            // TODO(MB-F4B): the real sender on `POST /sync/events`. Until
            // then events stay PENDING with the real backend.
            : const HoldEventSender(),
        checkConnection: () => getIt<ConnectionCubit>().recheck(),
        isOnline: () => getIt<ConnectionCubit>().isOnline,
        syncSource: () => getIt<MetaStore>().deviceClass!,
      ),
    )
    ..registerLazySingleton<OutboxRepository>(
      () => LocalOutboxRepository(getIt<OutboxStore>(), getIt<SyncEngine>()),
    )
    // MB-P52: real sign-in once the mock switch is off.
    ..registerLazySingleton<AuthRepository>(
      () => AppConfig.useMockData
          ? MockAuthRepository(backend)
          : DioAuthRepository(
              client: getIt<DioClient>(),
              tokens: getIt<TokenStore>(),
              meta: getIt<MetaStore>(),
              session: getIt<SessionState>(),
            ),
    )
    ..registerLazySingleton<TasksRepository>(
      () => MockTasksRepository(backend, getIt<OutboxRepository>()),
    )
    ..registerLazySingleton<NotificationsRepository>(
      () => MockNotificationsRepository(backend, getIt<OutboxRepository>()),
    )
    // MB-P53: real `GET /system/info` once the mock switch is off.
    ..registerLazySingleton<SystemInfoApi>(
      () => AppConfig.useMockData
          ? MockSystemInfoApi(backend)
          : DioSystemInfoApi(getIt<DioClient>()),
    )
    ..registerLazySingleton<PortService>(
      () => PortService(
        api: getIt<SystemInfoApi>(),
        meta: getIt<MetaStore>(),
        session: getIt<SessionState>(),
        appVersion: getIt<ClientInfo>().appVersion,
      ),
    );
  // The header connection follows the mock switch right away.
  backend.changes.listen((_) => getIt<ConnectionCubit>().recheck());
}
