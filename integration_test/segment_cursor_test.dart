import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:integration_test/integration_test.dart';
import 'package:podavio/app.dart';
import 'package:podavio/data/app_database.dart';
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
const _unnamedStartMs = 1469893;
const _unnamedEndMs = 1499223;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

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
}

Future<void> _openUnnamedAd(WidgetTester tester) async {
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
  );
  await database.setFingerprintEnvelope(
    episode.id,
    Uint8List(msToEnvelopeIndex(2927000)),
  );
  await database.markFingerprintDone(episode.id);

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
    startMs: 1440022,
    endMs: 1469432,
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

  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        databaseProvider.overrideWithValue(database),
        playerProvider.overrideWith(_QuietPlayer.new),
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
  expect(
    find.text('Touchez l’onde pour poser le curseur de lecture.'),
    findsOneWidget,
  );
  expect(find.text('Lire depuis le curseur'), findsNothing);

  final unnamed = find.byKey(Key('episode-passage-$unnamedId'));
  await _until(tester, unnamed);
  await tester.ensureVisible(unnamed);
  await tester.tap(unnamed);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  expect(find.byKey(const Key('segment-toolbar-save')), findsNothing);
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

class _QuietPlayer extends PlayerNotifier {
  @override
  PlayerUiState build() => const PlayerUiState();

  @override
  Future<void> restoreLastEpisode() async {}

  @override
  Future<void> persistPosition({bool recover = true}) async {}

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
