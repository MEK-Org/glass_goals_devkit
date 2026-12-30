/// Block-Tree Document JSON, version 1 (MEK-Org/glass_goals_devkit#86).
///
/// A document is stored as a canonical JSON string inside the existing
/// `DocumentContentsEntry` text payload:
///
///     {"format":"gg-doc","v":1,"blocks":[...]}
///
/// Legacy Markdown documents stay readable: anything that is not a JSON object
/// whose `format` is `"gg-doc"` is not a Block-Tree document. A gg-doc with an
/// integer `v` above 1 raises [UnsupportedBlockTreeDocumentVersionException],
/// and a malformed v1 gg-doc raises [InvalidBlockTreeDocumentException], so
/// neither is ever mistaken for Markdown text.
///
/// The TypeScript twin is `packages/goals-types/src/block-tree-document.ts`.
/// Both check structure against one schema (Zod there, its generated JSON
/// Schema here) and then run the same checks JSON Schema cannot express. For
/// a document with one problem both report the same JSON-pointer `path`; the
/// shared fixtures in `test/fixtures/block_tree_document_v1/` pin that parity.
///
/// Offsets are UTF-16 code units, matching both a Dart `String` and a JS
/// `string`. Whole numbers written with a fraction or exponent (`2.0`, `1e1`)
/// read as integers, as they must on the JS side and on the web.
library;

import 'dart:convert' show jsonDecode, jsonEncode;

import 'package:equatable/equatable.dart' show Equatable;
import 'package:json_schema_builder/json_schema_builder.dart'
    show Schema, SchemaValidation, ValidationErrorType;

import 'block_tree_document_schema.g.dart';

const blockTreeDocumentFormat = 'gg-doc';
const blockTreeDocumentVersion = 1;

/// The kind segments a block or inline goal reference path ends in.
const docReferenceKinds = ['comp', 'name', 'item', 'tree', 'citation'];

// ---------------------------------------------------------------- errors

/// A gg-doc that cannot be read as a version-1 Block-Tree document.
sealed class BlockTreeDocumentException implements Exception {
  const BlockTreeDocumentException();
  String get message;

  @override
  String toString() => '$runtimeType: $message';
}

/// A gg-doc written by a newer format version than this reader knows.
final class UnsupportedBlockTreeDocumentVersionException
    extends BlockTreeDocumentException {
  final int version;
  const UnsupportedBlockTreeDocumentVersionException(this.version);

  @override
  String get message => 'Block-Tree document version $version is newer than '
      'the supported version $blockTreeDocumentVersion';
}

/// A gg-doc whose structure breaks the version-1 schema at [path].
final class InvalidBlockTreeDocumentException
    extends BlockTreeDocumentException {
  /// JSON pointer to the first invalid value, `''` for the envelope.
  final String path;
  final String reason;
  const InvalidBlockTreeDocumentException(this.path, this.reason);

  @override
  String get message => 'Invalid Block-Tree document at "$path": $reason';
}

// ---------------------------------------------------------------- model

/// A version-1 Block-Tree document.
final class BlockTreeDocument extends Equatable {
  final List<DocBlock> blocks;
  const BlockTreeDocument(this.blocks);

  /// Validates a decoded JSON value; see [parseBlockTreeDocument].
  factory BlockTreeDocument.fromJson(Object? json) =>
      parseBlockTreeDocument(json);

  Map<String, Object?> toJson() => {
        'format': blockTreeDocumentFormat,
        'v': blockTreeDocumentVersion,
        'blocks': [for (final block in blocks) block.toJson()],
      };

  /// The canonical JSON string; see [encodeBlockTreeDocument].
  String encode() => encodeBlockTreeDocument(this);

  @override
  List<Object?> get props => [blocks];
}

/// A block of a document, a quote, or a list item.
sealed class DocBlock extends Equatable {
  const DocBlock();
  Map<String, Object?> toJson();
}

final class DocParagraph extends DocBlock {
  final DocRichText text;

  /// Whole-paragraph indentation level, at least 1. Omitted when unindented.
  final int? indent;
  const DocParagraph(this.text, {this.indent});

