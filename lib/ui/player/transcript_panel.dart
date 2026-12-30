import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

import '../../core/cover_tone.dart';
import '../../core/format.dart';
import '../../data/app_database.dart';
import '../../data/asr_models.dart';
import '../../data/providers.dart';
import '../../data/transcript_feed.dart';
import '../../data/transcript_parser.dart';
import '../../data/transcript_vtt.dart';
import '../../l10n/l10n.dart';
import '../../player/player_controller.dart';
import '../router.dart';
import '../widgets/app_bottom_sheet.dart';
import '../widgets/messages.dart';
import 'player_panel.dart';

class TranscriptAction extends ConsumerWidget {
  const TranscriptAction({super.key, required this.episodeId});

  final int? episodeId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final open = ref.watch(playerPanelProvider) == PlayerPanel.transcript;
    return IconButton(
      tooltip: context.tr('Transcript'),
      isSelected: open,
      onPressed: episodeId == null
          ? null
          : () => ref.read(playerPanelProvider.notifier).toggleTranscript(),
      icon: const Icon(Icons.subject),
    );
  }
}

class PlayerTranscriptView extends ConsumerStatefulWidget {
  const PlayerTranscriptView({super.key, required this.episodeId});

  final int episodeId;

  @override
  ConsumerState<PlayerTranscriptView> createState() =>
      _PlayerTranscriptViewState();
}

class _PlayerTranscriptViewState extends ConsumerState<PlayerTranscriptView> {
  final _scroll = ScrollController();
  final _keys = <int, GlobalKey>{};
  var _following = true;
  var _startedFor = 0;
  var _userScroll = false;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final episodeId = widget.episodeId;
    final cues = ref.watch(transcriptCuesProvider(episodeId)).value ?? const [];
    final meta = ref.watch(transcriptMetaProvider(episodeId)).value;
    final entry = ref.watch(episodeProvider(episodeId)).value;
    final positionMs = ref.watch(
      playerProvider.select((state) => state.position.inMilliseconds),
    );
    final scheme = Theme.of(context).colorScheme;
    final stage = playerStageColor(scheme.brightness);

