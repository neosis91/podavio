import 'search.dart';

/// Retire les pieds de page d’hébergeurs en fin de description.
///
/// Le HTML / texte d’origine n’est pas modifié ailleurs : le nettoyage
/// s’applique à l’affichage, sur les paragraphes et lignes de fin seulement.
String stripHostingFooter(String source) {
  if (source.trim().isEmpty) return source;

  var current = source;
  var stripped = false;
  for (var i = 0; i < 32; i++) {
    current = _trimTrailingNoise(current);
    if (current.isEmpty) break;

    if (stripped && _isTrailingSeparator(current)) {
      current = _dropTrailingSeparator(current);
      continue;
    }

    final line = _trailingLine(current);
    if (line != null && _isBoilerplatePiece(line.inspect, line.raw)) {
      current = current.substring(0, line.start);
      stripped = true;
      continue;
    }

    final paragraph = _trailingParagraph(current);
    if (paragraph != null &&
        (line == null || paragraph.start < line.start) &&
        _isBoilerplatePiece(paragraph.inspect, paragraph.raw)) {
      current = current.substring(0, paragraph.start);
      stripped = true;
      continue;
    }

    final suffix = _trailingBoilerplateSuffix(current);
    if (suffix != null) {
      current = current.substring(0, suffix);
      stripped = true;
      continue;
    }

    break;
  }

  if (stripped) {
    current = _trimTrailingNoise(current);
    while (_isTrailingSeparator(current)) {
      current = _trimTrailingNoise(_dropTrailingSeparator(current));
    }
  }
  return current.trimRight();
}

class _Piece {
  const _Piece({required this.start, required this.raw, required this.inspect});

  final int start;
  final String raw;
  final String inspect;
}

const _urlNeedles = <String>[
  'acast.com/privacy',
  'audiomeans.fr/politique-de-confidentialite',
  'audiomeans.fr/privacy',
  'ausha.co/politique-de-confidentialite',
  'ausha.co/privacy-policy',
  'ausha.co/privacy',
  'megaphone.fm/adchoices',
  'podcastchoices.com/adchoices',
  'art19.com/privacy',
  'omnystudio.com/listener',
  'omnystudio.com/policies/listener',
  'redcircle.com/privacy',
  'redcircle.com/brands',
  'spreaker.com/privacy',
  'spreaker.com/ad-choices',
  'simplecast.com/privacy',
  'siriusxm.com/privacy',
  'siriusxm.com/privacy-policy',
  'libsyn.com/privacy',
  'podbean.com/privacy',
  'podigee.com/privacy',
  'podigee.io/privacy',
  'iheart.com/privacy',
  'iheartradio.com/privacy',
  'audioboom.com/about/privacy',
  'castbox.fm/privacy',
  'transistor.fm/privacy',
  'captivate.fm/privacy',
  'buzzsprout.com/privacy',
  'blubrry.com/privacy',
  'youradchoices.com',
  'optout.aboutads.info',
  'adchoices.com',
];

const _platformNames = <String>[
  'spotify for podcasters',
  'spotify for creators',
  'omny studio',
  'omnystudio',
  'audiomeans',
  'simplecast',
  'megaphone',
  'buzzsprout',
  'transistor',
  'soundcloud',
  'redcircle',
  'captivate',
  'audioboom',
  'podomatic',
  'whooshkaa',
  'firstory',
  'podserve',
  'podcastle',
  'pinecast',
  'spreaker',
  'podbean',
  'podigee',
  'fireside',
  'substack',
  'zencast',
  'podhome',
  'libsyn',
  'castos',
  'blubrry',
  'anchor',
  'acast',
  'ausha',
  'art19',
  'pippa',
  'cohost',
  'alitu',
  'soundon',
  'rss.com',
];

const _hostingPhrases = <String>[
  'hosted by',
  'hosted on',
  'powered by',
  'distributed by',
  'created with',
  'produced with',
  'published with',
  'heberge par',
  'heberge sur',
  'propulse par',
  'distribue par',
  'diffuse par',
  'cree avec',
  'alojado en',
  'alojado por',
  'impulsado por',
  'gehostet von',
  'gehostet auf',
  'bereitgestellt von',
  'prasentiert von',
  'ospitato da',
  'ospitato su',
  'hospedado por',
  'hospedado em',
  'gehost door',
  'gehost op',
  'hostad av',
  'drivs av',
  'hostet af',
  'hostowane przez',
  'によってホスト',
  'ホストされている',
  '托管',
  '호스팅',
  'размещено на',
  'размещен на',
];

const _adChoicesPhrases = <String>[
  'learn more about your ad choices',
  'en savoir plus sur vos choix publicitaires',
  'mehr uber deine werbeoptionen',
  'mehr uber ihre werbeoptionen',
  'mas informacion sobre tus opciones de anuncios',
  'scopri di piu sulle tue scelte pubblicitarie',
  'saiba mais sobre suas opcoes de anuncios',
];

