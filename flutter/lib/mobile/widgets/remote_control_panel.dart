import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/widgets/dialog.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/mobile/pages/file_manager_page.dart';
import 'package:flutter_hbb/mobile/pages/server_page.dart';
import 'package:flutter_hbb/mobile/pages/settings_page.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:get/get.dart';

class RemoteControlPanel extends StatefulWidget {
  final String id;
  final FFI ffi;
  final bool visible;
  final bool showVirtualMouse;
  final VoidCallback onToggleVirtualMouse;
  final VoidCallback onClose;
  final VoidCallback onToggleVisible;
  final VoidCallback onOpenKeyboard;
  final VoidCallback onOpenDisplayOptions;
  final VoidCallback onOpenChat;
  final VoidCallback onOpenMoreActions;
  final VoidCallback onDisconnect;

  const RemoteControlPanel({
    super.key,
    required this.id,
    required this.ffi,
    required this.visible,
    required this.showVirtualMouse,
    required this.onToggleVirtualMouse,
    required this.onClose,
    required this.onToggleVisible,
    required this.onOpenKeyboard,
    required this.onOpenDisplayOptions,
    required this.onOpenChat,
    required this.onOpenMoreActions,
    required this.onDisconnect,
  });

  @override
  State<RemoteControlPanel> createState() => _RemoteControlPanelState();
}

class _RemoteControlPanelState extends State<RemoteControlPanel> {
  bool _editOrder = false;
  List<String> _tileOrder = [];
  static const _kPanelOrderKey = 'mobile_panel_order';

  SessionID get _sessionId => widget.ffi.sessionId;

  @override
  void initState() {
    super.initState();
    final saved = bind.mainGetLocalOption(key: _kPanelOrderKey);
    if (saved.isNotEmpty) {
      _tileOrder = saved.split(',').where((e) => e.isNotEmpty).toList();
    }
  }

  void _saveOrder(List<String> order) {
    _tileOrder = order;
    bind.mainSetLocalOption(key: _kPanelOrderKey, value: order.join(','));
  }