  @override
  Map<String, Object?> toJson() => {
        't': 'paragraph',
        'text': text.toJson(),
        if (indent != null) 'indent': indent,
      };

  @override
  List<Object?> get props => [text, indent];
}

final class DocHeading extends DocBlock {
  /// 1 to 6.
  final int level;
  final DocRichText text;
  const DocHeading({required this.level, required this.text});

  @override
  Map<String, Object?> toJson() =>
      {'t': 'heading', 'level': level, 'text': text.toJson()};

  @override
  List<Object?> get props => [level, text];
}

final class DocQuote extends DocBlock {
  final List<DocBlock> blocks;
  const DocQuote(this.blocks);

  @override
  Map<String, Object?> toJson() => {
        't': 'quote',
        'blocks': [for (final block in blocks) block.toJson()],
      };

  @override
  List<Object?> get props => [blocks];
}

final class DocList extends DocBlock {
  final bool ordered;

  /// The first item's number, at least 1. Only an ordered list has one.
  final int? start;
  final List<DocListItem> items;
  const DocList({required this.ordered, this.start, required this.items});

  @override
  Map<String, Object?> toJson() => {
        't': 'list',
        'ordered': ordered,
        if (start != null) 'start': start,
        'items': [for (final item in items) item.toJson()],
      };

  @override
  List<Object?> get props => [ordered, start, items];
}

final class DocListItem extends Equatable {
  final List<DocBlock> blocks;
  const DocListItem(this.blocks);

  Map<String, Object?> toJson() => {
        'blocks': [for (final block in blocks) block.toJson()],
      };

  @override
  List<Object?> get props => [blocks];
}

final class DocCode extends DocBlock {
  final String text;
  final String? lang;
  const DocCode(this.text, {this.lang});

  @override
  Map<String, Object?> toJson() =>
      {'t': 'code', 'text': text, if (lang != null) 'lang': lang};

  @override
  List<Object?> get props => [text, lang];
}

final class DocRule extends DocBlock {
  const DocRule();

  @override
  Map<String, Object?> toJson() => {'t': 'hr'};

  @override
  List<Object?> get props => const [];
}

final class DocTable extends DocBlock {
  final List<DocRichText> header;

  /// Each row has one cell per [header] column.
  final List<List<DocRichText>> rows;
  const DocTable({required this.header, required this.rows});

  @override
  Map<String, Object?> toJson() => {
        't': 'table',
        'header': [for (final cell in header) cell.toJson()],
        'rows': [
          for (final row in rows) [for (final cell in row) cell.toJson()],
        ],
      };

  @override
  List<Object?> get props => [header, rows];
}

final class DocImage extends DocBlock {
  final String url;
  final String? alt;
  const DocImage(this.url, {this.alt});

  @override
  Map<String, Object?> toJson() =>
      {'t': 'image', 'url': url, if (alt != null) 'alt': alt};

  @override
  List<Object?> get props => [url, alt];
}

/// A PDF, drawn from page [startPage] to page [endPage] (1-based, inclusive).
/// A null bound runs to that end of the document.
final class DocPdf extends DocBlock {
  final String url;
  final String? alt;
  final int? startPage;
  final int? endPage;
  const DocPdf(this.url, {this.alt, this.startPage, this.endPage});

  @override
  Map<String, Object?> toJson() => {
        't': 'pdf',
        'url': url,
        if (alt != null) 'alt': alt,
        if (startPage != null) 'startPage': startPage,
        if (endPage != null) 'endPage': endPage,
      };

  @override
  List<Object?> get props => [url, alt, startPage, endPage];
}

/// A video, played from [startTime] to [endTime] seconds. A null bound runs
/// to that end of the video.
final class DocVideo extends DocBlock {
  final String url;
  final String? alt;
  final double? startTime;
  final double? endTime;
  const DocVideo(this.url, {this.alt, this.startTime, this.endTime});

  @override
  Map<String, Object?> toJson() =>
      _clipJson('video', url, alt, startTime, endTime);

  @override
  List<Object?> get props => [url, alt, startTime, endTime];
}

