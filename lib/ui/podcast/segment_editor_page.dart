import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../data/app_database.dart';
import '../../data/audio_analysis.dart';
import '../../data/providers.dart';
import '../../data/segment_edit.dart';
import '../../data/skip_segments.dart';
import '../../l10n/l10n.dart';
import '../../player/player_controller.dart';
import '../skip_kind_mark.dart';
import '../widgets/messages.dart';
import 'segment_waveform_page.dart';

/// Pose ou corrige un passage : forme d’onde en haut, type, nom et bornes
/// sur la même page. L’écoute se fait autour de chaque coupe, par pas de 0,5 s.
///
/// [SegmentEditorPage.create] pose un nouveau passage, à partir de la
/// position de lecture, avec son type et un nom facultatif.
class SegmentEditorPage extends ConsumerStatefulWidget {
  const SegmentEditorPage({super.key, required int this.segmentId})
    : episodeId = null,
      positionMs = 0,
      browsing = false;

  const SegmentEditorPage.create({
    super.key,
    required int this.episodeId,
    required this.positionMs,
  }) : segmentId = null,
       browsing = false;

  /// Forme d’onde de [episodeId], sans poser de passage tant qu’on ne le demande pas.
  const SegmentEditorPage.browse({super.key, required int this.episodeId})
    : segmentId = null,
      positionMs = 0,
      browsing = true;

  final int? segmentId;
  final int? episodeId;

  /// Début proposé pour un nouveau passage.
  final int positionMs;

  /// Vrai : l’onde s’affiche sans nouveau passage.
  final bool browsing;

  bool get creating => segmentId == null && !browsing;

  @override
  ConsumerState<SegmentEditorPage> createState() => _SegmentEditorPageState();
}

class _SegmentEditorPageState extends ConsumerState<SegmentEditorPage> {
  SegmentEditTarget? _target;
  var _loaded = false;
  var _placing = false;
  int? _activeId;

  bool get _creating => (widget.creating || _placing) && _activeId == null;
  var _start = 0;
  var _end = 0;
  var _kind = SkipSegmentKind.ad;
  final _name = TextEditingController();
  final _playhead = ValueNotifier<int?>(null);

  @override
  void initState() {
    super.initState();
    _activeId = widget.segmentId;
    _load();
  }

  @override
  void dispose() {
    _playhead.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final database = ref.read(databaseProvider);
    final target = widget.segmentId == null
        ? await loadSegmentCreate(database, widget.episodeId!)
        : await loadSegmentEdit(database, widget.segmentId!);
    if (!mounted) return;
    final player = ref.read(playerProvider);
    if (target != null && player.episodeId == target.entry.episode.id) {
      _playhead.value = player.position.inMilliseconds;
    }
    setState(() {
      _target = target;
      _loaded = true;
      if (target == null) return;
      final segment = target.segment;
      if (segment != null) {
        _activeId = segment.id;
        _start = segment.startMs;
        _end = segment.endMs;
        _kind = segment.kind;
      } else if (widget.creating) {
        final bounds = initialCreatedBounds(
          widget.positionMs,
          durationMs: target.durationMs,
        );
        _start = bounds.startMs;
        _end = bounds.endMs;
      }
    });
  }

  void _setBounds({required bool start, required int ms}) {
    final target = _target!;
    final bounds = start
        ? clampBounds(ms, _end, durationMs: target.durationMs)
        : clampBounds(_start, ms, durationMs: target.durationMs);
    setState(() {
      _start = bounds.startMs;
      _end = bounds.endMs;
    });
  }

  void _step({required bool start, required int delta}) {
    _setBounds(start: start, ms: (start ? _start : _end) + delta);
  }

  Future<void> _listen(int fromMs, int toMs) async {
    final target = _target!;
    final path = target.entry.episode.downloadPath?.trim() ?? '';
    if (path.isEmpty) {
      showMessage(
        context,
        context.tr('Download the episode to preview this passage.'),
      );
      return;
    }
    final rows =
        ref.read(activeSkipSegmentsProvider(target.entry.episode.id)).value ??
        const <SkipSegment>[];
    final selectedId = _creating ? null : _activeId;
    await ref
        .read(playerProvider.notifier)
        .previewPassage(
          target.entry,
          position: Duration(milliseconds: fromMs),
          end: Duration(milliseconds: toMs),
          segmentId: selectedId,
          holdIds: previewHoldIds(
            fromMs: fromMs,
            toMs: toMs,
            selectedId: selectedId,
            segments: [
              for (final row in rows)
                (id: row.id, startMs: row.startMs, endMs: row.endMs),
            ],
          ),
        );
  }

