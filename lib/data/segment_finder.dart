import 'dart:math' as math;
import 'dart:typed_data';

import 'ad_context.dart';
import 'envelope.dart';
import 'segment_match.dart';
import 'skip_segments.dart';
import 'speech_music.dart';

/// Au-delà, une valeur est trop banale (silence) : on n’en garde qu’un
/// échantillon pour le vote, sinon chaque décalage ramasse des voix.
const _commonValueCap = 48;

/// Décalages suivis au plus pendant un vote. Au-delà, on ne garde que
/// ceux qui ont déjà plusieurs voix : une pub s’accumule, le bruit non.
const _maxVoteKeys = 8192;

/// Voix exactes minimum pour retenir un décalage.
const _minVotes = 4;

/// En dessous, le gabarit est une virgule : on la cherche par distance,
/// pas par valeur exacte. Une deuxième diffusion n’est pas bit à bit.
/// Au-delà, deux motifs différents à quelques bits se confondent.
const _shortNeedleMax = 16;

/// Décalages vérifiés au plus, les mieux dotés d’abord.
const _maxCandidateDeltas = 64;

/// Au-delà, une proposition du contexte est une lecture sponsor.
const _longReadMs = 60000;

/// Un passage connu est retrouvé s’il couvre au moins cette part du gabarit.
const _templateCoverageNumerator = 6;
const _templateCoverageDenominator = 10;

/// Épisode déjà empreinté, prêt à être comparé.
class FingerprintEpisode {
  const FingerprintEpisode({
    required this.episodeId,
    required this.values,
    required this.hopMicros,
    required this.durationMs,
    this.preRollEndMs,
    this.speech,
    this.envelope,
    this.chapters = const [],
  });

  final int episodeId;
  final List<int> values;
  final int hopMicros;
  final int durationMs;
  final int? preRollEndMs;

  /// Une octet par seconde, 0 musique … 255 parole. `null` : pas encore noté.
  final Uint8List? speech;

  /// Énergie toutes les 20 ms. `null` : épisode empreinté avant le recalage.
  /// L’analyse ne redécode pas seulement pour la remplir.
  final Uint8List? envelope;

  /// Chapitres déjà enregistrés, relus par le score de contexte.
  final List<AdContextChapter> chapters;
}

/// Gabarit déjà en base. Le rapprochement rapide s’en sert avant
/// de chercher des motifs nouveaux.
class KnownTemplate {
  const KnownTemplate({
    required this.id,
    required this.kind,
    required this.fingerprint,
    required this.durationMs,
    this.confidence,
  });

  final int id;
  final SkipSegmentKind kind;
  final List<int> fingerprint;
  final int durationMs;

  /// 0–100. `null` : gabarit posé avant le score.
  final int? confidence;
}

/// Passage à écrire pour un épisode.
class PlannedSegment {
  const PlannedSegment({
    required this.episodeId,
    required this.startMs,
    required this.endMs,
    required this.kind,
    required this.matches,
    required this.confidence,
  });

  final int episodeId;
  final int startMs;
  final int endMs;
  final SkipSegmentKind kind;
  final int matches;

  /// 0–100. Le saut n’en dépend pas.
  final int confidence;
}

/// Motif, nouveau ou déjà rattaché à un gabarit.
class PlannedPattern {
  const PlannedPattern({
    required this.templateId,
    required this.kind,
    required this.fingerprint,
    required this.durationMs,
    required this.segments,
    required this.confidence,
  });

  /// `null` : gabarit à créer.
  final int? templateId;
  final SkipSegmentKind kind;
  final List<int> fingerprint;
  final int durationMs;
  final List<PlannedSegment> segments;

  /// 0–100, recopié sur le gabarit.
  final int confidence;

  int get occurrences =>
      segments.map((segment) => segment.episodeId).toSet().length;
}

/// Plage retirée par l’utilisateur, rattachée à un épisode et, s’il
/// existait, au gabarit. L’analyse ne la propose plus.
class DismissedSpan {
  const DismissedSpan({
    required this.episodeId,
    required this.startMs,
    required this.endMs,
    this.templateId,
    this.kind,
  });

  final int episodeId;
  final int startMs;
  final int endMs;
  final int? templateId;
  final SkipSegmentKind? kind;
}

/// Moitié de la plus courte des deux plages. Un léger décalage de
/// l’analyse recouvre encore le passage retiré ou posé à la main.
bool spansOverlap(int startMs, int endMs, int otherStart, int otherEnd) {
  final overlap = math.min(endMs, otherEnd) - math.max(startMs, otherStart);
  final shorter = math.min(endMs - startMs, otherEnd - otherStart);
  return shorter > 0 && overlap * 2 >= shorter;
}

/// Vrai si le passage proposé est la réapparition d’un retrait.
///
/// Même type et recouvrement d’au moins la moitié de la plage retirée :
/// c’est le même contenu au même endroit, même avec un autre gabarit ou
/// une autre durée. Sinon, un gabarit différent ou une durée au moins
/// deux fois plus courte ou plus longue n’est pas le même passage. Un
/// court passage dans un long retrait, ou un long passage d’un autre
/// type, reste en place.
bool spanWasDismissed(
  List<DismissedSpan> dismissed, {
  required int episodeId,
  required int startMs,
  required int endMs,
  int? templateId,
  SkipSegmentKind? kind,
}) {
  final length = endMs - startMs;
  if (length <= 0) return false;
  for (final row in dismissed) {
    if (row.episodeId != episodeId) continue;
    final other = row.endMs - row.startMs;
    if (other <= 0) continue;
    final overlap = math.min(endMs, row.endMs) - math.max(startMs, row.startMs);
    if (overlap <= 0) continue;
    final sameKind = kind != null && row.kind != null && kind == row.kind;
    if (sameKind && overlap * 2 >= other) return true;
    if (templateId != null &&
        row.templateId != null &&
        templateId != row.templateId) {
      continue;
    }
    final shorter = math.min(length, other);
    final longer = math.max(length, other);
    if (shorter * 2 < longer) continue;
    if (overlap * 2 >= shorter) return true;
  }
  return false;
}

/// Retire du plan les passages qui recouvrent une suppression.
AnalysisPlan dropDismissedSpans(
  AnalysisPlan plan,
  List<DismissedSpan> dismissed,
) {
  if (dismissed.isEmpty) return plan;
  final patterns = <PlannedPattern>[];
  for (final pattern in plan.patterns) {
    final segments = [
      for (final segment in pattern.segments)
        if (!spanWasDismissed(
          dismissed,
          episodeId: segment.episodeId,
          startMs: segment.startMs,
          endMs: segment.endMs,
          templateId: pattern.templateId,
          kind: segment.kind,
        ))
          segment,
    ];
    if (segments.isEmpty) continue;
    patterns.add(
      _withMatches(
        PlannedPattern(
          templateId: pattern.templateId,
          kind: pattern.kind,
          fingerprint: pattern.fingerprint,
          durationMs: pattern.durationMs,
          segments: segments,
          confidence: pattern.confidence,
        ),
      ),
    );
  }
  return AnalysisPlan(patterns);
}

/// Résultat pur, sans base. L’écriture est idempotente à part.
class AnalysisPlan {
  const AnalysisPlan(this.patterns);

  final List<PlannedPattern> patterns;
}

