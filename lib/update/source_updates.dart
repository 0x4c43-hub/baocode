import 'dart:io' show Platform;

import 'package:path/path.dart' as p;

import '../platform/app_edition.dart';
import '../settings/user_settings.dart' show SettingsFiles;
import 'source_update_controller.dart';
import 'update_settings.dart' show UpdateMode;

/// BaoCode 2's own updates: the checkout's scripts take a version upstream
/// publishes, build it while the app runs, and install it once the app
/// quits. None for a build that names no checkout.
SourceUpdateController? startSourceUpdates(SettingsFiles files) {
  if (!customEdition || sourceDir.isEmpty) return null;
  final home = Platform.environment['HOME'] ?? '';
  return SourceUpdateController(
    sourceDir: sourceDir,
    logPath: p.join(home, 'Library', 'Logs', 'BaoCode2-update.log'),
    autoUpdate: () =>
        UpdateMode.parse(files.settings[UpdateMode.settingKey]) ==
        UpdateMode.automatic,
  )..start();
}
