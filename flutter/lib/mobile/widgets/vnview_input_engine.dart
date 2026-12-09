/// Vietnamese Telex engine + syllable validator (ported from ptrinh/viettelex)
/// and English word suggester for VNview.

class TelexDiff {
  final int backspaces;
  final String insert;

  const TelexDiff(this.backspaces, this.insert);

  bool get isEmpty => backspaces == 0 && insert.isEmpty;
}

class SyllableValidator {
  static const Set<String> _onsets = {
    '', 'b', 'c', 'ch', 'd', 'đ', 'g', 'gh', 'gi', 'h', 'k', 'kh', 'l',
    'm', 'n', 'ng', 'ngh', 'nh', 'p', 'ph', 'qu', 'r', 's', 't', 'th',
    'tr', 'v', 'x', 'z', 'dz', 'kr',
  };

  static const Set<String> _rimes = {
    'a', 'ac', 'ach', 'ai', 'am', 'an', 'ang', 'anh', 'ao', 'ap', 'at', 'au', 'ay', 'ak',
    'ă', 'ăc', 'ăm', 'ăn', 'ăng', 'ăp', 'ăt', 'ăk',
    'â', 'âc', 'âm', 'ân', 'âng', 'âp', 'ât', 'âu', 'ây',
    'e', 'ec', 'em', 'en', 'eng', 'eo', 'ep', 'et',
    'ê', 'êch', 'êm', 'ên', 'êng', 'ênh', 'êp', 'êt', 'êu',
    'i', 'ich', 'im', 'in', 'inh', 'ip', 'it', 'iu', 'ia', 'ik',
    'iê', 'iêc', 'iêm', 'iên', 'iêng', 'iêp', 'iêt', 'iêu', 'ie',
    'o', 'oc', 'oi', 'om', 'on', 'ong', 'op', 'ot',
    'oa', 'oac', 'oach', 'oai', 'oam', 'oan', 'oang', 'oanh', 'oao', 'oap', 'oat', 'oay',
    'oă', 'oăc', 'oăm', 'oăn', 'oăng', 'oăt',
    'oe', 'oem', 'oen', 'oeo', 'oet',
    'oo', 'oong', 'ooc',
    'ô', 'ôc', 'ôi', 'ôm', 'ôn', 'ông', 'ôp', 'ôt',
    'ơ', 'ơi', 'ơm', 'ơn', 'ơp', 'ơt',
    'u', 'uc', 'ui', 'um', 'un', 'ung', 'up', 'ut', 'ua',
    'uâ', 'uân', 'uâng', 'uât', 'uây',
    'uê', 'uêch', 'uên', 'uênh',
    'uô', 'uôc', 'uôi', 'uôm', 'uôn', 'uông', 'uôt', 'uơ',
    'uy', 'uya', 'uych', 'uyn', 'uynh', 'uyt', 'uyu', 'uyên', 'uyêt',
    'ư', 'ưa', 'ưc', 'ưi', 'ưm', 'ưn', 'ưng', 'ưt', 'ưu', 'ưk',
    'ươ', 'ươi', 'ươm', 'ươn', 'ương', 'ươp', 'ươt', 'ươu', 'ươc',
    'y', 'yê', 'yêm', 'yên', 'yêng', 'yêt', 'yêu',
  };

  static final Set<String> _foldedOnsets =
      _onsets.map(_foldStr).toSet();

  static final Set<String> _foldedRimes =
      _rimes.map(_foldStr).toSet();

  static final Set<String> _foldedRimePrefixes = () {
    final s = <String>{''};
    for (final r in _foldedRimes) {
      for (int i = 1; i <= r.length; i++) {
        s.add(r.substring(0, i));
      }
    }
    return s;
  }();

  static String _foldStr(String s) {
    final sb = StringBuffer();
    for (int i = 0; i < s.length; i++) {
      final c = s[i];
      if (c == 'ă' || c == 'â') {
        sb.write('a');
      } else if (c == 'ê') {
        sb.write('e');
      } else if (c == 'ô' || c == 'ơ') {
        sb.write('o');
      } else if (c == 'ư') {
        sb.write('u');
      } else if (c == 'đ') {
        sb.write('d');
      } else {
        sb.write(c);
      }
    }
    return sb.toString();
  }

