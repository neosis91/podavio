import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:integration_test/integration_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:podavio/app.dart';
import 'package:podavio/core/theme.dart';
import 'package:podavio/data/app_database.dart';
import 'package:podavio/data/chromaprint.dart';
import 'package:podavio/data/models.dart';
import 'package:podavio/data/providers.dart';
import 'package:podavio/data/skip_segments.dart';
import 'package:podavio/l10n/l10n.dart';
import 'package:podavio/player/player_controller.dart';
import 'package:podavio/ui/podcast/segment_editor_page.dart';
import 'package:podavio/ui/router.dart';
import 'package:podavio/ui/shell.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _coverDir = '/tmp/podavio-covers';
const _rawDir = '/tmp/podavio-raw';
const _audioPath = '/tmp/podavio-demo.wav';

class _Show {
  const _Show(this.slug, this.title, this.author, this.episodes);
  final String slug;
  final String title;
  final String author;
  final List<_Episode> episodes;
}

class _Episode {
  const _Episode(this.title, this.minutes, this.daysAgo);
  final String title;
  final int minutes;
  final int daysAgo;
}

const _shows = <_Show>[
  _Show('night-shift', 'Night Shift Radio', 'Ava Chen', [
    _Episode('The long way home', 42, 0),
    _Episode('Signals after midnight', 38, 2),
    _Episode('A map of quiet streets', 51, 6),
  ]),
  _Show('harbor-light', 'Harbor Light', 'Jonas Hale', [
    _Episode('Low tide notebook', 29, 1),
    _Episode('The last ferry', 34, 5),
  ]),
  _Show('field-notes', 'Field Notes Daily', 'Priya Raman', [
    _Episode('Moss on the north wall', 22, 0),
    _Episode('Counting herons', 27, 3),
  ]),
  _Show('quiet-workshop', 'Quiet Workshop', 'Leo Martins', [
    _Episode('Sharpening the plane', 46, 1),
    _Episode('Wood that remembers rain', 41, 8),
  ]),
  _Show('copper-pine', 'Copper and Pine', 'Mira Sol', [
    _Episode('A cabin inventory', 33, 2),
    _Episode('Smoke in the valley', 36, 7),
  ]),
  _Show('atlas-dark', 'Atlas After Dark', 'Noah Ellis', [
    _Episode('Unmarked platforms', 48, 0),
    _Episode('Night trains west', 44, 4),
  ]),
  _Show('paper-satellites', 'Paper Satellites', 'Hana Berg', [
    _Episode('Letters from orbit', 31, 1),
    _Episode('A paper antenna', 26, 9),
  ]),
  _Show('low-tide', 'Low Tide Stories', 'Samira Cole', [
    _Episode('The glass buoy', 39, 2),
    _Episode('Salt on the stairs', 35, 6),
  ]),
  _Show('northbound', 'Northbound', 'Eli Navarro', [
    _Episode('Mile marker 18', 28, 3),
    _Episode('Frost on the timetable', 32, 10),
  ]),
  _Show('signal-garden', 'Signal Garden', 'Ruth Adler', [
    _Episode('Frequencies in bloom', 24, 1),
    _Episode('The greenhouse receiver', 30, 5),
  ]),
  _Show('long-table', 'The Long Table', 'Omar Reid', [
    _Episode('Bread before the news', 37, 0),
    _Episode('Second sitting', 43, 4),
  ]),
  _Show('ember-hours', 'Ember Hours', 'Clara Voss', [
    _Episode('Keep the stove lit', 40, 2),
    _Episode('Ash and notebooks', 29, 8),
  ]),
  _Show('blue-hour', 'Blue Hour Lab', 'Kenji Mora', [
    _Episode('Measuring dusk', 25, 1),
    _Episode('A slower clock', 33, 7),
  ]),
  _Show('kindred-static', 'Kindred Static', 'June Park', [
    _Episode('Shared frequencies', 36, 3),
    _Episode('The spare room radio', 28, 11),
  ]),
  _Show('open-window', 'Open Window', 'Felix Ward', [
    _Episode('Street sounds at six', 21, 0),
    _Episode('Rain on the sill', 27, 4),
  ]),
  _Show('second-sunrise', 'Second Sunrise', 'Amelia Frost', [
    _Episode('Before the first tram', 34, 2),
    _Episode('Gold on the roofs', 31, 6),
  ]),
];

class _DemoPlayer extends PlayerNotifier {
  @override
  PlayerUiState build() => const PlayerUiState();

  @override
  Future<void> restoreLastEpisode() async {}

  @override
  Future<void> persistPosition({bool recover = true}) async {}

