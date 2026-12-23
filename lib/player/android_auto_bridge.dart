import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/format.dart';
import '../data/app_database.dart';
import '../data/download_controller.dart';
import '../data/providers.dart';
import 'playback_order.dart';
import 'playback_source.dart';
import 'playback_handler.dart';
import 'player_controller.dart';
import 'stream_cache.dart';

/// Jaquettes que la voiture peut charger. Un fichier privé du téléphone
/// n’est pas lisible par Android Auto.
String? autoArtworkUri(String? url) {
  if (url == null) return null;
  final trimmed = url.trim();
  if (trimmed.startsWith('https://') || trimmed.startsWith('http://')) {
    return trimmed;
  }
  return null;
}

/// Ligne d’épisode pour Android Auto.
///
/// La voiture n’a pas d’anneau Flutter : [downloadProgress] devient la barre
/// native de la ligne, et [actions] le bouton Télécharger / Téléchargé.
Map<String, Object?> autoEpisodeBrowseRow({
  required int id,
  required String title,
  required String podcastTitle,
  String? dateLabel,
  int? durationSeconds,
  String? artworkUri,
  bool showPodcast = false,
  bool downloaded = false,
  bool played = false,
  double? playedFraction,
  double? downloadProgress,
  bool downloadWaiting = false,
}) {
  final parts = <String>[];
  if (showPodcast && podcastTitle.isNotEmpty) parts.add(podcastTitle);
  if (dateLabel != null && dateLabel.isNotEmpty) parts.add(dateLabel);
  if (durationSeconds != null && durationSeconds > 0) {
    parts.add(formatClock(Duration(seconds: durationSeconds)));
  }
  final busy = downloadProgress != null || downloadWaiting;
  final actions = <String>[];
  if (downloadProgress != null) {
    final percent = (downloadProgress.clamp(0.0, 1.0) * 100).round();
    parts.add('Téléchargement $percent %');
  } else if (downloadWaiting) {
    parts.add('En attente');
  } else if (downloaded) {
    parts.add('Téléchargé');
    actions.add('downloaded');
  } else {
    actions.add('download');
  }
  final art = autoArtworkUri(artworkUri);
  final fraction =
      !busy && !played && playedFraction != null && playedFraction > 0
      ? (playedFraction > 1 ? 1.0 : playedFraction)
      : null;
  return {
    'id': '${AndroidAutoBridge.episodePrefix}$id',
    'title': title,
    'subtitle': parts.isEmpty ? podcastTitle : parts.join(' · '),
    'playable': true,
    'played': played && !busy,
    'playedFraction': ?fraction,
    if (downloadProgress != null)
      'downloadProgress': downloadProgress.clamp(0.0, 1.0).toDouble(),
    if (actions.isNotEmpty) 'actions': actions,
    'artworkUri': ?art,
  };
}

/// Fin du passage qui couvre [positionMs], en englobant ceux qui se touchent.
/// `null` si la lecture n’est sur aucun passage.
int? segmentSkipTargetMs(
  int positionMs,
  Iterable<({int startMs, int endMs})> spans,
) {
  var end = -1;
  for (final span in spans) {
    if (span.endMs <= span.startMs) continue;
    if (positionMs >= span.startMs &&
        positionMs < span.endMs &&
        span.endMs > end) {
      end = span.endMs;
    }
  }
  if (end < 0) return null;
  for (var guard = 0; guard < 8; guard++) {
    var next = end;
    for (final span in spans) {
      if (span.endMs <= next || span.startMs > next + 500) continue;
      if (span.endMs > next) next = span.endMs;
    }
    if (next == end) break;
    end = next;
  }
  return end;
}

/// Ligne d’un podcast déjà suivi. Elle ouvre la liste de ses épisodes.
Map<String, Object?> autoPodcastBrowseRow({
  required int id,
  required String title,
  String? artworkUri,
  String? groupTitle,
}) {
  final art = autoArtworkUri(artworkUri);
  return {
    'id': '${AndroidAutoBridge.podcastPrefix}$id',
    'title': title,
    'playable': false,
    'groupTitle': ?groupTitle,
    'artworkUri': ?art,
  };
}

/// Pont Android Auto : liste des abonnements, puis liste d’épisodes.
class AndroidAutoBridge {
  AndroidAutoBridge(this._ref);