  static bool _isStopCoda(String rime) {
    return rime.endsWith('p') ||
        rime.endsWith('t') ||
        rime.endsWith('c') ||
        rime.endsWith('ch') ||
        rime.endsWith('k');
  }

  /// Checks if [word] (already stripped of tone, keeping â/ă/ê/ô/ơ/ư/đ)
  /// with [tone] (0=none, 1=sắc, 2=huyền, 3=hỏi, 4=ngã, 5=nặng) is a valid Vietnamese syllable.
  static bool isValidSyllable(String tonelessLower, int tone) {
    if (tonelessLower.isEmpty) return false;
    // Try longest matching onset first (e.g. 'ngh', 'qu', 'gi', 'ch', 'tr', ...)
    for (int split = tonelessLower.length < 3 ? tonelessLower.length : 3;
        split >= 0;
        split--) {
      final onset = tonelessLower.substring(0, split);
      if (!_onsets.contains(onset)) continue;
      final rime = tonelessLower.substring(split);
      if (rime.isEmpty) continue;
      if (!_rimes.contains(rime)) continue;
      if (tone != 0 && _isStopCoda(rime)) {
        // Stop codas only allow sắc (1) or nặng (5)
        if (tone != 1 && tone != 5) return false;
      }
      return true;
    }
    return false;
  }

  /// Checks if the folded (diacritic-stripped) partial word can still become a valid Vietnamese syllable.
  static bool isValidPrefix(String foldedLower) {
    if (foldedLower.isEmpty) return true;
    for (int split = foldedLower.length < 3 ? foldedLower.length : 3;
        split >= 0;
        split--) {
      final onset = foldedLower.substring(0, split);
      if (!_foldedOnsets.contains(onset)) continue;
      final rimePrefix = foldedLower.substring(split);
      if (_foldedRimePrefixes.contains(rimePrefix)) {
        return true;
      }
    }
    return false;
  }
}

