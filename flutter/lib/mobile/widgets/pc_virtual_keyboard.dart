import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import '../pages/keyboard_settings_page.dart';
import 'vnview_input_engine.dart';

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
  bool _isVi = true;
  bool _autoRestoreEn = true;
  bool _commitByWord = true;
  String _themeMode = 'dark';
  String _bgImagePath = '';
  double _keyHeight = 52.0;
  double _fontSize = 22.0;
  bool _boldFont = true;
  double _keyGap = 1.2;

  bool _shift = false;
  bool _caps = false;
  DateTime? _lastShiftTap;

  bool _ctrl = false;
  bool _alt = false;
  bool _win = false;

  final VietTelexSession _telex = VietTelexSession();
  final ValueNotifier<String> _composingText = ValueNotifier<String>('');
  final ValueNotifier<String?> _pressedKey = ValueNotifier<String?>(null);
  final ValueNotifier<bool?> _spaceLangOverlay = ValueNotifier<bool?>(null);

  Timer? _repeatTimer;
  Timer? _commaHoldTimer;
  bool _commaHoldFired = false;
  Timer? _spaceHoldTimer;
  bool _spaceTapPending = false;
  double _spaceDownX = 0;
  Future<void> _txQueue = Future.value();

  InputModel get _input => widget.ffi.inputModel;
  get _sessionId => widget.ffi.sessionId;
  bool get _isLight => _themeMode == 'light';

  @override
  void initState() {
    super.initState();
    _loadPrefs();
  }

  void _loadPrefs() {
    _themeMode = KeyboardSettingsHelper.getThemeMode();
    _bgImagePath = KeyboardSettingsHelper.getBgImagePath();
    _keyHeight = KeyboardSettingsHelper.getKeyHeight();
    _fontSize = KeyboardSettingsHelper.getFontSize();
    _boldFont = KeyboardSettingsHelper.isBoldFont();
    _keyGap = KeyboardSettingsHelper.getKeyGap();
    _isVi = KeyboardSettingsHelper.isDefaultVi();
    _autoRestoreEn = KeyboardSettingsHelper.isAutoRestoreEnglish();
    _commitByWord = KeyboardSettingsHelper.isCommitByWord();
  }

  @override
  void dispose() {
    _repeatTimer?.cancel();
    _commaHoldTimer?.cancel();
    _spaceHoldTimer?.cancel();
    _composingText.dispose();
    _pressedKey.dispose();
    _spaceLangOverlay.dispose();
    super.dispose();
  }

  void _enqueue(Future<void> Function() task) {
    _txQueue = _txQueue.then((_) async {
      if (!mounted) return;
      await task();
    }).catchError((_) {});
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

  Future<void> _sendTextAsync(String text) async {
    if (text.isEmpty) return;
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    final chars = text.split('');
    if (chars.length <= 1) {
      await bind.sessionInputString(sessionId: _sessionId, value: text);
      return;
    }
    for (int i = 0; i < chars.length; i++) {
      if (!mounted) return;
      await bind.sessionInputString(sessionId: _sessionId, value: chars[i]);
      if (i < chars.length - 1) {
        await Future.delayed(const Duration(milliseconds: 4));
      }
    }
  }

  void _applyDiff(TelexDiff d) {
    _composingText.value = _telex.currentText;
    if (d.isEmpty) return;
    _enqueue(() async {
      for (int i = 0; i < d.backspaces; i++) {
        await _sendKeyAsync('VK_BACK');
      }
      if (d.insert.isNotEmpty) {
        if (d.backspaces > 0) {
          await Future.delayed(const Duration(milliseconds: 10));
        }
        await _sendTextAsync(d.insert);
      }
    });
  }

  void _flushPendingSpace() {
    if (_spaceTapPending) {
      _spaceTapPending = false;
      _spaceHoldTimer?.cancel();
      _onSpace();
    }
  }

  bool get _useWordBuffer => _isVi && _commitByWord;

  void _commitBoundary() {
    if (_useWordBuffer) {
      final before = _telex.currentText;
      final d = _telex.commitBoundary(isVi: _autoRestoreEn);
      _composingText.value = '';
      if (before.isEmpty) return;
      final finalWord = d.isEmpty
          ? before
          : (before.substring(0, before.length - d.backspaces) + d.insert);
      if (finalWord.isNotEmpty) {
        _enqueue(() => _sendTextAsync(finalWord));
      }
      return;
    }
    final d = _telex.commitBoundary(isVi: _isVi && _autoRestoreEn);
    if (!d.isEmpty) {
      _applyDiff(d);
    } else {
      _composingText.value = '';
    }
  }

  void _sendPcKey(String name, {bool clearModifiers = true}) {
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    final alt = _alt;
    final ctrl = _ctrl;
    final win = _win;
    _enqueue(() => _sendKeyAsync(name, alt: alt, ctrl: ctrl, command: win));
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
      _commitBoundary();
      _sendPcKey('VK_${lower.toUpperCase()}');
      return;
    }
    final upper = _shift ^ _caps;
    final ch = upper ? lower.toUpperCase() : lower;
    if (_useWordBuffer) {
      _telex.feed(ch);
      _composingText.value = _telex.currentText;
    } else {
      final d = _isVi ? _telex.feed(ch) : _telex.feedRaw(ch);
      _applyDiff(d);
    }
    if (_shift && !_caps) {
      setState(() => _shift = false);
    }
  }

  void _onBackspace() {
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    _flushPendingSpace();
    if (_useWordBuffer) {
      if (!_telex.isEmpty) {
        _telex.backspace();
        _composingText.value = _telex.currentText;
      } else {
        _enqueue(() => _sendKeyAsync('VK_BACK'));
      }
      return;
    }
    _applyDiff(_telex.backspace());
  }

  void _onSpace() {
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    _commitBoundary();
    _enqueue(() => _sendKeyAsync('VK_SPACE'));
  }

  void _onEnter() {
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    _flushPendingSpace();
    _commitBoundary();
    _enqueue(() => _sendKeyAsync('VK_RETURN'));
  }

  void _onSymbol(String ch) {
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    _flushPendingSpace();
    _commitBoundary();
    _enqueue(() => _sendTextAsync(ch));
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

  Future<void> _openSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const KeyboardSettingsPage()),
    );
    if (!mounted) return;
    setState(_loadPrefs);
  }

  Future<void> _showCommaMenu() async {
    final open = await showModalBottomSheet<bool>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey.shade400,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.settings_outlined),
              title: const Text(
                'Cài đặt bàn phím',
                style: TextStyle(
                  fontFamily: 'VNFont',
                  fontWeight: FontWeight.w700,
                ),
              ),
              onTap: () => Navigator.of(ctx).pop(true),
            ),
            const SizedBox(height: 6),
          ],
        ),
      ),
    );
    if (open == true && mounted) {
      await _openSettings();
    }
  }

  Color _keyColor({bool special = false, bool active = false, bool accent = false}) {
    if (accent) return const Color(0xFF0A84FF);
    if (active) return const Color(0xFF3B82F6);
    if (_themeMode == 'photo') {
      return special
          ? Colors.black.withOpacity(0.56)
          : Colors.black.withOpacity(0.42);
    }
    if (_themeMode == 'light') {
      return special ? const Color(0xFFCBD5E1) : const Color(0xFFFFFFFF);
    }
    if (_themeMode == 'navy') {
      return special ? const Color(0xFF162033) : const Color(0xFF1E293B);
    }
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
            color: isDown ? baseBg.withOpacity(0.70) : baseBg,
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
                if (onHold == null) {
                  onTap();
                } else {
                  _commaHoldFired = false;
                  _commaHoldTimer?.cancel();
                  _commaHoldTimer =
                      Timer(const Duration(milliseconds: 340), () {
                    _commaHoldFired = true;
                    onHold();
                  });
                }
              },
              onPointerUp: (_) {
                _pressedKey.value = null;
                if (onHold != null) {
                  _commaHoldTimer?.cancel();
                  if (!_commaHoldFired) {
                    onTap();
                  }
                }
              },
              onPointerCancel: (_) {
                _pressedKey.value = null;
                _commaHoldTimer?.cancel();
              },
              child: box,
            ),
    );
  }

  Widget _buildTopBar() {
    final barBg = _themeMode == 'photo'
        ? Colors.black.withOpacity(0.32)
        : (_isLight
            ? const Color(0xFFF1F5F9)
            : (_themeMode == 'navy'
                ? const Color(0xFF0B1120)
                : const Color(0xFF141417)));
    final pillBg = _keyColor(special: true);
    final fg = _isLight ? const Color(0xFF111827) : Colors.white;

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
          Expanded(
            child: _isVi
                ? ValueListenableBuilder<String>(
                    valueListenable: _composingText,
                    builder: (_, comp, __) {
                      if (comp.isEmpty) return const SizedBox.shrink();
                      return Align(
                        alignment: Alignment.centerLeft,
                        child: GestureDetector(
                          onTap: _commitBoundary,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: pillBg,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              comp,
                              style: TextStyle(
                                color: fg,
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  )
                : const SizedBox.shrink(),
          ),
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
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (e) {
              _pressedKey.value = 'space_bar';
              _spaceDownX = e.position.dx;
              _spaceTapPending = true;
              _spaceHoldTimer?.cancel();
              _spaceHoldTimer = Timer(const Duration(milliseconds: 260), () {
                if (!mounted) return;
                _spaceTapPending = false;
                HapticFeedback.selectionClick();
                _spaceLangOverlay.value = _isVi;
              });
            },
            onPointerMove: (e) {
              if (_spaceLangOverlay.value == null) return;
              final dx = e.position.dx - _spaceDownX;
              if (dx < -16 && _spaceLangOverlay.value != true) {
                HapticFeedback.selectionClick();
                _spaceLangOverlay.value = true;
              } else if (dx > 16 && _spaceLangOverlay.value != false) {
                HapticFeedback.selectionClick();
                _spaceLangOverlay.value = false;
              }
            },
            onPointerUp: (_) {
              _pressedKey.value = null;
              _spaceHoldTimer?.cancel();
              final chosen = _spaceLangOverlay.value;
              if (chosen != null) {
                _spaceLangOverlay.value = null;
                if (chosen != _isVi) {
                  _commitBoundary();
                  setState(() => _isVi = chosen);
                }
              } else if (_spaceTapPending) {
                _spaceTapPending = false;
                _onSpace();
              }
            },
            onPointerCancel: (_) {
              _pressedKey.value = null;
              _spaceHoldTimer?.cancel();
              _spaceTapPending = false;
              _spaceLangOverlay.value = null;
            },
            child: ValueListenableBuilder<String?>(
              valueListenable: _pressedKey,
              builder: (_, pressed, __) {
                final isDown = pressed == 'space_bar';
                return Container(
                  height: _keyHeight,
                  margin:
                      EdgeInsets.symmetric(horizontal: _keyGap, vertical: 3.6),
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
          ValueListenableBuilder<bool?>(
            valueListenable: _spaceLangOverlay,
            builder: (_, langVi, __) {
              if (langVi == null) return const SizedBox.shrink();
              return Positioned(
                bottom: _keyHeight + 10,
                left: 0,
                right: 0,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1F2937),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                          color: Colors.white.withOpacity(0.2), width: 1),
                      boxShadow: const [
                        BoxShadow(
                          color: Colors.black54,
                          blurRadius: 10,
                          offset: Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 7),
                          decoration: BoxDecoration(
                            color: langVi
                                ? const Color(0xFF0A84FF)
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Text(
                            'Tiếng Việt',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              fontFamily: 'VNFont',
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 7),
                          decoration: BoxDecoration(
                            color: !langVi
                                ? const Color(0xFF0A84FF)
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Text(
                            'English',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              fontFamily: 'VNFont',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ],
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
              badge: _isVi ? 'VI' : 'EN',
              flex: 11,
              special: true,
              fontSize: 20,
              onTap: () => _onSymbol(','),
              onHold: _showCommaMenu,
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
      if (!_input.keyboardPerm || _input.isViewCamera) return;
      _commitBoundary();
      _enqueue(() => _sendKeyAsync(key, ctrl: ctrl));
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
    final hasPhoto = _themeMode == 'photo' &&
        _bgImagePath.isNotEmpty &&
        File(_bgImagePath).existsSync();
    final bgColor = _isLight
        ? const Color(0xFFE5E7EB)
        : (_themeMode == 'navy'
            ? const Color(0xFF0F172A)
            : const Color(0xFF18181B));

    return Container(
      decoration: hasPhoto
          ? BoxDecoration(
              image: DecorationImage(
                image: FileImage(File(_bgImagePath)),
                fit: BoxFit.cover,
              ),
            )
          : BoxDecoration(color: bgColor),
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
