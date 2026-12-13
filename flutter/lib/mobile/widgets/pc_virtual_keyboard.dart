import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'dnviewkey_input.dart';

enum _KbMode { alpha, symbols1, symbols2, pcKeys, shortcuts }

class PcVirtualKeyboard extends StatefulWidget {
  final FFI ffi;
  final VoidCallback onClose;

  const PcVirtualKeyboard({
    super.key,
    required this.ffi,
    required this.onClose,
  });

  @override
  State<PcVirtualKeyboard> createState() => _PcVirtualKeyboardState();
}

class _PcVirtualKeyboardState extends State<PcVirtualKeyboard> {
  _KbMode _mode = _KbMode.alpha;
  static const double _keyHeight = 64.0;
  static const double _fontSize = 31.0;
  static const bool _boldFont = true;
  static const double _keyGap = 0.8;
  static const bool _isLight = false;

  bool _isVietnamese = true;
  bool _shift = false;
  bool _caps = false;
  DateTime? _lastShiftTap;

  bool _ctrl = false;
  bool _alt = false;
  bool _win = false;

  double? _spaceDragStartX;
  bool _spaceSwiped = false;
  bool _spacePending = false;

  final ValueNotifier<String?> _pressedKey = ValueNotifier<String?>(null);
  late final DnviewkeyController _dnController;
  final _TelexComposer _telex = _TelexComposer();
  final List<_PendingOp> _pendingOps = <_PendingOp>[];
  bool _drainingOps = false;

  Timer? _repeatTimer;

  InputModel get _input => widget.ffi.inputModel;
  get _sessionId => widget.ffi.sessionId;

  @override
  void initState() {
    super.initState();
    _dnController = DnviewkeyController(
      onEdit: (deletions, text) {
        _enqueueEdit(deletions, text);
        return true;
      },
      onKey: (vkCode) {
        final name = vkCode == DnviewkeyWire.vkBack
            ? 'VK_BACK'
            : (vkCode == DnviewkeyWire.vkReturn ? 'VK_RETURN' : null);
        if (name == null) return;
        _enqueueKey(name);
      },
    );
  }

  @override
  void dispose() {
    _repeatTimer?.cancel();
    _telex.clear();
    _dnController.dispose();
    _pressedKey.dispose();
    super.dispose();
  }

  void _enqueueEdit(int deletions, String text) {
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    if (deletions == 0 && text.isEmpty) return;

    if (_pendingOps.isNotEmpty && _pendingOps.last.isEdit) {
      final last = _pendingOps.last;
      final clusters = last.text.characters.toList();
      if (deletions <= clusters.length) {
        final kept = clusters.sublist(0, clusters.length - deletions).join();
        last.text = '$kept$text';
      } else {
        last.deletions += (deletions - clusters.length);
        last.text = text;
      }
      if (last.deletions == 0 && last.text.isEmpty) {
        _pendingOps.removeLast();
      }
    } else {
      _pendingOps.add(_PendingOp.edit(deletions, text));
    }
    _scheduleDrain();
  }

  void _enqueueKey(
    String name, {
    bool alt = false,
    bool ctrl = false,
    bool shift = false,
    bool command = false,
  }) {
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    _pendingOps.add(_PendingOp.key(
      name,
      alt: alt,
      ctrl: ctrl,
      shift: shift,
      command: command,
    ));
    _scheduleDrain();
  }

  void _scheduleDrain() {
    if (_drainingOps) return;
    _drainingOps = true;
    Future.microtask(_drainOps);
  }

  Future<void> _drainOps() async {
    try {
      while (mounted && _pendingOps.isNotEmpty) {
        final op = _pendingOps.removeAt(0);
        if (op.isEdit) {
          for (int i = 0; i < op.deletions; i++) {
            await _sendKeyAsync('VK_BACK');
          }
          if (op.deletions > 0 && op.text.isNotEmpty) {
            await Future.delayed(const Duration(milliseconds: 15));
          }
          if (op.text.isNotEmpty) {
            await bind.sessionInputString(sessionId: _sessionId, value: op.text);
          }
        } else {
          await _sendKeyAsync(
            op.keyName!,
            alt: op.alt,
            ctrl: op.ctrl,
            shift: op.shift,
            command: op.command,
          );
        }
      }
    } catch (_) {
    } finally {
      _drainingOps = false;
      if (mounted && _pendingOps.isNotEmpty) {
        _scheduleDrain();
      }
    }
  }

  void _flushPendingSpace() {
    if (!_spacePending) return;
    _spacePending = false;
    _spaceDragStartX = null;
    _spaceSwiped = false;
    _onSpace();
  }

  void _commitComposing() {
    if (_telex.isNotEmpty) {
      _telex.clear();
    }
    _dnController.commitVirtualComposing();
  }

