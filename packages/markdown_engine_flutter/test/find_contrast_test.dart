import 'dart:math' as math;

import 'package:flutter/painting.dart' show Color;
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';

const Color _black = Color(0xFF000000);
const Color _white = Color(0xFFFFFFFF);

/// The WCAG 2 contrast ratio of two opaque colours.
double _contrast(Color a, Color b) {
  final double la = a.computeLuminance();
  final double lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

String _hex(Color c) => c.toARGB32().toRadixString(16).padLeft(8, '0');

/// Checks the rule for [fill] over [surface] and adds a line to [failures]
/// when the result is not opaque black or white, is not the one of the two
/// with the larger ratio against the composite, or contrasts below 4.58.
void _check(Color fill, Color surface, List<String> failures) {
  final Color composite = Color.alphaBlend(fill, surface);
  final Color result = markdownTextOnFill(fill: fill, surface: surface);
  final double onBlack = _contrast(composite, _black);
  final double onWhite = _contrast(composite, _white);
  final Color expected = onBlack >= onWhite ? _black : _white;
  final String where = 'fill ${_hex(fill)} over ${_hex(surface)}';
  if (result != _black && result != _white) {
    failures.add('$where: ${_hex(result)} is not opaque black or white');
    return;
  }
  if (result != expected) {
    failures.add(
      '$where: ${_hex(result)} where ${_hex(expected)} contrasts more '
      '(black ${onBlack.toStringAsFixed(2)}, '
      'white ${onWhite.toStringAsFixed(2)})',
    );
  }
  final double ratio = _contrast(composite, result);
  if (ratio < 4.58) {
    failures.add(
      '$where: ${_hex(result)} contrasts ${ratio.toStringAsFixed(2)}',
    );
  }
}

/// Every 0x10 step of a channel from 0x00 to 0xFF inclusive (17 values).
final List<int> _gridSteps = <int>[
  for (int v = 0x00; v < 0x100; v += 0x10) v,
  0xFF,
];

/// Opaque surfaces spread over the luminance range.
const List<Color> _surfaces = <Color>[
  Color(0xFFFFFFFF),
  Color(0xFF000000),
  Color(0xFF0F172A),
  Color(0xFF141218),
  Color(0xFFFEF7FF),
  Color(0xFF0D1117),
  Color(0xFF161B22),
  Color(0xFF1E293B),
  Color(0xFFE2E8F0),
  Color(0xFFF6F8FA),
  Color(0xFF101010),
  Color(0xFF202020),
  Color(0xFF303030),
  Color(0xFF404040),
  Color(0xFF505050),
  Color(0xFF606060),
  Color(0xFF707070),
  Color(0xFF808080),
  Color(0xFF909090),
  Color(0xFFA0A0A0),
  Color(0xFFB0B0B0),
  Color(0xFFC0C0C0),
  Color(0xFFD0D0D0),
  Color(0xFFE0E0E0),
  Color(0xFFF0F0F0),
  Color(0xFFFF0000),
  Color(0xFF00FF00),
  Color(0xFF0000FF),
  Color(0xFFFFFF00),
  Color(0xFF00FFFF),
  Color(0xFFFF00FF),
  Color(0xFF808000),
];

/// Fill colours laid over every surface at each tested alpha: a 5³ RGB grid
/// and the usual find colours.
final List<int> _fillRgbs = <int>[
  for (final int r in const <int>[0x00, 0x40, 0x80, 0xC0, 0xFF])
    for (final int g in const <int>[0x00, 0x40, 0x80, 0xC0, 0xFF])
      for (final int b in const <int>[0x00, 0x40, 0x80, 0xC0, 0xFF])
        (r << 16) | (g << 8) | b,
  0xEAB308,
  0xFACC15,
  0xF59E0B,
  0xFF9632,
  0x2563EB,
];

void main() {
  group('markdownTextOnFill', () {
    test('every opaque fill on the 17-step RGB grid gets the black or white '
        'with the larger contrast ratio, at least 4.58', () {
      // Mutation: choose black when the composite's computeLuminance() is
      // above 0.5 (red at #B56D37, where white gives 4.03).
      final List<String> failures = <String>[];
      for (final int r in _gridSteps) {
        for (final int g in _gridSteps) {
          for (final int b in _gridSteps) {
            final Color fill = Color.fromARGB(0xFF, r, g, b);
            for (final Color surface in const <Color>[
              Color(0xFFFFFFFF),
              Color(0xFF0F172A),
            ]) {
              _check(fill, surface, failures);
            }
          }
        }
      }
      expect(_gridSteps, hasLength(17));
      expect(failures, isEmpty);
    });

    test('the dark current-match composite #B56D37 takes black', () {
      // Mutation: choose black when the composite's computeLuminance() is
      // above 0.5; white gives 4.03 here.
      const Color fill = Color(0xFFB56D37);
      const Color surface = Color(0xFF0F172A);
      expect(markdownTextOnFill(fill: fill, surface: surface), _black);
      expect(
        _contrast(fill, _black),
        greaterThanOrEqualTo(math.sqrt(21.0) - 0.001),
      );
      expect(_contrast(fill, _white), lessThan(4.5));
    });

    test('translucent fills are chosen against their composite over each of '
        '32 opaque surfaces', () {
      // Mutation: compare against the fill without compositing (red at
      // 0x66EAB308 over #0F172A, where black gives 2.89).
      expect(_surfaces, hasLength(32));
      expect(_surfaces.toSet(), hasLength(32));
      final List<double> luminances = <double>[
        for (final Color s in _surfaces) s.computeLuminance(),
      ]..sort();
      expect(luminances.first, 0.0);
      expect(luminances.last, 1.0);
      final List<String> failures = <String>[];
      for (final int alpha in const <int>[0x00, 0x66, 0xB3, 0xFF]) {
        for (final int rgb in _fillRgbs) {
          final Color fill = Color((alpha << 24) | rgb);
          for (final Color surface in _surfaces) {
            _check(fill, surface, failures);
          }
        }
      }
      expect(failures, isEmpty);
    });

    test('a translucent yellow over a dark page takes white', () {
      // Mutation: compare against the fill without compositing; black
      // gives 2.89 against the composite.
      const Color fill = Color(0x66EAB308);
      const Color surface = Color(0xFF0F172A);
      expect(markdownTextOnFill(fill: fill, surface: surface), _white);
      expect(_contrast(Color.alphaBlend(fill, surface), _black), lessThan(3.0));
    });

    test(
      'the default inline code chips are chosen against their composite',
      () {
        final List<String> failures = <String>[];
        _check(const Color(0x1F818B98), const Color(0xFFFFFFFF), failures);
        _check(const Color(0x33656C76), const Color(0xFF0F172A), failures);
        expect(failures, isEmpty);
        expect(
          markdownTextOnFill(
            fill: const Color(0x1F818B98),
            surface: const Color(0xFFFFFFFF),
          ),
          _black,
        );
        expect(
          markdownTextOnFill(
            fill: const Color(0x33656C76),
            surface: const Color(0xFF0F172A),
          ),
          _white,
        );
      },
    );

    test('a translucent surface fails the debug assertion', () {
      expect(
        () => markdownTextOnFill(
          fill: const Color(0x66EAB308),
          surface: const Color(0x80FFFFFF),
        ),
        throwsAssertionError,
      );
    });
  });
}
