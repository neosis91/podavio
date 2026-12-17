import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/analysis_pace.dart';
import 'package:podavio/data/app_database.dart';
import 'package:podavio/data/audio_analysis.dart';
import 'package:podavio/data/chromaprint.dart';
import 'package:podavio/data/models.dart';
import 'package:podavio/data/pcm_decoder.dart';
import 'package:podavio/data/providers.dart';
import 'package:podavio/data/segment_edit.dart';
import 'package:podavio/data/segment_match.dart';
import 'package:podavio/data/skip_segments.dart';
import 'package:podavio/settings/settings_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

void _hangIsolate(List<Object?> args) {
  final port = ReceivePort();
  port.listen((_) {});
}

void _pacedHang(List<Object?> args) {
  final parent = args[0]! as SendPort;
  final incoming = ReceivePort();
  parent.send(incoming.sendPort);
  incoming.listen((_) {});
}

void main() {
  setUp(() {
    analysisRestGap = Duration.zero;
    analysisHeatPoll = const Duration(seconds: 5);
    analysisHeatReader = readAnalysisHeat;
    AnalysisPace.playing = false;
    AnalysisPace.foreground = false;
    AnalysisPace.waiting = false;
    AnalysisPace.heat = AnalysisHeat.cool;
  });

  test('stopping a paced analysis does not send to a dead isolate', () async {
    final tracked = await trackAnalysisIsolate(_pacedHang, null, paced: true);
    addTearDown(() {
      tracked.kill();
      tracked.close();
    });
    await Future<void>.delayed(const Duration(milliseconds: 50));
    tracked.kill();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(await tracked.result, isNull);
  });

  test('a killed analysis isolate finishes the wait', () async {
    final tracked = await trackAnalysisIsolate(_hangIsolate, null);
    addTearDown(() {
      tracked.kill();
      tracked.close();
    });
    final started = DateTime.now();
    tracked.kill();
    expect(await tracked.result, isNull);
    expect(
      DateTime.now().difference(started),
      lessThan(const Duration(milliseconds: 500)),
    );
  });

  test('killing one analysis isolate leaves the other running', () async {
    final stuck = await trackAnalysisIsolate(_hangIsolate, null);
    final live = await trackAnalysisIsolate((args) {
      Isolate.exit(args[0]! as SendPort, 'ok');
    }, null);
    addTearDown(() {
      stuck.kill();
      live.kill();
      stuck.close();
      live.close();
    });
    stuck.kill();
    expect(await live.result.timeout(const Duration(seconds: 2)), 'ok');
    expect(await stuck.result, isNull);
  });

  test('a result sent as the isolate exits is kept', () async {
    final tracked = await trackAnalysisIsolate((args) {
      final send = args[0]! as SendPort;
      final keep = ReceivePort();
      Timer(const Duration(milliseconds: 80), () {
        keep.close();
        Isolate.exit(send, 'kept');
      });
    }, null);
    addTearDown(() {
      tracked.kill();
      tracked.close();
    });
    expect(await tracked.result.timeout(const Duration(seconds: 2)), 'kept');
  });

  test('a quiet isolate exit ends the wait', () async {
    final previous = analysisIsolateExitGrace;
    analysisIsolateExitGrace = const Duration(milliseconds: 200);
    addTearDown(() => analysisIsolateExitGrace = previous);
    final tracked = await trackAnalysisIsolate((_) {}, null);
    addTearDown(tracked.close);
    final started = DateTime.now();
    expect(await tracked.result, isNull);
    expect(
      DateTime.now().difference(started),
      lessThan(const Duration(seconds: 2)),
    );
  });

  test('a result sent before the isolate returns is kept', () async {
    final previous = analysisIsolateExitGrace;
    analysisIsolateExitGrace = const Duration(milliseconds: 400);
    addTearDown(() => analysisIsolateExitGrace = previous);
    final tracked = await trackAnalysisIsolate((args) {
      (args[0]! as SendPort).send('kept');
    }, null);
    addTearDown(() {
      tracked.kill();
      tracked.close();
    });
    expect(await tracked.result.timeout(const Duration(seconds: 2)), 'kept');
  });

  test(
    'a stopped comparison does not write the passage it would find',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final ad = _motif(100, 11);
      final firstId = (await database.saveFeed(
        _draft([_episodeDraft('a', 'Un')], url: 'https://a.example/feed.xml'),
      )).podcastId;
      final secondId = (await database.saveFeed(
        _draft([_episodeDraft('b', 'Deux')], url: 'https://b.example/feed.xml'),
      )).podcastId;
      final origin = (await database.watchEpisodes(podcastId: firstId).first)
          .single
          .episode
          .id;
      final elsewhere =
          (await database.watchEpisodes(podcastId: secondId).first)
              .single
              .episode
              .id;
      await _ready(database, origin, _placed(1500, 1, 80, ad));
      await _ready(database, elsewhere, _placed(1500, 2, 400, ad));
      await createManualSegment(
        database,
        episodeId: origin,
        startMs: _msAt(80, ceil: true),
        endMs: _msAt(180),
        kind: SkipSegmentKind.ad,
      );

      await syncPodcastAnalysis(database, secondId, stopped: () => true);

      expect(await database.listActiveSkipSegments(elsewhere), isEmpty);
    },
  );

  test('a long episode is given more than six minutes to decode', () {
    expect(analysisBudgetFor(25 * 60), const Duration(minutes: 8, seconds: 15));
    expect(
      analysisBudgetFor(51 * 60 + 6),
      const Duration(seconds: (51 * 60 + 6) ~/ 4 + 120),
    );
    expect(
      analysisBudgetFor(95 * 60),
      greaterThan(const Duration(minutes: 20)),
    );
    expect(analysisBudgetFor(5 * 3600), audioAnalysisBudgetCeiling);
    expect(
      nativeDecodeBudgetFor(analysisBudgetFor(62 * 60)),
      greaterThan(const Duration(minutes: 12)),
    );
    expect(
      nativeDecodeBudgetFor(const Duration(milliseconds: 30)),
      const Duration(milliseconds: 30),
    );
    expect(analysisBudgetFor(null), audioAnalysisBudget);
    expect(analysisBudgetFor(0), audioAnalysisBudget);
    expect(analysisBudgetFor(10 * 60), audioAnalysisBudget);
    expect(analysisBudgetFor(24 * 60), audioAnalysisBudget);
    expect(
      nativeDecodeBudgetFor(const Duration(minutes: 7)),
      nativeDecodeBudget,
    );
    expect(
      nativeDecodeBudgetFor(const Duration(minutes: 10)),
      const Duration(minutes: 8),
    );
  });

  test('comparison passes never overlap and coalesce', () async {
    final queue = ComparisonPassQueue();
    var current = 0;
    var maxInFlight = 0;
    var runs = 0;
    final exceptions = <int?>[];

    Future<void> run(int? except) async {
      runs++;
      exceptions.add(except);
      current++;
      if (current > maxInFlight) maxInFlight = current;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      current--;
    }

    final first = queue.schedule(run, exceptPodcastId: 1);
    final second = queue.schedule(run, exceptPodcastId: 1);
    final third = queue.schedule(run, exceptPodcastId: 2);
    await Future.wait([first, second, third]);

    expect(maxInFlight, 1);
    expect(runs, 2);
    expect(exceptions, [1, null]);
  });

  test('a coalesced request waits for the follow-up pass', () async {
    final queue = ComparisonPassQueue();
    final gate = Completer<void>();
    var runs = 0;

    Future<void> run(int? except) {
      runs++;
      if (runs == 1) return gate.future;
      return Future<void>.value();
    }

    final first = queue.schedule(run, exceptPodcastId: 7);
    final second = queue.schedule(run, exceptPodcastId: 7);
    final third = queue.schedule(run, exceptPodcastId: 7);
    await Future<void>.delayed(Duration.zero);
    expect(runs, 1);
    var followed = false;
    unawaited(second.then((_) => followed = true));
    await Future<void>.delayed(Duration.zero);
    expect(followed, isFalse);
    gate.complete();
    await Future.wait([first, second, third]);
    expect(runs, 2);
    expect(followed, isTrue);
  });

  test('a coalesced spread searches the union of the new templates', () async {
    final queue = ComparisonPassQueue();
    final gate = Completer<void>();
    final seen = <Set<int>?>[];

    Future<void> run(int? except) {
      final only = queue.onlyTemplates;
      seen.add(only == null ? null : {...only});
      if (seen.length == 1) return gate.future;
      return Future<void>.value();
    }

    final first = queue.schedule(run, templateIds: {1});
    await Future<void>.delayed(Duration.zero);
    final second = queue.schedule(run, templateIds: {2});
    final third = queue.schedule(run, templateIds: {3});
    gate.complete();
    await Future.wait([first, second, third]);
    expect(seen, [
      {1},
      {2, 3},
    ]);
  });

  test('a pass started after the previous one still runs', () async {
    final queue = ComparisonPassQueue();
    final seen = <int?>[];
    Future<void> run(int? except) async {
      seen.add(except);
    }

    await queue.schedule(run, exceptPodcastId: 4);
    await queue.schedule(run, exceptPodcastId: 4);
    expect(seen, [4, 4]);
  });

  test('remaining time follows the length of the audio', () {
    final now = DateTime.utc(2026, 11, 21, 16);
    final left = estimateAnalysisRemaining(
      podcastId: 16,
      runningPodcastId: 45,
      runningDurationSeconds: 321,
      runningSince: now.subtract(const Duration(seconds: 20)),
      now: now,
      pending: [(podcastId: 16, durationSeconds: 1172)],
      measuredMs: 0,
      measuredAudioSeconds: 0,
    );
    expect(left, const Duration(milliseconds: 321 * 150 - 20000 + 1172 * 150));

    final measured = estimateAnalysisRemaining(
      podcastId: 121,
      runningPodcastId: 121,
      runningDurationSeconds: 1512,
      runningSince: now,
      now: now,
      pending: const [],
      measuredMs: 216614,
      measuredAudioSeconds: 1447,
    );
    expect(measured, const Duration(milliseconds: 1512 * 216614 ~/ 1447));

    expect(
      estimateAnalysisRemaining(
        podcastId: 1,
        runningPodcastId: null,
        runningDurationSeconds: null,
        runningSince: null,
        now: now,
        pending: const [(podcastId: 2, durationSeconds: 1000)],
        measuredMs: 0,
        measuredAudioSeconds: 0,
      ),
      isNull,
    );
    expect(
      estimateAnalysisRemaining(
        podcastId: 1,
        runningPodcastId: 1,
        runningDurationSeconds: 10,
        runningSince: now.subtract(const Duration(seconds: 100)),
        now: now,
        pending: const [],
        measuredMs: 0,
        measuredAudioSeconds: 0,
      ),
      Duration.zero,
    );

    final progress = AudioAnalysisProgress(
      runningPodcastId: 5,
      pending: const [
        (episodeId: 1, podcastId: 5, durationSeconds: 10),
        (episodeId: 2, podcastId: 5, durationSeconds: 10),
        (episodeId: 3, podcastId: 6, durationSeconds: 10),
      ],
    );
    expect(progress.pendingFor(5), 3);
    expect(progress.pendingFor(6), 1);
    expect(progress.pendingFor(7), 0);
  });

  test('only the open analysis screen keeps the fast pace', () {
    expect(AnalysisPace.mode, 'rest');
    AnalysisPace.foreground = true;
    expect(AnalysisPace.mode, 'rest');
    AnalysisPace.waiting = true;
    expect(AnalysisPace.mode, 'front');
    AnalysisPace.heat = AnalysisHeat.warm;
    expect(AnalysisPace.mode, 'rest');
    AnalysisPace.heat = AnalysisHeat.cool;
    AnalysisPace.playing = true;
    expect(AnalysisPace.mode, 'play');

    expect(analysisScreenOpen('/analysis-settings'), isTrue);
    expect(analysisScreenOpen('/analysis-settings/kinds'), isTrue);
    expect(
      analysisScreenOpen('/podcasts/4/settings/segments/analyses'),
      isTrue,
    );
    expect(
      analysisScreenOpen('/podcasts/4/settings/segments/analyses?episode=2'),
      isTrue,
    );
    expect(analysisScreenOpen('/home'), isFalse);
    expect(analysisScreenOpen('/podcasts/4/settings/segments'), isFalse);

    expect(
      analysisGap(
        between: false,
        waiting: false,
        foreground: false,
        heat: AnalysisHeat.cool,
        rest: const Duration(seconds: 2),
      ),
      Duration.zero,
    );
    expect(
      analysisGap(
        between: true,
        waiting: false,
        foreground: true,
        heat: AnalysisHeat.cool,
        rest: const Duration(seconds: 2),
      ),
      const Duration(seconds: 2),
    );
    expect(
      analysisGap(
        between: true,
        waiting: true,
        foreground: true,
        heat: AnalysisHeat.cool,
        rest: const Duration(seconds: 2),
      ),
      Duration.zero,
    );
    expect(
      analysisGap(
        between: true,
        waiting: true,
        foreground: false,
        heat: AnalysisHeat.cool,
        rest: const Duration(seconds: 2),
      ),
      const Duration(seconds: 2),
    );
    expect(
      analysisGap(
        between: false,
        waiting: true,
        foreground: true,
        heat: AnalysisHeat.hot,
        hold: const Duration(seconds: 5),
      ),
      const Duration(seconds: 5),
    );
    expect(analysisHeatFromName('warm'), AnalysisHeat.warm);
    expect(analysisHeatFromName('hot'), AnalysisHeat.hot);
    expect(analysisHeatFromName(null), AnalysisHeat.cool);
  });

  test('a follow-up without a template list searches every template', () async {
    final queue = ComparisonPassQueue();
    final gate = Completer<void>();
    final seen = <Set<int>?>[];

    Future<void> run(int? except) {
      final only = queue.onlyTemplates;
      seen.add(only == null ? null : {...only});
      if (seen.length == 1) return gate.future;
      return Future<void>.value();
    }

    final first = queue.schedule(run, templateIds: {1});
    await Future<void>.delayed(Duration.zero);
    final second = queue.schedule(run, templateIds: {2});
    final third = queue.schedule(run);
    gate.complete();
    await Future.wait([first, second, third]);
    expect(seen, [
      {1},
      null,
    ]);
  });

  test('a comparison that throws still frees the queue', () async {
    final queue = ComparisonPassQueue();
    await expectLater(
      queue.schedule((_) => throw StateError('boom')),
      throwsA(isA<StateError>()),
    );
    var ran = false;
    await queue.schedule((_) async {
      ran = true;
    });
    expect(ran, isTrue);
  });

  test('without a hand-made passage, analysis detects nothing', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final motif = _motif(100, 4);
    final podcastId = (await database.saveFeed(
      _draft([_episodeDraft('a', 'Un'), _episodeDraft('b', 'Deux')]),
    )).podcastId;
    final ids = await _ids(database, podcastId);
    await _ready(database, ids.a, _placed(1500, 1, 80, motif));
    await _ready(database, ids.b, _placed(1500, 2, 600, motif));
    final old = await database.insertSkipSegment(
      episodeId: ids.a,
      startMs: 1000,
      endMs: 9000,
      kind: SkipSegmentKind.ad,
      source: SkipSegmentSource.fingerprint,
    );

    await syncPodcastAnalysis(database, podcastId);

    expect(await database.listSegmentTemplates(podcastId), isEmpty);
    final rows = [
      ...await database.listSkipSegments(ids.a),
      ...await database.listSkipSegments(ids.b),
    ];
    expect(rows.map((row) => row.id), [old]);
    expect(await database.listActiveSkipSegments(ids.a), isEmpty);
  });

  test('a publicité is searched in every podcast', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final ad = _motif(100, 11);
    final firstId = (await database.saveFeed(
      _draft([_episodeDraft('a', 'Un')], url: 'https://a.example/feed.xml'),
    )).podcastId;
    final secondId = (await database.saveFeed(
      _draft([_episodeDraft('b', 'Deux')], url: 'https://b.example/feed.xml'),
    )).podcastId;
    final origin = (await database.watchEpisodes(podcastId: firstId).first)
        .single
        .episode
        .id;
    final elsewhere = (await database.watchEpisodes(podcastId: secondId).first)
        .single
        .episode
        .id;
    await _ready(database, origin, _placed(1500, 1, 80, ad));
    await _ready(database, elsewhere, _placed(1500, 2, 400, ad));
    await createManualSegment(
      database,
      episodeId: origin,
      startMs: _msAt(80, ceil: true),
      endMs: _msAt(180),
      kind: SkipSegmentKind.ad,
    );
    await createManualSegment(
      database,
      episodeId: origin,
      startMs: _msAt(300, ceil: true),
      endMs: _msAt(400),
      kind: SkipSegmentKind.selfPromo,
    );

    await syncPodcastAnalysis(database, secondId);

    final found = await database.listActiveSkipSegments(elsewhere);
    expect(found, hasLength(1));
    expect(found.single.kind, SkipSegmentKind.ad);
    expect(found.single.source, SkipSegmentSource.fingerprint);
    expect(found.single.startMs, closeTo(_msAt(400), 1500));
    expect(await database.listSegmentTemplates(secondId), isEmpty);
  });

  test('an ad and autre are found on a podcast of another network', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final ad = _motif(80, 31);
    final other = _motif(80, 32);
    final home = await _hosted(database, 'audiomeans.fr', 'home');
    final away = await _hosted(database, 'acast.com', 'away');
    final local = _placed(1200, 1, 80, ad);
    for (var i = 0; i < other.length; i++) {
      local[200 + i] = other[i];
    }
    final awayPrint = _placed(1200, 2, 400, ad);
    for (var i = 0; i < other.length; i++) {
      awayPrint[700 + i] = other[i];
    }
    await _ready(database, home.episodeId, local);
    await _ready(database, away.episodeId, awayPrint);
    await createManualSegment(
      database,
      episodeId: home.episodeId,
      startMs: _msAt(80, ceil: true),
      endMs: _msAt(160),
      kind: SkipSegmentKind.ad,
    );
    await createManualSegment(
      database,
      episodeId: home.episodeId,
      startMs: _msAt(200, ceil: true),
      endMs: _msAt(280),
      kind: SkipSegmentKind.other,
    );

    await syncPodcastAnalysis(database, away.podcastId);

    final found = await database.listActiveSkipSegments(away.episodeId);
    expect(found.map((row) => row.kind).toSet(), {
      SkipSegmentKind.ad,
      SkipSegmentKind.other,
    });
    expect(found.map((row) => row.source).toSet(), {
      SkipSegmentSource.fingerprint,
    });
  });

  test(
    'a sting and a jingle repeat inside the network and stop at its edge',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final sting = _motif(24, 41);
      final jingle = _motif(24, 42);
      final home = await _hosted(
        database,
        'audiomeans.fr',
        'home',
        guids: ['a', 'b'],
      );
      final sibling = await _hosted(database, 'audiomeans.fr', 'sibling');
      final away = await _hosted(database, 'acast.com', 'away');
      List<int> paint(int seed) {
        final values = _placed(1200, seed, 40, sting);
        for (var i = 0; i < sting.length; i++) {
          values[80 + i] = sting[i];
          values[400 + i] = sting[i];
        }
        for (var i = 0; i < jingle.length; i++) {
          values[200 + i] = jingle[i];
          values[260 + i] = jingle[i];
        }
        return values;
      }

      await _ready(database, home.episodes['a']!, paint(1));
      await _ready(database, home.episodes['b']!, paint(2));
      await _ready(database, sibling.episodeId, paint(3));
      await _ready(database, away.episodeId, paint(4));
      await createManualSegment(
        database,
        episodeId: home.episodes['a']!,
        startMs: _msAt(40, ceil: true),
        endMs: _msAt(64),
        kind: SkipSegmentKind.sting,
      );
      await createManualSegment(
        database,
        episodeId: home.episodes['a']!,
        startMs: _msAt(200, ceil: true),
        endMs: _msAt(224),
        kind: SkipSegmentKind.jingle,
      );
      await createManualSegment(
        database,
        episodeId: home.episodes['a']!,
        startMs: _msAt(700, ceil: true),
        endMs: _msAt(780),
        kind: SkipSegmentKind.selfPromo,
      );

      await syncPodcastAnalysis(database, home.podcastId);
      await syncPodcastAnalysis(database, sibling.podcastId);
      await syncPodcastAnalysis(database, away.podcastId);

      final source = await database.listActiveSkipSegments(home.episodes['a']!);
      final stingHits = source.where(
        (row) => row.kind == SkipSegmentKind.sting,
      );
      final jingleHits = source.where(
        (row) => row.kind == SkipSegmentKind.jingle,
      );
      expect(stingHits.map((row) => row.source), [
        SkipSegmentSource.manual,
        SkipSegmentSource.fingerprint,
        SkipSegmentSource.fingerprint,
      ]);
      expect(jingleHits, hasLength(2));
      expect(
        source.where((row) => row.kind == SkipSegmentKind.selfPromo),
        hasLength(1),
      );
      expect(
        (await database.listActiveSkipSegments(home.episodes['b']!))
            .map((row) => row.kind)
            .toList(),
        containsAll([SkipSegmentKind.sting, SkipSegmentKind.jingle]),
      );
      expect(
        (await database.listActiveSkipSegments(home.episodes['b']!))
            .where((row) => row.kind == SkipSegmentKind.selfPromo),
        isEmpty,
      );
      final siblingHits = await database.listActiveSkipSegments(
        sibling.episodeId,
      );
      expect(siblingHits.map((row) => row.kind).toSet(), {
        SkipSegmentKind.sting,
        SkipSegmentKind.jingle,
      });
      expect(
        siblingHits.where((row) => row.kind == SkipSegmentKind.sting).length,
        greaterThan(1),
      );
      expect(await database.listActiveSkipSegments(away.episodeId), isEmpty);

      await database.setDownloadPath(home.episodes['a']!, null);
      await database.setDownloadPath(home.episodes['b']!, null);
      await syncPodcastAnalysis(database, sibling.podcastId);
      expect(
        await database.listActiveSkipSegments(sibling.episodeId),
        isNotEmpty,
      );
    },
  );

  test(
    'intro and outro stay once in their podcast and off the network',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final intro = _motif(24, 51);
      final outro = _motif(24, 52);
      final home = await _hosted(
        database,
        'audiomeans.fr',
        'home',
        guids: ['a', 'b'],
      );
      final sibling = await _hosted(database, 'audiomeans.fr', 'sibling');
      List<int> paint(int seed) {
        final values = _placed(1200, seed, 30, intro);
        for (var i = 0; i < intro.length; i++) {
          values[300 + i] = intro[i];
        }
        for (var i = 0; i < outro.length; i++) {
          values[500 + i] = outro[i];
          values[800 + i] = outro[i];
        }
        return values;
      }

      await _ready(database, home.episodes['a']!, paint(1));
      await _ready(database, home.episodes['b']!, paint(2));
      await _ready(database, sibling.episodeId, paint(3));
      await createManualSegment(
        database,
        episodeId: home.episodes['a']!,
        startMs: _msAt(30, ceil: true),
        endMs: _msAt(54),
        kind: SkipSegmentKind.intro,
      );
      await createManualSegment(
        database,
        episodeId: home.episodes['a']!,
        startMs: _msAt(800, ceil: true),
        endMs: _msAt(824),
        kind: SkipSegmentKind.outro,
      );

      await syncPodcastAnalysis(database, home.podcastId);
      await syncPodcastAnalysis(database, sibling.podcastId);

      final source = await database.listActiveSkipSegments(home.episodes['a']!);
      expect(
        source.where((row) => row.kind == SkipSegmentKind.intro),
        hasLength(1),
      );
      expect(
        source.where((row) => row.kind == SkipSegmentKind.outro),
        hasLength(1),
      );
      final other = await database.listActiveSkipSegments(home.episodes['b']!);
      expect(
        other.where((row) => row.kind == SkipSegmentKind.intro),
        hasLength(1),
      );
      expect(
        other.where((row) => row.kind == SkipSegmentKind.outro),
        hasLength(1),
      );
      expect(
        other.every((row) => row.source == SkipSegmentSource.fingerprint),
        isTrue,
      );
      expect(await database.listActiveSkipSegments(sibling.episodeId), isEmpty);
    },
  );

  test('a targeted spread checks only the new template', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final first = _motif(80, 71);
    final second = _motif(80, 72);
    final home = await _hosted(database, 'audiomeans.fr', 'home');
    final away = await _hosted(database, 'acast.com', 'away');
    final local = _placed(1000, 1, 40, first);
    for (var i = 0; i < second.length; i++) {
      local[200 + i] = second[i];
    }
    final remote = _placed(1000, 2, 300, first);
    for (var i = 0; i < second.length; i++) {
      remote[600 + i] = second[i];
    }
    await _ready(database, home.episodeId, local);
    await _ready(database, away.episodeId, remote);
    await createManualSegment(
      database,
      episodeId: home.episodeId,
      startMs: _msAt(40, ceil: true),
      endMs: _msAt(120),
      kind: SkipSegmentKind.ad,
    );
    await createManualSegment(
      database,
      episodeId: home.episodeId,
      startMs: _msAt(200, ceil: true),
      endMs: _msAt(280),
      kind: SkipSegmentKind.ad,
    );
    final keptId = (await database.listSkipSegments(home.episodeId))
        .first
        .templateId!;

    await syncPodcastAnalysis(
      database,
      away.podcastId,
      onlyTemplateIds: {keptId},
    );

    final found = await database.listActiveSkipSegments(away.episodeId);
    expect(found, hasLength(1));
    expect(found.single.templateId, keptId);
    expect(found.single.startMs, closeTo(_msAt(300), 1500));
  });

  test('two close stings in one episode stay two segments', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final sting = _motif(8, 61);
    final home = await _hosted(database, 'audiomeans.fr', 'home');
    final values = _placed(400, 1, 40, sting);
    for (var i = 0; i < sting.length; i++) {
      values[50 + i] = sting[i];
    }
    await _ready(database, home.episodeId, values);
    await createManualSegment(
      database,
      episodeId: home.episodeId,
      startMs: _msAt(40, ceil: true),
      endMs: _msAt(48),
      kind: SkipSegmentKind.sting,
    );

    await syncPodcastAnalysis(database, home.podcastId);

    final hits = (await database.listActiveSkipSegments(home.episodeId))
        .where((row) => row.kind == SkipSegmentKind.sting)
        .toList();
    expect(hits, hasLength(2));
    expect(hits.first.source, SkipSegmentSource.manual);
    expect(hits.last.source, SkipSegmentSource.fingerprint);
    expect(hits.last.startMs - hits.first.startMs, greaterThan(500));
  });

  test('two overlapping searches still leave a single ad', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final ad = _motif(100, 11);
    final firstId = (await database.saveFeed(
      _draft([_episodeDraft('a', 'Un')], url: 'https://a.example/feed.xml'),
    )).podcastId;
    final secondId = (await database.saveFeed(
      _draft([_episodeDraft('b', 'Deux')], url: 'https://b.example/feed.xml'),
    )).podcastId;
    final origin = (await database.watchEpisodes(podcastId: firstId).first)
        .single
        .episode
        .id;
    final elsewhere = (await database.watchEpisodes(podcastId: secondId).first)
        .single
        .episode
        .id;
    await _ready(database, origin, _placed(1500, 1, 80, ad));
    await _ready(database, elsewhere, _placed(1500, 2, 400, ad));
    await createManualSegment(
      database,
      episodeId: origin,
      startMs: _msAt(80, ceil: true),
      endMs: _msAt(180),
      kind: SkipSegmentKind.ad,
    );
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(container.dispose);
    final notifier = container.read(audioAnalysisProvider.notifier);

    await Future.wait([
      notifier.spreadSharedAds(exceptPodcastId: firstId),
      notifier.spreadSharedAds(exceptPodcastId: firstId),
      notifier.spreadSharedAds(exceptPodcastId: secondId),
    ]);

    expect(await database.listActiveSkipSegments(elsewhere), hasLength(1));
    expect(await database.listActiveSkipSegments(origin), hasLength(1));
  });

  test(
    'a hand-made passage is searched in the other episodes, idempotently',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final motif = _motif(100, 6);
      final podcastId = (await database.saveFeed(
        _draft([_episodeDraft('a', 'Un'), _episodeDraft('b', 'Deux')]),
      )).podcastId;
      final ids = await _ids(database, podcastId);
      await _ready(database, ids.a, _placed(1500, 1, 90, motif));
      await _ready(database, ids.b, _placed(1500, 2, 640, motif));
      final created = await createManualSegment(
        database,
        episodeId: ids.a,
        startMs: _msAt(90, ceil: true),
        endMs: _msAt(190),
        kind: SkipSegmentKind.selfPromo,
      );

      await syncPodcastAnalysis(database, podcastId);
      await syncPodcastAnalysis(database, podcastId);

      final template = (await database.listSegmentTemplates(podcastId)).single;
      final own = await database.listSkipSegments(ids.a);
      expect(own.single.id, created.segmentId);
      expect(own.single.source, SkipSegmentSource.manual);
      final found = await database.listActiveSkipSegments(ids.b);
      expect(found, hasLength(1));
      expect(found.single.templateId, template.id);
      expect(found.single.source, SkipSegmentSource.fingerprint);
      expect(found.single.kind, SkipSegmentKind.selfPromo);
      expect(found.single.startMs, closeTo(_msAt(640), 1500));

      final thirdId = await _addEpisode(database, podcastId, 'c', 'Trois');
      await _ready(database, thirdId, _placed(1500, 3, 1000, motif));
      await syncPodcastAnalysis(database, podcastId);
      expect(
        (await database.listActiveSkipSegments(ids.b)).single.id,
        found.single.id,
      );
      expect(await database.listActiveSkipSegments(thirdId), hasLength(1));
    },
  );

  test(
    'deleting a download drops its fingerprint and found occurrences',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final motif = _motif(100, 8);
      final podcastId = (await database.saveFeed(
        _draft([_episodeDraft('a', 'Un'), _episodeDraft('b', 'Deux')]),
      )).podcastId;
      final ids = await _ids(database, podcastId);
      await _ready(database, ids.a, _placed(1500, 1, 80, motif));
      await _ready(database, ids.b, _placed(1500, 2, 500, motif));
      await createManualSegment(
        database,
        episodeId: ids.a,
        startMs: _msAt(80, ceil: true),
        endMs: _msAt(180),
        kind: SkipSegmentKind.ad,
      );
      await syncPodcastAnalysis(database, podcastId);
      expect(
        await database.fingerprintSegmentsForPodcast(podcastId),
        hasLength(1),
      );

      await database.setDownloadPath(ids.b, null);

      expect(await database.fingerprintForEpisode(ids.b), isNull);
      expect(await database.fingerprintSegmentsForPodcast(podcastId), isEmpty);
      final left = await database.listSkipSegments(ids.a);
      expect(left.single.source, SkipSegmentSource.manual);
      expect(await database.listSegmentTemplates(podcastId), hasLength(1));
    },
  );

  test(
    'the queue fingerprints two downloads and finds a hand-made passage',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final ad = _sweep(chromaprintSampleRate * 20, 220);
      final podcastId = (await database.saveFeed(
        _draft([_episodeDraft('a', 'Un'), _episodeDraft('b', 'Deux')]),
      )).podcastId;
      final episodes = await database.watchEpisodes(podcastId: podcastId).first;
      final first = episodes[0].episode;
      final second = episodes[1].episode;
      final atA = chromaprintHopSamples * 20;
      final atB = chromaprintHopSamples * 80;
      final pcm = {
        '/tmp/a.pcm': _mix(_bed(30, 90), ad, atA),
        '/tmp/b.pcm': _mix(_bed(30, 140), ad, atB),
      };
      await database.setDownloadPath(first.id, '/tmp/a.pcm');
      await database.setDownloadPath(second.id, '/tmp/b.pcm');

      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          pcmDecoderProvider.overrideWithValue(_MapDecoder(pcm)),
        ],
      );
      addTearDown(container.dispose);
      final notifier = container.read(audioAnalysisProvider.notifier);
      await notifier.analyzeDownloaded(podcastId);

      expect(await database.fingerprintForEpisode(first.id), isNotNull);
      expect(await database.fingerprintForEpisode(second.id), isNotNull);
      expect(await database.envelopeForEpisode(first.id), isNotNull);
      expect(await database.listSkipSegments(first.id), isEmpty);
      expect(await database.listSkipSegments(second.id), isEmpty);

      final adStartMs = atA * 1000 ~/ chromaprintSampleRate;
      await createManualSegment(
        database,
        episodeId: first.id,
        startMs: adStartMs,
        endMs: adStartMs + 20000,
        kind: SkipSegmentKind.ad,
      );
      await notifier.analyzeDownloaded(podcastId);

      final found = await database.listActiveSkipSegments(second.id);
      expect(found, hasLength(1));
      expect(found.single.source, SkipSegmentSource.fingerprint);
      final expected = atB * 1000 ~/ chromaprintSampleRate;
      expect(found.single.startMs, closeTo(expected, 1500));
      expect(found.single.endMs - found.single.startMs, greaterThan(15000));
      expect(container.read(audioAnalysisProvider).pendingFor(podcastId), 0);
    },
  );

  test('stopping an analysis clears the running mark', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final podcastId = (await database.saveFeed(
      _draft([_episodeDraft('a', 'Un')]),
    )).podcastId;
    final episode = (await database.watchEpisodes(podcastId: podcastId).first)
        .single
        .episode;
    await database.setDownloadPath(episode.id, '/tmp/a.pcm');
    final decoder = _HoldDecoder();
    addTearDown(() {
      if (!decoder.gate.isCompleted) decoder.gate.complete();
    });
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        pcmDecoderProvider.overrideWithValue(decoder),
      ],
    );
    addTearDown(container.dispose);
    final notifier = container.read(audioAnalysisProvider.notifier);
    final done = notifier.enqueueEpisode(episode.id);
    await decoder.started.future;
    expect(container.read(audioAnalysisProvider).runningEpisodeId, episode.id);
    notifier.cancelEpisode(episode.id);
    await done;
    expect(decoder.cancelled, isTrue);
    expect(await database.fingerprintStatus(episode.id), 'failed');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(container.read(audioAnalysisProvider).runningEpisodeId, isNull);
  });

  test('only unfinished downloads are queued for analysis', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final podcastId = (await database.saveFeed(
      _draft([
        _episodeDraft('done', 'Fait'),
        _episodeDraft('missing', 'Manquant'),
        _episodeDraft('failed', 'Échec'),
        _episodeDraft('cloud', 'Pas téléchargé'),
      ]),
    )).podcastId;
    final episodes = await database.watchEpisodes(podcastId: podcastId).first;
    final byTitle = {
      for (final row in episodes) row.episode.title: row.episode,
    };
    Future<void> ready(int id) async {
      await database.upsertEpisodeFingerprint(
        episodeId: id,
        data: Uint8List(32),
        hopMicros: 123809,
        speech: Uint8List(1),
      );
      await database.upsertEpisodeLogMel(episodeId: id, data: Uint8List(4));
      await database.markFingerprintDone(id);
    }

    await database.setDownloadPath(byTitle['Fait']!.id, '/tmp/done.pcm');
    await ready(byTitle['Fait']!.id);
    await database.setDownloadPath(byTitle['Manquant']!.id, '/tmp/missing.pcm');
    await database.setDownloadPath(byTitle['Échec']!.id, '/tmp/failed.pcm');
    await ready(byTitle['Échec']!.id);
    await database.markFingerprintRunning(byTitle['Échec']!.id);
    await database.markFingerprintFailed(byTitle['Échec']!.id);

    expect(await database.episodesNeedingAnalysis(podcastId), [
      byTitle['Manquant']!.id,
      byTitle['Échec']!.id,
    ]);
  });

  test('stopping all analyses does not start the next episode', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final podcastId = (await database.saveFeed(
      _draft([_episodeDraft('a', 'Un'), _episodeDraft('b', 'Deux')]),
    )).podcastId;
    final episodes = await database.watchEpisodes(podcastId: podcastId).first;
    await database.setDownloadPath(episodes[0].episode.id, '/tmp/a.pcm');
    await database.setDownloadPath(episodes[1].episode.id, '/tmp/b.pcm');
    final decoder = _HoldDecoder();
    addTearDown(() {
      if (!decoder.gate.isCompleted) decoder.gate.complete();
    });
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        pcmDecoderProvider.overrideWithValue(decoder),
      ],
    );
    addTearDown(container.dispose);
    final notifier = container.read(audioAnalysisProvider.notifier);
    final done = notifier.analyzeDownloaded(podcastId);
    await decoder.started.future;
    notifier.cancelAll();
    await done;
    expect(decoder.paths, hasLength(1));
    expect(container.read(audioAnalysisProvider).pending, isEmpty);
    expect(container.read(audioAnalysisProvider).runningEpisodeId, isNull);
  });

  test('stopping the current episode lets the next one start', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final podcastId = (await database.saveFeed(
      _draft([_episodeDraft('a', 'Un'), _episodeDraft('b', 'Deux')]),
    )).podcastId;
    final episodes = await database.watchEpisodes(podcastId: podcastId).first;
    final first = episodes[0].episode;
    final second = episodes[1].episode;
    await database.setDownloadPath(first.id, '/tmp/a.pcm');
    await database.setDownloadPath(second.id, '/tmp/b.pcm');
    final decoder = _HoldDecoder(release: {'/tmp/b.pcm'});
    addTearDown(() {
      if (!decoder.gate.isCompleted) decoder.gate.complete();
    });
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        pcmDecoderProvider.overrideWithValue(decoder),
      ],
    );
    addTearDown(container.dispose);
    final notifier = container.read(audioAnalysisProvider.notifier);
    final firstDone = notifier.enqueueEpisode(first.id);
    await decoder.started.future;
    final secondDone = notifier.enqueueEpisode(second.id);
    notifier.cancelEpisode(first.id);
    await firstDone;
    await secondDone;
    expect(decoder.cancelled, isTrue);
    expect(decoder.paths, ['/tmp/a.pcm', '/tmp/b.pcm']);
    expect(await database.fingerprintStatus(first.id), 'failed');
    expect(container.read(audioAnalysisProvider).runningEpisodeId, isNull);
  });

  test('enqueueing the same episode twice decodes it once', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final podcastId = (await database.saveFeed(
      _draft([_episodeDraft('a', 'Un')]),
    )).podcastId;
    final episode = (await database.watchEpisodes(podcastId: podcastId).first)
        .single
        .episode;
    await database.setDownloadPath(episode.id, '/tmp/a.pcm');
    final pcm = Int16List(chromaprintSampleRate);
    final decoder = _CountingDecoder({
      '/tmp/a.pcm': pcm,
    }, delay: const Duration(milliseconds: 40));
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        pcmDecoderProvider.overrideWithValue(decoder),
      ],
    );
    addTearDown(container.dispose);
    final notifier = container.read(audioAnalysisProvider.notifier);
    await Future.wait([
      notifier.enqueueEpisode(episode.id),
      notifier.enqueueEpisode(episode.id),
    ]);
    expect(decoder.calls, 1);
  });

  test(
    'a hung decode is marked failed and is not resumed automatically',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final podcastId = (await database.saveFeed(
        _draft([_episodeDraft('a', 'Un'), _episodeDraft('b', 'Deux')]),
      )).podcastId;
      final episodes = await database.watchEpisodes(podcastId: podcastId).first;
      final first = episodes[0].episode;
      final second = episodes[1].episode;
      await database.setDownloadPath(first.id, '/tmp/a.pcm');
      await database.setDownloadPath(second.id, '/tmp/b.pcm');
      final decoder = _CountingDecoder(
        {
          '/tmp/a.pcm': Int16List(chromaprintSampleRate),
          '/tmp/b.pcm': Int16List(chromaprintSampleRate),
        },
        hang: {'/tmp/a.pcm'},
      );
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          pcmDecoderProvider.overrideWithValue(decoder),
          audioAnalysisBudgetProvider.overrideWithValue(
            const Duration(milliseconds: 30),
          ),
        ],
      );
      addTearDown(container.dispose);
      final notifier = container.read(audioAnalysisProvider.notifier);
      await notifier.enqueueEpisode(first.id);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(await database.fingerprintStatus(first.id), 'failed');
      final before = decoder.callsFor('/tmp/a.pcm');
      await notifier.enqueueMissing();
      expect(decoder.callsFor('/tmp/a.pcm'), before);
      await notifier.enqueueEpisode(second.id);
      expect(await database.fingerprintForEpisode(second.id), isNotNull);
    },
  );

  test(
    'an interrupted analysis is failed at startup and not retried',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final podcastId = (await database.saveFeed(
        _draft([_episodeDraft('a', 'Un')]),
      )).podcastId;
      final episode = (await database.watchEpisodes(podcastId: podcastId).first)
          .single
          .episode;
      await database.setDownloadPath(episode.id, '/tmp/a.pcm');
      await database.markFingerprintRunning(episode.id);
      final decoder = _CountingDecoder({
        '/tmp/a.pcm': Int16List(chromaprintSampleRate),
      });
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(database),
          pcmDecoderProvider.overrideWithValue(decoder),
        ],
      );
      addTearDown(container.dispose);
      final notifier = container.read(audioAnalysisProvider.notifier);
      await notifier.recoverInterrupted();
      expect(await database.fingerprintStatus(episode.id), 'failed');
      await notifier.enqueueMissing();
      expect(decoder.calls, 0);
    },
  );

  test('the open podcast is analyzed before the rest of the backlog', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({'automaticAudioAnalysis': true});
    final preferences = await SharedPreferences.getInstance();
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final podcastA = (await database.saveFeed(
      _draft([
        _episodeDraft('a1', 'Un'),
        _episodeDraft('a2', 'Deux'),
      ], url: 'https://example.com/a.xml'),
    )).podcastId;
    final podcastB = (await database.saveFeed(
      _draft([_episodeDraft('b', 'Trois')], url: 'https://example.com/b.xml'),
    )).podcastId;
    final episodesA = await database.watchEpisodes(podcastId: podcastA).first;
    final episodeB = (await database.watchEpisodes(podcastId: podcastB).first)
        .single
        .episode;
    final first = episodesA
        .singleWhere((row) => row.episode.guid == 'a1')
        .episode;
    final second = episodesA
        .singleWhere((row) => row.episode.guid == 'a2')
        .episode;
    await database.setDownloadPath(first.id, '/tmp/a1.pcm');
    await database.setDownloadPath(second.id, '/tmp/a2.pcm');
    await database.setDownloadPath(episodeB.id, '/tmp/b.pcm');
    final pcm = Int16List(chromaprintSampleRate);
    final decoder = _CountingDecoder({
      '/tmp/a1.pcm': pcm,
      '/tmp/a2.pcm': pcm,
      '/tmp/b.pcm': pcm,
    }, delay: const Duration(milliseconds: 250));
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        pcmDecoderProvider.overrideWithValue(decoder),
        sharedPreferencesProvider.overrideWithValue(preferences),
      ],
    );
    addTearDown(container.dispose);
    final notifier = container.read(audioAnalysisProvider.notifier);
    final firstJob = notifier.enqueueEpisode(first.id);
    await _until(
      container,
      (progress) => progress.runningEpisodeId == first.id,
    );
    final secondJob = notifier.enqueueEpisode(second.id);
    await _until(
      container,
      (progress) => progress.pending.any((job) => job.episodeId == second.id),
    );
    final thirdJob = notifier.enqueueEpisode(episodeB.id);
    await _until(container, (progress) => progress.pending.length == 2);
    await notifier.enqueueMissing(podcastId: podcastB);
    await Future.wait([firstJob, secondJob, thirdJob]);
    expect(decoder.order, ['/tmp/a1.pcm', '/tmp/b.pcm', '/tmp/a2.pcm']);
  });

  test('an episode already fingerprinted is not decoded again', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final podcastId = (await database.saveFeed(
      _draft([_episodeDraft('a', 'Un')]),
    )).podcastId;
    final episode = (await database.watchEpisodes(podcastId: podcastId).first)
        .single
        .episode;
    await database.setDownloadPath(episode.id, '/tmp/a.pcm');
    await database.upsertEpisodeFingerprint(
      episodeId: episode.id,
      data: encodeFingerprint(_motif(32, 1)),
      hopMicros: chromaprintStoredHopMicros,
      speech: Uint8List(4),
    );
    await database.upsertEpisodeLogMel(
      episodeId: episode.id,
      data: Uint8List(logMelBandCount * 4 * 8),
    );
    final decoder = _CountingDecoder({
      '/tmp/a.pcm': Int16List(chromaprintSampleRate),
    });
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        pcmDecoderProvider.overrideWithValue(decoder),
      ],
    );
    addTearDown(container.dispose);
    await container
        .read(audioAnalysisProvider.notifier)
        .enqueueEpisode(episode.id);
    expect(decoder.calls, 0);
    expect(await database.fingerprintStatus(episode.id), isNot('running'));
  });

  test('automatic analysis stays idle when the setting is off', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({'automaticAudioAnalysis': false});
    final preferences = await SharedPreferences.getInstance();
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final podcastId = (await database.saveFeed(
      _draft([_episodeDraft('a', 'Un')]),
    )).podcastId;
    final episode = (await database.watchEpisodes(podcastId: podcastId).first)
        .single
        .episode;
    await database.setDownloadPath(episode.id, '/tmp/a.pcm');
    final decoder = _CountingDecoder({
      '/tmp/a.pcm': Int16List(chromaprintSampleRate),
    });
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        pcmDecoderProvider.overrideWithValue(decoder),
        sharedPreferencesProvider.overrideWithValue(preferences),
      ],
    );
    addTearDown(container.dispose);
    final notifier = container.read(audioAnalysisProvider.notifier);
    expect(container.read(settingsProvider).automaticAudioAnalysis, isFalse);
    expect(
      () => container.read(audioAnalysisBootstrapProvider),
      returnsNormally,
    );
    await notifier.enqueueMissing();
    expect(decoder.calls, 0);
  });

  test('two episodes leave a gap when nobody is watching', () async {
    analysisRestGap = const Duration(milliseconds: 400);
    final gap = await _queuedPair();
    addTearDown(gap.database.close);
    addTearDown(gap.container.dispose);
    final notifier = gap.container.read(audioAnalysisProvider.notifier);
    await Future.wait([
      notifier.enqueueEpisode(gap.first),
      notifier.enqueueEpisode(gap.second),
    ]);
    expect(gap.decoder.calls, 2);
    expect(gap.between(), greaterThan(const Duration(milliseconds: 300)));
  });

  test('opening the analysis screen cuts the pause short', () async {
    analysisRestGap = const Duration(milliseconds: 1000);
    final gap = await _queuedPair(
      onFirstFinished: () {
        Future<void>.delayed(const Duration(milliseconds: 200), () {
          AnalysisPace.foreground = true;
          AnalysisPace.waiting = true;
        });
      },
    );
    addTearDown(gap.database.close);
    addTearDown(gap.container.dispose);
    final notifier = gap.container.read(audioAnalysisProvider.notifier);
    await Future.wait([
      notifier.enqueueEpisode(gap.first),
      notifier.enqueueEpisode(gap.second),
    ]);
    expect(gap.between(), greaterThan(const Duration(milliseconds: 150)));
    expect(gap.between(), lessThan(const Duration(milliseconds: 800)));
  });

  test('stopping during the pause does not wait it out', () async {
    analysisRestGap = const Duration(seconds: 2);
    AudioAnalysisController? notifier;
    final gap = await _queuedPair(
      onFirstFinished: () {
        final current = notifier;
        if (current == null) return;
        Future<void>.delayed(
          const Duration(milliseconds: 200),
          current.cancelAll,
        );
      },
    );
    addTearDown(gap.database.close);
    addTearDown(gap.container.dispose);
    final controller = gap.container.read(audioAnalysisProvider.notifier);
    notifier = controller;
    final watch = Stopwatch()..start();
    await Future.wait([
      controller.enqueueEpisode(gap.first),
      controller.enqueueEpisode(gap.second),
    ]);
    watch.stop();
    expect(gap.decoder.calls, 1);
    expect(watch.elapsed, lessThan(const Duration(milliseconds: 900)));
  });

  test('severe heat holds the queue until the phone cools', () async {
    analysisHeatPoll = const Duration(milliseconds: 250);
    var reads = 0;
    analysisHeatReader = () async {
      reads++;
      return reads <= 2 ? AnalysisHeat.hot : AnalysisHeat.cool;
    };
    final gap = await _queuedPair();
    addTearDown(gap.database.close);
    addTearDown(gap.container.dispose);
    final notifier = gap.container.read(audioAnalysisProvider.notifier);
    final watch = Stopwatch()..start();
    await notifier.enqueueEpisode(gap.first);
    watch.stop();
    expect(gap.decoder.calls, 1);
    expect(watch.elapsed, greaterThan(const Duration(milliseconds: 400)));
  });
}

