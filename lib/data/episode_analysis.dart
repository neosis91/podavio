import 'analysis_overview.dart';

/// Étapes montrées pour un épisode, dans l’ordre où l’analyse les fait.
///
/// Même ordre et mêmes noms que `AnalysisStep`.
enum EpisodeAnalysisPhase {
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

const episodeAnalysisPhaseLabel = <EpisodeAnalysisPhase, String>{
  EpisodeAnalysisPhase.preparing: 'Preparing the episode',
  EpisodeAnalysisPhase.decoding: 'Decoding the audio',
  EpisodeAnalysisPhase.fingerprint:
      'Computing the fingerprint, speech and waveform',
  EpisodeAnalysisPhase.spectrogram: 'Computing the spectrogram',
  EpisodeAnalysisPhase.saving: 'Saving the fingerprint',
  EpisodeAnalysisPhase.savingWaveform: 'Saving the waveform',
  EpisodeAnalysisPhase.savingSpectrogram: 'Saving the spectrogram',
  EpisodeAnalysisPhase.matching: 'Comparing episodes',
  EpisodeAnalysisPhase.savingMatches: 'Saving the found passages',
};

/// Texte exact d’une durée mesurée.
///
/// Une étape en cours suit l’horloge à la seconde. Une étape finie
/// garde les millisecondes : `5.723 s`, ou `850 ms` sous la seconde.
({String key, Map<String, String> params}) analysisDurationText(
  int milliseconds, {
  required bool running,
}) {
  final ms = milliseconds < 0 ? 0 : milliseconds;
  if (!running && ms < 1000) {
    return (key: '{milliseconds} ms', params: {'milliseconds': '$ms'});
  }
  final whole = ms ~/ 1000;
  final fraction = ms % 1000;
  final hours = whole ~/ 3600;
  final minutes = (whole % 3600) ~/ 60;
  final seconds = whole % 60;
  final showFraction = !running && fraction != 0;
  final padded = hours > 0 || minutes > 0;
  final secondText = StringBuffer(
    padded ? seconds.toString().padLeft(2, '0') : '$seconds',
  );
  if (showFraction) {
    secondText.write('.${fraction.toString().padLeft(3, '0')}');
  }
  if (hours > 0) {
    return (
      key: '{hours} h {minutes} min {seconds} s',
      params: {
        'hours': '$hours',
        'minutes': '$minutes',
        'seconds': secondText.toString(),
      },
    );
  }
  if (minutes > 0) {
    return (
      key: '{minutes} min {seconds} s',
      params: {'minutes': '$minutes', 'seconds': secondText.toString()},
    );
  }
  return (key: '{seconds} s', params: {'seconds': secondText.toString()});
}

/// Ce que la base sait d’un épisode téléchargé, sans l’état en direct.
class EpisodeAnalysisSnapshot {
  const EpisodeAnalysisSnapshot({
    required this.episodeId,
    required this.title,
    this.fingerprintStatus,
    this.chromaprint = false,
  });

  final int episodeId;
  final String title;

  /// `done`, `failed`, `running`, ou nul si aucune empreinte n’a été tentée.
  final String? fingerprintStatus;

  /// L’empreinte stockée est un Chromaprint utilisable.
  final bool chromaprint;
}

class EpisodeAnalysisStep {
  const EpisodeAnalysisStep({required this.phase, required this.status});

  final EpisodeAnalysisPhase phase;
  final AnalysisOverviewStatus status;
}

class EpisodeAnalysisView {
  const EpisodeAnalysisView({
    required this.episodeId,
    required this.title,
    required this.status,
    required this.steps,
  });

