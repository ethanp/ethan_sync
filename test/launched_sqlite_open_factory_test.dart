import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ethan_sync/src/database/launched_sqlite_open_factory.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:powersync/sqlite_async.dart';

const _installedApp = '/Applications/workbench.app';

/// The files the process has loaded as a SQLite, one entry per loaded copy.
List<String> _loadedSqliteLibraries() {
  final process = DynamicLibrary.process();
  final int Function() imageCount = process
      .lookupFunction<Uint32 Function(), int Function()>('_dyld_image_count');
  final Pointer<Utf8> Function(int) imageName = process
      .lookupFunction<
        Pointer<Utf8> Function(Uint32),
        Pointer<Utf8> Function(int)
      >('_dyld_get_image_name');
  return [
    for (var index = 0; index < imageCount(); index++)
      if (imageName(index).toDartString().endsWith('/CSQLite'))
        imageName(index).toDartString(),
  ];
}

/// Puts new files at the fake app's library paths, as an install does.
void _install(Directory app) {
  if (app.existsSync()) app.renameSync('${app.path}.replaced');
  for (final library in ['CSQLite', 'powersync-sqlite-core']) {
    final framework = 'Contents/Frameworks/$library.framework';
    Directory('${app.path}/$framework').createSync(recursive: true);
    File(
      '$_installedApp/$framework/$library',
    ).copySync('${app.path}/$framework/$library');
  }
}

/// A test host has no PowerSync core linked, so this names the fake app's.
class _FakeAppOpenFactory({
  required super.path,
  required final String powersyncCorePath,
}) extends LaunchedSqliteOpenFactory {
  @override
  String getLibraryForPlatform({String? path}) => powersyncCorePath;
}

Future<void> _openInConnectionIsolate(LaunchedSqliteOpenFactory factory) =>
    Isolate.run(() {
      factory
          .open(
            const SqliteOpenOptions(primaryConnection: true, readOnly: false),
          )
          .dispose();
    });

void main() {
  test(
    'connections of an app reinstalled while open load no second SQLite',
    () async {
      final scratch = Directory.systemTemp.createTempSync('launched_sqlite');
      addTearDown(() => scratch.deleteSync(recursive: true));
      final app = Directory('${scratch.path}/workbench.app');
      _install(app);
      // What dyld does at launch for an app linked against SQLite.
      DynamicLibrary.open(
        '${app.path}/Contents/Frameworks/CSQLite.framework/CSQLite',
      );
      _install(app);

      await _openInConnectionIsolate(
        _FakeAppOpenFactory(
          path: '${scratch.path}/synced.db',
          powersyncCorePath:
              '${app.path}/Contents/Frameworks/'
              'powersync-sqlite-core.framework/powersync-sqlite-core',
        ),
      );

      expect(_loadedSqliteLibraries(), hasLength(1));
    },
    skip: Directory(_installedApp).existsSync()
        ? false
        : 'needs the SQLite libraries of an installed app',
  );
}
