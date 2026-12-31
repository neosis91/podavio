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

import 'package:podavio/ui/settings/transcription_settings_page.dart';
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

  testWidgets('management lists a transcript and delete all removes it', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final setup = await _episode();
    await setup.db.upsertTranscriptMeta(
      episodeId: setup.episodeId,
      source: 'local',
      status: 'ready',
      modelId: parakeetModelId,
      progressPermille: 1000,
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

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          databaseProvider.overrideWithValue(setup.db),
        ],
        child: const MaterialApp(
          home: InterfaceLocale(
            locale: Locale('en'),
            child: TranscriptionSettingsPage(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.scrollUntilVisible(
      find.text('Transcription management'),
      300,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Transcription management'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.byKey(ValueKey('transcript-manage-${setup.episodeId}')),
      200,
    );
    expect(
      find.byKey(ValueKey('transcript-manage-${setup.episodeId}')),
      findsOneWidget,
    );
    expect(find.textContaining('Parakeet TDT 0.6B v3 (int8)'), findsWidgets);
    expect(find.text('Export .vtt'), findsNothing);
    expect(find.byTooltip('Export .vtt'), findsNothing);

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('delete-all-transcripts')),
      300,
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('delete-all-transcripts')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('delete-all-transcripts')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(await setup.db.transcriptMeta(setup.episodeId), isNull);
    await _close(tester, setup.db);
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
