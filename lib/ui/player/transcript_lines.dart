import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../data/transcript_parser.dart';
import '../../data/transcript_sync.dart';
import '../../l10n/l10n.dart';
import '../../player/player_controller.dart';

/// Position lissée entre deux mises à jour du lecteur.
class TranscriptPlayhead extends ConsumerStatefulWidget {
  const TranscriptPlayhead({super.key, required this.builder});

  final Widget Function(BuildContext context, int positionMs) builder;

  @override
  ConsumerState<TranscriptPlayhead> createState() => _TranscriptPlayheadState();
}

class _TranscriptPlayheadState extends ConsumerState<TranscriptPlayhead>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  var _anchorMs = 0;
  var _playing = false;
  var _speed = 1.0;
  var _shownMs = 0;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  void _onTick(Duration elapsed) {
    if (!_playing) return;
    final next = _anchorMs + (elapsed.inMicroseconds * _speed / 1000).round();
    if (next == _shownMs) return;
    setState(() => _shownMs = next);
  }

  void _sync({
    required int positionMs,
    required bool playing,
    required double speed,
  }) {
    _anchorMs = positionMs;
    _playing = playing;
    _speed = speed <= 0 ? 1 : speed;
    _shownMs = positionMs;
    if (playing) {
      _ticker
        ..stop()
        ..start();
    } else if (_ticker.isActive) {
      _ticker.stop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final positionMs = ref.watch(
      playerProvider.select((state) => state.position.inMilliseconds),
    );
    final playing = ref.watch(playerProvider.select((state) => state.playing));
    final speed = ref.watch(playerProvider.select((state) => state.speed));
    if (positionMs != _anchorMs || playing != _playing || speed != _speed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          _sync(positionMs: positionMs, playing: playing, speed: speed);
        });
      });
    }
    final shown = !playing || _anchorMs != positionMs ? positionMs : _shownMs;
    return widget.builder(context, shown);
  }
}

/// Liste synchronisée : ligne active centrée, toucher pour aller à l’instant.
class TranscriptLines extends StatefulWidget {
  const TranscriptLines({
    super.key,
    required this.cues,
    required this.heardMs,
    required this.following,
    required this.onFollowingChanged,
    this.onSeek,
    this.showTimes = true,
    this.preview = false,
    this.padding = const EdgeInsets.fromLTRB(16, 8, 16, 24),
  });

  final List<TranscriptCue> cues;
  final int heardMs;
  final bool following;
  final ValueChanged<bool> onFollowingChanged;
  final ValueChanged<int>? onSeek;
  final bool showTimes;

  /// Carte sous le lecteur : lignes un peu plus grandes et plus aérées.
  final bool preview;
  final EdgeInsets padding;

  @override
  State<TranscriptLines> createState() => TranscriptLinesState();
}

class TranscriptLinesState extends State<TranscriptLines> {
  final _scroll = ScrollController();
  final _keys = <int, GlobalKey>{};
  var _userScroll = false;
  var _centered = -1;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant TranscriptLines oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.following && !oldWidget.following) {
      _centered = -1;
    }
  }

  Future<void> centerActive() async {
    final index = transcriptActiveIndex(widget.cues, widget.heardMs);
    if (index < 0) return;
    await _center(index);
  }

  Future<void> _center(int index) async {
    if (!_scroll.hasClients) return;
    final key = _keys[index];
    if (key?.currentContext == null && widget.cues.length > 1) {
      final extent = _scroll.position.maxScrollExtent;
      final guess = extent * index / (widget.cues.length - 1);
      _scroll.jumpTo(guess.clamp(0.0, extent));
      await SchedulerBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    final target = _keys[index]?.currentContext;
    if (target == null || !target.mounted) return;
    final object = target.findRenderObject();
    if (object == null || !object.attached) return;
    // Ne faire défiler que cette liste. ensureVisible ferait aussi
    // défiler le lecteur, dont la carte n’est qu’en partie visible.
    final viewport = RenderAbstractViewport.maybeOf(object);
    if (viewport == null) return;
    final revealed = viewport.getOffsetToReveal(object, 0.5).offset;
    final offset = revealed.clamp(
      _scroll.position.minScrollExtent,
      _scroll.position.maxScrollExtent,
    );
    if ((offset - _scroll.offset).abs() < 0.5) return;
    await _scroll.animateTo(
      offset,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    final synced = transcriptIsSynced(widget.cues);
    final active = transcriptActiveIndex(widget.cues, widget.heardMs);
    if (widget.following && synced && active >= 0 && active != _centered) {
      _centered = active;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _center(active);
      });
    }

    final ink = Theme.of(context).colorScheme.onSurface;
    final dim = ink.withValues(alpha: 0.35);

    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification is ScrollStartNotification &&
            notification.dragDetails != null) {
          _userScroll = true;
        }
        if (_userScroll &&
            notification is ScrollUpdateNotification &&
            widget.following) {
          widget.onFollowingChanged(false);
        }
        if (notification is ScrollEndNotification) {
          _userScroll = false;
        }
        return false;
      },
      child: ListView.builder(
        controller: _scroll,
        primary: false,
        padding: widget.padding,
        itemCount: widget.cues.length,
        itemBuilder: (context, index) {
          final cue = widget.cues[index];
          final isCurrent = !synced || index == active;
          final isPast = synced && active >= 0 && index < active;
          final bold = !synced || isCurrent || isPast;
          final key = _keys.putIfAbsent(index, GlobalKey.new);
          return KeyedSubtree(
            key: key,
            child: InkWell(
              key: ValueKey('transcript-line-$index'),
              onTap: cue.timed && synced && widget.onSeek != null
                  ? () {
                      widget.onFollowingChanged(true);
                      widget.onSeek!(cue.startMs);
                    }
                  : null,
              child: Padding(
                padding: EdgeInsets.symmetric(
                  vertical: widget.preview ? 10 : 8,
                ),
                child: AnimatedDefaultTextStyle(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOut,
                  style: _lineStyle(
                    context,
                    bold: bold,
                    current: isCurrent,
                    ink: ink,
                    dim: dim,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (widget.showTimes && cue.timed)
                        Text(
                          formatClock(Duration(milliseconds: cue.startMs)),
                          style: Theme.of(context).textTheme.labelSmall
                              ?.copyWith(color: isCurrent ? ink : dim),
                        ),
                      Text(cue.text),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  TextStyle _lineStyle(
    BuildContext context, {
    required bool bold,
    required bool current,
    required Color ink,
    required Color dim,
  }) {
    final theme = Theme.of(context).textTheme;
    final TextStyle base;
    if (widget.preview) {
      base = bold
          ? (theme.headlineSmall ?? const TextStyle(fontSize: 24))
          : (theme.titleMedium ?? const TextStyle(fontSize: 17)).copyWith(
              fontSize: 17,
            );
    } else {
      base =
          (bold ? theme.headlineSmall : theme.titleMedium) ??
          const TextStyle(fontSize: 16);
    }
    return base.copyWith(
      fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
      color: current ? ink : dim,
      height: widget.preview ? 1.35 : 1.25,
    );
  }
}

class TranscriptResumeButton extends StatelessWidget {
  const TranscriptResumeButton({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return TextButton(
      key: const ValueKey('transcript-resume'),
      onPressed: onPressed,
      child: Text(context.tr('Resume following')),
    );
  }
}
