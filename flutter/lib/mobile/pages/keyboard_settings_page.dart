import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:image_picker/image_picker.dart';

class KeyboardSettingsHelper {
  static const kThemeKey = 'vnview_kb_theme'; // 'dark' | 'light' | 'navy' | 'photo'
  static const kBgImageKey = 'vnview_kb_bg_image';
  static const kLangKey = 'vnview_kb_lang'; // 'vi' | 'en'
  static const kShortcutsKey = 'vnview_kb_shortcuts';
  static const kAutoReplaceShortcutKey = 'vnview_kb_auto_shortcut';
  static const kAutoRestoreEnKey = 'vnview_kb_auto_restore_en';
  static const kCommitByWordKey = 'vnview_kb_commit_by_word';
  static const kKeyHeightKey = 'vnview_kb_key_height';
  static const kFontSizeKey = 'vnview_kb_font_size';
  static const kBoldFontKey = 'vnview_kb_bold_font';
  static const kKeyGapKey = 'vnview_kb_key_gap';
  static const kHistoryKey = 'vnview_kb_history';

  static String getThemeMode() {
    final v = bind.mainGetLocalOption(key: kThemeKey);
    if (v == 'light' || v == 'navy' || v == 'photo') return v;
    return 'dark';
  }

  static void setThemeMode(String mode) {
    bind.mainSetLocalOption(key: kThemeKey, value: mode);
  }

  static String getBgImagePath() => bind.mainGetLocalOption(key: kBgImageKey);

  static void setBgImagePath(String path) =>
      bind.mainSetLocalOption(key: kBgImageKey, value: path);

  static double getKeyHeight() {
    final v = double.tryParse(bind.mainGetLocalOption(key: kKeyHeightKey));
    if (v != null && v >= 44 && v <= 64) return v;
    return 52.0;
  }

  static void setKeyHeight(double h) =>
      bind.mainSetLocalOption(key: kKeyHeightKey, value: h.toStringAsFixed(1));

  static double getFontSize() {
    final v = double.tryParse(bind.mainGetLocalOption(key: kFontSizeKey));
    if (v != null && v >= 16 && v <= 28) return v;
    return 22.0;
  }

  static void setFontSize(double s) =>
      bind.mainSetLocalOption(key: kFontSizeKey, value: s.toStringAsFixed(1));

  static bool isBoldFont() => bind.mainGetLocalOption(key: kBoldFontKey) != '0';

  static void setBoldFont(bool bold) =>
      bind.mainSetLocalOption(key: kBoldFontKey, value: bold ? '1' : '0');

  static double getKeyGap() {
    final v = double.tryParse(bind.mainGetLocalOption(key: kKeyGapKey));
    if (v != null && v >= 0.5 && v <= 4.5) return v;
    return 1.2;
  }

  static void setKeyGap(double g) =>
      bind.mainSetLocalOption(key: kKeyGapKey, value: g.toStringAsFixed(1));

  static bool isDefaultVi() => bind.mainGetLocalOption(key: kLangKey) != 'en';

  static void setDefaultVi(bool vi) =>
      bind.mainSetLocalOption(key: kLangKey, value: vi ? 'vi' : 'en');

  static bool isAutoReplaceShortcut() =>
      bind.mainGetLocalOption(key: kAutoReplaceShortcutKey) != '0';

  static void setAutoReplaceShortcut(bool enabled) => bind.mainSetLocalOption(
      key: kAutoReplaceShortcutKey, value: enabled ? '1' : '0');

  static bool isAutoRestoreEnglish() =>
      bind.mainGetLocalOption(key: kAutoRestoreEnKey) != '0';

  static void setAutoRestoreEnglish(bool enabled) =>
      bind.mainSetLocalOption(key: kAutoRestoreEnKey, value: enabled ? '1' : '0');

  static bool isCommitByWord() =>
      bind.mainGetLocalOption(key: kCommitByWordKey) != '0';

