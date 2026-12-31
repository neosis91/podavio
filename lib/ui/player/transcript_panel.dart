import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/cover_tone.dart';
import '../../core/format.dart';
import '../../data/app_database.dart';
import '../../data/asr_models.dart';
import '../../data/feed_service.dart';
import '../../data/providers.dart';
import '../../data/transcript_feed.dart';
import '../../data/transcript_ranges.dart';
import '../../data/transcript_inline_parts.dart';
import '../../data/transcript_parser.dart';
import '../../data/transcript_sync.dart';
import '../../data/transcript_vtt.dart';
import '../../l10n/l10n.dart';
import '../../player/player_controller.dart';
import '../../settings/settings_controller.dart';
import '../router.dart';
import '../widgets/brand.dart';
import '../widgets/cover.dart';
import 'player_panel.dart';
import 'transcript_inline_fit.dart';
import 'transcript_lines.dart';
import 'transcript_offset.dart';

const transcriptFullscreenEnter = Duration(milliseconds: 300);
const transcriptFullscreenExit = Duration(milliseconds: 220);

List<TranscriptCue> transcriptCuesOf(List<EpisodeTranscriptCue> cues) {
  return [
    for (final cue in cues)
      TranscriptCue(
        startMs: cue.startMs,
        endMs: cue.endMs,
        text: cue.body,
        timed: cue.timed,
      ),
  ];
}

/// Ligne en cours, sous le titre du grand lecteur.
class TranscriptInlineLine extends ConsumerWidget {
  const TranscriptInlineLine({super.key, required this.episodeId});

  final int episodeId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cues = transcriptCuesOf(
      ref.watch(transcriptCuesProvider(episodeId)).value ?? const [],
    );
    final offset = ref.watch(transcriptOffsetProvider(episodeId));
    final synced = transcriptIsSynced(cues);
    return TranscriptPlayhead(
      builder: (context, positionMs) {
        final heardMs = transcriptHeardMs(positionMs, offset);
        final index = synced ? transcriptActiveIndex(cues, heardMs) : -1;
        final cue = index < 0 ? null : cues[index];
        return TranscriptInlineBanner(
          text: cue?.text ?? '',
          startMs: cue?.startMs ?? 0,
          endMs: cue?.endMs ?? 0,
          heardMs: heardMs,
          onTap: () =>
              ref.read(playerPanelProvider.notifier).toggleTranscript(),
        );
      },
    );
  }
}

/// Zone de hauteur fixe : le texte entier reste visible, sans ellipse.
class TranscriptInlineBanner extends StatelessWidget {
  const TranscriptInlineBanner({
    super.key,
    required this.text,
    required this.startMs,
    required this.endMs,
    required this.heardMs,
    this.onTap,
  });

