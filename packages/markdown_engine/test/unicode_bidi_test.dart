// The generated bidi class table and the two direction rules read over it:
// the class of single code points, and where firstStrongDirection and
// neutralContextDirection part.
//
// Each test names the mutation that fails it.

import 'package:markdown_engine/src/unicode_bidi.dart';
import 'package:test/test.dart';

void main() {
  group('bidiClassOf', () {
    // Mutation: classify U+0590 to U+08FF as one right-to-left block, in the
    // generated runs or in bidiClassOf -> U+0660, U+06F0, U+064B, U+060C and
    // U+061C all read R.
    test('gives each sampled code point its Unicode 16.0.0 class', () {
      const Map<int, int> expected = <int, int>{
        0x0660: bidiClassAN,
        0x06F0: bidiClassEN,
        0x064B: bidiClassNSM,
        0x060C: bidiClassOther,
        0xFDFD: bidiClassOther,
        0x1F600: bidiClassOther,
        0x061C: bidiClassAL,
        0x200F: bidiClassR,
        0x0903: bidiClassL,
        0x200E: bidiClassL,
      };
      for (final MapEntry<int, int> entry in expected.entries) {
        expect(
          bidiClassOf(entry.key),
          entry.value,
          reason: 'U+${entry.key.toRadixString(16).toUpperCase()}',
        );
      }
    });
  });

  group('the two rules', () {
    // Mutation: make the two rules share one mapping (either function
    // returning the other's value) -> an Arabic number gives the same value
    // under both, and so does U+2067.
    test('an Arabic number starts no direction but sets the neutral context '
        'right-to-left', () {
      expect(firstStrongDirection(0x0660), 0);
      expect(neutralContextDirection(0x0660), -1);
    });

    test(
      'a European number gives the marker its caller resolves by rule W7',
      () {
        expect(neutralContextDirection(0x06F0), neutralContextEuropeanNumber);
        expect(firstStrongDirection(0x06F0), 0);
      },
    );

    test('a right-to-left isolate initiator sets the neutral context but '
        'starts no direction', () {
      expect(neutralContextDirection(0x2067), -1);
      expect(firstStrongDirection(0x2067), 0);
    });
  });
}
