import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'app_database.dart';
import 'feed_service.dart';
import 'http_auth.dart';
import 'transcript_feed.dart';
import 'transcript_parser.dart';

/// Charge le fichier de transcription du flux, une fois la vue ouverte.
class TranscriptLoader {
  TranscriptLoader(this._database);

  final AppDatabase _database;
  final _inflight = <int, Future<void>>{};
  final _failedAt = <int, DateTime>{};
  static const _retryBackoff = Duration(minutes: 5);

  bool recentlyFailed(int episodeId) {
    final failedAt = _failedAt[episodeId];
    if (failedAt == null) return false;
    return DateTime.now().difference(failedAt) < _retryBackoff;
  }

  Future<void> ensureFeedTranscript(int episodeId) {
    final inflight = _inflight[episodeId];
    if (inflight != null) return inflight;
    final future = _ensure(episodeId).whenComplete(() {
      _inflight.remove(episodeId);
    });
    _inflight[episodeId] = future;
    return future;
  }

  Future<void> _ensure(int episodeId) async {
    try {
      await _load(episodeId);
    } catch (error, stack) {
      debugPrint('Transcript: $error\n$stack');
    }
  }

  Future<void> _load(int episodeId) async {
    final episode = await _database.episodeById(episodeId);
    if (episode == null) return;
    final existing = await _database.transcriptCues(episodeId);
    if (existing.isNotEmpty && episode.transcriptFetched) return;
    final refs = decodeFeedTranscripts(episode.transcriptsJson);
    if (refs.isEmpty) {
      if (!episode.transcriptFetched) {
        await _database.markTranscriptFetched(episodeId);
      }
      return;
    }
    if (episode.transcriptFetched && existing.isNotEmpty) return;
    final failedAt = _failedAt[episodeId];
    if (failedAt != null &&
        DateTime.now().difference(failedAt) < _retryBackoff) {
      return;
    }
    final podcast = await _database.getPodcast(episode.podcastId);
    final chosen = pickPreferredTranscript(refs, language: podcast?.language);
    if (chosen == null) {
      await _database.markTranscriptFetched(episodeId);
      return;
    }
    try {
      final headers = podcastRequestHeaders(
        userAgent: podavioUserAgent,
        username: podcast?.authUsername,
        password: podcast?.authPassword,
      );
      final response = headers.containsKey('Authorization')
          ? await getKeepingAuthorization(
              Uri.parse(chosen.url),
              headers: headers,
              timeout: const Duration(seconds: 25),
            )
          : await http
                .get(Uri.parse(chosen.url), headers: headers)
                .timeout(const Duration(seconds: 25));
      if (response.statusCode != 200) {
        throw Exception('Transcript HTTP ${response.statusCode}');
      }
      final cues = parseTranscript(
        body: response.body,
        type: chosen.type ?? response.headers['content-type'],
        url: chosen.url,
      );
      final durationMs = (episode.durationSeconds ?? 0) * 1000;
      await _database.replaceFeedTranscript(
        episodeId: episodeId,
        durationMs: durationMs > 0
            ? durationMs
            : (cues.isEmpty
                  ? 0
                  : cues
                        .map((cue) => cue.endMs)
                        .reduce((a, b) => a > b ? a : b)),
        language: chosen.language ?? podcast?.language,
        cues: [
          for (var i = 0; i < cues.length; i++)
            EpisodeTranscriptCuesCompanion.insert(
              episodeId: episodeId,
              startMs: cues[i].startMs,
              endMs: cues[i].endMs,
              body: cues[i].text,
              sortIndex: Value(i),
              timed: Value(cues[i].timed),
            ),
        ],
      );
      _failedAt.remove(episodeId);
    } catch (_) {
      _failedAt[episodeId] = DateTime.now();
      await _database.upsertTranscriptMeta(
        episodeId: episodeId,
        source: 'feed',
        status: 'error',
        language: chosen.language ?? podcast?.language,
        error: 'fetch-failed',
      );
    }
  }
}