  final String text;
  final int startMs;
  final int endMs;
  final int heardMs;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final style = transcriptInlineTextStyle(context);
    final scaler = MediaQuery.textScalerOf(context);
    final height = transcriptInlineBoxHeight(style, scaler);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: SizedBox(
        key: const ValueKey('transcript-inline-box'),
        height: height,
        width: double.infinity,
        child: ClipRect(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final fit = fitTranscriptInline(
                text: text,
                style: style,
                maxWidth: constraints.maxWidth,
                maxHeight: height,
                textScaler: scaler,
                startMs: startMs,
                endMs: endMs,
              );
              final part = fit.parts.isEmpty
                  ? TranscriptInlinePart(
                      text: text,
                      startMs: startMs,
                      endMs: endMs,
                    )
                  : transcriptInlinePartAt(fit.parts, heardMs);
              return Semantics(
                button: true,
                label: text,
                excludeSemantics: true,
                child: InkWell(
                  key: const ValueKey('transcript-inline'),
                  onTap: onTap,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 300),
                      child: Text(
                        part.text,
                        key: ValueKey('${part.startMs}:${part.text}'),
                        softWrap: true,
                        style: style.copyWith(fontSize: fit.fontSize),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Style de la ligne parlée sous le titre. La taille suit l’échelle du système.
TextStyle transcriptInlineTextStyle(BuildContext context) {
  final base =
      Theme.of(context).textTheme.titleLarge ??
      const TextStyle(fontSize: transcriptInlineBaseFontSize);
  return base.copyWith(
    fontSize: transcriptInlineBaseFontSize,
    fontWeight: FontWeight.w500,
    height: 1.25,
    color: Theme.of(context).colorScheme.onSurface,
  );
}

/// Sept lignes du style actif, plus l’en-tête, selon l’échelle du texte.
double transcriptPreviewCardHeight(BuildContext context) {
  final style =
      Theme.of(context).textTheme.headlineSmall ??
      const TextStyle(fontSize: 24, height: 1.35);
  final scaler = MediaQuery.textScalerOf(context);
  final painter = TextPainter(
    text: TextSpan(text: 'Ag', style: style.copyWith(height: 1.35)),
    textDirection: TextDirection.ltr,
    textScaler: scaler,
    maxLines: 1,
  )..layout();
  final row = painter.height + 20;
  final header = scaler.scale(60);
  return header + row * 7 + 24;
}

/// Carte de transcription sous le lecteur, avant la page plein écran.
class TranscriptPreviewCard extends ConsumerStatefulWidget {
  const TranscriptPreviewCard({super.key, required this.episodeId});

  final int episodeId;

  @override
  ConsumerState<TranscriptPreviewCard> createState() =>
      _TranscriptPreviewCardState();
}

class _TranscriptPreviewCardState extends ConsumerState<TranscriptPreviewCard> {
  final _lines = GlobalKey<TranscriptLinesState>();
  var _following = true;
  var _showOffset = false;
  var _startedFor = 0;

  @override
  Widget build(BuildContext context) {
    final episodeId = widget.episodeId;
    final cues = ref.watch(transcriptCuesProvider(episodeId)).value ?? const [];
    final meta = ref.watch(transcriptMetaProvider(episodeId)).value;
    final entry = ref.watch(episodeProvider(episodeId)).value;
    final parsed = transcriptCuesOf(cues);
    final synced = transcriptIsSynced(parsed);
    final offset = ref.watch(transcriptOffsetProvider(episodeId));
    final eco = ref.watch(
      settingsProvider.select((settings) => settings.ecoMode),
    );
    final scheme = Theme.of(context).colorScheme;

    if (_startedFor != episodeId) {
      _startedFor = episodeId;
      _following = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(loadEpisodeTranscript(ref, episodeId));
      });
    }

    return Material(
      key: const ValueKey('transcript-card'),
      color: scheme.surface.withValues(alpha: 0.28),
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        height: transcriptPreviewCardHeight(context),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      context.tr('Transcript'),
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                  ),
                  if (!_following && parsed.isNotEmpty)
                    TranscriptResumeButton(
                      onPressed: () {
                        setState(() => _following = true);
                        _lines.currentState?.centerActive();
                      },
                    ),
                  if (synced)
                    IconButton(
                      tooltip: context.tr('Transcript offset'),
                      onPressed: () =>
                          setState(() => _showOffset = !_showOffset),
                      icon: const Icon(Icons.av_timer, size: 20),
                    ),
                  if (meta?.status == 'stopping')
                    TextButton(
                      onPressed: null,
                      child: Text(context.tr('Stopping…')),
                    )
                  else if (meta?.status == 'generating')
                    TextButton(
                      onPressed: () =>
                          ref.read(localTranscriptionProvider).cancel(),
                      child: Text(context.tr('Cancel transcription')),
                    )
                  else if (parsed.isNotEmpty &&
                      meta?.source == 'local' &&
                      meta?.status != 'ready')
                    TextButton(
                      key: const ValueKey('generate-transcript'),
                      onPressed: () {
                        final positionMs = ref
                            .read(playerProvider)
                            .position
                            .inMilliseconds;
                        unawaited(
                          ref
                              .read(localTranscriptionProvider)
                              .ensure(
                                episodeId: episodeId,
                                positionMs: positionMs,
                              ),
                        );
                      },
                      child: Text(context.tr('Resume transcription')),
                    ),
                  TextButton(
                    key: const ValueKey('transcript-show'),
                    onPressed: () => ref
                        .read(playerPanelProvider.notifier)
                        .toggleTranscript(),
                    child: Text(context.tr('Show')),
                  ),
                ],
              ),
            ),
            TranscriptModelNote(
              language: entry?.podcast.language,
              usedModelId: meta?.modelId,
              local: decodeFeedTranscripts(entry?.episode.transcriptsJson)
                  .isEmpty,
            ),
            if (_showOffset && synced)
              Align(
                alignment: Alignment.centerRight,
                child: Padding(
                  padding: const EdgeInsets.only(right: 8, bottom: 4),
                  child: TranscriptOffsetBar(episodeId: episodeId),
                ),
              ),
            TranscriptProgressNote(episodeId: episodeId, meta: meta),
            if (meta?.status == 'generating' || meta?.status == 'stopping')
              LinearProgressIndicator(
                value: (meta!.progressPermille / 1000).clamp(0, 1),
              ),
            Expanded(
              child: parsed.isEmpty
                  ? TranscriptStatusBody(
                      episodeId: episodeId,
                      meta: meta,
                      entry: entry,
                    )
                  : TranscriptPlayhead(
                      builder: (context, positionMs) {
                        ref
                            .read(localTranscriptionProvider)
                            .notePosition(episodeId, positionMs);
                        return TranscriptLines(
                          key: _lines,
                          cues: parsed,
                          heardMs: transcriptHeardMs(positionMs, offset),
                          following: _following,
                          onFollowingChanged: (following) {
                            if (_following == following) return;
                            setState(() => _following = following);
                          },
                          onSeek: (startMs) => ref
                              .read(playerProvider.notifier)
                              .seek(Duration(milliseconds: startMs)),
                          showTimes: false,
                          preview: true,
                          animate: !eco,
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class TranscriptOffsetBar extends ConsumerWidget {
  const TranscriptOffsetBar({super.key, required this.episodeId});

  final int episodeId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final offset = ref.watch(transcriptOffsetProvider(episodeId));
    final notifier = ref.read(transcriptOffsetProvider(episodeId).notifier);
    final signed = signedTranscriptOffset(offset);
    return Material(
      color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.7),
      borderRadius: BorderRadius.circular(20),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            key: const ValueKey('transcript-offset-minus'),
            tooltip: context.tr('Earlier'),
            visualDensity: VisualDensity.compact,
            onPressed: () => notifier.nudge(-1),
            icon: const Icon(Icons.remove, size: 18),
          ),
          Text(
            context.tr('{offset} ms', {'offset': signed}),
            style: Theme.of(context).textTheme.labelMedium,
          ),
          IconButton(
            key: const ValueKey('transcript-offset-plus'),
            tooltip: context.tr('Later'),
            visualDensity: VisualDensity.compact,
            onPressed: () => notifier.nudge(1),
            icon: const Icon(Icons.add, size: 18),
          ),
          if (offset != 0)
            IconButton(
              key: const ValueKey('transcript-offset-reset'),
              tooltip: context.tr('Reset transcript offset'),
              visualDensity: VisualDensity.compact,
              onPressed: () => notifier.setMs(0),
              icon: const Icon(Icons.restart_alt, size: 18),
            ),
        ],
      ),
    );
  }
}

/// Page plein écran, au-dessus du lecteur.
class TranscriptFullscreenHost extends ConsumerStatefulWidget {
  const TranscriptFullscreenHost({super.key, required this.episodeId});

