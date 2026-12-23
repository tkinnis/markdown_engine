// Retention gate for the query APIs: the heap after GC, read through the VM
// service, must not grow when documents are queried. The heap leaves out the
// VM's own objects for compiled code: the compiler works in the background
// for as long as the process runs, whatever the documents hold. Every code
// path is warmed first all the same, so that what a first call sets up is
// not counted either. Run on an idle host:
//
//   dart run --enable-vm-service=0 --enable-asserts \
//       tool/check_query_retention.dart
//
// Checks: eight guide documents queried then dropped, with and without
// footnotes, leave the heap within 1% of eight unqueried ones and every
// document and top-level block collected; a held document queried with the
// results dropped stays within 1% of the unqueried one, plus 4 bytes per
// CR on a CRLF source; a 151-version k56 history with 50 blockPathAtLine
// calls on each stays within 1%; sixty-four held HTML-heavy documents under
// MarkdownOptions() queried with the results dropped grow the heap by at
// most 1% of what the unqueried documents take. Exits 1 when a check fails.
import 'dart:developer';
import 'dart:io';
import 'dart:isolate' as iso;

import 'package:markdown_engine/markdown_engine.dart';
import 'package:vm_service/vm_service.dart';
import 'package:vm_service/vm_service_io.dart';

import 'src/benchmark_workloads.dart';

late VmService vm;
late String isolateId;

Map<String, int> lastByClass = <String, int>{};

/// The VM's classes for compiled code and what the compiler records about
/// it. They belong to no library, which tells them from a class of the same
/// name in a package.
const Set<String> compiledCodeClasses = <String>{
  'Code',
  'CodeSourceMap',
  'CompressedStackMaps',
  'Field',
  'ICData',
  'Instructions',
  'ObjectPool',
  'PcDescriptors',
};

bool isCompiledCode(ClassRef? type) =>
    (type?.library?.name ?? '').isEmpty &&
    compiledCodeClasses.contains(type?.name);

/// The bytes the isolate's objects take after a GC, without compiled code,
/// as the least of three readings.
Future<int> heap() async {
  int best = 1 << 62;
  for (int i = 0; i < 3; i++) {
    final AllocationProfile p = await vm.getAllocationProfile(
      isolateId,
      gc: true,
    );
    int bytes = 0;
    final Map<String, int> by = <String, int>{};
    for (final ClassHeapStats c in p.members!) {
      if (isCompiledCode(c.classRef)) {
        continue;
      }
      bytes += c.bytesCurrent ?? 0;
      by['${c.classRef?.library?.name}:${c.classRef?.name}'] =
          c.bytesCurrent ?? 0;
    }
    if (bytes < best) {
      best = bytes;
      lastByClass = by;
    }
  }
  return best;
}

/// [heap] read a second time, once the service response of the first, which
/// the isolate may still hold, is garbage.
Future<int> settledHeap() async {
  await heap();
  return heap();
}

void diff(Map<String, int> a, Map<String, int> b) {
  final List<MapEntry<String, int>> d =
      <MapEntry<String, int>>[
        for (final String k in <String>{...a.keys, ...b.keys})
          MapEntry<String, int>(k, (b[k] ?? 0) - (a[k] ?? 0)),
      ]..sort(
        (MapEntry<String, int> x, MapEntry<String, int> y) =>
            y.value.abs().compareTo(x.value.abs()),
      );
  for (final MapEntry<String, int> e in d.take(8)) {
    stdout.writeln('    ${e.key} ${e.value}');
  }
}

const MarkdownOptions guideOptions = MarkdownOptions(
  budgets: guide550KbBudgets,
);
const MarkdownEngine engine = MarkdownEngine(defaultOptions: guideOptions);

String guide(int k, {bool footnotes = false, bool crlf = false}) {
  // Each copy's blocks differ in content from every other copy's, so no
  // cache keyed by content can serve one copy from another.
  final StringBuffer b = StringBuffer('# Copy $k\n\n')
    ..write(
      buildGuide550KbDocument().replaceAllMapped(
        RegExp(r'\b([A-Za-z]{5,})\b'),
        (Match m) => '${m[1]}$k',
      ),
    );
  if (footnotes) {
    for (int i = 0; i < 300; i++) {
      b.write(
        '\nCitation $i of copy $k[^f${(i * 7) % 300}].\n\n[^f$i]: Footnote $i body.\n',
      );
    }
  }
  final String s = b.toString();
  return crlf ? s.replaceAll('\n', '\r\n') : s;
}

