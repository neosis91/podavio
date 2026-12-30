import 'package:flutter_test/flutter_test.dart';
import 'package:podavio/data/transcript_parser.dart';

void main() {
  test('parses SubRip cues', () {
    const body = '''
1
00:00:01,000 --> 00:00:04,000
Hello there

2
00:00:04,500 --> 00:00:07,250
Second line
''';
    final cues = parseSrt(body);
    expect(cues, hasLength(2));
    expect(cues.first.startMs, 1000);
    expect(cues.first.endMs, 4000);
    expect(cues.first.text, 'Hello there');
    expect(cues.last.startMs, 4500);
    expect(cues.last.endMs, 7250);
  });

  test('parses WebVTT cues', () {
    const body = '''
WEBVTT

00:00:01.000 --> 00:00:03.000
Intro

00:01:00.000 --> 00:01:02.500
Later
''';
    final cues = parseVtt(body);
    expect(cues, hasLength(2));
    expect(cues.first.text, 'Intro');
    expect(cues.last.startMs, 60000);
    expect(cues.last.endMs, 62500);
  });

  test('parses Podcasting 2.0 JSON segments', () {
    const body = '''
{"version":"1.0.0","segments":[
  {"startTime":1.5,"endTime":3.0,"body":"One"},
  {"startTime":3.0,"endTime":4.25,"body":"Two"}
]}
''';
    final cues = parseTranscriptJson(body);
    expect(cues.map((cue) => cue.text), ['One', 'Two']);
    expect(cues.first.startMs, 1500);
    expect(cues.last.endMs, 4250);
  });

  test('parses HTML paragraphs without timestamps', () {
    const body = '<html><body><p>First</p><p>Second</p></body></html>';
    final cues = parseTranscriptHtml(body);
    expect(cues, hasLength(2));
    expect(cues.every((cue) => !cue.timed), isTrue);
    expect(cues.first.text, 'First');
  });

  test('picks the parser from the MIME type or the body', () {
    expect(
      parseTranscript(
        body: 'WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nHi',
        type: 'text/vtt',
      ).single.text,
      'Hi',
    );
    expect(
      parseTranscript(
        body: '{"segments":[{"startTime":0,"endTime":1,"body":"Json"}]}',
        url: 'https://example.com/t.json',
      ).single.text,
      'Json',
    );
  });

  test('writes WebVTT that the parser reads back', () {
    const cues = [
      TranscriptCue(startMs: 1000, endMs: 3000, text: 'Intro'),
      TranscriptCue(startMs: 60000, endMs: 62500, text: 'Later'),
    ];
    final body = writeVtt(cues);
    expect(body.startsWith('WEBVTT\n'), isTrue);
    expect(body, contains('00:00:01.000 --> 00:00:03.000'));
    expect(body, contains('00:01:00.000 --> 00:01:02.500'));
    final parsed = parseVtt(body);
    expect(parsed, hasLength(2));
    expect(parsed.first.startMs, 1000);
    expect(parsed.first.endMs, 3000);
    expect(parsed.first.text, 'Intro');
    expect(parsed.last.startMs, 60000);
    expect(parsed.last.endMs, 62500);
    expect(parsed.last.text, 'Later');
  });

  test('active cue is the last timed line covering the position', () {
    const cues = [
      TranscriptCue(startMs: 0, endMs: 2000, text: 'A'),
      TranscriptCue(startMs: 2000, endMs: 4000, text: 'B'),
      TranscriptCue(startMs: 3500, endMs: 5000, text: 'C'),
    ];
    expect(activeCueAt(cues, 500)?.text, 'A');
    expect(activeCueAt(cues, 2000)?.text, 'B');
    expect(activeCueAt(cues, 3600)?.text, 'C');
    expect(activeCueAt(cues, 5000), isNull);
    expect(
      activeCueAt(const [
        TranscriptCue(startMs: 0, endMs: 0, text: 'Plain', timed: false),
      ], 0),
      isNull,
    );
  });
}
