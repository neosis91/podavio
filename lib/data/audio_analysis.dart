import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../settings/settings_controller.dart';
import 'analysis_keepalive.dart';
import 'analysis_pace.dart';
import 'analysis_plan.dart';
import 'pcm_decoder.dart';
import 'app_database.dart';
import 'chromaprint.dart';
import 'episode_audio_analyzer.dart';
import 'log_mel.dart';
import 'providers.dart';
import 'skip_segments.dart';

export 'analysis_plan.dart';

final pcmDecoderProvider = Provider<PcmDecoder>((ref) {
  return const PlatformPcmDecoder();
});

/// Vrai moteur : décodage natif, empreinte Chromaprint, motifs du podcast.
final episodeAudioAnalyzerProvider = Provider<EpisodeAudioAnalyzer>((ref) {
  return ChromaprintEpisodeAudioAnalyzer(
    database: ref.watch(databaseProvider),
    decoder: ref.watch(pcmDecoderProvider),
  );
});

/// Durée max d’un épisode court. Au-delà, il est marqué en échec et la file avance.
const audioAnalysisBudget = Duration(minutes: 8);

/// Le décodeur natif s’arrête avant le délai Dart, pour rendre la main.
const nativeDecodeBudget = Duration(minutes: 6);

/// Plafond pour un épisode très long, afin qu’un fichier bloqué ne tienne
/// pas la file indéfiniment.
const audioAnalysisBudgetCeiling = Duration(minutes: 30);

/// Délai accordé à un épisode.
///
/// Un épisode de 25 min a été décodé en 3 min 40 sur le téléphone, soit
/// environ 7 fois le temps réel. Le délai natif de 6 min coupe donc vers
/// 40 min d’audio. Un quart de la durée, plus 2 minutes, laisse finir
/// les épisodes d’une heure et demie. Le plancher reste [floor].
Duration analysisBudgetFor(int? durationSeconds, {Duration? floor}) {
  final base = floor ?? audioAnalysisBudget;
  if (durationSeconds == null || durationSeconds <= 0) return base;
  final scaled = Duration(seconds: durationSeconds ~/ 4 + 120);
  if (scaled < base) return base;
  if (scaled > audioAnalysisBudgetCeiling) return audioAnalysisBudgetCeiling;
  return scaled;
}

/// Décodage natif : deux minutes de moins que le délai Dart, sans passer
/// sous [nativeDecodeBudget] tant que le délai total le permet.
Duration nativeDecodeBudgetFor(Duration total) {
  if (total <= nativeDecodeBudget) return total;
  final native = total - const Duration(minutes: 2);
  if (native < nativeDecodeBudget) return nativeDecodeBudget;
  return native;
}

final audioAnalysisBudgetProvider = Provider<Duration>(
  (ref) => audioAnalysisBudget,
);

/// File d’analyse. Une empreinte à la fois, hors de l’isolate d’interface.
final audioAnalysisProvider =
    NotifierProvider<AudioAnalysisController, AudioAnalysisProgress>(
      AudioAnalysisController.new,
    );

/// Au démarrage : les analyses interrompues deviennent des échecs, puis
/// les épisodes jamais empreintés sont mis en file si l’automatisme est actif.
final audioAnalysisBootstrapProvider = Provider<void>((ref) {
  if (ref.watch(databasePhaseProvider) != DatabasePhase.open) return;
  final automatic = ref.watch(
    settingsProvider.select((settings) => settings.automaticAudioAnalysis),
  );
  final notifier = ref.read(audioAnalysisProvider.notifier);
  // Après le cadre en cours. Modifier le notifier ici, pendant
  // l’initialisation, fait échouer tout l’écran.
  unawaited(
    Future<void>(() async {
      if (!ref.mounted) return;
      await notifier.recoverInterrupted();
      if (!ref.mounted) return;
      if (!automatic) {
        notifier.cancelAutomatic();
        return;
      }
      await notifier.enqueueMissing();
    }),
  );
});

/// À l’ouverture de l’écran de classement, pour ce podcast.
final podcastAnalysisKickProvider = Provider.family<void, int>((
  ref,
  podcastId,
) {
  if (ref.watch(databasePhaseProvider) != DatabasePhase.open) return;
  if (!ref.watch(
    settingsProvider.select((settings) => settings.automaticAudioAnalysis),
  )) {
    return;
  }
  unawaited(
    ref
        .read(audioAnalysisProvider.notifier)
        .enqueueMissing(podcastId: podcastId),
  );
});

/// Même ordre que [EpisodeAnalysisPhase]. L’écran s’aligne sur l’index.
enum AnalysisStep {
  preparing,
  decoding,
  fingerprint,
  spectrogram,
  saving,
  savingWaveform,
  savingSpectrogram,
  matching,
  savingMatches,
}

/// Rythme observé sur ce téléphone avant la première mesure de la session :
/// 1447 s d’audio en 217 s, 1512 s en 211 s, 321 s en 53 s.
const analysisMsPerAudioSecond = 150;

/// Temps restant pour [podcastId], y compris l’épisode déjà en cours,
/// qui bloque la file même s’il appartient à un autre podcast.
Duration? estimateAnalysisRemaining({
  required int podcastId,
  required int? runningPodcastId,
  required int? runningDurationSeconds,
  required DateTime? runningSince,
  required DateTime now,
  required List<({int podcastId, int? durationSeconds})> pending,
  required int measuredMs,
  required int measuredAudioSeconds,
}) {
  var total = 0;
  var any = false;
  void add(int? seconds, {bool running = false}) {
    if (seconds == null || seconds <= 0) return;
    var ms = measuredAudioSeconds > 0 && measuredMs > 0
        ? seconds * measuredMs ~/ measuredAudioSeconds
        : seconds * analysisMsPerAudioSecond;
    if (running && runningSince != null) {
      final spent = now.difference(runningSince).inMilliseconds;
      if (spent > 0) ms = ms > spent ? ms - spent : 0;
    }
    total += ms;
    any = true;
  }

  if (runningPodcastId != null) {
    add(runningDurationSeconds, running: true);
  }
  for (final job in pending) {
    if (job.podcastId == podcastId) add(job.durationSeconds);
  }
  if (!any) return null;
  return Duration(milliseconds: total);
}

class AudioAnalysisProgress {
  const AudioAnalysisProgress({
    this.runningEpisodeId,
    this.runningPodcastId,
    this.runningDurationSeconds,
    this.runningSince,
    this.step,
    this.stepAt,
    this.measuredMs = 0,
    this.measuredAudioSeconds = 0,
    this.pending = const [],
    this.decodeSamples,
    this.decodeExpected,
    this.decodeSampleRate,
    this.decodeStarted,
    this.decodeReportedAt,
    this.stepMsByEpisode = const {},
  });

