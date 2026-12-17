import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../data/analysis_overview.dart';
import '../../data/app_database.dart';
import '../../data/audio_analysis.dart';
import '../../data/download_controller.dart';
import '../../data/episode_analysis.dart';
import '../../data/feed_service.dart';
import '../../data/providers.dart';
import '../../settings/settings_controller.dart';
import '../../data/skip_segments.dart';
import '../../l10n/l10n.dart';
import '../settings/analysis_status_mark.dart';
import '../skip_kind_mark.dart';
import '../widgets/episode_tile.dart';
import '../widgets/playing_cover.dart';
import '../widgets/empty_state.dart';
import 'analysis_duration_text.dart';
import 'episode_analysis_page.dart';
import 'passage_creation.dart';

final episodeSegmentCountsProvider =
    StreamProvider.family<Map<int, Map<SkipSegmentKind, int>>, int>((
      ref,
      podcastId,
    ) {
      return ref.watch(databaseProvider).watchEpisodeSegmentCounts(podcastId);
    });

final passageEpisodeChoicesProvider =
    FutureProvider.family<List<PassageEpisodeChoice>, int>((ref, podcastId) {
      // L’analyse ne recharge pas cette liste : son ordre met les épisodes
      // analysés en tête, et la fin d’une analyse déplacerait toutes les lignes.
      // La fin d’un téléchargement change le fichier, pas le pourcentage.
      ref.watch(
        downloadProgressProvider.select((items) {
          final ids = items.keys.toList()..sort();
          return ids.join(',');
        }),
      );
      ref.watch(
        downloadWaitingIdsProvider.select((ids) {
          final sorted = ids.toList()..sort();
          return sorted.join(',');
        }),
      );
      return ref.watch(databaseProvider).passageEpisodeChoices(podcastId);
    });

class SkipClassificationPage extends ConsumerWidget {
  const SkipClassificationPage({super.key, required this.podcastId});

  final int podcastId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final podcast = ref.watch(podcastProvider(podcastId));
    return podcast.when(
      loading: () =>
          const Scaffold(body: Center(child: CircularProgressIndicator())),
      error: (error, _) => Scaffold(
        appBar: AppBar(),
        body: EmptyState(
          title: 'Podcast introuvable',
          message: error.toString(),
        ),
      ),
      data: (item) {
        if (item == null) {
          return Scaffold(
            appBar: AppBar(),
            body: const EmptyState(
              title: 'Podcast introuvable',
              message: 'Cet abonnement n’est plus dans la bibliothèque.',
            ),
          );
        }
        final theme = Theme.of(context);
        ref.watch(podcastAnalysisKickProvider(podcastId));
        final analysis = ref.watch(audioAnalysisProvider);
        final busy =
            analysis.runningEpisodeId != null || analysis.pending.isNotEmpty;
        return Scaffold(
          appBar: AppBar(
            toolbarHeight: 72,
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.tr('Skip ads and jingles'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SwitchListTile(
                title: Text(context.tr('Analyze downloads automatically')),
                value: ref.watch(settingsProvider).automaticAudioAnalysis,
                onChanged: (enabled) => ref
                    .read(settingsProvider.notifier)
                    .setAutomaticAudioAnalysis(enabled),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.only(bottom: 16),
                  children: [_EpisodeChoices(podcast: item)],
                ),
              ),
              Padding(
                // La coque publie la hauteur du menu (et du mini-lecteur)
                // dans le padding bas. Le corps de la page va jusqu’en bas
                // de l’écran : sans cet inset le bouton passe sous le menu.
                padding: EdgeInsets.fromLTRB(
                  16,
                  8,
                  16,
                  8 + MediaQuery.paddingOf(context).bottom,
                ),
                child: busy
                    ? FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: analysisStatusColors(
                            theme.brightness,
                          ).danger,
                          foregroundColor: Colors.white,
                        ),
                        onPressed: () => ref
                            .read(audioAnalysisProvider.notifier)
                            .cancelAll(),
                        icon: SvgPicture.string(
                          _stopAnalysisIcon,
                          width: 20,
                          height: 20,
                          colorFilter: const ColorFilter.mode(
                            Colors.white,
                            BlendMode.srcIn,
                          ),
                        ),
                        label: Text(context.tr('Stop the analyses')),
                      )
                    : FilledButton(
                        onPressed: () => ref
                            .read(audioAnalysisProvider.notifier)
                            .analyzeDownloaded(podcastId),
                        child: Text(context.tr('Analyze downloaded episodes')),
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Épisodes du podcast, la même liste que le choix d’une portion.
///
/// L’épisode en cours d’analyse s’ouvre sur ses étapes. Les autres restent
/// fermés : un appui crée une portion.
class _EpisodeChoices extends ConsumerWidget {
  const _EpisodeChoices({required this.podcast});

  final Podcast podcast;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final choices = ref.watch(passageEpisodeChoicesProvider(podcast.id));
    final analysis = ref.watch(audioAnalysisProvider);
    final snapshots = ref
        .watch(episodeAnalysisSnapshotsProvider(podcast.id))
        .value;
    return choices.when(
      skipLoadingOnReload: true,
      loading: () => const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      ),
      error: (error, _) => Padding(
        padding: const EdgeInsets.all(24),
        child: Text(error.toString()),
      ),
      data: (rows) {
        if (rows.isEmpty) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Text(context.tr('No episodes in this podcast.')),
          );
        }
        return Column(
          children: [
            for (final choice in rows)
              _EpisodeChoiceTile(
                key: ValueKey(choice.episodeId),
                podcast: podcast,
                choice: choice,
                analysis: analysis,
                snapshot: snapshots
                    ?.where((row) => row.episodeId == choice.episodeId)
                    .firstOrNull,
              ),
          ],
        );
      },
    );
  }
}

class _EpisodeChoiceTile extends ConsumerWidget {
  const _EpisodeChoiceTile({
    super.key,
    required this.podcast,
    required this.choice,
    required this.analysis,
    required this.snapshot,
  });

