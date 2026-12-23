import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/app_database.dart';
import 'package:podavio/data/download_service.dart';
import 'package:podavio/data/models.dart';
import 'package:podavio/player/stream_cache.dart';

void main() {
  test('close attend la rétention du cache encore en cours', () async {
    final harness = await _Harness.open();
    addTearDown(harness.close);
    final gate = Completer<void>();
    harness.downloads.gate = gate;
    final cache = StreamCache(() => harness.downloads);

    final remembering = cache.rememberCompletedCache(
      harness.episodeId,
      harness.cacheFile,
      () => true,
    );
    await harness.downloads.started.future;
    expect(harness.downloads.rememberCalls, 1);

    var closed = false;
    final closing = cache.close().then((_) => closed = true);
    await Future<void>.delayed(Duration.zero);
    expect(closed, isFalse);

    gate.complete();
    await remembering;
    await closing;
    expect(closed, isTrue);
    expect(
      (await harness.database.episodeById(harness.episodeId))?.cachePath,
      harness.cacheFile.path,
    );
  });

  test('après remplacement, le cache lit le nouveau DownloadService', () async {
    final first = await _Harness.open();
    addTearDown(first.close);
    final second = await _Harness.open();
    addTearDown(second.close);

    DownloadService current = first.downloads;
    final cache = StreamCache(() => current);

    await cache.rememberCompletedCache(
      first.episodeId,
      first.cacheFile,
      () => true,
    );
    expect(
      (await first.database.episodeById(first.episodeId))?.cachePath,
      first.cacheFile.path,
    );

    await first.closeDatabase();
    current = second.downloads;

    await cache.rememberCompletedCache(
      second.episodeId,
      second.cacheFile,
      () => true,
    );
    expect(
      (await second.database.episodeById(second.episodeId))?.cachePath,
      second.cacheFile.path,
    );
  });

  test(
    'une base fermée ou en remplacement ne fait pas échouer la rétention',
    () async {
      final harness = await _Harness.open();
      addTearDown(harness.close);
      var reads = 0;
      final cache = StreamCache(() {
        reads += 1;
        if (reads == 1) {
          throw StateError(
            'Bad state: Tried to send Request over isolate channel, '
            'but the connection was closed!',
          );
        }
        throw StateError('Database is being replaced.');
      });

      await cache.rememberCompletedCache(
        harness.episodeId,
        harness.cacheFile,
        () => true,
      );
      await cache.rememberCompletedCache(
        harness.episodeId,
        harness.cacheFile,
        () => true,
      );
      expect(reads, 2);
    },
  );
}

class _Harness {
  _Harness({
    required this.database,
    required this.downloads,
    required this.episodeId,
    required this.cacheFile,
    required this.root,
  });

  final AppDatabase database;
  final _GatedDownloadService downloads;
  final int episodeId;
  final File cacheFile;
  final Directory root;

  static Future<_Harness> open() async {
    final database = AppDatabase(NativeDatabase.memory());
    final root = await Directory.systemTemp.createTemp('podavio-stream-cache');
    final cacheFile = File('${root.path}/stream.mp3');
    await cacheFile.writeAsBytes([1, 2, 3, 4]);
    final podcastId = (await database.saveFeed(
      const FeedDraft(
        feedUrl: 'https://example.com/feed.xml',
        title: 'Essai',
        author: 'Auteur',
        description: '',
        episodes: [
          EpisodeDraft(
            guid: 'ep-1',
            title: 'Premier',
            description: '',
            audioUrl: 'https://example.com/episode.mp3',
          ),
        ],
      ),
    )).podcastId;
    final episode = (await database.watchEpisodes(podcastId: podcastId).first)
        .single
        .episode;
    return _Harness(
      database: database,
      downloads: _GatedDownloadService(database),
      episodeId: episode.id,
      cacheFile: cacheFile,
      root: root,
    );
  }

  Future<void> closeDatabase() async {
    if (_databaseClosed) return;
    _databaseClosed = true;
    await database.close();
  }

  Future<void> close() async {
    await closeDatabase();
    if (await root.exists()) await root.delete(recursive: true);
  }

  var _databaseClosed = false;
}

class _GatedDownloadService extends DownloadService {
  _GatedDownloadService(super.database);

  Completer<void>? gate;
  final started = Completer<void>();
  var rememberCalls = 0;

  @override
  Future<void> rememberStreamCache(int episodeId, String path) async {
    rememberCalls += 1;
    if (!started.isCompleted) started.complete();
    final wait = gate;
    if (wait != null) await wait.future;
    await super.rememberStreamCache(episodeId, path);
  }
}