  final int? runningEpisodeId;
  final int? runningPodcastId;
  final int? runningDurationSeconds;
  final DateTime? runningSince;
  final AnalysisStep? step;
  final DateTime? stepAt;
  final int measuredMs;
  final int measuredAudioSeconds;
  final List<({int episodeId, int podcastId, int? durationSeconds})> pending;

  /// Audio déjà décodé de l’épisode en cours, pour le temps restant.
  final int? decodeSamples;
  final int? decodeExpected;
  final int? decodeSampleRate;
  final DateTime? decodeStarted;

  /// Dernière mesure d’échantillons. Le temps restant part de là.
  /// Dernière mesure d’échantillons.
  final DateTime? decodeReportedAt;

  /// Durée exacte, en millisecondes, des étapes déjà finies dans cette
  /// session. La clé est l’épisode.
  final Map<int, Map<AnalysisStep, int>> stepMsByEpisode;

  Duration? remainingFor(int podcastId, DateTime now) {
    return estimateAnalysisRemaining(
      podcastId: podcastId,
      runningPodcastId: runningPodcastId,
      runningDurationSeconds: runningDurationSeconds,
      runningSince: runningSince,
      now: now,
      pending: [
        for (final job in pending)
          (podcastId: job.podcastId, durationSeconds: job.durationSeconds),
      ],
      measuredMs: measuredMs,
      measuredAudioSeconds: measuredAudioSeconds,
    );
  }

  int pendingFor(int podcastId) {
    var count = 0;
    for (final job in pending) {
      if (job.podcastId == podcastId) count++;
    }
    if (runningPodcastId == podcastId) count++;
    return count;
  }
}

class _Job {
  _Job({
    required this.episodeId,
    required this.podcastId,
    required this.durationSeconds,
    required this.force,
    required this.automatic,
    this.growingPath,
    this.untilBytes,
  });

  final int episodeId;
  final int podcastId;
  final int? durationSeconds;

  /// Fichier encore en cours d’écriture, et sa taille finale.
  final String? growingPath;
  final int? untilBytes;
  bool force;
  final bool automatic;
  var finished = false;
  final done = Completer<void>();
  final followers = <Completer<void>>[];
  var again = false;

  /// L’utilisateur a coupé cet épisode. La file continue.
  var stopped = false;
}

/// Une passe de comparaison à la fois.
///
/// Les demandes arrivées pendant une passe sont fusionnées : une seule
/// passe suivante les couvre, avec l’union des podcasts demandés.
/// `templateIds` null veut dire tous les gabarits ; sinon l’union.
class ComparisonPassQueue {
  Future<void>? _active;
  Future<void>? _follow;
  int? _followExcept;
  var _hasFollow = false;
  var _followAll = false;
  Set<int>? _followTemplates;
  var _followAllTemplates = false;

  /// Gabarits de la passe en cours. `null` : tout le périmètre.
  Set<int>? onlyTemplates;

  Future<void> schedule(
    Future<void> Function(int? exceptPodcastId) run, {
    int? exceptPodcastId,
    Set<int>? templateIds,
  }) {
    if (_active != null) {
      _remember(exceptPodcastId, templateIds);
      return _follow ??= _chainFollow(run);
    }
    onlyTemplates = templateIds == null ? null : {...templateIds};
    final gate = Completer<void>();
    _active = gate.future;
    final Future<void> done;
    try {
      done = run(exceptPodcastId);
    } catch (error, stack) {
      _active = null;
      gate.complete();
      return Future<void>.error(error, stack);
    }
    done.whenComplete(() {
      if (identical(_active, gate.future)) _active = null;
      if (!gate.isCompleted) gate.complete();
    });
    return done;
  }

  Future<void> _chainFollow(Future<void> Function(int? exceptPodcastId) run) {
    return _active!.then<void>((_) {}, onError: (Object _) {}).then((_) {
      final except = _followAll ? null : _followExcept;
      final templates = _followAllTemplates ? null : _followTemplates;
      _clearFollow();
      return schedule(run, exceptPodcastId: except, templateIds: templates);
    });
  }

  void _remember(int? except, Set<int>? templateIds) {
    if (!_hasFollow) {
      _hasFollow = true;
      _followExcept = except;
      _followAll = except == null;
      _followAllTemplates = templateIds == null;
      _followTemplates = templateIds == null ? null : {...templateIds};
      return;
    }
    if (_followAll || except == null || _followExcept != except) {
      _followAll = true;
      _followExcept = null;
    }
    if (_followAllTemplates || templateIds == null) {
      _followAllTemplates = true;
      _followTemplates = null;
    } else {
      (_followTemplates ??= <int>{}).addAll(templateIds);
    }
  }

  void _clearFollow() {
    _follow = null;
    _hasFollow = false;
    _followAll = false;
    _followExcept = null;
    _followTemplates = null;
    _followAllTemplates = false;
  }
}

class AudioAnalysisController extends Notifier<AudioAnalysisProgress> {
  final _wait = <_Job>[];
  final _reserved = <int>{};
  final _joiners = <int, List<Completer<void>>>{};
  final _joinForce = <int>{};
  int? _frontPodcast;
  _Job? _running;
  DateTime? _runningSince;
  var _measuredMs = 0;
  var _measuredAudioSeconds = 0;
  int? _decodeSamples;
  int? _decodeExpected;
  int? _decodeSampleRate;
  DateTime? _decodeStarted;
  DateTime? _decodeReportedAt;
  final _stepMsByEpisode = <int, Map<AnalysisStep, int>>{};
  var _stepOpen = false;

  /// Étapes envoyées par l’isolate du décodage (`fingerprint`, `spectrogram`).
  void Function(String phase)? _decodePhase;
  Future<void>? _pumpFuture;

  /// Arrêt de l’épisode en cours. La file attend qu’il soit fini
  /// avant de prendre le suivant, pour ne pas couper son décodage.
  Future<void>? _stopping;
  final _comparisons = ComparisonPassQueue();
  Future<void> _comparisonTurn = Future<void>.value();

  /// Décodage de l’épisode en cours. Le rapprochement a son propre isolate :
  /// un délai dépassé ne tue pas une diffusion lancée à côté.
  TrackedAnalysis? _decodeWorker;

  /// Rapprochement de l’épisode en cours. L’annulation le tue avec
  /// le décodage, pas seulement l’empreinte.
  TrackedAnalysis? _matchWorker;
  final _tracked = <TrackedAnalysis>{};
  Timer? _budgetTimer;
  var _epoch = 0;
  var _batch = 0;
  var _keepAliveCount = -1;