  static const _toDart = MethodChannel('org.podavio.app/android_auto');
  static const _toHost = MethodChannel('org.podavio.app/android_auto_host');

  static const rootId = 'root';
  static const queueId = 'queue';
  static const unreadId = 'unread';
  static const downloadsId = 'downloads';
  static const episodePrefix = 'episode:';
  static const podcastPrefix = 'podcast:';
  static const _browseLimit = 40;
  static const _podcastLimit = 100;

  final Ref _ref;
  var _bound = false;
  var _browseParent = rootId;
  final _visibleParents = <String>{};
  ProviderSubscription<PlayerUiState>? _playerSub;
  ProviderSubscription<Map<int, double>>? _downloadSub;
  ProviderSubscription<Set<int>>? _waitingSub;
  ProviderSubscription<AsyncValue<List<SkipSegment>>>? _segmentSub;
  int? _segmentsEpisodeId;
  List<SkipSegment> _segments = const [];

  bool get _supported => !kIsWeb && Platform.isAndroid;

  void bind() {
    if (!_supported || _bound) return;
    _bound = true;
    _toDart.setMethodCallHandler(_onMethodCall);
    _playerSub = _ref.listen<PlayerUiState>(playerProvider, (_, next) {
      unawaited(_pushPlaybackState(next));
    });
    _downloadSub = _ref.listen(downloadProgressProvider, (_, _) {
      unawaited(_refreshVisible());
    });
    _waitingSub = _ref.listen(downloadWaitingIdsProvider, (_, _) {
      unawaited(_refreshVisible());
    });
    unawaited(_pushPlaybackState(_ref.read(playerProvider)));
    unawaited(_signalReady());
  }

  void dispose() {
    if (!_bound) return;
    _bound = false;
    _playerSub?.close();
    _playerSub = null;
    _downloadSub?.close();
    _downloadSub = null;
    _waitingSub?.close();
    _waitingSub = null;
    _segmentSub?.close();
    _segmentSub = null;
    _toDart.setMethodCallHandler(null);
  }

  Future<void> _signalReady() async {
    if (!_supported || !_bound) return;
    try {
      await _toHost.invokeMethod<void>('ready');
    } on MissingPluginException {
      // Le service n’est pas encore là : le prochain parcours attendra.
    } catch (error, stack) {
      debugPrint('Android Auto prêt: $error\n$stack');
    }
  }

  Future<dynamic> _onMethodCall(MethodCall call) async {
    try {
      return await _dispatch(call);
    } catch (error, stack) {
      if (isPlaybackInterrupted(error)) return null;
      debugPrint('Android Auto: $error\n$stack');
      rethrow;
    }
  }

  Future<dynamic> _dispatch(MethodCall call) async {
    switch (call.method) {
      case 'getChildren':
        final parentId = call.arguments as String? ?? rootId;
        return _children(parentId);
      case 'getItem':
        return _item(call.arguments as String? ?? '');
      case 'customAction':
        final raw = call.arguments;
        final map = raw is Map ? raw : const {};
        return _customAction(
          map['action'] as String? ?? '',
          map['mediaId'] as String? ?? '',
        );
      case 'play':
        await _play();
      case 'pause':
        final state = _ref.read(playerProvider);
        if (state.hasEpisode && state.playing) {
          await _ref.read(playerProvider.notifier).toggle();
        }
      case 'skipForward':
        await _ref
            .read(playerProvider.notifier)
            .skipOutside(PlaybackDirection.forward);
      case 'skipBack':
        await _ref
            .read(playerProvider.notifier)
            .skipOutside(PlaybackDirection.backward);
      case 'seek':
        final ms = (call.arguments as num?)?.toInt() ?? 0;
        await _ref
            .read(playerProvider.notifier)
            .seek(Duration(milliseconds: ms));
      case 'skipSegment':
        await _skipCurrentSegment();
      case 'playFromMediaId':
        final mediaId = call.arguments as String? ?? '';
        await _playFromMediaId(mediaId);
      default:
        throw PlatformException(code: 'notImplemented', message: call.method);
    }
    return null;
  }

