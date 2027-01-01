import 'package:bot_toast/bot_toast.dart';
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
  final bool showVirtualMousePad;
  final VoidCallback? onToggleVirtualMousePad;
  final VoidCallback onClose;
  final VoidCallback onToggleVisible;
  final VoidCallback onOpenKeyboard;
  final VoidCallback? onOpenSystemKeyboard;
  final VoidCallback onOpenDisplayOptions;
  final VoidCallback onOpenChat;
  final VoidCallback onOpenMoreActions;
  final VoidCallback? onCloseAllApps;
  final VoidCallback onDisconnect;

  const RemoteControlPanel({
    super.key,
    required this.id,
    required this.ffi,
    required this.visible,
    required this.showVirtualMouse,
    required this.onToggleVirtualMouse,
    this.showVirtualMousePad = false,
    this.onToggleVirtualMousePad,
    required this.onClose,
    required this.onToggleVisible,
    required this.onOpenKeyboard,
    this.onOpenSystemKeyboard,
    required this.onOpenDisplayOptions,
    required this.onOpenChat,
    required this.onOpenMoreActions,
    this.onCloseAllApps,
    required this.onDisconnect,
  });

  @override
  State<RemoteControlPanel> createState() => _RemoteControlPanelState();
}

class _RemoteControlPanelState extends State<RemoteControlPanel> {
  bool _editOrder = false;
  List<String> _tileOrder = [];
  List<String> _hiddenTiles = ['lock_pc', 'reset_canvas', 'pc_kb', 'close_all'];
  static const _kPanelOrderKey = 'mobile_panel_order';
  static const _kPanelHiddenKey = 'mobile_panel_hidden_v1';

  SessionID get _sessionId => widget.ffi.sessionId;

  @override
  void initState() {
    super.initState();
    final saved = bind.mainGetLocalOption(key: _kPanelOrderKey);
    if (saved.isNotEmpty) {
      _tileOrder = saved.split(',').where((e) => e.isNotEmpty).toList();
    }
    final savedHidden = bind.mainGetLocalOption(key: _kPanelHiddenKey);
    if (savedHidden.isNotEmpty) {
      _hiddenTiles = savedHidden
          .split(',')
          .where((e) => e.isNotEmpty && e != '_none_')
          .toList();
    }
  }

  void _saveOrder(List<String> order) {
    _tileOrder = order;
    bind.mainSetLocalOption(key: _kPanelOrderKey, value: order.join(','));
  }

  void _saveHidden(List<String> hidden) {
    _hiddenTiles = hidden;
    bind.mainSetLocalOption(
      key: _kPanelHiddenKey,
      value: hidden.isEmpty ? '_none_' : hidden.join(','),
    );
  }

  List<_ControlTileData> _applyOrder(List<_ControlTileData> allTiles) {
    final visibleTiles =
        allTiles.where((t) => !_hiddenTiles.contains(t.id)).toList();
    if (_tileOrder.isEmpty) return visibleTiles;
    final map = {for (final t in visibleTiles) t.id: t};
    final ordered = <_ControlTileData>[];
    for (final id in _tileOrder) {
      final t = map.remove(id);
      if (t != null) ordered.add(t);
    }
    ordered.addAll(map.values);
    return ordered;
  }