  @override
  AudioAnalysisProgress build() {
    ref.onDispose(_abandon);
    return const AudioAnalysisProgress();
  }

  /// Annule le délai tout de suite : un test qui ferme l’arbre ne doit pas
  /// garder un timer de 8 minutes, et l’interface non plus.
  void _abandon() {
    _budgetTimer?.cancel();
    _budgetTimer = null;
    _epoch++;
    for (final tracked in _tracked.toList()) {
      tracked.kill();
    }
    final running = _running;
    if (running != null) _complete(running);
    for (final job in _wait) {
      _complete(job);
    }
    _wait.clear();
    _reserved.clear();
    if (_keepAliveCount > 0) {
      _keepAliveCount = -1;
      unawaited(syncAnalysisKeepAlive(count: 0));
    }
  }

  bool get _automaticAllowed {
    try {
      return ref.read(settingsProvider).automaticAudioAnalysis;
    } catch (_) {
      return true;
    }
  }

  Duration get _budget {
    try {
      return ref.read(audioAnalysisBudgetProvider);
    } catch (_) {
      return audioAnalysisBudget;
    }
  }

  /// Un délai de test plus court que le plancher est respecté tel quel.
  Duration _budgetFor(int? durationSeconds, {bool growing = false}) {
    if (growing) return audioAnalysisBudgetCeiling;
    final configured = _budget;
    if (configured < audioAnalysisBudget) return configured;
    return analysisBudgetFor(durationSeconds, floor: configured);
  }

  /// Les analyses tuées au milieu (force-stop) ne sont pas relancées.
  Future<void> recoverInterrupted() async {
    try {
      if (!ref.mounted) return;
      await ref.read(databaseProvider).failInterruptedFingerprints();
    } catch (error, stack) {
      debugPrint('Analyse audio: $error\n$stack');
    }
  }

  /// Coupe un seul épisode : celui qui tourne, ou celui qui attend.
  ///
  /// Les autres restent dans la file.
  void cancelEpisode(int episodeId) {
    final running = _running;
    if (running != null && running.episodeId == episodeId) {
      running.again = false;
      running.stopped = true;
      _epoch++;
      _killWorker(_decodeWorker);
      _killWorker(_matchWorker);
      _decodeSamples = null;
      _decodeExpected = null;
      _decodeSampleRate = null;
      _decodeStarted = null;
      _decodeReportedAt = null;
      // Le statut en base est encore `running`. Le publier avant de
      // l’avoir retiré referait tourner l’indicateur, et plus rien
      // ne relirait la base ensuite.
      _stopping = _stopRunningDecode(episodeId);
      return;
    }
    final dropped = [
      for (final job in _wait)
        if (job.episodeId == episodeId) job,
    ];
    if (dropped.isEmpty) return;
    _wait.removeWhere((job) => job.episodeId == episodeId);
    for (final job in dropped) {
      job.stopped = true;
      _reserved.remove(job.episodeId);
      _complete(job);
    }
    _publish();
  }

  /// Coupe l’épisode en cours et vide la file, quelle que soit l’émission.
  void cancelAll() {
    _batch++;
    final running = _running;
    if (running != null) {
      running.again = false;
      running.stopped = true;
      _epoch++;
      _killWorker(_decodeWorker);
      _killWorker(_matchWorker);
      _decodeSamples = null;
      _decodeExpected = null;
      _decodeSampleRate = null;
      _decodeStarted = null;
      _decodeReportedAt = null;
      _stopping = _stopRunningDecode(running.episodeId);
    }
    final dropped = List<_Job>.of(_wait);
    if (running == null && dropped.isEmpty) return;
    _wait.clear();
    for (final job in dropped) {
      job.stopped = true;
      _reserved.remove(job.episodeId);
      _complete(job);
    }
    if (running == null) _publish();
  }

  void _killWorker(TrackedAnalysis? tracked) {
    if (tracked == null) return;
    try {
      tracked.kill();
    } catch (error, stack) {
      debugPrint('Analyse audio: $error\n$stack');
    }
  }

  /// Coupe le décodage natif, puis retire `running` avant de prévenir l’écran.
  Future<void> _stopRunningDecode(int episodeId) async {
    try {
      await ref.read(pcmDecoderProvider).cancel();
    } catch (error, stack) {
      debugPrint('Analyse audio: $error\n$stack');
    }
    if (!ref.mounted) return;
    try {
      await _settleStoppedFingerprint(episodeId);
    } catch (error, stack) {
      debugPrint('Analyse audio: $error\n$stack');
    }
    _publish();
  }

  /// `running` redevient l’état d’avant. Une empreinte déjà bonne reste
  /// faite ; une analyse commencée et coupée devient un échec.
  Future<void> _settleStoppedFingerprint(int episodeId) async {
    final database = ref.read(databaseProvider);
    if (await database.fingerprintStatus(episodeId) != 'running') return;
    final stored = await database.fingerprintForEpisode(episodeId);
    final speech = stored?.speech;
    if (stored != null &&
        isChromaprintPrint(stored.data) &&
        speech != null &&
        speech.isNotEmpty) {
      await database.markFingerprintDone(episodeId);
      return;
    }
    await database.markFingerprintFailed(episodeId);
  }

  /// Vide la file automatique et abandonne l’épisode en cours s’il l’est.
  ///
  /// Rien à annuler : on ne touche pas à l’état. Sinon l’appel au démarrage,
  /// pendant la construction de l’écran, ferait échouer le provider.
  void cancelAutomatic() {
    final running = _running?.automatic == true;
    if (running) {
      _running!.again = false;
      _epoch++;
      _decodeWorker?.kill();
      _matchWorker?.kill();
    }
    final dropped = [
      for (final job in _wait)
        if (job.automatic) job,
    ];
    if (!running && dropped.isEmpty) return;
    _wait.removeWhere((job) => job.automatic);
    for (final job in dropped) {
      _reserved.remove(job.episodeId);
      _complete(job);
    }
    _publish();
  }

  /// [force] recalcule l’empreinte. [automatic] respecte le réglage.
  /// Le téléchargement est fini. Attend l’analyse commencée sur le fichier
  /// partiel, puis la recommence sur le fichier complet si elle n’a pas abouti.
  Future<void> completeDownloadedEpisode(int episodeId) async {
    await enqueueEpisode(episodeId, automatic: true);
    if (!ref.mounted) return;
    final database = ref.read(databaseProvider);
    final stored = await database.fingerprintForEpisode(episodeId);
    final mel = await database.logMelForEpisode(episodeId);
    final status = await database.fingerprintStatus(episodeId);
    final ready =
        stored != null &&
        isChromaprintPrint(stored.data) &&
        stored.speech != null &&
        mel != null &&
        status == 'done';
    if (ready) return;
    await enqueueEpisode(episodeId, force: true, automatic: true);
  }

