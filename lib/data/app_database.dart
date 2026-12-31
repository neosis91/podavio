import 'dart:async';

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

import '../core/search.dart';
import 'feed_text.dart';
import '../sync/sync_hooks.dart';
import 'download_policy.dart';
import 'listening_activity.dart';
import 'models.dart';
import 'segment_match.dart';
import 'skip_segments.dart';
import 'transcript_feed.dart';
import 'transcript_ranges.dart';

part 'app_database.g.dart';
part 'db/chapter_queries.dart';
part 'db/episode_queries.dart';
part 'db/fingerprint_queries.dart';
part 'db/playlist_queries.dart';
part 'db/podcast_queries.dart';
part 'db/skip_segment_queries.dart';
part 'db/stats_queries.dart';
part 'db/transcript_queries.dart';

class Podcasts extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get feedUrl => text().unique()();
  TextColumn get title => text()();

  /// [title] plié par [foldForSearch], pour la recherche SQL.
  TextColumn get titleFold => text().withDefault(const Constant(''))();
  TextColumn get author => text().withDefault(const Constant(''))();
  TextColumn get description => text().withDefault(const Constant(''))();
  TextColumn get imageUrl => text().nullable()();
  TextColumn get imagePath => text().nullable()();
  TextColumn get link => text().nullable()();
  DateTimeColumn get subscribedAt => dateTime()();
  DateTimeColumn get refreshedAt => dateTime().nullable()();
  BoolColumn get preferred => boolean().withDefault(const Constant(false))();
  BoolColumn get autoDownload => boolean().withDefault(const Constant(false))();

  /// Plafond d’épisodes de ce podcast. `null` = illimité. Défaut : 1.
  IntColumn get autoDownloadLimit =>
      integer().nullable().withDefault(const Constant(1))();
  BoolColumn get keepUpdated => boolean().withDefault(const Constant(true))();

  /// Prévient quand un épisode paraît. Coupé au départ, comme AntennaPod.
  BoolColumn get episodeNotification =>
      boolean().withDefault(const Constant(false))();

  /// false = aperçu (Explorer) : épisodes utilisables, hors bibliothèque.
  BoolColumn get subscribed => boolean().withDefault(const Constant(true))();

  /// Vitesse de lecture propre au podcast ; `null` = défaut global des réglages.
  RealColumn get playbackSpeed => real().nullable()();

  /// Secondes ignorées au début de chaque épisode (0 = désactivé).
  IntColumn get skipIntroSeconds => integer().withDefault(const Constant(0))();

  /// Secondes ignorées à la fin de chaque épisode (0 = désactivé).
  IntColumn get skipOutroSeconds => integer().withDefault(const Constant(0))();

  /// Identifiant HTTP Basic du flux. `null` = pas d’authentification.
  TextColumn get authUsername => text().nullable()();

  /// Mot de passe HTTP Basic du flux. `null` = pas d’authentification.
  TextColumn get authPassword => text().nullable()();

  /// Personnes du flux (`podcast:person`), JSON.
  TextColumn get personsJson => text().withDefault(const Constant('[]'))();

  /// Liens de financement (`podcast:funding`), JSON.
  TextColumn get fundingJson => text().withDefault(const Constant('[]'))();

  /// Genres du flux (`itunes:category`, `podcast:category`). `null` : pas encore lus.
  TextColumn get categoriesJson => text().nullable()();

  /// Saute pubs et jingles détectés dans les épisodes téléchargés.
  BoolColumn get autoSkipAds => boolean().withDefault(const Constant(false))();

  /// JSON : noms de [SkipSegmentKind] sautés quand [autoSkipAds] est actif.
  TextColumn get autoSkipKinds => text().withDefault(const Constant('[]'))();

  /// Langue du flux (`<language>`), pour la transcription locale.
  TextColumn get language => text().nullable()();
}

