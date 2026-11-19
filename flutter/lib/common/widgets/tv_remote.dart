import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../../common.dart';

const _kTvFeatures = {
  'android.software.leanback',
  'android.software.leanback_only',
  'android.hardware.type.television',
  'amazon.hardware.fire_tv',
};

bool hasTvFeature(Iterable<String> systemFeatures) =>
    systemFeatures.any(_kTvFeatures.contains);

class TvMenuIntent extends Intent {
  const TvMenuIntent();
}

class _TvArrowIntent extends Intent {
  const _TvArrowIntent(this.direction);
  final TraversalDirection direction;
}

const Map<ShortcutActivator, Intent> tvTextFieldShortcuts =
    <ShortcutActivator, Intent>{
  SingleActivator(LogicalKeyboardKey.arrowUp):
      _TvArrowIntent(TraversalDirection.up),
  SingleActivator(LogicalKeyboardKey.arrowDown):
      _TvArrowIntent(TraversalDirection.down),
  SingleActivator(LogicalKeyboardKey.arrowLeft):
      _TvArrowIntent(TraversalDirection.left),
  SingleActivator(LogicalKeyboardKey.arrowRight):
      _TvArrowIntent(TraversalDirection.right),
};

const Map<ShortcutActivator, Intent> _tvShortcuts = <ShortcutActivator, Intent>{
  ...tvTextFieldShortcuts,
  SingleActivator(LogicalKeyboardKey.contextMenu): TvMenuIntent(),
};

EditableTextState? _focusedEditable() => FocusManager
    .instance.primaryFocus?.context
    ?.findAncestorStateOfType<EditableTextState>();

bool _arrowMovesFocus(TraversalDirection direction) {
  final editable = _focusedEditable();
  if (editable == null || !editable.mounted) return true;
  if (editable.widget.readOnly) return true;
  final value = editable.textEditingValue;
  final selection = value.selection;
  switch (direction) {
    case TraversalDirection.up:
    case TraversalDirection.down:
      return editable.widget.maxLines == 1;
    case TraversalDirection.left:
      return !selection.isValid ||
          (selection.isCollapsed && selection.baseOffset <= 0);
    case TraversalDirection.right:
      return !selection.isValid ||
          (selection.isCollapsed &&
              selection.baseOffset >= value.text.length);
  }
}

bool _isVertical(TraversalDirection direction) =>
    direction == TraversalDirection.up || direction == TraversalDirection.down;

bool _towardScrollEnd(
    ScrollableState scrollable, TraversalDirection direction) {
  final forward = direction == TraversalDirection.down ||
      direction == TraversalDirection.right;
  return forward != axisDirectionIsReversed(scrollable.axisDirection);
}

double _roomAhead(ScrollableState scrollable, TraversalDirection direction) {
  final position = scrollable.position;
  if (!position.hasContentDimensions || !position.hasPixels) return 0;
  return _towardScrollEnd(scrollable, direction)
      ? position.extentAfter
      : position.extentBefore;
}

ScrollableState? _scrollableWithRoom(
    BuildContext context, TraversalDirection direction) {
  final axis = _isVertical(direction) ? Axis.vertical : Axis.horizontal;
  var scrollable = context.findAncestorStateOfType<ScrollableState>();
  while (scrollable != null) {
    if (axisDirectionToAxis(scrollable.axisDirection) == axis &&
        _roomAhead(scrollable, direction) >= 1) {
      return scrollable;
    }
    scrollable = scrollable.context.findAncestorStateOfType<ScrollableState>();
  }
  return null;
}

bool _isInside(BuildContext context, ScrollableState scrollable) {
  var current = context.findAncestorStateOfType<ScrollableState>();
  while (current != null) {
    if (identical(current, scrollable)) return true;
    current = current.context.findAncestorStateOfType<ScrollableState>();
  }
  return false;
}

bool _isAhead(Rect origin, Rect rect, TraversalDirection direction) {
  switch (direction) {
    case TraversalDirection.up:
      return rect.center.dy <= origin.top;
    case TraversalDirection.down:
      return rect.center.dy >= origin.bottom;
    case TraversalDirection.left:
      return rect.center.dx <= origin.left;
    case TraversalDirection.right:
      return rect.center.dx >= origin.right;
  }
}