int lineCount(String s) => '\n'.allMatches(s).length + 1;

/// Every query the spec names on [d]: each top-level renderedTextOf, every
/// 10th line's blockPathAtLine and a lineOf on each answer. Results are
/// dropped.
@pragma('vm:never-inline')
int query(MarkdownDocument d, int lines) {
  int sink = 0;
  for (final MarkdownBlockNode b in d.blocks) {
    sink += d.renderedTextOf(b).length;
  }
  for (int l = 1; l <= lines; l += 10) {
    sink += d.lineOf(d.blockPathAtLine(l));
  }
  return sink;
}

/// HTML-heavy copy [k], under default options. Each copy's blocks differ in
/// content from every other copy's, so no cache keyed by content can serve
/// one copy from another.
String htmlHeavy(int k) => buildHtmlHeavyReadmeDocument().replaceAllMapped(
  RegExp(r'\b([A-Za-z]{5,})\b'),
  (Match m) => '${m[1]}$k',
);

/// Every rendered-text query on an HTML-heavy document [d] under default
/// options: each top-level renderedTextOf and a rendered toPlainText. Results
/// are dropped.
@pragma('vm:never-inline')
int queryHtmlHeavy(MarkdownDocument d) {
  int sink = 0;
  for (final MarkdownBlockNode b in d.blocks) {
    sink += d.renderedTextOf(b).length;
  }
  sink += d.toPlainText(style: MarkdownTextStyle.rendered).length;
  return sink;
}

@pragma('vm:never-inline')
List<WeakReference<Object>> dropped(bool queried, bool footnotes, int base) {
  final List<WeakReference<Object>> weak = <WeakReference<Object>>[];
  for (int k = 0; k < 8; k++) {
    final String src = guide(base + k, footnotes: footnotes);
    final MarkdownDocument d = engine.parse(src);
    if (queried) query(d, lineCount(src));
    weak.add(WeakReference<Object>(d));
    for (final MarkdownBlockNode b in d.blocks) {
      weak.add(WeakReference<Object>(b));
    }
  }
  return weak;
}

final List<String> failures = <String>[];

void check(String name, int value, int limit, String detail) {
  final bool ok = value <= limit;
  stdout.writeln('${ok ? 'PASS' : 'FAIL'} $name: $detail');
  if (!ok) failures.add(name);
}

String mb(int b) => '${(b / 1e6).toStringAsFixed(3)} MB';