  Future<void> enqueueEpisode(
    int episodeId, {
    bool force = false,
    bool automatic = false,
    String? growingPath,
    int? untilBytes,
  }) async {
    try {
      if (!ref.mounted || (automatic && !_automaticAllowed)) return;
      if (_reserved.contains(episodeId)) {
        await _join(episodeId, force: force);
        return;
      }
      _reserved.add(episodeId);
      final episode = await ref.read(databaseProvider).episodeById(episodeId);
      if (!ref.mounted || episode == null || _dropped(episodeId)) {
        _release(episodeId);
        return;
      }
      final path = episode.downloadPath?.trim() ?? '';
      final growing =
          path.isEmpty &&
          growingPath != null &&
          untilBytes != null &&
          untilBytes > 0;
      if (path.isEmpty && !growing) {
        _release(episodeId);
        return;
      }
      final job = _Job(
        episodeId: episode.id,
        podcastId: episode.podcastId,
        durationSeconds: episode.durationSeconds,
        force: force || _joinForce.remove(episodeId),
        automatic: automatic,
        growingPath: growing ? growingPath : null,
        untilBytes: growing ? untilBytes : null,
      );
      final waiting = _joiners.remove(episodeId);
      if (waiting != null) job.followers.addAll(waiting);
      _wait.add(job);
      final podcastId = job.podcastId;
      if (podcastId == _frontPodcast) _bringToFront(podcastId);
      _publish();
      unawaited(_ensurePump());
      await job.done.future;
    } catch (error, stack) {
      _release(episodeId);
      debugPrint('Analyse audio: $error\n$stack');
    }
  }

  Future<void> enqueueMissing({int? podcastId}) async {
    try {
      if (!ref.mounted || !_automaticAllowed) return;
      // Pas de notification pendant la construction de l’écran : le lecteur
      // ouvert par-dessus se reconstruit en même temps et l’arbre casse.
      if (podcastId != null) _frontPodcast = podcastId;
      final rows = await ref
          .read(databaseProvider)
          .downloadedEpisodesMissingFingerprint(podcastId: podcastId);
      if (!ref.mounted) return;
      if (podcastId != null) _prefer(podcastId);
      final pending = <Future<void>>[];
      for (final row in rows) {
        pending.add(enqueueEpisode(row.id, automatic: true));
      }
      await Future.wait(pending);
    } catch (error, stack) {
      debugPrint('Analyse audio: $error\n$stack');
    }
  }

  Future<void> _join(int episodeId, {required bool force}) {
    final running = _running;
    if (running != null && running.episodeId == episodeId) {
      if (force) {
        running.force = true;
        running.again = true;
        final follower = Completer<void>();
        running.followers.add(follower);
        return follower.future;
      }
      return running.done.future;
    }
    for (final job in _wait) {
      if (job.episodeId != episodeId) continue;
      if (force) job.force = true;
      return job.done.future;
    }
    final follower = Completer<void>();
    (_joiners[episodeId] ??= []).add(follower);
    if (force) _joinForce.add(episodeId);
    return follower.future;
  }

  bool _dropped(int episodeId) => !_reserved.contains(episodeId);

  void _release(int episodeId) {
    _reserved.remove(episodeId);
    _joinForce.remove(episodeId);
    final waiting = _joiners.remove(episodeId);
    if (waiting == null) return;
    for (final follower in waiting) {
      if (!follower.isCompleted) follower.complete();
    }
  }

  void _complete(_Job job) {
    if (!job.done.isCompleted) job.done.complete();
    for (final follower in job.followers) {
      if (!follower.isCompleted) follower.complete();
    }
    job.followers.clear();
  }

  /// Bouton de l’écran de classement. Lance tout de suite les épisodes
  /// à empreinter, puis rapproche les motifs, même si tout est déjà fait.
  Future<void> analyzeDownloaded(
    int podcastId, {
    Set<int>? spreadTemplateIds,
  }) async {
    final batch = ++_batch;
    try {
      if (!ref.mounted) return;
      final database = ref.read(databaseProvider);
      final pending = await database.episodesNeedingAnalysis(podcastId);
      for (final episodeId in pending) {
        if (!ref.mounted || batch != _batch) return;
        await enqueueEpisode(episodeId);
      }
      if (!ref.mounted || batch != _batch) return;
      await _alone(() => syncPodcastAnalysis(database, podcastId));
      if (!ref.mounted || batch != _batch) return;
      if (spreadTemplateIds == null || spreadTemplateIds.isNotEmpty) {
        await spreadSharedAds(
          exceptPodcastId: podcastId,
          templateIds: spreadTemplateIds,
        );
      }
    } catch (error, stack) {
      debugPrint('Analyse audio: $error\n$stack');
    }
  }

  /// Cherche les gabarits partagés dans les autres podcasts.
  ///
  /// Une seule passe à la fois. Celles qui arrivent pendant une passe
  /// sont fusionnées en une seule passe suivante. [templateIds] limite
  /// la passe à ces gabarits ; sans liste, tout le périmètre est relu.
  Future<void> spreadSharedAds({int? exceptPodcastId, Set<int>? templateIds}) {
    return _comparisons.schedule(
      (except) => _alone(() => _spreadSharedAds(exceptPodcastId: except)),
      exceptPodcastId: exceptPodcastId,
      templateIds: templateIds,
    );
  }

  Future<void> _spreadSharedAds({int? exceptPodcastId}) async {
    final only = _comparisons.onlyTemplates;
    final templateIds = only == null ? null : Set<int>.of(only);
    try {
      if (!ref.mounted) return;
      final database = ref.read(databaseProvider);
      final ids = await database.podcastIdsWithFingerprints();
      for (final id in ids) {
        if (!ref.mounted || id == exceptPodcastId) continue;
        await syncPodcastAnalysis(
          database,
          id,
          offUi: _offUi,
          onlyTemplateIds: templateIds,
        );
      }
    } catch (error, stack) {
      debugPrint('Analyse audio: $error\n$stack');
    }
  }