/// D’abord les gabarits connus, puis les motifs nouveaux.
///
/// Un épisode qui reconnaît déjà un gabarit n’est pas comparé aux autres.
/// [contextLayer] relit ensuite l’enveloppe, la parole et les chapitres
/// pour confirmer, rejeter ou proposer un passage.
AnalysisPlan buildAnalysisPlan({
  required List<FingerprintEpisode> episodes,
  required List<KnownTemplate> templates,
  int? focusEpisodeId,
  bool contextLayer = true,
  bool useMn04 = false,
  List<Mn04Cue> mn04 = const [],
  bool discover = true,
  List<DismissedSpan> dismissed = const [],
}) {
  final usable = [
    for (final episode in episodes)
      if (episode.values.length >= 8 && episode.hopMicros > 0) episode,
  ];
  final hop = usable.isEmpty ? 0 : usable.first.hopMicros;
  final byId = {for (final episode in usable) episode.episodeId: episode};
  final indexes = {
    for (final episode in usable) episode.episodeId: _Index(episode.values),
  };
  final patterns = <PlannedPattern>[];
  final claimed = <int, List<_Range>>{};
  final known = <int>{};

  for (final template in templates) {
    if (template.fingerprint.length < 8) continue;
    if (template.fingerprint.length <= _shortNeedleMax &&
        template.kind == SkipSegmentKind.sting) {
      final placed = _planShortSting(template, usable, hop, byId);
      if (placed == null) continue;
      for (final segment in placed) {
        known.add(segment.episodeId);
        (claimed[segment.episodeId] ??= []).add(
          _Range(segment.startMs, segment.endMs),
        );
      }
      patterns.add(
        _withMatches(
          PlannedPattern(
            templateId: template.id,
            kind: template.kind,
            fingerprint: template.fingerprint,
            durationMs: template.durationMs,
            segments: placed,
            confidence: _templateConfidence(template),
          ),
        ),
      );
      continue;
    }
    final segments = <PlannedSegment>[];
    for (final episode in usable) {
      if (episode.hopMicros != hop && hop != 0) continue;
      var ranges = template.fingerprint.length <= _shortNeedleMax
          ? _matchShortNeedle(template.fingerprint, episode.values).ranges
          : oncePerEpisode(template.kind)
          ? _matchOncePerEpisode(
              template.fingerprint,
              episode.values,
              index: indexes[episode.episodeId],
              fromStart: template.kind != SkipSegmentKind.outro,
            )
          : _matchNeedle(
              template.fingerprint,
              episode.values,
              requireTemplateShape: true,
              index: indexes[episode.episodeId],
            );
      if (oncePerEpisode(template.kind) && ranges.length > 1) {
        ranges.sort((a, b) => b.matches.compareTo(a.matches));
        ranges = [ranges.first];
      }
      for (final range in ranges) {
        final startMs = _indexMs(range.start, episode.hopMicros);
        var endMs = _indexMs(range.end, episode.hopMicros);
        // La suite s’arrête au premier trou. Un fondu réencodé en fait
        // un vers la fin, et la pub est coupée. Le gabarit a une durée :
        // on la reprend dès que l’empreinte entière est encore là.
        if (range.end - range.start == template.fingerprint.length) {
          final drawn = startMs + template.durationMs;
          if (drawn > startMs) endMs = drawn;
        }
        if (episode.durationMs > 0 && endMs > episode.durationMs) {
          endMs = episode.durationMs;
        }
        if (endMs <= startMs) continue;
        segments.add(
          PlannedSegment(
            episodeId: episode.episodeId,
            startMs: startMs,
            endMs: endMs,
            kind: template.kind,
            matches: 0,
            confidence: _templateConfidence(template),
          ),
        );
      }
    }
    if (segments.isEmpty) continue;
    final refinedSegments = _refinePlanned(segments, byId);
    for (final segment in refinedSegments) {
      known.add(segment.episodeId);
      (claimed[segment.episodeId] ??= []).add(
        _Range(segment.startMs, segment.endMs),
      );
    }
    patterns.add(
      _withMatches(
        PlannedPattern(
          templateId: template.id,
          kind: template.kind,
          fingerprint: template.fingerprint,
          durationMs: template.durationMs,
          segments: refinedSegments,
          confidence: _templateConfidence(template),
        ),
      ),
    );
  }

  // Sans découverte, seuls les gabarits donnés sont cherchés : pas de
  // nouveau motif par répétition, pas de couche de contexte.
  if (!discover) return dropDismissedSpans(AnalysisPlan(patterns), dismissed);
  final discovered = focusEpisodeId != null && known.contains(focusEpisodeId)
      ? const <DiscoveredPattern>[]
      : _discoverPatterns(
          usable,
          focusEpisodeId: focusEpisodeId,
          indexes: indexes,
          skipEpisodeIds: known,
        );
  for (final found in discovered) {
    final similar = _similarTemplate(found, templates);
    if (similar != null) {
      final extras = [
        for (final hit in found.occurrences)
          if (!_claimed(claimed, hit.episodeId, hit.startMs, hit.endMs)) hit,
      ];
      if (extras.isEmpty) continue;
      final host = patterns.indexWhere(
        (pattern) => pattern.templateId == similar.id,
      );
      final extraSegments = [
        for (final hit in extras)
          PlannedSegment(
            episodeId: hit.episodeId,
            startMs: hit.startMs,
            endMs: hit.endMs,
            kind: similar.kind,
            matches: 0,
            confidence: _templateConfidence(similar),
          ),
      ];
      if (host >= 0) {
        patterns[host] = _withMatches(
          PlannedPattern(
            templateId: similar.id,
            kind: similar.kind,
            fingerprint: patterns[host].fingerprint,
            durationMs: patterns[host].durationMs,
            segments: [...patterns[host].segments, ...extraSegments],
            confidence: patterns[host].confidence,
          ),
        );
      } else {
        patterns.add(
          _withMatches(
            PlannedPattern(
              templateId: similar.id,
              kind: similar.kind,
              fingerprint: found.fingerprint,
              durationMs: found.durationMs,
              segments: extraSegments,
              confidence: _templateConfidence(similar),
            ),
          ),
        );
      }
      for (final hit in extras) {
        (claimed[hit.episodeId] ??= []).add(_Range(hit.startMs, hit.endMs));
      }
      continue;
    }

    final fresh = [
      for (final hit in found.occurrences)
        if (!_claimed(claimed, hit.episodeId, hit.startMs, hit.endMs)) hit,
    ];
    if (fresh.isEmpty) continue;
    final decision = fresh.length == found.occurrences.length
        ? found.classification
        : _keep(fresh, byId);
    if (decision == null) continue;
    final kind = decision.kind ?? SkipSegmentKind.other;
    patterns.add(
      _withMatches(
        PlannedPattern(
          templateId: null,
          kind: kind,
          fingerprint: found.fingerprint,
          durationMs: found.durationMs,
          confidence: decision.confidence,
          segments: [
            for (final hit in fresh)
              PlannedSegment(
                episodeId: hit.episodeId,
                startMs: hit.startMs,
                endMs: hit.endMs,
                kind: kind,
                matches: 0,
                confidence: decision.confidence,
              ),
          ],
        ),
      ),
    );
  }
  final plan = AnalysisPlan(patterns);
  if (!contextLayer) return dropDismissedSpans(plan, dismissed);
  return dropDismissedSpans(
    _withContext(plan, byId, useMn04: useMn04, mn04: mn04),
    dismissed,
  );
}

AnalysisPlan _withContext(
  AnalysisPlan plan,
  Map<int, FingerprintEpisode> byId, {
  required bool useMn04,
  required List<Mn04Cue> mn04,
}) {
  final episodes = {
    for (final episode in byId.values)
      episode.episodeId: AdContextEpisode(
        durationMs: episode.durationMs,
        envelope: episode.envelope,
        speech: episode.speech,
        chapters: episode.chapters,
      ),
  };
  final kept = <PlannedPattern>[];
  final keptHits = <AdContextHit>[];
  for (final pattern in plan.patterns) {
    final fusion = fuseAdContext(
      matches: [
        for (final segment in pattern.segments)
          AdContextHit(
            episodeId: segment.episodeId,
            startMs: segment.startMs,
            endMs: segment.endMs,
          ),
      ],
      episodes: episodes,
      useMn04: useMn04,
      mn04: mn04,
      propose: false,
    );
    if (fusion.matches.isEmpty) continue;
    final ids = fusion.matches.map((hit) => hit.episodeId).toSet();
    final intra = pattern.segments.map((s) => s.episodeId).toSet().length < 2;
    if (pattern.templateId == null && ids.length < 2 && !intra) continue;
    final duration = fusion.matches
        .map((hit) => hit.endMs - hit.startMs)
        .reduce(math.max);
    keptHits.addAll(fusion.matches);
    final byStart = {
      for (final segment in pattern.segments)
        (segment.episodeId, segment.startMs): segment,
    };
    kept.add(
      PlannedPattern(
        templateId: pattern.templateId,
        kind: pattern.kind,
        fingerprint: pattern.fingerprint,
        durationMs: duration,
        confidence: pattern.confidence,
        segments: [
          for (final hit in fusion.matches)
            PlannedSegment(
              episodeId: hit.episodeId,
              startMs: hit.startMs,
              endMs: hit.endMs,
              kind: pattern.kind,
              matches: ids.length,
              confidence:
                  byStart[(hit.episodeId, hit.startMs)]?.confidence ??
                  pattern.confidence,
            ),
        ],
      ),
    );
  }
  final extra = fuseAdContext(
    matches: const [],
    episodes: episodes,
    useMn04: useMn04,
    mn04: mn04,
  );
  for (final hit in extra.proposed) {
    if (_contextOverlaps(hit, keptHits)) continue;
    final episode = byId[hit.episodeId];
    if (episode == null) continue;
    final from = _pointsForMs(hit.startMs, episode.hopMicros);
    final to = math.min(
      episode.values.length,
      _pointsForMs(hit.endMs, episode.hopMicros),
    );
    if (to - from < 8) continue;
    final length = hit.endMs - hit.startMs;
    final kind = length > _longReadMs
        ? SkipSegmentKind.sponsor
        : episode.durationMs - hit.startMs <= outroWindowMs
        ? SkipSegmentKind.outro
        : SkipSegmentKind.ad;
    final confidence = (hit.score * 70).round().clamp(8, 70);
    keptHits.add(hit);
    kept.add(
      PlannedPattern(
        templateId: null,
        kind: kind,
        fingerprint: episode.values.sublist(from, to),
        durationMs: length,
        confidence: confidence,
        segments: [
          PlannedSegment(
            episodeId: hit.episodeId,
            startMs: hit.startMs,
            endMs: hit.endMs,
            kind: kind,
            matches: 1,
            confidence: confidence,
          ),
        ],
      ),
    );
  }
  return AnalysisPlan(kept);
}

