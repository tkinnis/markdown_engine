// Budget gate for the query APIs (blockPathAtLine, lineOf, renderedTextOf,
// find over rendered text, rendered toPlainText). Run AOT on an idle host:
//
//   dart compile exe tool/benchmark_new_api.dart -o build/benchmark_new_api
//   build/benchmark_new_api
//
// Budgets: 50 µs per call at p99, the first call on a fresh document
// version included at the same percentile; shuffled footnotes at F=5,000
// are judged per line class at a median of 100 µs and a p99 of 150 µs, and
// F=20,000 by its ratio to F=5,000 (at most 4.5x); renderedTextOf over
// every top-level block at most 0.8x a full parse, fresh and after an edit,
// and on an HTML-heavy document under MarkdownOptions() at most 1.0x a
// MarkdownOptions(resolveHtml: true) parse; find at most 1x a parse;
// rendered toPlainText at most 0.65x a parse. Exits 1 when a budget is
// missed.
import 'dart:io';
import 'dart:math';

import 'package:markdown_engine/markdown_engine.dart';

import 'src/benchmark_workloads.dart';

const MarkdownOptions guideOptions = MarkdownOptions(
  budgets: guide550KbBudgets,
);
const MarkdownOptions bigOptions = MarkdownOptions(
  budgets: MarkdownBudgets(
    maxInputLength: 4000000,
    maxBlocks: 400000,
    maxTokens: 4000000,
    maxOutputBytes: 33554432,
  ),
);
const MarkdownEngine guideEngine = MarkdownEngine(defaultOptions: guideOptions);
const MarkdownEngine bigEngine = MarkdownEngine(defaultOptions: bigOptions);

int sink = 0;
final List<String> rows = <String>[];
final List<String> failures = <String>[];

double median(List<double> xs) {
  final List<double> s = List<double>.of(xs)..sort();
  return s[s.length ~/ 2];
}

double pct(List<double> xs, double p) {
  final List<double> s = List<double>.of(xs)..sort();
  return s[min(s.length - 1, (s.length * p).floor())];
}

int lines(String s) => '\n'.allMatches(s).length + 1;

/// Times blockPathAtLine and lineOf per call over [sample] lines of
/// [source] (steady state), and the first call on 25 fresh versions.
void lineRow(
  String name,
  String source,
  List<int> sample,
  MarkdownDocument Function() freshVersion,
  MarkdownEngine engine, {
  bool gated = true,
}) {
  final MarkdownDocument doc = engine.parse(source);
  // Warm.
  for (int r = 0; r < 3; r++) {
    for (final int l in sample) {
      sink += doc.lineOf(doc.blockPathAtLine(l));
    }
  }
  final List<double> path = <double>[];
  final List<double> back = <double>[];
  final Stopwatch sw = Stopwatch();
  for (int r = 0; r < 5; r++) {
    for (final int l in sample) {
      sw
        ..reset()
        ..start();
      final List<MarkdownBlockNode> p = doc.blockPathAtLine(l);
      sw.stop();
      path.add(sw.elapsedTicks * 1e6 / sw.frequency);
      sw
        ..reset()
        ..start();
      sink += doc.lineOf(p);
      sw.stop();
      back.add(sw.elapsedTicks * 1e6 / sw.frequency);
    }
  }
  final List<double> first = <double>[];
  final Random rnd = Random(1);
  for (int v = 0; v < 25; v++) {
    final MarkdownDocument fresh = freshVersion();
    final int l = sample[rnd.nextInt(sample.length)];
    sw
      ..reset()
      ..start();
    final List<MarkdownBlockNode> p = fresh.blockPathAtLine(l);
    sink += fresh.lineOf(p);
    sw.stop();
    first.add(sw.elapsedTicks * 1e6 / sw.frequency);
  }
  // 50 µs per call at p99, the first call on a fresh version included.
  final double worst = max(
    max(pct(path, 0.99), pct(back, 0.99)),
    pct(first, 0.99),
  );
  final bool ok = worst <= 50;
  if (gated && !ok) failures.add(name);
  rows.add(
    '${gated ? (ok ? 'PASS' : 'FAIL') : 'INFO'} line $name: blockPathAtLine p50 ${median(path).toStringAsFixed(2)} p99 ${pct(path, 0.99).toStringAsFixed(2)} max ${path.reduce(max).toStringAsFixed(1)} µs; '
    'lineOf p50 ${median(back).toStringAsFixed(2)} p99 ${pct(back, 0.99).toStringAsFixed(2)} µs; '
    'first call on a fresh version (path + lineOf) p50 ${median(first).toStringAsFixed(2)} p99 ${pct(first, 0.99).toStringAsFixed(2)} µs; '
    '${sample.length} lines',
  );
}