Future<void> main(List<String> args) async {
  final ServiceProtocolInfo info = await Service.getInfo();
  final Uri http = info.serverUri!;
  vm = await vmServiceConnectUri(
    http.replace(scheme: 'ws', path: '${http.path}ws').toString(),
  );
  isolateId = Service.getIsolateId(iso.Isolate.current)!;

  // Warm every path.
  for (final bool fn in <bool>[false, true]) {
    final String w = guide(99, footnotes: fn, crlf: fn);
    final MarkdownDocument d = engine.parse(w);
    query(d, lineCount(w));
    d.sourceOffsetOf(100);
  }

  // 1. Eight guide documents queried then dropped, against unqueried ones.
  for (final bool fn in <bool>[false, true]) {
    // One full queried round first, so the measured rounds run optimized
    // code compiled before either is measured.
    dropped(true, fn, 100);
    dropped(false, fn, 200);
    final int base0 = await heap();
    List<WeakReference<Object>>? plain = dropped(false, fn, 300);
    final int plainCount = plain.length;
    await heap();
    int alive = plain
        .where((WeakReference<Object> w) => w.target != null)
        .length;
    plain = null;
    final int plainHeap = await heap();
    final Map<String, int> plainBy = lastByClass;
    List<WeakReference<Object>>? asked = dropped(true, fn, 400);
    final int askedCount = asked.length;
    await heap();
    alive += asked.where((WeakReference<Object> w) => w.target != null).length;
    asked = null;
    final int askedHeap = await heap();
    diff(plainBy, lastByClass);
    check(
      'dropped${fn ? '+footnotes' : ''}',
      (askedHeap - plainHeap).abs(),
      plainHeap ~/ 100,
      'start ${mb(base0)}, unqueried ${mb(plainHeap)}, queried ${mb(askedHeap)} '
          '(${((askedHeap - plainHeap) / plainHeap * 100).toStringAsFixed(2)}%)',
    );
    check(
      'dropped${fn ? '+footnotes' : ''} weak references',
      alive,
      0,
      '$alive of ${askedCount + plainCount} still alive',
    );
  }

  // 2. A held document, queried, results dropped.
  for (final bool crlf in <bool>[false, true]) {
    final String src = guide(50, footnotes: true, crlf: crlf);
    final MarkdownDocument held = engine.parse(src);
    final int h0 = await heap();
    query(held, lineCount(src));
    if (crlf) held.sourceOffsetOf(src.length ~/ 2);
    final int h1 = await heap();
    final int crs = crlf ? '\r\n'.allMatches(src).length : 0;
    check(
      'held${crlf ? ' crlf' : ''}',
      h1 - h0,
      4 * crs + h0 ~/ 100,
      'unqueried ${mb(h0)}, queried ${mb(h1)}, CR allowance ${mb(4 * crs)} '
          '(${((h1 - h0) / h0 * 100).toStringAsFixed(2)}%)',
    );
    if (held.blocks.isEmpty) stdout.writeln('unreachable');
  }

  // 3. The k56 history: one full parse and 150 one-character versions.
  final K56EditFixture k56 = buildK56DocumentFixture();
  const IncrementalMarkdownParser inc = IncrementalMarkdownParser(
    engine: MarkdownEngine(),
  );
  final List<MarkdownDocument> history = <MarkdownDocument>[
    const MarkdownEngine().parse(k56.baseSource),
  ];
  String cur = k56.baseSource;
  for (int v = 0; v < 150; v++) {
    cur =
        '${cur.substring(0, k56.editStartOffset)}s${cur.substring(k56.editStartOffset)}';
    history.add(
      inc.parseIncremental(cur, previousDocument: history.last).document,
    );
  }
  await heap();
  final int k0 = await heap();
  for (final MarkdownDocument d in history) {
    final int n = lineCount(d.source);
    for (int i = 0; i < 50; i++) {
      d.blockPathAtLine(1 + (i * 97) % n);
    }
  }
  final int k1 = await heap();
  check(
    'k56 history',
    k1 - k0,
    k0 ~/ 100,
    '${history.length} versions, unqueried ${mb(k0)}, queried ${mb(k1)} '
        '(${((k1 - k0) / k0 * 100).toStringAsFixed(2)}%)',
  );

  // 4. Sixty-four held HTML-heavy documents under MarkdownOptions(), queried,
  // results dropped, against the heap the unqueried documents take. The VM's
  // own tables grow by a fixed amount when the queries run, whatever the
  // number of documents, so the documents are many enough for that amount to
  // stay well under the limit. Four
  // rounds over sixteen other copies run first, here rather than with the
  // warm-up above, so the measured round runs code the compiler optimized
  // after the earlier checks.
  for (int r = 0; r < 4; r++) {
    for (int k = 100; k < 116; k++) {
      queryHtmlHeavy(const MarkdownEngine().parse(htmlHeavy(k)));
    }
  }
  final int hb = await settledHeap();
  final List<MarkdownDocument> heldHtml = <MarkdownDocument>[
    for (int k = 0; k < 64; k++) const MarkdownEngine().parse(htmlHeavy(k)),
  ];
  final int hh0 = await settledHeap();
  for (final MarkdownDocument d in heldHtml) {
    queryHtmlHeavy(d);
  }
  final int hh1 = await settledHeap();
  check(
    'held html-heavy',
    hh1 - hh0,
    (hh0 - hb) ~/ 100,
    'documents ${mb(hh0 - hb)}, growth when queried ${mb(hh1 - hh0)} '
        '(${((hh1 - hh0) / (hh0 - hb) * 100).toStringAsFixed(2)}%)',
  );
  if (heldHtml.isEmpty) stdout.writeln('unreachable');

  await vm.dispose();
  stdout.writeln(
    failures.isEmpty
        ? 'RETENTION PASS'
        : 'RETENTION FAIL ${failures.join(', ')}',
  );
  exit(failures.isEmpty ? 0 : 1);
}
