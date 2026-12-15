import 'dart:async';

import '../data/app_database.dart';
import 'playback_order.dart';
import 'playback_source.dart';

enum QueueStepKind { none, seekStart, remote, play }

/// Pas à appliquer par le lecteur. La classe ne lance pas la lecture.
class QueueStep {
  const QueueStep.none()
    : kind = QueueStepKind.none,
      remoteAction = null,
      entry = null;

  const QueueStep.seekStart()
    : kind = QueueStepKind.seekStart,
      remoteAction = null,
      entry = null;

  const QueueStep.remote(this.remoteAction)
    : kind = QueueStepKind.remote,
      entry = null;

  QueueStep.play(this.entry) : kind = QueueStepKind.play, remoteAction = null;

  final QueueStepKind kind;
  final String? remoteAction;
  final EpisodeEntry? entry;
}

/// Épisode précédent ou suivant dans la liste d’origine.
class QueueCursor {
  Future<QueueStep> previous({
    required bool remote,
    required bool advancing,
    required bool hasEpisode,
    required Duration position,
    required PlaybackSource source,
    required int? episodeId,
    required PlayNext? playNext,
    required AppDatabase database,
    required bool Function() isDisposed,
    required bool Function() isMounted,
  }) async {
    if (remote) {
      if (position.inMilliseconds > 3000) return const QueueStep.seekStart();
      return const QueueStep.remote('previous');
    }
    if (advancing || isDisposed() || !hasEpisode) return const QueueStep.none();
    if (episodeId == null) return const QueueStep.none();
    final earlier = await relative(
      delta: -1,
      source: source,
      episodeId: episodeId,
      playNext: playNext,
      database: database,
      isDisposed: isDisposed,
    );
    if (isDisposed() || !isMounted()) return const QueueStep.none();
    if (earlier == null) return const QueueStep.seekStart();
    return QueueStep.play(earlier);
  }

  Future<QueueStep> next({
    required bool remote,
    required bool advancing,
    required PlaybackSource source,
    required int? episodeId,
    required PlayNext? playNext,
    required AppDatabase database,
    required bool Function() isDisposed,
  }) async {
    if (remote) return const QueueStep.remote('next');
    if (advancing || isDisposed()) return const QueueStep.none();
    final following = await relative(
      delta: 1,
      source: source,
      episodeId: episodeId,
      playNext: playNext,
      database: database,
      isDisposed: isDisposed,
    );
    if (following == null || isDisposed()) return const QueueStep.none();
    return QueueStep.play(following);
  }

  /// Vrai s’il existe un épisode suivant dans la liste affichée.
  Stream<bool> watchHasNext({
    required PlaybackSource source,
    required int? episodeId,
    required PlayNext? playNext,
    required AppDatabase database,
  }) {
    return source.watch(database).asyncMap((_) async {
      final following = await relative(
        delta: 1,
        source: source,
        episodeId: episodeId,
        playNext: playNext,
        database: database,
        isDisposed: () => false,
      );
      return following != null;
    });
  }

  /// Voisin dans la liste affichée. `1` = suivant, `-1` = précédent.
  ///
  /// Hors de la file de lecture, le suivant retombe sur le premier épisode
  /// affiché. La liste s’arrête à son dernier épisode : pas de repli vers
  /// le reste du podcast.
  Future<EpisodeEntry?> relative({
    required int delta,
    required PlaybackSource source,
    required int? episodeId,
    required PlayNext? playNext,
    required AppDatabase database,
    required bool Function() isDisposed,
  }) async {
    final items = await _displayed(
      source: source,
      playNext: playNext,
      database: database,
      isDisposed: isDisposed,
    );
    if (isDisposed()) return null;
    return _pick(items, delta, episodeId, source.isQueue);
  }

  Future<List<EpisodeEntry>> _displayed({
    required PlaybackSource source,
    required PlayNext? playNext,
    required AppDatabase database,
    required bool Function() isDisposed,
  }) async {
    final items = await source.watch(database).first;
    if (isDisposed() || playNext == null || playNext.episodeIds.isEmpty) {
      return items;
    }
    final inserted = <EpisodeEntry>[];
    for (final id in playNext.episodeIds) {
      if (isDisposed()) return items;
      final known = items.where((entry) => entry.episode.id == id).firstOrNull;
      if (known != null) {
        inserted.add(known);
        continue;
      }
      final loaded = await database.getEpisode(id);
      if (loaded != null) inserted.add(loaded);
    }
    return orderedPlayback(
      items: items,
      idOf: (entry) => entry.episode.id,
      playNext: playNext,
      inserted: inserted,
    );
  }

  EpisodeEntry? _pick(
    List<EpisodeEntry> items,
    int delta,
    int? episodeId,
    bool queueFallback,
  ) {
    if (items.isEmpty) return null;
    if (episodeId == null) {
      return delta > 0 && queueFallback ? items.first : null;
    }
    final index = items.indexWhere((entry) => entry.episode.id == episodeId);
    if (index < 0) {
      return delta > 0 && queueFallback ? items.first : null;
    }
    final target = index + delta;
    if (target < 0 || target >= items.length) return null;
    return items[target];
  }
}
