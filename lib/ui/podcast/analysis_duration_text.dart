import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/analysis_overview.dart';
import '../../data/audio_analysis.dart';
import '../../data/episode_analysis.dart';
import '../../l10n/l10n.dart';
import '../settings/analysis_status_mark.dart';

/// Temps qui reste au décodage, recalculé chaque seconde.
class AnalysisDurationText extends StatefulWidget {
  const AnalysisDurationText({super.key, this.pace});

  final DecodePace? pace;

  @override
  State<AnalysisDurationText> createState() => _AnalysisDurationTextState();
}

class _AnalysisDurationTextState extends State<AnalysisDurationText> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _arm();
  }

  @override
  void didUpdateWidget(AnalysisDurationText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((widget.pace == null) != (oldWidget.pace == null)) _arm();
  }

  void _arm() {
    _tick?.cancel();
    _tick = widget.pace == null
        ? null
        : Timer.periodic(const Duration(seconds: 1), (_) {
            if (mounted) setState(() {});
          });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pace = widget.pace;
    if (pace == null) return const SizedBox.shrink();
    final left = remainingFromDecode(pace, DateTime.now());
    if (left == null) return const SizedBox.shrink();
    final text = analysisDurationText(left.inMilliseconds, running: true);
    final theme = Theme.of(context);
    return Text(
      context.tr(text.key, text.params),
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }
}

/// Pourcentage affiché sur la ligne d’un épisode en cours d’analyse.
String? analysisPercentLabel(
  BuildContext context,
  EpisodeAnalysisView view,
  AudioAnalysisProgress progress,
  int episodeId,
) {
  final text = analysisPercentText(
    view,
    decodeFraction: runningDecodeFraction(
      decoding:
          progress.runningEpisodeId == episodeId &&
          progress.step == AnalysisStep.decoding,
      samples: progress.decodeSamples,
      expected: progress.decodeExpected,
    ),
  );
  if (text == null) return null;
  return context.tr(text.key, text.params);
}

/// Une étape : son nom, le temps qui reste, et sa pastille.
///
/// [markAtEnd] aligne la pastille sur la colonne de droite de la page
/// « Sauter pubs ». Sinon elle reste à gauche, comme le détail d’analyse.
class AnalysisStepRow extends StatelessWidget {
  const AnalysisStepRow({
    super.key,
    required this.step,
    required this.progress,
    required this.episodeId,
    this.markAtEnd = false,
    this.padding = const EdgeInsets.symmetric(vertical: 6),
  });

  final EpisodeAnalysisStep step;
  final AudioAnalysisProgress progress;
  final int episodeId;
  final bool markAtEnd;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final mark = AnalysisStatusMark(
      status: step.status,
      label: context.tr(analysisStatusLabel(step.status)),
      size: 20,
    );
    final name = Expanded(
      child: Text(context.tr(episodeAnalysisPhaseLabel[step.phase]!)),
    );
    final duration = AnalysisDurationText(
      pace: analysisRemainingPace(
        step: step,
        episodeId: episodeId,
        progress: progress,
      ),
    );
    return Padding(
      padding: padding,
      child: Row(
        children: [
          if (!markAtEnd) ...[mark, const SizedBox(width: 12)],
          name,
          const SizedBox(width: 12),
          duration,
          if (markAtEnd) ...[
            const SizedBox(width: 8),
            SizedBox(width: 24, height: 24, child: Center(child: mark)),
          ],
        ],
      ),
    );
  }
}

/// Rythme du décodage en cours, pour le temps qui reste sur cette étape.
DecodePace? analysisRemainingPace({
  required EpisodeAnalysisStep step,
  required int episodeId,
  required AudioAnalysisProgress progress,
}) {
  if (progress.runningEpisodeId != episodeId) return null;
  if (progress.step != AnalysisStep.decoding) return null;
  if (step.phase != EpisodeAnalysisPhase.decoding) return null;
  if (step.status != AnalysisOverviewStatus.inProgress) return null;
  final samples = progress.decodeSamples;
  final expected = progress.decodeExpected;
  final rate = progress.decodeSampleRate;
  final started = progress.decodeStarted;
  if (samples == null ||
      expected == null ||
      rate == null ||
      started == null ||
      samples <= 0 ||
      expected <= 0) {
    return null;
  }
  return DecodePace(
    samples: samples,
    expected: expected,
    sampleRate: rate,
    started: started,
    reportedAt: progress.decodeReportedAt,
  );
}