FocusNode? _nextInside(
    FocusNode from, ScrollableState scrollable, TraversalDirection direction) {
  final scope = from.nearestScope;
  if (scope == null) return null;
  final origin = from.rect;
  final candidates = scope.traversalDescendants.where((node) {
    final context = node.context;
    return node != from &&
        context != null &&
        context.mounted &&
        _isAhead(origin, node.rect, direction) &&
        _isInside(context, scrollable);
  }).toList();
  if (candidates.isEmpty) return null;
  final vertical = _isVertical(direction);
  final inBand = candidates.where((node) {
    final rect = node.rect;
    return vertical
        ? rect.right > origin.left && rect.left < origin.right
        : rect.bottom > origin.top && rect.top < origin.bottom;
  }).toList();
  final pool = inBand.isEmpty ? candidates : inBand;
  double gap(Rect rect) {
    switch (direction) {
      case TraversalDirection.up:
        return origin.top - rect.bottom;
      case TraversalDirection.down:
        return rect.top - origin.bottom;
      case TraversalDirection.left:
        return origin.left - rect.right;
      case TraversalDirection.right:
        return rect.left - origin.right;
    }
  }

  double across(Rect rect) => vertical
      ? (rect.center.dx - origin.center.dx).abs()
      : (rect.center.dy - origin.center.dy).abs();
  pool.sort((a, b) {
    final byGap = gap(a.rect) - gap(b.rect);
    if (byGap.abs() >= 1) return byGap.sign.toInt();
    return across(a.rect).compareTo(across(b.rect));
  });
  return pool.first;
}

void _focusAndReveal(
    FocusNode from, FocusNode target, TraversalDirection direction) {
  final context = from.context ?? target.context;
  if (context == null) return;
  final policy =
      FocusTraversalGroup.maybeOf(context) ?? ReadingOrderTraversalPolicy();
  final scope = from.nearestScope;
  if (scope != null) policy.invalidateScopeData(scope);
  policy.requestFocusCallback(
    target,
    alignmentPolicy: direction == TraversalDirection.up ||
            direction == TraversalDirection.left
        ? ScrollPositionAlignmentPolicy.keepVisibleAtStart
        : ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
  );
}

bool _moveWithinScrollable(FocusNode from, TraversalDirection direction) {
  final context = from.context;
  if (from is FocusScopeNode || context == null || !context.mounted) {
    return false;
  }
  final scrollable = _scrollableWithRoom(context, direction);
  if (scrollable == null) return false;
  final next = _nextInside(from, scrollable, direction);
  if (next == null) return false;
  _focusAndReveal(from, next, direction);
  return true;
}

class _TvArrowAction extends Action<_TvArrowIntent> {
  @override
  bool isEnabled(_TvArrowIntent intent) => _arrowMovesFocus(intent.direction);

  @override
  Object? invoke(_TvArrowIntent intent) {
    final node = FocusManager.instance.primaryFocus;
    if (node == null || _moveWithinScrollable(node, intent.direction)) {
      return null;
    }
    final context = node.context;
    if (context != null && context.mounted) {
      Actions.maybeInvoke(context,
          DirectionalFocusIntent(intent.direction, ignoreTextFields: false));
    } else {
      node.focusInDirection(intent.direction);
    }
    return null;
  }
}

class _TvKeyboardHold with TextInputControl {}

final _tvKeyboardHold = _TvKeyboardHold();
bool _keyboardHeld = false;
FocusNode? _keyboardReopenNode;

void _setKeyboardHeld(bool held) {
  if (_keyboardHeld == held) return;
  _keyboardHeld = held;
  if (held) {
    TextInput.setInputControl(_tvKeyboardHold);
  } else {
    TextInput.restorePlatformInputControl();
  }
  gFFI.invokeMethod('tv_keyboard_held', held);
}

void tvAllowKeyboard() => _setKeyboardHeld(false);

class _TvKeyboardAction extends Action<ActivateIntent> {
  @override
  bool isEnabled(ActivateIntent intent) {
    final editable = _focusedEditable();
    return editable != null && editable.mounted && !editable.widget.readOnly;
  }

