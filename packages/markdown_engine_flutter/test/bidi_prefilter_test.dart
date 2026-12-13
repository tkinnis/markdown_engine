// The fast leaf's bidi helpers against the generated bidi class table. A
// paragraph holding any right-to-left or Arabic-number code point must take
// the placeholder pass, so the prefilter may admit more code units than the
// table's right-to-left classes, never fewer. The run-break scan of the
// placeholder permutation reads the neutral-context rule.

import 'package:flutter/painting.dart' show TextDirection;
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:markdown_engine/src/unicode_bidi.dart';
import 'package:markdown_engine_flutter/src/fast_text.dart'
    show debugHasStrongDirInRange, debugIsPotentialRtlCodeUnit;

void main() {
  // Mutation: drop the arm for high surrogate U+D802 (U+10800 to U+10BFF)
  // from the prefilter -> the Cypriot, Phoenician and Kharoshthi letters
  // there are missed.
  test('admits every R, AL and AN code point, by its high surrogate past the '
      'Basic Multilingual Plane', () {
    final List<String> missed = <String>[];
    for (int cp = 0; cp <= 0x10FFFF; cp++) {
      final int cls = bidiClassOf(cp);
      if (cls != bidiClassR && cls != bidiClassAL && cls != bidiClassAN) {
        continue;
      }
      final int unit = cp < 0x10000 ? cp : 0xD800 + ((cp - 0x10000) >> 10);
      if (!debugIsPotentialRtlCodeUnit(unit)) {
        missed.add('U+${cp.toRadixString(16).toUpperCase()}');
      }
    }
    expect(missed, isEmpty);
  });

  // European digits between two placeholders take the direction of the
  // strong letter before them (rule W7), which is the run the placeholders
  // are in, so they split no run in either paragraph direction. The
  // permutation reaches this scan only for placeholders that no neighbour
  // box anchors, and European digits between two placeholders give both a
  // neighbour box in their run, so the rule is pinned on the scan itself.
  //
  // Mutation: the scan counts a European number as matching -> the three
  // European-digit rows report a run break.
  test('the run-break scan counts no European number as matching either '
      'direction', () {
    bool scan(String between, TextDirection direction) {
      final String text = '\uFFFC$between\uFFFC';
      return debugHasStrongDirInRange(text, 1, text.length - 1, direction);
    }

    expect(scan(' 123 ', TextDirection.ltr), isFalse);
    expect(scan(' ۱۲۳ ', TextDirection.ltr), isFalse);
    expect(scan(' 123 ', TextDirection.rtl), isFalse);
    expect(scan(' Hello ', TextDirection.ltr), isTrue);
    expect(scan(' שלום ', TextDirection.rtl), isTrue);
    expect(scan(' ١٢٣ ', TextDirection.rtl), isTrue);
    expect(scan(' \n ', TextDirection.ltr), isTrue);
  });
}
