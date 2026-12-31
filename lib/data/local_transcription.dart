import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import 'app_database.dart';
import 'asr_engine.dart';
import 'asr_models.dart';
import 'model_store.dart';
import 'pcm_decoder.dart';
import 'playback_file.dart';
import 'transcript_feed.dart';
import 'transcript_parser.dart';
import 'transcript_ranges.dart';
import 'transcript_vtt.dart';

const asrSampleRate = 16000;

/// Octet de départ d’un chunk dans un PCM 16 bits mono.
int pcmChunkByteOffset(int startMs, {int sampleRate = asrSampleRate}) {
  return (startMs * sampleRate ~/ 1000) * 2;
}

/// Transcription locale progressive d’un épisode téléchargé.
class LocalTranscription {
  LocalTranscription({
    required this.database,
    required this.decoder,
    AsrEngine Function()? engineFactory,
    Future<List<String>> Function()? downloadedIds,
    Future<String> Function(String modelId)? modelDirectory,
    Future<String> Function()? vadPath,
    Future<String> Function()? preferredModelId,
    this.transcriptDirectory,
  }) : engineFactory = engineFactory ?? SherpaAsrEngine.new,
       downloadedIds = downloadedIds ?? downloadedAsrModelIds,
       modelDirectory =
           modelDirectory ?? ((id) async => (await asrModelDirectory(id)).path),
       vadPath = vadPath ?? sileroVadPath,
       preferredModelId = preferredModelId ?? (() async => parakeetModelId);

  final AppDatabase database;
  final PcmDecoder decoder;
  final AsrEngine Function() engineFactory;
  final Future<List<String>> Function() downloadedIds;
  final Future<String> Function(String modelId) modelDirectory;
  final Future<String> Function() vadPath;
  final Future<String> Function() preferredModelId;
  final Directory? transcriptDirectory;

  final _inflight = <int, Future<void>>{};
  final _positionMs = <int, int>{};
  var _cancel = false;

  Future<void> cancel() async {
    _cancel = true;
  }

  void notePosition(int episodeId, int positionMs) {
    _positionMs[episodeId] = positionMs;
  }

  Future<void> ensure({required int episodeId, required int positionMs}) {
    _positionMs[episodeId] = positionMs;
    final inflight = _inflight[episodeId];
    if (inflight != null) return inflight;
    _cancel = false;
    final future = _run(episodeId).whenComplete(() {
      _inflight.remove(episodeId);
    });
    _inflight[episodeId] = future;
    return future;
  }