final _anchor = RegExp(
  r'''<a\s[^>]*?\bhref\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))[^>]*>(.*?)</a>''',
  caseSensitive: false,
  dotAll: true,
);

final _blockTag = RegExp(
  r'</?(?:p|div|h[1-6]|blockquote|section|article|header|footer|pre|ul|ol|tr)\b[^>]*>',
  caseSensitive: false,
);

final _closingBlock = RegExp(
  r'</(?:p|div|h[1-6]|blockquote|section|article|header|footer|pre|ul|ol|tr|li)\s*>$',
  caseSensitive: false,
);

final _brTag = RegExp(r'<br\b[^>]*>', caseSensitive: false);
final _hrTag = RegExp(r'<hr\b[^>]*>', caseSensitive: false);

bool _isBoilerplatePiece(String inspect, String raw) {
  final visible = inspect.trim();
  if (visible.isEmpty) return false;
  if (_isSeparatorText(visible) || _isHrOnly(raw)) return false;

  final haystack = _urlHaystack(visible, raw);
  if (visible.length <= 350 && _containsPrivacyUrl(haystack)) {
    return true;
  }
  if (visible.length > 260) return false;

  final folded = foldForSearch(visible);
  if (_isAdChoicesLine(folded)) return true;
  return _hasHostingPhrase(folded) && _hasPlatformName(folded);
}

bool _containsPrivacyUrl(String haystack) {
  for (final needle in _urlNeedles) {
    if (haystack.contains(needle)) return true;
  }
  return false;
}

String _urlHaystack(String inspect, String raw) {
  return '${inspect.toLowerCase()} ${raw.toLowerCase()}'.replaceAll('www.', '');
}

bool _hasHostingPhrase(String folded) {
  for (final phrase in _hostingPhrases) {
    if (folded.contains(phrase)) return true;
  }
  return false;
}

bool _hasPlatformName(String folded) {
  for (final name in _platformNames) {
    if (_containsName(folded, name)) return true;
  }
  return false;
}

bool _containsName(String folded, String name) {
  if (name.codeUnitAt(0) > 127) return folded.contains(name);
  final pattern = RegExp('(^|[^a-z0-9])${RegExp.escape(name)}([^a-z0-9]|\$)');
  return pattern.hasMatch(folded);
}

bool _isAdChoicesLine(String folded) {
  for (final phrase in _adChoicesPhrases) {
    if (folded.contains(phrase)) return true;
  }
  return false;
}

_Piece? _trailingLine(String source) {
  final contentEnd = _contentEnd(source);
  if (contentEnd <= 0) return null;
  final start = _lastLineStart(source, contentEnd);
  if (start >= contentEnd) return null;
  final raw = source.substring(start);
  return _Piece(start: start, raw: raw, inspect: _inspect(raw));
}

_Piece? _trailingParagraph(String source) {
  final contentEnd = _contentEnd(source);
  if (contentEnd <= 0) return null;
  final start = _lastParagraphStart(source, contentEnd);
  if (start >= contentEnd) return null;
  final raw = source.substring(start);
  return _Piece(start: start, raw: raw, inspect: _inspect(raw));
}

int? _trailingBoilerplateSuffix(String source) {
  final line = _trailingLine(source);
  if (line == null) return null;
  final inspect = line.inspect.trim();
  if (inspect.length <= 260) return null;

  final raw = line.raw;
  final sentence = RegExp(r'(?<=[.!?…])\s+');
  final matches = sentence.allMatches(inspect).toList();
  if (matches.isEmpty) return null;

  // Essaie d’abord les deux dernières phrases, puis la dernière.
  for (final from in [2, 1]) {
    if (matches.length < from) continue;
    final cutAt = matches[matches.length - from].end;
    final suffixInspect = inspect.substring(cutAt).trim();
    if (suffixInspect.isEmpty) continue;
    if (!_isBoilerplatePiece(suffixInspect, suffixInspect)) continue;
    final rawCut = _suffixStartInRaw(raw, suffixInspect);
    if (rawCut == null) continue;
    return line.start + rawCut;
  }
  return null;
}

int? _suffixStartInRaw(String raw, String suffixInspect) {
  final foldedRaw = foldForSearch(_inspect(raw));
  final foldedSuffix = foldForSearch(suffixInspect);
  if (foldedRaw.lastIndexOf(foldedSuffix) < 0) return null;

  final needle = suffixInspect.split(RegExp(r'\s+')).first;
  if (needle.isEmpty) return null;
  final rawIndex = raw.toLowerCase().lastIndexOf(needle.toLowerCase());
  if (rawIndex <= 0) return null;
  return rawIndex;
}

