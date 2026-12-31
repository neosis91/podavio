import 'transcript_parser.dart';

/// Pas du décalage d’affichage, en millisecondes.
const transcriptOffsetStepMs = 100;

/// Instant entendu, après le décalage d’affichage.
///
/// Le décalage n’est jamais écrit dans les horodatages enregistrés.
int transcriptHeardMs(int positionMs, int offsetMs) => positionMs - offsetMs;

/// Vrai quand les horodatages peuvent désigner une ligne en cours.
bool transcriptIsSynced(List<TranscriptCue> cues) {
  final starts = <int>{
    for (final cue in cues)
      if (cue.timed) cue.startMs,
  };
  return starts.length > 1;
}

/// Index de la ligne entendue, ou -1 avant la première ligne ou dans un silence.
int transcriptActiveIndex(List<TranscriptCue> cues, int heardMs) {
  if (!transcriptIsSynced(cues) || heardMs < 0) return -1;
  final active = activeCueAt(cues, heardMs);
  if (active == null) return -1;
  for (var i = 0; i < cues.length; i++) {
    final cue = cues[i];
    if (cue.startMs == active.startMs &&
        cue.endMs == active.endMs &&
        cue.text == active.text) {
      return i;
    }
  }
  return -1;
}

String signedTranscriptOffset(int offsetMs) {
  if (offsetMs > 0) return '+$offsetMs';
  return '$offsetMs';
}
