import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
/// [SegmentEditorPage.create] pose un nouveau passage : les deux bornes
/// se placent sur l’onde, dans n’importe quel ordre. [positionMs], s’il
/// est donné, est déjà la première borne.
class SegmentEditorPage extends ConsumerStatefulWidget {
  const SegmentEditorPage({super.key, required int this.segmentId})
    : episodeId = null,
      positionMs = null,
      browsing = false;

  const SegmentEditorPage.create({
    super.key,
    required int this.episodeId,
    this.positionMs,
  }) : segmentId = null,
       browsing = false;

  /// Forme d’onde de [episodeId], sans poser de passage tant qu’on ne le demande pas.
  const SegmentEditorPage.browse({super.key, required int this.episodeId})
    : segmentId = null,
      positionMs = null,
      browsing = true;

  final int? segmentId;
  final int? episodeId;

  /// Première borne déjà posée, par exemple à la position de lecture.
  final int? positionMs;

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
  var _awaitingBounds = false;
  int? _firstMs;
  int? _activeId;

  bool get _creating => (widget.creating || _placing) && _activeId == null;
  var _start = 0;
  var _end = 0;
  var _originStart = 0;
  var _originEnd = 0;
  var _kind = SkipSegmentKind.ad;
  var _originKind = SkipSegmentKind.ad;
  var _originName = '';
  int? _activeTemplateId;
  var _frameGeneration = 0;
  var _selectGeneration = 0;
  var _saving = false;
  var _confirming = false;
  Future<void>? _listenChain;
  ({int id, int startMs, int endMs, SkipSegmentKind kind, String name})?
  _resume;

  bool get _edited =>
      !_creating &&
      _activeId != null &&
      (_start != _originStart ||
          _end != _originEnd ||
          _kind != _originKind ||
          _name.text.trim() != _originName);
  final _name = TextEditingController();
  final _playhead = ValueNotifier<int?>(null);

  /// Vrai dès que cet épisode a joué depuis l’ouverture de la page.
  var _playbackStarted = false;

