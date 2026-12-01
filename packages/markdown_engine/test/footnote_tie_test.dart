// Footnote definitions nested on one line share all their lines; the line
// queries answer the innermost one that holds content, in every citation
// order, and the later-cited one when none holds anything.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show countLineQueryWork, LineQueryWork;
import 'package:test/test.dart';

import 'support/line_invariants.dart';

const MarkdownEngine _engine = MarkdownEngine();

String _label(MarkdownDocument d, int line) {
  final List<MarkdownBlockNode> p = d.blockPathAtLine(line);
  final String tail = p.map((MarkdownBlockNode b) => b.runtimeType).join('>');
  return p.length > 1 && p[1] is FootnoteDefinitionNode
      ? '${(p[1] as FootnoteDefinitionNode).label} $tail'
      : tail;
}

void _noFailures(MarkdownDocument d) {
  expect(
    lineInvariantFailures(d, 't').where((String f) => !f.startsWith('~')),
    isEmpty,
  );
}

const String _b = 'b FootnoteSectionNode>FootnoteDefinitionNode>ParagraphNode';

void main() {
  group('nested definitions that share all their lines', () {
    for (final String cites in <String>['x[^a] y[^b]', 'y[^b] x[^a]']) {
      test('top level, $cites', () {
        final MarkdownDocument d = _engine.parse(
          '$cites\n\n[^a]: > [^b]: inner\n',
        );
        expect(_label(d, 2), _b);
        expect(_label(d, 3), _b);
        expect(_label(d, 4), _b);
        _noFailures(d);
      });
      test('in a list item, $cites', () {
        final MarkdownDocument d = _engine.parse(
          '$cites\n\n- p\n\n  [^a]: > [^b]: inner\n\nend\n',
        );
        expect(_label(d, 4), _b);
        expect(_label(d, 5), _b);
        _noFailures(d);
      });
      test('dash form, $cites', () {
        final MarkdownDocument d = _engine.parse(
          '$cites\n\n[^a]: - [^b]: inner\n',
        );
        expect(_label(d, 2), _b);
        expect(_label(d, 3), _b);
        expect(_label(d, 4), _b);
        _noFailures(d);
      });
    }
  });

  group('nested definitions that share all their lines, other forms', () {
    for (final String cites in <String>['x[^a] y[^b]', 'y[^b] x[^a]']) {
      test('a gap line inside the inner definition, $cites', () {
        final MarkdownDocument d = _engine.parse(
          '$cites\n\n[^a]: > [^b]: x\n    >\n    >     y\n\nend\n',
        );
        expect(_label(d, 4), _b);
        _noFailures(d);
      });
      test('the inner definition opens with a blank line, $cites', () {
        final MarkdownDocument d = _engine.parse(
          '$cites\n\n[^a]: > [^b]:\n    >     x\n\nend\n',
        );
        expect(_label(d, 2), 'b FootnoteSectionNode>FootnoteDefinitionNode');
        expect(_label(d, 3), 'b FootnoteSectionNode>FootnoteDefinitionNode');
        _noFailures(d);
      });
      test('nested definitions ending on the last line, $cites', () {
        final MarkdownDocument d = _engine.parse(
          '$cites\n\n[^a]: x\n\n    > [^b]: y\n',
        );
        expect(_label(d, 6), _b);
        _noFailures(d);
      });
      test('carve-out: an inner definition with no children, $cites', () {
        final MarkdownDocument d = _engine.parse(
          '$cites\n\n[^a]: > [^b]:\n\nend\n',
        );
        expect(
          _label(d, 3).split(' ').first,
          cites.startsWith('x') ? 'b' : 'a',
        );
        expect(_label(d, 2).split(' ').first, _label(d, 3).split(' ').first);
        _noFailures(d);
      });
      test('an outer definition with no children, $cites', () {
        final MarkdownDocument d = _engine.parse(
          '$cites\n\n[^a]: [^b]: inner\n    more\n',
        );
        for (final int l in <int>[2, 3, 4, 5]) {
          expect(_label(d, l), _b);
        }
        _noFailures(d);
      });
      test('an inner definition holding an empty alert, $cites', () {
        final MarkdownDocument d = _engine.parse(
          '$cites\n\n[^a]: > [^b]: > [!NOTE]\n\nend\n',
        );
        for (final int l in <int>[2, 3]) {
          expect(
            _label(d, l),
            'b FootnoteSectionNode>FootnoteDefinitionNode>AlertNode',
          );
        }
        _noFailures(d);
      });
      test(
        'carve-out: an inner definition holding only an empty quote, $cites',
        () {
          final MarkdownDocument d = _engine.parse(
            '$cites\n\n[^a]: > [^b]: >\n\nend\n',
          );
          expect(
            _label(d, 3).split(' ').first,
            cites.startsWith('x') ? 'b' : 'a',
          );
          expect(_label(d, 2).split(' ').first, _label(d, 3).split(' ').first);
          _noFailures(d);
        },
      );
    }
    for (final String cites in <String>[
      'x[^a] y[^b] z[^c]',
      'x[^a] z[^c] y[^b]',
      'y[^b] x[^a] z[^c]',
      'y[^b] z[^c] x[^a]',
      'z[^c] x[^a] y[^b]',
      'z[^c] y[^b] x[^a]',
    ]) {
      test('three deep on one line, $cites', () {
        final MarkdownDocument d = _engine.parse(
          '$cites\n\n[^a]: > [^b]: > [^c]: inner\n',
        );
        for (final int l in <int>[2, 3, 4]) {
          expect(
            _label(d, l),
            'c FootnoteSectionNode>FootnoteDefinitionNode>ParagraphNode',
          );
        }
        _noFailures(d);
      });
    }
    // The innermost definition holds nothing: no children, or only empty
    // block quotes, lists and items. The later-cited definition answers.
    for (final String form in <String>[
      '[^a]: > [^b]:',
      '[^a]: [^b]:',
      '[^a]: [^b]: >',
      '[^a]: > [^b]: >',
      '[^a]: > [^b]: -',
      '[^a]: > [^b]: 1.',
      '[^a]: > [^b]: > -',
    ]) {
      for (final String cites in <String>['x[^a] y[^b]', 'y[^b] x[^a]']) {
        test('carve-out: "$form", $cites', () {
          final MarkdownDocument d = _engine.parse('$cites\n\n$form\n\nend\n');
          final String later = cites.startsWith('x') ? 'b' : 'a';
          expect(_label(d, 3).split(' ').first, later);
          expect(_label(d, 2).split(' ').first, later);
          _noFailures(d);
        });
      }
    }
    for (final String cites in <String>[
      'x[^a] y[^b] z[^c]',
      'z[^c] y[^b] x[^a]',
    ]) {
      test('carve-out: "[^a]: > [^b]: > [^c]:", $cites', () {
        final MarkdownDocument d = _engine.parse(
          '$cites\n\n[^a]: > [^b]: > [^c]:\n\nend\n',
        );
        final String later = cites.startsWith('x') ? 'c' : 'a';
        expect(_label(d, 3).split(' ').first, later);
        expect(_label(d, 2).split(' ').first, later);
        _noFailures(d);
      });
    }
    test('a full tie makes one footnote pass per lookup', () {
      final MarkdownDocument d = _engine.parse(
        'y[^b] x[^a]\n\n[^a]: > [^b]: inner\n',
      );
      for (int l = 1; l <= 4; l++) {
        final (_, LineQueryWork w) = countLineQueryWork(
          () => d.blockPathAtLine(l),
        );
        expect(
          w.footnoteScans,
          lessThanOrEqualTo(1 + w.footnoteGapChecks),
          reason: 'L$l',
        );
      }
    });
  });
}
