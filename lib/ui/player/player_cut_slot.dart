import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../data/analysis_overview.dart';
import '../../data/audio_analysis.dart';
import '../../data/download_controller.dart';
import '../../data/providers.dart';
import '../../l10n/l10n.dart';
import '../../player/player_controller.dart';
import '../../player/player_sheet_controller.dart';
import '../../settings/settings_controller.dart';
import '../podcast/passage_creation.dart';
import '../router.dart';
import '../settings/analysis_status_mark.dart';
import '../widgets/brand.dart';
import '../widgets/episode_tile.dart';

/// Ce que le grand lecteur montre à la place des ciseaux.
sealed class PlayerCutChoice {
  const PlayerCutChoice();
}

/// Fichier absent : le logo de téléchargement.
class PlayerCutDownload extends PlayerCutChoice {
  const PlayerCutDownload();
}

/// Fichier en place, analyse automatique coupée, épisode pas encore analysé.
class PlayerCutSaved extends PlayerCutChoice {
  const PlayerCutSaved();
}

/// L’analyse est demandée ou déjà en cours.
class PlayerCutAnalysis extends PlayerCutChoice {
  const PlayerCutAnalysis(this.status);

  final AnalysisOverviewStatus status;
}

/// Empreinte terminée : créer une portion.
class PlayerCutScissors extends PlayerCutChoice {
  const PlayerCutScissors();
}

/// Sans fichier, le téléchargement. Une analyse en cours ou en file passe
/// avant l’empreinte : l’enregistrement marque souvent « done » alors que
/// le rapprochement n’est pas fini. Ensuite, les ciseaux si c’est terminé,
/// l’indicateur si l’analyse est activée, sinon le logo vert.
PlayerCutChoice playerCutChoice({
  required bool downloaded,
  required bool analysisEnabled,
  required String? fingerprintStatus,
  required bool running,
  required bool queued,
}) {
  if (!downloaded) return const PlayerCutDownload();
  if (running || fingerprintStatus == 'running') {
    return const PlayerCutAnalysis(AnalysisOverviewStatus.inProgress);
  }
  if (queued) return const PlayerCutAnalysis(AnalysisOverviewStatus.pending);
  if (fingerprintStatus == 'failed') {
    return const PlayerCutAnalysis(AnalysisOverviewStatus.failed);
  }
  if (fingerprintStatus == 'done') return const PlayerCutScissors();
  if (analysisEnabled) {
    return const PlayerCutAnalysis(AnalysisOverviewStatus.pending);
  }
  return const PlayerCutSaved();
}

String _analysisLabel(AnalysisOverviewStatus status) {
  return switch (status) {
    AnalysisOverviewStatus.analysed => 'Analysed',
    AnalysisOverviewStatus.pending => 'Pending',
    AnalysisOverviewStatus.failed => 'Failed',
    AnalysisOverviewStatus.inProgress => 'In progress',
  };
}

/// Bouton du grand lecteur : téléchargement, indicateur, ou ciseaux.
class PlayerCutAction extends ConsumerWidget {
  const PlayerCutAction({super.key, required this.episodeId});

  final int? episodeId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = episodeId;
    if (id == null) {
      return const IconButton(
        onPressed: null,
        icon: Icon(Icons.download_outlined),
      );
    }
    final episodeAsync = ref.watch(episodeProvider(id));
    final entry = episodeAsync.value;
    if (episodeAsync.isLoading && entry == null) {
      return const SizedBox(width: 48, height: 48);
    }
    final progress = ref.watch(
      downloadProgressProvider.select((items) => items[id]),
    );
    final waiting = ref.watch(
      downloadWaitingIdsProvider.select((ids) => ids.contains(id)),
    );
    final analysisEnabled = ref.watch(
      settingsProvider.select((settings) => settings.automaticAudioAnalysis),
    );
    final running = ref.watch(
      audioAnalysisProvider.select(
        (progress) => progress.runningEpisodeId == id,
      ),
    );
    final queued = ref.watch(
      audioAnalysisProvider.select(
        (progress) => progress.pending.any((job) => job.episodeId == id),
      ),
    );
    final fingerprintAsync = ref.watch(episodeFingerprintStatusProvider(id));
    final fingerprint = fingerprintAsync.value;
    final downloaded = (entry?.episode.downloadPath?.trim() ?? '').isNotEmpty;
    if (progress != null || waiting) {
      return DownloadProgressRing(
        progress: progress ?? 0,
        showClose: true,
        size: 24,
        visualDensity: VisualDensity.standard,
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        onCancel: () => ref.read(downloadProgressProvider.notifier).cancel(id),
      );
    }
    final choice = playerCutChoice(
      downloaded: downloaded,
      analysisEnabled: analysisEnabled,
      fingerprintStatus: fingerprint,
      running: running,
      queued: queued,
    );

    switch (choice) {
      case PlayerCutDownload():
        return IconButton(
          tooltip: context.tr('Download'),
          onPressed: entry == null
              ? null
              : () => runEpisodeAction(
                  context,
                  ref,
                  entry,
                  EpisodeMenuAction.download,
                ),
          icon: const Icon(Icons.download_outlined),
        );
      case PlayerCutSaved():
        return IconButton(
          tooltip: context.tr('Saved'),
          onPressed: entry == null
              ? null
              : () => runEpisodeAction(
                  context,
                  ref,
                  entry,
                  EpisodeMenuAction.download,
                ),
          icon: const Icon(
            Icons.download_for_offline,
            color: downloadActiveColor,
          ),
        );
      case PlayerCutAnalysis(:final status):
        final label = context.tr(_analysisLabel(status));
        return IconButton(
          tooltip: label,
          onPressed: entry == null
              ? null
              : () {
                  final progress = ref.read(audioAnalysisProvider);
                  final live =
                      status == AnalysisOverviewStatus.inProgress &&
                      progress.runningEpisodeId != null;
                  final podcastId = live
                      ? progress.runningPodcastId ?? entry.episode.podcastId
                      : entry.episode.podcastId;
                  final episodeId = live ? progress.runningEpisodeId! : id;
                  ref.read(playerSheetProvider.notifier).collapse();
                  context.push(
                    AppRoutes.podcastEpisodeAnalyses(
                      podcastId,
                      episodeId: episodeId,
                    ),
                  );
                },
          icon: SizedBox.square(
            dimension: 24,
            child: AnalysisStatusMark(
              status: status,
              label: label,
              size: 24,
              labeled: false,
            ),
          ),
        );
      case PlayerCutScissors():
        return IconButton(
          key: const Key('create-passage-here'),
          tooltip: context.tr('Create a passage here'),
          onPressed: () => openPassageCreator(
            context,
            ref,
            id,
            positionMs: ref.read(playerProvider).position.inMilliseconds,
          ),
          icon: const Icon(Icons.content_cut),
        );
    }
  }
}