bool _contextOverlaps(AdContextHit hit, List<AdContextHit> others) {
  for (final other in others) {
    if (other.episodeId != hit.episodeId) continue;
    if (_overlapFraction(hit.startMs, hit.endMs, other.startMs, other.endMs) >=
        0.5) {
      return true;
    }
  }
  return false;
}

/// Motif repéré entre épisodes, avant l’écriture.
class DiscoveredPattern {
  const DiscoveredPattern({
    required this.fingerprint,
    required this.durationMs,
    required this.occurrences,
    required this.classification,
  });

  final List<int> fingerprint;
  final int durationMs;
  final List<SegmentOccurrence> occurrences;
  final SegmentClassification classification;
}

/// Index inversé et vote par décalage, sur les empreintes données.
///
/// [focusEpisodeId] ne compare que les paires qui contiennent cet
/// épisode. Les motifs déjà posés en gabarit sont réappliqués à part.
/// L’index de chaque épisode n’est construit qu’une fois.
///
/// Chaque épisode est comparé à lui-même, puis aux suivants dans l’ordre,
/// jusqu’au premier qui partage un passage. Un second passage qui
/// n’existe que plus loin n’est pas cherché.
List<DiscoveredPattern> discoverPatterns(
  List<FingerprintEpisode> episodes, {
  int? focusEpisodeId,
}) {
  return _discoverPatterns(episodes, focusEpisodeId: focusEpisodeId);
}

List<DiscoveredPattern> _discoverPatterns(
  List<FingerprintEpisode> episodes, {
  int? focusEpisodeId,
  Map<int, _Index>? indexes,
  Set<int> skipEpisodeIds = const {},
}) {
  if (episodes.isEmpty) return const [];
  final byId = {for (final episode in episodes) episode.episodeId: episode};
  final built =
      indexes ??
      {
        for (final episode in episodes)
          episode.episodeId: _Index(episode.values),
      };
  final clusters = _Clusters();
  for (var i = 0; i < episodes.length; i++) {
    final left = episodes[i];
    if (skipEpisodeIds.contains(left.episodeId)) continue;
    if (focusEpisodeId != null && left.episodeId != focusEpisodeId) continue;
    final own = built[left.episodeId];
    if (own != null) {
      _compare(left, left, clusters, self: true, index: own);
    }
    for (var j = 0; j < episodes.length; j++) {
      if (j == i) continue;
      if (focusEpisodeId == null && j < i) continue;
      final index = built[episodes[j].episodeId];
      if (index == null) continue;
      if (_compare(left, episodes[j], clusters, self: false, index: index)) {
        break;
      }
    }
  }
  return _materialize(clusters, byId);
}

Map<String, Object?> encodeAnalysisInput({
  required List<FingerprintEpisode> episodes,
  required List<KnownTemplate> templates,
}) {
  return {
    'episodes': [
      for (final episode in episodes)
        <Object?>[
          episode.episodeId,
          episode.hopMicros,
          episode.durationMs,
          episode.preRollEndMs,
          encodeFingerprint(episode.values),
          episode.speech,
          episode.envelope,
          [
            for (final chapter in episode.chapters)
              <Object?>[chapter.startMs, chapter.endMs, chapter.title],
          ],
        ],
    ],
    'templates': [
      for (final template in templates)
        <Object?>[
          template.id,
          template.kind.name,
          template.durationMs,
          encodeFingerprint(template.fingerprint),
          template.confidence,
        ],
    ],
  };
}

/// Entrée d’isolate : le message ne contient que des types transportables.
Map<String, Object?> planAnalysisMessage(Map<String, Object?> message) {
  final episodes = <FingerprintEpisode>[];
  for (final raw in message['episodes']! as List) {
    final row = raw! as List;
    final blob = _bytes(row[4]) ?? Uint8List(0);
    episodes.add(
      FingerprintEpisode(
        episodeId: row[0]! as int,
        hopMicros: row[1]! as int,
        durationMs: row[2]! as int,
        preRollEndMs: row[3] as int?,
        values: decodeFingerprint(blob),
        speech: row.length > 5 ? _bytes(row[5]) : null,
        envelope: row.length > 6 ? _bytes(row[6]) : null,
        chapters: row.length > 7 ? _chaptersOf(row[7]) : const [],
      ),
    );
  }
  final templates = <KnownTemplate>[];
  for (final raw in message['templates']! as List) {
    final row = raw! as List;
    templates.add(
      KnownTemplate(
        id: row[0]! as int,
        kind: _kindOf(row[1]! as String),
        durationMs: row[2]! as int,
        fingerprint: decodeFingerprint(_bytes(row[3]) ?? Uint8List(0)),
        confidence: row.length > 4 ? row[4] as int? : null,
      ),
    );
  }
  return _encodePlan(
    buildAnalysisPlan(
      episodes: episodes,
      templates: templates,
      focusEpisodeId: message['focus'] as int?,
      contextLayer: message['context'] != false,
      useMn04: message['mn04'] == true,
      mn04: _mn04Of(message['mn04Cues']),
      discover: message['discover'] != false,
      dismissed: _dismissedOf(message['dismissed']),
    ),
  );
}

List<DismissedSpan> _dismissedOf(Object? raw) {
  if (raw is! List) return const [];
  final spans = <DismissedSpan>[];
  for (final item in raw) {
    if (item is! List || item.length < 3) continue;
    final episodeId = item[0];
    final start = item[1];
    final end = item[2];
    if (episodeId is! int || start is! int || end is! int || end <= start) {
      continue;
    }
    final template = item.length > 3 ? item[3] : null;
    spans.add(
      DismissedSpan(
        episodeId: episodeId,
        startMs: start,
        endMs: end,
        templateId: template is int ? template : null,
      ),
    );
  }
  return spans;
}

List<AdContextChapter> _chaptersOf(Object? raw) {
  if (raw is! List) return const [];
  final chapters = <AdContextChapter>[];
  for (final item in raw) {
    if (item is! List || item.length < 3) continue;
    final start = item[0];
    final end = item[1];
    final title = item[2];
    if (start is! int || end is! int || title is! String) continue;
    if (end <= start) continue;
    chapters.add(AdContextChapter(startMs: start, endMs: end, title: title));
  }
  return chapters;
}

List<Mn04Cue> _mn04Of(Object? raw) {
  if (raw is! List) return const [];
  final cues = <Mn04Cue>[];
  for (final item in raw) {
    if (item is! List || item.length < 8) continue;
    final episodeId = item[0];
    final start = item[1];
    final end = item[2];
    if (episodeId is! int || start is! int || end is! int) continue;
    cues.add(
      Mn04Cue(
        episodeId: episodeId,
        startMs: start,
        endMs: end,
        speech: _asDouble(item[3]),
        music: _asDouble(item[4]),
        jingle: _asDouble(item[5]),
        backgroundMusic: _asDouble(item[6]),
        scoreJump: _asDouble(item[7]),
      ),
    );
  }
  return cues;
}

double _asDouble(Object? raw) {
  if (raw is double) return raw;
  if (raw is int) return raw.toDouble();
  return 0;
}

AnalysisPlan decodeAnalysisPlan(Map<Object?, Object?> message) {
  final patterns = <PlannedPattern>[];
  for (final raw in message['patterns']! as List) {
    final row = _map(raw);
    final segments = <PlannedSegment>[];
    for (final item in row['segments']! as List) {
      final segment = _map(item);
      segments.add(
        PlannedSegment(
          episodeId: segment['episodeId']! as int,
          startMs: segment['startMs']! as int,
          endMs: segment['endMs']! as int,
          kind: _kindOf(segment['kind']! as String),
          matches: segment['matches']! as int,
          confidence: segment['confidence'] as int? ?? crossEpisodeConfidence,
        ),
      );
    }
    patterns.add(
      PlannedPattern(
        templateId: row['templateId'] as int?,
        kind: _kindOf(row['kind']! as String),
        fingerprint: (row['fingerprint']! as List).cast<int>(),
        durationMs: row['durationMs']! as int,
        segments: segments,
        confidence: row['confidence'] as int? ?? crossEpisodeConfidence,
      ),
    );
  }
  return AnalysisPlan(patterns);
}

Map<Object?, Object?> _map(Object? raw) {
  return Map<Object?, Object?>.from(raw! as Map);
}

