import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:saf_stream/saf_stream.dart';
import 'package:saf_util/saf_util.dart';

import '../core/format.dart';
import '../sync/sync_hooks.dart';
import 'app_database.dart';
import 'download_transfer.dart';
import 'feed_service.dart';
import 'http_auth.dart';
import 'playback_file.dart';

class DownloadCancelled implements Exception {
  const DownloadCancelled();
}

class DownloadRelocation {
  const DownloadRelocation({required this.moved, required this.failed});

  final int moved;
  final int failed;
}

bool isContentUri(String value) => value.startsWith('content://');

String downloadDirectoryLabel(String location) {
  if (!isContentUri(location)) return location;
  final uri = Uri.parse(location);
  final raw = uri.pathSegments.isEmpty ? location : uri.pathSegments.last;
  final decoded = Uri.decodeComponent(raw);
  final colon = decoded.indexOf(':');
  final relative = colon == -1 ? decoded : decoded.substring(colon + 1);
  if (relative.isEmpty) return 'Stockage du téléphone';
  return relative;
}

bool sameDownloadLocation(String a, String b) {
  if (isContentUri(a) || isContentUri(b)) return a == b;
  return p.normalize(p.absolute(a)) == p.normalize(p.absolute(b));
}

class DownloadService {
  DownloadService(this._database, {this.partials});

  final AppDatabase _database;
  final Directory? partials;
  final _partialGates = <int, Completer<void>>{};
  final _transfers = <int, RunningDownload>{};
  final _cancelled = <int>{};
  SafStream? _safStream;
  SafUtil? _safUtil;

  SafStream get _saf => _safStream ??= SafStream();

  SafUtil get _documents => _safUtil ??= SafUtil();

  void cancel(int episodeId) {
    _cancelled.add(episodeId);
    _transfers[episodeId]?.cancel();
  }

  Future<String> resolveDownloadDirectory(String? configured) async {
    if (configured != null && configured.isNotEmpty) return configured;
    final directory = await getApplicationDocumentsDirectory();
    final folder = Directory(p.join(directory.path, 'downloads'));
    await folder.create(recursive: true);
    return folder.path;
  }

  /// Garde le fichier partiel jusqu’à [releasePartial], le temps du décodage.
  void retainPartial(int episodeId) {
    final existing = _partialGates[episodeId];
    if (existing == null || existing.isCompleted) {
      _partialGates[episodeId] = Completer<void>();
    }
  }

  /// Le décodage n’a plus besoin du fichier partiel.
  void releasePartial(int episodeId) {
    final gate = _partialGates[episodeId];
    if (gate != null && !gate.isCompleted) gate.complete();
  }

  Future<void> download(
    Episode episode, {
    String? directory,
    void Function(double progress)? onProgress,
    void Function(String path, int totalBytes)? onGrowing,
  }) async {
    if (_cancelled.contains(episode.id)) throw const DownloadCancelled();
    final location = await resolveDownloadDirectory(directory);
    final podcast = await _database.getPodcast(episode.podcastId);
    final stored = await _database.episodeById(episode.id) ?? episode;
    final cache = await _readyCacheFile(stored);
    if (cache != null) {
      await _promoteCache(
        episode: stored,
        podcast: podcast,
        cache: cache,
        location: location,
        onProgress: onProgress,
      );
      await forgetPartials([stored.id]);
      return;
    }
    final name = downloadFileName(
      podcastTitle: podcast?.title ?? '',
      episodeTitle: episode.title,
      extension: audioExtension(episode.mimeType, episode.audioUrl),
    );
    final partial = await _partialFile(episode.id);
    String? published;
    RunningDownload? transfer;
    try {
      final headers = podcastRequestHeaders(
        userAgent: podavioUserAgent,
        username: podcast?.authUsername,
        password: podcast?.authPassword,
      );
      transfer = await startDownloadTransfer(
        episodeId: episode.id,
        audioUrl: episode.audioUrl,
        headers: headers,
        partialPath: partial.path,
        onProgress: onProgress,
        onGrowing: onGrowing,
      );
      _transfers[episode.id] = transfer;
      if (_cancelled.contains(episode.id)) transfer.cancel();
      await transfer.finished;
      if (_cancelled.contains(episode.id)) throw const DownloadCancelled();
      final hadPartial = await partial.exists();
      published = await _publishPartial(
        partial: partial,
        location: location,
        name: name,
        episode: episode,
      );
      final movedPartial =
          hadPartial && !isContentUri(published) && !await partial.exists();
      try {
        await _commitDownload(
          episode: episode,
          podcast: podcast,
          path: published,
        );
      } catch (_) {
        if (movedPartial) {
          try {
            await _moveLocalFile(File(published), partial);
          } catch (_) {}
          published = null;
        }
        rethrow;
      }
      published = null;
      await _dropPartial(episode.id, partial);
    } catch (error) {
      if (published != null) await _deletePublished(published);
      if (_cancelled.contains(episode.id) ||
          error is DownloadCancelled ||
          error is DownloadTransferCancelled) {
        await _dropPartial(episode.id, partial);
        throw const DownloadCancelled();
      }
      if (await _partialLength(partial) == 0) await _forgetPartial(partial);
      rethrow;
    } finally {
      _transfers.remove(episode.id);
      _cancelled.remove(episode.id);
      transfer?.close();
    }
  }

