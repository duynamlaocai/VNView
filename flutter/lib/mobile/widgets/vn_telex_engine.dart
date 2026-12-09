/// Vietnamese Telex input processor + bilingual (Vietnamese + English) word suggester.
class VnTelexEngine {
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

  static final Map<String, (String base, int tone)> _reverseVowel = () {
    final map = <String, (String, int)>{};
    for (final entry in _vowelTable.entries) {
      for (int t = 0; t < entry.value.length; t++) {
        map[entry.value[t]] = (entry.key, t);
        map[entry.value[t].toUpperCase()] = (entry.key, t);
      }
    }
    return map;
  }();

  static const Map<String, int> _toneKeys = {
    's': 1,
    'f': 2,
    'r': 3,
    'x': 4,
    'j': 5,
    'z': 0,
  };

  static String _applyToneToChar(String ch, int tone) {
    final info = _reverseVowel[ch];
    if (info == null) return ch;
    final isUpper = ch == ch.toUpperCase() && ch != ch.toLowerCase();
    final out = _vowelTable[info.$1]![tone];
    return isUpper ? out.toUpperCase() : out;
  }

  static String _replaceBaseVowel(String ch, String newBase) {
    final info = _reverseVowel[ch];
    final tone = info?.$2 ?? 0;
    final isUpper = ch == ch.toUpperCase() && ch != ch.toLowerCase();
    final out = _vowelTable[newBase]![tone];
    return isUpper ? out.toUpperCase() : out;
  }

  static int _findToneTargetIndex(List<String> chars) {
    final vowelIndices = <int>[];
    for (int i = 0; i < chars.length; i++) {
      if (_reverseVowel.containsKey(chars[i])) {
        // Handle 'qu' and 'gi' initial clusters where u/i is part of consonant
        final lower = chars[i].toLowerCase();
        if (lower == 'u' &&
            i > 0 &&
            chars[i - 1].toLowerCase() == 'q' &&
            i + 1 < chars.length &&
            _reverseVowel.containsKey(chars[i + 1])) {
          continue;
        }
        if (lower == 'i' &&
            i > 0 &&
            chars[i - 1].toLowerCase() == 'g' &&
            i + 1 < chars.length &&
            _reverseVowel.containsKey(chars[i + 1])) {
          continue;
        }
        vowelIndices.add(i);
      }
    }
    if (vowelIndices.isEmpty) return -1;
    if (vowelIndices.length == 1) return vowelIndices.first;

    // Prefer circumflex/horn/breve vowels (â, ê, ô, ă, ơ, ư)
    for (final idx in vowelIndices) {
      final base = _reverseVowel[chars[idx]]!.$1;
      if (base == 'ê' || base == 'ô' || base == 'ơ' || base == 'ă' || base == 'â' || base == 'ư') {
        if (base == 'ư' && idx + 1 < chars.length) {
          final nextInfo = _reverseVowel[chars[idx + 1]];
          if (nextInfo != null && nextInfo.$1 == 'ơ') {
            return idx + 1;
          }
        }
        return idx;
      }
    }

    // 3 vowels -> middle vowel
    if (vowelIndices.length >= 3) {
      return vowelIndices[1];
    }

    // 2 vowels: if there is a trailing consonant after the 2nd vowel, put on 2nd;
    // otherwise put on 1st (oa, oe, uy exceptions put on 2nd)
    final first = vowelIndices[0];
    final second = vowelIndices[1];
    final hasTrailingConsonant = second < chars.length - 1;
    if (hasTrailingConsonant) return second;

    final b1 = _reverseVowel[chars[first]]!.$1;
    final b2 = _reverseVowel[chars[second]]!.$1;
    if ((b1 == 'o' && (b2 == 'a' || b2 == 'e')) || (b1 == 'u' && b2 == 'y')) {
      return second;
    }
    return first;
  }

