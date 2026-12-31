import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'asr_models.dart';
import 'transcript_parser.dart';

/// Échantillon du segment dans le chunk courant.
///
/// sherpa-onnx compte [segmentStart] depuis la création du détecteur.
/// [samplesBeforeChunk] est le nombre d’échantillons déjà acceptés.
/// Après `reset()`, le compteur peut aussi être déjà relatif au chunk.
int vadSampleInChunk({
  required int segmentStart,
  required int samplesBeforeChunk,
  required int chunkSamples,
}) {
  final limit = chunkSamples < 0 ? 0 : chunkSamples;
  final shifted = segmentStart - samplesBeforeChunk;
  if (shifted >= 0 && shifted <= limit) return shifted;
  if (segmentStart >= 0 && segmentStart <= limit) return segmentStart;
  if (shifted > limit || segmentStart > limit) return limit;
  return segmentStart < 0 ? 0 : segmentStart;
}

/// Place un segment VAD sur la timeline de l’épisode.
///
/// Le début est `chunkStartMs` plus la position dans le chunk.
/// La fin est bornée à la fin du chunk et à la durée de l’épisode.
TranscriptCue? cueFromVadSegment({
  required int segmentStart,
  required int segmentSamples,
  required int samplesBeforeChunk,
  required int sampleRate,
  required int chunkStartMs,
  required int chunkEndMs,
  required int durationMs,
  required String text,
}) {
  if (text.isEmpty || sampleRate <= 0 || segmentSamples <= 0) return null;
  final spanMs = chunkEndMs - chunkStartMs;
  final chunkSamples = spanMs <= 0 ? 0 : (spanMs * sampleRate / 1000).round();
  final within = vadSampleInChunk(
    segmentStart: segmentStart,
    samplesBeforeChunk: samplesBeforeChunk,
    chunkSamples: chunkSamples,
  );
  return clampTranscriptCue(
    TranscriptCue(
      startMs: chunkStartMs + (within * 1000 / sampleRate).round(),
      endMs:
          chunkStartMs +
          ((within + segmentSamples) * 1000 / sampleRate).round(),
      text: text,
    ),
    chunkStartMs: chunkStartMs,
    chunkEndMs: chunkEndMs,
    durationMs: durationMs,
  );
}

/// Borne une ligne à `[chunkStartMs, chunkEndMs]` et à la durée.
TranscriptCue? clampTranscriptCue(
  TranscriptCue cue, {
  required int chunkStartMs,
  required int chunkEndMs,
  required int durationMs,
}) {
  var limit = chunkEndMs;
  if (durationMs > 0 && durationMs < limit) limit = durationMs;
  var startMs = cue.startMs;
  var endMs = cue.endMs;
  if (startMs < chunkStartMs) startMs = chunkStartMs;
  if (startMs >= limit) return null;
  if (endMs > limit) endMs = limit;
  if (endMs < startMs) endMs = startMs;
  if (cue.text.isEmpty) return null;
  return TranscriptCue(
    startMs: startMs,
    endMs: endMs,
    text: cue.text,
    timed: cue.timed,
  );
}

