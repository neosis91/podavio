import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/player/playback_order.dart';

void main() {
  test('play next sits immediately after the current episode', () {
    final order = orderedPlayback(
      items: const ['recent', 'middle', 'old'],
      idOf: (item) => item.hashCode,
      playNext: PlayNext(
        afterEpisodeId: 'recent'.hashCode,
        episodeIds: ['old'.hashCode],
      ),
      inserted: const ['old'],
    );
    expect(order, ['recent', 'old', 'middle']);
  });

  test('a second play next jumps ahead of the previous one', () {
    final first = const PlayNext(
      afterEpisodeId: 1,
      episodeIds: [4],
    );
    expect(first.add(5).episodeIds, [5, 4]);
  });

  test('an unknown anchor places play next at the front', () {
    final order = orderedPlayback(
      items: const [1, 2, 3],
      idOf: (item) => item,
      playNext: const PlayNext(afterEpisodeId: 9, episodeIds: [8]),
      inserted: const [8],
    );
    expect(order, [8, 1, 2, 3]);
  });
}
