import 'dart:math' as math;
import 'dart:typed_data';

import 'app_database.dart';
import 'envelope.dart';
import 'skip_segments.dart';

/// Pas des boutons ±0,5 s de l’éditeur de bornes.
const boundaryStepMs = 500;

/// Passage le plus court qu’on accepte à l’enregistrement.
const minEditedSegmentMs = 1000;

/// Écoute autour d’une coupe : de 2 s avant à 2 s après.
const cutPreviewMs = 2000;

/// Passages à ne pas sauter pendant l’écoute de [fromMs]–[toMs].
///
/// [selectedId] est le passage choisi, même si ses bornes enregistrées
/// ont bougé. Les autres sont ceux qui couvrent encore cet intervalle.
Set<int> previewHoldIds({
  required int fromMs,
  required int toMs,
  int? selectedId,
  required Iterable<({int id, int startMs, int endMs})> segments,
}) {
  return {
    ?selectedId,
    for (final row in segments)
      if (row.endMs > fromMs && row.startMs < toMs) row.id,
  };
}

/// Décale [startMs]–[endMs] de [deltaMs] sans changer sa durée.
///
/// La portion s’arrête au bord de l’épisode et au bord d’une portion de
/// [blockedBy], à la milliseconde : elle peut la toucher, pas la couvrir.
/// Une portion déjà à cheval sur le passage déplacé n’est pas un mur.
({int startMs, int endMs}) slidePortion(
  int startMs,
  int endMs, {
  required int deltaMs,
  required int durationMs,
  List<({int startMs, int endMs})> blockedBy = const [],
}) {
  final length = endMs - startMs;
  if (length <= 0 || durationMs <= 0) {
    return (startMs: startMs, endMs: endMs);
  }
  if (length >= durationMs) return (startMs: 0, endMs: durationMs);
  var start = startMs + deltaMs;
  if (start < 0) start = 0;
  if (start + length > durationMs) start = durationMs - length;
  var left = 0;
  var right = durationMs;
  for (final block in blockedBy) {
    if (block.endMs <= startMs) {
      if (block.endMs > left) left = block.endMs;
    } else if (block.startMs >= endMs) {
      if (block.startMs < right) right = block.startMs;
    }
  }
  if (right - left < length) return (startMs: startMs, endMs: endMs);
  if (start < left) start = left;
  if (start + length > right) start = right - length;
  return (startMs: start, endMs: start + length);
}

/// Bornes ramenées dans l’épisode, avec au moins [minEditedSegmentMs].
({int startMs, int endMs}) clampBounds(
  int startMs,
  int endMs, {
  required int durationMs,
}) {
  final limit = math.max(durationMs, minEditedSegmentMs);
  final start = math.min(math.max(0, startMs), limit - minEditedSegmentMs);
  final end = math.min(math.max(endMs, start + minEditedSegmentMs), limit);
  return (startMs: start, endMs: end);
}

/// Valeurs Chromaprint de l’épisode entre [startMs] et [endMs], ou `null`
/// si l’empreinte manque ou couvre moins de 8 points (~1 s).
Uint8List? sliceChromaprint(
  Uint8List episodePrint,
  int hopMicros, {
  required int startMs,
  required int endMs,
}) {
  if (!isChromaprintPrint(episodePrint) || hopMicros <= 0) return null;
  final values = decodeFingerprint(episodePrint);
  final from = (startMs * 1000 / hopMicros).floor().clamp(0, values.length);
  final to = (endMs * 1000 / hopMicros).ceil().clamp(from, values.length);
  if (to - from < 8) return null;
  return encodeFingerprint(values.sublist(from, to));
}

/// Longueur proposée d’un passage créé depuis la position de lecture.
const createdSegmentDefaultMs = 30000;

/// Ce qu’il faut pour éditer un passage : l’épisode, sa durée, et
/// l’enveloppe RMS 20 ms calculée à l’analyse (pour la forme d’onde).
class SegmentEditTarget {
  const SegmentEditTarget({
    required this.segment,
    required this.entry,
    required this.durationMs,
    this.envelope,
  });

  /// `null` pour un passage pas encore créé.
  final SkipSegment? segment;
  final EpisodeEntry entry;
  final int durationMs;

  /// Une valeur par 20 ms, 0–255. `null` si l’épisode n’a pas été analysé.
  final Uint8List? envelope;
}

Future<SegmentEditTarget?> loadSegmentEdit(
  AppDatabase database,
  int segmentId,
) async {
  final segment = await database.skipSegmentById(segmentId);
  if (segment == null) return null;
  return _loadTarget(database, segment.episodeId, segment);
}

/// Cible d’un passage à créer dans [episodeId].
Future<SegmentEditTarget?> loadSegmentCreate(
  AppDatabase database,
  int episodeId,
) {
  return _loadTarget(database, episodeId, null);
}

