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
/// Both validate in the same order and report the same JSON-pointer `path` for
/// the first problem; the shared fixtures in
/// `test/fixtures/block_tree_document_v1/` pin that parity.
///
/// Offsets are UTF-16 code units, matching both a Dart `String` and a JS
/// `string`. Whole numbers written with a fraction or exponent (`2.0`, `1e1`)
/// read as integers, as they must on the JS side and on the web.
library;

import 'dart:convert' show jsonDecode, jsonEncode;

import 'package:equatable/equatable.dart' show Equatable;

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

/// A child of a [DocList]: an item, or a page/timestamp boundary between two
/// items that keeps the numbering running across it.
sealed class DocListChild {
  Map<String, Object?> toJson();
}

final class DocParagraph extends DocBlock {
  final DocRichText text;
  const DocParagraph(this.text);

  @override
  Map<String, Object?> toJson() => {'t': 'paragraph', 'text': text.toJson()};

  @override
  List<Object?> get props => [text];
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
  final List<DocListChild> items;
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

final class DocListItem extends Equatable implements DocListChild {
  final List<DocBlock> blocks;
  const DocListItem(this.blocks);

  @override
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

/// A block-level page break. An asset series (`gg://a/…`) has a [pdfPage]
/// and may name a printed [page]; a citation series has only a [page].
final class DocPageBreak extends DocBlock implements DocListChild {
  final String source;
  final int? pdfPage;
  final String? page;
  const DocPageBreak({required this.source, this.pdfPage, this.page});

  @override
  Map<String, Object?> toJson() => {
        't': 'page',
        'source': source,
        if (pdfPage != null) 'pdfPage': pdfPage,
        if (page != null) 'page': page,
      };

  @override
  List<Object?> get props => [source, pdfPage, page];
}

/// A block-level moment in a video asset, [time] seconds in.
final class DocTimestamp extends DocBlock implements DocListChild {
  final String source;
  final double time;
  const DocTimestamp({required this.source, required this.time});

  @override
  Map<String, Object?> toJson() =>
      {'t': 'timestamp', 'source': source, 'time': _jsonSeconds(time)};

  @override
  List<Object?> get props => [source, time];
}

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
  link('link');

  final String json;
  const DocMarkKind(this.json);
}

/// A styled range `[a, b)`. Only a [DocMarkKind.link] has an [href].
final class DocMark extends Equatable {
  final DocMarkKind kind;
  final int a;
  final int b;
  final String? href;
  const DocMark(this.kind, this.a, this.b, {this.href});

  Map<String, Object?> toJson() =>
      {'k': kind.json, 'a': a, 'b': b, if (href != null) 'href': href};

  @override
  List<Object?> get props => [kind, a, b, href];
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

final class DocPageEmbed extends DocEmbed {
  final String source;
  final int? pdfPage;
  final String? page;

  /// Drawn as an inline pill where it opens a paragraph, not a rule above it.
  final bool inline;
  const DocPageEmbed(super.at,
      {required this.source, this.pdfPage, this.page, this.inline = false});

  @override
  Map<String, Object?> toJson() => {
        'k': 'page',
        'at': at,
        'source': source,
        if (pdfPage != null) 'pdfPage': pdfPage,
        if (page != null) 'page': page,
        if (inline) 'inline': true,
      };

  @override
  List<Object?> get props => [at, source, pdfPage, page, inline];
}

final class DocTimestampEmbed extends DocEmbed {
  final String source;
  final double time;
  final bool inline;
  const DocTimestampEmbed(super.at,
      {required this.source, required this.time, this.inline = false});

  @override
  Map<String, Object?> toJson() => {
        'k': 'timestamp',
        'at': at,
        'source': source,
        'time': _jsonSeconds(time),
        if (inline) 'inline': true,
      };

  @override
  List<Object?> get props => [at, source, time, inline];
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

/// Where a note's tint stops after its end moved away with the text.
final class DocNoteStop extends DocEmbed {
  final String id;
  const DocNoteStop(super.at, this.id);

  @override
  Map<String, Object?> toJson() => {'k': 'note-stop', 'at': at, 'id': id};

