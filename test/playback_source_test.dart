import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/player/playback_source.dart';

void main() {
  test('a podcast queue matches the page, newest episode first', () {
    final source = PlaybackSource.podcast(7);
    expect(source.query.podcastId, 7);
    expect(source.query.oldestFirst, isFalse);
    expect(source.query.paginated, isFalse);
  });

  test('a reversed podcast page keeps the oldest episode first', () {
    final source = PlaybackSource.podcast(7, oldestFirst: true);
    expect(source.query.oldestFirst, isTrue);
  });

  test('android auto follows the folder that was open', () {
    expect(
      autoPlaybackSource(
        parentId: 'queue',
        fallbackPodcastId: 4,
        oldestFirst: false,
      ),
      PlaybackSource.queue,
    );
    final show = autoPlaybackSource(
      parentId: 'podcast:4',
      fallbackPodcastId: 9,
      oldestFirst: true,
    );
    expect(show.query.podcastId, 4);
    expect(show.query.oldestFirst, isTrue);
    expect(
      autoPlaybackSource(
        parentId: 'unread',
        fallbackPodcastId: 4,
        oldestFirst: false,
      ).query.unreadOnly,
      isTrue,
    );
    expect(
      autoPlaybackSource(
        parentId: 'root',
        fallbackPodcastId: 4,
        oldestFirst: false,
      ).query.podcastId,
      4,
    );
  });
}
