import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/app_database.dart';
import 'package:podavio/data/skip_segments.dart';
import 'package:podavio/ui/podcast/segment_editor_page.dart';

void main() {
  testWidgets('the select lists this episode without a new passage', (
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

    await tester.tap(find.byType(DropdownButtonFormField<int>));
    await tester.pumpAndSettle();

    expect(find.text('Nouvelle portion'), findsNothing);
    expect(find.text('Publicité'), findsOneWidget);
    final field = tester.widget<DropdownButton<int>>(
      find.descendant(
        of: find.byType(DropdownButtonFormField<int>),
        matching: find.byType(DropdownButton<int>),
      ),
    );
    expect(field.items!.map((item) => item.value).toList(), <int>[1, 2]);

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
            onSave: () => saved++,
            onDelete: () => deleted++,
          ),
        ),
      ),
    );

    expect(find.text('Nouvelle portion'), findsOneWidget);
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

  testWidgets('save and delete stay off until a passage can take them', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SegmentEditorToolbar(
            onCreate: _noop,
            onSave: null,
            onDelete: null,
          ),
        ),
      ),
    );

    expect(
      tester
          .widget<FilledButton>(
            find.descendant(
              of: find.byKey(const Key('segment-toolbar-save')),
              matching: find.byType(FilledButton),
            ),
          )
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<TextButton>(
            find.descendant(
              of: find.byKey(const Key('segment-toolbar-delete')),
              matching: find.byType(TextButton),
            ),
          )
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<TextButton>(
            find.descendant(
              of: find.byKey(const Key('segment-toolbar-create')),
              matching: find.byType(TextButton),
            ),
          )
          .onPressed,
      isNotNull,
    );
  });
}

void _noop() {}