  final int episodeId;

  @override
  ConsumerState<TranscriptFullscreenHost> createState() =>
      _TranscriptFullscreenHostState();
}

class _TranscriptFullscreenHostState
    extends ConsumerState<TranscriptFullscreenHost>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animation;
  var _visible = false;

  @override
  void initState() {
    super.initState();
    _animation = AnimationController(
      vsync: this,
      duration: transcriptFullscreenEnter,
      reverseDuration: transcriptFullscreenExit,
    );
    _animation.addStatusListener((status) {
      if (status == AnimationStatus.dismissed && mounted) {
        setState(() => _visible = false);
      }
    });
  }

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  void _syncOpen(bool open) {
    if (open) {
      if (!_visible) setState(() => _visible = true);
      _animation.forward();
    } else if (_visible) {
      _animation.reverse();
    }
  }

  @override
  Widget build(BuildContext context) {
    final open =
        ref.watch(playerPanelProvider) == PlayerPanel.transcript &&
        !ref.watch(playerProvider.select((state) => state.carMode));
    ref.listen(playerPanelProvider, (previous, next) {
      final carMode = ref.read(playerProvider).carMode;
      _syncOpen(next == PlayerPanel.transcript && !carMode);
    });
    if (open != _visible || (!open && _animation.isAnimating)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final stillOpen =
            ref.read(playerPanelProvider) == PlayerPanel.transcript &&
            !ref.read(playerProvider).carMode;
        if (stillOpen != _visible) _syncOpen(stillOpen);
      });
    }
    if (!_visible) return const SizedBox.shrink();

    final curved = CurvedAnimation(
      parent: _animation,
      curve: Curves.easeOut,
      reverseCurve: Curves.easeIn,
    );
    return FadeTransition(
      opacity: curved,
      child: ScaleTransition(
        scale: Tween<double>(begin: 0.96, end: 1).animate(curved),
        child: TranscriptFullscreenPage(episodeId: widget.episodeId),
      ),
    );
  }
}

