import 'package:goals_types/goals_types.dart';

import 'src/model.dart';
import 'src/util/compressed_uuid.dart';

/// Chooses how document contents from goals being merged are retained.
enum DocumentContentsMergeStrategy {
  combine,
  keepOldest,
  keepNewest,
  keepGoalId,
}

/// Converts one legacy Markdown document, already trimmed and non-empty, into
/// Block-Tree document blocks when it is combined with a gg-doc.
typedef LegacyDocumentToBlocks = List<DocBlock> Function(String markdown);

final _blankLines = RegExp(r'\r?\n(?:[ \t]*\r?\n)+');

/// The lossless fallback for [LegacyDocumentToBlocks]: each blank-line
/// separated run of [markdown] becomes one plain paragraph holding its text
/// verbatim, Markdown syntax included.
List<DocBlock> legacyDocumentToPlainParagraphs(String markdown) => [
      for (final paragraph in markdown.split(_blankLines))
        DocParagraph(DocRichText(paragraph)),
    ];

/// Combines non-empty documents, oldest first.
///
/// All-Markdown documents keep the legacy trim and blank-line join. Once any
/// document is a Block-Tree document the result is one canonical gg-doc:
/// gg-doc blocks are concatenated as they are, and each Markdown document that
/// is not blank after trimming becomes blocks via [legacyToBlocks] or
/// [legacyDocumentToPlainParagraphs]. A gg-doc that cannot be read throws
/// rather than be merged as text.
String _combineDocuments(
  List<String> documents,
  LegacyDocumentToBlocks? legacyToBlocks,
) {
  final decoded = [
    for (final document in documents) tryDecodeBlockTreeDocument(document),
  ];
  if (decoded.every((document) => document == null)) {
    return documents.map((document) => document.trim()).join('\n\n');
  }
  final blocks = <DocBlock>[];
  for (var i = 0; i < documents.length; i++) {
    final document = decoded[i];
    if (document != null) {
      blocks.addAll(document.blocks);
      continue;
    }
    final markdown = documents[i].trim();
    if (markdown.isEmpty) continue;
    final convert = legacyToBlocks ?? legacyDocumentToPlainParagraphs;
    blocks.addAll(convert(markdown));
  }
  return encodeBlocks(blocks);
}

/// A deterministic, single-batch plan for merging two or more goals.
///
/// The caller supplies the selected goals' materialized documents and operation
/// histories. This keeps persistence and UI concerns out of the shared planner
/// while making every structural decision identical for Dart and TypeScript
/// consumers.
class GoalMergePlan {
  final String survivingGoalId;
  final List<String> archivedGoalIds;
  final String chosenName;
  final List<GoalDelta> deltas;
  final int movedChildrenCount;
  final int copiedLogEntriesCount;

  const GoalMergePlan({
    required this.survivingGoalId,
    required this.archivedGoalIds,
    required this.chosenName,
    required this.deltas,
    required this.movedChildrenCount,
    required this.copiedLogEntriesCount,
  });

  String? get archivedGoalId =>
      archivedGoalIds.length == 1 ? archivedGoalIds.single : null;
}

bool _isStructuralOrStatusOrDocument(GoalLogEntry entry) =>
    entry is SetParentLogEntry ||
    entry is AddParentLogEntry ||
    entry is RemoveParentLogEntry ||
    entry is StatusLogEntry ||
    entry is ArchiveStatusLogEntry ||
    entry is ClearStatusLogEntry ||
    entry is PriorityLogEntry ||
    entry is MakeAnchorLogEntry ||
    entry is ClearAnchorLogEntry ||
    entry is CreateInstanceLogEntry ||
    entry is DocumentContentsEntry ||
    entry is ClearDocumentContentsEntry;

({String text, String timestamp})? _latestTextOp(Iterable<Op> operations) {
  final ordered = operations.toList()
    ..sort((left, right) => left.hlcTimestamp.compareTo(right.hlcTimestamp));
  final disabledIds = <String>{};
  for (final op in ordered) {
    if (op is DisableOp) {
      disabledIds.add(op.opId);
    } else if (op is EnableOp) {
      disabledIds.remove(op.opId);
    }
  }

  ({String text, String timestamp})? latest;
  for (final op in ordered) {
    if (op is! DeltaOp || op.delta.text == null || disabledIds.contains(op.id)) {
      continue;
    }
    if (latest == null || op.hlcTimestamp.compareTo(latest.timestamp) > 0) {
      latest = (text: op.delta.text!, timestamp: op.hlcTimestamp);
    }
  }
  return latest;
}