  /// Les rapprochements ne s’écrivent pas en parallèle : deux passes
  /// lisaient les mêmes lignes puis inséraient chacune la sienne.
  Future<void> _alone(Future<void> Function() action) {
    final result = _comparisonTurn.then((_) => action());
    _comparisonTurn = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  /// L’écran de classement de [podcastId] passe devant le reste de la file.
  ///
  /// Le compteur de cet écran ne baisse que pour ses propres épisodes.
  /// Sans ça, un podcast qui n’a plus qu’un épisode reste affiché à 1
  /// pendant que la file traite d’abord tous les autres.
  void _prefer(int podcastId) {
    _frontPodcast = podcastId;
    final moved = _bringToFront(podcastId);
    if (moved) _publish();
  }

  bool _bringToFront(int podcastId) {
    final mine = <_Job>[];
    final rest = <_Job>[];
    for (final job in _wait) {
      if (job.podcastId == podcastId) {
        mine.add(job);
      } else {
        rest.add(job);
      }
    }
    if (mine.isEmpty || rest.isEmpty) return false;
    for (var i = 0; i < mine.length; i++) {
      if (identical(_wait[i], mine[i])) continue;
      _wait
        ..clear()
        ..addAll(mine)
        ..addAll(rest);
      return true;
    }
    return false;
  }

  void _publish() {
    if (!ref.mounted) return;
    _emit(_view(step: state.step, stepAt: state.stepAt));
  }

  void _emit(AudioAnalysisProgress next) {
    state = next;
    final count = next.pending.length + (next.runningEpisodeId == null ? 0 : 1);
    if (count == _keepAliveCount) return;
    _keepAliveCount = count;
    AppSettings? settings;
    if (count > 0) {
      try {
        settings = ref.read(settingsProvider);
      } catch (_) {
        _keepAliveCount = -1;
        return;
      }
    }
    unawaited(syncAnalysisKeepAlive(settings: settings, count: count));
  }

  AudioAnalysisProgress _view({AnalysisStep? step, DateTime? stepAt}) {
    final current = _running;
    final job = current != null && !current.stopped ? current : null;
    return AudioAnalysisProgress(
      runningEpisodeId: job?.episodeId,
      runningPodcastId: job?.podcastId,
      runningDurationSeconds: job?.durationSeconds,
      runningSince: job == null ? null : _runningSince,
      step: job == null ? null : step,
      stepAt: job == null ? null : stepAt,
      measuredMs: _measuredMs,
      measuredAudioSeconds: _measuredAudioSeconds,
      decodeSamples: _decodeSamples,
      decodeExpected: _decodeExpected,
      decodeSampleRate: _decodeSampleRate,
      decodeStarted: _decodeStarted,
      decodeReportedAt: _decodeReportedAt,
      stepMsByEpisode: {
        for (final entry in _stepMsByEpisode.entries)
          entry.key: Map<AnalysisStep, int>.of(entry.value),
      },
      pending: [
        for (final waiting in _wait)
          (
            episodeId: waiting.episodeId,
            podcastId: waiting.podcastId,
            durationSeconds: waiting.durationSeconds,
          ),
      ],
    );
  }

  void _rememberFinished(_Job job) {
    final started = _runningSince;
    final seconds = job.durationSeconds;
    if (started == null ||
        !job.finished ||
        job.again ||
        seconds == null ||
        seconds <= 0) {
      return;
    }
    final elapsed = DateTime.now().difference(started).inMilliseconds;
    if (elapsed <= 0) return;
    _measuredMs += elapsed;
    _measuredAudioSeconds += seconds;
  }

  void _beginStep(AnalysisStep step) {
    if (!ref.mounted || _running == null || _running!.stopped) return;
    if (_stepOpen && state.step == step) return;
    _closeStep();
    _stepOpen = true;
    _emit(_view(step: step, stepAt: DateTime.now()));
  }

  /// Fige la durée de l’étape en cours. Un second appel ne la rallonge pas.
  void _closeStep() {
    if (!_stepOpen) return;
    _stepOpen = false;
    final step = state.step;
    final started = state.stepAt;
    final episodeId = _running?.episodeId;
    if (step == null || started == null || episodeId == null) return;
    final ms = DateTime.now().difference(started).inMilliseconds;
    (_stepMsByEpisode[episodeId] ??= {})[step] = ms < 0 ? 0 : ms;
  }

  Future<void> _ensurePump() {
    return _pumpFuture ??= _run();
  }

  Future<void> _run() async {
    try {
      var followed = false;
      while (_wait.isNotEmpty && ref.mounted) {
        await _betweenEpisodes(followed: followed);
        followed = true;
        if (!ref.mounted || _wait.isEmpty) break;
        final job = _wait.removeAt(0);
        if (job.automatic && !_automaticAllowed) {
          _reserved.remove(job.episodeId);
          _complete(job);
          continue;
        }
        _running = job;
        _runningSince = DateTime.now();
        _stepMsByEpisode[job.episodeId] = {};
        _stepOpen = false;
        _beginStep(AnalysisStep.preparing);
        try {
          await _analyze(job);
        } catch (error, stack) {
          debugPrint('Analyse audio: $error\n$stack');
        } finally {
          _closeStep();
          _decodePhase = null;
          _running = null;
          if (job.again &&
              ref.mounted &&
              (!job.automatic || _automaticAllowed)) {
            final next = _Job(
              episodeId: job.episodeId,
              podcastId: job.podcastId,
              durationSeconds: job.durationSeconds,
              force: true,
              automatic: job.automatic,
              growingPath: job.growingPath,
              untilBytes: job.untilBytes,
            );
            next.followers.addAll(job.followers);
            job.followers.clear();
            _wait.insert(0, next);
            job.again = false;
          } else {
            _reserved.remove(job.episodeId);
          }
          _complete(job);
          final stopping = _stopping;
          _stopping = null;
          if (stopping != null) await stopping;
        }
      }
    } finally {
      _pumpFuture = null;
      if (ref.mounted) {
        _emit(_view());
      }
      if (_wait.isNotEmpty && ref.mounted) {
        unawaited(_ensurePump());
      }
    }
  }

  /// Laisse refroidir entre deux épisodes. Trop chaud, on attend que
  /// la température redescende avant d’en commencer un autre.
  Future<void> _betweenEpisodes({required bool followed}) async {
    final epoch = _epoch;
    while (ref.mounted && epoch == _epoch && _wait.isNotEmpty) {
      AnalysisPace.heat = await analysisHeatReader();
      if (!ref.mounted || epoch != _epoch || _wait.isEmpty) return;
      final gap = analysisGap(
        between: followed,
        waiting: AnalysisPace.waiting,
        foreground: AnalysisPace.foreground,
        heat: AnalysisPace.heat,
      );
      if (gap <= Duration.zero) return;
      final hot = AnalysisPace.heat == AnalysisHeat.hot;
      if (!await _rest(gap, epoch)) return;
      if (!hot) return;
    }
  }

  /// `false` si la file a été coupée, ou si l’écran d’analyse s’ouvre
  /// pendant un simple blanc. Une chaleur sévère va jusqu’au bout.
  Future<bool> _rest(Duration gap, int epoch) async {
    var left = gap;
    while (left > Duration.zero) {
      if (!ref.mounted || epoch != _epoch || _wait.isEmpty) return false;
      if (AnalysisPace.heat != AnalysisHeat.hot &&
          AnalysisPace.waiting &&
          AnalysisPace.foreground) {
        return false;
      }
      const slice = Duration(milliseconds: 200);
      final step = left < slice ? left : slice;
      await Future<void>.delayed(step);
      left -= step;
    }
    return ref.mounted && epoch == _epoch && _wait.isNotEmpty;
  }

  Future<void> _analyze(_Job job) async {
    final epoch = _epoch;
    bool stopped() => !ref.mounted || epoch != _epoch;
    final stored = await _withinBudget(job, () => _analyzeBody(job));
    if (!stored || stopped()) return;
    if (ref.read(databasePhaseProvider) != DatabasePhase.open) return;
    // Le rapprochement attend la file partagée. Il est hors du délai
    // de l’épisode : sinon un passage long tue aussi la diffusion.
    final database = ref.read(databaseProvider);
    final episode = await database.episodeById(job.episodeId);
    if (episode == null || stopped()) return;
    _beginStep(AnalysisStep.matching);
    final match = Stopwatch()..start();
    await _alone(
      () => syncPodcastAnalysis(
        database,
        episode.podcastId,
        focusEpisodeId: episode.id,
        offUi: _offUiMatch,
        stopped: stopped,
        onPhase: (phase) {
          if (stopped() || phase != 'save') return;
          _beginStep(AnalysisStep.savingMatches);
        },
      ),
    );
    if (!stopped() && state.step != AnalysisStep.savingMatches) {
      _beginStep(AnalysisStep.savingMatches);
    }
    _closeStep();
    if (stopped()) return;
    job.finished = true;
    debugPrint(
      'Analyse audio: podcast ${episode.podcastId}, '
      'rapprochement ${match.elapsedMilliseconds} ms.',
    );
    _rememberFinished(job);
  }

  /// [body] s’arrête avec le délai. `false` : délai dépassé ou abandon.
  Future<bool> _withinBudget(_Job job, Future<bool> Function() body) async {
    final done = Completer<void>();
    var ok = false;
    unawaited(() async {
      try {
        ok = await body();
        if (!done.isCompleted) done.complete();
      } catch (error, stack) {
        if (!done.isCompleted) done.completeError(error, stack);
      }
    }());
    var timedOut = false;
    _budgetTimer?.cancel();
    _budgetTimer = Timer(
      _budgetFor(job.durationSeconds, growing: job.untilBytes != null),
      () {
        if (done.isCompleted) return;
        timedOut = true;
        _epoch++;
        _decodeWorker?.kill();
        _decodeSamples = null;
        _decodeExpected = null;
        _decodeSampleRate = null;
        _decodeStarted = null;
        _decodeReportedAt = null;
        done.complete();
      },
    );
    try {
      await done.future;
    } finally {
      _budgetTimer?.cancel();
      _budgetTimer = null;
    }
    if (!timedOut) return ok;
    debugPrint('Analyse audio: délai dépassé pour l’épisode ${job.episodeId}.');
    if (ref.mounted) {
      await ref.read(databaseProvider).markFingerprintFailed(job.episodeId);
    }
    return false;
  }

  /// Empreinte et enveloppe. `false` si l’épisode n’est plus le bon.
  /// Le rapprochement est fait ensuite, hors délai.
  Future<bool> _analyzeBody(_Job job) async {
    final epoch = _epoch;
    bool live() => epoch == _epoch && ref.mounted;
    if (!live()) return false;
    if (ref.read(databasePhaseProvider) != DatabasePhase.open) return false;
    final database = ref.read(databaseProvider);
    try {
      final episode = await database.episodeById(job.episodeId);
      if (!live() || episode == null) return false;
      final published = episode.downloadPath?.trim() ?? '';
      final path = published.isNotEmpty ? published : (job.growingPath ?? '');
      if (path.isEmpty) return false;
      final existing = job.force
          ? null
          : await database.fingerprintForEpisode(episode.id);
      final mel = job.force
          ? null
          : await database.logMelForEpisode(episode.id);
      if (!live()) return false;
      final needPrint = existing == null || !isChromaprintPrint(existing.data);
      final needSpeech = existing == null || existing.speech == null;
      if (needPrint || mel == null || needSpeech) {
        _beginStep(AnalysisStep.decoding);
        await database.markFingerprintRunning(episode.id);
        if (!live()) return false;
        _decodePhase = (phase) {
          if (!live() || _running?.episodeId != episode.id) return;
          switch (phase) {
            case 'fingerprint':
              _beginStep(AnalysisStep.fingerprint);
            case 'spectrogram':
              _beginStep(AnalysisStep.spectrogram);
          }
        };
        var postponed = false;
        final analyzed = await _analyzeDecoded(
          ref.read(pcmDecoderProvider),
          path,
          paced: true,
          offUi: _offUiPaced,
          budget: nativeDecodeBudgetFor(
            _budgetFor(
              episode.durationSeconds,
              growing: published.isEmpty && job.untilBytes != null,
            ),
          ),
          untilBytes: published.isEmpty ? job.untilBytes : null,
          onPostponed: () {
            postponed = true;
          },
          onPhase: _decodePhase,
          onProgress: (samples, expected, sampleRate) {
            if (!live() || _running?.episodeId != episode.id) return;
            final total = expected > 0
                ? expected
                : (episode.durationSeconds ?? 0) * sampleRate;
            _decodeSamples = samples;
            _decodeExpected = total > 0 ? total : null;
            _decodeSampleRate = sampleRate;
            _decodeStarted ??= DateTime.now();
            _decodeReportedAt = DateTime.now();
            _emit(_view(step: state.step, stepAt: state.stepAt));
          },
        );
        _decodePhase = null;
        _decodeSamples = null;
        _decodeExpected = null;
        _decodeSampleRate = null;
        _decodeStarted = null;
        _decodeReportedAt = null;
        if (!live()) return false;
        if (analyzed == null) {
          if (postponed) return false;
          await database.markFingerprintFailed(episode.id);
          debugPrint(
            'Analyse audio: pas d’empreinte pour l’épisode ${episode.id}.',
          );
          return false;
        }
        debugPrint(
          'Analyse audio: épisode ${episode.id}, '
          '${analyzed.fingerprint.length} valeurs, '
          '${analyzed.elapsedMs} ms.',
        );
        traceAnalysis(
          'épisode ${episode.id} empreinte ${analyzed.fingerprintMs} ms, '
          'log-mel ${analyzed.logMelMs} ms, parole ${analyzed.speechMs} ms, '
          'rss ${analyzed.peakRss} o, retenu ${analyzed.retainedBytes} o',
        );
        if (!live()) return false;
        _beginStep(AnalysisStep.saving);
        if (needPrint || job.force || needSpeech) {
          await database.upsertEpisodeFingerprint(
            episodeId: episode.id,
            data: encodeFingerprint(analyzed.fingerprint),
            hopMicros: chromaprintStoredHopMicros,
            speech: analyzed.speech,
          );
        }
        if (!live()) return false;
        _beginStep(AnalysisStep.savingWaveform);
        if (analyzed.envelope.isNotEmpty) {
          await database.setFingerprintEnvelope(episode.id, analyzed.envelope);
        }
        if (!live()) return false;
        _beginStep(AnalysisStep.savingSpectrogram);
        if (analyzed.logMel != null) {
          await database.upsertEpisodeLogMel(
            episodeId: episode.id,
            data: analyzed.logMel!,
          );
        }
        if (!live()) return false;
        await database.markFingerprintDone(episode.id);
      }
      if (!live()) return false;
      return true;
    } finally {
      if (!live() && ref.mounted) {
        await _settleStoppedFingerprint(job.episodeId);
      }
    }
  }

  Future<Object?> _offUi(
    void Function(List<Object?> message) entry,
    Object? message,
  ) {
    return _spawnTracked(entry, message, paced: false);
  }

  /// Rapprochement de l’analyse automatique : [cancelAutomatic] peut le tuer.
  Future<Object?> _offUiMatch(
    void Function(List<Object?> message) entry,
    Object? message,
  ) {
    return _spawnTracked(entry, message, paced: false, match: true);
  }

  Future<Object?> _offUiPaced(
    void Function(List<Object?> message) entry,
    Object? message,
  ) {
    return _spawnTracked(entry, message, paced: true, onPhase: _decodePhase);
  }

  Future<Object?> _spawnTracked(
    void Function(List<Object?> message) entry,
    Object? message, {
    required bool paced,
    bool match = false,
    void Function(String phase)? onPhase,
  }) async {
    final tracked = await trackAnalysisIsolate(
      entry,
      message,
      paced: paced,
      onPhase: onPhase,
    );
    if (paced) _decodeWorker = tracked;
    if (match) _matchWorker = tracked;
    try {
      final value = await tracked.result;
      if (value is List && value.isNotEmpty && value.first == 'error') {
        throw StateError('${value[1]}');
      }
      return value;
    } finally {
      tracked.pace?.cancel();
      _tracked.remove(tracked);
      if (paced && identical(_decodeWorker, tracked)) _decodeWorker = null;
      if (match && identical(_matchWorker, tracked)) _matchWorker = null;
      tracked.kill();
      tracked.close();
    }
  }
}

/// Lecture de la température. Les tests remplacent le lecteur.
Future<AnalysisHeat> Function() analysisHeatReader = readAnalysisHeat;

/// Délai après une sortie ou une erreur sans message. Un résultat déjà
/// envoyé par [Isolate.exit] est encore accepté pendant ce temps ; au-delà,
/// l’attente se termine par `null` et ne reste pas ouverte.
Duration analysisIsolateExitGrace = const Duration(seconds: 5);

/// Un isolate et son attente.
///
/// [kill] libère [result] tout de suite. Une sortie ou une erreur sans
/// message le libère au bout de [analysisIsolateExitGrace].
class TrackedAnalysis {
  TrackedAnalysis({
    required this.isolate,
    required this.result,
    required this.close,
    required this.onKill,
  });