  final Podcast podcast;
  final PassageEpisodeChoice choice;
  final AudioAnalysisProgress analysis;
  final EpisodeAnalysisSnapshot? snapshot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final running = analysis.runningEpisodeId == choice.episodeId;
    final queued = analysis.pending.any(
      (job) => job.episodeId == choice.episodeId,
    );
    final view = describeEpisodeAnalysis(
      snapshot ??
          EpisodeAnalysisSnapshot(
            episodeId: choice.episodeId,
            title: choice.title,
          ),
      running: running,
      runningPhase: running ? analysis.step?.index : null,
      queued: queued,
    );
    final failed = view.status == AnalysisOverviewStatus.failed;
    final analysed = snapshot == null
        ? choice.analysed
        : view.status == AnalysisOverviewStatus.analysed;
    final title = Text(
      choice.title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
    final segmentCounts = ref.watch(
      episodeSegmentCountsProvider(podcast.id)
          .select((counts) => counts.asData?.value[choice.episodeId]),
    );
    final segmentMarks = [
      for (final kind in analysisCountKinds)
        if (kind != SkipSegmentKind.sponsor && (segmentCounts?[kind] ?? 0) > 0)
          SkipKindCount(kind: kind, count: segmentCounts![kind]!),
    ];
    final subtitle = !failed && analysed && segmentMarks.isNotEmpty
        ? Wrap(
            spacing: 10,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: segmentMarks,
          )
        : Text(
            context.tr(
              failed
                  ? 'Failed'
                  : analysed
                  ? 'Analysed'
                  : choice.downloaded
                  ? 'Not analysed yet'
                  : 'Not downloaded',
            ),
          );
    final cover = _episodeCover(podcast, choice);
    final downloadProgress = ref.watch(
      downloadProgressProvider.select((items) => items[choice.episodeId]),
    );
    final downloadWaiting = ref.watch(
      downloadWaitingIdsProvider.select(
        (ids) => ids.contains(choice.episodeId),
      ),
    );
    final downloading = downloadProgress != null || downloadWaiting;
    final showAnalysis =
        view.status == AnalysisOverviewStatus.inProgress ||
        (downloading && (running || queued));
    final wave =
        analysis.runningPodcastId == podcast.id ||
        analysis.pending.any((job) => job.podcastId == podcast.id);
    final waiting =
        wave &&
        !running &&
        !downloading &&
        !failed &&
        choice.downloaded &&
        view.status == AnalysisOverviewStatus.pending;
    final percent = analysisPercentLabel(
      context,
      view,
      analysis,
      choice.episodeId,
    );
    final percentStyle = Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    final downloadRing = DownloadProgressRing(
      progress: downloadProgress ?? 0,
      showClose: true,
      size: 24,
      onCancel: () =>
          ref.read(downloadProgressProvider.notifier).cancel(choice.episodeId),
    );
    final idleIcon = Icon(
      analysed
          ? Icons.graphic_eq
          : choice.downloaded
          ? Icons.block_outlined
          : Icons.cloud_outlined,
      color: choice.downloaded && !analysed
          ? Theme.of(context).colorScheme.onSurfaceVariant
          : null,
    );
    final analysisMark = AnalysisStatusMark(
      status: running || view.status == AnalysisOverviewStatus.inProgress
          ? AnalysisOverviewStatus.inProgress
          : view.status,
      label: context.tr(
        running || view.status == AnalysisOverviewStatus.inProgress
            ? 'In progress'
            : analysisStatusLabel(view.status),
      ),
      size: 20,
    );
    final indicator = _indicatorSlot(
      downloading
          ? downloadRing
          : showAnalysis || failed || waiting
          ? analysisMark
          : idleIcon,
    );
    final stop = showAnalysis
        ? IconButton(
            tooltip: context.tr('Stop the analysis'),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 32, height: 32),
            onPressed: () => ref
                .read(audioAnalysisProvider.notifier)
                .cancelEpisode(choice.episodeId),
            icon: SvgPicture.string(
              _stopAnalysisIcon,
              width: 24,
              height: 24,
              colorFilter: ColorFilter.mode(
                analysisStatusColors(Theme.of(context).brightness).danger,
                BlendMode.srcIn,
              ),
            ),
          )
        : null;
    final trailing = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showAnalysis && percent != null) ...[
          Text(percent, style: percentStyle),
          const SizedBox(width: 8),
        ],
        if (stop != null) ...[stop, const SizedBox(width: 4)],
        indicator,
      ],
    );
    if (!showAnalysis) {
      return ListTile(
        leading: cover,
        title: title,
        subtitle: subtitle,
        trailing: trailing,
        onTap: downloading
            ? () {}
            : () => _openEpisodeChoice(context, ref, choice),
      );
    }
    return ExpansionTile(
      key: ValueKey('analysis-${choice.episodeId}'),
      initiallyExpanded: true,
      leading: cover,
      title: title,
      subtitle: subtitle,
      trailing: trailing,
      children: [
        for (final step in view.steps)
          AnalysisStepRow(
            step: step,
            progress: analysis,
            episodeId: choice.episodeId,
            markAtEnd: true,
            padding: const EdgeInsetsDirectional.only(
              start: 72,
              end: 24,
              top: 6,
              bottom: 6,
            ),
          ),
      ],
    );
  }
}

