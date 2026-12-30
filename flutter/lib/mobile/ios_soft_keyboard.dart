// Sense Remote: the iOS soft keyboard text difference, taken out of remote_page.dart unchanged
// so the Sense iPhone session (sense/mobile/session) uses the same code.
import 'package:flutter/services.dart';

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
  var subNewValue = newValue.substring(j + 1);
  var subOldValue = oldValue.substring(j + 1);

  // get common prefix of subNewValue and subOldValue
  var common = 0;
  for (;
      common < subOldValue.length &&
          common < subNewValue.length &&
          subNewValue[common] == subOldValue[common];
      ++common) {}

  // get newStr from subNewValue
  var newStr = "";
  if (subNewValue.length > common) {
    newStr = subNewValue.substring(common);
  }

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
