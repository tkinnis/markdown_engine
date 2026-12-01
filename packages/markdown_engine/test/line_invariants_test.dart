// Line-query and rendered-text invariants over fuzzed documents, the repro
// seeds, and documents reached through incremental edits, streaming and
// reconcileBlockIds.
import 'dart:math';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

import 'support/fuzz_r11.dart' as r11;
import 'support/fuzz_r8.dart' as r8;
import 'support/line_invariants.dart';
import 'support/repro_seeds.dart';

const MarkdownEngine _engine = MarkdownEngine();
const IncrementalMarkdownParser _incremental = IncrementalMarkdownParser(
  engine: _engine,
);

/// Failures grouped by invariant, with the first example of each.
final class _Failures {
  final Map<String, int> counts = <String, int>{};
  final Map<String, String> first = <String, String>{};

  void addAll(Iterable<String> failures, String source) {
    for (final String f in failures) {
      final String kind = f.split(' ').first;
      counts[kind] = (counts[kind] ?? 0) + 1;
      first.putIfAbsent(kind, () => '$f\n  source: ${_escape(source)}');
    }
  }

  void check(MarkdownDocument doc, String label) {
    addAll(lineInvariantFailures(doc, label), doc.source);
    addAll(renderedTextFailures(doc, label), doc.source);
  }

  /// The failing kinds: every kind but the documented ones, which start
  /// with `~`.
  Map<String, int> get failing => <String, int>{
    for (final String k in counts.keys)
      if (!k.startsWith('~')) k: counts[k]!,
  };

  String describe() => <String>[
    for (final String k in counts.keys) '$k x${counts[k]}: ${first[k]}',
  ].join('\n');

  void expectNone() {
    if (counts.isNotEmpty) {
      // ignore: avoid_print
      print(describe());
    }
    expect(failing, isEmpty, reason: describe());
  }
}

String _escape(String s) =>
    s.replaceAll('\r', r'\r').replaceAll('\n', r'\n').replaceAll('\t', r'\t');

/// Parses [source] fresh, then walks it through [edits] edit steps by
/// incremental parsing and by reconcileBlockIds, and streams the last
/// version in random chunks, checking every document reached. Each
/// incremental document also answers as a fresh parse of its source does.
void _checkChain(
  _Failures failures,
  String source,
  String label,
  Random r,
  String Function(Random, String) mutate, {
  int edits = 3,
}) {
  MarkdownDocument prev = _engine.parse(source);
  failures.check(prev, '$label fresh');
  String cur = source;
  for (int e = 0; e < edits; e++) {
    final String next = mutate(r, cur);
    final MarkdownDocument inc = _incremental
        .parseIncremental(next, previousDocument: prev)
        .document;
    failures.check(inc, '$label inc$e');
    failures.addAll(
      freshParityFailures(inc, _engine.parse(next), '$label inc$e'),
      next,
    );
    failures.check(
      reconcileBlockIds(prev, _engine.parse(next)),
      '$label rec$e',
    );
    prev = inc;
    cur = next;
  }
  final StreamingMarkdownController stream = StreamingMarkdownController(
    engine: _engine,
  );
  int at = 0;
  MarkdownDocument streamed = stream.document;
  while (at < cur.length) {
    final int end = min(cur.length, at + 1 + r.nextInt(40));
    streamed = stream.append(cur.substring(at, end));
    at = end;
  }
  failures.check(streamed, '$label stream');
}

void main() {
  group('tier 2: line and rendered-text invariants', () {
    test('r8 fuzz: 1,500 documents, fresh and through edit chains', () {
      final _Failures failures = _Failures();
      for (int seed = 0; seed < 1500; seed++) {
        final Random r = Random(seed);
        _checkChain(failures, r8.doc(r), 'r8 seed $seed', r, r8.mutate);
      }
      failures.expectNone();
    });

    test('r11 fuzz: 1,500 documents, fresh and through edit chains', () {
      final _Failures failures = _Failures();
      for (int seed = 0; seed < 1500; seed++) {
        final Random r = Random(seed);
        _checkChain(failures, r11.doc(r), 'r11 seed $seed', r, r11.mutate);
      }
      failures.expectNone();
    });

    test('every repro seed and repro shape, fresh and edited', () {
      final _Failures failures = _Failures();
      int i = 0;
      for (final (String file, String source) in reproSeeds) {
        final Random r = Random(i++);
        _checkChain(failures, source, '$file #$i', r, r8.mutate, edits: 2);
      }
      for (final (String name, String Function(int) build) in reproShapes) {
        final int n = min(reproShapeDefaultN[name] ?? 20, 40);
        final Random r = Random(i++);
        _checkChain(failures, build(n), '$name n=$n', r, r8.mutate, edits: 1);
      }
      failures.expectNone();
    });
  });
}