  Future<void> _sendKeyAsync(
    String name, {
    bool alt = false,
    bool ctrl = false,
    bool shift = false,
    bool command = false,
  }) async {
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    if (ctrl || alt || shift || command) {
      // Server sync_modifiers only presses modifiers on key_event.down == true,
      // so send explicit down/up sequences instead of press: true.
      if (ctrl) {
        await bind.sessionInputKey(
          sessionId: _sessionId,
          name: 'VK_CONTROL',
          down: true,
          press: false,
          alt: false,
          ctrl: true,
          shift: false,
          command: false,
        );
      }
      if (alt) {
        await bind.sessionInputKey(
          sessionId: _sessionId,
          name: 'VK_MENU',
          down: true,
          press: false,
          alt: true,
          ctrl: ctrl,
          shift: false,
          command: false,
        );
      }
      if (shift) {
        await bind.sessionInputKey(
          sessionId: _sessionId,
          name: 'VK_SHIFT',
          down: true,
          press: false,
          alt: alt,
          ctrl: ctrl,
          shift: true,
          command: false,
        );
      }
      if (command) {
        await bind.sessionInputKey(
          sessionId: _sessionId,
          name: 'VK_LWIN',
          down: true,
          press: false,
          alt: alt,
          ctrl: ctrl,
          shift: shift,
          command: true,
        );
      }
      await Future.delayed(const Duration(milliseconds: 16));
      await bind.sessionInputKey(
        sessionId: _sessionId,
        name: name,
        down: true,
        press: false,
        alt: alt,
        ctrl: ctrl,
        shift: shift,
        command: command,
      );
      await Future.delayed(const Duration(milliseconds: 16));
      await bind.sessionInputKey(
        sessionId: _sessionId,
        name: name,
        down: false,
        press: false,
        alt: alt,
        ctrl: ctrl,
        shift: shift,
        command: command,
      );
      await Future.delayed(const Duration(milliseconds: 12));
      if (command) {
        await bind.sessionInputKey(
          sessionId: _sessionId,
          name: 'VK_LWIN',
          down: false,
          press: false,
          alt: false,
          ctrl: false,
          shift: false,
          command: false,
        );
      }
      if (shift) {
        await bind.sessionInputKey(
          sessionId: _sessionId,
          name: 'VK_SHIFT',
          down: false,
          press: false,
          alt: false,
          ctrl: false,
          shift: false,
          command: false,
        );
      }
      if (alt) {
        await bind.sessionInputKey(
          sessionId: _sessionId,
          name: 'VK_MENU',
          down: false,
          press: false,
          alt: false,
          ctrl: false,
          shift: false,
          command: false,
        );
      }
      if (ctrl) {
        await bind.sessionInputKey(
          sessionId: _sessionId,
          name: 'VK_CONTROL',
          down: false,
          press: false,
          alt: false,
          ctrl: false,
          shift: false,
          command: false,
        );
      }
      return;
    }

    await bind.sessionInputKey(
      sessionId: _sessionId,
      name: name,
      down: true,
      press: false,
      alt: false,
      ctrl: false,
      shift: false,
      command: false,
    );
    await Future.delayed(const Duration(milliseconds: 12));
    await bind.sessionInputKey(
      sessionId: _sessionId,
      name: name,
      down: false,
      press: false,
      alt: false,
      ctrl: false,
      shift: false,
      command: false,
    );
  }

  void _sendKeyNow(
    String name, {
    bool alt = false,
    bool ctrl = false,
    bool shift = false,
    bool command = false,
  }) {
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    _commitComposing();
    _enqueueKey(name, alt: alt, ctrl: ctrl, shift: shift, command: command);
  }

  void _sendTextNow(String text) {
    if (text.isEmpty) return;
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    _dnController.inputVirtualChar(text);
  }

  void _sendPcKey(String name, {bool clearModifiers = true}) {
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    final alt = _alt;
    final ctrl = _ctrl;
    final win = _win;
    _sendKeyNow(name, alt: alt, ctrl: ctrl, command: win);
    if (clearModifiers && (_ctrl || _alt || _win)) {
      setState(() {
        _ctrl = false;
        _alt = false;
        _win = false;
      });
    }
  }

  void _onAlpha(String lower) {
    _flushPendingSpace();
    if (_ctrl || _alt || _win) {
      _sendPcKey('VK_${lower.toUpperCase()}');
      return;
    }
    final upper = _shift ^ _caps;
    final ch = upper ? lower.toUpperCase() : lower;
    if (_isVietnamese) {
      final nextWord = _telex.feed(ch);
      _dnController.setVirtualComposing(nextWord);
    } else {
      _sendTextNow(ch);
    }
    if (_shift && !_caps) {
      setState(() => _shift = false);
    }
  }

  void _onBackspace() {
    _flushPendingSpace();
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    if (_isVietnamese && _telex.isNotEmpty) {
      final nextWord = _telex.backspace();
      _dnController.setVirtualComposing(nextWord);
      return;
    }
    _dnController.inputVirtualKey(DnviewkeyWire.vkBack);
  }

  void _onSpace() {
    _commitComposing();
    _sendKeyNow('VK_SPACE');
  }

  void _onEnter() {
    _flushPendingSpace();
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    _commitComposing();
    _dnController.inputVirtualKey(DnviewkeyWire.vkReturn);
  }

  void _onSymbol(String ch) {
    _flushPendingSpace();
    _commitComposing();
    _sendTextNow(ch);
  }

  void _toggleLanguage() {
    _commitComposing();
    setState(() => _isVietnamese = !_isVietnamese);
  }

  void _onShiftTap() {
    final now = DateTime.now();
    if (_lastShiftTap != null &&
        now.difference(_lastShiftTap!).inMilliseconds < 320) {
      setState(() {
        _caps = !_caps;
        _shift = _caps;
      });
      _lastShiftTap = null;
      return;
    }
    _lastShiftTap = now;
    setState(() {
      if (_caps) {
        _caps = false;
        _shift = false;
      } else {
        _shift = !_shift;
      }
    });
  }

  void _startRepeat(VoidCallback action) {
    action();
    _repeatTimer?.cancel();
    _repeatTimer = Timer(const Duration(milliseconds: 340), () {
      _repeatTimer = Timer.periodic(
        const Duration(milliseconds: 55),
        (_) => action(),
      );
    });
  }