Future<SegmentEditTarget?> _loadTarget(
  AppDatabase database,
  int episodeId,
  SkipSegment? segment,
) async {
  final entry = await database.getEpisode(episodeId);
  if (entry == null) return null;
  final envelope = await database.envelopeForEpisode(episodeId);
  final fromEnvelope = envelope == null
      ? 0
      : envelopeIndexToMs(envelope.length);
  final declared = (entry.episode.durationSeconds ?? 0) * 1000;
  return SegmentEditTarget(
    segment: segment,
    entry: entry,
    durationMs: math.max(math.max(declared, fromEnvelope), segment?.endMs ?? 0),
    envelope: envelope,
  );
}

/// Deux instants posés sur l’onde, dans n’importe quel ordre.
/// Le plus proche de zéro devient le début.
({int startMs, int endMs}) boundsFromPlacedPoints(
  int firstMs,
  int secondMs, {
  required int durationMs,
}) {
  return clampBounds(
    math.min(firstMs, secondMs),
    math.max(firstMs, secondMs),
    durationMs: durationMs,
  );
}

/// Bornes de départ d’un passage créé à [positionMs] : de là, sur
/// [createdSegmentDefaultMs], dans l’épisode.
({int startMs, int endMs}) initialCreatedBounds(
  int positionMs, {
  required int durationMs,
}) {
  return clampBounds(
    positionMs,
    positionMs + createdSegmentDefaultMs,
    durationMs: durationMs,
  );
}

/// Passage posé à la main qui recouvre [startMs]–[endMs], même en partie.
/// Deux passages manuels ne se chevauchent pas : on corrige l’existant.
SkipSegment? manualOverlap(
  List<SkipSegment> rows,
  int startMs,
  int endMs, {
  int? exceptId,
}) {
  for (final row in rows) {
    if (!sourceIsProtected(row.source) || row.id == exceptId) continue;
    if (math.min(endMs, row.endMs) > math.max(startMs, row.startMs)) {
      return row;
    }
  }
  return null;
}

/// Passages détectés (empreinte, virgule) que le passage posé à la main
/// remplace : ceux qu’il couvre au moins pour moitié du plus court, la règle
/// qui empêche ensuite l’analyse de les recréer. Les chapitres du flux
/// restent ; un chevauchement plus faible aussi, le saut enchaîne les deux.
List<SkipSegment> replacedByManual(
  List<SkipSegment> rows,
  int startMs,
  int endMs,
) {
  final length = endMs - startMs;
  return [
    for (final row in rows)
      if (row.source == SkipSegmentSource.fingerprint ||
          row.source == SkipSegmentSource.network)
        if (_halfCovered(row, startMs, endMs, length)) row,
  ];
}

bool _halfCovered(SkipSegment row, int startMs, int endMs, int length) {
  final overlap = math.min(endMs, row.endMs) - math.max(startMs, row.startMs);
  final shorter = math.min(length, row.endMs - row.startMs);
  return overlap > 0 && overlap * 2 >= shorter;
}

/// Issue de [createManualSegment] : l’id créé, ou le passage manuel qui
/// occupe déjà la place.
typedef CreatedSegment = ({int? segmentId, SkipSegment? overlap});

/// Issue de [saveSegmentBounds] : le gabarit, ou le passage manuel
/// qui occupe déjà la place après extension éventuelle.
typedef SavedSegmentBounds = ({int? templateId, SkipSegment? overlap});

/// Intervalle entre deux virgules de réseau qui encadrent [startMs]–[endMs].
///
/// Au-delà de deux minutes, ce n’est plus un bloc de pub. La pub du jour
/// ne devient pas une empreinte : on saute tout l’intervalle.
({int startMs, int endMs})? adSlotBetweenStings({
  required int startMs,
  required int endMs,
  required List<SkipSegment> segments,
}) {
  const maxGapMs = 120000;
  const slackMs = 1500;
  bool sting(SkipSegment row) {
    if (row.endMs <= row.startMs) return false;
    if (row.kind == SkipSegmentKind.sting) return true;
    return row.kind == SkipSegmentKind.jingle &&
        (row.source == SkipSegmentSource.network ||
            row.source == SkipSegmentSource.networkEdited);
  }

  SkipSegment? before;
  SkipSegment? after;
  for (final row in segments) {
    if (!sting(row)) continue;
    if (row.endMs <= startMs + slackMs &&
        (before == null || row.endMs > before.endMs)) {
      before = row;
    }
    if (row.startMs >= endMs - slackMs &&
        (after == null || row.startMs < after.startMs)) {
      after = row;
    }
  }
  if (before == null || after == null) return null;
  final gap = after.startMs - before.endMs;
  if (gap <= 0 || gap > maxGapMs) return null;
  if (startMs < before.endMs - slackMs) return null;
  if (endMs > after.startMs + slackMs) return null;
  return (startMs: before.endMs, endMs: after.startMs);
}

