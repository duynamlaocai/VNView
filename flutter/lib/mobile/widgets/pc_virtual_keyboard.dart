import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';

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
  bool _ctrl = false;
  bool _alt = false;
  bool _shift = false;
  bool _win = false;
  bool _caps = false;
  bool _fnRow = false;
  Timer? _repeatTimer;

  InputModel get _input => widget.ffi.inputModel;
  SessionID get _sessionId => widget.ffi.sessionId;

  @override
  void dispose() {
    _repeatTimer?.cancel();
    super.dispose();
  }

  void _sendKey(String name, {bool clearModifiers = true}) {
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    bind.sessionInputKey(
      sessionId: _sessionId,
      name: name,
      down: false,
      press: true,
      alt: _alt,
      ctrl: _ctrl,
      shift: _shift,
      command: _win,
    );
    if (clearModifiers && (_ctrl || _alt || _shift || _win)) {
      setState(() {
        _ctrl = false;
        _alt = false;
        _shift = false;
        _win = false;
      });
    }
  }

  void _sendChar(String lower, String upper) {
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    if (_ctrl || _alt || _win) {
      _sendKey(lower);
      return;
    }
    final isUpper = RegExp(r'^[a-z]$').hasMatch(lower)
        ? (_shift ^ _caps)
        : _shift;
    final ch = isUpper ? upper : lower;
    bind.sessionInputString(sessionId: _sessionId, value: ch);
    if (_shift) {
      setState(() => _shift = false);
    }
  }

  void _startRepeat(VoidCallback action) {
    action();
    _repeatTimer?.cancel();
    _repeatTimer = Timer(const Duration(milliseconds: 360), () {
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

  Widget _keyBtn({
    required String label,
    required VoidCallback onTap,
    double flex = 1.0,
    bool active = false,
    bool special = false,
    bool repeatable = false,
  }) {
    final bg = active
        ? const Color(0xFF2563EB)
        : (special ? const Color(0xFF334155) : const Color(0xFF475569));
    final fg = Colors.white;
    final child = Container(
      height: 36,
      margin: const EdgeInsets.symmetric(horizontal: 1.5, vertical: 2),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(
          color: active ? const Color(0xFF60A5FA) : Colors.white12,
          width: 0.8,
        ),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.clip,
        style: TextStyle(
          fontFamily: 'VNFont',
          color: fg,
          fontSize: label.length > 2 ? 10.5 : 13.5,
          fontWeight: FontWeight.w700,
        ),
      ),
    );

    if (repeatable) {
      return Expanded(
        flex: (flex * 10).round(),
        child: Listener(
          onPointerDown: (_) => _startRepeat(onTap),
          onPointerUp: (_) => _stopRepeat(),
          onPointerCancel: (_) => _stopRepeat(),
          child: child,
        ),
      );
    }

    return Expanded(
      flex: (flex * 10).round(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: child,
      ),
    );
  }

  Widget _charKey(String lower, [String? upper]) {
    final up = upper ?? lower.toUpperCase();
    final isLetter = RegExp(r'^[a-z]$').hasMatch(lower);
    final showUpper = isLetter ? (_shift ^ _caps) : _shift;
    return _keyBtn(
      label: showUpper ? up : lower,
      onTap: () => _sendChar(lower, up),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomPad = MediaQuery.of(context).padding.bottom;
    return Material(
      color: const Color(0xFF111827).withOpacity(0.96),
      child: Container(
        padding: EdgeInsets.fromLTRB(4, 4, 4, bottomPad > 0 ? bottomPad : 6),
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: Colors.white24, width: 0.8)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Top bar: title + Fn toggle + Esc + Del + Close
            Row(
              children: [
                const SizedBox(width: 6),
                const Text(
                  'Bàn phím PC',
                  style: TextStyle(
                    fontFamily: 'VNFont',
                    color: Colors.white70,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: 8),
                GestureDetector(
                  onTap: () => setState(() => _fnRow = !_fnRow),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: _fnRow
                          ? const Color(0xFF2563EB)
                          : const Color(0xFF334155),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: const Text(
                      'F1-F12',
                      style: TextStyle(
                        fontFamily: 'VNFont',
                        color: Colors.white,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                GestureDetector(
                  onTap: () => _sendKey('VK_ESCAPE'),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: const Color(0xFF334155),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: const Text(
                      'Esc',
                      style: TextStyle(
                        fontFamily: 'VNFont',
                        color: Colors.white,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                GestureDetector(
                  onTap: () => _sendKey('VK_DELETE'),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: const Color(0xFF334155),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: const Text(
                      'Del',
                      style: TextStyle(
                        fontFamily: 'VNFont',
                        color: Colors.white,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                const Spacer(),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onClose,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    child: Icon(Icons.keyboard_hide_rounded,
                        color: Colors.white70, size: 19),
                  ),
                ),
              ],
            ),
            if (_fnRow) ...[
              Row(
                children: [
                  for (var i = 1; i <= 6; i++)
                    _keyBtn(
                      label: 'F$i',
                      special: true,
                      onTap: () => _sendKey('VK_F$i'),
                    ),
                  for (var i = 7; i <= 12; i++)
                    _keyBtn(
                      label: 'F$i',
                      special: true,
                      onTap: () => _sendKey('VK_F$i'),
                    ),
                ],
              ),
              Row(
                children: [
                  _keyBtn(
                      label: 'Home',
                      special: true,
                      onTap: () => _sendKey('VK_HOME')),
                  _keyBtn(
                      label: 'End',
                      special: true,
                      onTap: () => _sendKey('VK_END')),
                  _keyBtn(
                      label: 'PgUp',
                      special: true,
                      onTap: () => _sendKey('VK_PRIOR')),
                  _keyBtn(
                      label: 'PgDn',
                      special: true,
                      onTap: () => _sendKey('VK_NEXT')),
                  _keyBtn(
                      label: 'Ins',
                      special: true,
                      onTap: () => _sendKey('VK_INSERT')),
                  _keyBtn(
                      label: 'PrtSc',
                      special: true,
                      onTap: () => _sendKey('VK_SNAPSHOT')),
                ],
              ),
            ],
            // Number row
            Row(
              children: [
                _charKey('1', '!'),
                _charKey('2', '@'),
                _charKey('3', '#'),
                _charKey('4', r'$'),
                _charKey('5', '%'),
                _charKey('6', '^'),
                _charKey('7', '&'),
                _charKey('8', '*'),
                _charKey('9', '('),
                _charKey('0', ')'),
                _charKey('-', '_'),
                _charKey('=', '+'),
                _keyBtn(
                  label: '⌫',
                  flex: 1.4,
                  special: true,
                  repeatable: true,
                  onTap: () => _sendKey('VK_BACK', clearModifiers: false),
                ),
              ],
            ),
            // QWERTY row
            Row(
              children: [
                _keyBtn(
                  label: 'Tab',
                  flex: 1.2,
                  special: true,
                  onTap: () => _sendKey('VK_TAB'),
                ),
                for (final c in ['q', 'w', 'e', 'r', 't', 'y', 'u', 'i', 'o', 'p'])
                  _charKey(c),
                _charKey('[', '{'),
                _charKey(']', '}'),
              ],
            ),
            // ASDF row
            Row(
              children: [
                _keyBtn(
                  label: 'Caps',
                  flex: 1.3,
                  special: true,
                  active: _caps,
                  onTap: () {
                    setState(() => _caps = !_caps);
                    _sendKey('VK_CAPITAL', clearModifiers: false);
                  },
                ),
                for (final c in ['a', 's', 'd', 'f', 'g', 'h', 'j', 'k', 'l'])
                  _charKey(c),
                _charKey(';', ':'),
                _charKey("'", '"'),
                _keyBtn(
                  label: 'Enter',
                  flex: 1.5,
                  special: true,
                  onTap: () => _sendKey('VK_RETURN'),
                ),
              ],
            ),
            // ZXCV row
            Row(
              children: [
                _keyBtn(
                  label: 'Shift',
                  flex: 1.5,
                  special: true,
                  active: _shift,
                  onTap: () => setState(() => _shift = !_shift),
                ),
                for (final c in ['z', 'x', 'c', 'v', 'b', 'n', 'm'])
                  _charKey(c),
                _charKey(',', '<'),
                _charKey('.', '>'),
                _charKey('/', '?'),
                _keyBtn(
                  label: '↑',
                  special: true,
                  repeatable: true,
                  onTap: () => _sendKey('VK_UP'),
                ),
              ],
            ),
            // Bottom modifier + space + arrows row
            Row(
              children: [
                _keyBtn(
                  label: 'Ctrl',
                  flex: 1.2,
                  special: true,
                  active: _ctrl,
                  onTap: () => setState(() => _ctrl = !_ctrl),
                ),
                _keyBtn(
                  label: 'Win',
                  flex: 1.1,
                  special: true,
                  active: _win,
                  onTap: () {
                    if (!_ctrl && !_alt && !_shift) {
                      setState(() => _win = !_win);
                    } else {
                      _sendKey('VK_LWIN');
                    }
                  },
                ),
                _keyBtn(
                  label: 'Alt',
                  flex: 1.1,
                  special: true,
                  active: _alt,
                  onTap: () => setState(() => _alt = !_alt),
                ),
                _keyBtn(
                  label: 'Space',
                  flex: 4.0,
                  onTap: () => _sendKey('VK_SPACE'),
                ),
                _keyBtn(
                  label: '←',
                  special: true,
                  repeatable: true,
                  onTap: () => _sendKey('VK_LEFT'),
                ),
                _keyBtn(
                  label: '↓',
                  special: true,
                  repeatable: true,
                  onTap: () => _sendKey('VK_DOWN'),
                ),
                _keyBtn(
                  label: '→',
                  special: true,
                  repeatable: true,
                  onTap: () => _sendKey('VK_RIGHT'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