  static void setCommitByWord(bool enabled) =>
      bind.mainSetLocalOption(key: kCommitByWordKey, value: enabled ? '1' : '0');

  static Map<String, String> loadShortcuts() {
    try {
      final raw = bind.mainGetLocalOption(key: kShortcutsKey);
      if (raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return {
          for (final e in decoded.entries)
            if (e.key.toString().trim().isNotEmpty &&
                e.value.toString().isNotEmpty)
              e.key.toString().trim().toLowerCase(): e.value.toString(),
        };
      }
    } catch (_) {}
    return {};
  }

  static void saveShortcuts(Map<String, String> map) {
    try {
      bind.mainSetLocalOption(key: kShortcutsKey, value: jsonEncode(map));
    } catch (_) {}
  }

  static void clearHistory() {
    try {
      bind.mainSetLocalOption(key: kHistoryKey, value: '');
    } catch (_) {}
  }
}

class KeyboardSettingsPage extends StatefulWidget {
  const KeyboardSettingsPage({super.key});

  @override
  State<KeyboardSettingsPage> createState() => _KeyboardSettingsPageState();
}

class _KeyboardSettingsPageState extends State<KeyboardSettingsPage> {
  late String _themeMode;
  late String _bgImagePath;
  late double _keyHeight;
  late double _fontSize;
  late bool _boldFont;
  late double _keyGap;
  late bool _defaultVi;
  late bool _autoShortcut;
  late bool _autoRestoreEn;
  late bool _commitByWord;
  late Map<String, String> _shortcuts;

  @override
  void initState() {
    super.initState();
    _themeMode = KeyboardSettingsHelper.getThemeMode();
    _bgImagePath = KeyboardSettingsHelper.getBgImagePath();
    _keyHeight = KeyboardSettingsHelper.getKeyHeight();
    _fontSize = KeyboardSettingsHelper.getFontSize();
    _boldFont = KeyboardSettingsHelper.isBoldFont();
    _keyGap = KeyboardSettingsHelper.getKeyGap();
    _defaultVi = KeyboardSettingsHelper.isDefaultVi();
    _autoShortcut = KeyboardSettingsHelper.isAutoReplaceShortcut();
    _autoRestoreEn = KeyboardSettingsHelper.isAutoRestoreEnglish();
    _commitByWord = KeyboardSettingsHelper.isCommitByWord();
    _shortcuts = KeyboardSettingsHelper.loadShortcuts();
  }

  Future<void> _pickBgPhoto() async {
    try {
      final picker = ImagePicker();
      final xfile = await picker.pickImage(source: ImageSource.gallery);
      if (xfile != null && xfile.path.isNotEmpty) {
        setState(() {
          _bgImagePath = xfile.path;
          _themeMode = 'photo';
        });
        KeyboardSettingsHelper.setBgImagePath(xfile.path);
        KeyboardSettingsHelper.setThemeMode('photo');
      }
    } catch (_) {}
  }

