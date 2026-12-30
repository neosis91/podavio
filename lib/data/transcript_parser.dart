import 'dart:convert';

/// Une ligne de transcription, horodatée ou non.
class TranscriptCue {
  const TranscriptCue({
    required this.startMs,
    required this.endMs,
    required this.text,
    this.timed = true,
  });

  final int startMs;
  final int endMs;
  final String text;
  final bool timed;
}

final _srtTime = RegExp(r'(\d{1,2}):(\d{2}):(\d{2})[,.](\d{1,3})');
final _vttTime = RegExp(r'(?:(\d{1,2}):)?(\d{2}):(\d{2})[.](\d{1,3})');
final _tag = RegExp(r'<[^>]+>');
final _htmlBlock = RegExp(
  r'<(p|div|h[1-6]|li|blockquote)[^>]*>(.*?)</\1>',
  caseSensitive: false,
  dotAll: true,
);

/// Parse un fichier SubRip.
List<TranscriptCue> parseSrt(String body) {
  final cues = <TranscriptCue>[];
  final blocks = body.replaceAll('\r\n', '\n').split(RegExp(r'\n\s*\n'));
  for (final block in blocks) {
    final lines = block.trim().split('\n');
    if (lines.length < 2) continue;
    var timeLine = lines[0];
    var textStart = 1;
    if (!timeLine.contains('-->') && lines.length >= 3) {
      timeLine = lines[1];
      textStart = 2;
    }
    final range = _parseArrow(timeLine, srt: true);
    if (range == null) continue;
    final text = _cleanText(lines.sublist(textStart).join('\n'));
    if (text.isEmpty) continue;
    cues.add(TranscriptCue(startMs: range.$1, endMs: range.$2, text: text));
  }
  return cues;
}

/// Parse un fichier WebVTT.
List<TranscriptCue> parseVtt(String body) {
  final cues = <TranscriptCue>[];
  final normalized = body.replaceAll('\r\n', '\n');
  final blocks = normalized.split(RegExp(r'\n\s*\n'));
  for (final block in blocks) {
    final lines = [
      for (final line in block.split('\n'))
        if (line.trim().isNotEmpty) line,
    ];
    if (lines.isEmpty) continue;
    if (lines.first.startsWith('WEBVTT') ||
        lines.first.startsWith('NOTE') ||
        lines.first.startsWith('STYLE') ||
        lines.first.startsWith('REGION')) {
      continue;
    }
    var timeIndex = 0;
    if (!lines[0].contains('-->') && lines.length > 1) {
      timeIndex = 1;
    }
    if (timeIndex >= lines.length) continue;
    final range = _parseArrow(lines[timeIndex], srt: false);
    if (range == null) continue;
    final text = _cleanText(lines.sublist(timeIndex + 1).join('\n'));
    if (text.isEmpty) continue;
    cues.add(TranscriptCue(startMs: range.$1, endMs: range.$2, text: text));
  }
  return cues;
}

/// Parse le JSON Podcasting 2.0 (`segments[].startTime/endTime/body`).
List<TranscriptCue> parseTranscriptJson(String body) {
  final decoded = jsonDecode(body);
  if (decoded is! Map) return const [];
  final raw = decoded['segments'];
  if (raw is! List) return const [];
  final cues = <TranscriptCue>[];
  for (final item in raw) {
    if (item is! Map) continue;
    final start = _asSeconds(item['startTime']);
    if (start == null || start < 0) continue;
    final end = _asSeconds(item['endTime']) ?? start;
    final text = _cleanText('${item['body'] ?? item['text'] ?? ''}');
    if (text.isEmpty) continue;
    cues.add(
      TranscriptCue(
        startMs: (start * 1000).round(),
        endMs: (end * 1000).round().clamp((start * 1000).round(), 1 << 30),
        text: text,
      ),
    );
  }
  cues.sort((a, b) => a.startMs.compareTo(b.startMs));
  return cues;
}