/// An audio recording, played from [startTime] to [endTime] seconds. A null
/// bound runs to that end of the recording.
final class DocAudio extends DocBlock {
  final String url;
  final String? alt;
  final double? startTime;
  final double? endTime;
  const DocAudio(this.url, {this.alt, this.startTime, this.endTime});

  @override
  Map<String, Object?> toJson() =>
      _clipJson('audio', url, alt, startTime, endTime);

  @override
  List<Object?> get props => [url, alt, startTime, endTime];
}

Map<String, Object?> _clipJson(String t, String url, String? alt,
        double? startTime, double? endTime) =>
    {
      't': t,
      'url': url,
      if (alt != null) 'alt': alt,
      if (startTime != null) 'startTime': _jsonSeconds(startTime),
      if (endTime != null) 'endTime': _jsonSeconds(endTime),
    };

/// A block-level goal reference, `gg://<goal>/…/<kind>`.
final class DocRef extends DocBlock {
  final String path;
  final String? summary;
  const DocRef(this.path, {this.summary});

  @override
  Map<String, Object?> toJson() =>
      {'t': 'ref', 'path': path, if (summary != null) 'summary': summary};

  @override
  List<Object?> get props => [path, summary];
}

/// Text with styled ranges ([marks]) and zero-width points ([embeds]).
final class DocRichText extends Equatable {
  final String s;
  final List<DocMark> marks;

  /// Ordered by offset; embeds at one offset keep their order.
  final List<DocEmbed> embeds;
  const DocRichText(this.s, {this.marks = const [], this.embeds = const []});

  Map<String, Object?> toJson() => {
        's': s,
        if (marks.isNotEmpty) 'marks': [for (final m in marks) m.toJson()],
        if (embeds.isNotEmpty) 'embeds': [for (final e in embeds) e.toJson()],
      };

  @override
  List<Object?> get props => [s, marks, embeds];
}

enum DocMarkKind {
  bold('bold'),
  italics('italics'),
  strikethrough('strikethrough'),
  code('code'),
  underline('underline'),
  link('link'),

  /// The source of the characters covered; see [DocSource].
  src('src');

  final String json;
  const DocMarkKind(this.json);
}

/// Where text came from: a place in a source document. [source] is the
/// string today's page and timestamp markers carry — `gg://a/<asset>` for an
/// asset (a PDF or a video), or the citation series of a cited work.
///
/// - An asset PDF page has a 1-based [pdfPage] and may name its printed
///   [page] and the [box] of the block on that page the text came from.
/// - An asset video moment has a [time] in seconds and no page.
/// - A citation series has a printed [page] only.
final class DocSource extends Equatable {
  final String source;
  final int? pdfPage;
  final String? page;
  final double? time;
  final DocBox? box;
  const DocSource(this.source,
      {this.pdfPage, this.page, this.time, this.box});

  /// This source without its [box]: what a page or time chip points at.
  DocSource get withoutBox => box == null
      ? this
      : DocSource(source, pdfPage: pdfPage, page: page, time: time);

  Map<String, Object?> toJson() => {
        'source': source,
        if (pdfPage != null) 'pdfPage': pdfPage,
        if (page != null) 'page': page,
        if (time != null) 'time': _jsonSeconds(time!),
        if (box != null) 'box': box!.toJson(),
      };

  @override
  List<Object?> get props => [source, pdfPage, page, time, box];
}

/// The block of a PDF page that text came from, as fractions of the page from
/// its top left: each edge from 0 to 1, with [left] < [right] and
/// [top] < [bottom]. Stored as `[left, top, right, bottom]`. Page and time
/// chips ignore it.
final class DocBox extends Equatable {
  final double left;
  final double top;
  final double right;
  final double bottom;
  const DocBox(this.left, this.top, this.right, this.bottom);

  List<num> toJson() => [
        _jsonSeconds(left),
        _jsonSeconds(top),
        _jsonSeconds(right),
        _jsonSeconds(bottom),
      ];

  @override
  List<Object?> get props => [left, top, right, bottom];
}

