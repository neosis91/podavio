import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/app_database.dart';
import 'package:podavio/data/database_backup.dart';
import 'package:podavio/data/models.dart';

void main() {
  test('import forgets local files that are no longer on disk', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final dir = await Directory.systemTemp.createTemp('podavio-import');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final audio = File('${dir.path}/keep.mp3');
    final cover = File('${dir.path}/cover.jpg');
    await audio.writeAsBytes([1, 2, 3]);
    await cover.writeAsBytes([4, 5]);

    final saved = await database.saveFeed(
      const FeedDraft(
        feedUrl: 'https://example.com/feed.xml',
        title: 'Essai',
        author: 'Auteur',
        description: 'Description',
        imageUrl: 'https://example.com/cover.jpg',
        episodes: [
          EpisodeDraft(
            guid: 'keep',
            title: 'Présent',
            description: 'Notes',
            audioUrl: 'https://example.com/keep.mp3',
          ),
          EpisodeDraft(
            guid: 'gone',
            title: 'Absent',
            description: 'Notes',
            audioUrl: 'https://example.com/gone.mp3',
          ),
        ],
      ),
    );
    final created = await database
        .watchEpisodes(podcastId: saved.podcastId)
        .first;
    final keep = created.singleWhere((row) => row.episode.guid == 'keep');
    final gone = created.singleWhere((row) => row.episode.guid == 'gone');

    final cache = File('${dir.path}/cache.mp3');
    await cache.writeAsBytes([6]);
    await database.setDownloadPath(keep.episode.id, audio.path);
    await database.setDownloadPath(gone.episode.id, '${dir.path}/missing.mp3');
    await database.setCachePath(keep.episode.id, cache.path);
    await database.setCachePath(
      gone.episode.id,
      '${dir.path}/missing-cache.mp3',
    );
    await database.setEpisodeImagePath(keep.episode.id, cover.path);
    await database.setEpisodeImagePath(
      gone.episode.id,
      '${dir.path}/missing.jpg',
    );
    await database.setPosition(keep.episode.id, 15000);
    await database.setFavorite(keep.episode.id, favorite: true);

    final other = await database.saveFeed(
      const FeedDraft(
        feedUrl: 'https://example.com/other.xml',
        title: 'Autre',
        author: 'Auteur',
        description: 'Description',
        imageUrl: 'https://example.com/other.jpg',
        episodes: [],
      ),
    );
    await database.setPodcastImagePath(saved.podcastId, cover.path);
    await database.setPodcastImagePath(
      other.podcastId,
      '${dir.path}/missing-cover.jpg',
    );

    final saf = await database.saveFeed(
      const FeedDraft(
        feedUrl: 'https://example.com/saf.xml',
        title: 'Saf',
        author: 'Auteur',
        description: 'Description',
        episodes: [
          EpisodeDraft(
            guid: 'saf',
            title: 'Document',
            description: 'Notes',
            audioUrl: 'https://example.com/saf.mp3',
          ),
        ],
      ),
    );
    final safEpisode =
        (await database.watchEpisodes(podcastId: saf.podcastId).first)
            .single
            .episode;
    await database.setDownloadPath(
      safEpisode.id,
      'content://com.android.externalstorage/keep',
    );

    await forgetMissingLocalFiles(database);

    final after = await database
        .watchEpisodes(podcastId: saved.podcastId)
        .first;
    final kept = after.singleWhere((row) => row.episode.guid == 'keep').episode;
    final dropped = after
        .singleWhere((row) => row.episode.guid == 'gone')
        .episode;
    expect(kept.downloadPath, audio.path);
    expect(kept.downloadedAt, isNotNull);
    expect(kept.cachePath, cache.path);
    expect(kept.imagePath, cover.path);
    expect(kept.positionMs, 15000);
    expect(kept.favorite, isTrue);
    expect(dropped.downloadPath, isNull);
    expect(dropped.downloadedAt, isNull);
    expect(dropped.cachePath, isNull);
    expect(dropped.imagePath, isNull);

    final covers = await database.podcastImageFiles();
    expect(covers.map((file) => file.id), [saved.podcastId]);
    expect(covers.single.path, cover.path);
    final missing = await database.podcastsMissingCovers();
    expect(missing.map((podcast) => podcast.id), contains(other.podcastId));
    expect(
      missing.map((podcast) => podcast.id),
      isNot(contains(saved.podcastId)),
    );

    final safAfter =
        (await database.watchEpisodes(podcastId: saf.podcastId).first)
            .single
            .episode;
    expect(safAfter.downloadPath, 'content://com.android.externalstorage/keep');
  });

  test(
    'a missing episode does not receive a position or an analysis',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      const missingId = 8;

      await database.upsertPlaybackPosition(missingId, 62563);
      await database.upsertEpisodeFingerprint(
        episodeId: missingId,
        data: Uint8List.fromList([1, 2, 3, 4]),
        hopMicros: 123,
      );
      await database.upsertEpisodeLogMel(
        episodeId: missingId,
        data: Uint8List.fromList([5, 6]),
      );
      await database.markFingerprintRunning(missingId);
      await database.markFingerprintFailed(missingId);

      expect(await database.playbackPositionMs(missingId), isNull);
      expect(await database.fingerprintForEpisode(missingId), isNull);
      expect(await database.logMelForEpisode(missingId), isNull);

      final saved = await database.saveFeed(
        const FeedDraft(
          feedUrl: 'https://example.com/feed.xml',
          title: 'Essai',
          author: 'Auteur',
          description: 'Description',
          episodes: [
            EpisodeDraft(
              guid: 'keep',
              title: 'Présent',
              description: 'Notes',
              audioUrl: 'https://example.com/keep.mp3',
            ),
          ],
        ),
      );
      final episode =
          (await database.watchEpisodes(podcastId: saved.podcastId).first)
              .single
              .episode;
      expect(await database.upsertPlaybackPosition(episode.id, 4000), isTrue);
      expect(await database.playbackPositionMs(episode.id), 4000);
      await database.upsertEpisodeFingerprint(
        episodeId: episode.id,
        data: Uint8List.fromList([1, 2, 3, 4]),
        hopMicros: 123,
      );
      expect(await database.fingerprintForEpisode(episode.id), isNotNull);
    },
  );

  test('forgetting the local file leaves the episode to stream', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final saved = await database.saveFeed(
      const FeedDraft(
        feedUrl: 'https://example.com/feed.xml',
        title: 'Essai',
        author: 'Auteur',
        description: 'Description',
        episodes: [
          EpisodeDraft(
            guid: 'keep',
            title: 'Présent',
            description: 'Notes',
            audioUrl: 'https://example.com/keep.mp3',
          ),
        ],
      ),
    );
    final episode =
        (await database.watchEpisodes(podcastId: saved.podcastId).first)
            .single
            .episode;
    await database.setDownloadPath(episode.id, '/library/keep.mp3');
    await database.setCachePath(episode.id, '/library/keep-cache.mp3');
    await database.upsertEpisodeFingerprint(
      episodeId: episode.id,
      data: Uint8List.fromList([1, 2, 3, 4]),
      hopMicros: 123,
    );

    await database.forgetLocalFile(episode.id);

    final after =
        (await database.watchEpisodes(podcastId: saved.podcastId).first)
            .single
            .episode;
    expect(after.downloadPath, isNull);
    expect(after.downloadedAt, isNull);
    expect(after.cachePath, isNull);
    expect(await database.fingerprintForEpisode(episode.id), isNotNull);
    expect(await database.upsertPlaybackPosition(episode.id, 62563), isTrue);
    expect(await database.playbackPositionMs(episode.id), 62563);
  });

  test(
    'import drops stream caches and partials that belong to another library',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final dir = await Directory.systemTemp.createTemp('podavio-replaced');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final stream = Directory('${dir.path}/stream')..createSync();
      final partials = Directory('${dir.path}/partials')..createSync();

      final saved = await database.saveFeed(
        const FeedDraft(
          feedUrl: 'https://example.com/feed.xml',
          title: 'Essai',
          author: 'Auteur',
          description: 'Description',
          episodes: [
            EpisodeDraft(
              guid: 'same',
              title: 'Même adresse',
              description: 'Notes',
              audioUrl: 'https://example.com/same.mp3',
            ),
            EpisodeDraft(
              guid: 'other',
              title: 'Autre adresse',
              description: 'Notes',
              audioUrl: 'https://example.com/other.mp3',
            ),
          ],
        ),
      );
      final episodes = await database
          .watchEpisodes(podcastId: saved.podcastId)
          .first;
      final same = episodes
          .singleWhere((row) => row.episode.guid == 'same')
          .episode;
      final other = episodes
          .singleWhere((row) => row.episode.guid == 'other')
          .episode;

      final cache = File('${stream.path}/${same.id}.mp3');
      await cache.writeAsBytes([1, 2, 3]);
      await database.setCachePath(same.id, cache.path);

      final keptPartial = File('${partials.path}/${same.id}.part');
      await keptPartial.writeAsBytes([4]);
      await File('${keptPartial.path}.url')
          .writeAsString('https://example.com/same.mp3\n');
      final wrongPartial = File('${partials.path}/${other.id}.part');
      await wrongPartial.writeAsBytes([5]);
      await File('${wrongPartial.path}.url')
          .writeAsString('https://example.com/previous.mp3\n');
      final orphan = File('${partials.path}/8.part');
      await orphan.writeAsBytes([6]);
      await File('${orphan.path}.url')
          .writeAsString('https://example.com/gone.mp3\n');

      await forgetReplacedEpisodeFiles(
        database,
        streamCache: stream,
        partials: partials,
      );

      final after =
          (await database.watchEpisodes(podcastId: saved.podcastId).first)
              .singleWhere((row) => row.episode.id == same.id)
              .episode;
      expect(after.cachePath, isNull);
      expect(await cache.exists(), isFalse);
      expect(await keptPartial.exists(), isTrue);
      expect(await wrongPartial.exists(), isFalse);
      expect(await File('${wrongPartial.path}.url').exists(), isFalse);
      expect(await orphan.exists(), isFalse);
      expect(await File('${orphan.path}.url').exists(), isFalse);
    },
  );

  test('backup names keep a manual export out of the automatic set', () {
    final when = DateTime(2026, 11, 19, 8, 5, 9);
    expect(
      databaseBackupFileName(when),
      'PodavioBackup-2026-11-19-080509.sqlite',
    );
    expect(
      automaticDatabaseBackupFileName(when),
      'PodavioAuto-2026-11-19-080509.sqlite',
    );
  });

  test(
    'replacing a database copies the file and rejects a non-sqlite',
    () async {
      final dir = await Directory.systemTemp.createTemp('podavio-replace');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final exported = await exportDatabaseFile(database, directory: dir);
      addTearDown(() => deleteExportFile(exported));

      final live = File('${dir.path}/live.sqlite');
      await replaceDatabaseFile(live, exported);
      final header = await live.openRead(0, 15).first;
      expect(String.fromCharCodes(header), 'SQLite format 3');
      expect(await live.length(), await exported.length());

      final junk = File('${dir.path}/notes.txt');
      await junk.writeAsString('pas une base');
      expect(() => replaceDatabaseFile(live, junk), throwsStateError);
      expect(await live.length(), await exported.length());
    },
  );

  test(
    'export writes a sqlite file without keeping it only in memory',
    () async {
      final dir = await Directory.systemTemp.createTemp('podavio-export');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      await database.saveFeed(
        const FeedDraft(
          feedUrl: 'https://example.com/feed.xml',
          title: 'Essai',
          author: 'Auteur',
          description: 'Description',
          imageUrl: 'https://example.com/cover.jpg',
          episodes: [],
        ),
      );

      final exported = await exportDatabaseFile(database, directory: dir);
      addTearDown(() => deleteExportFile(exported));
      final header = await exported.openRead(0, 15).first;
      expect(String.fromCharCodes(header), 'SQLite format 3');

      final folder = Directory('${dir.path}/backups');
      await writeBackupFile(folder.path, exported, 'PodavioBackup-test.sqlite');
      final copy = File('${folder.path}/PodavioBackup-test.sqlite');
      expect(await copy.length(), await exported.length());
      final copyHeader = await copy.openRead(0, 15).first;
      expect(String.fromCharCodes(copyHeader), 'SQLite format 3');
    },
  );
}