/// Crée une portion, ou propose le téléchargement si le fichier n’est pas là.
Future<void> _openEpisodeChoice(
  BuildContext context,
  WidgetRef ref,
  PassageEpisodeChoice choice,
) async {
  if (!choice.downloaded) {
    final download = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('This episode is not downloaded')),
        content: Text(
          context.tr('Download the episode to create a passage in it.'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.tr('Download')),
          ),
        ],
      ),
    );
    if (download != true || !context.mounted) return;
    final entry = await ref.read(databaseProvider).getEpisode(choice.episodeId);
    if (!context.mounted || entry == null) return;
    await runEpisodeAction(context, ref, entry, EpisodeMenuAction.download);
    return;
  }
  await openPassageCreator(context, ref, choice.episodeId, browse: true);
}

/// Jaquette de l’épisode, ou celle du podcast s’il n’en a pas.
Widget _episodeCover(Podcast podcast, PassageEpisodeChoice choice) {
  final episodeUrl = choice.imageUrl?.trim();
  final hasEpisode = episodeUrl != null && episodeUrl.isNotEmpty;
  return PlayingEpisodeCover(
    episodeId: choice.episodeId,
    label: choice.title,
    colorKey: podcast.title,
    url: hasEpisode ? episodeUrl : podcast.imageUrl,
    localPath: hasEpisode ? choice.imagePath : podcast.imagePath,
    httpHeaders: podcastAuthHeaders(
      username: podcast.authUsername,
      password: podcast.authPassword,
    ),
    size: 48,
    radius: 4,
  );
}

/// Colonne commune des indicateurs, à droite de chaque ligne.
Widget _indicatorSlot(Widget child) {
  return SizedBox(width: 24, height: 24, child: Center(child: child));
}

const _stopAnalysisIcon =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
    '<path d="M9,16h6q0.43,0 0.71-0.29T16,15V9q0-0.43-0.29-0.71T15,8H9Q8.58,8 '
    '8.29,8.29T8,9v6q0,0.42 0.29,0.71Q8.58,16 9,16Zm3,6q-2.07,0-3.9-0.79'
    'q-1.82-0.79-3.17-2.14Q3.58,17.73 2.79,15.9T2,12Q2,9.92 2.79,8.1'
    'Q3.58,6.27 4.93,4.93Q6.28,3.57 8.1,2.79Q9.93,2 12,2t3.9,0.79t3.17,2.14'
    'q1.35,1.35 2.14,3.17Q22,9.92 22,12t-0.79,3.9t-2.14,3.17q-1.35,1.35'
    '-3.17,2.14T12,22Zm0-2q3.35,0 5.68-2.32T20,12T17.68,6.32T12,4T6.33,6.32'
    'T4,12t2.33,5.68T12,20Zm0-8Z"/></svg>';
