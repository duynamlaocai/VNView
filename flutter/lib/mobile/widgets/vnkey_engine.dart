class VNKeyDiff {
  final int backspaces;
  final String insert;
  const VNKeyDiff(this.backspaces, this.insert);
  bool get isEmpty => backspaces == 0 && insert.isEmpty;
}

/// Pure-Dart Vietnamese Telex engine built specifically for VNview.
class VNKeyEngine {
  String _raw = '';
  String _rendered = '';

  String get currentText => _rendered;
  String get rawText => _raw;
  bool get isEmpty => _rendered.isEmpty;

  void reset() {
    _raw = '';
    _rendered = '';
  }

  static VNKeyDiff _diff(String prev, String next) {
    if (prev == next) return const VNKeyDiff(0, '');
    final p = prev.runes.toList();
    final n = next.runes.toList();
    int prefix = 0;
    while (prefix < p.length && prefix < n.length && p[prefix] == n[prefix]) {
      prefix++;
    }
    return VNKeyDiff(
      p.length - prefix,
      String.fromCharCodes(n.sublist(prefix)),
    );
  }

  /// Feeds a single ASCII letter [ch] and returns the diff to apply on PC.
  VNKeyDiff feedDiff(String ch) {
    final prev = _rendered;
    feed(ch);
    return _diff(prev, _rendered);
  }

  /// Removes the last character and returns the diff (at least 1 backspace if empty).
  VNKeyDiff backspaceDiff() {
    if (_rendered.isEmpty) return const VNKeyDiff(1, '');
    final prev = _rendered;
    backspace();
    return _diff(prev, _rendered);
  }

  /// Finalizes at word boundary and returns any auto-restore diff.
  VNKeyDiff commitDiff({bool autoRestoreEnglish = true}) {
    if (_rendered.isEmpty) return const VNKeyDiff(0, '');
    final prev = _rendered;
    final next = commit(autoRestoreEnglish: autoRestoreEnglish);
    return _diff(prev, next);
  }

  /// Feeds a single ASCII letter [ch] and returns the updated composing text.
  String feed(String ch) {
    if (ch.isEmpty) return _rendered;
    _raw += ch;
    _rendered = _transformWord(_raw);
    return _rendered;
  }

  /// Removes the last rendered character and updates [_raw] to match.
  String backspace() {
    if (_rendered.isEmpty) return '';
    final chars = _rendered.runes.toList();
    chars.removeLast();
    _rendered = String.fromCharCodes(chars);
    if (_rendered.isEmpty) {
      _raw = '';
    } else if (_raw.length > _rendered.length) {
      // Keep raw aligned when user deletes after Telex transforms.
      _raw = _stripToPlain(_rendered);
    } else if (_raw.isNotEmpty) {
      _raw = _raw.substring(0, _raw.length - 1);
    }
    return _rendered;
  }

  /// Finalizes the current composing word (auto-restoring non-Vietnamese
  /// English words if [autoRestoreEnglish] is true) and resets the session.
  String commit({bool autoRestoreEnglish = true}) {
    if (_rendered.isEmpty) return '';
    var result = _rendered;
    if (autoRestoreEnglish && _raw != _rendered && !_isValidVietnamese(result)) {
      result = _raw;
    }
    reset();
    return result;
  }

  // ---- Core Telex transformation ----

  static const _vowels = 'aeiouy';
  static const _toneKeys = {'s': 1, 'f': 2, 'r': 3, 'x': 4, 'j': 5};

