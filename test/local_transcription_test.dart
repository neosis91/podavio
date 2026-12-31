import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:podavio/data/providers.dart';
import 'package:podavio/l10n/l10n.dart';
import 'package:podavio/ui/settings/transcription_management_page.dart';
import 'package:podavio/settings/settings_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:podavio/data/app_database.dart';
import 'package:podavio/data/asr_engine.dart';
import 'package:podavio/data/asr_models.dart';
import 'package:podavio/data/local_transcription.dart';
import 'package:podavio/data/models.dart';
import 'package:podavio/data/pcm_decoder.dart';
import 'package:podavio/data/transcript_parser.dart';
import 'package:podavio/data/transcript_vtt.dart';

class _FakeDecoder extends PcmDecoder {
  _FakeDecoder(this.bytes);

  final Uint8List bytes;

  @override
  Future<DecodedPcm?> decode(
    String path, {
    int sampleRate = 16000,
    Duration? budget,
    void Function(int samples, int expected, int sampleRate)? onProgress,
    int? untilBytes,
    void Function()? onPostponed,
    void Function(String path)? onPcmPath,
  }) async {
    final file = File(
      '${Directory.systemTemp.path}/podavio-pcm-test-${DateTime.now().microsecondsSinceEpoch}.pcm',
    );
    await file.writeAsBytes(bytes);
    return DecodedPcm(
      path: file.path,
      sampleRate: sampleRate,
      samples: bytes.length ~/ 2,
      durationMs: (bytes.length ~/ 2) * 1000 ~/ sampleRate,
    );
  }
}

/// Deux segments par morceau. Le premier attend [releaseSegment].
class _SegmentEngine implements AsrEngine {
  _SegmentEngine({this.holdFirst = true});

  final bool holdFirst;
  final segmentStarted = Completer<void>();
  final offsets = <int>[];
  var segments = 0;
  Completer<void>? _gate;

  void releaseSegment() {
    final gate = _gate;
    if (gate != null && !gate.isCompleted) gate.complete();
  }

  @override
  Future<void> open({
    required AsrModelSpec model,
    required String modelDir,
    required String vadPath,
    required String? language,
    required int threads,
  }) async {}

  @override
  Future<List<TranscriptCue>> transcribeChunk({
    required Float32List samples,
    required int sampleRate,
    required int offsetMs,
    int? chunkEndMs,
    int? durationMs,
    bool Function()? cancelled,
  }) async {
    offsets.add(offsetMs);
    final cues = <TranscriptCue>[];
    for (var segment = 0; segment < 2; segment++) {
      if (segment > 0 && (cancelled?.call() ?? false)) return cues;
      if (holdFirst && segments == 0) {
        _gate = Completer<void>();
        if (!segmentStarted.isCompleted) segmentStarted.complete();
        await _gate!.future;
      }
      segments += 1;
      final start = offsetMs + segment * 1000;
      cues.add(
        TranscriptCue(startMs: start, endMs: start + 1000, text: 'seg $start'),
      );
    }
    return cues;
  }

  @override
  Future<void> close() async {}
}

class _FakeEngine implements AsrEngine {
  _FakeEngine({this.fail = false, this.hold});

  final bool fail;
  final Completer<void>? hold;
  final offsets = <int>[];
  final lengths = <int>[];

  @override
  Future<void> open({
    required AsrModelSpec model,
    required String modelDir,
    required String vadPath,
    required String? language,
    required int threads,
  }) async {}

  @override
  Future<List<TranscriptCue>> transcribeChunk({
    required Float32List samples,
    required int sampleRate,
    required int offsetMs,
    int? chunkEndMs,
    int? durationMs,
    bool Function()? cancelled,
  }) async {
    offsets.add(offsetMs);
    lengths.add(samples.length);
    final gate = hold;
    if (gate != null) await gate.future;
    if (fail) throw StateError('decode failed');
    return [
      TranscriptCue(
        startMs: offsetMs,
        endMs: offsetMs + 1000,
        text: 'chunk $offsetMs',
      ),
    ];
  }