@TableIndex(name: 'episodes_podcast_id', columns: {#podcastId})
@TableIndex(name: 'episodes_published_at', columns: {#publishedAt})
@TableIndex(name: 'episodes_played', columns: {#played})
@TableIndex(name: 'episodes_queue_index', columns: {#queueIndex})
@TableIndex(name: 'episodes_last_played_at', columns: {#lastPlayedAt})
@TableIndex(name: 'episodes_favorite', columns: {#favorite})
@TableIndex(name: 'episodes_download_path', columns: {#downloadPath})
class Episodes extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get podcastId =>
      integer().references(Podcasts, #id, onDelete: KeyAction.cascade)();
  TextColumn get guid => text()();
  TextColumn get title => text()();

  /// [title] plié par [foldForSearch], pour la recherche SQL.
  TextColumn get titleFold => text().withDefault(const Constant(''))();
  TextColumn get description => text().withDefault(const Constant(''))();
  TextColumn get audioUrl => text()();
  TextColumn get mimeType => text().nullable()();
  IntColumn get durationSeconds => integer().nullable()();
  DateTimeColumn get publishedAt => dateTime().nullable()();
  TextColumn get imageUrl => text().nullable()();
  TextColumn get imagePath => text().nullable()();
  IntColumn get positionMs => integer().withDefault(const Constant(0))();
  BoolColumn get played => boolean().withDefault(const Constant(false))();
  BoolColumn get favorite => boolean().withDefault(const Constant(false))();
  TextColumn get downloadPath => text().nullable()();

  /// Fichier gardé pendant une lecture en streaming. Distinct d’un téléchargement.
  TextColumn get cachePath => text().nullable()();
  IntColumn get queueIndex => integer().nullable()();
  DateTimeColumn get lastPlayedAt => dateTime().nullable()();
  DateTimeColumn get downloadedAt => dateTime().nullable()();
  TextColumn get chaptersUrl => text().nullable()();
  BoolColumn get chaptersFetched =>
      boolean().withDefault(const Constant(false))();

  /// Pistes `<podcast:transcript>` du flux, JSON.
  TextColumn get transcriptsJson => text().nullable()();
  BoolColumn get transcriptFetched =>
      boolean().withDefault(const Constant(false))();

  @override
  List<Set<Column<Object>>> get uniqueKeys => [
    {podcastId, guid},
  ];
}

/// Métadonnées de transcription d’un épisode.
class EpisodeTranscripts extends Table {
  IntColumn get episodeId =>
      integer().references(Episodes, #id, onDelete: KeyAction.cascade)();
  TextColumn get source => text()();
  TextColumn get status => text()();
  TextColumn get language => text().nullable()();
  TextColumn get modelId => text().nullable()();
  IntColumn get progressPermille => integer().withDefault(const Constant(0))();
  TextColumn get error => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {episodeId};
}

@TableIndex(name: 'episode_transcript_cues_episode_id', columns: {#episodeId})
class EpisodeTranscriptCues extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get episodeId =>
      integer().references(Episodes, #id, onDelete: KeyAction.cascade)();
  IntColumn get startMs => integer()();
  IntColumn get endMs => integer()();
  TextColumn get body => text()();
  IntColumn get sortIndex => integer().withDefault(const Constant(0))();
  BoolColumn get timed => boolean().withDefault(const Constant(true))();
}

@TableIndex(name: 'episode_transcript_ranges_episode_id', columns: {#episodeId})
class EpisodeTranscriptRanges extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get episodeId =>
      integer().references(Episodes, #id, onDelete: KeyAction.cascade)();
  IntColumn get startMs => integer()();
  IntColumn get endMs => integer()();
  TextColumn get source => text()();
  TextColumn get modelId => text().nullable()();
}

/// Chapitres Podcast Index (JSON) liés à un épisode.
class EpisodeChapters extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get episodeId =>
      integer().references(Episodes, #id, onDelete: KeyAction.cascade)();
  IntColumn get startMs => integer()();
  TextColumn get title => text().withDefault(const Constant(''))();
  TextColumn get link => text().nullable()();
  BoolColumn get toc => boolean().withDefault(const Constant(true))();
  IntColumn get sortIndex => integer().withDefault(const Constant(0))();
}

/// Position de lecture découplée de `episodes` (évite de pulser les streams listes).
class PlaybackPositions extends Table {
  IntColumn get episodeId =>
      integer().references(Episodes, #id, onDelete: KeyAction.cascade)();
  IntColumn get positionMs => integer().withDefault(const Constant(0))();

  @override
  Set<Column<Object>> get primaryKey => {episodeId};
}

/// Listes d’épisodes. Une seule est marquée par défaut : la file de lecture.
class Playlists extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();
  BoolColumn get isDefault => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime()();
}

@TableIndex(name: 'playlist_episodes_playlist_id', columns: {#playlistId})
class PlaylistEpisodes extends Table {
  IntColumn get playlistId =>
      integer().references(Playlists, #id, onDelete: KeyAction.cascade)();
  IntColumn get episodeId =>
      integer().references(Episodes, #id, onDelete: KeyAction.cascade)();
  IntColumn get position => integer()();

  @override
  Set<Column<Object>> get primaryKey => {playlistId, episodeId};
}

/// Empreinte Chromaprint d’un épisode téléchargé (uint32 little-endian).
class EpisodeFingerprints extends Table {
  IntColumn get episodeId =>
      integer().references(Episodes, #id, onDelete: KeyAction.cascade)();

  /// Valeurs uint32, little-endian. Voir [encodeFingerprint].
  BlobColumn get data => blob()();

  /// Écart entre deux valeurs, en microsecondes (~125000 pour 8/s).
  IntColumn get hopMicros => integer()();

  /// Une octet par seconde : 0 musique, 255 parole. `null` tant que
  /// l’épisode n’a pas été noté.
  BlobColumn get speech => blob().nullable()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {episodeId};
}

/// Motif répété d’un podcast, classé une fois et appliqué à ses épisodes.
@TableIndex(name: 'segment_templates_podcast_id', columns: {#podcastId})
class SegmentTemplates extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get podcastId =>
      integer().references(Podcasts, #id, onDelete: KeyAction.cascade)();
  TextColumn get kind => textEnum<SkipSegmentKind>()();
  TextColumn get label => text().nullable()();

  /// Tranche Chromaprint du motif (uint32 little-endian).
  /// Les épisodes suivants ne sont comparés qu’à ce gabarit.
  BlobColumn get fingerprint => blob()();

  /// Gabarit log-mel (float32 little-endian, 40 bandes). `null` tant
  /// que l’analyseur ne l’a pas calculé. Sons < 3 s et frontières.
  BlobColumn get logMel => blob().nullable()();
  IntColumn get durationMs => integer()();
  IntColumn get occurrences => integer().withDefault(const Constant(1))();

  /// 0–100. `null` : gabarit posé avant le score. Le saut n’en dépend pas.
  IntColumn get confidence => integer().nullable()();
  DateTimeColumn get createdAt => dateTime()();
}

/// Passage à sauter dans un épisode.
@TableIndex(name: 'skip_segments_episode_id', columns: {#episodeId})
@TableIndex(name: 'skip_segments_template_id', columns: {#templateId})
class SkipSegments extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get episodeId =>
      integer().references(Episodes, #id, onDelete: KeyAction.cascade)();
  IntColumn get startMs => integer()();
  IntColumn get endMs => integer()();
  TextColumn get kind => textEnum<SkipSegmentKind>()();
  TextColumn get source => textEnum<SkipSegmentSource>()();

  /// Nombre d’épisodes du podcast qui partagent ce passage.
  IntColumn get matches => integer().withDefault(const Constant(1))();

  /// 0–100. `null` : pas calculé (chapitre, ou passage ancien).
  /// Sert au tri. Un candidat intra-épisode bas est replié dans l’écran.
  IntColumn get confidence => integer().nullable()();
  IntColumn get templateId => integer().nullable().references(
    SegmentTemplates,
    #id,
    onDelete: KeyAction.setNull,
  )();
}

/// Passage détecté que l’utilisateur a retiré.
///
/// La ligne reste après la suppression du passage et du gabarit : une
/// analyse ultérieure ne le repose pas si la plage se recouvre à moitié.
@TableIndex(name: 'dismissed_skip_spans_episode_id', columns: {#episodeId})
class DismissedSkipSpans extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get episodeId =>
      integer().references(Episodes, #id, onDelete: KeyAction.cascade)();

  /// Gabarit au moment du retrait. Pas de clé étrangère : le gabarit
  /// peut disparaître, la trace doit rester.
  IntColumn get templateId => integer().nullable()();

  /// Type au moment du retrait. `null` sur une trace plus ancienne.
  TextColumn get kind => textEnum<SkipSegmentKind>().nullable()();
  IntColumn get startMs => integer()();
  IntColumn get endMs => integer()();
}

/// Détections à retirer une fois le plan écrit.
///
/// Les identifiants sont enregistrés dans la même transaction que le
/// plan. L’effacement suit, et un redémarrage termine ce qui reste :
/// une modification déjà passée en passage protégé n’est pas touchée.
class PendingSegmentDrops extends Table {
  IntColumn get segmentId => integer()();

  @override
  Set<Column<Object>> get primaryKey => {segmentId};
}

/// Log-mel des 180 premières secondes, pour ne pas redécoder le fichier.
class EpisodeLogMels extends Table {
  IntColumn get episodeId =>
      integer().references(Episodes, #id, onDelete: KeyAction.cascade)();

  /// Float32 little-endian, 40 bandes, hop 10 ms.
  BlobColumn get data => blob()();
  IntColumn get hopMs => integer()();
  DateTimeColumn get createdAt => dateTime()();

  @override
  Set<Column<Object>> get primaryKey => {episodeId};
}

/// Virgule de réseau apprise sur cet appareil, jamais partagée.
class LearnedNetworkStings extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text().nullable()();
  BlobColumn get logMel => blob()();
  IntColumn get durationMs => integer()();
  IntColumn get episodeCount => integer().withDefault(const Constant(1))();
  IntColumn get podcastCount => integer().withDefault(const Constant(1))();
  DateTimeColumn get createdAt => dateTime()();
}

class EpisodeEntry {
  const EpisodeEntry({required this.episode, required this.podcast});

  final Episode episode;
  final Podcast podcast;

  /// URL distante de la jaquette.
  ///
  /// Par défaut : épisode si présent, sinon podcast.
  /// Avec [preferPodcastCover] : podcast en priorité (économie réseau).
  String? imageUrl({bool preferPodcastCover = false}) {
    final episodeImage = episode.imageUrl?.trim();
    final podcastImage = podcast.imageUrl?.trim();
    final hasEpisode = episodeImage != null && episodeImage.isNotEmpty;
    final hasPodcast = podcastImage != null && podcastImage.isNotEmpty;
    if (preferPodcastCover) {
      if (hasPodcast) return podcastImage;
      return hasEpisode ? episodeImage : null;
    }
    if (hasEpisode) return episodeImage;
    return hasPodcast ? podcastImage : null;
  }

  /// Fichier local de la jaquette, s’il a déjà été téléchargé.
  String? imagePath({bool preferPodcastCover = false}) {
    final episodeImage = episode.imageUrl?.trim();
    final podcastImage = podcast.imageUrl?.trim();
    final hasEpisode = episodeImage != null && episodeImage.isNotEmpty;
    final hasPodcast = podcastImage != null && podcastImage.isNotEmpty;
    if (preferPodcastCover) {
      if (hasPodcast) return podcast.imagePath;
      return hasEpisode ? episode.imagePath : null;
    }
    if (hasEpisode) return episode.imagePath;
    return hasPodcast ? podcast.imagePath : null;
  }
}

@DriftDatabase(
  tables: [
    Podcasts,
    Episodes,
    EpisodeChapters,
    PlaybackPositions,
    Playlists,
    PlaylistEpisodes,
    EpisodeFingerprints,
    SegmentTemplates,
    SkipSegments,
    DismissedSkipSpans,
    PendingSegmentDrops,
    EpisodeLogMels,
    LearnedNetworkStings,
    EpisodeTranscripts,
    EpisodeTranscriptCues,
    EpisodeTranscriptRanges,
  ],
)
class AppDatabase extends _$AppDatabase
    with
        _FingerprintQueries,
        _SkipSegmentQueries,
        _ChapterQueries,
        _EpisodeQueries,
        _PlaylistQueries,
        _PodcastQueries,
        _StatsQueries,
        _TranscriptQueries {
  AppDatabase(super.executor);

  AppDatabase.defaults() : super(driftDatabase(name: 'podavio'));

  @override
  int get schemaVersion => 30;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onUpgrade: (migrator, from, to) async {
      if (from < 2) {
        await _addColumnIfMissing(migrator, podcasts, podcasts.preferred);
        await _addColumnIfMissing(migrator, episodes, episodes.downloadedAt);
      }
      if (from < 3) {
        await _addColumnIfMissing(migrator, podcasts, podcasts.imagePath);
        await _addColumnIfMissing(migrator, episodes, episodes.imagePath);
      }
      if (from < 4) {
        await _addColumnIfMissing(migrator, podcasts, podcasts.autoDownload);
        await _addColumnIfMissing(migrator, podcasts, podcasts.keepUpdated);
      }
      if (from < 5) {
        await _addColumnIfMissing(migrator, episodes, episodes.chaptersUrl);
        await _addColumnIfMissing(migrator, episodes, episodes.chaptersFetched);
        await _createTableIfMissing(migrator, episodeChapters);
      }
      if (from < 6) {
        // Nouveau client HTTP (User-Agent) : retenter les URLs déjà marquées.
        await customStatement(
          "UPDATE episodes SET chapters_fetched = 0 "
          "WHERE chapters_url IS NOT NULL AND length(chapters_url) > 0",
        );
      }
      if (from < 7) {
        await _addColumnIfMissing(migrator, podcasts, podcasts.subscribed);
      }
      if (from < 8) {
        await _createTableIfMissing(migrator, playbackPositions);
        await _createEpisodeIndexes();
      }
      if (from < 9) {
        await customStatement(
          "UPDATE episodes SET chapters_fetched = 0 "
          "WHERE chapters_fetched = 1 "
          "AND chapters_url IS NOT NULL AND length(chapters_url) > 0 "
          "AND id NOT IN (SELECT DISTINCT episode_id FROM episode_chapters)",
        );
      }
      if (from < 10) {
        await _addColumnIfMissing(migrator, podcasts, podcasts.playbackSpeed);
      }
      if (from < 11) {
        await _addColumnIfMissing(
          migrator,
          podcasts,
          podcasts.skipIntroSeconds,
        );
        await _addColumnIfMissing(
          migrator,
          podcasts,
          podcasts.skipOutroSeconds,
        );
      }
      if (from < 12) {
        await _addColumnIfMissing(migrator, podcasts, podcasts.authUsername);
        await _addColumnIfMissing(migrator, podcasts, podcasts.authPassword);
      }
      if (from < 13) {
        await _createTableIfMissing(migrator, playlists);
        await _createTableIfMissing(migrator, playlistEpisodes);
      }
      if (from < 14) {
        await _addColumnIfMissing(
          migrator,
          podcasts,
          podcasts.episodeNotification,
        );
      }
      if (from < 15) {
        await _addColumnIfMissing(migrator, podcasts, podcasts.personsJson);
        await _addColumnIfMissing(migrator, podcasts, podcasts.fundingJson);
      }
      if (from < 16) {
        await _addColumnIfMissing(migrator, podcasts, podcasts.categoriesJson);
      }
      if (from < 17) {
        await _addColumnIfMissing(migrator, episodes, episodes.cachePath);
      }
      if (from < 18) {
        await _addColumnIfMissing(migrator, podcasts, podcasts.titleFold);
        await _addColumnIfMissing(migrator, episodes, episodes.titleFold);
        await _backfillTitleFolds();
      }
      if (from < 19) {
        await _addColumnIfMissing(
          migrator,
          podcasts,
          podcasts.autoDownloadLimit,
        );
      }
      if (from < 20) {
        await _createTableIfMissing(migrator, episodeFingerprints);
        await _createTableIfMissing(migrator, segmentTemplates);
        await _createTableIfMissing(migrator, skipSegments);
        await _addColumnIfMissing(migrator, podcasts, podcasts.autoSkipAds);
        await _addColumnIfMissing(migrator, podcasts, podcasts.autoSkipKinds);
      }
      if (from < 21) {
        await _createTableIfMissing(migrator, episodeLogMels);
        await _createTableIfMissing(migrator, learnedNetworkStings);
      }
      if (from < 22) {
        await _addColumnIfMissing(
          migrator,
          episodeFingerprints,
          episodeFingerprints.speech,
        );
        await _addColumnIfMissing(
          migrator,
          segmentTemplates,
          segmentTemplates.confidence,
        );
        await _addColumnIfMissing(
          migrator,
          skipSegments,
          skipSegments.confidence,
        );
      }
      if (from < 23) await _ensureFingerprintStatus();
      if (from < 24) await _ensureFingerprintEnvelope();
      if (from < 25) await _dropSkipReview();
      if (from < 26) {
        await _createTableIfMissing(migrator, dismissedSkipSpans);
      }
      if (from < 27) {
        await _createTableIfMissing(migrator, pendingSegmentDrops);
      }
      if (from < 28) {
        await _addColumnIfMissing(
          migrator,
          dismissedSkipSpans,
          dismissedSkipSpans.kind,
        );
        await _ensureSegmentAnnotations();
        await _reclassEditedNetworkStings();
        await customStatement(
          'UPDATE dismissed_skip_spans SET kind = ('
          'SELECT t.kind FROM segment_templates t '
          'WHERE t.id = dismissed_skip_spans.template_id) '
          'WHERE kind IS NULL AND template_id IS NOT NULL',
        );
      }
      if (from < 29) {
        await _addColumnIfMissing(migrator, podcasts, podcasts.language);
        await _addColumnIfMissing(migrator, episodes, episodes.transcriptsJson);
        await _addColumnIfMissing(
          migrator,
          episodes,
          episodes.transcriptFetched,
        );
        await _createTableIfMissing(migrator, episodeTranscripts);
        await _createTableIfMissing(migrator, episodeTranscriptCues);
        await _createTableIfMissing(migrator, episodeTranscriptRanges);
      }
      if (from < 30) {
        await discardDriftedLocalTranscripts();
      }
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
      await _ensureFingerprintStatus();
      await _ensureFingerprintEnvelope();
      await _dropFingerprintOlaf();
      await _ensureSegmentAnnotations();
      // Idempotent : v8 a pu être appliqué avant l’ajout des indexes.
      await _createEpisodeIndexes();
      await _ensureDefaultPlaylist();
      await finishPendingSegmentDrops();
    },
  );

  /// Certaines versions ont déclaré des colonnes avant de monter
  /// [schemaVersion]. Le fichier les a déjà, avec un `user_version` plus ancien.
  /// On saute la colonne pour que ces bases, et leurs sauvegardes, s’ouvrent.
  Future<void> _addColumnIfMissing(
    Migrator migrator,
    TableInfo<Table, dynamic> table,
    GeneratedColumn<Object> column,
  ) async {
    final rows = await customSelect(
      'PRAGMA table_info("${table.actualTableName}")',
    ).get();
    if (rows.any((row) => row.read<String>('name') == column.name)) return;
    await migrator.addColumn(table, column);
  }

  /// Même garde que [_addColumnIfMissing], pour une table.
  Future<void> _createTableIfMissing(
    Migrator migrator,
    TableInfo<Table, dynamic> table,
  ) async {
    final rows = await customSelect(
      "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
      variables: [Variable.withString(table.actualTableName)],
    ).get();
    if (rows.isNotEmpty) return;
    await migrator.createTable(table);
  }

  /// La file de lecture existe toujours, et ne se supprime pas.
  Future<void> _ensureDefaultPlaylist() async {
    final existing = await (select(
      playlists,
    )..where((table) => table.isDefault.equals(true))).get();
    if (existing.isNotEmpty) return;
    await into(playlists).insert(
      PlaylistsCompanion.insert(
        name: 'Playlist',
        isDefault: const Value(true),
        createdAt: DateTime.now(),
      ),
    );
  }

  /// L’avis confirmé / ignoré ne sert plus. La colonne part, le reste reste.
  Future<void> _dropSkipReview() async {
    final rows = await customSelect('PRAGMA table_info(skip_segments)').get();
    if (rows.isEmpty) return;
    if (!rows.any((row) => row.read<String>('name') == 'confirmed')) return;
    await customStatement('ALTER TABLE skip_segments DROP COLUMN confirmed');
  }

  /// Enveloppe d’énergie (uint8, 20 ms). Hors schéma Drift, comme `status` :
  /// les épisodes déjà analysés restent `NULL` et ne sont pas recalculés.
  Future<void> _ensureFingerprintEnvelope() async {
    final rows = await customSelect('PRAGMA table_info(episode_fingerprints)')
        .get();
    if (rows.isEmpty) return;
    if (rows.any((row) => row.read<String>('name') == 'envelope')) return;
    await customStatement(
      'ALTER TABLE episode_fingerprints ADD COLUMN envelope BLOB',
    );
  }

  /// Landmarks de l’ancien détecteur Olaf, hors schéma Drift. Plus rien
  /// ne les lit : la colonne est retirée pour rendre la place.
  Future<void> _dropFingerprintOlaf() async {
    final rows = await customSelect('PRAGMA table_info(episode_fingerprints)')
        .get();
    if (!rows.any((row) => row.read<String>('name') == 'olaf')) return;
    await customStatement('ALTER TABLE episode_fingerprints DROP COLUMN olaf');
  }

  /// Une ligne `manual` qui vient d’une détection de réseau redevient
  /// `networkEdited`, pour sauter encore avec les pubs.
  ///
  /// L’indice est l’annotation : `detected_source = network` quand les
  /// bornes ont été enregistrées avant le changement de source. À défaut,
  /// une virgule ou un jingle sans gabarit et sans annotation de création
  /// manuelle : les détections de réseau n’ont pas de gabarit, un passage
  /// créé à la main en a une avec `detected_source` vide.
  Future<void> _reclassEditedNetworkStings() async {
    await customStatement(
      'UPDATE skip_segments SET source = \'networkEdited\' '
      "WHERE source = 'manual' "
      'AND id NOT IN ('
      'SELECT segment_id FROM segment_annotations '
      'WHERE detected_source IS NULL) '
      'AND ('
      'id IN ('
      'SELECT segment_id FROM segment_annotations '
      "WHERE detected_source = 'network') "
      "OR (kind IN ('jingle', 'sting') AND template_id IS NULL))",
    );
  }

  /// Bornes corrigées à la main, hors schéma Drift. Le passage peut être
  /// effacé ensuite : la ligne garde l’épisode et les deux paires de bornes.
  /// Un passage créé à la main n’a pas de bornes détectées : `NULL`.
  Future<void> _ensureSegmentAnnotations() async {
    const columns =
        'id INTEGER PRIMARY KEY AUTOINCREMENT, '
        'segment_id INTEGER NOT NULL, '
        'episode_id INTEGER NOT NULL, '
        'kind TEXT NOT NULL, '
        'detected_source TEXT, '
        'detected_start_ms INTEGER, '
        'detected_end_ms INTEGER, '
        'corrected_start_ms INTEGER NOT NULL, '
        'corrected_end_ms INTEGER NOT NULL, '
        'created_at INTEGER NOT NULL';
    await customStatement(
      'CREATE TABLE IF NOT EXISTS segment_annotations ($columns)',
    );
    final info = await customSelect('PRAGMA table_info(segment_annotations)')
        .get();
    final strict = info.any(
      (row) =>
          row.read<String>('name') == 'detected_start_ms' &&
          row.read<int>('notnull') == 1,
    );
    if (!strict) return;
    // SQLite ne sait pas retirer un NOT NULL : la table est recopiée.
    await transaction(() async {
      await customStatement('CREATE TABLE segment_annotations_new ($columns)');
      await customStatement(
        'INSERT INTO segment_annotations_new SELECT * FROM segment_annotations',
      );
      await customStatement('DROP TABLE segment_annotations');
      await customStatement(
        'ALTER TABLE segment_annotations_new RENAME TO segment_annotations',
      );
    });
  }

  /// `running` pendant le calcul, `failed` après délai ou arrêt,
  /// `done` quand l’empreinte est enregistrée. Colonne hors du schéma
  /// Drift : un défaut SQL, pour ne pas régénérer toute la base.
  Future<void> _ensureFingerprintStatus() async {
    final rows = await customSelect('PRAGMA table_info(episode_fingerprints)')
        .get();
    if (rows.isEmpty) return;
    if (rows.any((row) => row.read<String>('name') == 'status')) return;
    await customStatement(
      "ALTER TABLE episode_fingerprints "
      "ADD COLUMN status TEXT NOT NULL DEFAULT 'done'",
    );
  }

  /// Indexes listes / filtres (`_episodeWindow`). IF NOT EXISTS pour upgrades partiels.
  Future<void> _createEpisodeIndexes() async {
    await customStatement(
      'CREATE INDEX IF NOT EXISTS episodes_podcast_id ON episodes (podcast_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS episodes_published_at '
      'ON episodes (published_at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS episodes_played ON episodes (played)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS episodes_queue_index '
      'ON episodes (queue_index)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS episodes_last_played_at '
      'ON episodes (last_played_at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS episodes_favorite ON episodes (favorite)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS episodes_download_path '
      'ON episodes (download_path)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS episodes_podcast_published '
      'ON episodes (podcast_id, published_at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS episodes_in_progress '
      'ON episodes (last_played_at) '
      'WHERE played = 0 AND position_ms > 0',
    );
  }

  Future<void> _backfillTitleFolds() async {
    final podcastRows = await (selectOnly(
      podcasts,
    )..addColumns([podcasts.id, podcasts.title])).get();
    final episodeRows = await (selectOnly(
      episodes,
    )..addColumns([episodes.id, episodes.title])).get();
    await batch((statement) {
      for (final row in podcastRows) {
        final id = row.read(podcasts.id);
        final title = row.read(podcasts.title);
        if (id == null || title == null) continue;
        statement.update(
          podcasts,
          PodcastsCompanion(titleFold: Value(foldForSearch(title))),
          where: (table) => table.id.equals(id),
        );
      }
      for (final row in episodeRows) {
        final id = row.read(episodes.id);
        final title = row.read(episodes.title);
        if (id == null || title == null) continue;
        statement.update(
          episodes,
          EpisodesCompanion(titleFold: Value(foldForSearch(title))),
          where: (table) => table.id.equals(id),
        );
      }
    });
  }
}

extension PodcastFeedMeta on Podcast {
  List<PodcastPerson> get persons => decodePodcastPersons(personsJson);

  List<PodcastFunding> get fundingLinks => decodePodcastFunding(fundingJson);
}
