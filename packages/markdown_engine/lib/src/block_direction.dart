/// The meaning of the HTML `dir` and `align` attribute values: one reading
/// of each, shared by every converter path that maps an element to a node.
library;

import 'ast.dart' show TableAlignment;

/// The direction an HTML element's `dir` attribute gives it.
///
/// [none] stands for an element with no `dir`, or with a value that is not a
/// direction keyword. [index] is the two-bit code a packed node field stores,
/// so [none] is `0` and a node that carries no direction stores no bits.
enum HtmlDirection {
  /// No valid `dir`: the element takes its direction from its parent.
  none,

  /// `dir="ltr"`.
  ltr,

  /// `dir="rtl"`.
  rtl,

  /// `dir="auto"`: the element's first strong character decides.
  auto,
}

/// The [HtmlDirection] whose two-bit code is the low two bits of [code].
@pragma('vm:prefer-inline')
HtmlDirection htmlDirectionOfCode(int code) => HtmlDirection.values[code & 3];

/// Reads an HTML `dir` attribute value.
///
/// `ltr`, `rtl` and `auto` match in any ASCII case and with nothing around
/// them; every other value, including one with surrounding white space,
/// gives [HtmlDirection.none].
HtmlDirection parseHtmlDirValue(String raw) {
  switch (raw.length) {
    case 3:
      if (_asciiLowerEquals(raw, 'ltr')) {
        return HtmlDirection.ltr;
      }
      if (_asciiLowerEquals(raw, 'rtl')) {
        return HtmlDirection.rtl;
      }
      return HtmlDirection.none;
    case 4:
      return _asciiLowerEquals(raw, 'auto')
          ? HtmlDirection.auto
          : HtmlDirection.none;
    default:
      return HtmlDirection.none;
  }
}

/// Reads an HTML `align` attribute value, or a CSS `text-align` value.
///
/// The value is trimmed and lowercased; `center` gives
/// [TableAlignment.center], `right` and `end` give [TableAlignment.right],
/// `left` and `start` give [TableAlignment.left], and every other value gives
/// `null`.
TableAlignment? parseHtmlAlignValue(String raw) {
  switch (raw.trim().toLowerCase()) {
    case 'center':
      return TableAlignment.center;
    case 'right':
    case 'end':
      return TableAlignment.right;
    case 'left':
    case 'start':
      return TableAlignment.left;
    default:
      return null;
  }
}

/// Whether [raw] equals the lowercase ASCII keyword [lower] when its ASCII
/// capitals are lowered; [raw] has [lower]'s length.
bool _asciiLowerEquals(String raw, String lower) {
  for (int i = 0; i < lower.length; i++) {
    int c = raw.codeUnitAt(i);
    if (c >= 0x41 && c <= 0x5A) {
      c += 0x20;
    }
    if (c != lower.codeUnitAt(i)) {
      return false;
    }
  }
  return true;
}
