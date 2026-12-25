import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:qr_code_scanner/qr_code_scanner.dart';
import 'package:zxing2/qrcode.dart';

import '../../common.dart';

class QrConnectPayload {
  final String id;
  final String? password;

  const QrConnectPayload({required this.id, this.password});
}

class QrScanPage extends StatefulWidget {
  const QrScanPage({super.key});

  static QrConnectPayload? parsePayload(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    // 1. JSON payload: {"id": "...", "password": "..."}
    if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map) {
          final id = (decoded['id'] ??
                  decoded['peer_id'] ??
                  decoded['peerId'] ??
                  '')
              .toString()
              .replaceAll(RegExp(r'\s+'), '');
          final pw = (decoded['password'] ??
                  decoded['pw'] ??
                  decoded['pass'] ??
                  '')
              .toString();
          if (id.isNotEmpty) {
            return QrConnectPayload(
                id: id, password: pw.isEmpty ? null : pw);
          }
        }
      } catch (_) {}
    }

    // 2. URI / Deep-link payload: vnview://..., rustdesk://..., hoptodesk://..., https://...
    final uri = Uri.tryParse(trimmed);
    if (uri != null && uri.scheme.isNotEmpty) {
      final qp = uri.queryParameters;
      String? id = qp['id'] ?? qp['peer_id'] ?? qp['connect'];
      String? pw = qp['password'] ?? qp['pw'] ?? qp['p'];

      if ((id == null || id.isEmpty) && uri.fragment.isNotEmpty) {
        final frag = uri.fragment.startsWith('/')
            ? uri.fragment.substring(1)
            : uri.fragment;
        final fragUri = Uri.tryParse('vnview://$frag');
        if (fragUri != null) {
          id ??= fragUri.queryParameters['id'] ??
              fragUri.queryParameters['connect'];
          pw ??= fragUri.queryParameters['password'] ??
              fragUri.queryParameters['pw'];
          if ((id == null || id.isEmpty) &&
              fragUri.pathSegments.isNotEmpty) {
            final last = fragUri.pathSegments.last;
            if (RegExp(r'^[0-9A-Za-z_-]{5,}$').hasMatch(last)) {
              id = last;
            }
          }
        }
      }

      if ((id == null || id.isEmpty) && uri.host.isNotEmpty) {
        if (RegExp(r'^[0-9]{5,}$').hasMatch(uri.host)) {
          id = uri.host;
        } else if (uri.pathSegments.isNotEmpty &&
            RegExp(r'^[0-9A-Za-z_-]{5,}$').hasMatch(uri.pathSegments.last)) {
          id = uri.pathSegments.last;
        }
      }

      if (id == null || id.isEmpty) {
        final args = urlLinkToCmdArgs(uri);
        if (args != null) {
          for (int i = 0; i + 1 < args.length; i++) {
            if (args[i] == '--connect' || args[i] == '--play') {
              id = args[i + 1];
            } else if (args[i] == '--password') {
              pw = args[i + 1];
            }
          }
        }
      }

      if (id != null && id.isNotEmpty) {
        return QrConnectPayload(
            id: id.replaceAll(RegExp(r'\s+'), ''),
            password: (pw == null || pw.isEmpty) ? null : pw);
      }
    }

    // 3. Delimited text: id:pw | id|pw | id;pw | id\npw | id pw
    final sepMatch =
        RegExp(r'^\s*([0-9][0-9\s]{4,})\s*[:|;\n\r\t]\s*(.+?)\s*$')
            .firstMatch(trimmed);
    if (sepMatch != null) {
      final id = sepMatch.group(1)!.replaceAll(RegExp(r'\s+'), '');
      final pw = sepMatch.group(2)!.trim();
      if (id.length >= 5) {
        return QrConnectPayload(id: id, password: pw.isEmpty ? null : pw);
      }
    }

    // 4. Plain ID digits (e.g. "128 093 691" or "128093691")
    final digitsOnly = trimmed.replaceAll(RegExp(r'\s+'), '');
    if (RegExp(r'^[0-9]{6,16}$').hasMatch(digitsOnly)) {
      return QrConnectPayload(id: digitsOnly);
    }

    return null;
  }

  @override
  State<QrScanPage> createState() => _QrScanPageState();
}

class _QrScanPageState extends State<QrScanPage> {
  final GlobalKey _qrKey = GlobalKey(debugLabel: 'VNviewQR');
  QRViewController? _controller;
  bool _handled = false;
  bool _flashOn = false;
  bool _decodingGallery = false;

