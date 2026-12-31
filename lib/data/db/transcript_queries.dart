part of '../app_database.dart';

mixin _TranscriptQueries on _$AppDatabase {
  Stream<List<EpisodeTranscriptCue>> watchTranscriptCues(int episodeId) {
    final query = select(episodeTranscriptCues)
      ..where((row) => row.episodeId.equals(episodeId))
      ..orderBy([
        (row) => OrderingTerm.asc(row.startMs),
        (row) => OrderingTerm.asc(row.sortIndex),
      ]);
    return query.watch();
  }

  Future<List<EpisodeTranscriptCue>> transcriptCues(int episodeId) {
    return (select(episodeTranscriptCues)
          ..where((row) => row.episodeId.equals(episodeId))
          ..orderBy([
            (row) => OrderingTerm.asc(row.startMs),
            (row) => OrderingTerm.asc(row.sortIndex),
          ]))
        .get();
  }

  Stream<List<EpisodeTranscriptRange>> watchTranscriptRanges(int episodeId) {
    final query = select(episodeTranscriptRanges)
      ..where((row) => row.episodeId.equals(episodeId))
      ..orderBy([(row) => OrderingTerm.asc(row.startMs)]);
    return query.watch();
  }

  Future<List<EpisodeTranscriptRange>> transcriptRanges(int episodeId) {
    return (select(episodeTranscriptRanges)
          ..where((row) => row.episodeId.equals(episodeId))
          ..orderBy([(row) => OrderingTerm.asc(row.startMs)]))
        .get();
  }

  Stream<EpisodeTranscript?> watchTranscriptMeta(int episodeId) {
    return (select(
      episodeTranscripts,
    )..where((row) => row.episodeId.equals(episodeId))).watchSingleOrNull();
  }

  Future<EpisodeTranscript?> transcriptMeta(int episodeId) {
    return (select(
      episodeTranscripts,
    )..where((row) => row.episodeId.equals(episodeId))).getSingleOrNull();
  }

  Future<void> upsertTranscriptMeta({
    required int episodeId,
    required String source,
    required String status,
    String? language,
    String? modelId,
    int progressPermille = 0,
    String? error,
  }) {
    return into(episodeTranscripts).insertOnConflictUpdate(
      EpisodeTranscriptsCompanion.insert(
        episodeId: Value(episodeId),
        source: source,
        status: status,
        language: Value(language),
        modelId: Value(modelId),
        progressPermille: Value(progressPermille),
        error: Value(error),
        updatedAt: DateTime.now(),
      ),
    );
  }

  Future<void> replaceFeedTranscript({
    required int episodeId,
    required List<EpisodeTranscriptCuesCompanion> cues,
    required int durationMs,
    String? language,
  }) {
    return transaction(() async {
      await (delete(
        episodeTranscriptCues,
      )..where((row) => row.episodeId.equals(episodeId))).go();
      await (delete(
        episodeTranscriptRanges,
      )..where((row) => row.episodeId.equals(episodeId))).go();
      if (cues.isNotEmpty) {
        await batch(
          (statement) => statement.insertAll(episodeTranscriptCues, cues),
        );
      }
      if (durationMs > 0) {
        await into(episodeTranscriptRanges).insert(
          EpisodeTranscriptRangesCompanion.insert(
            episodeId: episodeId,
            startMs: 0,
            endMs: durationMs,
            source: 'feed',
          ),
        );
      }
      await upsertTranscriptMeta(
        episodeId: episodeId,
        source: 'feed',
        status: 'ready',
        language: language,
        progressPermille: 1000,
      );
      await (update(episodes)..where((table) => table.id.equals(episodeId)))
          .write(const EpisodesCompanion(transcriptFetched: Value(true)));
    });
  }

  /// Ajoute des lignes et fusionne la plage couverte. N’efface rien.
  Future<void> appendLocalTranscript({
    required int episodeId,
    required List<EpisodeTranscriptCuesCompanion> cues,
    required int startMs,
    required int endMs,
    required String modelId,
  }) {
    return transaction(() async {
      if (cues.isNotEmpty) {
        await batch(
          (statement) => statement.insertAll(episodeTranscriptCues, cues),
        );
      }
      await into(episodeTranscriptRanges).insert(
        EpisodeTranscriptRangesCompanion.insert(
          episodeId: episodeId,
          startMs: startMs,
          endMs: endMs,
          source: 'local',
          modelId: Value(modelId),
        ),
      );
      await _mergeStoredRanges(episodeId);
    });
  }

  Future<void> markTranscriptFetched(int episodeId) {
    return (update(episodes)..where((table) => table.id.equals(episodeId)))
        .write(const EpisodesCompanion(transcriptFetched: Value(true)));
  }

  /// Les cues locales produites avant la correction des horodatages VAD
  /// sont fausses. Les transcriptions du flux restent.
  Future<void> discardDriftedLocalTranscripts() async {
    final tables = await customSelect(
      "SELECT 1 FROM sqlite_master WHERE type = 'table' "
      "AND name = 'episode_transcripts'",
    ).get();
    if (tables.isEmpty) return;
    final local = await (select(
      episodeTranscripts,
    )..where((row) => row.source.equals('local'))).get();
    for (final row in local) {
      await (delete(
        episodeTranscriptCues,
      )..where((cue) => cue.episodeId.equals(row.episodeId))).go();
      await (delete(episodeTranscriptRanges)..where(
            (range) =>
                range.episodeId.equals(row.episodeId) &
                range.source.equals('local'),
          ))
          .go();
      await (update(
        episodeTranscripts,
      )..where((meta) => meta.episodeId.equals(row.episodeId))).write(
        const EpisodeTranscriptsCompanion(
          status: Value('idle'),
          progressPermille: Value(0),
          error: Value(null),
        ),
      );
    }
  }

  Stream<List<EpisodeTranscript>> watchLocalTranscripts() {
    final query = select(episodeTranscripts)
      ..where((row) => row.source.equals('local'))
      ..orderBy([(row) => OrderingTerm.desc(row.updatedAt)]);
    return query.watch();
  }

  Future<List<EpisodeTranscript>> localTranscripts() {
    final query = select(episodeTranscripts)
      ..where((row) => row.source.equals('local'))
      ..orderBy([(row) => OrderingTerm.desc(row.updatedAt)]);
    return query.get();
  }

  Future<void> deleteAllLocalTranscripts() async {
    final rows = await (select(
      episodeTranscripts,
    )..where((row) => row.source.equals('local'))).get();
    for (final row in rows) {
      await deleteEpisodeTranscript(row.episodeId);
    }
  }

  Future<void> deleteEpisodeTranscript(int episodeId) {
    return transaction(() async {
      await (delete(
        episodeTranscriptCues,
      )..where((row) => row.episodeId.equals(episodeId))).go();
      await (delete(
        episodeTranscriptRanges,
      )..where((row) => row.episodeId.equals(episodeId))).go();
      await (delete(
        episodeTranscripts,
      )..where((row) => row.episodeId.equals(episodeId))).go();
      await (update(episodes)..where((table) => table.id.equals(episodeId)))
          .write(const EpisodesCompanion(transcriptFetched: Value(false)));
    });
  }

  Future<void> _mergeStoredRanges(int episodeId) async {
    final rows = await transcriptRanges(episodeId);
    final merged = mergeCoveredRanges([
      for (final row in rows)
        CoveredRange(
          startMs: row.startMs,
          endMs: row.endMs,
          modelId: row.modelId,
          source: row.source,
        ),
    ]);
    await (delete(
      episodeTranscriptRanges,
    )..where((row) => row.episodeId.equals(episodeId))).go();
    if (merged.isEmpty) return;
    await batch((statement) {
      statement.insertAll(episodeTranscriptRanges, [
        for (final range in merged)
          EpisodeTranscriptRangesCompanion.insert(
            episodeId: episodeId,
            startMs: range.startMs,
            endMs: range.endMs,
            source: range.source,
            modelId: Value(range.modelId),
          ),
      ]);
    });
  }
}
