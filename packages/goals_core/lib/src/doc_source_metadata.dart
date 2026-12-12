import 'package:goals_types/goals_types.dart';
import 'model.dart';

const DOC_SHOWN_SOURCES_ENTRY_TYPE = 'dSS';

/// Which sources' page and time chips a document goal draws. Each string is
/// a `source` as in a gg-doc src mark (`DocSource.source`). The newest entry
/// on a goal wins; an empty list, like no entry at all, shows none. Renderers
/// pass [getDocShownSources] to `deriveDocSeams`. Decoded by
/// `DocNoteLogEntryModule`, so apps that register it need nothing new.
class DocShownSourcesLogEntry extends GoalLogEntry {
  static const FIRST_VERSION = 1;
  static const SOURCES_JSON_KEY = 'src';

  final List<String> sources;

  const DocShownSourcesLogEntry({
    required super.id,
    required super.creationTime,
    required this.sources,
    super.path,
  });

  @override
  List<Object?> get props => [id, creationTime, sources, path];

  static DocShownSourcesLogEntry fromJsonMap(dynamic json, int? version) {
    if (json is! Map) {
      throw Exception('Invalid data: $json is not a map');
    }
    final raw = json[SOURCES_JSON_KEY];
    return DocShownSourcesLogEntry(
      id: json[GoalLogEntry.ID_JSON_KEY],
      creationTime: DateTime.fromMillisecondsSinceEpoch(
          json[GoalLogEntry.CREATION_TIME_JSON_KEY]!),
      // A malformed list reads as showing only the usable sources.
      sources: [
        if (raw is List)
          for (final source in raw)
            if (source is String && source.isNotEmpty) source,
      ],
      path: json[GoalLogEntry.PATH_JSON_KEY]?.cast<String>(),
    );
  }

  @override
  Map<String, dynamic> toJsonMap() {
    return {
      ...super.toJsonMap(),
      GoalLogEntry.TYPE_JSON_KEY: DOC_SHOWN_SOURCES_ENTRY_TYPE,
      SOURCES_JSON_KEY: [...sources],
    };
  }
}

/// The sources whose chips [goal] draws, from its newest
/// [DocShownSourcesLogEntry]; empty when none is set (the default).
Set<String> getDocShownSources(Goal goal) {
  for (final entry in goal.log) {
    if (entry is DocShownSourcesLogEntry) return entry.sources.toSet();
  }
  return const {};
}