/// A styled range `[a, b)`. Only a [DocMarkKind.link] has an [href], and
/// only a [DocMarkKind.src] has a [source].
///
/// A src mark gives the source of the characters it covers. Src marks of the
/// same [DocSource.source] never overlap, so each character has at most one
/// attribution per source; marks of different sources may overlap (a casebook
/// PDF page and a reporter's star page on the same text). Page and time chips
/// are not stored: renderers derive them where a source's attribution changes
/// ([deriveDocSeams]).
final class DocMark extends Equatable {
  final DocMarkKind kind;
  final int a;
  final int b;
  final String? href;
  final DocSource? source;
  const DocMark(this.kind, this.a, this.b, {this.href, this.source});

  /// A src mark: [source] is where the text in `[a, b)` came from.
  const DocMark.src(this.a, this.b, DocSource this.source)
      : kind = DocMarkKind.src,
        href = null;

  Map<String, Object?> toJson() => {
        'k': kind.json,
        'a': a,
        'b': b,
        if (href != null) 'href': href,
        if (source != null) ...source!.toJson(),
      };

  @override
  List<Object?> get props => [kind, a, b, href, source];
}

/// A zero-width point at offset [at] of a [DocRichText].
sealed class DocEmbed extends Equatable {
  final int at;
  const DocEmbed(this.at);
  Map<String, Object?> toJson();
}

final class DocRefEmbed extends DocEmbed {
  final String path;
  final String? summary;
  const DocRefEmbed(super.at, this.path, {this.summary});

  @override
  Map<String, Object?> toJson() => {
        'k': 'ref',
        'at': at,
        'path': path,
        if (summary != null) 'summary': summary,
      };

  @override
  List<Object?> get props => [at, path, summary];
}

final class DocHighlightStart extends DocEmbed {
  final String id;
  const DocHighlightStart(super.at, this.id);

  @override
  Map<String, Object?> toJson() => {'k': 'hl-start', 'at': at, 'id': id};

  @override
  List<Object?> get props => [at, id];
}

final class DocHighlightEnd extends DocEmbed {
  final String id;
  const DocHighlightEnd(super.at, this.id);

  @override
  Map<String, Object?> toJson() => {'k': 'hl-end', 'at': at, 'id': id};

  @override
  List<Object?> get props => [at, id];
}

/// A note covering no text. A footnote is a note too: its kind and label live
/// on the note goal (`DocNoteLogEntry`), not in the document.
final class DocNotePoint extends DocEmbed {
  final String goal;
  const DocNotePoint(super.at, this.goal);

  @override
  Map<String, Object?> toJson() => {'k': 'note', 'at': at, 'goal': goal};

  @override
  List<Object?> get props => [at, goal];
}

/// Opens a ranged note: it covers the text up to the [DocNoteEnd] with the
/// same id. A start or end whose partner is not in the document is inert and
/// tints nothing. A split note gets a complete range on each side, both
/// pointing at the same note goal.
final class DocNoteStart extends DocEmbed {
  final String id;
  final String goal;
  const DocNoteStart(super.at, {required this.id, required this.goal});

  @override
  Map<String, Object?> toJson() =>
      {'k': 'note-start', 'at': at, 'id': id, 'goal': goal};

  @override
  List<Object?> get props => [at, id, goal];
}

final class DocNoteEnd extends DocEmbed {
  final String id;
  final String goal;
  const DocNoteEnd(super.at, {required this.id, required this.goal});

  @override
  Map<String, Object?> toJson() =>
      {'k': 'note-end', 'at': at, 'id': id, 'goal': goal};

  @override
  List<Object?> get props => [at, id, goal];
}

// ------------------------------------------------------------ validation
//
// json_schema_builder checks every key, type, range and pattern against
// block_tree_document_schema.g.dart, the Draft 2020-12 JSON Schema generated
// from the Zod schema in the TypeScript twin. The readers below then build
// the model with plain casts and run the checks JSON Schema cannot express,
// mirroring the twin's `superRefine` checks: offsets measured against the
// text, surrogate pairs, embed order, src marks of one source that never
// overlap, the source-field rules of a src mark, a list `start` only on an ordered list,
// table row widths and media ranges.

const _maxSafeInteger = 9007199254740991;

