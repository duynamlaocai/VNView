import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Wire helpers matching CrossDesk `ControlType::text_input` (13) and `ControlType::keyboard` (1).
class DnviewkeyWire {
  static const int controlKeyboard = 1;
  static const int controlTextInput = 13;
  static const int keyDown = 0;
  static const int keyUp = 1;
  static const int vkBack = 0x08;
  static const int vkReturn = 0x0D;
  static const int maxTextBytes = 16 * 1024;

  static String? encodeTextInput(String text) {
    if (text.isEmpty || text.contains('\u0000')) return null;
    if (utf8.encode(text).length > maxTextBytes) return null;
    return jsonEncode({'type': controlTextInput, 'text': text});
  }

  static String encodeKey(
    int keyValue, {
    int scanCode = 0,
    bool extended = false,
    required int flag,
  }) {
    return jsonEncode({
      'type': controlKeyboard,
      'keyboard': {
        'key_value': keyValue,
        'scan_code': scanCode,
        'extended': extended,
        'flag': flag,
      },
    });
  }

  static List<String> encodeEditBatch(int deletions, String text) {
    final packets = <String>[];
    for (var i = 0; i < deletions; i++) {
      packets.add(encodeKey(vkBack, scanCode: 0x0E, flag: keyDown));
      packets.add(encodeKey(vkBack, scanCode: 0x0E, flag: keyUp));
    }
    if (text.isNotEmpty) {
      final packet = encodeTextInput(text);
      if (packet != null) packets.add(packet);
    }
    return packets;
  }
}

typedef DnviewkeyEditCallback = bool Function(int deletions, String text);
typedef DnviewkeyKeyCallback = void Function(int vkCode);

/// Holds IME state locally in a hidden TextEditingController and emits
/// grapheme-cluster diffs only for committed prefixes (anti-cursor-jump).
class DnviewkeyController extends TextEditingController {
  DnviewkeyController({
    required this.onEdit,
    required this.onKey,
  });

  final DnviewkeyEditCallback onEdit;
  final DnviewkeyKeyCallback onKey;

  static const int _resetThreshold = 2048;
  static const String _sentinel = '\u200B';

  String _sent = '';
  String _committed = '';
  bool _accepting = false;
  bool _resetting = false;
  bool _hadComposing = false;
  DateTime _lastResetAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _commitTimer;
  Timer? _idleResetTimer;
  static const int _maxSafeDeletions = 12;

  bool get isAccepting => _accepting;

  void start(FocusNode focusNode) {
    _accepting = true;
    if (text.isEmpty) {
      _resetting = true;
      value = const TextEditingValue(
        text: _sentinel,
        selection: TextSelection.collapsed(offset: 1),
      );
      _resetting = false;
    }
    focusNode.requestFocus();
  }

  void pause() {
    _commitTimer?.cancel();
    _commitTimer = null;
    _idleResetTimer?.cancel();
    _idleResetTimer = null;
    if (_accepting) {
      _accepting = false;
      _synchronize();
    }
    resetContext();
  }

  void stop(FocusNode focusNode) {
    pause();
    focusNode.unfocus();
  }

  @override
  void dispose() {
    _commitTimer?.cancel();
    _commitTimer = null;
    _idleResetTimer?.cancel();
    _idleResetTimer = null;
    super.dispose();
  }

  void resetContext() {
    _commitTimer?.cancel();
    _commitTimer = null;
    _idleResetTimer?.cancel();
    _idleResetTimer = null;
    _resetting = true;
    _lastResetAt = DateTime.now();
    _sent = '';
    _committed = '';
    _hadComposing = false;
    value = const TextEditingValue(
      text: _sentinel,
      selection: TextSelection.collapsed(offset: 1),
    );
    _resetting = false;
  }

  void _armIdleReset() {
    _idleResetTimer?.cancel();
    _idleResetTimer = Timer(const Duration(milliseconds: 2500), () {
      if (_accepting && !_hadComposing && _sent.isNotEmpty) {
        _commitTimer?.cancel();
        _commitTimer = null;
        _synchronize();
        resetContext();
      }
    });
  }

  @override
  set value(TextEditingValue newValue) {
    final prevText = super.value.text;
    super.value = newValue;
    if (!_resetting && _accepting) {
      _onValueChanged(newValue, prevText);
    }
  }

  void _onValueChanged(TextEditingValue v, String prevText) {
    // Sentinel deleted -> Backspace on empty remote line.
    if (!v.text.startsWith(_sentinel)) {
      if (DateTime.now().difference(_lastResetAt).inMilliseconds > 120) {
        onKey(DnviewkeyWire.vkBack);
      }
      scheduleMicrotask(() {
        if (_accepting) resetContext();
      });
      return;
    }

    final raw = v.text.substring(1);
    final composing = v.composing;
    final hasComposing = composing.isValid && !composing.isCollapsed;
    final composingJustCommitted = _hadComposing && !hasComposing;
    _hadComposing = hasComposing;

    // Ignore stale iOS UIKit/LabanKey XPC text echoes arriving right after resetContext().
    if (_sent.isEmpty &&
        raw.length > 2 &&
        DateTime.now().difference(_lastResetAt).inMilliseconds < 140) {
      scheduleMicrotask(() {
        if (_accepting) resetContext();
      });
      return;
    }

    if (v.text == prevText && !composingJustCommitted) {
      return;
    }

    final markedStart =
        hasComposing ? (composing.start - 1).clamp(0, raw.length) : -1;

    if (!hasComposing) {
      _committed = raw;
      _armIdleReset();
    } else if (markedStart > _committed.length) {
      final prefix = raw.substring(0, markedStart);
      if (prefix.startsWith(_committed)) {
        _committed = prefix;
      }
    }

    _scheduleOrSync(hasComposing: hasComposing);

    if (!hasComposing && _sent.length > _resetThreshold) {
      _commitTimer?.cancel();
      _commitTimer = null;
      _synchronize();
      scheduleMicrotask(() {
        if (_accepting) resetContext();
      });
    }
  }

