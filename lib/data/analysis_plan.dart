import 'dart:isolate';
import 'dart:math' as math;

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';

import 'app_database.dart';
import 'envelope.dart';
import 'hosting_source.dart';
import 'log_mel_match.dart';
import 'network_stings.dart';
import 'segment_finder.dart';
import 'segment_match.dart';
import 'skip_segments.dart';

/// `--dart-define=PODAVIO_ANALYSIS_TRACE=true` journalise durée et RSS.
const audioAnalysisTraceFromEnvironment = bool.fromEnvironment(
  'PODAVIO_ANALYSIS_TRACE',
);

bool audioAnalysisTrace = audioAnalysisTraceFromEnvironment;

void planAnalysisEntry(List<Object?> args) {
  final send = args[0]! as SendPort;
  try {
    Isolate.exit(
      send,
      planAnalysisMessage(Map<String, Object?>.from(args[1]! as Map)),
    );
  } catch (error, stack) {
    Isolate.exit(send, <Object?>['error', '$error', '$stack']);
  }
}

void planLogMelEntry(List<Object?> args) {
  final send = args[0]! as SendPort;
  try {
    Isolate.exit(
      send,
      planLogMelMessage(Map<String, Object?>.from(args[1]! as Map)),
    );
  } catch (error, stack) {
    Isolate.exit(send, <Object?>['error', '$error', '$stack']);
  }
}

void traceAnalysis(String message) {
  if (!audioAnalysisTrace) return;
  debugPrint('Analyse audio: $message');
}