/// Seconds (or a box edge) as JSON writes them on the JS side: whole values
/// without a fraction, so both languages encode the same bytes. A value too large to be
/// an integer (or not finite) is left as it is for validation to reject.
num _jsonSeconds(double seconds) => seconds.isFinite &&
        seconds.abs() <= _maxSafeInteger &&
        seconds == seconds.truncateToDouble()
    ? seconds.toInt()
    : seconds;

Never _invalid(String path, String reason) =>
    throw InvalidBlockTreeDocumentException(path, reason);

typedef _Json = Map<String, Object?>;

/// The structure of a version-1 document. `$schema` is dropped because
/// `validateSync` would have to fetch the Draft 2020-12 meta-schema it names.
final _schema = Schema.fromMap(
    (jsonDecode(blockTreeDocumentSchemaJson) as _Json)..remove(r'$schema'));

final _requiredProperty = RegExp(r'^Required property "(.*)" is missing$');

/// Throws for the first structural problem in [document], at the JSON pointer
/// the Zod schema reports for it.
void _validateStructure(_Json document) {
  final errors = _schema.validateSync(document);
  if (errors.isEmpty) return;
  final error = errors.first;
  var path = error.path;
  if (error.error == ValidationErrorType.requiredPropertyMissing) {
    // Reported at the object; Zod reports the missing member.
    path = [...path, _requiredProperty.firstMatch(error.details!)!.group(1)!];
  } else if (error.error == ValidationErrorType.additionalPropertyNotAllowed) {
    // Reported at the member; Zod reports the object with the unknown key.
    path = path.sublist(0, path.length - 1);
  }
  _invalid(path.map((segment) => '/$segment').join(),
      error.details ?? error.error.name);
}

/// [value] as a whole number in the IEEE-754 safe-integer range, or null.
int? _safeInteger(Object? value) {
  if (value is int) {
    return value >= -_maxSafeInteger && value <= _maxSafeInteger ? value : null;
  }
  if (value is double &&
      value.isFinite &&
      value == value.truncateToDouble() &&
      value.abs() <= _maxSafeInteger) {
    return value.toInt();
  }
  return null;
}

/// A validated integer. JSON may write it as `2.0` or `-0`.
int _int(Object? value) => (value as num).toInt();
int? _optionalInt(Object? value) => value == null ? null : _int(value);

/// Validated seconds. Only a Dart caller can build NaN, which JSON Schema
/// range checks let through.
double _seconds(_Json object, String key, String path) {
  final seconds = (object[key] as num).toDouble();
  if (seconds.isNaN) _invalid('$path/$key', 'expected a number');
  return seconds == 0 ? 0.0 : seconds;
}

double? _optionalSeconds(_Json object, String key, String path) =>
    object[key] == null ? null : _seconds(object, key, path);

bool _isHighSurrogate(int unit) => unit >= 0xD800 && unit <= 0xDBFF;
bool _isLowSurrogate(int unit) => unit >= 0xDC00 && unit <= 0xDFFF;

/// The offset of the first unpaired surrogate in [s], or -1.
int _unpairedSurrogate(String s) {
  for (var i = 0; i < s.length; i++) {
    final unit = s.codeUnitAt(i);
    if (_isHighSurrogate(unit)) {
      if (i + 1 < s.length && _isLowSurrogate(s.codeUnitAt(i + 1))) {
        i++;
        continue;
      }
      return i;
    }
    if (_isLowSurrogate(unit)) return i;
  }
  return -1;
}

/// Whether [offset] falls between the two halves of a surrogate pair.
bool _splitsSurrogatePair(String s, int offset) =>
    offset > 0 &&
    offset < s.length &&
    _isHighSurrogate(s.codeUnitAt(offset - 1)) &&
    _isLowSurrogate(s.codeUnitAt(offset));

const _assetSourcePrefix = 'gg://a/';

