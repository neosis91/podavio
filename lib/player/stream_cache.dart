import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import '../data/download_service.dart';
import '../data/playback_file.dart';

/// Ouvre un fichier local, un cache de flux, ou le flux simple.
class StreamCache {
  StreamCache(this._downloads);

  /// Lu à chaque usage : la base peut être remplacée (import) pendant
  /// que le lecteur vit encore.
  final DownloadService Function() _downloads;
  StreamSubscription<double>? _progress;
  final _pendingRemember = <Future<void>>{};
  var _retainClosed = false;

  /// Zone où just_audio démarre son proxy local, au premier flux distant.
  /// Le serveur garde cette zone : une réponse fermée trop tôt y arrive
  /// au lieu de faire planter l'app.
  Zone? _proxyZone;
  int? _proxyEpisodeId;

  Zone get _zone => _proxyZone ??= createCacheProxyZone(
    onAbort: _reportAbort,
    onFetchFailure: _reportFetchFailure,
  );

  /// Un fichier local est réessayé via une copie au nom simple si le décodeur
  /// refuse le chemin d’origine. Jamais de repli réseau.
  Future<void> open(
    AudioPlayer player,
    Uri uri, {
    required Map<String, String>? headers,
    required int? episodeId,
    required bool Function() isUsable,
    required bool Function() isSameEpisode,
  }) async {
    final remote = uri.scheme == 'http' || uri.scheme == 'https';
    if (remote) {
      await _openRemote(
        player,
        uri,
        headers: headers,
        episodeId: episodeId,
        isUsable: isUsable,
        isSameEpisode: isSameEpisode,
      );
      return;
    }
    try {
      if (!await finishUnlessInterrupted(
        _setSource(player, AudioSource.uri(uri, headers: headers)),
      )) {
        return;
      }
    } catch (error, stack) {
      if (isPlaybackInterrupted(error)) return;
      final path = uri.scheme == 'file' ? uri.toFilePath() : null;
      if (path == null || isPlaybackCacheFile(path)) {
        debugPrint('Lecture impossible: $error\n$stack');
        rethrow;
      }
      debugPrint('Lecture du fichier, nouvel essai: $error\n$stack');
      final copy = await _downloads().copyLocalFileForPlayback(path);
      if (!isUsable() || copy == null) rethrow;
      if (!await finishUnlessInterrupted(
        _setSource(player, AudioSource.file(copy)),
      )) {
        return;
      }
    }
  }

  /// Joue le flux et garde le fichier une fois qu’il est complet.
  /// Un échec du cache revient au streaming simple.
  Future<void> _openRemote(
    AudioPlayer player,
    Uri uri, {
    required Map<String, String>? headers,
    required int? episodeId,
    required bool Function() isUsable,
    required bool Function() isSameEpisode,
  }) async {
    await _progress?.cancel();
    _progress = null;
    if (episodeId == null) {
      await _setSource(player, AudioSource.uri(uri, headers: headers));
      return;
    }
    try {
      final file = await _downloads().streamCacheFileFor(
        episodeId,
        uri.toString(),
      );
      if (await file.exists() && await file.length() > 0) {
        if (_retainClosed || !isSameEpisode()) return;
        await _rememberCache(episodeId, file.path);
      }
      if (!isSameEpisode()) return;
      // Le cache de flux est encore marqué expérimental par just_audio.
      // ignore: experimental_member_use
      final source = LockCachingAudioSource(
        uri,
        headers: headers,
        cacheFile: file,
      );
      _progress = source.downloadProgressStream.listen((progress) {
        if (progress < 1) return;
        unawaited(_remember(episodeId, file, isSameEpisode));
      });
      _proxyEpisodeId = episodeId;
      if (!await finishUnlessInterrupted(_setSource(player, source))) {
        return;
      }
    } catch (error, stack) {
      if (isPlaybackInterrupted(error)) return;
      debugPrint('Cache de lecture indisponible: $error\n$stack');
      if (!isUsable()) return;
      await finishUnlessInterrupted(
        _setSource(player, AudioSource.uri(uri, headers: headers)),
      );
    }
  }

  /// Le futur de `setAudioSource` naît dans la zone gardée : son résultat
  /// est relayé par un [Completer] de la zone appelante, sinon une erreur
  /// n'atteindrait jamais le `catch` de repli.
  Future<void> _setSource(AudioPlayer player, AudioSource source) {
    final completer = Completer<void>();
    _zone.run(() {
      player
          .setAudioSource(source)
          .then((_) => completer.complete(), onError: completer.completeError);
    });
    return completer.future;
  }

