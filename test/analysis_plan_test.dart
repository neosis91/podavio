import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/analysis_plan.dart';
import 'package:podavio/data/app_database.dart';
import 'package:podavio/data/models.dart';

void main() {
  test('log-mel plan loads envelopes only for episodes it will snap', () {
    final ids = logMelPlanEpisodeIds({
      'jingles': [
        {
          'hits': [
            {'episodeId': 4},
            {'episodeId': 4},
            {'episodeId': 9},
          ],
        },
      ],
      'refinements': [
        {'episodeId': 7},
        {'templateId': 3},
      ],
      'spans': [
        {'episodeId': 2},
      ],
      'postAd': [
        {'episodeId': 9},
      ],
      'learned': [
        {'priorId': 1, 'episodes': 4},
      ],
    });

    expect(ids, {4, 9, 7, 2});
  });

  test('envelope lookup keeps only the requested episodes', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final podcastId = (await database.saveFeed(
      FeedDraft(
        feedUrl: 'https://example.com/feed.xml',
        title: 'Essai',
        author: 'Auteur',
        description: '',
        episodes: [
          EpisodeDraft(
            guid: 'kept',
            title: 'Gardé',
            description: '',
            audioUrl: 'https://example.com/kept.mp3',
          ),
          EpisodeDraft(
            guid: 'other',
            title: 'Autre',
            description: '',
            audioUrl: 'https://example.com/other.mp3',
          ),
          EpisodeDraft(
            guid: 'empty',
            title: 'Vide',
            description: '',
            audioUrl: 'https://example.com/empty.mp3',
          ),
        ],
      ),
    )).podcastId;
    final episodes = await database.watchEpisodes(podcastId: podcastId).first;
    final byTitle = {
      for (final entry in episodes) entry.episode.title: entry.episode.id,
    };
    final kept = byTitle['Gardé']!;
    final other = byTitle['Autre']!;
    final empty = byTitle['Vide']!;
    for (final id in [kept, other, empty]) {
      await database.upsertEpisodeFingerprint(
        episodeId: id,
        data: Uint8List(16),
        hopMicros: 123809,
      );
    }
    await database.setFingerprintEnvelope(kept, Uint8List.fromList([1, 2, 3]));
    await database.setFingerprintEnvelope(other, Uint8List.fromList([9]));
    await database.setFingerprintEnvelope(empty, Uint8List(0));

    expect(await database.fingerprintEnvelopesForEpisodes(const []), isEmpty);
    final loaded = await database.fingerprintEnvelopesForEpisodes([
      kept,
      empty,
    ]);
    expect(loaded.keys, {kept});
    expect(loaded[kept], Uint8List.fromList([1, 2, 3]));
  });
}
