import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';

class VirtualMousePad extends StatefulWidget {
  final FFI ffi;

  const VirtualMousePad({super.key, required this.ffi});

  @override
  State<VirtualMousePad> createState() => _VirtualMousePadState();
}

enum _MouseZone { none, center, left, right, topPin, wheel, close }

class _VirtualMousePadState extends State<VirtualMousePad> {
  static const double _padSize = 210.0;
  static const double _padScale = _padSize / 172.0;
  static const double _miniSize = 56.0;
  static const Duration _idleDuration = Duration(seconds: 6);

  final ValueNotifier<Offset?> _posNotifier = ValueNotifier<Offset?>(null);
  Offset? _pos;
  Offset? _lastSentTip;
  bool _expanded = false;
  bool _leftDown = false;
  bool _rightDown = false;
  bool _pinned = false;
  bool _wheelActive = false;
  _MouseZone _activeZone = _MouseZone.none;
  double _wheelAccum = 0.0;
  double _leftDragDist = 0.0;
  bool _leftDragging = false;
  double _edgePanDirX = 0.0;
  double _edgePanDirY = 0.0;
  Future<void> _mouseQueue = Future.value();
  Timer? _idleTimer;
  Timer? _leftDragTimer;
  Timer? _trailingMoveTimer;
  Timer? _edgePanTimer;

  InputModel get _input => widget.ffi.inputModel;
  CursorModel get _cursor => widget.ffi.cursorModel;

  @override
  void initState() {
    super.initState();
    _input.virtualMouseActive = _expanded;
    _resetIdleTimer();
  }

  @override
  void dispose() {
    _input.virtualMouseActive = false;
    _idleTimer?.cancel();
    _leftDragTimer?.cancel();
    _trailingMoveTimer?.cancel();
    _edgePanTimer?.cancel();
    if (_leftDown) {
      _input.tapUp(MouseButtons.left);
    }
    if (_rightDown) {
      _input.tapUp(MouseButtons.right);
    }
    _posNotifier.dispose();
    super.dispose();
  }

