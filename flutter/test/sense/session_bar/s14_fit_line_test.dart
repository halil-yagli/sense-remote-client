// Sürüm 14 (Y2): on a narrow left side the bar line loses " ölçekte", not its numbers.
import 'package:flutter/painting.dart';
import 'package:flutter_hbb/sense/screens/session/bar/sense_session_bar.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const style = TextStyle(fontSize: 11);
  const line = '60 fps · 18 ms · %38 ölçekte';

  test('room enough: the line stays whole', () {
    expect(senseFitBarLine(line, 1000, style, TextDirection.ltr), line);
  });

  test('too narrow: only the " ölçekte" tail goes, the numbers stay', () {
    expect(senseFitBarLine(line, 30, style, TextDirection.ltr), '60 fps · 18 ms · %38');
  });

  test('a line without the scale tail is left alone', () {
    expect(senseFitBarLine('60 fps · 18 ms', 10, style, TextDirection.ltr), '60 fps · 18 ms');
  });
}