  /// Applies a single typed character [key] to [word] using Vietnamese Telex rules.
  static String applyTelex(String word, String key) {
    if (key.length != 1) return word + key;
    final lowerKey = key.toLowerCase();
    if (!RegExp(r'^[a-z]$').hasMatch(lowerKey)) {
      return word + key;
    }
    if (word.isEmpty) return key;

    final chars = word.split('');

    // 1. 'd' -> 'đ' (dd) or undo ('đd' -> 'dd')
    if (lowerKey == 'd' && chars.isNotEmpty) {
      final last = chars.last;
      if (last == 'd' || last == 'D') {
        chars[chars.length - 1] = last == 'D' ? 'Đ' : 'đ';
        return chars.join();
      }
      if (last == 'đ' || last == 'Đ') {
        chars[chars.length - 1] = last == 'Đ' ? 'D' : 'd';
        return chars.join() + key;
      }
    }

    // 2. Vowel hat/horn/breve: a->â, e->ê, o->ô, w->ă/ơ/ư
    if (lowerKey == 'a' || lowerKey == 'e' || lowerKey == 'o') {
      final targetBase = lowerKey == 'a'
          ? 'â'
          : (lowerKey == 'e' ? 'ê' : 'ô');
      for (int i = chars.length - 1; i >= 0; i--) {
        final info = _reverseVowel[chars[i]];
        if (info == null) continue;
        if (info.$1 == lowerKey) {
          chars[i] = _replaceBaseVowel(chars[i], targetBase);
          return chars.join();
        }
        if (info.$1 == targetBase) {
          chars[i] = _replaceBaseVowel(chars[i], lowerKey);
          return chars.join() + key;
        }
      }
    }

    if (lowerKey == 'w') {
      // Check 'uo' -> 'ươ'
      for (int i = chars.length - 1; i >= 1; i--) {
        final cur = _reverseVowel[chars[i]];
        final prev = _reverseVowel[chars[i - 1]];
        if (prev != null && cur != null && prev.$1 == 'u' && cur.$1 == 'o') {
          chars[i - 1] = _replaceBaseVowel(chars[i - 1], 'ư');
          chars[i] = _replaceBaseVowel(chars[i], 'ơ');
          return chars.join();
        }
      }
      for (int i = chars.length - 1; i >= 0; i--) {
        final info = _reverseVowel[chars[i]];
        if (info == null) continue;
        if (info.$1 == 'a') {
          chars[i] = _replaceBaseVowel(chars[i], 'ă');
          return chars.join();
        }
        if (info.$1 == 'o') {
          chars[i] = _replaceBaseVowel(chars[i], 'ơ');
          return chars.join();
        }
        if (info.$1 == 'u') {
          chars[i] = _replaceBaseVowel(chars[i], 'ư');
          return chars.join();
        }
        if (info.$1 == 'ă' || info.$1 == 'ơ' || info.$1 == 'ư') {
          final plain = info.$1 == 'ă' ? 'a' : (info.$1 == 'ơ' ? 'o' : 'u');
          chars[i] = _replaceBaseVowel(chars[i], plain);
          return chars.join() + key;
        }
      }
      return word + (key == 'W' ? 'Ư' : 'ư');
    }

    // 3. Tone marks: s, f, r, x, j, z
    final tone = _toneKeys[lowerKey];
    if (tone != null) {
      final targetIdx = _findToneTargetIndex(chars);
      if (targetIdx != -1) {
        final existingTone = _reverseVowel[chars[targetIdx]]!.$2;
        if (tone == 0) {
          if (existingTone != 0) {
            chars[targetIdx] = _applyToneToChar(chars[targetIdx], 0);
            return chars.join();
          }
          return word + key;
        }
        if (existingTone == tone) {
          chars[targetIdx] = _applyToneToChar(chars[targetIdx], 0);
          return chars.join() + key;
        }
        // Clear any other tone on other vowels first
        for (int i = 0; i < chars.length; i++) {
          if (_reverseVowel.containsKey(chars[i])) {
            chars[i] = _applyToneToChar(chars[i], 0);
          }
        }
        chars[targetIdx] = _applyToneToChar(chars[targetIdx], tone);
        return chars.join();
      }
    }

    return word + key;
  }

