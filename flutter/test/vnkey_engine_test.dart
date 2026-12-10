import 'dart:io';
import 'package:flutter_hbb/mobile/widgets/vnkey_engine.dart';

String typeWord(String keys, {bool autoRestoreEnglish = true}) {
  final eng = VNKeyEngine();
  for (int i = 0; i < keys.length; i++) {
    eng.feed(keys[i]);
  }
  return eng.commit(autoRestoreEnglish: autoRestoreEnglish);
}

void check(String got, String want, String label) {
  if (got != want) {
    stderr.writeln('FAIL [$label]: got="$got" want="$want"');
    exitCode = 1;
  }
}

void main() {
  final cases = <String, String>{
    'khoong': 'không',
    'khong': 'khong',
    'dduowcj': 'được',
    'duowcj': 'dược',
    'gif': 'gì',
    'tieengs': 'tiếng',
    'Vieetj': 'Việt',
    'Nguyeenx': 'Nguyễn',
    'truwowngf': 'trường',
    'khuyeens': 'khuyến',
    'ruwowuj': 'rượu',
    'quys': 'quý',
    'giuwax': 'giữa',
    'hoanf': 'hoàn',
    'toans': 'toán',
    'caanf': 'cần',
    'lawms': 'lắm',
    'hoongf': 'hồng',
    'ruwngf': 'rừng',
    'huowng': 'hương',
    'gios': 'gió',
    'nghiax': 'nghĩa',
    'chuwowng': 'chương',
    'trinhf': 'trình',
    'cuxng': 'cũng',
    'nhuwng': 'nhưng',
    'ddaay': 'đây',
    'mafy': 'mày',
    'ddda': 'ddda',
    'hooo': 'hoo',
    'bass': 'bass',
    'google': 'google',
    'windows': 'windows',
    'flutter': 'flutter',
  };
  cases.forEach((k, v) => check(typeWord(k), v, k));

  final eng = VNKeyEngine();
  for (final c in 'dduowcj'.split('')) {
    eng.feed(c);
  }
  check(eng.currentText, 'được', 'bs0');
  check(eng.backspace(), 'đượ', 'bs1');
  check(eng.backspace(), 'đư', 'bs2');
  check(eng.backspace(), 'đ', 'bs3');
  check(eng.backspace(), '', 'bs4');

  // Simulate immediate char-by-char diff on PC buffer
  String typeImmediate(String keys) {
    final e = VNKeyEngine();
    var pcBuf = '';
    void apply(VNKeyDiff d) {
      if (d.backspaces > 0) {
        final runes = pcBuf.runes.toList();
        final keep = (runes.length - d.backspaces).clamp(0, runes.length);
        pcBuf = String.fromCharCodes(runes.sublist(0, keep));
      }
      pcBuf += d.insert;
    }
    for (int i = 0; i < keys.length; i++) {
      apply(e.feedDiff(keys[i]));
    }
    apply(e.commitDiff());
    return pcBuf;
  }
  cases.forEach((k, v) => check(typeImmediate(k), v, 'imm:$k'));

  if (exitCode == 0) {
    stdout.writeln('ALL ${cases.length * 2 + 5} VNKeyEngine TESTS PASSED');
  }
}
