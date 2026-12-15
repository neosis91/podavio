import 'package:flutter/foundation.dart';

/// Épisodes à jouer juste après [afterEpisodeId], avant la suite naturelle.
///
/// [afterEpisodeId] nul : les placer en tête. Sert aux listes qu’on ne
/// réordonne pas en base (podcast, filtre, recherche).
class PlayNext {
  const PlayNext({required this.afterEpisodeId, required this.episodeIds});

  final int? afterEpisodeId;
  final List<int> episodeIds;

  /// Le dernier choisi passe immédiatement après l’ancre.
  PlayNext add(int episodeId) {
    return PlayNext(
      afterEpisodeId: afterEpisodeId,
      episodeIds: [
        episodeId,
        for (final id in episodeIds)
          if (id != episodeId) id,
      ],
    );
  }

  @override
  bool operator ==(Object other) {
    return other is PlayNext &&
        other.afterEpisodeId == afterEpisodeId &&
        listEquals(other.episodeIds, episodeIds);
  }

  @override
  int get hashCode => Object.hash(afterEpisodeId, Object.hashAll(episodeIds));
}

/// Préférence « liste du podcast inversée », lue par la page et le lecteur.
String podcastListReversedKey(int podcastId) => 'podcastListReversed.$podcastId';

/// Liste suivie par le lecteur : [items], avec [playNext] inséré après l’ancre.
///
/// Un épisode déjà présent quitte son ancienne place pour ne pas apparaître
/// deux fois.
List<T> orderedPlayback<T>({
  required List<T> items,
  required int Function(T item) idOf,
  required PlayNext? playNext,
  required List<T> inserted,
}) {
  if (playNext == null || playNext.episodeIds.isEmpty) return items;
  final byId = <int, T>{
    for (final item in items) idOf(item): item,
    for (final item in inserted) idOf(item): item,
  };
  final extras = <T>[
    for (final id in playNext.episodeIds)
      if (byId[id] != null) byId[id] as T,
  ];
  if (extras.isEmpty) return items;
  final extraIds = extras.map(idOf).toSet();
  final rest = <T>[
    for (final item in items)
      if (!extraIds.contains(idOf(item))) item,
  ];
  final anchor = playNext.afterEpisodeId;
  if (anchor == null) return [...extras, ...rest];
  final index = rest.indexWhere((item) => idOf(item) == anchor);
  if (index < 0) return [...extras, ...rest];
  return [
    ...rest.sublist(0, index + 1),
    ...extras,
    ...rest.sublist(index + 1),
  ];
}
