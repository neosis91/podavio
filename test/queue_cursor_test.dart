import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/app_database.dart';
import 'package:podavio/data/models.dart';
import 'package:podavio/data/providers.dart';
import 'package:podavio/player/playback_order.dart';
import 'package:podavio/player/playback_source.dart';
import 'package:podavio/player/queue_cursor.dart';

void main() {
  test('next stops at the end of the visible list', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final ids = await _show(database);
    await database.addToQueue(ids.middle);
    await database.addToQueue(ids.newest);

    final cursor = QueueCursor();
    final last = await cursor.relative(
      delta: 1,
      source: PlaybackSource.queue,
      episodeId: ids.newest,
      playNext: null,
      database: database,
      isDisposed: () => false,
    );
    expect(last, isNull);

    final unread = await cursor.relative(
      delta: 1,
      source: const PlaybackSource(
        EpisodeQuery(unreadOnly: true, paginated: false),
      ),
      episodeId: ids.oldest,
      playNext: null,
      database: database,
      isDisposed: () => false,
    );
    expect(unread, isNull);
  });

  test(
    'next stays on the first queued episode when the current one is outside',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final ids = await _show(database);
      await database.addToQueue(ids.middle);
      await database.addToQueue(ids.newest);

      final following = await QueueCursor().relative(
        delta: 1,
        source: PlaybackSource.queue,
        episodeId: ids.oldest,
        playNext: null,
        database: database,
        isDisposed: () => false,
      );
      expect(following?.episode.id, ids.middle);
    },
  );

  test('a podcast keeps older episodes behind and newer ones ahead', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final ids = await _show(database);
    final source = PlaybackSource.podcast(ids.podcastId, oldestFirst: true);
    final cursor = QueueCursor();
    final earlier = await cursor.relative(
      delta: -1,
      source: source,
      episodeId: ids.middle,
      playNext: null,
      database: database,
      isDisposed: () => false,
    );
    expect(earlier?.episode.id, ids.oldest);
    final following = await cursor.relative(
      delta: 1,
      source: source,
      episodeId: ids.middle,
      playNext: null,
      database: database,
      isDisposed: () => false,
    );
    expect(following?.episode.id, ids.newest);
  });

  test('a podcast plays toward the episode below it on the page', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final ids = await _show(database);
    final following = await QueueCursor().relative(
      delta: 1,
      source: PlaybackSource.podcast(ids.podcastId),
      episodeId: ids.newest,
      playNext: null,
      database: database,
      isDisposed: () => false,
    );
    expect(following?.episode.id, ids.middle);
  });

  test('play next is what the following button plays', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final ids = await _show(database);
    final following = await QueueCursor().relative(
      delta: 1,
      source: PlaybackSource.podcast(ids.podcastId),
      episodeId: ids.newest,
      playNext: PlayNext(afterEpisodeId: ids.newest, episodeIds: [ids.oldest]),
      database: database,
      isDisposed: () => false,
    );
    expect(following?.episode.id, ids.oldest);

    final after = await QueueCursor().relative(
      delta: 1,
      source: PlaybackSource.podcast(ids.podcastId),
      episodeId: ids.oldest,
      playNext: PlayNext(afterEpisodeId: ids.newest, episodeIds: [ids.oldest]),
      database: database,
      isDisposed: () => false,
    );
    expect(after?.episode.id, ids.middle);
  });

  test('previous at the top restarts instead of leaving the list', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final ids = await _show(database);
    await database.addToQueue(ids.newest);
    final earlier = await QueueCursor().relative(
      delta: -1,
      source: PlaybackSource.queue,
      episodeId: ids.newest,
      playNext: null,
      database: database,
      isDisposed: () => false,
    );
    expect(earlier, isNull);
  });
}

class _Ids {
  const _Ids({
    required this.podcastId,
    required this.oldest,
    required this.middle,
    required this.newest,
  });

  final int podcastId;
  final int oldest;
  final int middle;
  final int newest;
}

Future<_Ids> _show(AppDatabase database) async {
  final podcastId = (await database.saveFeed(
    FeedDraft(
      feedUrl: 'https://example.com/feed.xml',
      title: 'Essai',
      author: 'Auteur',
      description: '',
      episodes: [
        EpisodeDraft(
          guid: 'old',
          title: 'Ancien',
          description: '',
          audioUrl: 'https://example.com/old.mp3',
          publishedAt: DateTime.utc(2024, 1, 1),
        ),
        EpisodeDraft(
          guid: 'middle',
          title: 'Milieu',
          description: '',
          audioUrl: 'https://example.com/middle.mp3',
          publishedAt: DateTime.utc(2024, 6, 1),
        ),
        EpisodeDraft(
          guid: 'new',
          title: 'Récent',
          description: '',
          audioUrl: 'https://example.com/new.mp3',
          publishedAt: DateTime.utc(2025, 1, 1),
        ),
        EpisodeDraft(
          guid: 'played',
          title: 'Déjà lu',
          description: '',
          audioUrl: 'https://example.com/played.mp3',
          publishedAt: DateTime.utc(2025, 6, 1),
        ),
      ],
    ),
  )).podcastId;
  final episodes = await database.watchEpisodes(podcastId: podcastId).first;
  final byTitle = {
    for (final entry in episodes) entry.episode.title: entry.episode.id,
  };
  await database.setPlayed(byTitle['Déjà lu']!, played: true);
  return _Ids(
    podcastId: podcastId,
    oldest: byTitle['Ancien']!,
    middle: byTitle['Milieu']!,
    newest: byTitle['Récent']!,
  );
}