  void _beginPlacement() {
    final target = _target;
    if (target == null) return;
    final bounds = initialCreatedBounds(
      _playhead.value ?? 0,
      durationMs: target.durationMs,
    );
    setState(() {
      _placing = true;
      _activeId = null;
      _kind = SkipSegmentKind.ad;
      _start = bounds.startMs;
      _end = bounds.endMs;
    });
  }

  void _select(SkipSegment segment) {
    setState(() {
      _placing = false;
      _activeId = segment.id;
      _kind = segment.kind;
      _start = segment.startMs;
      _end = segment.endMs;
    });
  }

  Future<void> _listenAround(int cutMs) {
    final target = _target!;
    return _listen(
      (cutMs - cutPreviewMs).clamp(0, target.durationMs),
      (cutMs + cutPreviewMs).clamp(0, target.durationMs),
    );
  }

  Future<int?> _templateId(AppDatabase database, int segmentId) async {
    final segment = await database.skipSegmentById(segmentId);
    return segment?.templateId;
  }

  Future<void> _searchPassage({
    required int podcastId,
    required Set<int> templateIds,
  }) async {
    await ref
        .read(audioAnalysisProvider.notifier)
        .analyzeDownloaded(podcastId, spreadTemplateIds: templateIds);
  }

  Future<bool> _save(int startMs, int endMs) async {
    final database = ref.read(databaseProvider);
    final target = _target!;
    if (_creating) {
      final created = await createManualSegment(
        database,
        episodeId: target.entry.episode.id,
        startMs: startMs,
        endMs: endMs,
        kind: _kind,
        label: _name.text,
      );
      if (created.segmentId == null) {
        if (mounted) {
          showMessage(
            context,
            context.tr(
              'This passage overlaps one placed by hand. Adjust that one '
              'instead.',
            ),
          );
        }
        return false;
      }
      final templateId = await _templateId(database, created.segmentId!);
      if (widget.browsing && mounted) {
        setState(() {
          _placing = false;
          _activeId = created.segmentId;
        });
      }
      unawaited(
        _searchPassage(
          podcastId: target.entry.episode.podcastId,
          templateIds: sharesAcrossPodcasts(_kind) && templateId != null
              ? {templateId}
              : const {},
        ),
      );
    } else {
      final id = _activeId ?? widget.segmentId!;
      final segment = _openSegment(id) ?? target.segment;
      if (segment == null) return false;
      final templateId = await saveSegmentBounds(
        database,
        segmentId: id,
        startMs: startMs,
        endMs: endMs,
        kind: _kind,
      );
      if (_kind != segment.kind && templateId != null) {
        await database.setTemplateKind(templateId, _kind);
      }
      if (sharesAcrossPodcasts(_kind)) {
        final id = templateId;
        if (id != null) {
          unawaited(
            ref
                .read(audioAnalysisProvider.notifier)
                .spreadSharedAds(
                  exceptPodcastId: target.entry.episode.podcastId,
                  templateIds: {id},
                ),
          );
        }
      }
    }
    unawaited(ref.read(playerProvider.notifier).reloadSkipSegments());
    return true;
  }

  Future<void> _commit() async {
    final saved = await _save(_start, _end);
    if (saved && mounted && !widget.browsing) {
      Navigator.of(context).pop(true);
    }
  }

  Future<void> _delete() async {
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
    if (ok != true || !mounted) return;
    final id = _activeId ?? widget.segmentId;
    if (id == null) return;
    await deleteManualSegment(ref.read(databaseProvider), id);
    unawaited(ref.read(playerProvider.notifier).reloadSkipSegments());
    if (!mounted) return;
    if (widget.browsing) {
      setState(() => _activeId = null);
      return;
    }
    Navigator.of(context).pop(true);
  }

