import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:integration_test/integration_test.dart';
import 'package:podavio/app.dart';
import 'package:podavio/data/app_database.dart';
import 'package:podavio/data/providers.dart';
import 'package:podavio/player/player_controller.dart';
import 'package:podavio/player/player_sheet_controller.dart';
import 'package:podavio/ui/podcasts_page.dart';
import 'package:podavio/ui/router.dart';
import 'package:podavio/ui/shell.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'back minimizes the shell while an episode is playing',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 50));
      });

      var backgrounds = 0;
      var systemPops = 0;
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('org.podavio.app/activity'),
        (call) async {
          if (call.method == 'moveToBackground') backgrounds++;
          return null;
        },
      );
      messenger.setMockMethodCallHandler(SystemChannels.platform, (
        call,
      ) async {
        if (call.method == 'SystemNavigator.pop') systemPops++;
        return null;
      });
      addTearDown(() async {
        messenger.setMockMethodCallHandler(
          const MethodChannel('org.podavio.app/activity'),
          null,
        );
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      });

      SharedPreferences.setMockInitialValues({'onboardingComplete': true});
      final preferences = await SharedPreferences.getInstance();
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final podcastId = await database.into(database.podcasts).insert(
        PodcastsCompanion.insert(
          feedUrl: 'https://example.com/feed.xml',
          title: 'Une émission',
          subscribedAt: DateTime.utc(2026, 1, 1),
        ),
      );
      final episodeId = await database.into(database.episodes).insert(
        EpisodesCompanion.insert(
          podcastId: podcastId,
          guid: 'episode-1',
          title: 'Un épisode',
          audioUrl: 'https://example.com/episode.mp3',
        ),
      );
      final playback = _Playback(
        episodeId: episodeId,
        podcastId: podcastId,
      );

      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(preferences),
            databaseProvider.overrideWithValue(database),
            playerProvider.overrideWith(() => _ScriptedPlayer(playback)),
          ],
          child: const PodavioApp(),
        ),
      );
      await _until(tester, find.text('Accueil'));

      await _back(tester);
      expect(_route(tester), AppRoutes.home);
      expect(backgrounds, 1);
      expect(systemPops, 0);

      await _openTab(tester, 'Abonnements', AppRoutes.podcasts);
      await _back(tester);
      expect(_route(tester), AppRoutes.podcasts);
      expect(backgrounds, 2);

      await _openTab(tester, 'Bibliothèque', AppRoutes.library);
      await _back(tester);
      expect(_route(tester), AppRoutes.library);
      expect(backgrounds, 3);

      await _openTab(tester, 'Explorer', AppRoutes.discover);
      await _back(tester);
      expect(_route(tester), AppRoutes.discover);
      expect(backgrounds, 4);

      await _openTab(tester, 'Abonnements', AppRoutes.podcasts);
      final podcast = find.descendant(
        of: find.byType(PodcastsPage),
        matching: find.text('Une émission'),
      );
      await _until(tester, podcast);
      await tester.tap(podcast);
      await _untilRoute(tester, AppRoutes.podcast(podcastId));
      final beforeNestedBack = backgrounds;
      await _back(tester);
      expect(_route(tester), AppRoutes.podcasts);
      expect(backgrounds, beforeNestedBack);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(AppShell)),
      );
      container.read(playerSheetProvider.notifier).expand();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byTooltip('Réduire').hitTestable(), findsOneWidget);
      await _back(tester);
      expect(find.byTooltip('Réduire').hitTestable(), findsNothing);
      expect(_route(tester), AppRoutes.podcasts);
      expect(backgrounds, beforeNestedBack);

      playback.apply?.call(false);
      await tester.pump();
      await _back(tester);
      expect(systemPops, 1);
      expect(backgrounds, beforeNestedBack);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    },
  );
}

class _Playback {
  _Playback({required this.episodeId, required this.podcastId});

  final int episodeId;
  final int podcastId;
  void Function(bool playing)? apply;
}

class _ScriptedPlayer extends PlayerNotifier {
  _ScriptedPlayer(this.playback);

  final _Playback playback;

  PlayerUiState _state(bool playing) {
    return PlayerUiState(
      episodeId: playback.episodeId,
      podcastId: playback.podcastId,
      title: 'Un épisode',
      podcastTitle: 'Une émission',
      playing: playing,
    );
  }

  @override
  PlayerUiState build() {
    playback.apply = (playing) => state = _state(playing);
    return _state(true);
  }

  @override
  Future<void> restoreLastEpisode() async {}

  @override
  Future<void> persistPosition({bool recover = true}) async {}

  @override
  Future<void> toggle() async {}
}

String _route(WidgetTester tester) {
  return GoRouter.of(tester.element(find.byType(AppShell))).state.uri.path;
}

Future<void> _openTab(WidgetTester tester, String label, String path) async {
  final tooltip = find.byTooltip(label);
  final target = tooltip.evaluate().isNotEmpty ? tooltip : find.text(label);
  await tester.tap(target.first);
  await _untilRoute(tester, path);
}

Future<void> _back(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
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
