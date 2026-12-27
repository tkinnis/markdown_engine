// Raw HTML lists inside ten lists of their kind (`MarkdownListNesting.github`
// under `resolveHtml`), against HTML recorded from GitHub's file view.
//
// Each test names the mutation that fails it.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/document.dart' show documentRunIndex;
import 'package:test/test.dart';

import 'support/streamed_table_oracle.dart' show finishedDocumentDifference;

const MarkdownEngine _engine = MarkdownEngine();
const MarkdownOptions _github = MarkdownOptions.github();

/// A bullet list whose items `1` to `[levels] - 1` nest one in the next, and
/// whose list [levels] deep holds [items].
///
/// The lists are numbered ones when [marker] is `1. `.
String _deep(List<String> items, {int levels = 10, String marker = '- '}) {
  final StringBuffer out = StringBuffer();
  final String step = ' ' * marker.length;
  for (int i = 1; i < levels; i++) {
    out.writeln('${step * (i - 1)}$marker$i');
  }
  final String indent = step * (levels - 1);
  for (final String item in items) {
    out.writeln('$indent$marker${item.replaceAll('\n', '\n$indent$step')}');
  }
  return out.toString();
}

/// What [html] holds inside the item `8`, up to the end of its list.
String _insideEighth(String html) {
  final int start = html.indexOf('<li>8\n') + '<li>8\n'.length;
  final int end = html.indexOf('\n</ul>\n</li>\n</ul>', start);
  return html.substring(start, end + '\n</ul>'.length);
}

const String _raw = '<ul><li>11a</li></ul>';

/// A document, and what GitHub writes inside its item `8`.
typedef _Case = ({String name, String source, String inside});

final List<_Case> _cases = <_Case>[
  (
    name: 'in a paragraph',
    source: _deep(<String>['p $_raw after', 'next']),
    inside:
        '<ul>\n<li>9\n<ul>\n<li>p </li><li>11a</li> after\n<li>next</li>\n'
        '</ul>',
  ),
  (
    name: 'in a heading',
    source: _deep(<String>['# H $_raw after', 'next']),
    inside:
        '<ul>\n<li>9\n<ul>\n<li>\n<h1>H <li>11a</li> after</h1>\n</li>\n'
        '<li>next</li>\n</ul>',
  ),
  (
    name: 'in a block quote',
    source: _deep(<String>['> p $_raw after', 'next']),
    inside:
        '<ul>\n<li>9\n<ul>\n<li>\n<blockquote>\n<p>p </p><li>11a</li> after'
        '<p></p>\n</blockquote>\n</li>\n<li>next</li>\n</ul>',
  ),
  (
    name: 'as an HTML block',
    source: _deep(<String>[_raw, 'next']),
    inside:
        '<ul>\n<li>9\n<ul>\n<li>\n</li><li>11a</li>\n\n<li>next</li>\n</ul>',
  ),
  (
    name: 'in a div of an HTML block',
    source: _deep(<String>['<div>$_raw</div>', 'next']),
    inside:
        '<ul>\n<li>9\n<ul>\n<li>\n<div></div></li><li>11a</li>\n\n'
        '<li>next</li>\n</ul>',
  ),
  (
    name: 'two deep in a paragraph of the ninth list',
    source: _deep(<String>[
      'p <ul><li>10a$_raw</li></ul> after',
      'next',
    ], levels: 9),
    inside:
        '<ul>\n<li>p <ul><li>10a</li><li>11a</li></ul> after</li>\n'
        '<li>next</li>\n</ul>',
  ),
  (
    name: 'of the other kind',
    source: _deep(<String>['p <ol><li>11a</li></ol> after', 'next']),
    inside:
        '<ul>\n<li>9\n<ul>\n<li>p <ol><li>11a</li></ol> after</li>\n'
        '<li>next</li>\n</ul>',
  ),
];

/// [_cases] and the documents that end where the lists do, each alone and
/// inside an element the whole document stands in.
Iterable<({String name, String source})> get _documents sync* {
  final String headingThenLists = _deep(<String>[
    '# H $_raw after',
    'next',
    '10b\n- 11b',
  ]);
  for (final ({String name, String source}) d
      in <({String name, String source})>[
        for (final _Case c in _cases) (name: c.name, source: c.source),
        (name: 'before a Markdown list', source: headingThenLists),
        (
          name: 'in a paragraph with a Markdown list after it',
          source: _deep(<String>['p $_raw after\n- 11b', 'next']),
        ),
      ]) {
    yield d;
    yield (
      name: '${d.name}, all inside an element',
      source: '<em>\n\n${d.source}\n</em>\n',
    );
    yield (
      name: '${d.name}, between paragraphs',
      source: 'a\n\n${d.source}\nz\n',
    );
  }
}