  Future<DownloadRelocation> relocateDownloads({
    required String? from,
    required String? to,
  }) async {
    final sourceRoot = await resolveDownloadDirectory(from);
    final targetRoot = await resolveDownloadDirectory(to);
    if (sameDownloadLocation(sourceRoot, targetRoot)) {
      return const DownloadRelocation(moved: 0, failed: 0);
    }
    await _ensureWritable(targetRoot);
    final episodes = await _database.downloadedEpisodes();
    var moved = 0;
    var failed = 0;
    for (final episode in episodes) {
      final path = episode.downloadPath;
      if (path == null) continue;
      try {
        final next = await _moveStoredFile(episode, path, targetRoot);
        if (next == null) continue;
        if (next != path) await _database.updateDownloadPath(episode.id, next);
        moved++;
      } catch (_) {
        failed++;
      }
    }
    return DownloadRelocation(moved: moved, failed: failed);
  }

  Future<void> deleteDownload(Episode episode) async {
    final path = episode.downloadPath;
    if (path != null) await deleteStored(path);
    await _forgetPartial(await _partialFile(episode.id));
    await _database.setDownloadPath(episode.id, null);
    final podcast = await _database.getPodcast(episode.podcastId);
    if (podcast != null) {
      SyncHooks.reportEpisode(
        SyncEpisodeReport(
          episodeId: episode.id,
          feedUrl: podcast.feedUrl,
          audioUrl: episode.audioUrl,
          guid: episode.guid,
          action: 'delete',
        ),
      );
    }
  }

  Future<void> deleteFiles(Iterable<String> paths) async {
    for (final path in paths) {
      await deleteStored(path);
    }
  }

  Future<void> deleteStored(String path) async {
    if (isContentUri(path)) {
      await _deleteContent(path);
    } else {
      final file = File(path);
      if (await file.exists()) await file.delete();
    }
    await _deletePlaybackCache(path);
  }

  /// Fichier que le lecteur peut ouvrir sans réseau ni Wi-Fi.
  ///
  /// Un chemin disque est renvoyé tel quel, même si un contrôle d’existence
  /// échouerait. Un `content://` est copié dans le cache de l’application :
  /// le lecteur ne sait pas relire ces URI de façon fiable, et les réécrire
  /// en `Uri` peut les casser.
  Future<String?> readablePlaybackPath(String downloadPath) async {
    final direct = filesystemPlaybackPath(downloadPath);
    if (direct != null) return direct;
    final uri = downloadPath.trim();
    if (!isContentUri(uri)) return null;
    try {
      final cache = await _playbackCacheDirectory();
      return await cachedPlaybackFile(
        source: uri,
        cacheDirectory: cache,
        copy: (source, dest) => _saf.copyToLocalFile(source, dest),
        sourceLength: _contentLength,
      );
    } catch (_) {
      return null;
    }
  }