/// The source fields of a src mark, first problem only. An asset
/// (`gg://a/<id>`) has exactly one of a positive `pdfPage` (with an optional
/// printed `page`) or a `time` (with no page); any other source is a citation
/// series with a printed `page` and neither `pdfPage` nor `time`. Only a
/// `pdfPage` source may have a `box`, with left < right and top < bottom.
DocSource _readSource(_Json object, String path) {
  final source = object['source'] as String;
  final pdfPage = _optionalInt(object['pdfPage']);
  final page = object['page'] as String?;
  final time = _optionalSeconds(object, 'time', path);
  if (source.startsWith(_assetSourcePrefix)) {
    if (source.length == _assetSourcePrefix.length) {
      _invalid('$path/source', 'expected an asset id after gg://a/');
    } else if (pdfPage == null && time == null) {
      _invalid('$path/pdfPage',
          'an asset source (gg://a/…) needs a pdfPage or a time');
    } else if (pdfPage != null && time != null) {
      _invalid('$path/time', 'a source has a pdfPage or a time, not both');
    } else if (time != null && page != null) {
      _invalid('$path/page', 'a time source has no printed page');
    }
  } else if (pdfPage != null) {
    _invalid('$path/pdfPage', 'only an asset source (gg://a/…) has a pdfPage');
  } else if (time != null) {
    _invalid('$path/time', 'only an asset source (gg://a/…) has a time');
  } else if (page == null) {
    _invalid('$path/page', 'a citation source needs a printed page');
  }
  if (object['box'] != null && pdfPage == null) {
    _invalid('$path/box', 'only a PDF page source (pdfPage) has a box');
  }
  final box = _readBox(object['box'], path);
  return DocSource(source, pdfPage: pdfPage, page: page, time: time, box: box);
}

/// A validated `[left, top, right, bottom]` box, or null when absent. The
/// schema has checked four numbers from 0 to 1; NaN, which only a Dart caller
/// can build, fails the ordering check.
DocBox? _readBox(Object? value, String path) {
  if (value == null) return null;
  double edge(Object? n) {
    final d = (n as num).toDouble();
    return d == 0 ? 0.0 : d;
  }

  final edges = value as List<Object?>;
  final box = DocBox(edge(edges[0]), edge(edges[1]), edge(edges[2]),
      edge(edges[3]));
  if (!(box.left < box.right && box.top < box.bottom)) {
    _invalid('$path/box', 'expected left < right and top < bottom');
  }
  return box;
}

final _markKinds = {for (final kind in DocMarkKind.values) kind.json: kind};

DocEmbed _readEmbed(_Json object, int at) {
  switch (object['k']) {
    case 'ref':
      return DocRefEmbed(at, object['path'] as String,
          summary: object['summary'] as String?);
    case 'hl-start':
      return DocHighlightStart(at, object['id'] as String);
    case 'hl-end':
      return DocHighlightEnd(at, object['id'] as String);
    case 'note':
      return DocNotePoint(at, object['goal'] as String);
    case 'note-start':
      return DocNoteStart(at,
          id: object['id'] as String, goal: object['goal'] as String);
    default: // 'note-end'
      return DocNoteEnd(at,
          id: object['id'] as String, goal: object['goal'] as String);
  }
}