  SkipSegment? _openSegment(int id) {
    final target = _target;
    if (target == null) return null;
    final rows = ref.read(activeSkipSegmentsProvider(target.entry.episode.id));
    for (final segment in rows.value ?? const <SkipSegment>[]) {
      if (segment.id == id) return segment;
    }
    if (target.segment?.id == id) return target.segment;
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final target = _target;
    if (target != null) {
      ref.listen(playerProvider, (_, state) {
        _playhead.value = state.episodeId == target.entry.episode.id
            ? state.position.inMilliseconds
            : null;
      });
    }
    final segments = target == null
        ? const <SkipSegment>[]
        : ref
                  .watch(activeSkipSegmentsProvider(target.entry.episode.id))
                  .value ??
              const <SkipSegment>[];
    final passages = target == null
        ? const <PodcastPassageRow>[]
        : ref
                  .watch(
                    podcastPassagesProvider(target.entry.episode.podcastId),
                  )
                  .value ??
              const <PodcastPassageRow>[];
    final editing = _creating || _activeId != null;
    final theme = Theme.of(context);
    final episodeTitle = target?.entry.episode.title ?? '';
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 72,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.tr('Episode segmentation'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            if (episodeTitle.isNotEmpty)
              Text(
                episodeTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
      ),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : target == null
          ? Center(child: Text(context.tr('This passage no longer exists.')))
          : Column(
              children: [
                SegmentEditorToolbar(
                  onCreate: _beginPlacement,
                  onSave: editing ? _commit : null,
                  onDelete: _activeId != null && !_creating ? _delete : null,
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                  child: SegmentWaveform(
                    envelope: target.envelope,
                    durationMs: target.durationMs,
                    startMs: _start,
                    endMs: _end,
                    accent: Color(skipKindArgb(_kind)),
                    others: [
                      for (final row in segments)
                        if (row.id != _activeId && row.endMs > row.startMs)
                          WaveformSpan(
                            id: row.id,
                            startMs: row.startMs,
                            endMs: row.endMs,
                            color: Color(skipKindArgb(row.kind)),
                          ),
                    ],
                    onActivate: (id) {
                      for (final row in segments) {
                        if (row.id == id) {
                          _select(row);
                          return;
                        }
                      }
                    },
                    playhead: _playhead,
                    selecting: editing,
                    frameKey: _placing ? 'new' : _activeId,
                    onBounds: (start, end) => setState(() {
                      _start = start;
                      _end = end;
                    }),
                    onListen: _listen,
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      EpisodePassageSelect(
                        passages: _episodePassages(
                          passages,
                          episodeId: target.entry.episode.id,
                          episodeTitle: target.entry.episode.title,
                          fallback: target.segment,
                        ),
                        creating: _creating,
                        selectedId: _activeId,
                        onCreate: _beginPlacement,
                        onSelect: _select,
                      ),
                      if (editing) ...[
                        const SizedBox(height: 12),
                        DropdownButtonFormField<SkipSegmentKind>(
                          key: ValueKey(_activeId ?? 'new'),
                          initialValue: _kind,
                          isExpanded: true,
                          decoration: InputDecoration(
                            labelText: context.tr('Kind'),
                          ),
                          items: [
                            for (final kind in SkipSegmentKind.values)
                              DropdownMenuItem(
                                value: kind,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    SkipKindMark(kind, size: 12),
                                    const SizedBox(width: 8),
                                    Text(context.tr(skipKindLabel(kind))),
                                  ],
                                ),
                              ),
                          ],
                          onChanged: (kind) {
                            if (kind == null || _kind == kind) return;
                            setState(() => _kind = kind);
                          },
                        ),
                        const SizedBox(height: 8),
                        Text(
                          context.tr(skipKindReach(_kind)),
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                              ),
                        ),
                        if (_creating) ...[
                          const SizedBox(height: 12),
                          TextField(
                            key: const Key('segment-name'),
                            controller: _name,
                            textCapitalization: TextCapitalization.sentences,
                            decoration: InputDecoration(
                              labelText: context.tr('Name (optional)'),
                            ),
                          ),
                        ],
                        ValueListenableBuilder<int?>(
                          valueListenable: _playhead,
                          builder: (context, playhead, _) => Column(
                            children: [
                              BoundControls(
                                id: 'start',
                                label: context.tr('Start'),
                                valueMs: _start,
                                onStep: (delta) =>
                                    _step(start: true, delta: delta),
                                onListen: () => _listenAround(_start),
                                onHere: playhead == null
                                    ? null
                                    : () =>
                                          _setBounds(start: true, ms: playhead),
                              ),
                              BoundControls(
                                id: 'end',
                                label: context.tr('End'),
                                valueMs: _end,
                                onStep: (delta) =>
                                    _step(start: false, delta: delta),
                                onListen: () => _listenAround(_end),
                                onHere: playhead == null
                                    ? null
                                    : () => _setBounds(
                                        start: false,
                                        ms: playhead,
                                      ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 8),
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: OutlinedButton.icon(
                            icon: const Icon(Icons.play_arrow),
                            label: Text(context.tr('Preview')),
                            onPressed: () => _listen(_start, _end),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          context.tr(
                            _creating
                                ? 'A passage placed by hand is kept by later '
                                      'analyses and searched for in the other '
                                      'episodes.'
                                : 'Saved bounds are kept by later analyses and '
                                      'become the reference for this passage.',
                          ),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
    );
  }
}

/// Portions de l’épisode en cours, du début à la fin, plus le passage neuf.
List<PodcastPassageRow> _episodePassages(
  List<PodcastPassageRow> passages, {
  required int episodeId,
  required String episodeTitle,
  SkipSegment? fallback,
}) {
  final rows = [
    for (final row in passages)
      if (row.segment.episodeId == episodeId) row,
  ];
  if (fallback != null &&
      fallback.episodeId == episodeId &&
      !rows.any((row) => row.segment.id == fallback.id)) {
    rows.add(
      PodcastPassageRow(
        segment: fallback,
        episodeTitle: episodeTitle,
        label: null,
      ),
    );
  }
  rows.sort((a, b) => a.segment.startMs.compareTo(b.segment.startMs));
  return rows;
}

/// Actions du passage en cours, juste sous le titre.
///
/// Créer reste à gauche. Supprimer et enregistrer portent sur la portion
/// affichée : enregistrer est l’action principale, supprimer attend qu’une
/// portion déjà enregistrée soit choisie.
class SegmentEditorToolbar extends StatelessWidget {
  const SegmentEditorToolbar({
    super.key,
    required this.onCreate,
    required this.onSave,
    required this.onDelete,
  });

  final VoidCallback onCreate;
  final VoidCallback? onSave;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Row(
          children: [
            Expanded(
              child: _ToolbarAction(
                key: const Key('segment-toolbar-create'),
                icon: Icons.add,
                label: context.tr('New passage'),
                onPressed: onCreate,
              ),
            ),
            Expanded(
              child: _ToolbarAction(
                key: const Key('segment-toolbar-delete'),
                icon: Icons.delete_outline,
                label: context.tr('Delete'),
                onPressed: onDelete,
                foreground: theme.colorScheme.error,
              ),
            ),
            Expanded(
              child: _ToolbarAction(
                key: const Key('segment-toolbar-save'),
                icon: Icons.save_outlined,
                label: context.tr('Save'),
                onPressed: onSave,
                filled: true,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ToolbarAction extends StatelessWidget {
  const _ToolbarAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.foreground,
    this.filled = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final Color? foreground;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final style = ButtonStyle(
      visualDensity: VisualDensity.compact,
      foregroundColor: onPressed == null || foreground == null
          ? null
          : WidgetStatePropertyAll(foreground),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      ),
    );
    final child = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 22),
        const SizedBox(height: 2),
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
        ),
      ],
    );
    if (filled) {
      return FilledButton.tonal(
        onPressed: onPressed,
        style: style,
        child: child,
      );
    }
    return TextButton(onPressed: onPressed, style: style, child: child);
  }
}

const _newPassage = 'new';

const _plusIcon =
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
    '<path d="M11 5h2v6h6v2h-6v6h-2v-6H5v-2h6V5z"/></svg>';

/// Sélecteur des portions de l’épisode. « Nouvelle portion » est en tête.
class EpisodePassageSelect extends StatelessWidget {
  const EpisodePassageSelect({
    super.key,
    required this.passages,
    required this.creating,
    required this.selectedId,
    required this.onCreate,
    required this.onSelect,
  });

  final List<PodcastPassageRow> passages;
  final bool creating;
  final int? selectedId;
  final VoidCallback onCreate;
  final ValueChanged<SkipSegment> onSelect;

  @override
  Widget build(BuildContext context) {
    final known = passages.any((row) => row.segment.id == selectedId);
    final selected = creating
        ? _newPassage
        : known
        ? selectedId
        : null;
    return DropdownButtonFormField<Object>(
      key: ValueKey(selected ?? 'none'),
      initialValue: selected,
      isExpanded: true,
      decoration: InputDecoration(labelText: context.tr('Passages')),
      items: [
        DropdownMenuItem(
          value: _newPassage,
          child: _PassageOption(
            icon: SvgPicture.string(
              _plusIcon,
              key: const Key('episode-passage-plus'),
              width: 18,
              height: 18,
              colorFilter: ColorFilter.mode(
                Theme.of(context).colorScheme.onSurface,
                BlendMode.srcIn,
              ),
            ),
            label: context.tr('New passage'),
          ),
        ),
        for (final row in passages)
          DropdownMenuItem(
            value: row.segment.id,
            child: _PassageOption(
              icon: SkipKindMark(shownSkipKind(row.segment.kind)),
              label: _passageTitle(context, row),
              detail:
                  '${passageClock(row.segment.startMs)} – ${passageClock(row.segment.endMs)}',
            ),
          ),
      ],
      onChanged: (value) {
        if (value == null || value == _newPassage) {
          if (!creating) onCreate();
          return;
        }
        final id = value as int;
        if (!creating && id == selectedId) return;
        for (final row in passages) {
          if (row.segment.id == id) {
            onSelect(row.segment);
            return;
          }
        }
      },
    );
  }
}

class _PassageOption extends StatelessWidget {
  const _PassageOption({required this.icon, required this.label, this.detail});

  final Widget icon;
  final String label;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        icon,
        const SizedBox(width: 12),
        Flexible(
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        if (detail != null) ...[
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              detail!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

String _passageTitle(BuildContext context, PodcastPassageRow row) {
  final label = row.label?.trim() ?? '';
  if (label.isNotEmpty) return label;
  return context.tr(skipKindLabel(shownSkipKind(row.segment.kind)));
}
