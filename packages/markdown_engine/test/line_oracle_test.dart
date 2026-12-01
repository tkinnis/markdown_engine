// The line queries against a constructive generator: every line's expected
// block path, and every expected path's lines, come from the lines the
// generator wrote. Every query also stays inside the counted cost bound.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show LineQueryWork, countLineQueryWork;
import 'package:test/test.dart';

import 'support/line_cost.dart';
import 'support/line_generator.dart';
import 'support/line_oracle.dart';

const MarkdownEngine _engine = MarkdownEngine();

/// Asserts the counted bound on span reads for one blockPathAtLine call.
void expectPathCost(
  MarkdownDocument doc,
  List<MarkdownBlockNode> path,
  LineQueryWork w,
  String reason,
) {
  final int f = footnoteCount(doc);
  final int g = w.footnoteGapChecks;
  expect(
    w.childSpanReads,
    lessThanOrEqualTo(childReadBound(doc, path)),
    reason: '$reason: child reads',
  );
  expect(
    w.footnoteSpanReads,
    lessThanOrEqualTo((1 + g) * f),
    reason: '$reason: footnote reads',
  );
  expect(
    w.footnoteScans,
    lessThanOrEqualTo(1 + g),
    reason: '$reason: footnote scans',
  );
  expect(g, lessThanOrEqualTo(path.length + 1), reason: '$reason: gap levels');
}

List<String> _ids(List<MarkdownBlockNode> path) => <String>[
  for (final MarkdownBlockNode b in path) '${b.runtimeType}#${b.blockId}',
];

String _show(List<GNode> path) => path.join(' > ');

/// Checks every line of [g] parsed from [source]; returns the number of
/// lines checked.
int checkGenerated(GeneratedDocument g, String source, String tag) {
  final String label =
      '$tag ${source.replaceAll('\r', r'\r').replaceAll('\n', r'\n').replaceAll('\t', r'\t')}';
  final MarkdownDocument doc = _engine.parse(source);
  final GNode section = GNode('section');
  final String? shape = bindGenerated(g, doc, section);
  expect(shape, isNull, reason: '$label: generator shape');
  final LineOracle oracle = LineOracle(g, section);
  for (int line = 1; line <= g.lines.length; line++) {
    final List<GNode> want = oracle.pathAt(line);
    final (List<MarkdownBlockNode> got, LineQueryWork w) = countLineQueryWork(
      () => doc.blockPathAtLine(line),
    );
    final String why = '$label line $line: want ${_show(want)}';
    expect(
      _ids(got),
      equals(_ids(<MarkdownBlockNode>[for (final GNode n in want) n.actual!])),
      reason: why,
    );
    expectPathCost(doc, got, w, why);

    final List<MarkdownBlockNode> wantPath = <MarkdownBlockNode>[
      for (final GNode n in want) n.actual!,
    ];
    final GNode deepest = want.last;
    final int wantStart = identical(deepest, section)
        ? section.actual!.span.startLine
        : deepest.start;
    final int wantEnd = identical(deepest, section)
        ? section.actual!.span.endLine
        : deepest.end;
    final (int start, LineQueryWork w0) = countLineQueryWork(
      () => doc.lineOf(wantPath, 0),
    );
    final (int end, LineQueryWork w1) = countLineQueryWork(
      () => doc.lineOf(wantPath, 1),
    );
    expect(
      (start, end),
      equals((wantStart, wantEnd)),
      reason: '$why\nlineOf ${_show(want)}',
    );
    for (final LineQueryWork lw in <LineQueryWork>[w0, w1]) {
      expect(
        lw.childSpanReads,
        lessThanOrEqualTo(childReadBound(doc, wantPath) + runBound(wantPath)),
        reason: '$why\nlineOf reads',
      );
      expect(lw.footnoteSpanReads, 0, reason: '$why\nlineOf footnote reads');
    }
  }
  return g.lines.length;
}

void main() {
  group('tier 1: line queries against the constructive generator', () {
    for (final (int depth, int seeds, int base) in <(int, int, int)>[
      (3, 2000, 0),
      (4, 300, 100000),
    ]) {
      test(
        '$seeds documents up to depth $depth, LF, CRLF and tab prefixes',
        () {
          int lines = 0;
          for (int seed = base; seed < base + seeds; seed++) {
            final GeneratedDocument g = LineGenerator(
              seed,
              maxDepth: depth,
            ).document();
            for (final (bool crlf, bool tabs) in <(bool, bool)>[
              (false, false),
              (true, false),
              (false, true),
            ]) {
              // Each variant re-binds the generated tree, so take a fresh copy.
              final GeneratedDocument copy = LineGenerator(
                seed,
                maxDepth: depth,
              ).document();
              lines += checkGenerated(
                copy,
                copy.source(crlf: crlf, tabs: tabs),
                'seed $seed${crlf ? ' crlf' : ''}${tabs ? ' tabs' : ''}',
              );
            }
            expect(g.lines, isNotEmpty);
          }
          expect(lines, greaterThan(seeds * 3 * 5));
        },
      );
    }
  });
}
