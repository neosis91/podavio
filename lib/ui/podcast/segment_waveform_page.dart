import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../core/format.dart';
import '../../data/segment_edit.dart';
import '../../l10n/l10n.dart';

/// Lecture de [fromMs] à [toMs] dans l’épisode du passage.
typedef PassageListener = Future<void> Function(int fromMs, int toMs);

/// Fenêtre la plus étroite du zoom : une milliseconde.
const minWaveViewMs = 1;

/// Distance autour d’une poignée où le doigt la saisit.
const _handleSlop = 28.0;

/// Au-delà, le geste n’est plus un tap.
const _tapSlop = 18.0;

/// Autre passage du même épisode, dessiné sans poignée.
class WaveformSpan {
  const WaveformSpan({
    required this.startMs,
    required this.endMs,
    required this.color,
    this.id,
  });

  final int startMs;
  final int endMs;
  final Color color;

  /// Identité du passage, pour le saisir par un appui long.
  final int? id;
}

/// Forme d’onde autour d’un passage, avec les traits de début et de fin.
///
/// L’onde vient de l’enveloppe RMS 20 ms calculée à l’analyse, stockée avec
/// l’empreinte : rien à redécoder. Un trait se glisse, le reste de la
/// vue se déplace, et deux doigts zooment. La molette et le défilement du
/// trackpad déplacent la vue. Ctrl plus molette, ou Ctrl plus trackpad,
/// zoome à l’endroit du pointeur : vers le bas rapproche, vers le haut
/// éloigne. Le pincement zoome aussi. Un clic sur
/// une autre portion la choisit. Un appui long décale une portion entière,
/// jusqu’à toucher la voisine. La portion déjà choisie se décale aussi
/// par un glisser de la souris. Hors création d’un nouveau passage, un
/// appui pose le curseur de lecture, y compris dans la portion choisie
/// et près d’une borne.
/// L’enregistrement reste sur la page qui contient ce bloc.
class SegmentWaveform extends StatefulWidget {
  const SegmentWaveform({
    super.key,
    required this.envelope,
    required this.durationMs,
    required this.startMs,
    required this.endMs,
    required this.onBounds,
    required this.onListen,
    this.playhead,
    this.accent,
    this.others = const [],
    this.selecting = true,
    this.preview,
    this.placing = false,
    this.placedMs,
    this.onPlace,
    this.frameKey,
    this.preserveView = false,
    this.onActivate,
    this.playing = false,
    this.allowResume = false,
    this.onStop,
    this.cursorMs,
    this.onPlaceCursor,
  });

  final Uint8List? envelope;
  final int durationMs;
  final int startMs;
  final int endMs;
  final void Function(int startMs, int endMs) onBounds;
  final PassageListener onListen;

  /// Position de lecture dans cet épisode, `null` si un autre joue.
  final ValueListenable<int?>? playhead;

  /// Couleur du passage. Sans elle, les traits restent neutres.
  final Color? accent;

  /// Autres passages du même épisode. Un épisode peut en porter plusieurs.
  final List<WaveformSpan> others;

  /// Faux : l’onde se regarde, sans bornes d’un nouveau passage.
  final bool selecting;

  /// Le bouton Écouter. Sans valeur, il suit [selecting]. Faux pendant
  /// la création : seule une portion déjà enregistrée se lit.
  final bool? preview;

  /// Vrai : un appui pose une borne, sans déplacer celles déjà là.
  final bool placing;

  /// Première borne posée, en attendant la seconde.
  final int? placedMs;

  /// Reçoit l’instant touché pendant [placing].
  final ValueChanged<int>? onPlace;

  /// Change quand un autre passage est choisi : la vue se resserre sur lui.
  final Object? frameKey;

  /// Vrai pendant la création : la vue et le zoom en cours restent.
  final bool preserveView;

  /// Appui long sur un passage qui n’est pas celui en cours d’édition.
  final ValueChanged<int>? onActivate;

  /// Vrai pendant la lecture de cet épisode : le bouton Arrêter apparaît.
  final bool playing;

  /// Vrai une fois la lecture lancée : Reprendre peut alors apparaître.
  final bool allowResume;

  /// Arrête la lecture de l’épisode en cours.
  final VoidCallback? onStop;

  /// Curseur de lecture posé hors création et hors édition.
  final int? cursorMs;

  /// Pose le curseur de lecture. Absent pendant la création et l’édition.
  final ValueChanged<int>? onPlaceCursor;

  @override
  State<SegmentWaveform> createState() => _SegmentWaveformState();
}

final _noPlayhead = ValueNotifier<int?>(null);

enum _Handle { start, end }

class _SpanHit {
  const _SpanHit({
    required this.startMs,
    required this.endMs,
    this.id,
    this.active = false,
  });

  final int? id;
  final bool active;
  final int startMs;
  final int endMs;
}

