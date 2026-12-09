import 'dart:async';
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

class _VirtualMousePadState extends State<VirtualMousePad> {
  static const double _width = 58.0;
  static const double _height = 100.0;
  static const double _miniScale = 0.48;
  static const Duration _idleDuration = Duration(seconds: 5);

  final GlobalKey _mouseKey = GlobalKey();
  final ValueNotifier<Offset?> _posNotifier = ValueNotifier<Offset?>(null);
  Offset? _pos;
  bool _expanded = true;
  bool _leftDown = false;
  bool _rightDown = false;
  double _wheelAccum = 0.0;
  Timer? _idleTimer;
  Timer? _leftDragTimer;
  Timer? _trailingMoveTimer;
  DateTime? _lastMoveSent;
  bool _leftDragging = false;
  double _leftDragDist = 0.0;

  InputModel get _input => widget.ffi.inputModel;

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
    _posNotifier.dispose();
    super.dispose();
  }

  void _resetIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = Timer(_idleDuration, () {
      if (mounted && _expanded && !_leftDown && !_rightDown) {
        setState(() => _expanded = false);
      }
    });
  }

  void _wakeUp() {
    if (!_expanded) {
      setState(() => _expanded = true);
    }
    _resetIdleTimer();
  }

  void _ensureInitPos(Size screen) {
    if (_pos == null) {
      _pos = Offset(18, (screen.height - _height) * 0.45);
      _posNotifier.value = _pos;
    }
  }

  Offset _globalTip() {
    final pos = _pos ?? Offset.zero;
    return Offset(pos.dx - 16, pos.dy - 24);
  }

  void _sendCursorTipNow() {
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
    final now = DateTime.now();
    if (_lastMoveSent == null ||
        now.difference(_lastMoveSent!).inMilliseconds >= 16) {
      _trailingMoveTimer?.cancel();
      _sendCursorTipNow();
    } else {
      _trailingMoveTimer?.cancel();
      _trailingMoveTimer = Timer(const Duration(milliseconds: 16), () {
        if (mounted) _sendCursorTipNow();
      });
    }
  }

  void _updatePos(Offset delta, Size screen) {
    final cur = _pos ?? Offset.zero;
    final w = _expanded ? _width : _width * _miniScale;
    final h = _expanded ? _height : _height * _miniScale;
    final nx = (cur.dx + delta.dx).clamp(0.0, screen.width - w);
    final ny = (cur.dy + delta.dy).clamp(0.0, screen.height - h);
    _pos = Offset(nx, ny);
    _posNotifier.value = _pos;
    _moveCursorToMouseTip();
  }

  Widget _buildBody(Size screen) {
    return Container(
      key: _mouseKey,
      width: _width,
      height: _height,
      decoration: BoxDecoration(
        color: const Color(0xFF474C54).withOpacity(0.90),
        borderRadius: BorderRadius.circular(29),
        border: Border.all(color: Colors.white24, width: 1),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.35),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(29),
        child: Column(
          children: [
            SizedBox(
              height: 44,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Row(
                    children: [
                      // Left click + hold-to-drag-select
                      Expanded(
                        child: Listener(
                          behavior: HitTestBehavior.opaque,
                          onPointerDown: (_) {
                            _resetIdleTimer();
                            _leftDragTimer?.cancel();
                            _leftDragging = false;
                            _leftDragDist = 0.0;
                            _leftDragTimer =
                                Timer(const Duration(milliseconds: 120), () {
                              if (mounted && _leftDown) {
                                _leftDragging = true;
                              }
                            });
                            setState(() => _leftDown = true);
                            _trailingMoveTimer?.cancel();
                            _sendCursorTipNow();
                            _input.tapDown(MouseButtons.left);
                          },
                          onPointerMove: (e) {
                            _resetIdleTimer();
                            if (!_leftDown || e.delta == Offset.zero) return;
                            _leftDragDist += e.delta.distance;
                            if (!_leftDragging && _leftDragDist >= 4.0) {
                              _leftDragging = true;
                            }
                            if (_leftDragging) {
                              _updatePos(e.delta, screen);
                            }
                          },
                          onPointerUp: (_) {
                            _resetIdleTimer();
                            _leftDragTimer?.cancel();
                            _trailingMoveTimer?.cancel();
                            _sendCursorTipNow();
                            _leftDragging = false;
                            _leftDragDist = 0.0;
                            setState(() => _leftDown = false);
                            _input.tapUp(MouseButtons.left);
                          },
                          onPointerCancel: (_) {
                            _resetIdleTimer();
                            _leftDragTimer?.cancel();
                            _trailingMoveTimer?.cancel();
                            _sendCursorTipNow();
                            _leftDragging = false;
                            _leftDragDist = 0.0;
                            setState(() => _leftDown = false);
                            _input.tapUp(MouseButtons.left);
                          },
                          child: Container(
                            decoration: BoxDecoration(
                              color: _leftDown
                                  ? Colors.blueAccent.withOpacity(0.45)
                                  : Colors.transparent,
                              border: const Border(
                                right: BorderSide(
                                    color: Colors.black26, width: 0.7),
                              ),
                            ),
                          ),
                        ),
                      ),
                      // Right click
                      Expanded(
                        child: Listener(
                          behavior: HitTestBehavior.opaque,
                          onPointerDown: (_) {
                            _resetIdleTimer();
                            setState(() => _rightDown = true);
                            _trailingMoveTimer?.cancel();
                            _sendCursorTipNow();
                            _input.tapDown(MouseButtons.right);
                          },
                          onPointerUp: (_) {
                            _resetIdleTimer();
                            setState(() => _rightDown = false);
                            _input.tapUp(MouseButtons.right);
                          },
                          onPointerCancel: (_) {
                            _resetIdleTimer();
                            setState(() => _rightDown = false);
                            _input.tapUp(MouseButtons.right);
                          },
                          child: Container(
                            color: _rightDown
                                ? Colors.blueAccent.withOpacity(0.45)
                                : Colors.transparent,
                          ),
                        ),
                      ),
                    ],
                  ),
                  // Center scroll wheel
                  Positioned(
                    top: 8,
                    child: Listener(
                      behavior: HitTestBehavior.opaque,
                      onPointerDown: (_) {
                        _resetIdleTimer();
                        _wheelAccum = 0;
                      },
                      onPointerMove: (e) {
                        _resetIdleTimer();
                        _wheelAccum += e.delta.dy;
                        if (_wheelAccum.abs() >= 8) {
                          final step = _wheelAccum > 0 ? -1 : 1;
                          _wheelAccum = 0;
                          _moveCursorToMouseTip();
                          _input.scroll(step);
                        }
                      },
                      onPointerUp: (_) => _wheelAccum = 0,
                      child: Container(
                        width: 14,
                        height: 28,
                        decoration: BoxDecoration(
                          color: const Color(0xFF282C33),
                          borderRadius: BorderRadius.circular(7),
                          border:
                              Border.all(color: Colors.white12, width: 0.7),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: List.generate(
                            4,
                            (_) => Container(
                              width: 6,
                              height: 1.5,
                              color: Colors.white54,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Container(height: 0.8, color: Colors.black26),
            // Bottom drag handle: moves virtual mouse & remote cursor
            Expanded(
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: (_) => _resetIdleTimer(),
                onPointerMove: (e) {
                  _resetIdleTimer();
                  _updatePos(e.delta, screen);
                },
                child: Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                        width: 14,
                        height: 2.2,
                        decoration: BoxDecoration(
                          color: Colors.white54,
                          borderRadius: BorderRadius.circular(1),
                        ),
                      ),
                      const SizedBox(height: 5),
                      Container(
                        width: 3.5,
                        height: 3.5,
                        decoration: const BoxDecoration(
                          color: Colors.white54,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.of(context).size;
    _ensureInitPos(screen);

    final body = _expanded
        ? _buildBody(screen)
        : Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (_) => _wakeUp(),
            onPointerMove: (e) {
              _wakeUp();
              _updatePos(e.delta, screen);
            },
            child: Opacity(
              opacity: 0.65,
              child: Transform.scale(
                scale: _miniScale,
                alignment: Alignment.topLeft,
                child: IgnorePointer(child: _buildBody(screen)),
              ),
            ),
          );

    return ValueListenableBuilder<Offset?>(
      valueListenable: _posNotifier,
      builder: (_, pos, child) {
        final p = pos ?? _pos!;
        return Positioned(
          left: p.dx,
          top: p.dy,
          child: child!,
        );
      },
      child: body,
    );
  }
}