  final Isolate isolate;
  final Future<Object?> result;
  final void Function() close;
  final void Function() onKill;
  Timer? pace;
  var killed = false;

  /// Tue l’isolate et termine l’attente par `null` tout de suite.
  void kill() {
    pace?.cancel();
    pace = null;
    if (killed) return;
    killed = true;
    onKill();
    isolate.kill(priority: Isolate.immediate);
  }
}

Future<TrackedAnalysis> trackAnalysisIsolate(
  void Function(List<Object?> message) entry,
  Object? message, {
  bool paced = false,
  void Function(String phase)? onPhase,
}) async {
  final port = ReceivePort();
  final errors = ReceivePort();
  final exits = ReceivePort();
  final incoming = Completer<Object?>();
  Timer? grace;
  void finishNull() {
    grace?.cancel();
    if (!incoming.isCompleted) incoming.complete(null);
  }

  void settle() {
    if (grace != null || incoming.isCompleted) return;
    grace = Timer(analysisIsolateExitGrace, finishNull);
  }

  final tracked = TrackedAnalysis(
    isolate: await Isolate.spawn(
      entry,
      <Object?>[port.sendPort, message],
      onError: errors.sendPort,
      onExit: exits.sendPort,
      debugName: 'podavio-analysis',
    ),
    result: incoming.future,
    onKill: finishNull,
    close: () {
      grace?.cancel();
      port.close();
      errors.close();
      exits.close();
    },
  );
  errors.listen((_) => settle());
  exits.listen((_) {
    if (tracked.killed) {
      finishNull();
    } else {
      settle();
    }
  });
  port.listen((event) {
    if (paced && event is SendPort) {
      void push() {
        try {
          event.send(AnalysisPace.mode);
        } catch (_) {}
      }

      push();
      tracked.pace = Timer.periodic(const Duration(milliseconds: 250), (_) {
        push();
      });
      return;
    }
    if (onPhase != null && event is String) {
      onPhase(event);
      return;
    }
    if (!incoming.isCompleted) {
      grace?.cancel();
      incoming.complete(event);
    }
  });
  return tracked;
}

class ChromaprintEpisodeAudioAnalyzer implements EpisodeAudioAnalyzer {
  ChromaprintEpisodeAudioAnalyzer({
    required this.database,
    required this.decoder,
  });