/// Cherche les portions posées à la main dans les épisodes du podcast.
///
/// Rien n’est détecté tout seul : seuls les gabarits rattachés à un passage
/// manuel sont cherchés (Chromaprint, vote d’offset, enveloppe, bornes).
/// Une publicité identique posée n’importe où est cherchée ici,
/// plusieurs fois. Une virgule seulement si l’hébergeur est le même.
/// L’intro, l’outro, le jingle, l’autopromo, le sponsor et « autre »
/// restent dans l’émission. L’intro et l’outro ne gardent que la
/// meilleure occurrence. Sans portion, l’analyse
/// s’arrête à l’empreinte et à l’enveloppe déjà enregistrées. Un second
/// appel ne duplique pas les lignes.
///
/// [onlyTemplateIds] borne la passe à ces gabarits, pour ne pas
/// recomparer tout le catalogue quand un seul passage vient d’être posé.
Future<void> syncPodcastAnalysis(
  AppDatabase database,
  int podcastId, {
  int? focusEpisodeId,
  Future<Object?> Function(void Function(List<Object?>), Object?)? offUi,
  Set<int>? onlyTemplateIds,
  bool Function()? stopped,
  void Function(String phase)? onPhase,
}) async {
  if (stopped?.call() == true) return;
  var ownSearched = await database.manualTemplateIds(podcastId);
  final hosts = await database.hostingRows();
  final here = podcastHostingKey(hosts, podcastId);
  final networkIds = <int>[
    for (final id in {for (final row in hosts) row.podcastId})
      if (stingSharesNetwork(podcastHostingKey(hosts, id), here)) id,
  ];
  if (!networkIds.contains(podcastId)) networkIds.add(podcastId);
  await database.deleteNetworkHitsOutside(podcastId, networkIds);
  final shared = <SegmentTemplate>[
    for (final template in await database.sharedAdTemplates())
      if (template.podcastId != podcastId) template,
    for (final template in await database.sharedNetworkTemplates(networkIds))
      if (template.podcastId != podcastId) template,
  ];
  if (onlyTemplateIds != null) {
    ownSearched = ownSearched.intersection(onlyTemplateIds);
    shared.retainWhere((template) => onlyTemplateIds.contains(template.id));
  }
  final searched = {...ownSearched, for (final template in shared) template.id};
  if (searched.isEmpty) return;
  final stored = await database.fingerprintedDownloads(podcastId);
  final cohort = [...stored];
  final focusEpisodeIds = {for (final row in stored) row.episodeId};
  final envelopes = await database.fingerprintEnvelopes(podcastId);
  final marks = await database.chapterMarksForEpisodes([
    for (final row in cohort) row.episodeId,
  ]);
  final episodes = <Object?>[];
  final printsById = <int, ({Uint8List bytes, int hopMicros})>{};
  for (final row in cohort) {
    final bytes = row.data;
    if (!isChromaprintPrint(bytes)) continue;
    final hop = row.hopMicros;
    final fromPrint = hop <= 0 ? 0 : bytes.lengthInBytes ~/ 4 * hop ~/ 1000;
    final fromRss = (row.durationSeconds ?? 0) * 1000;
    final durationMs = fromPrint > fromRss ? fromPrint : fromRss;
    final preRoll = approximateInsertedAdMs(
      rssDurationMs: fromRss > 0 ? fromRss : null,
      fileDurationMs: fromPrint > 0 ? fromPrint : fromRss,
    );
    final chapters = marks[row.episodeId] ?? const [];
    final encoded = <Object?>[];
    for (var i = 0; i < chapters.length; i++) {
      final end = i + 1 < chapters.length
          ? chapters[i + 1].startMs
          : durationMs;
      if (end <= chapters[i].startMs) continue;
      encoded.add(<Object?>[chapters[i].startMs, end, chapters[i].title]);
    }
    episodes.add(<Object?>[
      row.episodeId,
      hop,
      durationMs,
      preRoll,
      bytes,
      row.speech,
      envelopes[row.episodeId],
      encoded,
    ]);
    printsById[row.episodeId] = (bytes: bytes, hopMicros: hop);
  }
  if (episodes.isNotEmpty) {
    final templates = <Object?>[];
    final ownTemplates = [
      for (final template in await database.listSegmentTemplates(podcastId))
        if (ownSearched.contains(template.id)) template,
    ];
    final ownTemplateIds = {for (final template in ownTemplates) template.id};
    final stale = [
      for (final template in ownTemplates)
        if (!isChromaprintPrint(template.fingerprint)) template.id,
    ];
    final recut = stale.isEmpty
        ? const <int, Uint8List>{}
        : await _recutTemplates(database, podcastId, stale, printsById);
    for (final template in [...ownTemplates, ...shared]) {
      final print = isChromaprintPrint(template.fingerprint)
          ? template.fingerprint
          : recut[template.id];
      if (print == null) continue;
      templates.add(<Object?>[
        template.id,
        template.kind.name,
        template.durationMs,
        print,
        template.confidence,
      ]);
    }
    final dismissed = await database.dismissedSpansForPodcast(podcastId);
    final message = <String, Object?>{
      'episodes': episodes,
      'templates': templates,
      'focus': focusEpisodeId,
      'discover': false,
      'dismissed': [
        for (final row in dismissed)
          <Object?>[row.episodeId, row.startMs, row.endMs, row.templateId],
      ],
    };
    if (stopped?.call() == true) return;
    final raw = offUi == null
        ? await _runPlanAnalysis(message)
        : await offUi(planAnalysisEntry, message);
    if (stopped?.call() == true) return;
    if (raw is Map) {
      onPhase?.call('save');
      final plan = decodeAnalysisPlan(Map<Object?, Object?>.from(raw));
      await applyAnalysisPlan(
        database,
        podcastId,
        _keepFocusEpisodes(plan, focusEpisodeIds, {
          ...ownTemplateIds,
          for (final template in shared) template.id,
        }),
        searchedTemplates: searched,
      );
      await _recountSharedTemplates(database, [
        for (final template in shared) template.id,
      ]);
    }
  }
}

/// Occurrences d’une publicité partagée, y compris les autres podcasts.
Future<void> _recountSharedTemplates(
  AppDatabase database,
  List<int> templateIds,
) async {
  for (final id in templateIds) {
    final segments = await database.segmentsForTemplate(id);
    final episodes = segments.map((row) => row.episodeId).toSet().length;
    await database.touchSegmentTemplate(id, occurrences: episodes);
  }
}

