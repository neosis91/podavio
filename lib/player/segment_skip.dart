import '../data/skip_segments.dart';

/// Passage candidat au saut automatique.
class SkipCandidate {
  const SkipCandidate({
    required this.id,
    required this.startMs,
    required this.endMs,
    required this.kind,
    this.networkSting = false,
    this.slotSting = false,
  });

  final int id;
  final int startMs;
  final int endMs;
  final SkipSegmentKind kind;

  /// Virgule de réseau. Elle se saute avec les pubs, même séparée d’un silence.
  final bool networkSting;

  /// Virgule qui encadre un bloc de pubs. Le saut couvre alors tout l’intervalle.
  final bool slotSting;

  bool contains(int positionMs) {
    return positionMs >= startMs && positionMs < endMs;
  }
}

/// Saut à effectuer.
class SkipDecision {
  const SkipDecision({
    required this.segmentId,
    required this.seekToMs,
    required this.returnToMs,
  });

  final int segmentId;

  /// Fin du passage (exclusive).
  final int seekToMs;

  /// Position à restaurer si l’auditeur annule.
  final int returnToMs;
}

/// Décide s’il faut sauter un passage.
///
/// Un retour en arrière d’au moins [seekBackSlackMs] dans un segment le
/// marque dans [heldIds] : un seek manuel vers l’arrière ne doit pas
/// relancer le saut. [heldIds] est modifié.
///
/// Si plusieurs passages couvrent la position, on va à la fin la plus
/// lointaine pour ne pas retomber dans le suivant.
SkipDecision? decideSkipSegment({
  required int positionMs,
  int? previousMs,
  required bool playing,
  required bool fromDownload,
  required bool autoSkipAds,
  required Set<SkipSegmentKind> autoSkipKinds,
  required List<SkipCandidate> segments,
  required Set<int> heldIds,
  int seekBackSlackMs = 1500,
}) {
  if (!playing || !fromDownload || !autoSkipAds) return null;
  if (previousMs != null && positionMs + seekBackSlackMs < previousMs) {
    for (final segment in segments) {
      if (segment.contains(positionMs)) heldIds.add(segment.id);
    }
    _holdStingAdBreak(positionMs, segments, heldIds);
  }
  SkipCandidate? chosen;
  for (final segment in segments) {
    if (!_skipsWithAds(segment, autoSkipKinds)) continue;
    if (heldIds.contains(segment.id)) continue;
    if (segment.endMs <= segment.startMs) continue;
    if (!segment.contains(positionMs)) continue;
    if (chosen == null || segment.endMs > chosen.endMs) chosen = segment;
  }
  final breakSkip = _stingAdBreakSkip(
    positionMs: positionMs,
    segments: segments,
    kinds: autoSkipKinds,
    heldIds: heldIds,
  );
  if (breakSkip != null) return breakSkip;
  if (chosen == null) return null;
  return SkipDecision(
    segmentId: chosen.id,
    seekToMs: _contiguousSkipEnd(chosen, segments, autoSkipKinds),
    returnToMs: positionMs,
  );
}

/// Bloc entre deux virgules qui contient au moins une pub.
///
/// Le saut va jusqu’à la fin de la virgule de fermeture, même dans le
/// silence entre deux pubs. Les pubs restent des passages distincts.
SkipDecision? _stingAdBreakSkip({
  required int positionMs,
  required List<SkipCandidate> segments,
  required Set<SkipSegmentKind> kinds,
  required Set<int> heldIds,
}) {
  if (!kinds.contains(SkipSegmentKind.ad)) return null;
  const maxGapMs = 120000;
  SkipCandidate? before;
  for (final row in segments) {
    if (!row.slotSting || row.endMs <= row.startMs) continue;
    if (row.endMs <= positionMs &&
        (before == null || row.endMs > before.endMs)) {
      before = row;
    }
    if (row.contains(positionMs)) {
      if (before == null || row.endMs > before.endMs) before = row;
    }
  }
  if (before == null) return null;
  SkipCandidate? after;
  for (final row in segments) {
    if (!row.slotSting || row.endMs <= row.startMs) continue;
    if (row.id == before.id) continue;
    if (row.startMs >= before.endMs &&
        (after == null || row.startMs < after.startMs)) {
      after = row;
    }
  }
  if (after == null) return null;
  final gap = after.startMs - before.endMs;
  if (gap <= 0 || gap > maxGapMs) return null;
  if (positionMs < before.startMs || positionMs >= after.endMs) return null;
  if (heldIds.contains(before.id) || heldIds.contains(after.id)) return null;

  SkipCandidate? ad;
  for (final row in segments) {
    if (row.kind != SkipSegmentKind.ad) continue;
    if (row.endMs <= row.startMs) continue;
    if (row.endMs <= before.endMs || row.startMs >= after.startMs) continue;
    if (heldIds.contains(row.id)) return null;
    if (ad == null || row.startMs < ad.startMs) ad = row;
  }
  if (ad == null) return null;
  return SkipDecision(
    segmentId: ad.id,
    seekToMs: after.endMs,
    returnToMs: positionMs,
  );
}