Map<String, Object?> _encodePlan(AnalysisPlan plan) {
  return {
    'patterns': [
      for (final pattern in plan.patterns)
        <String, Object?>{
          'templateId': pattern.templateId,
          'kind': pattern.kind.name,
          'durationMs': pattern.durationMs,
          'fingerprint': pattern.fingerprint,
          'confidence': pattern.confidence,
          'segments': [
            for (final segment in pattern.segments)
              <String, Object?>{
                'episodeId': segment.episodeId,
                'startMs': segment.startMs,
                'endMs': segment.endMs,
                'kind': segment.kind.name,
                'matches': segment.matches,
                'confidence': segment.confidence,
              },
          ],
        },
    ],
  };
}

/// Vrai si la paire a partagé au moins un passage.
bool _compare(
  FingerprintEpisode a,
  FingerprintEpisode b,
  _Clusters clusters, {
  required bool self,
  required _Index index,
}) {
  if (a.hopMicros != b.hopMicros || a.values.isEmpty || b.values.isEmpty) {
    return false;
  }
  var shared = false;
  final hop = a.hopMicros;
  final minDelta = self ? _pointsForMs(selfMatchMinOffsetMs, hop) : null;
  final votes = <int, _Tally>{};
  for (var i = 0; i < a.values.length; i++) {
    final hits = index.offsets[a.values[i]];
    if (hits == null) continue;
    for (final j in hits) {
      final delta = i - j;
      if (minDelta != null && delta < minDelta) continue;
      _vote(votes, delta, i);
    }
  }
  final candidates = [
    for (final entry in votes.entries)
      if (entry.value.count >= _minVotes) entry,
  ]..sort((left, right) => right.value.count.compareTo(left.value.count));
  final limited = candidates.length > _maxCandidateDeltas
      ? candidates.sublist(0, _maxCandidateDeltas)
      : candidates;
  for (final candidate in limited) {
    final (low, high, count) = candidate.value.densest();
    final span = high - low + 1;
    // Des ancres trop espacées ne font pas une pub : on évite de
    // reparcourir tout l’épisode pour un décalage de silence.
    if (span > count * 80 + 128) continue;
    final window = _tightSpan(a.values, b.values, candidate.key, low, high);
    for (final run in _runs(
      a.values,
      b.values,
      candidate.key,
      from: window.$1,
      to: window.$2,
    )) {
      final points = run.end - run.start;
      final durationMs = _spanMs(points, hop);
      final startA = _indexMs(run.start, hop);
      final startB = _indexMs(run.start - candidate.key, hop);
      final long = durationMs >= adMinDurationMs;
      final jingle =
          durationMs >= jingleMinDurationMs &&
          startA <= jingleSearchWindowMs &&
          startB >= 0 &&
          startB <= jingleSearchWindowMs;
      if (!long && !jingle) continue;
      if (!chromaprintAgreementOk(run.matches, points)) continue;
      final pieces = _splitWeak(a.values, b.values, candidate.key, run);
      for (final piece in pieces) {
        if (_keepRun(a, b, candidate.key, piece, hop, clusters)) shared = true;
      }
    }
  }
  return shared;
}

bool _keepRun(
  FingerprintEpisode a,
  FingerprintEpisode b,
  int delta,
  _Range input,
  int hop,
  _Clusters clusters,
) {
  final run = _envelopeTrim(a, b, delta, input, hop);
  if (run == null) return false;
  final points = run.end - run.start;
  final durationMs = _spanMs(points, hop);
  final startA = _indexMs(run.start, hop);
  final startB = _indexMs(run.start - delta, hop);
  final long = durationMs >= adMinDurationMs;
  final jingle =
      durationMs >= jingleMinDurationMs &&
      startA <= jingleSearchWindowMs &&
      startB >= 0 &&
      startB <= jingleSearchWindowMs;
  if (!long && !jingle) return false;
  if (durationMs > comparisonMaxPortionMs) return false;
  if (!chromaprintAgreementOk(run.matches, points)) return false;
  if (!_distinctive(a.values, run.start, run.end)) return false;
  clusters.add(
    a.episodeId,
    run.start,
    run.end,
    b.episodeId,
    run.start - delta,
    run.end - delta,
    hop,
  );
  return true;
}

/// Fenêtre de vérification d’enveloppe : une seconde, pas d’une demi.
const _verifyWindowFrames = 50;
const _verifyStepFrames = 25;

/// Corrélation d’enveloppe minimum d’une fenêtre partagée.
const envelopeVerifyMinCorrelation = 0.9;

/// Chromaprint ne voit que 12 bandes de chroma, chacune sur environ 2 s :
/// une voix sur les mêmes notes que la pub suit le même décalage. On ne
/// garde que la plus longue suite de fenêtres où les deux enveloppes
/// d’énergie se suivent vraiment. Chaque fenêtre se recale de ±40 ms,
/// pour une copie un peu plus rapide. Sans enveloppe, rien ne change.
_Range? _envelopeTrim(
  FingerprintEpisode a,
  FingerprintEpisode b,
  int delta,
  _Range run,
  int hop,
) {
  final ea = a.envelope;
  final eb = b.envelope;
  if (ea == null || eb == null || ea.isEmpty || eb.isEmpty) return run;
  final hopMs = hop / 1000;
  final fromA = (run.start * hopMs / envelopeHopMs).floor();
  final toA = (run.end * hopMs / envelopeHopMs).ceil();
  final coarse = (delta * hopMs / envelopeHopMs).round();
  if (toA > ea.length || toA - coarse > eb.length) return run;
  final reach = (hopMs / envelopeHopMs).ceil();
  var bestShift = coarse;
  var best = -2.0;
  for (var shift = coarse - reach; shift <= coarse + reach; shift++) {
    final score = _pearson(ea, eb, fromA, toA, shift);
    if (score > best) {
      best = score;
      bestShift = shift;
    }
  }
  var runStart = -1;
  var bestFrom = -1;
  var bestTo = -1;
  var drift = 0;
  var lastGood = -1;
  for (var w = fromA; w + _verifyWindowFrames <= toA; w += _verifyStepFrames) {
    var local = -2.0;
    var localDrift = drift;
    for (var d = drift - 2; d <= drift + 2; d++) {
      final score = _pearson(ea, eb, w, w + _verifyWindowFrames, bestShift + d);
      if (score > local) {
        local = score;
        localDrift = d;
      }
    }
    final good = local >= envelopeVerifyMinCorrelation;
    if (good) {
      drift = localDrift;
      if (runStart < 0) runStart = w;
      lastGood = w + _verifyWindowFrames;
      if (lastGood - runStart > bestTo - bestFrom) {
        bestFrom = runStart;
        bestTo = lastGood;
      }
    } else {
      runStart = -1;
    }
  }
  if (bestFrom < 0) return null;
  final start = math.max(run.start, (bestFrom * envelopeHopMs / hopMs).ceil());
  final end = math.min(run.end, (bestTo * envelopeHopMs / hopMs).floor());
  if (end <= start) return null;
  if (start == run.start && end == run.end) return run;
  var matches = 0;
  for (var i = start; i < end; i++) {
    if (chromaprintValuesMatch(a.values[i], b.values[i - delta])) matches++;
  }
  return _Range(start, end, matches);
}

/// Écart-type sous 8 % de la moyenne (au carré) : niveau tenu, silence,
/// ton ou bruit.
const _steadyCv2 = 0.0064;

/// Corrélation de Pearson entre `ea[i]` et `eb[i - shift]`. Une fenêtre au
/// niveau tenu (silence, ton, bruit) ne prouve rien : elle vaut 0. Deux
/// bruits au même niveau ne passent donc pas pour la même pub.
double _pearson(Uint8List ea, Uint8List eb, int from, int to, int shift) {
  var n = 0;
  var sa = 0.0;
  var sb = 0.0;
  var saa = 0.0;
  var sbb = 0.0;
  var sab = 0.0;
  for (var i = from; i < to; i++) {
    final j = i - shift;
    if (i < 0 || i >= ea.length || j < 0 || j >= eb.length) continue;
    final x = ea[i].toDouble();
    final y = eb[j].toDouble();
    n++;
    sa += x;
    sb += y;
    saa += x * x;
    sbb += y * y;
    sab += x * y;
  }
  if (n < 8) return -1;
  final va = saa - sa * sa / n;
  final vb = sbb - sb * sb / n;
  final steadyA = va <= _steadyCv2 * sa * sa / n;
  final steadyB = vb <= _steadyCv2 * sb * sb / n;
  if (steadyA || steadyB) return 0;
  return (sab - sa * sb / n) / math.sqrt(va * vb);
}

class _Index {
  _Index(List<int> values) {
    final buckets = <int, List<int>>{};
    for (var i = 0; i < values.length; i++) {
      (buckets[values[i]] ??= []).add(i);
    }
    for (final entry in buckets.entries) {
      final offsets = entry.value;
      if (offsets.length <= _commonValueCap) {
        this.offsets[entry.key] = offsets;
        continue;
      }
      final kept = <int>[];
      final step = offsets.length / _commonValueCap;
      for (var i = 0; i < _commonValueCap; i++) {
        kept.add(offsets[(i * step).floor()]);
      }
      this.offsets[entry.key] = kept;
    }
  }

