import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:podavio/data/app_database.dart';
import 'package:podavio/data/asr_models.dart';
import 'package:podavio/data/models.dart';
import 'package:podavio/data/providers.dart';
import 'package:podavio/l10n/l10n.dart';
import 'package:podavio/player/player_controller.dart';
import 'package:podavio/ui/player/player_now_playing.dart';
import 'package:podavio/ui/player/player_scaffold.dart';

import 'package:podavio/ui/player/transcript_panel.dart';

import 'package:podavio/ui/settings/transcription_management_page.dart';
import 'package:podavio/ui/widgets/cover.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _StubPlayer extends PlayerNotifier {
  _StubPlayer(this.episodeId);
  final int episodeId;

  @override
  PlayerUiState build() => PlayerUiState(
    episodeId: episodeId,
    title: 'Episode title',
    podcastTitle: 'Show',
    duration: const Duration(minutes: 2),
  );

  @override
  Future<void> toggle() async {
    state = PlayerUiState(
      episodeId: episodeId,
      title: 'Episode title',
      podcastTitle: 'Show',
      duration: const Duration(minutes: 2),
      playing: !state.playing,
      position: state.position,
    );
  }
}

Future<({AppDatabase db, int episodeId})> _episode() async {
  final database = AppDatabase(NativeDatabase.memory());
  final podcastId = (await database.saveFeed(
    const FeedDraft(
      feedUrl: 'https://example.com/feed.xml',
      title: 'Show',
      author: 'A',
      description: '',
      language: 'fr-FR',
      episodes: [
        EpisodeDraft(
          guid: 'ep-1',
          title: 'Episode title',
          description: '',
          audioUrl: 'https://example.com/1.mp3',
          durationSeconds: 120,
        ),
      ],
    ),
  )).podcastId;
  final episode = (await database.episodesForPodcast(podcastId)).single;
  await database.setDownloadPath(episode.id, '/tmp/episode.mp3');
  return (db: database, episodeId: episode.id);
}

