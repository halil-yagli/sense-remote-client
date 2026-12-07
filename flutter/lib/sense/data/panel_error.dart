// Sense Remote (Sürüm 14, panel kesintisi dersi): a failure text that came from the native side
// or the panel is never shown raw. When the panel answered with a page (HTML) or a server error
// instead of JSON, the native side reports `panel_unreachable` (core need, see the PR note) and
// older cores pass the parser's own words ("expected value at line 1 column 1"); both become the
// same Turkish sentence. A short readable message the panel itself sent (e.g. "Hesap kapalı")
// is kept.
import '../strings/common.dart';

/// Error type the native side uses when the panel did not answer with JSON.
const String kSensePanelUnreachable = 'panel_unreachable';

final RegExp _technical = RegExp(
  r'expected value|line \d+ column \d+|<\s*!?\s*(html|doctype|head|body)|unexpected (end|token|character)|'
  r'invalid (json|utf)|error decoding|eof while|trailing (characters|comma)|deserializ|'
  r'\bhttp\s*[:/ ]?\s*5\d\d\b|\b5\d\d\s+(bad gateway|service unavailable|gateway time|internal server)|'
  r'bad gateway|service unavailable|gateway time-?out|internal server error|'
  r'connection (refused|reset|closed|error)|dns error|tcp connect|certificate|os error|'
  r'timed out|operation timed out|error sending request|hyper|reqwest|socket',
  caseSensitive: false,
);

/// Whether [text] reads like a parser / transport message instead of something a person can use.
bool senseLooksTechnical(String text) => _technical.hasMatch(text);

/// What to show for a failure: the panel-unreachable sentence for the error type
/// [kSensePanelUnreachable] and for technical text, the readable [detail] when there is one,
/// otherwise [fallback] (may be empty).
String senseFriendlyFailure({String error = '', String detail = '', String fallback = ''}) {
  if (error == kSensePanelUnreachable) return SenseCommonStrings.panelUnreachable;
  final d = detail.trim();
  if (d.isEmpty) return fallback;
  if (senseLooksTechnical(d) || d.length > 120) return SenseCommonStrings.panelUnreachable;
  return d;
}