class VietTelexSession {
  static const Map<String, List<String>> _vowels = {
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

  static final Map<String, (String base, int tone)> _rev = () {
    final m = <String, (String, int)>{};
    for (final e in _vowels.entries) {
      for (int t = 0; t < e.value.length; t++) {
        m[e.value[t]] = (e.key, t);
        m[e.value[t].toUpperCase()] = (e.key, t);
      }
    }
    return m;
  }();

  static const Map<String, int> _toneKeys = {
    's': 1,
    'f': 2,
    'r': 3,
    'x': 4,
    'j': 5,
    'z': 0,
  };

  String _raw = '';
  String _screen = '';
  bool _frozen = false;
  bool _cancelled = false;
  int _activeTone = 0;

  String get currentText => _screen;
  bool get isEmpty => _raw.isEmpty;

  void reset() {
    _raw = '';
    _screen = '';
    _frozen = false;
    _cancelled = false;
    _activeTone = 0;
  }

  static bool _isUpper(String ch) =>
      ch == ch.toUpperCase() && ch != ch.toLowerCase();

  static String _withTone(String ch, int tone) {
    final info = _rev[ch];
    if (info == null) return ch;
    final out = _vowels[info.$1]![tone];
    return _isUpper(ch) ? out.toUpperCase() : out;
  }

  static String _withBase(String ch, String newBase) {
    final info = _rev[ch];
    final tone = info?.$2 ?? 0;
    final out = _vowels[newBase]![tone];
    return _isUpper(ch) ? out.toUpperCase() : out;
  }

  static int _toneTargetIndex(List<String> chars) {
    final idx = <int>[];
    for (int i = 0; i < chars.length; i++) {
      if (!_rev.containsKey(chars[i])) continue;
      final lower = chars[i].toLowerCase();
      if (lower == 'u' &&
          i > 0 &&
          chars[i - 1].toLowerCase() == 'q' &&
          i + 1 < chars.length &&
          _rev.containsKey(chars[i + 1])) {
        continue;
      }
      if (lower == 'i' &&
          i > 0 &&
          chars[i - 1].toLowerCase() == 'g' &&
          i + 1 < chars.length &&
          _rev.containsKey(chars[i + 1])) {
        continue;
      }
      idx.add(i);
    }
    if (idx.isEmpty) return -1;
    if (idx.length == 1) return idx.first;
    for (final i in idx) {
      final b = _rev[chars[i]]!.$1;
      if (b == 'ê' || b == 'ô' || b == 'ơ' || b == 'ă' || b == 'â' || b == 'ư') {
        if (b == 'ư' && i + 1 < chars.length) {
          final next = _rev[chars[i + 1]];
          if (next != null && next.$1 == 'ơ') return i + 1;
        }
        return i;
      }
    }
    if (idx.length >= 3) return idx[1];
    final first = idx[0];
    final second = idx[1];
    if (second < chars.length - 1) return second;
    final b1 = _rev[chars[first]]!.$1;
    final b2 = _rev[chars[second]]!.$1;
    if ((b1 == 'o' && (b2 == 'a' || b2 == 'e')) || (b1 == 'u' && b2 == 'y')) {
      return second;
    }
    return first;
  }

  (String text, bool frozen, bool cancelled, int tone) _replayRaw(String raw) {
    if (raw.isEmpty) return ('', false, false, 0);
    final chars = <String>[];
    bool frozen = false;
    bool cancelled = false;
    int activeTone = 0;

    for (int k = 0; k < raw.length; k++) {
      final key = raw[k];
      final lk = key.toLowerCase();
      if (frozen || !RegExp(r'^[a-z]$').hasMatch(lk) || chars.isEmpty) {
        chars.add(key);
        if (!frozen && !SyllableValidator.isValidPrefix(stripDiacritics(chars.join()))) {
          frozen = true;
          return (raw, true, cancelled, 0);
        }
        continue;
      }

      bool transformed = false;

      // 1. dd -> đ
      if (lk == 'd') {
        final last = chars.last;
        if (last == 'd' || last == 'D') {
          chars[chars.length - 1] = last == 'D' ? 'Đ' : 'đ';
          transformed = true;
        } else if (last == 'đ' || last == 'Đ') {
          chars[chars.length - 1] = last == 'Đ' ? 'D' : 'd';
          chars.add(key);
          cancelled = true;
          transformed = true;
        }
      }

      // 2. aa -> â, ee -> ê, oo -> ô
      if (!transformed && (lk == 'a' || lk == 'e' || lk == 'o')) {
        final target = lk == 'a' ? 'â' : (lk == 'e' ? 'ê' : 'ô');
        for (int i = chars.length - 1; i >= 0; i--) {
          final info = _rev[chars[i]];
          if (info == null) continue;
          if (info.$1 == lk) {
            chars[i] = _withBase(chars[i], target);
            transformed = true;
            break;
          }
          if (info.$1 == target) {
            chars[i] = _withBase(chars[i], lk);
            chars.add(key);
            cancelled = true;
            transformed = true;
            break;
          }
        }
      }

      // 3. w -> ă / ơ / ư / ươ
      if (!transformed && lk == 'w') {
        for (int i = chars.length - 1; i >= 1; i--) {
          final cur = _rev[chars[i]];
          final prev = _rev[chars[i - 1]];
          if (prev != null && cur != null && prev.$1 == 'u' && cur.$1 == 'o') {
            chars[i - 1] = _withBase(chars[i - 1], 'ư');
            chars[i] = _withBase(chars[i], 'ơ');
            transformed = true;
            break;
          }
        }
        if (!transformed) {
          for (int i = chars.length - 1; i >= 0; i--) {
            final info = _rev[chars[i]];
            if (info == null) continue;
            if (info.$1 == 'a') {
              chars[i] = _withBase(chars[i], 'ă');
              transformed = true;
              break;
            }
            if (info.$1 == 'o') {
              chars[i] = _withBase(chars[i], 'ơ');
              transformed = true;
              break;
            }
            if (info.$1 == 'u') {
              chars[i] = _withBase(chars[i], 'ư');
              transformed = true;
              break;
            }
            if (info.$1 == 'ă' || info.$1 == 'ơ' || info.$1 == 'ư') {
              final plain = info.$1 == 'ă' ? 'a' : (info.$1 == 'ơ' ? 'o' : 'u');
              chars[i] = _withBase(chars[i], plain);
              chars.add(key);
              cancelled = true;
              transformed = true;
              break;
            }
          }
        }
        if (!transformed) {
          chars.add(key == 'W' ? 'Ư' : 'ư');
          transformed = true;
        }
      }

      // 4. Tone marks s/f/r/x/j/z
      if (!transformed) {
        final tone = _toneKeys[lk];
        if (tone != null) {
          final targetIdx = _toneTargetIndex(chars);
          if (targetIdx != -1) {
            final curTone = _rev[chars[targetIdx]]!.$2;
            if (tone == 0) {
              if (curTone != 0) {
                chars[targetIdx] = _withTone(chars[targetIdx], 0);
                activeTone = 0;
                cancelled = true;
                transformed = true;
              }
            } else if (curTone == tone) {
              chars[targetIdx] = _withTone(chars[targetIdx], 0);
              chars.add(key);
              activeTone = 0;
              cancelled = true;
              transformed = true;
            } else {
              for (int i = 0; i < chars.length; i++) {
                if (_rev.containsKey(chars[i])) {
                  chars[i] = _withTone(chars[i], 0);
                }
              }
              chars[targetIdx] = _withTone(chars[targetIdx], tone);
              activeTone = tone;
              transformed = true;
            }
          }
        }
      }

      if (!transformed) {
        chars.add(key);
        // Re-seat active tone if a new vowel joined the syllable (e.g. 'to' + 'a' or 'tie' + 'n')
        if (activeTone != 0) {
          final idx = _toneTargetIndex(chars);
          if (idx != -1) {
            for (int i = 0; i < chars.length; i++) {
              if (_rev.containsKey(chars[i])) {
                chars[i] = _withTone(chars[i], 0);
              }
            }
            chars[idx] = _withTone(chars[idx], activeTone);
          }
        }
      }

      if (!cancelled &&
          !SyllableValidator.isValidPrefix(stripDiacritics(chars.join()))) {
        return (raw, true, false, 0);
      }
    }

    return (chars.join(), frozen, cancelled, activeTone);
  }

  static TelexDiff _diff(String oldText, String newText) {
    int common = 0;
    final minLen = oldText.length < newText.length ? oldText.length : newText.length;
    while (common < minLen && oldText[common] == newText[common]) {
      common++;
    }
    return TelexDiff(oldText.length - common, newText.substring(common));
  }

  static String _tonelessLower(String s) {
    final sb = StringBuffer();
    for (int i = 0; i < s.length; i++) {
      final info = _rev[s[i]];
      if (info != null) {
        sb.write(info.$1);
      } else {
        sb.write(s[i].toLowerCase());
      }
    }
    return sb.toString();
  }

  /// Feeds one key in Vietnamese Telex mode and returns minimal screen diff.
  TelexDiff feed(String key) {
    _raw += key;
    final (nextText, frozen, cancelled, tone) = _replayRaw(_raw);
    _frozen = frozen;
    _cancelled = cancelled;
    _activeTone = tone;
    final d = _diff(_screen, nextText);
    _screen = nextText;
    return d;
  }

  /// Feeds one key in raw English mode (zero Telex, zero backspaces).
  TelexDiff feedRaw(String key) {
    _raw += key;
    _screen += key;
    return TelexDiff(0, key);
  }

  /// Handles Backspace inside current composing word.
  TelexDiff backspace() {
    if (_raw.isEmpty) return const TelexDiff(1, '');
    _raw = _raw.substring(0, _raw.length - 1);
    final (nextText, frozen, cancelled, tone) = _replayRaw(_raw);
    _frozen = frozen;
    _cancelled = cancelled;
    _activeTone = tone;
    final d = _diff(_screen, nextText);
    _screen = nextText;
    return d;
  }

  /// Commits word at boundary (Space/Enter/punctuation); auto-restores invalid Vietnamese syllables to raw ASCII.
  TelexDiff commitBoundary({required bool isVi}) {
    if (_raw.isEmpty) return const TelexDiff(0, '');
    TelexDiff d = const TelexDiff(0, '');
    if (isVi && !_frozen && !_cancelled && _screen != _raw) {
      final toneless = _tonelessLower(_screen);
      if (!SyllableValidator.isValidSyllable(toneless, _activeTone)) {
        d = _diff(_screen, _raw);
      }
    }
    reset();
    return d;
  }

  static String stripDiacritics(String input) {
    final sb = StringBuffer();
    for (int i = 0; i < input.length; i++) {
      final ch = input[i];
      if (ch == 'đ' || ch == 'Đ') {
        sb.write('d');
        continue;
      }
      final info = _rev[ch];
      if (info != null) {
        final b = info.$1;
        if (b == 'ă' || b == 'â') {
          sb.write('a');
        } else if (b == 'ê') {
          sb.write('e');
        } else if (b == 'ô' || b == 'ơ') {
          sb.write('o');
        } else if (b == 'ư') {
          sb.write('u');
        } else {
          sb.write(b);
        }
      } else {
        sb.write(ch.toLowerCase());
      }
    }
    return sb.toString();
  }
}

class EnglishSuggester {
  static const List<String> _enWords = [
    'about', 'after', 'all', 'also', 'and', 'another', 'any', 'are', 'as', 'ask', 'at', 'back', 'be', 'because',
    'been', 'before', 'best', 'better', 'between', 'big', 'but', 'by', 'call', 'can', 'change', 'chat', 'check',
    'close', 'code', 'come', 'connect', 'control', 'copy', 'could', 'data', 'day', 'delete', 'desktop', 'did',
    'do', 'done', 'down', 'each', 'edit', 'email', 'end', 'english', 'enter', 'error', 'even', 'every', 'file',
    'find', 'first', 'fix', 'for', 'from', 'full', 'get', 'give', 'go', 'good', 'great', 'had', 'have', 'he',
    'hello', 'help', 'her', 'here', 'hi', 'hide', 'high', 'him', 'his', 'home', 'host', 'how', 'if', 'in',
    'input', 'install', 'into', 'is', 'it', 'its', 'just', 'keep', 'key', 'keyboard', 'know', 'last', 'left',
    'let', 'like', 'line', 'link', 'list', 'live', 'load', 'local', 'log', 'login', 'long', 'look', 'made',
    'make', 'many', 'may', 'me', 'menu', 'message', 'might', 'more', 'most', 'mouse', 'move', 'much', 'must',
    'my', 'name', 'need', 'network', 'never', 'new', 'next', 'nice', 'no', 'not', 'now', 'number', 'of', 'off',
    'ok', 'okay', 'on', 'one', 'only', 'open', 'option', 'or', 'other', 'our', 'out', 'over', 'page', 'pass',
    'password', 'paste', 'people', 'phone', 'place', 'play', 'please', 'point', 'port', 'post', 'power',
    'press', 'print', 'problem', 'put', 'quick', 'read', 'ready', 'really', 'remote', 'reply', 'reset', 'right',
    'run', 'same', 'save', 'say', 'screen', 'search', 'see', 'select', 'send', 'server', 'session', 'set',
    'settings', 'share', 'she', 'should', 'show', 'side', 'sign', 'since', 'so', 'some', 'soon', 'sorry',
    'start', 'state', 'status', 'still', 'stop', 'support', 'sure', 'switch', 'system', 'tab', 'take', 'talk',
    'test', 'text', 'than', 'thank', 'thanks', 'that', 'the', 'their', 'them', 'then', 'there', 'these', 'they',
    'thing', 'think', 'this', 'those', 'though', 'time', 'to', 'today', 'too', 'tool', 'top', 'touch', 'true',
    'try', 'turn', 'two', 'type', 'up', 'update', 'upload', 'use', 'user', 'very', 'video', 'view', 'wait',
    'want', 'was', 'way', 'we', 'web', 'well', 'were', 'what', 'when', 'where', 'which', 'while', 'who', 'why',
    'will', 'win', 'window', 'windows', 'with', 'word', 'work', 'world', 'would', 'write', 'year', 'yes', 'you',
    'your',
  ];

  static List<String> suggest(
    String typed, {
    Map<String, int> wordFreq = const {},
    int limit = 8,
  }) {
    final trimmed = typed.trim();
    final results = <String>[];
    final seen = <String>{};

    void add(String w) {
      if (results.length >= limit) return;
      if (seen.add(w.toLowerCase())) results.add(w);
    }

    if (trimmed.isEmpty) {
      for (final w in const ['hello', 'ok', 'thanks', 'yes', 'no', 'please']) {
        add(w);
      }
      return results;
    }

    final lower = trimmed.toLowerCase();
    add(trimmed);

    if (wordFreq.isNotEmpty) {
      final matches = wordFreq.entries
          .where((e) => e.key.toLowerCase().startsWith(lower))
          .toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      for (final e in matches) {
        add(e.key);
      }
    }

    for (final w in _enWords) {
      if (results.length >= limit) break;
      if (w.startsWith(lower)) add(w);
    }

    return results;
  }
}
