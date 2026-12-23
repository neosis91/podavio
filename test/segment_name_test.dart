import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/app_database.dart';
import 'package:podavio/data/models.dart';
import 'package:podavio/data/providers.dart';
import 'package:podavio/data/skip_segments.dart';
import 'package:podavio/player/player_controller.dart';
import 'package:podavio/ui/podcast/segment_editor_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('renaming a found passage updates every episode', (tester) async {
    final database = AppDatabase(NativeDatabase.memory());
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
            durationSeconds: 60,
          ),
          EpisodeDraft(
            guid: 'b',
            title: 'Deux',
            description: 'Notes',
            audioUrl: 'https://example.com/b.mp3',
            durationSeconds: 60,
          ),
        ],
      ),
    )).podcastId;
    final episodes = await database.episodesForPodcast(podcastId);
    final first = episodes.firstWhere((row) => row.title == 'Un');
    final second = episodes.firstWhere((row) => row.title == 'Deux');
    final templateId = await database.insertSegmentTemplate(
      podcastId: podcastId,
      kind: SkipSegmentKind.sponsor,
      label: 'Spot radio',
      durationMs: 8000,
    );
    final namedId = await database.insertSkipSegment(
      episodeId: first.id,
      startMs: 1000,
      endMs: 9000,
      kind: SkipSegmentKind.sponsor,
      source: SkipSegmentSource.manual,
      templateId: templateId,
    );
    final foundId = await database.insertSkipSegment(
      episodeId: second.id,
      startMs: 4000,
      endMs: 12000,
      kind: SkipSegmentKind.sponsor,
      source: SkipSegmentSource.fingerprint,
      templateId: templateId,
    );
    final unnamedId = await database.insertSkipSegment(
      episodeId: first.id,
      startMs: 20000,
      endMs: 28000,
      kind: SkipSegmentKind.sponsor,
      source: SkipSegmentSource.manual,
    );

    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          playerProvider.overrideWith(() => _StubPlayer()),
        ],
        child: MaterialApp(home: SegmentEditorPage.browse(episodeId: first.id)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.byKey(Key('episode-passage-$namedId')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('segment-name')), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('segment-name')))
          .controller
          ?.text,
      'Spot radio',
    );
    expect(find.byKey(const Key('segment-toolbar-save')), findsNothing);

    await tester.enterText(
      find.byKey(const Key('segment-name')),
      'Nouveau nom',
    );
    await tester.pump();
    expect(find.byKey(const Key('segment-toolbar-save')), findsOneWidget);

    await tester.tap(find.byKey(const Key('segment-toolbar-cancel')));
    await tester.pump();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('segment-name')))
          .controller
          ?.text,
      'Spot radio',
    );
    expect(find.byKey(const Key('segment-toolbar-save')), findsNothing);

    await tester.enterText(
      find.byKey(const Key('segment-name')),
      'Nouveau nom',
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('segment-toolbar-save')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      (await database.segmentTemplateById(templateId))?.label,
      'Nouveau nom',
    );
    expect((await database.skipSegmentById(namedId))?.templateId, templateId);
    expect((await database.skipSegmentById(foundId))?.templateId, templateId);
    expect(find.text('Nouveau nom'), findsWidgets);
    expect(find.byKey(const Key('segment-toolbar-save')), findsNothing);

    await tester.tap(find.byKey(Key('episode-passage-$unnamedId')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('segment-name')), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    await database.close();
  });

  testWidgets('renaming a found occurrence keeps its source and print', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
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
            durationSeconds: 60,
          ),
          EpisodeDraft(
            guid: 'b',
            title: 'Deux',
            description: 'Notes',
            audioUrl: 'https://example.com/b.mp3',
            durationSeconds: 60,
          ),
        ],
      ),
    )).podcastId;
    final episodes = await database.episodesForPodcast(podcastId);
    final first = episodes.firstWhere((row) => row.title == 'Un');
    final second = episodes.firstWhere((row) => row.title == 'Deux');
    final print = Uint8List.fromList(List<int>.filled(32, 7));
    final templateId = await database.insertSegmentTemplate(
      podcastId: podcastId,
      kind: SkipSegmentKind.sponsor,
      label: 'Spot radio',
      fingerprint: print,
      durationMs: 8000,
    );
    await database.insertSkipSegment(
      episodeId: first.id,
      startMs: 1000,
      endMs: 9000,
      kind: SkipSegmentKind.sponsor,
      source: SkipSegmentSource.manual,
      templateId: templateId,
    );
    final foundId = await database.insertSkipSegment(
      episodeId: second.id,
      startMs: 4000,
      endMs: 12000,
      kind: SkipSegmentKind.sponsor,
      source: SkipSegmentSource.fingerprint,
      templateId: templateId,
    );

    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          playerProvider.overrideWith(() => _StubPlayer()),
        ],
        child: MaterialApp(
          home: SegmentEditorPage.browse(episodeId: second.id),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.byKey(Key('episode-passage-$foundId')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.enterText(
      find.byKey(const Key('segment-name')),
      'Nouveau nom',
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('segment-toolbar-save')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final found = (await database.skipSegmentById(foundId))!;
    expect(found.source, SkipSegmentSource.fingerprint);
    expect((found.startMs, found.endMs), (4000, 12000));
    final template = (await database.segmentTemplateById(templateId))!;
    expect(template.label, 'Nouveau nom');
    expect(template.fingerprint, print);
    expect(template.durationMs, 8000);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    await database.close();
  });

  testWidgets('choosing another passage asks before dropping edits', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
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
            durationSeconds: 60,
          ),
        ],
      ),
    )).podcastId;
    final episode = (await database.episodesForPodcast(podcastId)).single;
    final firstId = await database.insertSkipSegment(
      episodeId: episode.id,
      startMs: 1000,
      endMs: 9000,
      kind: SkipSegmentKind.sponsor,
      source: SkipSegmentSource.manual,
    );
    final secondId = await database.insertSkipSegment(
      episodeId: episode.id,
      startMs: 20000,
      endMs: 28000,
      kind: SkipSegmentKind.sponsor,
      source: SkipSegmentSource.manual,
    );

    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          playerProvider.overrideWith(() => _StubPlayer()),
        ],
        child: MaterialApp(
          home: SegmentEditorPage.browse(episodeId: episode.id),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.byKey(Key('episode-passage-$firstId')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.byKey(const Key('start-plus')));
    await tester.pump();
    expect(find.byKey(const Key('segment-toolbar-save')), findsOneWidget);

    await tester.tap(find.byKey(Key('episode-passage-$secondId')));
    await tester.pump();
    expect(find.text('Abandonner les modifications ?'), findsOneWidget);
    await tester.tap(find.text('Abandonner'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('segment-toolbar-save')), findsNothing);
    expect((await database.skipSegmentById(firstId))!.startMs, 1000);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    await database.close();
  });

  testWidgets('browse places the play cursor on a segmented passage', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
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
            durationSeconds: 2927,
          ),
        ],
      ),
    )).podcastId;
    final episode = (await database.episodesForPodcast(podcastId)).single;
    await database.insertSkipSegment(
      episodeId: episode.id,
      startMs: 1469893,
      endMs: 1499223,
      kind: SkipSegmentKind.ad,
      source: SkipSegmentSource.manual,
    );

    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          playerProvider.overrideWith(() => _StubPlayer()),
        ],
        child: MaterialApp(
          home: SegmentEditorPage.browse(episodeId: episode.id),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Lire depuis le curseur'), findsNothing);

    final box = tester.getRect(find.byKey(const Key('waveform')));
    const durationMs = 2927000;
    const adMidMs = (1469893 + 1499223) / 2;
    await tester.tapAt(
      Offset(box.left + box.width * adMidMs / durationMs, box.center.dy),
    );
    await tester.pump();
    expect(find.text('Lire depuis le curseur'), findsOneWidget);
    expect(find.byKey(const Key('segment-toolbar-save')), findsNothing);

    final unnamed = (await database.listSkipSegments(episode.id)).single;
    await tester.tap(find.byKey(Key('episode-passage-${unnamed.id}')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('segment-toolbar-save')), findsNothing);
    final zoomed = tester.getRect(find.byKey(const Key('waveform')));
    final mouse = await tester.startGesture(
      zoomed.center,
      kind: PointerDeviceKind.mouse,
    );
    await mouse.up();
    await tester.pump();
    expect(find.text('Lire depuis le curseur'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    await database.close();
  });
}

class _StubPlayer extends PlayerNotifier {
  @override
  PlayerUiState build() => const PlayerUiState();
}