  @override
  Object? invoke(ActivateIntent intent) {
    final node = FocusManager.instance.primaryFocus;
    final editable = _focusedEditable();
    if (node == null || editable == null) return null;
    if (!_keyboardHeld) {
      editable.requestKeyboard();
      return null;
    }
    _setKeyboardHeld(false);
    _keyboardReopenNode = node;
    node.unfocus();
    Future.microtask(() {
      if (node.context?.mounted == true) node.requestFocus();
      Timer(const Duration(milliseconds: 500), () {
        if (_keyboardReopenNode != node) return;
        _keyboardReopenNode = null;
        if (!node.hasFocus) _setKeyboardHeld(true);
      });
    });
    return null;
  }
}

class TvAutofocus extends InheritedWidget {
  const TvAutofocus({Key? key, required Widget child})
      : super(key: key, child: child);

  static bool of(BuildContext context) =>
      isAndroidTv &&
      context.getInheritedWidgetOfExactType<TvAutofocus>() != null;

  @override
  bool updateShouldNotify(TvAutofocus oldWidget) => false;
}

class TvNoFocusRing extends StatelessWidget {
  final Widget child;
  const TvNoFocusRing({Key? key, required this.child}) : super(key: key);

  @override
  Widget build(BuildContext context) => child;
}

class TvRemoteScope extends StatefulWidget {
  final Widget child;
  const TvRemoteScope({Key? key, required this.child}) : super(key: key);

  @override
  State<TvRemoteScope> createState() => _TvRemoteScopeState();
}

class _TvRemoteScopeState extends State<TvRemoteScope> {
  final Map<Type, Action<Intent>> _actions = <Type, Action<Intent>>{
    _TvArrowIntent: _TvArrowAction(),
    ActivateIntent: _TvKeyboardAction(),
  };
  FocusNode? _ringNode;
  Rect? _ringRect;
  bool _frameCallbackPending = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    FocusManager.instance.addListener(_onFocusChanged);
    FocusManager.instance.addHighlightModeListener(_onHighlightModeChanged);
    _setKeyboardHeld(true);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_onFocusChanged);
    FocusManager.instance.removeHighlightModeListener(_onHighlightModeChanged);
    if (_keyboardHeld) {
      _keyboardHeld = false;
      TextInput.restorePlatformInputControl();
    }
    super.dispose();
  }

  void _onFocusChanged() {
    final node = FocusManager.instance.primaryFocus;
    _ringNode = _wantsRing(node) ? node : null;
    _updateRing();
    _updateKeyboardHold(node);
  }

  void _updateKeyboardHold(FocusNode? node) {
    final reopening = _keyboardReopenNode;
    if (reopening != null) {
      if (node == reopening) _keyboardReopenNode = null;
      return;
    }
    if (!_keyboardHeld && _focusedEditable() == null) _setKeyboardHeld(true);
  }

  void _onHighlightModeChanged(FocusHighlightMode mode) => _updateRing();

  bool _wantsRing(FocusNode? node) {
    if (node == null || node is FocusScopeNode) return false;
    final context = node.context;
    if (context == null || !context.mounted) return false;
    return context.findAncestorWidgetOfExactType<TvNoFocusRing>() == null;
  }

  Rect? _currentRect() {
    final node = _ringNode;
    if (node == null ||
        FocusManager.instance.highlightMode !=
            FocusHighlightMode.traditional ||
        !node.hasPrimaryFocus) {
      return null;
    }
    final renderObject = node.context?.findRenderObject();
    if (renderObject is! RenderBox ||
        !renderObject.attached ||
        !renderObject.hasSize) {
      return null;
    }
    final rect = node.rect;
    return rect.isEmpty ? null : rect;
  }

  void _updateRing() {
    if (!mounted) return;
    final rect = _currentRect();
    if (rect != _ringRect) {
      setState(() => _ringRect = rect);
    }
    if (rect != null && !_frameCallbackPending) {
      _frameCallbackPending = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _frameCallbackPending = false;
        _updateRing();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ringRect = _ringRect;
    return Shortcuts(
      shortcuts: _tvShortcuts,
      child: Actions(
        actions: _actions,
        child: Stack(
          fit: StackFit.expand,
          children: [
            widget.child,
            if (ringRect != null)
              Positioned.fromRect(
                rect: ringRect.inflate(3),
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border.all(color: MyTheme.accent, width: 3),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(3),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          border: Border.all(color: Colors.white, width: 1.5),
                          borderRadius: BorderRadius.circular(5),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