class _SegmentWaveformState extends State<SegmentWaveform> {
  late int _viewStart;
  late int _viewEnd;
  _Handle? _dragging;
  int? _dragOriginMs;
  Timer? _shiftTimer;
  var _shifting = false;

  /// La souris est enfoncée sur la portion choisie : le glisser la déplace.
  var _mouseShift = false;
  var _shiftStart = 0;
  var _shiftEnd = 0;
  List<({int startMs, int endMs})> _shiftBlocked = const [];
  var _gestureX = 0.0;
  var _gestureView = 0;
  var _gestureSpan = 1;
  var _pointerMoved = 0.0;
  double? _pinchBase;
  final _pointers = <int, Offset>{};

  /// Échelle cumulée du pincement trackpad. Le défilement la laisse à 1.
  var _trackpadScale = 1.0;

  var _settled = false;

  /// Tête de lecture suivie pour afficher Reprendre sans tout reconstruire.
  ValueListenable<int?>? _playheadListened;
  var _resumeVisible = false;

  Uint8List? _cachedEnvelope;
  var _cachedViewStart = 0;
  var _cachedViewEnd = 0;
  var _cachedCount = -1;
  List<WaveColumn> _cachedColumns = const [];

  /// Colonnes recalculées seulement quand la vue, la largeur ou l’enveloppe
  /// changent. Le déplacement de la tête de lecture ne les refait pas.
  List<WaveColumn> _columnsFor(double width) {
    final envelope = widget.envelope;
    final count = math.max(1, width ~/ 3);
    if (envelope == null) return const [];
    if (identical(envelope, _cachedEnvelope) &&
        _cachedViewStart == _viewStart &&
        _cachedViewEnd == _viewEnd &&
        _cachedCount == count) {
      return _cachedColumns;
    }
    _cachedEnvelope = envelope;
    _cachedViewStart = _viewStart;
    _cachedViewEnd = _viewEnd;
    _cachedCount = count;
    return _cachedColumns = waveformColumns(
      envelope,
      startMs: _viewStart,
      endMs: _viewEnd,
      columns: count,
    );
  }

  @override
  void initState() {
    super.initState();
    _attachPlayhead();
    _resumeVisible = _canResume;
    _frame();
  }

  @override
  void dispose() {
    _playheadListened?.removeListener(_onPlayhead);
    _shiftTimer?.cancel();
    super.dispose();
  }

  void _attachPlayhead() {
    final next = widget.playhead;
    if (identical(next, _playheadListened)) return;
    _playheadListened?.removeListener(_onPlayhead);
    _playheadListened = next;
    _playheadListened?.addListener(_onPlayhead);
  }

  /// Position dans le passage, lecture en pause : on peut reprendre ici.
  int? get _resumeMs {
    if (!widget.allowResume || widget.playing) return null;
    if (!(widget.preview ?? widget.selecting)) return null;
    final pos = widget.playhead?.value;
    if (pos == null) return null;
    if (pos < widget.startMs || pos >= widget.endMs) return null;
    return pos;
  }

  bool get _canResume => _resumeMs != null;

  void _onPlayhead() {
    final show = _canResume;
    if (show == _resumeVisible) return;
    setState(() => _resumeVisible = show);
  }

  void _syncResume() {
    _attachPlayhead();
    _resumeVisible = _canResume;
  }

  @override
  void didUpdateWidget(SegmentWaveform oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncResume();
    if (_shifting) return;
    if (oldWidget.preserveView && !widget.preserveView) {
      _dragging = null;
      _settled = false;
      _frame();
      return;
    }
    if (widget.preserveView) return;
    if (widget.frameKey != oldWidget.frameKey) {
      _dragging = null;
      _settled = false;
      _frame();
      return;
    }
    if (_dragging != null) return;
    if (!_settled && !_sameWaveSpans(widget.others, oldWidget.others)) {
      _frame();
    }
    if (!oldWidget.selecting && widget.selecting) {
      _frame();
      return;
    }
    if (oldWidget.startMs != widget.startMs) _reveal(widget.startMs);
    if (oldWidget.endMs != widget.endMs) _reveal(widget.endMs);
  }

  /// Sans portion choisie, l’épisode entier. Sinon la portion, avec un
  /// cinquième de sa durée de chaque côté, et au moins deux secondes.
  void _frame() {
    if (!widget.selecting || widget.endMs <= widget.startMs) {
      _setView(0, widget.durationMs);
      return;
    }
    final span = widget.endMs - widget.startMs;
    final pad = math.max(span ~/ 5, 2000);
    _setView(widget.startMs - pad, widget.endMs + pad);
  }

  void _setView(int from, int to) {
    final span = math.min(
      math.max(to - from, minWaveViewMs),
      math.max(widget.durationMs, minWaveViewMs),
    );
    var start = from;
    if (start + span > widget.durationMs) start = widget.durationMs - span;
    if (start < 0) start = 0;
    _viewStart = start;
    _viewEnd = start + span;
  }