/// Deux épisodes prêts à être analysés, et le temps entre la fin du
/// premier décodage et le début du second.
Future<
  ({
    AppDatabase database,
    _CountingDecoder decoder,
    ProviderContainer container,
    int first,
    int second,
    Duration Function() between,
  })
>
_queuedPair({void Function()? onFirstFinished}) async {
  final database = AppDatabase(NativeDatabase.memory());
  final podcastId = (await database.saveFeed(
    _draft([_episodeDraft('a', 'Un'), _episodeDraft('b', 'Deux')]),
  )).podcastId;
  final episodes = await database.watchEpisodes(podcastId: podcastId).first;
  final first = episodes[0].episode;
  final second = episodes[1].episode;
  await database.setDownloadPath(first.id, '/tmp/gap-a.pcm');
  await database.setDownloadPath(second.id, '/tmp/gap-b.pcm');
  final pcm = Int16List(chromaprintSampleRate);
  DateTime? finished;
  DateTime? startedNext;
  var seenFinished = false;
  final decoder = _CountingDecoder(
    {'/tmp/gap-a.pcm': pcm, '/tmp/gap-b.pcm': pcm},
    onStart: () {
      if (finished != null && startedNext == null) {
        startedNext = DateTime.now();
      }
    },
    onFinished: () {
      if (seenFinished) return;
      seenFinished = true;
      finished = DateTime.now();
      onFirstFinished?.call();
    },
  );
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(database),
      pcmDecoderProvider.overrideWithValue(decoder),
    ],
  );
  return (
    database: database,
    decoder: decoder,
    container: container,
    first: first.id,
    second: second.id,
    between: () {
      final from = finished;
      final to = startedNext;
      if (from == null || to == null) return Duration.zero;
      return to.difference(from);
    },
  );
}

