import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/transcript_parser.dart';
import 'package:podavio/data/transcript_sync.dart';

void main() {
  const cues = [
    TranscriptCue(startMs: 1000, endMs: 2000, text: 'One'),
    TranscriptCue(startMs: 2500, endMs: 4000, text: 'Two'),
    TranscriptCue(startMs: 4000, endMs: 5500, text: 'Three'),
  ];

  test('heard time subtracts the display offset', () {
    expect(transcriptHeardMs(3000, 200), 2800);
    expect(transcriptHeardMs(3000, -150), 3150);
  });

  test('active line follows cue windows and stays empty in a silence', () {
    expect(transcriptActiveIndex(cues, 500), -1);
    expect(transcriptActiveIndex(cues, 1000), 0);
    expect(transcriptActiveIndex(cues, 2200), -1);
    expect(transcriptActiveIndex(cues, 2500), 1);
    expect(transcriptActiveIndex(cues, 4000), 2);
  });

  test('offset moves the active line without rewriting cue times', () {
    expect(transcriptActiveIndex(cues, 2600), 1);
    expect(transcriptActiveIndex(cues, transcriptHeardMs(2600, 700)), 0);
    expect(cues[1].startMs, 2500);
  });

  test('a sheet with one timestamp is not treated as synced', () {
    const flat = [
      TranscriptCue(startMs: 0, endMs: 0, text: 'A', timed: false),
      TranscriptCue(startMs: 0, endMs: 0, text: 'B', timed: false),
    ];
    expect(transcriptIsSynced(cues), isTrue);
    expect(transcriptIsSynced(flat), isFalse);
    expect(transcriptActiveIndex(flat, 1000), -1);
  });

  test('signed offset keeps the plus sign', () {
    expect(signedTranscriptOffset(200), '+200');
    expect(signedTranscriptOffset(-100), '-100');
    expect(signedTranscriptOffset(0), '0');
  });
}
