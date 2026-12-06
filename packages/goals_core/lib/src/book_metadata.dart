import 'package:goals_types/goals_types.dart';

const BOOK_ENTRY_TYPE = 'b';
const BOOK_SECTION_ENTRY_TYPE = 'bS';

/// Marks a goal as a book (e.g. a textbook created from a syllabus).
class BookLogEntry extends GoalLogEntry {
  static const FIRST_VERSION = 1;

  const BookLogEntry({
    required super.id,
    required super.creationTime,
    super.path,
  });

  @override
  List<Object?> get props => [id, creationTime];

  static BookLogEntry fromJsonMap(dynamic json, int? version) {
    if (json is! Map) {
      throw Exception('Invalid data: $json is not a map');
    }
    return BookLogEntry(
      id: json[GoalLogEntry.ID_JSON_KEY],
      creationTime: DateTime.fromMillisecondsSinceEpoch(
          json[GoalLogEntry.CREATION_TIME_JSON_KEY]!),
      path: json[GoalLogEntry.PATH_JSON_KEY]?.cast<String>(),
    );
  }

  @override
  Map<String, dynamic> toJsonMap() {
    return {
      ...super.toJsonMap(),
      GoalLogEntry.TYPE_JSON_KEY: BOOK_ENTRY_TYPE,
    };
  }
}

class BookSectionLogEntry extends GoalLogEntry {
  static const FIRST_VERSION = 1;
  static const START_PAGE_JSON_KEY = 'sP';
  static const END_PAGE_JSON_KEY = 'eP';
  static const START_PAGE_FORMAT_JSON_KEY = 'sPF';
  static const END_PAGE_FORMAT_JSON_KEY = 'ePF';
  static const BOOK_GOAL_ID_JSON_KEY = 'bI';

  final int startPage;
  final int? endPage;
  final String startPageFormat;
  final String? endPageFormat;
  final String? bookGoalId;

  const BookSectionLogEntry({
    required super.id,
    required super.creationTime,
    required this.startPage,
    this.endPage,
    this.startPageFormat = 'arabic',
    this.endPageFormat,
    this.bookGoalId,
    super.path,
  });

  @override
  List<Object?> get props => [
        id,
        creationTime,
        startPage,
        endPage,
        startPageFormat,
        endPageFormat,
        bookGoalId
      ];

  // Older sections can store either page number as a numeric string.
  static int _parsePage(Object? value) =>
      value is int ? value : int.parse(value.toString());

  static BookSectionLogEntry fromJsonMap(dynamic json, int? version) {
    if (json is! Map) {
      throw Exception('Invalid data: $json is not a map');
    }
    final endPage = json[END_PAGE_JSON_KEY];
    return BookSectionLogEntry(
      id: json[GoalLogEntry.ID_JSON_KEY],
      creationTime: DateTime.fromMillisecondsSinceEpoch(
          json[GoalLogEntry.CREATION_TIME_JSON_KEY]!),
      startPage: _parsePage(json[START_PAGE_JSON_KEY]),
      endPage: endPage == null ? null : _parsePage(endPage),
      startPageFormat:
          json[START_PAGE_FORMAT_JSON_KEY] ?? json['pF'] ?? 'arabic',
      endPageFormat: json[END_PAGE_FORMAT_JSON_KEY],
      bookGoalId: json[BOOK_GOAL_ID_JSON_KEY],
      path: json[GoalLogEntry.PATH_JSON_KEY]?.cast<String>(),
    );
  }

  @override
  Map<String, dynamic> toJsonMap() {
    return {
      ...super.toJsonMap(),
      GoalLogEntry.TYPE_JSON_KEY: BOOK_SECTION_ENTRY_TYPE,
      START_PAGE_JSON_KEY: startPage,
      if (endPage != null) END_PAGE_JSON_KEY: endPage,
      START_PAGE_FORMAT_JSON_KEY: startPageFormat,
      if (endPageFormat != null) END_PAGE_FORMAT_JSON_KEY: endPageFormat,
      if (bookGoalId != null) BOOK_GOAL_ID_JSON_KEY: bookGoalId,
    };
  }
}

class BookLogEntryModule implements LogEntryModule {
  @override
  GoalLogEntry? fromJsonMap(dynamic json, int? version) {
    if (json is Map &&
        json[GoalLogEntry.TYPE_JSON_KEY] == BOOK_SECTION_ENTRY_TYPE) {
      return BookSectionLogEntry.fromJsonMap(json, version);
    }
    if (json is Map && json[GoalLogEntry.TYPE_JSON_KEY] == BOOK_ENTRY_TYPE) {
      return BookLogEntry.fromJsonMap(json, version);
    }
    return null;
  }
}