  /// Strips Vietnamese diacritics to ASCII lowercase for dictionary matching.
  static String stripDiacritics(String input) {
    final sb = StringBuffer();
    for (int i = 0; i < input.length; i++) {
      final ch = input[i];
      if (ch == 'đ' || ch == 'Đ') {
        sb.write('d');
        continue;
      }
      final info = _reverseVowel[ch];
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

  static const List<String> _viWords = [
    'anh', 'ai', 'an', 'ăn', 'âm', 'ấm', 'ẩn', 'ấn', 'ào', 'áo', 'áp', 'ắt', 'âu', 'ấy',
    'ba', 'bà', 'bác', 'bài', 'bạn', 'bàn', 'bản', 'bán', 'bảng', 'bánh', 'bao', 'báo', 'bảo',
    'bắt', 'bật', 'bây', 'bên', 'bệnh', 'bị', 'biết', 'bình', 'bỏ', 'bộ', 'bốn', 'bớt', 'bước', 'buổi', 'buồn',
    'các', 'cách', 'cái', 'cảm', 'cần', 'cận', 'cấp', 'cất', 'câu', 'cấu', 'cây', 'chắc', 'chậm',
    'chân', 'chất', 'châu', 'che', 'chỉ', 'chia', 'chiếc', 'chiến', 'chiều', 'chính', 'chị', 'chịu',
    'cho', 'chờ', 'chơi', 'chọn', 'chỗ', 'chủ', 'chú', 'chưa', 'chứ', 'chức', 'chứng', 'chương', 'chuyển',
    'có', 'cô', 'cổ', 'cố', 'cơ', 'cơm', 'con', 'còn', 'công', 'cộng', 'cùng', 'cũng', 'cuộc', 'cuối', 'của', 'cửa',
    'cười', 'cứu', 'cũ',
    'dài', 'dạy', 'dành', 'dân', 'dần', 'dẫn', 'dấu', 'dây', 'dễ', 'di', 'dịch', 'diện', 'dùng', 'dưới', 'dữ', 'dự',
    'đa', 'đã', 'đá', 'đặc', 'đại', 'đang', 'đáng', 'đánh', 'đào', 'đảo', 'đáp', 'đạt', 'đặt', 'đầu', 'đâu', 'đây',
    'đầy', 'để', 'đem', 'đêm', 'đến', 'đều', 'đi', 'địa', 'điểm', 'điện', 'điều', 'định', 'đỏ', 'đó', 'đọc', 'đòi',
    'đổi', 'đối', 'đội', 'đơn', 'đơn giản', 'đời', 'đợi', 'đủ', 'đưa', 'đức', 'đứng', 'đừng', 'được', 'đường',
    'em', 'êm', 'ép',
    'gần', 'gặp', 'gấp', 'gây', 'gì', 'giá', 'giải', 'giảm', 'gián', 'giao', 'giáo', 'giàu', 'giây', 'giờ', 'giới',
    'giữ', 'giúp', 'giữa', 'gọi', 'gồm', 'gửi',
    'hà', 'hai', 'hài', 'hạn', 'hàng', 'hành', 'hạnh', 'hảo', 'hát', 'hay', 'hãy', 'hệ', 'hết', 'hiểu', 'hiện',
    'hiệu', 'hình', 'họ', 'hòa', 'hoặc', 'hoàn', 'hoạt', 'học', 'hỏi', 'hôm', 'hơn', 'hợp', 'hướng', 'hữu',
    'ích', 'in', 'ít',
    'kế', 'kèm', 'kết', 'kêu', 'khá', 'khác', 'khách', 'khai', 'khám', 'khả', 'khăn', 'khắp', 'khi', 'khiến',
    'khó', 'khoa', 'khoảng', 'khỏe', 'khởi', 'không', 'khu', 'kỹ', 'kỳ', 'ký',
    'là', 'lạ', 'lạc', 'lại', 'làm', 'làn', 'làng', 'lãnh', 'lát', 'lau', 'lâu', 'lấy', 'lên', 'lệnh', 'lịch',
    'liên', 'liệu', 'lo', 'loại', 'lỗi', 'lời', 'lớn', 'lớp', 'lúc', 'luôn', 'lựa', 'lực', 'lưu', 'lượng',
    'mà', 'mã', 'mặc', 'mạch', 'mai', 'mãi', 'mang', 'mạng', 'mạnh', 'mất', 'mặt', 'màu', 'mẫu', 'máy', 'mấy',
    'mẹ', 'mềm', 'mệt', 'mình', 'mở', 'mới', 'mỗi', 'môn', 'một', 'mục', 'mua', 'mùa', 'mục', 'muốn', 'mức',
    'năm', 'nằm', 'nắm', 'năng', 'nặng', 'này', 'nên', 'nếu', 'ngành', 'ngắn', 'ngay', 'ngày', 'nghe', 'nghề',
    'nghĩ', 'nghĩa', 'nghiệp', 'ngoài', 'ngon', 'ngồi', 'ngôn', 'nguồn', 'người', 'nhà', 'nhắc', 'nhằm', 'nhanh',
    'nhận', 'nhập', 'nhất', 'nhau', 'nhẹ', 'nhiều', 'nhìn', 'nhỏ', 'nhớ', 'nhờ', 'nhóm', 'như', 'nhưng', 'những',
    'nói', 'nội', 'nóng', 'nơi', 'nữa', 'nước', 'nữ',
    'ổn', 'ông', 'ở',
    'phải', 'phản', 'phần', 'phát', 'phép', 'phía', 'phím', 'phòng', 'phố', 'phối', 'phụ', 'phù', 'phúc', 'phút', 'phương',
    'qua', 'quá', 'quả', 'quản', 'quan', 'quanh', 'quay', 'quên', 'quốc', 'quy', 'quyết', 'quyền',
    'ra', 'rằng', 'rất', 'rẻ', 'riêng', 'rõ', 'rồi', 'rộng', 'rời', 'rút',
    'sách', 'sạch', 'sai', 'sáng', 'sao', 'sắp', 'sau', 'sâu', 'sẽ', 'số', 'sống', 'sớm', 'sơn', 'sử', 'sự', 'sửa', 'sức',
    'ta', 'tác', 'tại', 'tài', 'tạm', 'tăng', 'tạo', 'tập', 'tất', 'tắt', 'tay', 'tây', 'tệ', 'tên', 'thái', 'tham',
    'tháng', 'thành', 'thảo', 'thấp', 'thật', 'thấy', 'thay', 'thế', 'thêm', 'theo', 'thể', 'thì', 'thích', 'thiết',
    'thiếu', 'thị', 'thời', 'thông', 'thống', 'thu', 'thứ', 'thư', 'thử', 'thực', 'thương', 'thường', 'tiền', 'tiến',
    'tiếng', 'tiếp', 'tiêu', 'tìm', 'tin', 'tính', 'tình', 'tỉnh', 'tổ', 'tốc', 'tôi', 'tối', 'tốt', 'tổng', 'tới',
    'trả', 'trái', 'trăm', 'trắng', 'trạng', 'tránh', 'trao', 'trên', 'triển', 'triệu', 'trình', 'trò', 'trong',
    'trọng', 'trở', 'trời', 'trước', 'trường', 'từ', 'tự', 'tức', 'tuần', 'tuy', 'tuyển', 'tuyệt',
    'vào', 'và', 'vài', 'văn', 'vấn', 'vận', 'vẫn', 'vâng', 'vậy', 'về', 'vẽ', 'vi', 'vì', 'ví', 'việc', 'viên',
    'viết', 'việt', 'với', 'vui', 'vùng', 'vừa', 'vượt',
    'xa', 'xã', 'xác', 'xanh', 'xây', 'xe', 'xem', 'xin', 'xong', 'xuất', 'xuống', 'xử',
    'yêu', 'yếu', 'ý',
    'xin chào', 'cảm ơn', 'không sao', 'được rồi', 'tạm biệt', 'mật khẩu', 'đăng nhập', 'kết nối', 'màn hình', 'bàn phím',
  ];

  static const List<String> _enWords = [
    'a', 'about', 'above', 'accept', 'access', 'account', 'act', 'action', 'active', 'add', 'address', 'admin',
    'after', 'again', 'against', 'age', 'agree', 'air', 'all', 'allow', 'almost', 'alone', 'along', 'already',
    'also', 'always', 'am', 'among', 'amount', 'an', 'and', 'android', 'another', 'answer', 'any', 'app', 'apple',
    'apply', 'are', 'area', 'around', 'as', 'ask', 'at', 'auto', 'available', 'away',
    'back', 'bad', 'balance', 'bank', 'base', 'basic', 'be', 'because', 'become', 'been', 'before', 'begin',
    'behind', 'being', 'believe', 'best', 'better', 'between', 'big', 'bill', 'bit', 'black', 'block', 'blue',
    'board', 'body', 'book', 'both', 'bottom', 'box', 'break', 'bring', 'browser', 'build', 'business', 'but',
    'button', 'buy', 'by',
    'call', 'can', 'cancel', 'card', 'care', 'case', 'center', 'change', 'chat', 'check', 'child', 'choose',
    'city', 'class', 'clean', 'clear', 'click', 'client', 'close', 'cloud', 'code', 'color', 'come', 'command',
    'comment', 'common', 'company', 'complete', 'computer', 'config', 'confirm', 'connect', 'contact', 'continue',
    'control', 'copy', 'correct', 'cost', 'could', 'count', 'country', 'course', 'cover', 'create', 'current', 'cut',
    'dark', 'data', 'date', 'day', 'debug', 'default', 'delete', 'design', 'desktop', 'detail', 'device', 'did',
    'different', 'direct', 'disable', 'display', 'do', 'document', 'does', 'done', 'down', 'download', 'drive', 'drop',
    'each', 'early', 'easy', 'edit', 'effect', 'either', 'else', 'email', 'enable', 'end', 'english', 'enough',
    'enter', 'error', 'even', 'event', 'ever', 'every', 'example', 'exit', 'export', 'eye',
    'face', 'fact', 'fail', 'fall', 'false', 'family', 'far', 'fast', 'feature', 'feel', 'few', 'field', 'file',
    'fill', 'filter', 'final', 'find', 'fine', 'finish', 'first', 'fix', 'focus', 'folder', 'follow', 'font',
    'food', 'for', 'force', 'form', 'format', 'forward', 'found', 'free', 'friend', 'from', 'front', 'full', 'function',
    'game', 'get', 'give', 'go', 'good', 'google', 'got', 'great', 'group', 'grow', 'guide',
    'had', 'hand', 'handle', 'happen', 'happy', 'hard', 'has', 'have', 'he', 'head', 'health', 'hear', 'height',
    'hello', 'help', 'her', 'here', 'hi', 'hide', 'high', 'him', 'his', 'history', 'hold', 'home', 'hope', 'host',
    'hot', 'hour', 'house', 'how', 'however', 'http',
    'i', 'icon', 'id', 'idea', 'if', 'image', 'import', 'important', 'in', 'include', 'index', 'info', 'input',
    'install', 'instead', 'into', 'ios', 'is', 'issue', 'it', 'item', 'its',
    'job', 'join', 'just',
    'keep', 'key', 'keyboard', 'kind', 'know',
    'land', 'language', 'large', 'last', 'late', 'later', 'launch', 'layout', 'learn', 'least', 'leave', 'left',
    'less', 'let', 'level', 'life', 'light', 'like', 'line', 'link', 'list', 'little', 'live', 'load', 'local',
    'lock', 'log', 'login', 'long', 'look', 'loop', 'lost', 'lot', 'love', 'low',
    'machine', 'made', 'mail', 'main', 'make', 'man', 'manage', 'many', 'map', 'mark', 'match', 'may', 'maybe',
    'me', 'mean', 'media', 'meet', 'member', 'memory', 'menu', 'message', 'method', 'might', 'mind', 'minute',
    'miss', 'mode', 'model', 'moment', 'money', 'month', 'more', 'morning', 'most', 'mouse', 'move', 'much', 'must', 'my',
    'name', 'near', 'need', 'network', 'never', 'new', 'next', 'nice', 'night', 'no', 'node', 'none', 'normal',
    'not', 'note', 'nothing', 'notice', 'now', 'null', 'number',
    'of', 'off', 'offer', 'office', 'often', 'ok', 'okay', 'old', 'on', 'once', 'one', 'only', 'open', 'option',
    'or', 'order', 'other', 'our', 'out', 'output', 'over', 'own',
    'page', 'panel', 'part', 'pass', 'password', 'paste', 'path', 'pay', 'people', 'per', 'percent', 'person',
    'phone', 'photo', 'pick', 'picture', 'place', 'plan', 'play', 'please', 'point', 'port', 'position', 'possible',
    'post', 'power', 'press', 'pretty', 'price', 'print', 'private', 'problem', 'process', 'product', 'profile',
    'program', 'project', 'protect', 'public', 'pull', 'push', 'put',
    'query', 'question', 'quick', 'quite',
    'range', 'rate', 'read', 'ready', 'real', 'really', 'reason', 'receive', 'recent', 'record', 'red', 'refresh',
    'release', 'remote', 'remove', 'rename', 'reply', 'report', 'request', 'reset', 'resize', 'result', 'return',
    'review', 'right', 'room', 'root', 'round', 'route', 'row', 'rule', 'run',
    'safe', 'same', 'save', 'say', 'scale', 'scan', 'screen', 'script', 'scroll', 'search', 'second', 'section',
    'secure', 'security', 'see', 'seem', 'select', 'send', 'server', 'service', 'session', 'set', 'setting',
    'settings', 'several', 'share', 'she', 'sheet', 'shift', 'short', 'should', 'show', 'side', 'sign', 'simple',
    'since', 'single', 'site', 'size', 'sleep', 'slow', 'small', 'so', 'soft', 'software', 'some', 'someone',
    'something', 'soon', 'sorry', 'sort', 'sound', 'source', 'space', 'speak', 'special', 'speed', 'start', 'state',
    'status', 'stay', 'step', 'still', 'stop', 'store', 'story', 'stream', 'string', 'strong', 'style', 'submit',
    'success', 'such', 'support', 'sure', 'switch', 'sync', 'system',
    'tab', 'table', 'take', 'talk', 'tap', 'target', 'task', 'team', 'tell', 'term', 'test', 'text', 'than',
    'thank', 'thanks', 'that', 'the', 'their', 'them', 'then', 'there', 'these', 'they', 'thing', 'think', 'this',
    'those', 'though', 'thought', 'thread', 'three', 'through', 'time', 'title', 'to', 'today', 'together', 'token',
    'too', 'tool', 'top', 'total', 'touch', 'track', 'true', 'try', 'turn', 'two', 'type',
    'under', 'undo', 'unit', 'until', 'up', 'update', 'upload', 'us', 'use', 'used', 'user', 'using', 'usually',
    'value', 'version', 'very', 'video', 'view', 'visit', 'voice',
    'wait', 'walk', 'want', 'warn', 'was', 'watch', 'water', 'way', 'we', 'web', 'week', 'well', 'went', 'were',
    'what', 'when', 'where', 'which', 'while', 'white', 'who', 'why', 'wide', 'width', 'will', 'win', 'window',
    'windows', 'with', 'within', 'without', 'word', 'work', 'world', 'would', 'write', 'wrong',
    'year', 'yes', 'yet', 'you', 'your', 'zero', 'zoom',
  ];

  /// Suggests up to [limit] matching Vietnamese and English words.
  static List<String> suggest(
    String typed, {
    required bool isVi,
    List<String> recent = const [],
    int limit = 8,
  }) {
    final trimmed = typed.trim();
    if (trimmed.isEmpty) {
      return isVi
          ? const ['xin chào', 'cảm ơn', 'ok', 'hello', 'được', 'không', 'anh', 'em']
          : const ['hello', 'ok', 'thanks', 'yes', 'no', 'please', 'xin chào', 'cảm ơn'];
    }

    final queryPlain = stripDiacritics(trimmed);
    final queryLower = trimmed.toLowerCase();
    final results = <String>[];
    final seen = <String>{};

    void addCandidate(String w) {
      if (results.length >= limit) return;
      if (seen.add(w.toLowerCase())) {
        results.add(w);
      }
    }

    // 1. Exact typed word first if non-empty
    if (trimmed.length >= 2) {
      addCandidate(trimmed);
    }

    // 2. Recent user words
    for (final w in recent) {
      final wp = stripDiacritics(w);
      if (wp.startsWith(queryPlain) || w.toLowerCase().startsWith(queryLower)) {
        addCandidate(w);
      }
    }

    // 3. Language-ordered prefix matches
    final primary = isVi ? _viWords : _enWords;
    final secondary = isVi ? _enWords : _viWords;

    // Exact plain match first (e.g. "ban" -> "bạn", "bàn", "bản", "bán")
    for (final w in primary) {
      if (stripDiacritics(w) == queryPlain) {
        addCandidate(w);
      }
    }
    for (final w in secondary) {
      if (stripDiacritics(w) == queryPlain) {
        addCandidate(w);
      }
    }

    // Prefix matches in primary, then secondary
    for (final w in primary) {
      if (results.length >= limit) break;
      final wp = stripDiacritics(w);
      if (wp.startsWith(queryPlain)) {
        addCandidate(w);
      }
    }
    for (final w in secondary) {
      if (results.length >= limit) break;
      final wp = stripDiacritics(w);
      if (wp.startsWith(queryPlain)) {
        addCandidate(w);
      }
    }

    return results;
  }
}