/// Repli HTML : paragraphes sans horodatage.
List<TranscriptCue> parseTranscriptHtml(String body) {
  final cues = <TranscriptCue>[];
  for (final match in _htmlBlock.allMatches(body)) {
    final text = _cleanText(match.group(2) ?? '');
    if (text.isEmpty) continue;
    cues.add(TranscriptCue(startMs: 0, endMs: 0, text: text, timed: false));
  }
  if (cues.isNotEmpty) return cues;
  final plain = _cleanText(body);
  if (plain.isEmpty) return const [];
  return [
    for (final paragraph in plain.split(RegExp(r'\n\s*\n')))
      if (paragraph.trim().isNotEmpty)
        TranscriptCue(
          startMs: 0,
          endMs: 0,
          text: paragraph.trim(),
          timed: false,
        ),
  ];
}

/// Choisit le parseur d’après le type MIME ou le contenu.
List<TranscriptCue> parseTranscript({
  required String body,
  String? type,
  String? url,
}) {
  final kind = _kindOf(type: type, url: url, body: body);
  switch (kind) {
    case _TranscriptKind.json:
      return parseTranscriptJson(body);
    case _TranscriptKind.vtt:
      return parseVtt(body);
    case _TranscriptKind.srt:
      return parseSrt(body);
    case _TranscriptKind.html:
      return parseTranscriptHtml(body);
  }
}

/// Horodatage WebVTT `HH:MM:SS.mmm`.
String formatVttTimestamp(int ms) {
  final value = ms < 0 ? 0 : ms;
  final hours = value ~/ 3600000;
  final minutes = (value % 3600000) ~/ 60000;
  final seconds = (value % 60000) ~/ 1000;
  final millis = value % 1000;
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(hours)}:${two(minutes)}:${two(seconds)}.${millis.toString().padLeft(3, '0')}';
}

/// Lignes triées, sans chevauchement, prêtes pour un fichier WebVTT.
List<TranscriptCue> cuesForVtt(Iterable<TranscriptCue> cues) {
  final sorted =
      [
        for (final cue in cues)
          if (cue.text.trim().isNotEmpty) cue,
      ]..sort((a, b) {
        final byStart = a.startMs.compareTo(b.startMs);
        if (byStart != 0) return byStart;
        return a.endMs.compareTo(b.endMs);
      });
  final out = <TranscriptCue>[];
  for (final cue in sorted) {
    var startMs = cue.startMs < 0 ? 0 : cue.startMs;
    var endMs = cue.endMs;
    if (out.isNotEmpty && startMs < out.last.endMs) {
      startMs = out.last.endMs;
    }
    if (endMs < startMs) endMs = startMs;
    if (cue.timed && endMs <= startMs) continue;
    out.add(
      TranscriptCue(
        startMs: startMs,
        endMs: endMs,
        text: cue.text.trim(),
        timed: cue.timed,
      ),
    );
  }
  return out;
}

/// Fichier WebVTT UTF-8 : en-tête `WEBVTT` et cues `HH:MM:SS.mmm`.
String writeVtt(Iterable<TranscriptCue> cues) {
  final buffer = StringBuffer('WEBVTT\n');
  for (final cue in cuesForVtt(cues)) {
    final text = cue.text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    buffer
      ..writeln()
      ..writeln(
        '${formatVttTimestamp(cue.startMs)} --> ${formatVttTimestamp(cue.endMs)}',
      )
      ..writeln(text);
  }
  return buffer.toString();
}

