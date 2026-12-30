/// Morceau d’une ligne trop longue pour la zone fixe sous le titre.
class TranscriptInlinePart {
  const TranscriptInlinePart({
    required this.text,
    required this.startMs,
    required this.endMs,
  });

  final String text;
  final int startMs;
  final int endMs;
}

/// Découpe [text] en [count] morceaux, sans perdre de caractères.
///
/// La coupe préfère un espace. Les temps suivent la longueur de chaque morceau
/// et couvrent exactement [startMs, endMs].
List<TranscriptInlinePart> splitTranscriptCue({
  required String text,
  required int startMs,
  required int endMs,
  required int count,
}) {
  final pieces = splitTranscriptText(text, count);
  if (pieces.isEmpty) {
    return [TranscriptInlinePart(text: text, startMs: startMs, endMs: endMs)];
  }
  final weights = [for (final piece in pieces) piece.length.clamp(1, 1 << 20)];
  final total = weights.fold<int>(0, (sum, weight) => sum + weight);
  final span = (endMs - startMs).clamp(0, 1 << 30);
  final parts = <TranscriptInlinePart>[];
  var cursor = startMs;
  var used = 0;
  for (var i = 0; i < pieces.length; i++) {
    used += weights[i];
    final end = i == pieces.length - 1
        ? endMs
        : startMs + (span * used / total).round();
    parts.add(
      TranscriptInlinePart(
        text: pieces[i],
        startMs: cursor,
        endMs: end < cursor ? cursor : end,
      ),
    );
    cursor = parts.last.endMs;
  }
  return parts;
}

/// [count] morceaux consécutifs dont la concaténation redonne [text].
List<String> splitTranscriptText(String text, int count) {
  if (text.isEmpty || count <= 1) return [text];
  final target = (text.length / count).ceil().clamp(1, text.length);
  final pieces = <String>[];
  var start = 0;
  while (start < text.length) {
    final remaining = text.length - start;
    final left = count - pieces.length;
    if (left <= 1 || remaining <= target) {
      pieces.add(text.substring(start));
      break;
    }
    var end = (start + target).clamp(start + 1, text.length);
    final space = text.lastIndexOf(' ', end);
    if (space > start) end = space + 1;
    if (end <= start) end = start + 1;
    pieces.add(text.substring(start, end));
    start = end;
  }
  return pieces;
}

/// Morceau entendu à [heardMs], ou le dernier si l’instant dépasse la ligne.
TranscriptInlinePart transcriptInlinePartAt(
  List<TranscriptInlinePart> parts,
  int heardMs,
) {
  for (final part in parts) {
    if (heardMs < part.endMs) return part;
  }
  return parts.last;
}