  @override
  Future<void> close() async {}
}

Uint8List _silencePcm(int durationMs) {
  final samples = durationMs * asrSampleRate ~/ 1000;
  return Uint8List(samples * 2);
}

Future<({AppDatabase db, int episodeId})> _episode({
  String? language,
  int durationSeconds = 45,
  String? downloadPath = '/tmp/episode.mp3',
}) async {
  final database = AppDatabase(NativeDatabase.memory());
  final podcastId = (await database.saveFeed(
    FeedDraft(
      feedUrl: 'https://example.com/feed.xml',
      title: 'Show',
      author: 'A',
      description: '',
      language: language,
      episodes: [
        EpisodeDraft(
          guid: 'ep-1',
          title: 'One',
          description: '',
          audioUrl: 'https://example.com/1.mp3',
          durationSeconds: durationSeconds,
        ),
      ],
    ),
  )).podcastId;
  final episode = (await database.episodesForPodcast(podcastId)).single;
  if (downloadPath != null) {
    await database.setDownloadPath(episode.id, downloadPath);
  }
  return (db: database, episodeId: episode.id);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the chosen transcription model is stored', () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(preferences)],
    );
    addTearDown(container.dispose);
    expect(container.read(settingsProvider).asrModelId, automaticAsrModelId);
    await container
        .read(settingsProvider.notifier)
        .setAsrModelId(whisperModelId);
    expect(container.read(settingsProvider).asrModelId, whisperModelId);
    expect(preferences.getString('asrModelId'), whisperModelId);

    final again = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(preferences)],
    );
    addTearDown(again.dispose);
    expect(again.read(settingsProvider).asrModelId, whisperModelId);

    SharedPreferences.setMockInitialValues({'asrModelId': parakeetModelId});
    final kept = await SharedPreferences.getInstance();
    final explicit = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(kept)],
    );
    addTearDown(explicit.dispose);
    expect(explicit.read(settingsProvider).asrModelId, parakeetModelId);
  });

  test(
    'transcribes uncovered 20 s chunks from the playback position',
    () async {
      final setup = await _episode(language: 'en', durationSeconds: 45);
      addTearDown(setup.db.close);
      final engine = _FakeEngine();
      final runner = LocalTranscription(
        database: setup.db,
        decoder: _FakeDecoder(_silencePcm(45000)),
        engineFactory: () => engine,
        downloadedIds: () async => [parakeetModelId],
        modelDirectory: (_) async => '/tmp/model',
        vadPath: () async => '/tmp/vad.onnx',
      );

      await runner.ensure(episodeId: setup.episodeId, positionMs: 25000);

      expect(engine.offsets, [20000, 40000, 0]);
      expect(engine.lengths.first, transcriptChunkMs * asrSampleRate ~/ 1000);
      final cues = await setup.db.transcriptCues(setup.episodeId);
      expect(cues.map((cue) => cue.body), [
        'chunk 0',
        'chunk 20000',
        'chunk 40000',
      ]);
      final ranges = await setup.db.transcriptRanges(setup.episodeId);
      expect(ranges, isNotEmpty);
      expect(ranges.every((range) => range.modelId == parakeetModelId), isTrue);
      expect((await setup.db.transcriptMeta(setup.episodeId))?.status, 'ready');
    },
  );

  test('reuses stored cues and only fills remaining gaps', () async {
    final setup = await _episode(language: 'fr', durationSeconds: 45);
    addTearDown(setup.db.close);
    await setup.db.appendLocalTranscript(
      episodeId: setup.episodeId,
      cues: [
        EpisodeTranscriptCuesCompanion.insert(
          episodeId: setup.episodeId,
          startMs: 0,
          endMs: 1000,
          body: 'kept',
        ),
      ],
      startMs: 0,
      endMs: 20000,
      modelId: parakeetModelId,
    );
    final engine = _FakeEngine();
    final runner = LocalTranscription(
      database: setup.db,
      decoder: _FakeDecoder(_silencePcm(45000)),
      engineFactory: () => engine,
      downloadedIds: () async => [parakeetModelId],
      modelDirectory: (_) async => '/tmp/model',
      vadPath: () async => '/tmp/vad.onnx',
    );

    await runner.ensure(episodeId: setup.episodeId, positionMs: 0);

    expect(engine.offsets, [20000, 40000]);
    final cues = await setup.db.transcriptCues(setup.episodeId);
    expect(cues.first.body, 'kept');
    expect(cues, hasLength(3));
  });

  test('keeps the transcript after the downloaded audio is removed', () async {
    final setup = await _episode(language: 'en', durationSeconds: 20);
    addTearDown(setup.db.close);
    final engine = _FakeEngine();
    final runner = LocalTranscription(
      database: setup.db,
      decoder: _FakeDecoder(_silencePcm(20000)),
      engineFactory: () => engine,
      downloadedIds: () async => [parakeetModelId],
      modelDirectory: (_) async => '/tmp/model',
      vadPath: () async => '/tmp/vad.onnx',
    );
    await runner.ensure(episodeId: setup.episodeId, positionMs: 0);
    await setup.db.setDownloadPath(setup.episodeId, null);

    await runner.ensure(episodeId: setup.episodeId, positionMs: 0);

    final cues = await setup.db.transcriptCues(setup.episodeId);
    expect(cues, isNotEmpty);
    expect((await setup.db.transcriptMeta(setup.episodeId))?.status, 'ready');
  });

  test('cancel keeps covered ranges and resume fills the rest', () async {
    final setup = await _episode(language: 'en', durationSeconds: 45);
    addTearDown(setup.db.close);
    final hold = Completer<void>();
    final engine = _FakeEngine(hold: hold);
    final runner = LocalTranscription(
      database: setup.db,
      decoder: _FakeDecoder(_silencePcm(45000)),
      engineFactory: () => engine,
      downloadedIds: () async => [parakeetModelId],
      modelDirectory: (_) async => '/tmp/model',
      vadPath: () async => '/tmp/vad.onnx',
    );

    final started = runner.ensure(episodeId: setup.episodeId, positionMs: 0);
    for (var i = 0; i < 50 && engine.offsets.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(engine.offsets, isNotEmpty);
    await runner.cancel();
    hold.complete();
    await started;

    final ranges = await setup.db.transcriptRanges(setup.episodeId);
    expect(ranges, isNotEmpty);
    expect(ranges.length, lessThan(3));
    expect((await setup.db.transcriptMeta(setup.episodeId))?.status, 'paused');

    final resume = _FakeEngine();
    final again = LocalTranscription(
      database: setup.db,
      decoder: _FakeDecoder(_silencePcm(45000)),
      engineFactory: () => resume,
      downloadedIds: () async => [parakeetModelId],
      modelDirectory: (_) async => '/tmp/model',
      vadPath: () async => '/tmp/vad.onnx',
    );
    await again.ensure(episodeId: setup.episodeId, positionMs: 0);
    expect(resume.offsets, isNot(contains(ranges.first.startMs)));
    expect((await setup.db.transcriptMeta(setup.episodeId))?.status, 'ready');
  });

  test('stop ends within one segment, stays paused, and resume fills gaps', () async {
    final setup = await _episode(language: 'en', durationSeconds: 45);
    addTearDown(setup.db.close);
    final engine = _SegmentEngine();
    final runner = LocalTranscription(
      database: setup.db,
      decoder: _FakeDecoder(_silencePcm(45000)),
      engineFactory: () => engine,
      downloadedIds: () async => [parakeetModelId],
      modelDirectory: (_) async => '/tmp/model',
      vadPath: () async => '/tmp/vad.onnx',
    );

    final started = runner.ensure(episodeId: setup.episodeId, positionMs: 0);
    await engine.segmentStarted.future;
    final stopping = runner.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect((await setup.db.transcriptMeta(setup.episodeId))?.status, 'stopping');
    engine.releaseSegment();
    await stopping;
    await started;

    expect(engine.segments, 1);
    expect(runner.isRunning(setup.episodeId), isFalse);
    final ranges = await setup.db.transcriptRanges(setup.episodeId);
    expect(ranges, isNotEmpty);
    expect((await setup.db.transcriptMeta(setup.episodeId))?.status, 'paused');

    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(engine.segments, 1);
    expect((await setup.db.transcriptMeta(setup.episodeId))?.status, 'paused');

    final resume = _SegmentEngine(holdFirst: false);
    final again = LocalTranscription(
      database: setup.db,
      decoder: _FakeDecoder(_silencePcm(45000)),
      engineFactory: () => resume,
      downloadedIds: () async => [parakeetModelId],
      modelDirectory: (_) async => '/tmp/model',
      vadPath: () async => '/tmp/vad.onnx',
    );
    await again.ensure(episodeId: setup.episodeId, positionMs: 0);
    expect(resume.offsets, isNot(contains(ranges.first.startMs)));
    expect((await setup.db.transcriptMeta(setup.episodeId))?.status, 'ready');
  });

  test('a second episode waits until the first transcription finishes', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    Future<int> save(String guid) async {
      final podcastId = (await database.saveFeed(
        FeedDraft(
          feedUrl: 'https://example.com/$guid.xml',
          title: guid,
          author: 'A',
          description: '',
          language: 'en',
          episodes: [
            EpisodeDraft(
              guid: guid,
              title: guid,
              description: '',
              audioUrl: 'https://example.com/$guid.mp3',
              durationSeconds: 20,
            ),
          ],
        ),
      )).podcastId;
      final episode = (await database.episodesForPodcast(podcastId)).single;
      await database.setDownloadPath(episode.id, '/tmp/$guid.mp3');
      return episode.id;
    }

    final firstId = await save('one');
    final secondId = await save('two');
    final hold = Completer<void>();
    final engine = _FakeEngine(hold: hold);
    final runner = LocalTranscription(
      database: database,
      decoder: _FakeDecoder(_silencePcm(20000)),
      engineFactory: () => engine,
      downloadedIds: () async => [parakeetModelId],
      modelDirectory: (_) async => '/tmp/model',
      vadPath: () async => '/tmp/vad.onnx',
    );

    final first = runner.ensure(episodeId: firstId, positionMs: 0);
    final second = runner.ensure(episodeId: secondId, positionMs: 0);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(runner.isRunning(firstId), isTrue);
    expect(runner.isRunning(secondId), isTrue);
    expect(engine.offsets, isNotEmpty);
    expect(await database.transcriptMeta(secondId), isNull);

    hold.complete();
    await first;
    await second;
    expect((await database.transcriptMeta(firstId))?.status, 'ready');
    expect((await database.transcriptMeta(secondId))?.status, 'ready');
  });

  test('an engine error becomes the transcript error state', () async {
    final setup = await _episode(language: 'en', durationSeconds: 20);
    addTearDown(setup.db.close);
    final runner = LocalTranscription(
      database: setup.db,
      decoder: _FakeDecoder(_silencePcm(20000)),
      engineFactory: () => _FakeEngine(fail: true),
      downloadedIds: () async => [parakeetModelId],
      modelDirectory: (_) async => '/tmp/model',
      vadPath: () async => '/tmp/vad.onnx',
    );
    await runner.ensure(episodeId: setup.episodeId, positionMs: 0);
    final meta = await setup.db.transcriptMeta(setup.episodeId);
    expect(meta?.status, 'error');
    expect(meta?.error, contains('decode failed'));
  });

  test('automatic uses Whisper for a language outside Parakeet', () async {
    final setup = await _episode(language: 'ja', durationSeconds: 20);
    addTearDown(setup.db.close);
    final engine = _FakeEngine();
    final runner = LocalTranscription(
      database: setup.db,
      decoder: _FakeDecoder(_silencePcm(20000)),
      engineFactory: () => engine,
      downloadedIds: () async => [parakeetModelId, whisperModelId],
      preferredModelId: () async => automaticAsrModelId,
      modelDirectory: (_) async => '/tmp/model',
      vadPath: () async => '/tmp/vad.onnx',
    );

    await runner.ensure(episodeId: setup.episodeId, positionMs: 0);

    expect(engine.offsets, isNotEmpty);
    final ranges = await setup.db.transcriptRanges(setup.episodeId);
    expect(ranges.every((range) => range.modelId == whisperModelId), isTrue);
    expect((await setup.db.transcriptMeta(setup.episodeId))?.status, 'ready');
  });

  test('suggests Whisper when Parakeet cannot cover the language', () async {
    final setup = await _episode(language: 'ja', durationSeconds: 20);
    addTearDown(setup.db.close);
    final engine = _FakeEngine();
    final runner = LocalTranscription(
      database: setup.db,
      decoder: _FakeDecoder(_silencePcm(20000)),
      engineFactory: () => engine,
      downloadedIds: () async => [parakeetModelId, whisperModelId],
      preferredModelId: () async => parakeetModelId,
      modelDirectory: (_) async => '/tmp/model',
      vadPath: () async => '/tmp/vad.onnx',
    );

    await runner.ensure(episodeId: setup.episodeId, positionMs: 0);

    expect(engine.offsets, isEmpty);
    final meta = await setup.db.transcriptMeta(setup.episodeId);
    expect(meta?.status, 'suggest-model');
    expect(meta?.error, whisperModelId);
  });

  test('keeps Parakeet ranges and fills the rest with Whisper', () async {
    final setup = await _episode(language: 'fr', durationSeconds: 45);
    addTearDown(setup.db.close);
    await setup.db.appendLocalTranscript(
      episodeId: setup.episodeId,
      cues: [
        EpisodeTranscriptCuesCompanion.insert(
          episodeId: setup.episodeId,
          startMs: 0,
          endMs: 1000,
          body: 'kept',
        ),
      ],
      startMs: 0,
      endMs: 20000,
      modelId: parakeetModelId,
    );
    final engine = _FakeEngine();
    final runner = LocalTranscription(
      database: setup.db,
      decoder: _FakeDecoder(_silencePcm(45000)),
      engineFactory: () => engine,
      downloadedIds: () async => [parakeetModelId, whisperModelId],
      preferredModelId: () async => whisperModelId,
      modelDirectory: (_) async => '/tmp/model',
      vadPath: () async => '/tmp/vad.onnx',
    );

    await runner.ensure(episodeId: setup.episodeId, positionMs: 0);

    expect(engine.offsets, [20000, 40000]);
    final cues = await setup.db.transcriptCues(setup.episodeId);
    expect(cues.first.body, 'kept');
    final ranges = await setup.db.transcriptRanges(setup.episodeId);
    expect(
      ranges.any(
        (range) =>
            range.modelId == parakeetModelId &&
            range.startMs == 0 &&
            range.endMs == 20000,
      ),
      isTrue,
    );
    expect(ranges.any((range) => range.modelId == whisperModelId), isTrue);
  });

  test('does not transcribe a feed language Parakeet cannot cover', () async {
    final setup = await _episode(language: 'ja', durationSeconds: 20);
    addTearDown(setup.db.close);
    final engine = _FakeEngine();
    final runner = LocalTranscription(
      database: setup.db,
      decoder: _FakeDecoder(_silencePcm(20000)),
      engineFactory: () => engine,
      downloadedIds: () async => [parakeetModelId],
      modelDirectory: (_) async => '/tmp/model',
      vadPath: () async => '/tmp/vad.onnx',
    );

    await runner.ensure(episodeId: setup.episodeId, positionMs: 0);

    expect(engine.offsets, isEmpty);
    expect(await setup.db.transcriptCues(setup.episodeId), isEmpty);
    final meta = await setup.db.transcriptMeta(setup.episodeId);
    expect(meta?.status, 'unsupported');
    expect(meta?.error, 'unsupported-language');
  });

  test('skips music marked by the speech mask', () async {
    final setup = await _episode(language: 'en', durationSeconds: 40);
    addTearDown(setup.db.close);
    final speech = Uint8List(40);
    for (var i = 0; i < 40; i++) {
      speech[i] = i < 20 ? 0 : 255;
    }
    await setup.db.upsertEpisodeFingerprint(
      episodeId: setup.episodeId,
      data: Uint8List(8),
      hopMicros: 125000,
      speech: speech,
    );
    final engine = _FakeEngine();
    final runner = LocalTranscription(
      database: setup.db,
      decoder: _FakeDecoder(_silencePcm(40000)),
      engineFactory: () => engine,
      downloadedIds: () async => [parakeetModelId],
      modelDirectory: (_) async => '/tmp/model',
      vadPath: () async => '/tmp/vad.onnx',
    );

    await runner.ensure(episodeId: setup.episodeId, positionMs: 0);

    expect(engine.offsets, [20000]);
    final ranges = await setup.db.transcriptRanges(setup.episodeId);
    expect(ranges.first.startMs, 0);
    expect(ranges.last.endMs, 40000);
  });

  test('cumulative VAD starts stay inside each chunk', () {
    const rate = asrSampleRate;
    const durationMs = 45000;
    var fed = 0;
    TranscriptCue? last;
    for (final chunkStart in [0, 20000, 40000]) {
      final chunkEnd = chunkStart + 20000 > durationMs
          ? durationMs
          : chunkStart + 20000;
      final chunkSamples = (chunkEnd - chunkStart) * rate ~/ 1000;
      final cue = cueFromVadSegment(
        segmentStart: fed + rate,
        segmentSamples: rate * 3,
        samplesBeforeChunk: fed,
        sampleRate: rate,
        chunkStartMs: chunkStart,
        chunkEndMs: chunkEnd,
        durationMs: durationMs,
        text: 'line $chunkStart',
      );
      expect(cue, isNotNull);
      expect(cue!.startMs, chunkStart + 1000);
      expect(cue.startMs, greaterThanOrEqualTo(chunkStart));
      expect(cue.endMs, lessThanOrEqualTo(chunkEnd));
      expect(cue.endMs, lessThanOrEqualTo(durationMs));
      last = cue;
      fed += chunkSamples;
    }
    expect(last!.endMs, lessThanOrEqualTo(durationMs));

    final resetCue = cueFromVadSegment(
      segmentStart: rate,
      segmentSamples: rate,
      samplesBeforeChunk: 20000 * rate ~/ 1000,
      sampleRate: rate,
      chunkStartMs: 20000,
      chunkEndMs: 40000,
      durationMs: durationMs,
      text: 'reset',
    );
    expect(resetCue!.startMs, 21000);
    expect(resetCue.endMs, 22000);
  });

  test('chunk byte offsets follow 16 kHz mono s16le', () {
    expect(pcmChunkByteOffset(0), 0);
    expect(pcmChunkByteOffset(20000), 20000 * asrSampleRate ~/ 1000 * 2);
    expect(pcmChunkByteOffset(1000), 32000);
  });

  test(
    'writes a sibling vtt and removes it with the transcript file',
    () async {
      final dir = await Directory.systemTemp.createTemp('podavio-vtt');
      addTearDown(() => dir.delete(recursive: true));
      final audio = File('${dir.path}/episode.mp3');
      await audio.writeAsBytes(const [0, 1, 2]);
      final setup = await _episode(
        language: 'en',
        durationSeconds: 20,
        downloadPath: audio.path,
      );
      addTearDown(setup.db.close);
      final runner = LocalTranscription(
        database: setup.db,
        decoder: _FakeDecoder(_silencePcm(20000)),
        engineFactory: _FakeEngine.new,
        downloadedIds: () async => [parakeetModelId],
        modelDirectory: (_) async => '/tmp/model',
        vadPath: () async => '/tmp/vad.onnx',
        transcriptDirectory: Directory('${dir.path}/transcripts'),
      );

      await runner.ensure(episodeId: setup.episodeId, positionMs: 0);

      final vtt = File('${dir.path}/episode.vtt');
      expect(await vtt.exists(), isTrue);
      final parsed = parseVtt(await vtt.readAsString());
      expect(parsed, isNotEmpty);
      expect(parsed.first.text, 'chunk 0');
      expect(parsed.last.endMs, lessThanOrEqualTo(20000));

      await setup.db.deleteEpisodeTranscript(setup.episodeId);
      await deleteEpisodeVtt(
        episodeId: setup.episodeId,
        downloadPath: audio.path,
        fallbackDirectory: Directory('${dir.path}/transcripts'),
      );
      expect(await vtt.exists(), isFalse);
    },
  );

  testWidgets('management stop pauses the running job and keeps it paused', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(411, 914);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final setup = await _episode(language: 'en', durationSeconds: 45);
    final engine = _SegmentEngine();
    final runner = LocalTranscription(
      database: setup.db,
      decoder: _FakeDecoder(_silencePcm(45000)),
      engineFactory: () => engine,
      downloadedIds: () async => [parakeetModelId],
      modelDirectory: (_) async => '/tmp/model',
      vadPath: () async => '/tmp/vad.onnx',
    );
    addTearDown(engine.releaseSegment);
    late final Future<void> started;
    await tester.runAsync(() async {
      started = runner.ensure(episodeId: setup.episodeId, positionMs: 0);
      for (var i = 0; i < 50 && engine.offsets.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(engine.offsets, isNotEmpty);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          databaseProvider.overrideWithValue(setup.db),
          localTranscriptionProvider.overrideWithValue(runner),
        ],
        child: const InterfaceLocale(
          locale: Locale('en'),
          child: MaterialApp(home: TranscriptionManagementPage()),
        ),
      ),
    );
    await tester.pump();
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (find.byKey(const ValueKey('stop-running-transcript')).evaluate().isNotEmpty) {
        break;
      }
    }
    expect(find.byKey(const ValueKey('stop-running-transcript')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('stop-running-transcript')));
    await tester.pump();
    await tester.runAsync(() async {
      for (var i = 0; i < 20; i++) {
        final status = (await setup.db.transcriptMeta(setup.episodeId))?.status;
        if (status == 'stopping') return;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    await tester.pump();
    expect(find.text('Stopping…'), findsWidgets);
    expect(
      (await tester.runAsync(() => setup.db.transcriptMeta(setup.episodeId)))
          ?.status,
      'stopping',
    );

    engine.releaseSegment();
    await tester.runAsync(() => started);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(engine.segments, 1);
    expect(runner.isRunning(setup.episodeId), isFalse);
    expect(
      (await tester.runAsync(() => setup.db.transcriptMeta(setup.episodeId)))
          ?.status,
      'paused',
    );
    expect(find.text('Paused'), findsWidgets);
    expect(find.text('Stopping…'), findsNothing);

    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    expect(engine.segments, 1);
    expect(
      (await tester.runAsync(() => setup.db.transcriptMeta(setup.episodeId)))
          ?.status,
      'paused',
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(setup.db.close);
  });
}
