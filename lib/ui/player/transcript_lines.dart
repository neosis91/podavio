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
    this.animate = true,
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

  /// Faux en mode éco : la ligne active se place sans animation.
  final bool animate;
  final EdgeInsets padding;

  @override
  State<TranscriptLines> createState() => TranscriptLinesState();
}

class TranscriptLinesState extends State<TranscriptLines> {
  final _scroll = ScrollController();
  final _keys = <int, GlobalKey>{};
  var _userScroll = false;
  var _centered = -1;
  var _placed = false;
  var _centerGen = 0;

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
    if (widget.cues != oldWidget.cues) {
      _placed = false;
      _centered = -1;
    }
  }

  Future<void> centerActive() async {
    final index = transcriptActiveIndex(widget.cues, widget.heardMs);
    if (index < 0) return;
    await _center(index, animate: widget.animate && _placed);
  }

  /// Centre la ligne dans le viewport de cette liste uniquement.
  double? _offsetToCenter(RenderObject object) {
    if (!_scroll.hasClients) return null;
    final box = object is RenderBox ? object : null;
    if (box == null || !box.hasSize) return null;
    final viewport = RenderAbstractViewport.maybeOf(object);
    if (viewport is! RenderBox) return null;
    final view = viewport as RenderBox;
    if (!view.hasSize) return null;
    final lineCenter = box.localToGlobal(box.size.center(Offset.zero));
    final viewCenter = view.localToGlobal(view.size.center(Offset.zero));
    final next = _scroll.offset + (lineCenter.dy - viewCenter.dy);
    return next.clamp(
      _scroll.position.minScrollExtent,
      _scroll.position.maxScrollExtent,
    );
  }

  void _reveal() {
    if (mounted && !_placed) setState(() => _placed = true);
  }

  Future<void> _center(int index, {required bool animate}) async {
    final gen = ++_centerGen;
    if (!_scroll.hasClients) {
      _reveal();
      return;
    }
    for (var attempt = 0; attempt < 8; attempt++) {
      if (_keys[index]?.currentContext != null) break;
      if (widget.cues.length <= 1) {
        _reveal();
        return;
      }
      final extent = _scroll.position.maxScrollExtent;
      final guess = extent * index / (widget.cues.length - 1);
      _scroll.jumpTo(guess.clamp(0.0, extent));
      await SchedulerBinding.instance.endOfFrame;
      if (!mounted || gen != _centerGen || !_scroll.hasClients) return;
    }
    final target = _keys[index]?.currentContext;
    if (target == null || !target.mounted) {
      _reveal();
      return;
    }
    final object = target.findRenderObject();
    if (object == null || !object.attached) {
      _reveal();
      return;
    }
    // La ligne active change de taille pendant l’animation du style.
    // On attend que sa hauteur soit stable avant de la centrer.
    await _waitForStableLine(index, gen);
    if (!mounted || gen != _centerGen || !_scroll.hasClients) return;
    final stable = _keys[index]?.currentContext?.findRenderObject();
    if (stable == null || !stable.attached) {
      _reveal();
      return;
    }
    final offset = _offsetToCenter(stable);
    if (offset == null) {
      _reveal();
      return;
    }
    await _moveTo(offset, animate: animate);
    if (!mounted || gen != _centerGen) return;
    _reveal();
  }

  Future<void> _waitForStableLine(int index, int gen) async {
    double? last;
    var stableFrames = 0;
    for (var i = 0; i < 24; i++) {
      await SchedulerBinding.instance.endOfFrame;
      if (!mounted || gen != _centerGen) return;
      final object = _keys[index]?.currentContext?.findRenderObject();
      if (object is! RenderBox || !object.hasSize) {
        stableFrames = 0;
        last = null;
        continue;
      }
      final height = object.size.height;
      if (last != null && (height - last).abs() < 0.5) {
        stableFrames++;
        if (stableFrames >= 2) return;
      } else {
        stableFrames = 0;
      }
      last = height;
    }
  }

  Future<void> _moveTo(double offset, {required bool animate}) async {
    if (!_scroll.hasClients) return;
    if ((offset - _scroll.offset).abs() < 0.5) return;
    if (!animate) {
      _scroll.jumpTo(offset);
      return;
    }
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
      final animate = widget.animate && _placed;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _center(active, animate: animate);
      });
    } else if (!_placed && (!widget.following || !synced || active < 0)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_placed) setState(() => _placed = true);
      });
    }

    final ink = Theme.of(context).colorScheme.onSurface;
    final dim = ink.withValues(alpha: 0.35);

    return Opacity(
      opacity: _placed ? 1 : 0,
      child: NotificationListener<ScrollNotification>(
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
        child: LayoutBuilder(
          builder: (context, constraints) {
            final pad = widget.preview && constraints.maxHeight.isFinite
                ? EdgeInsets.fromLTRB(
                    16,
                    constraints.maxHeight / 2,
                    16,
                    constraints.maxHeight / 2,
                  )
                : widget.padding;
            return ListView.builder(
              controller: _scroll,
              primary: false,
              padding: pad,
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
                                formatClock(
                                  Duration(milliseconds: cue.startMs),
                                ),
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
            );
          },
        ),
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