  /// Deuxième essai : copie vers un nom simple quand le chemin d’origine
  /// est refusé par le décodeur (espaces, crochets, accents).
  Future<String?> copyLocalFileForPlayback(String sourcePath) async {
    if (isPlaybackCacheFile(sourcePath)) return null;
    final source = File(sourcePath);
    if (!await source.exists()) return null;
    try {
      final cache = await _playbackCacheDirectory();
      return await cachedPlaybackFile(
        source: sourcePath,
        cacheDirectory: cache,
        copy: (from, dest) async {
          await File(from).copy(dest);
        },
        sourceLength: (from) => File(from).length(),
      );
    } catch (_) {
      return null;
    }
  }

  /// Fichier de cache complet, s’il existe. Un `.part` ne compte pas.
  Future<File?> _readyCacheFile(Episode episode) async {
    final recorded = episode.cachePath?.trim() ?? '';
    if (recorded.isNotEmpty && !recorded.endsWith('.part')) {
      final file = File(recorded);
      if (await file.exists() && await file.length() > 0) return file;
    }
    try {
      final expected = await streamCacheFileFor(episode.id, episode.audioUrl);
      if (await expected.exists() && await expected.length() > 0) {
        return expected;
      }
    } catch (_) {}
    return null;
  }

  /// Copie le cache vers le dossier des téléchargements, sous le nom habituel,
  /// puis l’oublie comme cache. Aucune requête vers l’épisode.
  Future<void> _promoteCache({
    required Episode episode,
    required Podcast? podcast,
    required File cache,
    required String location,
    void Function(double progress)? onProgress,
  }) async {
    if (_cancelled.contains(episode.id)) throw const DownloadCancelled();
    final name = downloadFileName(
      podcastTitle: podcast?.title ?? '',
      episodeTitle: episode.title,
      extension: audioExtension(episode.mimeType, episode.audioUrl),
    );
    final String storedPath;
    if (isContentUri(location)) {
      final created = await _saf.pasteLocalFile(
        cache.path,
        location,
        name,
        _mime(episode),
        overwrite: true,
      );
      storedPath = created.uri.toString();
    } else {
      final folder = Directory(location);
      await folder.create(recursive: true);
      final dest = File(p.join(folder.path, name));
      if (!sameDownloadLocation(cache.path, dest.path)) {
        await _moveLocalFile(cache, dest);
      }
      storedPath = dest.path;
    }
    await _commitDownload(episode: episode, podcast: podcast, path: storedPath);
    onProgress?.call(1);
  }

  Future<void> _commitDownload({
    required Episode episode,
    required Podcast? podcast,
    required String path,
  }) async {
    await _database.setDownloadPath(episode.id, path);
    final current = await _database.episodeById(episode.id);
    final cachePath = current?.cachePath?.trim() ?? '';
    if (cachePath.isNotEmpty && sameDownloadLocation(cachePath, path)) {
      await _database.setCachePath(episode.id, null);
    } else if (cachePath.isNotEmpty) {
      await forgetStreamCache(episode.id);
    }
    if (podcast == null) return;
    SyncHooks.reportEpisode(
      SyncEpisodeReport(
        episodeId: episode.id,
        feedUrl: podcast.feedUrl,
        audioUrl: episode.audioUrl,
        guid: episode.guid,
        action: 'download',
      ),
    );
  }

  /// Emplacement du fichier gardé pendant le streaming de [episodeId].
  Future<File> streamCacheFileFor(int episodeId, String audioUrl) async {
    final support = await getApplicationSupportDirectory();
    final file = streamCacheFile(support, episodeId, audioUrl);
    await file.parent.create(recursive: true);
    return file;
  }