  final offsets = <int, List<int>>{};
}

class _Range {
  const _Range(this.start, this.end, [this.matches = 0]);

  final int start;
  final int end;
  final int matches;
}

List<_Range> _runs(List<int> a, List<int> b, int delta, {int? from, int? to}) {
  var startI = math.max(0, delta);
  var endI = math.min(a.length, b.length + delta);
  if (from != null && from > startI) startI = from;
  if (to != null && to < endI) endI = to;
  final found = <_Range>[];
  var runStart = -1;
  var last = -1;
  var gap = 0;
  var matches = 0;
  void close() {
    if (runStart >= 0 && last >= runStart) {
      found.add(_Range(runStart, last + 1, matches));
    }
    runStart = -1;
    last = -1;
    gap = 0;
    matches = 0;
  }

  for (var i = startI; i < endI; i++) {
    if (chromaprintValuesMatch(a[i], b[i - delta])) {
      if (runStart < 0) runStart = i;
      last = i;
      gap = 0;
      matches++;
    } else if (runStart >= 0) {
      gap++;
      if (gap > chromaprintMaxGapPoints) close();
    }
  }
  close();
  return found;
}

/// Coupe un passage dont une fenêtre d’environ une seconde ne correspond
/// presque plus. Les deux morceaux sont revus ensuite pour la durée.
List<_Range> _splitWeak(List<int> a, List<int> b, int delta, _Range run) {
  const window = 8;
  const minHits = 3;
  final length = run.end - run.start;
  if (length <= window) return [run];
  final cuts = <int>[];
  var weak = -1;
  for (var i = run.start; i + window <= run.end; i++) {
    var hits = 0;
    for (var j = i; j < i + window; j++) {
      if (chromaprintValuesMatch(a[j], b[j - delta])) hits++;
    }
    if (hits < minHits) {
      if (weak < 0) weak = i;
    } else if (weak >= 0) {
      cuts.add(weak + window ~/ 2);
      weak = -1;
    }
  }
  if (weak >= 0) cuts.add(weak + window ~/ 2);
  if (cuts.isEmpty) return [run];
  final pieces = <_Range>[];
  var cursor = run.start;
  for (final cut in cuts) {
    if (cut - cursor >= 8) {
      pieces.add(_Range(cursor, cut, _countMatches(a, b, delta, cursor, cut)));
    }
    cursor = cut;
  }
  if (run.end - cursor >= 8) {
    pieces.add(
      _Range(cursor, run.end, _countMatches(a, b, delta, cursor, run.end)),
    );
  }
  return pieces.isEmpty ? [run] : pieces;
}

int _countMatches(List<int> a, List<int> b, int delta, int start, int end) {
  var matches = 0;
  for (var i = start; i < end; i++) {
    if (chromaprintValuesMatch(a[i], b[i - delta])) matches++;
  }
  return matches;
}

/// Positions gardées par décalage, pour trouver où les voix se tassent.
const _tallyKeep = 256;

/// Fenêtre où l’on cherche le paquet de voix le plus dense.
const _densestWindowPoints = 512;

class _Tally {
  _Tally(int index) : count = 1, min = index, max = index, hits = [index];

  int count;
  int min;
  int max;
  final List<int> hits;

  /// Des voix éparses sur tout l’épisode (hasard, bruit) ne doivent pas
  /// masquer le paquet serré d’une pub : on borne au paquet le plus dense.
  (int, int, int) densest() {
    if (max - min < _densestWindowPoints) return (min, max, count);
    final sorted = [...hits]..sort();
    var bestL = 0;
    var bestN = 0;
    var right = 0;
    for (var left = 0; left < sorted.length; left++) {
      while (right < sorted.length &&
          sorted[right] - sorted[left] < _densestWindowPoints) {
        right++;
      }
      if (right - left > bestN) {
        bestN = right - left;
        bestL = left;
      }
    }
    return (sorted[bestL], sorted[bestL + bestN - 1], bestN);
  }
}

void _vote(Map<int, _Tally> votes, int delta, int index) {
  final current = votes[delta];
  if (current != null) {
    current.count++;
    if (index < current.min) current.min = index;
    if (index > current.max) current.max = index;
    if (current.hits.length < _tallyKeep) current.hits.add(index);
    return;
  }
  if (votes.length < _maxVoteKeys) {
    votes[delta] = _Tally(index);
    return;
  }
  votes.removeWhere((_, tally) => tally.count < 2);
  if (votes.length >= _maxVoteKeys) return;
  votes[delta] = _Tally(index);
}

/// Étend [min] et [max] tant que la distance de Hamming suit, puis
/// s’arrête au premier trou trop long. Le parcours ne couvre que le passage.
(int, int) _tightSpan(
  List<int> a,
  List<int> b,
  int delta,
  int minIndex,
  int maxIndex,
) {
  final startLimit = math.max(0, delta);
  final endLimit = math.min(a.length, b.length + delta);
  if (endLimit <= startLimit) return (startLimit, startLimit);
  var lo = minIndex.clamp(startLimit, endLimit - 1);
  var hi = maxIndex.clamp(lo, endLimit - 1);
  var gap = 0;
  for (var i = lo - 1; i >= startLimit; i--) {
    if (chromaprintValuesMatch(a[i], b[i - delta])) {
      lo = i;
      gap = 0;
    } else if (++gap > chromaprintMaxGapPoints) {
      break;
    }
  }
  gap = 0;
  for (var i = hi + 1; i < endLimit; i++) {
    if (chromaprintValuesMatch(a[i], b[i - delta])) {
      hi = i;
      gap = 0;
    } else if (++gap > chromaprintMaxGapPoints) {
      break;
    }
  }
  return (lo, hi + 1);
}

/// Intro ou outro : le passage entier s’il se répète, sinon le début
/// (intro) ou la fin (outro) qui se répète vraiment.
///
/// Une intro marquée contient souvent un indicatif commun, puis le
/// nom de l’invité. Exiger tout le passage ne le retrouve nulle part.
/// Corrélation d’enveloppe à partir de laquelle une virgule déjà reconnue
/// est la même forme, plus loin dans l’épisode. En dessous, un crescendo
/// quelconque.
const _stingShapeCorrelation = 0.96;

/// Une ancre d’enveloppe : toutes les trames collent, et la distance
/// moyenne reste sous 4 bits. Au-delà, la forme d’onde n’est pas fiable.
const _stingAnchorBits = 4;

class _ShortNeedleHits {
  const _ShortNeedleHits(this.ranges, {this.anchor, this.anchorDistance});

  final List<_Range> ranges;

  /// Index de la copie dont chaque trame reste dans le budget.
  final int? anchor;
  final int? anchorDistance;
}

/// Toutes les copies d’un passage court. L’index exact rate une virgule
/// dont aucune valeur n’est identique, alors que la plupart restent
/// à quelques bits. La moitié des trames ne suffit pas : le reste du
/// passage doit rester dans le même budget, sinon une voix quelconque
/// est prise pour l’empreinte.
_ShortNeedleHits _matchShortNeedle(List<int> needle, List<int> haystack) {
  if (needle.length < 8 || haystack.length < needle.length) {
    return const _ShortNeedleHits([]);
  }
  final need = (needle.length + 1) ~/ 2;
  final maxDistance = needle.length * chromaprintMaxHammingBits;
  final anchorBudget = needle.length * _stingAnchorBits;
  final found = <_Range>[];
  var anchor = -1;
  var anchorDistance = anchorBudget + 1;
  var start = 0;
  while (start + needle.length <= haystack.length) {
    final first = _needleScore(needle, haystack, start);
    if (first.matches < need) {
      start++;
      continue;
    }
    var bestStart = -1;
    var best = -1;
    var bestDistance = maxDistance + 1;
    final limit = start + needle.length;
    for (
      var at = start;
      at <= limit && at + needle.length <= haystack.length;
      at++
    ) {
      final score = at == start ? first : _needleScore(needle, haystack, at);
      if (score.matches == needle.length && score.distance < anchorDistance) {
        anchor = at;
        anchorDistance = score.distance;
      }
      if (score.matches < need || score.distance > maxDistance) continue;
      if (score.matches > best ||
          (score.matches == best && score.distance < bestDistance)) {
        best = score.matches;
        bestDistance = score.distance;
        bestStart = at;
      }
    }
    if (bestStart < 0) {
      start++;
      continue;
    }
    if (_distinctive(haystack, bestStart, bestStart + needle.length)) {
      found.add(_Range(bestStart, bestStart + needle.length, best));
    }
    start = bestStart + needle.length;
  }
  return _ShortNeedleHits(
    _mergeRanges(found),
    anchor: anchor < 0 ? null : anchor,
    anchorDistance: anchor < 0 ? null : anchorDistance,
  );
}

