import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/app_database.dart';
import 'package:podavio/data/skip_segments.dart';
import 'package:podavio/ui/podcast/segment_editor_page.dart';

void main() {
  testWidgets('the strip lists this episode without a new passage', (
    tester,
  ) async {
    SkipSegment segment(int id, int startMs) {
      return SkipSegment(
        id: id,
        episodeId: 10,
        startMs: startMs,
        endMs: startMs + 7000,
        kind: SkipSegmentKind.ad,
        source: SkipSegmentSource.manual,
        matches: 1,
      );
    }

    SkipSegment? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EpisodePassageSelect(
            passages: [
              PodcastPassageRow(
                segment: segment(1, 1000),
                episodeTitle: 'Un',
                label: 'Spot radio',
              ),
              PodcastPassageRow(
                segment: segment(2, 20000),
                episodeTitle: 'Un',
                label: null,
              ),
            ],
            creating: false,
            selectedId: 1,
            onSelect: (segment) => picked = segment,
          ),
        ),
      ),
    );

    expect(find.text('Spot radio'), findsOneWidget);
    expect(find.text('Un'), findsNothing);
    expect(find.text('Nouvelle portion'), findsNothing);
    expect(find.text('Publicité'), findsOneWidget);
    expect(find.byKey(const Key('episode-passage-1')), findsOneWidget);
    expect(find.byKey(const Key('episode-passage-2')), findsOneWidget);

    await tester.tap(find.text('Publicité'));
    await tester.pumpAndSettle();
    expect(picked?.id, 2);
  });

  testWidgets('the toolbar saves, deletes and starts a passage', (
    tester,
  ) async {
    var created = 0;
    var saved = 0;
    var deleted = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SegmentEditorToolbar(
            onCreate: () => created++,
            onCancel: () {},
            onSave: () => saved++,
            onDelete: () => deleted++,
          ),
        ),
      ),
    );

    expect(find.text('Nouvelle portion'), findsOneWidget);
    expect(find.text('Annuler'), findsOneWidget);
    expect(find.text('Enregistrer'), findsOneWidget);
    expect(find.text('Supprimer'), findsOneWidget);

    await tester.tap(find.byKey(const Key('segment-toolbar-create')));
    await tester.tap(find.byKey(const Key('segment-toolbar-save')));
    await tester.tap(find.byKey(const Key('segment-toolbar-delete')));
    await tester.pump();
    expect(created, 1);
    expect(saved, 1);
    expect(deleted, 1);
  });

  testWidgets('only the actions that apply are shown', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SegmentEditorToolbar(
            onCreate: _noop,
            onCancel: null,
            onSave: null,
            onDelete: null,
          ),
        ),
      ),
    );

    expect(find.byKey(const Key('segment-toolbar-create')), findsOneWidget);
    expect(find.byKey(const Key('segment-toolbar-cancel')), findsNothing);
    expect(find.byKey(const Key('segment-toolbar-save')), findsNothing);
    expect(find.byKey(const Key('segment-toolbar-delete')), findsNothing);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SegmentEditorToolbar(
            onCreate: null,
            onCancel: _noop,
            onSave: _noop,
            onDelete: null,
          ),
        ),
      ),
    );
    expect(find.byKey(const Key('segment-toolbar-create')), findsNothing);
    expect(find.text('Annuler'), findsOneWidget);
    expect(find.text('Enregistrer'), findsOneWidget);
    expect(find.byKey(const Key('segment-toolbar-delete')), findsNothing);
  });
}

void _noop() {}