  Future<void> _play() async {
    final notifier = _ref.read(playerProvider.notifier);
    final state = _ref.read(playerProvider);
    if (!state.hasEpisode) {
      await notifier.restoreLastEpisode();
      final restored = _ref.read(playerProvider);
      if (restored.hasEpisode && !restored.playing) {
        await notifier.toggle();
      }
      return;
    }
    if (!state.playing) await notifier.toggle();
  }

  Future<List<Map<String, Object?>>> _children(String parentId) async {
    _browseParent = parentId;
    _visibleParents.add(parentId);
    try {
      final db = _ref.read(databaseProvider);
      switch (parentId) {
        case rootId:
          final podcasts = await db.listPodcasts(subscribedOnly: true);
          if (podcasts.isEmpty) {
            return [_folder('empty:subscriptions', 'Aucun abonnement', '')];
          }
          return [
            for (var i = 0; i < podcasts.length; i++)
              autoPodcastBrowseRow(
                id: podcasts[i].id,
                title: podcasts[i].title,
                artworkUri: podcasts[i].imageUrl,
                groupTitle: i == 0 ? 'Abonnements' : null,
              ),
          ];
        case queueId:
          final items = await db
              .watchEpisodeWindow(queuedOnly: true, limit: _browseLimit)
              .first;
          return _episodeRows(items, showPodcast: true);
        case unreadId:
          final items = await db
              .watchEpisodeWindow(unreadOnly: true, limit: _browseLimit)
              .first;
          return _episodeRows(items, showPodcast: true);
        case downloadsId:
          final items = await db
              .watchEpisodeWindow(downloadsOnly: true, limit: _browseLimit)
              .first;
          return _episodeRows(items, showPodcast: true);
        default:
          if (!parentId.startsWith(podcastPrefix)) return const [];
          final id = int.tryParse(parentId.substring(podcastPrefix.length));
          if (id == null) return const [];
          final items = await db
              .watchEpisodeWindow(
                podcastId: id,
                limit: _podcastLimit,
                oldestFirst: _oldestFirst(id),
              )
              .first;
          return _episodeRows(items);
      }
    } catch (error, stack) {
      debugPrint('Android Auto catalogue: $error\n$stack');
      return const [];
    }
  }

  Future<Map<String, Object?>?> _item(String mediaId) async {
    final id = _episodeId(mediaId);
    if (id == null) return null;
    final entry = await _ref.read(databaseProvider).getEpisode(id);
    if (entry == null) return null;
    return _episodeRows([entry], showPodcast: true).first;
  }

  Future<Map<String, Object?>> _customAction(
    String action,
    String mediaId,
  ) async {
    if (action == 'downloaded') {
      return const {'message': 'Déjà téléchargé'};
    }
    if (action != 'download') return const {};
    final id = _episodeId(mediaId);
    if (id == null) return const {'message': 'Épisode introuvable'};
    final entry = await _ref.read(databaseProvider).getEpisode(id);
    if (entry == null) return const {'message': 'Épisode introuvable'};
    if (entry.episode.downloadPath != null) {
      return const {'message': 'Déjà téléchargé', 'refresh': true};
    }
    final waiting = _ref.read(downloadWaitingIdsProvider).contains(id);
    final running = _ref.read(downloadProgressProvider).containsKey(id);
    if (!waiting && !running) {
      unawaited(
        _ref.read(downloadProgressProvider.notifier).download(entry.episode),
      );
    }
    unawaited(_refreshVisible());
    return const {'message': 'Téléchargement lancé', 'refresh': true};
  }

  Future<void> _playFromMediaId(String mediaId) async {
    final id = _episodeId(mediaId);
    if (id == null) return;
    final entry = await _ref.read(databaseProvider).getEpisode(id);
    if (entry == null) return;
    final parent = _browseParent;
    final browsedPodcast = parent.startsWith(podcastPrefix)
        ? int.tryParse(parent.substring(podcastPrefix.length))
        : null;
    final source = autoPlaybackSource(
      parentId: parent,
      fallbackPodcastId: entry.podcast.id,
      oldestFirst: _oldestFirst(browsedPodcast ?? entry.podcast.id),
    );
    await _ref.read(playerProvider.notifier).playEntry(entry, source: source);
  }

  bool _oldestFirst(int podcastId) {
    return _ref
            .read(sharedPreferencesProvider)
            .getBool(podcastListReversedKey(podcastId)) ??
        false;
  }