  final AppDatabase database;
  final PcmDecoder decoder;

  @override
  Future<Uint8List?> computeFingerprint(File file) async {
    final analyzed = await _analyzeDecoded(decoder, file.path);
    if (analyzed == null || analyzed.fingerprint.isEmpty) return null;
    return encodeFingerprint(analyzed.fingerprint);
  }

  @override
  Future<void> findSegments(int podcastId) {
    return syncPodcastAnalysis(database, podcastId);
  }
}

Future<PcmAnalysis?> _analyzeDecoded(
  PcmDecoder decoder,
  String path, {
  bool paced = false,
  Duration budget = nativeDecodeBudget,
  Future<Object?> Function(void Function(List<Object?>), Object?)? offUi,
  void Function(int samples, int expected, int sampleRate)? onProgress,
  void Function(String phase)? onPhase,
  int? untilBytes,
  void Function()? onPostponed,
}) async {
  Future<Object?>? followed;
  String? livePath;
  void startFollow(String pcmPath) {
    if (followed != null || pcmPath.isEmpty) return;
    // Le téléphone calcule l’empreinte dans le décodage. Le suivi Dart
    // referait le même passage.
    if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) return;
    livePath = pcmPath;
    followed = (offUi ?? _spawn)(
      paced ? analyzePcmPacedEntry : analyzePcmEntry,
      <Object?>[pcmPath, true],
    );
  }