  /// Curseur de lecture posé hors création et hors édition.
  int? _playCursorMs;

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
      if (player.playing) _playbackStarted = true;
    }
    final name = await _labelFor(target?.segment?.templateId);
    if (!mounted) return;
    setState(() {
      _target = target;
      _loaded = true;
      if (target == null) return;
      final segment = target.segment;
      if (segment != null) {
        _activeId = segment.id;
        _start = segment.startMs;
        _end = segment.endMs;
        _originStart = segment.startMs;
        _originEnd = segment.endMs;
        _kind = segment.kind;
        _originKind = segment.kind;
        _name.text = name;
        _originName = name;
        _activeTemplateId = segment.templateId;
      } else if (widget.creating) {
        _awaitingBounds = true;
        final position = widget.positionMs;
        if (position != null) {
          _firstMs = position.clamp(0, target.durationMs);
        }
      }
    });
  }

  void _setBounds({required bool start, required int ms}) {
    final target = _target!;
    final bounds = start
        ? clampBounds(ms, _end, durationMs: target.durationMs)
        : clampBounds(_start, ms, durationMs: target.durationMs);
    var nextStart = bounds.startMs;
    var nextEnd = bounds.endMs;
    final rows =
        ref.read(activeSkipSegmentsProvider(target.entry.episode.id)).value ??
        const <SkipSegment>[];
    for (final row in rows) {
      if (row.id == _activeId || row.endMs <= row.startMs) continue;
      if (nextEnd <= row.startMs || nextStart >= row.endMs) continue;
      if (start) {
        nextStart = math.max(nextStart, row.endMs);
      } else {
        nextEnd = math.min(nextEnd, row.startMs);
      }
    }
    final clamped = clampBounds(
      nextStart,
      nextEnd,
      durationMs: target.durationMs,
    );
    setState(() {
      _start = clamped.startMs;
      _end = clamped.endMs;
    });
  }

  void _step({required bool start, required int delta}) {
    _setBounds(start: start, ms: (start ? _start : _end) + delta);
  }

  Future<void> _listen(int fromMs, int toMs) {
    final previous = _listenChain;
    final done = Completer<void>();
    _listenChain = done.future;
    return () async {
      if (previous != null) await previous;
      try {
        await _listenNow(fromMs, toMs);
      } finally {
        done.complete();
      }
    }();
  }

  Future<void> _listenNow(int fromMs, int toMs) async {
    final target = _target;
    if (target == null || !mounted) return;
    final path = target.entry.episode.downloadPath?.trim() ?? '';
    if (path.isEmpty) {
      showMessage(
        context,
        context.tr('Download the episode to preview this passage.'),
      );
      return;
    }
    final rows = await ref
        .read(databaseProvider)
        .listActiveSkipSegments(target.entry.episode.id);
    if (!mounted) return;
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

  Future<bool> _confirmDiscard() async {
    if (_confirming) return false;
    _confirming = true;
    try {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(context.tr('Discard unsaved changes?')),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(context.tr('Cancel')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(context.tr('Discard')),
            ),
          ],
        ),
      );
      return ok == true;
    } finally {
      _confirming = false;
    }
  }

  bool get _dirty => _creating || _edited;

  void _beginPlacement() {
    unawaited(_beginPlacementNow());
  }

  Future<void> _beginPlacementNow() async {
    if (_target == null || _saving) return;
    if (_edited) {
      final ok = await _confirmDiscard();
      if (!ok || !mounted) return;
    }
    final id = _activeId;
    _selectGeneration++;
    setState(() {
      _resume = id == null
          ? null
          : (
              id: id,
              startMs: _originStart,
              endMs: _originEnd,
              kind: _originKind,
              name: _originName,
            );
      _placing = true;
      _awaitingBounds = true;
      _firstMs = null;
      _activeId = null;
      _kind = SkipSegmentKind.ad;
      _start = 0;
      _end = 0;
      _name.clear();
      _activeTemplateId = null;
    });
  }

  void _cancel() {
    _selectGeneration++;
    if (_creating) {
      if (widget.creating && !widget.browsing) {
        Navigator.of(context).pop();
        return;
      }
      final resume = _resume;
      setState(() {
        _placing = false;
        _awaitingBounds = false;
        _firstMs = null;
        _resume = null;
        if (resume == null) {
          _activeId = null;
          _start = 0;
          _end = 0;
          _name.clear();
          _activeTemplateId = null;
          return;
        }
        _activeId = resume.id;
        _start = resume.startMs;
        _end = resume.endMs;
        _originStart = resume.startMs;
        _originEnd = resume.endMs;
        _kind = resume.kind;
        _originKind = resume.kind;
        _name.text = resume.name;
        _originName = resume.name;
        _frameGeneration++;
        unawaited(_restoreTemplate(resume.id));
      });
      return;
    }
    setState(() {
      _start = _originStart;
      _end = _originEnd;
      _kind = _originKind;
      _name.text = _originName;
      _frameGeneration++;
    });
  }

  void _placeBound(int ms) {
    final target = _target;
    if (target == null || !_awaitingBounds) return;
    final point = ms.clamp(0, target.durationMs);
    final first = _firstMs;
    setState(() {
      if (first == null) {
        _firstMs = point;
        return;
      }
      final bounds = boundsFromPlacedPoints(
        first,
        point,
        durationMs: target.durationMs,
      );
      _start = bounds.startMs;
      _end = bounds.endMs;
      _firstMs = null;
      _awaitingBounds = false;
    });
  }

  Future<void> _restoreTemplate(int id) async {
    final segment = await ref.read(databaseProvider).skipSegmentById(id);
    if (!mounted || _activeId != id) return;
    setState(() => _activeTemplateId = segment?.templateId);
  }

  void _select(SkipSegment segment) {
    unawaited(_selectSegment(segment));
  }

  Future<void> _selectSegment(SkipSegment segment) async {
    if (_saving) return;
    if (segment.id == _activeId && !_creating) return;
    if (_dirty) {
      final ok = await _confirmDiscard();
      if (!ok || !mounted) return;
    }
    final generation = ++_selectGeneration;
    setState(() {
      _placing = false;
      _awaitingBounds = false;
      _firstMs = null;
      _activeId = segment.id;
      _kind = segment.kind;
      _originKind = segment.kind;
      _start = segment.startMs;
      _end = segment.endMs;
      _originStart = segment.startMs;
      _originEnd = segment.endMs;
      _name.text = '';
      _originName = '';
      _activeTemplateId = segment.templateId;
      _resume = null;
    });
    final name = await _labelFor(segment.templateId);
    if (!mounted || generation != _selectGeneration) return;
    if (_name.text.trim() != _originName) return;
    setState(() {
      _name.text = name;
      _originName = name;
    });
  }

  Future<String> _labelFor(int? templateId) async {
    if (templateId == null) return '';
    final template = await ref
        .read(databaseProvider)
        .segmentTemplateById(templateId);
    return template?.label?.trim() ?? '';
  }

  void _placePlayCursor(int ms) {
    final target = _target;
    if (target == null) return;
    setState(() => _playCursorMs = ms.clamp(0, target.durationMs));
  }

  Future<void> _listenAround(int cutMs) {
    final target = _target;
    if (target == null || !mounted) return Future.value();
    return _listen(
      (cutMs - cutPreviewMs).clamp(0, target.durationMs),
      (cutMs + cutPreviewMs).clamp(0, target.durationMs),
    );
  }

  Future<void> _searchPassage({
    required int podcastId,
    required Set<int> templateIds,
  }) async {
    await ref
        .read(audioAnalysisProvider.notifier)
        .analyzeDownloaded(podcastId, spreadTemplateIds: templateIds);
  }

  Future<SkipSegment?> _segmentNow(int id) async {
    final open = _openSegment(id);
    if (open != null) return open;
    return ref.read(databaseProvider).skipSegmentById(id);
  }

  Future<void> _adoptSaved(int id, {required String typedName}) async {
    final database = ref.read(databaseProvider);
    final stored = await database.skipSegmentById(id);
    if (stored == null || !mounted) return;
    final name = await _labelFor(stored.templateId);
    if (!mounted) return;
    final dropped = stored.templateId == null && typedName.trim().isNotEmpty;
    setState(() {
      _placing = false;
      _awaitingBounds = false;
      _firstMs = null;
      _resume = null;
      _activeId = stored.id;
      _start = stored.startMs;
      _end = stored.endMs;
      _originStart = stored.startMs;
      _originEnd = stored.endMs;
      _kind = stored.kind;
      _originKind = stored.kind;
      _name.text = name;
      _originName = name;
      _activeTemplateId = stored.templateId;
    });
    if (dropped && mounted) {
      showMessage(
        context,
        context.tr('This ad between stings has no shared name.'),
      );
    }
  }

  Future<bool> _save({
    required int startMs,
    required int endMs,
    required SkipSegmentKind kind,
    required String name,
    required bool creating,
    required int? activeId,
  }) async {
    final database = ref.read(databaseProvider);
    final target = _target!;
    if (creating) {
      final created = await createManualSegment(
        database,
        episodeId: target.entry.episode.id,
        startMs: startMs,
        endMs: endMs,
        kind: kind,
        label: name,
      );
      if (created.segmentId == null) {
        if (mounted) {
          showMessage(
            context,
            created.overlap == null
                ? context.tr('This episode is no longer available.')
                : context.tr(
                    'This passage overlaps one placed by hand. Adjust that one '
                    'instead.',
                  ),
          );
        }
        return false;
      }
      final stored = await database.skipSegmentById(created.segmentId!);
      final templateId = stored?.templateId;
      if (widget.browsing && mounted) {
        await _adoptSaved(created.segmentId!, typedName: name);
      } else if (templateId == null && name.trim().isNotEmpty && mounted) {
        showMessage(
          context,
          context.tr('This ad between stings has no shared name.'),
        );
      }
      unawaited(
        _searchPassage(
          podcastId: target.entry.episode.podcastId,
          templateIds: sharesAcrossPodcasts(kind) && templateId != null
              ? {templateId}
              : const {},
        ),
      );
    } else {
      final id = activeId ?? widget.segmentId!;
      final segment = await _segmentNow(id);
      if (segment == null) return false;
      final boundsChanged =
          startMs != segment.startMs || endMs != segment.endMs;
      final kindChanged = kind != segment.kind;
      if (!boundsChanged && !kindChanged) {
        final templateId = segment.templateId;
        if (templateId != null) {
          await database.setTemplateLabel(templateId, name);
        }
      } else {
        final saved = await saveSegmentBounds(
          database,
          segmentId: id,
          startMs: startMs,
          endMs: endMs,
          kind: kind,
        );
        if (saved.overlap != null) {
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
        final templateId = saved.templateId;
        if (kindChanged && templateId != null) {
          await database.setTemplateKind(templateId, kind);
        }
        if (templateId != null) {
          await database.setTemplateLabel(templateId, name);
        }
        unawaited(
          _searchPassage(
            podcastId: target.entry.episode.podcastId,
            templateIds: sharesAcrossPodcasts(kind) && templateId != null
                ? {templateId}
                : const {},
          ),
        );
      }
      if (widget.browsing && mounted) {
        await _adoptSaved(id, typedName: name);
      }
    }
    unawaited(ref.read(playerProvider.notifier).reloadSkipSegments());
    return true;
  }

  Future<void> _commit() async {
    if (_saving) return;
    setState(() => _saving = true);
    final startMs = _start;
    final endMs = _end;
    final kind = _kind;
    final name = _name.text;
    final creating = _creating;
    final activeId = _activeId;
    try {
      final saved = await _save(
        startMs: startMs,
        endMs: endMs,
        kind: kind,
        name: name,
        creating: creating,
        activeId: activeId,
      );
      if (!saved || !mounted) return;
      if (!widget.browsing) {
        Navigator.of(context).pop(true);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete() async {
    if (_saving) return;
    final id = _activeId ?? widget.segmentId;
    if (id == null) return;
    final created = await ref.read(databaseProvider).isCreatedSegment(id);
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          context.tr(
            created
                ? 'Delete this passage and the ones found from it?'
                : 'Delete this occurrence only?',
          ),
        ),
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
    setState(() => _saving = true);
    try {
      await deleteManualSegment(ref.read(databaseProvider), id);
      unawaited(ref.read(playerProvider.notifier).reloadSkipSegments());
      if (!mounted) return;
      if (widget.browsing) {
        setState(() {
          _activeId = null;
          _resume = null;
          _activeTemplateId = null;
        });
        return;
      }
      Navigator.of(context).pop(true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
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
        final thisEpisode = state.episodeId == target.entry.episode.id;
        _playhead.value = thisEpisode ? state.position.inMilliseconds : null;
        if (thisEpisode && state.playing && !_playbackStarted) {
          setState(() => _playbackStarted = true);
        }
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
    final playingThis =
        target != null &&
        ref.watch(
          playerProvider.select(
            (state) =>
                state.playing && state.episodeId == target.entry.episode.id,
          ),
        );
    final editing = _creating || _activeId != null;
    final shaping = editing && !_awaitingBounds;
    final browsingWave = !editing && !_awaitingBounds;
    final canName = _creating || _activeTemplateId != null;
    final theme = Theme.of(context);
    final episodeTitle = target?.entry.episode.title ?? '';
    return PopScope(
      canPop: !_dirty && !_saving,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || _saving) return;
        final navigator = Navigator.of(context);
        final leave = await _confirmDiscard();
        if (leave && mounted) navigator.pop();
      },
      child: Scaffold(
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
                    onCreate: _creating || _saving ? null : _beginPlacement,
                    onCancel: !_saving && (_creating || _edited)
                        ? _cancel
                        : null,
                    onSave: !_saving && ((_creating && shaping) || _edited)
                        ? _commit
                        : null,
                    onDelete: !_saving && _activeId != null && !_creating
                        ? _delete
                        : null,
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
                      selecting: shaping,
                      preview: _activeId != null,
                      cursorMs: browsingWave ? _playCursorMs : null,
                      onPlaceCursor: browsingWave ? _placePlayCursor : null,
                      placing: _awaitingBounds,
                      placedMs: _firstMs,
                      onPlace: _placeBound,
                      frameKey: _placing
                          ? 'new'
                          : '$_activeId:$_frameGeneration',
                      preserveView: _creating,
                      onBounds: (start, end) {
                        if (_saving || _confirming) return;
                        setState(() {
                          _start = start;
                          _end = end;
                        });
                      },
                      onListen: _listen,
                      playing: playingThis,
                      allowResume: _playbackStarted,
                      onStop: () => unawaited(
                        ref.read(playerProvider.notifier).stopPlayback(),
                      ),
                    ),
                  ),
                  EpisodePassageSelect(
                    passages: _episodePassages(
                      passages,
                      episodeId: target.entry.episode.id,
                      episodeTitle: target.entry.episode.title,
                      fallback: target.segment,
                    ),
                    creating: _creating,
                    selectedId: _activeId,
                    onSelect: _saving ? (_) {} : _select,
                  ),
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        if (editing) ...[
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
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                                ),
                          ),
                          if (_awaitingBounds) ...[
                            const SizedBox(height: 8),
                            Text(
                              context.tr(
                                _firstMs == null
                                    ? 'Tap the waveform to place one bound.'
                                    : 'Tap the waveform to place the other bound.',
                              ),
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                            ),
                            if (_firstMs != null)
                              Row(
                                children: [
                                  Text(
                                    passageClock(_firstMs!),
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelLarge,
                                  ),
                                  IconButton(
                                    key: const Key('placed-bound-listen'),
                                    tooltip: context.tr(
                                      'Listen around the cut',
                                    ),
                                    icon: const Icon(Icons.play_arrow),
                                    onPressed: () => _listenAround(_firstMs!),
                                  ),
                                ],
                              ),
                          ],
                          if (canName) ...[
                            const SizedBox(height: 8),
                            TextField(
                              key: const Key('segment-name'),
                              controller: _name,
                              textCapitalization: TextCapitalization.sentences,
                              decoration: InputDecoration(
                                labelText: context.tr('Name (optional)'),
                              ),
                              onChanged: (_) => setState(() {}),
                            ),
                          ],
                          if (shaping)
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
                                        : () => _setBounds(
                                            start: true,
                                            ms: playhead,
                                          ),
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
      ),
    );
  }
}