  @override
  void reassemble() {
    super.reassemble();
    if (Platform.isAndroid) {
      _controller?.pauseCamera();
    }
    _controller?.resumeCamera();
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  void _handleScannedText(String? raw) {
    if (_handled || raw == null || raw.trim().isEmpty) return;
    final parsed = QrScanPage.parsePayload(raw);
    if (parsed == null) {
      showToast('Mã QR không phải ID/Mật khẩu VNview');
      return;
    }
    _handled = true;
    _controller?.pauseCamera();
    if (mounted) {
      Navigator.of(context).pop(parsed);
    }
  }

  Future<void> _pickFromGallery() async {
    if (_decodingGallery) return;
    setState(() => _decodingGallery = true);
    try {
      final picker = ImagePicker();
      final picked = await picker.pickImage(source: ImageSource.gallery);
      if (picked == null) {
        return;
      }

      // On iOS, use native Vision + CIDetector to find QR codes anywhere in full-res photos/screenshots
      if (Platform.isIOS) {
        try {
          const channel = MethodChannel('com.vnview.app/session_keepalive');
          final nativeQr = await channel.invokeMethod<String>(
            'decode_qr_image',
            {'path': picked.path},
          );
          if (nativeQr != null && nativeQr.trim().isNotEmpty) {
            _handleScannedText(nativeQr);
            return;
          }
        } catch (_) {}
      }

      final bytes = await File(picked.path).readAsBytes();
      final decodedImg = img.decodeImage(bytes);
      if (decodedImg == null) {
        showToast('Không đọc được ảnh đã chọn');
        return;
      }

      String? tryDecodeImage(img.Image srcImg) {
        final pixels = Int32List(srcImg.width * srcImg.height);
        for (int y = 0; y < srcImg.height; y++) {
          for (int x = 0; x < srcImg.width; x++) {
            final p = srcImg.getPixel(x, y);
            pixels[y * srcImg.width + x] = (0xFF << 24) |
                (p.r.toInt() << 16) |
                (p.g.toInt() << 8) |
                p.b.toInt();
          }
        }
        final source = RGBLuminanceSource(srcImg.width, srcImg.height, pixels);
        final reader = QRCodeReader();
        for (final binarizer in [
          HybridBinarizer(source),
          GlobalHistogramBinarizer(source),
        ]) {
          try {
            final res = reader.decode(BinaryBitmap(binarizer));
            if (res.text.isNotEmpty) return res.text;
          } catch (_) {}
        }
        return null;
      }

      final img.Image base = (decodedImg.width > 1800 || decodedImg.height > 1800)
          ? img.copyResize(
              decodedImg,
              width: decodedImg.width >= decodedImg.height ? 1600 : null,
              height: decodedImg.height > decodedImg.width ? 1600 : null,
            )
          : decodedImg;

      String? found = tryDecodeImage(base);
      if (found == null && (base.width > 900 || base.height > 900)) {
        final smaller = img.copyResize(
          base,
          width: base.width >= base.height ? 900 : null,
          height: base.height > base.width ? 900 : null,
        );
        found = tryDecodeImage(smaller);
      }
      if (found == null) {
        // Scan 5 overlapping regions (center + 4 quadrants) for small QR codes in screenshots
        final w = base.width;
        final h = base.height;
        final crops = <List<int>>[
          [w ~/ 4, h ~/ 4, w ~/ 2, h ~/ 2],
          [0, 0, (w * 0.6).round(), (h * 0.6).round()],
          [(w * 0.4).round(), 0, (w * 0.6).round(), (h * 0.6).round()],
          [0, (h * 0.4).round(), (w * 0.6).round(), (h * 0.6).round()],
          [(w * 0.4).round(), (h * 0.4).round(), (w * 0.6).round(), (h * 0.6).round()],
        ];
        for (final c in crops) {
          final sub = img.copyCrop(base, x: c[0], y: c[1], width: c[2], height: c[3]);
          found = tryDecodeImage(sub);
          if (found != null) break;
        }
      }

      if (found != null && found.isNotEmpty) {
        _handleScannedText(found);
      } else {
        showToast('Không tìm thấy mã QR trong ảnh');
      }
    } catch (_) {
      showToast('Không tìm thấy mã QR trong ảnh');
    } finally {
      if (mounted) {
        setState(() => _decodingGallery = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          QRView(
            key: _qrKey,
            onQRViewCreated: (ctrl) {
              _controller = ctrl;
              ctrl.scannedDataStream.listen((scanData) {
                _handleScannedText(scanData.code);
              });
            },
            overlay: QrScannerOverlayShape(
              borderColor: const Color(0xFF3B82F6),
              borderRadius: 16,
              borderLength: 32,
              borderWidth: 6,
              cutOutSize: 250,
            ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _circleBtn(
                    icon: Icons.arrow_back_ios_new_rounded,
                    onTap: () => Navigator.of(context).pop(),
                  ),
                  const Text(
                    'Quét QR kết nối',
                    style: TextStyle(
                      fontFamily: 'VNFont',
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  _circleBtn(
                    icon: _flashOn
                        ? Icons.flash_on_rounded
                        : Icons.flash_off_rounded,
                    onTap: () async {
                      await _controller?.toggleFlash();
                      final status = await _controller?.getFlashStatus();
                      if (mounted) {
                        setState(() => _flashOn = status ?? !_flashOn);
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
          Positioned(
            left: 24,
            right: 24,
            bottom: 36,
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Đưa mã QR vào khung để tự động nhận ID & Mật khẩu',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: 'VNFont',
                      color: Colors.white70,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF2563EB),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: _decodingGallery ? null : _pickFromGallery,
                      icon: _decodingGallery
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.photo_library_rounded),
                      label: Text(
                        _decodingGallery
                            ? 'Đang quét...'
                            : 'Chọn ảnh',
                        style: const TextStyle(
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
          ),
        ],
      ),
    );
  }

  Widget _circleBtn({required IconData icon, required VoidCallback onTap}) {
    return Material(
      color: Colors.black54,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Icon(icon, color: Colors.white, size: 22),
        ),
      ),
    );
  }
}