/// Virgules encore utiles pour étendre une pub : posées ou corrigées à la
/// main, ou virgules de réseau encore sautées. Une détection isolée ne compte pas.
bool stingCountsForAdSlot(SkipSegment row) {
  if (row.endMs <= row.startMs) return false;
  final sting =
      row.kind == SkipSegmentKind.sting ||
      (row.kind == SkipSegmentKind.jingle &&
          (row.source == SkipSegmentSource.network ||
              row.source == SkipSegmentSource.networkEdited));
  if (!sting) return false;
  return sourceIsProtected(row.source) ||
      row.source == SkipSegmentSource.network;
}

/// Crée un passage à la main dans [episodeId] :
/// 1. empreinte Chromaprint de référence coupée dans celle de l’épisode,
///    en nouveau gabarit (nommé [label]) que l’analyse cherche dans les
///    autres épisodes ; sans empreinte encore, le gabarit attend l’analyse ;
/// 2. passage `manual`, qu’une analyse ne réécrit pas ; les
///    passages détectés qu’il recouvre sont retirés ;
/// 3. vérité terrain sans bornes détectées.
Future<CreatedSegment> createManualSegment(
  AppDatabase database, {
  required int episodeId,
  required int startMs,
  required int endMs,
  required SkipSegmentKind kind,
  String? label,
}) async {
  final entry = await database.getEpisode(episodeId);
  if (entry == null) return (segmentId: null, overlap: null);
  final print = await database.fingerprintForEpisode(episodeId);
  final slice = print == null
      ? null
      : sliceChromaprint(
          print.data,
          print.hopMicros,
          startMs: startMs,
          endMs: endMs,
        );
  final name = label?.trim() ?? '';
  return database.transaction(() async {
    final rows = await database.listSkipSegments(episodeId);
    final slot = kind == SkipSegmentKind.ad
        ? adSlotBetweenStings(
            startMs: startMs,
            endMs: endMs,
            segments: [
              for (final row in rows)
                if (stingCountsForAdSlot(row)) row,
            ],
          )
        : null;
    final placedStart = slot?.startMs ?? startMs;
    final placedEnd = slot?.endMs ?? endMs;
    final overlap = manualOverlap(rows, placedStart, placedEnd);
    if (overlap != null) return (segmentId: null, overlap: overlap);
    for (final row in replacedByManual(rows, placedStart, placedEnd)) {
      await database.deleteSkipSegment(row.id);
    }
    final int? templateId = slot == null
        ? await database.insertSegmentTemplate(
            podcastId: entry.episode.podcastId,
            kind: kind,
            label: name.isEmpty ? null : name,
            fingerprint: slice,
            durationMs: endMs - startMs,
            occurrences: 1,
          )
        : null;
    final segmentId = await database.insertSkipSegment(
      episodeId: episodeId,
      startMs: placedStart,
      endMs: placedEnd,
      kind: kind,
      source: SkipSegmentSource.manual,
      templateId: templateId,
    );
    await database.insertSegmentAnnotation(
      segmentId: segmentId,
      episodeId: episodeId,
      kind: kind,
      correctedStartMs: placedStart,
      correctedEndMs: placedEnd,
    );
    return (segmentId: segmentId, overlap: null);
  });
}

/// Supprime un passage posé à la main. S’il a été créé à la main, son
/// gabarit part avec lui, et les passages retrouvés grâce à lui dans les
/// autres épisodes aussi, sauf si un autre passage manuel s’y rattache.
/// La vérité terrain reste.
Future<void> deleteManualSegment(AppDatabase database, int segmentId) async {
  final segment = await database.skipSegmentById(segmentId);
  if (segment == null) return;
  final created = await database.isCreatedSegment(segmentId);
  await database.transaction(() async {
    await database.dismissSkipSegment(segmentId);
    final templateId = segment.templateId;
    if (!created || templateId == null) return;
    final left = await database.segmentsForTemplate(templateId);
    if (left.any((row) => sourceIsProtected(row.source))) return;
    await database.deleteSegmentTemplate(templateId);
  });
}