  void _zoom(double factor) {
    if (!mounted) return;
    _settled = true;
    setState(() {
      final span = ((_viewEnd - _viewStart) * factor).round();
      final focus = widget.selecting
          ? (widget.startMs + widget.endMs) ~/ 2
          : (_viewStart + _viewEnd) ~/ 2;
      _setView(focus - span ~/ 2, focus + span - span ~/ 2);
    });
  }

  /// [factor] < 1 rapproche. Le temps sous [x] reste à la même place.
  void _zoomAt(double factor, double x, double width) {
    if (!mounted) return;
    _settled = true;
    setState(() {
      final span0 = math.max(1, _viewEnd - _viewStart);
      final span = (span0 * factor).round();
      final ratio = width <= 0 ? 0.5 : (x / width).clamp(0.0, 1.0);
      final focus = _viewStart + (ratio * span0).round();
      final left = focus - (span * ratio).round();
      _setView(left, left + span);
    });
  }

  bool get _zoomModifier => HardwareKeyboard.instance.isControlPressed;

  void _onWheel(PointerScrollEvent event, double width) {
    final delta = event.scrollDelta.dx != 0
        ? event.scrollDelta.dx
        : event.scrollDelta.dy;
    if (delta == 0) return;
    if (_zoomModifier) {
      // Molette vers le bas : delta positif, on rapproche.
      _zoomAt(math.exp(-delta / 220), event.localPosition.dx, width);
      return;
    }
    _panBy(delta, width);
  }

  void _panBy(double delta, double width) {
    if (delta == 0 || width <= 0 || !mounted) return;
    setState(() {
      final span = math.max(1, _viewEnd - _viewStart);
      final shift = (delta / width * span).round();
      _setView(_viewStart + shift, _viewEnd + shift);
    });
  }

  /// [scale] > 1 rapproche, comme un pincement qui s’ouvre.
  void _onPinch(double scale, double x, double width) {
    if (scale <= 0 || (scale - _trackpadScale).abs() < 1e-6) return;
    final factor = _trackpadScale / scale;
    _trackpadScale = scale;
    _zoomAt(factor, x, width);
  }

  void _onPanZoomStart(PointerPanZoomStartEvent event) {
    _trackpadScale = 1;
  }

  void _onPanZoomUpdate(PointerPanZoomUpdateEvent event, double width) {
    if ((event.scale - 1).abs() > 0.01) {
      _onPinch(event.scale, event.localPosition.dx, width);
    }
    final delta = event.panDelta.dx != 0
        ? event.panDelta.dx
        : event.panDelta.dy;
    if (delta == 0) return;
    if (_zoomModifier) {
      // Le pan du trackpad est l’inverse de la molette : vers le bas rapproche.
      _zoomAt(math.exp(delta / 220), event.localPosition.dx, width);
      return;
    }
    if (width <= 0 || !mounted) return;
    setState(() {
      final span = math.max(1, _viewEnd - _viewStart);
      final shift = -(delta / width * span).round();
      _setView(_viewStart + shift, _viewEnd + shift);
    });
  }

  void _onPanZoomEnd(PointerPanZoomEndEvent event) {
    _trackpadScale = 1;
  }

  void _reveal(int ms) {
    final span = _viewEnd - _viewStart;
    final margin = math.max(1, (span * 0.12).round());
    if (ms < _viewStart + margin) {
      _setView(ms - margin, ms - margin + span);
    } else if (ms > _viewEnd - margin) {
      _setView(ms + margin - span, ms + margin);
    }
  }

  void _move(_Handle handle, int ms) {
    final bounds = handle == _Handle.start
        ? clampBounds(ms, widget.endMs, durationMs: widget.durationMs)
        : clampBounds(widget.startMs, ms, durationMs: widget.durationMs);
    final blocked = _obstacles(
      _SpanHit(startMs: widget.startMs, endMs: widget.endMs, active: true),
    );
    var start = bounds.startMs;
    var end = bounds.endMs;
    for (final block in blocked) {
      if (end <= block.startMs || start >= block.endMs) continue;
      if (handle == _Handle.start) {
        start = math.max(start, block.endMs);
      } else {
        end = math.min(end, block.startMs);
      }
    }
    final clamped = clampBounds(start, end, durationMs: widget.durationMs);
    start = clamped.startMs;
    end = clamped.endMs;
    if (handle == _Handle.start && start >= widget.endMs) return;
    if (handle == _Handle.end && end <= widget.startMs) return;
    final moved = handle == _Handle.start ? start : end;
    _reveal(moved);
    widget.onBounds(start, end);
  }

  int _boundOf(_Handle handle) {
    return handle == _Handle.start ? widget.startMs : widget.endMs;
  }

