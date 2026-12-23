import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:integration_test/integration_test.dart';
import 'package:podavio/app.dart';
import 'package:podavio/data/activity_messages.dart';
import 'package:podavio/data/app_database.dart';
import 'package:podavio/data/audio_analysis.dart';
import 'package:podavio/data/envelope.dart';
import 'package:podavio/data/models.dart';
import 'package:podavio/data/providers.dart';
import 'package:podavio/data/skip_segments.dart';
import 'package:podavio/player/playback_source.dart';
import 'package:podavio/player/player_controller.dart';
import 'package:podavio/player/player_sheet_controller.dart';
import 'package:podavio/ui/podcast/podcast_page.dart';
import 'package:podavio/ui/podcasts_page.dart';
import 'package:podavio/ui/router.dart';
import 'package:podavio/ui/shell.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _episodeTitle =
    "Viviane Lalande (Scilabus) | Le syndrome d'auto-brasserie";
const _durationMs = 2927000;
const _backMarketStartMs = 1440022;
const _backMarketEndMs = 1469432;
const _unnamedStartMs = 1469893;
const _unnamedEndMs = 1499223;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('browse shows the episode passages and the play cursor hint', (
    tester,
  ) async {
    await _openSegmentation(tester);
    expect(find.text('Segmentation de l’épisode'), findsOneWidget);
    expect(find.text(_episodeTitle), findsWidgets);
    expect(find.text('backmarket mackbook'), findsOneWidget);
    expect(find.text('Publicité'), findsWidgets);
    expect(find.byKey(const Key('segment-toolbar-create')), findsOneWidget);
    expect(find.byKey(const Key('segment-toolbar-save')), findsNothing);
    expect(
      find.text('Touchez l’onde pour poser le curseur de lecture.'),
      findsOneWidget,
    );
    expect(find.text('Lire depuis le curseur'), findsNothing);
    expect(find.text('0:00.000'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('placing the play cursor inside the unnamed ad of an episode', (
    tester,
  ) async {
    await _openUnnamedAd(tester);
    final waveform = tester.getRect(find.byKey(const Key('waveform')));
    await _click(tester, waveform.center);
    expect(find.text('Lire depuis le curseur'), findsOneWidget);
    expect(
      find.text('Touchez l’onde pour poser le curseur de lecture.'),
      findsNothing,
    );
    await _close(tester);
  });

  testWidgets('placing the play cursor next to a bound of the unnamed ad', (
    tester,
  ) async {
    await _openUnnamedAd(tester);
    final waveform = tester.getRect(find.byKey(const Key('waveform')));
    const span = _unnamedEndMs - _unnamedStartMs;
    const pad = span ~/ 5;
    const viewStart = _unnamedStartMs - pad;
    const viewSpan = span + pad * 2;
    final startX =
        waveform.left +
        waveform.width * (_unnamedStartMs - viewStart) / viewSpan;
    await _click(tester, Offset(startX + 10, waveform.center.dy));
    expect(find.text('Lire depuis le curseur'), findsOneWidget);
    expect(
      find.text('Touchez l’onde pour poser le curseur de lecture.'),
      findsNothing,
    );
    expect(find.textContaining('Curseur'), findsOneWidget);

    final endX =
        waveform.left + waveform.width * (_unnamedEndMs - viewStart) / viewSpan;
    await _click(tester, Offset(endX - 10, waveform.center.dy));
    expect(find.text('Lire depuis le curseur'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('play from cursor starts at the placed cursor', (tester) async {
    final opened = await _openUnnamedAd(tester);
    final waveform = tester.getRect(find.byKey(const Key('waveform')));
    await _click(tester, waveform.center);
    await tester.tap(find.byKey(const Key('segment-play-from-cursor')));
    await tester.pump();
    expect(opened.player.listens, isNotEmpty);
    final listen = opened.player.listens.last;
    expect(listen.fromMs, greaterThan(_unnamedStartMs));
    expect(listen.fromMs, lessThan(_unnamedEndMs));
    expect(listen.toMs, _durationMs);
    await _close(tester);
  });

  testWidgets('selecting a named passage shows its name, preview and cuts', (
    tester,
  ) async {
    final opened = await _openSegmentation(tester);
    await _selectPassage(tester, opened.backMarketId);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('segment-name')))
          .controller
          ?.text,
      'backmarket mackbook',
    );
    expect(find.text('Écouter'), findsOneWidget);
    expect(find.byTooltip('Écouter autour de la coupe'), findsNWidgets(2));
    expect(find.byKey(const Key('segment-toolbar-delete')), findsOneWidget);
    expect(find.byKey(const Key('segment-toolbar-save')), findsNothing);

    await tester.tap(find.text('Écouter'));
    await tester.pump();
    expect(opened.player.listens.last, (
      fromMs: _backMarketStartMs,
      toMs: _backMarketEndMs,
    ));

    await tester.tap(find.byTooltip('Écouter autour de la coupe').first);
    await tester.pump();
    expect(opened.player.listens.last, (
      fromMs: _backMarketStartMs - 2000,
      toMs: _backMarketStartMs + 2000,
    ));
    await _close(tester);
  });

  testWidgets('stop pauses preview and resume continues inside the passage', (
    tester,
  ) async {
    final opened = await _openUnnamedAd(tester);
    await tester.tap(find.text('Écouter'));
    await tester.pump();
    await _until(tester, find.byKey(const Key('segment-stop-playback')));
    expect(find.byKey(const Key('segment-resume-playback')), findsNothing);

    await tester.tap(find.byKey(const Key('segment-stop-playback')));
    await tester.pump();
    await _until(tester, find.byKey(const Key('segment-resume-playback')));
    expect(find.byKey(const Key('segment-stop-playback')), findsNothing);

    await tester.tap(find.byKey(const Key('segment-resume-playback')));
    await tester.pump();
    expect(opened.player.listens.last.fromMs, _unnamedStartMs);
    expect(opened.player.listens.last.toMs, _unnamedEndMs);
    await _close(tester);
  });

  testWidgets('zoom buttons change the visible waveform window', (
    tester,
  ) async {
    await _openSegmentation(tester);
    expect(find.text('0:00.000'), findsOneWidget);
    expect(find.text('48:47.000'), findsOneWidget);
    await tester.tap(find.byTooltip('Zoomer'));
    await tester.pump();
    expect(find.text('0:00.000'), findsNothing);
    expect(find.text('48:47.000'), findsNothing);
    await tester.tap(find.byTooltip('Dézoomer'));
    await tester.pump();
    expect(find.text('0:00.000'), findsOneWidget);
    expect(find.text('48:47.000'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('creating a passage places two bounds, saves and lists it', (
    tester,
  ) async {
    final opened = await _openSegmentation(tester);
    await tester.tap(find.byKey(const Key('segment-toolbar-create')));
    await tester.pump();
    expect(find.text('Touchez l’onde pour poser une borne.'), findsOneWidget);
    expect(
      find.text('Touchez l’onde pour poser le curseur de lecture.'),
      findsNothing,
    );

    final waveform = tester.getRect(find.byKey(const Key('waveform')));
    await _click(
      tester,
      Offset(waveform.left + waveform.width * 0.20, waveform.center.dy),
    );
    await tester.pump();
    expect(
      find.text('Touchez l’onde pour poser l’autre borne.'),
      findsOneWidget,
    );
    await _click(
      tester,
      Offset(waveform.left + waveform.width * 0.24, waveform.center.dy),
    );
    await tester.pump();
    expect(find.byKey(const Key('segment-name')), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('segment-name')),
      'Lecture perso',
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('segment-toolbar-save')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    await _until(tester, find.text('Lecture perso'));

    final created = (await opened.database.listSkipSegments(opened.episodeId))
        .where((row) => row.startMs > 500000 && row.endMs < 800000);
    expect(created, isNotEmpty);
    expect(find.text('Segmentation de l’épisode'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('cancelling a new passage returns to browse', (tester) async {
    await _openSegmentation(tester);
    await tester.tap(find.byKey(const Key('segment-toolbar-create')));
    await tester.pump();
    expect(find.byKey(const Key('segment-toolbar-cancel')), findsOneWidget);
    await tester.tap(find.byKey(const Key('segment-toolbar-cancel')));
    await tester.pump();
    expect(
      find.text('Touchez l’onde pour poser le curseur de lecture.'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('segment-toolbar-create')), findsOneWidget);
    await _close(tester);
  });

  testWidgets('saving a bound nudge keeps the new start', (tester) async {
    final opened = await _openUnnamedAd(tester);
    await tester.ensureVisible(find.byKey(const Key('start-plus')));
    await tester.tap(find.byKey(const Key('start-plus')));
    await tester.pump();
    expect(find.byKey(const Key('segment-toolbar-save')), findsOneWidget);
    await tester.tap(find.byKey(const Key('segment-toolbar-save')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(
      (await opened.database.skipSegmentById(opened.unnamedId))!.startMs,
      _unnamedStartMs + 500,
    );
    expect(find.byKey(const Key('segment-toolbar-save')), findsNothing);
    await _close(tester);
  });

  testWidgets('renaming a passage updates the strip', (tester) async {
    final opened = await _openSegmentation(tester);
    await _selectPassage(tester, opened.backMarketId);
    await tester.enterText(
      find.byKey(const Key('segment-name')),
      'Back Market',
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('segment-toolbar-save')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    await _until(tester, find.text('Back Market'));
    expect(find.text('backmarket mackbook'), findsNothing);
    await _close(tester);
  });

  testWidgets('changing the kind of a passage can be saved', (tester) async {
    final opened = await _openUnnamedAd(tester);
    await tester.tap(find.byType(DropdownButtonFormField<SkipSegmentKind>));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Sponsor').last);
    await tester.pump();
    expect(find.byKey(const Key('segment-toolbar-save')), findsOneWidget);
    await tester.tap(find.byKey(const Key('segment-toolbar-save')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(
      (await opened.database.skipSegmentById(opened.unnamedId))!.kind,
      SkipSegmentKind.sponsor,
    );
    await _close(tester);
  });

  testWidgets('deleting a passage removes it from the episode', (tester) async {
    final opened = await _openUnnamedAd(tester);
    await tester.tap(find.byKey(const Key('segment-toolbar-delete')));
    await tester.pump();
    expect(find.text('Supprimer seulement cette occurrence ?'), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Supprimer'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(
      find.byKey(Key('episode-passage-${opened.unnamedId}')),
      findsNothing,
    );
    expect(await opened.database.skipSegmentById(opened.unnamedId), isNull);
    expect(
      find.text('Touchez l’onde pour poser le curseur de lecture.'),
      findsOneWidget,
    );
    await _close(tester);
  });

  testWidgets('choosing another passage asks before dropping edits', (
    tester,
  ) async {
    final opened = await _openUnnamedAd(tester);
    await tester.ensureVisible(find.byKey(const Key('start-plus')));
    await tester.tap(find.byKey(const Key('start-plus')));
    await tester.pump();
    await _selectPassage(tester, opened.backMarketId, settle: false);
    expect(find.text('Abandonner les modifications ?'), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Annuler'),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('segment-toolbar-save')), findsOneWidget);

    await _selectPassage(tester, opened.backMarketId, settle: false);
    await tester.tap(find.text('Abandonner'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('segment-toolbar-save')), findsNothing);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('segment-name')))
          .controller
          ?.text,
      'backmarket mackbook',
    );
    expect(
      (await opened.database.skipSegmentById(opened.unnamedId))!.startMs,
      _unnamedStartMs,
    );
    await _close(tester);
  });

  testWidgets('a new passage cannot overlap a handmade one', (tester) async {
    final opened = await _openUnnamedAd(tester);
    await tester.tap(find.byKey(const Key('segment-toolbar-create')));
    await tester.pump();
    final waveform = tester.getRect(find.byKey(const Key('waveform')));
    await _click(
      tester,
      Offset(waveform.left + waveform.width * 0.40, waveform.center.dy),
    );
    await tester.pump();
    await _click(
      tester,
      Offset(waveform.left + waveform.width * 0.60, waveform.center.dy),
    );
    await tester.pump();
    expect(find.byKey(const Key('segment-toolbar-save')), findsOneWidget);
    await tester.tap(find.byKey(const Key('segment-toolbar-save')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(
      (await opened.database.listSkipSegments(opened.episodeId)).length,
      opened.passageCount,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.text('Segmentation de l’épisode')),
    );
    expect(
      container.read(activityMessagesProvider).map((message) => message.text),
      contains(
        'Cette portion chevauche une portion posée à la main. Ajustez plutôt celle-ci.',
      ),
    );
    await _close(tester);
  });

  testWidgets('back leaves the segmentation page', (tester) async {
    await _openSegmentation(tester);
    await tester.tap(find.byType(BackButton).hitTestable());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Segmentation de l’épisode'), findsNothing);
    expect(find.text(_episodeTitle), findsWidgets);
    await _close(tester);
  });
}

class _OpenedSegmentation {
  const _OpenedSegmentation({
    required this.database,
    required this.episodeId,
    required this.backMarketId,
    required this.unnamedId,
    required this.passageCount,
    required this.player,
  });

  final AppDatabase database;
  final int episodeId;
  final int backMarketId;
  final int unnamedId;
  final int passageCount;
  final _ScriptedPlayer player;
}

Future<_OpenedSegmentation> _openUnnamedAd(WidgetTester tester) async {
  final opened = await _openSegmentation(tester);
  await _selectPassage(tester, opened.unnamedId);
  expect(find.byKey(const Key('segment-toolbar-save')), findsNothing);
  return opened;
}

Future<_OpenedSegmentation> _openSegmentation(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({
    'onboardingComplete': true,
    'interfaceLanguage': 'fr',
    'automaticAudioAnalysis': false,
  });
  final preferences = await SharedPreferences.getInstance();
  final database = AppDatabase(NativeDatabase.memory());
  addTearDown(database.close);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  final podcastId = (await database.saveFeed(
    const FeedDraft(
      feedUrl: 'https://example.com/scilabus.xml',
      title: 'Scilabus',
      author: 'Viviane Lalande',
      description: '',
      episodes: [
        EpisodeDraft(
          guid: 'auto-brasserie',
          title: _episodeTitle,
          description: '',
          audioUrl: 'https://example.com/auto-brasserie.mp3',
          durationSeconds: 2927,
        ),
      ],
    ),
  )).podcastId;
  final episode = (await database.episodesForPodcast(podcastId)).single;
  await database.setDownloadPath(episode.id, '/tmp/auto-brasserie.mp3');
  await database.upsertEpisodeFingerprint(
    episodeId: episode.id,
    data: Uint8List(32),
    hopMicros: 123809,
    speech: Uint8List(0),
  );
  await database.setFingerprintEnvelope(
    episode.id,
    Uint8List(msToEnvelopeIndex(_durationMs)),
  );
  await database.upsertEpisodeLogMel(episodeId: episode.id, data: Uint8List(8));
  await database.markFingerprintDone(episode.id);

  final sting = await database.insertSegmentTemplate(
    podcastId: podcastId,
    kind: SkipSegmentKind.sting,
    label: 'Virgule acast',
    durationMs: 1145,
  );
  final backMarket = await database.insertSegmentTemplate(
    podcastId: podcastId,
    kind: SkipSegmentKind.ad,
    label: 'backmarket mackbook',
    durationMs: 29410,
  );
  final unnamedTemplate = await database.insertSegmentTemplate(
    podcastId: podcastId,
    kind: SkipSegmentKind.ad,
    label: '',
    durationMs: 29330,
  );
  await database.insertSkipSegment(
    episodeId: episode.id,
    startMs: 1438011,
    endMs: 1439156,
    kind: SkipSegmentKind.sting,
    source: SkipSegmentSource.manual,
    templateId: sting,
  );
  final backMarketId = await database.insertSkipSegment(
    episodeId: episode.id,
    startMs: _backMarketStartMs,
    endMs: _backMarketEndMs,
    kind: SkipSegmentKind.ad,
    source: SkipSegmentSource.manual,
    templateId: backMarket,
  );
  final unnamedId = await database.insertSkipSegment(
    episodeId: episode.id,
    startMs: _unnamedStartMs,
    endMs: _unnamedEndMs,
    kind: SkipSegmentKind.ad,
    source: SkipSegmentSource.manual,
    templateId: unnamedTemplate,
  );
  await database.insertSkipSegment(
    episodeId: episode.id,
    startMs: 1500449,
    endMs: 1501556,
    kind: SkipSegmentKind.sting,
    source: SkipSegmentSource.manual,
    templateId: sting,
  );

  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  _ScriptedPlayer? player;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        databaseProvider.overrideWithValue(database),
        playerProvider.overrideWith(() => player ??= _ScriptedPlayer()),
        audioAnalysisProvider.overrideWith(_IdleAnalysis.new),
      ],
      child: const PodavioApp(),
    ),
  );
  await _until(tester, find.text('Accueil'));

  await tester.tap(find.text('Abonnements'));
  await _untilRoute(tester, AppRoutes.podcasts);
  final show = find.descendant(
    of: find.byType(PodcastsPage),
    matching: find.text('Scilabus'),
  );
  await _until(tester, show);
  await tester.tap(show);
  await _untilRoute(tester, AppRoutes.podcast(podcastId));

  final episodeTile = find.descendant(
    of: find.byType(PodcastPage),
    matching: find.text(_episodeTitle),
  );
  await _until(tester, episodeTile);
  await tester.tap(episodeTile);
  await tester.pump();

  final container = ProviderScope.containerOf(
    tester.element(find.byType(AppShell)),
  );
  expect(container.read(playerProvider).episodeId, episode.id);
  container.read(playerSheetProvider.notifier).expand();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));

  final segmentation = find.byKey(const Key('episode-segmentation'));
  await _until(tester, segmentation);
  await tester.tap(segmentation);
  await _until(tester, find.text('Segmentation de l’épisode'));
  await _until(tester, find.byKey(Key('episode-passage-$unnamedId')));
  return _OpenedSegmentation(
    database: database,
    episodeId: episode.id,
    backMarketId: backMarketId,
    unnamedId: unnamedId,
    passageCount: 4,
    player: player!,
  );
}

Future<void> _selectPassage(
  WidgetTester tester,
  int id, {
  bool settle = true,
}) async {
  final passage = find.byKey(Key('episode-passage-$id'));
  await _until(tester, passage);
  await tester.ensureVisible(passage);
  await tester.tap(passage);
  await tester.pump();
  if (settle) await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _click(WidgetTester tester, Offset position) async {
  final mouse = await tester.startGesture(
    position,
    kind: PointerDeviceKind.mouse,
  );
  await mouse.up();
  await tester.pump();
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 50));
}

class _IdleAnalysis extends AudioAnalysisController {
  @override
  AudioAnalysisProgress build() => const AudioAnalysisProgress();

  @override
  Future<void> analyzeDownloaded(
    int podcastId, {
    Set<int>? spreadTemplateIds,
  }) async {}
}

class _ScriptedPlayer extends PlayerNotifier {
  final listens = <({int fromMs, int toMs})>[];

  @override
  PlayerUiState build() => const PlayerUiState();

  @override
  Future<void> restoreLastEpisode() async {}

  @override
  Future<void> persistPosition({bool recover = true}) async {}

  @override
  Future<void> reloadSkipSegments() async {}

  @override
  Future<void> playOrPauseEntry(
    EpisodeEntry entry, {
    PlaybackSource? source,
  }) async {
    state = state.copyWith(
      episodeId: entry.episode.id,
      podcastId: entry.podcast.id,
      title: entry.episode.title,
      podcastTitle: entry.podcast.title,
      playing: true,
      playbackSource: source,
    );
  }

  @override
  Future<void> previewPassage(
    EpisodeEntry entry, {
    required Duration position,
    required Duration end,
    int? segmentId,
    Set<int> holdIds = const {},
  }) async {
    listens.add((fromMs: position.inMilliseconds, toMs: end.inMilliseconds));
    state = state.copyWith(
      episodeId: entry.episode.id,
      podcastId: entry.podcast.id,
      title: entry.episode.title,
      podcastTitle: entry.podcast.title,
      playing: true,
      position: position,
      duration: end,
    );
  }

  @override
  Future<void> stopPlayback() async {
    state = state.copyWith(playing: false);
  }
}

String _route(WidgetTester tester) {
  return GoRouter.of(tester.element(find.byType(AppShell))).state.uri.path;
}

Future<void> _until(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 40 && finder.evaluate().isEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(finder, findsWidgets);
}

Future<void> _untilRoute(WidgetTester tester, String path) async {
  for (var i = 0; i < 40 && _route(tester) != path; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(_route(tester), path);
  await tester.pump(const Duration(milliseconds: 400));
}