  void _resetIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = Timer(_idleDuration, () {
      if (mounted &&
          _expanded &&
          !_leftDown &&
          !_rightDown &&
          !_pinned &&
          !_wheelActive) {
        _collapseToMini();
      }
    });
  }

  void _collapseToMini() {
    final screen = MediaQuery.of(context).size;
    final cur = _pos ?? Offset.zero;
    final cx = cur.dx + (_padSize - _miniSize) * 0.5;
    final cy = cur.dy + (_padSize - _miniSize) * 0.5;
    final nx =
        cx.clamp(0.0, math.max(0.0, screen.width - _miniSize)).toDouble();
    final ny =
        cy.clamp(0.0, math.max(0.0, screen.height - _miniSize)).toDouble();
    _pos = Offset(nx, ny);
    _posNotifier.value = _pos;
    _input.virtualMouseActive = false;
    setState(() => _expanded = false);
  }

  void _expandFromMini() {
    final screen = MediaQuery.of(context).size;
    final cur = _pos ?? Offset.zero;
    final ex = cur.dx - (_padSize - _miniSize) * 0.5;
    final ey = cur.dy - (_padSize - _miniSize) * 0.5;
    final nx =
        ex.clamp(0.0, math.max(0.0, screen.width - _padSize)).toDouble();
    final ny =
        ey.clamp(0.0, math.max(0.0, screen.height - _padSize)).toDouble();
    _pos = Offset(nx, ny);
    _posNotifier.value = _pos;
    _input.virtualMouseActive = true;
    setState(() => _expanded = true);
    _resetIdleTimer();
    _sendCursorTipNow();
  }

  void _ensureInitPos(Size screen) {
    if (_pos == null) {
      final w = _expanded ? _padSize : _miniSize;
      final h = _expanded ? _padSize : _miniSize;
      _pos = Offset(
        (screen.width - w - 18).clamp(0.0, screen.width).toDouble(),
        ((screen.height - h) * 0.62).clamp(0.0, screen.height).toDouble(),
      );
      _posNotifier.value = _pos;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _sendCursorTipNow();
      });
    }
  }

  Offset _globalTip() {
    final screen = MediaQuery.of(context).size;
    final pos = _pos ?? Offset.zero;
    if (_expanded) {
      return Offset(
        (pos.dx + 22.0 * _padScale).clamp(0.0, screen.width).toDouble(),
        (pos.dy + 16.0 * _padScale).clamp(0.0, screen.height).toDouble(),
      );
    }
    return Offset(
      (pos.dx - 10.0).clamp(0.0, screen.width).toDouble(),
      (pos.dy + 10.0).clamp(0.0, screen.height).toDouble(),
    );
  }

  Future<void> _moveCursorToTipAsync({bool force = false}) async {
    if (_pinned) return;
    final tip = _globalTip();
    final canvas = widget.ffi.canvasModel;
    final rect = widget.ffi.ffiModel.rect;
    if (rect != null && canvas.scale > 0) {
      final adjust = canvas.getAdjustY();
      final rawX = (tip.dx - canvas.x) / canvas.scale;
      final rawY = (tip.dy - canvas.y - adjust) / canvas.scale;
      final cx =
          rawX.clamp(rect.left, math.max(rect.left, rect.right - 1)).toDouble();
      final cy =
          rawY.clamp(rect.top, math.max(rect.top, rect.bottom - 1)).toDouble();
      final remotePt = Offset(cx, cy);
      if (!force &&
          _lastSentTip != null &&
          (_lastSentTip! - remotePt).distance < 0.5) {
        return;
      }
      _lastSentTip = remotePt;
      _cursor.moveLocal(tip.dx, tip.dy, adjust: adjust);
      await _input.moveMouse(cx, cy);
      return;
    }
    await _cursor.move(tip.dx, tip.dy);
  }

  void _sendCursorTipNow({bool force = false}) {
    if (_pinned) return;
    final canvas = widget.ffi.canvasModel;
    canvas.suppressAutoPan = true;
    unawaited(_moveCursorToTipAsync(force: force).whenComplete(() {
      canvas.suppressAutoPan = false;
    }));
  }

  void _moveCursorToMouseTip() {
    if (_pinned) return;
    _trailingMoveTimer?.cancel();
    _sendCursorTipNow();
  }

  void _panCanvasAtEdge(double panDx, double panDy) {
    final canvas = widget.ffi.canvasModel;
    final img = widget.ffi.imageModel.image;
    if (img == null) {
      _cursor.updatePan(Offset(panDx, panDy), _globalTip(), false);
      return;
    }
    final scale = canvas.scale;
    final tip = _globalTip();
    final imgW = img.width * scale;
    final imgH = img.height * scale;

    if (panDx != 0.0) {
      final targetX = canvas.x - panDx;
      final minX = tip.dx - imgW;
      final maxX = tip.dx;
      final clampedX =
          targetX.clamp(math.min(minX, canvas.x), math.max(maxX, canvas.x));
      final actualDx = clampedX - canvas.x;
      if (actualDx != 0.0) {
        canvas.panX(actualDx);
      }
    }
    if (panDy != 0.0) {
      final targetY = canvas.y - panDy;
      final minY = tip.dy - imgH;
      final maxY = tip.dy;
      final clampedY =
          targetY.clamp(math.min(minY, canvas.y), math.max(maxY, canvas.y));
      final actualDy = clampedY - canvas.y;
      if (actualDy != 0.0) {
        canvas.panY(actualDy);
      }
    }
  }

  void _stopEdgePanTimer() {
    _edgePanDirX = 0.0;
    _edgePanDirY = 0.0;
    _edgePanTimer?.cancel();
    _edgePanTimer = null;
  }

  void _syncEdgePanTimer(double dirX, double dirY) {
    _edgePanDirX = dirX;
    _edgePanDirY = dirY;
    if (dirX == 0.0 && dirY == 0.0) {
      _edgePanTimer?.cancel();
      _edgePanTimer = null;
      return;
    }
    if (_edgePanTimer != null) return;
    // Smooth 60fps edge auto-pan when dragging cursor tip near screen border.
    _edgePanTimer = Timer.periodic(const Duration(milliseconds: 16), (_) {
      if (!mounted || _pinned || (_edgePanDirX == 0.0 && _edgePanDirY == 0.0)) {
        _stopEdgePanTimer();
        return;
      }
      const step = 14.0;
      _panCanvasAtEdge(_edgePanDirX * step, _edgePanDirY * step);
      _sendCursorTipNow(force: true);
    });
  }

  void _updatePos(Offset delta, Size screen) {
    final cur = _pos ?? Offset.zero;
    final size = _expanded ? _padSize : _miniSize;
    final maxX = math.max(0.0, screen.width - size);
    final maxY = math.max(0.0, screen.height - size);

    var nx = cur.dx + delta.dx;
    var ny = cur.dy + delta.dy;
    var panDx = 0.0;
    var panDy = 0.0;
    var edgeDirX = 0.0;
    var edgeDirY = 0.0;

    if (nx >= maxX) {
      panDx = nx - maxX;
      nx = maxX;
      edgeDirX = 1.0;
    } else if (nx <= 0.0) {
      panDx = nx;
      nx = 0.0;
      edgeDirX = -1.0;
    }

    if (ny >= maxY) {
      panDy = ny - maxY;
      ny = maxY;
      edgeDirY = 1.0;
    } else if (ny <= 0.0) {
      panDy = ny;
      ny = 0.0;
      edgeDirY = -1.0;
    }

    _pos = Offset(nx, ny);
    _posNotifier.value = _pos;

    // Also auto-pan smoothly when the cursor tip approaches any screen edge while dragging.
    final tip = _globalTip();
    const edgeMargin = 28.0;
    if (edgeDirX == 0.0) {
      if (tip.dx <= edgeMargin && delta.dx < 0) {
        edgeDirX = -1.0;
      } else if (tip.dx >= screen.width - edgeMargin && delta.dx > 0) {
        edgeDirX = 1.0;
      }
    }
    if (edgeDirY == 0.0) {
      if (tip.dy <= edgeMargin && delta.dy < 0) {
        edgeDirY = -1.0;
      } else if (tip.dy >= screen.height - edgeMargin && delta.dy > 0) {
        edgeDirY = 1.0;
      }
    }

    _syncEdgePanTimer(edgeDirX, edgeDirY);
    if (panDx != 0.0 || panDy != 0.0) {
      _panCanvasAtEdge(panDx, panDy);
      _sendCursorTipNow(force: true);
    } else {
      _moveCursorToMouseTip();
    }
  }

  void _enqueueMouse(Future<void> Function() task) {
    _mouseQueue = _mouseQueue.then((_) async {
      final canvas = widget.ffi.canvasModel;
      canvas.suppressAutoPan = true;
      try {
        await task();
      } finally {
        canvas.suppressAutoPan = false;
      }
    }).catchError((_) {});
  }

  _MouseZone _hitTestExpanded(Offset local) {
    final p = local / _padScale;
    if ((p - const Offset(140, 31)).distance <= 20) {
      return _MouseZone.close;
    }
    if ((p - const Offset(86, 38.5)).distance <= 18) {
      return _MouseZone.topPin;
    }
    if ((p - const Offset(86, 133.5)).distance <= 18) {
      return _MouseZone.wheel;
    }
    const center = Offset(86.0, 86.0);
    final v = p - center;
    final dist = v.distance;
    if (dist <= 30) {
      return _MouseZone.center;
    }
    if (dist >= 30 && dist <= 70) {
      final deg = math.atan2(v.dy, v.dx) * 180.0 / math.pi;
      if (deg >= -56 && deg <= 56) {
        return _MouseZone.right;
      }
      if (deg >= 124 || deg <= -124) {
        return _MouseZone.left;
      }
    }
    if (dist <= 82) {
      return _MouseZone.center;
    }
    return _MouseZone.none;
  }

  void _togglePin() {
    setState(() {
      _pinned = !_pinned;
      _input.virtualMouseActive = _expanded && !_pinned;
    });
    if (!_pinned) {
      _trailingMoveTimer?.cancel();
      _sendCursorTipNow();
    }
  }

  void _releaseAllButtons() {
    _leftDragTimer?.cancel();
    _trailingMoveTimer?.cancel();
    _stopEdgePanTimer();
    if (_leftDown) {
      _leftDragging = false;
      _leftDragDist = 0.0;
      setState(() => _leftDown = false);
      _enqueueMouse(() => _input.tapUp(MouseButtons.left));
    }
    if (_rightDown) {
      setState(() => _rightDown = false);
      _enqueueMouse(() => _input.tapUp(MouseButtons.right));
    }
    if (_wheelActive) {
      setState(() => _wheelActive = false);
      _wheelAccum = 0.0;
    }
    _activeZone = _MouseZone.none;
  }

  Widget _buildExpandedPad(Size screen) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {},
      onDoubleTap: () {},
      onLongPress: () {},
      onPanStart: (_) {},
      onPanUpdate: (_) {},
      onPanEnd: (_) {},
      child: SizedBox(
        width: _padSize,
        height: _padSize,
        child: Listener(
          behavior: HitTestBehavior.opaque,
        onPointerDown: (e) {
          final zone = _hitTestExpanded(e.localPosition);
          if (zone == _MouseZone.none) return;
          _resetIdleTimer();
          _activeZone = zone;

          switch (zone) {
            case _MouseZone.close:
              _pinned = false;
              _collapseToMini();
              break;
            case _MouseZone.topPin:
              _togglePin();
              break;
            case _MouseZone.center:
              if (!_pinned) {
                _trailingMoveTimer?.cancel();
                _sendCursorTipNow();
              }
              break;
            case _MouseZone.left:
              _leftDragTimer?.cancel();
              _leftDragging = false;
              _leftDragDist = 0.0;
              _leftDragTimer = Timer(const Duration(milliseconds: 120), () {
                if (mounted && _leftDown) {
                  _leftDragging = true;
                }
              });
              setState(() => _leftDown = true);
              _enqueueMouse(() async {
                if (!_pinned) {
                  _trailingMoveTimer?.cancel();
                  await _moveCursorToTipAsync();
                }
                await _input.tapDown(MouseButtons.left);
              });
              break;
            case _MouseZone.right:
              setState(() => _rightDown = true);
              _enqueueMouse(() async {
                if (!_pinned) {
                  _trailingMoveTimer?.cancel();
                  await _moveCursorToTipAsync();
                }
                await _input.tapDown(MouseButtons.right);
              });
              break;
            case _MouseZone.wheel:
              _wheelAccum = 0.0;
              setState(() => _wheelActive = true);
              break;
            case _MouseZone.none:
              break;
          }
        },
        onPointerMove: (e) {
          if (_activeZone == _MouseZone.none) return;
          _resetIdleTimer();
          switch (_activeZone) {
            case _MouseZone.center:
              if (e.delta != Offset.zero) {
                if (_pinned) {
                  _cursor.updatePan(e.delta, e.localPosition, false);
                } else {
                  _updatePos(e.delta, screen);
                }
              }
              break;
            case _MouseZone.left:
              if (!_leftDown || e.delta == Offset.zero) return;
              _leftDragDist += e.delta.distance;
              if (!_leftDragging && _leftDragDist >= 4.0) {
                _leftDragging = true;
              }
              if (_leftDragging) {
                if (_pinned) {
                  _cursor.updatePan(e.delta, e.localPosition, false);
                } else {
                  _updatePos(e.delta, screen);
                }
              }
              break;
            case _MouseZone.wheel:
              _wheelAccum += e.delta.dy;
              while (_wheelAccum.abs() >= 4) {
                final step = _wheelAccum > 0 ? -1 : 1;
                _wheelAccum += _wheelAccum > 0 ? -4.0 : 4.0;
                _enqueueMouse(() async {
                  if (!_pinned) await _moveCursorToTipAsync();
                  await _input.scroll(step);
                });
              }
              break;
            default:
              break;
          }
        },
        onPointerUp: (_) => _releaseAllButtons(),
        onPointerCancel: (_) => _releaseAllButtons(),
        child: CustomPaint(
          size: const Size(_padSize, _padSize),
          painter: _AwesunMousePainter(
            leftDown: _leftDown,
            rightDown: _rightDown,
            pinned: _pinned,
            wheelActive: _wheelActive,
          ),
        ),
      ),
    ),
    );
  }

  Widget _buildMiniButton(Size screen) {
    var moved = false;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {},
      onPanStart: (_) {},
      onPanUpdate: (_) {},
      onPanEnd: (_) {},
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (_) => moved = false,
        onPointerMove: (e) {
          if (e.delta.distance > 0.5) moved = true;
          _updatePos(e.delta, screen);
        },
        onPointerUp: (_) {
          _stopEdgePanTimer();
          if (!moved) _expandFromMini();
        },
        onPointerCancel: (_) => _stopEdgePanTimer(),
      child: SizedBox(
        width: _miniSize,
        height: _miniSize,
        child: CustomPaint(
          size: const Size(_miniSize, _miniSize),
          painter: const _MiniMouseIconPainter(),
        ),
      ),
    ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.of(context).size;
    _ensureInitPos(screen);

    final child =
        _expanded ? _buildExpandedPad(screen) : _buildMiniButton(screen);
    final padW = _expanded ? _padSize : _miniSize;
    final padH = _expanded ? _padSize : _miniSize;

    return ValueListenableBuilder<Offset?>(
      valueListenable: _posNotifier,
      builder: (_, pos, w) {
        final p = pos ?? _pos!;
        return Positioned(
          left: p.dx,
          top: p.dy,
          width: padW,
          height: padH,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: 0,
                top: 0,
                width: padW,
                height: padH,
                child: w!,
              ),
              if (_expanded && !_pinned)
                const Positioned(
                  left: 22.0 * _padScale,
                  top: 16.0 * _padScale,
                  child: IgnorePointer(
                    child: CustomPaint(
                      size: Size(16, 20),
                      painter: _CursorArrowPainter(),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
      child: child,
    );
  }
}

class _CursorArrowPainter extends CustomPainter {
  const _CursorArrowPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(0, 13)
      ..lineTo(3.2, 10.1)
      ..lineTo(5.6, 15.2)
      ..lineTo(7.6, 14.2)
      ..lineTo(5.2, 9.2)
      ..lineTo(9.4, 9.2)
      ..close();

    canvas.drawShadow(path, Colors.black.withOpacity(0.55), 2.0, false);
    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.black
        ..style = PaintingStyle.fill,
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _MiniMouseIconPainter extends CustomPainter {
  const _MiniMouseIconPainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    final s = size.width / 46.0;
    canvas.translate(size.width * 0.5, size.height * 0.5);
    canvas.scale(s, s);
    canvas.rotate(-42 * math.pi / 180);

    final stroke = Paint()
      ..color = Colors.white.withOpacity(0.95)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.65
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    // Tilted oval mouse outline (14x20)
    final bodyRect = RRect.fromRectAndRadius(
      const Rect.fromLTWH(-7, -10, 14, 20),
      const Radius.circular(7),
    );
    canvas.drawRRect(bodyRect, stroke);

    // Horizontal separator between upper buttons and lower body
    canvas.drawLine(const Offset(-6.7, -2.0), const Offset(6.7, -2.0), stroke);

    // Vertical split between left and right button
    canvas.drawLine(const Offset(0, -10), const Offset(0, -2.0), stroke);

    // Scroll wheel dot in the upper split
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(-1.1, -7.2, 2.2, 3.6),
        const Radius.circular(1.1),
      ),
      Paint()..color = Colors.white.withOpacity(0.95),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _AwesunMousePainter extends CustomPainter {
  final bool leftDown;
  final bool rightDown;
  final bool pinned;
  final bool wheelActive;

  const _AwesunMousePainter({
    required this.leftDown,
    required this.rightDown,
    required this.pinned,
    required this.wheelActive,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 172.0;
    canvas.save();
    canvas.scale(s, s);
    const center = Offset(86.0, 86.0);

    final baseColor = const Color(0xFFE5E7EB).withOpacity(0.86);
    final activeColor = const Color(0xFFEF4444).withOpacity(0.55);
    final pinActiveColor = const Color(0xFF3B82F6).withOpacity(0.88);
    final strokePaint = Paint()
      ..color = Colors.white.withOpacity(0.75)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4;

    // 1. Center move circle (r=28)
    final centerPaint = Paint()
      ..color = pinned
          ? const Color(0xFFDBEAFE).withOpacity(0.90)
          : baseColor
      ..style = PaintingStyle.fill;
    canvas.drawCircle(center, 28, centerPaint);
    canvas.drawCircle(center, 28, strokePaint);

    // 2. Left crescent (138 deg to 222 deg, balanced 8px gap)
    _drawCrescent(
      canvas,
      center,
      innerR: 36,
      outerR: 59,
      startAngle: 138 * math.pi / 180,
      sweepAngle: 84 * math.pi / 180,
      fillColor: leftDown ? activeColor : baseColor,
      strokePaint: strokePaint,
    );

    // 3. Right crescent (-42 deg to +42 deg, balanced 8px gap)
    _drawCrescent(
      canvas,
      center,
      innerR: 36,
      outerR: 59,
      startAngle: -42 * math.pi / 180,
      sweepAngle: 84 * math.pi / 180,
      fillColor: rightDown ? activeColor : baseColor,
      strokePaint: strokePaint,
    );

    // 4. Top small circle (Pin virtual mouse in place — clean plain dot)
    const topPos = Offset(86, 38.5);
    canvas.drawCircle(
      topPos,
      12.5,
      Paint()..color = pinned ? pinActiveColor : baseColor,
    );
    canvas.drawCircle(topPos, 12.5, strokePaint);

    // 5. Bottom small circle (Scroll wheel with horizontal ridges)
    const botPos = Offset(86, 133.5);
    canvas.drawCircle(
      botPos,
      12.5,
      Paint()..color = wheelActive ? activeColor : baseColor,
    );
    canvas.drawCircle(botPos, 12.5, strokePaint);
    final ridgePaint = Paint()
      ..color = const Color(0xFF4B5563).withOpacity(0.85)
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    for (final dy in [-4.5, -1.5, 1.5, 4.5]) {
      canvas.drawLine(
        Offset(botPos.dx - 5.8, botPos.dy + dy),
        Offset(botPos.dx + 5.8, botPos.dy + dy),
        ridgePaint,
      );
    }

    // 6. Top-right (x) collapse button: red border + red X
    const closePos = Offset(140, 31);
    final closeStroke = Paint()
      ..color = const Color(0xFFEF4444).withOpacity(0.85)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.25;
    canvas.drawCircle(closePos, 10.0, closeStroke);
    final xPaint = Paint()
      ..color = const Color(0xFFEF4444)
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(closePos + const Offset(-3.2, -3.2),
        closePos + const Offset(3.2, 3.2), xPaint);
    canvas.drawLine(closePos + const Offset(3.2, -3.2),
        closePos + const Offset(-3.2, 3.2), xPaint);
    canvas.restore();
  }

  void _drawCrescent(
    Canvas canvas,
    Offset center, {
    required double innerR,
    required double outerR,
    required double startAngle,
    required double sweepAngle,
    required Color fillColor,
    required Paint strokePaint,
  }) {
    final midR = (innerR + outerR) * 0.5;
    final thickness = outerR - innerR;
    final paint = Paint()
      ..color = fillColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = thickness
      ..strokeCap = StrokeCap.round;

    canvas.drawArc(
      Rect.fromCircle(center: center, radius: midR),
      startAngle,
      sweepAngle,
      false,
      paint,
    );

    final highlight = Paint()
      ..color = strokePaint.color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: outerR - 0.5),
      startAngle,
      sweepAngle,
      false,
      highlight,
    );
  }

  @override
  bool shouldRepaint(covariant _AwesunMousePainter oldDelegate) =>
      oldDelegate.leftDown != leftDown ||
      oldDelegate.rightDown != rightDown ||
      oldDelegate.pinned != pinned ||
      oldDelegate.wheelActive != wheelActive;
}