/// Enregistre des bornes corrigées à la main :
/// 1. retaille l’empreinte Chromaprint de référence (le gabarit du passage,
///    créé au besoin) dans l’empreinte stockée de l’épisode ;
/// 2. passe le passage en `manual`, qu’une analyse ne réécrit plus ;
/// 3. garde bornes détectées et corrigées comme vérité terrain locale.
Future<SavedSegmentBounds> saveSegmentBounds(
  AppDatabase database, {
  required int segmentId,
  required int startMs,
  required int endMs,
  SkipSegmentKind? kind,
}) async {
  final segment = await database.skipSegmentById(segmentId);
  if (segment == null) return (templateId: null, overlap: null);
  final entry = await database.getEpisode(segment.episodeId);
  if (entry == null) return (templateId: null, overlap: null);
  final effective = kind ?? segment.kind;
  final rows = await database.listSkipSegments(segment.episodeId);
  final slot = effective == SkipSegmentKind.ad
      ? adSlotBetweenStings(
          startMs: startMs,
          endMs: endMs,
          segments: [
            for (final row in rows)
              if (stingCountsForAdSlot(row)) row,
          ],
        )
      : null;
  final placedStart = slot?.startMs ?? startMs;
  final placedEnd = slot?.endMs ?? endMs;
  final overlap = manualOverlap(
    rows,
    placedStart,
    placedEnd,
    exceptId: segmentId,
  );
  if (overlap != null) {
    return (templateId: segment.templateId, overlap: overlap);
  }
  final print = await database.fingerprintForEpisode(segment.episodeId);
  final slice = slot != null || print == null
      ? null
      : sliceChromaprint(
          print.data,
          print.hopMicros,
          startMs: placedStart,
          endMs: placedEnd,
        );
  final templateId = await database.transaction(() async {
    var templateId = segment.templateId;
    if (slot != null) {
      await database.setManualSegmentBounds(
        segmentId,
        startMs: placedStart,
        endMs: placedEnd,
        clearTemplate: true,
        kind: effective,
      );
      if (templateId != null) {
        final left = await database.segmentsForTemplate(templateId);
        if (left.every((row) => !sourceIsProtected(row.source))) {
          await database.deleteSegmentTemplate(templateId);
        }
      }
      await database.insertSegmentAnnotation(
        segmentId: segmentId,
        episodeId: segment.episodeId,
        kind: effective,
        detectedSource: segment.source,
        detectedStartMs: segment.startMs,
        detectedEndMs: segment.endMs,
        correctedStartMs: placedStart,
        correctedEndMs: placedEnd,
      );
      return null;
    }
    if (slice != null) {
      if (templateId != null) {
        await database.setSegmentTemplateFingerprint(
          templateId,
          slice,
          durationMs: placedEnd - placedStart,
        );
      } else {
        templateId = await database.insertSegmentTemplate(
          podcastId: entry.episode.podcastId,
          kind: effective,
          fingerprint: slice,
          durationMs: placedEnd - placedStart,
          occurrences: 1,
        );
      }
    }
    await database.setManualSegmentBounds(
      segmentId,
      startMs: placedStart,
      endMs: placedEnd,
      templateId: templateId,
      kind: kind,
    );
    await database.insertSegmentAnnotation(
      segmentId: segmentId,
      episodeId: segment.episodeId,
      kind: effective,
      detectedSource: segment.source,
      detectedStartMs: segment.startMs,
      detectedEndMs: segment.endMs,
      correctedStartMs: placedStart,
      correctedEndMs: placedEnd,
    );
    return templateId;
  });
  return (templateId: templateId, overlap: null);
}

/// Une colonne de forme d’onde : crête et moyenne RMS, 0–1 en échelle dB
/// (−48 dB à 0 dB), pour qu’un passage calme reste visible.
typedef WaveColumn = ({double peak, double rms});

/// Réduit l’enveloppe 20 ms entre [startMs] et [endMs] à [columns]
/// colonnes. Hors de l’enveloppe, la colonne vaut zéro.
List<WaveColumn> waveformColumns(
  Uint8List envelope, {
  required int startMs,
  required int endMs,
  required int columns,
}) {
  if (columns <= 0 || endMs <= startMs) return const [];
  final span = (endMs - startMs) / columns;
  final out = <WaveColumn>[];
  for (var c = 0; c < columns; c++) {
    final from = msToEnvelopeIndex((startMs + c * span).floor());
    final to = math.max(
      from + 1,
      msToEnvelopeIndex((startMs + (c + 1) * span).ceil()),
    );
    var peak = 0;
    var sum = 0.0;
    var count = 0;
    for (var i = math.max(0, from); i < math.min(to, envelope.length); i++) {
      final value = envelope[i];
      if (value > peak) peak = value;
      sum += value * value;
      count++;
    }
    if (count == 0) {
      out.add((peak: 0.0, rms: 0.0));
      continue;
    }
    out.add((peak: _toDb(peak.toDouble()), rms: _toDb(math.sqrt(sum / count))));
  }
  return out;
}

double _toDb(double byte) {
  if (byte <= 0) return 0;
  final db = 20 * math.log(byte / 255) / math.ln10;
  return ((db + 48) / 48).clamp(0.0, 1.0);
}