/// Gabarits posés par l’ancien détecteur Olaf : la tranche Chromaprint est
/// recoupée dans l’empreinte d’un épisode qui porte déjà le passage, puis
/// réécrite. Le gabarit garde son id. Sans épisode
/// réempreinté, il attend l’analyse suivante.
Future<Map<int, Uint8List>> _recutTemplates(
  AppDatabase database,
  int podcastId,
  List<int> templateIds,
  Map<int, ({Uint8List bytes, int hopMicros})> printsById,
) async {
  final wanted = templateIds.toSet();
  final recut = <int, Uint8List>{};
  // Un passage créé à la main avant l’empreinte de son épisode a un gabarit
  // vide : ses bornes, posées à la main, passent avant celles détectées.
  for (final segment in [
    ...await database.manualSegmentsForPodcast(podcastId),
    ...await database.fingerprintSegmentsForPodcast(podcastId),
  ]) {
    final id = segment.templateId;
    if (id == null || !wanted.contains(id) || recut.containsKey(id)) continue;
    final print = printsById[segment.episodeId];
    if (print == null || print.hopMicros <= 0) continue;
    final values = decodeFingerprint(print.bytes);
    final from = segment.startMs * 1000 ~/ print.hopMicros;
    final to = math.min(values.length, segment.endMs * 1000 ~/ print.hopMicros);
    if (to - from < 8) continue;
    final bytes = encodeFingerprint(values.sublist(from, to));
    await database.setSegmentTemplateFingerprint(id, bytes);
    recut[id] = bytes;
  }
  return recut;
}

/// Isolate.run ne doit pas fermer sur la base : le contexte capturerait
/// la connexion SQLite, qui ne traverse pas un isolate.
Future<Object?> _runPlanAnalysis(Map<String, Object?> message) {
  return Isolate.run(() => planAnalysisMessage(message));
}

Future<Object?> _runPlanLogMel(Map<String, Object?> message) {
  return Isolate.run(() => planLogMelMessage(message));
}

/// Ne conserve que les passages du podcast en cours.
///
/// Les autres épisodes du même hébergeur servent à la comparaison, pas
/// à écrire leurs lignes ici. Un gabarit d’un autre podcast n’est pas repris.
AnalysisPlan _keepFocusEpisodes(
  AnalysisPlan plan,
  Set<int> episodeIds,
  Set<int> templateIds,
) {
  final patterns = <PlannedPattern>[];
  for (final pattern in plan.patterns) {
    final segments = [
      for (final segment in pattern.segments)
        if (episodeIds.contains(segment.episodeId)) segment,
    ];
    if (segments.isEmpty) continue;
    final templateId =
        pattern.templateId != null && templateIds.contains(pattern.templateId)
        ? pattern.templateId
        : null;
    patterns.add(
      PlannedPattern(
        templateId: templateId,
        kind: pattern.kind,
        fingerprint: pattern.fingerprint,
        durationMs: pattern.durationMs,
        confidence: pattern.confidence,
        segments: segments,
      ),
    );
  }
  return AnalysisPlan(patterns);
}