String _transcriptKey(String text) {
  return text.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// Réduit une phrase répétée, fréquente quand Whisper hallucine.
String collapseRepeatedTranscript(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return '';
  final parts = trimmed
      .split(RegExp(r'(?<=[.!?…])\s+'))
      .map((part) => part.trim())
      .where((part) => part.isNotEmpty)
      .toList();
  if (parts.length >= 3 &&
      parts.every(
        (part) => _transcriptKey(part) == _transcriptKey(parts.first),
      )) {
    return parts.first;
  }
  return trimmed;
}

/// Retire les lignes identiques qui se suivent.
List<TranscriptCue> dropRepeatedTranscriptCues(List<TranscriptCue> cues) {
  final out = <TranscriptCue>[];
  for (final cue in cues) {
    final text = collapseRepeatedTranscript(cue.text);
    if (text.isEmpty) continue;
    if (out.isNotEmpty &&
        _transcriptKey(out.last.text) == _transcriptKey(text)) {
      continue;
    }
    out.add(
      TranscriptCue(
        startMs: cue.startMs,
        endMs: cue.endMs,
        text: text,
        timed: cue.timed,
      ),
    );
  }
  return out;
}

class SpeechPiece {
  const SpeechPiece({required this.start, required this.samples});

  final int start;
  final Float32List samples;
}

/// Regroupe les passages de parole proches, sans dépasser la fenêtre Whisper.
List<SpeechPiece> mergeSpeechPieces(
  List<SpeechPiece> pieces,
  int sampleRate, {
  int maxGapMs = 400,
  int maxMs = 28000,
}) {
  if (pieces.isEmpty || sampleRate <= 0) return pieces;
  final maxGap = maxGapMs * sampleRate ~/ 1000;
  final maxSamples = maxMs * sampleRate ~/ 1000;
  final out = <SpeechPiece>[];
  var start = pieces.first.start;
  var samples = pieces.first.samples;
  for (var i = 1; i < pieces.length; i++) {
    final next = pieces[i];
    final gap = next.start - (start + samples.length);
    final combined = next.start + next.samples.length - start;
    if (gap <= maxGap && combined <= maxSamples && gap >= 0) {
      final merged = Float32List(combined);
      merged.setRange(0, samples.length, samples);
      merged.setRange(combined - next.samples.length, combined, next.samples);
      samples = merged;
    } else {
      out.add(SpeechPiece(start: start, samples: samples));
      start = next.start;
      samples = next.samples;
    }
  }
  out.add(SpeechPiece(start: start, samples: samples));
  return out;
}

/// Moteur local. Les tests fournissent une implémentation factice.
abstract class AsrEngine {
  Future<void> open({
    required AsrModelSpec model,
    required String modelDir,
    required String vadPath,
    required String? language,
    required int threads,
  });

  Future<List<TranscriptCue>> transcribeChunk({
    required Float32List samples,
    required int sampleRate,
    required int offsetMs,
    int? chunkEndMs,
    int? durationMs,
    bool Function()? cancelled,
  });

  Future<void> close();
}

/// Reconnaissance sherpa-onnx, hors isolate UI.
class SherpaAsrEngine implements AsrEngine {
  sherpa.OfflineRecognizer? _recognizer;
  sherpa.VoiceActivityDetector? _vad;
  var _ready = false;
  var _whisper = false;

  /// Échantillons déjà passés au détecteur avant le chunk courant.
  var _samplesBeforeChunk = 0;

  @override
  Future<void> open({
    required AsrModelSpec model,
    required String modelDir,
    required String vadPath,
    required String? language,
    required int threads,
  }) async {
    await close();
    _whisper = model.kind == AsrModelKind.whisper;
    await sherpa.initBindingsAsync();
    final nThreads = threads.clamp(1, 4);
    // Whisper reste sur le CPU : le fournisseur Android peut bloquer le premier morceau.
    final providers = <String>[
      if (Platform.isAndroid && model.kind != AsrModelKind.whisper) 'nnapi',
      'cpu',
    ];
    Object? lastError;
    for (final provider in providers) {
      try {
        _recognizer = sherpa.OfflineRecognizer(
          _config(
            model: model,
            modelDir: modelDir,
            language: language,
            threads: nThreads,
            provider: provider,
          ),
        );
        lastError = null;
        break;
      } catch (error) {
        lastError = error;
        debugPrint('ASR provider $provider: $error');
      }
    }
    if (_recognizer == null) {
      throw lastError ?? StateError('ASR recognizer failed');
    }
    _vad = sherpa.VoiceActivityDetector(
      config: sherpa.VadModelConfig(
        sileroVad: sherpa.SileroVadModelConfig(
          model: vadPath,
          minSilenceDuration: 0.25,
          minSpeechDuration: 0.25,
          maxSpeechDuration: 20,
        ),
        numThreads: 1,
        debug: false,
      ),
      bufferSizeInSeconds: 30,
    );
    _ready = true;
  }

  @override
  Future<List<TranscriptCue>> transcribeChunk({
    required Float32List samples,
    required int sampleRate,
    required int offsetMs,
    int? chunkEndMs,
    int? durationMs,
    bool Function()? cancelled,
  }) async {
    final recognizer = _recognizer;
    final vad = _vad;
    if (!_ready || recognizer == null || vad == null) {
      return const [];
    }
    final chunkEnd =
        chunkEndMs ?? offsetMs + (samples.length * 1000 / sampleRate).round();
    final episodeMs = durationMs ?? chunkEnd;
    // Le compteur de `segment.start` est cumulatif. On remet le détecteur
    // à zéro et on garde le total accepté avant ce chunk, pour retrancher
    // si le compteur continue de monter.
    vad.reset();
    final samplesBefore = _samplesBeforeChunk;
    final cues = <TranscriptCue>[];
    final speech = <SpeechPiece>[];
    final window = 512;
    var cursor = 0;
    while (cursor + window <= samples.length) {
      vad.acceptWaveform(
        Float32List.sublistView(samples, cursor, cursor + window),
      );
      _collect(vad, samplesBefore, samples.length, speech);
      cursor += window;
    }
    if (cursor < samples.length) {
      vad.acceptWaveform(Float32List.sublistView(samples, cursor));
    }
    vad.flush();
    _collect(vad, samplesBefore, samples.length, speech);
    final pieces = _whisper ? mergeSpeechPieces(speech, sampleRate) : speech;
    for (final piece in pieces) {
      // Le décodage natif ne s’interrompt pas. L’arrêt est vu avant le
      // segment suivant, après avoir rendu la main à l’isolate.
      await Future<void>.delayed(Duration.zero);
      if (cancelled?.call() ?? false) break;
      final text = _decode(recognizer, piece.samples, sampleRate);
      final cue = cueFromVadSegment(
        segmentStart: piece.start,
        segmentSamples: piece.samples.length,
        samplesBeforeChunk: 0,
        sampleRate: sampleRate,
        chunkStartMs: offsetMs,
        chunkEndMs: chunkEnd,
        durationMs: episodeMs,
        text: text,
      );
      if (cue != null) cues.add(cue);
    }
    _samplesBeforeChunk += samples.length;
    // Whisper invente souvent du texte sur un silence. Sans parole
    // détectée, on ne lui donne pas le chunk entier.
    if (!_whisper &&
        cues.isEmpty &&
        samples.length > sampleRate ~/ 2 &&
        !(cancelled?.call() ?? false)) {
      final text = _decode(recognizer, samples, sampleRate);
      final fallback = cueFromVadSegment(
        segmentStart: 0,
        segmentSamples: samples.length,
        samplesBeforeChunk: 0,
        sampleRate: sampleRate,
        chunkStartMs: offsetMs,
        chunkEndMs: chunkEnd,
        durationMs: episodeMs,
        text: text,
      );
      if (fallback != null) cues.add(fallback);
    }
    if (_whisper) return dropRepeatedTranscriptCues(cues);
    return cues;
  }

  @override
  Future<void> close() async {
    _vad?.free();
    _recognizer?.free();
    _vad = null;
    _recognizer = null;
    _ready = false;
    _whisper = false;
    _samplesBeforeChunk = 0;
  }

  void _collect(
    sherpa.VoiceActivityDetector vad,
    int samplesBeforeChunk,
    int chunkSamples,
    List<SpeechPiece> speech,
  ) {
    while (!vad.isEmpty()) {
      final segment = vad.front();
      final start = vadSampleInChunk(
        segmentStart: segment.start,
        samplesBeforeChunk: samplesBeforeChunk,
        chunkSamples: chunkSamples,
      );
      speech.add(SpeechPiece(start: start, samples: segment.samples));
      vad.pop();
    }
  }

  String _decode(
    sherpa.OfflineRecognizer recognizer,
    Float32List samples,
    int sampleRate,
  ) {
    final stream = recognizer.createStream();
    if (_whisper) {
      final seconds = sampleRate <= 0 ? 1.0 : samples.length / sampleRate;
      final cap = (seconds * 6).ceil().clamp(8, 224);
      stream.setOption(key: 'max_tokens_per_second', value: '6');
      stream.setOption(key: 'max_context_tokens', value: '$cap');
    }
    stream.acceptWaveform(samples: samples, sampleRate: sampleRate);
    recognizer.decode(stream);
    final text = recognizer.getResult(stream).text.trim();
    stream.free();
    return text;
  }

  sherpa.OfflineRecognizerConfig _config({
    required AsrModelSpec model,
    required String modelDir,
    required String? language,
    required int threads,
    required String provider,
  }) {
    String path(String name) => '$modelDir${Platform.pathSeparator}$name';
    if (model.kind == AsrModelKind.whisper) {
      final prefix = model.id.contains('tiny')
          ? 'tiny'
          : model.id.contains('base')
          ? 'base'
          : 'small';
      return sherpa.OfflineRecognizerConfig(
        decodingMethod: 'greedy_search',
        model: sherpa.OfflineModelConfig(
          whisper: sherpa.OfflineWhisperModelConfig(
            encoder: path('$prefix-encoder.int8.onnx'),
            decoder: path('$prefix-decoder.int8.onnx'),
            language: languageCode(language),
            task: 'transcribe',
            tailPaddings: 50,
          ),
          tokens: path('$prefix-tokens.txt'),
          modelType: 'whisper',
          numThreads: threads,
          debug: false,
          provider: provider,
        ),
      );
    }
    return sherpa.OfflineRecognizerConfig(
      model: sherpa.OfflineModelConfig(
        transducer: sherpa.OfflineTransducerModelConfig(
          encoder: path('encoder.int8.onnx'),
          decoder: path('decoder.int8.onnx'),
          joiner: path('joiner.int8.onnx'),
        ),
        tokens: path('tokens.txt'),
        modelType: 'nemo_transducer',
        numThreads: threads,
        debug: false,
        provider: provider,
      ),
    );
  }
}
