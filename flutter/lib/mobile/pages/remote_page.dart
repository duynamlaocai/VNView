import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/widgets/toolbar.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/mobile/widgets/gesture_help.dart';
import 'package:flutter_hbb/models/chat_model.dart';
import 'package:flutter_keyboard_visibility/flutter_keyboard_visibility.dart';
import 'package:flutter_svg/svg.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

import '../../common.dart';
import '../../common/widgets/overlay.dart';
import '../../common/widgets/dialog.dart';
import '../../common/widgets/remote_input.dart';
import '../../common/widgets/tv_remote.dart';
import '../../models/input_model.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import '../../utils/image.dart';
import '../widgets/dialog.dart';
import '../widgets/remote_control_panel.dart';
import 'server_page.dart';
import 'settings_page.dart';
import '../widgets/virtual_mouse_pad.dart';
import 'soft_keyboard_edit.dart';
import '../widgets/dnviewkey_input.dart';

final initText = '1' * 64;

void _disableAndroidSoftKeyboard({bool? isKeyboardVisible}) {
  if (isAndroid) {
    if (isKeyboardVisible != true) {
      // `enable_soft_keyboard` will be set to `true` when clicking the keyboard icon, in `openKeyboard()`.
      gFFI.invokeMethod("enable_soft_keyboard", false);
    }
  }
}

class RemotePage extends StatefulWidget {
  RemotePage(
      {Key? key,
      required this.id,
      this.password,
      this.isSharedPassword,
      this.tokenex})
      : super(key: key);

  final String id;
  final String? password;
  final bool? isSharedPassword;
  final String? tokenex;

  @override
  State<RemotePage> createState() => _RemotePageState(id);
}

class _RemotePageState extends State<RemotePage> with WidgetsBindingObserver {
  final _wakelockKey = UniqueKey();
  Timer? _timer;
  bool _showBar = !isWebDesktop;
  bool _showGestureHelp = false;
  String _value = '';
  Orientation? _currentOrientation;
  Timer? _iosPhysicalKeyboardRefocusTimer;

  final _blockableOverlayState = BlockableOverlayState();
  
  final keyboardVisibilityController = KeyboardVisibilityController();
  late final StreamSubscription<bool> keyboardSubscription;
  final FocusNode _mobileFocusNode = FocusNode();
  final FocusNode _physicalFocusNode = FocusNode();
  final FocusScopeNode _tvToolbarScope = FocusScopeNode();
  var _showEdit = false; // use soft keyboard
  final ValueNotifier<bool> _controlPanelVisible = ValueNotifier<bool>(false);
  var _showVirtualMouse = false;
  var _hidePcCursor = false;
  bool _defaultAudioMuted = false;
  DateTime? _pausedAt;
  Timer? _bgDisconnectTimer;
  Timer? _tiltHideTimer;
  Timer? _softInputCoalesceTimer;
  Future<void> _softKbQueue = Future.value();
  Future<void> _crossdeskKbQueue = Future.value();
  late final DnviewkeyController _dnviewkeyController;
  String? _tiltTargetOrientation;
  static const _orientationChannel = MethodChannel('vnview_orientation');
  static const _keyboardChannel = MethodChannel('vnview_keyboard');
  static const _keepAliveChannel =
      MethodChannel('com.vnview.app/session_keepalive');
  bool _keepAliveThisSession = isIOS;
  bool _clipboardAllowedThisSession = true;
  bool _sessionPrefsPrompted = false;
  int _lastPasteboardChangeCount = -1;
  String _lastSyncedClipboardText = '';
  bool _pcModCtrl = false;
  bool _pcModAlt = false;
  bool _pcModShift = false;
  bool _pcModWin = false;
  bool _showFullPcKeyboardPopup = false;
  Offset _pcKbPopupOffset = const Offset(10, 72);
  static const String _kIosSkipSessionPromptOption = 'ios-skip-session-prompt';
  static const String _kIosKeepAliveDefaultOption = 'ios-keepalive-default';
  static const String _kIosClipboardDefaultOption = 'ios-clipboard-default';
  static const String _kCustomSysKbPcKeysOption = 'custom-syskb-pc-keys';
  static const List<String> _allPcBarKeyOptions = [
    '...', 'Esc', 'Tab', 'Ctrl', 'Alt', 'Shift', 'Win', 'Del',
    'Ctrl+A', 'Ctrl+C', 'Ctrl+V', 'Ctrl+X', 'Ctrl+Z', 'Ctrl+Y', 'Ctrl+S', 'Ctrl+F',
    'Alt+Tab', 'Alt+F4', 'Win+D', 'Win+E', 'Win+R', 'Win+L',
    '←', '↑', '↓', '→', 'Home', 'End', 'PgUp', 'PgDn', 'PrtSc',
    'F1', 'F2', 'F3', 'F4', 'F5', 'F6', 'F7', 'F8', 'F9', 'F10', 'F11', 'F12',
    'Ctrl+Alt+Del',
  ];
  static const List<String> _fullPcKeyboardCatalog = [
    '...', 'Esc', 'F1', 'F2', 'F3', 'F4', 'F5', 'F6', 'F7', 'F8', 'F9', 'F10', 'F11', 'F12',
    'PrtSc', 'ScrollLock', 'Pause', 'Ins', 'Del', 'Home', 'End', 'PgUp', 'PgDn',
    'Tab', 'CapsLock', 'Space', 'Enter', 'Backspace', 'Menu',
    'Ctrl', 'Alt', 'Shift', 'Win', '←', '↑', '↓', '→',
    'Ctrl+A', 'Ctrl+C', 'Ctrl+V', 'Ctrl+X', 'Ctrl+Z', 'Ctrl+Y', 'Ctrl+S', 'Ctrl+F',
    'Ctrl+W', 'Ctrl+T', 'Ctrl+N', 'Ctrl+R', 'Alt+Tab', 'Alt+F4',
    'Win+D', 'Win+E', 'Win+R', 'Win+L', 'Ctrl+Shift+Esc', 'Ctrl+Alt+Del',
    '0', '1', '2', '3', '4', '5', '6', '7', '8', '9',
    'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'K', 'L', 'M',
    'N', 'O', 'P', 'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z',
  ];
  List<String> _pcBarKeys = [
    '...',
    'Esc',
    'Tab',
    'Ctrl',
    'Alt',
    'Shift',
    'Win',
    'Del',
    'Ctrl+A',
    'Ctrl+C',
    'Ctrl+V',
    'Ctrl+Z',
    '←',
    '↑',
    '↓',
    '→',
    'F5',
    'Alt+F4',
  ];

  InputModel get inputModel => gFFI.inputModel;
  SessionID get sessionId => gFFI.sessionId;
  
 final TextEditingController _textController =
      TextEditingController(text: initText);

  _RemotePageState(String id) {
    initSharedStates(id);
    gFFI.chatModel.voiceCallStatus.value = VoiceCallStatus.notStarted;
    gFFI.dialogManager.loadMobileActionsOverlayVisible();
  }
      