void main() {
  group('a raw list inside ten lists draws as GitHub draws it', () {
    // Mutations: let a block that started an over-deep list stand for its
    // own node in `_settleLeaf` (paragraph and heading red) or in
    // `feedHtmlBlock` (HTML block red); drop the replay after the tags go
    // (every case but the other kind red); count the kinds together (the
    // other kind red).
    for (final _Case c in _cases) {
      test(c.name, () {
        expect(
          _insideEighth(
            _engine.parse(c.source, options: _github).toHtml(),
          ).replaceAll(RegExp(' (?:id|dir)="[^"]*"'), ''),
          c.inside,
        );
      });

      test('${c.name}, all inside an element', () {
        expect(
          _insideEighth(
            _engine
                .parse('<em>\n\n${c.source}\n</em>\n', options: _github)
                .toHtml(),
          ).replaceAll(RegExp(' (?:id|dir)="[^"]*"'), ''),
          c.inside,
        );
      });
    }

    // Mutation: put the Markdown item back inside the item before it.
    test('the items of a Markdown list after it join the tenth list', () {
      final String html = _engine
          .parse(
            _deep(<String>['p $_raw after\n- 11b', 'next']),
            options: _github,
          )
          .toHtml();
      expect(
        _insideEighth(html),
        '<ul>\n<li>9\n<ul>\n<li>p </li><li>11a</li> after\n<li>11b</li>\n'
        '<li>next</li>\n</ul>',
      );
    });
  });

  // Mutation: walk each fragment of a split block alone in `_nestItem` (red:
  // the parse throws a RangeError, or writes the heading's text twice).
  test('a split heading before an over-deep Markdown list keeps its parts', () {
    final String source = _deep(<String>['# H $_raw after', '10b\n- 11b']);
    for (final String document in <String>[
      source,
      '<em>\n\n$source\n</em>\n',
    ]) {
      final String html = _engine.parse(document, options: _github).toHtml();
      const String id = ' id="user-content-h-11a-after"';
      expect(html, contains('<h1$id>'));
      final String drawn = html.replaceAll(id, '');
      for (final String text in <String>['H ', ' after', '10b', '11a', '11b']) {
        expect(text.allMatches(drawn), hasLength(1), reason: text);
      }
    }
  });

  // Mutation: count only bullet lists in `_homeDepth` (red: the raw item
  // stays inside the tenth list's item).
  test('ten numbered lists flatten a raw numbered list', () {
    final String source = _deep(<String>[
      '# H <ol><li>11a</li></ol> after',
      'p <ol><li>11b</li></ol> after',
      '<ol><li>11c</li></ol>',
      'p <ul><li>11d</li></ul> after',
    ], marker: '1. ');
    for (final String document in <String>[
      source,
      '<em>\n\n$source\n</em>\n',
    ]) {
      expect(
        _engine
            .parse(document, options: _github)
            .toHtml()
            .replaceAll(RegExp(' (?:id|dir)="[^"]*"'), ''),
        contains(
          '<li>9\n<ol>\n<li>\n<h1>H <li>11a</li> after</h1>\n</li>\n'
          '<li>p </li><li>11b</li> after\n'
          '<li>\n</li><li>11c</li>\n\n'
          '<li>p <ul><li>11d</li></ul> after</li>\n</ol>',
        ),
      );
    }
  });

  group('one rule for every way to a document', () {
    for (final ({String name, String source}) d in _documents) {
      // Mutation: end a run inside an item the rule moves in `_homeDepth`.
      test('${d.name}: a stream finishes as a full parse', () {
        final MarkdownDocument full = _engine.parse(d.source, options: _github);
        for (final int size in const <int>[1, 7]) {
          final StreamingMarkdownController controller =
              StreamingMarkdownController(engine: _engine, options: _github);
          for (int i = 0; i < d.source.length; i += size) {
            controller.append(
              d.source.substring(
                i,
                i + size < d.source.length ? i + size : d.source.length,
              ),
            );
          }
          expect(
            finishedDocumentDifference(controller.finish(), full),
            isEmpty,
            reason: 'chunks of $size',
          );
        }
      });

      // Mutation: keep a resumed run's snapshots past an over-deep list.
      test('${d.name}: an edit of any line equals a full parse', () {
        for (
          int at = d.source.indexOf('\n');
          at >= 0;
          at = d.source.indexOf('\n', at + 1)
        ) {
          final MarkdownDocument before = _engine.parse(
            d.source,
            options: _github,
          );
          final String typed = d.source.replaceRange(at, at, 'x');
          final MarkdownDocument after =
              const IncrementalMarkdownParser(engine: _engine)
                  .parseIncremental(
                    typed,
                    previousDocument: before,
                    editStartOffset: at,
                    editOldEndOffset: at,
                    editNewEndOffset: at + 1,
                    options: _github,
                  )
                  .document;
          final MarkdownDocument full = _engine.parse(typed, options: _github);
          expect(after.toHtml(), full.toHtml(), reason: 'typed at $at');
          expect(
            finishedDocumentDifference(
              const IncrementalMarkdownParser(engine: _engine)
                  .parseIncremental(
                    d.source,
                    previousDocument: after,
                    editStartOffset: at,
                    editOldEndOffset: at + 1,
                    editNewEndOffset: at,
                    options: _github,
                  )
                  .document,
              before,
            ),
            isEmpty,
            reason: 'removed at $at',
          );
        }
      });
    }
  });

  // Mutation: in `recomputeSlugsAndOutline`, return the rebuilt block without
  // `carryRunAttachment` (red: the block does not start its split group, so
  // the heading ends before the `<div>` its raw tags put inside it).
  test('a streamed split heading in a container is written once', () {
    for (final String source in const <String>[
      '<em>\n\n- # H <div>q</div> after\n- next\n\n</em>\n',
      '<em>\n\n> # H <div>q</div> after\n\nb\n',
    ]) {
      final StreamingMarkdownController controller =
          StreamingMarkdownController(engine: _engine, options: _github);
      for (int i = 0; i < source.length; i++) {
        controller.append(source[i]);
        expect(
          controller.document.toHtml(),
          _engine.parse(source.substring(0, i + 1), options: _github).toHtml(),
          reason: '${source.substring(0, i + 1)} of $source',
        );
      }
      expect(
        finishedDocumentDifference(
          controller.finish(),
          _engine.parse(source, options: _github),
        ),
        isEmpty,
        reason: source,
      );
    }
  });

  // Mutation: write the line feed after a tight item's paragraph before
  // every kind of run.
  test('one line feed parts a tight paragraph from the split block after', () {
    for (final (String source, String inside) in const <(String, String)>[
      ('- p\n  # H <div>x</div> y\n', '<li>p\n<h1'),
      ('- p\n  # H </h1> y\n', '<li>p\n<h1'),
      ('- p\n  <div>\n  # y\n  </div>\n  # z\n', '<li>p\n<div>'),
      ('- p\n  > # H </blockquote> y\n', '<li>p\n<blockquote>'),
    ]) {
      expect(
        _engine.parse(source, options: _github).toHtml(),
        contains(inside),
        reason: source,
      );
    }
  });

  test('an over-deep list leaves the blocks after its run on their own', () {
    // Mutation: keep the count of over-deep lists from one run to the next,
    // so that a paragraph back at base after its raw tags starts a run.
    final String deep =
        '<em>\n\n${'<ul><li>' * 11}x${'</li></ul>' * 11}\n\n</em>';
    int runsOf(String source) =>
        documentRunIndex(_engine.parse(source, options: _github)).runs.length;
    expect(runsOf('$deep\n'), 1);
    expect(runsOf('$deep\n\nplain\n\na <b>b</b>\n\n<div>c</div>\n'), 1);
  });

  test('a list in a table or a definition list starts the count again', () {
    // Mutation: let no tag start GitHub's count again.
    final String nest = '${'<ul><li>' * 10}x${'</li></ul>' * 10}';
    for (final String source in <String>[
      '<ul><li>\n\n| h |\n|---|\n| $nest |\n\n</li></ul>\n',
      '<ul><li><table><tr><td>$nest</td></tr></table></li></ul>\n',
      '<ul><li><dl><dd>$nest</dd></dl></li></ul>\n',
    ]) {
      expect(
        _engine.parse(source, options: _github).toHtml(sanitizeHtml: false),
        contains(nest),
        reason: source,
      );
    }
  });
}