/// Chromaprint ne retrouve qu’une virgule sur quatre : les autres ont la
/// même enveloppe d’énergie, mais plus les mêmes bits. On prend la copie
/// dont l’empreinte colle, et on repose cette forme partout où l’onde
/// la répète.
List<PlannedSegment>? _planShortSting(
  KnownTemplate template,
  List<FingerprintEpisode> episodes,
  int hop,
  Map<int, FingerprintEpisode> byId,
) {
  final byEpisode = <int, List<_Range>>{};
  Uint8List? shape;
  var shapeDistance = 1 << 30;
  for (final episode in episodes) {
    if (episode.hopMicros != hop && hop != 0) continue;
    final found = _matchShortNeedle(template.fingerprint, episode.values);
    byEpisode[episode.episodeId] = found.ranges;
    final anchor = found.anchor;
    final distance = found.anchorDistance;
    final envelope = episode.envelope;
    if (anchor == null ||
        distance == null ||
        envelope == null ||
        distance >= shapeDistance) {
      continue;
    }
    final slice = _stingShape(
      envelope,
      _indexMs(anchor, episode.hopMicros),
      template.durationMs,
    );
    if (slice == null) continue;
    shape = slice;
    shapeDistance = distance;
  }
  final segments = <PlannedSegment>[];
  for (final episode in episodes) {
    final ranges = byEpisode[episode.episodeId];
    if (ranges == null) continue;
    final envelope = episode.envelope;
    final copies = shape == null || envelope == null
        ? const <int>[]
        : _stingShapeStarts(envelope, shape);
    final taken = <int>[];
    for (final range in ranges) {
      final startMs = _indexMs(range.start, episode.hopMicros);
      final endMs = _indexMs(range.end, episode.hopMicros);
      if (endMs <= startMs) continue;
      final copy = _takeNear(copies, startMs, template.durationMs);
      if (shape != null && envelope != null && copy == null) continue;
      final start = copy ?? startMs;
      final end = copy == null ? endMs : start + template.durationMs;
      taken.add(start);
      segments.add(
        PlannedSegment(
          episodeId: episode.episodeId,
          startMs: start,
          endMs: end,
          kind: template.kind,
          matches: range.matches,
          confidence: _templateConfidence(template),
        ),
      );
    }
    for (final start in copies) {
      if (taken.any((at) => (at - start).abs() <= template.durationMs)) {
        continue;
      }
      if (episode.durationMs > 0 && start >= episode.durationMs) continue;
      var end = start + template.durationMs;
      if (episode.durationMs > 0 && end > episode.durationMs) {
        end = episode.durationMs;
      }
      if (end - start < template.durationMs ~/ 2) continue;
      segments.add(
        PlannedSegment(
          episodeId: episode.episodeId,
          startMs: start,
          endMs: end,
          kind: template.kind,
          matches: template.fingerprint.length,
          confidence: _templateConfidence(template),
        ),
      );
    }
  }
  if (segments.isEmpty) return null;
  return _refinePlanned(segments, byId);
}

Uint8List? _stingShape(Uint8List envelope, int startMs, int durationMs) {
  if (durationMs < envelopeHopMs * 8) return null;
  final from = msToEnvelopeIndex(startMs);
  final count = (durationMs / envelopeHopMs).ceil();
  if (from < 0 || count < 8 || from + count > envelope.length) return null;
  return Uint8List.sublistView(envelope, from, from + count);
}

/// Débuts, en millisecondes, où [shape] se répète dans l’épisode.
List<int> _stingShapeStarts(Uint8List envelope, Uint8List shape) {
  if (shape.length < 8 || envelope.length < shape.length) return const [];
  final starts = <int>[];
  var index = 0;
  const step = 4;
  while (index + shape.length <= envelope.length) {
    final first = _pearson(envelope, shape, index, index + shape.length, index);
    if (first < _stingShapeCorrelation) {
      index += step;
      continue;
    }
    var bestAt = index;
    var best = first;
    final limit = math.min(
      index + shape.length,
      envelope.length - shape.length,
    );
    for (var at = index + 1; at <= limit; at++) {
      final score = _pearson(envelope, shape, at, at + shape.length, at);
      if (score > best) {
        best = score;
        bestAt = at;
      }
    }
    if (best >= _stingShapeCorrelation) {
      starts.add(envelopeIndexToMs(bestAt));
    }
    index = bestAt + shape.length;
  }
  return starts;
}

int? _takeNear(List<int> starts, int target, int slack) {
  var bestIndex = -1;
  var bestGap = slack + 1;
  for (var i = 0; i < starts.length; i++) {
    final gap = (starts[i] - target).abs();
    if (gap <= slack && gap < bestGap) {
      bestGap = gap;
      bestIndex = i;
    }
  }
  if (bestIndex < 0) return null;
  return starts.removeAt(bestIndex);
}

({int matches, int distance}) _needleScore(
  List<int> needle,
  List<int> haystack,
  int start,
) {
  var matches = 0;
  var distance = 0;
  for (var i = 0; i < needle.length; i++) {
    final bits = hammingDistance32(needle[i], haystack[start + i]);
    distance += bits;
    if (bits <= chromaprintMaxHammingBits) matches++;
  }
  return (matches: matches, distance: distance);
}

List<_Range> _matchOncePerEpisode(
  List<int> needle,
  List<int> haystack, {
  required _Index? index,
  required bool fromStart,
}) {
  final full = _matchNeedle(
    needle,
    haystack,
    requireTemplateShape: true,
    index: index,
    bestOnly: true,
  );
  if (full.isNotEmpty) return full;
  // Environ 2 s. En dessous, le passage entier a déjà été tenté.
  const probePoints = 16;
  if (needle.length <= probePoints) return const [];
  final probe = fromStart
      ? needle.sublist(0, probePoints)
      : needle.sublist(needle.length - probePoints);
  final located = _matchNeedle(
    probe,
    haystack,
    requireTemplateShape: true,
    index: index,
    bestOnly: true,
  );
  if (located.isEmpty) return const [];
  final hit = located.single;
  if (fromStart) {
    final length = _sharedEdgeLength(
      needle,
      haystack,
      haystackAt: hit.start,
      fromStart: true,
    );
    if (length < 8) return const [];
    return [_Range(hit.start, hit.start + length)];
  }
  final length = _sharedEdgeLength(
    needle,
    haystack,
    haystackAt: hit.end,
    fromStart: false,
  );
  if (length < 8) return const [];
  return [_Range(hit.end - length, hit.end)];
}

/// Longueur, en points, depuis le bord commun. On s’arrête à la première
/// seconde qui ne correspond plus.
int _sharedEdgeLength(
  List<int> needle,
  List<int> haystack, {
  required int haystackAt,
  required bool fromStart,
}) {
  const window = 8;
  const minHits = 3;
  final max = fromStart
      ? math.min(needle.length, haystack.length - haystackAt)
      : math.min(needle.length, haystackAt);
  if (max < window) return 0;
  for (var i = 0; i + window <= max; i++) {
    var hits = 0;
    for (var j = 0; j < window; j++) {
      final n = fromStart ? i + j : needle.length - 1 - (i + j);
      final h = fromStart ? haystackAt + i + j : haystackAt - 1 - (i + j);
      if (h < 0 || h >= haystack.length) continue;
      if (chromaprintValuesMatch(needle[n], haystack[h])) hits++;
    }
    if (hits < minHits) return i >= window ? i : 0;
  }
  return max;
}

/// Reprend tout le gabarit quand la queue a décroché mais que l’ensemble
/// correspond encore. Un trou de trois points (~0,4 s) fermait la suite
/// avant la fin choisie à la main.
_Range _placeWholeTemplate(
  List<int> needle,
  List<int> haystack, {
  required int origin,
  required _Range run,
  required bool requireTemplateShape,
}) {
  if (!requireTemplateShape || origin < 0 || run.start > origin + 4) {
    return run;
  }
  final end = origin + needle.length;
  if (end > haystack.length || end <= run.end) return run;
  final score = _needleScore(needle, haystack, origin);
  if (!chromaprintAgreementOk(score.matches, end - origin)) return run;
  return _Range(origin, end, score.matches);
}

