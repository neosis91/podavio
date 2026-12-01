import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../core/format.dart';
import '../../data/analysis_overview.dart';
import '../../data/app_database.dart';
import '../../data/audio_analysis.dart';
import '../../data/download_controller.dart';
import '../../data/episode_analysis.dart';
import '../../data/feed_service.dart';
import '../../data/providers.dart';
import '../../settings/settings_controller.dart';
import '../../data/segment_match.dart';
import '../../data/skip_segments.dart';
import '../../l10n/l10n.dart';
import '../settings/analysis_status_mark.dart';
import '../../player/player_controller.dart';
import '../skip_kind_mark.dart';
import '../widgets/choice_dialog.dart';
import '../widgets/episode_tile.dart';
import '../widgets/playing_cover.dart';
import '../widgets/empty_state.dart';
import '../widgets/messages.dart';
import 'episode_analysis_page.dart';
import 'passage_creation.dart';
import 'segment_editor_page.dart';

final passageEpisodeChoicesProvider =
    FutureProvider.family<List<PassageEpisodeChoice>, int>((ref, podcastId) {
      ref.watch(
        audioAnalysisProvider.select(
          (progress) => (
            progress.runningEpisodeId,
            progress.step,
            progress.pending.length,
          ),
        ),
      );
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

final skipClassificationProvider =
    StreamProvider.family<SkipClassification, int>((ref, podcastId) {
      return ref.watch(databaseProvider).watchSkipClassification(podcastId);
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
        final classification = ref.watch(skipClassificationProvider(podcastId));
        ref.watch(podcastAnalysisKickProvider(podcastId));
        final analysis = ref.watch(audioAnalysisProvider);
        final pending = analysis.pendingFor(podcastId);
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
                  children: [
                    _EpisodeChoices(podcast: item),
                    ..._segmentTiles(context, ref, classification),
                  ],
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
                child: FilledButton(
                  onPressed: pending > 0
                      ? null
                      : () => ref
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

  List<Widget> _segmentTiles(
    BuildContext context,
    WidgetRef ref,
    AsyncValue<SkipClassification> classification,
  ) {
    return classification.when(
      loading: () => const [
        Padding(
          padding: EdgeInsets.all(24),
          child: Center(child: CircularProgressIndicator()),
        ),
      ],
      error: (error, _) => [
        Padding(
          padding: const EdgeInsets.all(24),
          child: Text(error.toString()),
        ),
      ],
      data: (data) {
        final grouped = <SkipSegmentKind, List<_Row>>{};
        for (final template in data.templates) {
          grouped
              .putIfAbsent(template.kind, () => [])
              .add(_Row.template(template));
        }
        for (final loose in data.segments) {
          grouped
              .putIfAbsent(loose.segment.kind, () => [])
              .add(_Row.segment(loose));
        }
        if (grouped.isEmpty) {
          return [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Text(
                context.tr(
                  'No passage created yet. Create one from an episode, the player or the button above: the analysis then searches for it in the other downloaded episodes.',
                ),
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ];
        }
        return [_RankedSegments(podcastId: podcastId, grouped: grouped)];
      },
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.label, {this.mark});

  final String label;
  final Widget? mark;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.titleSmall?.copyWith(
      color: mark == null
          ? Theme.of(context).colorScheme.primary
          : Theme.of(context).colorScheme.onSurface,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
      child: Row(
        children: [
          if (mark != null) ...[mark!, const SizedBox(width: 8)],
          Flexible(child: Text(label, style: style)),
        ],
      ),
    );
  }
}

/// Tri par confiance. Les candidats intra-épisode peu sûrs restent derrière
/// un bouton : ils ne sont jamais sautés, le score ne fait que les ranger.
class _RankedSegments extends StatefulWidget {
  const _RankedSegments({required this.podcastId, required this.grouped});

  final int podcastId;
  final Map<SkipSegmentKind, List<_Row>> grouped;

  @override
  State<_RankedSegments> createState() => _RankedSegmentsState();
}

class _RankedSegmentsState extends State<_RankedSegments> {
  var _showUncertain = false;

  @override
  Widget build(BuildContext context) {
    final tiles = <Widget>[];
    var uncertain = 0;
    for (final kind in SkipSegmentKind.values) {
      if (kind == SkipSegmentKind.sponsor) continue;
      final rows = [
        ...?widget.grouped[kind],
        if (kind == SkipSegmentKind.ad)
          ...?widget.grouped[SkipSegmentKind.sponsor],
      ];
      if (rows.isEmpty) continue;
      final sorted = [...rows]
        ..sort((a, b) {
          final byConfidence = _confidenceOf(b).compareTo(_confidenceOf(a));
          if (byConfidence != 0) return byConfidence;
          return _startOf(a).compareTo(_startOf(b));
        });
      final visible = <_Row>[];
      for (final row in sorted) {
        if (_uncertain(row)) {
          uncertain++;
          if (!_showUncertain) continue;
        }
        visible.add(row);
      }
      if (visible.isEmpty) continue;
      tiles.add(
        _Section(context.tr(skipKindLabel(kind)), mark: SkipKindMark(kind)),
      );
      for (final row in visible) {
        tiles.add(_SegmentTile(podcastId: widget.podcastId, row: row));
      }
    }
    if (uncertain > 0) {
      tiles.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              onPressed: () => setState(() => _showUncertain = !_showUncertain),
              child: Text(
                _showUncertain
                    ? context.tr('Hide uncertain passages')
                    : context.tr('Show uncertain passages ({count})', {
                        'count': '$uncertain',
                      }),
              ),
            ),
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: tiles,
    );
  }
}

int _confidenceOf(_Row row) {
  final value = row.template?.confidence ?? row.loose?.segment.confidence;
  return value ?? crossEpisodeConfidence;
}

int _startOf(_Row row) {
  return row.loose?.segment.startMs ?? row.template?.id ?? 0;
}

/// Candidat d’une seule épisode, score bas : replié sous « afficher plus ».
bool _uncertain(_Row row) {
  if (_confidenceOf(row) >= lowConfidenceCutoff) return false;
  final matches = row.template?.occurrences ?? row.loose!.segment.matches;
  return matches <= 1;
}

class _Row {
  const _Row.template(this.template) : loose = null;

  const _Row.segment(this.loose) : template = null;

  final SegmentTemplate? template;
  final LooseSkipSegment? loose;

  bool get isTemplate => template != null;
}

class _SegmentTile extends ConsumerWidget {
  const _SegmentTile({required this.podcastId, required this.row});

  final int podcastId;
  final _Row row;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final template = row.template;
    final loose = row.loose;
    final title = template != null
        ? _templateTitle(context, template)
        : loose!.episodeTitle;
    final durationMs =
        template?.durationMs ?? (loose!.segment.endMs - loose.segment.startMs);
    final count = template?.occurrences ?? loose!.segment.matches;
    final range = loose == null
        ? null
        : '${formatClock(Duration(milliseconds: loose.segment.startMs))}'
              '–${formatClock(Duration(milliseconds: loose.segment.endMs))}';
    final source = loose?.segment.source;
    final subtitle = [
      ?range,
      formatClock(Duration(milliseconds: durationMs < 0 ? 0 : durationMs)),
      _episodeCount(context, count),
      if (source == SkipSegmentSource.network) context.tr('Network sting'),
    ].join(' · ');
    return ListTile(
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(subtitle),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: context.tr('Preview'),
            icon: const Icon(Icons.play_arrow),
            onPressed: () => _preview(context, ref),
          ),
          PopupMenuButton<_SegmentAction>(
            onSelected: (action) => _run(context, ref, action),
            itemBuilder: (context) => [
              PopupMenuItem(
                value: _SegmentAction.kind,
                child: Text(context.tr('Change kind')),
              ),
              PopupMenuItem(
                value: _SegmentAction.adjust,
                child: Text(context.tr('Adjust bounds')),
              ),
              PopupMenuItem(
                value: _SegmentAction.create,
                child: Text(context.tr('Create a passage')),
              ),
              if (template != null)
                PopupMenuItem(
                  value: _SegmentAction.rename,
                  child: Text(context.tr('Rename')),
                ),
              PopupMenuItem(
                value: _SegmentAction.delete,
                child: Text(context.tr('Delete')),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _preview(BuildContext context, WidgetRef ref) async {
    final db = ref.read(databaseProvider);
    final int episodeId;
    final int startMs;
    final int endMs;
    final int segmentId;
    final template = row.template;
    if (template != null) {
      final target = await db.previewTargetForTemplate(template.id);
      if (!context.mounted) return;
      if (target == null) {
        showMessage(
          context,
          context.tr('Download the episode to preview this passage.'),
        );
        return;
      }
      episodeId = target.episodeId;
      startMs = target.startMs;
      endMs = target.endMs;
      segmentId = target.segmentId;
    } else {
      final loose = row.loose!;
      final path = loose.downloadPath?.trim() ?? '';
      if (path.isEmpty) {
        showMessage(
          context,
          context.tr('Download the episode to preview this passage.'),
        );
        return;
      }
      episodeId = loose.segment.episodeId;
      startMs = loose.segment.startMs;
      endMs = loose.segment.endMs;
      segmentId = loose.segment.id;
    }
    final entry = await db.getEpisode(episodeId);
    if (!context.mounted) return;
    final path = entry?.episode.downloadPath?.trim() ?? '';
    if (entry == null || path.isEmpty) {
      showMessage(
        context,
        context.tr('Download the episode to preview this passage.'),
      );
      return;
    }
    await ref
        .read(playerProvider.notifier)
        .previewPassage(
          entry,
          position: Duration(milliseconds: startMs),
          end: Duration(milliseconds: endMs),
          segmentId: segmentId,
        );
  }

  Future<void> _run(
    BuildContext context,
    WidgetRef ref,
    _SegmentAction action,
  ) async {
    final db = ref.read(databaseProvider);
    final template = row.template;
    final segment = row.loose?.segment;
    switch (action) {
      case _SegmentAction.kind:
        final current = template?.kind ?? segment!.kind;
        final choice = await showChoiceDialog<SkipSegmentKind>(
          context,
          title: 'Change kind',
          selected: shownSkipKind(current),
          leading: (kind) => SkipKindMark(kind),
          options: [
            for (final kind in SkipSegmentKind.values)
              if (kind != SkipSegmentKind.sponsor)
                (value: kind, label: skipKindLabel(kind)),
          ],
        );
        if (choice == null || shownSkipKind(choice) == shownSkipKind(current)) {
          return;
        }
        if (template != null) {
          await db.setTemplateKind(template.id, choice);
          if (sharesAcrossPodcasts(choice)) {
            unawaited(
              ref
                  .read(audioAnalysisProvider.notifier)
                  .spreadSharedAds(
                    exceptPodcastId: podcastId,
                    templateIds: {template.id},
                  ),
            );
          }
        } else {
          await db.setSkipSegmentKind(segment!.id, choice);
        }
        // Le lecteur suit la table : un type changé pendant l’écoute
        // est repris sans rouvrir l’épisode.
        unawaited(ref.read(playerProvider.notifier).reloadSkipSegments());
      case _SegmentAction.adjust:
        var segmentId = segment?.id;
        if (template != null) {
          final target = await db.previewTargetForTemplate(template.id);
          segmentId = target?.segmentId;
        }
        if (!context.mounted) return;
        final editId = segmentId;
        if (editId == null) {
          showMessage(
            context,
            context.tr('Download the episode to preview this passage.'),
          );
          return;
        }
        await Navigator.of(context).push<bool>(
          MaterialPageRoute(
            builder: (_) => SegmentEditorPage(segmentId: editId),
          ),
        );
      case _SegmentAction.create:
        var episodeId = segment?.episodeId;
        if (template != null) {
          final target = await db.previewTargetForTemplate(template.id);
          episodeId = target?.episodeId;
        }
        if (!context.mounted) return;
        if (episodeId == null) {
          await pickEpisodeForPassage(context, ref, podcastId);
          return;
        }
        await openPassageCreator(context, ref, episodeId);
      case _SegmentAction.rename:
        if (template == null) return;
        final label = await _askLabel(context, template.label);
        if (label == null) return;
        await db.setTemplateLabel(template.id, label);
      case _SegmentAction.delete:
        final ok = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(context.tr('Delete this passage?')),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(context.tr('Cancel')),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(context.tr('Delete')),
              ),
            ],
          ),
        );
        if (ok != true) return;
        if (template != null) {
          await db.deleteSegmentTemplate(template.id);
        } else {
          await db.dismissSkipSegment(segment!.id);
        }
        unawaited(ref.read(playerProvider.notifier).reloadSkipSegments());
    }
  }
}

enum _SegmentAction { kind, adjust, create, rename, delete }

String _templateTitle(BuildContext context, SegmentTemplate template) {
  final label = template.label?.trim() ?? '';
  if (label.isNotEmpty) return label;
  return context.tr('Unnamed pattern');
}

String _episodeCount(BuildContext context, int count) {
  if (count == 1) return context.tr('1 episode');
  return context.tr('{count} episodes', {'count': '$count'});
}

Future<String?> _askLabel(BuildContext context, String? current) async {
  final controller = TextEditingController(text: current ?? '');
  final result = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.tr('Rename label')),
      content: TextField(
        controller: controller,
        autofocus: true,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(labelText: context.tr('Label')),
        onSubmitted: (value) => Navigator.pop(context, value),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.tr('Cancel')),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, controller.text),
          child: Text(context.tr('Apply')),
        ),
      ],
    ),
  );
  controller.dispose();
  return result;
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
        .asData
        ?.value;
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
    final title = Text(
      choice.title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
    final subtitle = Text(
      context.tr(
        choice.analysed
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
    final mark = downloading
        ? DownloadProgressRing(
            progress: downloadProgress ?? 0,
            showClose: true,
            size: 24,
            onCancel: () => ref
                .read(downloadProgressProvider.notifier)
                .cancel(choice.episodeId),
          )
        : view.status == AnalysisOverviewStatus.inProgress
        ? AnalysisStatusMark(
            status: AnalysisOverviewStatus.inProgress,
            label: context.tr('In progress'),
            size: 24,
          )
        : Icon(
            choice.analysed
                ? Icons.graphic_eq
                : choice.downloaded
                ? Icons.block_outlined
                : Icons.cloud_outlined,
            color: choice.downloaded && !choice.analysed
                ? Theme.of(context).colorScheme.onSurfaceVariant
                : null,
          );
    if (view.status != AnalysisOverviewStatus.inProgress) {
      return ListTile(
        leading: cover,
        title: title,
        subtitle: subtitle,
        trailing: mark,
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
      trailing: IconButton(
        tooltip: context.tr('Stop the analysis'),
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
      ),
      children: [
        for (final step in view.steps)
          ListTile(
            contentPadding: const EdgeInsetsDirectional.only(
              start: 32,
              end: 16,
            ),
            dense: true,
            leading: AnalysisStatusMark(
              status: step.status,
              label: context.tr(_stepMarkLabel(step.status)),
              size: 20,
            ),
            title: Text(context.tr(episodeAnalysisPhaseLabel[step.phase]!)),
            trailing:
                step.phase == EpisodeAnalysisPhase.decoding &&
                    step.status == AnalysisOverviewStatus.inProgress
                ? _DecodeRemaining(
                    progress: analysis,
                    episodeId: choice.episodeId,
                  )
                : null,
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

/// Compte à rebours du décodage, en minutes et secondes.
class _DecodeRemaining extends StatefulWidget {
  const _DecodeRemaining({required this.progress, required this.episodeId});

  final AudioAnalysisProgress progress;
  final int episodeId;

  @override
  State<_DecodeRemaining> createState() => _DecodeRemainingState();
}

class _DecodeRemainingState extends State<_DecodeRemaining> {
  Timer? _tick;
  int? _shownSeconds;
  DateTime? _shownAt;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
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
    final progress = widget.progress;
    if (progress.runningEpisodeId != widget.episodeId ||
        progress.step != AnalysisStep.decoding) {
      return const SizedBox.shrink();
    }
    final now = DateTime.now();
    final estimate = steadyDecodeRemaining(
      now: now,
      audioSeconds: progress.runningDurationSeconds,
      runningSince: progress.runningSince,
      pace: _decodePace(progress),
    );
    final seconds = _heldSeconds(estimate.inSeconds, now);
    if (seconds <= 0) return const SizedBox.shrink();
    final label = _formatDecodeRemaining(context, Duration(seconds: seconds));
    if (label == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Text(
      label,
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }

  /// Le chiffre suit le compte à rebours. Une nouvelle mesure peut le
  /// raccourcir, pas le faire bondir vers le haut ni s’effondrer.
  int _heldSeconds(int estimate, DateTime now) {
    final previous = _shownSeconds;
    final at = _shownAt;
    _shownAt = now;
    if (previous == null || at == null) {
      _shownSeconds = estimate;
      return estimate;
    }
    final counted = previous - now.difference(at).inSeconds;
    final base = counted < 0 ? 0 : counted;
    var next = estimate;
    if (next > base) next = base;
    if (base > 10 && next * 2 < base) next = base;
    _shownSeconds = next;
    return next;
  }
}

String? _formatDecodeRemaining(BuildContext context, Duration remaining) {
  final total = remaining.inSeconds;
  if (total <= 0) return null;
  if (total < 60) return context.tr('Less than a minute left');
  if (total >= 3600) {
    final hours = total ~/ 3600;
    final minutes = (total % 3600) ~/ 60;
    if (minutes == 0) {
      return context.tr('About {hours} h left', {'hours': '$hours'});
    }
    return context.tr('About {hours} h {minutes} min left', {
      'hours': '$hours',
      'minutes': '$minutes',
    });
  }
  return context.tr('{minutes} min {seconds} s', {
    'minutes': '${total ~/ 60}',
    'seconds': (total % 60).toString().padLeft(2, '0'),
  });
}

DecodePace? _decodePace(AudioAnalysisProgress progress) {
  final samples = progress.decodeSamples;
  final expected = progress.decodeExpected;
  final rate = progress.decodeSampleRate;
  final started = progress.decodeStarted;
  if (samples == null ||
      expected == null ||
      rate == null ||
      started == null ||
      samples <= 0) {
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

const _stopAnalysisIcon =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
    '<path d="M9,16h6q0.43,0 0.71-0.29T16,15V9q0-0.43-0.29-0.71T15,8H9Q8.58,8 '
    '8.29,8.29T8,9v6q0,0.42 0.29,0.71Q8.58,16 9,16Zm3,6q-2.07,0-3.9-0.79'
    'q-1.82-0.79-3.17-2.14Q3.58,17.73 2.79,15.9T2,12Q2,9.92 2.79,8.1'
    'Q3.58,6.27 4.93,4.93Q6.28,3.57 8.1,2.79Q9.93,2 12,2t3.9,0.79t3.17,2.14'
    'q1.35,1.35 2.14,3.17Q22,9.92 22,12t-0.79,3.9t-2.14,3.17q-1.35,1.35'
    '-3.17,2.14T12,22Zm0-2q3.35,0 5.68-2.32T20,12T17.68,6.32T12,4T6.33,6.32'
    'T4,12t2.33,5.68T12,20Zm0-8Z"/></svg>';

String _stepMarkLabel(AnalysisOverviewStatus status) {
  return switch (status) {
    AnalysisOverviewStatus.analysed => 'Analysed',
    AnalysisOverviewStatus.pending => 'Pending',
    AnalysisOverviewStatus.failed => 'Failed',
    AnalysisOverviewStatus.inProgress => 'In progress',
  };
}
