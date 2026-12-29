import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'asr_models.dart';
import 'transcript_parser.dart';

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
  });

  Future<void> close();
}

/// Reconnaissance sherpa-onnx, hors isolate UI.
class SherpaAsrEngine implements AsrEngine {
  sherpa.OfflineRecognizer? _recognizer;
  sherpa.VoiceActivityDetector? _vad;
  var _ready = false;

  @override
  Future<void> open({
    required AsrModelSpec model,
    required String modelDir,
    required String vadPath,
    required String? language,
    required int threads,
  }) async {
    await close();
    await sherpa.initBindingsAsync();
    final nThreads = threads.clamp(1, 4);
    final providers = <String>[if (Platform.isAndroid) 'nnapi', 'cpu'];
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
  }) async {
    final recognizer = _recognizer;
    final vad = _vad;
    if (!_ready || recognizer == null || vad == null) {
      return const [];
    }
    final cues = <TranscriptCue>[];
    final window = 512;
    var cursor = 0;
    while (cursor + window <= samples.length) {
      vad.acceptWaveform(
        Float32List.sublistView(samples, cursor, cursor + window),
      );
      _drain(vad, recognizer, sampleRate, offsetMs, cues);
      cursor += window;
    }
    if (cursor < samples.length) {
      vad.acceptWaveform(Float32List.sublistView(samples, cursor));
    }
    vad.flush();
    _drain(vad, recognizer, sampleRate, offsetMs, cues);
    if (cues.isEmpty && samples.length > sampleRate ~/ 2) {
      final text = _decode(recognizer, samples, sampleRate);
      if (text.isNotEmpty) {
        cues.add(
          TranscriptCue(
            startMs: offsetMs,
            endMs: offsetMs + (samples.length * 1000 / sampleRate).round(),
            text: text,
          ),
        );
      }
    }
    return cues;
  }

  @override
  Future<void> close() async {
    _vad?.free();
    _recognizer?.free();
    _vad = null;
    _recognizer = null;
    _ready = false;
  }

  void _drain(
    sherpa.VoiceActivityDetector vad,
    sherpa.OfflineRecognizer recognizer,
    int sampleRate,
    int offsetMs,
    List<TranscriptCue> cues,
  ) {
    while (!vad.isEmpty()) {
      final segment = vad.front();
      final text = _decode(recognizer, segment.samples, sampleRate);
      final startMs = offsetMs + (segment.start * 1000 / sampleRate).round();
      final endMs =
          startMs + (segment.samples.length * 1000 / sampleRate).round();
      if (text.isNotEmpty) {
        cues.add(TranscriptCue(startMs: startMs, endMs: endMs, text: text));
      }
      vad.pop();
    }
  }

  String _decode(
    sherpa.OfflineRecognizer recognizer,
    Float32List samples,
    int sampleRate,
  ) {
    final stream = recognizer.createStream();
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
        model: sherpa.OfflineModelConfig(
          whisper: sherpa.OfflineWhisperModelConfig(
            encoder: path('$prefix-encoder.int8.onnx'),
            decoder: path('$prefix-decoder.int8.onnx'),
            language: languageCode(language),
            task: 'transcribe',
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
