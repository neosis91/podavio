import 'dart:math' as math;

import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/app_database.dart';
import 'package:podavio/data/envelope.dart';
import 'package:podavio/data/audio_analysis.dart';
import 'package:podavio/data/models.dart';
import 'package:podavio/data/segment_edit.dart';
import 'package:podavio/data/segment_finder.dart';
import 'package:podavio/data/skip_segments.dart';
import 'package:podavio/ui/podcast/segment_waveform_page.dart';

const _hop = 123809;

AnalysisPlan _plan(int episodeId, int templateId, List<(int, int)> spans) {
  return AnalysisPlan([
    PlannedPattern(
      templateId: templateId,
      kind: SkipSegmentKind.ad,
      fingerprint: const [1, 2, 3, 4, 5, 6, 7, 8],
      durationMs: 20000,
      confidence: 80,
      segments: [
        for (final span in spans)
          PlannedSegment(
            episodeId: episodeId,
            startMs: span.$1,
            endMs: span.$2,
            kind: SkipSegmentKind.ad,
            matches: spans.length,
            confidence: 80,
          ),
      ],
    ),
  ]);
}

void main() {
  group('bornes', () {
    test('previewHoldIds tient le passage choisi et ceux qu’il couvre', () {
      final segments = [
        (id: 1, startMs: 0, endMs: 5000),
        (id: 2, startMs: 20000, endMs: 30000),
        (id: 3, startMs: 22000, endMs: 32000),
      ];
      expect(
        previewHoldIds(
          fromMs: 10000,
          toMs: 25000,
          selectedId: 2,
          segments: segments,
        ),
        {2, 3},
      );
      expect(
        previewHoldIds(
          fromMs: 10000,
          toMs: 18000,
          selectedId: null,
          segments: segments,
        ),
        isEmpty,
      );
      expect(
        previewHoldIds(
          fromMs: 10000,
          toMs: 18000,
          selectedId: 2,
          segments: segments,
        ),
        {2},
      );
    });

    test('slidePortion décale sans couvrir la portion voisine', () {
      expect(slidePortion(20000, 30000, deltaMs: -1, durationMs: 60000), (
        startMs: 19999,
        endMs: 29999,
      ));
      expect(
        slidePortion(
          20000,
          30000,
          deltaMs: -5,
          durationMs: 60000,
          blockedBy: [(startMs: 0, endMs: 19999)],
        ),
        (startMs: 19999, endMs: 29999),
      );
      expect(
        slidePortion(
          20000,
          30000,
          deltaMs: 100000,
          durationMs: 60000,
          blockedBy: [(startMs: 32000, endMs: 40000)],
        ),
        (startMs: 22000, endMs: 32000),
      );
      expect(
        slidePortion(
          20000,
          30000,
          deltaMs: 1000,
          durationMs: 60000,
          blockedBy: [
            (startMs: 0, endMs: 20000),
            (startMs: 30000, endMs: 40000),
          ],
        ),
        (startMs: 20000, endMs: 30000),
      );
      expect(slidePortion(5000, 15000, deltaMs: -100000, durationMs: 60000), (
        startMs: 0,
        endMs: 10000,
      ));
    });

    test('clampBounds garde l’épisode et une seconde au moins', () {
      expect(clampBounds(-800, 5000, durationMs: 60000), (
        startMs: 0,
        endMs: 5000,
      ));
      expect(clampBounds(4800, 4500, durationMs: 60000), (
        startMs: 4800,
        endMs: 5800,
      ));
      expect(clampBounds(59500, 61000, durationMs: 60000), (
        startMs: 59000,
        endMs: 60000,
      ));
    });

    test('sliceChromaprint coupe aux bornes, au pas de l’empreinte', () {
      final values = List<int>.generate(500, (i) => i * 7919);
      final slice = sliceChromaprint(
        encodeFingerprint(values),
        _hop,
        startMs: 10000,
        endMs: 20000,
      )!;
      final decoded = decodeFingerprint(slice);
      final from = (10000 * 1000 / _hop).floor();
      expect(decoded.first, values[from]);
      expect(decoded.length, closeTo(10000 * 1000 / _hop, 2));
      expect(
        sliceChromaprint(
          encodeFingerprint(values),
          _hop,
          startMs: 1000,
          endMs: 1500,
        ),
        isNull,
      );
    });

    test('waveformColumns : crête et RMS par colonne, silence à zéro', () {
      final envelope = Uint8List(500);
      for (var i = 100; i < 200; i++) {
        envelope[i] = 200;
      }
      final columns = waveformColumns(
        envelope,
        startMs: 0,
        endMs: 10000,
        columns: 5,
      );
      expect(columns, hasLength(5));
      expect(columns[0].peak, 0);
      expect(columns[1].peak, greaterThan(0.9));
      expect(columns[1].rms, closeTo(columns[1].peak, 1e-9));
      expect(columns[4].rms, 0);
    });

    test(
      'quarante minutes d’onde suivent les échantillons, pas 20 ms pile',
      () {
        const index = 123088;
        expect(
          index * envelopeHopMs - envelopeIndexToMs(index),
          greaterThan(5000),
        );
        final back = msToEnvelopeIndex(envelopeIndexToMs(index));
        expect((back - index).abs(), lessThanOrEqualTo(1));
      },
    );
  });

  group('enregistrement', () {
    late AppDatabase database;
    late int podcastId;
    late int episodeId;
    final values = List<int>.generate(
      2000,
      (i) => (i * 2654435761) & 0xffffffff,
    );

    setUp(() async {
      database = AppDatabase(NativeDatabase.memory());
      podcastId = (await database.saveFeed(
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
              durationSeconds: 240,
            ),
          ],
        ),
      )).podcastId;
      final episodes = await database.watchEpisodes(podcastId: podcastId).first;
      episodeId = episodes.single.episode.id;
      await database.upsertEpisodeFingerprint(
        episodeId: episodeId,
        data: encodeFingerprint(values),
        hopMicros: _hop,
      );
    });

    tearDown(() => database.close());

    test('retaille le gabarit, valide le passage, garde la vérité', () async {
      final templateId = await database.insertSegmentTemplate(
        podcastId: podcastId,
        kind: SkipSegmentKind.ad,
        fingerprint: encodeFingerprint(values.sublist(80, 240)),
        durationMs: 20000,
      );
      final segmentId = await database.insertSkipSegment(
        episodeId: episodeId,
        startMs: 10000,
        endMs: 30000,
        kind: SkipSegmentKind.ad,
        source: SkipSegmentSource.fingerprint,
        templateId: templateId,
      );

      await saveSegmentBounds(
        database,
        segmentId: segmentId,
        startMs: 11500,
        endMs: 29000,
      );

      final row = (await database.skipSegmentById(segmentId))!;
      expect((row.startMs, row.endMs), (11500, 29000));
      expect(row.source, SkipSegmentSource.manual);
      final template = (await database.listSegmentTemplates(podcastId)).single;
      expect(template.durationMs, 17500);
      expect(
        decodeFingerprint(template.fingerprint),
        values.sublist(
          (11500 * 1000 / _hop).floor(),
          (29000 * 1000 / _hop).ceil(),
        ),
      );
      final truth = (await database.listSegmentAnnotations()).single;
      expect(truth.segmentId, segmentId);
      expect(truth.detectedSource, 'fingerprint');
      expect((truth.detectedStartMs, truth.detectedEndMs), (10000, 30000));
      expect((truth.correctedStartMs, truth.correctedEndMs), (11500, 29000));
    });

    test('l’édition refuse de recouvrir un passage manuel', () async {
      final first = await database.insertSkipSegment(
        episodeId: episodeId,
        startMs: 10000,
        endMs: 20000,
        kind: SkipSegmentKind.ad,
        source: SkipSegmentSource.manual,
      );
      await database.insertSkipSegment(
        episodeId: episodeId,
        startMs: 30000,
        endMs: 40000,
        kind: SkipSegmentKind.sponsor,
        source: SkipSegmentSource.manual,
      );
      final saved = await saveSegmentBounds(
        database,
        segmentId: first,
        startMs: 15000,
        endMs: 35000,
      );
      expect(saved.overlap, isNotNull);
      final row = (await database.skipSegmentById(first))!;
      expect((row.startMs, row.endMs), (10000, 20000));
    });

    test('crée un gabarit pour un passage qui n’en avait pas', () async {
      final segmentId = await database.insertSkipSegment(
        episodeId: episodeId,
        startMs: 40000,
        endMs: 50000,
        kind: SkipSegmentKind.jingle,
        source: SkipSegmentSource.network,
      );
      await saveSegmentBounds(
        database,
        segmentId: segmentId,
        startMs: 40500,
        endMs: 50000,
      );
      final row = (await database.skipSegmentById(segmentId))!;
      final template = (await database.listSegmentTemplates(podcastId)).single;
      expect(row.templateId, template.id);
      expect(template.kind, SkipSegmentKind.jingle);
      expect(template.durationMs, 9500);
    });

    test('une nouvelle analyse ne déplace ni ne double le passage', () async {
      final segmentId = await database.insertSkipSegment(
        episodeId: episodeId,
        startMs: 10000,
        endMs: 30000,
        kind: SkipSegmentKind.ad,
        source: SkipSegmentSource.fingerprint,
      );
      await saveSegmentBounds(
        database,
        segmentId: segmentId,
        startMs: 12000,
        endMs: 28000,
      );
      final template = (await database.listSegmentTemplates(podcastId)).single;

      await applyAnalysisPlan(
        database,
        podcastId,
        AnalysisPlan([
          PlannedPattern(
            templateId: template.id,
            kind: SkipSegmentKind.ad,
            fingerprint: values.sublist(80, 240),
            durationMs: 20000,
            confidence: 80,
            segments: [
              PlannedSegment(
                episodeId: episodeId,
                startMs: 10000,
                endMs: 30000,
                kind: SkipSegmentKind.ad,
                matches: 2,
                confidence: 80,
              ),
            ],
          ),
        ]),
      );
      await database.updateFingerprintSegment(
        id: segmentId,
        startMs: 0,
        endMs: 5000,
        matches: 1,
        templateId: null,
      );

      final rows = await database.listSkipSegments(episodeId);
      expect(rows, hasLength(1));
      expect((rows.single.startMs, rows.single.endMs), (12000, 28000));
      expect(rows.single.source, SkipSegmentSource.manual);
    });

    test('un passage retiré n’est pas recréé, un autre oui', () async {
      final templateId = await database.insertSegmentTemplate(
        podcastId: podcastId,
        kind: SkipSegmentKind.ad,
        fingerprint: encodeFingerprint(values.sublist(80, 240)),
        durationMs: 20000,
      );
      final segmentId = await database.insertSkipSegment(
        episodeId: episodeId,
        startMs: 10000,
        endMs: 30000,
        kind: SkipSegmentKind.ad,
        source: SkipSegmentSource.fingerprint,
        templateId: templateId,
      );
      await database.dismissSkipSegment(segmentId);
      expect(await database.listSkipSegments(episodeId), isEmpty);
      final trace = await database.dismissedSpansForEpisode(episodeId);
      expect(trace.single.templateId, templateId);
      expect((trace.single.startMs, trace.single.endMs), (10000, 30000));

      await applyAnalysisPlan(
        database,
        podcastId,
        _plan(episodeId, templateId, [(11000, 29000), (120000, 140000)]),
        searchedTemplates: {templateId},
      );
      final rows = await database.listSkipSegments(episodeId);
      expect(rows, hasLength(1));
      expect((rows.single.startMs, rows.single.endMs), (120000, 140000));
      expect(rows.single.source, SkipSegmentSource.fingerprint);
    });

    test('un type modifié n’est ni réécrit ni retiré', () async {
      final templateId = await database.insertSegmentTemplate(
        podcastId: podcastId,
        kind: SkipSegmentKind.ad,
        fingerprint: encodeFingerprint(values.sublist(80, 240)),
        durationMs: 20000,
      );
      final segmentId = await database.insertSkipSegment(
        episodeId: episodeId,
        startMs: 10000,
        endMs: 30000,
        kind: SkipSegmentKind.ad,
        source: SkipSegmentSource.fingerprint,
        templateId: templateId,
      );
      await database.setSkipSegmentKind(segmentId, SkipSegmentKind.intro);
      await applyAnalysisPlan(
        database,
        podcastId,
        _plan(episodeId, templateId, [(9000, 31000)]),
        searchedTemplates: {templateId},
      );
      final rows = await database.listSkipSegments(episodeId);
      expect(rows, hasLength(1));
      expect(rows.single.id, segmentId);
      expect(rows.single.kind, SkipSegmentKind.intro);
      expect(rows.single.source, SkipSegmentSource.manual);
      expect((rows.single.startMs, rows.single.endMs), (10000, 30000));
    });

    test('un type plus étroit mémorise les autres podcasts', () async {
      final otherPodcastId = (await database.saveFeed(
        const FeedDraft(
          feedUrl: 'https://example.com/other.xml',
          title: 'Autre',
          author: 'Auteur',
          description: 'Description',
          episodes: [
            EpisodeDraft(
              guid: 'b',
              title: 'Deux',
              description: 'Notes',
              audioUrl: 'https://example.com/b.mp3',
            ),
          ],
        ),
      )).podcastId;
      final otherEpisodeId =
          (await database.watchEpisodes(podcastId: otherPodcastId).first)
              .single
              .episode
              .id;
      final templateId = await database.insertSegmentTemplate(
        podcastId: podcastId,
        kind: SkipSegmentKind.ad,
        fingerprint: encodeFingerprint(values.sublist(80, 240)),
        durationMs: 4000,
      );
      await database.insertSkipSegment(
        episodeId: episodeId,
        startMs: 1000,
        endMs: 5000,
        kind: SkipSegmentKind.ad,
        source: SkipSegmentSource.fingerprint,
        templateId: templateId,
      );
      await database.insertSkipSegment(
        episodeId: otherEpisodeId,
        startMs: 5000,
        endMs: 9000,
        kind: SkipSegmentKind.ad,
        source: SkipSegmentSource.fingerprint,
        templateId: templateId,
      );
      await database.setTemplateKind(templateId, SkipSegmentKind.intro);
      expect(await database.listSkipSegments(otherEpisodeId), isEmpty);
      final trace = await database.dismissedSpansForEpisode(otherEpisodeId);
      expect(trace.single.templateId, templateId);
      expect((trace.single.startMs, trace.single.endMs), (5000, 9000));
      expect(
        (await database.listSkipSegments(episodeId)).single.source,
        SkipSegmentSource.manual,
      );

      await database.setTemplateKind(templateId, SkipSegmentKind.ad);
      await applyAnalysisPlan(
        database,
        otherPodcastId,
        _plan(otherEpisodeId, templateId, [(4800, 9200)]),
        searchedTemplates: {templateId},
      );
      expect(await database.listSkipSegments(otherEpisodeId), isEmpty);
      final kept = (await database.listSkipSegments(episodeId)).single;
      expect(kept.source, SkipSegmentSource.manual);
      expect((kept.startMs, kept.endMs), (1000, 5000));
    });

    test('l’analyse n’efface pas un passage passé en manual', () async {
      final keptId = await database.insertSkipSegment(
        episodeId: episodeId,
        startMs: 1000,
        endMs: 4000,
        kind: SkipSegmentKind.ad,
        source: SkipSegmentSource.fingerprint,
      );
      await database.setSkipSegmentKind(keptId, SkipSegmentKind.sting);
      await database.deleteDetectedSkipSegment(keptId);
      final kept = await database.skipSegmentById(keptId);
      expect(kept?.source, SkipSegmentSource.manual);
      expect((kept?.startMs, kept?.endMs), (1000, 4000));

      final detectedId = await database.insertSkipSegment(
        episodeId: episodeId,
        startMs: 60000,
        endMs: 70000,
        kind: SkipSegmentKind.ad,
        source: SkipSegmentSource.fingerprint,
      );
      await database.deleteDetectedSkipSegment(detectedId);
      expect(await database.skipSegmentById(detectedId), isNull);
    });

    test(
      'une virgule de réseau modifiée n’est pas un passage manuel',
      () async {
        final id = await database.insertSkipSegment(
          episodeId: episodeId,
          startMs: 1000,
          endMs: 4000,
          kind: SkipSegmentKind.jingle,
          source: SkipSegmentSource.network,
        );
        await database.setSkipSegmentKind(id, SkipSegmentKind.sting);
        final row = await database.skipSegmentById(id);
        expect(row?.source, SkipSegmentSource.networkEdited);
        await database.deleteDetectedSkipSegment(id);
        expect(
          (await database.skipSegmentById(id))?.kind,
          SkipSegmentKind.sting,
        );
        await database.setManualSegmentBounds(id, startMs: 1200, endMs: 3800);
        expect(
          (await database.skipSegmentById(id))?.source,
          SkipSegmentSource.networkEdited,
        );
      },
    );

    test('un court passage dans un long retrait est reposé', () async {
      final templateId = await database.insertSegmentTemplate(
        podcastId: podcastId,
        kind: SkipSegmentKind.ad,
        fingerprint: encodeFingerprint(values.sublist(80, 240)),
        durationMs: 30000,
      );
      await database.dismissSkipSegment(
        await database.insertSkipSegment(
          episodeId: episodeId,
          startMs: 0,
          endMs: 30000,
          kind: SkipSegmentKind.ad,
          source: SkipSegmentSource.fingerprint,
          templateId: templateId,
        ),
      );
      await applyAnalysisPlan(
        database,
        podcastId,
        _plan(episodeId, templateId, [(1000, 3000)]),
        searchedTemplates: {templateId},
      );
      final rows = await database.listSkipSegments(episodeId);
      expect(rows, hasLength(1));
      expect((rows.single.startMs, rows.single.endMs), (1000, 3000));
      final pending = await database.select(database.pendingSegmentDrops).get();
      expect(pending, isEmpty);
    });

    test('le même contenu avec un autre gabarit n’est pas reposé', () async {
      final removed = await database.insertSegmentTemplate(
        podcastId: podcastId,
        kind: SkipSegmentKind.ad,
        fingerprint: encodeFingerprint(values.sublist(80, 240)),
        durationMs: 12000,
      );
      final other = await database.insertSegmentTemplate(
        podcastId: podcastId,
        kind: SkipSegmentKind.ad,
        fingerprint: encodeFingerprint(values.sublist(80, 240)),
        durationMs: 28000,
      );
      await database.dismissSkipSegment(
        await database.insertSkipSegment(
          episodeId: episodeId,
          startMs: 0,
          endMs: 12000,
          kind: SkipSegmentKind.ad,
          source: SkipSegmentSource.fingerprint,
          templateId: removed,
        ),
      );
      await applyAnalysisPlan(
        database,
        podcastId,
        _plan(episodeId, other, [(0, 28000)]),
        searchedTemplates: {other},
      );
      expect(await database.listSkipSegments(episodeId), isEmpty);
    });

    test('un court retrait ne fait pas effacer un passage plus long', () async {
      final templateId = await database.insertSegmentTemplate(
        podcastId: podcastId,
        kind: SkipSegmentKind.ad,
        fingerprint: encodeFingerprint(values.sublist(80, 240)),
        durationMs: 30000,
      );
      final longId = await database.insertSkipSegment(
        episodeId: episodeId,
        startMs: 0,
        endMs: 30000,
        kind: SkipSegmentKind.ad,
        source: SkipSegmentSource.fingerprint,
        templateId: templateId,
      );
      await database.dismissSkipSegment(
        await database.insertSkipSegment(
          episodeId: episodeId,
          startMs: 0,
          endMs: 2000,
          kind: SkipSegmentKind.sting,
          source: SkipSegmentSource.fingerprint,
        ),
      );
      await applyAnalysisPlan(
        database,
        podcastId,
        _plan(episodeId, templateId, [(0, 30000)]),
        searchedTemplates: {templateId},
      );
      final rows = await database.listSkipSegments(episodeId);
      expect(rows.map((row) => row.id), contains(longId));
      expect(rows.single.endMs, 30000);
    });
  });

  group('forme d’onde', () {
    Future<List<(int, int)>> pump(
      WidgetTester tester, {
      List<(int, int)>? listened,
      ValueNotifier<int?>? playhead,
      List<WaveformSpan> others = const [],
    }) async {
      final saved = <(int, int)>[];
      final envelope = Uint8List(60000 ~/ 20);
      for (var i = 0; i < envelope.length; i++) {
        envelope[i] = (i ~/ 25).isEven ? 120 : 30;
      }
      await tester.pumpWidget(
        MaterialApp(
          home: _WaveHost(
            envelope: envelope,
            playhead: playhead,
            others: others,
            onListen: (from, to) async => listened?.add((from, to)),
            onSave: (start, end) {
              saved.add((start, end));
            },
          ),
        ),
      );
      return saved;
    }

    testWidgets('±0,5 s déplace les bornes et Enregistrer les renvoie', (
      tester,
    ) async {
      final saved = await pump(tester);
      expect(find.byType(CustomPaint), findsWidgets);
      await tester.tap(find.byKey(const Key('start-minus')));
      await tester.tap(find.byKey(const Key('end-plus')));
      await tester.tap(find.byKey(const Key('end-plus')));
      await tester.pump();
      expect(find.text('0:19.500'), findsOneWidget);
      expect(find.text('0:31.000'), findsOneWidget);
      await tester.tap(find.text('Enregistrer'));
      await tester.pump();
      expect(saved, [(19500, 31000)]);
    });

    testWidgets('glisser hors des poignées déplace la vue', (tester) async {
      final saved = await pump(tester);
      final wave = find.byKey(const Key('waveform'));
      final box = tester.getRect(wave);
      // Vue cadrée 18–32 s. Le glisser part dans la marge, hors des poignées.
      expect(find.text('0:18.000'), findsOneWidget);
      expect(find.text('0:32.000'), findsOneWidget);
      await tester.dragFrom(
        Offset(box.left + box.width * 0.02, box.center.dy),
        Offset(box.width / 10, 0),
      );
      await tester.pump();
      expect(find.text('0:16.600'), findsOneWidget);
      expect(find.text('0:30.600'), findsOneWidget);
      await tester.tap(find.text('Enregistrer'));
      await tester.pump();
      expect(saved, [(20000, 30000)]);
    });

    testWidgets('un appui long décale la portion jusqu’à la voisine', (
      tester,
    ) async {
      final saved = await pump(
        tester,
        others: const [
          WaveformSpan(startMs: 32000, endMs: 40000, color: Color(0xFF00D400)),
        ],
      );
      final wave = find.byKey(const Key('waveform'));
      final box = tester.getRect(wave);
      // Vue 18–32 s : le milieu de la portion (25 s) est au centre.
      final gesture = await tester.startGesture(
        Offset(box.left + box.width / 2, box.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await gesture.moveBy(Offset(box.width / 2, 0));
      await tester.pump();
      await gesture.up();
      await tester.pump();
      expect(find.text('0:22.000'), findsWidgets);
      expect(find.text('0:32.000'), findsWidgets);
      await tester.tap(find.text('Enregistrer'));
      await tester.pump();
      expect(saved, [(22000, 32000)]);
    });

    testWidgets('un glisser de la souris décale la portion choisie', (
      tester,
    ) async {
      final saved = await pump(
        tester,
        others: const [
          WaveformSpan(startMs: 32000, endMs: 40000, color: Color(0xFF00D400)),
        ],
      );
      final wave = find.byKey(const Key('waveform'));
      final box = tester.getRect(wave);
      final gesture = await tester.startGesture(
        Offset(box.left + box.width / 2, box.center.dy),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(Offset(box.width / 2, 0));
      await tester.pump();
      await gesture.up();
      await tester.pump();
      expect(saved, isEmpty);
      await tester.tap(find.text('Enregistrer'));
      await tester.pump();
      expect(saved, [(22000, 32000)]);
    });

    testWidgets('un clic sur une portion la choisit', (tester) async {
      int? activated;
      final envelope = Uint8List(60000 ~/ 20);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SegmentWaveform(
              envelope: envelope,
              durationMs: 60000,
              startMs: 20000,
              endMs: 30000,
              selecting: false,
              others: const [
                WaveformSpan(
                  id: 7,
                  startMs: 32000,
                  endMs: 40000,
                  color: Color(0xFF00D400),
                ),
              ],
              onActivate: (id) => activated = id,
              onBounds: (_, _) {},
              onListen: (_, _) async {},
            ),
          ),
        ),
      );
      await tester.pump();
      final box = tester.getRect(find.byKey(const Key('waveform')));
      await tester.tapAt(Offset(box.left + box.width * 36 / 60, box.center.dy));
      await tester.pump();
      expect(activated, 7);
    });

    testWidgets('glisser une poignée la déplace', (tester) async {
      final saved = await pump(tester);
      final wave = find.byKey(const Key('waveform'));
      final box = tester.getRect(wave);
      // Vue 18–32 s : le début (20 s) est au septième de la largeur.
      final from = Offset(box.left + box.width / 7, box.center.dy);
      await tester.dragFrom(from, Offset(box.width / 30, 0));
      await tester.pump();
      await tester.tap(find.text('Enregistrer'));
      await tester.pump();
      expect(saved.single.$1, greaterThan(20400));
      expect(saved.single.$1, lessThan(20600));
      expect(saved.single.$2, 30000);
    });

    testWidgets(
      'deux appuis posent les bornes, la plus proche de zéro devant',
      (tester) async {
        final placed = <int>[];
        final envelope = Uint8List(60000 ~/ 20);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SegmentWaveform(
                envelope: envelope,
                durationMs: 60000,
                startMs: 0,
                endMs: 0,
                selecting: false,
                placing: true,
                onPlace: placed.add,
                onBounds: (_, _) {},
                onListen: (_, _) async {},
              ),
            ),
          ),
        );
        await tester.pump();
        final box = tester.getRect(find.byKey(const Key('waveform')));
        await tester.tapAt(Offset(box.left + box.width * 0.8, box.center.dy));
        await tester.pump();
        await tester.tapAt(Offset(box.left + box.width * 0.2, box.center.dy));
        await tester.pump();
        expect(placed, hasLength(2));
        expect(placed[0], greaterThan(placed[1]));
        final bounds = boundsFromPlacedPoints(
          placed[0],
          placed[1],
          durationMs: 60000,
        );
        expect(bounds.startMs, placed.reduce(math.min));
        expect(bounds.endMs, placed.reduce(math.max));
      },
    );

    testWidgets('pendant la pose, un tap sur une bande pose la borne', (
      tester,
    ) async {
      final placed = <int>[];
      var activated = 0;
      final envelope = Uint8List(60000 ~/ 20);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SegmentWaveform(
              envelope: envelope,
              durationMs: 60000,
              startMs: 0,
              endMs: 0,
              selecting: false,
              placing: true,
              others: const [
                WaveformSpan(
                  id: 7,
                  startMs: 20000,
                  endMs: 30000,
                  color: Color(0xFF00D400),
                ),
              ],
              onActivate: (_) => activated++,
              onPlace: placed.add,
              onBounds: (_, _) {},
              onListen: (_, _) async {},
            ),
          ),
        ),
      );
      await tester.pump();
      final box = tester.getRect(find.byKey(const Key('waveform')));
      await tester.tapAt(Offset(box.left + box.width * 25 / 60, box.center.dy));
      await tester.pump();
      expect(placed, hasLength(1));
      expect(activated, 0);
    });

    testWidgets('créer une portion garde la vue et le zoom en cours', (
      tester,
    ) async {
      final envelope = Uint8List(60000 ~/ 20);
      Widget wave({
        required bool preserveView,
        required bool selecting,
        required bool placing,
        required int startMs,
        required int endMs,
        Object? frameKey,
      }) {
        return MaterialApp(
          home: Scaffold(
            body: SegmentWaveform(
              envelope: envelope,
              durationMs: 60000,
              startMs: startMs,
              endMs: endMs,
              selecting: selecting,
              placing: placing,
              preserveView: preserveView,
              frameKey: frameKey,
              onBounds: (_, _) {},
              onListen: (_, _) async {},
            ),
          ),
        );
      }

      await tester.pumpWidget(
        wave(
          preserveView: false,
          selecting: true,
          placing: false,
          startMs: 20000,
          endMs: 30000,
          frameKey: 1,
        ),
      );
      await tester.pump();
      expect(find.text('0:18.000'), findsOneWidget);
      expect(find.text('0:32.000'), findsOneWidget);

      await tester.pumpWidget(
        wave(
          preserveView: true,
          selecting: false,
          placing: true,
          startMs: 0,
          endMs: 0,
          frameKey: 'new',
        ),
      );
      await tester.pump();
      expect(find.text('0:18.000'), findsOneWidget);
      expect(find.text('0:32.000'), findsOneWidget);

      await tester.pumpWidget(
        wave(
          preserveView: true,
          selecting: true,
          placing: false,
          startMs: 22000,
          endMs: 28000,
          frameKey: 'new',
        ),
      );
      await tester.pump();
      expect(find.text('0:18.000'), findsOneWidget);
      expect(find.text('0:32.000'), findsOneWidget);
    });

    testWidgets('Arrêter apparaît pendant la lecture et coupe l’écoute', (
      tester,
    ) async {
      var stopped = 0;
      final envelope = Uint8List(60000 ~/ 20);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SegmentWaveform(
              envelope: envelope,
              durationMs: 60000,
              startMs: 20000,
              endMs: 30000,
              preview: false,
              playing: true,
              onStop: () => stopped++,
              onBounds: (_, _) {},
              onListen: (_, _) async {},
            ),
          ),
        ),
      );
      expect(find.text('Écouter'), findsNothing);
      expect(find.text('Arrêter'), findsOneWidget);
      await tester.tap(find.byKey(const Key('segment-stop-playback')));
      expect(stopped, 1);
    });

    testWidgets('Arrêter reste caché tant que l’épisode ne joue pas', (
      tester,
    ) async {
      await pump(tester);
      expect(find.text('Écouter'), findsOneWidget);
      expect(find.text('Arrêter'), findsNothing);
    });

    testWidgets('Reprendre relit le passage depuis la position en pause', (
      tester,
    ) async {
      final listened = <(int, int)>[];
      final playhead = ValueNotifier<int?>(25000);
      addTearDown(playhead.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: _WaveHost(
            envelope: Uint8List(60000 ~/ 20),
            playhead: playhead,
            allowResume: true,
            onListen: (from, to) async => listened.add((from, to)),
            onSave: (_, _) {},
          ),
        ),
      );
      expect(find.text('Reprendre'), findsOneWidget);
      await tester.tap(find.byKey(const Key('segment-resume-playback')));
      expect(listened, [(25000, 30000)]);
    });

    testWidgets(
      'Reprendre reste caché tant que la lecture n’a pas été lancée',
      (tester) async {
        final playhead = ValueNotifier<int?>(25000);
        addTearDown(playhead.dispose);
        await pump(tester, playhead: playhead);
        expect(find.text('Écouter'), findsOneWidget);
        expect(find.text('Reprendre'), findsNothing);
      },
    );

    testWidgets('Reprendre reste caché hors du passage ou pendant la lecture', (
      tester,
    ) async {
      final playhead = ValueNotifier<int?>(12000);
      addTearDown(playhead.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: _WaveHost(
            envelope: Uint8List(60000 ~/ 20),
            playhead: playhead,
            allowResume: true,
            onListen: (_, _) async {},
            onSave: (_, _) {},
          ),
        ),
      );
      expect(find.text('Reprendre'), findsNothing);

      playhead.value = 25000;
      await tester.pump();
      expect(find.text('Reprendre'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SegmentWaveform(
              envelope: Uint8List(60000 ~/ 20),
              durationMs: 60000,
              startMs: 20000,
              endMs: 30000,
              playhead: playhead,
              playing: true,
              allowResume: true,
              onStop: () {},
              onBounds: (_, _) {},
              onListen: (_, _) async {},
            ),
          ),
        ),
      );
      expect(find.text('Reprendre'), findsNothing);
      expect(find.text('Arrêter'), findsOneWidget);
    });

    testWidgets('hors édition, un appui pose le curseur et lit depuis lui', (
      tester,
    ) async {
      final listened = <(int, int)>[];
      int? cursor;
      var activated = 0;
      final envelope = Uint8List(60000 ~/ 20);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => SegmentWaveform(
                envelope: envelope,
                durationMs: 60000,
                startMs: 0,
                endMs: 0,
                selecting: false,
                preview: false,
                cursorMs: cursor,
                others: const [
                  WaveformSpan(
                    id: 7,
                    startMs: 20000,
                    endMs: 30000,
                    color: Color(0xFF00D400),
                  ),
                ],
                onActivate: (_) => activated++,
                onPlaceCursor: (ms) => setState(() => cursor = ms),
                onBounds: (_, _) {},
                onListen: (from, to) async => listened.add((from, to)),
              ),
            ),
          ),
        ),
      );
      expect(
        find.text('Touchez l’onde pour poser le curseur de lecture.'),
        findsOneWidget,
      );
      expect(find.text('Lire depuis le curseur'), findsNothing);

      final box = tester.getRect(find.byKey(const Key('waveform')));
      // Milieu du passage 20–30 s, sur la vue de tout l’épisode.
      await tester.tapAt(Offset(box.left + box.width * 25 / 60, box.center.dy));
      await tester.pump();
      expect(cursor, isNotNull);
      expect(cursor, greaterThan(23000));
      expect(cursor, lessThan(27000));
      expect(activated, 0);
      expect(find.text('Lire depuis le curseur'), findsOneWidget);

      final gesture = await tester.startGesture(
        Offset(box.left + box.width * 25 / 60, box.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await gesture.up();
      await tester.pump();
      expect(activated, 0);
      expect(cursor, greaterThan(23000));
      expect(cursor, lessThan(27000));

      await tester.tap(find.byKey(const Key('segment-play-from-cursor')));
      expect(listened, [(cursor, 60000)]);
    });

    testWidgets('en édition, un appui dans le passage pose le curseur', (
      tester,
    ) async {
      int? cursor;
      final envelope = Uint8List(60000 ~/ 20);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => SegmentWaveform(
                envelope: envelope,
                durationMs: 60000,
                startMs: 20000,
                endMs: 30000,
                selecting: true,
                preview: true,
                cursorMs: cursor,
                onPlaceCursor: (ms) => setState(() => cursor = ms),
                onBounds: (_, _) {},
                onListen: (_, _) async {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Lire depuis le curseur'), findsNothing);
      final box = tester.getRect(find.byKey(const Key('waveform')));
      final mouse = await tester.startGesture(
        box.center,
        kind: PointerDeviceKind.mouse,
      );
      await mouse.up();
      await tester.pump();
      expect(cursor, isNotNull);
      expect(cursor, greaterThan(20000));
      expect(cursor, lessThan(30000));
      expect(find.text('Lire depuis le curseur'), findsOneWidget);
    });

    testWidgets('en édition, un appui près d’une borne pose le curseur', (
      tester,
    ) async {
      int? cursor;
      final listened = <(int, int)>[];
      final envelope = Uint8List(60000 ~/ 20);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => SegmentWaveform(
                envelope: envelope,
                durationMs: 60000,
                startMs: 20000,
                endMs: 30000,
                selecting: true,
                preview: true,
                cursorMs: cursor,
                onPlaceCursor: (ms) => setState(() => cursor = ms),
                onBounds: (_, _) {},
                onListen: (from, to) async => listened.add((from, to)),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final box = tester.getRect(find.byKey(const Key('waveform')));
      // Vue 18–32 s : le début (20 s) est au septième de la largeur.
      final nearStart = Offset(box.left + box.width / 7 + 10, box.center.dy);
      final mouse = await tester.startGesture(
        nearStart,
        kind: PointerDeviceKind.mouse,
      );
      await mouse.up();
      await tester.pump();
      expect(cursor, isNotNull);
      expect(cursor, greaterThan(19500));
      expect(cursor, lessThan(21000));
      expect(listened, isEmpty);
      expect(find.text('Lire depuis le curseur'), findsOneWidget);
    });

    testWidgets('Écouter reste caché tant que la portion n’est pas créée', (
      tester,
    ) async {
      final envelope = Uint8List(60000 ~/ 20);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SegmentWaveform(
              envelope: envelope,
              durationMs: 60000,
              startMs: 20000,
              endMs: 30000,
              preview: false,
              onBounds: (_, _) {},
              onListen: (_, _) async {},
            ),
          ),
        ),
      );
      expect(find.text('Écouter'), findsNothing);
    });

    testWidgets('écoute autour de la coupe et la portion', (tester) async {
      final listened = <(int, int)>[];
      await pump(tester, listened: listened);
      await tester.tap(find.byTooltip('Écouter autour de la coupe').first);
      await tester.tap(find.text('Écouter'));
      expect(listened, [(18000, 22000), (20000, 30000)]);
    });

    testWidgets('la molette déplace la vue', (tester) async {
      await pump(tester);
      final wave = find.byKey(const Key('waveform'));
      final box = tester.getRect(wave);
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: Offset(box.left + box.width * 0.75, box.center.dy),
          scrollDelta: const Offset(0, 120),
        ),
      );
      await tester.pump();
      expect(find.text('0:18.000'), findsNothing);
      expect(find.text('0:32.000'), findsNothing);
    });

    testWidgets('ctrl et molette zooment sous le pointeur', (tester) async {
      await pump(tester);
      final wave = find.byKey(const Key('waveform'));
      final box = tester.getRect(wave);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      addTearDown(() async {
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      });
      // Vue 18–32 s. À 75 % de la largeur, le temps est 28,5 s.
      // Molette vers le bas : on rapproche, 28,5 s reste sous le pointeur.
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: Offset(box.left + box.width * 0.75, box.center.dy),
          scrollDelta: const Offset(0, 120),
        ),
      );
      await tester.pump();
      expect(find.text('0:22.414'), findsOneWidget);
      expect(find.text('0:30.528'), findsOneWidget);

      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: Offset(box.left + box.width * 0.75, box.center.dy),
          scrollDelta: const Offset(0, -120),
        ),
      );
      await tester.pump();
      expect(find.text('0:18.000'), findsOneWidget);
      expect(find.text('0:32.000'), findsOneWidget);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    });

    testWidgets('le trackpad déplace la vue', (tester) async {
      await pump(tester);
      final wave = find.byKey(const Key('waveform'));
      final box = tester.getRect(wave);
      final at = Offset(box.left + box.width * 0.75, box.center.dy);
      final gesture = await tester.startGesture(
        at,
        kind: PointerDeviceKind.trackpad,
      );
      await gesture.panZoomUpdate(at, pan: const Offset(0, -120));
      await gesture.up();
      await tester.pump();
      expect(find.text('0:18.000'), findsNothing);
      expect(find.text('0:32.000'), findsNothing);
    });

    testWidgets('ctrl et trackpad zooment sous le pointeur', (tester) async {
      await pump(tester);
      final wave = find.byKey(const Key('waveform'));
      final box = tester.getRect(wave);
      final at = Offset(box.left + box.width * 0.75, box.center.dy);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      addTearDown(() async {
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      });
      final gesture = await tester.startGesture(
        at,
        kind: PointerDeviceKind.trackpad,
      );
      // Même sens que la molette vers le bas : on rapproche, 28,5 s reste.
      await gesture.panZoomUpdate(at, pan: const Offset(0, -120));
      await tester.pump();
      expect(find.text('0:22.414'), findsOneWidget);
      expect(find.text('0:30.528'), findsOneWidget);
      await gesture.up();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    });

    testWidgets('le pincement du trackpad zoome sous le pointeur', (
      tester,
    ) async {
      await pump(tester);
      final wave = find.byKey(const Key('waveform'));
      final box = tester.getRect(wave);
      final at = Offset(box.left + box.width * 0.75, box.center.dy);
      final gesture = await tester.startGesture(
        at,
        kind: PointerDeviceKind.trackpad,
      );
      await gesture.panZoomUpdate(at, scale: 2);
      await gesture.up();
      await tester.pump();
      // 28,5 s reste sous le pointeur, la fenêtre est deux fois plus courte.
      expect(find.text('0:23.250'), findsOneWidget);
      expect(find.text('0:30.250'), findsOneWidget);
    });

    testWidgets('zoom and playhead keep working', (tester) async {
      final listened = <(int, int)>[];
      final playhead = ValueNotifier<int?>(12000);
      addTearDown(playhead.dispose);
      final saved = await pump(tester, listened: listened, playhead: playhead);
      // Durée du passage. La vue cadre 18–32 s.
      expect(find.text('0:10.000'), findsOneWidget);
      expect(find.text('0:18.000'), findsOneWidget);
      expect(find.text('0:32.000'), findsOneWidget);

      playhead.value = 25000;
      await tester.pump();
      playhead.value = 26000;
      await tester.pump();
      await tester.tap(find.text('Écouter'));
      expect(listened, [(20000, 30000)]);

      await tester.tap(find.byTooltip('Zoomer'));
      await tester.pump();
      // Zoom sur le milieu : 21,5–28,5 s. La durée du passage reste 0:10.000.
      expect(find.text('0:10.000'), findsOneWidget);
      expect(find.text('0:21.500'), findsOneWidget);
      expect(find.text('0:28.500'), findsOneWidget);

      await tester.tap(find.byTooltip('Dézoomer'));
      await tester.pump();
      final wave = find.byKey(const Key('waveform'));
      final box = tester.getRect(wave);
      await tester.dragFrom(
        Offset(box.left + box.width / 7, box.center.dy),
        Offset(box.width / 30, 0),
      );
      await tester.pump();
      await tester.tap(find.text('Enregistrer'));
      await tester.pump();
      expect(saved.single.$1, greaterThan(20400));
      expect(saved.single.$1, lessThan(20600));
      expect(saved.single.$2, 30000);
    });
  });
}

