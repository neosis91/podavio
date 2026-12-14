import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/player/android_auto_bridge.dart';

void main() {
  test('Android Auto browse root ids are stable', () {
    expect(AndroidAutoBridge.rootId, 'root');
    expect(AndroidAutoBridge.queueId, 'queue');
    expect(AndroidAutoBridge.unreadId, 'unread');
    expect(AndroidAutoBridge.downloadsId, 'downloads');
    expect(AndroidAutoBridge.podcastPrefix, 'podcast:');
    expect(AndroidAutoBridge.episodePrefix, 'episode:');
  });

  test('skip target leaves the segment under the playhead', () {
    const spans = [
      (startMs: 0, endMs: 30000),
      (startMs: 30200, endMs: 31000),
      (startMs: 120000, endMs: 150000),
    ];
    expect(segmentSkipTargetMs(10000, spans), 31000);
    expect(segmentSkipTargetMs(30500, spans), 31000);
    expect(segmentSkipTargetMs(130000, spans), 150000);
    expect(segmentSkipTargetMs(80000, spans), isNull);
    expect(segmentSkipTargetMs(31000, spans), isNull);
  });

  test('subscription row opens that podcast', () {
    final row = autoPodcastBrowseRow(
      id: 3,
      title: 'La série',
      artworkUri: 'https://cdn.example/show.jpg',
      groupTitle: 'Abonnements',
    );
    expect(row['id'], 'podcast:3');
    expect(row['playable'], isFalse);
    expect(row.containsKey('grid'), isFalse);
    expect(row['groupTitle'], 'Abonnements');
    expect(row['artworkUri'], 'https://cdn.example/show.jpg');
    expect(row.containsKey('subtitle'), isFalse);

    final local = autoPodcastBrowseRow(
      id: 4,
      title: 'Local',
      artworkUri: '/data/cover.jpg',
    );
    expect(local.containsKey('artworkUri'), isFalse);
  });

  test('episode row exposes download, progress, and remote art', () {
    final remote = autoEpisodeBrowseRow(
      id: 7,
      title: 'Pilot',
      podcastTitle: 'Show',
      dateLabel: '12 déc.',
      durationSeconds: 125,
      artworkUri: 'https://cdn.example/cover.jpg',
      showPodcast: true,
    );
    expect(remote['id'], 'episode:7');
    expect(remote['actions'], ['download']);
    expect(remote['subtitle'], 'Show · 12 déc. · 2:05');
    expect(remote['artworkUri'], 'https://cdn.example/cover.jpg');
    expect(remote.containsKey('downloadProgress'), isFalse);

    final localArt = autoEpisodeBrowseRow(
      id: 8,
      title: 'Deux',
      podcastTitle: 'Show',
      artworkUri: '/data/cover.jpg',
    );
    expect(localArt.containsKey('artworkUri'), isFalse);

    final downloading = autoEpisodeBrowseRow(
      id: 9,
      title: 'Trois',
      podcastTitle: 'Show',
      downloadProgress: 0.42,
      downloaded: false,
    );
    expect(downloading['downloadProgress'], closeTo(0.42, 0.001));
    expect(downloading['subtitle'], contains('Téléchargement 42 %'));
    expect(downloading.containsKey('actions'), isFalse);

    final done = autoEpisodeBrowseRow(
      id: 10,
      title: 'Quatre',
      podcastTitle: 'Show',
      downloaded: true,
      played: true,
      playedFraction: 0.5,
    );
    expect(done['actions'], ['downloaded']);
    expect(done['subtitle'], contains('Téléchargé'));
    expect(done['played'], isTrue);
    expect(done.containsKey('playedFraction'), isFalse);
  });
}