  _Handle? _handleAt(double x, double width) {
    _Handle? best;
    var bestDist = _handleSlop;
    for (final handle in _Handle.values) {
      final hx = _xOf(_boundOf(handle), width);
      if (hx < -_handleSlop || hx > width + _handleSlop) continue;
      final dist = (x - hx).abs();
      if (dist <= bestDist) {
        best = handle;
        bestDist = dist;
      }
    }
    return best;
  }

  int _msAt(double dx, double width) {
    final ratio = (dx / width).clamp(0.0, 1.0);
    return (_viewStart + ratio * (_viewEnd - _viewStart)).round();
  }

  double _xOf(int ms, double width) {
    return (ms - _viewStart) / (_viewEnd - _viewStart) * width;
  }

  _SpanHit? _spanAt(int ms) {
    _SpanHit? found;
    var best = 1 << 30;
    void consider(_SpanHit hit) {
      final length = hit.endMs - hit.startMs;
      if (length <= 0 || length > best) return;
      found = hit;
      best = length;
    }

    if (widget.selecting && ms >= widget.startMs && ms <= widget.endMs) {
      consider(
        _SpanHit(startMs: widget.startMs, endMs: widget.endMs, active: true),
      );
    }
    for (final span in widget.others) {
      if (span.endMs <= span.startMs) continue;
      if (ms < span.startMs || ms > span.endMs) continue;
      consider(_SpanHit(id: span.id, startMs: span.startMs, endMs: span.endMs));
    }
    return found;
  }

  List<({int startMs, int endMs})> _obstacles(_SpanHit hit) {
    return [
      if (widget.selecting && !hit.active)
        (startMs: widget.startMs, endMs: widget.endMs),
      for (final span in widget.others)
        if (hit.active || span.id != hit.id)
          if (span.endMs > span.startMs)
            (startMs: span.startMs, endMs: span.endMs),
    ];
  }

  void _armShift(double width) {
    _shiftTimer?.cancel();
    if (_dragging != null || _mouseShift) return;
    if (widget.onPlaceCursor != null && !widget.selecting) return;
    final hit = _spanAt(_msAt(_gestureX, width));
    if (hit == null) return;
    if (!hit.active && (hit.id == null || widget.onActivate == null)) return;
    _shiftTimer = Timer(kLongPressTimeout, () {
      if (!mounted || _pointers.length != 1) return;
      _beginShift(hit);
      HapticFeedback.mediumImpact();
    });
  }

  void _beginShift(_SpanHit hit) {
    _shiftTimer?.cancel();
    _shiftTimer = null;
    _mouseShift = false;
    _shifting = true;
    _shiftStart = hit.startMs;
    _shiftEnd = hit.endMs;
    _shiftBlocked = _obstacles(hit);
    if (!hit.active && hit.id != null) widget.onActivate?.call(hit.id!);
  }

  void _cancelShift() {
    _shiftTimer?.cancel();
    _shiftTimer = null;
    _shifting = false;
    _mouseShift = false;
  }

  void _slide(double x, double width) {
    final span = math.max(1, _gestureSpan);
    final delta = ((x - _gestureX) / width * span).round();
    final moved = slidePortion(
      _shiftStart,
      _shiftEnd,
      deltaMs: delta,
      durationMs: widget.durationMs,
      blockedBy: _shiftBlocked,
    );
    if (moved.startMs == widget.startMs && moved.endMs == widget.endMs) {
      return;
    }
    _reveal(delta >= 0 ? moved.endMs : moved.startMs);
    widget.onBounds(moved.startMs, moved.endMs);
  }

  void _pointerDown(PointerDownEvent event, double width) {
    _settled = true;
    final previous = _pointers[event.pointer];
    _pointers[event.pointer] = event.localPosition;
    if (previous != null) return;
    _pointerMoved = 0;
    if (_pointers.length == 1) {
      _gestureX = event.localPosition.dx;
      _gestureView = _viewStart;
      _gestureSpan = math.max(1, _viewEnd - _viewStart);
      _dragging = widget.selecting ? _handleAt(_gestureX, width) : null;
      _dragOriginMs = _dragging == null ? null : _boundOf(_dragging!);
      _mouseShift = false;
      if (_dragging == null &&
          event.kind == PointerDeviceKind.mouse &&
          widget.selecting) {
        final hit = _spanAt(_msAt(_gestureX, width));
        _mouseShift = hit != null && hit.active;
      }
      _armShift(width);
      return;
    }
    _cancelShift();
    _dragging = null;
    _dragOriginMs = null;
    _gestureSpan = math.max(1, _viewEnd - _viewStart);
    _gestureView = _viewStart;
    _gestureX = _pointerMid().dx;
    _pinchBase = _pointerSpread();
  }

