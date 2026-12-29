import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Files live under the app's documents folder. Stored paths are relative to it because
/// iOS changes the absolute container path between installs and updates.
class AppPaths {
  AppPaths(this.documents);

  final String documents;

  static Future<AppPaths> load() async {
    final dir = Platform.isMacOS
        ? await getApplicationSupportDirectory()
        : await getApplicationDocumentsDirectory();
    final paths = AppPaths(dir.path);
    await Directory(paths.sourcesDir).create(recursive: true);
    await Directory(paths.projectsDir).create(recursive: true);
    return paths;
  }

  String abs(String relative) => p.join(documents, relative);

  String rel(String absolute) => p.relative(absolute, from: documents);

  String get sourcesDir => abs('sources');

  String get projectsDir => abs('projects');

  String projectDir(String id) => p.join(projectsDir, id);

  String get libraryFile => abs('library.json');
}
