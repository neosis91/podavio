import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/format.dart';
import '../../data/analysis_overview.dart';
import '../../data/app_database.dart';
import '../../data/asr_models.dart';
import '../../data/providers.dart';
import '../../data/transcript_ranges.dart';
import '../../l10n/l10n.dart';
import '../../player/player_controller.dart';
import '../../settings/settings_controller.dart';
import '../player/transcript_panel.dart';
import '../router.dart';
import '../widgets/cover.dart';
import '../widgets/empty_state.dart';
import 'analysis_status_mark.dart';
import 'settings_section_title.dart';

class TranscriptManageRow {
  const TranscriptManageRow({
    required this.meta,
    required this.episodeTitle,
    required this.podcastTitle,
    required this.imageUrl,
    required this.imagePath,
    required this.durationMs,
    required this.coveredMs,
    required this.bytes,
  });

  final EpisodeTranscript meta;
  final String episodeTitle;
  final String podcastTitle;
  final String? imageUrl;
  final String? imagePath;
  final int durationMs;
  final int coveredMs;
  final int bytes;
}

final transcriptManageRowsProvider =
    StreamProvider<List<TranscriptManageRow>>((ref) {
      final database = ref.watch(databaseProvider);
      final preferPodcastCover = ref.watch(
        settingsProvider.select((settings) => settings.preferPodcastCover),
      );
      return database.watchLocalTranscripts().asyncMap((rows) async {
        final out = <TranscriptManageRow>[];
        for (final meta in rows) {
          final entry = await database.getEpisode(meta.episodeId);
          final cues = await database.transcriptCues(meta.episodeId);
          final ranges = [
            for (final range in await database.transcriptRanges(meta.episodeId))
              CoveredRange(
                startMs: range.startMs,
                endMs: range.endMs,
                modelId: range.modelId,
                source: range.source,
              ),
          ];
          final durationMs = (entry?.episode.durationSeconds ?? 0) * 1000;
          var bytes = 0;
          for (final cue in cues) {
            bytes += utf8.encode(cue.body).length;
          }
          out.add(
            TranscriptManageRow(
              meta: meta,
              episodeTitle: entry?.episode.title ?? '',
              podcastTitle: entry?.podcast.title ?? '',
              imageUrl: entry?.imageUrl(preferPodcastCover: preferPodcastCover),
              imagePath: entry?.imagePath(
                preferPodcastCover: preferPodcastCover,
              ),
              durationMs: durationMs,
              coveredMs: coveredDurationMs(
                durationMs: durationMs,
                covered: ranges,
              ),
              bytes: bytes,
            ),
          );
        }
        out.sort((a, b) {
          final rank = _statusRank(a.meta.status).compareTo(
            _statusRank(b.meta.status),
          );
          if (rank != 0) return rank;
          return b.meta.updatedAt.compareTo(a.meta.updatedAt);
        });
        return out;
      });
    });

int _statusRank(String status) {
  return switch (status) {
    'generating' || 'stopping' => 0,
    'paused' => 1,
    'error' => 2,
    _ => 3,
  };
}

AnalysisOverviewStatus transcriptManageStatus(String status) {
  return switch (status) {
    'generating' || 'stopping' => AnalysisOverviewStatus.inProgress,
    'ready' => AnalysisOverviewStatus.analysed,
    'error' => AnalysisOverviewStatus.failed,
    _ => AnalysisOverviewStatus.pending,
  };
}

String transcriptManageStatusLabel(String status) {
  return switch (status) {
    'generating' => 'In progress',
    'stopping' => 'Stopping…',
    'ready' => 'Done',
    'error' => 'Error',
    _ => 'Paused',
  };
}

String transcriptClock(int ms) {
  final safe = ms < 0 ? 0 : ms;
  final duration = Duration(milliseconds: safe);
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
  final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
  if (hours > 0) return '$hours:$minutes:$seconds';
  return '$minutes:$seconds';
}

class TranscriptionManagementPage extends ConsumerWidget {
  const TranscriptionManagementPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rows = ref.watch(transcriptManageRowsProvider);
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('Transcription management'))),
      body: rows.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => EmptyState(
          title: context.tr('Transcription management'),
          message: error.toString(),
        ),
        data: (items) => _ManagementBody(items: items),
      ),
    );
  }
}

class _ManagementBody extends ConsumerWidget {
  const _ManagementBody({required this.items});

  final List<TranscriptManageRow> items;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final totalBytes = items.fold<int>(0, (sum, row) => sum + row.bytes);
    TranscriptManageRow? running;
    for (final row in items) {
      if (row.meta.status == 'generating' || row.meta.status == 'stopping') {
        running = row;
        break;
      }
    }
    final groups = <String, List<TranscriptManageRow>>{};
    for (final row in items) {
      groups.putIfAbsent(row.podcastTitle, () => []).add(row);
    }
    return ListView(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          child: Text(
            context.tr(
              'A transcript starts only when you ask for it. Covered parts are kept if you stop and resume.',
            ),
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Text(
            context.tr('Transcripts: {size}', {'size': formatBytes(totalBytes)}),
            key: const ValueKey('transcript-storage'),
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ),
        if (running != null) _RunningBanner(row: running),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
            child: Text(
              context.tr('No local transcripts yet.'),
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          )
        else ...[
          for (final group in groups.entries) ...[
            SettingsSectionTitle(
              group.key.isEmpty ? context.tr('Other') : group.key,
            ),
            for (final row in group.value) _TranscriptManageTile(row: row),
          ],
          ListTile(
            key: const ValueKey('delete-all-transcripts'),
            title: Text(context.tr('Delete all transcripts')),
            onTap: () => _confirmDeleteAll(context, ref),
          ),
        ],
      ],
    );
  }
}

