import 'dart:ffi';

import 'package:powersync_core/powersync_core.dart';
import 'package:powersync_core/sqlite3_common.dart';
import 'package:powersync_core/sqlite3_open.dart' as sqlite_open;
import 'package:powersync_core/sqlite_async.dart';

/// Opens each connection of a Mac app with the SQLite the app was launched
/// with.
///
/// `package:sqlite3` asks for `CSQLite.framework/CSQLite`, a file path. Once the
/// app is reinstalled while open, that path holds a new file, and the next
/// connection isolate loads it as a second SQLite. The two cannot see each
/// other's locks, so one truncates the database's shared-memory index while the
/// other has it mapped, and the app dies of a bus error. A library's install
/// name instead finds the one already loaded.
///
/// Only for a process launched with SQLite linked: a test host is not.
class LaunchedSqliteOpenFactory({required super.path})
    extends PowerSyncOpenFactory {
  static const _installNames = [
    // sqlite3_flutter_libs with SwiftPM, then with CocoaPods.
    '@rpath/CSQLite.framework/Versions/A/CSQLite',
    '@rpath/sqlite3.framework/Versions/A/sqlite3',
  ];

  /// Runs in each connection isolate, so the SQLite override is set there.
  @override
  CommonDatabase open(SqliteOpenOptions options) {
    sqlite_open.open.overrideFor(sqlite_open.OperatingSystem.macOS, () {
      try {
        return DynamicLibrary.open(_installNames.first);
      } on ArgumentError {
        return DynamicLibrary.open(_installNames.last);
      }
    });
    return super.open(options);
  }
}
