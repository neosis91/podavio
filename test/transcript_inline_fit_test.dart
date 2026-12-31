import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:podavio/data/transcript_inline_parts.dart';
import 'package:podavio/ui/player/transcript_inline_fit.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const style = TextStyle(fontSize: transcriptInlineBaseFontSize, height: 1.25);
  const scaler = TextScaler.linear(1);

  TranscriptInlineFit fit(String text, {double width = 280}) {
    final height = transcriptInlineBoxHeight(style, scaler);
    return fitTranscriptInline(
      text: text,
      style: style,
      maxWidth: width,
      maxHeight: height,
      textScaler: scaler,
      startMs: 1000,
      endMs: 5000,
    );
  }

  test('a short line keeps its text and base size', () {
    final result = fit('Short line');
    expect(result.parts, hasLength(1));
    expect(result.parts.single.text, 'Short line');
    expect(result.fontSize, transcriptInlineBaseFontSize);
    expect(result.parts.single.startMs, 1000);
    expect(result.parts.single.endMs, 5000);
  });

  test('a long line shrinks and stays in one piece', () {
    const text = 'This spoken sentence wraps past three lines.';
    final result = fit(text, width: 280);
    expect(result.parts, hasLength(1));
    expect(result.parts.single.text, text);
    expect(result.fontSize, lessThan(transcriptInlineBaseFontSize));
    expect(result.fontSize, greaterThanOrEqualTo(transcriptInlineMinFontSize));
  });

  test('a very long line is split and no text is lost', () {
    final text = List.filled(40, 'spoken').join(' ');
    final result = fit(text, width: 120);
    expect(result.parts.length, greaterThan(1));
    expect(result.parts.map((part) => part.text).join(), text);
    expect(result.fontSize, transcriptInlineMinFontSize);
    expect(result.fontSize, greaterThanOrEqualTo(transcriptInlineMinFontSize));
  });

  test('fitted size never drops below the minimum', () {
    final samples = [
      'Short line',
      'This spoken sentence wraps past three lines.',
      List.filled(48, 'spoken').join(' '),
    ];
    for (final text in samples) {
      final result = fit(text, width: 160);
      expect(
        result.fontSize,
        greaterThanOrEqualTo(transcriptInlineMinFontSize),
      );
    }
  });

  test('split parts cover the cue and keep every character', () {
    const text = 'One two three four five six seven eight nine ten';
    final parts = splitTranscriptCue(
      text: text,
      startMs: 2000,
      endMs: 6000,
      count: 3,
    );
    expect(parts.map((part) => part.text).join(), text);
    expect(parts.first.startMs, 2000);
    expect(parts.last.endMs, 6000);
    for (var i = 1; i < parts.length; i++) {
      expect(parts[i].startMs, parts[i - 1].endMs);
      expect(parts[i].endMs, greaterThanOrEqualTo(parts[i].startMs));
    }
    expect(transcriptInlinePartAt(parts, 2000).text, parts.first.text);
    expect(transcriptInlinePartAt(parts, 5999).text, parts.last.text);
  });
}