  static const Map<String, List<String>> _vowelTable = {
    'a': ['a', 'á', 'à', 'ả', 'ã', 'ạ'],
    'ă': ['ă', 'ắ', 'ằ', 'ẳ', 'ẵ', 'ặ'],
    'â': ['â', 'ấ', 'ầ', 'ẩ', 'ẫ', 'ậ'],
    'e': ['e', 'é', 'è', 'ẻ', 'ẽ', 'ẹ'],
    'ê': ['ê', 'ế', 'ề', 'ể', 'ễ', 'ệ'],
    'i': ['i', 'í', 'ì', 'ỉ', 'ĩ', 'ị'],
    'o': ['o', 'ó', 'ò', 'ỏ', 'õ', 'ọ'],
    'ô': ['ô', 'ố', 'ồ', 'ổ', 'ỗ', 'ộ'],
    'ơ': ['ơ', 'ớ', 'ờ', 'ở', 'ỡ', 'ợ'],
    'u': ['u', 'ú', 'ù', 'ủ', 'ũ', 'ụ'],
    'ư': ['ư', 'ứ', 'ừ', 'ử', 'ữ', 'ự'],
    'y': ['y', 'ý', 'ỳ', 'ỷ', 'ỹ', 'ỵ'],
  };

  static final Map<String, _VowelMeta> _reverseVowel = _buildReverseVowel();

  static Map<String, _VowelMeta> _buildReverseVowel() {
    final map = <String, _VowelMeta>{};
    _vowelTable.forEach((base, forms) {
      for (int t = 0; t < forms.length; t++) {
        map[forms[t]] = _VowelMeta(base, t, false);
        map[forms[t].toUpperCase()] = _VowelMeta(base, t, true);
      }
    });
    return map;
  }

  static String _applyCase(String ch, bool upper) =>
      upper ? ch.toUpperCase() : ch.toLowerCase();

  static String _stripToPlain(String s) {
    final buf = StringBuffer();
    for (final r in s.runes) {
      final ch = String.fromCharCode(r);
      if (ch == 'đ') {
        buf.write('dd');
      } else if (ch == 'Đ') {
        buf.write('Dd');
      } else {
        final meta = _reverseVowel[ch];
        if (meta == null) {
          buf.write(ch);
        } else {
          switch (meta.base) {
            case 'ă':
              buf.write(_applyCase('a', meta.upper));
              buf.write('w');
              break;
            case 'â':
              buf.write(_applyCase('a', meta.upper));
              buf.write('a');
              break;
            case 'ê':
              buf.write(_applyCase('e', meta.upper));
              buf.write('e');
              break;
            case 'ô':
              buf.write(_applyCase('o', meta.upper));
              buf.write('o');
              break;
            case 'ơ':
              buf.write(_applyCase('o', meta.upper));
              buf.write('w');
              break;
            case 'ư':
              buf.write(_applyCase('u', meta.upper));
              buf.write('w');
              break;
            default:
              buf.write(_applyCase(meta.base, meta.upper));
          }
          if (meta.tone > 0) {
            const keys = ['', 's', 'f', 'r', 'x', 'j'];
            buf.write(keys[meta.tone]);
          }
        }
      }
    }
    return buf.toString();
  }

