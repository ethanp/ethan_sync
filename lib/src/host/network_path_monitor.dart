/// Watching the device's network path needs a Flutter plugin, so a plain Dart
/// program watches nothing and lets its connection attempts find out.
library;

export 'network_path_monitor_unwatched.dart'
    if (dart.library.ui) 'network_path_monitor_connectivity.dart';