/// Écrit [plan] sans doublon. Un passage `manual` n’est pas réécrit.
/// Une plage retirée par l’utilisateur n’est pas reposée.
///
/// [searchedTemplates] : seules les occurrences de ces gabarits sont
/// revues ; les anciens passages détectés restent tels quels en base.
Future<void> applyAnalysisPlan(
  AppDatabase database,
  int podcastId,
  AnalysisPlan plan, {
  Set<int>? searchedTemplates,
}) async {
  final dropped = <int>[];
  await database.transaction(() async {
    // Relu dans la transaction : un retrait ou une modification déjà
    // enregistré n’est pas écrasé par ce rapprochement.
    // Les effacements sont faits après, pour qu’une modification en
    // attente retrouve encore la ligne.
    final existing = await database.fingerprintSegmentsForPodcast(podcastId);
    final manual = await database.manualSegmentsForPodcast(podcastId);
    final dismissed = _asDismissed(
      await database.dismissedSpansForPodcast(podcastId),
    );
    final keptForLogMel = {
      for (final template in await database.listSegmentTemplates(podcastId))
        if (template.logMel != null) template.id,
    };
    final touched = <int>{};
    for (final pattern in plan.patterns) {
      if (pattern.segments.isEmpty || pattern.fingerprint.isEmpty) continue;
      final templateId = await _upsertTemplate(database, podcastId, pattern);
      for (final desired in pattern.segments) {
        if (overlapsManual(
          manual,
          desired.episodeId,
          desired.startMs,
          desired.endMs,
        )) {
          continue;
        }
        if (spanWasDismissed(
          dismissed,
          episodeId: desired.episodeId,
          startMs: desired.startMs,
          endMs: desired.endMs,
          templateId: templateId,
          kind: desired.kind,
        )) {
          continue;
        }
        if (oncePerEpisode(desired.kind) &&
            manual.any(
              (row) =>
                  row.episodeId == desired.episodeId &&
                  row.kind == desired.kind,
            )) {
          continue;
        }
        final prior = _prior(existing, desired, templateId, touched);
        if (prior != null) {
          touched.add(prior.id);
          await database.updateFingerprintSegment(
            id: prior.id,
            startMs: desired.startMs,
            endMs: desired.endMs,
            matches: desired.matches,
            templateId: templateId,
            confidence: Value(desired.confidence),
          );
          continue;
        }
        final id = await database.insertSkipSegment(
          episodeId: desired.episodeId,
          startMs: desired.startMs,
          endMs: desired.endMs,
          kind: desired.kind,
          source: SkipSegmentSource.fingerprint,
          matches: desired.matches,
          confidence: desired.confidence,
          templateId: templateId,
        );
        touched.add(id);
      }
    }
    for (final row in existing) {
      if (touched.contains(row.id)) continue;
      if (searchedTemplates != null &&
          !searchedTemplates.contains(row.templateId)) {
        continue;
      }
      if (row.templateId != null && keptForLogMel.contains(row.templateId)) {
        continue;
      }
      dropped.add(row.id);
    }
    await database.rememberPendingDrops(dropped);
  });
  await database.finishPendingSegmentDrops();
  await _recountTemplates(database, podcastId);
}

/// Vrai si un passage corrigé à la main couvre déjà la moitié de
/// [startMs]–[endMs] : l’analyse ne le double ni ne le déplace.
bool overlapsManual(
  List<SkipSegment> manual,
  int episodeId,
  int startMs,
  int endMs,
) {
  for (final row in manual) {
    if (row.episodeId != episodeId) continue;
    if (spansOverlap(startMs, endMs, row.startMs, row.endMs)) return true;
  }
  return false;
}

List<DismissedSpan> _asDismissed(List<DismissedSkipSpan> rows) {
  return [
    for (final row in rows)
      DismissedSpan(
        episodeId: row.episodeId,
        startMs: row.startMs,
        endMs: row.endMs,
        templateId: row.templateId,
        kind: row.kind,
      ),
  ];
}

Future<int> _upsertTemplate(
  AppDatabase database,
  int podcastId,
  PlannedPattern pattern,
) async {
  final existingId = pattern.templateId;
  if (existingId != null) return existingId;
  return database.insertSegmentTemplate(
    podcastId: podcastId,
    kind: pattern.kind,
    fingerprint: encodeFingerprint(pattern.fingerprint),
    durationMs: pattern.durationMs,
    occurrences: pattern.occurrences,
    confidence: pattern.confidence,
  );
}

SkipSegment? _prior(
  List<SkipSegment> existing,
  PlannedSegment desired,
  int templateId,
  Set<int> used,
) {
  SkipSegment? best;
  var bestScore = 0;
  for (final row in existing) {
    if (used.contains(row.id) || row.episodeId != desired.episodeId) continue;
    final overlap = _overlap(
      row.startMs,
      row.endMs,
      desired.startMs,
      desired.endMs,
    );
    // Une virgule ou un jingle proches ne sont pas le même passage.
    final near =
        !spreadsWithinNetwork(desired.kind) &&
        (row.startMs - desired.startMs).abs() <= 2000;
    if (!overlap && !near) continue;
    var score = overlap ? 2 : 1;
    if (row.templateId == templateId) score += 2;
    if (score > bestScore) {
      best = row;
      bestScore = score;
    }
  }
  return best;
}

