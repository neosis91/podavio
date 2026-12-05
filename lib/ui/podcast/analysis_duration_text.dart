import 'dart:async';

import 'package:flutter/material.dart';

import '../../data/analysis_overview.dart';
import '../../data/audio_analysis.dart';
import '../../data/episode_analysis.dart';
import '../../l10n/l10n.dart';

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
