part of '../app_database.dart';

mixin _FingerprintQueries on _$AppDatabase {
  Future<void> upsertEpisodeFingerprint({
    required int episodeId,
    required Uint8List data,
    required int hopMicros,
    Uint8List? speech,
    DateTime? createdAt,
  }) async {
    if (!await _episodeRowExists(episodeId)) return;
    await into(episodeFingerprints).insertOnConflictUpdate(
      EpisodeFingerprintsCompanion.insert(
        episodeId: Value(episodeId),
        data: data,
        hopMicros: hopMicros,
        speech: speech == null ? const Value.absent() : Value(speech),
        createdAt: createdAt ?? DateTime.now(),
      ),
    );
  }

  Future<void> setFingerprintEnvelope(int episodeId, Uint8List envelope) {
    return customStatement(
      'UPDATE episode_fingerprints SET envelope = ? WHERE episode_id = ?',
      [envelope, episodeId],
    );
  }

  /// Enveloppes déjà calculées. Une valeur absente ne relance pas le décodage.
  Future<Map<int, Uint8List>> fingerprintEnvelopes(int podcastId) async {
    final rows = await customSelect(
      'SELECT f.episode_id AS episode_id, f.envelope AS envelope '
      'FROM episode_fingerprints f '
      'INNER JOIN episodes e ON e.id = f.episode_id '
      'WHERE e.podcast_id = ? AND f.envelope IS NOT NULL',
      variables: [Variable.withInt(podcastId)],
      readsFrom: {episodeFingerprints, episodes},
    ).get();
    final found = <int, Uint8List>{};
    for (final row in rows) {
      final bytes = row.read<Uint8List?>('envelope');
      if (bytes == null || bytes.isEmpty) continue;
      found[row.read<int>('episode_id')] = bytes;
    }
    return found;
  }

  /// Enveloppes des épisodes demandés. Une liste vide ne lit rien.
  Future<Map<int, Uint8List>> fingerprintEnvelopesForEpisodes(
    Iterable<int> episodeIds,
  ) async {
    final ids = episodeIds.toSet().toList();
    if (ids.isEmpty) return const {};
    final marks = List.filled(ids.length, '?').join(', ');
    final rows = await customSelect(
      'SELECT f.episode_id AS episode_id, f.envelope AS envelope '
      'FROM episode_fingerprints f '
      'WHERE f.episode_id IN ($marks) AND f.envelope IS NOT NULL',
      variables: [for (final id in ids) Variable.withInt(id)],
      readsFrom: {episodeFingerprints},
    ).get();
    final found = <int, Uint8List>{};
    for (final row in rows) {
      final bytes = row.read<Uint8List?>('envelope');
      if (bytes == null || bytes.isEmpty) continue;
      found[row.read<int>('episode_id')] = bytes;
    }
    return found;
  }

  Future<EpisodeFingerprint?> fingerprintForEpisode(int episodeId) {
    return (select(
      episodeFingerprints,
    )..where((table) => table.episodeId.equals(episodeId))).getSingleOrNull();
  }

  /// Podcasts qui ont au moins une empreinte, pour y chercher une pub.
  Future<List<int>> podcastIdsWithFingerprints() async {
    final rows = await customSelect(
      'SELECT DISTINCT e.podcast_id AS podcast_id '
      'FROM episode_fingerprints f '
      'INNER JOIN episodes e ON e.id = f.episode_id',
      readsFrom: {episodeFingerprints, episodes},
    ).get();
    return [for (final row in rows) row.read<int>('podcast_id')];
  }

  /// Empreintes des épisodes téléchargés, sans la fiche ni les notes.
  Future<
    List<
      ({
        int episodeId,
        int? durationSeconds,
        Uint8List data,
        int hopMicros,
        Uint8List? speech,
      })
    >
  >
  fingerprintedDownloads(int podcastId) async {
    final rows = await customSelect(
      'SELECT e.id AS episode_id, e.duration_seconds AS duration_seconds, '
      'f.data AS data, f.hop_micros AS hop_micros, f.speech AS speech '
      'FROM episodes e '
      'INNER JOIN episode_fingerprints f ON f.episode_id = e.id '
      'WHERE e.podcast_id = ? '
      'AND e.download_path IS NOT NULL AND length(e.download_path) > 0',
      variables: [Variable.withInt(podcastId)],
      readsFrom: {episodes, episodeFingerprints},
    ).get();
    return [
      for (final row in rows)
        (
          episodeId: row.read<int>('episode_id'),
          durationSeconds: row.read<int?>('duration_seconds'),
          data: row.read<Uint8List>('data'),
          hopMicros: row.read<int>('hop_micros'),
          speech: row.read<Uint8List?>('speech'),
        ),
    ];
  }

  /// Téléchargements dont l’empreinte, la parole ou le spectrogramme
  /// manque, ou dont la dernière analyse a échoué ou a été coupée.
  ///
  /// Ne charge pas les blobs : le bouton d’analyse s’en sert pour
  /// enfiler les épisodes avant le rapprochement des gabarits.
  Future<List<int>> episodesNeedingAnalysis(int podcastId) async {
    final rows = await customSelect(
      'SELECT e.id AS id '
      'FROM episodes e '
      'LEFT JOIN episode_fingerprints f ON f.episode_id = e.id '
      'LEFT JOIN episode_log_mels m ON m.episode_id = e.id '
      'WHERE e.podcast_id = ? '
      'AND e.download_path IS NOT NULL AND length(trim(e.download_path)) > 0 '
      'AND ('
      'f.episode_id IS NULL '
      'OR f.speech IS NULL '
      'OR m.episode_id IS NULL '
      'OR length(f.data) < 32 OR length(f.data) % 4 != 0 '
      "OR substr(f.data, 1, 4) = X'4F6C6166' "
      "OR f.status = 'failed' OR f.status = 'running'"
      ') '
      'ORDER BY e.published_at, e.id',
      variables: [Variable.withInt(podcastId)],
      readsFrom: {episodes, episodeFingerprints, episodeLogMels},
    ).get();
    return [for (final row in rows) row.read<int>('id')];
  }

  /// Épisodes téléchargés qui n’ont jamais été empreintés.
  ///
  /// Une ligne `running` ou `failed` n’est pas reprise au démarrage :
  /// l’analyse précédente n’est pas terminée, ou elle a déjà échoué.
  Future<List<({int id, int podcastId})>> downloadedEpisodesMissingFingerprint({
    int? podcastId,
  }) async {
    final rows = await customSelect(
      'SELECT e.id AS id, e.podcast_id AS podcast_id '
      'FROM episodes e '
      'LEFT JOIN episode_fingerprints f ON f.episode_id = e.id '
      'WHERE e.download_path IS NOT NULL AND length(e.download_path) > 0 '
      'AND f.episode_id IS NULL'
      '${podcastId == null ? '' : ' AND e.podcast_id = ?'}',
      variables: [if (podcastId != null) Variable.withInt(podcastId)],
      readsFrom: {episodes, episodeFingerprints},
    ).get();
    return [
      for (final row in rows)
        (id: row.read<int>('id'), podcastId: row.read<int>('podcast_id')),
    ];
  }

  /// Épisodes téléchargés du podcast, du plus récent au plus ancien,
  /// avec l’état d’empreinte déjà écrit.
  Future<
    List<
      ({
        int episodeId,
        String title,
        String? fingerprintStatus,
        bool chromaprint,
      })
    >
  >
  episodeAnalysisFacts(int podcastId) async {
    final rows = await customSelect(
      'SELECT e.id AS id, e.title AS title, f.status AS status, '
      'CASE WHEN f.data IS NOT NULL '
      'AND length(f.data) >= 32 AND length(f.data) % 4 = 0 '
      "AND NOT (substr(f.data, 1, 4) = X'4F6C6166') "
      'THEN 1 ELSE 0 END AS chromaprint '
      'FROM episodes e '
      'LEFT JOIN episode_fingerprints f ON f.episode_id = e.id '
      'WHERE e.podcast_id = ? '
      'AND e.download_path IS NOT NULL AND length(trim(e.download_path)) > 0 '
      'ORDER BY e.published_at DESC, e.id DESC',
      variables: [Variable.withInt(podcastId)],
      readsFrom: {episodes, episodeFingerprints},
    ).get();
    return [
      for (final row in rows)
        (
          episodeId: row.read<int>('id'),
          title: row.read<String>('title'),
          fingerprintStatus: row.read<String?>('status'),
          chromaprint: row.read<int>('chromaprint') == 1,
        ),
    ];
  }

  Future<String?> fingerprintStatus(int episodeId) async {
    final rows = await customSelect(
      'SELECT status FROM episode_fingerprints WHERE episode_id = ?',
      variables: [Variable.withInt(episodeId)],
      readsFrom: {episodeFingerprints},
    ).get();
    if (rows.isEmpty) return null;
    return rows.single.read<String>('status');
  }

  /// `null` tant qu’aucune empreinte n’est écrite pour l’épisode.
  Stream<String?> watchFingerprintStatus(int episodeId) {
    return customSelect(
      'SELECT status FROM episode_fingerprints WHERE episode_id = ?',
      variables: [Variable.withInt(episodeId)],
      readsFrom: {episodeFingerprints},
    ).watch().map((rows) {
      if (rows.isEmpty) return null;
      return rows.single.read<String>('status');
    });
  }

  /// Pose `running` sans effacer une empreinte déjà bonne.
  Future<void> markFingerprintRunning(int episodeId) async {
    if (!await _episodeRowExists(episodeId)) return;
    final existing = await fingerprintForEpisode(episodeId);
    if (existing == null) {
      await upsertEpisodeFingerprint(
        episodeId: episodeId,
        data: Uint8List(0),
        hopMicros: 0,
        speech: Uint8List(0),
      );
    }
    await _setFingerprintStatus(episodeId, 'running');
  }

  Future<void> markFingerprintDone(int episodeId) {
    return _setFingerprintStatus(episodeId, 'done');
  }

  /// Échec ou analyse interrompue. Une empreinte déjà `done` est gardée.
  Future<void> markFingerprintFailed(int episodeId) async {
    if (!await _episodeRowExists(episodeId)) return;
    final status = await fingerprintStatus(episodeId);
    if (status == 'done') return;
    if (status == null) {
      await upsertEpisodeFingerprint(
        episodeId: episodeId,
        data: Uint8List(0),
        hopMicros: 0,
        speech: Uint8List(0),
      );
    }
    await _setFingerprintStatus(episodeId, 'failed');
  }

  /// Le `status` est hors schéma : un `customStatement` ne réveille pas les
  /// écrans qui le suivent. `customUpdate` le fait.
  Future<void> _setFingerprintStatus(int episodeId, String status) async {
    await customUpdate(
      'UPDATE episode_fingerprints SET status = ? WHERE episode_id = ?',
      variables: [Variable.withString(status), Variable.withInt(episodeId)],
      updates: {episodeFingerprints},
    );
  }

  /// Au démarrage : une analyse tuée en cours ne repart pas toute seule.
  Future<void> failInterruptedFingerprints() async {
    await customUpdate(
      "UPDATE episode_fingerprints SET status = 'failed' WHERE status = 'running'",
      updates: {episodeFingerprints},
    );
  }

  Future<Uint8List?> envelopeForEpisode(int episodeId) async {
    final row = await customSelect(
      'SELECT envelope FROM episode_fingerprints WHERE episode_id = ?',
      variables: [Variable.withInt(episodeId)],
      readsFrom: {episodeFingerprints},
    ).getSingleOrNull();
    final bytes = row?.read<Uint8List?>('envelope');
    return bytes == null || bytes.isEmpty ? null : bytes;
  }

  Future<void> setTemplateLogMel(int id, Uint8List logMel) {
    return (update(segmentTemplates)..where((row) => row.id.equals(id))).write(
      SegmentTemplatesCompanion(logMel: Value(logMel)),
    );
  }

  Future<void> upsertEpisodeLogMel({
    required int episodeId,
    required Uint8List data,
    int hopMs = logMelHopMs,
    DateTime? createdAt,
  }) async {
    if (!await _episodeRowExists(episodeId)) return;
    await into(episodeLogMels).insertOnConflictUpdate(
      EpisodeLogMelsCompanion.insert(
        episodeId: Value(episodeId),
        data: data,
        hopMs: hopMs,
        createdAt: createdAt ?? DateTime.now(),
      ),
    );
  }

  Future<bool> _episodeRowExists(int id) async {
    final row =
        await (selectOnly(episodes)
              ..addColumns([episodes.id])
              ..where(episodes.id.equals(id)))
            .getSingleOrNull();
    return row != null;
  }

  Future<EpisodeLogMel?> logMelForEpisode(int episodeId) {
    return (select(
      episodeLogMels,
    )..where((row) => row.episodeId.equals(episodeId))).getSingleOrNull();
  }

  /// Spectrogrammes des téléchargements, du plus récent au plus ancien.
  ///
  /// [limit] évite de charger tout le podcast : la comparaison n’en
  /// garde qu’une douzaine.
  Future<List<({int episodeId, int podcastId, int durationMs, Uint8List data})>>
  logMelForPodcast(int podcastId, {int? limit}) async {
    final rows = await customSelect(
      'SELECT m.episode_id AS episode_id, '
      'e.duration_seconds AS duration_seconds, m.data AS data '
      'FROM episode_log_mels m '
      'INNER JOIN episodes e ON e.id = m.episode_id '
      'WHERE e.podcast_id = ? '
      'AND e.download_path IS NOT NULL AND length(e.download_path) > 0 '
      'ORDER BY m.episode_id DESC'
      '${limit == null ? '' : ' LIMIT ?'}',
      variables: [
        Variable.withInt(podcastId),
        if (limit != null) Variable.withInt(limit),
      ],
      readsFrom: {episodeLogMels, episodes},
    ).get();
    return [
      for (final row in rows)
        (
          episodeId: row.read<int>('episode_id'),
          podcastId: podcastId,
          durationMs: (row.read<int?>('duration_seconds') ?? 0) * 1000,
          data: row.read<Uint8List>('data'),
        ),
    ];
  }
}