bool _overlap(int a0, int a1, int b0, int b1) {
  final start = a0 > b0 ? a0 : b0;
  final end = a1 < b1 ? a1 : b1;
  if (end <= start) return false;
  final shorter = (a1 - a0) < (b1 - b0) ? (a1 - a0) : (b1 - b0);
  if (shorter <= 0) return false;
  return (end - start) * 2 >= shorter;
}

Future<void> _recountTemplates(AppDatabase database, int podcastId) async {
  final templates = await database.listSegmentTemplates(podcastId);
  for (final template in templates) {
    final segments = await database.segmentsForTemplate(template.id);
    if (segments.isEmpty) {
      final hasPrint = template.fingerprint.isNotEmpty;
      final mel = template.logMel;
      final hasMel = mel != null && mel.isNotEmpty;
      if (hasPrint || hasMel) {
        if (template.occurrences != 0) {
          await database.touchSegmentTemplate(template.id, occurrences: 0);
        }
        continue;
      }
      await (database.delete(
        database.segmentTemplates,
      )..where((row) => row.id.equals(template.id))).go();
      continue;
    }
    final episodes = segments.map((row) => row.episodeId).toSet().length;
    if (episodes == template.occurrences) continue;
    await database.touchSegmentTemplate(template.id, occurrences: episodes);
  }
}

/// Gabarits log-mel, jingles courts et virgules de réseau.
///
/// Le PCM a déjà été rééchantillonné pendant l’empreinte.
Future<void> applyLogMelFindings(
  AppDatabase database,
  int podcastId, {
  Future<Object?> Function(void Function(List<Object?>), Object?)? offUi,
}) async {
  final stored = await database.logMelForPodcast(
    podcastId,
    limit: logMelCompareEpisodeCap,
  );
  if (stored.isEmpty) return;
  final episodeRows = <Object?>[
    for (final row in stored)
      <Object?>[row.episodeId, podcastId, row.data, row.durationMs, null],
  ];
  if (episodeRows.isEmpty) return;
  final templates = await database.listSegmentTemplates(podcastId);
  final bundled = await loadBundledNetworkStings();
  final learnedRows = await database.listLearnedNetworkStings();
  final segments = await database.fingerprintSegmentsForPodcast(podcastId);
  final chroma = <Object?>[];
  for (final row in episodeRows) {
    final id = (row as List)[0]! as int;
    final print = await database.fingerprintForEpisode(id);
    if (print == null || !isChromaprintPrint(print.data)) continue;
    final hop = print.hopMicros;
    final keep = hop <= 0
        ? 0
        : math.min(
            print.data.lengthInBytes ~/ 4,
            logMelSearchWindowMs * 1000 ~/ hop + 1,
          );
    chroma.add(<Object?>[
      id,
      Uint8List.sublistView(print.data, 0, keep * 4),
      hop,
    ]);
  }
  final boundaries = [...await database.dynamicAdBoundaries()]
    ..sort((a, b) => b.episodeId.compareTo(a.episodeId));
  final message = <String, Object?>{
    'episodes': episodeRows,
    'templates': [
      for (final template in templates) <Object?>[template.id, template.logMel],
    ],
    'stings': [
      for (final sting in bundled)
        <Object?>[
          sting.name,
          encodeLogMel(sting.clip.frames.cast<List<double>>()),
        ],
      for (final sting in learnedRows)
        <Object?>[sting.name ?? 'Network sting', sting.logMel],
    ],
    'segments': [
      for (final segment in segments)
        <Object?>[
          segment.id,
          segment.episodeId,
          segment.startMs,
          segment.endMs,
          segment.matches,
          segment.templateId,
        ],
    ],
    'boundaries': [
      for (final row in boundaries.take(24))
        <Object?>[row.id, row.podcastId, row.episodeId, row.data, row.endMs],
    ],
    'learned': [
      for (final sting in learnedRows) <Object?>[sting.id, sting.logMel],
    ],
    'chroma': chroma,
  };
  final watch = Stopwatch()..start();
  final raw = offUi == null
      ? await _runPlanLogMel(message)
      : await offUi(planLogMelEntry, message);
  traceAnalysis('log-mel ${watch.elapsedMilliseconds} ms');
  if (raw is! Map) return;
  await database.transaction(() async {
    await _applyLogMelPlan(
      database,
      podcastId,
      Map<Object?, Object?>.from(raw),
    );
  });
}

