import 'dart:convert';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/frontmatter.dart'
    show debugFrontmatterWithinSigned64;
import 'package:test/test.dart';

bool _check64(int sign, int radix, String digits) =>
    debugFrontmatterWithinSigned64(sign, radix, digits);

void main() {
  const MarkdownEngine engine = MarkdownEngine();

  group('Frontmatter safe integer and finite float rules', () {
    test('keeps integers beyond 53-bit magnitude as source text', () {
      // Mutation: decide integer bounds with int.tryParse -> rounds
      // 9007199254740993 to 9007199254740992 on web and parses 64-bit values
      // on native VM instead of keeping source text.
      const String source = '''
---
dec_max: 9007199254740991
dec_min: -9007199254740991
dec_plus: +9007199254740991
dec_padded: 0009007199254740991
dec_same_len_low: 1000000000000009
dec_neg_same_len_low: -8999999999999999
dec_over_even: 9007199254740992
dec_over_odd: 9007199254740993
dec_under_even: -9007199254740992
dec_under_odd: -9007199254740993
hex_max_upper: 0x1FFFFFFFFFFFFF
hex_max_lower: 0x1fffffffffffff
hex_same_len_low: 0x1000000000000F
hex_over: 0x20000000000000
oct_max: 0o377777777777777777
oct_same_len_low: 0o177777777777777777
oct_over: 0o400000000000000000
neg_zero: -0
flow: [9007199254740991, 9007199254740992, 9007199254740993, 0x1FFFFFFFFFFFFF, 0x20000000000000]
---

Body
''';
      final MarkdownDocument doc = engine.parse(source);
      final Map<String, Object?> entries = doc.frontmatter!.entries;

      expect(entries['dec_max'], isA<int>());
      expect(entries['dec_max'], 9007199254740991);
      expect(entries['dec_min'], isA<int>());
      expect(entries['dec_min'], -9007199254740991);
      expect(entries['dec_plus'], isA<int>());
      expect(entries['dec_plus'], 9007199254740991);
      expect(entries['dec_padded'], isA<int>());
      expect(entries['dec_padded'], 9007199254740991);

      // Mutation: return false when cu != b in _magnitudeAtMost -> rejects
      // same-length integers whose first differing digit is below upperBound.
      expect(entries['dec_same_len_low'], isA<int>());
      expect(entries['dec_same_len_low'], 1000000000000009);
      expect(entries['dec_neg_same_len_low'], isA<int>());
      expect(entries['dec_neg_same_len_low'], -8999999999999999);

      expect(entries['dec_over_even'], '9007199254740992');
      expect(entries['dec_over_odd'], '9007199254740993');
      expect(entries['dec_under_even'], '-9007199254740992');
      expect(entries['dec_under_odd'], '-9007199254740993');

      expect(entries['hex_max_upper'], isA<int>());
      expect(entries['hex_max_upper'], 9007199254740991);
      expect(entries['hex_max_lower'], isA<int>());
      expect(entries['hex_max_lower'], 9007199254740991);
      expect(entries['hex_same_len_low'], isA<int>());
      expect(entries['hex_same_len_low'], 4503599627370511);
      expect(entries['hex_over'], '0x20000000000000');

      expect(entries['oct_max'], isA<int>());
      expect(entries['oct_max'], 9007199254740991);
      expect(entries['oct_same_len_low'], isA<int>());
      expect(entries['oct_same_len_low'], 4503599627370495);
      expect(entries['oct_over'], '0o400000000000000000');

      // A web number keeps the sign of zero, so `-0` must not reach `int`
      // negation; `identical` cannot tell `-0` from `0` there.
      expect(entries['neg_zero'], 0);
      expect((entries['neg_zero']! as int).isNegative, isFalse);
      expect(entries['flow'], <Object?>[
        9007199254740991,
        '9007199254740992',
        '9007199254740993',
        9007199254740991,
        '0x20000000000000',
      ]);
    });

    test('keeps non-finite and overflowing YAML floats as source text', () {
      // Mutation: return double.parse or double.tryParse without isFinite
      // filtering -> NaN breaks document equality and 1e400 becomes Infinity.
      const String source = '''
---
a: NaN
b: Infinity
c: 1e400
neg_inf: -Infinity
neg_overflow: -1e400
dot_inf: .inf
neg_dot_inf: -.inf
dot_nan: .nan
half: 0.5
leading_dot: .5
neg_leading_dot: -.5
trailing_dot: 1.
sci: 6.02e23
---

Body
''';
      final MarkdownDocument first = engine.parse(source);
      final MarkdownDocument second = engine.parse(source);
      expect(first, second);
      expect(first.hashCode, second.hashCode);

      final Map<String, Object?> entries = first.frontmatter!.entries;
      expect(entries['a'], 'NaN');
      expect(entries['b'], 'Infinity');
      expect(entries['c'], '1e400');
      expect(entries['neg_inf'], '-Infinity');
      expect(entries['neg_overflow'], '-1e400');
      expect(entries['dot_inf'], '.inf');
      expect(entries['neg_dot_inf'], '-.inf');
      expect(entries['dot_nan'], '.nan');

      expect(entries['half'], isA<double>());
      expect(entries['half'], 0.5);
      expect(entries['leading_dot'], isA<double>());
      expect(entries['leading_dot'], 0.5);
      expect(entries['neg_leading_dot'], isA<double>());
      expect(entries['neg_leading_dot'], -0.5);
      expect(entries['trailing_dot'], isA<double>());
      expect(entries['trailing_dot'], 1.0);
      expect(entries['sci'], isA<double>());
      expect(entries['sci'], 6.02e23);

      final Map<String, Object?> jsonMap = first.toJson();
      expect(() => jsonEncode(jsonMap), returnsNormally);
    });

    test(
      'keeps incomplete number tokens as text and parses signed or uppercase exponents',
      () {
        // Mutation: omit empty-digit guards on 0o, 0x, or sign in
        // _resolveYamlNumber -> int.parse throws FormatException; drop
        // uppercase E or exponent +/- sign handling -> 1E5, 1e-5, 1e+5, and
        // -1.5E-3 stay Strings.
        const String source = '''
---
oct_bare: 0o
hex_bare: 0x
oct_bad: 0o8
hex_bad: 0x1G
plus_bare: +
minus_dot: -.
minus_exp: -e
exp_bare: 1e
exp_plus_bare: 1e+
exp_upper: 1E5
exp_neg: 1e-5
exp_pos: 1e+5
neg_frac_upper_exp: -1.5E-3
---

Body
''';
        final MarkdownDocument doc = engine.parse(source);
        final Map<String, Object?> entries = doc.frontmatter!.entries;

        expect(entries['oct_bare'], '0o');
        expect(entries['hex_bare'], '0x');
        expect(entries['oct_bad'], '0o8');
        expect(entries['hex_bad'], '0x1G');
        expect(entries['plus_bare'], '+');
        expect(entries['minus_dot'], '-.');
        expect(entries['minus_exp'], '-e');
        expect(entries['exp_bare'], '1e');
        expect(entries['exp_plus_bare'], '1e+');

        expect(entries['exp_upper'], isA<double>());
        expect(entries['exp_upper'], 100000.0);
        expect(entries['exp_neg'], isA<double>());
        expect(entries['exp_neg'], 0.00001);
        expect(entries['exp_pos'], isA<double>());
        expect(entries['exp_pos'], 100000.0);
        expect(entries['neg_frac_upper_exp'], isA<double>());
        expect(entries['neg_frac_upper_exp'], -0.0015);

        // A bare '-' in YAML is a block-sequence indicator rather than a plain
        // scalar, falling back to empty structured entries while keeping raw.
        final MarkdownDocument bareMinusDoc = engine.parse(
          '---\nminus_bare: -\n---\n\nBody\n',
        );
        expect(bareMinusDoc.frontmatter!.entries, isEmpty);
        expect(bareMinusDoc.frontmatter!.raw, 'minus_bare: -');
      },
    );

    test('checks signed 64-bit bounds across radices via digit strings', () {
      // Mutation: use positive 2^63 - 1 bound for negative values or compare
      // lowercase hex code units raw -> rejects -2^63 or lowercase 0x7fff...f.
      expect(_check64(1, 10, '9223372036854775807'), isTrue);
      expect(_check64(1, 10, '0009223372036854775807'), isTrue);
      expect(_check64(1, 10, '1000000000000000009'), isTrue);
      expect(_check64(1, 10, '9223372036854775808'), isFalse);
      expect(_check64(-1, 10, '9223372036854775808'), isTrue);
      expect(_check64(-1, 10, '8999999999999999999'), isTrue);
      expect(_check64(-1, 10, '9223372036854775809'), isFalse);

      expect(_check64(1, 16, '7FFFFFFFFFFFFFFF'), isTrue);
      expect(_check64(1, 16, '7fffffffffffffff'), isTrue);
      expect(_check64(1, 16, '1FFFFFFFFFFFFFFF'), isTrue);
      expect(_check64(1, 16, '8000000000000000'), isFalse);
      expect(_check64(-1, 16, '8000000000000000'), isTrue);
      expect(_check64(-1, 16, '8000000000000001'), isFalse);

      expect(_check64(1, 8, '777777777777777777777'), isTrue);
      expect(_check64(1, 8, '1000000000000000000000'), isFalse);
      expect(_check64(-1, 8, '1000000000000000000000'), isTrue);
      expect(_check64(-1, 8, '1000000000000000000001'), isFalse);

      final String maxPosBin = '1' * 63;
      final String minNegBin = '1${'0' * 63}';
      final String overNegBin = '1${'0' * 62}1';
      expect(_check64(1, 2, maxPosBin), isTrue);
      expect(_check64(1, 2, minNegBin), isFalse);
      expect(_check64(-1, 2, minNegBin), isTrue);
      expect(_check64(-1, 2, overNegBin), isFalse);
    });

    test(
      'enforces signed 64-bit bounds and 53-bit text preservation on TOML numbers',
      () {
        // Mutation: decide TOML integer range with int.tryParse -> rounds
        // 9007199254740993 and 9223372036854775807 on web and accepts
        // 9223372036854775808 on web instead of rejecting outside signed 64-bit.
        final String maxPosBin = '0b${'1' * 63}';
        final String validToml =
            '''
+++
safe_max = 9007199254740991
safe_min = -9007199254740991
over_53 = 9007199254740993
under_53 = -9007199254740993
max_i64 = 9223372036854775807
min_i64 = -9223372036854775808
max_i64_sep = 9_223_372_036_854_775_807
hex_safe = 0x1FFFFFFFFFFFFF
hex_max_i64 = 0x7FFFFFFFFFFFFFFF
oct_max_i64 = 0o777777777777777777777
bin_max_i64 = $maxPosBin
neg_zero = -0
f_inf = inf
f_pos_inf = +inf
f_neg_inf = -inf
f_nan = nan
f_pos_nan = +nan
f_neg_nan = -nan
f_overflow = 1e400
f_neg_overflow = -1e400
f_finite = 6.02e23
f_under_neg = -1_000.2_5e1_0
f_under_overflow = 1_000e400
+++

Body
''';
        final MarkdownDocument first = engine.parse(validToml);
        final MarkdownDocument second = engine.parse(validToml);
        expect(first, second);
        expect(first.hashCode, second.hashCode);

        final Map<String, Object?> entries = first.frontmatter!.entries;
        expect(entries['safe_max'], isA<int>());
        expect(entries['safe_max'], 9007199254740991);
        expect(entries['safe_min'], isA<int>());
        expect(entries['safe_min'], -9007199254740991);
        expect(entries['over_53'], '9007199254740993');
        expect(entries['under_53'], '-9007199254740993');
        expect(entries['max_i64'], '9223372036854775807');
        expect(entries['min_i64'], '-9223372036854775808');
        expect(entries['max_i64_sep'], '9_223_372_036_854_775_807');
        expect(entries['hex_safe'], isA<int>());
        expect(entries['hex_safe'], 9007199254740991);
        expect(entries['hex_max_i64'], '0x7FFFFFFFFFFFFFFF');
        expect(entries['oct_max_i64'], '0o777777777777777777777');
        expect(entries['bin_max_i64'], maxPosBin);
        expect(entries['neg_zero'], 0);
        expect((entries['neg_zero']! as int).isNegative, isFalse);

        expect(entries['f_inf'], 'inf');
        expect(entries['f_pos_inf'], '+inf');
        expect(entries['f_neg_inf'], '-inf');
        expect(entries['f_nan'], 'nan');
        expect(entries['f_pos_nan'], '+nan');
        expect(entries['f_neg_nan'], '-nan');
        expect(entries['f_overflow'], '1e400');
        expect(entries['f_neg_overflow'], '-1e400');
        expect(entries['f_finite'], isA<double>());
        expect(entries['f_finite'], 6.02e23);
        expect(entries['f_under_neg'], -1000.25e10);
        expect(entries['f_under_overflow'], '1_000e400');

        final Map<String, Object?> jsonMap = first.toJson();
        expect(() => jsonEncode(jsonMap), returnsNormally);

        final List<String> outOfRangeValues = <String>[
          '9223372036854775808',
          '-9223372036854775809',
          '9_223_372_036_854_775_808',
          '0x8000000000000000',
          '0o1000000000000000000000',
          '0b1${'0' * 63}',
        ];
        for (final String bad in outOfRangeValues) {
          final MarkdownDocument invalidDoc = engine.parse(
            '+++\na = $bad\n+++\n\nBody\n',
          );
          expect(invalidDoc.frontmatter, isNotNull, reason: bad);
          expect(invalidDoc.frontmatter!.entries, isEmpty, reason: bad);
          expect(invalidDoc.frontmatter!.raw, 'a = $bad', reason: bad);
        }
      },
    );
  });
}
