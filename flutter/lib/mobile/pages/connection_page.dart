import 'dart:async';
import 'dart:io';

import 'package:auto_size_text_field/auto_size_text_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/widgets/connection_page_title.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/models/peer_model.dart';

import '../../common.dart';
import '../../common/widgets/peer_tab_page.dart';
import '../../common/widgets/autocomplete.dart';
import '../../common/widgets/tv_remote.dart';
import '../../consts.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import 'home_page.dart';
import 'scan_page.dart';
import 'settings_page.dart';

/// Connection page for connecting to a remote peer.
class ConnectionPage extends StatefulWidget implements PageShape {
  ConnectionPage({Key? key, required this.appBarActions}) : super(key: key);

  @override
  final icon = const Icon(Icons.connected_tv);

  @override
  final title = translate("Connection");

  @override
  final List<Widget> appBarActions;

  @override
  State<ConnectionPage> createState() => _ConnectionPageState();
}

/// State for the connection page.
class _ConnectionPageState extends State<ConnectionPage> {
  /// Controller for the id input bar.
  final _idController = IDTextEditingController();
  final RxBool _idEmpty = true.obs;

  List<Peer> peers = [];

  bool isPeersLoading = false;
  bool isPeersLoaded = false;
  StreamSubscription? _uniLinksSubscription;

  _ConnectionPageState() {
    if (!isWeb) _uniLinksSubscription = listenUniLinks();
    _idController.addListener(() {
      _idEmpty.value = _idController.text.isEmpty;
    });
    Get.put<IDTextEditingController>(_idController);
  }

  @override
  void initState() {
    super.initState();
    if (_idController.text.isEmpty) {
      () async {
        final lastRemoteId = await bind.mainGetLastRemoteId();
        if (lastRemoteId != _idController.id) {
          setState(() {
            _idController.id = lastRemoteId;
          });
        }
      }();
    }
    _idController.addListener(() {
      _idEmpty.value = _idController.text.isEmpty;
    });
    Get.put<IDTextEditingController>(_idController);
  }