  void _stopRepeat() {
    _repeatTimer?.cancel();
    _repeatTimer = null;
  }

  Color _keyColor({bool special = false, bool active = false, bool accent = false}) {
    if (accent) return const Color(0xFF0A84FF);
    if (active) return const Color(0xFF3B82F6);
    return special ? const Color(0xFF27272A) : const Color(0xFF3F3F46);
  }

  Widget _keyTile({
    required String label,
    required VoidCallback onTap,
    String? badge,
    VoidCallback? onHold,
    int flex = 10,
    bool special = false,
    bool active = false,
    bool accent = false,
    bool repeatable = false,
    IconData? icon,
    double? fontSize,
  }) {
    final tag = '${label}_${badge ?? ''}_$flex';
    final baseBg = _keyColor(special: special, active: active, accent: accent);
    final fg = (accent || active || !_isLight)
        ? Colors.white
        : const Color(0xFF111827);

    final box = ValueListenableBuilder<String?>(
      valueListenable: _pressedKey,
      builder: (_, pressed, __) {
        final isDown = pressed == tag;
        return Container(
          height: _keyHeight,
          margin: EdgeInsets.symmetric(horizontal: _keyGap, vertical: 2.0),
          decoration: BoxDecoration(
            color: isDown
                ? (_isLight
                    ? const Color(0xFFD1D5DB)
                    : const Color(0xFF6B7280))
                : baseBg,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: _isLight
                  ? Colors.black.withOpacity(0.08)
                  : Colors.white.withOpacity(0.10),
              width: 0.7,
            ),
            boxShadow: const [
              BoxShadow(
                color: Color(0x33000000),
                offset: Offset(0, 1.2),
                blurRadius: 0.5,
              ),
            ],
          ),
          child: Stack(
            children: [
              Center(
                child: icon != null
                    ? Icon(icon, color: fg, size: 22)
                    : Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.clip,
                        style: TextStyle(
                          color: fg,
                          fontSize: fontSize ?? _fontSize,
                          fontWeight: _boldFont
                              ? FontWeight.w900
                              : (special ? FontWeight.w600 : FontWeight.w500),
                        ),
                      ),
              ),
              if (badge != null)
                Positioned(
                  top: 2,
                  right: 4,
                  child: Text(
                    badge,
                    style: TextStyle(
                      color: fg.withOpacity(0.55),
                      fontSize: 9.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );

    return Expanded(
      flex: flex,
      child: repeatable
          ? Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (_) {
                _pressedKey.value = tag;
                _startRepeat(onTap);
              },
              onPointerUp: (_) {
                _pressedKey.value = null;
                _stopRepeat();
              },
              onPointerCancel: (_) {
                _pressedKey.value = null;
                _stopRepeat();
              },
              child: box,
            )
          : Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (_) {
                _pressedKey.value = tag;
                onTap();
              },
              onPointerUp: (_) => _pressedKey.value = null,
              onPointerCancel: (_) => _pressedKey.value = null,
              child: box,
            ),
    );
  }

  Widget _buildTopBar() {
    const barBg = Color(0xFF141417);
    final pillBg = _keyColor(special: true);
    const fg = Colors.white;

    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
      decoration: BoxDecoration(
        color: barBg,
        border: Border(
          bottom: BorderSide(
            color: _isLight
                ? Colors.black.withOpacity(0.08)
                : Colors.white.withOpacity(0.08),
            width: 0.7,
          ),
        ),
      ),
      child: Row(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () {
              setState(() {
                _mode =
                    _mode == _KbMode.pcKeys ? _KbMode.alpha : _KbMode.pcKeys;
              });
            },
            child: Container(
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _mode == _KbMode.pcKeys
                    ? const Color(0xFF0A84FF)
                    : pillBg,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                _mode == _KbMode.pcKeys ? 'ABC' : 'PC',
                style: TextStyle(
                  color: _mode == _KbMode.pcKeys ? Colors.white : fg,
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  fontFamily: 'VNFont',
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: _toggleLanguage,
            child: Container(
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _isVietnamese ? const Color(0xFF2563EB) : pillBg,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                _isVietnamese ? 'VI' : 'EN',
                style: TextStyle(
                  color: _isVietnamese ? Colors.white : fg,
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () {
              setState(() {
                _mode = _mode == _KbMode.shortcuts
                    ? _KbMode.alpha
                    : _KbMode.shortcuts;
              });
            },
            child: Container(
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _mode == _KbMode.shortcuts
                    ? const Color(0xFF0A84FF)
                    : pillBg,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                'Phím tắt',
                style: TextStyle(
                  color: _mode == _KbMode.shortcuts ? Colors.white : fg,
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  fontFamily: 'VNFont',
                ),
              ),
            ),
          ),
          const Expanded(child: SizedBox.shrink()),
          const SizedBox(width: 6),
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: widget.onClose,
            child: Container(
              width: 34,
              height: 32,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: pillBg,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                Icons.keyboard_hide_rounded,
                color: fg.withOpacity(0.85),
                size: 18,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSpaceBar() {
    final bg = _keyColor();
    final fg = _isLight ? const Color(0xFF111827) : Colors.white;
    return Expanded(
      flex: 48,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) {
          _pressedKey.value = 'space_bar';
          _spaceDragStartX = e.position.dx;
          _spaceSwiped = false;
          _spacePending = true;
        },
        onPointerMove: (e) {
          if (_spaceSwiped || _spaceDragStartX == null) return;
          if ((e.position.dx - _spaceDragStartX!).abs() >= 12) {
            _spaceSwiped = true;
            _spacePending = false;
            _toggleLanguage();
          }
        },
        onPointerUp: (_) {
          _pressedKey.value = null;
          if (_spacePending && !_spaceSwiped) {
            _spacePending = false;
            _onSpace();
          }
          _spaceDragStartX = null;
          _spaceSwiped = false;
        },
        onPointerCancel: (_) {
          _pressedKey.value = null;
          _spacePending = false;
          _spaceDragStartX = null;
          _spaceSwiped = false;
        },
        child: ValueListenableBuilder<String?>(
          valueListenable: _pressedKey,
          builder: (_, pressed, __) {
            final isDown = pressed == 'space_bar';
            return Container(
              height: _keyHeight,
              margin: EdgeInsets.symmetric(horizontal: _keyGap, vertical: 2.0),
              decoration: BoxDecoration(
                color: isDown ? bg.withOpacity(0.70) : bg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: _isLight
                      ? Colors.black.withOpacity(0.08)
                      : Colors.white.withOpacity(0.10),
                  width: 0.7,
                ),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x33000000),
                    offset: Offset(0, 1.2),
                    blurRadius: 0.5,
                  ),
                ],
              ),
              child: Center(
                child: Text(
                  _isVietnamese ? 'VNVIEW · VI' : 'VNVIEW · EN',
                  style: TextStyle(
                    color: fg,
                    fontSize: 15.0,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.8,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildAlphaView() {
    const r1 = ['q', 'w', 'e', 'r', 't', 'y', 'u', 'i', 'o', 'p'];
    const r2 = ['a', 's', 'd', 'f', 'g', 'h', 'j', 'k', 'l'];
    const r3 = ['z', 'x', 'c', 'v', 'b', 'n', 'm'];
    final upper = _shift ^ _caps;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            for (final c in r1)
              _keyTile(
                label: upper ? c.toUpperCase() : c,
                onTap: () => _onAlpha(c),
              ),
          ],
        ),
        Row(
          children: [
            const Spacer(flex: 5),
            for (final c in r2)
              _keyTile(
                label: upper ? c.toUpperCase() : c,
                onTap: () => _onAlpha(c),
              ),
            const Spacer(flex: 5),
          ],
        ),
        Row(
          children: [
            _keyTile(
              label: _caps ? '⇪' : '⇧',
              icon: _caps
                  ? Icons.keyboard_capslock_rounded
                  : Icons.arrow_upward_rounded,
              flex: 15,
              special: true,
              active: _shift || _caps,
              onTap: _onShiftTap,
            ),
            for (final c in r3)
              _keyTile(
                label: upper ? c.toUpperCase() : c,
                onTap: () => _onAlpha(c),
              ),
            _keyTile(
              label: '⌫',
              icon: Icons.backspace_outlined,
              flex: 15,
              special: true,
              repeatable: true,
              onTap: _onBackspace,
            ),
          ],
        ),
        Row(
          children: [
            _keyTile(
              label: '123',
              flex: 14,
              special: true,
              fontSize: 15,
              onTap: () => setState(() => _mode = _KbMode.symbols1),
            ),
            _keyTile(
              label: ',',
              flex: 11,
              special: true,
              fontSize: 20,
              onTap: () => _onSymbol(','),
            ),
            _buildSpaceBar(),
            _keyTile(
              label: '.',
              flex: 11,
              special: true,
              fontSize: 20,
              onTap: () => _onSymbol('.'),
            ),
            _keyTile(
              label: 'NHẬP',
              flex: 16,
              special: true,
              fontSize: 13.5,
              onTap: _onEnter,
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildSymbolsView(bool secondary) {
    final r1 = secondary
        ? ['~', '`', '|', '•', '√', 'π', '÷', '×', '§', '∆']
        : ['1', '2', '3', '4', '5', '6', '7', '8', '9', '0'];
    final r2 = secondary
        ? ['£', '¢', '€', '¥', '^', '°', '=', '{', '}', '\\']
        : ['@', '#', '\$', '_', '&', '-', '+', '(', ')', '/'];
    final r3 = secondary
        ? ['%', '©', '®', '™', '✓', '[', ']']
        : ['*', '"', "'", ':', ';', '!', '?'];

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            for (final s in r1)
              _keyTile(label: s, onTap: () => _onSymbol(s), fontSize: 19),
          ],
        ),
        Row(
          children: [
            for (final s in r2)
              _keyTile(label: s, onTap: () => _onSymbol(s), fontSize: 19),
          ],
        ),
        Row(
          children: [
            _keyTile(
              label: secondary ? '123' : '=\\<',
              flex: 15,
              special: true,
              fontSize: 13.5,
              onTap: () => setState(() {
                _mode = secondary ? _KbMode.symbols1 : _KbMode.symbols2;
              }),
            ),
            for (final s in r3)
              _keyTile(label: s, onTap: () => _onSymbol(s), fontSize: 19),
            _keyTile(
              label: '⌫',
              icon: Icons.backspace_outlined,
              flex: 15,
              special: true,
              repeatable: true,
              onTap: _onBackspace,
            ),
          ],
        ),
        Row(
          children: [
            _keyTile(
              label: 'ABC',
              flex: 16,
              special: true,
              fontSize: 14,
              onTap: () => setState(() => _mode = _KbMode.alpha),
            ),
            _keyTile(
              label: ',',
              flex: 10,
              special: true,
              fontSize: 20,
              onTap: () => _onSymbol(','),
            ),
            _keyTile(
              label: 'VNVIEW',
              flex: 47,
              fontSize: 13.5,
              onTap: _onSpace,
            ),
            _keyTile(
              label: '.',
              flex: 10,
              special: true,
              fontSize: 20,
              onTap: () => _onSymbol('.'),
            ),
            _keyTile(
              label: 'NHẬP',
              flex: 17,
              special: true,
              fontSize: 13.5,
              onTap: _onEnter,
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildPcKeysView() {
    void sendCombo(String key, {bool ctrl = false}) {
      _sendKeyNow(key, ctrl: ctrl);
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            _keyTile(
              label: 'Esc',
              special: true,
              fontSize: 15,
              onTap: () => _sendPcKey('VK_ESCAPE'),
            ),
            for (int f = 1; f <= 6; f++)
              _keyTile(
                label: 'F$f',
                fontSize: 15.5,
                onTap: () => _sendPcKey('VK_F$f'),
              ),
            _keyTile(
              label: 'Del',
              special: true,
              fontSize: 15,
              onTap: () => _sendPcKey('VK_DELETE'),
            ),
          ],
        ),
        Row(
          children: [
            _keyTile(
              label: 'Tab',
              special: true,
              fontSize: 15,
              onTap: () => _sendPcKey('VK_TAB'),
            ),
            for (int f = 7; f <= 12; f++)
              _keyTile(
                label: 'F$f',
                fontSize: 15,
                onTap: () => _sendPcKey('VK_F$f'),
              ),
            _keyTile(
              label: 'PrtScr',
              special: true,
              fontSize: 12.5,
              onTap: () => _sendPcKey('VK_SNAPSHOT'),
            ),
          ],
        ),
        Row(
          children: [
            _keyTile(
              label: 'Ctrl',
              special: true,
              active: _ctrl,
              fontSize: 15,
              onTap: () => setState(() => _ctrl = !_ctrl),
            ),
            _keyTile(
              label: 'Alt',
              special: true,
              active: _alt,
              fontSize: 15,
              onTap: () => setState(() => _alt = !_alt),
            ),
            _keyTile(
              label: 'Win',
              special: true,
              active: _win,
              fontSize: 15,
              onTap: () {
                if (_win) {
                  setState(() => _win = false);
                  _sendKeyNow('VK_LWIN');
                } else {
                  setState(() => _win = true);
                }
              },
            ),
            _keyTile(
              label: 'Home',
              fontSize: 13.5,
              onTap: () => _sendPcKey('VK_HOME'),
            ),
            _keyTile(
              label: 'End',
              fontSize: 14,
              onTap: () => _sendPcKey('VK_END'),
            ),
            _keyTile(
              label: '↑',
              special: true,
              repeatable: true,
              fontSize: 22,
              onTap: () => _sendPcKey('VK_UP', clearModifiers: false),
            ),
            _keyTile(
              label: 'PgUp',
              fontSize: 13.5,
              onTap: () => _sendPcKey('VK_PRIOR'),
            ),
            _keyTile(
              label: 'PgDn',
              fontSize: 13.5,
              onTap: () => _sendPcKey('VK_NEXT'),
            ),
          ],
        ),
        Row(
          children: [
            _keyTile(
              label: 'ABC',
              flex: 14,
              accent: true,
              fontSize: 15,
              onTap: () => setState(() => _mode = _KbMode.alpha),
            ),
            _keyTile(
              label: 'Ctrl+C',
              flex: 13,
              special: true,
              fontSize: 13.5,
              onTap: () => sendCombo('VK_C', ctrl: true),
            ),
            _keyTile(
              label: 'Ctrl+V',
              flex: 13,
              special: true,
              fontSize: 13.5,
              onTap: () => sendCombo('VK_V', ctrl: true),
            ),
            _keyTile(
              label: 'Ctrl+A',
              flex: 13,
              special: true,
              fontSize: 13.5,
              onTap: () => sendCombo('VK_A', ctrl: true),
            ),
            _keyTile(
              label: '←',
              flex: 11,
              special: true,
              repeatable: true,
              fontSize: 22,
              onTap: () => _sendPcKey('VK_LEFT', clearModifiers: false),
            ),
            _keyTile(
              label: '↓',
              flex: 11,
              special: true,
              repeatable: true,
              fontSize: 22,
              onTap: () => _sendPcKey('VK_DOWN', clearModifiers: false),
            ),
            _keyTile(
              label: '→',
              flex: 11,
              special: true,
              repeatable: true,
              fontSize: 22,
              onTap: () => _sendPcKey('VK_RIGHT', clearModifiers: false),
            ),
          ],
        ),
      ],
    );
  }

  Widget _shortcutTile({
    required String line1,
    String? line2,
    String? line3,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: Container(
        height: _keyHeight,
        margin: const EdgeInsets.all(2.2),
        child: Material(
          color: Colors.white,
          borderRadius: BorderRadius.circular(8),
          elevation: 0.6,
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      line1,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Color(0xFF111827),
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        fontFamily: 'VNFont',
                        height: 1.15,
                      ),
                    ),
                    if (line2 != null)
                      Text(
                        line2,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Color(0xFF1F2937),
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          fontFamily: 'VNFont',
                          height: 1.15,
                        ),
                      ),
                    if (line3 != null)
                      Text(
                        line3,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Color(0xFF1F2937),
                          fontSize: 11.0,
                          fontWeight: FontWeight.w700,
                          fontFamily: 'VNFont',
                          height: 1.15,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildShortcutsView() {
    final sideTallHeight = _keyHeight * 2 + 4.4;
    return Container(
      color: const Color(0xFFD1D5DB),
      padding: const EdgeInsets.all(2.5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 40,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    _shortcutTile(
                      line1: 'Ctrl+C',
                      line2: 'Sao chép',
                      onTap: () => _sendKeyNow('VK_C', ctrl: true),
                    ),
                    _shortcutTile(
                      line1: 'Ctrl+V',
                      line2: 'Dán',
                      onTap: () => _sendKeyNow('VK_V', ctrl: true),
                    ),
                    _shortcutTile(
                      line1: 'Ctrl+X',
                      line2: 'Cắt',
                      onTap: () => _sendKeyNow('VK_X', ctrl: true),
                    ),
                    _shortcutTile(
                      line1: 'Ctrl+A',
                      line2: 'Chọn tất cả',
                      onTap: () => _sendKeyNow('VK_A', ctrl: true),
                    ),
                  ],
                ),
                Row(
                  children: [
                    _shortcutTile(
                      line1: 'Ctrl+Z',
                      line2: 'Hoàn tác',
                      onTap: () => _sendKeyNow('VK_Z', ctrl: true),
                    ),
                    _shortcutTile(
                      line1: 'Ctrl+S',
                      line2: 'Lưu',
                      onTap: () => _sendKeyNow('VK_S', ctrl: true),
                    ),
                    _shortcutTile(
                      line1: 'Win+D',
                      line2: 'Hiển thị\ndesktop',
                      onTap: () => _sendKeyNow('VK_D', command: true),
                    ),
                    _shortcutTile(
                      line1: 'Win+Tab',
                      line2: 'Chuyển cửa sổ',
                      onTap: () => _sendKeyNow('VK_TAB', command: true),
                    ),
                  ],
                ),
                Row(
                  children: [
                    _shortcutTile(
                      line1: 'Alt+F4',
                      line2: 'Đóng cửa sổ',
                      onTap: () => _sendKeyNow('VK_F4', alt: true),
                    ),
                    _shortcutTile(
                      line1: 'Win+R',
                      line2: 'Chạy',
                      onTap: () => _sendKeyNow('VK_R', command: true),
                    ),
                    _shortcutTile(
                      line1: 'Win+L',
                      line2: 'Khóa hệ thống',
                      onTap: () {
                        if (!_input.keyboardPerm || _input.isViewCamera) return;
                        _commitComposing();
                        bind.sessionLockScreen(sessionId: _sessionId);
                      },
                    ),
                    _shortcutTile(
                      line1: 'Win+E',
                      line2: 'Trình quản lý',
                      onTap: () => _sendKeyNow('VK_E', command: true),
                    ),
                  ],
                ),
                Row(
                  children: [
                    _shortcutTile(
                      line1: 'Ctrl+Shift',
                      line2: '+Esc',
                      line3: 'Task Manager',
                      onTap: () => _sendKeyNow(
                        'VK_ESCAPE',
                        ctrl: true,
                        shift: true,
                      ),
                    ),
                    _shortcutTile(
                      line1: 'Ctrl+Alt',
                      line2: '+Del',
                      onTap: () {
                        if (!_input.keyboardPerm || _input.isViewCamera) return;
                        _commitComposing();
                        bind.sessionCtrlAltDel(sessionId: _sessionId);
                      },
                    ),
                    _shortcutTile(
                      line1: 'Alt+PrtScr',
                      line2: 'Chụp cửa sổ',
                      onTap: () => _sendKeyNow('VK_SNAPSHOT', alt: true),
                    ),
                    _shortcutTile(
                      line1: 'Win+Q',
                      line2: 'Tìm kiếm',
                      onTap: () => _sendKeyNow('VK_Q', command: true),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Expanded(
            flex: 5,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  height: sideTallHeight,
                  margin: const EdgeInsets.all(2.2),
                  child: Material(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(8),
                    elevation: 0.6,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: widget.onClose,
                      child: const Center(
                        child: Icon(
                          Icons.cancel_rounded,
                          color: Color(0xFF374151),
                          size: 22,
                        ),
                      ),
                    ),
                  ),
                ),
                Container(
                  height: sideTallHeight,
                  margin: const EdgeInsets.all(2.2),
                  child: Material(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(8),
                    elevation: 0.6,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => setState(() => _mode = _KbMode.alpha),
                      child: const Center(
                        child: Text(
                          'Mặc\nđịnh',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Color(0xFF111827),
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                            fontFamily: 'VNFont',
                            height: 1.2,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomPad = MediaQuery.of(context).padding.bottom;
    const bgColor = Color(0xFF18181B);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {},
      onDoubleTap: () {},
      onLongPress: () {},
      onLongPressStart: (_) {},
      onLongPressMoveUpdate: (_) {},
      onLongPressEnd: (_) {},
      onPanStart: (_) {},
      onPanUpdate: (_) {},
      onPanEnd: (_) {},
      child: Container(
        decoration: const BoxDecoration(color: bgColor),
        child: Material(
          color: Colors.transparent,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _buildTopBar(),
              Padding(
                padding: EdgeInsets.fromLTRB(1.5, 5, 1.5, 4 + bottomPad),
                child: switch (_mode) {
                  _KbMode.alpha => _buildAlphaView(),
                  _KbMode.symbols1 => _buildSymbolsView(false),
                  _KbMode.symbols2 => _buildSymbolsView(true),
                  _KbMode.pcKeys => _buildPcKeysView(),
                  _KbMode.shortcuts => _buildShortcutsView(),
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Lightweight Vietnamese Telex syllable composer driving DnviewkeyController.
class _TelexComposer {
  String _word = '';

  String get word => _word;
  bool get isNotEmpty => _word.isNotEmpty;

  void clear() {
    _word = '';
  }

  String backspace() {
    if (_word.isEmpty) return '';
    _word = _word.substring(0, _word.length - 1);
    return _word;
  }

  String feed(String ch) {
    if (ch.isEmpty) return _word;
    final lower = ch.toLowerCase();

    if (_word.isEmpty) {
      _word = ch;
      return _word;
    }

    // 1. Tone removal ('z')
    if (lower == 'z') {
      final cleared = _stripToneFromWord(_word);
      if (cleared != _word) {
        _word = cleared;
        return _word;
      }
      _word += ch;
      return _word;
    }

    // 2. Tone marks (s, f, r, x, j)
    final toneIdx = _toneKeyIndex(lower);
    if (toneIdx != 0) {
      final applied = _applyTone(_word, toneIdx, ch);
      if (applied != null) {
        _word = applied;
        return _word;
      }
    }

    // 3. 'd' -> 'đ' (dd) or undo ('đ' + d -> 'dd')
    if (lower == 'd') {
      final last = _word[_word.length - 1];
      if (last == 'd' || last == 'D') {
        _word = _word.substring(0, _word.length - 1) +
            (last == 'D' ? 'Đ' : 'đ');
        return _word;
      }
      if (last == 'đ' || last == 'Đ') {
        _word = _word.substring(0, _word.length - 1) +
            (last == 'Đ' ? 'D' : 'd') +
            ch;
        return _word;
      }
    }

    // 4. Circumflex: aa->â, ee->ê, oo->ô (and undo on 3rd press)
    if (lower == 'a' || lower == 'e' || lower == 'o') {
      final mod = _applyCircumflex(_word, lower, ch);
      if (mod != null) {
        _word = mod;
        return _word;
      }
    }

    // 5. Breve / Horn: aw->ă, ow->ơ, uw->ư, uow->ươ (and undo)
    if (lower == 'w') {
      final mod = _applyHornOrBreve(_word, ch);
      if (mod != null) {
        _word = mod;
        return _word;
      }
    }

    _word += ch;
    return _word;
  }

  static int _toneKeyIndex(String lower) {
    switch (lower) {
      case 's':
        return 1; // sắc
      case 'f':
        return 2; // huyền
      case 'r':
        return 3; // hỏi
      case 'x':
        return 4; // ngã
      case 'j':
        return 5; // nặng
      default:
        return 0;
    }
  }

  static const String _vowelsBase = 'aeiouyâăêôơư';
  static const Map<String, List<String>> _toneTable = {
    'a': ['a', 'á', 'à', 'ả', 'ã', 'ạ'],
    'ă': ['ă', 'ắ', 'ằ', 'ẳ', 'ẵ', 'ặ'],
    'â': ['â', 'ấ', 'ầ', 'ẩ', 'ẫ', 'ậ'],
    'e': ['e', 'é', 'è', 'ẻ', 'ẽ', 'ẹ'],
    'ê': ['ê', 'ế', 'ề', 'ể', 'ễ', 'ệ'],
    'i': ['i', 'í', 'ì', 'ỉ', 'ĩ', 'ị'],
    'o': ['o', 'ó', 'ò', 'ỏ', 'õ', 'ọ'],
    'ô': ['ô', 'ố', 'ồ', 'ổ', 'ỗ', 'ộ'],
    'ơ': ['ơ', 'ớ', 'ờ', 'ở', 'ỡ', 'ợ'],
    'u': ['u', 'ú', 'ù', 'ủ', 'ũ', 'ụ'],
    'ư': ['ư', 'ứ', 'ừ', 'ử', 'ữ', 'ự'],
    'y': ['y', 'ý', 'ỳ', 'ỷ', 'ỹ', 'ỵ'],
  };

  static (String base, int tone, bool isUpper) _decomposeVowel(String ch) {
    final lower = ch.toLowerCase();
    final isUpper = ch != lower;
    for (final entry in _toneTable.entries) {
      final idx = entry.value.indexOf(lower);
      if (idx != -1) {
        return (entry.key, idx, isUpper);
      }
    }
    return (lower, 0, isUpper);
  }

  static String _composeVowel(String base, int tone, bool isUpper) {
    final row = _toneTable[base];
    if (row == null) return isUpper ? base.toUpperCase() : base;
    final out = row[tone];
    return isUpper ? out.toUpperCase() : out;
  }

  static bool _isVowel(String ch) {
    final (base, _, _) = _decomposeVowel(ch);
    return _vowelsBase.contains(base);
  }

  static String _stripToneFromWord(String word) {
    final buf = StringBuffer();
    for (int i = 0; i < word.length; i++) {
      final ch = word[i];
      final (base, tone, isUpper) = _decomposeVowel(ch);
      if (tone != 0) {
        buf.write(_composeVowel(base, 0, isUpper));
      } else {
        buf.write(ch);
      }
    }
    return buf.toString();
  }

  static int _findToneTargetIndex(String word) {
    final chars = word.split('');
    final vowelIndices = <int>[];
    for (int i = 0; i < chars.length; i++) {
      if (_isVowel(chars[i])) {
        vowelIndices.add(i);
      }
    }
    if (vowelIndices.isEmpty) return -1;

    // Ignore 'u' in 'qu...' and 'i' in 'gi...' when followed by another vowel.
    if (vowelIndices.length >= 2) {
      final first = vowelIndices.first;
      final (firstBase, _, _) = _decomposeVowel(chars[first]);
      if (first > 0) {
        final prevLower = chars[first - 1].toLowerCase();
        if ((prevLower == 'q' && firstBase == 'u') ||
            (prevLower == 'g' && firstBase == 'i')) {
          vowelIndices.removeAt(0);
        }
      }
    }

    if (vowelIndices.length == 1) return vowelIndices.first;

    // Priority 1: modified vowels (â, ă, ê, ô, ơ, ư); for 'ươ', prefer 'ơ'.
    int modIdx = -1;
    for (final idx in vowelIndices) {
      final (base, _, _) = _decomposeVowel(chars[idx]);
      if ('âăêôơư'.contains(base)) {
        modIdx = idx;
      }
    }
    if (modIdx != -1) return modIdx;

    // Priority 2: 3 vowels -> middle vowel.
    if (vowelIndices.length >= 3) {
      return vowelIndices[1];
    }

    // Priority 3: 2 vowels.
    final i0 = vowelIndices[0];
    final i1 = vowelIndices[1];
    final (b0, _, _) = _decomposeVowel(chars[i0]);
    final (b1, _, _) = _decomposeVowel(chars[i1]);
    final hasTrailingConsonant = i1 < chars.length - 1;
    if (hasTrailingConsonant) return i1;
    if ((b0 == 'o' && (b1 == 'a' || b1 == 'e')) || (b0 == 'u' && b1 == 'y')) {
      return i1;
    }
    return i0;
  }

  static String? _applyTone(String word, int toneIdx, String rawKey) {
    final target = _findToneTargetIndex(word);
    if (target == -1) return null;

    final chars = word.split('');
    int existingTone = 0;
    for (int i = 0; i < chars.length; i++) {
      final (base, tone, isUpper) = _decomposeVowel(chars[i]);
      if (tone != 0) {
        existingTone = tone;
        chars[i] = _composeVowel(base, 0, isUpper);
      }
    }

    // Pressing the same tone key twice removes the tone and appends the raw key.
    if (existingTone == toneIdx) {
      return chars.join() + rawKey;
    }

    final (base, _, isUpper) = _decomposeVowel(chars[target]);
    chars[target] = _composeVowel(base, toneIdx, isUpper);
    return chars.join();
  }

  static String? _applyCircumflex(String word, String lowerKey, String rawKey) {
    final chars = word.split('');
    final targetBase = switch (lowerKey) {
      'a' => 'â',
      'e' => 'ê',
      'o' => 'ô',
      _ => '',
    };
    if (targetBase.isEmpty) return null;

    for (int i = chars.length - 1; i >= 0; i--) {
      final (base, tone, isUpper) = _decomposeVowel(chars[i]);
      if (base == lowerKey) {
        chars[i] = _composeVowel(targetBase, tone, isUpper);
        return chars.join();
      }
      if (base == targetBase) {
        chars[i] = _composeVowel(lowerKey, tone, isUpper);
        return chars.join() + rawKey;
      }
    }
    return null;
  }

  static String? _applyHornOrBreve(String word, String rawKey) {
    final chars = word.split('');

    // Handle uo -> ươ
    for (int i = chars.length - 2; i >= 0; i--) {
      final (b0, t0, u0) = _decomposeVowel(chars[i]);
      final (b1, t1, u1) = _decomposeVowel(chars[i + 1]);
      if (b0 == 'u' && b1 == 'o') {
        chars[i] = _composeVowel('ư', t0, u0);
        chars[i + 1] = _composeVowel('ơ', t1, u1);
        return chars.join();
      }
      if (b0 == 'ư' && b1 == 'ơ') {
        chars[i] = _composeVowel('u', t0, u0);
        chars[i + 1] = _composeVowel('o', t1, u1);
        return chars.join() + rawKey;
      }
    }

    for (int i = chars.length - 1; i >= 0; i--) {
      final (base, tone, isUpper) = _decomposeVowel(chars[i]);
      // Skip 'u' in 'qu...' when followed by another vowel.
      if (base == 'u' &&
          i > 0 &&
          chars[i - 1].toLowerCase() == 'q' &&
          i + 1 < chars.length &&
          _isVowel(chars[i + 1])) {
        continue;
      }
      if (base == 'a') {
        chars[i] = _composeVowel('ă', tone, isUpper);
        return chars.join();
      }
      if (base == 'o') {
        chars[i] = _composeVowel('ơ', tone, isUpper);
        return chars.join();
      }
      if (base == 'u') {
        chars[i] = _composeVowel('ư', tone, isUpper);
        return chars.join();
      }
      if (base == 'ă' || base == 'ơ' || base == 'ư') {
        final plain = base == 'ă' ? 'a' : (base == 'ơ' ? 'o' : 'u');
        chars[i] = _composeVowel(plain, tone, isUpper);
        return chars.join() + rawKey;
      }
    }
    return null;
  }
}

class _PendingOp {
  _PendingOp.edit(this.deletions, this.text)
      : isEdit = true,
        keyName = null,
        alt = false,
        ctrl = false,
        shift = false,
        command = false;

  _PendingOp.key(
    this.keyName, {
    this.alt = false,
    this.ctrl = false,
    this.shift = false,
    this.command = false,
  })  : isEdit = false,
        deletions = 0,
        text = '';

  final bool isEdit;
  int deletions;
  String text;
  final String? keyName;
  final bool alt;
  final bool ctrl;
  final bool shift;
  final bool command;
}