DocRichText _readRichText(Object? value, String path) {
  final object = value as _Json;
  final s = object['s'] as String;
  final unpaired = _unpairedSurrogate(s);
  if (unpaired >= 0) _invalid('$path/s', 'unpaired surrogate at $unpaired');
  int offset(_Json item, String key, String itemPath) {
    final value = _int(item[key]);
    if (value > s.length) {
      _invalid('$itemPath/$key', 'expected an offset in [0, ${s.length}]');
    }
    return value;
  }

  final rawMarks = object['marks'] as List<Object?>? ?? const [];
  // The Zod twin checks each mark's own fields while parsing structure,
  // before any offset is measured against the text.
  final sources = [
    for (var i = 0; i < rawMarks.length; i++)
      (rawMarks[i] as _Json)['k'] == DocMarkKind.src.json
          ? _readSource(rawMarks[i] as _Json, '$path/marks/$i')
          : null,
  ];
  final marks = <DocMark>[];
  for (var i = 0; i < rawMarks.length; i++) {
    final mark = rawMarks[i] as _Json;
    final markPath = '$path/marks/$i';
    final a = offset(mark, 'a', markPath);
    final b = offset(mark, 'b', markPath);
    if (a >= b) _invalid('$markPath/b', 'expected a < b');
    if (_splitsSurrogatePair(s, a)) {
      _invalid('$markPath/a', 'splits a surrogate pair');
    }
    if (_splitsSurrogatePair(s, b)) {
      _invalid('$markPath/b', 'splits a surrogate pair');
    }
    final source = sources[i];
    if (source != null) {
      for (var j = 0; j < i; j++) {
        final other = marks[j];
        if (other.source?.source == source.source &&
            a < other.b &&
            other.a < b) {
          _invalid('$markPath/a', 'overlaps the src mark at marks/$j');
        }
      }
    }
    marks.add(DocMark(_markKinds[mark['k']]!, a, b,
        href: mark['href'] as String?, source: source));
  }
  final rawEmbeds = object['embeds'] as List<Object?>? ?? const [];
  final embeds = <DocEmbed>[];
  for (var i = 0; i < rawEmbeds.length; i++) {
    final embed = rawEmbeds[i] as _Json;
    final embedPath = '$path/embeds/$i';
    final at = offset(embed, 'at', embedPath);
    if (_splitsSurrogatePair(s, at)) {
      _invalid('$embedPath/at', 'splits a surrogate pair');
    }
    if (i > 0 && at < embeds[i - 1].at) {
      _invalid('$embedPath/at', 'embeds must be ordered by offset');
    }
    embeds.add(_readEmbed(embed, at));
  }
  return DocRichText(s, marks: marks, embeds: embeds);
}

List<DocBlock> _readBlocks(Object? value, String path) {
  final blocks = value as List<Object?>;
  return [
    for (var i = 0; i < blocks.length; i++) _readBlock(blocks[i], '$path/$i'),
  ];
}

/// The fields a video and an audio block share.
({String url, String? alt, double? startTime, double? endTime}) _readClip(
    _Json object, String path) {
  final startTime = _optionalSeconds(object, 'startTime', path);
  final endTime = _optionalSeconds(object, 'endTime', path);
  if (endTime != null && endTime <= (startTime ?? 0)) {
    _invalid('$path/endTime', 'expected endTime after startTime');
  }
  return (
    url: object['url'] as String,
    alt: object['alt'] as String?,
    startTime: startTime,
    endTime: endTime,
  );
}

DocBlock _readBlock(Object? value, String path) {
  final object = value as _Json;
  switch (object['t']) {
    case 'paragraph':
      return DocParagraph(
        _readRichText(object['text'], '$path/text'),
        indent: _optionalInt(object['indent']),
      );
    case 'heading':
      return DocHeading(
          level: _int(object['level']),
          text: _readRichText(object['text'], '$path/text'));
    case 'quote':
      return DocQuote(_readBlocks(object['blocks'], '$path/blocks'));
    case 'list':
      final ordered = object['ordered'] as bool;
      final start = _optionalInt(object['start']);
      if (start != null && !ordered) {
        _invalid('$path/start', 'only an ordered list has a start');
      }
      final items = object['items'] as List<Object?>;
      return DocList(ordered: ordered, start: start, items: [
        for (var i = 0; i < items.length; i++)
          DocListItem(_readBlocks(
              (items[i] as _Json)['blocks'], '$path/items/$i/blocks')),
      ]);
    case 'code':
      return DocCode(object['text'] as String, lang: object['lang'] as String?);
    case 'hr':
      return const DocRule();
    case 'table':
      final rawHeader = object['header'] as List<Object?>;
      final rawRows = object['rows'] as List<Object?>;
      for (var r = 0; r < rawRows.length; r++) {
        if ((rawRows[r] as List<Object?>).length != rawHeader.length) {
          _invalid('$path/rows/$r', 'expected ${rawHeader.length} cells');
        }
      }
      return DocTable(header: [
        for (var i = 0; i < rawHeader.length; i++)
          _readRichText(rawHeader[i], '$path/header/$i'),
      ], rows: [
        for (var r = 0; r < rawRows.length; r++)
          [
            for (final (c, cell) in (rawRows[r] as List<Object?>).indexed)
              _readRichText(cell, '$path/rows/$r/$c'),
          ],
      ]);
    case 'image':
      return DocImage(object['url'] as String, alt: object['alt'] as String?);
    case 'pdf':
      final startPage = _optionalInt(object['startPage']);
      final endPage = _optionalInt(object['endPage']);
      if (startPage != null && endPage != null && endPage < startPage) {
        _invalid('$path/endPage', 'expected endPage >= startPage');
      }
      return DocPdf(object['url'] as String,
          alt: object['alt'] as String?,
          startPage: startPage,
          endPage: endPage);
    case 'video':
      final clip = _readClip(object, path);
      return DocVideo(clip.url,
          alt: clip.alt, startTime: clip.startTime, endTime: clip.endTime);
    case 'audio':
      final clip = _readClip(object, path);
      return DocAudio(clip.url,
          alt: clip.alt, startTime: clip.startTime, endTime: clip.endTime);
    default: // 'ref'
      return DocRef(object['path'] as String,
          summary: object['summary'] as String?);
  }
}