List<_Range> _matchNeedle(
  List<int> needle,
  List<int> haystack, {
  required bool requireTemplateShape,
  _Index? index,
  bool bestOnly = false,
}) {
  if (needle.length < 8 || haystack.isEmpty) return const [];
  final built = index ?? _Index(haystack);
  final votes = <int, _Tally>{};
  for (var j = 0; j < needle.length; j++) {
    final hits = built.offsets[needle[j]];
    if (hits == null) continue;
    for (final i in hits) {
      final delta = i - j;
      _vote(votes, delta, i);
    }
  }
  final candidates = [
    for (final entry in votes.entries)
      if (entry.value.count >= _minVotes) entry,
  ]..sort((left, right) => right.value.count.compareTo(left.value.count));
  final limited = candidates.length > _maxCandidateDeltas
      ? candidates.sublist(0, _maxCandidateDeltas)
      : candidates;
  final found = <_Range>[];
  _Range? best;
  var bestVotes = -1;
  for (final candidate in limited) {
    if (bestOnly && best != null && candidate.value.count < bestVotes) break;
    final (low, high, count) = candidate.value.densest();
    final span = high - low + 1;
    if (span > count * 80 + 128) continue;
    final window = _tightSpan(haystack, needle, candidate.key, low, high);
    for (final run in _runs(
      haystack,
      needle,
      candidate.key,
      from: window.$1,
      to: window.$2,
    )) {
      final span = run.end - run.start;
      final covered =
          span * _templateCoverageDenominator >=
          needle.length * _templateCoverageNumerator;
      final shaped = !requireTemplateShape || span <= needle.length + 8;
      if (covered &&
          shaped &&
          chromaprintAgreementOk(run.matches, run.end - run.start) &&
          _distinctive(haystack, run.start, run.end)) {
        final placed = _placeWholeTemplate(
          needle,
          haystack,
          origin: candidate.key,
          run: run,
          requireTemplateShape: requireTemplateShape,
        );
        if (!bestOnly) {
          found.add(placed);
          continue;
        }
        final better =
            best == null ||
            candidate.value.count > bestVotes ||
            (candidate.value.count == bestVotes &&
                (run.matches > best.matches ||
                    (run.matches == best.matches && run.start < best.start)));
        if (better) {
          best = placed;
          bestVotes = candidate.value.count;
        }
      }
    }
  }
  if (bestOnly) return best == null ? const [] : [best];
  return _mergeRanges(found);
}

bool _distinctive(List<int> values, int start, int end) {
  final seen = <int>{};
  for (var i = start; i < end && i < values.length; i++) {
    if (i < 0) continue;
    seen.add(values[i]);
    if (seen.length >= 3) return true;
  }
  return false;
}

List<_Range> _mergeRanges(List<_Range> ranges) {
  if (ranges.length < 2) return ranges;
  final sorted = [...ranges]..sort((a, b) => a.start.compareTo(b.start));
  final merged = <_Range>[sorted.first];
  for (final range in sorted.skip(1)) {
    final last = merged.last;
    if (_overlapFraction(last.start, last.end, range.start, range.end) >= 0.5) {
      merged[merged.length - 1] = _Range(
        math.min(last.start, range.start),
        math.max(last.end, range.end),
      );
    } else {
      merged.add(range);
    }
  }
  return merged;
}

class _Span {
  _Span(this.episodeId, this.start, this.end, this.cluster, this.hopMicros);

  final int episodeId;
  int start;
  int end;
  int cluster;
  final int hopMicros;
}

class _Clusters {
  final _parent = <int, int>{};
  final spans = <_Span>[];

  int _make() {
    final id = _parent.length;
    _parent[id] = id;
    return id;
  }

  int find(int id) {
    var root = id;
    while (_parent[root] != root) {
      root = _parent[root]!;
    }
    var node = id;
    while (_parent[node] != root) {
      final next = _parent[node]!;
      _parent[node] = root;
      node = next;
    }
    return root;
  }

  void _union(int a, int b) {
    final left = find(a);
    final right = find(b);
    if (left != right) _parent[right] = left;
  }

  void add(
    int episodeA,
    int startA,
    int endA,
    int episodeB,
    int startB,
    int endB,
    int hopMicros,
  ) {
    if (startA < 0 || startB < 0 || endA <= startA || endB <= startB) return;
    final touching = <_Span>[];
    for (final span in spans) {
      span.cluster = find(span.cluster);
      final hitA =
          span.episodeId == episodeA &&
          _indexOverlap(span.start, span.end, startA, endA);
      final hitB =
          span.episodeId == episodeB &&
          _indexOverlap(span.start, span.end, startB, endB);
      if (hitA || hitB) touching.add(span);
    }
    var cluster = touching.isEmpty ? _make() : find(touching.first.cluster);
    for (final span in touching) {
      _union(cluster, span.cluster);
    }
    cluster = find(cluster);
    for (final span in touching) {
      span.cluster = find(span.cluster);
    }
    _absorb(episodeA, startA, endA, cluster, hopMicros);
    _absorb(episodeB, startB, endB, cluster, hopMicros);
  }

  void _absorb(int episodeId, int start, int end, int cluster, int hopMicros) {
    for (final span in spans) {
      if (span.episodeId != episodeId || find(span.cluster) != cluster) {
        continue;
      }
      if (!_indexOverlap(span.start, span.end, start, end)) continue;
      if (start < span.start) span.start = start;
      if (end > span.end) span.end = end;
      return;
    }
    spans.add(_Span(episodeId, start, end, cluster, hopMicros));
  }

  /// Colle les bouts d’outro séparés par un trou court, puis va jusqu’au
  /// fichier si le dernier bout en est proche.
  ///
  /// Un même générique de fin revient souvent en plusieurs suites : un
  /// trou de quelques secondes les sépare, et chacune s’arrête avant la
  /// fin. On ne touche pas un motif qui existe aussi au milieu d’un épisode.
  void bridgeOutros(Map<int, FingerprintEpisode> byId) {
    const bridgeMs = 5000;
    const tailSlackMs = 15000;
    bool outroCluster(int cluster) {
      final root = find(cluster);
      var any = false;
      for (final span in spans) {
        if (find(span.cluster) != root) continue;
        any = true;
        final episode = byId[span.episodeId];
        if (episode == null || episode.durationMs <= 0) return false;
        final fromEnd =
            episode.durationMs - _indexMs(span.start, span.hopMicros);
        if (fromEnd <= 0 || fromEnd > outroWindowMs) return false;
      }
      return any;
    }

    final byEpisode = <int, List<_Span>>{};
    for (final span in spans) {
      if (!outroCluster(span.cluster)) continue;
      (byEpisode[span.episodeId] ??= []).add(span);
    }
    final drop = <_Span>{};
    final extra = <_Span>[];
    for (final entry in byEpisode.entries) {
      final episode = byId[entry.key];
      if (episode == null || episode.durationMs <= 0) continue;
      final list = [...entry.value]..sort((a, b) => a.start.compareTo(b.start));
      var i = 0;
      while (i < list.length) {
        var end = list[i].end;
        var hop = list[i].hopMicros;
        var cluster = list[i].cluster;
        final group = <_Span>[list[i]];
        var j = i + 1;
        while (j < list.length) {
          final gapMs =
              _indexMs(list[j].start, list[j].hopMicros) - _indexMs(end, hop);
          if (gapMs > bridgeMs) break;
          if (list[j].end > end) end = list[j].end;
          hop = list[j].hopMicros;
          _union(cluster, list[j].cluster);
          cluster = find(cluster);
          group.add(list[j]);
          j++;
        }
        final endMs = _indexMs(end, hop);
        final nearEnd = episode.durationMs - endMs <= tailSlackMs;
        final endIndex = nearEnd ? (episode.durationMs * 1000) ~/ hop : end;
        final finalEnd = endIndex > end ? endIndex : end;
        if (group.length > 1 || finalEnd != group.first.end) {
          drop.addAll(group);
          extra.add(
            _Span(entry.key, group.first.start, finalEnd, find(cluster), hop),
          );
        }
        i = j;
      }
    }
    if (drop.isEmpty) return;
    spans.removeWhere(drop.contains);
    spans.addAll(extra);
  }
}

bool _indexOverlap(int a0, int a1, int b0, int b1) {
  return _overlapFraction(a0, a1, b0, b1) >= 0.5;
}

double _overlapFraction(int a0, int a1, int b0, int b1) {
  final start = math.max(a0, b0);
  final end = math.min(a1, b1);
  if (end <= start) return 0;
  final shorter = math.min(a1 - a0, b1 - b0);
  if (shorter <= 0) return 0;
  return (end - start) / shorter;
}