Future<void> _until(
  ProviderContainer container,
  bool Function(AudioAnalysisProgress progress) ready,
) async {
  final started = DateTime.now();
  while (!ready(container.read(audioAnalysisProvider))) {
    if (DateTime.now().difference(started) > const Duration(seconds: 2)) {
      final progress = container.read(audioAnalysisProvider);
      fail(
        'file non remplie: ${progress.runningEpisodeId} ${progress.pending}',
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

Future<({int a, int b})> _ids(AppDatabase database, int podcastId) async {
  final episodes = await database.watchEpisodes(podcastId: podcastId).first;
  int id(String guid) =>
      episodes.singleWhere((row) => row.episode.guid == guid).episode.id;
  return (a: id('a'), b: id('b'));
}

int _msAt(int index, {bool ceil = false}) {
  final ms = index * chromaprintStoredHopMicros / 1000;
  return ceil ? ms.ceil() : ms.floor();
}

Future<void> _ready(
  AppDatabase database,
  int episodeId,
  List<int> values,
) async {
  await database.setDownloadPath(episodeId, '/tmp/episode-$episodeId.mp3');
  await database.upsertEpisodeFingerprint(
    episodeId: episodeId,
    data: encodeFingerprint(values),
    hopMicros: chromaprintStoredHopMicros,
  );
}

List<int> _motif(int length, int salt) {
  return [for (var i = 0; i < length; i++) 0xC0000000 + salt * 1000 + i];
}

List<int> _placed(int length, int seed, int at, List<int> motif) {
  var state = seed;
  final values = List<int>.generate(length, (_) {
    state = (1664525 * state + 1013904223) & 0x7fffffff;
    return state;
  });
  for (var i = 0; i < motif.length; i++) {
    values[at + i] = motif[i];
  }
  return values;
}

Future<int> _addEpisode(
  AppDatabase database,
  int podcastId,
  String guid,
  String title,
) async {
  final podcast = await database.getPodcast(podcastId);
  await database.saveFeed(
    _draft([
      _episodeDraft('a', 'Un'),
      _episodeDraft('b', 'Deux'),
      _episodeDraft(guid, title),
    ], url: podcast!.feedUrl),
  );
  final episodes = await database.watchEpisodes(podcastId: podcastId).first;
  return episodes.singleWhere((row) => row.episode.guid == guid).episode.id;
}

FeedDraft _draft(
  List<EpisodeDraft> episodes, {
  String url = 'https://example.com/feed.xml',
}) {
  return FeedDraft(
    feedUrl: url,
    title: 'Essai',
    author: 'Auteur',
    description: 'Description',
    episodes: episodes,
  );
}

EpisodeDraft _episodeDraft(String guid, String title, {String? audioUrl}) {
  return EpisodeDraft(
    guid: guid,
    title: title,
    description: 'Notes',
    audioUrl: audioUrl ?? 'https://example.com/$guid.mp3',
    durationSeconds: 400,
  );
}

class _Hosted {
  _Hosted(this.podcastId, this.episodes);

  final int podcastId;
  final Map<String, int> episodes;

  int get episodeId => episodes.values.first;
}

Future<_Hosted> _hosted(
  AppDatabase database,
  String host,
  String name, {
  List<String> guids = const ['a'],
}) async {
  final podcastId = (await database.saveFeed(
    _draft([
      for (final guid in guids)
        _episodeDraft(
          '$name-$guid',
          guid,
          audioUrl: 'https://audio.$host/$name-$guid.mp3',
        ),
    ], url: 'https://$host/$name.xml'),
  )).podcastId;
  final rows = await database.watchEpisodes(podcastId: podcastId).first;
  return _Hosted(podcastId, {
    for (final guid in guids)
      guid: rows
          .singleWhere((row) => row.episode.guid == '$name-$guid')
          .episode
          .id,
  });
}

Int16List _bed(int seconds, double freq) {
  final count = seconds * chromaprintSampleRate;
  final out = Int16List(count);
  for (var i = 0; i < count; i++) {
    final t = i / chromaprintSampleRate;
    out[i] = (0.25 * math.sin(2 * math.pi * freq * t) * 32767).round();
  }
  return out;
}

Int16List _sweep(int count, double base) {
  final out = Int16List(count);
  for (var i = 0; i < count; i++) {
    final t = i / chromaprintSampleRate;
    final freq = base + 80 * math.sin(2 * math.pi * 1.7 * t);
    // Niveau qui bouge comme une voix : une enveloppe plate ne prouve rien.
    final gain =
        0.6 +
        0.4 * math.sin(2 * math.pi * 2.3 * t) * math.sin(0.74 * math.pi * t);
    final sample =
        0.55 * math.sin(2 * math.pi * freq * t) +
        0.25 * math.sin(2 * math.pi * freq * 1.5 * t);
    out[i] = (sample * gain * 32767).round().clamp(-32768, 32767);
  }
  return out;
}

Int16List _mix(Int16List bed, Int16List ad, int at) {
  final out = Int16List.fromList(bed);
  final end = math.min(out.length, at + ad.length);
  for (var i = at; i < end; i++) {
    out[i] = ad[i - at];
  }
  return out;
}

class _HoldDecoder extends PcmDecoder {
  _HoldDecoder({this.release = const {}});

  /// Ces chemins ne sont pas bloqués : l’épisode suivant peut démarrer.
  final Set<String> release;
  final started = Completer<void>();
  final gate = Completer<void>();
  final paths = <String>[];
  var cancelled = false;

  @override
  Future<void> cancel() async {
    cancelled = true;
    if (!gate.isCompleted) gate.complete();
  }

  @override
  Future<DecodedPcm?> decode(
    String path, {
    int sampleRate = chromaprintSampleRate,
    Duration? budget,
    void Function(int samples, int expected, int sampleRate)? onProgress,
    int? untilBytes,
    void Function()? onPostponed,
    void Function(String path)? onPcmPath,
  }) async {
    paths.add(path);
    if (release.contains(path)) return null;
    if (!started.isCompleted) started.complete();
    await gate.future;
    return null;
  }
}

class _CountingDecoder extends PcmDecoder {
  _CountingDecoder(
    this.files, {
    this.delay = Duration.zero,
    this.hang = const {},
    this.onStart,
    this.onFinished,
  });

  final Map<String, Int16List> files;
  final Duration delay;
  final Set<String> hang;
  final void Function()? onStart;
  final void Function()? onFinished;
  var calls = 0;
  final byPath = <String, int>{};
  final order = <String>[];

  int callsFor(String path) => byPath[path] ?? 0;

  @override
  Future<DecodedPcm?> decode(
    String path, {
    int sampleRate = chromaprintSampleRate,
    Duration? budget,
    void Function(int samples, int expected, int sampleRate)? onProgress,
    int? untilBytes,
    void Function()? onPostponed,
    void Function(String path)? onPcmPath,
  }) async {
    calls++;
    order.add(path);
    byPath[path] = (byPath[path] ?? 0) + 1;
    onStart?.call();
    try {
      if (hang.contains(path)) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        return null;
      }
      if (delay > Duration.zero) await Future<void>.delayed(delay);
      return await _MapDecoder(files).decode(path, sampleRate: sampleRate);
    } finally {
      onFinished?.call();
    }
  }
}

class _MapDecoder extends PcmDecoder {
  _MapDecoder(this.files);

  final Map<String, Int16List> files;

  @override
  Future<DecodedPcm?> decode(
    String path, {
    int sampleRate = chromaprintSampleRate,
    Duration? budget,
    void Function(int samples, int expected, int sampleRate)? onProgress,
    int? untilBytes,
    void Function()? onPostponed,
    void Function(String path)? onPcmPath,
  }) async {
    final samples = files[path];
    if (samples == null) return null;
    final file = File(
      '${Directory.systemTemp.path}/podavio-pcm-${path.hashCode}.pcm',
    );
    final bytes = Uint8List(samples.length * 2);
    final view = ByteData.sublistView(bytes);
    for (var i = 0; i < samples.length; i++) {
      view.setInt16(i * 2, samples[i], Endian.little);
    }
    await file.writeAsBytes(bytes);
    return DecodedPcm(
      path: file.path,
      sampleRate: sampleRate,
      samples: samples.length,
      durationMs: samples.length * 1000 ~/ sampleRate,
    );
  }
}
