import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'vn_telex_engine.dart';

enum _KeyboardPage { alpha, symbols1, symbols2, pcKeys }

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
  _KeyboardPage _page = _KeyboardPage.alpha;
  bool _isVi = true;
  bool _shift = false;
  bool _caps = false;
  DateTime? _lastShiftTap;

  // PC modifier toggles (active in PC Keys mode or sticky)
  bool _ctrl = false;
  bool _alt = false;
  bool _win = false;

  // Current word being composed & already mirrored onto PC
  String _composing = '';
  final List<String> _recentWords = [];
  Timer? _repeatTimer;

  InputModel get _input => widget.ffi.inputModel;
  get _sessionId => widget.ffi.sessionId;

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
      shift: false,
      command: _win,
    );
    if (clearModifiers && (_ctrl || _alt || _win)) {
      setState(() {
        _ctrl = false;
        _alt = false;
        _win = false;
      });
    }
  }

  void _sendRawText(String text) {
    if (text.isEmpty) return;
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    bind.sessionInputString(sessionId: _sessionId, value: text);
  }

  void _syncComposing(String nextWord) {
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    int common = 0;
    final minLen = math.min(_composing.length, nextWord.length);
    while (common < minLen && _composing[common] == nextWord[common]) {
      common++;
    }
    final backspaces = _composing.length - common;
    for (int i = 0; i < backspaces; i++) {
      _input.inputKey('VK_BACK');
    }
    final suffix = nextWord.substring(common);
    if (suffix.isNotEmpty) {
      if (backspaces > 0) {
        Future.delayed(const Duration(milliseconds: 15), () {
          if (mounted) _sendRawText(suffix);
        });
      } else {
        _sendRawText(suffix);
      }
    }
    setState(() {
      _composing = nextWord;
    });
  }

  void _rememberWord(String w) {
    final trimmed = w.trim();
    if (trimmed.length < 2) return;
    _recentWords.removeWhere((e) => e.toLowerCase() == trimmed.toLowerCase());
    _recentWords.insert(0, trimmed);
    if (_recentWords.length > 40) {
      _recentWords.removeLast();
    }
  }

  void _commitWord() {
    if (_composing.isNotEmpty) {
      _rememberWord(_composing);
      setState(() => _composing = '');
    }
  }

  void _onAlphaTap(String lower) {
    if (_ctrl || _alt || _win) {
      _commitWord();
      _sendKey('VK_${lower.toUpperCase()}');
      return;
    }
    final isUpper = _shift ^ _caps;
    final ch = isUpper ? lower.toUpperCase() : lower;
    final next = _isVi
        ? VnTelexEngine.applyTelex(_composing, ch)
        : (_composing + ch);
    _syncComposing(next);
    if (_shift && !_caps) {
      setState(() => _shift = false);
    }
  }

  void _onSuggestionTap(String word) {
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    _syncComposing(word);
    _rememberWord(word);
    Future.delayed(const Duration(milliseconds: 20), () {
      if (mounted) _input.inputKey('VK_SPACE');
    });
    setState(() {
      _composing = '';
      if (_shift && !_caps) _shift = false;
    });
  }

  void _onBackspace() {
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    if (_composing.isNotEmpty) {
      _syncComposing(_composing.substring(0, _composing.length - 1));
    } else {
      _input.inputKey('VK_BACK');
    }
  }

  void _onSpace() {
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    _commitWord();
    _input.inputKey('VK_SPACE');
  }

  void _onEnter() {
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    _commitWord();
    _input.inputKey('VK_RETURN');
  }

  void _onPunctuation(String ch) {
    if (!_input.keyboardPerm || _input.isViewCamera) return;
    _commitWord();
    _sendRawText(ch);
  }

  void _onShiftTap() {
    final now = DateTime.now();
    if (_lastShiftTap != null &&
        now.difference(_lastShiftTap!).inMilliseconds < 350) {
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
    _repeatTimer = Timer(const Duration(milliseconds: 350), () {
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

  Widget _phoneKey({
    required String label,
    required VoidCallback onTap,
    String? hint,
    VoidCallback? onLongPress,
    int flex = 10,
    bool special = false,
    bool active = false,
    bool accent = false,
    bool repeatable = false,
    IconData? icon,
    double fontSize = 20,
  }) {
    final bg = accent
        ? const Color(0xFF0A84FF)
        : (active
            ? const Color(0xFF4F8EF7)
            : (special ? const Color(0xFF3A3A3E) : const Color(0xFF56565B)));

    final content = Container(
      height: 45,
      margin: const EdgeInsets.symmetric(horizontal: 2.3, vertical: 3.5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(7),
        boxShadow: const [
          BoxShadow(
            color: Color(0x66000000),
            offset: Offset(0, 1.2),
            blurRadius: 0.5,
          ),
        ],
      ),
      child: Stack(
        children: [
          Center(
            child: icon != null
                ? Icon(icon, color: Colors.white, size: 20)
                : Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.clip,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: fontSize,
                      fontWeight:
                          special ? FontWeight.w600 : FontWeight.w400,
                      fontFamily: 'VNFont',
                    ),
                  ),
          ),
          if (hint != null)
            Positioned(
              top: 2,
              right: 4,
              child: Text(
                hint,
                style: TextStyle(
                  color: Colors.white.withOpacity(0.48),
                  fontSize: 9.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
        ],
      ),
    );

    return Expanded(
      flex: flex,
      child: repeatable
          ? Listener(
              onPointerDown: (_) => _startRepeat(onTap),
              onPointerUp: (_) => _stopRepeat(),
              onPointerCancel: (_) => _stopRepeat(),
              child: content,
            )
          : Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(7),
                onTap: onTap,
                onLongPress: onLongPress,
                child: content,
              ),
            ),
    );
  }

  Widget _buildSuggestionBar() {
    final suggestions = VnTelexEngine.suggest(
      _composing,
      isVi: _isVi,
      recent: _recentWords,
      limit: 8,
    );

    return Container(
      height: 42,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: const BoxDecoration(
        color: Color(0xFF1E1E22),
        border: Border(
          bottom: BorderSide(color: Color(0xFF2E2E34), width: 0.8),
        ),
      ),
      child: Row(
        children: [
          // Toggle PC keys pad
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () {
              setState(() {
                _page = _page == _KeyboardPage.pcKeys
                    ? _KeyboardPage.alpha
                    : _KeyboardPage.pcKeys;
              });
            },
            child: Container(
              height: 30,
              padding: const EdgeInsets.symmetric(horizontal: 9),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _page == _KeyboardPage.pcKeys
                    ? const Color(0xFF0A84FF)
                    : const Color(0xFF323237),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                _page == _KeyboardPage.pcKeys ? 'ABC' : 'PC',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  fontFamily: 'VNFont',
                ),
              ),
            ),
          ),
          const SizedBox(width: 5),
          // Language switch VI / EN
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () {
              _commitWord();
              setState(() => _isVi = !_isVi);
            },
            child: Container(
              height: 30,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _isVi
                    ? const Color(0xFF1F4E78)
                    : const Color(0xFF323237),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                _isVi ? 'VI' : 'EN',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  fontFamily: 'VNFont',
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          // Word suggestions (VI + EN)
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: suggestions.length,
              separatorBuilder: (_, __) => Container(
                width: 1,
                margin: const EdgeInsets.symmetric(vertical: 6),
                color: Colors.white.withOpacity(0.12),
              ),
              itemBuilder: (context, index) {
                final word = suggestions[index];
                final isFirst = index == 0 && _composing.isNotEmpty;
                return InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: () => _onSuggestionTap(word),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    alignment: Alignment.center,
                    child: Text(
                      word,
                      style: TextStyle(
                        color: isFirst
                            ? const Color(0xFF60A5FA)
                            : Colors.white.withOpacity(0.92),
                        fontSize: 15,
                        fontWeight:
                            isFirst ? FontWeight.w700 : FontWeight.w500,
                        fontFamily: 'VNFont',
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(width: 4),
          // Close keyboard
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: widget.onClose,
            child: Container(
              width: 32,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: const Color(0xFF323237),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(
                Icons.keyboard_hide_rounded,
                color: Colors.white70,
                size: 18,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAlphaPage() {
    const row1 = ['q', 'w', 'e', 'r', 't', 'y', 'u', 'i', 'o', 'p'];
    const row1Hints = ['1', '2', '3', '4', '5', '6', '7', '8', '9', '0'];
    const row2 = ['a', 's', 'd', 'f', 'g', 'h', 'j', 'k', 'l'];
    const row3 = ['z', 'x', 'c', 'v', 'b', 'n', 'm'];
    final upper = _shift ^ _caps;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Row 1
        Row(
          children: [
            for (int i = 0; i < row1.length; i++)
              _phoneKey(
                label: upper ? row1[i].toUpperCase() : row1[i],
                hint: row1Hints[i],
                onTap: () => _onAlphaTap(row1[i]),
                onLongPress: () => _onPunctuation(row1Hints[i]),
              ),
          ],
        ),
        // Row 2
        Row(
          children: [
            const Spacer(flex: 5),
            for (final ch in row2)
              _phoneKey(
                label: upper ? ch.toUpperCase() : ch,
                onTap: () => _onAlphaTap(ch),
              ),
            const Spacer(flex: 5),
          ],
        ),
        // Row 3
        Row(
          children: [
            _phoneKey(
              label: _caps ? '⇪' : '⇧',
              icon: _caps
                  ? Icons.keyboard_capslock_rounded
                  : Icons.arrow_upward_rounded,
              flex: 15,
              special: true,
              active: _shift || _caps,
              onTap: _onShiftTap,
            ),
            for (final ch in row3)
              _phoneKey(
                label: upper ? ch.toUpperCase() : ch,
                onTap: () => _onAlphaTap(ch),
              ),
            _phoneKey(
              label: '⌫',
              icon: Icons.backspace_outlined,
              flex: 15,
              special: true,
              repeatable: true,
              onTap: _onBackspace,
            ),
          ],
        ),
        // Row 4
        Row(
          children: [
            _phoneKey(
              label: '?123',
              flex: 15,
              special: true,
              fontSize: 14,
              onTap: () => setState(() => _page = _KeyboardPage.symbols1),
            ),
            _phoneKey(
              label: _isVi ? 'VI' : 'EN',
              flex: 12,
              special: true,
              fontSize: 13.5,
              onTap: () {
                _commitWord();
                setState(() => _isVi = !_isVi);
              },
            ),
            _phoneKey(
              label: ',',
              flex: 10,
              special: true,
              fontSize: 20,
              onTap: () => _onPunctuation(','),
            ),
            _phoneKey(
              label: _isVi ? 'Tiếng Việt (Telex)' : 'English',
              flex: 36,
              fontSize: 13.5,
              onTap: _onSpace,
            ),
            _phoneKey(
              label: '.',
              flex: 10,
              special: true,
              fontSize: 20,
              onTap: () => _onPunctuation('.'),
            ),
            _phoneKey(
              label: '↵',
              icon: Icons.keyboard_return_rounded,
              flex: 17,
              accent: true,
              onTap: _onEnter,
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildSymbolsPage(bool secondary) {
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
              _phoneKey(label: s, onTap: () => _onPunctuation(s), fontSize: 18),
          ],
        ),
        Row(
          children: [
            for (final s in r2)
              _phoneKey(label: s, onTap: () => _onPunctuation(s), fontSize: 18),
          ],
        ),
        Row(
          children: [
            _phoneKey(
              label: secondary ? '123' : '=\\<',
              flex: 15,
              special: true,
              fontSize: 13.5,
              onTap: () => setState(() {
                _page = secondary
                    ? _KeyboardPage.symbols1
                    : _KeyboardPage.symbols2;
              }),
            ),
            for (final s in r3)
              _phoneKey(label: s, onTap: () => _onPunctuation(s), fontSize: 18),
            _phoneKey(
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
            _phoneKey(
              label: 'ABC',
              flex: 16,
              special: true,
              fontSize: 14,
              onTap: () => setState(() => _page = _KeyboardPage.alpha),
            ),
            _phoneKey(
              label: ',',
              flex: 10,
              special: true,
              fontSize: 20,
              onTap: () => _onPunctuation(','),
            ),
            _phoneKey(
              label: 'Space',
              flex: 47,
              fontSize: 13.5,
              onTap: _onSpace,
            ),
            _phoneKey(
              label: '.',
              flex: 10,
              special: true,
              fontSize: 20,
              onTap: () => _onPunctuation('.'),
            ),
            _phoneKey(
              label: '↵',
              icon: Icons.keyboard_return_rounded,
              flex: 17,
              accent: true,
              onTap: _onEnter,
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildPcKeysPage() {
    void sendCombo(String key, {bool ctrl = false, bool alt = false}) {
      if (!_input.keyboardPerm || _input.isViewCamera) return;
      _commitWord();
      bind.sessionInputKey(
        sessionId: _sessionId,
        name: key,
        down: false,
        press: true,
        alt: alt,
        ctrl: ctrl,
        shift: false,
        command: false,
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Row 1: Esc, F1-F6, Del
        Row(
          children: [
            _phoneKey(
              label: 'Esc',
              special: true,
              fontSize: 13,
              onTap: () => _sendKey('VK_ESCAPE'),
            ),
            for (int f = 1; f <= 6; f++)
              _phoneKey(
                label: 'F$f',
                fontSize: 13.5,
                onTap: () => _sendKey('VK_F$f'),
              ),
            _phoneKey(
              label: 'Del',
              special: true,
              fontSize: 13,
              onTap: () => _sendKey('VK_DELETE'),
            ),
          ],
        ),
        // Row 2: Tab, F7-F12, PrtSc
        Row(
          children: [
            _phoneKey(
              label: 'Tab',
              special: true,
              fontSize: 13,
              onTap: () => _sendKey('VK_TAB'),
            ),
            for (int f = 7; f <= 12; f++)
              _phoneKey(
                label: 'F$f',
                fontSize: 13.5,
                onTap: () => _sendKey('VK_F$f'),
              ),
            _phoneKey(
              label: 'Prt',
              special: true,
              fontSize: 12.5,
              onTap: () => _sendKey('VK_SNAPSHOT'),
            ),
          ],
        ),
        // Row 3: Modifiers + Navigation
        Row(
          children: [
            _phoneKey(
              label: 'Ctrl',
              special: true,
              active: _ctrl,
              fontSize: 13,
              onTap: () => setState(() => _ctrl = !_ctrl),
            ),
            _phoneKey(
              label: 'Alt',
              special: true,
              active: _alt,
              fontSize: 13,
              onTap: () => setState(() => _alt = !_alt),
            ),
            _phoneKey(
              label: 'Win',
              special: true,
              active: _win,
              fontSize: 13,
              onTap: () => setState(() => _win = !_win),
            ),
            _phoneKey(
              label: 'Home',
              fontSize: 12,
              onTap: () => _sendKey('VK_HOME'),
            ),
            _phoneKey(
              label: 'End',
              fontSize: 12.5,
              onTap: () => _sendKey('VK_END'),
            ),
            _phoneKey(
              label: '↑',
              special: true,
              repeatable: true,
              onTap: () => _sendKey('VK_UP', clearModifiers: false),
            ),
            _phoneKey(
              label: 'PgU',
              fontSize: 12,
              onTap: () => _sendKey('VK_PRIOR'),
            ),
            _phoneKey(
              label: 'PgD',
              fontSize: 12,
              onTap: () => _sendKey('VK_NEXT'),
            ),
          ],
        ),
        // Row 4: Quick PC combos + Arrow keys + Back to ABC
        Row(
          children: [
            _phoneKey(
              label: 'ABC',
              flex: 14,
              accent: true,
              fontSize: 13.5,
              onTap: () => setState(() => _page = _KeyboardPage.alpha),
            ),
            _phoneKey(
              label: 'Ctrl+C',
              flex: 13,
              special: true,
              fontSize: 11.5,
              onTap: () => sendCombo('VK_C', ctrl: true),
            ),
            _phoneKey(
              label: 'Ctrl+V',
              flex: 13,
              special: true,
              fontSize: 11.5,
              onTap: () => sendCombo('VK_V', ctrl: true),
            ),
            _phoneKey(
              label: 'Ctrl+A',
              flex: 13,
              special: true,
              fontSize: 11.5,
              onTap: () => sendCombo('VK_A', ctrl: true),
            ),
            _phoneKey(
              label: '←',
              flex: 11,
              special: true,
              repeatable: true,
              onTap: () => _sendKey('VK_LEFT', clearModifiers: false),
            ),
            _phoneKey(
              label: '↓',
              flex: 11,
              special: true,
              repeatable: true,
              onTap: () => _sendKey('VK_DOWN', clearModifiers: false),
            ),
            _phoneKey(
              label: '→',
              flex: 11,
              special: true,
              repeatable: true,
              onTap: () => _sendKey('VK_RIGHT', clearModifiers: false),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomPad = MediaQuery.of(context).padding.bottom;
    return Material(
      color: const Color(0xFF1C1C1F),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildSuggestionBar(),
          Padding(
            padding: EdgeInsets.fromLTRB(3, 5, 3, 4 + bottomPad),
            child: switch (_page) {
              _KeyboardPage.alpha => _buildAlphaPage(),
              _KeyboardPage.symbols1 => _buildSymbolsPage(false),
              _KeyboardPage.symbols2 => _buildSymbolsPage(true),
              _KeyboardPage.pcKeys => _buildPcKeysPage(),
            },
          ),
        ],
      ),
    );
  }
}