/// Portions de l’épisode en cours, du début à la fin.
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
/// Seules les actions utiles sont là : créer hors d’une création, annuler
/// pendant une création ou après un changement, supprimer une portion déjà
/// enregistrée, enregistrer quand il y a quelque chose à garder.
class SegmentEditorToolbar extends StatelessWidget {
  const SegmentEditorToolbar({
    super.key,
    required this.onCreate,
    required this.onCancel,
    required this.onSave,
    required this.onDelete,
  });

  final VoidCallback? onCreate;
  final VoidCallback? onCancel;
  final VoidCallback? onSave;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final actions = <Widget>[
      if (onCreate != null)
        Expanded(
          child: _ToolbarAction(
            key: const Key('segment-toolbar-create'),
            icon: Icons.add,
            label: context.tr('New passage'),
            onPressed: onCreate!,
          ),
        ),
      if (onCancel != null)
        Expanded(
          child: _ToolbarAction(
            key: const Key('segment-toolbar-cancel'),
            icon: Icons.undo,
            label: context.tr('Cancel'),
            onPressed: onCancel!,
          ),
        ),
      if (onDelete != null)
        Expanded(
          child: _ToolbarAction(
            key: const Key('segment-toolbar-delete'),
            icon: Icons.delete_outline,
            label: context.tr('Delete'),
            onPressed: onDelete!,
            foreground: theme.colorScheme.error,
          ),
        ),
      if (onSave != null)
        Expanded(
          child: _ToolbarAction(
            key: const Key('segment-toolbar-save'),
            icon: Icons.save_outlined,
            label: context.tr('Save'),
            onPressed: onSave!,
            filled: true,
          ),
        ),
    ];
    if (actions.isEmpty) return const SizedBox.shrink();
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Row(children: actions),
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
  final VoidCallback onPressed;
  final Color? foreground;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final style = ButtonStyle(
      visualDensity: VisualDensity.compact,
      foregroundColor: foreground == null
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

/// Bande des portions de l’épisode, du début à la fin, toujours visible.
class EpisodePassageSelect extends StatefulWidget {
  const EpisodePassageSelect({
    super.key,
    required this.passages,
    required this.creating,
    required this.selectedId,
    required this.onSelect,
  });

  final List<PodcastPassageRow> passages;
  final bool creating;
  final int? selectedId;
  final ValueChanged<SkipSegment> onSelect;

  @override
  State<EpisodePassageSelect> createState() => _EpisodePassageSelectState();
}

class _EpisodePassageSelectState extends State<EpisodePassageSelect> {
  final _anchors = <int, GlobalKey>{};

  @override
  void initState() {
    super.initState();
    _revealSelected();
  }

  @override
  void didUpdateWidget(EpisodePassageSelect oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.creating != oldWidget.creating ||
        widget.selectedId != oldWidget.selectedId) {
      _revealSelected();
    }
  }

  void _revealSelected() {
    final id = widget.creating ? null : widget.selectedId;
    if (id == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final target = _anchors[id]?.currentContext;
      if (target == null) return;
      Scrollable.ensureVisible(
        target,
        alignment: 0.5,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.passages.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            context.tr('No passages created yet'),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }
    final selected = widget.creating ? null : widget.selectedId;
    final ids = {for (final row in widget.passages) row.segment.id};
    _anchors.removeWhere((id, _) => !ids.contains(id));
    return SizedBox(
      height: 72,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Row(
          children: [
            for (var i = 0; i < widget.passages.length; i++) ...[
              if (i > 0) const SizedBox(width: 8),
              _PassageCard(
                row: widget.passages[i],
                selected: widget.passages[i].segment.id == selected,
                anchor: _anchors.putIfAbsent(
                  widget.passages[i].segment.id,
                  GlobalKey.new,
                ),
                onTap: () {
                  final segment = widget.passages[i].segment;
                  if (!widget.creating && segment.id == widget.selectedId) {
                    return;
                  }
                  widget.onSelect(segment);
                },
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PassageCard extends StatelessWidget {
  const _PassageCard({
    required this.row,
    required this.selected,
    required this.anchor,
    required this.onTap,
  });

  final PodcastPassageRow row;
  final bool selected;
  final GlobalKey anchor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = Color(skipKindArgb(row.segment.kind));
    final detail =
        '${passageClock(row.segment.startMs)} – ${passageClock(row.segment.endMs)}';
    return KeyedSubtree(
      key: anchor,
      child: Material(
        key: Key('episode-passage-${row.segment.id}'),
        color: selected
            ? color.withValues(alpha: 0.16)
            : theme.colorScheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: selected ? color : theme.colorScheme.outlineVariant,
            width: selected ? 2 : 1,
          ),
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 240),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SkipKindMark(shownSkipKind(row.segment.kind)),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _passageTitle(context, row),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          detail,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _passageTitle(BuildContext context, PodcastPassageRow row) {
  final label = row.label?.trim() ?? '';
  if (label.isNotEmpty) return label;
  return context.tr(skipKindLabel(shownSkipKind(row.segment.kind)));
}
