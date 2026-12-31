import 'dart:typed_data';

import 'asr_models.dart';
import 'speech_music.dart';

/// Plage déjà transcrite, éventuellement produite par un modèle donné.
class CoveredRange {
  const CoveredRange({
    required this.startMs,
    required this.endMs,
    this.modelId,
    this.source = 'local',
  });

  final int startMs;
  final int endMs;
  final String? modelId;
  final String source;
}

/// Morceau encore à transcrire.
class TranscriptChunk {
  const TranscriptChunk(this.startMs, this.endMs);

  final int startMs;
  final int endMs;
}

/// Fusionne les plages qui se chevauchent ou se touchent, sans mélanger
/// deux producteurs distincts.
List<CoveredRange> mergeCoveredRanges(Iterable<CoveredRange> input) {
  final ranges =
      [
        for (final range in input)
          if (range.endMs > range.startMs) range,
      ]..sort((a, b) {
        final byStart = a.startMs.compareTo(b.startMs);
        if (byStart != 0) return byStart;
        return a.endMs.compareTo(b.endMs);
      });
  if (ranges.isEmpty) return const [];
  final out = <CoveredRange>[ranges.first];
  for (var i = 1; i < ranges.length; i++) {
    final prev = out.last;
    final current = ranges[i];
    final sameProducer =
        prev.modelId == current.modelId && prev.source == current.source;
    if (sameProducer && current.startMs <= prev.endMs) {
      out[out.length - 1] = CoveredRange(
        startMs: prev.startMs,
        endMs: current.endMs > prev.endMs ? current.endMs : prev.endMs,
        modelId: prev.modelId,
        source: prev.source,
      );
    } else {
      out.add(current);
    }
  }
  return out;
}

/// Durée déjà couverte, toutes sources confondues, sans double compte.
int coveredDurationMs({
  required int durationMs,
  required List<CoveredRange> covered,
}) {
  if (durationMs <= 0) return 0;
  var uncovered = 0;
  for (final gap in uncoveredGaps(durationMs: durationMs, covered: covered)) {
    uncovered += gap.endMs - gap.startMs;
  }
  final done = durationMs - uncovered;
  if (done < 0) return 0;
  if (done > durationMs) return durationMs;
  return done;
}

/// Trous non couverts entre 0 et [durationMs], toutes sources confondues.
List<TranscriptChunk> uncoveredGaps({
  required int durationMs,
  required List<CoveredRange> covered,
}) {
  if (durationMs <= 0) return const [];
  final spans = [
    for (final range in covered)
      if (range.endMs > range.startMs)
        TranscriptChunk(
          range.startMs.clamp(0, durationMs),
          range.endMs.clamp(0, durationMs),
        ),
  ]..sort((a, b) => a.startMs.compareTo(b.startMs));
  final merged = <TranscriptChunk>[];
  for (final span in spans) {
    if (span.endMs <= span.startMs) continue;
    if (merged.isEmpty || span.startMs > merged.last.endMs) {
      merged.add(span);
    } else if (span.endMs > merged.last.endMs) {
      merged[merged.length - 1] = TranscriptChunk(
        merged.last.startMs,
        span.endMs,
      );
    }
  }
  final gaps = <TranscriptChunk>[];
  var cursor = 0;
  for (final span in merged) {
    if (span.startMs > cursor) {
      gaps.add(TranscriptChunk(cursor, span.startMs));
    }
    if (span.endMs > cursor) cursor = span.endMs;
  }
  if (cursor < durationMs) {
    gaps.add(TranscriptChunk(cursor, durationMs));
  }
  return gaps;
}

/// Découpe les trous, saute la musique connue, puis ordonne :
/// position courante, suite vers l’avant, puis le début.
List<TranscriptChunk> scheduleTranscriptGaps({
  required int durationMs,
  required int positionMs,
  required List<CoveredRange> covered,
  Uint8List? speech,
  int chunkMs = transcriptChunkMs,
  double minSpeech = 0.28,
}) {
  if (durationMs <= 0 || chunkMs <= 0) return const [];
  final chunks = <TranscriptChunk>[];
  for (final gap in uncoveredGaps(durationMs: durationMs, covered: covered)) {
    var start = gap.startMs;
    while (start < gap.endMs) {
      final end = start + chunkMs < gap.endMs ? start + chunkMs : gap.endMs;
      final chunk = TranscriptChunk(start, end);
      if (!_mostlyMusic(speech, chunk, minSpeech: minSpeech)) {
        chunks.add(chunk);
      }
      start = end;
    }
  }
  final pos = positionMs.clamp(0, durationMs);
  final ahead = <TranscriptChunk>[];
  final behind = <TranscriptChunk>[];
  for (final chunk in chunks) {
    if (chunk.endMs > pos) {
      ahead.add(chunk);
    } else {
      behind.add(chunk);
    }
  }
  ahead.sort((a, b) => a.startMs.compareTo(b.startMs));
  behind.sort((a, b) => a.startMs.compareTo(b.startMs));
  return [...ahead, ...behind];
}

/// Fin de la plage déjà transcrite autour de la position, sinon la plus avancée.
int transcribedUntilMs({
  required List<CoveredRange> covered,
  required int positionMs,
}) {
  final merged = mergeCoveredRanges(covered);
  for (final range in merged) {
    if (range.endMs > positionMs && range.startMs <= positionMs + 20000) {
      return range.endMs;
    }
  }
  var end = 0;
  for (final range in merged) {
    if (range.endMs > end) end = range.endMs;
  }
  return end;
}

/// Plages musicales d’un trou : à marquer couvertes sans relancer le modèle.
List<TranscriptChunk> nonspeechChunks({
  required int durationMs,
  required List<CoveredRange> covered,
  required Uint8List speech,
  int chunkMs = transcriptChunkMs,
  double minSpeech = 0.28,
}) {
  final skipped = <TranscriptChunk>[];
  for (final gap in uncoveredGaps(durationMs: durationMs, covered: covered)) {
    var start = gap.startMs;
    while (start < gap.endMs) {
      final end = start + chunkMs < gap.endMs ? start + chunkMs : gap.endMs;
      final chunk = TranscriptChunk(start, end);
      if (_mostlyMusic(speech, chunk, minSpeech: minSpeech)) {
        skipped.add(chunk);
      }
      start = end;
    }
  }
  return skipped;
}

bool _mostlyMusic(
  Uint8List? speech,
  TranscriptChunk chunk, {
  double minSpeech = 0.28,
}) {
  final ratio = speechRatioIn(speech, chunk.startMs, chunk.endMs);
  if (ratio == null) return false;
  return ratio < minSpeech;
}