  @override
  Widget build(BuildContext context) {
    Provider.of<FfiModel>(context);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return GestureDetector(
      onTap: () => FocusScope.of(context).unfocus(),
      behavior: HitTestBehavior.translucent,
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
            decoration: BoxDecoration(
              color: theme.cardColor,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: isDark
                    ? Colors.white.withOpacity(0.08)
                    : Colors.black.withOpacity(0.06),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(isDark ? 0.2 : 0.04),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    _topIconButton(
                      context: context,
                      icon: Icons.power_settings_new_rounded,
                      iconColor: const Color(0xFFDC2626),
                      bgColor: isDark
                          ? const Color(0xFF451A1D)
                          : const Color(0xFFFEF2F2),
                      borderColor: isDark
                          ? const Color(0xFF7F1D1D)
                          : const Color(0xFFFECACA),
                      onTap: () => _showWolDialog(context),
                    ),
                    const SizedBox(width: 8),
                    _topIconButton(
                      context: context,
                      icon: Icons.settings_outlined,
                      onTap: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => Scaffold(
                              appBar: AppBar(
                                elevation: 0,
                                centerTitle: true,
                                leading: IconButton(
                                  icon: const Icon(Icons.arrow_back_ios_new,
                                      size: 18),
                                  onPressed: () => Navigator.of(context).pop(),
                                ),
                                title: Text(translate('Settings')),
                              ),
                              body: SettingsPage(),
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  'Điều khiển từ xa',
                  style: TextStyle(
                    fontFamily: 'VNFont',
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                    color: isDark ? Colors.white : const Color(0xFF111827),
                  ),
                ),
                const SizedBox(height: 12),
                _buildRemoteIDTextField(),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              decoration: BoxDecoration(
                color: theme.cardColor,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: isDark
                      ? Colors.white.withOpacity(0.08)
                      : Colors.black.withOpacity(0.06),
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(isDark ? 0.2 : 0.04),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: PeerTabPage(),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: SizedBox(
              width: double.infinity,
              height: 46,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF2563EB),
                  foregroundColor: Colors.white,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                onPressed: () => _openQrScanner(context),
                icon: const Icon(Icons.qr_code_scanner_rounded, size: 22),
                label: const Text(
                  'Quét QR kết nối nhanh',
                  style: TextStyle(
                    fontFamily: 'VNFont',
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    ).marginOnly(top: 4, left: 10, right: 10);
  }

  Future<void> _openQrScanner(BuildContext context) async {
    final res = await Navigator.of(context).push<QrConnectPayload>(
      MaterialPageRoute(builder: (_) => const QrScanPage()),
    );
    if (res == null || !mounted) return;
    setState(() {
      _idController.id = res.id;
    });
    await connect(context, res.id, password: res.password);
  }

  Widget _topIconButton({
    required BuildContext context,
    required IconData icon,
    required VoidCallback onTap,
    String? label,
    Color? iconColor,
    Color? bgColor,
    Color? borderColor,
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final fg = iconColor ?? theme.iconTheme.color;
    return Material(
      color: bgColor ?? theme.cardColor,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          width: label == null ? 44 : null,
          height: 44,
          padding: label == null
              ? EdgeInsets.zero
              : const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: borderColor ??
                  (isDark
                      ? Colors.white.withOpacity(0.1)
                      : Colors.black.withOpacity(0.06)),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 21,
                color: fg,
              ),
              if (label != null) ...[
                const SizedBox(width: 6),
                Text(
                  label,
                  style: TextStyle(
                    fontFamily: 'VNFont',
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: fg,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _sendWolTarget(String raw) async {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      showToast('Vui lòng nhập ID thiết bị hoặc địa chỉ MAC');
      return;
    }
    final macHex = trimmed.replaceAll(RegExp(r'[:-]'), '');
    if (RegExp(r'^[0-9A-Fa-f]{12}$').hasMatch(macHex)) {
      final macBytes = <int>[
        for (int i = 0; i < 12; i += 2)
          int.parse(macHex.substring(i, i + 2), radix: 16),
      ];
      final packet = <int>[
        ...List.filled(6, 0xFF),
        for (int i = 0; i < 16; i++) ...macBytes,
      ];
      try {
        final socket =
            await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
        socket.broadcastEnabled = true;
        socket.send(packet, InternetAddress('255.255.255.255'), 9);
        socket.send(packet, InternetAddress('255.255.255.255'), 7);
        socket.close();
        showToast('Đã gửi lệnh bật máy tới MAC $trimmed');
      } catch (e) {
        showToast('Không gửi được gói Wake-on-LAN: $e');
      }
      return;
    }
    final cleanId = trimmed.replaceAll(' ', '');
    await bind.mainWol(id: cleanId);
    showToast('Đã gửi lệnh bật máy tới ID $cleanId');
  }

  Future<void> _showWolDialog(BuildContext context) async {
    final wolController = TextEditingController();
    final savedPeers = await getAllPeers();
    if (!mounted) return;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text(
          'Bật máy từ xa (Wake-on-LAN)',
          style: TextStyle(
            fontFamily: 'VNFont',
            fontSize: 17,
            fontWeight: FontWeight.w700,
          ),
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: wolController,
                style: const TextStyle(
                  fontFamily: 'VNFont',
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
                decoration: InputDecoration(
                  hintText: 'Nhập ID thiết bị hoặc MAC (AA:BB:CC:DD:EE:FF)',
                  hintStyle: const TextStyle(
                    fontFamily: 'VNFont',
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                  filled: true,
                  fillColor: isDark
                      ? const Color(0xFF3A3A3C)
                      : const Color(0xFFF2F2F7),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                ),
              ),
              if (savedPeers.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  'Thiết bị đã lưu',
                  style: TextStyle(
                    fontFamily: 'VNFont',
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: isDark ? Colors.white70 : const Color(0xFF4B5563),
                  ),
                ),
                const SizedBox(height: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 180),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: savedPeers.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 6),
                    itemBuilder: (_, idx) {
                      final peer = savedPeers[idx];
                      final label = peer.alias.isNotEmpty
                          ? peer.alias
                          : (peer.username.isNotEmpty
                              ? peer.username
                              : peer.id);
                      return Material(
                        color: isDark
                            ? const Color(0xFF2C2C2E)
                            : const Color(0xFFF9FAFB),
                        borderRadius: BorderRadius.circular(12),
                        child: ListTile(
                          dense: true,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12)),
                          leading: const Icon(Icons.computer_rounded, size: 20),
                          title: Text(
                            label,
                            style: const TextStyle(
                              fontFamily: 'VNFont',
                              fontWeight: FontWeight.w700,
                              fontSize: 14,
                            ),
                          ),
                          subtitle: Text(
                            peer.id,
                            style: const TextStyle(
                              fontFamily: 'VNFont',
                              fontWeight: FontWeight.w600,
                              fontSize: 12,
                            ),
                          ),
                          trailing: IconButton(
                            icon: const Icon(Icons.power_settings_new_rounded,
                                color: Color(0xFFE11D24)),
                            onPressed: () async {
                              await _sendWolTarget(peer.id);
                              if (ctx.mounted) Navigator.of(ctx).pop();
                            },
                          ),
                          onTap: () async {
                            await _sendWolTarget(peer.id);
                            if (ctx.mounted) Navigator.of(ctx).pop();
                          },
                        ),
                      );
                    },
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Text(
                'Lưu ý: Máy tính đích cần bật Wake-on-LAN trong BIOS và card mạng cùng mạng LAN.',
                style: TextStyle(
                  fontFamily: 'VNFont',
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: isDark ? Colors.white54 : Colors.black54,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text(
              'Đóng',
              style: TextStyle(
                fontFamily: 'VNFont',
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: MyTheme.accent,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: () async {
              final target = wolController.text;
              await _sendWolTarget(target);
              if (ctx.mounted) Navigator.of(ctx).pop();
            },
            child: const Text(
              'Bật máy',
              style: TextStyle(
                fontFamily: 'VNFont',
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
    wolController.dispose();
  }

  /// Callback for the connect button.
  /// Connects to the selected peer.
  void onConnect() {
    var id = _idController.id;
    connect(context, id);
  }

  Future<void> _fetchPeers() async {
    setState(() {
      isPeersLoading = true;
    });
    await Future.delayed(Duration(milliseconds: 100));
    peers = await getAllPeers();
    setState(() {
      isPeersLoading = false;
      isPeersLoaded = true;
    });
  }

  /// UI for the remote ID TextField.
  /// Search for a peer and connect to it if the id exists.
  Widget _buildRemoteIDTextField() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final w = Container(
      height: 60,
      clipBehavior: Clip.antiAlias,
      padding: const EdgeInsets.fromLTRB(6, 4, 4, 4),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF3A3A3C) : const Color(0xFFF2F2F7),
        borderRadius: BorderRadius.circular(26),
        border: Border.all(
          color: isDark
              ? Colors.white.withOpacity(0.10)
              : Colors.black.withOpacity(0.08),
        ),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Autocomplete<Peer>(
                    optionsViewOpenDirection: OptionsViewOpenDirection.down,
                    optionsBuilder: (TextEditingValue textEditingValue) {
                      if (textEditingValue.text == '') {
                        return const Iterable<Peer>.empty();
                      } else if (peers.isEmpty && !isPeersLoaded) {
                        Peer emptyPeer = Peer(
                          id: '',
                          username: '',
                          hostname: '',
                          alias: '',
                          platform: '',
                          tags: [],
                          hash: '',
                          password: '',
                          forceAlwaysRelay: false,
                          rdpPort: '',
                          rdpUsername: '',
                          loginName: '',
                        );
                        return [emptyPeer];
                      } else {
                        String textWithoutSpaces =
                            textEditingValue.text.replaceAll(" ", "");
                        if (int.tryParse(textWithoutSpaces) != null) {
                          textEditingValue = TextEditingValue(
                            text: textWithoutSpaces,
                            selection: textEditingValue.selection,
                          );
                        }
                        String textToFind = textEditingValue.text.toLowerCase();

                        return peers
                            .where((peer) =>
                                peer.id.toLowerCase().contains(textToFind) ||
                                peer.username
                                    .toLowerCase()
                                    .contains(textToFind) ||
                                peer.hostname
                                    .toLowerCase()
                                    .contains(textToFind) ||
                                peer.alias.toLowerCase().contains(textToFind))
                            .toList();
                      }
                    },
                    fieldViewBuilder: (BuildContext context,
                        TextEditingController fieldTextEditingController,
                        FocusNode fieldFocusNode,
                        VoidCallback onFieldSubmitted) {
                      fieldTextEditingController.text = _idController.text;
                      Get.put<TextEditingController>(
                          fieldTextEditingController);
                      fieldFocusNode.addListener(() async {
                        _idEmpty.value =
                            fieldTextEditingController.text.isEmpty;
                        if (fieldFocusNode.hasFocus && !isPeersLoading) {
                          _fetchPeers();
                        }
                      });
                      final textLength =
                          fieldTextEditingController.value.text.length;
                      // select all to facilitate removing text, just following the behavior of address input of chrome
                      fieldTextEditingController.selection = TextSelection(
                          baseOffset: 0, extentOffset: textLength);
                      final field = AutoSizeTextField(
                        controller: fieldTextEditingController,
                        focusNode: fieldFocusNode,
                        minFontSize: 16,
                        maxLines: 1,
                        autocorrect: false,
                        enableSuggestions: false,
                        textAlign: TextAlign.center,
                        textAlignVertical: TextAlignVertical.center,
                        keyboardType: isIOS
                            ? const TextInputType.numberWithOptions(
                                signed: true)
                            : TextInputType.visiblePassword,
                        onChanged: (String text) {
                          _idController.id = text;
                        },
                        style: const TextStyle(
                          fontFamily: 'VNFont',
                          fontWeight: FontWeight.w800,
                          fontSize: 25,
                          letterSpacing: 0.8,
                          color: MyTheme.idColor,
                        ),
                        decoration: InputDecoration(
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 10),
                          hintText: translate('Remote ID'),
                          border: InputBorder.none,
                          hintStyle: const TextStyle(
                            fontFamily: 'VNFont',
                            fontWeight: FontWeight.w600,
                            fontSize: 15,
                            color: MyTheme.darkGray,
                          ),
                        ),
                        inputFormatters: [IDTextInputFormatter()],
                        onSubmitted: (_) {
                          onConnect();
                        },
                      );
                      return isAndroidTv
                          ? Shortcuts(
                              shortcuts: tvTextFieldShortcuts, child: field)
                          : field;
                    },
                    onSelected: (option) {
                      setState(() {
                        _idController.id = option.id;
                        FocusScope.of(context).unfocus();
                      });
                    },
                    optionsViewBuilder: (BuildContext context,
                        AutocompleteOnSelected<Peer> onSelected,
                        Iterable<Peer> options) {
                      double maxHeight = options.length * 50;
                      if (options.length == 1) {
                        maxHeight = 52;
                      } else if (options.length == 3) {
                        maxHeight = 146;
                      } else if (options.length == 4) {
                        maxHeight = 193;
                      }
                      maxHeight = maxHeight.clamp(0, 200);
                      return Align(
                          alignment: Alignment.topLeft,
                          child: Container(
                              decoration: BoxDecoration(
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withOpacity(0.3),
                                    blurRadius: 5,
                                    spreadRadius: 1,
                                  ),
                                ],
                              ),
                              child: ClipRRect(
                                  borderRadius: BorderRadius.circular(5),
                                  child: Material(
                                      elevation: 4,
                                      child: ConstrainedBox(
                                          constraints: BoxConstraints(
                                            maxHeight: maxHeight,
                                            maxWidth: 320,
                                          ),
                                          child: peers.isEmpty && isPeersLoading
                                              ? Container(
                                                  height: 80,
                                                  child: Center(
                                                      child:
                                                          CircularProgressIndicator(
                                                    strokeWidth: 2,
                                                  )))
                                              : ListView(
                                                  padding:
                                                      EdgeInsets.only(top: 5),
                                                  children: options
                                                      .map((peer) =>
                                                          AutocompletePeerTile(
                                                              onSelect: () =>
                                                                  onSelected(
                                                                      peer),
                                                              peer: peer))
                                                      .toList(),
                                                ))))));
                    },
                  ),
                  ),
                  Obx(() => Visibility(
                        visible: !_idEmpty.value,
                        child: SizedBox(
                          width: 28,
                          child: IconButton(
                              padding: EdgeInsets.zero,
                              onPressed: () {
                                setState(() {
                                  _idController.clear();
                                });
                              },
                              icon: Icon(Icons.clear,
                                  size: 18, color: MyTheme.darkGray)),
                        ),
                      )),
          Obx(() => SizedBox(
                height: double.infinity,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _idEmpty.value
                        ? const Color(0xFFBFDBFE)
                        : MyTheme.accent,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(horizontal: 22),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(22),
                    ),
                  ),
                  onPressed: onConnect,
                  child: Text(
                    translate('Connect'),
                    style: const TextStyle(
                      fontFamily: 'VNFont',
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              )),
        ],
      ),
    );
    final child = Column(children: [
      if (isWebDesktop)
        getConnectionPageTitle(context, true)
            .marginOnly(bottom: 10, top: 15, left: 12),
      w
    ]);
    return Align(
        alignment: Alignment.topCenter,
        child: Container(constraints: kMobilePageConstraints, child: child));
  }

  @override
  void dispose() {
    _uniLinksSubscription?.cancel();
    _idController.dispose();
    if (Get.isRegistered<IDTextEditingController>()) {
      Get.delete<IDTextEditingController>();
    }
    if (Get.isRegistered<TextEditingController>()) {
      Get.delete<TextEditingController>();
    }
    if (!bind.isCustomClient()) {
      platformFFI.unregisterEventHandler(
          kCheckSoftwareUpdateFinish, kCheckSoftwareUpdateFinish);
    }
    super.dispose();
  }
}