  /// Retient le fichier s’il est complet et que l’épisode n’est pas téléchargé.
  Future<void> rememberStreamCache(int episodeId, String path) async {
    final episode = await _database.episodeById(episodeId);
    if (episode == null) return;
    final download = episode.downloadPath?.trim() ?? '';
    if (download.isNotEmpty) return;
    if (episode.cachePath == path) return;
    final file = File(path);
    if (!await file.exists() || await file.length() == 0) return;
    await _database.setCachePath(episodeId, path);
  }

  /// Efface le fichier de streaming et l’oublie. Un téléchargement n’est pas touché.
  Future<void> forgetStreamCache(int episodeId) async {
    final episode = await _database.episodeById(episodeId);
    final path = episode?.cachePath?.trim() ?? '';
    if (path.isNotEmpty) {
      final file = File(path);
      if (await file.exists()) {
        try {
          await file.delete();
        } catch (_) {}
      }
      final mime = File('$path.mime');
      if (await mime.exists()) {
        try {
          await mime.delete();
        } catch (_) {}
      }
    }
    if (episode != null) await _database.setCachePath(episodeId, null);
  }

  Future<Directory> _playbackCacheDirectory() async {
    final root = await getTemporaryDirectory();
    return Directory(p.join(root.path, playbackCacheFolder));
  }