class _WaveHost extends StatefulWidget {
  const _WaveHost({
    required this.envelope,
    required this.onListen,
    required this.onSave,
    this.playhead,
    this.others = const [],
    this.allowResume = false,
  });

  final Uint8List envelope;
  final ValueNotifier<int?>? playhead;
  final List<WaveformSpan> others;
  final bool allowResume;
  final Future<void> Function(int from, int to) onListen;
  final void Function(int start, int end) onSave;

  @override
  State<_WaveHost> createState() => _WaveHostState();
}

class _WaveHostState extends State<_WaveHost> {
  var _start = 20000;
  var _end = 30000;

  void _move({required bool start, required int ms}) {
    final bounds = start
        ? clampBounds(ms, _end, durationMs: 60000)
        : clampBounds(_start, ms, durationMs: 60000);
    setState(() {
      _start = bounds.startMs;
      _end = bounds.endMs;
    });
  }

  Future<void> _around(int cutMs) {
    return widget.onListen(
      math.max(0, cutMs - cutPreviewMs),
      math.min(60000, cutMs + cutPreviewMs),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        actions: [
          TextButton(
            onPressed: () => widget.onSave(_start, _end),
            child: const Text('Enregistrer'),
          ),
        ],
      ),
      body: ListView(
        children: [
          SegmentWaveform(
            envelope: widget.envelope,
            durationMs: 60000,
            startMs: _start,
            endMs: _end,
            playhead: widget.playhead,
            others: widget.others,
            allowResume: widget.allowResume,
            onBounds: (start, end) => setState(() {
              _start = start;
              _end = end;
            }),
            onListen: widget.onListen,
          ),
          BoundControls(
            id: 'start',
            label: 'Début',
            valueMs: _start,
            onStep: (delta) => _move(start: true, ms: _start + delta),
            onListen: () => _around(_start),
          ),
          BoundControls(
            id: 'end',
            label: 'Fin',
            valueMs: _end,
            onStep: (delta) => _move(start: false, ms: _end + delta),
            onListen: () => _around(_end),
          ),
        ],
      ),
    );
  }
}