  static String _transformWord(String raw) {
    final chars = <_CharCell>[];
    int tone = 0;
    bool toneUndone = false;

    for (int i = 0; i < raw.length; i++) {
      final ch = raw[i];
      final lower = ch.toLowerCase();
      final upper = ch != lower;

      // 1. dd -> đ (and ddd -> dd undo)
      if (lower == 'd' && chars.isNotEmpty) {
        final dIdx = _findLastBase(chars, 'd');
        if (dIdx >= 0 && _onlyConsonantsBetween(chars, dIdx + 1)) {
          if (chars[dIdx].base == 'd') {
            chars[dIdx].base = 'đ';
            continue;
          } else if (chars[dIdx].base == 'đ') {
            chars[dIdx].base = 'd';
            chars.add(_CharCell('d', upper));
            continue;
          }
        }
      }

      // 2. Vowel circumflex: aa -> â, ee -> ê, oo -> ô (and triple undo)
      if (lower == 'a' || lower == 'e' || lower == 'o') {
        final target = lower == 'a' ? 'â' : (lower == 'e' ? 'ê' : 'ô');
        final idx = _findLastVowel(chars, lower, target);
        if (idx >= 0) {
          if (chars[idx].base == lower) {
            chars[idx].base = target;
            continue;
          } else if (chars[idx].base == target) {
            chars[idx].base = lower;
            chars.add(_CharCell(lower, upper));
            continue;
          }
        }
      }

      // 3. Horn/breve: w -> ư / ơ / ă / uo->ươ
      if (lower == 'w') {
        // Check uo -> ươ first
        final uoIdx = _findUO(chars);
        if (uoIdx >= 0) {
          chars[uoIdx].base = 'ư';
          chars[uoIdx + 1].base = 'ơ';
          continue;
        }
        // Check single vowel a->ă, o->ơ, u->ư (or undo)
        final wIdx = _findLastWTarget(chars);
        if (wIdx >= 0) {
          final b = chars[wIdx].base;
          if (b == 'a') {
            chars[wIdx].base = 'ă';
            continue;
          } else if (b == 'o') {
            chars[wIdx].base = 'ơ';
            continue;
          } else if (b == 'u') {
            chars[wIdx].base = 'ư';
            continue;
          } else if (b == 'ă' || b == 'ơ' || b == 'ư') {
            chars[wIdx].base = b == 'ă' ? 'a' : (b == 'ơ' ? 'o' : 'u');
            // Also restore u in ươ -> uo
            if (b == 'ơ' && wIdx > 0 && chars[wIdx - 1].base == 'ư') {
              chars[wIdx - 1].base = 'u';
            }
            chars.add(_CharCell('w', upper));
            continue;
          }
        }
        // Standalone w -> ư (if no vowels yet or after onset)
        if (_vowelIndices(chars).isEmpty) {
          chars.add(_CharCell('ư', upper));
          continue;
        }
      }

      // 4. Tone marks: s, f, r, x, j, z
      if (_toneKeys.containsKey(lower) && _vowelIndices(chars).isNotEmpty && !toneUndone) {
        final nextTone = _toneKeys[lower]!;
        if (tone == nextTone) {
          tone = 0;
          toneUndone = true;
          chars.add(_CharCell(lower, upper));
        } else {
          tone = nextTone;
        }
        continue;
      }
      if (lower == 'z' && tone != 0) {
        tone = 0;
        continue;
      }

      // 5. Normal letter
      chars.add(_CharCell(lower, upper));
    }

    // Place tone on the right vowel
    final toneIdx = _pickToneIndex(chars);
    final out = StringBuffer();
    for (int i = 0; i < chars.length; i++) {
      final cell = chars[i];
      final forms = _vowelTable[cell.base];
      if (forms != null) {
        final t = (i == toneIdx) ? tone : 0;
        out.write(_applyCase(forms[t], cell.upper));
      } else {
        out.write(_applyCase(cell.base, cell.upper));
      }
    }
    return out.toString();
  }

  static int _findLastBase(List<_CharCell> chars, String plain) {
    for (int i = chars.length - 1; i >= 0; i--) {
      if (chars[i].base == plain || chars[i].base == 'đ') return i;
    }
    return -1;
  }

  static bool _onlyConsonantsBetween(List<_CharCell> chars, int start) {
    for (int i = start; i < chars.length; i++) {
      if (_isVowelBase(chars[i].base)) return false;
    }
    return true;
  }

  static int _findLastVowel(List<_CharCell> chars, String plain, String shaped) {
    for (int i = chars.length - 1; i >= 0; i--) {
      if (chars[i].base == plain || chars[i].base == shaped) {
        // Don't double-shape across a different consonant if already a vowel cluster
        return i;
      }
    }
    return -1;
  }

  static int _findUO(List<_CharCell> chars) {
    for (int i = chars.length - 2; i >= 0; i--) {
      if (chars[i].base == 'u' && chars[i + 1].base == 'o') return i;
    }
    return -1;
  }

  static int _findLastWTarget(List<_CharCell> chars) {
    for (int i = chars.length - 1; i >= 0; i--) {
      final b = chars[i].base;
      if (b == 'a' || b == 'o' || b == 'u' || b == 'ă' || b == 'ơ' || b == 'ư') {
        return i;
      }
    }
    return -1;
  }