  Future<void> _deletePlaybackCache(String source) async {
    try {
      final cache = await _playbackCacheDirectory();
      final file = File(p.join(cache.path, playbackCacheName(source)));
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  Future<int?> _contentLength(String uri) async {
    final document = await _documents.documentFileFromUri(uri, false);
    final length = document?.length ?? -1;
    if (length <= 0) return null;
    return length;
  }

  Future<String?> _moveStoredFile(
    Episode episode,
    String source,
    String targetRoot,
  ) async {
    if (isContentUri(source) && isContentUri(targetRoot)) {
      final document = await _documents.documentFileFromUri(source, false);
      if (document == null) return null;
      final existing = await _documents.child(targetRoot, [document.name]);
      if (existing != null && existing.uri == source) return source;
      if (existing != null) await _documents.delete(existing.uri, false);
      final copied = await _documents.copyTo(source, false, targetRoot);
      if (copied.uri == source) return source;
      await _deleteContent(source);
      return copied.uri;
    }
    if (isContentUri(source)) {
      final document = await _documents.documentFileFromUri(source, false);
      if (document == null) return null;
      final dest = File(p.join(targetRoot, document.name));
      if (await dest.exists()) await dest.delete();
      await _saf.copyToLocalFile(source, dest.path);
      await _deleteContent(source);
      return dest.path;
    }
    final file = File(source);
    if (!await file.exists()) return null;
    if (isContentUri(targetRoot)) {
      final created = await _saf.pasteLocalFile(
        file.path,
        targetRoot,
        p.basename(file.path),
        _mime(episode),
        overwrite: true,
      );
      await file.delete();
      return created.uri.toString();
    }
    final dest = File(p.join(targetRoot, p.basename(file.path)));
    if (sameDownloadLocation(file.path, dest.path)) return dest.path;
    await _moveLocalFile(file, dest);
    return dest.path;
  }

  Future<void> _moveLocalFile(File source, File dest) async {
    if (await dest.exists()) await dest.delete();
    try {
      await source.rename(dest.path);
    } on FileSystemException {
      await source.copy(dest.path);
      await source.delete();
    }
  }

  Future<void> _ensureWritable(String location) async {
    if (isContentUri(location)) {
      final probe = await _saf.writeFileBytes(
        location,
        '.podavio-write-test',
        'text/plain',
        Uint8List.fromList('ok'.codeUnits),
        overwrite: true,
      );
      await _deleteContent(probe.uri.toString());
      return;
    }
    final directory = Directory(location);
    try {
      await directory.create(recursive: true);
      final probe = File(p.join(directory.path, '.podavio-write-test'));
      await probe.writeAsString('ok', flush: true);
      await probe.delete();
    } catch (_) {
      throw Exception('Impossible d’écrire dans ce dossier.');
    }
  }

  Future<void> _deleteContent(String uri) async {
    try {
      await _documents.delete(uri, false);
    } catch (_) {}
  }

  /// Efface les morceaux de ces épisodes. Rien n’est fait s’ils n’existent pas.
  Future<void> forgetPartials(Iterable<int> episodeIds) async {
    try {
      for (final id in episodeIds) {
        await _forgetPartial(await _partialFile(id));
      }
    } catch (_) {}
  }

  Future<Directory> _partialDirectory() async {
    final root = partials ?? await getApplicationSupportDirectory();
    final folder = Directory(p.join(root.path, downloadPartialFolder));
    await folder.create(recursive: true);
    return folder;
  }

  Future<File> _partialFile(int episodeId) async {
    final folder = await _partialDirectory();
    return File(p.join(folder.path, '$episodeId.part'));
  }

  Future<int> _partialLength(File partial) async {
    if (!await partial.exists()) return 0;
    return partial.length();
  }

  Future<void> _forgetPartial(File partial) async {
    if (await partial.exists()) {
      try {
        await partial.delete();
      } catch (_) {}
    }
    final incoming = File('${partial.path}.incoming');
    final kind = await FileSystemEntity.type(incoming.path, followLinks: false);
    if (kind != FileSystemEntityType.notFound) {
      try {
        await incoming.delete();
      } catch (_) {}
    }
    final marker = File('${partial.path}.url');
    if (await marker.exists()) {
      try {
        await marker.delete();
      } catch (_) {}
    }
  }

  /// Supprime le fichier partiel quand le décodage n’en a plus besoin.
  Future<void> _dropPartial(int episodeId, File partial) async {
    final gate = _partialGates[episodeId];
    if (gate == null || gate.isCompleted) {
      _partialGates.remove(episodeId);
      await _forgetPartial(partial);
      return;
    }
    unawaited(
      gate.future.whenComplete(() {
        if (identical(_partialGates[episodeId], gate)) {
          _partialGates.remove(episodeId);
        }
        return _forgetPartial(partial);
      }),
    );
  }

  Future<String> _publishPartial({
    required File partial,
    required String location,
    required String name,
    required Episode episode,
  }) async {
    if (isContentUri(location)) {
      final created = await _saf.pasteLocalFile(
        partial.path,
        location,
        name,
        _mime(episode),
        overwrite: true,
      );
      return created.uri.toString();
    }
    final folder = Directory(location);
    await folder.create(recursive: true);
    final dest = File(p.join(folder.path, name));
    if (await dest.exists()) await dest.delete();
    await _moveLocalFile(partial, dest);
    return dest.path;
  }

  Future<void> _deletePublished(String path) async {
    if (isContentUri(path)) {
      await _deleteContent(path);
      return;
    }
    final file = File(path);
    if (await file.exists()) {
      try {
        await file.delete();
      } catch (_) {}
    }
  }

  String _mime(Episode episode) {
    final mime = episode.mimeType;
    if (mime != null && mime.isNotEmpty) return mime;
    return 'audio/mpeg';
  }

  Future<int> downloadBytesForPodcast(int podcastId) async {
    final items = await _database.episodesForPodcast(podcastId);
    var total = 0;
    for (final episode in items) {
      final path = episode.downloadPath;
      if (path == null) continue;
      total += await _storedLength(path);
    }
    return total;
  }

  Future<Map<int, int>> downloadBytesByPodcast() async {
    final items = await _database.downloadedEpisodes();
    final totals = <int, int>{};
    for (final episode in items) {
      final path = episode.downloadPath;
      if (path == null) continue;
      final length = await _storedLength(path);
      totals[episode.podcastId] = (totals[episode.podcastId] ?? 0) + length;
    }
    return totals;
  }

  Future<int> _storedLength(String path) async {
    try {
      if (isContentUri(path)) {
        final document = await _documents.documentFileFromUri(path, false);
        final length = document?.length ?? -1;
        return length > 0 ? length : 0;
      }
      final file = File(path);
      if (await file.exists()) return await file.length();
    } catch (_) {}
    return 0;
  }
}
