import 'dart:async';

import 'package:flutter/widgets.dart';

import 'app.dart';
import 'core/di/injection.dart';
import 'features/auth/data/port_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await setupInjection();
  runApp(const AtlantechApp());
  // P-53: check the saved port and `min_app_version` without holding the
  // start. Offline keeps the last known port.
  unawaited(getIt<PortService>().refresh());
}