Future<void> _close(WidgetTester tester, AppDatabase database) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 50));
  await database.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('opening the transcript card does not start transcription', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final setup = await _episode();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          databaseProvider.overrideWithValue(setup.db),
          playerProvider.overrideWith(() => _StubPlayer(setup.episodeId)),
          downloadedAsrModelsProvider.overrideWith(
            (ref) async => [parakeetModelId],
          ),
        ],
        child: MaterialApp(
          home: InterfaceLocale(
            locale: const Locale('en'),
            child: Scaffold(
              body: TranscriptPreviewCard(episodeId: setup.episodeId),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byKey(const ValueKey('generate-transcript')), findsOneWidget);
    expect(find.text('Generate transcript'), findsOneWidget);
    expect(find.textContaining('Parakeet'), findsWidgets);
    expect(find.text('Export .vtt'), findsNothing);
    expect(await setup.db.transcriptMeta(setup.episodeId), isNull);
    expect(await setup.db.transcriptRanges(setup.episodeId), isEmpty);
    await _close(tester, setup.db);
  });

  testWidgets('opening the player or starting playback does not transcribe', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final setup = await _episode();
    tester.view.physicalSize = const Size(411, 914);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          databaseProvider.overrideWithValue(setup.db),
          playerProvider.overrideWith(() => _StubPlayer(setup.episodeId)),
          hasNextInQueueProvider.overrideWith((ref) => Stream.value(false)),
          downloadedAsrModelsProvider.overrideWith(
            (ref) async => [parakeetModelId],
          ),
        ],
        child: const MaterialApp(
          home: InterfaceLocale(
            locale: Locale('en'),
            child: PlayerPage(expanded: true),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    final container = ProviderScope.containerOf(
      tester.element(find.byType(PlayerPage)),
    );
    await container.read(playerProvider.notifier).toggle();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(container.read(playerProvider).playing, isTrue);
    expect(await setup.db.transcriptMeta(setup.episodeId), isNull);
    expect(await setup.db.transcriptRanges(setup.episodeId), isEmpty);
    await _close(tester, setup.db);
  });

  testWidgets('a finished download does not start transcription', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final database = AppDatabase(NativeDatabase.memory());
    final podcastId = (await database.saveFeed(
      const FeedDraft(
        feedUrl: 'https://example.com/feed.xml',
        title: 'Show',
        author: 'A',
        description: '',
        language: 'fr-FR',
        episodes: [
          EpisodeDraft(
            guid: 'ep-1',
            title: 'Episode title',
            description: '',
            audioUrl: 'https://example.com/1.mp3',
            durationSeconds: 120,
          ),
        ],
      ),
    )).podcastId;
    final episode = (await database.episodesForPodcast(podcastId)).single;
    await database.setDownloadPath(episode.id, '/tmp/episode.mp3');

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          databaseProvider.overrideWithValue(database),
          playerProvider.overrideWith(() => _StubPlayer(episode.id)),
          downloadedAsrModelsProvider.overrideWith(
            (ref) async => [parakeetModelId],
          ),
        ],
        child: MaterialApp(
          home: InterfaceLocale(
            locale: const Locale('en'),
            child: Scaffold(body: TranscriptPreviewCard(episodeId: episode.id)),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Generate transcript'), findsOneWidget);
    expect(await database.transcriptMeta(episode.id), isNull);
    await _close(tester, database);
  });

  testWidgets('management page states at phone size', (tester) async {
    tester.view.physicalSize = const Size(411, 914);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    Future<void> pumpPage(AppDatabase database) async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(preferences),
            databaseProvider.overrideWithValue(database),
          ],
          child: const InterfaceLocale(
            locale: Locale('en'),
            child: MaterialApp(home: TranscriptionManagementPage()),
          ),
        ),
      );
      await tester.pump();
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
      }
    }

    final empty = AppDatabase(NativeDatabase.memory());
    await pumpPage(empty);
    expect(find.text('Transcription management'), findsOneWidget);
    expect(find.text('No local transcripts yet.'), findsOneWidget);
    expect(find.byKey(const ValueKey('transcript-storage')), findsOneWidget);
    expect(find.text('Export .vtt'), findsNothing);
    await _close(tester, empty);

    Future<({AppDatabase db, int episodeId})> seeded(String status) async {
      final setup = await _episode();
      await setup.db.upsertTranscriptMeta(
        episodeId: setup.episodeId,
        source: 'local',
        status: status,
        modelId: parakeetModelId,
        progressPermille: status == 'ready' ? 1000 : 250,
      );
      await setup.db.appendLocalTranscript(
        episodeId: setup.episodeId,
        cues: [
          EpisodeTranscriptCuesCompanion.insert(
            episodeId: setup.episodeId,
            startMs: 0,
            endMs: 1000,
            body: 'Hello',
          ),
        ],
        startMs: 0,
        endMs: 20000,
        modelId: parakeetModelId,
      );
      return setup;
    }

    final running = await seeded('generating');
    await pumpPage(running.db);
    expect(find.text('In progress'), findsWidgets);
    expect(find.byKey(const ValueKey('stop-running-transcript')), findsOneWidget);
    expect(find.textContaining('00:20 / 02:00'), findsWidgets);
    expect(find.textContaining('Parakeet TDT 0.6B v3 (int8)'), findsWidgets);
    expect(tester.takeException(), isNull);
    await _close(tester, running.db);

    final paused = await seeded('paused');
    await pumpPage(paused.db);
    expect(find.text('Paused'), findsWidgets);
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Resume transcription'), findsOneWidget);
    expect(find.text('Open episode'), findsOneWidget);
    await tester.tapAt(const Offset(8, 8));
    await tester.pump();
    await _close(tester, paused.db);

    final done = await seeded('ready');
    await pumpPage(done.db);
    expect(find.text('Done'), findsWidgets);
    expect(find.text('Episode title'), findsOneWidget);
    expect(find.text('Show'), findsWidgets);
    await _close(tester, done.db);

    final failed = await seeded('error');
    await pumpPage(failed.db);
    expect(find.text('Error'), findsWidgets);
    await _close(tester, failed.db);

    final doomed = await seeded('ready');
    await pumpPage(doomed.db);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('delete-all-transcripts')),
      200,
    );
    await tester.tap(find.byKey(const ValueKey('delete-all-transcripts')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Delete all transcripts?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(await doomed.db.transcriptMeta(doomed.episodeId), isNotNull);

    await tester.tap(find.byKey(const ValueKey('delete-all-transcripts')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.byKey(const ValueKey('confirm-delete-all-transcripts')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(await doomed.db.transcriptMeta(doomed.episodeId), isNull);
    await _close(tester, doomed.db);
  });

  testWidgets('phone player keeps artwork and only the card peek', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final setup = await _episode();

    Future<void> check(Size size, double textScale) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(preferences),
            databaseProvider.overrideWithValue(setup.db),
            playerProvider.overrideWith(() => _StubPlayer(setup.episodeId)),
            hasNextInQueueProvider.overrideWith((ref) => Stream.value(false)),
            downloadedAsrModelsProvider.overrideWith(
              (ref) async => [parakeetModelId],
            ),
          ],
          child: MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(
                size: size,
                textScaler: TextScaler.linear(textScale),
              ),
              child: const InterfaceLocale(
                locale: Locale('en'),
                child: PlayerPage(expanded: true),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));

      final cover = tester.getSize(
        find.descendant(
          of: find.byType(PlayerNowPlaying),
          matching: find.byType(PodcastCover),
        ),
      );
      expect(cover.width, greaterThanOrEqualTo(96));
      expect(cover.height, greaterThanOrEqualTo(96));
      final scroll = tester.getRect(
        find.byKey(const ValueKey('player-transcript-scroll')),
      );
      final card = tester.getRect(find.byKey(const ValueKey('transcript-card')));
      final visible = scroll.bottom - card.top;
      expect(visible, inInclusiveRange(48, 96));
      expect(tester.takeException(), isNull);
    }

    await check(const Size(411, 914), 1);
    await check(const Size(360, 640), 1.3);
    await _close(tester, setup.db);
  });
}