  Future<void> _run(int episodeId) async {
    final episode = await database.episodeById(episodeId);
    if (episode == null) return;
    final podcast = await database.getPodcast(episode.podcastId);
    final feedRefs = decodeFeedTranscripts(episode.transcriptsJson);
    if (feedRefs.isNotEmpty) return;

    final existing = await database.transcriptCues(episodeId);
    var ranges = [
      for (final row in await database.transcriptRanges(episodeId))
        CoveredRange(
          startMs: row.startMs,
          endMs: row.endMs,
          modelId: row.modelId,
          source: row.source,
        ),
    ];
    final durationMs = _durationMs(episode, existing);
    if (durationMs <= 0) return;

    final downloaded = await downloadedIds();
    final preferredId = normalizeAsrModelId(await preferredModelId());
    final language = podcast?.language;
    if (languageCode(language).isNotEmpty &&
        downloaded.isNotEmpty &&
        !installedAsrModelCovers(
          language: language,
          downloadedIds: downloaded,
        )) {
      await database.upsertTranscriptMeta(
        episodeId: episodeId,
        source: 'local',
        status: existing.isEmpty ? 'unsupported' : 'ready',
        language: language,
        error: existing.isEmpty ? 'unsupported-language' : null,
        progressPermille: _progress(ranges, durationMs),
      );
      return;
    }

    final download = episode.downloadPath?.trim() ?? '';
    if (download.isEmpty) {
      await database.upsertTranscriptMeta(
        episodeId: episodeId,
        source: 'local',
        status: existing.isEmpty ? 'need-download' : 'ready',
        language: podcast?.language,
        progressPermille: _progress(ranges, durationMs),
      );
      return;
    }

    final suggested = suggestedAsrModelId(
      language: language,
      preferredId: preferredId,
      downloadedIds: downloaded,
    );
    if (suggested != null) {
      await database.upsertTranscriptMeta(
        episodeId: episodeId,
        source: 'local',
        status: existing.isEmpty ? 'suggest-model' : 'ready',
        language: language,
        modelId: preferredId,
        error: existing.isEmpty ? suggested : null,
        progressPermille: _progress(ranges, durationMs),
      );
      return;
    }
    final modelId = pickAsrModelId(
      language: language,
      downloadedIds: downloaded,
      preferredId: preferredId,
    );
    if (modelId == null) {
      await database.upsertTranscriptMeta(
        episodeId: episodeId,
        source: 'local',
        status: existing.isEmpty ? 'need-model' : 'ready',
        language: language,
        progressPermille: _progress(ranges, durationMs),
      );
      return;
    }
    final model = asrModelById(modelId)!;

    final fingerprint = await database.fingerprintForEpisode(episodeId);
    final speech = fingerprint?.speech;
    var covered = mergeCoveredRanges(ranges);

    if (speech != null && speech.isNotEmpty) {
      for (final skip in nonspeechChunks(
        durationMs: durationMs,
        covered: covered,
        speech: speech,
      )) {
        await database.appendLocalTranscript(
          episodeId: episodeId,
          cues: const [],
          startMs: skip.startMs,
          endMs: skip.endMs,
          modelId: modelId,
        );
      }
      covered = mergeCoveredRanges([
        for (final row in await database.transcriptRanges(episodeId))
          CoveredRange(
            startMs: row.startMs,
            endMs: row.endMs,
            modelId: row.modelId,
            source: row.source,
          ),
      ]);
    }

    var pending = scheduleTranscriptGaps(
      durationMs: durationMs,
      positionMs: _positionMs[episodeId] ?? 0,
      covered: covered,
      speech: speech,
    );
    if (pending.isEmpty) {
      await database.upsertTranscriptMeta(
        episodeId: episodeId,
        source: 'local',
        status: 'ready',
        language: podcast?.language,
        modelId: modelId,
        progressPermille: 1000,
      );
      return;
    }

    await database.upsertTranscriptMeta(
      episodeId: episodeId,
      source: 'local',
      status: 'generating',
      language: podcast?.language,
      modelId: modelId,
      progressPermille: _progress(covered, durationMs),
    );

    final pcmPath = await _decode(download, durationMs);
    if (pcmPath == null) {
      await database.upsertTranscriptMeta(
        episodeId: episodeId,
        source: 'local',
        status: existing.isEmpty ? 'error' : 'ready',
        language: podcast?.language,
        modelId: modelId,
        error: 'decode-failed',
        progressPermille: _progress(covered, durationMs),
      );
      return;
    }

    final worker = _AsrWorker(engineFactory);
    try {
      await worker.start(
        model: model,
        modelDir: await modelDirectory(model.id),
        vadPath: await vadPath(),
        language: podcast?.language,
        threads: _threadCount(),
      );
      while (pending.isNotEmpty && !_cancel) {
        final chunk = pending.first;
        final samples = await _readChunk(pcmPath, chunk);
        final rawCues = await worker.transcribe(
          samples: samples,
          sampleRate: asrSampleRate,
          offsetMs: chunk.startMs,
          chunkEndMs: chunk.endMs,
          durationMs: durationMs,
        );
        final cues = [
          for (final cue in rawCues)
            ?clampTranscriptCue(
              cue,
              chunkStartMs: chunk.startMs,
              chunkEndMs: chunk.endMs,
              durationMs: durationMs,
            ),
        ];
        await database.appendLocalTranscript(
          episodeId: episodeId,
          cues: [
            for (var i = 0; i < cues.length; i++)
              EpisodeTranscriptCuesCompanion.insert(
                episodeId: episodeId,
                startMs: cues[i].startMs,
                endMs: cues[i].endMs,
                body: cues[i].text,
                sortIndex: Value(i),
                timed: Value(cues[i].timed),
              ),
          ],
          startMs: chunk.startMs,
          endMs: chunk.endMs,
          modelId: modelId,
        );
        if (cues.isNotEmpty) {
          await _writeVtt(episodeId, download);
        }
        covered = mergeCoveredRanges([
          for (final row in await database.transcriptRanges(episodeId))
            CoveredRange(
              startMs: row.startMs,
              endMs: row.endMs,
              modelId: row.modelId,
              source: row.source,
            ),
        ]);
        await database.upsertTranscriptMeta(
          episodeId: episodeId,
          source: 'local',
          status: 'generating',
          language: podcast?.language,
          modelId: modelId,
          progressPermille: _progress(covered, durationMs),
        );
        pending = scheduleTranscriptGaps(
          durationMs: durationMs,
          positionMs: _positionMs[episodeId] ?? 0,
          covered: covered,
          speech: speech,
        );
      }
      if (!_cancel) {
        await database.upsertTranscriptMeta(
          episodeId: episodeId,
          source: 'local',
          status: 'ready',
          language: podcast?.language,
          modelId: modelId,
          progressPermille: 1000,
        );
      }
    } catch (error, stack) {
      debugPrint('Local transcription: $error\n$stack');
      await database.upsertTranscriptMeta(
        episodeId: episodeId,
        source: 'local',
        status: 'error',
        language: podcast?.language,
        modelId: modelId,
        error: '$error',
        progressPermille: _progress(covered, durationMs),
      );
    } finally {
      await worker.stop();
      try {
        await File(pcmPath).delete();
      } catch (_) {}
    }
  }

