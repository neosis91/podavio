import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/app_database.dart';
import 'package:podavio/data/asr_engine.dart';
import 'package:podavio/data/asr_models.dart';
import 'package:podavio/data/local_transcription.dart';
import 'package:podavio/data/models.dart';
import 'package:podavio/data/pcm_decoder.dart';
import 'package:podavio/data/transcript_parser.dart';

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

class _FakeEngine implements AsrEngine {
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
  }) async {
    offsets.add(offsetMs);
    lengths.add(samples.length);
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
  final episode =
      (await database.watchEpisodes(podcastId: podcastId).first).single.episode;
  if (downloadPath != null) {
    await database.setDownloadPath(episode.id, downloadPath);
  }
  return (db: database, episodeId: episode.id);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
}
