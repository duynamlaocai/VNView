import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'dnviewkey_input.dart';

enum _KbMode { alpha, symbols1, symbols2, pcKeys }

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
  static const double _keyHeight = 48.0;
  static const double _fontSize = 20.0;
  static const bool _boldFont = true;
  static const double _keyGap = 1.6;
  static const bool _isLight = false;

  bool _shift = false;
  bool _caps = false;
  DateTime? _lastShiftTap;

  bool _ctrl = false;
  bool _alt = false;
  bool _win = false;

  final ValueNotifier<String?> _pressedKey = ValueNotifier<String?>(null);
  late final DnviewkeyController _dnController;
  Future<void> _txQueue = Future.value();

  Timer? _repeatTimer;

  InputModel get _input => widget.ffi.inputModel;
  get _sessionId => widget.ffi.sessionId;

  @override
  void initState() {
    super.initState();
    _dnController = DnviewkeyController(
      onEdit: (deletions, text) {
        _txQueue = _txQueue.then((_) async {
          if (!mounted) return;
          for (int i = 0; i < deletions; i++) {
            await _sendKeyAsync('VK_BACK');
          }
          if (text.isNotEmpty) {
            await bind.sessionInputString(sessionId: _sessionId, value: text);
          }
        }).catchError((_) {});
        return true;
      },
      onKey: (vkCode) {
        final name = vkCode == DnviewkeyWire.vkBack
            ? 'VK_BACK'
            : (vkCode == DnviewkeyWire.vkReturn ? 'VK_RETURN' : null);
        if (name == null) return;
        _txQueue = _txQueue.then((_) async {
          if (!mounted) return;
          await _sendKeyAsync(name);
        }).catchError((_) {});
      },
    );
  }

  @override
  void dispose() {
    _repeatTimer?.cancel();
    _dnController.dispose();
    _pressedKey.dispose();
    super.dispose();
  }

  Future<void> _sendKeyAsync(
    String name, {
    bool alt = false,
    bool ctrl = false,
    bool shift = false,
    bool command = false,
  }) async {
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    await bind.sessionInputKey(
      sessionId: _sessionId,
      name: name,
      down: false,
      press: true,
      alt: alt,
      ctrl: ctrl,
      shift: shift,
      command: command,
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
    _txQueue = _txQueue.then((_) async {
      if (!mounted) return;
      await _sendKeyAsync(name, alt: alt, ctrl: ctrl, shift: shift, command: command);
    }).catchError((_) {});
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
    if (_ctrl || _alt || _win) {
      _sendPcKey('VK_${lower.toUpperCase()}');
      return;
    }
    final upper = _shift ^ _caps;
    final ch = upper ? lower.toUpperCase() : lower;
    _sendTextNow(ch);
    if (_shift && !_caps) {
      setState(() => _shift = false);
    }
  }

  void _onBackspace() {
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    _dnController.inputVirtualKey(DnviewkeyWire.vkBack);
  }

  void _onSpace() => _sendKeyNow('VK_SPACE');

  void _onEnter() {
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    _dnController.inputVirtualKey(DnviewkeyWire.vkReturn);
  }

  void _onSymbol(String ch) => _sendTextNow(ch);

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
          margin: EdgeInsets.symmetric(horizontal: _keyGap, vertical: 3.6),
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
                              ? FontWeight.w700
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
        onPointerDown: (_) {
          _pressedKey.value = 'space_bar';
          HapticFeedback.lightImpact();
          _onSpace();
        },
        onPointerUp: (_) => _pressedKey.value = null,
        onPointerCancel: (_) => _pressedKey.value = null,
        child: ValueListenableBuilder<String?>(
          valueListenable: _pressedKey,
          builder: (_, pressed, __) {
            final isDown = pressed == 'space_bar';
            return Container(
              height: _keyHeight,
              margin: EdgeInsets.symmetric(horizontal: _keyGap, vertical: 3.6),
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
                  'VNVIEW',
                  style: TextStyle(
                    color: fg,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.0,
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
              fontSize: 13,
              onTap: () => _sendPcKey('VK_ESCAPE'),
            ),
            for (int f = 1; f <= 6; f++)
              _keyTile(
                label: 'F$f',
                fontSize: 13.5,
                onTap: () => _sendPcKey('VK_F$f'),
              ),
            _keyTile(
              label: 'Del',
              special: true,
              fontSize: 13,
              onTap: () => _sendPcKey('VK_DELETE'),
            ),
          ],
        ),
        Row(
          children: [
            _keyTile(
              label: 'Tab',
              special: true,
              fontSize: 13,
              onTap: () => _sendPcKey('VK_TAB'),
            ),
            for (int f = 7; f <= 12; f++)
              _keyTile(
                label: 'F$f',
                fontSize: 13.5,
                onTap: () => _sendPcKey('VK_F$f'),
              ),
            _keyTile(
              label: 'Prt',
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
              fontSize: 13,
              onTap: () => setState(() => _ctrl = !_ctrl),
            ),
            _keyTile(
              label: 'Alt',
              special: true,
              active: _alt,
              fontSize: 13,
              onTap: () => setState(() => _alt = !_alt),
            ),
            _keyTile(
              label: 'Win',
              special: true,
              active: _win,
              fontSize: 13,
              onTap: () => setState(() => _win = !_win),
            ),
            _keyTile(
              label: 'Home',
              fontSize: 12,
              onTap: () => _sendPcKey('VK_HOME'),
            ),
            _keyTile(
              label: 'End',
              fontSize: 12.5,
              onTap: () => _sendPcKey('VK_END'),
            ),
            _keyTile(
              label: '↑',
              special: true,
              repeatable: true,
              onTap: () => _sendPcKey('VK_UP', clearModifiers: false),
            ),
            _keyTile(
              label: 'PgU',
              fontSize: 12,
              onTap: () => _sendPcKey('VK_PRIOR'),
            ),
            _keyTile(
              label: 'PgD',
              fontSize: 12,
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
              fontSize: 13.5,
              onTap: () => setState(() => _mode = _KbMode.alpha),
            ),
            _keyTile(
              label: 'Ctrl+C',
              flex: 13,
              special: true,
              fontSize: 11.5,
              onTap: () => sendCombo('VK_C', ctrl: true),
            ),
            _keyTile(
              label: 'Ctrl+V',
              flex: 13,
              special: true,
              fontSize: 11.5,
              onTap: () => sendCombo('VK_V', ctrl: true),
            ),
            _keyTile(
              label: 'Ctrl+A',
              flex: 13,
              special: true,
              fontSize: 11.5,
              onTap: () => sendCombo('VK_A', ctrl: true),
            ),
            _keyTile(
              label: '←',
              flex: 11,
              special: true,
              repeatable: true,
              onTap: () => _sendPcKey('VK_LEFT', clearModifiers: false),
            ),
            _keyTile(
              label: '↓',
              flex: 11,
              special: true,
              repeatable: true,
              onTap: () => _sendPcKey('VK_DOWN', clearModifiers: false),
            ),
            _keyTile(
              label: '→',
              flex: 11,
              special: true,
              repeatable: true,
              onTap: () => _sendPcKey('VK_RIGHT', clearModifiers: false),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomPad = MediaQuery.of(context).padding.bottom;
    const bgColor = Color(0xFF18181B);

    return Container(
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
              },
            ),
          ],
        ),
      ),
    );
  }
}