  Future<void> _writeVtt(int episodeId, String downloadPath) async {
    final rows = await database.transcriptCues(episodeId);
    await writeLocalTranscriptVtt(
      episodeId: episodeId,
      downloadPath: downloadPath,
      fallbackDirectory: transcriptDirectory,
      cues: [
        for (final row in rows)
          TranscriptCue(
            startMs: row.startMs,
            endMs: row.endMs,
            text: row.body,
            timed: row.timed,
          ),
      ],
    );
  }

  Future<String?> _decode(String downloadPath, int durationMs) async {
    final path = downloadPath.startsWith('content:')
        ? downloadPath
        : (filesystemPlaybackPath(downloadPath) ?? downloadPath);
    final minutes = (durationMs / 60000).ceil().clamp(8, 40);
    final decoded = await decoder.decode(
      path,
      sampleRate: asrSampleRate,
      budget: Duration(minutes: minutes),
    );
    return decoded?.path;
  }

  Future<Float32List> _readChunk(String pcmPath, TranscriptChunk chunk) async {
    final file = File(pcmPath);
    final startByte = pcmChunkByteOffset(chunk.startMs);
    final endByte = pcmChunkByteOffset(chunk.endMs);
    final length = endByte - startByte;
    if (length <= 0) return Float32List(0);
    final raf = await file.open();
    try {
      await raf.setPosition(startByte);
      final bytes = await raf.read(length);
      final samples = Float32List(bytes.length ~/ 2);
      final data = ByteData.sublistView(bytes);
      for (var i = 0; i < samples.length; i++) {
        samples[i] = data.getInt16(i * 2, Endian.little) / 32768.0;
      }
      return samples;
    } finally {
      await raf.close();
    }
  }

  int _durationMs(Episode episode, List<EpisodeTranscriptCue> cues) {
    final seconds = episode.durationSeconds ?? 0;
    if (seconds > 0) return seconds * 1000;
    if (cues.isEmpty) return 0;
    return cues.map((cue) => cue.endMs).reduce((a, b) => a > b ? a : b);
  }

  int _progress(List<CoveredRange> ranges, int durationMs) {
    if (durationMs <= 0) return 0;
    var uncovered = 0;
    for (final gap in uncoveredGaps(durationMs: durationMs, covered: ranges)) {
      uncovered += gap.endMs - gap.startMs;
    }
    final done = durationMs - uncovered;
    return ((done * 1000) / durationMs).round().clamp(0, 1000);
  }

  int _threadCount() {
    final n = Platform.numberOfProcessors;
    if (n <= 2) return 1;
    return (n - 1).clamp(2, 4);
  }
}

class _AsrWorker {
  _AsrWorker(this._factory);

  final AsrEngine Function() _factory;
  Isolate? _isolate;
  SendPort? _send;
  AsrEngine? _local;

