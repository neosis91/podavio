import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:podavio/data/asr_models.dart';
import 'package:podavio/data/providers.dart';
import 'package:podavio/data/transcript_parser.dart';
import 'package:podavio/l10n/l10n.dart';
import 'package:podavio/player/player_controller.dart';
import 'package:podavio/ui/player/player_controls.dart';
import 'package:podavio/ui/player/player_scaffold.dart';
import 'package:podavio/ui/player/transcript_panel.dart';
import 'package:podavio/ui/player/transcript_lines.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  testWidgets('preview card keeps the active line centered', (tester) async {
    var heardMs = 500;

    Future<void> pumpCard() {
      return tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 360,
              child: TranscriptLines(
                cues: cues,
                heardMs: heardMs,
                following: true,
                preview: true,
                showTimes: false,
                onFollowingChanged: (_) {},
              ),
            ),
          ),
        ),
      );
    }

    void expectCentered(int index) {
      final line = tester.getRect(
        find.byKey(ValueKey('transcript-line-$index')),
      );
      final view = tester.getRect(find.byType(ListView));
      expect(
        (line.center.dy - view.center.dy).abs(),
        lessThan(4),
        reason: 'line $index should sit in the middle of the card list',
      );
    }

    await pumpCard();
    await tester.pumpAndSettle();
    expectCentered(0);

    heardMs = 3500;
    await pumpCard();
    await tester.pumpAndSettle();
    expectCentered(3);

    heardMs = 7500;
    await pumpCard();
    await tester.pumpAndSettle();
    expectCentered(7);
  });

  testWidgets('dragging the preview card pauses following', (tester) async {
    var following = true;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 360,
            child: TranscriptLines(
              cues: cues,
              heardMs: 3500,
              following: following,
              preview: true,
              showTimes: false,
              onFollowingChanged: (value) => following = value,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.drag(find.byType(ListView), const Offset(0, -160));
    await tester.pumpAndSettle();
    expect(following, isFalse);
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
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: size,
            textScaler: TextScaler.linear(textScale),
          ),
          child: Scaffold(
            body: Builder(
              builder: (context) {
                return PlayerTranscriptScroll(
                  player: const ColoredBox(
                    key: ValueKey('player-page'),
                    color: Color(0xFF222222),
                    child: Center(child: Text('player-page')),
                  ),
                  card: SizedBox(
                    key: const ValueKey('transcript-card'),
                    height: transcriptPreviewCardHeight(context),
                    child: const Text('transcript-card'),
                  ),
                  onDragUpdate: (details) {
                    collapseDeltas.add(details.primaryDelta ?? 0);
                  },
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  void expectCardPeek(WidgetTester tester) {
    final viewport = tester.getRect(
      find.byKey(const ValueKey('player-transcript-scroll')),
    );
    final player = tester.getRect(find.byKey(const ValueKey('player-page')));
    final card = tester.getRect(find.byKey(const ValueKey('transcript-card')));
    final peek = viewport.bottom - card.top;
    expect(peek, inInclusiveRange(48, 96));
    expect(card.top, greaterThan(player.bottom));
    expect(player.bottom, lessThan(viewport.bottom));
    expect(tester.takeException(), isNull);
  }

  testWidgets('phone player peeks the transcript card on the first screen', (
    tester,
  ) async {
    final collapseDeltas = <double>[];
    await pumpPlayerScroll(
      tester,
      size: const Size(390, 844),
      collapseDeltas: collapseDeltas,
    );

    expectCardPeek(tester);

    await tester.drag(
      find.byKey(const ValueKey('player-transcript-scroll')),
      const Offset(0, -280),
    );
    await tester.pumpAndSettle();
    final viewport = tester.getRect(
      find.byKey(const ValueKey('player-transcript-scroll')),
    );
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('transcript-card'))).dy,
      lessThan(viewport.bottom - 96),
    );
    expect(collapseDeltas, isEmpty);
  });

  testWidgets('phone player still peeks the card with larger text', (
    tester,
  ) async {
    final collapseDeltas = <double>[];
    await pumpPlayerScroll(
      tester,
      size: const Size(390, 844),
      collapseDeltas: collapseDeltas,
      textScale: 1.6,
    );
    expectCardPeek(tester);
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

    expectCardPeek(tester);

    await tester.drag(
      find.byKey(const ValueKey('player-transcript-scroll')),
      const Offset(0, -280),
    );
    await tester.pumpAndSettle();
    final viewport = tester.getRect(
      find.byKey(const ValueKey('player-transcript-scroll')),
    );
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('transcript-card'))).dy,
      lessThan(viewport.bottom - 96),
    );
  });

  testWidgets('transcript card is tall enough for several lines', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late double height;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              height = transcriptPreviewCardHeight(context);
              final style = Theme.of(context).textTheme.headlineSmall
                  ?.copyWith(height: 1.35, fontWeight: FontWeight.w700);
              return Align(
                alignment: Alignment.topCenter,
                child: SizedBox(
                  key: const ValueKey('transcript-card'),
                  width: 358,
                  height: height,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: 56, child: Text('Transcript')),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (var i = 0; i < 7; i++)
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 10,
                                  ),
                                  child: Text('Line $i', style: style),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(height, greaterThan(320));
    expect(
      tester.getSize(find.byKey(const ValueKey('transcript-card'))).height,
      height,
    );
    expect(find.text('Line 6'), findsOneWidget);
    expect(tester.takeException(), isNull);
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

  Future<double> pumpInline(
    WidgetTester tester, {
    required Size size,
    required String text,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: size,
            textScaler: TextScaler.linear(textScale),
          ),
          child: Scaffold(
            body: TranscriptInlineBanner(
              text: text,
              startMs: 0,
              endMs: 4000,
              heardMs: 0,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final box = tester.getSize(
      find.byKey(const ValueKey('transcript-inline-box')),
    );
    final texts = tester.widgetList<Text>(find.byType(Text));
    for (final widget in texts) {
      expect(widget.overflow, isNot(TextOverflow.ellipsis));
      expect(widget.maxLines, isNull);
      final size = widget.style?.fontSize;
      if (size != null) {
        expect(size, greaterThanOrEqualTo(16));
      }
    }
    if (text.isNotEmpty) {
      final visible = texts.map((widget) => widget.data ?? '').join();
      expect(text.contains(visible.trim()) || visible.contains(text), isTrue);
      final textSize = tester.getSize(find.byType(Text).first);
      expect(textSize.height, lessThanOrEqualTo(box.height + 0.5));
    }
    final render = tester.renderObject<RenderBox>(
      find.byKey(const ValueKey('transcript-inline-box')),
    );
    expect(render.size.height, box.height);
    expect(tester.takeException(), isNull);
    return box.height;
  }

  testWidgets('inline line height stays fixed on a phone', (tester) async {
    const size = Size(390, 844);
    final empty = await pumpInline(tester, size: size, text: '');
    final short = await pumpInline(tester, size: size, text: 'Short line');
    final shortStyle = tester.widget<Text>(find.text('Short line')).style;
    expect(shortStyle?.fontSize, 20);
    final long = await pumpInline(
      tester,
      size: size,
      text: List.filled(48, 'spoken').join(' '),
    );
    expect(short, empty);
    expect(long, empty);
  });

  testWidgets('inline line stays readable on a small phone with larger text', (
    tester,
  ) async {
    const size = Size(360, 640);
    final empty = await pumpInline(
      tester,
      size: size,
      text: '',
      textScale: 1.3,
    );
    final short = await pumpInline(
      tester,
      size: size,
      text: 'Short line',
      textScale: 1.3,
    );
    final long = await pumpInline(
      tester,
      size: size,
      text: List.filled(48, 'spoken').join(' '),
      textScale: 1.3,
    );
    expect(short, empty);
    expect(long, empty);
  });

  testWidgets('small phone still peeks the card with larger text', (
    tester,
  ) async {
    final collapseDeltas = <double>[];
    await pumpPlayerScroll(
      tester,
      size: const Size(360, 640),
      collapseDeltas: collapseDeltas,
      textScale: 1.3,
    );
    expectCardPeek(tester);
  });

  testWidgets('full player stays at the top until the user scrolls', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var open = true;
    var episodeId = 1;
    var heardMs = 1500;

    Widget player() {
      return MaterialApp(
        home: Scaffold(
          body: open
              ? PlayerTranscriptScroll(
                  episodeId: episodeId,
                  player: const ColoredBox(
                    key: ValueKey('player-page'),
                    color: Color(0xFF222222),
                    child: Center(child: Text('player-page')),
                  ),
                  card: SizedBox(
                    key: const ValueKey('transcript-card'),
                    height: 360,
                    child: TranscriptLines(
                      cues: cues,
                      heardMs: heardMs,
                      following: true,
                      preview: true,
                      showTimes: false,
                      onFollowingChanged: (_) {},
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      );
    }

    double outerOffset() {
      final playerTop = tester.getTopLeft(
        find.byKey(const ValueKey('player-page')),
      );
      final viewportTop = tester.getTopLeft(
        find.byKey(const ValueKey('player-transcript-scroll')),
      );
      return viewportTop.dy - playerTop.dy;
    }

    await tester.pumpWidget(player());
    await tester.pumpAndSettle();
    expect(outerOffset(), 0);

    heardMs = 5500;
    await tester.pumpWidget(player());
    await tester.pumpAndSettle();
    expect(outerOffset(), 0);

    await tester.drag(
      find.byKey(const ValueKey('player-transcript-scroll')),
      const Offset(0, -220),
    );
    await tester.pumpAndSettle();
    expect(outerOffset(), greaterThan(0));

    open = false;
    await tester.pumpWidget(player());
    await tester.pumpAndSettle();
    open = true;
    heardMs = 2500;
    await tester.pumpWidget(player());
    await tester.pumpAndSettle();
    expect(outerOffset(), 0);

    await tester.drag(
      find.byKey(const ValueKey('player-transcript-scroll')),
      const Offset(0, -220),
    );
    await tester.pumpAndSettle();
    expect(outerOffset(), greaterThan(0));

    episodeId = 2;
    await tester.pumpWidget(player());
    await tester.pumpAndSettle();
    expect(outerOffset(), 0);
  });

  testWidgets('preview card lines are large enough to read', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 420,
            child: TranscriptLines(
              cues: cues,
              heardMs: 1500,
              following: false,
              preview: true,
              showTimes: false,
              onFollowingChanged: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final current = DefaultTextStyle.of(
      tester.element(find.text('Second line')),
    ).style;
    final later = DefaultTextStyle.of(tester.element(find.text('Fifth line')))
        .style;
    expect(current.fontSize, greaterThan(later.fontSize!));
    expect(later.fontSize, greaterThanOrEqualTo(16));
    expect(current.fontWeight, FontWeight.w700);
    expect(tester.takeException(), isNull);
  });

  testWidgets('inline line height stays fixed on desktop with larger text', (
    tester,
  ) async {
    const size = Size(1280, 800);
    final empty = await pumpInline(
      tester,
      size: size,
      text: '',
      textScale: 1.6,
    );
    final short = await pumpInline(
      tester,
      size: size,
      text: 'Short line',
      textScale: 1.6,
    );
    final long = await pumpInline(
      tester,
      size: size,
      text: List.filled(60, 'spoken').join(' '),
      textScale: 1.6,
    );
    expect(short, empty);
    expect(long, empty);
  });

  testWidgets('full player controls have no transcript button', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          playerProvider.overrideWith(_StubPlayer.new),
          hasNextInQueueProvider.overrideWith((ref) => Stream.value(false)),
        ],
        child: const MaterialApp(
          home: InterfaceLocale(
            locale: Locale('en'),
            child: Scaffold(body: PlayerTransport()),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byIcon(Icons.subject), findsNothing);
    expect(find.byTooltip('Transcript'), findsNothing);
    expect(find.byTooltip('Notes'), findsOneWidget);
    expect(find.byTooltip('Audio effects'), findsOneWidget);
    expect(find.byTooltip('Queue'), findsOneWidget);
  });

  testWidgets('automatic fallback shows the model and a download hint', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          downloadedAsrModelsProvider.overrideWith(
            (ref) async => [whisperModelId],
          ),
        ],
        child: const MaterialApp(
          home: InterfaceLocale(
            locale: Locale('en'),
            child: Scaffold(body: TranscriptModelNote(language: 'fr')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('transcript-model-label')),
      findsOneWidget,
    );
    expect(find.text('Whisper small (int8)'), findsOneWidget);
    expect(find.byKey(const ValueKey('transcript-model-hint')), findsOneWidget);
    expect(
      find.text('Download Parakeet TDT 0.6B v3 (int8) for this language.'),
      findsOneWidget,
    );
  });
}

class _StubPlayer extends PlayerNotifier {
  @override
  PlayerUiState build() => const PlayerUiState();
}