void _holdStingAdBreak(
  int positionMs,
  List<SkipCandidate> segments,
  Set<int> heldIds,
) {
  final skip = _stingAdBreakSkip(
    positionMs: positionMs,
    segments: segments,
    kinds: const {SkipSegmentKind.ad},
    heldIds: heldIds,
  );
  if (skip == null) return;
  for (final row in segments) {
    if (row.endMs <= row.startMs) continue;
    if (row.startMs >= skip.seekToMs) continue;
    if (row.endMs <= positionMs && !row.contains(positionMs)) continue;
    if (row.kind == SkipSegmentKind.ad || row.slotSting) {
      heldIds.add(row.id);
    }
  }
}

bool _skipsWithAds(SkipCandidate segment, Set<SkipSegmentKind> kinds) {
  if (kinds.contains(segment.kind)) return true;
  return segment.networkSting && kinds.contains(SkipSegmentKind.ad);
}

/// Virgule ou jingle de réseau qui saute avec les pubs.
///
/// Une détection de réseau dont le type a été choisi le reste. Un
/// passage posé à la main dès le départ, ou une empreinte, ne saute
/// pas quand seules les pubs sont activées.
bool stingSkipsWithAds(SkipSegmentKind kind, SkipSegmentSource source) {
  final sting = kind == SkipSegmentKind.jingle || kind == SkipSegmentKind.sting;
  if (!sting) return false;
  return source == SkipSegmentSource.network ||
      source == SkipSegmentSource.networkEdited;
}

/// Une pub et la virgule collée juste après forment un seul saut.
/// Les chapitres, eux, restent deux passages.
int _contiguousSkipEnd(
  SkipCandidate chosen,
  List<SkipCandidate> segments,
  Set<SkipSegmentKind> kinds,
) {
  var end = chosen.endMs;
  var glueSting = chosen.kind == SkipSegmentKind.ad;
  for (var guard = 0; guard < 8; guard++) {
    SkipCandidate? next;
    for (final segment in segments) {
      if (segment.endMs <= end) continue;
      if (segment.startMs > end + 500) continue;
      final enabled = kinds.contains(segment.kind);
      final stingAfterAd = glueSting && segment.networkSting;
      if (!enabled && !stingAfterAd) continue;
      if (next == null || segment.endMs > next.endMs) next = segment;
    }
    if (next == null) break;
    end = next.endMs;
    if (next.kind == SkipSegmentKind.ad) glueSting = true;
  }
  return end;
}

/// Bouton du grand lecteur : un passage présent, mais pas sauté tout seul.
class SkipOffer {
  const SkipOffer({
    required this.segmentId,
    required this.kind,
    required this.seekToMs,
  });

  final int segmentId;
  final SkipSegmentKind kind;
  final int seekToMs;

  @override
  bool operator ==(Object other) {
    return other is SkipOffer &&
        other.segmentId == segmentId &&
        other.kind == kind &&
        other.seekToMs == seekToMs;
  }

  @override
  int get hashCode => Object.hash(segmentId, kind, seekToMs);
}

/// Passage sous la tête de lecture. La pastille reste proposée même
/// quand ce type est aussi sauté tout seul.
SkipOffer? manualSkipOffer({
  required int positionMs,
  required List<SkipCandidate> segments,
}) {
  SkipCandidate? chosen;
  for (final segment in segments) {
    if (segment.endMs <= segment.startMs) continue;
    if (!segment.contains(positionMs)) continue;
    if (chosen == null || segment.endMs > chosen.endMs) chosen = segment;
  }
  if (chosen == null) return null;
  return SkipOffer(
    segmentId: chosen.id,
    kind: chosen.kind,
    seekToMs: chosen.endMs,
  );
}