  Future<void> start({
    required AsrModelSpec model,
    required String modelDir,
    required String vadPath,
    required String? language,
    required int threads,
  }) async {
    final probe = _factory();
    if (probe is! SherpaAsrEngine) {
      _local = probe;
      await _local!.open(
        model: model,
        modelDir: modelDir,
        vadPath: vadPath,
        language: language,
        threads: threads,
      );
      return;
    }
    try {
      final ready = ReceivePort();
      _isolate = await Isolate.spawn(_isolateMain, ready.sendPort);
      _send = await ready.first as SendPort;
      ready.close();
      final reply = ReceivePort();
      _send!.send({
        'cmd': 'open',
        'reply': reply.sendPort,
        'modelId': model.id,
        'modelDir': modelDir,
        'vadPath': vadPath,
        'language': language,
        'threads': threads,
      });
      final result = await reply.first;
      reply.close();
      if (result is! Map || result['ok'] != true) {
        throw StateError('${result is Map ? result['error'] : result}');
      }
    } catch (error) {
      debugPrint('ASR isolate fallback: $error');
      await stop();
      _local = probe;
      await _local!.open(
        model: model,
        modelDir: modelDir,
        vadPath: vadPath,
        language: language,
        threads: threads,
      );
    }
  }

  Future<List<TranscriptCue>> transcribe({
    required Float32List samples,
    required int sampleRate,
    required int offsetMs,
    required int chunkEndMs,
    required int durationMs,
  }) async {
    final local = _local;
    if (local != null) {
      return local.transcribeChunk(
        samples: samples,
        sampleRate: sampleRate,
        offsetMs: offsetMs,
        chunkEndMs: chunkEndMs,
        durationMs: durationMs,
      );
    }
    final reply = ReceivePort();
    _send!.send({
      'cmd': 'transcribe',
      'reply': reply.sendPort,
      'samples': samples,
      'sampleRate': sampleRate,
      'offsetMs': offsetMs,
      'chunkEndMs': chunkEndMs,
      'durationMs': durationMs,
    });
    final result = await reply.first;
    reply.close();
    if (result is Map && result['ok'] == true) {
      return [
        for (final item in result['cues'] as List)
          TranscriptCue(
            startMs: item['startMs'] as int,
            endMs: item['endMs'] as int,
            text: item['text'] as String,
          ),
      ];
    }
    throw StateError('${result is Map ? result['error'] : result}');
  }

  Future<void> stop() async {
    final local = _local;
    if (local != null) {
      await local.close();
      _local = null;
    }
    final send = _send;
    if (send != null) {
      final reply = ReceivePort();
      send.send({'cmd': 'close', 'reply': reply.sendPort});
      await reply.first.timeout(
        const Duration(seconds: 2),
        onTimeout: () => null,
      );
      reply.close();
    }
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _send = null;
  }
}

Future<void> _isolateMain(SendPort ready) async {
  final inbox = ReceivePort();
  ready.send(inbox.sendPort);
  AsrEngine? engine;
  await for (final raw in inbox) {
    if (raw is! Map) continue;
    final reply = raw['reply'] as SendPort;
    try {
      switch (raw['cmd']) {
        case 'open':
          engine = SherpaAsrEngine();
          final model = asrModelById(raw['modelId'] as String);
          if (model == null) {
            throw StateError('unknown model');
          }
          await engine.open(
            model: model,
            modelDir: raw['modelDir'] as String,
            vadPath: raw['vadPath'] as String,
            language: raw['language'] as String?,
            threads: raw['threads'] as int,
          );
          reply.send({'ok': true});
        case 'transcribe':
          final cues = await engine!.transcribeChunk(
            samples: raw['samples'] as Float32List,
            sampleRate: raw['sampleRate'] as int,
            offsetMs: raw['offsetMs'] as int,
            chunkEndMs: raw['chunkEndMs'] as int?,
            durationMs: raw['durationMs'] as int?,
          );
          reply.send({
            'ok': true,
            'cues': [
              for (final cue in cues)
                {'startMs': cue.startMs, 'endMs': cue.endMs, 'text': cue.text},
            ],
          });
        case 'close':
          await engine?.close();
          reply.send({'ok': true});
          inbox.close();
          return;
      }
    } catch (error) {
      reply.send({'ok': false, 'error': '$error'});
    }
  }
}
