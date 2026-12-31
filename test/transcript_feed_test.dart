import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/transcript_feed.dart';

void main() {
  test('reads podcast:transcript tags from each item', () {
    const xml = '''
<?xml version="1.0"?>
<rss xmlns:podcast="https://podcastindex.org/namespace/1.0">
  <channel>
    <title>Show</title>
    <language>fr</language>
    <item>
      <guid>ep-1</guid>
      <enclosure url="https://cdn.example/ep1.mp3" type="audio/mpeg"/>
      <podcast:transcript url="https://cdn.example/ep1.vtt" type="text/vtt" language="fr"/>
      <podcast:transcript url="https://cdn.example/ep1.json" type="application/json" language="fr"/>
    </item>
    <item>
      <guid>ep-2</guid>
      <enclosure url="https://cdn.example/ep2.mp3" type="audio/mpeg"/>
    </item>
  </channel>
</rss>
''';
    final byKey = parsePodcastTranscriptsByItem(xml);
    expect(byKey['ep-1'], hasLength(2));
    expect(byKey['https://cdn.example/ep1.mp3'], hasLength(2));
    expect(byKey.containsKey('ep-2'), isFalse);
    final chosen = pickPreferredTranscript(byKey['ep-1']!, language: 'fr-FR');
    expect(chosen?.url, 'https://cdn.example/ep1.json');
  });

  test('round-trips stored transcript refs', () {
    const refs = [
      FeedTranscriptRef(
        url: 'https://cdn.example/a.srt',
        type: 'application/srt',
        language: 'en',
      ),
    ];
    final decoded = decodeFeedTranscripts(encodeFeedTranscripts(refs));
    expect(decoded.single.url, refs.single.url);
    expect(decoded.single.language, 'en');
  });
}