  void _pointerMove(PointerMoveEvent event, double width) {
    final previous = _pointers[event.pointer];
    if (previous == null) return;
    _pointerMoved += (event.localPosition - previous).distance;
    _pointers[event.pointer] = event.localPosition;
    if (_pointers.length >= 2) {
      _cancelShift();
      final base = _pinchBase;
      if (base == null || base < 1) return;
      final scale = _pointerSpread() / base;
      if (scale <= 0) return;
      final span = (_gestureSpan / scale).round();
      final ratio = (_gestureX / width).clamp(0.0, 1.0);
      final focus = _gestureView + (ratio * _gestureSpan).round();
      final left = focus - (span * ratio).round();
      if (mounted) setState(() => _setView(left, left + span));
      return;
    }
    if (_shifting) {
      _slide(event.localPosition.dx, width);
      return;
    }
    if (_mouseShift) {
      if (_pointerMoved < _tapSlop) return;
      final hit = _spanAt(_msAt(_gestureX, width));
      if (hit != null && hit.active) {
        _beginShift(hit);
        _slide(event.localPosition.dx, width);
      }
      return;
    }
    if (_shiftTimer != null) {
      if (_pointerMoved < _tapSlop) return;
      _shiftTimer?.cancel();
      _shiftTimer = null;
    }
    final handle = _dragging;
    if (handle != null) {
      final origin = _dragOriginMs;
      if (origin == null) return;
      // Depuis le doigt posé : un zoom fort fait moins d’une milliseconde
      // par événement, et les arrondir un par un les annulait.
      final span = math.max(1, _gestureSpan);
      final delta = ((event.localPosition.dx - _gestureX) / width * span)
          .round();
      final target = origin + delta;
      if (target != _boundOf(handle)) _move(handle, target);
      return;
    }
    final shift = -((event.localPosition.dx - _gestureX) / width * _gestureSpan)
        .round();
    if (!mounted) return;
    setState(
      () => _setView(_gestureView + shift, _gestureView + _gestureSpan + shift),
    );
  }

  void _pointerUp(PointerUpEvent event, double width) {
    final position = _pointers.remove(event.pointer) ?? event.localPosition;
    final shifting = _shifting;
    _cancelShift();
    if (shifting) {
      _dragging = null;
      _dragOriginMs = null;
      _pinchBase = null;
      return;
    }
    if (_pointers.length == 1) {
      _dragging = null;
      _dragOriginMs = null;
      _pinchBase = null;
      _gestureX = _pointers.values.first.dx;
      _gestureView = _viewStart;
      _gestureSpan = math.max(1, _viewEnd - _viewStart);
      return;
    }
    if (_pointers.isNotEmpty) return;
    final handle = _dragging;
    final moved = _pointerMoved;
    _dragging = null;
    _dragOriginMs = null;
    _pinchBase = null;
    if (moved >= _tapSlop) return;
    if (widget.placing) {
      widget.onPlace?.call(_msAt(position.dx, width));
      return;
    }
    if (handle != null && widget.onPlaceCursor == null) {
      _listenAround(_boundOf(handle));
      return;
    }
    if (widget.onPlaceCursor != null) {
      widget.onPlaceCursor!(_msAt(position.dx, width));
      return;
    }
    final hit = _spanAt(_msAt(position.dx, width));
    if (hit != null &&
        !hit.active &&
        hit.id != null &&
        widget.onActivate != null) {
      widget.onActivate!(hit.id!);
    }
  }

  Offset _pointerMid() {
    var sum = Offset.zero;
    for (final point in _pointers.values) {
      sum += point;
    }
    return sum / _pointers.length.toDouble();
  }

  double _pointerSpread() {
    final points = _pointers.values.toList();
    if (points.length < 2) return 0;
    return (points[0] - points[1]).distance;
  }

