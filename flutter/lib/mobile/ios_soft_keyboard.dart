// Sense Remote: the iOS soft keyboard text difference, taken out of remote_page.dart so the Sense
// iPhone session (sense/mobile/session) uses the same code. Counts what a person sees as one
// character: an emoji is several code units but one backspace.
import 'package:flutter/widgets.dart' show StringCharacters, TextEditingValue;

/// What one change of the hidden text field means for the remote computer: [backspaces] first,
/// then [text]. [value] is the text to compare the next change with. Null = still composing
/// (nothing is sent, the old value stays).
///
/// The field starts filled with '1' so backspace always has something to delete; a run of '1'
/// at the start is not what the person typed.
({String value, int backspaces, String text})? iosSoftKeyboardChange(
    {required String oldValue, required TextEditingValue now, required String newValue}) {
  var i = newValue.length - 1;
  for (; i >= 0 && newValue[i] != '1'; --i) {}
  var j = oldValue.length - 1;
  for (; j >= 0 && oldValue[j] != '1'; --j) {}
  if (i < j) j = i;
  final subNewValue = newValue.substring(j + 1).characters.toList();
  final subOldValue = oldValue.substring(j + 1).characters.toList();

  // get common prefix of subNewValue and subOldValue
  var common = 0;
  for (;
      common < subOldValue.length &&
          common < subNewValue.length &&
          subNewValue[common] == subOldValue[common];
      ++common) {}

  // get newStr from subNewValue
  final newStr = subNewValue.skip(common).join();

  // Keep the old value and return early if it is still composing. (1 && 2)
  // 1. The composing range is valid
  // 2. The new string is shorter than the composing range.
  if (now.isComposingRangeValid) {
    final composingLength = now.composing.end - now.composing.start;
    if (composingLength > newStr.length) return null;
  }

  return (
    value: newValue,
    backspaces: subOldValue.length - common,
    text: newStr
  );
}