  final decoded = await decoder.decode(
    path,
    budget: budget,
    onProgress: onProgress,
    untilBytes: untilBytes,
    onPostponed: onPostponed,
    onPcmPath: startFollow,
  );
  final started = followed;
  if (decoded == null) {
    if (livePath != null) {
      try {
        await File('$livePath.fail').writeAsString('');
      } catch (_) {}
    }
    if (started != null) {
      try {
        await started.timeout(const Duration(seconds: 2));
      } catch (_) {}
    }
    if (livePath != null) await _deleteDecoded(livePath!);
    return null;
  }
  var consumed = false;
  try {
    if (decoded.sampleRate != chromaprintSampleRate) {
      debugPrint(
        'Décodage audio: ${decoded.sampleRate} Hz au lieu de $chromaprintSampleRate.',
      );
      return null;
    }
    final native = decoded.fingerprint;
    if (native != null) {
      if (started != null) {
        try {
          await File('${decoded.path}.fail').writeAsString('');
        } catch (_) {}
        try {
          await started.timeout(const Duration(seconds: 2));
        } catch (_) {}
        consumed = true;
      }
      onPhase?.call('fingerprint');
      onPhase?.call('spectrogram');
      final raw = await (offUi ?? _spawn)(
        analyzePcmRemainderEntry,
        decoded.path,
      );
      if (raw is! List || raw.length < 6 || raw.first == 'error') return null;
      final restMs = raw[4]! as int;
      return PcmAnalysis(
        fingerprint: fingerprintFromBytes(native),
        logMel: decoded.logMel,
        speech: raw[0]! as Uint8List,
        envelope: raw[1]! as Uint8List,
        peakRss: raw[2]! as int,
        retainedBytes: raw[3]! as int,
        elapsedMs: decoded.fingerprintMs + decoded.logMelMs + restMs,
        fingerprintMs: decoded.fingerprintMs,
        logMelMs: decoded.logMelMs,
        speechMs: raw[5]! as int,
      );
    }
    if (started == null) onPhase?.call('fingerprint');
    final raw = started != null
        ? await started
        : await (offUi ?? _spawn)(
            paced ? analyzePcmPacedEntry : analyzePcmEntry,
            decoded.path,
          );
    consumed = started != null;
    if (raw is! List || raw.length < 9 || raw.first == 'error') return null;
    return PcmAnalysis(
      fingerprint: (raw[0]! as List).cast<int>(),
      logMel: raw[1] as Uint8List?,
      speech: raw[2]! as Uint8List,
      envelope: raw.length > 9 && raw[9] is Uint8List
          ? raw[9]! as Uint8List
          : Uint8List(0),
      peakRss: raw[3]! as int,
      retainedBytes: raw[4]! as int,
      elapsedMs: raw[5]! as int,
      fingerprintMs: raw[6]! as int,
      logMelMs: raw[7]! as int,
      speechMs: raw[8]! as int,
    );
  } finally {
    await _deleteDecoded(decoded.path);
    if (started != null && !consumed) {
      try {
        await started;
      } catch (_) {}
    }
  }
}

/// Isolate annulable. Le premier élément `error` signale un échec.
Future<Object?> _spawn(
  void Function(List<Object?> message) entry,
  Object? message,
) async {
  final port = ReceivePort();
  final isolate = await Isolate.spawn(entry, <Object?>[
    port.sendPort,
    message,
  ], debugName: 'podavio-analysis');
  try {
    return await port.first;
  } finally {
    isolate.kill(priority: Isolate.immediate);
    port.close();
  }
}

void analyzePcmRemainderEntry(List<Object?> args) {
  final send = args[0]! as SendPort;
  final path = args[1]! as String;
  try {
    final rest = analyzePcmRemainderSync(path);
    Isolate.exit(send, <Object?>[
      rest.speech,
      rest.envelope,
      rest.peakRss,
      rest.retainedBytes,
      rest.elapsedMs,
      rest.speechMs,
    ]);
  } catch (error, stack) {
    Isolate.exit(send, <Object?>['error', '$error', '$stack']);
  }
}

void analyzePcmEntry(List<Object?> args) {
  final send = args[0]! as SendPort;
  final path = args[1]! as String;
  try {
    Isolate.exit(send, _pcmMessage(analyzePcmFileSync(path)));
  } catch (error, stack) {
    Isolate.exit(send, <Object?>['error', '$error', '$stack']);
  }
}

/// Premier message : [SendPort] de contrôle (`play`, `front`, `fast`).
///
/// Le [ReceivePort] ouvert garde l’isolate en vie le temps du calcul.
void analyzePcmPacedEntry(List<Object?> args) {
  final send = args[0]! as SendPort;
  final message = args[1];
  final String path;
  var follow = false;
  if (message is String) {
    path = message;
  } else if (message is List && message.isNotEmpty && message.first is String) {
    path = message.first! as String;
    follow = message.length > 1 && message[1] == true;
  } else {
    Isolate.exit(send, <Object?>['error', 'chemin PCM absent', '']);
  }
  final inbox = ReceivePort();
  send.send(inbox.sendPort);
  var mode = 'fast';
  inbox.listen((message) {
    if (message is String) mode = message;
  });
  unawaited(() async {
    try {
      final result = await analyzePcmFilePaced(
        path,
        () => mode,
        onPhase: (phase) => send.send(phase),
        sealed: follow ? () => File('$path.done').existsSync() : null,
      );
      Isolate.exit(send, _pcmMessage(result));
    } catch (error, stack) {
      Isolate.exit(send, <Object?>['error', '$error', '$stack']);
    }
  }());
}

List<Object?> _pcmMessage(PcmAnalysis result) {
  return <Object?>[
    result.fingerprint,
    result.logMel,
    result.speech,
    result.peakRss,
    result.retainedBytes,
    result.elapsedMs,
    result.fingerprintMs,
    result.logMelMs,
    result.speechMs,
    result.envelope,
  ];
}

Future<void> _deleteDecoded(String path) async {
  if (!path.contains('podavio-pcm-')) return;
  for (final suffix in ['', '.done', '.fail']) {
    final file = File('$path$suffix');
    if (await file.exists()) {
      try {
        await file.delete();
      } catch (_) {}
    }
  }
}