class TranscriptFullscreenPage extends ConsumerStatefulWidget {
  const TranscriptFullscreenPage({super.key, required this.episodeId});

  final int episodeId;

  @override
  ConsumerState<TranscriptFullscreenPage> createState() =>
      _TranscriptFullscreenPageState();
}

class _TranscriptFullscreenPageState
    extends ConsumerState<TranscriptFullscreenPage> {
  final _lines = GlobalKey<TranscriptLinesState>();
  var _following = true;
  var _showOffset = false;
  var _showControls = true;
  Timer? _hide;

  @override
  void initState() {
    super.initState();
    _armHide();
  }

  @override
  void dispose() {
    _hide?.cancel();
    super.dispose();
  }

  void _armHide() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _showControls = false);
    });
  }

  void _revealControls() {
    setState(() => _showControls = true);
    _armHide();
  }

  @override
  Widget build(BuildContext context) {
    final episodeId = widget.episodeId;
    final cues = ref.watch(transcriptCuesProvider(episodeId)).value ?? const [];
    final meta = ref.watch(transcriptMetaProvider(episodeId)).value;
    final entry = ref.watch(episodeProvider(episodeId)).value;
    final parsed = transcriptCuesOf(cues);
    final synced = transcriptIsSynced(parsed);
    final offset = ref.watch(transcriptOffsetProvider(episodeId));
    final settings = ref.watch(settingsProvider);
    final flat =
        settings.ecoMode || settings.pureBlack || !settings.tintFromCover;
    final fill = flat ? null : PlayerGeneratedFill.maybeOf(context);
    final brightness = Theme.of(context).brightness;
    final background = fill == null
        ? BoxDecoration(color: playerStageColor(brightness))
        : BoxDecoration(
            gradient: coverPlayerGradient(fill, brightness: brightness),
          );
    final theme = fill == null
        ? Theme.of(context)
        : playbackTheme(fill, brightness: brightness);
    final title = ref.watch(playerProvider.select((state) => state.title));
    final podcastTitle = ref.watch(
      playerProvider.select((state) => state.podcastTitle),
    );
    final imageUrl = ref.watch(
      playerProvider.select((state) => state.imageUrl),
    );
    final imagePath = ref.watch(
      playerProvider.select((state) => state.imagePath),
    );
    final playing = ref.watch(playerProvider.select((state) => state.playing));
    final position = ref.watch(
      playerProvider.select((state) => state.position),
    );
    final duration = ref.watch(
      playerProvider.select((state) => state.duration),
    );
    final podcast = entry?.podcast;

    return Theme(
      data: theme,
      child: DecoratedBox(
        decoration: background,
        child: Material(
          color: Colors.transparent,
          child: SafeArea(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: _revealControls,
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: context.tr('Back to the episode'),
                          onPressed: () =>
                              ref.read(playerPanelProvider.notifier).close(),
                          icon: const Icon(Icons.expand_more),
                        ),
                        PodcastCover(
                          url: imageUrl,
                          localPath: imagePath,
                          label: title,
                          colorKey: podcastTitle,
                          httpHeaders: podcastAuthHeaders(
                            username: podcast?.authUsername,
                            password: podcast?.authPassword,
                          ),
                          size: 40,
                          radius: 8,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall,
                              ),
                              Text(
                                podcastTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall,
                              ),
                              TranscriptModelNote(
                                language: entry?.podcast.language,
                                usedModelId: meta?.modelId,
                                local: decodeFeedTranscripts(
                                  entry?.episode.transcriptsJson,
                                ).isEmpty,
                              ),
                            ],
                          ),
                        ),
                        if (!_following && parsed.isNotEmpty)
                          TranscriptResumeButton(
                            onPressed: () {
                              setState(() => _following = true);
                              _lines.currentState?.centerActive();
                            },
                          ),
                        if (synced)
                          IconButton(
                            tooltip: context.tr('Transcript offset'),
                            onPressed: () {
                              _revealControls();
                              setState(() => _showOffset = !_showOffset);
                            },
                            icon: const Icon(Icons.av_timer),
                          ),
                        if (cues.isNotEmpty)
                          IconButton(
                            tooltip: context.tr('Delete transcript'),
                            onPressed: () =>
                                deleteEpisodeTranscript(ref, episodeId),
                            icon: const Icon(Icons.delete_outline),
                          ),
                      ],
                    ),
                  ),
                  if (_showOffset && synced)
                    Align(
                      alignment: Alignment.centerRight,
                      child: Padding(
                        padding: const EdgeInsets.only(right: 12, bottom: 4),
                        child: TranscriptOffsetBar(episodeId: episodeId),
                      ),
                    ),
                  TranscriptProgressNote(episodeId: episodeId, meta: meta),
                  if (meta?.status == 'generating' || meta?.status == 'stopping')
                    LinearProgressIndicator(
                      value: (meta!.progressPermille / 1000).clamp(0, 1),
                    ),
                  Expanded(
                    child: parsed.isEmpty
                        ? TranscriptStatusBody(
                            episodeId: episodeId,
                            meta: meta,
                            entry: entry,
                          )
                        : TranscriptPlayhead(
                            builder: (context, positionMs) {
                              return TranscriptLines(
                                key: _lines,
                                cues: parsed,
                                heardMs: transcriptHeardMs(positionMs, offset),
                                following: _following,
                                onFollowingChanged: (following) {
                                  if (_following == following) return;
                                  setState(() => _following = following);
                                },
                                onSeek: (startMs) => ref
                                    .read(playerProvider.notifier)
                                    .seek(Duration(milliseconds: startMs)),
                                animate: !settings.ecoMode,
                              );
                            },
                          ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 0),
                    child: Column(
                      children: [
                        Slider(
                          value: duration.inMilliseconds <= 0
                              ? 0
                              : (position.inMilliseconds /
                                        duration.inMilliseconds)
                                    .clamp(0.0, 1.0),
                          onChanged: duration.inMilliseconds <= 0
                              ? null
                              : (value) {
                                  _revealControls();
                                  ref
                                      .read(playerProvider.notifier)
                                      .seek(
                                        Duration(
                                          milliseconds:
                                              (value * duration.inMilliseconds)
                                                  .round(),
                                        ),
                                      );
                                },
                        ),
                        Row(
                          children: [
                            Text(
                              formatClock(position),
                              style: theme.textTheme.labelSmall,
                            ),
                            const Spacer(),
                            Text(
                              formatClock(duration),
                              style: theme.textTheme.labelSmall,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  AnimatedSize(
                    duration: const Duration(milliseconds: 300),
                    curve: Curves.easeOut,
                    child: _showControls
                        ? Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                              children: [
                                IconButton(
                                  tooltip: context.tr(
                                    'Rewind {seconds} s (J)',
                                    {'seconds': '${settings.skipBackSeconds}'},
                                  ),
                                  onPressed: () {
                                    _revealControls();
                                    ref
                                        .read(playerProvider.notifier)
                                        .skipBy(-settings.skipBackSeconds);
                                  },
                                  icon: const SkipIcon.back(size: 28),
                                ),
                                IconButton.filled(
                                  tooltip: context.tr(
                                    playing ? 'Pause' : 'Play',
                                  ),
                                  onPressed: () {
                                    _revealControls();
                                    ref.read(playerProvider.notifier).toggle();
                                  },
                                  icon: PlayPauseIcon(
                                    playing: playing,
                                    size: 32,
                                  ),
                                ),
                                IconButton(
                                  tooltip: context.tr(
                                    'Forward {seconds} s (L)',
                                    {
                                      'seconds':
                                          '${settings.skipForwardSeconds}',
                                    },
                                  ),
                                  onPressed: () {
                                    _revealControls();
                                    ref
                                        .read(playerProvider.notifier)
                                        .skipBy(settings.skipForwardSeconds);
                                  },
                                  icon: const SkipIcon.forward(size: 28),
                                ),
                              ],
                            ),
                          )
                        : const SizedBox(width: double.infinity),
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

class TranscriptModelNote extends ConsumerWidget {
  const TranscriptModelNote({
    super.key,
    required this.language,
    this.usedModelId,
    this.local = true,
  });

  final String? language;
  final String? usedModelId;
  final bool local;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!local) return const SizedBox.shrink();
    final downloaded = ref.watch(downloadedAsrModelsProvider).value ?? const [];
    final preferred = ref.watch(
      settingsProvider.select((settings) => settings.asrModelId),
    );
    final choice = resolveAsrChoice(
      language: language,
      preferredId: preferred,
      downloadedIds: downloaded,
    );
    final used =
        asrModelById(usedModelId ?? '') ?? asrModelById(choice.modelId ?? '');
    final better = asrModelById(choice.downloadId ?? '');
    if (used == null && better == null) return const SizedBox.shrink();
    final style = Theme.of(context).textTheme.labelSmall;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (used != null)
            Text(
              context.tr(used.titleKey),
              key: const ValueKey('transcript-model-label'),
              style: style,
            ),
          if (better != null)
            Text(
              context.tr('Download {model} for this language.', {
                'model': context.tr(better.titleKey),
              }),
              key: const ValueKey('transcript-model-hint'),
              style: style,
            ),
        ],
      ),
    );
  }
}