/// F=5,000 shuffled footnotes, every line, by line class: a median of
/// 100 µs and a p99 of 150 µs per call, for each class and for all lines,
/// the first call on a fresh version included.
void footnoteRow(String source) {
  final List<String> ls = source.split('\n');
  String classOf(int l) {
    final String t = ls[l - 1];
    if (t.startsWith('Paragraph')) return 'paragraph';
    if (t.startsWith('[^')) return 'footnote definition';
    final String next = l < ls.length ? ls[l] : '';
    if (next.startsWith('[^')) return 'gap before a footnote definition';
    return 'gap before a paragraph';
  }

  final MarkdownDocument doc = bigEngine.parse(source);
  final int n = ls.length;
  for (int l = 1; l <= n; l++) {
    sink += doc.lineOf(doc.blockPathAtLine(l));
  }
  final Map<String, List<double>> path = <String, List<double>>{};
  final Map<String, List<double>> back = <String, List<double>>{};
  final Stopwatch sw = Stopwatch();
  for (int r = 0; r < 3; r++) {
    for (int l = 1; l <= n; l++) {
      final String c = classOf(l);
      sw
        ..reset()
        ..start();
      final List<MarkdownBlockNode> p = doc.blockPathAtLine(l);
      sw.stop();
      (path[c] ??= <double>[]).add(sw.elapsedTicks * 1e6 / sw.frequency);
      sw
        ..reset()
        ..start();
      sink += doc.lineOf(p);
      sw.stop();
      (back[c] ??= <double>[]).add(sw.elapsedTicks * 1e6 / sw.frequency);
    }
  }
  // First call on a fresh version, 25 versions per class.
  final Map<String, List<double>> first = <String, List<double>>{};
  final Random rnd = Random(3);
  String fv = source;
  for (final String c in path.keys) {
    final List<int> lines = <int>[
      for (int l = 1; l <= n; l++)
        if (classOf(l) == c) l,
    ];
    for (int v = 0; v < 25; v++) {
      fv = 'x$fv';
      final MarkdownDocument fresh = bigEngine.parse(fv);
      final int l = lines[rnd.nextInt(lines.length)];
      sw
        ..reset()
        ..start();
      sink += fresh.lineOf(fresh.blockPathAtLine(l));
      sw.stop();
      (first[c] ??= <double>[]).add(sw.elapsedTicks * 1e6 / sw.frequency);
    }
  }
  void report(String c, List<double> p, List<double> b, List<double> fc) {
    final bool ok =
        median(p) <= 100 &&
        pct(p, 0.99) <= 150 &&
        pct(b, 0.99) <= 150 &&
        median(fc) <= 100 &&
        pct(fc, 0.99) <= 150;
    if (!ok) failures.add('footnotes F=5000 $c');
    rows.add(
      '${ok ? 'PASS' : 'FAIL'} line footnotes F=5000 shuffled, $c (${p.length ~/ 3} lines): '
      'blockPathAtLine p50 ${median(p).toStringAsFixed(2)} p99 ${pct(p, 0.99).toStringAsFixed(2)} max ${p.reduce(max).toStringAsFixed(1)} µs; '
      'lineOf p50 ${median(b).toStringAsFixed(2)} p99 ${pct(b, 0.99).toStringAsFixed(2)} µs; '
      'first call on a fresh version p50 ${median(fc).toStringAsFixed(2)} p99 ${pct(fc, 0.99).toStringAsFixed(2)} µs '
      '(budget p50 100, p99 150)',
    );
  }

  for (final String c in path.keys) {
    report(c, path[c]!, back[c]!, first[c]!);
  }
  report(
    'all lines',
    <double>[for (final List<double> x in path.values) ...x],
    <double>[for (final List<double> x in back.values) ...x],
    <double>[for (final List<double> x in first.values) ...x],
  );
}

