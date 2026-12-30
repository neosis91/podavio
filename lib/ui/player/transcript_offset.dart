import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/providers.dart';
import '../../data/transcript_sync.dart';

/// Décalage d’affichage de la transcription, mémorisé par épisode.
final transcriptOffsetProvider =
    NotifierProvider.family<TranscriptOffset, int, int>(TranscriptOffset.new);

class TranscriptOffset extends Notifier<int> {
  TranscriptOffset(this.episodeId);

  final int episodeId;

  String get _key => 'transcriptOffset.$episodeId';

  @override
  int build() {
    return ref.watch(sharedPreferencesProvider).getInt(_key) ?? 0;
  }

  Future<void> nudge(int steps) =>
      setMs(state + steps * transcriptOffsetStepMs);

  Future<void> setMs(int offsetMs) async {
    state = offsetMs;
    await ref.read(sharedPreferencesProvider).setInt(_key, offsetMs);
  }
}
