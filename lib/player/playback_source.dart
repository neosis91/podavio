import '../data/app_database.dart';
import '../data/providers.dart';

/// Liste d’où la lecture a été lancée. Le lecteur enchaîne dans cet ordre.
class PlaybackSource {
  const PlaybackSource(this.query);

  final EpisodeQuery query;

  static const queue = PlaybackSource(
    EpisodeQuery(queuedOnly: true, paginated: false),
  );

  /// Épisodes d’un podcast.
  ///
  /// [oldestFirst] met le plus ancien en tête : il reste en précédent, et
  /// le plus récent passe dans À suivre. La page du podcast demande cet
  /// ordre. Sans lui, le plus récent est en tête.
  factory PlaybackSource.podcast(int podcastId, {bool oldestFirst = false}) {
    return PlaybackSource(
      EpisodeQuery(
        podcastId: podcastId,
        paginated: false,
        oldestFirst: oldestFirst,
      ),
    );
  }

  factory PlaybackSource.fromQuery(EpisodeQuery query) {
    return PlaybackSource(
      EpisodeQuery(
        unreadOnly: query.unreadOnly,
        favoritesOnly: query.favoritesOnly,
        downloadsOnly: query.downloadsOnly,
        cacheOnly: query.cacheOnly,
        queuedOnly: query.queuedOnly,
        historyOnly: query.historyOnly,
        inProgressOnly: query.inProgressOnly,
        podcastId: query.podcastId,
        playlistId: query.playlistId,
        search: query.search,
        paginated: false,
        oldestFirst: query.oldestFirst,
      ),
    );
  }

  /// File de lecture (playlist par défaut).
  bool get isQueue => query.queuedOnly && query.playlistId == null;

  bool get canEditOrder => isQueue || query.playlistId != null;

  Stream<List<EpisodeEntry>> watch(AppDatabase database) {
    return database.watchEpisodeWindow(
      unreadOnly: query.unreadOnly,
      favoritesOnly: query.favoritesOnly,
      downloadsOnly: query.downloadsOnly,
      cacheOnly: query.cacheOnly,
      queuedOnly: query.queuedOnly,
      historyOnly: query.historyOnly,
      inProgressOnly: query.inProgressOnly,
      podcastId: query.podcastId,
      playlistId: query.playlistId,
      search: query.search,
      oldestFirst: query.oldestFirst,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is PlaybackSource && other.query == query;
  }

  @override
  int get hashCode => query.hashCode;
}

/// Liste suivie quand une lecture part d’un dossier Android Auto.
///
/// [parentId] vaut `queue`, `unread`, `downloads`, `podcast:<id>`, ou la
/// racine. Un podcast reprend l’ordre de sa page.
PlaybackSource autoPlaybackSource({
  required String parentId,
  required int fallbackPodcastId,
  required bool oldestFirst,
}) {
  switch (parentId) {
    case 'queue':
      return PlaybackSource.queue;
    case 'unread':
      return const PlaybackSource(
        EpisodeQuery(unreadOnly: true, paginated: false),
      );
    case 'downloads':
      return const PlaybackSource(
        EpisodeQuery(downloadsOnly: true, paginated: false),
      );
    default:
      const prefix = 'podcast:';
      if (parentId.startsWith(prefix)) {
        final id = int.tryParse(parentId.substring(prefix.length));
        if (id != null) {
          return PlaybackSource.podcast(id, oldestFirst: oldestFirst);
        }
      }
      return PlaybackSource.podcast(
        fallbackPodcastId,
        oldestFirst: oldestFirst,
      );
  }
}