  Future<void> _showShortcutDialog(
      {String? initialKey, String? initialValue}) async {
    final keyCtrl = TextEditingController(text: initialKey ?? '');
    final valCtrl = TextEditingController(text: initialValue ?? '');
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Text(
          initialKey == null ? 'Thêm từ gõ tắt' : 'Sửa từ gõ tắt',
          style: const TextStyle(
              fontFamily: 'VNFont', fontWeight: FontWeight.w700, fontSize: 18),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: keyCtrl,
              autofocus: true,
              decoration: InputDecoration(
                labelText: 'Từ viết tắt (VD: sdt, dc, gm)',
                labelStyle: const TextStyle(fontFamily: 'VNFont'),
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: valCtrl,
              maxLines: 2,
              decoration: InputDecoration(
                labelText: 'Nội dung thay thế',
                labelStyle: const TextStyle(fontFamily: 'VNFont'),
                border:
                    OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Hủy', style: TextStyle(fontFamily: 'VNFont')),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: ElevatedButton.styleFrom(
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            child: const Text('Lưu',
                style: TextStyle(
                    fontFamily: 'VNFont', fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
    if (saved == true) {
      final k = keyCtrl.text.trim().toLowerCase();
      final v = valCtrl.text.trim();
      if (k.isNotEmpty && v.isNotEmpty) {
        setState(() {
          if (initialKey != null && initialKey != k) {
            _shortcuts.remove(initialKey);
          }
          _shortcuts[k] = v;
        });
        KeyboardSettingsHelper.saveShortcuts(_shortcuts);
      }
    }
    keyCtrl.dispose();
    valCtrl.dispose();
  }

  Widget _card({required Widget child}) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: theme.cardColor,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark
              ? Colors.white.withOpacity(0.08)
              : Colors.black.withOpacity(0.06),
        ),
      ),
      child: child,
    );
  }

  Widget _sectionHeader(String title, {Widget? trailing}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 14, 14, 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontFamily: 'VNFont',
              fontWeight: FontWeight.w700,
              fontSize: 13,
              color: Colors.grey,
            ),
          ),
          if (trailing != null) trailing,
        ],
      ),
    );
  }

  Widget _previewCard() {
    final isLight = _themeMode == 'light';
    final isPhoto = _themeMode == 'photo' &&
        _bgImagePath.isNotEmpty &&
        File(_bgImagePath).existsSync();
    final bg = isLight
        ? const Color(0xFFE5E7EB)
        : (_themeMode == 'navy'
            ? const Color(0xFF0F172A)
            : const Color(0xFF18181B));
    final keyBg = isLight
        ? Colors.white
        : (isPhoto
            ? Colors.black.withOpacity(0.48)
            : (_themeMode == 'navy'
                ? const Color(0xFF1E293B)
                : const Color(0xFF27272A)));
    final fg = isLight ? const Color(0xFF111827) : Colors.white;
    final weight = _boldFont ? FontWeight.w700 : FontWeight.w500;

    return Container(
      margin: const EdgeInsets.fromLTRB(14, 8, 14, 6),
      padding: const EdgeInsets.all(8),
      decoration: isPhoto
          ? BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              image: DecorationImage(
                image: FileImage(File(_bgImagePath)),
                fit: BoxFit.cover,
              ),
            )
          : BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(18),
            ),
      child: Row(
        children: [
          for (final ch in ['Q', 'W', 'E', 'R', 'T', 'Y', 'U', 'I', 'O', 'P'])
            Expanded(
              child: Container(
                height: _keyHeight * 0.78,
                margin: EdgeInsets.symmetric(horizontal: _keyGap, vertical: 3),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: keyBg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: isLight
                        ? Colors.black.withOpacity(0.08)
                        : Colors.white.withOpacity(0.10),
                    width: 0.7,
                  ),
                ),
                child: Text(
                  ch,
                  style: TextStyle(
                    color: fg,
                    fontSize: _fontSize * 0.85,
                    fontWeight: weight,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _themePill(String id, String label, Color dot) {
    final selected = _themeMode == id;
    return Expanded(
      child: GestureDetector(
        onTap: () {
          setState(() => _themeMode = id);
          KeyboardSettingsHelper.setThemeMode(id);
        },
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: selected
                ? const Color(0xFF0A84FF).withOpacity(0.14)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected
                  ? const Color(0xFF0A84FF)
                  : Colors.grey.withOpacity(0.28),
              width: selected ? 1.6 : 1,
            ),
          ),
          child: Column(
            children: [
              Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: dot,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.grey.shade400),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                label,
                style: TextStyle(
                  fontFamily: 'VNFont',
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: selected ? const Color(0xFF0A84FF) : null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final entries = _shortcuts.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Cài đặt bàn phím',
          style: TextStyle(fontFamily: 'VNFont', fontWeight: FontWeight.w700),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          _previewCard(),
          _sectionHeader('Giao diện & Kích thước'),
          _card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                children: [
                  Row(
                    children: [
                      _themePill('dark', 'Tối', const Color(0xFF18181B)),
                      const SizedBox(width: 8),
                      _themePill('light', 'Sáng', const Color(0xFFF3F4F6)),
                      const SizedBox(width: 8),
                      _themePill('navy', 'Xanh đêm', const Color(0xFF0F172A)),
                    ],
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _pickBgPhoto,
                      icon: const Icon(Icons.photo_library_outlined, size: 18),
                      label: Text(
                        _themeMode == 'photo' && _bgImagePath.isNotEmpty
                            ? 'Đổi ảnh nền từ thư viện'
                            : 'Chọn ảnh nền từ thư viện',
                        style: const TextStyle(
                            fontFamily: 'VNFont', fontWeight: FontWeight.w700),
                      ),
                      style: OutlinedButton.styleFrom(
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Chiều cao phím',
                          style: TextStyle(
                              fontFamily: 'VNFont',
                              fontWeight: FontWeight.w700)),
                      Text('${_keyHeight.round()} px',
                          style: const TextStyle(
                              fontFamily: 'VNFont',
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF0A84FF))),
                    ],
                  ),
                  Slider(
                    value: _keyHeight,
                    min: 44,
                    max: 62,
                    divisions: 18,
                    onChanged: (v) {
                      setState(() => _keyHeight = v);
                      KeyboardSettingsHelper.setKeyHeight(v);
                    },
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Cỡ chữ phím',
                          style: TextStyle(
                              fontFamily: 'VNFont',
                              fontWeight: FontWeight.w700)),
                      Text('${_fontSize.round()} px',
                          style: const TextStyle(
                              fontFamily: 'VNFont',
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF0A84FF))),
                    ],
                  ),
                  Slider(
                    value: _fontSize,
                    min: 18,
                    max: 26,
                    divisions: 8,
                    onChanged: (v) {
                      setState(() => _fontSize = v);
                      KeyboardSettingsHelper.setFontSize(v);
                    },
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Khe hở phím',
                          style: TextStyle(
                              fontFamily: 'VNFont',
                              fontWeight: FontWeight.w700)),
                      Text(
                        _keyGap <= 1.5
                            ? 'Rộng nhất'
                            : (_keyGap <= 2.5 ? 'Vừa' : 'Thoáng'),
                        style: const TextStyle(
                            fontFamily: 'VNFont',
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF0A84FF)),
                      ),
                    ],
                  ),
                  Slider(
                    value: _keyGap,
                    min: 0.5,
                    max: 4.0,
                    divisions: 7,
                    onChanged: (v) {
                      setState(() => _keyGap = v);
                      KeyboardSettingsHelper.setKeyGap(v);
                    },
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _boldFont,
                    title: const Text('In đậm chữ trên phím',
                        style: TextStyle(
                            fontFamily: 'VNFont', fontWeight: FontWeight.w700)),
                    onChanged: (v) {
                      setState(() => _boldFont = v);
                      KeyboardSettingsHelper.setBoldFont(v);
                    },
                  ),
                ],
              ),
            ),
          ),
          _sectionHeader('Bộ gõ VietTelex'),
          _card(
            child: Column(
              children: [
                SwitchListTile(
                  value: _defaultVi,
                  secondary: const Icon(Icons.translate_rounded),
                  title: const Text('Mặc định Tiếng Việt (Telex)',
                      style: TextStyle(
                          fontFamily: 'VNFont', fontWeight: FontWeight.w700)),
                  subtitle: Text(
                    _defaultVi ? 'Đang bật Tiếng Việt Telex' : 'Đang bật English',
                    style: const TextStyle(fontFamily: 'VNFont', fontSize: 12),
                  ),
                  onChanged: (v) {
                    setState(() => _defaultVi = v);
                    KeyboardSettingsHelper.setDefaultVi(v);
                  },
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                SwitchListTile(
                  value: _commitByWord,
                  secondary: const Icon(Icons.speed_rounded),
                  title: const Text('Gõ theo từ (chống nhảy chữ như iPhone)',
                      style: TextStyle(
                          fontFamily: 'VNFont', fontWeight: FontWeight.w700)),
                  subtitle: Text(
                    _commitByWord
                        ? 'Ghép dấu chuẩn trên điện thoại rồi gửi nguyên từ sang PC'
                        : 'Gửi từng ký tự trực tiếp sang PC',
                    style: const TextStyle(fontFamily: 'VNFont', fontSize: 12),
                  ),
                  onChanged: (v) {
                    setState(() => _commitByWord = v);
                    KeyboardSettingsHelper.setCommitByWord(v);
                  },
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                SwitchListTile(
                  value: _autoRestoreEn,
                  secondary: const Icon(Icons.auto_fix_high_rounded),
                  title: const Text('Tự khôi phục từ Tiếng Anh',
                      style: TextStyle(
                          fontFamily: 'VNFont', fontWeight: FontWeight.w700)),
                  subtitle: const Text(
                    'Không bỏ dấu sai khi gõ từ Tiếng Anh / URL trong chế độ Telex',
                    style: TextStyle(fontFamily: 'VNFont', fontSize: 12),
                  ),
                  onChanged: (v) {
                    setState(() => _autoRestoreEn = v);
                    KeyboardSettingsHelper.setAutoRestoreEnglish(v);
                  },
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                SwitchListTile(
                  value: _autoShortcut,
                  secondary: const Icon(Icons.bolt_rounded),
                  title: const Text('Tự thay từ gõ tắt khi bấm Space',
                      style: TextStyle(
                          fontFamily: 'VNFont', fontWeight: FontWeight.w700)),
                  onChanged: (v) {
                    setState(() => _autoShortcut = v);
                    KeyboardSettingsHelper.setAutoReplaceShortcut(v);
                  },
                ),
              ],
            ),
          ),
          _sectionHeader(
            'Từ gõ tắt / Gõ nhanh',
            trailing: TextButton.icon(
              onPressed: () => _showShortcutDialog(),
              icon: const Icon(Icons.add_circle_outline, size: 18),
              label: const Text('Thêm từ',
                  style: TextStyle(
                      fontFamily: 'VNFont', fontWeight: FontWeight.w700)),
            ),
          ),
          _card(
            child: entries.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(16),
                    child: Center(
                      child: Text(
                        'Chưa có từ gõ tắt. Bấm "+ Thêm từ" để tạo.',
                        style: TextStyle(
                            fontFamily: 'VNFont',
                            color: Colors.grey.shade600,
                            fontSize: 13),
                      ),
                    ),
                  )
                : Column(
                    children: [
                      for (int i = 0; i < entries.length; i++) ...[
                        if (i > 0)
                          const Divider(height: 1, indent: 16, endIndent: 16),
                        ListTile(
                          title: Text(
                            entries[i].key,
                            style: const TextStyle(
                              fontFamily: 'VNFont',
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF0A84FF),
                            ),
                          ),
                          subtitle: Text(entries[i].value,
                              style: const TextStyle(fontFamily: 'VNFont')),
                          onTap: () => _showShortcutDialog(
                            initialKey: entries[i].key,
                            initialValue: entries[i].value,
                          ),
                          trailing: IconButton(
                            icon: const Icon(Icons.delete_outline,
                                color: Colors.redAccent),
                            onPressed: () {
                              setState(
                                  () => _shortcuts.remove(entries[i].key));
                              KeyboardSettingsHelper.saveShortcuts(_shortcuts);
                            },
                          ),
                        ),
                      ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