class TranscriptStatusBody extends ConsumerWidget {
  const TranscriptStatusBody({
    super.key,
    required this.episodeId,
    required this.meta,
    required this.entry,
  });

  final int episodeId;
  final EpisodeTranscript? meta;
  final EpisodeEntry? entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = meta?.status;
    final language = entry?.podcast.language;
    final feedRefs = decodeFeedTranscripts(entry?.episode.transcriptsJson);
    final downloaded = ref.watch(downloadedAsrModelsProvider).value ?? const [];
    final preferred = ref.watch(
      settingsProvider.select((settings) => settings.asrModelId),
    );
    final suggested = suggestedAsrModelId(
      language: language,
      preferredId: preferred,
      downloadedIds: downloaded,
    );
    String message;
    Widget? action;
    if (status == 'unsupported' ||
        (feedRefs.isEmpty &&
            language != null &&
            language.trim().isNotEmpty &&
            downloaded.isNotEmpty &&
            !installedAsrModelCovers(
              language: language,
              downloadedIds: downloaded,
            ))) {
      message = context.tr('Language not supported for local transcription');
    } else if (preferred != automaticAsrModelId &&
        (status == 'suggest-model' || suggested != null)) {
      final other = asrModelById(suggested ?? meta?.error ?? '');
      message = context.tr(
        'The selected model does not cover this episode’s language. {model} can transcribe it.',
        {'model': other == null ? '' : context.tr(other.titleKey)},
      );
      action = FilledButton(
        onPressed: () => context.push(AppRoutes.transcriptionSettings),
        child: Text(context.tr('Open transcription settings')),
      );
    } else if (status == 'need-download' ||
        ((entry?.episode.downloadPath ?? '').isEmpty && feedRefs.isEmpty)) {
      message = context.tr('This episode is not downloaded.');
    } else if (status == 'need-model') {
      message = context.tr('Download a transcription model');
      action = FilledButton(
        onPressed: () => context.push(AppRoutes.transcriptionSettings),
        child: Text(context.tr('Open transcription settings')),
      );
    } else if (status == 'stopping') {
      message = context.tr('Stopping…');
    } else if (status == 'generating') {
      final percent = ((meta?.progressPermille ?? 0) / 10).round();
      message = context.tr('Generating transcript…');
      action = TextButton(
        onPressed: () => ref.read(localTranscriptionProvider).cancel(),
        child: Text(context.tr('Cancel transcription')),
      );
      message = '${context.tr('Generating transcript…')} ${context.tr('{percent} %', {'percent': '$percent'})}';
    } else if (status == 'error' ||
        (feedRefs.isNotEmpty && (entry?.episode.transcriptFetched ?? false))) {
      message = context.tr('Could not load the transcript.');
    } else if (feedRefs.isEmpty) {
      final choice = resolveAsrChoice(
        language: language,
        preferredId: preferred,
        downloadedIds: downloaded,
      );
      final model = asrModelById(choice.modelId ?? '');
      message = model == null
          ? context.tr('Download a transcription model')
          : context.tr('Generate a transcript with {model}.', {
              'model': context.tr(model.titleKey),
            });
      action = FilledButton(
        key: const ValueKey('generate-transcript'),
        onPressed: () {
          if (model == null) {
            context.push(AppRoutes.transcriptionSettings);
            return;
          }
          final positionMs = ref.read(playerProvider).position.inMilliseconds;
          unawaited(
            ref
                .read(localTranscriptionProvider)
                .ensure(episodeId: episodeId, positionMs: positionMs),
          );
        },
        child: Text(
          context.tr(
            status == 'paused' || (meta?.progressPermille ?? 0) > 0
                ? 'Resume transcription'
                : 'Generate transcript',
          ),
        ),
      );
    } else {
      message = context.tr('No transcript for this episode.');
    }

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(message, textAlign: TextAlign.center),
            if (action != null) ...[const SizedBox(height: 12), action],
          ],
        ),
      ),
    );
  }
}