  @override
  List<Object?> get props => [at, id];
}

// ------------------------------------------------------------ validation

const _maxSafeInteger = 9007199254740991;

/// Seconds as JSON writes them on the JS side: whole values without a
/// fraction, so both languages encode the same bytes. A value too large to be
/// an integer (or not finite) is left as it is for validation to reject.
num _jsonSeconds(double seconds) => seconds.isFinite &&
        seconds.abs() <= _maxSafeInteger &&
        seconds == seconds.truncateToDouble()
    ? seconds.toInt()
    : seconds;

Never _invalid(String path, String reason) =>
    throw InvalidBlockTreeDocumentException(path, reason);

typedef _Json = Map<String, Object?>;

_Json _expectObject(Object? value, String path) {
  if (value is! Map<String, Object?>) _invalid(path, 'expected an object');
  return value;
}

List<Object?> _expectArray(Object? value, String path) {
  if (value is! List<Object?>) _invalid(path, 'expected an array');
  return value;
}

void _expectKeys(_Json object, List<String> allowed, String path) {
  final extra = object.keys.where((key) => !allowed.contains(key)).toList()
    ..sort();
  if (extra.isNotEmpty) _invalid(path, 'unknown keys: ${extra.join(', ')}');
}

String _expectString(_Json object, String key, String path) {
  final value = object[key];
  if (value is! String) _invalid('$path/$key', 'expected a string');
  return value;
}

String _expectNonEmptyString(_Json object, String key, String path) {
  final value = _expectString(object, key, path);
  if (value.isEmpty) _invalid('$path/$key', 'expected a non-empty string');
  return value;
}

String? _optionalNonEmptyString(_Json object, String key, String path) =>
    object.containsKey(key) ? _expectNonEmptyString(object, key, path) : null;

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

int _expectInteger(_Json object, String key, String path, int min,
    [int max = _maxSafeInteger]) {
  final integer = _safeInteger(object[key]);
  if (integer == null) _invalid('$path/$key', 'expected an integer');
  if (integer < min || integer > max) {
    _invalid('$path/$key', 'expected an integer in [$min, $max]');
  }
  return integer;
}

bool _expectBoolean(_Json object, String key, String path) {
  final value = object[key];
  if (value is! bool) _invalid('$path/$key', 'expected a boolean');
  return value;
}

bool _optionalTrue(_Json object, String key, String path) {
  if (!object.containsKey(key)) return false;
  if (object[key] != true) {
    _invalid('$path/$key', 'expected true; omit the key for false');
  }
  return true;
}

double _expectSeconds(_Json object, String key, String path) {
  final value = object[key];
  if (value is! num ||
      !value.isFinite ||
      value < 0 ||
      value > _maxSafeInteger) {
    _invalid('$path/$key', 'expected finite non-negative seconds');
  }
  final seconds = value.toDouble();
  return seconds == 0 ? 0.0 : seconds;
}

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

const _goalId = r'[^/?#\s]+';
final _goalIdPattern = RegExp('^$_goalId\$');
final _referencePathPattern = RegExp(
    '^gg://$_goalId(?:/$_goalId)*/(?:${docReferenceKinds.join('|')})\$');
const _assetSourcePrefix = 'gg://a/';

String _expectReferencePath(_Json object, String key, String path) {
  final value = _expectString(object, key, path);
  if (!_referencePathPattern.hasMatch(value)) {
    _invalid('$path/$key',
        'expected gg://<goal>/…/<${docReferenceKinds.join('|')}>');
  }
  return value;
}

String _expectGoalId(_Json object, String key, String path) {
  final value = _expectString(object, key, path);
  if (!_goalIdPattern.hasMatch(value)) {
    _invalid('$path/$key', 'expected a goal id');
  }
  return value;
}

/// The page fields shared by a page block and a page embed. An asset series
/// (`gg://a/…`) needs a positive `pdfPage` and may name a printed `page`; a
/// citation series needs a printed `page` and has no `pdfPage`.
({String source, int? pdfPage, String? page}) _readPageFields(
    _Json object, String path) {
  final source = _expectNonEmptyString(object, 'source', path);
  if (source.startsWith(_assetSourcePrefix)) {
    if (source.length == _assetSourcePrefix.length) {
      _invalid('$path/source', 'expected an asset id after gg://a/');
    }
    final pdfPage = _expectInteger(object, 'pdfPage', path, 1);
    final page = _optionalNonEmptyString(object, 'page', path);
    return (source: source, pdfPage: pdfPage, page: page);
  }
  if (object.containsKey('pdfPage')) {
    _invalid('$path/pdfPage', 'only an asset series (gg://a/…) has a pdfPage');
  }
  return (
    source: source,
    pdfPage: null,
    page: _expectNonEmptyString(object, 'page', path),
  );
}

String _readTimestampSource(_Json object, String path) {
  final source = _expectString(object, 'source', path);
  if (!source.startsWith(_assetSourcePrefix) ||
      source.length == _assetSourcePrefix.length) {
    _invalid('$path/source', 'expected a video asset source gg://a/<asset>');
  }
  return source;
}

final _markKinds = {for (final kind in DocMarkKind.values) kind.json: kind};

DocMark _readMark(Object? value, String s, String path) {
  final object = _expectObject(value, path);
  final kind = _markKinds[object['k']];
  if (kind == null) _invalid('$path/k', 'unknown mark kind');
  final isLink = kind == DocMarkKind.link;
  _expectKeys(object, isLink ? ['k', 'a', 'b', 'href'] : ['k', 'a', 'b'], path);
  final a = _expectInteger(object, 'a', path, 0, s.length);
  final b = _expectInteger(object, 'b', path, 0, s.length);
  if (a >= b) _invalid('$path/b', 'expected a < b');
  if (_splitsSurrogatePair(s, a)) _invalid('$path/a', 'splits a surrogate pair');
  if (_splitsSurrogatePair(s, b)) _invalid('$path/b', 'splits a surrogate pair');
  return DocMark(kind, a, b,
      href: isLink ? _expectNonEmptyString(object, 'href', path) : null);
}

DocEmbed _readEmbed(Object? value, String s, String path) {
  final object = _expectObject(value, path);
  int at(List<String> keys) {
    _expectKeys(object, keys, path);
    final offset = _expectInteger(object, 'at', path, 0, s.length);
    if (_splitsSurrogatePair(s, offset)) {
      _invalid('$path/at', 'splits a surrogate pair');
    }
    return offset;
  }

  switch (object['k']) {
    case 'ref':
      final offset = at(['k', 'at', 'path', 'summary']);
      final refPath = _expectReferencePath(object, 'path', path);
      final summary = _optionalNonEmptyString(object, 'summary', path);
      return DocRefEmbed(offset, refPath, summary: summary);
    case 'page':
      final offset = at(['k', 'at', 'source', 'pdfPage', 'page', 'inline']);
      final fields = _readPageFields(object, path);
      final inline = _optionalTrue(object, 'inline', path);
      return DocPageEmbed(offset,
          source: fields.source,
          pdfPage: fields.pdfPage,
          page: fields.page,
          inline: inline);
    case 'timestamp':
      final offset = at(['k', 'at', 'source', 'time', 'inline']);
      final source = _readTimestampSource(object, path);
      final time = _expectSeconds(object, 'time', path);
      final inline = _optionalTrue(object, 'inline', path);
      return DocTimestampEmbed(offset,
          source: source, time: time, inline: inline);
    case 'hl-start':
      final offset = at(['k', 'at', 'id']);
      return DocHighlightStart(
          offset, _expectNonEmptyString(object, 'id', path));
    case 'hl-end':
      final offset = at(['k', 'at', 'id']);
      return DocHighlightEnd(offset, _expectNonEmptyString(object, 'id', path));
    case 'note':
      final offset = at(['k', 'at', 'goal']);
      return DocNotePoint(offset, _expectGoalId(object, 'goal', path));
    case 'note-start':
      final offset = at(['k', 'at', 'id', 'goal']);
      final id = _expectNonEmptyString(object, 'id', path);
      return DocNoteStart(offset,
          id: id, goal: _expectGoalId(object, 'goal', path));
    case 'note-end':
      final offset = at(['k', 'at', 'id', 'goal']);
      final id = _expectNonEmptyString(object, 'id', path);
      return DocNoteEnd(offset,
          id: id, goal: _expectGoalId(object, 'goal', path));
    case 'note-stop':
      final offset = at(['k', 'at', 'id']);
      return DocNoteStop(offset, _expectNonEmptyString(object, 'id', path));
    default:
      _invalid('$path/k', 'unknown embed kind');
  }
}

DocRichText _readRichText(Object? value, String path) {
  final object = _expectObject(value, path);
  _expectKeys(object, ['s', 'marks', 'embeds'], path);
  final s = _expectString(object, 's', path);
  final unpaired = _unpairedSurrogate(s);
  if (unpaired >= 0) _invalid('$path/s', 'unpaired surrogate at $unpaired');
  final rawMarks = object.containsKey('marks')
      ? _expectArray(object['marks'], '$path/marks')
      : const <Object?>[];
  final marks = [
    for (var i = 0; i < rawMarks.length; i++)
      _readMark(rawMarks[i], s, '$path/marks/$i'),
  ];
  final rawEmbeds = object.containsKey('embeds')
      ? _expectArray(object['embeds'], '$path/embeds')
      : const <Object?>[];
  final embeds = [
    for (var i = 0; i < rawEmbeds.length; i++)
      _readEmbed(rawEmbeds[i], s, '$path/embeds/$i'),
  ];
  for (var i = 1; i < embeds.length; i++) {
    if (embeds[i].at < embeds[i - 1].at) {
      _invalid('$path/embeds/$i/at', 'embeds must be ordered by offset');
    }
  }
  return DocRichText(s, marks: marks, embeds: embeds);
}

List<DocBlock> _readBlocks(Object? value, String path) {
  final blocks = _expectArray(value, path);
  return [
    for (var i = 0; i < blocks.length; i++) _readBlock(blocks[i], '$path/$i'),
  ];
}

DocPageBreak _readPageBreak(_Json object, String path) {
  _expectKeys(object, ['t', 'source', 'pdfPage', 'page'], path);
  final fields = _readPageFields(object, path);
  return DocPageBreak(
      source: fields.source, pdfPage: fields.pdfPage, page: fields.page);
}

DocTimestamp _readTimestamp(_Json object, String path) {
  _expectKeys(object, ['t', 'source', 'time'], path);
  final source = _readTimestampSource(object, path);
  return DocTimestamp(
      source: source, time: _expectSeconds(object, 'time', path));
}

DocPdf _readPdf(_Json object, String path) {
  _expectKeys(object, ['t', 'url', 'alt', 'startPage', 'endPage'], path);
  final url = _expectNonEmptyString(object, 'url', path);
  final alt = _optionalNonEmptyString(object, 'alt', path);
  final startPage = object.containsKey('startPage')
      ? _expectInteger(object, 'startPage', path, 1)
      : null;
  final endPage = object.containsKey('endPage')
      ? _expectInteger(object, 'endPage', path, 1)
      : null;
  if (startPage != null && endPage != null && endPage < startPage) {
    _invalid('$path/endPage', 'expected endPage >= startPage');
  }
  return DocPdf(url, alt: alt, startPage: startPage, endPage: endPage);
}

/// The fields a video and an audio block share.
({String url, String? alt, double? startTime, double? endTime}) _readClip(
    _Json object, String path) {
  _expectKeys(object, ['t', 'url', 'alt', 'startTime', 'endTime'], path);
  final url = _expectNonEmptyString(object, 'url', path);
  final alt = _optionalNonEmptyString(object, 'alt', path);
  final startTime = object.containsKey('startTime')
      ? _expectSeconds(object, 'startTime', path)
      : null;
  final endTime = object.containsKey('endTime')
      ? _expectSeconds(object, 'endTime', path)
      : null;
  if (endTime != null && endTime <= (startTime ?? 0)) {
    _invalid('$path/endTime', 'expected endTime after startTime');
  }
  return (url: url, alt: alt, startTime: startTime, endTime: endTime);
}

DocListChild _readListChild(Object? value, String path) {
  final object = _expectObject(value, path);
  if (!object.containsKey('t')) {
    _expectKeys(object, ['blocks'], path);
    return DocListItem(_readBlocks(object['blocks'], '$path/blocks'));
  }
  switch (object['t']) {
    case 'page':
      return _readPageBreak(object, path);
    case 'timestamp':
      return _readTimestamp(object, path);
    default:
      _invalid('$path/t', 'a list child is an item, a page or a timestamp');
  }
}

DocBlock _readBlock(Object? value, String path) {
  final object = _expectObject(value, path);
  switch (object['t']) {
    case 'paragraph':
      _expectKeys(object, ['t', 'text'], path);
      return DocParagraph(_readRichText(object['text'], '$path/text'));
    case 'heading':
      _expectKeys(object, ['t', 'level', 'text'], path);
      final level = _expectInteger(object, 'level', path, 1, 6);
      return DocHeading(
          level: level, text: _readRichText(object['text'], '$path/text'));
    case 'quote':
      _expectKeys(object, ['t', 'blocks'], path);
      return DocQuote(_readBlocks(object['blocks'], '$path/blocks'));
    case 'list':
      _expectKeys(object, ['t', 'ordered', 'start', 'items'], path);
      final ordered = _expectBoolean(object, 'ordered', path);
      int? start;
      if (object.containsKey('start')) {
        if (!ordered) {
          _invalid('$path/start', 'only an ordered list has a start');
        }
        start = _expectInteger(object, 'start', path, 1);
      }
      final items = _expectArray(object['items'], '$path/items');
      return DocList(ordered: ordered, start: start, items: [
        for (var i = 0; i < items.length; i++)
          _readListChild(items[i], '$path/items/$i'),
      ]);
    case 'code':
      _expectKeys(object, ['t', 'text', 'lang'], path);
      final text = _expectString(object, 'text', path);
      return DocCode(text,
          lang: _optionalNonEmptyString(object, 'lang', path));
    case 'hr':
      _expectKeys(object, ['t'], path);
      return const DocRule();
    case 'table':
      _expectKeys(object, ['t', 'header', 'rows'], path);
      final rawHeader = _expectArray(object['header'], '$path/header');
      final header = [
        for (var i = 0; i < rawHeader.length; i++)
          _readRichText(rawHeader[i], '$path/header/$i'),
      ];
      if (header.isEmpty) {
        _invalid('$path/header', 'expected at least one column');
      }
      final rawRows = _expectArray(object['rows'], '$path/rows');
      final rows = <List<DocRichText>>[];
      for (var r = 0; r < rawRows.length; r++) {
        final cells = _expectArray(rawRows[r], '$path/rows/$r');
        if (cells.length != header.length) {
          _invalid('$path/rows/$r', 'expected ${header.length} cells');
        }
        rows.add([
          for (var c = 0; c < cells.length; c++)
            _readRichText(cells[c], '$path/rows/$r/$c'),
        ]);
      }
      return DocTable(header: header, rows: rows);
    case 'image':
      _expectKeys(object, ['t', 'url', 'alt'], path);
      final url = _expectNonEmptyString(object, 'url', path);
      return DocImage(url, alt: _optionalNonEmptyString(object, 'alt', path));
    case 'pdf':
      return _readPdf(object, path);
    case 'video':
      final clip = _readClip(object, path);
      return DocVideo(clip.url,
          alt: clip.alt, startTime: clip.startTime, endTime: clip.endTime);
    case 'audio':
      final clip = _readClip(object, path);
      return DocAudio(clip.url,
          alt: clip.alt, startTime: clip.startTime, endTime: clip.endTime);
    case 'page':
      return _readPageBreak(object, path);
    case 'timestamp':
      return _readTimestamp(object, path);
    case 'ref':
      _expectKeys(object, ['t', 'path', 'summary'], path);
      final refPath = _expectReferencePath(object, 'path', path);
      return DocRef(refPath,
          summary: _optionalNonEmptyString(object, 'summary', path));
    default:
      _invalid('$path/t', 'unknown block type');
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
  final v = value['v'];
  final version = _safeInteger(v);
  if (version != null && version > blockTreeDocumentVersion) {
    throw UnsupportedBlockTreeDocumentVersionException(version);
  }
  if (version != blockTreeDocumentVersion) {
    _invalid('/v', 'expected $blockTreeDocumentVersion');
  }
  _expectKeys(value, ['format', 'v', 'blocks'], '');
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