  void showEpisode(
    EpisodeEntry entry, {
    required bool playing,
    required Duration position,
  }) {
    state = PlayerUiState(
      episodeId: entry.episode.id,
      podcastId: entry.podcast.id,
      title: entry.episode.title,
      podcastTitle: entry.podcast.title,
      imagePath: entry.podcast.imagePath,
      playing: playing,
      position: position,
      duration: Duration(seconds: entry.episode.durationSeconds ?? 0),
    );
  }
}

Future<void> _loadScreenshotFonts() async {
  final root =
      Platform.environment['FLUTTER_ROOT'] ??
      '${Platform.environment['HOME']}/flutter';
  final dir = '$root/bin/cache/artifacts/material_fonts';
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final file in files) {
      final bytes = await File('$dir/$file').readAsBytes();
      loader.addFont(Future.value(ByteData.view(bytes.buffer)));
    }
    await loader.load();
  }

  await load('Roboto', [
    'Roboto-Regular.ttf',
    'Roboto-Medium.ttf',
    'Roboto-Bold.ttf',
    'Roboto-Black.ttf',
    'Roboto-Light.ttf',
  ]);
  await load('MaterialIcons', ['MaterialIcons-Regular.otf']);
}

Uint8List _demoEnvelope(int durationMs) {
  final hops = math.max(1, durationMs ~/ 20);
  final bytes = Uint8List(hops);
  for (var i = 0; i < hops; i++) {
    final t = i / hops;
    final speech = 70 + 50 * math.sin(i / 7.0) + 30 * math.sin(i / 19.0);
    final ad = t > 0.28 && t < 0.46;
    final level = ad ? 38 + 18 * math.sin(i / 4.0) : speech;
    bytes[i] = level.clamp(8, 240).round();
  }
  return bytes;
}

Future<void> _writeShot(WidgetTester tester, GlobalKey key, String name) async {
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 3);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('$_rawDir/$name.png');
    await file.writeAsBytes(bytes!.buffer.asUint8List());
  });
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  // Local covers decode off the test clock; wait so list tiles paint artwork.
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 700));
  });
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
}