  List<_ControlTileData> _applyOrder(List<_ControlTileData> tiles) {
    if (_tileOrder.isEmpty) return tiles;
    final map = {for (final t in tiles) t.id: t};
    final ordered = <_ControlTileData>[];
    for (final id in _tileOrder) {
      final t = map.remove(id);
      if (t != null) ordered.add(t);
    }
    ordered.addAll(map.values);
    return ordered;
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Future<void> _sendClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text != null && text.isNotEmpty) {
      await bind.sessionInputString(sessionId: _sessionId, value: text);
      showToast(translate('Successful'));
    } else {
      showToast('Bảng nhớ tạm trống');
    }
  }

  void _openFileTransfer() {
    final connToken = bind.sessionGetConnToken(sessionId: _sessionId);
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => FileManagerPage(
          id: widget.id,
          connToken: connToken,
          alongsideSession: true,
        ),
      ),
    );
  }

  Future<void> _showQualityPicker() async {
    final qMode =
        await bind.sessionGetImageQuality(sessionId: _sessionId) ?? '';
    final customList =
        await bind.sessionGetCustomImageQuality(sessionId: _sessionId);
    String current = '50';
    if (qMode == kRemoteImageQualityBest) {
      current = '500';
    } else if (qMode == kRemoteImageQualityLow) {
      current = '10';
    } else if (qMode == kRemoteImageQualityCustom &&
        customList != null &&
        customList.isNotEmpty) {
      final v = customList.first;
      current = v <= 25 ? '10' : (v >= 150 ? '500' : '50');
    }
    if (!mounted) return;
    final options = <(String, String, int, int)>[
      ('Cao', '500', 500, 60),
      ('Trung bình', '50', 50, 30),
      ('Thấp', '10', 10, 15),
    ];
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Chất lượng hình ảnh'),
        contentPadding: const EdgeInsets.symmetric(vertical: 8),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: options.map((opt) {
            final selected = current == opt.$2;
            return RadioListTile<String>(
              title: Text(opt.$1),
              value: opt.$2,
              groupValue: current,
              activeColor: const Color(0xFFE11D24),
              selected: selected,
              onChanged: (val) async {
                if (val == null) return;
                await bind.sessionSetCustomImageQuality(
                  sessionId: _sessionId,
                  value: opt.$3,
                );
                await bind.sessionSetCustomFps(
                  sessionId: _sessionId,
                  fps: opt.$4,
                );
                if (ctx.mounted) Navigator.of(ctx).pop();
                showToast('Chất lượng: ${opt.$1}');
              },
            );
          }).toList(),
        ),
      ),
    );
  }

  Future<void> _togglePrivacyMode() async {
    final pi = widget.ffi.ffiModel.pi;
    final perms = widget.ffi.ffiModel.permissions;
    final privacyModeState = PrivacyModeState.find(widget.id);
    final turningOn = privacyModeState.isEmpty;
    if (widget.ffi.ffiModel.viewOnly ||
        (perms['privacy_mode'] == false && turningOn)) {
      showToast(translate('No permission'));
      return;
    }
    final privacyModeImpls =
        pi.platformAdditions[kPlatformAdditionsSupportedPrivacyModeImpl]
            as List<dynamic>?;
    if (!turningOn) {
      final activeKey = privacyModeState.value;
      if (privacyModeImpls != null && activeKey.isNotEmpty) {
        await bind.sessionTogglePrivacyMode(
          sessionId: _sessionId,
          implKey: activeKey,
          on: false,
        );
      } else {
        await bind.sessionToggleOption(
          sessionId: _sessionId,
          value: 'privacy-mode',
        );
      }
      _refresh();
      return;
    }
    if (!pi.features.privacyMode) {
      showToast('Máy tính chưa bật hoặc chưa hỗ trợ màn hình riêng tư');
      return;
    }
    if (privacyModeImpls != null && privacyModeImpls.isNotEmpty) {
      final implKey = (privacyModeImpls[0] as List<dynamic>)[0] as String;
      if (pi.currentDisplay != 0 ||
          bind.sessionIsMultiUiSession(sessionId: _sessionId)) {
        showToast(translate('Please switch to Display 1 first'));
        return;
      }
      await bind.sessionTogglePrivacyMode(
        sessionId: _sessionId,
        implKey: implKey,
        on: true,
      );
    } else if (privacyModeImpls == null) {
      await bind.sessionToggleOption(
        sessionId: _sessionId,
        value: 'privacy-mode',
      );
    } else {
      showToast('Máy tính cần chạy VNview dạng dịch vụ (Service) để bật riêng tư');
      return;
    }
    _refresh();
  }

  Future<void> _showPowerMenu() async {
    final pi = widget.ffi.ffiModel.pi;
    final perms = widget.ffi.ffiModel.permissions;
    if (pi.platform == kPeerPlatformAndroid) {
      widget.onClose();
      widget.ffi.inputModel.onMobilePower();
      return;
    }
    if (perms['restart'] == false || widget.ffi.ffiModel.viewOnly) {
      showToast(translate('No permission'));
      return;
    }
    widget.onClose();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text(
          'Nguồn máy tính',
          style: TextStyle(
            fontFamily: 'VNFont',
            fontSize: 17,
            fontWeight: FontWeight.w700,
          ),
        ),
        contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              leading: const Icon(Icons.power_settings_new,
                  color: Color(0xFFE11D24)),
              title: const Text(
                'Tắt nguồn PC',
                style: TextStyle(
                  fontFamily: 'VNFont',
                  fontWeight: FontWeight.w700,
                ),
              ),
              onTap: () async {
                Navigator.of(ctx).pop();
                if (pi.platform == kPeerPlatformWindows) {
                  widget.ffi.inputModel.inputKey('VK_LWIN', down: true);
                  await Future.delayed(const Duration(milliseconds: 50));
                  widget.ffi.inputModel.inputKey('VK_R', press: true);
                  await Future.delayed(const Duration(milliseconds: 50));
                  widget.ffi.inputModel.inputKey('VK_LWIN', down: false);
                  await Future.delayed(const Duration(milliseconds: 350));
                  await bind.sessionInputString(
                      sessionId: _sessionId, value: 'shutdown /s /t 0');
                  await Future.delayed(const Duration(milliseconds: 120));
                  widget.ffi.inputModel.inputKey('VK_RETURN', press: true);
                  showToast('Đã gửi lệnh tắt nguồn PC');
                } else {
                  showRestartRemoteDevice(
                    pi,
                    widget.id,
                    _sessionId,
                    widget.ffi.dialogManager,
                  );
                }
              },
            ),
            const SizedBox(height: 6),
            ListTile(
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              leading:
                  const Icon(Icons.restart_alt, color: Color(0xFF2563EB)),
              title: const Text(
                'Khởi động lại PC',
                style: TextStyle(
                  fontFamily: 'VNFont',
                  fontWeight: FontWeight.w700,
                ),
              ),
              onTap: () {
                Navigator.of(ctx).pop();
                showRestartRemoteDevice(
                  pi,
                  widget.id,
                  _sessionId,
                  widget.ffi.dialogManager,
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showRotateMenu() async {
    final isLandscape =
        MediaQuery.of(context).orientation == Orientation.landscape;
    widget.onClose();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text(
          'Xoay màn hình',
          style: TextStyle(
            fontFamily: 'VNFont',
            fontSize: 17,
            fontWeight: FontWeight.w700,
          ),
        ),
        contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              selected: isLandscape,
              selectedTileColor: const Color(0xFFDBEAFE),
              leading: const Icon(Icons.stay_current_landscape_rounded),
              title: const Text(
                'Xoay ngang',
                style: TextStyle(
                  fontFamily: 'VNFont',
                  fontWeight: FontWeight.w700,
                ),
              ),
              onTap: () async {
                Navigator.of(ctx).pop();
                await SystemChrome.setPreferredOrientations([
                  DeviceOrientation.landscapeLeft,
                  DeviceOrientation.landscapeRight,
                ]);
              },
            ),
            const SizedBox(height: 6),
            ListTile(
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              selected: !isLandscape,
              selectedTileColor: const Color(0xFFDBEAFE),
              leading: const Icon(Icons.stay_current_portrait_rounded),
              title: const Text(
                'Xoay dọc',
                style: TextStyle(
                  fontFamily: 'VNFont',
                  fontWeight: FontWeight.w700,
                ),
              ),
              onTap: () async {
                Navigator.of(ctx).pop();
                await SystemChrome.setPreferredOrientations([
                  DeviceOrientation.portraitUp,
                  DeviceOrientation.portraitDown,
                ]);
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final maxPanelHeight =
        (mq.size.height - mq.padding.top - mq.padding.bottom - 72)
            .clamp(180.0, 540.0);
    final pi = widget.ffi.ffiModel.pi;
    final perms = widget.ffi.ffiModel.permissions;
    final touchMode = widget.ffi.ffiModel.touchMode;
    final audioDisabled = bind.sessionGetToggleOptionSync(
        sessionId: _sessionId, arg: 'disable-audio');
    final qualityMonitorOn = bind.sessionGetToggleOptionSync(
        sessionId: _sessionId, arg: 'show-quality-monitor');
    final privacyModeState = PrivacyModeState.find(widget.id);

    return Positioned(
      right: 12,
      bottom: 12,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (widget.visible)
            Container(
              width: 320,
              constraints: BoxConstraints(maxHeight: maxPanelHeight),
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.22),
                    blurRadius: 18,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 9,
                        height: 9,
                        decoration: const BoxDecoration(
                          color: Color(0xFF22C55E),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'Đã kết nối',
                          style: TextStyle(
                            fontFamily: 'VNFont',
                            color: Color(0xFF111827),
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      GestureDetector(
                        onTap: () => setState(() => _editOrder = !_editOrder),
                        child: Container(
                          height: 24,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          decoration: BoxDecoration(
                            color: _editOrder
                                ? const Color(0xFFE53935)
                                : const Color(0xFFF3F4F6),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                _editOrder
                                    ? Icons.check
                                    : Icons.drag_indicator,
                                size: 14,
                                color: _editOrder
                                    ? Colors.white
                                    : const Color(0xFF374151),
                              ),
                              const SizedBox(width: 2),
                              Text(
                                _editOrder ? 'Xong' : 'Sắp xếp',
                                style: TextStyle(
                                  fontFamily: 'VNFont',
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: _editOrder
                                      ? Colors.white
                                      : const Color(0xFF374151),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Obx(() {
                    final privacyOn = privacyModeState.value.isNotEmpty;
                    final rawTiles = <_ControlTileData>[
                      _ControlTileData(
                        id: 'mouse',
                        icon: Icons.mouse_outlined,
                        label: widget.showVirtualMouse
                            ? 'Hiện chuột PC'
                            : 'Ẩn chuột PC',
                        active: widget.showVirtualMouse,
                        onTap: widget.onToggleVirtualMouse,
                      ),
                      _ControlTileData(
                        id: 'keyboard',
                        icon: Icons.keyboard_outlined,
                        label: 'Bàn phím',
                        onTap: () {
                          widget.onClose();
                          widget.onOpenKeyboard();
                        },
                      ),
                      _ControlTileData(
                        id: 'touch',
                        icon: Icons.touch_app_outlined,
                        label: 'Chạm gốc',
                        active: touchMode,
                        onTap: () {
                          widget.ffi.ffiModel.toggleTouchMode();
                          _refresh();
                        },
                      ),
                      _ControlTileData(
                        id: 'quality',
                        icon: Icons.high_quality_outlined,
                        label: 'Chất lượng',
                        onTap: () {
                          widget.onClose();
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const DisplaySettingsPage(),
                            ),
                          );
                        },
                      ),
                      _ControlTileData(
                        id: 'display',
                        icon: Icons.mobile_screen_share,
                        label: 'Chia sẻ màn hình',
                        onTap: () {
                          widget.onClose();
                          final page = ServerPage();
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => Scaffold(
                                appBar: AppBar(
                                  backgroundColor: MyTheme.headerGray,
                                  title: Text(page.title),
                                  actions: page.appBarActions,
                                ),
                                body: page,
                              ),
                            ),
                          );
                        },
                      ),
                      _ControlTileData(
                        id: 'chat',
                        icon: Icons.chat_bubble_outline,
                        label: 'Trò chuyện',
                        onTap: () {
                          widget.onClose();
                          widget.onOpenChat();
                        },
                      ),
                      _ControlTileData(
                        id: 'audio',
                        icon: audioDisabled
                            ? Icons.volume_off_outlined
                            : Icons.volume_up_outlined,
                        label: 'Âm thanh',
                        active: !audioDisabled,
                        onTap: () async {
                          if (perms['audio'] == false) return;
                          await bind.sessionToggleOption(
                            sessionId: _sessionId,
                            value: 'disable-audio',
                          );
                          _refresh();
                        },
                      ),
                      _ControlTileData(
                        id: 'file',
                        icon: Icons.create_new_folder_outlined,
                        label: 'Gửi tệp',
                        onTap: () {
                          widget.onClose();
                          _openFileTransfer();
                        },
                      ),
                      _ControlTileData(
                        id: 'net',
                        icon: Icons.bar_chart,
                        label: 'Trạng thái mạng',
                        active: qualityMonitorOn,
                        onTap: () async {
                          await bind.sessionToggleOption(
                            sessionId: _sessionId,
                            value: 'show-quality-monitor',
                          );
                          widget.ffi.qualityMonitorModel
                              .checkShowQualityMonitor(_sessionId);
                          _refresh();
                        },
                      ),
                      _ControlTileData(
                        id: 'cad',
                        icon: Icons.lock_outline,
                        label: 'Ctrl+Alt+Del',
                        onTap: () {
                          if (widget.ffi.ffiModel.viewOnly ||
                              !widget.ffi.ffiModel.keyboard) {
                            showToast(translate('No permission'));
                            return;
                          }
                          widget.onClose();
                          bind.sessionCtrlAltDel(sessionId: _sessionId);
                          if (pi.platform == kPeerPlatformWindows &&
                              !pi.sasEnabled) {
                            showToast(
                                'Đã gửi Ctrl+Alt+Del (máy tính cần chạy dạng Service)');
                          } else {
                            showToast('Đã gửi Ctrl+Alt+Del');
                          }
                        },
                      ),
                      _ControlTileData(
                        id: 'clipboard',
                        icon: Icons.content_paste,
                        label: 'Bảng nhớ tạm',
                        onTap: _sendClipboard,
                      ),
                      _ControlTileData(
                        id: 'privacy',
                        icon: privacyOn
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        label: privacyOn
                            ? 'Bật màn hình riêng tư'
                            : 'Màn hình riêng tư',
                        active: privacyOn,
                        onTap: _togglePrivacyMode,
                      ),
                      _ControlTileData(
                        id: 'power',
                        icon: Icons.power_settings_new,
                        label: 'Nguồn PC',
                        onTap: _showPowerMenu,
                      ),
                      _ControlTileData(
                        id: 'rotate',
                        icon: Icons.screen_rotation_rounded,
                        label: 'Xoay màn hình',
                        onTap: _showRotateMenu,
                      ),
                      _ControlTileData(
                        id: 'more',
                        icon: Icons.more_horiz,
                        label: 'Thêm',
                        onTap: () {
                          widget.onClose();
                          widget.onOpenMoreActions();
                        },
                      ),
                    ];

                    final tiles = _applyOrder(rawTiles);
                    return Flexible(
                      child: SingleChildScrollView(
                        physics: const BouncingScrollPhysics(),
                        child: GridView.builder(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                      itemCount: tiles.length,
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 3,
                        mainAxisSpacing: 8,
                        crossAxisSpacing: 8,
                        childAspectRatio: 1.32,
                      ),
                      itemBuilder: (_, index) {
                        final tile = _ControlTile(
                          data: tiles[index],
                          editing: _editOrder,
                        );
                        if (!_editOrder) return tile;
                        return DragTarget<int>(
                          onWillAcceptWithDetails: (details) =>
                              details.data != index,
                          onAcceptWithDetails: (details) {
                            final from = details.data;
                            if (from == index) return;
                            final newOrder = tiles.map((e) => e.id).toList();
                            final moved = newOrder.removeAt(from);
                            newOrder.insert(index, moved);
                            setState(() => _saveOrder(newOrder));
                          },
                          builder: (context, candidateData, rejectedData) {
                            final highlighted = candidateData.isNotEmpty;
                            return Draggable<int>(
                              data: index,
                              feedback: Material(
                                color: Colors.transparent,
                                child: SizedBox(
                                  width: 92,
                                  height: 70,
                                  child: Opacity(opacity: 0.85, child: tile),
                                ),
                              ),
                              childWhenDragging: Opacity(
                                opacity: 0.3,
                                child: tile,
                              ),
                              child: Container(
                                decoration: highlighted
                                    ? BoxDecoration(
                                        border: Border.all(
                                            color: const Color(0xFFE53935),
                                            width: 2),
                                        borderRadius: BorderRadius.circular(10),
                                      )
                                    : null,
                                child: tile,
                              ),
                            );
                          },
                        );
                      },
                        ),
                      ),
                    );
                  }),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    height: 44,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFFF3B30),
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: widget.onDisconnect,
                      child: const Text(
                        'Ngắt kết nối',
                        style: TextStyle(
                          fontFamily: 'VNFont',
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          GestureDetector(
            onTap: widget.onToggleVisible,
            child: Container(
              width: 54,
              height: 30,
              decoration: BoxDecoration(
                color: const Color(0xFF1F2937).withOpacity(0.9),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: Colors.white24, width: 1),
              ),
              child: Icon(
                widget.visible
                    ? Icons.keyboard_arrow_down
                    : Icons.keyboard_arrow_up,
                color: Colors.white,
                size: 22,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ControlTileData {
  final String id;
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _ControlTileData({
    required this.id,
    required this.icon,
    required this.label,
    this.active = false,
    required this.onTap,
  });
}

class _ControlTile extends StatelessWidget {
  final _ControlTileData data;
  final bool editing;

  const _ControlTile({required this.data, this.editing = false});

  @override
  Widget build(BuildContext context) {
    final bgColor =
        data.active ? const Color(0xFFDBEAFE) : const Color(0xFFF3F4F6);
    final fgColor =
        data.active ? const Color(0xFF1D4ED8) : const Color(0xFF111827);

    return Material(
      color: bgColor,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: editing ? null : data.onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(data.icon, size: 20, color: fgColor),
              const SizedBox(height: 4),
              Text(
                data.label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: 'VNFont',
                  color: fgColor,
                  fontSize: 11,
                  height: 1.15,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