  void _listenAround(int cutMs) {
    widget.onListen(
      math.max(0, cutMs - cutPreviewMs),
      math.min(widget.durationMs, cutMs + cutPreviewMs),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accent = widget.accent ?? scheme.onSurface;
    final timeStyle = Theme.of(context).textTheme.labelLarge;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.onPlaceCursor != null && widget.cursorMs != null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              '${context.tr('Cursor')} ${_clock(widget.cursorMs!)}',
              style: timeStyle,
            ),
          ),
        if (widget.onPlaceCursor != null && widget.cursorMs != null)
          const SizedBox(height: 6),
        if (widget.selecting)
          Row(
            children: [
              Text(
                '${context.tr('Start')} ${_clock(widget.startMs)}',
                style: timeStyle,
              ),
              const Spacer(),
              Text(
                _clock(widget.endMs - widget.startMs),
                style: timeStyle?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const Spacer(),
              Text(
                '${context.tr('End')} ${_clock(widget.endMs)}',
                style: timeStyle,
              ),
            ],
          ),
        const SizedBox(height: 6),
        DecoratedBox(
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox(
              height: 220,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final width = constraints.maxWidth;
                  final columns = _columnsFor(width);
                  return Listener(
                    key: const Key('waveform'),
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: (event) => _pointerDown(event, width),
                    onPointerMove: (event) => _pointerMove(event, width),
                    onPointerUp: (event) => _pointerUp(event, width),
                    onPointerCancel: (event) {
                      _pointers.remove(event.pointer);
                      _cancelShift();
                      _dragging = null;
                      _dragOriginMs = null;
                      _pinchBase = null;
                    },
                    onPointerPanZoomStart: _onPanZoomStart,
                    onPointerPanZoomUpdate: (event) =>
                        _onPanZoomUpdate(event, width),
                    onPointerPanZoomEnd: _onPanZoomEnd,
                    onPointerSignal: (event) {
                      switch (event) {
                        case PointerScrollEvent():
                          GestureBinding.instance.pointerSignalResolver
                              .register(event, (signal) {
                                if (signal is! PointerScrollEvent) return;
                                _onWheel(signal, width);
                              });
                        case PointerScaleEvent():
                          GestureBinding.instance.pointerSignalResolver
                              .register(event, (signal) {
                                if (signal is! PointerScaleEvent) return;
                                final scale = signal.scale;
                                if (scale <= 0 || scale == 1) return;
                                _zoomAt(
                                  1 / scale,
                                  signal.localPosition.dx,
                                  width,
                                );
                              });
                        default:
                          break;
                      }
                    },
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        RepaintBoundary(
                          child: CustomPaint(
                            painter: _WaveformPainter(
                              columns: columns,
                              viewStartMs: _viewStart,
                              viewEndMs: _viewEnd,
                              startMs: widget.startMs,
                              endMs: widget.endMs,
                              wave: scheme.onSurface,
                              accent: accent,
                              ink: scheme.onSurface,
                              others: widget.others,
                              selection: widget.selecting,
                            ),
                            child: const SizedBox.expand(),
                          ),
                        ),
                        RepaintBoundary(
                          child: ValueListenableBuilder<int?>(
                            valueListenable: widget.playhead ?? _noPlayhead,
                            builder: (context, playhead, _) => CustomPaint(
                              painter: _PlayheadPainter(
                                viewStartMs: _viewStart,
                                viewEndMs: _viewEnd,
                                playheadMs: playhead,
                                playheadColor: scheme.error,
                              ),
                              child: const SizedBox.expand(),
                            ),
                          ),
                        ),
                        if (widget.selecting || widget.placedMs != null)
                          RepaintBoundary(
                            child: CustomPaint(
                              painter: _HandlePainter(
                                viewStartMs: _viewStart,
                                viewEndMs: _viewEnd,
                                startMs: widget.selecting
                                    ? widget.startMs
                                    : widget.placedMs!,
                                endMs: widget.selecting
                                    ? widget.endMs
                                    : widget.placedMs!,
                                accent: accent,
                                active: _dragging,
                              ),
                              child: const SizedBox.expand(),
                            ),
                          ),
                        if (widget.cursorMs != null)
                          RepaintBoundary(
                            child: CustomPaint(
                              painter: _CursorPainter(
                                viewStartMs: _viewStart,
                                viewEndMs: _viewEnd,
                                cursorMs: widget.cursorMs!,
                                color: scheme.primary,
                              ),
                              child: const SizedBox.expand(),
                            ),
                          ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
        if (widget.envelope == null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(context.tr('Analyse the episode to see its waveform.')),
          ),
        if (widget.onPlaceCursor != null && widget.cursorMs == null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              context.tr('Tap the waveform to place the playback cursor.'),
            ),
          ),
        Row(
          children: [
            Text(
              _clock(_viewStart),
              style: Theme.of(context).textTheme.labelMedium,
            ),
            const Spacer(),
            IconButton(
              tooltip: context.tr('Zoom out'),
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.zoom_out),
              onPressed: () => _zoom(2),
            ),
            IconButton(
              tooltip: context.tr('Zoom in'),
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.zoom_in),
              onPressed: () => _zoom(0.5),
            ),
            const Spacer(),
            Text(
              _clock(_viewEnd),
              style: Theme.of(context).textTheme.labelMedium,
            ),
          ],
        ),
        if ((widget.preview ?? widget.selecting) ||
            (widget.playing && widget.onStop != null) ||
            _resumeVisible ||
            (widget.onPlaceCursor != null && widget.cursorMs != null))
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (widget.preview ?? widget.selecting)
                  FilledButton.tonalIcon(
                    icon: const Icon(Icons.play_arrow),
                    label: Text(context.tr('Preview')),
                    onPressed: () =>
                        widget.onListen(widget.startMs, widget.endMs),
                  ),
                if (widget.onPlaceCursor != null && widget.cursorMs != null)
                  FilledButton.tonalIcon(
                    key: const Key('segment-play-from-cursor'),
                    icon: const Icon(Icons.play_arrow),
                    label: Text(context.tr('Play from cursor')),
                    onPressed: () =>
                        widget.onListen(widget.cursorMs!, widget.durationMs),
                  ),
                if (_resumeVisible)
                  FilledButton.tonalIcon(
                    key: const Key('segment-resume-playback'),
                    icon: const Icon(Icons.play_arrow),
                    label: Text(context.tr('Resume')),
                    onPressed: () {
                      final fromMs = _resumeMs;
                      if (fromMs == null) return;
                      widget.onListen(fromMs, widget.endMs);
                    },
                  ),
                if (widget.playing && widget.onStop != null)
                  FilledButton.tonalIcon(
                    key: const Key('segment-stop-playback'),
                    icon: const Icon(Icons.stop),
                    label: Text(context.tr('Stop')),
                    onPressed: widget.onStop,
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Heure d’une coupe, à la milliseconde.
String passageClock(int ms) {
  final millis = (ms % 1000).toString().padLeft(3, '0');
  return '${formatClock(Duration(milliseconds: ms))}.$millis';
}

String _clock(int ms) => passageClock(ms);

/// Une borne : heure à la milliseconde, pas de 1 ms et de 0,5 s.
class BoundControls extends StatelessWidget {
  const BoundControls({
    super.key,
    required this.id,
    required this.label,
    required this.valueMs,
    required this.onStep,
    required this.onListen,
    this.onHere,
  });

  /// `start` ou `end`, pour les clés des boutons.
  final String id;
  final String label;
  final int valueMs;
  final ValueChanged<int> onStep;
  final VoidCallback onListen;

  /// Pose la borne à la position de lecture. Sans elle, pas de bouton.
  final VoidCallback? onHere;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      children: [
        Row(
          children: [
            Text(label),
            const SizedBox(width: 12),
            Text(_clock(valueMs), style: theme.textTheme.labelLarge),
            const Spacer(),
            if (onHere != null)
              IconButton(
                key: Key('$id-here'),
                tooltip: context.tr('Set to the playback position'),
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.my_location),
                onPressed: onHere,
              ),
            IconButton(
              tooltip: context.tr('Listen around the cut'),
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.hearing),
              onPressed: onListen,
            ),
          ],
        ),
        Row(
          children: [
            Text('1 ms', style: Theme.of(context).textTheme.labelSmall),
            _BoundStep(
              id: '$id-minus-ms',
              tooltip: context.tr('1 ms earlier'),
              icon: Icons.remove,
              onPressed: () => onStep(-1),
            ),
            _BoundStep(
              id: '$id-plus-ms',
              tooltip: context.tr('1 ms later'),
              icon: Icons.add,
              onPressed: () => onStep(1),
            ),
            const Spacer(),
            Text(
              InterfaceLocale.maybeOf(context)?.languageCode == 'en'
                  ? '0.5 s'
                  : '0,5 s',
              style: Theme.of(context).textTheme.labelSmall,
            ),
            _BoundStep(
              id: '$id-minus',
              tooltip: context.tr('0.5 s earlier'),
              icon: Icons.remove,
              onPressed: () => onStep(-boundaryStepMs),
            ),
            _BoundStep(
              id: '$id-plus',
              tooltip: context.tr('0.5 s later'),
              icon: Icons.add,
              onPressed: () => onStep(boundaryStepMs),
            ),
          ],
        ),
      ],
    );
  }
}

