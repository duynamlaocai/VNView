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
  static const double _padSize = 172.0;
  static const double _miniSize = 46.0;
  static const Duration _idleDuration = Duration(seconds: 6);

  final ValueNotifier<Offset?> _posNotifier = ValueNotifier<Offset?>(null);
  Offset? _pos;
  Offset _edgePanOffset = Offset.zero;
  bool _expanded = true;
  bool _leftDown = false;
  bool _rightDown = false;
  bool _pinned = false;
  bool _wheelActive = false;
  _MouseZone _activeZone = _MouseZone.none;
  double _wheelAccum = 0.0;
  double _leftDragDist = 0.0;
  bool _leftDragging = false;
  Timer? _idleTimer;
  Timer? _leftDragTimer;
  Timer? _trailingMoveTimer;
  DateTime? _lastMoveSent;

  InputModel get _input => widget.ffi.inputModel;
  CursorModel get _cursor => widget.ffi.cursorModel;

  @override
  void initState() {
    super.initState();
    _resetIdleTimer();
  }

  @override
  void dispose() {
    _idleTimer?.cancel();
    _leftDragTimer?.cancel();
    _trailingMoveTimer?.cancel();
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
    _edgePanOffset = Offset.zero;
    _posNotifier.value = _pos;
    setState(() => _expanded = true);
    _resetIdleTimer();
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
    }
  }

  Offset _globalTip() {
    final screen = MediaQuery.of(context).size;
    final pos = _pos ?? Offset.zero;
    if (_expanded) {
      return Offset(
        (pos.dx + 6 + _edgePanOffset.dx).clamp(0.0, screen.width).toDouble(),
        (pos.dy + 6 + _edgePanOffset.dy).clamp(0.0, screen.height).toDouble(),
      );
    }
    return Offset(pos.dx - 10, pos.dy - 12);
  }

  void _sendCursorTipNow() {
    if (_pinned) return;
    _lastMoveSent = DateTime.now();
    final btns = _leftDown
        ? kPrimaryMouseButton
        : (_rightDown ? kSecondaryMouseButton : 0);
    _input.handleMouse(
      {'buttons': btns, 'type': 'mousemove'},
      _globalTip(),
    );
  }

  void _moveCursorToMouseTip() {
    if (_pinned) return;
    final now = DateTime.now();
    if (_lastMoveSent == null ||
        now.difference(_lastMoveSent!).inMilliseconds >= 8) {
      _trailingMoveTimer?.cancel();
      _sendCursorTipNow();
    } else {
      _trailingMoveTimer?.cancel();
      _trailingMoveTimer = Timer(const Duration(milliseconds: 8), () {
        if (mounted) _sendCursorTipNow();
      });
    }
  }

  void _updatePos(Offset delta, Size screen) {
    final cur = _pos ?? Offset.zero;
    if (!_expanded) {
      final nx = (cur.dx + delta.dx)
          .clamp(0.0, math.max(0.0, screen.width - _miniSize))
          .toDouble();
      final ny = (cur.dy + delta.dy)
          .clamp(0.0, math.max(0.0, screen.height - _miniSize))
          .toDouble();
      _pos = Offset(nx, ny);
      _posNotifier.value = _pos;
      _moveCursorToMouseTip();
      return;
    }

    final maxX = math.max(0.0, screen.width - _padSize);
    final maxY = math.max(0.0, screen.height - _padSize);
    var nx = cur.dx;
    var ny = cur.dy;
    var ex = _edgePanOffset.dx;
    var ey = _edgePanOffset.dy;
    var panDx = 0.0;
    var panDy = 0.0;

    // X axis: unwind _edgePanOffset first when moving opposite, else move pad, else overflow to edge/canvas pan
    if (delta.dx > 0) {
      if (ex < 0) {
        final absorb = math.min(delta.dx, -ex);
        ex += absorb;
        final rem = delta.dx - absorb;
        nx += rem;
      } else {
        nx += delta.dx;
      }
      if (nx > maxX) {
        final over = nx - maxX;
        nx = maxX;
        final maxEx = math.max(0.0, screen.width - (maxX + 6));
        if (ex + over <= maxEx) {
          ex += over;
        } else {
          panDx = (ex + over) - maxEx;
          ex = maxEx;
        }
      }
    } else if (delta.dx < 0) {
      if (ex > 0) {
        final absorb = math.min(-delta.dx, ex);
        ex -= absorb;
        final rem = delta.dx + absorb;
        nx += rem;
      } else {
        nx += delta.dx;
      }
      if (nx < 0.0) {
        final over = nx; // negative
        nx = 0.0;
        if (ex + over >= -6.0) {
          ex += over;
        } else {
          panDx = (ex + over) + 6.0;
          ex = -6.0;
        }
      }
    }

    // Y axis: same smooth edge + canvas pan behavior
    if (delta.dy > 0) {
      if (ey < 0) {
        final absorb = math.min(delta.dy, -ey);
        ey += absorb;
        final rem = delta.dy - absorb;
        ny += rem;
      } else {
        ny += delta.dy;
      }
      if (ny > maxY) {
        final over = ny - maxY;
        ny = maxY;
        final maxEy = math.max(0.0, screen.height - (maxY + 6));
        if (ey + over <= maxEy) {
          ey += over;
        } else {
          panDy = (ey + over) - maxEy;
          ey = maxEy;
        }
      }
    } else if (delta.dy < 0) {
      if (ey > 0) {
        final absorb = math.min(-delta.dy, ey);
        ey -= absorb;
        final rem = delta.dy + absorb;
        ny += rem;
      } else {
        ny += delta.dy;
      }
      if (ny < 0.0) {
        final over = ny; // negative
        ny = 0.0;
        if (ey + over >= -6.0) {
          ey += over;
        } else {
          panDy = (ey + over) + 6.0;
          ey = -6.0;
        }
      }
    }

    _pos = Offset(nx, ny);
    _edgePanOffset = Offset(ex, ey);
    _posNotifier.value = _pos;
    if (panDx != 0.0 || panDy != 0.0) {
      _cursor.updatePan(Offset(panDx, panDy), _globalTip(), false);
    } else {
      _moveCursorToMouseTip();
    }
  }

  _MouseZone _hitTestExpanded(Offset local) {
    if ((local - const Offset(140, 31)).distance <= 18) {
      return _MouseZone.close;
    }
    if ((local - const Offset(86, 38.5)).distance <= 17) {
      return _MouseZone.topPin;
    }
    if ((local - const Offset(86, 133.5)).distance <= 17) {
      return _MouseZone.wheel;
    }
    const center = Offset(_padSize * 0.5, _padSize * 0.5);
    final v = local - center;
    final dist = v.distance;
    if (dist <= 31) {
      return _MouseZone.center;
    }
    if (dist >= 34 && dist <= 63) {
      final deg = math.atan2(v.dy, v.dx) * 180.0 / math.pi;
      if (deg >= -48 && deg <= 48) {
        return _MouseZone.right;
      }
      if (deg >= 132 || deg <= -132) {
        return _MouseZone.left;
      }
    }
    return _MouseZone.none;
  }

  void _togglePin() {
    setState(() => _pinned = !_pinned);
    if (!_pinned) {
      _trailingMoveTimer?.cancel();
      _sendCursorTipNow();
    }
  }

  void _releaseAllButtons() {
    _leftDragTimer?.cancel();
    _trailingMoveTimer?.cancel();
    if (!_pinned) {
      _sendCursorTipNow();
    }
    if (_leftDown) {
      _leftDragging = false;
      _leftDragDist = 0.0;
      setState(() => _leftDown = false);
      _input.tapUp(MouseButtons.left);
    }
    if (_rightDown) {
      setState(() => _rightDown = false);
      _input.tapUp(MouseButtons.right);
    }
    if (_wheelActive) {
      setState(() => _wheelActive = false);
      _wheelAccum = 0.0;
    }
    _activeZone = _MouseZone.none;
  }

  Widget _buildExpandedPad(Size screen) {
    return SizedBox(
      width: _padSize,
      height: _padSize,
      child: Listener(
        behavior: HitTestBehavior.translucent,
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
              if (!_pinned) {
                _trailingMoveTimer?.cancel();
                _sendCursorTipNow();
              }
              _input.tapDown(MouseButtons.left);
              break;
            case _MouseZone.right:
              setState(() => _rightDown = true);
              if (!_pinned) {
                _trailingMoveTimer?.cancel();
                _sendCursorTipNow();
              }
              _input.tapDown(MouseButtons.right);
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
              if (_wheelAccum.abs() >= 6) {
                final step = _wheelAccum > 0 ? -1 : 1;
                _wheelAccum = 0.0;
                if (!_pinned) _sendCursorTipNow();
                _input.scroll(step);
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
    );
  }

  Widget _buildMiniButton(Size screen) {
    var moved = false;
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => moved = false,
      onPointerMove: (e) {
        if (e.delta.distance > 0.5) moved = true;
        _updatePos(e.delta, screen);
      },
      onPointerUp: (_) {
        if (!moved) _expandFromMini();
      },
      child: Container(
        width: _miniSize,
        height: _miniSize,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: const Color(0xFF3A414D).withOpacity(0.55),
          boxShadow: [
            BoxShadow(
              color: Colors.white.withOpacity(0.28),
              blurRadius: 12,
              spreadRadius: 1.5,
            ),
            BoxShadow(
              color: Colors.black.withOpacity(0.30),
              blurRadius: 6,
            ),
          ],
        ),
        child: CustomPaint(
          size: const Size(_miniSize, _miniSize),
          painter: const _MiniMouseIconPainter(),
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

    return ValueListenableBuilder<Offset?>(
      valueListenable: _posNotifier,
      builder: (_, pos, w) {
        final p = pos ?? _pos!;
        return Positioned(
          left: p.dx,
          top: p.dy,
          child: w!,
        );
      },
      child: child,
    );
  }
}

class _MiniMouseIconPainter extends CustomPainter {
  const _MiniMouseIconPainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.translate(size.width * 0.5, size.height * 0.5);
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
    final center = Offset(size.width * 0.5, size.height * 0.5);

    final baseColor = const Color(0xFFE5E7EB).withOpacity(0.86);
    final activeColor = const Color(0xFF3B82F6).withOpacity(0.92);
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
      Paint()..color = pinned ? activeColor : baseColor,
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

    // 6. Top-right (x) collapse button: NO fill, thin & translucent border + x
    const closePos = Offset(140, 31);
    final closeStroke = Paint()
      ..color = Colors.white.withOpacity(0.28)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.85;
    canvas.drawCircle(closePos, 10.0, closeStroke);
    final xPaint = Paint()
      ..color = Colors.white.withOpacity(0.45)
      ..strokeWidth = 1.15
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(closePos + const Offset(-3.2, -3.2),
        closePos + const Offset(3.2, 3.2), xPaint);
    canvas.drawLine(closePos + const Offset(3.2, -3.2),
        closePos + const Offset(-3.2, 3.2), xPaint);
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