/// Dernière ligne dont [startMs] est ≤ [positionMs] et [endMs] > [positionMs].
/// Les lignes non horodatées ne sont jamais actives.
TranscriptCue? activeCueAt(List<TranscriptCue> cues, int positionMs) {
  if (cues.isEmpty) return null;
  var low = 0;
  var high = cues.length - 1;
  var found = -1;
  while (low <= high) {
    final mid = (low + high) >> 1;
    if (cues[mid].startMs <= positionMs) {
      found = mid;
      low = mid + 1;
    } else {
      high = mid - 1;
    }
  }
  if (found < 0) return null;
  final cue = cues[found];
  if (!cue.timed) return null;
  if (cue.endMs > cue.startMs && positionMs >= cue.endMs) {
    // Cherche une ligne suivante encore ouverte (chevauchement).
    for (var i = found; i >= 0; i--) {
      final candidate = cues[i];
      if (!candidate.timed) continue;
      if (candidate.startMs <= positionMs && positionMs < candidate.endMs) {
        return candidate;
      }
      if (candidate.endMs <= positionMs && i < found) break;
    }
    return null;
  }
  return cue;
}

enum _TranscriptKind { json, vtt, srt, html }

_TranscriptKind _kindOf({String? type, String? url, required String body}) {
  final mime = (type ?? '').toLowerCase();
  final path = (url ?? '').toLowerCase();
  if (mime.contains('json') || path.endsWith('.json')) {
    return _TranscriptKind.json;
  }
  if (mime.contains('vtt') || path.endsWith('.vtt')) {
    return _TranscriptKind.vtt;
  }
  if (mime.contains('subrip') ||
      mime.contains('srt') ||
      path.endsWith('.srt')) {
    return _TranscriptKind.srt;
  }
  if (mime.contains('html') ||
      path.endsWith('.html') ||
      path.endsWith('.htm')) {
    return _TranscriptKind.html;
  }
  final trimmed = body.trimLeft();
  if (trimmed.startsWith('{')) return _TranscriptKind.json;
  if (trimmed.startsWith('WEBVTT')) return _TranscriptKind.vtt;
  if (trimmed.contains('-->')) return _TranscriptKind.srt;
  return _TranscriptKind.html;
}

(int, int)? _parseArrow(String line, {required bool srt}) {
  final parts = line.split('-->');
  if (parts.length < 2) return null;
  final start = _parseStamp(parts[0].trim(), srt: srt);
  final endToken = parts[1].trim().split(RegExp(r'\s+')).first;
  final end = _parseStamp(endToken, srt: srt);
  if (start == null || end == null) return null;
  return (start, end < start ? start : end);
}

int? _parseStamp(String raw, {required bool srt}) {
  final match = (srt ? _srtTime : _vttTime).firstMatch(raw.trim());
  if (match == null) {
    if (!srt) {
      final srtMatch = _srtTime.firstMatch(raw.trim());
      if (srtMatch != null) return _stampMs(srtMatch, hoursGroup: 1);
    }
    return null;
  }
  if (srt) return _stampMs(match, hoursGroup: 1);
  final hours = int.tryParse(match.group(1) ?? '0') ?? 0;
  final minutes = int.tryParse(match.group(2) ?? '') ?? -1;
  final seconds = int.tryParse(match.group(3) ?? '') ?? -1;
  final frac = match.group(4) ?? '0';
  if (minutes < 0 || seconds < 0) return null;
  return _toMs(hours, minutes, seconds, frac);
}

int? _stampMs(RegExpMatch match, {required int hoursGroup}) {
  final hours = int.tryParse(match.group(hoursGroup) ?? '') ?? -1;
  final minutes = int.tryParse(match.group(hoursGroup + 1) ?? '') ?? -1;
  final seconds = int.tryParse(match.group(hoursGroup + 2) ?? '') ?? -1;
  final frac = match.group(hoursGroup + 3) ?? '0';
  if (hours < 0 || minutes < 0 || seconds < 0) return null;
  return _toMs(hours, minutes, seconds, frac);
}

int _toMs(int hours, int minutes, int seconds, String frac) {
  final millis = int.parse(frac.padRight(3, '0').substring(0, 3));
  return ((hours * 3600) + (minutes * 60) + seconds) * 1000 + millis;
}

double? _asSeconds(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value);
  return null;
}

String _cleanText(String raw) {
  return raw
      .replaceAll(_tag, '')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll(RegExp(r'[ \t]+'), ' ')
      .replaceAll(RegExp(r'\n+'), '\n')
      .trim();
}