  Future<void> _refreshVisible() async {
    if (!_supported || !_bound || _visibleParents.isEmpty) return;
    for (final parentId in List<String>.of(_visibleParents)) {
      if (parentId == rootId) continue;
      try {
        await _toHost.invokeMethod<void>('notifyChildren', parentId);
      } on MissingPluginException {
        return;
      } catch (error, stack) {
        debugPrint('Android Auto refresh: $error\n$stack');
      }
    }
  }

  Future<void> _skipCurrentSegment() async {
    final state = _ref.read(playerProvider);
    final target = _segmentTarget(state);
    if (target == null) return;
    await _ref
        .read(playerProvider.notifier)
        .seek(Duration(milliseconds: target));
  }

  int? _segmentTarget(PlayerUiState state) {
    if (!state.hasEpisode) return null;
    return segmentSkipTargetMs(state.position.inMilliseconds, [
      for (final segment in _segments)
        (startMs: segment.startMs, endMs: segment.endMs),
    ]);
  }

  void _watchSegments(int? episodeId) {
    if (_segmentsEpisodeId == episodeId) return;
    _segmentsEpisodeId = episodeId;
    _segmentSub?.close();
    _segmentSub = null;
    _segments = const [];
    if (episodeId == null) return;
    _segmentSub = _ref.listen(activeSkipSegmentsProvider(episodeId), (_, next) {
      _segments = next.value ?? const [];
      unawaited(_pushPlaybackState(_ref.read(playerProvider)));
    }, fireImmediately: true);
  }

  Future<void> _pushPlaybackState(PlayerUiState state) async {
    if (!_supported || !_bound) return;
    _watchSegments(state.episodeId);
    try {
      await _toHost.invokeMethod<void>('updatePlaybackState', {
        'hasEpisode': state.hasEpisode,
        'playing': state.playing,
        'title': state.title,
        'artist': state.podcastTitle,
        'artworkUri': state.imageUrl,
        'positionMs': state.position.inMilliseconds,
        'durationMs': state.duration.inMilliseconds,
        'skipSegment': _segmentTarget(state) != null,
      });
    } on MissingPluginException {
      // Service Auto pas encore attaché.
    } catch (error, stack) {
      debugPrint('Android Auto sync: $error\n$stack');
    }
  }

  Map<String, Object?> _folder(
    String id,
    String title,
    String subtitle, {
    String? groupTitle,
  }) => {
    'id': id,
    'title': title,
    'subtitle': subtitle,
    'playable': false,
    'groupTitle': ?groupTitle,
  };

  List<Map<String, Object?>> _episodeRows(
    List<EpisodeEntry> items, {
    bool showPodcast = false,
  }) {
    final progress = _ref.read(downloadProgressProvider);
    final waiting = _ref.read(downloadWaitingIdsProvider);
    return [
      for (final entry in items)
        autoEpisodeBrowseRow(
          id: entry.episode.id,
          title: entry.episode.title,
          podcastTitle: entry.podcast.title,
          dateLabel: formatListDate(entry.episode.publishedAt),
          durationSeconds: entry.episode.durationSeconds,
          artworkUri: entry.imageUrl(),
          showPodcast: showPodcast,
          downloaded: entry.episode.downloadPath != null,
          played: entry.episode.played,
          playedFraction: _listenFraction(entry.episode),
          downloadProgress: progress[entry.episode.id],
          downloadWaiting: waiting.contains(entry.episode.id),
        ),
    ];
  }

  double? _listenFraction(Episode episode) {
    if (episode.played) return null;
    final durationMs = (episode.durationSeconds ?? 0) * 1000;
    if (durationMs <= 0 || episode.positionMs <= 0) return null;
    final fraction = episode.positionMs / durationMs;
    if (fraction <= 0) return null;
    return fraction > 1 ? 1 : fraction;
  }

  int? _episodeId(String mediaId) {
    if (!mediaId.startsWith(episodePrefix)) return null;
    return int.tryParse(mediaId.substring(episodePrefix.length));
  }
}

final androidAutoBridgeProvider = Provider<AndroidAutoBridge>((ref) {
  final bridge = AndroidAutoBridge(ref);
  bridge.bind();
  ref.onDispose(bridge.dispose);
  return bridge;
});