List<String>? _rewrittenPath(
  GoalLogEntry? relationship,
  Set<String> absorbedIds,
  String survivingGoalId,
) {
  if (relationship is! AddParentLogEntry ||
      relationship.displayedChildPath == null) {
    return null;
  }
  return relationship.displayedChildPath!
      .map((segment) =>
          absorbedIds.contains(segment) ? survivingGoalId : segment)
      .toList();
}

/// Plans a merge of [goals] into their oldest member, without mutating state.
///
/// Goals are sorted by creation time, then id, so selection order never affects
/// the survivor. The returned deltas are intended to be passed as one
/// `SyncClient.modifyGoals` batch by the caller.
///
/// [DocumentContentsMergeStrategy.combine] joins legacy Markdown documents
/// with blank lines; when any document is a Block-Tree document (gg-doc) it
/// produces one gg-doc, converting Markdown documents with [legacyToBlocks]
/// (default [legacyDocumentToPlainParagraphs]). It throws a
/// [BlockTreeDocumentException] when a gg-doc is invalid or newer than v1, or
/// when [legacyToBlocks] returns invalid blocks.
GoalMergePlan planGoalMerge({
  required List<Goal> goals,
  Map<String, String> documentContents = const {},
  Map<String, Iterable<Op>> opsByGoal = const {},
  DocumentContentsMergeStrategy documentContentsStrategy =
      DocumentContentsMergeStrategy.combine,
  String? documentContentsGoalId,
  DateTime? now,
  String Function()? newId,
  LegacyDocumentToBlocks? legacyToBlocks,
}) {
  final ids = <String>{};
  for (final goal in goals) {
    if (!ids.add(goal.id)) {
      throw ArgumentError('Goal ids must be distinct');
    }
  }
  if (goals.length < 2) {
    throw ArgumentError('At least two goals must be merged');
  }

  final orderedGoals = goals.toList()
    ..sort((left, right) {
      final byCreation = left.creationTime.compareTo(right.creationTime);
      return byCreation != 0 ? byCreation : left.id.compareTo(right.id);
    });
  final survivingGoal = orderedGoals.first;
  final archivedGoals = orderedGoals.skip(1).toList();
  final archivedIds = archivedGoals.map((goal) => goal.id).toSet();
  final allMergedIds = orderedGoals.map((goal) => goal.id).toSet();
  final timestamp = now ?? DateTime.now();
  final id = newId ?? () => Cupid.random().encode();

  var chosenName = orderedGoals.last.text;
  ({String text, String timestamp})? latestText;
  var hasTimestampTie = false;
  for (final goal in orderedGoals) {
    final candidate = _latestTextOp(opsByGoal[goal.id] ?? const []);
    if (candidate == null) continue;
    if (latestText == null) {
      latestText = candidate;
    } else {
      final comparison = candidate.timestamp.compareTo(latestText.timestamp);
      if (comparison > 0) {
        latestText = candidate;
        hasTimestampTie = false;
      } else if (comparison == 0) {
        hasTimestampTie = true;
      }
    }
  }
  if (latestText != null && !hasTimestampTie) {
    chosenName = latestText.text;
  }

  final deltas = <GoalDelta>[];
  if (survivingGoal.text != chosenName) {
    deltas.add(GoalDelta(id: survivingGoal.id, text: chosenName));
  }

  final nonEmptyDocuments = orderedGoals
      .map((goal) => (goal: goal, text: documentContents[goal.id] ?? ''))
      .where((entry) => entry.text.isNotEmpty)
      .toList();
  final String mergedDocument;
  switch (documentContentsStrategy) {
    case DocumentContentsMergeStrategy.combine:
      mergedDocument = _combineDocuments(
        [for (final entry in nonEmptyDocuments) entry.text],
        legacyToBlocks,
      );
    case DocumentContentsMergeStrategy.keepOldest:
      mergedDocument = documentContents[survivingGoal.id] ?? '';
    case DocumentContentsMergeStrategy.keepNewest:
      mergedDocument = documentContents[orderedGoals.last.id] ?? '';
    case DocumentContentsMergeStrategy.keepGoalId:
      if (documentContentsGoalId == null ||
          !allMergedIds.contains(documentContentsGoalId)) {
        throw ArgumentError('A selected document goal id is required');
      }
      mergedDocument = documentContents[documentContentsGoalId] ?? '';
  }
  // An explicit keep of an empty document clears the survivor's document;
  // combining never discards a non-empty document, so it never clears.
  final existingDocument = documentContents[survivingGoal.id] ?? '';
  var copiedLogEntriesCount = 0;
  if (mergedDocument != existingDocument) {
    if (mergedDocument.isNotEmpty) {
      deltas.add(GoalDelta(
        id: survivingGoal.id,
        logEntry: DocumentContentsEntry(
          id: id(),
          creationTime: timestamp,
          text: mergedDocument,
        ),
      ));
      copiedLogEntriesCount++;
    } else if (documentContentsStrategy !=
        DocumentContentsMergeStrategy.combine) {
      deltas.add(GoalDelta(
        id: survivingGoal.id,
        logEntry: ClearDocumentContentsEntry(
          id: id(),
          creationTime: timestamp,
        ),
      ));
      copiedLogEntriesCount++;
    }
  }

  for (final archivedGoal in archivedGoals) {
    for (final entry in archivedGoal.log.reversed) {
      if (_isStructuralOrStatusOrDocument(entry)) continue;
      deltas.add(GoalDelta(id: survivingGoal.id, logEntry: entry));
      copiedLogEntriesCount++;
    }
  }

  // Edges inside the merged set would leave the survivor attached to an
  // archived goal; archived members drop all of their parents below.
  for (final parentId in survivingGoal.superGoalIds) {
    if (!archivedIds.contains(parentId)) continue;
    deltas.add(GoalDelta(
      id: survivingGoal.id,
      logEntry: RemoveParentLogEntry(
        id: id(),
        creationTime: timestamp,
        parentId: parentId,
      ),
    ));
  }

  final parentIds = survivingGoal.superGoalIds.toSet();
  for (final archivedGoal in archivedGoals) {
    for (final parentId in archivedGoal.superGoalIds) {
      final relationship = archivedGoal.superGoalRelationships[parentId];
      if (!allMergedIds.contains(parentId) && parentIds.add(parentId)) {
        deltas.add(GoalDelta(
          id: survivingGoal.id,
          logEntry: AddParentLogEntry(
            id: id(),
            creationTime: timestamp,
            parentId: parentId,
            isSlice: relationship is AddParentLogEntry && relationship.isSlice,
            displayedChildPath:
                _rewrittenPath(relationship, archivedIds, survivingGoal.id),
          ),
        ));
      }
      deltas.add(GoalDelta(
        id: archivedGoal.id,
        logEntry: RemoveParentLogEntry(
          id: id(),
          creationTime: timestamp,
          parentId: parentId,
        ),
      ));
    }
  }

  final childIds = survivingGoal.subGoalIds.toSet();
  var movedChildrenCount = 0;
  for (final archivedGoal in archivedGoals) {
    for (final childId in archivedGoal.subGoalIds) {
      if (allMergedIds.contains(childId)) continue;
      final relationship = archivedGoal.subGoalRelationships[childId];
      if (childIds.add(childId)) {
        deltas.add(GoalDelta(
          id: childId,
          logEntry: AddParentLogEntry(
            id: id(),
            creationTime: timestamp,
            parentId: survivingGoal.id,
            isSlice: relationship is AddParentLogEntry && relationship.isSlice,
            displayedChildPath:
                _rewrittenPath(relationship, archivedIds, survivingGoal.id),
          ),
        ));
        movedChildrenCount++;
      }
      deltas.add(GoalDelta(
        id: childId,
        logEntry: RemoveParentLogEntry(
          id: id(),
          creationTime: timestamp,
          parentId: archivedGoal.id,
        ),
      ));
    }
  }

  for (final archivedGoal in archivedGoals) {
    deltas.add(GoalDelta(
      id: archivedGoal.id,
      logEntry: StatusLogEntry(
        id: id(),
        creationTime: timestamp,
        status: GoalStatus.archived,
      ),
    ));
  }

  return GoalMergePlan(
    survivingGoalId: survivingGoal.id,
    archivedGoalIds: archivedGoals.map((goal) => goal.id).toList(),
    chosenName: chosenName,
    deltas: deltas,
    movedChildrenCount: movedChildrenCount,
    copiedLogEntriesCount: copiedLogEntriesCount,
  );
}