/// Épisodes dont un passage du plan sera calé sur le silence.
Set<int> logMelPlanEpisodeIds(Map<Object?, Object?> plan) {
  final ids = <int>{};
  void add(Object? raw) {
    if (raw is! Map) return;
    final id = Map<Object?, Object?>.from(raw)['episodeId'];
    if (id is int) ids.add(id);
  }

  for (final raw in plan['jingles'] as List? ?? const []) {
    if (raw is! Map) continue;
    final hits = Map<Object?, Object?>.from(raw)['hits'];
    if (hits is! List) continue;
    for (final hit in hits) {
      add(hit);
    }
  }
  for (final key in ['refinements', 'spans', 'postAd']) {
    for (final raw in plan[key] as List? ?? const []) {
      add(raw);
    }
  }
  return ids;
}

Future<void> _applyLogMelPlan(
  AppDatabase database,
  int podcastId,
  Map<Object?, Object?> plan,
) async {
  final envelopes = await database.fingerprintEnvelopesForEpisodes(
    logMelPlanEpisodeIds(plan),
  );
  ({int startMs, int endMs}) edges(int episodeId, int startMs, int endMs) {
    final envelope = envelopes[episodeId];
    if (envelope == null || envelope.isEmpty) {
      return (startMs: startMs, endMs: endMs);
    }
    return snapPortionToSilence(envelope, startMs, endMs);
  }

  for (final raw in plan['jingles'] as List? ?? const []) {
    final jingle = Map<Object?, Object?>.from(raw as Map);
    final bytes = _asBytes(jingle['bytes']);
    if (bytes == null || bytes.isEmpty) continue;
    final hits = jingle['hits'] as List? ?? const [];
    final existingId = jingle['templateId'] as int?;
    final templateId =
        existingId ??
        await database.insertSegmentTemplate(
          podcastId: podcastId,
          kind: SkipSegmentKind.jingle,
          logMel: bytes,
          durationMs: jingle['durationMs']! as int,
          occurrences: hits.length,
        );
    if (existingId != null && jingle['fillLogMel'] == true) {
      await database.setTemplateLogMel(existingId, bytes);
    }
    for (final rawHit in hits) {
      final hit = Map<Object?, Object?>.from(rawHit as Map);
      final snapped = edges(
        hit['episodeId']! as int,
        hit['startMs']! as int,
        hit['endMs']! as int,
      );
      await _upsertLoose(
        database,
        episodeId: hit['episodeId']! as int,
        startMs: snapped.startMs,
        endMs: snapped.endMs,
        kind: SkipSegmentKind.jingle,
        source: SkipSegmentSource.fingerprint,
        matches: hits.length,
        templateId: templateId,
      );
    }
  }

  for (final raw in plan['refinements'] as List? ?? const []) {
    final item = Map<Object?, Object?>.from(raw as Map);
    final templateId = item['templateId'] as int?;
    final episodeId = item['episodeId'] as int?;
    final snapped = episodeId == null
        ? (startMs: item['startMs']! as int, endMs: item['endMs']! as int)
        : edges(episodeId, item['startMs']! as int, item['endMs']! as int);
    await database.updateFingerprintSegment(
      id: item['segmentId']! as int,
      startMs: snapped.startMs,
      endMs: snapped.endMs,
      matches: item['matches']! as int,
      templateId: templateId,
    );
    final bytes = _asBytes(item['templateBytes']);
    if (templateId != null && bytes != null && bytes.isNotEmpty) {
      await database.setTemplateLogMel(templateId, bytes);
    }
  }

  final network = await database.networkSegmentsForPodcast(podcastId);
  final touched = <int>{};
  for (final raw in plan['spans'] as List? ?? const []) {
    final span = Map<Object?, Object?>.from(raw as Map);
    final snapped = edges(
      span['episodeId']! as int,
      span['startMs']! as int,
      span['endMs']! as int,
    );
    final id = await _upsertLoose(
      database,
      episodeId: span['episodeId']! as int,
      startMs: snapped.startMs,
      endMs: snapped.endMs,
      kind: SkipSegmentKind.ad,
      source: SkipSegmentSource.network,
      matches: 1,
      templateId: null,
      existing: network,
    );
    if (id != null) touched.add(id);
  }
  for (final row in network) {
    if (touched.contains(row.id)) continue;
    await database.deleteDetectedSkipSegment(row.id);
  }

  for (final raw in plan['postAd'] as List? ?? const []) {
    final hit = Map<Object?, Object?>.from(raw as Map);
    final snapped = edges(
      hit['episodeId']! as int,
      hit['startMs']! as int,
      hit['endMs']! as int,
    );
    await _upsertLoose(
      database,
      episodeId: hit['episodeId']! as int,
      startMs: snapped.startMs,
      endMs: snapped.endMs,
      kind: SkipSegmentKind.jingle,
      source: SkipSegmentSource.network,
      matches: (plan['postAd'] as List).length,
      templateId: null,
    );
  }

  for (final raw in plan['learned'] as List? ?? const []) {
    final sting = Map<Object?, Object?>.from(raw as Map);
    final prior = sting['priorId'] as int?;
    if (prior != null) {
      await database.touchLearnedNetworkSting(
        prior,
        episodeCount: sting['episodes']! as int,
        podcastCount: sting['podcasts']! as int,
      );
      continue;
    }
    final bytes = _asBytes(sting['bytes']);
    if (bytes == null || bytes.isEmpty) continue;
    await database.insertLearnedNetworkSting(
      logMel: bytes,
      durationMs: sting['durationMs']! as int,
      episodeCount: sting['episodes']! as int,
      podcastCount: sting['podcasts']! as int,
    );
  }
}

