import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Decides where the local PowerSync database file lives. Injectable so apps can
/// add their own caching (e.g. remembering a resolved path across launches).
abstract class const DatabasePathResolver() {
  Future<String> resolve();
}

/// Default resolver: `<app documents>/<fileName>`.
class const ApplicationDocumentsDatabasePathResolver({
  final String fileName = 'powersync.db',
}) extends DatabasePathResolver {
  @override
  Future<String> resolve() async {
    final documentsDirectory = await getApplicationDocumentsDirectory();
    return p.join(documentsDirectory.path, fileName);
  }
}