  final int episodeId;
  final String title;
  final AnalysisOverviewStatus status;
  final List<EpisodeAnalysisStep> steps;
}

/// [runningPhase] vaut 0 à 3 quand cet épisode est celui en cours.
/// 0 prépare, 1 décode, 2 enregistre, 3 compare.
EpisodeAnalysisView describeEpisodeAnalysis(
  EpisodeAnalysisSnapshot episode, {
  required bool running,
  int? runningPhase,
  required bool queued,
}) {
  return EpisodeAnalysisView(
    episodeId: episode.episodeId,
    title: episode.title,
    status: _headerStatus(episode, running: running, queued: queued),
    steps: _steps(episode, running: running, runningPhase: runningPhase),
  );
}

AnalysisOverviewStatus _headerStatus(
  EpisodeAnalysisSnapshot episode, {
  required bool running,
  required bool queued,
}) {
  if (running || episode.fingerprintStatus == 'running') {
    return AnalysisOverviewStatus.inProgress;
  }
  if (episode.fingerprintStatus == 'failed') {
    return AnalysisOverviewStatus.failed;
  }
  if (queued || (episode.fingerprintStatus ?? '').isEmpty) {
    return AnalysisOverviewStatus.pending;
  }
  return AnalysisOverviewStatus.analysed;
}

List<EpisodeAnalysisStep> _steps(
  EpisodeAnalysisSnapshot episode, {
  required bool running,
  int? runningPhase,
}) {
  if (running) {
    final last = EpisodeAnalysisPhase.values.length - 1;
    final current = (runningPhase ?? 0).clamp(0, last);
    return [
      for (var index = 0; index < EpisodeAnalysisPhase.values.length; index++)
        EpisodeAnalysisStep(
          phase: EpisodeAnalysisPhase.values[index],
          status: index < current
              ? AnalysisOverviewStatus.analysed
              : index == current
              ? AnalysisOverviewStatus.inProgress
              : AnalysisOverviewStatus.pending,
        ),
    ];
  }
  if (episode.fingerprintStatus == 'done') {
    return [
      for (final phase in EpisodeAnalysisPhase.values)
        EpisodeAnalysisStep(
          phase: phase,
          status: AnalysisOverviewStatus.analysed,
        ),
    ];
  }
  if (episode.fingerprintStatus == 'failed') {
    final failedAt = episode.chromaprint
        ? EpisodeAnalysisPhase.saving.index
        : EpisodeAnalysisPhase.decoding.index;
    return [
      for (var index = 0; index < EpisodeAnalysisPhase.values.length; index++)
        EpisodeAnalysisStep(
          phase: EpisodeAnalysisPhase.values[index],
          status: index < failedAt
              ? AnalysisOverviewStatus.analysed
              : index == failedAt
              ? AnalysisOverviewStatus.failed
              : AnalysisOverviewStatus.pending,
        ),
    ];
  }
  if (episode.fingerprintStatus == 'running') {
    final current = episode.chromaprint
        ? EpisodeAnalysisPhase.saving.index
        : EpisodeAnalysisPhase.decoding.index;
    return [
      for (var index = 0; index < EpisodeAnalysisPhase.values.length; index++)
        EpisodeAnalysisStep(
          phase: EpisodeAnalysisPhase.values[index],
          status: index < current
              ? AnalysisOverviewStatus.analysed
              : index == current
              ? AnalysisOverviewStatus.inProgress
              : AnalysisOverviewStatus.pending,
        ),
    ];
  }
  return [
    for (final phase in EpisodeAnalysisPhase.values)
      EpisodeAnalysisStep(phase: phase, status: AnalysisOverviewStatus.pending),
  ];
}

/// Pourcentage déjà fait, chaque étape comptant pour la même part.
///
/// Le décodage en cours ajoute la part d’audio déjà écrite. Les autres
/// étapes en cours comptent quand elles sont finies.
int groupedStepPercent(
  List<EpisodeAnalysisStep> steps, {
  double? decodeFraction,
}) {
  if (steps.isEmpty) return 0;
  var done = 0.0;
  for (final step in steps) {
    if (step.status == AnalysisOverviewStatus.analysed) {
      done += 1;
      continue;
    }
    if (step.status != AnalysisOverviewStatus.inProgress) continue;
    if (step.phase == EpisodeAnalysisPhase.decoding && decodeFraction != null) {
      done += decodeFraction.clamp(0.0, 1.0);
    }
  }
  final percent = done / steps.length * 100;
  if (percent <= 0) return 0;
  if (percent >= 100) return 100;
  return percent.round();
}

/// Part du fichier déjà décodée, pendant l’étape de décodage de cet épisode.
double? runningDecodeFraction({
  required bool decoding,
  int? samples,
  int? expected,
}) {
  if (!decoding || samples == null || expected == null) return null;
  if (expected <= 0 || samples <= 0) return null;
  return samples / expected;
}

/// Texte « 12 % », ou rien quand l’épisode est déjà analysé.
({String key, Map<String, String> params})? analysisPercentText(
  EpisodeAnalysisView view, {
  double? decodeFraction,
}) {
  if (view.status == AnalysisOverviewStatus.analysed) return null;
  final percent = groupedStepPercent(
    view.steps,
    decodeFraction: decodeFraction,
  );
  return (key: '{percent} %', params: {'percent': '$percent'});
}

/// Vitesse mesurée sur le décodage en cours.
class DecodePace {
  const DecodePace({
    required this.samples,
    required this.expected,
    required this.sampleRate,
    required this.started,
    this.reportedAt,
  });

  final int samples;
  final int expected;
  final int sampleRate;
  final DateTime started;

