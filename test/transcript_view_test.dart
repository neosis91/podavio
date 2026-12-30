import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:podavio/data/transcript_parser.dart';
import 'package:podavio/l10n/l10n.dart';
import 'package:podavio/ui/player/player_scaffold.dart';
import 'package:podavio/ui/player/transcript_lines.dart';

void main() {
  const cues = [
    TranscriptCue(startMs: 0, endMs: 1000, text: 'Opening line'),
    TranscriptCue(startMs: 1000, endMs: 2000, text: 'Second line'),
    TranscriptCue(startMs: 2000, endMs: 3000, text: 'Third line'),
    TranscriptCue(startMs: 3000, endMs: 4000, text: 'Fourth line'),
    TranscriptCue(startMs: 4000, endMs: 5000, text: 'Fifth line'),
    TranscriptCue(startMs: 5000, endMs: 6000, text: 'Sixth line'),
    TranscriptCue(startMs: 6000, endMs: 7000, text: 'Seventh line'),
    TranscriptCue(startMs: 7000, endMs: 8000, text: 'Eighth line'),
  ];

  Future<void> pumpLines(
    WidgetTester tester, {
    required int heardMs,
    required bool following,
    required ValueChanged<bool> onFollowingChanged,
    ValueChanged<int>? onSeek,
  }) {
    return tester.pumpWidget(
      MaterialApp(
        home: InterfaceLocale(
          locale: const Locale('en'),
          child: Scaffold(
            body: SizedBox(
              height: 240,
              child: TranscriptLines(
                cues: cues,
                heardMs: heardMs,
                following: following,
                onFollowingChanged: onFollowingChanged,
                onSeek: onSeek,
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('tapping a timed line seeks to its start', (tester) async {
    int? sought;
    await pumpLines(
      tester,
      heardMs: 0,
      following: true,
      onFollowingChanged: (_) {},
      onSeek: (startMs) => sought = startMs,
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('transcript-line-2')));
    expect(sought, 2000);
  });

  testWidgets('a user drag pauses following and resume restores it', (
    tester,
  ) async {
    var following = true;
    await pumpLines(
      tester,
      heardMs: 0,
      following: following,
      onFollowingChanged: (value) => following = value,
    );
    await tester.pumpAndSettle();

    await tester.drag(find.byType(ListView), const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(following, isFalse);

    await tester.pumpWidget(
      MaterialApp(
        home: InterfaceLocale(
          locale: const Locale('en'),
          child: Scaffold(
            body: TranscriptResumeButton(onPressed: () => following = true),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('transcript-resume')));
    expect(following, isTrue);
    expect(find.text('Resume following'), findsOneWidget);
  });

  testWidgets('the current line is brighter than the lines around it', (
    tester,
  ) async {
    await pumpLines(
      tester,
      heardMs: 1500,
      following: true,
      onFollowingChanged: (_) {},
    );
    await tester.pumpAndSettle();

    final current = tester.widget<Text>(find.text('Second line'));
    final other = tester.widget<Text>(find.text('Fifth line'));
    final currentStyle = DefaultTextStyle.of(
      tester.element(find.text('Second line')),
    ).style;
    final otherStyle = DefaultTextStyle.of(
      tester.element(find.text('Fifth line')),
    ).style;
    expect(current.data, 'Second line');
    expect(other.data, 'Fifth line');
    expect(currentStyle.color!.a, greaterThan(otherStyle.color!.a));
    expect(currentStyle.fontWeight, FontWeight.w700);
  });

  Future<void> pumpPlayerScroll(
    WidgetTester tester, {
    required Size size,
    required List<double> collapseDeltas,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlayerTranscriptScroll(
            player: const ColoredBox(
              color: Color(0xFF222222),
              child: Center(child: Text('player-page')),
            ),
            card: const SizedBox(
              key: ValueKey('transcript-card'),
              height: 220,
              child: Text('transcript-card'),
            ),
            onDragUpdate: (details) {
              collapseDeltas.add(details.primaryDelta ?? 0);
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('phone player keeps the transcript card below the first screen', (
    tester,
  ) async {
    final collapseDeltas = <double>[];
    await pumpPlayerScroll(
      tester,
      size: const Size(390, 844),
      collapseDeltas: collapseDeltas,
    );

    final viewport = tester.getRect(
      find.byKey(const ValueKey('player-transcript-scroll')),
    );
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('transcript-card'))).dy,
      greaterThanOrEqualTo(viewport.bottom - 1),
    );

    await tester.drag(
      find.byKey(const ValueKey('player-transcript-scroll')),
      const Offset(0, -280),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('transcript-card'))).dy,
      lessThan(viewport.bottom),
    );
    expect(collapseDeltas, isEmpty);
  });

  testWidgets('desktop player reveals the transcript card after scrolling', (
    tester,
  ) async {
    final collapseDeltas = <double>[];
    await pumpPlayerScroll(
      tester,
      size: const Size(1280, 800),
      collapseDeltas: collapseDeltas,
    );

    final viewport = tester.getRect(
      find.byKey(const ValueKey('player-transcript-scroll')),
    );
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('transcript-card'))).dy,
      greaterThanOrEqualTo(viewport.bottom - 1),
    );

    await tester.drag(
      find.byKey(const ValueKey('player-transcript-scroll')),
      const Offset(0, -280),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('transcript-card'))).dy,
      lessThan(viewport.bottom),
    );
  });

  testWidgets('dragging down at the top of the player still collapses it', (
    tester,
  ) async {
    final collapseDeltas = <double>[];
    await pumpPlayerScroll(
      tester,
      size: const Size(390, 844),
      collapseDeltas: collapseDeltas,
    );

    await tester.drag(
      find.byKey(const ValueKey('player-transcript-scroll')),
      const Offset(0, 120),
    );
    await tester.pumpAndSettle();
    expect(collapseDeltas, isNotEmpty);
    expect(collapseDeltas.reduce((a, b) => a + b), greaterThan(0));
  });
}