class _BoundStep extends StatelessWidget {
  const _BoundStep({
    required this.id,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String id;
  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      key: Key(id),
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      onPressed: onPressed,
      icon: Icon(icon),
    );
  }
}

double _xInView(int ms, int viewStartMs, int viewEndMs, double width) {
  return (ms - viewStartMs) / (viewEndMs - viewStartMs) * width;
}

class _WaveformPainter extends CustomPainter {
  const _WaveformPainter({
    required this.columns,
    required this.viewStartMs,
    required this.viewEndMs,
    required this.startMs,
    required this.endMs,
    required this.wave,
    required this.accent,
    required this.ink,
    required this.others,
    required this.selection,
  });

  final List<WaveColumn> columns;
  final int viewStartMs;
  final int viewEndMs;
  final int startMs;
  final int endMs;
  final Color wave;
  final Color accent;
  final Color ink;
  final List<WaveformSpan> others;
  final bool selection;

  double _x(int ms, Size size) {
    return _xInView(ms, viewStartMs, viewEndMs, size.width);
  }

  @override
  void paint(Canvas canvas, Size size) {
    for (final span in others) {
      final spanLeft = _x(span.startMs, size);
      final spanRight = _x(span.endMs, size);
      if (spanRight <= 0 || spanLeft >= size.width) continue;
      final band = Rect.fromLTRB(
        spanLeft.clamp(0.0, size.width),
        0,
        spanRight.clamp(0.0, size.width),
        size.height,
      );
      canvas.drawRect(
        band,
        Paint()..color = span.color.withValues(alpha: 0.22),
      );
      canvas.drawRect(
        Rect.fromLTWH(band.left, 0, band.width, 3),
        Paint()..color = span.color,
      );
    }
    final left = selection ? _x(startMs, size).clamp(0.0, size.width) : 1.0;
    final right = selection ? _x(endMs, size).clamp(0.0, size.width) : 0.0;
    if (selection) {
      canvas.drawRect(
        Rect.fromLTRB(left, 0, math.max(left, right), size.height),
        Paint()..color = accent.withValues(alpha: 0.16),
      );
    }
    final mid = size.height / 2;
    canvas.drawLine(
      Offset(0, mid),
      Offset(size.width, mid),
      Paint()..color = ink.withValues(alpha: 0.14),
    );
    if (columns.isNotEmpty) {
      final step = size.width / columns.length;
      for (var i = 0; i < columns.length; i++) {
        final x = i * step;
        final center = x + step * 0.4;
        final inside = center >= left && center <= right;
        final column = columns[i];
        final peak = Paint()
          ..color = wave.withValues(alpha: inside ? 0.38 : 0.16);
        final rms = Paint()
          ..color = (inside ? accent : wave).withValues(
            alpha: inside ? 0.95 : 0.34,
          );
        final p = column.peak * (mid - 8);
        final r = column.rms * (mid - 8);
        canvas.drawRect(
          Rect.fromLTRB(x, mid - p, x + step * 0.72, mid + p),
          peak,
        );
        canvas.drawRect(
          Rect.fromLTRB(x, mid - r, x + step * 0.72, mid + r),
          rms,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_WaveformPainter old) {
    return old.columns != columns ||
        old.viewStartMs != viewStartMs ||
        old.viewEndMs != viewEndMs ||
        old.startMs != startMs ||
        old.endMs != endMs ||
        old.accent != accent ||
        old.wave != wave ||
        old.selection != selection ||
        !_sameWaveSpans(old.others, others);
  }
}

/// Tête de lecture, au-dessus de l’onde déjà peinte.
class _PlayheadPainter extends CustomPainter {
  const _PlayheadPainter({
    required this.viewStartMs,
    required this.viewEndMs,
    required this.playheadMs,
    required this.playheadColor,
  });

  final int viewStartMs;
  final int viewEndMs;
  final int? playheadMs;
  final Color playheadColor;

  @override
  void paint(Canvas canvas, Size size) {
    final play = playheadMs;
    if (play == null) return;
    final x = _xInView(play, viewStartMs, viewEndMs, size.width);
    if (x < 0 || x > size.width) return;
    canvas.drawLine(
      Offset(x, 0),
      Offset(x, size.height),
      Paint()
        ..color = playheadColor
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_PlayheadPainter old) {
    return old.viewStartMs != viewStartMs ||
        old.viewEndMs != viewEndMs ||
        old.playheadMs != playheadMs ||
        old.playheadColor != playheadColor;
  }
}

class _CursorPainter extends CustomPainter {
  const _CursorPainter({
    required this.viewStartMs,
    required this.viewEndMs,
    required this.cursorMs,
    required this.color,
  });

  final int viewStartMs;
  final int viewEndMs;
  final int cursorMs;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final x = _xInView(cursorMs, viewStartMs, viewEndMs, size.width);
    if (x < 0 || x > size.width) return;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2;
    canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    final tip = Path()
      ..moveTo(x - 6, 0)
      ..lineTo(x + 6, 0)
      ..lineTo(x, 8)
      ..close();
    canvas.drawPath(tip, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_CursorPainter old) {
    return old.viewStartMs != viewStartMs ||
        old.viewEndMs != viewEndMs ||
        old.cursorMs != cursorMs ||
        old.color != color;
  }
}

class _HandlePainter extends CustomPainter {
  const _HandlePainter({
    required this.viewStartMs,
    required this.viewEndMs,
    required this.startMs,
    required this.endMs,
    required this.accent,
    required this.active,
  });

  final int viewStartMs;
  final int viewEndMs;
  final int startMs;
  final int endMs;
  final Color accent;
  final _Handle? active;

  void _handle(Canvas canvas, Size size, int ms, bool active) {
    final x = _xInView(ms, viewStartMs, viewEndMs, size.width);
    if (x < -16 || x > size.width + 16) return;
    canvas.drawLine(
      Offset(x, 0),
      Offset(x, size.height),
      Paint()
        ..color = accent
        ..strokeWidth = active ? 3 : 2,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    _handle(canvas, size, startMs, active == _Handle.start);
    _handle(canvas, size, endMs, active == _Handle.end);
  }

  @override
  bool shouldRepaint(_HandlePainter old) {
    return old.viewStartMs != viewStartMs ||
        old.viewEndMs != viewEndMs ||
        old.startMs != startMs ||
        old.endMs != endMs ||
        old.accent != accent ||
        old.active != active;
  }
}

bool _sameWaveSpans(List<WaveformSpan> a, List<WaveformSpan> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i].startMs != b[i].startMs ||
        a[i].endMs != b[i].endMs ||
        a[i].color != b[i].color) {
      return false;
    }
  }
  return true;
}