  /// Instant de cette mesure. L’horloge peut avancer ensuite : le temps
  /// restant compte à rebours, il ne repart pas à la hausse.
  final DateTime? reportedAt;
}

/// Temps qui reste à ce décodage, d’après les échantillons déjà écrits.
Duration? remainingFromDecode(DecodePace pace, DateTime now) {
  if (pace.samples <= 0 || pace.expected <= 0) return null;
  final mark = pace.reportedAt ?? now;
  final elapsed = mark.difference(pace.started).inMilliseconds;
  if (elapsed <= 0) return null;
  if (pace.samples >= pace.expected) return Duration.zero;
  var left = elapsed * (pace.expected - pace.samples) ~/ pace.samples;
  final since = now.difference(mark).inMilliseconds;
  if (since > 0) left -= since;
  if (left <= 0) return Duration.zero;
  return Duration(milliseconds: left);
}

/// Temps restant affiché pendant le décodage.
///
/// Les premières secondes, et un rythme hors de [minMsPerAudioSecond] à
/// [maxMsPerAudioSecond], donnent une estimation trop courte ou trop longue.
/// On garde alors la vitesse déjà observée sur ce téléphone.
Duration steadyDecodeRemaining({
  required DateTime now,
  required int? audioSeconds,
  required DateTime? runningSince,
  DecodePace? pace,
  int fallbackMsPerAudioSecond = 150,
  int minMsPerAudioSecond = 80,
  int maxMsPerAudioSecond = 500,
}) {
  Duration fallback() {
    if (audioSeconds == null || audioSeconds <= 0) return Duration.zero;
    var ms = audioSeconds * fallbackMsPerAudioSecond;
    if (runningSince != null) {
      final spent = now.difference(runningSince).inMilliseconds;
      if (spent > 0) ms = ms > spent ? ms - spent : 0;
    }
    return Duration(milliseconds: ms);
  }

  if (pace == null ||
      pace.samples <= 0 ||
      pace.expected <= 0 ||
      pace.sampleRate <= 0) {
    return fallback();
  }
  final mark = pace.reportedAt ?? now;
  final elapsedMs = mark.difference(pace.started).inMilliseconds;
  final decodedSeconds = pace.samples / pace.sampleRate;
  if (elapsedMs < 3000 || decodedSeconds < 2) return fallback();
  final msPerAudio = elapsedMs / decodedSeconds;
  if (msPerAudio < minMsPerAudioSecond || msPerAudio > maxMsPerAudioSecond) {
    return fallback();
  }
  if (pace.samples >= pace.expected) return Duration.zero;
  final audioLeft = (pace.expected - pace.samples) / pace.sampleRate;
  var leftMs = (audioLeft * msPerAudio).round();
  final since = now.difference(mark).inMilliseconds;
  if (since > 0) leftMs -= since;
  if (leftMs <= 0) return Duration.zero;
  return Duration(milliseconds: leftMs);
}

/// Temps avant la fin de [episodeId] : le décodage mesuré s’il est en cours,
/// sinon la même vitesse appliquée aux épisodes qui le précèdent.
Duration? episodeRemaining({
  required int episodeId,
  required int? runningEpisodeId,
  required int? runningDurationSeconds,
  required DateTime? runningSince,
  required bool decoding,
  required List<({int episodeId, int? durationSeconds})> pending,
  required DateTime now,
  DecodePace? pace,
  int measuredMs = 0,
  int measuredAudioSeconds = 0,
  int fallbackMsPerAudioSecond = 150,
}) {
  Duration? runningLeft() {
    if (runningEpisodeId == null) return null;
    if (decoding && pace != null) {
      final live = remainingFromDecode(pace, now);
      if (live != null) return live;
    }
    return _fromRate(
      runningDurationSeconds,
      spentSince: runningSince,
      now: now,
      pace: pace,
      measuredMs: measuredMs,
      measuredAudioSeconds: measuredAudioSeconds,
      fallbackMsPerAudioSecond: fallbackMsPerAudioSecond,
    );
  }

  if (episodeId == runningEpisodeId) {
    if (!decoding) return null;
    return runningLeft();
  }
  final index = pending.indexWhere((job) => job.episodeId == episodeId);
  if (index < 0) return null;
  var ms = runningLeft()?.inMilliseconds ?? 0;
  for (var i = 0; i <= index; i++) {
    ms += _fromRate(
      pending[i].durationSeconds,
      now: now,
      pace: pace,
      measuredMs: measuredMs,
      measuredAudioSeconds: measuredAudioSeconds,
      fallbackMsPerAudioSecond: fallbackMsPerAudioSecond,
    ).inMilliseconds;
  }
  if (ms <= 0) return null;
  return Duration(milliseconds: ms);
}

Duration _fromRate(
  int? seconds, {
  DateTime? spentSince,
  required DateTime now,
  DecodePace? pace,
  required int measuredMs,
  required int measuredAudioSeconds,
  required int fallbackMsPerAudioSecond,
}) {
  if (seconds == null || seconds <= 0) return Duration.zero;
  var ms = seconds * fallbackMsPerAudioSecond;
  if (pace != null && pace.samples > 0 && pace.sampleRate > 0) {
    final mark = pace.reportedAt ?? now;
    final elapsed = mark.difference(pace.started).inMilliseconds;
    if (elapsed > 0) {
      ms = seconds * elapsed * pace.sampleRate ~/ pace.samples;
    }
  } else if (measuredAudioSeconds > 0 && measuredMs > 0) {
    ms = seconds * measuredMs ~/ measuredAudioSeconds;
  }
  if (spentSince != null) {
    final spent = now.difference(spentSince).inMilliseconds;
    if (spent > 0) ms = ms > spent ? ms - spent : 0;
  }
  return Duration(milliseconds: ms);
}