double timeMedian(void Function() f, {int runs = 31}) {
  for (int i = 0; i < 5; i++) {
    f();
  }
  final List<double> t = <double>[];
  final Stopwatch sw = Stopwatch();
  for (int i = 0; i < runs; i++) {
    sw
      ..reset()
      ..start();
    f();
    sw.stop();
    t.add(sw.elapsedTicks * 1e6 / sw.frequency);
  }
  return median(t);
}

String footnotes(int f) {
  final List<int> perm = List<int>.generate(f, (int i) => i)
    ..shuffle(Random(7));
  final StringBuffer b = StringBuffer();
  for (int i = 0; i < f; i++) {
    b
      ..write('Paragraph $i cites a note[^a${perm[i]}] with some words.\n\n')
      ..write('[^a$i]: Note $i body text.\n\n');
  }
  return b.toString();
}

void main() {
  const IncrementalMarkdownParser guideInc = IncrementalMarkdownParser(
    engine: guideEngine,
  );
  const IncrementalMarkdownParser bigInc = IncrementalMarkdownParser(
    engine: bigEngine,
  );

  // Guide: every 50th line; fresh versions by a one-character edit at the top.
  final String guide = buildGuide550KbDocument();
  final int gl = lines(guide);
  final MarkdownDocument guideDoc = guideEngine.parse(guide);
  String gv = guide;
  MarkdownDocument gPrev = guideDoc;
  lineRow(
    'guide550 (every 50th line)',
    guide,
    <int>[for (int l = 1; l <= gl; l += 50) l],
    () {
      gv = 'x$gv';
      gPrev = guideInc.parseIncremental(gv, previousDocument: gPrev).document;
      return gPrev;
    },
    guideEngine,
  );

  // K56.
  final K56EditFixture k56 = buildK56DocumentFixture();
  final int kl = lines(k56.baseSource);
  String kv = k56.baseSource;
  MarkdownDocument kPrev = bigEngine.parse(kv);
  lineRow('k56', k56.baseSource, <int>[for (int l = 1; l <= kl; l += 25) l], () {
    kv =
        '${kv.substring(0, k56.editStartOffset)}s${kv.substring(k56.editStartOffset)}';
    kPrev = bigInc.parseIncremental(kv, previousDocument: kPrev).document;
    return kPrev;
  }, bigEngine);

  // An alert holding 4,000 list items, first call after a one-character edit.
  final String alert =
      '> [!NOTE]\n${List<String>.generate(4000, (int i) => '> - item $i text\n').join()}';
  String av = alert;
  MarkdownDocument aPrev = bigEngine.parse(av);
  lineRow(
    'alert with 4,000 items, after a one-character edit',
    alert,
    <int>[for (int l = 1; l <= 4001; l += 20) l],
    () {
      av = av.replaceFirst('item 7 text', 'item 7 texts');
      aPrev = bigInc.parseIncremental(av, previousDocument: aPrev).document;
      return aPrev;
    },
    bigEngine,
  );

  // Term + 4,000 definitions.
  final String defs =
      'Term\n${List<String>.generate(4000, (int i) => ': definition $i\n').join()}';
  String dv = defs;
  lineRow(
    'Term + 4,000 definitions',
    defs,
    <int>[for (int l = 1; l <= 4001; l += 20) l],
    () {
      dv = 'x$dv';
      return bigEngine.parse(dv);
    },
    bigEngine,
  );

  // Nested lists at N=2,000.
  final String nested =
      '- top\n  - mid\n${List<String>.generate(2000, (int i) => '    - leaf *$i* text\n').join()}';
  String nv = nested;
  MarkdownDocument nPrev = bigEngine.parse(nv);
  lineRow(
    'nested lists, N=2,000',
    nested,
    <int>[for (int l = 1; l <= 2002; l += 10) l],
    () {
      nv = nv.replaceFirst('leaf *5* text', 'leaf *5* texts');
      nPrev = bigInc.parseIncremental(nv, previousDocument: nPrev).document;
      return nPrev;
    },
    bigEngine,
  );

  // Shuffled footnotes, F=5,000 and F=20,000.
  final Map<int, double> fnCost = <int, double>{};
  for (final int f in <int>[5000, 20000]) {
    final String src = footnotes(f);
    final int fl = lines(src);
    final List<int> sample = <int>[
      for (int l = 1; l <= fl; l += (fl ~/ 200)) l,
    ];
    String fv = src;
    if (f == 5000) {
      footnoteRow(src);
    } else {
      // Judged by the ratio to F=5,000 only.
      lineRow(
        'footnotes F=$f shuffled (ratio row only)',
        src,
        sample,
        () {
          fv = 'x$fv';
          return bigEngine.parse(fv);
        },
        bigEngine,
        gated: false,
      );
    }
    final MarkdownDocument d = bigEngine.parse(src);
    fnCost[f] =
        timeMedian(() {
          for (final int l in sample) {
            sink += d.lineOf(d.blockPathAtLine(l));
          }
        }, runs: 15) /
        sample.length;
  }
  final double fnRatio = fnCost[20000]! / fnCost[5000]!;
  final bool fnOk = fnRatio <= 4.5;
  if (!fnOk) failures.add('F ratio');
  rows.add(
    '${fnOk ? 'PASS' : 'FAIL'} footnotes F=20,000 / F=5,000 per call: ${fnCost[20000]!.toStringAsFixed(2)} / ${fnCost[5000]!.toStringAsFixed(2)} µs = ${fnRatio.toStringAsFixed(2)}x (limit 4.5x)',
  );

  // Ratios to a full parse of the guide.
  final double parse = timeMedian(
    () => sink += guideEngine.parse(guide).blocks.length,
  );
  final MarkdownDocument shifted = guideInc
      .parseIncremental('x$guide', previousDocument: guideDoc)
      .document;
  double allTop(MarkdownDocument d) => timeMedian(() {
    for (final MarkdownBlockNode b in d.blocks) {
      sink += d.renderedTextOf(b).length;
    }
  });
  final double rFresh = allTop(guideDoc) / parse;
  final double rShift = allTop(shifted) / parse;
  final RegExp pattern = RegExp('engineering', caseSensitive: false);
  final double find =
      timeMedian(() {
        for (final MarkdownBlockNode b in guideDoc.blocks) {
          final MarkdownRenderedText t = guideDoc.renderedTextOf(b);
          for (final Match m in pattern.allMatches(t.text)) {
            sink += m.start;
          }
        }
      }) /
      parse;
  final double plain =
      timeMedian(
        () => sink += guideDoc
            .toPlainText(style: MarkdownTextStyle.rendered)
            .length,
      ) /
      parse;
  void ratio(String name, double r, double limit) {
    final bool ok = r <= limit;
    if (!ok) failures.add(name);
    rows.add(
      '${ok ? 'PASS' : 'FAIL'} $name: ${r.toStringAsFixed(3)}x a parse (limit ${limit}x)',
    );
  }

  rows.add(
    'guide550 full parse: ${parse.toStringAsFixed(0)} µs (median of 31, AOT)',
  );
  ratio('renderedTextOf, every top-level block, fresh parse', rFresh, 0.8);
  ratio(
    'renderedTextOf, every top-level block, after a one-character edit at the top',
    rShift,
    0.8,
  );
  ratio('find (renderedTextOf + RegExp over the top-level blocks)', find, 1.0);
  ratio('rendered toPlainText, whole document', plain, 0.65);

  final String htmlHeavy = buildHtmlHeavyReadmeDocument();
  const MarkdownEngine defaultEngine = MarkdownEngine();
  const MarkdownEngine resolvedHtmlEngine = MarkdownEngine(
    defaultOptions: MarkdownOptions(resolveHtml: true),
  );
  final double htmlHeavyResolvedParse = timeMedian(
    () => sink += resolvedHtmlEngine.parse(htmlHeavy).blocks.length,
  );
  final MarkdownDocument htmlHeavyDoc = defaultEngine.parse(htmlHeavy);
  final double rHtmlHeavy = allTop(htmlHeavyDoc) / htmlHeavyResolvedParse;
  rows.add(
    'htmlHeavy resolveHtml full parse: ${htmlHeavyResolvedParse.toStringAsFixed(0)} µs (median of 31, AOT)',
  );
  ratio(
    'renderedTextOf, every top-level block, HTML-heavy document, MarkdownOptions()',
    rHtmlHeavy,
    1.0,
  );

  rows.forEach(stdout.writeln);
  stdout.writeln(
    failures.isEmpty ? 'NEWAPI PASS' : 'NEWAPI FAIL ${failures.join(', ')}',
  );
  if (sink == 42) {
    stdout.writeln('');
  }
  exit(failures.isEmpty ? 0 : 1);
}
