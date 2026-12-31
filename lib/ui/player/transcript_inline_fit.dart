import 'package:material_ui/material_ui.dart';

import '../../data/transcript_inline_parts.dart';

/// Nombre de lignes réservées sous le titre, à la taille de base.
const transcriptInlineLineCount = 3;

/// Taille de base de la ligne parlée, avant l’échelle du système.
const transcriptInlineBaseFontSize = 20.0;

/// Taille minimale avant de découper une ligne trop longue.
const transcriptInlineMinFontSize = 16.0;

/// Hauteur fixe de la ligne parlée, pour une style et une échelle données.
double transcriptInlineBoxHeight(TextStyle style, TextScaler textScaler) {
  final painter = TextPainter(
    text: TextSpan(text: 'Ag', style: style),
    textDirection: TextDirection.ltr,
    textScaler: textScaler,
    maxLines: 1,
  )..layout();
  return painter.height * transcriptInlineLineCount;
}

/// Texte affiché, taille retenue, et morceaux si la ligne a dû être coupée.
class TranscriptInlineFit {
  const TranscriptInlineFit({required this.fontSize, required this.parts});

  final double fontSize;
  final List<TranscriptInlinePart> parts;
}

/// Fait tenir [text] dans [maxWidth] × [maxHeight].
///
/// La police rétrécit jusqu’à [minFontSize]. Si ça ne suffit pas, la ligne est
/// découpée et chaque morceau est mesuré à son tour.
TranscriptInlineFit fitTranscriptInline({
  required String text,
  required TextStyle style,
  required double maxWidth,
  required double maxHeight,
  required TextScaler textScaler,
  required int startMs,
  required int endMs,
  double minFontSize = transcriptInlineMinFontSize,
}) {
  final baseSize = style.fontSize ?? transcriptInlineBaseFontSize;
  if (text.isEmpty || maxWidth <= 0 || maxHeight <= 0) {
    return TranscriptInlineFit(
      fontSize: baseSize,
      parts: [TranscriptInlinePart(text: text, startMs: startMs, endMs: endMs)],
    );
  }

  if (_fits(text, style, baseSize, maxWidth, maxHeight, textScaler)) {
    return TranscriptInlineFit(
      fontSize: baseSize,
      parts: [TranscriptInlinePart(text: text, startMs: startMs, endMs: endMs)],
    );
  }

  final floor = minFontSize.clamp(1, baseSize).toDouble();
  var low = floor;
  var high = baseSize;
  var fitted = floor;
  for (var i = 0; i < 12; i++) {
    final mid = (low + high) / 2;
    if (_fits(text, style, mid, maxWidth, maxHeight, textScaler)) {
      fitted = mid;
      low = mid;
    } else {
      high = mid;
    }
  }
  if (_fits(text, style, fitted, maxWidth, maxHeight, textScaler)) {
    return TranscriptInlineFit(
      fontSize: fitted,
      parts: [TranscriptInlinePart(text: text, startMs: startMs, endMs: endMs)],
    );
  }

  var count = 2;
  var parts = splitTranscriptCue(
    text: text,
    startMs: startMs,
    endMs: endMs,
    count: count,
  );
  while (count < 32 &&
      parts.any(
        (part) =>
            !_fits(part.text, style, floor, maxWidth, maxHeight, textScaler),
      )) {
    count += 1;
    parts = splitTranscriptCue(
      text: text,
      startMs: startMs,
      endMs: endMs,
      count: count,
    );
  }
  return TranscriptInlineFit(fontSize: floor, parts: parts);
}

bool _fits(
  String text,
  TextStyle style,
  double fontSize,
  double maxWidth,
  double maxHeight,
  TextScaler textScaler,
) {
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: style.copyWith(fontSize: fontSize),
    ),
    textDirection: TextDirection.ltr,
    textScaler: textScaler,
  )..layout(maxWidth: maxWidth);
  return painter.height <= maxHeight + 0.5 && !painter.didExceedMaxLines;
}
