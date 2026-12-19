import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/app_database.dart';
import 'package:podavio/data/audio_analysis.dart';
import 'package:podavio/data/models.dart';
import 'package:podavio/data/providers.dart';
import 'package:podavio/data/segment_edit.dart';
import 'package:podavio/data/skip_segments.dart';
import 'package:podavio/data/analysis_overview.dart';
import 'package:podavio/data/download_controller.dart';
import 'package:podavio/ui/podcast/skip_classification_page.dart';
import 'package:podavio/ui/settings/analysis_status_mark.dart';
import 'package:podavio/ui/widgets/episode_tile.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the page lists episodes and leaves passages to analysis', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final podcastId = (await database.saveFeed(
      const FeedDraft(
        feedUrl: 'https://example.com/feed.xml',
        title: 'Essai',
        author: 'Auteur',
        description: 'Description',
        episodes: [
          EpisodeDraft(
            guid: 'a',
            title: 'Un',
            description: 'Notes',
            audioUrl: 'https://example.com/a.mp3',
          ),
        ],
      ),
    )).podcastId;

    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          databaseProvider.overrideWithValue(database),
          podcastAnalysisKickProvider.overrideWith((ref, id) {}),
        ],
        child: MaterialApp(home: SkipClassificationPage(podcastId: podcastId)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final texts = tester
        .widgetList<Text>(find.byType(Text))
        .map((text) => text.data)
        .whereType<String>()
        .toList();
    if (!texts.contains('Analyser les épisodes téléchargés')) {
      throw StateError('bouton manquant: $texts');
    }
    if (texts.any((text) => text.startsWith('Aucune portion créée'))) {
      throw StateError('les portions sont dans la gestion des analyses');
    }
    if (texts.any((text) => text.contains('titre de chapitre'))) {
      throw StateError('les chapitres ne sont plus proposés');
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('the episode stays listed without its passages', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final podcastId = (await database.saveFeed(
      const FeedDraft(
        feedUrl: 'https://example.com/feed.xml',
        title: 'Essai',
        author: 'Auteur',
        description: 'Description',
        episodes: [
          EpisodeDraft(
            guid: 'a',
            title: 'Episode pub',
            description: 'Notes',
            audioUrl: 'https://example.com/a.mp3',
          ),
        ],
      ),
    )).podcastId;
    final episodeId = (await database.episodesForPodcast(podcastId)).single.id;
    await database.insertSkipSegment(
      episodeId: episodeId,
      startMs: 40000,
      endMs: 69000,
      kind: SkipSegmentKind.ad,
      source: SkipSegmentSource.fingerprint,
      matches: 3,
      confidence: 90,
    );
    final detected = await database.insertSegmentTemplate(
      podcastId: podcastId,
      kind: SkipSegmentKind.other,
      label: 'Refrain',
      durationMs: 18000,
    );
    await database.insertSkipSegment(
      episodeId: episodeId,
      startMs: 10000,
      endMs: 28000,
      kind: SkipSegmentKind.other,
      source: SkipSegmentSource.fingerprint,
      templateId: detected,
    );
    await createManualSegment(
      database,
      episodeId: episodeId,
      startMs: 100000,
      endMs: 115000,
      kind: SkipSegmentKind.intro,
      label: 'Générique',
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
          podcastAnalysisKickProvider.overrideWith((ref, id) {}),
        ],
        child: MaterialApp(home: SkipClassificationPage(podcastId: podcastId)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Générique'), findsNothing);
    expect(find.text('Refrain'), findsNothing);
    expect(find.text('Episode pub'), findsOneWidget);
    expect(find.byType(ExpansionTile), findsNothing);
    expect(await database.listSkipSegments(episodeId), hasLength(3));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('an analysed episode shows its segment counts', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final podcastId = (await database.saveFeed(
      const FeedDraft(
        feedUrl: 'https://example.com/feed.xml',
        title: 'Essai',
        author: 'Auteur',
        description: 'Description',
        episodes: [
          EpisodeDraft(
            guid: 'a',
            title: 'Episode pub',
            description: 'Notes',
            audioUrl: 'https://example.com/a.mp3',
          ),
        ],
      ),
    )).podcastId;
    final episodeId = (await database.episodesForPodcast(podcastId)).single.id;
    await database.upsertEpisodeFingerprint(
      episodeId: episodeId,
      data: Uint8List(32),
      hopMicros: 1,
    );
    await database.setFingerprintEnvelope(episodeId, Uint8List.fromList([1]));
    await database.insertSkipSegment(
      episodeId: episodeId,
      startMs: 0,
      endMs: 1000,
      kind: SkipSegmentKind.ad,
      source: SkipSegmentSource.fingerprint,
    );
    await createManualSegment(
      database,
      episodeId: episodeId,
      startMs: 10000,
      endMs: 18000,
      kind: SkipSegmentKind.intro,
      label: 'Générique',
    );
    await createManualSegment(
      database,
      episodeId: episodeId,
      startMs: 20000,
      endMs: 28000,
      kind: SkipSegmentKind.sponsor,
      label: 'Sponsor',
    );
    await createManualSegment(
      database,
      episodeId: episodeId,
      startMs: 30000,
      endMs: 38000,
      kind: SkipSegmentKind.ad,
      label: 'Pub',
    );

    final counted = await database.watchEpisodeSegmentCounts(podcastId).first;
    expect(counted[episodeId], {
      SkipSegmentKind.intro: 1,
      SkipSegmentKind.ad: 1,
      SkipSegmentKind.sponsor: 1,
    });

    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          databaseProvider.overrideWithValue(database),
          podcastAnalysisKickProvider.overrideWith((ref, id) {}),
        ],
        child: MaterialApp(home: SkipClassificationPage(podcastId: podcastId)),
      ),
    );
    await tester.pump();
    for (var i = 0; i < 20 && find.text('1').evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.text('Analysé'), findsNothing);
    expect(find.text('1'), findsNWidgets(3));
    expect(find.text('Générique'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('the analysis line names the episode and the current step', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final podcastId = (await database.saveFeed(
      const FeedDraft(
        feedUrl: 'https://example.com/feed.xml',
        title: 'Essai',
        author: 'Auteur',
        description: 'Description',
        episodes: [
          EpisodeDraft(
            guid: 'a',
            title: 'Un',
            description: 'Notes',
            audioUrl: 'https://example.com/a.mp3',
          ),
        ],
      ),
    )).podcastId;
    final episodeId = (await database.episodesForPodcast(podcastId)).single.id;
    final progress = AudioAnalysisProgress(
      runningEpisodeId: episodeId,
      runningPodcastId: podcastId,
      runningDurationSeconds: 600,
      runningSince: DateTime.now().subtract(const Duration(seconds: 5)),
      step: AnalysisStep.decoding,
      stepAt: DateTime.now(),
      pending: [
        (episodeId: episodeId + 1, podcastId: podcastId, durationSeconds: 600),
      ],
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
          podcastAnalysisKickProvider.overrideWith((ref, id) {}),
          audioAnalysisProvider.overrideWith(() => _FixedAnalysis(progress)),
        ],
        child: MaterialApp(home: SkipClassificationPage(podcastId: podcastId)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Un'), findsOneWidget);
    expect(find.text('Décodage de l’audio'), findsOneWidget);
    expect(find.text('Détail des analyses'), findsNothing);
    expect(find.text('Analyse en cours (2 restants)'), findsNothing);
    expect(
      find.text('Analyser automatiquement les téléchargements'),
      findsOneWidget,
    );
    final button = find.widgetWithText(FilledButton, 'Arrêter les analyses');
    expect(button, findsOneWidget);
    final filled = tester.widget<FilledButton>(button);
    expect(
      filled.style?.backgroundColor?.resolve({}),
      analysisStatusColors(Brightness.light).danger,
    );
    expect(
      find.descendant(of: button, matching: find.byType(SvgPicture)),
      findsOneWidget,
    );
    expect(
      tester
          .widget<Padding>(
            find.ancestor(of: button, matching: find.byType(Padding)).first,
          )
          .child,
      isA<FilledButton>(),
    );
    expect(
      tester
          .widgetList<AnalysisStatusMark>(find.byType(AnalysisStatusMark))
          .any((mark) => mark.status == AnalysisOverviewStatus.inProgress),
      isTrue,
    );
    expect(
      tester.widget<ExpansionTile>(find.byType(ExpansionTile)).enabled,
      isTrue,
    );
    expect(find.byIcon(Icons.expand_more), findsNothing);
    final rights = [
      for (final element in find.byType(AnalysisStatusMark).evaluate())
        tester.getRect(find.byWidget(element.widget)).right,
    ];
    expect(rights, isNotEmpty);
    for (final edge in rights) {
      expect(edge, rights.first);
    }

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('the analysis percent stays visible during a download', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final podcastId = (await database.saveFeed(
      const FeedDraft(
        feedUrl: 'https://example.com/feed.xml',
        title: 'Essai',
        author: 'Auteur',
        description: 'Description',
        episodes: [
          EpisodeDraft(
            guid: 'a',
            title: 'Podchiasse les applis de rencontre et les lourds jets',
            description: 'Notes',
            audioUrl: 'https://example.com/a.mp3',
          ),
        ],
      ),
    )).podcastId;
    final episodeId = (await database.episodesForPodcast(podcastId)).single.id;
    final progress = AudioAnalysisProgress(
      runningEpisodeId: episodeId,
      runningPodcastId: podcastId,
      runningDurationSeconds: 6606,
      runningSince: DateTime.now().subtract(const Duration(seconds: 30)),
      step: AnalysisStep.decoding,
      stepAt: DateTime.now(),
      decodeSamples: 1000,
      decodeExpected: 10000,
      decodeSampleRate: 11025,
      decodeStarted: DateTime.now().subtract(const Duration(seconds: 20)),
    );

    tester.view.physicalSize = const Size(411, 891);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          databaseProvider.overrideWithValue(database),
          podcastAnalysisKickProvider.overrideWith((ref, id) {}),
          audioAnalysisProvider.overrideWith(() => _FixedAnalysis(progress)),
          downloadProgressProvider.overrideWith(
            () => _FixedDownloads({episodeId: 0.42}),
          ),
        ],
        child: MaterialApp(home: SkipClassificationPage(podcastId: podcastId)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final percent = find.text('12 %');
    expect(percent, findsOneWidget);
    expect(find.text('0 %'), findsNothing);
    final rect = tester.getRect(percent);
    expect(rect.right, lessThanOrEqualTo(411));
    expect(rect.left, greaterThanOrEqualTo(0));
    expect(rect.width, greaterThan(0));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('a waiting download shows the clock while analysis runs', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final podcastId = (await database.saveFeed(
      const FeedDraft(
        feedUrl: 'https://example.com/feed.xml',
        title: 'Essai',
        author: 'Auteur',
        description: 'Description',
        episodes: [
          EpisodeDraft(
            guid: 'a',
            title: 'Un',
            description: 'Notes',
            audioUrl: 'https://example.com/a.mp3',
          ),
          EpisodeDraft(
            guid: 'b',
            title: 'Deux',
            description: 'Notes',
            audioUrl: 'https://example.com/b.mp3',
          ),
          EpisodeDraft(
            guid: 'c',
            title: 'Trois',
            description: 'Notes',
            audioUrl: 'https://example.com/c.mp3',
          ),
        ],
      ),
    )).podcastId;
    final episodes = await database.episodesForPodcast(podcastId);
    final runningId = episodes
        .singleWhere((episode) => episode.title == 'Un')
        .id;
    final waitingId = episodes
        .singleWhere((episode) => episode.title == 'Deux')
        .id;
    await database.setDownloadPath(runningId, '/tmp/a.mp3');
    await database.setDownloadPath(waitingId, '/tmp/b.mp3');
    final progress = AudioAnalysisProgress(
      runningEpisodeId: runningId,
      runningPodcastId: podcastId,
      runningDurationSeconds: 600,
      runningSince: DateTime.now(),
      step: AnalysisStep.decoding,
      stepAt: DateTime.now(),
    );

    tester.view.physicalSize = const Size(411, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          databaseProvider.overrideWithValue(database),
          podcastAnalysisKickProvider.overrideWith((ref, id) {}),
          audioAnalysisProvider.overrideWith(() => _FixedAnalysis(progress)),
        ],
        child: MaterialApp(home: SkipClassificationPage(podcastId: podcastId)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    AnalysisStatusMark markOf(String title) {
      final tile = find.ancestor(
        of: find.text(title),
        matching: find.byType(ListTile),
      );
      return tester.widget<AnalysisStatusMark>(
        find.descendant(
          of: tile.first,
          matching: find.byType(AnalysisStatusMark),
        ),
      );
    }

    expect(markOf('Un').status, AnalysisOverviewStatus.inProgress);
    expect(markOf('Deux').status, AnalysisOverviewStatus.pending);
    expect(find.text('Pas encore analysé'), findsNWidgets(2));
    expect(
      find.descendant(
        of: find
            .ancestor(of: find.text('Trois'), matching: find.byType(ListTile))
            .first,
        matching: find.byType(AnalysisStatusMark),
      ),
      findsNothing,
    );
    expect(find.byIcon(Icons.cloud_outlined), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('a failed analysis shows the error mark', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final podcastId = (await database.saveFeed(
      const FeedDraft(
        feedUrl: 'https://example.com/feed.xml',
        title: 'Essai',
        author: 'Auteur',
        description: 'Description',
        episodes: [
          EpisodeDraft(
            guid: 'a',
            title: 'Un',
            description: 'Notes',
            audioUrl: 'https://example.com/a.mp3',
          ),
        ],
      ),
    )).podcastId;
    final episodeId = (await database.episodesForPodcast(podcastId)).single.id;
    await database.setDownloadPath(episodeId, '/tmp/a.mp3');
    await database.markFingerprintFailed(episodeId);

    tester.view.physicalSize = const Size(411, 891);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          databaseProvider.overrideWithValue(database),
          podcastAnalysisKickProvider.overrideWith((ref, id) {}),
        ],
        child: MaterialApp(home: SkipClassificationPage(podcastId: podcastId)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Échec'), findsOneWidget);
    expect(find.text('Pas encore analysé'), findsNothing);
    expect(
      tester.widget<AnalysisStatusMark>(find.byType(AnalysisStatusMark)).status,
      AnalysisOverviewStatus.failed,
    );
    expect(find.byType(ExpansionTile), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('a download hides the analysis indicator', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final podcastId = (await database.saveFeed(
      const FeedDraft(
        feedUrl: 'https://example.com/feed.xml',
        title: 'Essai',
        author: 'Auteur',
        description: 'Description',
        episodes: [
          EpisodeDraft(
            guid: 'a',
            title: 'Un',
            description: 'Notes',
            audioUrl: 'https://example.com/a.mp3',
          ),
        ],
      ),
    )).podcastId;
    final episodeId = (await database.episodesForPodcast(podcastId)).single.id;

    tester.view.physicalSize = const Size(411, 891);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          databaseProvider.overrideWithValue(database),
          podcastAnalysisKickProvider.overrideWith((ref, id) {}),
          downloadProgressProvider.overrideWith(
            () => _FixedDownloads({episodeId: 0.42}),
          ),
        ],
        child: MaterialApp(home: SkipClassificationPage(podcastId: podcastId)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('0 %'), findsNothing);
    expect(find.byType(AnalysisStatusMark), findsNothing);
    expect(find.byType(DownloadProgressRing), findsOneWidget);
    expect(find.byType(ExpansionTile), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets(
    'a finished analysis updates its row without reordering the list',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final preferences = await SharedPreferences.getInstance();
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final podcastId = (await database.saveFeed(
        FeedDraft(
          feedUrl: 'https://example.com/feed.xml',
          title: 'Essai',
          author: 'Auteur',
          description: 'Description',
          episodes: [
            EpisodeDraft(
              guid: 'recent',
              title: 'Récent',
              description: 'Notes',
              audioUrl: 'https://example.com/recent.mp3',
              publishedAt: DateTime.utc(2024, 6, 1),
            ),
            EpisodeDraft(
              guid: 'old',
              title: 'Ancien',
              description: 'Notes',
              audioUrl: 'https://example.com/old.mp3',
              publishedAt: DateTime.utc(2024, 1, 1),
            ),
          ],
        ),
      )).podcastId;
      final episodes = await database.episodesForPodcast(podcastId);
      final recentId = episodes.singleWhere((e) => e.title == 'Récent').id;
      final oldId = episodes.singleWhere((e) => e.title == 'Ancien').id;
      await database.setDownloadPath(recentId, '/tmp/recent.mp3');
      await database.setDownloadPath(oldId, '/tmp/old.mp3');
      final analysis = _StepAnalysis(
        AudioAnalysisProgress(
          runningEpisodeId: oldId,
          runningPodcastId: podcastId,
          step: AnalysisStep.decoding,
          stepAt: DateTime.utc(2024, 6, 2),
        ),
      );

      tester.view.physicalSize = const Size(411, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(preferences),
            databaseProvider.overrideWithValue(database),
            podcastAnalysisKickProvider.overrideWith((ref, id) {}),
            audioAnalysisProvider.overrideWith(() => analysis),
          ],
          child: MaterialApp(
            home: SkipClassificationPage(podcastId: podcastId),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(_episodeTitles(tester), ['Récent', 'Ancien']);

      await database.upsertEpisodeFingerprint(
        episodeId: oldId,
        data: Uint8List(32),
        hopMicros: 123809,
        speech: Uint8List(1),
      );
      await database.markFingerprintDone(oldId);
      await database.setFingerprintEnvelope(oldId, Uint8List.fromList([1]));
      analysis.show(const AudioAnalysisProgress());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(_episodeTitles(tester), ['Récent', 'Ancien']);
      expect(find.text('Analysé'), findsOneWidget);
      expect(find.text('Pas encore analysé'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));
    },
  );
}

List<String> _episodeTitles(WidgetTester tester) {
  return [
    for (final tile in tester.widgetList<ListTile>(find.byType(ListTile)))
      if (tile.title is Text &&
          ((tile.title! as Text).data == 'Récent' ||
              (tile.title! as Text).data == 'Ancien'))
        (tile.title! as Text).data!,
  ];
}

class _FixedDownloads extends DownloadProgressNotifier {
  _FixedDownloads(this.values);

  final Map<int, double> values;

  @override
  Map<int, double> build() => values;
}

class _FixedAnalysis extends AudioAnalysisController {
  _FixedAnalysis(this.progress);

  final AudioAnalysisProgress progress;

  @override
  AudioAnalysisProgress build() => progress;
}

class _StepAnalysis extends AudioAnalysisController {
  _StepAnalysis(this.progress);

  AudioAnalysisProgress progress;

  @override
  AudioAnalysisProgress build() => progress;

  void show(AudioAnalysisProgress next) {
    progress = next;
    state = next;
  }
}