class _RunningBanner extends ConsumerWidget {
  const _RunningBanner({required this.row});

  final TranscriptManageRow row;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final progress = row.durationMs <= 0
        ? 0.0
        : (row.coveredMs / row.durationMs).clamp(0.0, 1.0);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            row.episodeTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 8),
          LinearProgressIndicator(
            value: progress,
            semanticsLabel:
                '${context.tr(row.meta.status == 'stopping' ? 'Stopping…' : 'In progress')}, ${context.tr('{done} / {total}', {'done': transcriptClock(row.coveredMs), 'total': transcriptClock(row.durationMs)})}',
          ),
          const SizedBox(height: 4),
          Text(
            context.tr('{done} / {total}', {
              'done': transcriptClock(row.coveredMs),
              'total': transcriptClock(row.durationMs),
            }),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: row.meta.status == 'stopping'
                ? Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(context.tr('Stopping…')),
                  )
                : TextButton(
                    key: const ValueKey('stop-running-transcript'),
                    onPressed: () =>
                        ref.read(localTranscriptionProvider).cancel(),
                    child: Text(context.tr('Stop transcription')),
                  ),
          ),
        ],
      ),
    );
  }
}

class _TranscriptManageTile extends ConsumerWidget {
  const _TranscriptManageTile({required this.row});

  final TranscriptManageRow row;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = transcriptManageStatus(row.meta.status);
    final label = context.tr(transcriptManageStatusLabel(row.meta.status));
    final model = asrModelById(row.meta.modelId ?? '');
    final progress = row.durationMs <= 0
        ? 0.0
        : (row.coveredMs / row.durationMs).clamp(0.0, 1.0);
    final detail = Theme.of(context).textTheme.bodySmall?.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    return ListTile(
      key: ValueKey('transcript-manage-${row.meta.episodeId}'),
      titleAlignment: ListTileTitleAlignment.center,
      leading: PodcastCover(
        url: row.imageUrl,
        localPath: row.imagePath,
        label: row.podcastTitle,
        size: 48,
      ),
      title: Text(
        row.episodeTitle.isEmpty ? context.tr('Transcript') : row.episodeTitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (row.podcastTitle.isNotEmpty)
            Text(
              row.podcastTitle,
              style: detail,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          Text(
            [
              if (model != null) context.tr(model.titleKey),
              formatBytes(row.bytes),
            ].join(' · '),
            style: detail,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          Text(label, style: detail),
          const SizedBox(height: 4),
          LinearProgressIndicator(
            value: progress,
            semanticsLabel:
                '$label, ${context.tr('{done} / {total}', {'done': transcriptClock(row.coveredMs), 'total': transcriptClock(row.durationMs)})}',
          ),
          Text(
            context.tr('{done} / {total}', {
              'done': transcriptClock(row.coveredMs),
              'total': transcriptClock(row.durationMs),
            }),
            style: detail,
          ),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnalysisStatusMark(status: status, label: label),
          PopupMenuButton<String>(
            tooltip: context.tr('Transcript'),
            onSelected: (value) => _onAction(context, ref, value),
            itemBuilder: (context) => [
              if (row.meta.status == 'paused' || row.meta.status == 'error')
                PopupMenuItem(
                  value: 'resume',
                  child: Text(context.tr('Resume transcription')),
                ),
              if (row.meta.status == 'generating')
                PopupMenuItem(
                  value: 'stop',
                  child: Text(context.tr('Stop transcription')),
                ),
              if (row.meta.status == 'stopping')
                PopupMenuItem(
                  enabled: false,
                  child: Text(context.tr('Stopping…')),
                ),
              PopupMenuItem(
                value: 'open',
                child: Text(context.tr('Open episode')),
              ),
              PopupMenuItem(
                value: 'delete',
                child: Text(context.tr('Delete transcript')),
              ),
            ],
          ),
        ],
      ),
      onTap: () => context.push(AppRoutes.episode(row.meta.episodeId)),
    );
  }

  Future<void> _onAction(
    BuildContext context,
    WidgetRef ref,
    String value,
  ) async {
    switch (value) {
      case 'resume':
        final player = ref.read(playerProvider);
        final positionMs = player.episodeId == row.meta.episodeId
            ? player.position.inMilliseconds
            : 0;
        await ref
            .read(localTranscriptionProvider)
            .ensure(episodeId: row.meta.episodeId, positionMs: positionMs);
      case 'stop':
        await ref.read(localTranscriptionProvider).cancel();
      case 'open':
        if (context.mounted) {
          context.push(AppRoutes.episode(row.meta.episodeId));
        }
      case 'delete':
        await deleteEpisodeTranscript(ref, row.meta.episodeId);
    }
  }
}

Future<void> _confirmDeleteAll(BuildContext context, WidgetRef ref) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.tr('Delete all transcripts?')),
      content: Text(
        context.tr(
          'The saved transcripts will be removed. The audio files stay.',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(context.tr('Cancel')),
        ),
        FilledButton(
          key: const ValueKey('confirm-delete-all-transcripts'),
          onPressed: () => Navigator.pop(context, true),
          child: Text(context.tr('Delete')),
        ),
      ],
    ),
  );
  if (confirmed != true) return;
  await ref.read(localTranscriptionProvider).cancelAll();
  final database = ref.read(databaseProvider);
  final current = await database.localTranscripts();
  for (final item in current) {
    await deleteEpisodeTranscript(ref, item.episodeId);
  }
}