// ------------------------------------------------------------- public API

/// Validates a decoded JSON value as a version-1 Block-Tree document.
///
/// Throws [UnsupportedBlockTreeDocumentVersionException] for a gg-doc with an
/// integer `v` above 1, and [InvalidBlockTreeDocumentException] for anything
/// else that is not a valid version-1 gg-doc (including a value with no
/// `"format": "gg-doc"`).
BlockTreeDocument parseBlockTreeDocument(Object? value) {
  if (value is! Map<String, Object?>) _invalid('', 'expected an object');
  if (value['format'] != blockTreeDocumentFormat) {
    _invalid('/format', 'expected "$blockTreeDocumentFormat"');
  }
  final version = _safeInteger(value['v']);
  if (version != null && version > blockTreeDocumentVersion) {
    throw UnsupportedBlockTreeDocumentVersionException(version);
  }
  _validateStructure(value);
  return BlockTreeDocument(_readBlocks(value['blocks'], '/blocks'));
}

/// Whether [raw], after JSON whitespace, opens a JSON object.
bool _opensJsonObject(String raw) {
  for (var i = 0; i < raw.length; i++) {
    final c = raw[i];
    if (c == ' ' || c == '\t' || c == '\n' || c == '\r') continue;
    return c == '{';
  }
  return false;
}

/// Reads stored document contents as a Block-Tree document.
///
/// Returns null when [raw] is not a gg-doc at all — not JSON, not a JSON
/// object, or an object without `"format": "gg-doc"` — so the caller reads it
/// as legacy Markdown. Throws [UnsupportedBlockTreeDocumentVersionException]
/// or [InvalidBlockTreeDocumentException] for a gg-doc this reader cannot
/// accept; such contents must not be shown or edited as Markdown text.
BlockTreeDocument? tryDecodeBlockTreeDocument(String raw) {
  if (!_opensJsonObject(raw)) return null;
  final Object? value;
  try {
    value = jsonDecode(raw);
  } on FormatException {
    return null;
  }
  if (value is! Map<String, Object?> ||
      value['format'] != blockTreeDocumentFormat) {
    return null;
  }
  return parseBlockTreeDocument(value);
}

/// Whether [raw] is a valid version-1 Block-Tree document. Never throws.
bool isBlockTreeDocument(String raw) {
  try {
    return tryDecodeBlockTreeDocument(raw) != null;
  } on BlockTreeDocumentException {
    return false;
  }
}

/// The canonical JSON string of [document]: compact, keys in schema order,
/// optional fields omitted when absent, empty `marks`/`embeds` omitted.
/// Throws [InvalidBlockTreeDocumentException] when [document] breaks the
/// schema (for example a mark past the end of its text), so an invalid
/// document is never stored.
String encodeBlockTreeDocument(BlockTreeDocument document) =>
    jsonEncode(parseBlockTreeDocument(document.toJson()).toJson());

/// The canonical JSON string of a version-1 document holding [blocks].
String encodeBlocks(List<DocBlock> blocks) =>
    encodeBlockTreeDocument(BlockTreeDocument(blocks));