  static bool _isVowelBase(String b) => _vowelTable.containsKey(b);

  static List<int> _vowelIndices(List<_CharCell> chars) {
    final res = <int>[];
    for (int i = 0; i < chars.length; i++) {
      if (_isVowelBase(chars[i].base)) res.add(i);
    }
    return res;
  }

  static int _pickToneIndex(List<_CharCell> chars) {
    var vIdx = _vowelIndices(chars);
    if (vIdx.isEmpty) return -1;

    // Handle 'qu' and 'gi' onset glides when followed by another vowel
    if (vIdx.length >= 2) {
      final first = vIdx.first;
      if (first > 0 && chars[first - 1].base == 'q' && chars[first].base == 'u') {
        vIdx = vIdx.sublist(1);
      } else if (first > 0 &&
          chars[first - 1].base == 'g' &&
          chars[first].base == 'i') {
        vIdx = vIdx.sublist(1);
      }
    }

    if (vIdx.length == 1) return vIdx[0];

    // Priority 1: ê or ơ
    for (final i in vIdx) {
      if (chars[i].base == 'ê' || chars[i].base == 'ơ') return i;
    }
    // Priority 2: â, ă, ô, ư
    for (final i in vIdx) {
      final b = chars[i].base;
      if (b == 'â' || b == 'ă' || b == 'ô' || b == 'ư') return i;
    }

    if (vIdx.length >= 3) {
      return vIdx[1];
    }

    // 2 vowels: check if there is a final consonant after vIdx.last
    final hasFinalConsonant = vIdx.last < chars.length - 1;
    if (hasFinalConsonant) {
      return vIdx[1];
    }
    // Modern orthography for oa, oe, uy without final consonant -> 2nd vowel
    final pair = '${chars[vIdx[0]].base}${chars[vIdx[1]].base}';
    if (pair == 'oa' || pair == 'oe' || pair == 'uy') {
      return vIdx[1];
    }
    return vIdx[0];
  }

  static bool _isValidVietnamese(String word) {
    if (word.isEmpty) return false;
    final lower = word.toLowerCase();
    // Extract plain bases & check onset/nucleus/coda
    final bases = <String>[];
    for (final r in lower.runes) {
      final ch = String.fromCharCode(r);
      final meta = _reverseVowel[ch];
      bases.add(meta != null ? meta.base : ch);
    }

    int firstVowel = -1;
    int lastVowel = -1;
    for (int i = 0; i < bases.length; i++) {
      if (_isVowelBase(bases[i])) {
        if (firstVowel < 0) firstVowel = i;
        lastVowel = i;
      }
    }
    if (firstVowel < 0) return false;

    // Ensure vowels are contiguous
    for (int i = firstVowel; i <= lastVowel; i++) {
      if (!_isVowelBase(bases[i])) return false;
    }

    final onset = bases.sublist(0, firstVowel).join();
    final coda = bases.sublist(lastVowel + 1).join();

    const validOnsets = {
      '', 'b', 'c', 'ch', 'd', 'đ', 'g', 'gh', 'gi', 'h', 'k', 'kh',
      'l', 'm', 'n', 'ng', 'ngh', 'nh', 'p', 'ph', 'q', 'r', 's', 't',
      'th', 'tr', 'v', 'x',
    };
    const validCodas = {'', 'c', 'ch', 'm', 'n', 'ng', 'nh', 'p', 't'};

    if (!validOnsets.contains(onset)) return false;
    if (!validCodas.contains(coda)) return false;
    if (onset == 'q' && bases[firstVowel] != 'u') return false;
    if (bases.length > 1 && !_vowels.contains(bases[firstVowel]) && !_isVowelBase(bases[firstVowel])) {
      return false;
    }
    return true;
  }
}

class _CharCell {
  String base;
  final bool upper;
  _CharCell(this.base, this.upper);
}

class _VowelMeta {
  final String base;
  final int tone;
  final bool upper;
  const _VowelMeta(this.base, this.tone, this.upper);
}