  void _showTileEditSheet(
    _ControlTileData target,
    List<_ControlTileData> currentVisible,
    List<_ControlTileData> allTiles,
  ) {
    final pool = allTiles.where((t) => t.id != target.id).toList();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Thay thế / Xóa: ${target.label}',
                      style: const TextStyle(
                        fontFamily: 'VNFont',
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF111827),
                      ),
                    ),
                  ),
                  if (currentVisible.length > 3)
                    TextButton.icon(
                      onPressed: () {
                        Navigator.of(ctx).pop();
                        final order = currentVisible.map((e) => e.id).toList();
                        order.remove(target.id);
                        setState(() {
                          _saveOrder(order);
                          _saveHidden([..._hiddenTiles, target.id]);
                        });
                      },
                      icon: const Icon(Icons.remove_circle_outline,
                          color: Color(0xFFE53935), size: 18),
                      label: const Text(
                        'Bỏ nút này',
                        style: TextStyle(
                          fontFamily: 'VNFont',
                          color: Color(0xFFE53935),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              const Text(
                'Chọn nút thay thế:',
                style: TextStyle(
                  fontFamily: 'VNFont',
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF6B7280),
                ),
              ),
              const SizedBox(height: 8),
              Flexible(
                child: GridView.builder(
                  shrinkWrap: true,
                  itemCount: pool.length,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                    childAspectRatio: 1.5,
                  ),
                  itemBuilder: (_, idx) {
                    final cand = pool[idx];
                    return InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        final order = currentVisible.map((e) => e.id).toList();
                        final targetPos = order.indexOf(target.id);
                        final candPos = order.indexOf(cand.id);
                        if (targetPos >= 0) {
                          if (candPos >= 0) {
                            order[targetPos] = cand.id;
                            order[candPos] = target.id;
                          } else {
                            order[targetPos] = cand.id;
                            final hidden = List<String>.from(_hiddenTiles)
                              ..remove(cand.id);
                            if (!hidden.contains(target.id)) {
                              hidden.add(target.id);
                            }
                            _saveHidden(hidden);
                          }
                        }
                        setState(() => _saveOrder(order));
                      },
                      child: Container(
                        decoration: BoxDecoration(
                          color: const Color(0xFFF3F4F6),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(cand.icon,
                                size: 19, color: const Color(0xFF111827)),
                            const SizedBox(height: 3),
                            Text(
                              cand.label,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontFamily: 'VNFont',
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF111827),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showAddTileSheet(
    List<_ControlTileData> currentVisible,
    List<_ControlTileData> allTiles,
  ) {
    final hiddenList = allTiles
        .where((t) => _hiddenTiles.contains(t.id))
        .toList();
    if (hiddenList.isEmpty) {
      showToast('Tất cả các nút đều đang hiển thị');
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Thêm nút vào bảng điều khiển',
                style: TextStyle(
                  fontFamily: 'VNFont',
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF111827),
                ),
              ),
              const SizedBox(height: 10),
              Flexible(
                child: GridView.builder(
                  shrinkWrap: true,
                  itemCount: hiddenList.length,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                    childAspectRatio: 1.5,
                  ),
                  itemBuilder: (_, idx) {
                    final cand = hiddenList[idx];
                    return InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        final hidden = List<String>.from(_hiddenTiles)
                          ..remove(cand.id);
                        final order = [
                          ...currentVisible.map((e) => e.id),
                          cand.id,
                        ];
                        setState(() {
                          _saveHidden(hidden);
                          _saveOrder(order);
                        });
                      },
                      child: Container(
                        decoration: BoxDecoration(
                          color: const Color(0xFFDBEAFE),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(cand.icon,
                                size: 19, color: const Color(0xFF1D4ED8)),
                            const SizedBox(height: 3),
                            Text(
                              cand.label,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontFamily: 'VNFont',
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF1D4ED8),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  void _showClipboardSyncDialog() {
    bool phoneToPc =
        bind.mainGetLocalOption(key: 'clipboard-phone-to-pc') != 'N';
    bool pcToPhone =
        bind.mainGetLocalOption(key: 'clipboard-pc-to-phone') != 'N';
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          backgroundColor: const Color(0xFF161A22),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Row(
            children: [
              const Expanded(
                child: Text(
                  'Sao chép chữ & ảnh',
                  style: TextStyle(
                    fontFamily: 'VNFont',
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              GestureDetector(
                onTap: () => Navigator.of(ctx).pop(),
                child: const Icon(Icons.close_rounded,
                    color: Colors.redAccent, size: 20),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                activeColor: const Color(0xFF2563EB),
                title: const Text(
                  'Điện thoại → PC',
                  style: TextStyle(
                    fontFamily: 'VNFont',
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                subtitle: const Text(
                  'Mặc định bật (chữ & ảnh)',
                  style: TextStyle(
                    fontFamily: 'VNFont',
                    color: Colors.white60,
                    fontSize: 12,
                  ),
                ),
                value: phoneToPc,
                onChanged: (v) async {
                  setDlgState(() => phoneToPc = v);
                  await bind.mainSetLocalOption(
                    key: 'clipboard-phone-to-pc',
                    value: v ? 'Y' : 'N',
                  );
                  _refresh();
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                activeColor: const Color(0xFF2563EB),
                title: const Text(
                  'PC → Điện thoại',
                  style: TextStyle(
                    fontFamily: 'VNFont',
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                subtitle: const Text(
                  'Mặc định bật (chữ & ảnh)',
                  style: TextStyle(
                    fontFamily: 'VNFont',
                    color: Colors.white60,
                    fontSize: 12,
                  ),
                ),
                value: pcToPhone,
                onChanged: (v) async {
                  setDlgState(() => pcToPhone = v);
                  await bind.mainSetLocalOption(
                    key: 'clipboard-pc-to-phone',
                    value: v ? 'Y' : 'N',
                  );
                  _refresh();
                },
              ),
            ],
          ),
        ),
      ),
    );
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
                if (!mounted) return;
                final confirm = await showDialog<bool>(
                  context: context,
                  builder: (c2) => AlertDialog(
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18)),
                    title: const Text(
                      'Tắt nguồn PC',
                      style: TextStyle(
                        fontFamily: 'VNFont',
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    content: const Text(
                      'Xác nhận tắt nguồn máy tính từ xa ngay lập tức?',
                      style: TextStyle(fontFamily: 'VNFont'),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.of(c2).pop(false),
                        child: const Text('Hủy',
                            style: TextStyle(fontFamily: 'VNFont')),
                      ),
                      TextButton(
                        onPressed: () => Navigator.of(c2).pop(true),
                        child: const Text('Tắt nguồn',
                            style: TextStyle(
                                fontFamily: 'VNFont',
                                color: Color(0xFFE11D24),
                                fontWeight: FontWeight.w700)),
                      ),
                    ],
                  ),
                );
                if (confirm == true) {
                  bind.sessionGetCommonSync(
                    sessionId: _sessionId,
                    key: 'shutdown_remote_device',
                    param: '',
                  );
                  showToast('Đã gửi lệnh tắt nguồn PC');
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
              onTap: () async {
                Navigator.of(ctx).pop();
                if (!mounted) return;
                final confirm = await showDialog<bool>(
                  context: context,
                  builder: (c2) => AlertDialog(
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18)),
                    title: const Text(
                      'Khởi động lại PC',
                      style: TextStyle(
                        fontFamily: 'VNFont',
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    content: const Text(
                      'Xác nhận khởi động lại máy tính từ xa?',
                      style: TextStyle(fontFamily: 'VNFont'),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.of(c2).pop(false),
                        child: const Text('Hủy',
                            style: TextStyle(fontFamily: 'VNFont')),
                      ),
                      TextButton(
                        onPressed: () => Navigator.of(c2).pop(true),
                        child: const Text('Khởi động lại',
                            style: TextStyle(
                                fontFamily: 'VNFont',
                                color: Color(0xFF2563EB),
                                fontWeight: FontWeight.w700)),
                      ),
                    ],
                  ),
                );
                if (confirm == true) {
                  await bind.sessionRestartRemoteDevice(sessionId: _sessionId);
                  showToast('Đã gửi lệnh khởi động lại PC');
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _toggleRotate() async {
    final isLandscape =
        MediaQuery.of(context).orientation == Orientation.landscape;
    widget.onClose();
    if (isLandscape) {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
      ]);
    } else {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }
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
                color: const Color(0xFF161A22),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: Colors.white12, width: 1),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.45),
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
                            color: Colors.white,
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
                                : const Color(0xFF252B36),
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
                                color: Colors.white,
                              ),
                              const SizedBox(width: 2),
                              Text(
                                _editOrder ? 'Xong' : 'Sắp xếp',
                                style: const TextStyle(
                                  fontFamily: 'VNFont',
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      GestureDetector(
                        onTap: widget.onClose,
                        behavior: HitTestBehavior.opaque,
                        child: const SizedBox(
                          width: 26,
                          height: 26,
                          child: Icon(
                            Icons.close_rounded,
                            size: 19,
                            color: Color(0xFFEF4444),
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
                        id: 'virtual_mouse_pad',
                        icon: Icons.mouse_outlined,
                        label: widget.showVirtualMousePad
                            ? 'Ẩn chuột ảo'
                            : 'Hiện chuột ảo',
                        active: widget.showVirtualMousePad,
                        onTap: () {
                          widget.onClose();
                          widget.onToggleVirtualMousePad?.call();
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
                        id: 'clipboard_sync',
                        icon: Icons.content_copy_rounded,
                        label: 'Sao chép',
                        active: bind.mainGetLocalOption(
                                    key: 'clipboard-phone-to-pc') !=
                                'N' ||
                            bind.mainGetLocalOption(
                                    key: 'clipboard-pc-to-phone') !=
                                'N',
                        onTap: _showClipboardSyncDialog,
                      ),
                      _ControlTileData(
                        id: 'quality',
                        icon: Icons.high_quality_outlined,
                        label: 'Chất lượng',
                        onTap: () {
                          widget.onClose();
                          Navigator.of(context)
                              .push(
                                MaterialPageRoute(
                                  builder: (_) => const DisplaySettingsPage(),
                                ),
                              )
                              .then((_) => widget.ffi.canvasModel
                                  .updateViewStyle(force: true));
                        },
                      ),
                      _ControlTileData(
                        id: 'display',
                        icon: Icons.home_outlined,
                        label: 'Home',
                        onTap: () {
                          widget.onClose();
                          widget.ffi.cursorModel.reset();
                          if (!widget.ffi.ffiModel.viewOnly &&
                              widget.ffi.ffiModel.keyboard &&
                              !widget.ffi.ffiModel.isPeerAndroid) {
                            bind.sessionInputKey(
                              sessionId: _sessionId,
                              name: 'VK_D',
                              down: false,
                              press: true,
                              alt: false,
                              ctrl: false,
                              shift: false,
                              command: true,
                            );
                          }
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
                        onTap: _toggleRotate,
                      ),
                      _ControlTileData(
                        id: 'pc_kb',
                        icon: Icons.keyboard_alt_outlined,
                        label: 'Bàn phím riêng',
                        onTap: () {
                          widget.onClose();
                          widget.onOpenKeyboard();
                        },
                      ),
                      _ControlTileData(
                        id: 'lock_pc',
                        icon: Icons.phonelink_lock_outlined,
                        label: 'Khóa máy',
                        onTap: () {
                          widget.onClose();
                          bind.sessionLockScreen(sessionId: _sessionId);
                        },
                      ),
                      _ControlTileData(
                        id: 'reset_canvas',
                        icon: Icons.fit_screen_outlined,
                        label: 'Cài đặt canvas',
                        onTap: () {
                          widget.onClose();
                          widget.ffi.cursorModel.reset();
                        },
                      ),
                      if (widget.onCloseAllApps != null)
                        _ControlTileData(
                          id: 'close_all',
                          icon: Icons.layers_clear_outlined,
                          label: 'Đóng tất cả',
                          onTap: () {
                            widget.onClose();
                            widget.onCloseAllApps!();
                          },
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
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_editOrder)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: OutlinedButton.icon(
                                        style: OutlinedButton.styleFrom(
                                          padding: const EdgeInsets.symmetric(
                                              vertical: 6),
                                          side: const BorderSide(
                                              color: Color(0xFF2563EB)),
                                          shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(10)),
                                        ),
                                        onPressed: () =>
                                            _showAddTileSheet(tiles, rawTiles),
                                        icon: const Icon(Icons.add,
                                            size: 16, color: Color(0xFF2563EB)),
                                        label: const Text(
                                          'Thêm nút',
                                          style: TextStyle(
                                            fontFamily: 'VNFont',
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                            color: Color(0xFF2563EB),
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    OutlinedButton(
                                      style: OutlinedButton.styleFrom(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 10, vertical: 6),
                                        side: const BorderSide(
                                            color: Colors.white30),
                                        shape: RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(10)),
                                      ),
                                      onPressed: () {
                                        setState(() {
                                          _saveHidden([
                                            'lock_pc',
                                            'reset_canvas',
                                            'pc_kb',
                                            'close_all'
                                          ]);
                                          _saveOrder([]);
                                        });
                                      },
                                      child: const Text(
                                        'Mặc định',
                                        style: TextStyle(
                                          fontFamily: 'VNFont',
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            GridView.builder(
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
                                  onEditTap: () => _showTileEditSheet(
                                      tiles[index], tiles, rawTiles),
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
                          ],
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
          if (!widget.visible) ...[
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                final pct = widget.ffi.canvasModel.zoomByStep(true);
                if (pct != null) {
                  BotToast.showText(
                    text: '$pct%',
                    duration: const Duration(milliseconds: 700),
                    onlyOne: true,
                    align: Alignment.center,
                  );
                }
              },
              child: const Padding(
                padding: EdgeInsets.fromLTRB(6, 2, 6, 0),
                child: SizedBox(
                  width: 48,
                  height: 34,
                  child: Icon(
                    Icons.add_circle_outline_rounded,
                    color: Colors.white,
                    size: 30,
                    shadows: [
                      Shadow(
                        color: Colors.black87,
                        blurRadius: 5,
                        offset: Offset(0, 1),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                final pct = widget.ffi.canvasModel.zoomByStep(false);
                if (pct != null) {
                  BotToast.showText(
                    text: '$pct%',
                    duration: const Duration(milliseconds: 700),
                    onlyOne: true,
                    align: Alignment.center,
                  );
                }
              },
              child: const Padding(
                padding: EdgeInsets.fromLTRB(6, 0, 6, 2),
                child: SizedBox(
                  width: 48,
                  height: 34,
                  child: Icon(
                    Icons.remove_circle_outline_rounded,
                    color: Colors.white,
                    size: 30,
                    shadows: [
                      Shadow(
                        color: Colors.black87,
                        blurRadius: 5,
                        offset: Offset(0, 1),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onOpenSystemKeyboard ?? widget.onOpenKeyboard,
              child: const Padding(
                padding: EdgeInsets.fromLTRB(6, 2, 6, 2),
                child: SizedBox(
                  width: 48,
                  height: 34,
                  child: Icon(
                    Icons.keyboard_rounded,
                    color: Colors.white,
                    size: 30,
                    shadows: [
                      Shadow(
                        color: Colors.black87,
                        blurRadius: 5,
                        offset: Offset(0, 1),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onToggleVisible,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
              child: SizedBox(
                width: 48,
                height: 34,
                child: Icon(
                  widget.visible
                      ? Icons.keyboard_arrow_down
                      : Icons.keyboard_arrow_up,
                  color: Colors.white,
                  size: 34,
                  shadows: const [
                    Shadow(
                      color: Colors.black87,
                      blurRadius: 5,
                      offset: Offset(0, 1),
                    ),
                  ],
                ),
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
  final VoidCallback? onEditTap;

  const _ControlTile({
    required this.data,
    this.editing = false,
    this.onEditTap,
  });

  @override
  Widget build(BuildContext context) {
    final bgColor =
        data.active ? const Color(0xFF2563EB) : const Color(0xFF222834);
    const fgColor = Colors.white;

    return Material(
      color: bgColor,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: editing ? onEditTap : data.onTap,
        child: Stack(
          children: [
            Center(
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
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
            if (editing)
              const Positioned(
                top: 3,
                right: 3,
                child: Icon(
                  Icons.swap_horiz_rounded,
                  size: 14,
                  color: Color(0xFFE53935),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