  void _scheduleOrSync({required bool hasComposing}) {
    if (_committed == _sent) return;

    // Pure append (single/multi char without deleting previous chars), pure delete,
    // or word-boundary commit (space, newline, punctuation): flush immediately (0ms).
    final isPureAppend = _committed.startsWith(_sent);
    final isPureDelete =
        _committed.length < _sent.length && _sent.startsWith(_committed);
    final lastChar =
        _committed.isEmpty ? '' : _committed.characters.last;
    final isBoundary = lastChar.isNotEmpty &&
        RegExp(r'[\s\n.,!?;:()\[\]{}"/\\-]').hasMatch(lastChar);

    if (isPureAppend || isPureDelete || isBoundary) {
      _commitTimer?.cancel();
      _commitTimer = null;
      _synchronize();
      return;
    }

    if (hasComposing) {
      // Wait for IME to commit composing range, or sync any newly committed prefix.
      _commitTimer?.cancel();
      _commitTimer = null;
      _synchronize();
      return;
    }

    // Mid-word replacement:
    // - Single-char replacement (Apple keyboard adding accent to last char): 12ms.
    // - Multi-char whole-word rewrite (Laban Key / Gboard): wait 140ms or until word boundary
    //   so rapid Telex/VNI typing commits cleanly in one atomic edit instead of flickering.
    final oldClusters = _sent.characters.toList();
    final nextClusters = _committed.characters.toList();
    var prefix = 0;
    while (prefix < oldClusters.length &&
        prefix < nextClusters.length &&
        oldClusters[prefix] == nextClusters[prefix]) {
      prefix++;
    }
    final deletions = oldClusters.length - prefix;
    final settleMs = deletions >= 2 ? 140 : 12;
    _commitTimer?.cancel();
    _commitTimer = Timer(Duration(milliseconds: settleMs), () {
      _commitTimer = null;
      if (_accepting) {
        _synchronize();
      }
    });
  }

  void _synchronize() {
    if (_committed == _sent) return;
    final oldClusters = _sent.characters.toList();
    final nextClusters = _committed.characters.toList();

    var prefix = 0;
    var charOffset = 0;
    while (prefix < oldClusters.length &&
        prefix < nextClusters.length &&
        oldClusters[prefix] == nextClusters[prefix]) {
      charOffset += nextClusters[prefix].length;
      prefix++;
    }

    final deletions = oldClusters.length - prefix;
    final append = _committed.substring(charOffset);
    // Safety guard: if IME glitches and tries to delete a huge stale span, resync locally
    // instead of blasting backspaces into the remote PC (especially in multi-controller sessions).
    if (deletions > _maxSafeDeletions) {
      _sent = _committed;
      return;
    }
    if (!onEdit(deletions, append)) {
      resetContext();
      return;
    }
    _sent = _committed;
  }

  void sendEnter() {
    if (!_accepting) return;
    _commitTimer?.cancel();
    _commitTimer = null;
    _synchronize();
    onKey(DnviewkeyWire.vkReturn);
    resetContext();
  }

  /// Feeds a character from an in-app custom keyboard through DnviewkeyController.
  void inputVirtualChar(String ch) {
    if (ch.isEmpty) return;
    _accepting = true;
    onEdit(0, ch);
  }

  /// Replaces the active virtual-keyboard word using DnviewkeyController's grapheme diff.
  void setVirtualComposing(String nextText) {
    _accepting = true;
    _committed = nextText;
    _synchronize();
  }

  /// Commits and clears the active virtual-keyboard word context.
  void commitVirtualComposing() {
    _sent = '';
    _committed = '';
  }

  /// Feeds a virtual key (e.g. Backspace/Return) through DnviewkeyController.
  void inputVirtualKey(int vkCode) {
    _accepting = true;
    onKey(vkCode);
  }
}

/// 1x1 invisible TextField that owns the system keyboard & IME locally.
class DnviewkeyHiddenInput extends StatelessWidget {
  const DnviewkeyHiddenInput({
    super.key,
    required this.controller,
    required this.focusNode,
  });

  final DnviewkeyController controller;
  final FocusNode focusNode;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 1,
      height: 1,
      child: Opacity(
        opacity: 0,
        child: TextField(
          controller: controller,
          focusNode: focusNode,
          autofocus: false,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          smartDashesType: SmartDashesType.disabled,
          smartQuotesType: SmartQuotesType.disabled,
          showCursor: false,
          maxLines: null,
          keyboardType: TextInputType.multiline,
          textInputAction: TextInputAction.newline,
          onSubmitted: (_) => controller.sendEnter(),
          decoration: const InputDecoration.collapsed(hintText: ''),
        ),
      ),
    );
  }
}