  void _reportAbort(HttpException error, StackTrace stack) {
    debugPrint('Flux du cache interrompu ($_proxyEpisodeId): $error\n$stack');
  }

  void _reportFetchFailure(Object error, StackTrace stack) {
    debugPrint('Flux distant injoignable ($_proxyEpisodeId): $error\n$stack');
  }

  Future<void> _remember(
    int episodeId,
    File file,
    bool Function() isSameEpisode,
  ) {
    final future = _rememberBody(episodeId, file, isSameEpisode);
    _pendingRemember.add(future);
    return future.whenComplete(() => _pendingRemember.remove(future));
  }

  Future<void> _rememberBody(
    int episodeId,
    File file,
    bool Function() isSameEpisode,
  ) async {
    try {
      for (var attempt = 0; attempt < 10; attempt++) {
        if (_retainClosed || !isSameEpisode()) return;
        if (await file.exists() && await file.length() > 0) {
          if (_retainClosed || !isSameEpisode()) return;
          await _rememberCache(episodeId, file.path);
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    } catch (error, stack) {
      debugPrint('Cache de flux non retenu: $error\n$stack');
    }
  }

  /// La base peut être fermée ou en cours de remplacement pendant l’écriture.
  Future<void> _rememberCache(int episodeId, String path) async {
    try {
      await _downloads().rememberStreamCache(episodeId, path);
    } catch (error, stack) {
      debugPrint('Cache de flux non retenu: $error\n$stack');
    }
  }

  /// Déclenche la rétention du cache, comme la fin du téléchargement de flux.
  @visibleForTesting
  Future<void> rememberCompletedCache(
    int episodeId,
    File file,
    bool Function() isSameEpisode,
  ) {
    return _remember(episodeId, file, isSameEpisode);
  }

  Future<void> close() async {
    _retainClosed = true;
    try {
      await _progress?.cancel();
      _progress = null;
      if (_pendingRemember.isNotEmpty) {
        await Future.wait(_pendingRemember.toList());
      }
    } finally {
      _retainClosed = false;
    }
  }
}

/// Un nouveau chargement a annulé celui-ci. Ce n’est pas un plantage.
bool isPlaybackInterrupted(Object error) => error is PlayerInterruptedException;

/// Attend [action]. Retourne faux si un autre chargement l’a annulée.
@visibleForTesting
Future<bool> finishUnlessInterrupted(Future<Object?> action) async {
  try {
    await action;
    return true;
  } catch (error) {
    if (isPlaybackInterrupted(error)) return false;
    rethrow;
  }
}

/// Fermeture du proxy local de just_audio avant la taille annoncée.
/// Le lecteur la provoque aussi en changeant d’épisode ou en cherchant
/// dans le flux : ce n’est pas un plantage à signaler.
@visibleForTesting
bool isCacheProxyAbort(Object error) {
  if (error is! HttpException) return false;
  final path = error.uri?.path;
  if (path == null || !path.startsWith('/id/')) return false;
  return error.message.contains('Content size below specified contentLength');
}

/// Échec du proxy en allant chercher le flux : nom introuvable, réseau
/// injoignable, poignée de main coupée. Le lecteur a déjà l’erreur de
/// source. Ce n’est pas un plantage.
@visibleForTesting
bool isProxyFetchFailure(Object error) {
  return error is SocketException || error is TlsException || error is OSError;
}

/// Zone durable qui capte les coupures du proxy de cache et les échecs
/// réseau du flux. Les autres erreurs vont à la zone parente, donc au
/// rapport de plantage habituel.
@visibleForTesting
Zone createCacheProxyZone({
  required void Function(HttpException error, StackTrace stack) onAbort,
  void Function(Object error, StackTrace stack)? onFetchFailure,
}) {
  final parent = Zone.current;
  late final Zone zone;
  runZonedGuarded(() => zone = Zone.current, (error, stack) {
    if (error is HttpException && isCacheProxyAbort(error)) {
      onAbort(error, stack);
      return;
    }
    if (isProxyFetchFailure(error)) {
      onFetchFailure?.call(error, stack);
      return;
    }
    if (isPlaybackInterrupted(error)) return;
    parent.handleUncaughtError(error, stack);
  });
  return zone;
}