List<DiscoveredPattern> _materialize(
  _Clusters clusters,
  Map<int, FingerprintEpisode> byId,
) {
  clusters.bridgeOutros(byId);
  final groups = <int, List<_Span>>{};
  for (final span in clusters.spans) {
    (groups[clusters.find(span.cluster)] ??= []).add(span);
  }
  final found = <DiscoveredPattern>[];
  for (final group in groups.values) {
    final occurrences = <SegmentOccurrence>[];
    _Span? longest;
    for (final span in group) {
      final episode = byId[span.episodeId];
      if (episode == null) continue;
      final startMs = _indexMs(span.start, span.hopMicros);
      var endMs = _indexMs(span.end, span.hopMicros);
      if (episode.durationMs > endMs &&
          episode.durationMs - endMs <= 500 &&
          episode.durationMs - startMs <= outroWindowMs) {
        endMs = episode.durationMs;
      }
      if (endMs <= startMs) continue;
      occurrences.add(
        SegmentOccurrence(
          episodeId: span.episodeId,
          startMs: startMs,
          endMs: endMs,
          episodeDurationMs: episode.durationMs,
          preRollEndMs: episode.preRollEndMs,
        ),
      );
      if (longest == null ||
          span.end - span.start > longest.end - longest.start) {
        longest = span;
      }
    }
    if (occurrences.isEmpty || longest == null) continue;
    final aligned = _refineOccurrences(occurrences, byId);
    final decision = _keep(aligned, byId);
    if (decision == null) continue;
    final episode = byId[longest.episodeId]!;
    final slice = episode.values.sublist(
      longest.start.clamp(0, episode.values.length),
      longest.end.clamp(0, episode.values.length),
    );
    if (slice.length < 8) continue;
    found.add(
      DiscoveredPattern(
        fingerprint: slice,
        durationMs: _spanMs(slice.length, longest.hopMicros),
        occurrences: aligned,
        classification: decision,
      ),
    );
  }
  return found;
}

SegmentClassification? _keep(
  List<SegmentOccurrence> hits,
  Map<int, FingerprintEpisode> byId,
) {
  if (hits.isEmpty) return null;
  final episodes = hits.map((hit) => hit.episodeId).toSet();
  final long = hits.every((hit) => adDurationQualifies(hit.durationMs));
  if (episodes.length >= 2 && long) return classifyRepeatedSegment(hits);
  if (acceptJingleCandidate(hits)) return classifyRepeatedSegment(hits);
  if (episodes.length < 2 && long) {
    final verdict = judgeIntraEpisodeRepeat(
      startsMs: [for (final hit in hits) hit.startMs],
      speechRatio: _speechOf(hits, byId),
    );
    if (verdict.reject) return null;
    return SegmentClassification(
      kind: null,
      autoSkip: false,
      confidence: verdict.confidence,
    );
  }
  return null;
}

List<PlannedSegment> _refinePlanned(
  List<PlannedSegment> segments,
  Map<int, FingerprintEpisode> byId,
) {
  final hits = [
    for (final segment in segments)
      SegmentOccurrence(
        episodeId: segment.episodeId,
        startMs: segment.startMs,
        endMs: segment.endMs,
        episodeDurationMs: byId[segment.episodeId]?.durationMs ?? 0,
      ),
  ];
  final refined = _refineOccurrences(hits, byId);
  return [
    for (var i = 0; i < segments.length; i++)
      PlannedSegment(
        episodeId: segments[i].episodeId,
        startMs: refined[i].startMs,
        endMs: refined[i].endMs,
        kind: segments[i].kind,
        matches: segments[i].matches,
        confidence: segments[i].confidence,
      ),
  ];
}

List<SegmentOccurrence> _refineOccurrences(
  List<SegmentOccurrence> hits,
  Map<int, FingerprintEpisode> byId,
) {
  final snapped = _snapOccurrences(hits, byId);
  return [for (final hit in snapped) _extendAdEnd(hit, byId)];
}

List<SegmentOccurrence> _snapOccurrences(
  List<SegmentOccurrence> hits,
  Map<int, FingerprintEpisode> byId,
) {
  if (hits.length < 2) return hits;
  final anchor = hits.firstWhere(
    (hit) => byId[hit.episodeId]?.envelope?.isNotEmpty == true,
    orElse: () => hits.first,
  );
  final anchorBytes = byId[anchor.episodeId]?.envelope;
  if (anchorBytes == null || anchorBytes.isEmpty) return hits;
  final shifts = <EnvelopeShift>[];
  for (final hit in hits) {
    if (identical(hit, anchor)) continue;
    final other = byId[hit.episodeId]?.envelope;
    if (other == null || other.isEmpty) continue;
    final shift = envelopeEdgeShift(
      anchor: anchorBytes,
      other: other,
      anchorStartMs: anchor.startMs,
      anchorEndMs: anchor.endMs,
      otherStartMs: hit.startMs,
      otherEndMs: hit.endMs,
    );
    if (shift != null) shifts.add(shift);
  }
  if (shifts.isEmpty) return hits;
  final startShift = _medianShift([for (final shift in shifts) shift.startMs]);
  final endShift = _medianShift([for (final shift in shifts) shift.endMs]);
  return [for (final hit in hits) _shiftOccurrence(hit, startShift, endShift)];
}

SegmentOccurrence _extendAdEnd(
  SegmentOccurrence hit,
  Map<int, FingerprintEpisode> byId,
) {
  final envelope = byId[hit.episodeId]?.envelope;
  if (envelope == null || envelope.isEmpty) return hit;
  final snapped = snapPortionToSilence(
    envelope,
    hit.startMs,
    hit.endMs,
    durationMs: hit.episodeDurationMs,
  );
  if (snapped.startMs == hit.startMs && snapped.endMs == hit.endMs) {
    return hit;
  }
  return SegmentOccurrence(
    episodeId: hit.episodeId,
    startMs: snapped.startMs,
    endMs: snapped.endMs,
    episodeDurationMs: hit.episodeDurationMs,
    preRollEndMs: hit.preRollEndMs,
  );
}

int _medianShift(List<int> values) {
  final sorted = [...values]..sort();
  return sorted[sorted.length ~/ 2];
}

SegmentOccurrence _shiftOccurrence(
  SegmentOccurrence hit,
  int startShift,
  int endShift,
) {
  var start = hit.startMs + startShift;
  var end = hit.endMs + endShift;
  if (start < 0) start = 0;
  if (hit.episodeDurationMs > 0 && end > hit.episodeDurationMs) {
    end = hit.episodeDurationMs;
  }
  if (end <= start) return hit;
  return SegmentOccurrence(
    episodeId: hit.episodeId,
    startMs: start,
    endMs: end,
    episodeDurationMs: hit.episodeDurationMs,
    preRollEndMs: hit.preRollEndMs,
  );
}

double? _speechOf(
  List<SegmentOccurrence> hits,
  Map<int, FingerprintEpisode> byId,
) {
  var sum = 0.0;
  var count = 0;
  for (final hit in hits) {
    final ratio = speechRatioIn(
      byId[hit.episodeId]?.speech,
      hit.startMs,
      hit.endMs,
    );
    if (ratio == null) continue;
    sum += ratio;
    count++;
  }
  if (count == 0) return null;
  return sum / count;
}

int _templateConfidence(KnownTemplate template) {
  return template.confidence ?? crossEpisodeConfidence;
}

Uint8List? _bytes(Object? raw) {
  if (raw == null) return null;
  if (raw is Uint8List) return raw;
  if (raw is List) return Uint8List.fromList(raw.cast<int>());
  return null;
}

KnownTemplate? _similarTemplate(
  DiscoveredPattern found,
  List<KnownTemplate> templates,
) {
  for (final template in templates) {
    if (template.fingerprint.length < 8 || found.fingerprint.length < 8) {
      continue;
    }
    final needle = template.fingerprint.length <= found.fingerprint.length
        ? template.fingerprint
        : found.fingerprint;
    final haystack = identical(needle, template.fingerprint)
        ? found.fingerprint
        : template.fingerprint;
    if (_matchNeedle(needle, haystack, requireTemplateShape: true).isNotEmpty) {
      return template;
    }
  }
  return null;
}

bool _claimed(
  Map<int, List<_Range>> claimed,
  int episodeId,
  int start,
  int end,
) {
  final ranges = claimed[episodeId];
  if (ranges == null) return false;
  for (final range in ranges) {
    if (_overlapFraction(range.start, range.end, start, end) >= 0.5) {
      return true;
    }
  }
  return false;
}

PlannedPattern _withMatches(PlannedPattern pattern) {
  final matches = pattern.occurrences;
  return PlannedPattern(
    templateId: pattern.templateId,
    kind: pattern.kind,
    fingerprint: pattern.fingerprint,
    durationMs: pattern.durationMs,
    confidence: pattern.confidence,
    segments: [
      for (final segment in pattern.segments)
        PlannedSegment(
          episodeId: segment.episodeId,
          startMs: segment.startMs,
          endMs: segment.endMs,
          kind: segment.kind,
          matches: matches,
          confidence: segment.confidence,
        ),
    ],
  );
}

int _indexMs(int index, int hopMicros) {
  if (index <= 0 || hopMicros <= 0) return 0;
  return index * hopMicros ~/ 1000;
}

int _spanMs(int points, int hopMicros) => _indexMs(points, hopMicros);

int _pointsForMs(int ms, int hopMicros) {
  if (hopMicros <= 0) return 0;
  return (ms * 1000 + hopMicros - 1) ~/ hopMicros;
}

SkipSegmentKind _kindOf(String name) {
  for (final kind in SkipSegmentKind.values) {
    if (kind.name == name) return kind;
  }
  return SkipSegmentKind.other;
}
