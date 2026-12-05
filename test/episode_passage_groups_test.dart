import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/app_database.dart';
import 'package:podavio/data/skip_segments.dart';
import 'package:podavio/ui/podcast/segment_editor_page.dart';

void main() {
  testWidgets('passages are grouped by episode and show an added name', (
    tester,
  ) async {
    SkipSegment segment(int id, int episodeId) {
      return SkipSegment(
        id: id,
        episodeId: episodeId,
        startMs: 1000,
        endMs: 8000,
        kind: SkipSegmentKind.ad,
        source: SkipSegmentSource.manual,
        matches: 1,
      );
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EpisodePassageGroups(
            passages: [
              PodcastPassageRow(
                segment: segment(1, 10),
                episodeTitle: 'Un',
                label: 'Spot radio',
              ),
              PodcastPassageRow(
                segment: segment(2, 11),
                episodeTitle: 'Deux',
                label: null,
              ),
            ],
            currentEpisodeId: 10,
            selectedId: 1,
            onCurrent: (_) {},
            onOther: (_) {},
          ),
        ),
      ),
    );

    expect(find.text('Un'), findsOneWidget);
    expect(find.text('Deux'), findsOneWidget);
    expect(find.text('Spot radio'), findsOneWidget);
    expect(find.text('Publicité'), findsOneWidget);
    final un = tester.getTopLeft(find.text('Un')).dy;
    final named = tester.getTopLeft(find.text('Spot radio')).dy;
    final deux = tester.getTopLeft(find.text('Deux')).dy;
    final plain = tester.getTopLeft(find.text('Publicité')).dy;
    expect(un, lessThan(named));
    expect(named, lessThan(deux));
    expect(deux, lessThan(plain));
  });
}