Uint8List? _asBytes(Object? raw) {
  if (raw == null) return null;
  if (raw is Uint8List) return raw;
  if (raw is List) return Uint8List.fromList(raw.cast<int>());
  return null;
}

Future<int?> _upsertLoose(
  AppDatabase database, {
  required int episodeId,
  required int startMs,
  required int endMs,
  required SkipSegmentKind kind,
  required SkipSegmentSource source,
  required int matches,
  required int? templateId,
  List<SkipSegment> existing = const [],
}) async {
  final all = await database.listSkipSegments(episodeId);
  final manual = [
    for (final row in all)
      if (sourceIsProtected(row.source)) row,
  ];
  if (overlapsManual(manual, episodeId, startMs, endMs)) return null;
  if (spanWasDismissed(
    _asDismissed(await database.dismissedSpansForEpisode(episodeId)),
    episodeId: episodeId,
    startMs: startMs,
    endMs: endMs,
    templateId: templateId,
    kind: kind,
  )) {
    return null;
  }
  final rows = existing.isEmpty
      ? all
      : existing.where((row) => row.episodeId == episodeId);
  SkipSegment? prior;
  for (final row in rows) {
    if (row.source != source) continue;
    final sameTemplate = templateId != null && row.templateId == templateId;
    final near = (row.startMs - startMs).abs() <= stableOffsetSlackMs;
    if (sameTemplate || near) {
      prior = row;
      break;
    }
  }
  if (prior != null) {
    await database.updateFingerprintSegment(
      id: prior.id,
      startMs: startMs,
      endMs: endMs,
      matches: matches,
      templateId: templateId ?? prior.templateId,
    );
    return prior.id;
  }
  return database.insertSkipSegment(
    episodeId: episodeId,
    startMs: startMs,
    endMs: endMs,
    kind: kind,
    source: source,
    matches: matches,
    templateId: templateId,
  );
}
