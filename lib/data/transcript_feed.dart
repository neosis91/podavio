import 'dart:convert';

import 'package:xml/xml.dart';

/// Une piste `<podcast:transcript>` lue dans un item RSS.
class FeedTranscriptRef {
  const FeedTranscriptRef({
    required this.url,
    this.type,
    this.language,
    this.rel,
  });

  final String url;
  final String? type;
  final String? language;
  final String? rel;

  Map<String, String?> toJson() => {
    'url': url,
    'type': type,
    'language': language,
    'rel': rel,
  };

  static FeedTranscriptRef? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final url = '${raw['url'] ?? ''}'.trim();
    if (url.isEmpty) return null;
    return FeedTranscriptRef(
      url: url,
      type: _blankToNull('${raw['type'] ?? ''}'),
      language: _blankToNull('${raw['language'] ?? ''}'),
      rel: _blankToNull('${raw['rel'] ?? ''}'),
    );
  }
}

String encodeFeedTranscripts(List<FeedTranscriptRef> refs) {
  return jsonEncode([for (final ref in refs) ref.toJson()]);
}

List<FeedTranscriptRef> decodeFeedTranscripts(String? raw) {
  final trimmed = raw?.trim() ?? '';
  if (trimmed.isEmpty) return const [];
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! List) return const [];
    return [
      for (final item in decoded)
        if (FeedTranscriptRef.fromJson(item) != null)
          FeedTranscriptRef.fromJson(item)!,
    ];
  } catch (_) {
    return const [];
  }
}

/// Extrait `<podcast:transcript>` par guid puis URL audio.
Map<String, List<FeedTranscriptRef>> parsePodcastTranscriptsByItem(
  String xmlText,
) {
  final document = XmlDocument.parse(xmlText);
  final byKey = <String, List<FeedTranscriptRef>>{};
  for (final item in document.findAllElements('item')) {
    final refs = _transcriptsIn(item);
    if (refs.isEmpty) continue;
    for (final key in _itemKeys(item)) {
      byKey.putIfAbsent(key, () => refs);
    }
  }
  return byKey;
}

/// Préfère un format horodaté, puis la langue du flux.
FeedTranscriptRef? pickPreferredTranscript(
  List<FeedTranscriptRef> refs, {
  String? language,
}) {
  if (refs.isEmpty) return null;
  final wanted = _langCode(language);
  FeedTranscriptRef? best;
  var bestScore = -1;
  for (final ref in refs) {
    final score = _score(ref, wanted);
    if (score > bestScore) {
      best = ref;
      bestScore = score;
    }
  }
  return best;
}

int transcriptFormatRank(String? type, String url) {
  final mime = (type ?? '').toLowerCase();
  final path = url.toLowerCase();
  if (mime.contains('json') || path.endsWith('.json')) return 40;
  if (mime.contains('vtt') || path.endsWith('.vtt')) return 30;
  if (mime.contains('subrip') ||
      mime.contains('srt') ||
      path.endsWith('.srt')) {
    return 20;
  }
  if (mime.contains('html') ||
      path.endsWith('.html') ||
      path.endsWith('.htm')) {
    return 10;
  }
  return 15;
}

List<FeedTranscriptRef> _transcriptsIn(XmlElement item) {
  final refs = <FeedTranscriptRef>[];
  for (final node in item.childElements) {
    if (node.name.local.toLowerCase() != 'transcript') continue;
    final uri = node.namespaceUri ?? '';
    final prefix = node.name.prefix ?? '';
    if (prefix != 'podcast' &&
        !uri.contains('podcastindex.org/namespace/1.0')) {
      continue;
    }
    final url = (node.getAttribute('url') ?? '').trim();
    if (url.isEmpty) continue;
    refs.add(
      FeedTranscriptRef(
        url: url,
        type: _blankToNull(node.getAttribute('type')),
        language: _blankToNull(node.getAttribute('language')),
        rel: _blankToNull(node.getAttribute('rel')),
      ),
    );
  }
  return refs;
}

Iterable<String> _itemKeys(XmlElement item) sync* {
  final guid = item.getElement('guid')?.innerText.trim() ?? '';
  if (guid.isNotEmpty) yield guid;
  for (final enclosure in item.findElements('enclosure')) {
    final url = enclosure.getAttribute('url')?.trim() ?? '';
    if (url.isNotEmpty) yield url;
  }
}

int _score(FeedTranscriptRef ref, String wanted) {
  var score = transcriptFormatRank(ref.type, ref.url);
  final lang = _langCode(ref.language);
  if (wanted.isNotEmpty && lang == wanted) score += 8;
  if ((ref.rel ?? '').toLowerCase() == 'captions') score += 1;
  return score;
}

String _langCode(String? raw) {
  final value = (raw ?? '').trim().toLowerCase();
  if (value.isEmpty) return '';
  final dash = value.indexOf('-');
  return dash < 0 ? value : value.substring(0, dash);
}

String? _blankToNull(String? value) {
  final trimmed = value?.trim() ?? '';
  if (trimmed.isEmpty) return null;
  return trimmed;
}