Future<void> loadEpisodeTranscript(WidgetRef ref, int episodeId) async {
  await ref.read(feedServiceProvider).ensureFeedTranscript(episodeId);
  final database = ref.read(databaseProvider);
  final meta = await database.transcriptMeta(episodeId);
  if (meta?.status != 'generating' && meta?.status != 'stopping') return;
  if (ref.read(localTranscriptionProvider).isRunning(episodeId)) return;
  await database.upsertTranscriptMeta(
    episodeId: episodeId,
    source: meta!.source,
    status: 'paused',
    language: meta.language,
    modelId: meta.modelId,
    progressPermille: meta.progressPermille,
  );
}

class TranscriptProgressNote extends ConsumerWidget {
  const TranscriptProgressNote({
    super.key,
    required this.episodeId,
    required this.meta,
  });

  final int episodeId;
  final EpisodeTranscript? meta;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (meta?.source != 'local') return const SizedBox.shrink();
    final ranges = ref.watch(transcriptRangesProvider(episodeId)).value ?? const [];
    if (ranges.isEmpty) return const SizedBox.shrink();
    final positionMs = ref.watch(
      playerProvider.select((state) => state.position.inMilliseconds),
    );
    final until = transcribedUntilMs(
      covered: [
        for (final row in ranges)
          CoveredRange(
            startMs: row.startMs,
            endMs: row.endMs,
            modelId: row.modelId,
            source: row.source,
          ),
      ],
      positionMs: positionMs,
    );
    if (until <= 0) return const SizedBox.shrink();
    final clock = formatClock(Duration(milliseconds: until));
    final padded = clock.contains(':') && clock.indexOf(':') == 1
        ? '0$clock'
        : clock;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Text(
        context.tr('Transcribed until {time}', {'time': padded}),
        key: const ValueKey('transcript-until'),
        style: Theme.of(context).textTheme.labelSmall,
      ),
    );
  }
}

Future<void> deleteEpisodeTranscript(WidgetRef ref, int episodeId) async {
  final database = ref.read(databaseProvider);
  final episode = await database.episodeById(episodeId);
  await database.deleteEpisodeTranscript(episodeId);
  await deleteEpisodeVtt(
    episodeId: episodeId,
    downloadPath: episode?.downloadPath,
  );
}