int _contentEnd(String source) {
  var end = source.length;
  while (end > 0) {
    final slice = source.substring(0, end);
    final trimmed = slice.trimRight();
    if (trimmed.length != end) {
      end = trimmed.length;
      continue;
    }
    final closer = _closingBlock.firstMatch(slice);
    if (closer != null) {
      end = closer.start;
      continue;
    }
    final br = _brTag.allMatches(slice).toList();
    if (br.isNotEmpty && br.last.end == end) {
      end = br.last.start;
      continue;
    }
    break;
  }
  return end;
}

int _lastLineStart(String source, int contentEnd) {
  var start = 0;
  final region = source.substring(0, contentEnd);

  final nl = region.lastIndexOf('\n');
  if (nl >= 0) start = nl + 1;

  for (final match in _brTag.allMatches(region)) {
    if (match.end > start) start = match.end;
  }
  for (final match in _blockTag.allMatches(region)) {
    if (match.end > start) start = match.end;
  }
  for (final match in _hrTag.allMatches(region)) {
    if (match.end > start) start = match.end;
  }

  // Inclut la balise ouvrante du dernier bloc (`<p>…`).
  final opener = _openingBlockJustBefore(source, start);
  if (opener != null) start = opener;
  return start;
}

int _lastParagraphStart(String source, int contentEnd) {
  var start = 0;
  final region = source.substring(0, contentEnd);

  final blank = region.lastIndexOf('\n\n');
  if (blank >= 0) start = blank + 2;
  final blankCr = region.lastIndexOf('\r\n\r\n');
  if (blankCr >= 0 && blankCr + 4 > start) start = blankCr + 4;

  for (final match in _blockTag.allMatches(region)) {
    if (match.group(0)!.startsWith('</')) {
      if (match.end > start) start = match.end;
    } else if (match.start >= start) {
      start = match.start;
    }
  }
  for (final match in _hrTag.allMatches(region)) {
    if (match.end > start) start = match.end;
  }

  final opener = _openingBlockJustBefore(source, start);
  if (opener != null) start = opener;
  return start;
}

int? _openingBlockJustBefore(String source, int start) {
  if (start <= 0) return null;
  final before = source.substring(0, start).trimRight();
  final match = RegExp(
    r'<(?:p|div|h[1-6]|blockquote|section|article|header|footer|pre)\b[^>]*>$',
    caseSensitive: false,
  ).firstMatch(before);
  return match?.start;
}

String _inspect(String raw) {
  var text = raw.replaceAllMapped(_anchor, (match) {
    final href = match.group(1) ?? match.group(2) ?? match.group(3) ?? '';
    final label = match.group(4) ?? '';
    return '$label $href';
  });
  text = text.replaceAll(RegExp(r'<[^>]*>'), ' ');
  text = _decodeEntities(text);
  return text.replaceAll(RegExp(r'\s+'), ' ').trim();
}

String _decodeEntities(String value) {
  return value
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'")
      .replaceAllMapped(RegExp(r'&#(\d+);'), (match) {
        final code = int.tryParse(match.group(1) ?? '');
        if (code == null || code <= 0 || code > 0x10FFFF) {
          return match.group(0)!;
        }
        return String.fromCharCode(code);
      })
      .replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (match) {
        final code = int.tryParse(match.group(1) ?? '', radix: 16);
        if (code == null || code <= 0 || code > 0x10FFFF) {
          return match.group(0)!;
        }
        return String.fromCharCode(code);
      });
}

bool _isTrailingSeparator(String source) {
  final trimmed = source.trimRight();
  if (trimmed.isEmpty) return false;
  final paragraph = _trailingParagraph(trimmed);
  if (paragraph == null) return false;
  return _isHrOnly(paragraph.raw) || _isSeparatorText(paragraph.inspect);
}

String _dropTrailingSeparator(String source) {
  final trimmed = source.trimRight();
  final paragraph = _trailingParagraph(trimmed);
  if (paragraph == null) return trimmed;
  return trimmed.substring(0, paragraph.start);
}

bool _isHrOnly(String raw) {
  final stripped = raw
      .replaceAll(_hrTag, '')
      .replaceAll(_blockTag, '')
      .replaceAll(_brTag, '')
      .replaceAll(RegExp(r'&nbsp;', caseSensitive: false), '')
      .trim();
  return stripped.isEmpty && _hrTag.hasMatch(raw);
}

bool _isSeparatorText(String inspect) {
  final text = inspect.trim();
  if (text.isEmpty) return true;
  return RegExp(r'^[-–—*_]{3,}$').hasMatch(text);
}

String _trimTrailingNoise(String source) {
  var current = source.trimRight();
  while (true) {
    final next = current
        .replaceFirst(RegExp(r'(?:<br\b[^>]*>|\s)+$', caseSensitive: false), '')
        .replaceFirst(
          RegExp(
            r'(?:<(?:p|div)\b[^>]*>\s*</(?:p|div)>)+$',
            caseSensitive: false,
          ),
          '',
        )
        .trimRight();
    if (next == current) return current;
    current = next;
  }
}
