import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:integration_test/integration_test.dart';
import 'package:podavio/app.dart';
import 'package:podavio/data/app_database.dart';
import 'package:podavio/data/models.dart';
import 'package:podavio/data/providers.dart';
import 'package:podavio/player/playback_source.dart';
import 'package:podavio/player/player_controller.dart';
import 'package:podavio/player/player_sheet_controller.dart';
import 'package:podavio/ui/player/player_queue.dart';
import 'package:podavio/ui/podcast/podcast_page.dart';
import 'package:podavio/ui/podcasts_page.dart';
import 'package:podavio/ui/router.dart';
import 'package:podavio/ui/shell.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'playing an episode from a podcast puts older ones behind and newer ones ahead',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'onboardingComplete': true,
        'interfaceLanguage': 'fr',
      });
      final preferences = await SharedPreferences.getInstance();
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 50));
      });
      final podcastId = (await database.saveFeed(
        FeedDraft(
          feedUrl: 'https://example.com/feed.xml',
          title: 'Une émission',
          author: 'Auteur',
          description: '',
          episodes: [
            EpisodeDraft(
              guid: 'old',
              title: 'Ancien',
              description: '',
              audioUrl: 'https://example.com/old.mp3',
              publishedAt: DateTime.utc(2024, 1, 1),
            ),
            EpisodeDraft(
              guid: 'middle',
              title: 'Milieu',
              description: '',
              audioUrl: 'https://example.com/middle.mp3',
              publishedAt: DateTime.utc(2024, 6, 1),
            ),
            EpisodeDraft(
              guid: 'new',
              title: 'Récent',
              description: '',
              audioUrl: 'https://example.com/new.mp3',
              publishedAt: DateTime.utc(2025, 1, 1),
            ),
          ],
        ),
      )).podcastId;
      final episodes = await database.watchEpisodes(podcastId: podcastId).first;
      final byTitle = {
        for (final entry in episodes) entry.episode.title: entry.episode.id,
      };

      tester.view.physicalSize = const Size(412, 915);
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
        matching: find.text('Une émission'),
      );
      await _until(tester, show);
      await tester.tap(show);
      await _untilRoute(tester, AppRoutes.podcast(podcastId));

      final middle = find.descendant(
        of: find.byType(PodcastPage),
        matching: find.text('Milieu'),
      );
      await _scrollTo(tester, middle);
      await tester.tap(middle);
      await tester.pump();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(AppShell)),
      );
      final source = container.read(playerProvider).playbackSource;
      expect(source.query.podcastId, podcastId);
      expect(source.query.oldestFirst, isTrue);
      expect(container.read(playerProvider).episodeId, byTitle['Milieu']);

      container.read(playerSheetProvider.notifier).expand();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byTooltip('File d’attente'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final queue = find.byType(PlayerQueue);
      await _until(tester, queue);
      expect(
        find.descendant(
          of: queue,
          matching: find.byKey(ValueKey('prev-${byTitle['Ancien']}')),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: queue, matching: find.text('Ancien')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: queue, matching: find.text('Précédents')),
        findsOneWidget,
      );
      final recentId = byTitle['Récent']!;
      expect(
        find.descendant(
          of: queue,
          matching: find.byKey(ValueKey<int>(recentId)),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: queue, matching: find.text('Récent')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: queue, matching: find.text('À suivre')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: queue,
          matching: find.byKey(ValueKey('prev-${byTitle['Récent']}')),
        ),
        findsNothing,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    },
  );
}

class _QuietPlayer extends PlayerNotifier {
  @override
  PlayerUiState build() {
    return const PlayerUiState();
  }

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

Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 8 && finder.hitTestable().evaluate().isEmpty; i++) {
    await tester.drag(find.byType(PodcastPage), const Offset(0, -300));
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(finder.hitTestable(), findsOneWidget);
}
