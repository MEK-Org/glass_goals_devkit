// Synthetic browser proof for #478: goal-row hover actions must not cover the
// expand/collapse arrow. Production GoalViewer, isolated in-memory graph:
//   Outline -> {Necessary and Proper... -> Implied powers,
//               Aggregation shown as Constitutional Law > ... > Aggregation};
//   Short (active today) -> {First, Second}.
// Build from goals_web: flutter build web --release --no-web-resources-cdn
//   --target ../web_tests/browser/goal_row_arrow_478.dart
import 'dart:typed_data' show Uint8List;
import 'dart:js_interop';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:google_fonts/google_fonts.dart' show GoogleFonts;
import 'package:goals_core/model.dart' show WorldContext;
import 'package:goals_core/sync.dart'
    show
        AddParentLogEntry,
        GoalDelta,
        GoalStatus,
        MemoryLocalStore,
        MemoryPersistenceService,
        StatusLogEntry,
        SyncClient;
import 'package:goals_ui_core/core.dart'
    show GoalWidgetsContext, UI_STATE_BOX, worldContextProvider;
import 'package:goals_web/app_context.dart' show AppContext;
import 'package:goals_web/common/cloudstore_service.dart'
    show DummyCloudstoreService;
import 'package:goals_web/common/config_service.dart'
    show HardCodedConfigService;
import 'package:goals_web/common/pending_operation_service.dart'
    show PendingOperationServiceImpl;
import 'package:goals_web/goal_viewer/goal_viewer.dart' show GoalViewer;
import 'package:goals_web/goal_viewer/rich_editor/document_service.dart'
    show DocumentServiceImpl;
import 'package:goals_web/styles.dart' show theme, defaultFont, monospaceFont;
import 'package:hive_ce/hive.dart' show Hive;

@JS('arrow478Ready')
external set _ready(JSBoolean value);
final _semantics = <Object>[];
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  for (final family in [defaultFont, monospaceFont]) {
    await (FontLoader(family.fontFamily!)
          ..addFont(rootBundle.load('assets/TimesNewRoman.ttf')))
        .load();
  }
  GoogleFonts.config.allowRuntimeFetching = false;
  _semantics.add(WidgetsBinding.instance.ensureSemantics());
  await Hive.openBox(UI_STATE_BOX, bytes: Uint8List(0));
  worldContextProvider.add(WorldContext(time: DateTime(2026, 11, 30, 12)));
  final client = SyncClient(
      persistenceService: MemoryPersistenceService(),
      localStore: MemoryLocalStore());
  await client.init();
  final created = DateTime(2026, 11, 30);
  final names = {
    'outline': 'Outline',
    'law': 'Constitutional Law',
    'powers': 'Federal Powers',
    'commerce': 'Commerce Clause',
    'effects': 'Substantial Effects',
    'agg': 'Aggregation',
    'wickard': 'Wickard v. Filburn',
    'raich': 'Gonzales v. Raich',
    'long': 'Necessary and Proper Clause after McCulloch v. Maryland',
    'l1': 'Implied powers',
    // Its arrow sits where the hover actions open in the narrow Home pane.
    'medium': 'Tenth Amendment and federalism',
    'm1': 'Printz v. United States',
    'short': 'Short',
    's1': 'First',
    's2': 'Second',
  };
  for (final e in names.entries) {
    await client.modifyGoal(GoalDelta(id: e.key, text: e.value));
  }
  for (final (id, parent) in [
    ('powers', 'law'),
    ('commerce', 'powers'),
    ('effects', 'commerce'),
    ('agg', 'effects'),
    ('wickard', 'agg'),
    ('raich', 'agg'),
    ('long', 'outline'),
    ('l1', 'long'),
    ('medium', 'outline'),
    ('m1', 'medium'),
    ('s1', 'short'),
    ('s2', 'short'),
  ]) {
    await client.modifyGoal(GoalDelta(
        id: id,
        logEntry: AddParentLogEntry(
            id: 'up-$id', parentId: parent, creationTime: created)));
  }
  // Outline shows Aggregation as a displayed path with omitted crumbs.
  await client.modifyGoal(GoalDelta(
      id: 'agg',
      logEntry: AddParentLogEntry(
          id: 'up-agg-outline',
          parentId: 'outline',
          creationTime: created,
          displayedChildPath: ['law', 'powers', 'commerce', 'effects', 'agg'])));
  for (final id in ['short']) {
    await client.modifyGoal(GoalDelta(
        id: id,
        logEntry: StatusLogEntry(
            id: '$id-status',
            status: GoalStatus.active,
            creationTime: created,
            startTime: created,
            endTime: DateTime(2026, 11, 30, 23, 59, 59))));
  }
  final docs = DocumentServiceImpl(
      loadString: client.loadString,
      loadGoal: client.loadGoal,
      resolveAssetUrl: (url) => Future.value(url));
  final cloud = DummyCloudstoreService();
  final pending = PendingOperationServiceImpl();
  runApp(MaterialApp(
      theme: theme,
      home: AppContext(
          syncClient: client,
          documentService: docs,
          configService: HardCodedConfigService(),
          cloudstoreService: cloud,
          pendingOperationService: pending,
          onLogOut: () {},
          child: GoalWidgetsContext(
              syncClient: client,
              documentService: docs,
              cloudstoreService: cloud,
              pendingOperationService: pending,
              child: GoalViewer(signedIn: false)))));
  _ready = true.toJS;
}