  @override
  void initState() {
    super.initState();
    _loadCustomPcBarKeys();
    gFFI.ffiModel.updateEventListener(sessionId, widget.id);
    gFFI.start(
      widget.id,
      password: widget.password,
      isSharedPassword: widget.isSharedPassword,
      tokenex: widget.tokenex,
    );
    if (!_defaultAudioMuted) {
      _defaultAudioMuted = true;
      if (!bind.sessionGetToggleOptionSync(
          sessionId: sessionId, arg: 'disable-audio')) {
        bind.sessionToggleOption(
            sessionId: sessionId, value: 'disable-audio');
      }
      if (bind.mainGetLocalOption(key: 'clipboard-pc-to-phone') != 'N' &&
          bind.sessionGetToggleOptionSync(
              sessionId: sessionId, arg: 'disable-clipboard')) {
        bind.sessionToggleOption(
            sessionId: sessionId, value: 'disable-clipboard');
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: []);
      gFFI.dialogManager
          .showLoading(translate('Connecting...'), onCancel: closeConnection);
    });
    if (!isWeb) {
      WakelockManager.enable(_wakelockKey);
    }
    _physicalFocusNode.requestFocus();
    gFFI.inputModel.listenToMouse(true);
    gFFI.qualityMonitorModel.checkShowQualityMonitor(sessionId);
    keyboardSubscription =
        keyboardVisibilityController.onChange.listen(onSoftKeyboardChanged);
    gFFI.chatModel
        .changeCurrentKey(MessageKey(widget.id, ChatModel.clientModeID));
    _blockableOverlayState.applyFfi(gFFI);
    gFFI.imageModel.addCallbackOnFirstImage((String peerId) {
      if (!bind.sessionGetToggleOptionSync(
          sessionId: gFFI.sessionId, arg: 'disable-audio')) {
        bind.sessionToggleOption(
            sessionId: gFFI.sessionId, value: 'disable-audio');
      }
      gFFI.recordingModel
          .updateStatus(bind.sessionGetIsRecording(sessionId: gFFI.sessionId));
      if (gFFI.recordingModel.start) {
        showToast(translate('Automatically record outgoing sessions'));
      }
      if (isIOS && _clipboardAllowedThisSession) {
        unawaited(_pushIosClipboardToPc(force: true));
      }
      _disableAndroidSoftKeyboard(
          isKeyboardVisible: keyboardVisibilityController.isVisible);
      if (gFFI.ffiModel.isPeerAndroid) {
        unawaited(() async {
          final pref = await bind.sessionGetOption(
              sessionId: gFFI.sessionId, arg: kOptionCodecPreference);
          if (pref == null || pref.isEmpty || pref == 'auto') {
            await bind.sessionPeerOption(
                sessionId: gFFI.sessionId,
                name: kOptionCodecPreference,
                value: 'vp8');
            await bind.sessionChangePreferCodec(sessionId: gFFI.sessionId);
          }
        }());
      }
    });
    _textController.addListener(_onSoftKeyboardTextChanged);
    _dnviewkeyController = DnviewkeyController(
      onEdit: (deletions, text) {
        if (deletions == 0 && text.isEmpty) return true;
        bind.sessionGetCommonSync(
          sessionId: sessionId,
          key: 'input_edit',
          param: '$deletions:$text',
        );
        return true;
      },
      onKey: (vkCode) {
        final keyName = vkCode == DnviewkeyWire.vkBack
            ? 'VK_BACK'
            : (vkCode == DnviewkeyWire.vkReturn ? 'VK_RETURN' : null);
        if (keyName == null) return;
        if (keyName == 'VK_BACK') {
          bind.sessionGetCommonSync(
            sessionId: sessionId,
            key: 'input_edit',
            param: '1:',
          );
          return;
        }
        unawaited(bind.sessionInputKey(
            sessionId: sessionId,
            name: keyName,
            down: false,
            press: true,
            alt: false,
            ctrl: false,
            shift: false,
            command: false));
      },
    );
    if (isAndroid) {
      _orientationChannel.setMethodCallHandler((call) async {
        if (call.method == 'on_tilt' && mounted) {
          final target = call.arguments as String?;
          final isLandscape =
              MediaQuery.of(context).orientation == Orientation.landscape;
          final matchesCurrent = (target == 'landscape' && isLandscape) ||
              (target == 'portrait' && !isLandscape);
          if (target != null && !matchesCurrent) {
            _tiltHideTimer?.cancel();
            setState(() => _tiltTargetOrientation = target);
            _tiltHideTimer = Timer(const Duration(seconds: 4), () {
              if (mounted) setState(() => _tiltTargetOrientation = null);
            });
          } else {
            _tiltHideTimer?.cancel();
            if (_tiltTargetOrientation != null) {
              setState(() => _tiltTargetOrientation = null);
            }
          }
        }
      });
      _keyboardChannel.setMethodCallHandler((call) async {
        if (!mounted) return;
        if (call.method == 'on_text_edit') {
          final args = call.arguments as Map?;
          final int deletions = (args?['deletions'] as num?)?.toInt() ?? 0;
          final String text = (args?['text'] as String?) ?? '';
          bind.sessionGetCommonSync(
            sessionId: sessionId,
            key: 'input_edit',
            param: '$deletions:$text',
          );
        } else if (call.method == 'on_key') {
          final args = call.arguments as Map?;
          final int code = (args?['code'] as num?)?.toInt() ?? 0;
          String? vkName;
          if (code == 8) {
            vkName = 'VK_BACK';
          } else if (code == 13) {
            vkName = 'VK_RETURN';
          }
          if (vkName != null) {
            final keyName = vkName;
            _crossdeskKbQueue = _crossdeskKbQueue.then((_) async {
              await bind.sessionInputKey(
                  sessionId: sessionId,
                  name: keyName,
                  down: false,
                  press: true,
                  alt: false,
                  ctrl: false,
                  shift: false,
                  command: false);
            });
          }
        }
      });
    }
    InputModel.onRemoteMouseDown = () {
      if (isIOS && _showEdit && _dnviewkeyController.isAccepting) {
        _dnviewkeyController.resetContext();
      }
    };
    WidgetsBinding.instance.addObserver(this);
    if (isIOS) {
      unawaited(_setIosKeepAlive(_keepAliveThisSession));
    }
  }

  Future<void> _setIosKeepAlive(bool enabled) async {
    if (!isIOS) return;
    try {
      await _keepAliveChannel
          .invokeMethod(enabled ? 'start_keepalive' : 'stop_keepalive');
    } catch (_) {}
  }

  Future<bool> _getIosPasteboardHasStrings() async {
    if (!isIOS) return true;
    try {
      final v =
          await _keepAliveChannel.invokeMethod<bool>('pasteboard_has_strings');
      return v ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> _pushIosClipboardToPc({bool force = false}) async {
    if (!mounted || !_clipboardAllowedThisSession) return;
    if (bind.mainGetLocalOption(key: 'clipboard-phone-to-pc') == 'N') return;
    final connState = bind.sessionGetCommonSync(
            sessionId: sessionId, key: 'conn_state', param: '') ??
        '';
    if (connState != 'connected' || gFFI.ffiModel.pi.isSet.isFalse) {
      Future.delayed(const Duration(milliseconds: 600), () {
        if (mounted && _clipboardAllowedThisSession) {
          _pushIosClipboardToPc(force: force);
        }
      });
      return;
    }
    if (isIOS) {
      final hasAny = await _getIosPasteboardHasStrings();
      if (!hasAny) return;
      final cnt = await _getIosPasteboardChangeCount();
      if (!force && cnt >= 0 && cnt == _lastPasteboardChangeCount) {
        return;
      }
      _lastPasteboardChangeCount = cnt;
      try {
        final payload = await _keepAliveChannel
            .invokeMapMethod<String, dynamic>('pasteboard_read_payload');
        if (payload == null) return;
        final kind = payload['type']?.toString() ?? '';
        final data = payload['data']?.toString() ?? '';
        if (data.isEmpty) return;
        final w = (payload['width'] as num?)?.toInt() ?? 0;
        final h = (payload['height'] as num?)?.toInt() ?? 0;
        final sig = '$kind:${w}x$h:${data.length}:${data.substring(0, data.length > 64 ? 64 : data.length)}';
        if (force || sig != _lastSyncedClipboardText) {
          _lastSyncedClipboardText = sig;
          if (kind == 'image_rgba' && w > 0 && h > 0) {
            bind.sessionGetCommonSync(
              sessionId: sessionId,
              key: 'set_clipboard_image_rgba',
              param: '$w:$h:$data',
            );
          } else {
            bind.sessionGetCommonSync(
              sessionId: sessionId,
              key: kind == 'image' ? 'set_clipboard_image' : 'set_clipboard',
              param: data,
            );
          }
        }
        return;
      } catch (_) {}
    }
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text;
      if (text != null &&
          text.isNotEmpty &&
          (force || text != _lastSyncedClipboardText)) {
        _lastSyncedClipboardText = text;
        bind.sessionGetCommonSync(
          sessionId: sessionId,
          key: 'set_clipboard',
          param: text,
        );
      }
    } catch (_) {}
  }

  Future<int> _getIosPasteboardChangeCount() async {
    if (!isIOS) return -1;
    try {
      final v =
          await _keepAliveChannel.invokeMethod<int>('pasteboard_change_count');
      return v ?? -1;
    } catch (_) {
      return -1;
    }
  }

  Future<void> _promptIosSessionOptionsOnce() async {
    if (!isIOS || _sessionPrefsPrompted || !mounted) return;
    _sessionPrefsPrompted = true;
    final skipPrompt =
        bind.mainGetLocalOption(key: _kIosSkipSessionPromptOption) == 'Y';
    final savedKeep =
        bind.mainGetLocalOption(key: _kIosKeepAliveDefaultOption) != 'N';
    final savedClip =
        bind.mainGetLocalOption(key: _kIosClipboardDefaultOption) != 'N';
    if (skipPrompt) {
      _keepAliveThisSession = savedKeep;
      _clipboardAllowedThisSession = savedClip;
      unawaited(_setIosKeepAlive(_keepAliveThisSession));
      if (_clipboardAllowedThisSession) {
        await _pushIosClipboardToPc(force: true);
      }
      return;
    }

    bool keepAlive = savedKeep;
    bool allowClipboard = savedClip;
    bool dontAskAgain = false;
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDlgState) {
            return AlertDialog(
              backgroundColor: const Color(0xFF1C1F26),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14)),
              title: const Text(
                'Tùy chọn phiên kết nối',
                style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700),
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    activeColor: MyTheme.accent,
                    title: const Text(
                      'Luôn chạy ngầm trong phiên kết nối lần này',
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w600),
                    ),
                    subtitle: const Text(
                      'Giữ kết nối liên tục khi ẩn app, không bị rớt hay chớp tắt',
                      style: TextStyle(color: Colors.white60, fontSize: 12),
                    ),
                    value: keepAlive,
                    onChanged: (v) => setDlgState(() => keepAlive = v),
                  ),
                  const Divider(color: Colors.white12, height: 12),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    activeColor: MyTheme.accent,
                    title: const Text(
                      'Cho phép sao chép bộ nhớ tạm',
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w600),
                    ),
                    subtitle: const Text(
                      'Tự đồng bộ sang PC để chuột phải dán ngay',
                      style: TextStyle(color: Colors.white60, fontSize: 12),
                    ),
                    value: allowClipboard,
                    onChanged: (v) => setDlgState(() => allowClipboard = v),
                  ),
                  const Divider(color: Colors.white12, height: 12),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    activeColor: MyTheme.accent,
                    checkColor: Colors.white,
                    side: const BorderSide(color: Colors.white54),
                    title: const Text(
                      'Ẩn đi, không hỏi lại nữa',
                      style: TextStyle(
                          color: Colors.white70,
                          fontSize: 13,
                          fontWeight: FontWeight.w600),
                    ),
                    value: dontAskAgain,
                    onChanged: (v) =>
                        setDlgState(() => dontAskAgain = v ?? false),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(false),
                  child: const Text('Để sau',
                      style: TextStyle(color: Colors.white70)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                      backgroundColor: MyTheme.accent),
                  onPressed: () => Navigator.of(ctx).pop(true),
                  child: const Text('Áp dụng',
                      style: TextStyle(color: Colors.white)),
                ),
              ],
            );
          },
        );
      },
    );
    if (!mounted) return;
    if (confirmed == true) {
      _keepAliveThisSession = keepAlive;
      _clipboardAllowedThisSession = allowClipboard;
      await bind.mainSetLocalOption(
        key: _kIosKeepAliveDefaultOption,
        value: keepAlive ? 'Y' : 'N',
      );
      await bind.mainSetLocalOption(
        key: _kIosClipboardDefaultOption,
        value: allowClipboard ? 'Y' : 'N',
      );
      if (dontAskAgain) {
        await bind.mainSetLocalOption(
          key: _kIosSkipSessionPromptOption,
          value: 'Y',
        );
      }
      unawaited(_setIosKeepAlive(_keepAliveThisSession));
      if (_clipboardAllowedThisSession) {
        await _pushIosClipboardToPc(force: true);
      }
    } else {
      // Keep background alive active by default even if dismissed
      unawaited(_setIosKeepAlive(_keepAliveThisSession));
    }
  }

  @override
  Future<void> dispose() async {
    _softInputCoalesceTimer?.cancel();
    _textController.removeListener(_onSoftKeyboardTextChanged);
    InputModel.onRemoteMouseDown = null;
    _dnviewkeyController.dispose();
    WidgetsBinding.instance.removeObserver(this);
    if (isIOS) {
      unawaited(_setIosKeepAlive(false));
    }
    unawaited(bind.sessionClose(sessionId: sessionId));
    // https://github.com/flutter/flutter/issues/64935
    super.dispose();
    gFFI.dialogManager.hideMobileActionsOverlay(store: false);
    gFFI.inputModel.listenToMouse(false);
    gFFI.imageModel.disposeImage();
    gFFI.cursorModel.disposeImages();
    await gFFI.invokeMethod("enable_soft_keyboard", true);
    _mobileFocusNode.dispose();
    _physicalFocusNode.dispose();
    _tvToolbarScope.dispose();
    await gFFI.close();
    _timer?.cancel();
    _bgDisconnectTimer?.cancel();
    _tiltHideTimer?.cancel();
    _controlPanelVisible.dispose();
    if (isAndroid) {
      _orientationChannel.setMethodCallHandler(null);
      _keyboardChannel.setMethodCallHandler(null);
      unawaited(_keyboardChannel.invokeMethod('close'));
    }
    _iosPhysicalKeyboardRefocusTimer?.cancel();
    gFFI.dialogManager.dismissAll();
    await SystemChrome.setPreferredOrientations([]);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
        overlays: SystemUiOverlay.values);
    if (!isWeb) {
      WakelockManager.disable(_wakelockKey);
    }
    await keyboardSubscription.cancel();
    removeSharedStates(widget.id);
    // `on_voice_call_closed` should be called when the connection is ended.
    // The inner logic of `on_voice_call_closed` will check if the voice call is active.
    // Only one client is considered here for now.
    gFFI.chatModel.onVoiceCallClosed("End connetion");
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
      if (state == AppLifecycleState.resumed) {
      _bgDisconnectTimer?.cancel();
      _bgDisconnectTimer = null;
      final pausedDuration = _pausedAt == null
          ? Duration.zero
          : DateTime.now().difference(_pausedAt!);
      _pausedAt = null;
      final raw =
          bind.mainGetLocalOption(key: kOptionBackgroundDisconnectMinutes);
      final minutes = int.tryParse(raw.isEmpty ? '5' : raw) ?? 5;
      if (minutes > 0 && pausedDuration >= Duration(minutes: minutes)) {
        if (isIOS) {
          unawaited(_setIosKeepAlive(false));
        }
        unawaited(bind.sessionClose(sessionId: sessionId));
        closeConnection();
        return;
      }
      if (_keepAliveThisSession && isIOS) {
        unawaited(_setIosKeepAlive(true));
      }
      if (_clipboardAllowedThisSession) {
        if (isIOS) {
          Future.delayed(const Duration(milliseconds: 180), () {
            if (mounted && _clipboardAllowedThisSession) {
              _pushIosClipboardToPc();
            }
          });
        } else {
          trySyncClipboard();
        }
      }
      final connState = bind.sessionGetCommonSync(
              sessionId: sessionId, key: 'conn_state', param: '') ??
          '';
      if (connState == 'connecting') {
        return;
      }
      if (connState == 'connected' && gFFI.ffiModel.pi.isSet.isTrue) {
        // Always request a fresh keyframe on resume so video never freezes after backgrounding.
        bind.sessionRefresh(
            sessionId: sessionId,
            display: gFFI.ffiModel.pi.currentDisplay);
        return;
      }
      // Still within the user's configured background timeout window (or always-keep):
      // auto-reconnect seamlessly if OS/network dropped the socket while backgrounded.
      gFFI.dialogManager.dismissAll();
      bind.sessionReconnect(sessionId: sessionId, forceRelay: false);
    } else if (state == AppLifecycleState.paused) {
      _pausedAt ??= DateTime.now();
      _bgDisconnectTimer?.cancel();
      if (_keepAliveThisSession && isIOS) {
        unawaited(_setIosKeepAlive(true));
      }
      final raw =
          bind.mainGetLocalOption(key: kOptionBackgroundDisconnectMinutes);
      final minutes = int.tryParse(raw.isEmpty ? '5' : raw) ?? 5;
      if (minutes > 0) {
        _bgDisconnectTimer = Timer(Duration(minutes: minutes), () {
          if (isIOS) {
            unawaited(_setIosKeepAlive(false));
          }
          unawaited(bind.sessionClose(sessionId: sessionId));
          if (mounted) {
            closeConnection();
          }
        });
      }
    }
  }

  // For client side
  // When swithing from other app to this app, try to sync clipboard.
  void trySyncClipboard() {
    gFFI.invokeMethod("try_sync_clipboard");
  }

  // to-do: It should be better to use transparent color instead of the bgColor.
  // But for now, the transparent color will cause the canvas to be white.
  // I'm sure that the white color is caused by the Overlay widget in BlockableOverlay.
  // But I don't know why and how to fix it.
  Widget emptyOverlay(Color bgColor) => BlockableOverlay(
        /// the Overlay key will be set with _blockableOverlayState in BlockableOverlay
        /// see override build() in [BlockableOverlay]
        state: _blockableOverlayState,
        underlying: Container(
          color: bgColor,
        ),
      );

  void onSoftKeyboardChanged(bool visible) {
    if (!visible) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: []);
      // [pi.version.isNotEmpty] -> check ready or not, avoid login without soft-keyboard
      if (gFFI.chatModel.chatWindowOverlayEntry == null &&
          gFFI.ffiModel.pi.version.isNotEmpty) {
        gFFI.invokeMethod("enable_soft_keyboard", false);
      }
      if (isIOS) {
        _iosPhysicalKeyboardRefocusTimer?.cancel();
        _iosPhysicalKeyboardRefocusTimer =
            Timer(Duration(milliseconds: 100), () {
          if (!mounted) return;
          _physicalFocusNode.unfocus();
          _iosPhysicalKeyboardRefocusTimer =
              Timer(Duration(milliseconds: 50), () {
            if (!mounted) return;
            _physicalFocusNode.requestFocus();
          });
        });
      }
    } else {
      _iosPhysicalKeyboardRefocusTimer?.cancel();
      _iosPhysicalKeyboardRefocusTimer = null;
      _timer?.cancel();
      _timer = Timer(kMobileDelaySoftKeyboardFocus, () {
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
            overlays: SystemUiOverlay.values);
        _mobileFocusNode.requestFocus();
      });
    }
    // update for Scaffold
    setState(() {});
  }

  void _enqueueSoftKb(Future<void> Function() task) {
    _softKbQueue = _softKbQueue.then((_) async {
      if (!mounted) return;
      await task();
    }).catchError((_) {});
  }

  Future<void> _sendSoftKbKey(String name) async {
    if (!mounted || !inputModel.keyboardPerm || inputModel.isViewCamera) return;
    await bind.sessionInputKey(
      sessionId: sessionId,
      name: name,
      down: false,
      press: true,
      alt: false,
      ctrl: false,
      shift: false,
      command: false,
    );
  }

  Future<void> _sendSoftKbText(String content) async {
    if (!mounted || content.isEmpty) return;
    if (!inputModel.keyboardPerm || inputModel.isViewCamera) return;
    if (content == '\n') {
      await _sendSoftKbKey('VK_RETURN');
      return;
    }
    if (content == ' ') {
      await _sendSoftKbKey('VK_SPACE');
      return;
    }
    await bind.sessionInputString(sessionId: sessionId, value: content);
  }

  void _handleUnifiedSoftKeyboardInput(String newValue) {
    final val = _textController.value;
    if (val.isComposingRangeValid && !val.composing.isCollapsed) {
      return;
    }
    var oldValue = _value;
    _value = newValue;
    if (oldValue.isNotEmpty &&
        newValue.isNotEmpty &&
        oldValue[0] == '1' &&
        newValue[0] != '1') {
      oldValue = '';
    }
    final edit = computeSoftKeyboardEdit(oldValue, newValue);
    final backspaces = edit.backspaces > kMaxSoftKeyboardBackspaces
        ? kMaxSoftKeyboardBackspaces
        : edit.backspaces;
    final content = edit.inserted;
    if (backspaces == 0 && content.isEmpty) return;
    final shouldOpenVirtualKb = oldValue != '' &&
        content.length == 2 &&
        (content == '""' ||
            content == '()' ||
            content == '[]' ||
            content == '<>' ||
            content == '{}' ||
            content == '”“' ||
            content == '《》' ||
            content == '（）' ||
            content == '【】');
    if ((_pcModCtrl || _pcModAlt || _pcModWin) &&
        backspaces == 0 &&
        content.length == 1) {
      final ch = content;
      if (ch == '\n') {
        unawaited(_sendPcBarKey('Enter'));
      } else if (ch == ' ') {
        unawaited(_sendPcBarKey('Space'));
      } else {
        unawaited(_sendPcBarKey(ch.toUpperCase()));
      }
      return;
    }
    if (content == '\n' && backspaces == 0) {
      unawaited(_sendSoftKbKey('VK_RETURN'));
    } else if (content == ' ' && backspaces == 0) {
      unawaited(_sendSoftKbKey('VK_SPACE'));
    } else {
      bind.sessionGetCommonSync(
        sessionId: sessionId,
        key: 'input_edit',
        param: '$backspaces:$content',
      );
      if (shouldOpenVirtualKb && mounted) {
        openSystemKeyboard();
      }
    }
  }

  void _flushSoftKeyboardInput() {
    if (!mounted) return;
    final val = _textController.value;
    if (val.isComposingRangeValid && !val.composing.isCollapsed) {
      return;
    }
    final committed = committedText(val);
    if (committed != _value) {
      _handleUnifiedSoftKeyboardInput(committed);
    }
  }

  void _onSoftKeyboardTextChanged() {
    final val = _textController.value;
    if (val.isComposingRangeValid && !val.composing.isCollapsed) {
      return;
    }
    final committed = committedText(val);
    if (committed == _value) return;
    var prev = _value;
    if (prev.isNotEmpty &&
        committed.isNotEmpty &&
        prev[0] == '1' &&
        committed[0] != '1') {
      prev = '';
    }
    final edit = computeSoftKeyboardEdit(prev, committed);
    _softInputCoalesceTimer?.cancel();
    if (edit.backspaces == 0 && edit.inserted.length == 1) {
      _flushSoftKeyboardInput();
    } else {
      _softInputCoalesceTimer =
          Timer(const Duration(milliseconds: 15), _flushSoftKeyboardInput);
    }
  }

  // handle mobile virtual keyboard
  void handleSoftKeyboardInput(String newValue) {
    _onSoftKeyboardTextChanged();
  }
  
  void inputChar(String char) {
    if (char == '\n') {
      char = 'VK_RETURN';
    } else if (char == ' ') {
      char = 'VK_SPACE';
    }
    inputModel.inputKey(char);
  }

  void openSystemKeyboard() {
    if (isAndroid) {
      unawaited(_keyboardChannel.invokeMethod('toggle'));
      return;
    }
    final nextShow = !_showEdit;
    unawaited(gFFI.invokeMethod("enable_soft_keyboard", nextShow));
    setState(() {
      gFFI.inputModel.keyboardLockMouse = false;
      if (nextShow) {
        gFFI.inputModel.virtualMouseActive = false;
      }
      _showEdit = nextShow;
    });
    if (nextShow) {
      if (isIOS) {
        _dnviewkeyController.start(_mobileFocusNode);
      } else {
        _mobileFocusNode.requestFocus();
      }
      SystemChannels.textInput.invokeMethod('TextInput.show');
    } else {
      if (isIOS) {
        _dnviewkeyController.stop(_mobileFocusNode);
      } else {
        _mobileFocusNode.unfocus();
      }
      SystemChannels.textInput.invokeMethod('TextInput.hide');
    }
  }

  void _loadCustomPcBarKeys() {
    final raw = bind.mainGetLocalOption(key: _kCustomSysKbPcKeysOption);
    if (raw.trim().isNotEmpty) {
      final parsed = raw
          .split(',')
          .map((e) => e.trim())
          .where((e) => _fullPcKeyboardCatalog.contains(e))
          .toList();
      if (parsed.isNotEmpty) {
        _pcBarKeys = parsed;
      }
    }
  }

  Future<void> _saveCustomPcBarKeys(List<String> keys) async {
    setState(() => _pcBarKeys = keys);
    await bind.mainSetLocalOption(
      key: _kCustomSysKbPcKeysOption,
      value: keys.join(','),
    );
  }

  Future<void> _sendPcBarKey(String label) async {
    if (label == '...') {
      _showFullInteractivePcKeyboardDialog();
      return;
    }
    if (!gFFI.inputModel.keyboardPerm || gFFI.inputModel.isViewCamera) return;
    switch (label) {
      case 'Ctrl':
        setState(() => _pcModCtrl = !_pcModCtrl);
        return;
      case 'Alt':
        setState(() => _pcModAlt = !_pcModAlt);
        return;
      case 'Shift':
        setState(() => _pcModShift = !_pcModShift);
        return;
      case 'Win':
        if (_pcModWin) {
          bind.sessionGetCommonSync(
            sessionId: sessionId,
            key: 'input_key',
            param: 'VK_LWIN:0:0:0:0',
          );
          setState(() => _pcModWin = false);
        } else {
          setState(() => _pcModWin = true);
        }
        return;
    }

    void tapVk(String vk,
        {bool alt = false,
        bool ctrl = false,
        bool shift = false,
        bool command = false}) {
      final useCtrl = ctrl || _pcModCtrl;
      final useAlt = alt || _pcModAlt;
      final useShift = shift || _pcModShift;
      final useCmd = command || _pcModWin;
      bind.sessionGetCommonSync(
        sessionId: sessionId,
        key: 'input_key',
        param:
            '$vk:${useCtrl ? 1 : 0}:${useAlt ? 1 : 0}:${useShift ? 1 : 0}:${useCmd ? 1 : 0}',
      );
      if (_pcModCtrl || _pcModAlt || _pcModShift || _pcModWin) {
        if (mounted) {
          setState(() {
            _pcModCtrl = false;
            _pcModAlt = false;
            _pcModShift = false;
            _pcModWin = false;
          });
        }
      }
    }

    switch (label) {
      case 'Esc':
        tapVk('VK_ESCAPE');
        break;
      case 'Tab':
        tapVk('VK_TAB');
        break;
      case 'Del':
        if (_pcModCtrl && _pcModAlt) {
          setState(() {
            _pcModCtrl = false;
            _pcModAlt = false;
            _pcModShift = false;
            _pcModWin = false;
          });
          unawaited(bind.sessionCtrlAltDel(sessionId: sessionId));
        } else {
          tapVk('VK_DELETE');
        }
        break;
      case 'Home':
        tapVk('VK_HOME');
        break;
      case 'End':
        tapVk('VK_END');
        break;
      case 'PgUp':
        tapVk('VK_PRIOR');
        break;
      case 'PgDn':
        tapVk('VK_NEXT');
        break;
      case 'PrtSc':
        tapVk('VK_SNAPSHOT');
        break;
      case 'ScrollLock':
        tapVk('VK_SCROLL');
        break;
      case 'Pause':
        tapVk('VK_PAUSE');
        break;
      case 'Ins':
        tapVk('VK_INSERT');
        break;
      case 'CapsLock':
      case 'Caps':
        tapVk('VK_CAPITAL');
        break;
      case '`':
        tapVk('`');
        break;
      case '-':
        tapVk('VK_MINUS');
        break;
      case '=':
        tapVk('VK_PLUS');
        break;
      case '[':
        tapVk('VK_LBRACKET');
        break;
      case ']':
        tapVk('VK_RBRACKET');
        break;
      case '\\':
        tapVk('VK_BACKSLASH');
        break;
      case ';':
        tapVk('VK_SEMICOLON');
        break;
      case "'":
        tapVk('VK_QUOTE');
        break;
      case ',':
        tapVk('VK_COMMA');
        break;
      case '.':
        tapVk('.');
        break;
      case '/':
        tapVk('VK_SLASH');
        break;
      case 'Space':
        tapVk('VK_SPACE');
        break;
      case 'Enter':
        tapVk('VK_RETURN');
        break;
      case 'Backspace':
        tapVk('VK_BACK');
        break;
      case 'Menu':
        tapVk('VK_APPS');
        break;
      case '←':
        tapVk('VK_LEFT');
        break;
      case '↑':
        tapVk('VK_UP');
        break;
      case '↓':
        tapVk('VK_DOWN');
        break;
      case '→':
        tapVk('VK_RIGHT');
        break;
      case 'Ctrl+A':
        tapVk('VK_A', ctrl: true);
        break;
      case 'Ctrl+C':
        tapVk('VK_C', ctrl: true);
        break;
      case 'Ctrl+V':
        tapVk('VK_V', ctrl: true);
        break;
      case 'Ctrl+X':
        tapVk('VK_X', ctrl: true);
        break;
      case 'Ctrl+Z':
        tapVk('VK_Z', ctrl: true);
        break;
      case 'Ctrl+Y':
        tapVk('VK_Y', ctrl: true);
        break;
      case 'Ctrl+S':
        tapVk('VK_S', ctrl: true);
        break;
      case 'Ctrl+F':
        tapVk('VK_F', ctrl: true);
        break;
      case 'Ctrl+W':
        tapVk('VK_W', ctrl: true);
        break;
      case 'Ctrl+T':
        tapVk('VK_T', ctrl: true);
        break;
      case 'Ctrl+N':
        tapVk('VK_N', ctrl: true);
        break;
      case 'Ctrl+R':
        tapVk('VK_R', ctrl: true);
        break;
      case 'Alt+Tab':
        tapVk('VK_TAB', alt: true);
        break;
      case 'Alt+F4':
        tapVk('VK_F4', alt: true);
        break;
      case 'Win+D':
        tapVk('VK_D', command: true);
        break;
      case 'Win+E':
        tapVk('VK_E', command: true);
        break;
      case 'Win+R':
        tapVk('VK_R', command: true);
        break;
      case 'Win+L':
        tapVk('VK_L', command: true);
        break;
      case 'Ctrl+Shift+Esc':
        tapVk('VK_ESCAPE', ctrl: true, shift: true);
        break;
      case 'Ctrl+Alt+Del':
        unawaited(bind.sessionCtrlAltDel(sessionId: sessionId));
        break;
      default:
        if (label.startsWith('F') && label.length <= 3) {
          tapVk('VK_$label');
        } else if (label.length == 1 && RegExp(r'^[A-Z0-9]$').hasMatch(label)) {
          tapVk('VK_$label');
        }
        break;
    }
  }

  void _showFullPcKeyboardPicker(
      List<String> selected, VoidCallback refreshParent) {
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          backgroundColor: const Color(0xFF1C1F26),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Text(
            'Toàn bộ phím PC',
            style: TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w700),
          ),
          content: SizedBox(
            width: double.maxFinite,
            height: 360,
            child: SingleChildScrollView(
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: _fullPcKeyboardCatalog.map((k) {
                  final active = selected.contains(k);
                  return FilterChip(
                    label: Text(k),
                    selected: active,
                    selectedColor: const Color(0xFF2563EB),
                    checkmarkColor: Colors.white,
                    backgroundColor: const Color(0xFF2B313D),
                    labelStyle: TextStyle(
                      color: active ? Colors.white : Colors.white70,
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                    onSelected: (v) {
                      setDlgState(() {
                        if (v) {
                          if (!selected.contains(k)) selected.add(k);
                        } else if (selected.length > 1) {
                          selected.remove(k);
                        }
                      });
                      refreshParent();
                    },
                  );
                }).toList(),
              ),
            ),
          ),
          actions: [
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF2563EB)),
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Xong', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    );
  }

  void _showCustomizePcBarDialog() {
    final selected = List<String>.from(_pcBarKeys);
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          final mergedOptions = <String>[
            ..._allPcBarKeyOptions,
            ...selected.where((k) => !_allPcBarKeyOptions.contains(k)),
          ];
          return AlertDialog(
            backgroundColor: const Color(0xFF1C1F26),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16)),
            title: Row(
              children: [
                const Expanded(
                  child: Text(
                    'Tùy chỉnh phím PC',
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w700),
                  ),
                ),
                TextButton.icon(
                  onPressed: () => _showFullPcKeyboardPicker(
                      selected, () => setDlgState(() {})),
                  icon: const Icon(Icons.apps_rounded,
                      color: Color(0xFF60A5FA), size: 18),
                  label: const Text(
                    'Thêm phím',
                    style: TextStyle(
                        color: Color(0xFF60A5FA),
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: double.maxFinite,
              child: SingleChildScrollView(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: mergedOptions.map((k) {
                    final active = selected.contains(k);
                    return FilterChip(
                      label: Text(k),
                      selected: active,
                      selectedColor: const Color(0xFF2563EB),
                      checkmarkColor: Colors.white,
                      backgroundColor: const Color(0xFF2B313D),
                      labelStyle: TextStyle(
                        color: active ? Colors.white : Colors.white70,
                        fontWeight: FontWeight.w600,
                        fontSize: 12,
                      ),
                      onSelected: (v) {
                        setDlgState(() {
                          if (v) {
                            if (!selected.contains(k)) selected.add(k);
                          } else if (selected.length > 1) {
                            selected.remove(k);
                          }
                        });
                      },
                    );
                  }).toList(),
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('Hủy',
                    style: TextStyle(color: Colors.white70)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF2563EB)),
                onPressed: () {
                  _saveCustomPcBarKeys(selected);
                  Navigator.of(ctx).pop();
                },
                child:
                    const Text('Lưu', style: TextStyle(color: Colors.white)),
              ),
            ],
          );
        },
      ),
    );
  }

  void _showFullInteractivePcKeyboardDialog() {
    setState(() => _showFullPcKeyboardPopup = !_showFullPcKeyboardPopup);
  }

  Widget _buildMovableFullPcKeyboardPopup(BuildContext context) {
    const rows = <List<Map<String, dynamic>>>[
      [
        {'k': 'Esc', 'w': 46.0},
        {'k': 'F1', 'w': 38.0},
        {'k': 'F2', 'w': 38.0},
        {'k': 'F3', 'w': 38.0},
        {'k': 'F4', 'w': 38.0},
        {'k': 'F5', 'w': 38.0},
        {'k': 'F6', 'w': 38.0},
        {'k': 'F7', 'w': 38.0},
        {'k': 'F8', 'w': 38.0},
        {'k': 'F9', 'w': 38.0},
        {'k': 'F10', 'w': 40.0},
        {'k': 'F11', 'w': 40.0},
        {'k': 'F12', 'w': 40.0},
        {'k': 'PrtSc', 'w': 48.0},
        {'k': 'Ins', 'w': 40.0},
        {'k': 'Del', 'w': 42.0},
      ],
      [
        {'k': '`', 'w': 36.0},
        {'k': '1', 'w': 38.0},
        {'k': '2', 'w': 38.0},
        {'k': '3', 'w': 38.0},
        {'k': '4', 'w': 38.0},
        {'k': '5', 'w': 38.0},
        {'k': '6', 'w': 38.0},
        {'k': '7', 'w': 38.0},
        {'k': '8', 'w': 38.0},
        {'k': '9', 'w': 38.0},
        {'k': '0', 'w': 38.0},
        {'k': '-', 'w': 36.0},
        {'k': '=', 'w': 36.0},
        {'k': 'Backspace', 'w': 82.0},
      ],
      [
        {'k': 'Tab', 'w': 56.0},
        {'k': 'Q', 'w': 38.0},
        {'k': 'W', 'w': 38.0},
        {'k': 'E', 'w': 38.0},
        {'k': 'R', 'w': 38.0},
        {'k': 'T', 'w': 38.0},
        {'k': 'Y', 'w': 38.0},
        {'k': 'U', 'w': 38.0},
        {'k': 'I', 'w': 38.0},
        {'k': 'O', 'w': 38.0},
        {'k': 'P', 'w': 38.0},
        {'k': '[', 'w': 36.0},
        {'k': ']', 'w': 36.0},
        {'k': '\\', 'w': 48.0},
      ],
      [
        {'k': 'Caps', 'w': 66.0},
        {'k': 'A', 'w': 38.0},
        {'k': 'S', 'w': 38.0},
        {'k': 'D', 'w': 38.0},
        {'k': 'F', 'w': 38.0},
        {'k': 'G', 'w': 38.0},
        {'k': 'H', 'w': 38.0},
        {'k': 'J', 'w': 38.0},
        {'k': 'K', 'w': 38.0},
        {'k': 'L', 'w': 38.0},
        {'k': ';', 'w': 36.0},
        {'k': "'", 'w': 36.0},
        {'k': 'Enter', 'w': 78.0},
      ],
      [
        {'k': 'Shift', 'w': 84.0},
        {'k': 'Z', 'w': 38.0},
        {'k': 'X', 'w': 38.0},
        {'k': 'C', 'w': 38.0},
        {'k': 'V', 'w': 38.0},
        {'k': 'B', 'w': 38.0},
        {'k': 'N', 'w': 38.0},
        {'k': 'M', 'w': 38.0},
        {'k': ',', 'w': 36.0},
        {'k': '.', 'w': 36.0},
        {'k': '/', 'w': 36.0},
        {'k': '↑', 'w': 42.0},
        {'k': 'Shift', 'w': 58.0},
      ],
      [
        {'k': 'Ctrl', 'w': 52.0},
        {'k': 'Win', 'w': 46.0},
        {'k': 'Alt', 'w': 46.0},
        {'k': 'Space', 'w': 210.0},
        {'k': 'Alt', 'w': 46.0},
        {'k': 'Menu', 'w': 52.0},
        {'k': 'Ctrl', 'w': 48.0},
        {'k': '←', 'w': 42.0},
        {'k': '↓', 'w': 42.0},
        {'k': '→', 'w': 42.0},
      ],
      [
        {'k': 'Home', 'w': 52.0},
        {'k': 'End', 'w': 46.0},
        {'k': 'PgUp', 'w': 52.0},
        {'k': 'PgDn', 'w': 52.0},
        {'k': 'Ctrl+A', 'w': 58.0},
        {'k': 'Ctrl+C', 'w': 58.0},
        {'k': 'Ctrl+V', 'w': 58.0},
        {'k': 'Ctrl+X', 'w': 58.0},
        {'k': 'Ctrl+Z', 'w': 58.0},
        {'k': 'Alt+Tab', 'w': 64.0},
        {'k': 'Alt+F4', 'w': 60.0},
        {'k': 'Win+D', 'w': 56.0},
        {'k': 'Ctrl+Alt+Del', 'w': 88.0},
      ],
    ];
    final screen = MediaQuery.of(context).size;
    final popupW = (screen.width - 16).clamp(280.0, 680.0);
    final maxLeft = (screen.width - popupW).clamp(0.0, screen.width);
    final maxTop = (screen.height - 260.0).clamp(0.0, screen.height);
    final left = _pcKbPopupOffset.dx.clamp(0.0, maxLeft);
    final top = _pcKbPopupOffset.dy.clamp(0.0, maxTop);

    return Positioned(
      left: left,
      top: top,
      width: popupW,
      child: Material(
        color: const Color(0xEE161A22),
        elevation: 10,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.white24, width: 1),
          ),
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanUpdate: (d) {
                  setState(() {
                    _pcKbPopupOffset = Offset(
                      (_pcKbPopupOffset.dx + d.delta.dx).clamp(0.0, maxLeft),
                      (_pcKbPopupOffset.dy + d.delta.dy).clamp(0.0, maxTop),
                    );
                  });
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      const Icon(Icons.drag_indicator_rounded,
                          color: Colors.white54, size: 18),
                      const SizedBox(width: 4),
                      const Expanded(
                        child: Text(
                          'Bàn phím PC (kéo để di chuyển)',
                          style: TextStyle(
                              fontFamily: 'VNFont',
                              color: Colors.white,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700),
                        ),
                      ),
                      GestureDetector(
                        onTap: () =>
                            setState(() => _showFullPcKeyboardPopup = false),
                        child: const Padding(
                          padding: EdgeInsets.all(2),
                          child: Icon(Icons.close_rounded,
                              color: Colors.redAccent, size: 20),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 4),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: rows.map((row) {
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: row.map((item) {
                          final k = item['k'] as String;
                          final w = item['w'] as double;
                          final isLatched = (k == 'Ctrl' && _pcModCtrl) ||
                              (k == 'Alt' && _pcModAlt) ||
                              (k == 'Shift' && _pcModShift) ||
                              (k == 'Win' && _pcModWin);
                          return Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: Material(
                              color: isLatched
                                  ? const Color(0xFF2563EB)
                                  : const Color(0xFF262D3B),
                              borderRadius: BorderRadius.circular(6),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(6),
                                onTap: () => _sendPcBarKey(k),
                                child: Container(
                                  width: w,
                                  height: 34,
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(
                                        color: Colors.white12, width: 0.7),
                                  ),
                                  child: Text(
                                    k,
                                    maxLines: 1,
                                    overflow: TextOverflow.clip,
                                    style: const TextStyle(
                                      fontFamily: 'VNFont',
                                      color: Colors.white,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    );
                  }).toList(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSystemKeyboardPcBar() {
    return Container(
      height: 44,
      decoration: const BoxDecoration(
        color: Color(0xFF161A22),
        border: Border(
          top: BorderSide(color: Colors.white12, width: 0.8),
        ),
      ),
      child: Row(
        children: [
          // Far left: customize & add full PC keys button
          InkWell(
            onTap: _showCustomizePcBarDialog,
            child: Container(
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              alignment: Alignment.center,
              decoration: const BoxDecoration(
                border: Border(
                  right: BorderSide(color: Colors.white12, width: 0.8),
                ),
              ),
              child: const Icon(
                Icons.tune_rounded,
                color: Colors.white,
                size: 20,
              ),
            ),
          ),
          // Middle: press-and-hold reorderable PC keys
          Expanded(
            child: ReorderableListView.builder(
              scrollDirection: Axis.horizontal,
              buildDefaultDragHandles: false,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              itemCount: _pcBarKeys.length,
              onReorder: (oldIndex, newIndex) {
                if (newIndex > oldIndex) newIndex -= 1;
                final updated = List<String>.from(_pcBarKeys);
                final item = updated.removeAt(oldIndex);
                updated.insert(newIndex, item);
                _saveCustomPcBarKeys(updated);
              },
              itemBuilder: (_, idx) {
                final label = _pcBarKeys[idx];
                final isLatched = (label == 'Ctrl' && _pcModCtrl) ||
                    (label == 'Alt' && _pcModAlt) ||
                    (label == 'Shift' && _pcModShift) ||
                    (label == 'Win' && _pcModWin);
                return ReorderableDelayedDragStartListener(
                  key: ValueKey('pcbar_$label'),
                  index: idx,
                  child: Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Material(
                      color: isLatched
                          ? const Color(0xFF2563EB)
                          : const Color(0xFF2A303C),
                      borderRadius: BorderRadius.circular(8),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () => _sendPcBarKey(label),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          alignment: Alignment.center,
                          child: Text(
                            label,
                            style: const TextStyle(
                              fontFamily: 'VNFont',
                              color: Colors.white,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          // Far right: transparent X close button
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: openSystemKeyboard,
            child: const SizedBox(
              width: 38,
              height: 44,
              child: Icon(
                Icons.close_rounded,
                color: Colors.redAccent,
                size: 21,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _bottomWidget() => _showGestureHelp ? getGestureHelp() : Offstage();

  @override
  Widget build(BuildContext context) {
    final keyboardIsVisible =
        keyboardVisibilityController.isVisible && _showEdit;
    final showActionButton = _showGestureHelp;

    return WillPopScope(
      onWillPop: () async {
        clientClose(sessionId, gFFI.dialogManager);
        return false;
      },
      child: Actions(
        actions: {
          TvMenuIntent: CallbackAction<TvMenuIntent>(
              onInvoke: (_) => _toggleTvToolbar()),
        },
        child: Scaffold(
          // workaround for https://github.com/rustdesk/rustdesk/issues/3131
          floatingActionButtonLocation: keyboardIsVisible
              ? FABLocation(FloatingActionButtonLocation.endFloat, 0, -35)
              : null,
          floatingActionButton: !showActionButton
              ? null
              : FloatingActionButton(
                  mini: !keyboardIsVisible,
                  child: Icon(
                    (keyboardIsVisible || _showGestureHelp)
                        ? Icons.expand_more
                        : Icons.expand_less,
                    color: Colors.white,
                  ),
                  backgroundColor: MyTheme.accent,
                  onPressed: () {
                    setState(() {
                      if (keyboardIsVisible) {
                        _showEdit = false;
                        gFFI.invokeMethod("enable_soft_keyboard", false);
                        _mobileFocusNode.unfocus();
                        _physicalFocusNode.requestFocus();
                      } else if (_showGestureHelp) {
                        _showGestureHelp = false;
                      } else {
                        _showBar = !_showBar;
                      }
                    });
                  }),
          bottomNavigationBar: Obx(() => Stack(
                alignment: Alignment.bottomCenter,
                children: [
                  gFFI.ffiModel.pi.isSet.isTrue &&
                          gFFI.ffiModel.waitForFirstImage.isTrue
                      ? emptyOverlay(MyTheme.canvasColor)
                      : () {
                          gFFI.ffiModel.tryShowAndroidActionsOverlay();
                          return Offstage();
                        }(),
                  _bottomWidget(),
                  gFFI.ffiModel.pi.isSet.isFalse
                      ? emptyOverlay(MyTheme.canvasColor)
                      : Offstage(),
                ],
              )),
          body: Obx(
            () => getRawPointerAndKeyBody(Overlay(
              initialEntries: [
                OverlayEntry(builder: (context) {
                  return Container(
                    color: Colors.black,
                    child: isWebDesktop
                        ? getBodyForDesktopWithListener()
                        : SafeArea(
                            child:
                                OrientationBuilder(builder: (ctx, orientation) {
                              if (_currentOrientation != orientation) {
                                Timer(const Duration(milliseconds: 200), () {
                                  gFFI.dialogManager
                                      .resetMobileActionsOverlay(ffi: gFFI);
                                  _currentOrientation = orientation;
                                  gFFI.canvasModel.updateViewStyle();
                                });
                              }
                              return Container(
                                color: MyTheme.canvasColor,
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    Positioned.fill(
                                      child: inputModel.isPhysicalMouse.value
                                          ? getBodyForMobile()
                                          : RawTouchGestureDetectorRegion(
                                              child: getBodyForMobile(),
                                              ffi: gFFI,
                                            ),
                                    ),
                                    if (_showFullPcKeyboardPopup)
                                      _buildMovableFullPcKeyboardPopup(context),
                                    if (_showEdit)
                                      Positioned(
                                        left: 0,
                                        right: 0,
                                        bottom: 0,
                                        child: _buildSystemKeyboardPcBar(),
                                      ),
                                  ],
                                ),
                              );
                            }),
                          ),
                  );
                })
              ],
            )),
          )),
      ),
    );
  }

  void _toggleTvToolbar() {
    if (_tvToolbarScope.hasFocus) {
      _physicalFocusNode.requestFocus();
      return;
    }
    if (!_showBar) {
      setState(() => _showBar = true);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _tvToolbarScope.traversalDescendants.firstOrNull?.requestFocus();
    });
  }

  Widget getRawPointerAndKeyBody(Widget child) {
    final ffiModel = Provider.of<FfiModel>(context);
    return RawPointerMouseRegion(
      cursor: ffiModel.keyboard ? SystemMouseCursors.none : MouseCursor.defer,
      inputModel: inputModel,
      // Disable RawKeyFocusScope before the connecting is established.
      // The "Delete" key on the soft keyboard may be grabbed when inputting the password dialog.
      child: gFFI.ffiModel.pi.isSet.isTrue
          ? TvNoFocusRing(
              child: RawKeyFocusScope(
                  focusNode: _physicalFocusNode,
                  inputModel: inputModel,
                  child: child))
          : child,
    );
  }

  Widget getBottomAppBar() {
    final ffiModel = Provider.of<FfiModel>(context);
    final bar = BottomAppBar(
      elevation: 10,
      color: MyTheme.accent,
      child: Row(
        mainAxisSize: MainAxisSize.max,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: <Widget>[
          Row(
              children: <Widget>[
                    IconButton(
                      color: Colors.white,
                      icon: Icon(Icons.clear),
                      onPressed: () {
                        clientClose(sessionId, gFFI.dialogManager);
                      },
                    ),
                    IconButton(
                      color: Colors.white,
                      icon: Icon(Icons.tv),
                      onPressed: () {
                        setState(() => _showEdit = false);
                        showOptions(context, widget.id, gFFI.dialogManager);
                      },
                    )
                  ] +
                  (isWebDesktop || ffiModel.viewOnly || !ffiModel.keyboard
                      ? []
                      : gFFI.ffiModel.isPeerAndroid
                          ? [
                              IconButton(
                                color: Colors.white,
                                  icon: Icon(Icons.keyboard),
                                  onPressed: openSystemKeyboard),
                              IconButton(
                                color: Colors.white,
                                icon: const Icon(Icons.build),
                                onPressed: () => gFFI.dialogManager
                                    .toggleMobileActionsOverlay(ffi: gFFI),
                              )
                            ]
                          : [
                              IconButton(
                                  color: Colors.white,
                                  icon: Icon(Icons.keyboard),
                                  onPressed: openSystemKeyboard),
                              IconButton(
                                color: Colors.white,
                                icon: Icon(gFFI.ffiModel.touchMode
                                    ? Icons.touch_app
                                    : Icons.mouse),
                                onPressed: () => setState(
                                    () => _showGestureHelp = !_showGestureHelp),
                              ),
                            ]) +
                  (isWeb
                      ? []
                      : <Widget>[
                          futureBuilder(
                              future: gFFI.invokeMethod(
                                  "get_value", "KEY_IS_SUPPORT_VOICE_CALL"),
                              hasData: (isSupportVoiceCall) => IconButton(
                                    color: Colors.white,
                                    icon: isAndroid && isSupportVoiceCall
                                        ? SvgPicture.asset('assets/chat.svg',
                                            colorFilter: ColorFilter.mode(
                                                Colors.white, BlendMode.srcIn))
                                        : Icon(Icons.message),
                                    onPressed: () =>
                                        isAndroid && isSupportVoiceCall
                                            ? showChatOptions(widget.id)
                                            : onPressedTextChat(widget.id),
                                  ))
                        ]) +
                  [
                    IconButton(
                      color: Colors.white,
                      icon: Icon(Icons.more_vert),
                      onPressed: () {
                        setState(() => _showEdit = false);
                        showActions(widget.id);
                      },
                    ),
                  ]),
          Obx(() => IconButton(
                color: Colors.white,
                icon: Icon(Icons.expand_more),
                onPressed: gFFI.ffiModel.waitForFirstImage.isTrue
                    ? null
                    : () {
                        setState(() => _showBar = !_showBar);
                      },
              )),
        ],
      ),
    );
    return FocusScope(node: _tvToolbarScope, child: bar);
  }

  bool get showCursorPaint =>
      !gFFI.ffiModel.isPeerAndroid && !gFFI.canvasModel.cursorEmbedded;

  Widget getBodyForMobile() {
    final keyboardIsVisible = keyboardVisibilityController.isVisible;
    return Container(
        color: MyTheme.canvasColor,
        child: Stack(children: () {
          final paints = [
            ImagePaint(),
            Positioned(
              top: 10,
              right: 10,
              child: QualityMonitor(gFFI.qualityMonitorModel),
            ),
            SizedBox(
              width: 1,
              height: 1,
              child: Opacity(
                opacity: 0.0,
                child: !_showEdit
                    ? Container()
                    : (isIOS
                        ? DnviewkeyHiddenInput(
                            controller: _dnviewkeyController,
                            focusNode: _mobileFocusNode,
                          )
                        : TextFormField(
                            textInputAction: TextInputAction.newline,
                            autocorrect: false,
                            enableSuggestions: false,
                            enableIMEPersonalizedLearning: false,
                            autofocus: true,
                            focusNode: _mobileFocusNode,
                            maxLines: null,
                            controller: _textController,
                            // trick way to make backspace work always
                            keyboardType: TextInputType.multiline,
                            onChanged: null,
                          )),
              ),
            ),
          ];
          if (showCursorPaint) {
            paints.add(CursorPaint(widget.id));
          }
          if (_showVirtualMouse) {
            paints.add(VirtualMousePad(ffi: gFFI));
          }
          if (_tiltTargetOrientation != null &&
              !(_showEdit && keyboardVisibilityController.isVisible) &&
              !_showGestureHelp) {
            paints.add(
              Positioned(
                left: 16,
                bottom: 20,
                child: Material(
                  color: Colors.black.withOpacity(0.84),
                  shape: const CircleBorder(),
                  elevation: 4,
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () async {
                      final target = _tiltTargetOrientation;
                      _tiltHideTimer?.cancel();
                      setState(() => _tiltTargetOrientation = null);
                      if (target == 'landscape') {
                        await SystemChrome.setPreferredOrientations([
                          DeviceOrientation.landscapeLeft,
                          DeviceOrientation.landscapeRight,
                        ]);
                      } else {
                        await SystemChrome.setPreferredOrientations([
                          DeviceOrientation.portraitUp,
                          DeviceOrientation.portraitDown,
                        ]);
                      }
                    },
                    child: const SizedBox(
                      width: 44,
                      height: 44,
                      child: Icon(
                        Icons.screen_rotation_rounded,
                        color: Colors.white,
                        size: 22,
                      ),
                    ),
                  ),
                ),
              ),
            );
          }
          paints.add(Obx(() {
            final kbVisible =
                keyboardVisibilityController.isVisible && _showEdit;
            if (gFFI.ffiModel.pi.isSet.isFalse ||
                gFFI.ffiModel.pi.displays.isEmpty ||
                kbVisible ||
                _showGestureHelp) {
              return const Offstage();
            }
            return ValueListenableBuilder<bool>(
              valueListenable: _controlPanelVisible,
              builder: (_, panelVisible, __) => RemoteControlPanel(
                id: widget.id,
                ffi: gFFI,
                visible: panelVisible,
                showVirtualMouse: _hidePcCursor,
                showVirtualMousePad: _showVirtualMouse,
                onToggleVirtualMousePad: () {
                  setState(() {
                    _showVirtualMouse = !_showVirtualMouse;
                    if (!_showVirtualMouse) {
                      gFFI.inputModel.virtualMouseActive = false;
                    }
                  });
                },
                onToggleVirtualMouse: () async {
                  final nextHide = !_hidePcCursor;
                  setState(() => _hidePcCursor = nextHide);
                  final curHide = bind.sessionGetToggleOptionSync(
                      sessionId: sessionId, arg: 'hide-pc-cursor');
                  if (curHide != nextHide) {
                    await bind.sessionToggleOption(
                        sessionId: sessionId, value: 'hide-pc-cursor');
                  }
                  final curRemote = bind.sessionGetToggleOptionSync(
                      sessionId: sessionId, arg: 'show-remote-cursor');
                  if (!curRemote) {
                    await bind.sessionToggleOption(
                        sessionId: sessionId, value: 'show-remote-cursor');
                    try {
                      ShowRemoteCursorState.find(widget.id).value = true;
                    } catch (_) {}
                  }
                },
                onClose: () => _controlPanelVisible.value = false,
                onToggleVisible: () =>
                    _controlPanelVisible.value = !_controlPanelVisible.value,
                onOpenKeyboard: openSystemKeyboard,
                onOpenSystemKeyboard: openSystemKeyboard,
                onOpenDisplayOptions: () {
                  setState(() => _showEdit = false);
                  showOptions(context, widget.id, gFFI.dialogManager);
                },
                onOpenChat: () async {
                  final isSupportVoiceCall = await gFFI.invokeMethod(
                      "get_value", "KEY_IS_SUPPORT_VOICE_CALL");
                  if (!mounted) return;
                  if (isAndroid && isSupportVoiceCall == true) {
                    showChatOptions(widget.id);
                  } else {
                    onPressedTextChat(widget.id);
                  }
                },
                onOpenMoreActions: () {
                  setState(() => _showEdit = false);
                  showActions(widget.id);
                },
                onCloseAllApps: _showCloseAllDialog,
                onDisconnect: () => clientClose(sessionId, gFFI.dialogManager),
              ),
            );
          }));
          return paints;
        }()));
  }

  Widget getBodyForDesktopWithListener() {
    final ffiModel = Provider.of<FfiModel>(context);
    var paints = <Widget>[ImagePaint()];
    if (showCursorPaint) {
      final cursor = bind.sessionGetToggleOptionSync(
          sessionId: sessionId, arg: 'show-remote-cursor');
      if (ffiModel.keyboard || cursor) {
        paints.add(CursorPaint(widget.id));
      }
    }
    return Container(
        color: MyTheme.canvasColor, child: Stack(children: paints));
  }

  List<TTextMenu> _getMobileActionMenus() {
    if (gFFI.ffiModel.pi.platform != kPeerPlatformAndroid ||
        !gFFI.ffiModel.keyboard) {
      return [];
    }
    final enabled = versionCmp(gFFI.ffiModel.pi.version, '1.41.9') >= 0;
    if (!enabled) return [];
    return [
      TTextMenu(
        child: Text(translate('Back')),
        onPressed: () => gFFI.inputModel.onMobileBack(),
      ),
      TTextMenu(
        child: Text(translate('Home')),
        onPressed: () => gFFI.inputModel.onMobileHome(),
      ),
      TTextMenu(
        child: Text(translate('Apps')),
        onPressed: () => gFFI.inputModel.onMobileApps(),
      ),
      TTextMenu(
        child: Text(translate('Volume up')),
        onPressed: () => gFFI.inputModel.onMobileVolumeUp(),
      ),
      TTextMenu(
        child: Text(translate('Volume down')),
        onPressed: () => gFFI.inputModel.onMobileVolumeDown(),
      ),
      TTextMenu(
        child: Text(translate('Power')),
        onPressed: () => gFFI.inputModel.onMobilePower(),
      ),
      TTextMenu(
        child: Text(
          gFFI.ffiModel.gameMode
              ? translate('Game Mode (ON)')
              : translate('Game Mode (OFF)'),
        ),
        onPressed: () {
          setState(() {
            gFFI.ffiModel.toggleGameMode();
            final v = gFFI.ffiModel.gameMode ? 'Y' : '';
            bind.sessionPeerOption(
                sessionId: sessionId,
                name: kOptionGameMode,
                value: v);
          });
        },
      ),
    ];
  }

  Future<void> _closeAllTaskbarApps() async {
    if (!gFFI.inputModel.keyboardPerm || gFFI.inputModel.isViewCamera) return;
    // Open Windows Run dialog (Win+R) and gracefully close all taskbar windows except VNview/Explorer.
    await bind.sessionInputKey(
      sessionId: sessionId,
      name: 'VK_LWIN',
      down: true,
      press: false,
      alt: false,
      ctrl: false,
      shift: false,
      command: true,
    );
    await Future.delayed(const Duration(milliseconds: 12));
    await bind.sessionInputKey(
      sessionId: sessionId,
      name: 'VK_R',
      down: true,
      press: false,
      alt: false,
      ctrl: false,
      shift: false,
      command: true,
    );
    await Future.delayed(const Duration(milliseconds: 12));
    await bind.sessionInputKey(
      sessionId: sessionId,
      name: 'VK_R',
      down: false,
      press: false,
      alt: false,
      ctrl: false,
      shift: false,
      command: true,
    );
    await Future.delayed(const Duration(milliseconds: 12));
    await bind.sessionInputKey(
      sessionId: sessionId,
      name: 'VK_LWIN',
      down: false,
      press: false,
      alt: false,
      ctrl: false,
      shift: false,
      command: false,
    );
    await Future.delayed(const Duration(milliseconds: 280));
    const cmd =
        'powershell -NoP -W Hidden -C "Get-Process|?{\$_.MainWindowHandle -ne 0 -and \$_.ProcessName -notmatch \'^(VNview|hoptodesk|explorer)\$\'}|%{\$_.CloseMainWindow()|Out-Null}"';
    await bind.sessionInputString(sessionId: sessionId, value: cmd);
    await Future.delayed(const Duration(milliseconds: 40));
    await bind.sessionInputKey(
      sessionId: sessionId,
      name: 'VK_RETURN',
      down: false,
      press: true,
      alt: false,
      ctrl: false,
      shift: false,
      command: false,
    );
  }

  void _showCloseAllDialog() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text(
          'Đóng tất cả',
          style: TextStyle(fontFamily: 'VNFont', fontWeight: FontWeight.w700),
        ),
        content: const Text(
          'Đóng tất cả các ứng dụng đang mở ở thanh Taskbar trên PC (giữ nguyên VNview)?',
          style: TextStyle(fontFamily: 'VNFont'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Hủy', style: TextStyle(fontFamily: 'VNFont')),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFE53935),
              foregroundColor: Colors.white,
            ),
            onPressed: () {
              Navigator.of(ctx).pop();
              _closeAllTaskbarApps();
            },
            child: const Text(
              'Đóng tất cả ứng dụng',
              style: TextStyle(fontFamily: 'VNFont', fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }

  void showActions(String id) async {
    final size = MediaQuery.of(context).size;
    final x = 120.0;
    final y = size.height;
    final mobileActionMenus = _getMobileActionMenus();
    final curBgMin =
        bind.mainGetLocalOption(key: kOptionBackgroundDisconnectMinutes);
    final bgMinVal = curBgMin.isEmpty ? '5' : curBgMin;
    final bgLabel = bgMinVal == '0' ? 'Luôn giữ' : '$bgMinVal phút';
    final menus = [
      TTextMenu(
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.settings_outlined, size: 19),
            SizedBox(width: 8),
            Text(
              'Cài đặt',
              style: TextStyle(
                fontFamily: 'VNFont',
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        onPressed: () {
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => Scaffold(
                appBar: AppBar(
                  elevation: 0,
                  centerTitle: true,
                  leading: IconButton(
                    icon: const Icon(Icons.arrow_back_ios_new, size: 18),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  title: Text(
                    translate('Settings'),
                    style: const TextStyle(
                      fontFamily: 'VNFont',
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                body: SettingsPage(),
              ),
            ),
          );
        },
      ),
      TTextMenu(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.timer_outlined, size: 19),
            const SizedBox(width: 8),
            Text(
              'Giữ kết nối ($bgLabel)',
              style: const TextStyle(
                fontFamily: 'VNFont',
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        onPressed: () => _showBackgroundKeepDialog(),
      ),
      TTextMenu(
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.layers_clear_outlined, size: 19),
            SizedBox(width: 8),
            Text(
              'Đóng tất cả',
              style: TextStyle(
                fontFamily: 'VNFont',
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        onPressed: () => _showCloseAllDialog(),
      ),
      TTextMenu(
        child: const Text(
          'Chia sẻ màn hình',
          style: TextStyle(
            fontFamily: 'VNFont',
            fontWeight: FontWeight.w700,
          ),
        ),
        onPressed: () {
          final page = ServerPage();
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => Scaffold(
                appBar: AppBar(
                  elevation: 0,
                  centerTitle: true,
                  leading: IconButton(
                    icon: const Icon(Icons.arrow_back_ios_new, size: 18),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  title: Text(
                    page.title,
                    style: const TextStyle(
                      fontFamily: 'VNFont',
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  actions: page.appBarActions,
                ),
                body: page,
              ),
            ),
          );
        },
      ),
      ...toolbarControls(context, id, gFFI),
    ];

    final List<PopupMenuEntry<int>> more = [
      ...mobileActionMenus
          .asMap()
          .entries
          .map((e) =>
              PopupMenuItem<int>(child: e.value.getChild(), value: e.key))
          .toList(),
      if (mobileActionMenus.isNotEmpty) PopupMenuDivider(),
      ...menus
          .asMap()
          .entries
          .map((e) => PopupMenuItem<int>(
              child: e.value.getChild(),
              value: e.key + mobileActionMenus.length))
          .toList(),
    ];
    () async {
      var index = await showMenu(
        context: context,
        position: RelativeRect.fromLTRB(x, y, x, y),
        items: more,
        elevation: 8,
      );
      if (index != null) {
        if (index < mobileActionMenus.length) {
          mobileActionMenus[index].onPressed?.call();
        } else if (index < mobileActionMenus.length + more.length) {
          menus[index - mobileActionMenus.length].onPressed?.call();
        }
      }
    }();
  }

  void _showBackgroundKeepDialog() {
    var current =
        bind.mainGetLocalOption(key: kOptionBackgroundDisconnectMinutes);
    if (current.isEmpty) current = '5';
    const options = [
      ('Vô hiệu hóa (luôn giữ)', '0'),
      ('1 phút', '1'),
      ('2 phút', '2'),
      ('3 phút', '3'),
      ('5 phút', '5'),
      ('10 phút', '10'),
      ('15 phút', '15'),
      ('30 phút', '30'),
      ('60 phút', '60'),
    ];
    gFFI.dialogManager.show((setDialogState, close, context) {
      return CustomAlertDialog(
        title: const Text(
          'Giữ kết nối ẩn',
          style: TextStyle(
            fontFamily: 'VNFont',
            fontWeight: FontWeight.w700,
          ),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: options.map((opt) {
              return RadioListTile<String>(
                dense: true,
                title: Text(
                  opt.$1,
                  style: const TextStyle(
                    fontFamily: 'VNFont',
                    fontWeight: FontWeight.w600,
                  ),
                ),
                value: opt.$2,
                groupValue: current,
                onChanged: (v) async {
                  if (v == null) return;
                  setDialogState(() => current = v);
                  await bind.mainSetLocalOption(
                    key: kOptionBackgroundDisconnectMinutes,
                    value: v,
                  );
                  Future.delayed(const Duration(milliseconds: 120), close);
                },
              );
            }).toList(),
          ),
        ),
      );
    }, backDismiss: true, clickMaskDismiss: true);
  }

  onPressedTextChat(String id) {
    gFFI.chatModel.changeCurrentKey(MessageKey(id, ChatModel.clientModeID));
    gFFI.chatModel.toggleChatOverlay();
  }

  showChatOptions(String id) async {
    onPressVoiceCall() => gFFI.chatModel.requestVoiceCall();
    onPressEndVoiceCall() => bind.sessionCloseVoiceCall(sessionId: sessionId);

    makeTextMenu(String label, Widget icon, VoidCallback onPressed,
            {TextStyle? labelStyle}) =>
        TTextMenu(
          child: Text(translate(label), style: labelStyle),
          trailingIcon: Transform.scale(
            scale: (isDesktop || isWebDesktop) ? 0.8 : 1,
            child: IgnorePointer(
              child: IconButton(
                onPressed: null,
                icon: icon,
              ),
            ),
          ),
          onPressed: onPressed,
        );

    final isInVoice = [
      VoiceCallStatus.waitingForResponse,
      VoiceCallStatus.connected
    ].contains(gFFI.chatModel.voiceCallStatus.value);
    final menus = [
      makeTextMenu('Text chat', Icon(Icons.message, color: MyTheme.accent),
          () => onPressedTextChat(widget.id)),
      isInVoice
          ? makeTextMenu(
              'End voice call',
              SvgPicture.asset(
                'assets/call_wait.svg',
                colorFilter:
                    ColorFilter.mode(Colors.redAccent, BlendMode.srcIn),
              ),
              onPressEndVoiceCall,
              labelStyle: TextStyle(color: Colors.redAccent))
          : makeTextMenu(
              'Voice call',
              SvgPicture.asset(
                'assets/call_wait.svg',
                colorFilter: ColorFilter.mode(MyTheme.accent, BlendMode.srcIn),
              ),
              onPressVoiceCall),
    ];

    final menuItems = menus
        .asMap()
        .entries
        .map((e) => PopupMenuItem<int>(child: e.value.getChild(), value: e.key))
        .toList();
    Future.delayed(Duration.zero, () async {
      final size = MediaQuery.of(context).size;
      final x = 120.0;
      final y = size.height;
      var index = await showMenu(
        context: context,
        position: RelativeRect.fromLTRB(x, y, x, y),
        items: menuItems,
        elevation: 8,
      );
      if (index != null && index < menus.length) {
        menus[index].onPressed?.call();
      }
    });
  }
  
  /// aka changeTouchMode
  BottomAppBar getGestureHelp() {
    return BottomAppBar(
        child: SingleChildScrollView(
            controller: ScrollController(),
            padding: EdgeInsets.symmetric(vertical: 10),
            child: GestureHelp(
                touchMode: gFFI.ffiModel.touchMode,
                onTouchModeChange: (t) {
                  gFFI.ffiModel.toggleTouchMode();
                  final v = gFFI.ffiModel.touchMode ? 'Y' : '';
                  bind.sessionPeerOption(
                      sessionId: sessionId, name: kOptionTouchMode, value: v);
                })));
  }

  // * Currently mobile does not enable map mode
  // void changePhysicalKeyboardInputMode() async {
  //   var current = await bind.sessionGetKeyboardMode(id: widget.id) ?? "legacy";
  //   gFFI.dialogManager.show((setState, close) {
  //     void setMode(String? v) async {
  //       await bind.sessionSetKeyboardMode(id: widget.id, value: v ?? "");
  //       setState(() => current = v ?? '');
  //       Future.delayed(Duration(milliseconds: 300), close);
  //     }
  //
  //     return CustomAlertDialog(
  //         title: Text(translate('Physical Keyboard Input Mode')),
  //         content: Column(mainAxisSize: MainAxisSize.min, children: [
  //           getRadio('Legacy mode', 'legacy', current, setMode),
  //           getRadio('Map mode', 'map', current, setMode),
  //         ]));
  //   }, clickMaskDismiss: true);
  // }
}

class KeyHelpTools extends StatefulWidget {
  final bool keyboardIsVisible;
  final bool showGestureHelp;

  /// need to show by external request, etc [keyboardIsVisible] or [changeTouchMode]
  bool get requestShow => keyboardIsVisible || showGestureHelp;

  KeyHelpTools(
      {required this.keyboardIsVisible, required this.showGestureHelp});

  @override
  State<KeyHelpTools> createState() => _KeyHelpToolsState();
}
class _KeyHelpToolsState extends State<KeyHelpTools> {
  var _more = true;
  var _fn = false;
  var _pin = false;
  final _keyboardVisibilityController = KeyboardVisibilityController();
  final _key = GlobalKey();

  InputModel get inputModel => gFFI.inputModel;

  Widget wrap(String text, void Function() onPressed,
      {bool? active, IconData? icon}) {
    return TextButton(
        style: TextButton.styleFrom(
          minimumSize: Size(0, 0),
          padding: EdgeInsets.symmetric(vertical: 10, horizontal: 9.75),
          //adds padding inside the button
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          //limits the touch area to the button area
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(5.0),
          ),
          backgroundColor: active == true ? MyTheme.accent80 : null,
        ),
        child: icon != null
            ? Icon(icon, size: 14, color: Colors.white)
            : Text(translate(text),
                style: TextStyle(color: Colors.white, fontSize: 11)),
        onPressed: onPressed);
  }

  _updateRect() {
    RenderObject? renderObject = _key.currentContext?.findRenderObject();
    if (renderObject == null) {
      return;
    }
    if (renderObject is RenderBox) {
      final size = renderObject.size;
      Offset pos = renderObject.localToGlobal(Offset.zero);
      gFFI.cursorModel.keyHelpToolsVisibilityChanged(
          Rect.fromLTWH(pos.dx, pos.dy, size.width, size.height),
          widget.keyboardIsVisible);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasModifierOn = inputModel.ctrl ||
        inputModel.alt ||
        inputModel.shift ||
        inputModel.command;

    if (!_pin && !hasModifierOn && !widget.requestShow) {
      gFFI.cursorModel
          .keyHelpToolsVisibilityChanged(null, widget.keyboardIsVisible);
      return Offstage();
    }
    final size = MediaQuery.of(context).size;

    final pi = gFFI.ffiModel.pi;
    final isMac = pi.platform == kPeerPlatformMacOS;
    final isWin = pi.platform == kPeerPlatformWindows;
    final isLinux = pi.platform == kPeerPlatformLinux;
    final modifiers = <Widget>[
      wrap('Ctrl ', () {
        setState(() => inputModel.ctrl = !inputModel.ctrl);
      }, active: inputModel.ctrl),
      wrap(' Alt ', () {
        setState(() => inputModel.alt = !inputModel.alt);
      }, active: inputModel.alt),
      wrap('Shift', () {
        setState(() => inputModel.shift = !inputModel.shift);
      }, active: inputModel.shift),
      wrap(isMac ? ' Cmd ' : ' Win ', () {
        setState(() => inputModel.command = !inputModel.command);
      }, active: inputModel.command),
    ];
    final keys = <Widget>[
      wrap(
          ' Fn ',
          () => setState(
                () {
                  _fn = !_fn;
                  if (_fn) {
                    _more = false;
                  }
                },
              ),
          active: _fn),
      wrap(
          '',
          () => setState(
                () => _pin = !_pin,
              ),
          active: _pin,
          icon: Icons.push_pin),
      wrap(
          ' ... ',
          () => setState(
                () {
                  _more = !_more;
                  if (_more) {
                    _fn = false;
                  }
                },
              ),
          active: _more),
    ];
    final fn = <Widget>[
      SizedBox(width: 9999),
    ];
    for (var i = 1; i <= 12; ++i) {
      final name = 'F$i';
      fn.add(wrap(name, () {
        inputModel.inputKey('VK_$name');
      }));
    }
    final more = <Widget>[
      SizedBox(width: 9999),
      wrap('Esc', () {
        inputModel.inputKey('VK_ESCAPE');
      }),
      wrap('Tab', () {
        inputModel.inputKey('VK_TAB');
      }),
      wrap('Home', () {
        inputModel.inputKey('VK_HOME');
      }),
      wrap('End', () {
        inputModel.inputKey('VK_END');
      }),
      wrap('Ins', () {
        inputModel.inputKey('VK_INSERT');
      }),
      wrap('Del', () {
        inputModel.inputKey('VK_DELETE');
      }),
      wrap('PgUp', () {
        inputModel.inputKey('VK_PRIOR');
      }),
      wrap('PgDn', () {
        inputModel.inputKey('VK_NEXT');
      }),
      // to-do: support PrtScr on Mac
      if (isWin || isLinux)
        wrap('PrtScr', () {
          inputModel.inputKey('VK_SNAPSHOT');
        }),
      if (isWin || isLinux)
        wrap('ScrollLock', () {
          inputModel.inputKey('VK_SCROLL');
        }),
      if (isWin || isLinux)
        wrap('Pause', () {
          inputModel.inputKey('VK_PAUSE');
        }),
      if (isWin || isLinux)
        // Maybe it's better to call it "Menu"
        // https://en.wikipedia.org/wiki/Menu_key
        wrap('Menu', () {
          inputModel.inputKey('Apps');
        }),
      wrap('Enter', () {
        inputModel.inputKey('VK_ENTER');
      }),
      SizedBox(width: 9999),
      wrap('', () {
        inputModel.inputKey('VK_LEFT');
      }, icon: Icons.keyboard_arrow_left),
      wrap('', () {
        inputModel.inputKey('VK_UP');
      }, icon: Icons.keyboard_arrow_up),
      wrap('', () {
        inputModel.inputKey('VK_DOWN');
      }, icon: Icons.keyboard_arrow_down),
      wrap('', () {
        inputModel.inputKey('VK_RIGHT');
      }, icon: Icons.keyboard_arrow_right),
      wrap(isMac ? 'Cmd+C' : 'Ctrl+C', () {
        sendPrompt(isMac, 'VK_C');
      }),
      wrap(isMac ? 'Cmd+V' : 'Ctrl+V', () {
        sendPrompt(isMac, 'VK_V');
      }),
      wrap(isMac ? 'Cmd+S' : 'Ctrl+S', () {
        sendPrompt(isMac, 'VK_S');
      }),
    ];
    final space = size.width > 320 ? 4.0 : 2.0;
    // 500 ms is long enough for this widget to be built!
    Future.delayed(Duration(milliseconds: 500), () {
      _updateRect();
    });
    return Container(
        key: _key,
        color: Color(0xAA000000),
        padding: EdgeInsets.only(
            top: _keyboardVisibilityController.isVisible ? 24 : 4, bottom: 8),
        child: Wrap(
          spacing: space,
          runSpacing: space,
          children: <Widget>[SizedBox(width: 9999)] +
              modifiers +
              keys +
              (_fn ? fn : []) +
              (_more ? more : []),
        ));
  }
}

class ImagePaint extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final m = Provider.of<ImageModel>(context);
    final c = Provider.of<CanvasModel>(context);
    var s = c.scale;
    final adjust = c.getAdjustY();
    return CustomPaint(
      painter: ImagePainter(
          image: m.image, x: c.x / s, y: (c.y + adjust) / s, scale: s),
    );
  }
}


class CursorPaint extends StatelessWidget {
  late final String id;
  CursorPaint(this.id);

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: InputModel.globalCursorSuppressed,
      builder: (context, suppressed, _) {
        if (suppressed) return const Offstage();
        return _buildCursor(context);
      },
    );
  }

  Widget _buildCursor(BuildContext context) {
    final m = Provider.of<CursorModel>(context);
    final c = Provider.of<CanvasModel>(context);
    final ffiModel = Provider.of<FfiModel>(context);
    final s = c.scale;
    double hotx = m.hotx;
    double hoty = m.hoty;
    var image = m.image;
    if (image == null) {
      if (preDefaultCursor.image != null) {
        image = preDefaultCursor.image;
        hotx = preDefaultCursor.image!.width / 2;
        hoty = preDefaultCursor.image!.height / 2;
      }
    }
    if (preForbiddenCursor.image != null &&
        !ffiModel.viewOnly &&
        !ffiModel.keyboard &&
        !ShowRemoteCursorState.find(id).value) {
      image = preForbiddenCursor.image;
      hotx = preForbiddenCursor.image!.width / 2;
      hoty = preForbiddenCursor.image!.height / 2;
    }
    if (image == null) {
      return Offstage();
    }

    final minSize = 12.0;
    double mins =
        minSize / (image.width > image.height ? image.width : image.height);
    double factor = 1.0;
    if (s < mins) {
      factor = s / mins;
    }
    final s2 = s < mins ? mins : s;
    final adjust = c.getAdjustY();
    return CustomPaint(
      painter: ImagePainter(
          image: image,
          x: (m.x - hotx) * factor + c.x / s2,
          y: (m.y - hoty) * factor + (c.y + adjust) / s2,
          scale: s2),
    );
  }
}

void showOptions(
    BuildContext context, String id, OverlayDialogManager dialogManager) async {
  var displays = <Widget>[];
  final pi = gFFI.ffiModel.pi;
  final image = gFFI.ffiModel.getConnectionImage();
  if (image != null) {
    displays.add(Padding(padding: const EdgeInsets.only(top: 8), child: image));
  }
  if (pi.displays.length > 1 && pi.currentDisplay != kAllDisplayValue) {
    final cur = pi.currentDisplay;
    final children = <Widget>[];
    for (var i = 0; i < pi.displays.length; ++i) {
      children.add(InkWell(
          onTap: () {
            if (i == cur) return;
            openMonitorInTheSameTab(i, gFFI, pi);
            gFFI.dialogManager.dismissAll();
          },
          child: Ink(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                  border: Border.all(color: Theme.of(context).hintColor),
                  borderRadius: BorderRadius.circular(2),
                  color: i == cur
                      ? Theme.of(context).primaryColor.withOpacity(0.6)
                      : null),
              child: Center(
                  child: Text((i + 1).toString(),
                      style: TextStyle(
                          color: i == cur ? Colors.white : Colors.black87,
                          fontWeight: FontWeight.bold))))));
    }
    displays.add(Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          children: children,
        )));
  }
  if (displays.isNotEmpty) {
    displays.add(const Divider(color: MyTheme.border));
  }

  List<TRadioMenu<String>> viewStyleRadios =
      await toolbarViewStyle(context, id, gFFI);
  List<TRadioMenu<String>> imageQualityRadios =
      await toolbarImageQuality(context, id, gFFI);
  //List<TRadioMenu<String>> codecRadios = await toolbarCodec(context, id, gFFI);
  List<TToggleMenu> cursorToggles = await toolbarCursor(context, id, gFFI);
  List<TToggleMenu> displayToggles =
      await toolbarDisplayToggle(context, id, gFFI);

  List<TToggleMenu> privacyModeList = [];
  // privacy mode
  final privacyModeState = PrivacyModeState.find(id);
  if (gFFI.ffiModel.keyboard && gFFI.ffiModel.pi.features.privacyMode) {
    privacyModeList = toolbarPrivacyMode(privacyModeState, context, id, gFFI);
    if (privacyModeList.length == 1) {
      displayToggles.add(privacyModeList[0]);
    }
  }
  
  dialogManager.show((setState, close, context) {
    var viewStyle =
        (viewStyleRadios.isNotEmpty ? viewStyleRadios[0].groupValue : '').obs;
    var imageQuality =
        (imageQualityRadios.isNotEmpty ? imageQualityRadios[0].groupValue : '')
            .obs;
    /*    var codec = (codecRadios.isNotEmpty ? codecRadios[0].groupValue : '').obs;
    final radios = [
      for (var e in viewStyleRadios)
        Obx(() => getRadio<String>(
            e.child,
            e.value,
            viewStyle.value,
            e.onChanged != null
                ? (v) {
                    e.onChanged?.call(v);
                    if (v != null) viewStyle.value = v;
                  }
                : null)),
      const Divider(color: MyTheme.border),
      for (var e in imageQualityRadios)
        Obx(() => getRadio<String>(
            e.child,
            e.value,
            imageQuality.value,
            e.onChanged != null
                ? (v) {
                    e.onChanged?.call(v);
                    if (v != null) imageQuality.value = v;
                  }
                : null)),
      const Divider(color: MyTheme.border),
      for (var e in codecRadios)
        Obx(() => getRadio<String>(
            e.child,
            e.value,
            codec.value,
            e.onChanged != null
                ? (v) {
                    e.onChanged?.call(v);
                    if (v != null) codec.value = v;
                  }
                : null)),
      if (codecRadios.isNotEmpty) const Divider(color: MyTheme.border),
    ];*/
    final rxCursorToggleValues = cursorToggles.map((e) => e.value.obs).toList();
    final cursorTogglesList = cursorToggles
        .asMap()
        .entries
        .map((e) => Obx(() => CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
            value: rxCursorToggleValues[e.key].value,
            onChanged: e.value.onChanged != null
                ? (v) {
                    e.value.onChanged?.call(v);
                    if (v != null) rxCursorToggleValues[e.key].value = v;
                  }
                : null,
            title: e.value.child)))
        .toList();
        
    final rxToggleValues = displayToggles.map((e) => e.value.obs).toList();
    final displayTogglesList = displayToggles
        .asMap()
        .entries
        .map((e) => Obx(() => CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
            value: rxToggleValues[e.key].value,
            onChanged: e.value.onChanged != null
                ? (v) {
                    e.value.onChanged?.call(v);
                    if (v != null) rxToggleValues[e.key].value = v;
                  }
                : null,
            title: e.value.child)))
        .toList();
    final toggles = [
      ...cursorTogglesList,
      if (cursorToggles.isNotEmpty) const Divider(color: MyTheme.border),
      ...displayTogglesList,
    ];

    Widget privacyModeWidget = Offstage();
    if (privacyModeList.length > 1) {
      privacyModeWidget = ListTile(
        contentPadding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        title: Text(translate('Privacy mode')),
        onTap: () => setPrivacyModeDialog(
            dialogManager, privacyModeList, privacyModeState),
      );
    }

    var popupDialogMenus = List<Widget>.empty(growable: true);
    final resolution = getResolutionMenu(gFFI, id);
    if (resolution != null) {
      popupDialogMenus.add(ListTile(
        contentPadding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        title: resolution.child,
        onTap: () {
          close();
          resolution.onPressed?.call();
        },
      ));
    }
    final virtualDisplayMenu = getVirtualDisplayMenu(gFFI, id);
    if (virtualDisplayMenu != null) {
      popupDialogMenus.add(ListTile(
        contentPadding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        title: virtualDisplayMenu.child,
        onTap: () {
          close();
          virtualDisplayMenu.onPressed?.call();
        },
      ));
    }
    if (popupDialogMenus.isNotEmpty) {
      popupDialogMenus.add(const Divider(color: MyTheme.border));
    }

    return CustomAlertDialog(
      content: Column(
          mainAxisSize: MainAxisSize.min,
          children: displays +
              //radios +
              popupDialogMenus +
              toggles +
              [privacyModeWidget]),
    );
  }, clickMaskDismiss: true, backDismiss: true).then((value) {
    _disableAndroidSoftKeyboard();
  });
}

TTextMenu? getVirtualDisplayMenu(FFI ffi, String id) {
  if (!showVirtualDisplayMenu(ffi)) {
    return null;
  }
  return TTextMenu(
    child: Text(translate("Virtual display")),
    onPressed: () {
      ffi.dialogManager.show((setState, close, context) {
        final children = getVirtualDisplayMenuChildren(ffi, id, close);
        return CustomAlertDialog(
          title: Text(translate('Virtual display')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: children,
          ),
        );
      }, clickMaskDismiss: true, backDismiss: true).then((value) {
        _disableAndroidSoftKeyboard();
      });
    },
  );
}

TTextMenu? getResolutionMenu(FFI ffi, String id) {
  final ffiModel = ffi.ffiModel;
  final pi = ffiModel.pi;
  final resolutions = pi.resolutions;
  final display = pi.tryGetDisplayIfNotAllDisplay(display: pi.currentDisplay);

  final visible =
      ffiModel.keyboard && (resolutions.length > 1) && display != null;
  if (!visible) return null;

  return TTextMenu(
    child: Text(translate("Resolution")),
    onPressed: () {
      ffi.dialogManager.show((setState, close, context) {
        final children = resolutions
            .map((e) => getRadio<String>(
                  Text('${e.width}x${e.height}'),
                  '${e.width}x${e.height}',
                  '${display.width}x${display.height}',
                  (value) {
                    close();
                    bind.sessionChangeResolution(
                      sessionId: ffi.sessionId,
                      display: pi.currentDisplay,
                      width: e.width,
                      height: e.height,
                    );
                  },
                ))
            .toList();
        return CustomAlertDialog(
          title: Text(translate('Resolution')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: children,
          ),
        );
      }, clickMaskDismiss: true, backDismiss: true).then((value) {
        _disableAndroidSoftKeyboard();
      });
    },
  );
}

void sendPrompt(bool isMac, String key) {
  final old = isMac ? gFFI.inputModel.command : gFFI.inputModel.ctrl;
  if (isMac) {
    gFFI.inputModel.command = true;
  } else {
    gFFI.inputModel.ctrl = true;
  }
  gFFI.inputModel.inputKey(key);
  if (isMac) {
    gFFI.inputModel.command = old;
  } else {
    gFFI.inputModel.ctrl = old;
  }
}

class FABLocation extends FloatingActionButtonLocation {
  FloatingActionButtonLocation location;
  double offsetX;
  double offsetY;
  FABLocation(this.location, this.offsetX, this.offsetY);

  @override
  Offset getOffset(ScaffoldPrelayoutGeometry scaffoldGeometry) {
    final offset = location.getOffset(scaffoldGeometry);
    return Offset(offset.dx + offsetX, offset.dy + offsetY);
  }
}
