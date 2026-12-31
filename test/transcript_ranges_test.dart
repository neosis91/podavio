import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/asr_engine.dart';
import 'package:podavio/data/asr_models.dart';
import 'package:podavio/data/local_transcription.dart';
import 'package:podavio/data/transcript_parser.dart';
import 'package:podavio/data/transcript_ranges.dart';

void main() {
  test('progressive chunks last 20 seconds', () {
    expect(transcriptChunkMs, 20000);
  });

  test('merges overlapping and adjacent ranges from the same producer', () {
    final merged = mergeCoveredRanges(const [
      CoveredRange(startMs: 0, endMs: 20000, modelId: 'a', source: 'local'),
      CoveredRange(startMs: 20000, endMs: 35000, modelId: 'a', source: 'local'),
      CoveredRange(startMs: 34000, endMs: 40000, modelId: 'a', source: 'local'),
    ]);
    expect(merged, hasLength(1));
    expect(merged.single.startMs, 0);
    expect(merged.single.endMs, 40000);
  });

  test('keeps ranges from two models separate while covering the timeline', () {
    final merged = mergeCoveredRanges(const [
      CoveredRange(startMs: 0, endMs: 20000, modelId: 'a', source: 'local'),
      CoveredRange(startMs: 10000, endMs: 30000, modelId: 'b', source: 'local'),
    ]);
    expect(merged, hasLength(2));
    final gaps = uncoveredGaps(durationMs: 40000, covered: merged);
    expect(gaps, hasLength(1));
    expect(gaps.single.startMs, 30000);
    expect(gaps.single.endMs, 40000);
  });

  test('schedules the current position, then ahead, then earlier gaps', () {
    final chunks = scheduleTranscriptGaps(
      durationMs: 90000,
      positionMs: 45000,
      covered: const [CoveredRange(startMs: 20000, endMs: 40000, modelId: 'a')],
    );
    expect(chunks.map((chunk) => chunk.startMs).toList(), [
      40000,
      60000,
      80000,
      0,
    ]);
    expect(
      chunks.every((chunk) => chunk.endMs - chunk.startMs <= 20000),
      isTrue,
    );
    expect(chunks.first.endMs, 60000);
  });

  test('skips chunks the speech mask marks as music', () {
    final speech = Uint8List(90);
    for (var i = 0; i < 90; i++) {
      speech[i] = i < 20 ? 0 : 255;
    }
    final chunks = scheduleTranscriptGaps(
      durationMs: 90000,
      positionMs: 0,
      covered: const [],
      speech: speech,
    );
    expect(chunks.first.startMs, 20000);
    final skipped = nonspeechChunks(
      durationMs: 90000,
      covered: const [],
      speech: speech,
    );
    expect(skipped, isNotEmpty);
    expect(skipped.first.startMs, 0);
    expect(skipped.first.endMs, 20000);
  });

  test('Parakeet and Whisper cover their languages', () {
    expect(asrCatalog, hasLength(2));
    expect(asrModelById(parakeetModelId)!.license, 'CC-BY-4.0');
    expect(asrModelById(whisperModelId)!.license, 'MIT');
    expect(asrModelById(parakeetModelId)!.coversLanguage('fr-FR'), isTrue);
    expect(asrModelById(parakeetModelId)!.coversLanguage('ja'), isFalse);
    expect(asrModelById(whisperModelId)!.coversLanguage('ja'), isTrue);
    expect(asrModelById(whisperModelId)!.coversLanguage('fr-FR'), isTrue);
    expect(localTranscriptionSupportsLanguage('ja'), isTrue);
    expect(localTranscriptionSupportsLanguage(null), isTrue);
    expect(
      pickAsrModelId(
        language: 'ja',
        downloadedIds: [parakeetModelId, whisperModelId],
        preferredId: parakeetModelId,
      ),
      isNull,
    );
    expect(
      suggestedAsrModelId(
        language: 'ja',
        preferredId: parakeetModelId,
        downloadedIds: [parakeetModelId, whisperModelId],
      ),
      whisperModelId,
    );
    expect(normalizeAsrModelId(null), automaticAsrModelId);
    expect(normalizeAsrModelId(parakeetModelId), parakeetModelId);
  });

  test('feed language fr-FR maps to the Whisper code fr', () {
    expect(languageCode('fr-FR'), 'fr');
    expect(languageCode('FR'), 'fr');
  });

  test('nearby speech pieces merge without crossing the Whisper window', () {
    final a = SpeechPiece(start: 0, samples: Float32List(16000));
    final b = SpeechPiece(start: 16800, samples: Float32List(16000));
    final merged = mergeSpeechPieces([a, b], 16000);
    expect(merged, hasLength(1));
    expect(merged.single.samples.length, 32800);
    final far = SpeechPiece(start: 40000, samples: Float32List(1600));
    expect(mergeSpeechPieces([a, far], 16000), hasLength(2));
  });

  test('chunk watchdog stays finite', () {
    expect(chunkWatchdog(20000), const Duration(seconds: 160));
    expect(chunkWatchdog(1000).inSeconds, 60);
  });

  test('automatic model follows the episode language', () {
    AsrChoice auto(String? language, List<String> downloaded) {
      return resolveAsrChoice(
        language: language,
        preferredId: automaticAsrModelId,
        downloadedIds: downloaded,
      );
    }

    final both = [parakeetModelId, whisperModelId];
    expect(auto('fr', both).modelId, parakeetModelId);
    expect(auto('fr', both).downloadId, isNull);
    expect(auto('ja', both).modelId, whisperModelId);
    expect(auto(null, both).modelId, whisperModelId);
    expect(auto('fr', [whisperModelId]).modelId, whisperModelId);
    expect(auto('fr', [whisperModelId]).downloadId, parakeetModelId);
    expect(auto('ja', [parakeetModelId]).modelId, isNull);
    expect(auto(null, [parakeetModelId]).modelId, parakeetModelId);
    expect(auto(null, [parakeetModelId]).downloadId, whisperModelId);
    expect(auto('fr', [parakeetModelId]).modelId, parakeetModelId);
    expect(auto('ja', [whisperModelId]).modelId, whisperModelId);
    expect(
      resolveAsrChoice(
        language: 'ja',
        preferredId: parakeetModelId,
        downloadedIds: both,
      ).switchId,
      whisperModelId,
    );
    expect(
      resolveAsrChoice(
        language: 'ja',
        preferredId: whisperModelId,
        downloadedIds: both,
      ).modelId,
      whisperModelId,
    );
    expect(
      suggestedAsrModelId(
        language: 'ja',
        preferredId: automaticAsrModelId,
        downloadedIds: both,
      ),
      isNull,
    );
  });

  test('drops repeated Whisper lines and collapses a repeated sentence', () {
    expect(
      collapseRepeatedTranscript('Thank you. Thank you. Thank you.'),
      'Thank you.',
    );
    final kept = dropRepeatedTranscriptCues(const [
      TranscriptCue(startMs: 0, endMs: 1000, text: 'Hello there'),
      TranscriptCue(startMs: 1000, endMs: 2000, text: 'Hello there'),
      TranscriptCue(startMs: 2000, endMs: 3000, text: 'Next line'),
    ]);
    expect(kept.map((cue) => cue.text), ['Hello there', 'Next line']);
  });
}
