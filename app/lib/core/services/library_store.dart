import 'dart:convert';
import 'dart:io';

import '../models/reaction_project.dart';
import '../models/source_item.dart';
import 'app_paths.dart';

class LibraryData {
  const LibraryData({this.sources = const [], this.projects = const []});

  final List<SourceItem> sources;
  final List<ReactionProject> projects;

  SourceItem? source(String id) {
    for (final s in sources) {
      if (s.id == id) return s;
    }
    return null;
  }

  ReactionProject? project(String id) {
    for (final p in projects) {
      if (p.id == id) return p;
    }
    return null;
  }

  LibraryData copyWith({List<SourceItem>? sources, List<ReactionProject>? projects}) =>
      LibraryData(sources: sources ?? this.sources, projects: projects ?? this.projects);

  Map<String, dynamic> toJson() => {
    'version': 1,
    'sources': sources.map((s) => s.toJson()).toList(),
    'projects': projects.map((p) => p.toJson()).toList(),
  };

  factory LibraryData.fromJson(Map<String, dynamic> j) => LibraryData(
    sources: [
      for (final s in j['sources'] as List? ?? const [])
        SourceItem.fromJson(s as Map<String, dynamic>),
    ],
    projects: [
      for (final p in j['projects'] as List? ?? const [])
        ReactionProject.fromJson(p as Map<String, dynamic>),
    ],
  );
}

/// Keeps the library index in one JSON file, written atomically.
class LibraryStore {
  LibraryStore(this.paths);

  final AppPaths paths;

  Future<LibraryData> load() async {
    final file = File(paths.libraryFile);
    if (!await file.exists()) return const LibraryData();
    try {
      return LibraryData.fromJson(jsonDecode(await file.readAsString()) as Map<String, dynamic>);
    } on FormatException {
      // Keep the broken file for inspection and start fresh.
      await file.rename('${file.path}.broken-${DateTime.now().millisecondsSinceEpoch}');
      return const LibraryData();
    }
  }

  Future<void> save(LibraryData data) async {
    final file = File(paths.libraryFile);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(const JsonEncoder.withIndent(' ').convert(data.toJson()), flush: true);
    await tmp.rename(file.path);
  }
}