    if (_startedFor != episodeId) {
      _startedFor = episodeId;
      _following = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(_ensure(episodeId, positionMs));
      });
    } else {
      ref.read(localTranscriptionProvider).notePosition(episodeId, positionMs);
    }

    final parsed = [
      for (final cue in cues)
        TranscriptCue(
          startMs: cue.startMs,
          endMs: cue.endMs,
          text: cue.body,
          timed: cue.timed,
        ),
    ];
    final active = activeCueAt(parsed, positionMs);
    if (_following && active != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _reveal(active.startMs);
      });
    }

    return ColoredBox(
      color: stage,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
            child: Row(
              children: [
                IconButton(
                  tooltip: context.tr('Back to the episode'),
                  onPressed: () =>
                      ref.read(playerPanelProvider.notifier).close(),
                  icon: const Icon(Icons.expand_more),
                ),
                Expanded(
                  child: Text(
                    context.tr('Transcript'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                if (!_following)
                  TextButton(
                    onPressed: () {
                      setState(() => _following = true);
                      if (active != null) _reveal(active.startMs);
                    },
                    child: Text(context.tr('Resume following')),
                  ),
                if (cues.isNotEmpty)
                  IconButton(
                    tooltip: context.tr('Export .vtt'),
                    onPressed: () => _exportVtt(context, cues, entry),
                    icon: const Icon(Icons.ios_share),
                  ),
                if (cues.isNotEmpty)
                  IconButton(
                    tooltip: context.tr('Delete transcript'),
                    onPressed: () async {
                      final database = ref.read(databaseProvider);
                      final episode = await database.episodeById(episodeId);
                      await database.deleteEpisodeTranscript(episodeId);
                      await deleteEpisodeVtt(
                        episodeId: episodeId,
                        downloadPath: episode?.downloadPath,
                      );
                    },
                    icon: const Icon(Icons.delete_outline),
                  ),
              ],
            ),
          ),
          if (meta?.status == 'generating')
            LinearProgressIndicator(
              value: (meta!.progressPermille / 1000).clamp(0, 1),
            ),
          Expanded(
            child: NotificationListener<ScrollNotification>(
              onNotification: (notification) {
                if (notification is ScrollStartNotification &&
                    notification.dragDetails != null) {
                  _userScroll = true;
                }
                if (_userScroll &&
                    notification is ScrollUpdateNotification &&
                    _following) {
                  setState(() => _following = false);
                }
                if (notification is ScrollEndNotification) {
                  _userScroll = false;
                }
                return false;
              },
              child: _body(
                context,
                cues: cues,
                meta: meta,
                entry: entry,
                activeStartMs: active?.startMs,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _body(
    BuildContext context, {
    required List<EpisodeTranscriptCue> cues,
    required EpisodeTranscript? meta,
    required EpisodeEntry? entry,
    required int? activeStartMs,
  }) {
    if (cues.isNotEmpty) {
      return ListView.builder(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        itemCount: cues.length,
        itemBuilder: (context, index) {
          final cue = cues[index];
          final active = cue.timed && cue.startMs == activeStartMs;
          final key = _keys.putIfAbsent(cue.startMs, GlobalKey.new);
          return KeyedSubtree(
            key: key,
            child: InkWell(
              onTap: cue.timed
                  ? () => ref
                        .read(playerProvider.notifier)
                        .seek(Duration(milliseconds: cue.startMs))
                  : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (cue.timed)
                      Text(
                        formatClock(Duration(milliseconds: cue.startMs)),
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    Text(
                      cue.body,
                      style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                        fontWeight: active ? FontWeight.w700 : FontWeight.w400,
                        color: active
                            ? Theme.of(context).colorScheme.primary
                            : null,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
    }

    final status = meta?.status;
    final language = entry?.podcast.language;
    final feedRefs = decodeFeedTranscripts(entry?.episode.transcriptsJson);
    String message;
    Widget? action;
    if (status == 'unsupported' ||
        (feedRefs.isEmpty &&
            language != null &&
            language.trim().isNotEmpty &&
            !localTranscriptionSupportsLanguage(language))) {
      message = context.tr('Language not supported for local transcription');
    } else if (status == 'need-download' ||
        ((entry?.episode.downloadPath ?? '').isEmpty && feedRefs.isEmpty)) {
      message = context.tr('This episode is not downloaded.');
    } else if (status == 'need-model') {
      message = context.tr('Download a transcription model');
      action = FilledButton(
        onPressed: () => context.push(AppRoutes.transcriptionSettings),
        child: Text(context.tr('Open transcription settings')),
      );
    } else if (status == 'generating') {
      final percent = ((meta?.progressPermille ?? 0) / 10).round();
      message = context.tr('Generating transcript…');
      action = Text(context.tr('{percent} %', {'percent': '$percent'}));
    } else if (status == 'error' ||
        (feedRefs.isNotEmpty &&
            (entry?.episode.transcriptFetched ?? false) &&
            cues.isEmpty)) {
      message = context.tr('Could not load the transcript.');
    } else if (feedRefs.isEmpty &&
        (entry?.episode.transcriptFetched ?? false)) {
      message = context.tr('No transcript for this episode.');
      action = FilledButton(
        onPressed: () => context.push(AppRoutes.transcriptionSettings),
        child: Text(context.tr('Open transcription settings')),
      );
    } else {
      message = context.tr('Generating transcript…');
    }

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(message, textAlign: TextAlign.center),
            if (action != null) ...[const SizedBox(height: 16), action],
          ],
        ),
      ),
    );
  }

  Future<void> _exportVtt(
    BuildContext context,
    List<EpisodeTranscriptCue> cues,
    EpisodeEntry? entry,
  ) async {
    final body = writeVtt([
      for (final cue in cues)
        TranscriptCue(
          startMs: cue.startMs,
          endMs: cue.endMs,
          text: cue.body,
          timed: cue.timed,
        ),
    ]);
    final audioName =
        entry?.episode.downloadPath ?? entry?.episode.title ?? 'transcript';
    final fileName = vttFileName(
      audioName.startsWith('content://')
          ? '${entry?.episode.title ?? 'transcript'}.mp3'
          : audioName,
    );
    final choice = await showAppModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.share),
              title: Text(context.tr('Share')),
              onTap: () => Navigator.pop(context, 'share'),
            ),
            ListTile(
              leading: const Icon(Icons.save_alt),
              title: Text(context.tr('Save')),
              onTap: () => Navigator.pop(context, 'save'),
            ),
          ],
        ),
      ),
    );
    if (choice == null || !context.mounted) return;
    try {
      if (choice == 'save') {
        await FilePicker.saveFile(
          dialogTitle: context.tr('Export .vtt'),
          fileName: fileName,
          bytes: Uint8List.fromList(utf8.encode(body)),
          mimeType: 'text/vtt',
        );
        return;
      }
      final file = File(p.join(Directory.systemTemp.path, fileName));
      await file.writeAsString(body, encoding: utf8, flush: true);
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path, mimeType: 'text/vtt', name: fileName)],
          title: fileName,
        ),
      );
    } catch (_) {
      if (context.mounted) {
        showMessage(context, context.tr('Could not export the transcript.'));
      }
    }
  }

  Future<void> _ensure(int episodeId, int positionMs) async {
    final feed = ref.read(feedServiceProvider);
    await feed.ensureFeedTranscript(episodeId);
    if (!mounted) return;
    final episode = await ref.read(databaseProvider).episodeById(episodeId);
    if (episode == null) return;
    if (decodeFeedTranscripts(episode.transcriptsJson).isNotEmpty) return;
    await ref
        .read(localTranscriptionProvider)
        .ensure(episodeId: episodeId, positionMs: positionMs);
  }

  void _reveal(int startMs) {
    final key = _keys[startMs];
    final context = key?.currentContext;
    if (context == null) return;
    Scrollable.ensureVisible(
      context,
      alignment: 0.3,
      duration: const Duration(milliseconds: 180),
    );
  }
}