Future<void> _precacheCovers(WidgetTester tester) async {
  final context = tester.element(find.byType(MaterialApp).first);
  await tester.runAsync(() async {
    for (final show in _shows) {
      await precacheImage(
        FileImage(File('$_coverDir/${show.slug}.png')),
        context,
      );
    }
  });
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final enabled = Platform.environment['PODAVIO_README_SCREENSHOTS'] == '1';
  if (!enabled) {
    testWidgets('readme screenshots stay idle unless requested', (tester) async {
      expect(enabled, isFalse);
    });
    return;
  }

  testWidgets('capture README screenshots from the real Podavio UI', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await _loadScreenshotFonts();
      await initializeDateFormatting('en');
      Directory(_rawDir).createSync(recursive: true);
      if (!File(_audioPath).existsSync()) {
        await File(_audioPath).writeAsBytes(List<int>.filled(2048, 1));
      }
    });

    SharedPreferences.setMockInitialValues({
      'onboardingComplete': true,
      'interfaceLanguage': 'en',
      'theme': 'dark',
      'automaticAudioAnalysis': false,
      'homeShelves': [
        'continue',
        'fresh',
        '-favorites',
        '-recent',
        '-random',
        '-preferred',
        '-downloads',
      ],
    });
    final preferences = await SharedPreferences.getInstance();
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
      await database.close();
    });

    final now = DateTime.now();
    final podcastIds = <String, int>{};
    for (final show in _shows) {
      final saved = await database.saveFeed(
        FeedDraft(
          feedUrl: 'https://example.com/${show.slug}.xml',
          title: show.title,
          author: show.author,
          description: '${show.title} is a demo show for Podavio screenshots.',
          imageUrl: 'https://covers.podavio.invalid/${show.slug}.png',
          episodes: [
            for (var i = 0; i < show.episodes.length; i++)
              EpisodeDraft(
                guid: '${show.slug}-$i',
                title: show.episodes[i].title,
                description: 'A demo episode used for README screenshots.',
                audioUrl: 'https://example.com/${show.slug}-$i.mp3',
                durationSeconds: show.episodes[i].minutes * 60,
                publishedAt: now.subtract(
                  Duration(days: show.episodes[i].daysAgo, hours: i + 1),
                ),
              ),
          ],
        ),
      );
      podcastIds[show.slug] = saved.podcastId;
      await database.setPodcastImagePath(
        saved.podcastId,
        '$_coverDir/${show.slug}.png',
      );
    }
    Future<EpisodeEntry> entryFor(String slug, int index) async {
      final episodes = await database.episodesForPodcast(podcastIds[slug]!);
      episodes.sort((a, b) {
        final aDate = a.publishedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
        final bDate = b.publishedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
        return bDate.compareTo(aDate);
      });
      return (await database.getEpisode(episodes[index].id))!;
    }

    final continueA = await entryFor('night-shift', 0);
    final continueB = await entryFor('harbor-light', 0);
    final continueC = await entryFor('quiet-workshop', 0);
    await database.setPosition(continueA.episode.id, 11 * 60 * 1000);
    await database.setPosition(continueB.episode.id, 8 * 60 * 1000);
    await database.setPosition(continueC.episode.id, 15 * 60 * 1000);

    final downloaded = await entryFor('field-notes', 0);
    await database.setDownloadPath(downloaded.episode.id, _audioPath);
    await database.setFavorite(continueB.episode.id, favorite: true);
    await database.setFavorite(
      (await entryFor('long-table', 0)).episode.id,
      favorite: true,
    );
    await database.setPosition(
      (await entryFor('atlas-dark', 0)).episode.id,
      0,
    );
    await database.setPosition(
      (await entryFor('open-window', 0)).episode.id,
      4 * 60 * 1000,
    );

    final adEpisode = await entryFor('ember-hours', 0);
    await database.setDownloadPath(adEpisode.episode.id, _audioPath);
    final durationMs = (adEpisode.episode.durationSeconds ?? 40 * 60) * 1000;
    await database.upsertEpisodeFingerprint(
      episodeId: adEpisode.episode.id,
      data: Uint8List.fromList(List<int>.filled(64, 7)),
      hopMicros: chromaprintStoredHopMicros,
    );
    await database.setFingerprintEnvelope(
      adEpisode.episode.id,
      _demoEnvelope(durationMs),
    );
    final adStart = (durationMs * 0.28).round();
    final adEnd = (durationMs * 0.46).round();
    final adSegmentId = await database.insertSkipSegment(
      episodeId: adEpisode.episode.id,
      startMs: adStart,
      endMs: adEnd,
      kind: SkipSegmentKind.ad,
      source: SkipSegmentSource.manual,
    );
    await database.insertSkipSegment(
      episodeId: adEpisode.episode.id,
      startMs: 0,
      endMs: 18000,
      kind: SkipSegmentKind.intro,
      source: SkipSegmentSource.manual,
    );

    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    tester.view.padding = const FakeViewPadding(top: 84, bottom: 48);
    tester.view.viewPadding = const FakeViewPadding(top: 84, bottom: 48);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        databaseProvider.overrideWithValue(database),
        playerProvider.overrideWith(_DemoPlayer.new),
      ],
    );
    addTearDown(container.dispose);

    final key = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: UncontrolledProviderScope(
          container: container,
          child: const PodavioApp(),
        ),
      ),
    );
    await _settle(tester);
    await _precacheCovers(tester);
    await _settle(tester);
    await _writeShot(tester, key, 'home');

    final router = GoRouter.of(tester.element(find.byType(AppShell)));
    router.go(AppRoutes.podcasts);
    await _settle(tester);
    await _writeShot(tester, key, 'subscriptions');

    router.go(AppRoutes.library);
    await _settle(tester);
    await _writeShot(tester, key, 'library');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));

    tester.view.padding = const FakeViewPadding(top: 84, bottom: 48);
    tester.view.viewPadding = const FakeViewPadding(top: 84, bottom: 48);
    final waveKey = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: waveKey,
        child: UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildDarkTheme(),
            locale: const Locale('en'),
            supportedLocales: const [Locale('en')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: InterfaceLocale(
              locale: const Locale('en'),
              child: SegmentEditorPage(segmentId: adSegmentId),
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
    await tester.pump(const Duration(milliseconds: 300));
    await _writeShot(tester, waveKey, 'ad-skip');

    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = FakeViewPadding.zero;
    tester.view.viewPadding = FakeViewPadding.zero;

    final desktop = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
        databaseProvider.overrideWithValue(database),
        playerProvider.overrideWith(_DemoPlayer.new),
      ],
    );
    addTearDown(desktop.dispose);

    final desktopKey = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: desktopKey,
        child: UncontrolledProviderScope(
          container: desktop,
          child: const PodavioApp(),
        ),
      ),
    );
    await _settle(tester);
    await _precacheCovers(tester);
    await _settle(tester);
    final desktopRouter = GoRouter.of(tester.element(find.byType(AppShell)));
    desktopRouter.go(AppRoutes.podcasts);
    await _settle(tester);
    desktopRouter.go(AppRoutes.podcast(podcastIds['night-shift']!));
    await _settle(tester);
    final playing = await entryFor('night-shift', 0);
    (desktop.read(playerProvider.notifier) as _DemoPlayer).showEpisode(
      playing,
      playing: true,
      position: const Duration(minutes: 11, seconds: 24),
    );
    await _settle(tester);
    await tester.runAsync(() async {
      final boundary =
          desktopKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$_rawDir/desktop.png').writeAsBytes(
        bytes!.buffer.asUint8List(),
      );
    });
    debugDefaultTargetPlatformOverride = null;
  });
}
