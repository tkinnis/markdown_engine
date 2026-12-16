import 'dart:typed_data';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show createShiftedHtmlBlockNode, htmlBlockLiteralMapOf, rebindMatchedBlock;
import 'package:markdown_engine/src/html_block_parser.dart'
    show parseHtmlBlockFragment;
import 'package:markdown_engine/src/incremental.dart' show fellBackToFullParse;
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();
const IncrementalMarkdownParser _parser = IncrementalMarkdownParser(
  engine: _engine,
);

MarkdownDocument _edit(
  String before,
  int at,
  int oldEnd,
  String insert, {
  MarkdownOptions options = const MarkdownOptions(),
}) {
  final String after =
      before.substring(0, at) + insert + before.substring(oldEnd);
  final MarkdownDocument prev = _engine.parse(before, options: options);
  // The outline is resolved, so the edit shifts it instead of rebuilding it.
  expect(prev.outline, isNotNull);
  final IncrementalParseResult r = _parser.parseIncremental(
    after,
    previousDocument: prev,
    editStartOffset: at,
    editOldEndOffset: oldEnd,
    editNewEndOffset: at + insert.length,
  );
  expect(
    r.reusedBlockCount,
    greaterThan(0),
    reason: 'the edit takes the windowed path',
  );
  return r.document;
}

void _expectFresh(MarkdownDocument inc) {
  final MarkdownDocument fresh = _engine.parse(inc.source);
  expect(inc.toHtml(), fresh.toHtml());
  expect(
    inc.blocks.map((MarkdownBlockNode b) => b.span).toList(),
    fresh.blocks.map((MarkdownBlockNode b) => b.span).toList(),
  );
  expect(
    inc.linkDefinitions.keys.toList(),
    fresh.linkDefinitions.keys.toList(),
  );
  for (final String k in fresh.linkDefinitions.keys) {
    expect(inc.linkDefinitions[k], fresh.linkDefinitions[k], reason: k);
    expect(
      inc.linkDefinitions[k].hashCode,
      fresh.linkDefinitions[k].hashCode,
      reason: k,
    );
  }
  expect(inc.outline, fresh.outline);
  expect(
    inc.outline.map((MarkdownOutlineItem o) => o.hashCode).toList(),
    fresh.outline.map((MarkdownOutlineItem o) => o.hashCode).toList(),
  );
}

/// The inline children of [node], or an empty list for a leaf.
List<MarkdownInlineNode> _inlinesOf(MarkdownInlineNode node) => switch (node) {
  StrongNode(:final List<MarkdownInlineNode> children) ||
  EmphasisNode(:final List<MarkdownInlineNode> children) ||
  StrikethroughNode(:final List<MarkdownInlineNode> children) ||
  HighlightNode(:final List<MarkdownInlineNode> children) ||
  SubscriptNode(:final List<MarkdownInlineNode> children) ||
  SuperscriptNode(:final List<MarkdownInlineNode> children) ||
  LinkNode(:final List<MarkdownInlineNode> children) ||
  ImageNode(:final List<MarkdownInlineNode> children) ||
  KbdInlineNode(:final List<MarkdownInlineNode> children) ||
  AbbrInlineNode(:final List<MarkdownInlineNode> children) ||
  AnchorInlineNode(:final List<MarkdownInlineNode> children) => children,
  _ => const <MarkdownInlineNode>[],
};

/// Every inline node of [a] has the type and span of the node at its place
/// in [b], at every depth.
void _expectSameInlineSpans(
  List<MarkdownInlineNode> a,
  List<MarkdownInlineNode> b,
  String path,
) {
  expect(a.length, b.length, reason: path);
  for (int i = 0; i < a.length; i++) {
    final String at = '$path/$i ${a[i].runtimeType}';
    expect(a[i].runtimeType, b[i].runtimeType, reason: at);
    expect(a[i].span, b[i].span, reason: at);
    _expectSameInlineSpans(_inlinesOf(a[i]), _inlinesOf(b[i]), at);
  }
}

/// Every block of [a], and every block, table cell and inline node inside
/// it, HTML blocks' converted blocks included, has the type and span of the
/// node at its place in [b]; each HTML block has the literal map of its
/// counterpart.
void _expectSameSpans(
  List<MarkdownBlockNode> a,
  List<MarkdownBlockNode> b,
  String path,
) {
  expect(a.length, b.length, reason: path);
  for (int i = 0; i < a.length; i++) {
    final MarkdownBlockNode x = a[i];
    final MarkdownBlockNode y = b[i];
    final String at = '$path/$i ${x.runtimeType}';
    expect(x.runtimeType, y.runtimeType, reason: at);
    expect(x.span, y.span, reason: at);
    switch (x) {
      case HtmlBlockNode():
        y as HtmlBlockNode;
        expect(htmlBlockLiteralMapOf(x), htmlBlockLiteralMapOf(y), reason: at);
        _expectSameSpans(x.resolvedBlocks, y.resolvedBlocks, at);
      case BlockQuoteNode():
        _expectSameSpans(x.children, (y as BlockQuoteNode).children, at);
      case AlertNode():
        _expectSameSpans(x.children, (y as AlertNode).children, at);
      case TableNode():
        y as TableNode;
        _expectSameCells(x.headers, y.headers, '$at/head');
        expect(x.rows.length, y.rows.length, reason: at);
        for (int r = 0; r < x.rows.length; r++) {
          _expectSameCells(x.rows[r], y.rows[r], '$at/row$r');
        }
      case AlignedBlockNode():
        _expectSameSpans(x.children, (y as AlignedBlockNode).children, at);
      case ListNode():
        _expectSameSpans(x.items, (y as ListNode).items, at);
      case ListItemNode():
        _expectSameSpans(x.children, (y as ListItemNode).children, at);
      case FootnoteDefinitionNode():
        _expectSameSpans(
          x.children,
          (y as FootnoteDefinitionNode).children,
          at,
        );
      case ParagraphNode():
        _expectSameInlineSpans(x.children, (y as ParagraphNode).children, at);
      case HeadingNode():
        _expectSameInlineSpans(x.children, (y as HeadingNode).children, at);
      default:
        break;
    }
  }
}

/// Every cell of [a] has the span of the cell at its place in [b], and so
/// does every inline node inside it.
void _expectSameCells(
  List<TableCellNode> a,
  List<TableCellNode> b,
  String path,
) {
  expect(a.length, b.length, reason: path);
  for (int i = 0; i < a.length; i++) {
    expect(a[i].span, b[i].span, reason: '$path/$i');
    _expectSameInlineSpans(a[i].children, b[i].children, '$path/$i');
  }
}

/// How the document after an edit is built from the one before it.
enum _Route {
  /// The windowed incremental parse of a previous document whose outline
  /// and rendered text have been read.
  warm,

  /// The windowed incremental parse of a previous document nobody read.
  cold,

  /// A full parse paired with the previous document by [reconcileBlockIds].
  reconciled,

  /// The incremental parse of a previous document holding a footnote, which
  /// parses the whole document and carries each block outside the edit from
  /// the previous document.
  carried,
}

/// Replaces `[at, oldEnd)` of [before] with [insert] along [route] under
/// [options], checks that the edit took that route, and checks that every
/// block, cell and inline span of the result equals a fresh parse's and
/// that the result equals the fresh parse once its ids are paired.
///
/// When [carriedIndex] is given, the carried route resolves the top-level
/// block at that index through the previous document's block there.
void _expectEditMatchesFresh(
  _Route route,
  String before,
  int at,
  int oldEnd,
  String insert,
  MarkdownOptions options, {
  int? carriedIndex,
}) {
  final String after =
      before.substring(0, at) + insert + before.substring(oldEnd);
  final MarkdownDocument prev = _engine.parse(before, options: options);
  if (route != _Route.cold) {
    expect(prev.outline, isNotNull);
    for (final MarkdownBlockNode b in prev.blocks) {
      expect(prev.renderedTextOf(b), isNotNull);
    }
  }
  final MarkdownDocument result;
  if (route == _Route.reconciled) {
    result = reconcileBlockIds(prev, _engine.parse(after, options: options));
    // An unchanged neighbour pairs with its previous block and keeps that
    // block's content identity.
    expect(
      result.blocks.any(
        (MarkdownBlockNode b) => prev.blocks.any(
          (MarkdownBlockNode p) =>
              identical(p.contentIdentity, b.contentIdentity),
        ),
      ),
      isTrue,
      reason: 'the full parse pairs with the previous document',
    );
  } else {
    final IncrementalParseResult r = _parser.parseIncremental(
      after,
      previousDocument: prev,
      editStartOffset: at,
      editOldEndOffset: oldEnd,
      editNewEndOffset: at + insert.length,
    );
    if (route == _Route.carried) {
      expect(prev.footnotes, isNotEmpty);
      expect(
        fellBackToFullParse(r),
        isTrue,
        reason: 'the edit takes the full parse that carries blocks',
      );
      if (carriedIndex != null) {
        final MarkdownBlockNode was = prev.blocks[carriedIndex];
        final MarkdownBlockNode now = r.document.blocks[carriedIndex];
        expect(now.blockId, was.blockId);
        expect(
          identical(now.contentIdentity, was.contentIdentity),
          isTrue,
          reason: 'the block outside the edit is carried',
        );
      }
    } else {
      expect(
        r.reusedBlockCount,
        greaterThan(0),
        reason: 'the edit takes the windowed path',
      );
    }
    result = r.document;
  }
  final MarkdownDocument fresh = _engine.parse(after, options: options);
  expect(result.source, after);
  expect(result.toHtml(), fresh.toHtml());
  _expectSameSpans(result.blocks, fresh.blocks, 'blocks');
  _expectSameSpans(result.footnotes, fresh.footnotes, 'footnotes');
  expect(result == reconcileBlockIds(result, fresh), isTrue);
}

void main() {
  group(
    'an edit inside or around a container gives a fresh parse\'s spans',
    () {
      const MarkdownOptions github = MarkdownOptions.github();

      /// Each container sits between two paragraphs, so an edit to one of them
      /// leaves blocks to reuse.
      const Map<String, String> containers = <String, String>{
        'a quoted paragraph': '> a *b* c\n> d `e` f\n',
        'a listed paragraph': '- a *b* c\n  d `e` f\n',
        'a quoted table': '> | a | *b* |\n> | - | - |\n> | c `d` | e |\n',
        'a quoted HTML block': '> <div>\n> a <img src="i.png">\n> </div>\n',
      };

      for (final MapEntry<String, String> c in containers.entries) {
        for (final _Route route in _Route.values) {
          // A footnote sends every edit through the full parse that carries
          // blocks.
          final String before = route == _Route.carried
              ? 'Lead xx[^n]\n\n${c.value}\nTail yy\n\n[^n]: Note.\n'
              : 'Lead xx\n\n${c.value}\nTail yy\n';
          final int body = before.indexOf(c.value);
          final int lastLine =
              body + c.value.lastIndexOf('\n', c.value.length - 2) + 1;
          final int inside = before.indexOf('a ', body) + 1;
          final int tail = before.indexOf('yy');
          // Each edit is (name, start, old end, insert, whether the container
          // lies outside it).
          final List<(String, int, int, String, bool)>
          edits = <(String, int, int, String, bool)>[
            ('above', 5, 7, 'zz\nmore', true),
            ('inside', inside, inside, 'x', false),
            ('below', tail, tail + 2, 'z\nw', true),
            if (c.value.startsWith('>')) ...<(String, int, int, String, bool)>[
              ('to the first line\'s prefix', body + 1, body + 1, ' ', false),
              (
                'to the last line\'s prefix',
                lastLine + 1,
                lastLine + 1,
                ' ',
                false,
              ),
            ] else
              (
                'to the continuation line\'s indent',
                lastLine,
                lastLine,
                ' ',
                false,
              ),
          ];
          for (final (String, int, int, String, bool) e in edits) {
            test('${c.key}, an edit ${e.$1} (${route.name})', () {
              _expectEditMatchesFresh(
                route,
                before,
                e.$2,
                e.$3,
                e.$4,
                github,
                carriedIndex: e.$5 ? 1 : null,
              );
            });
          }
        }
      }
    },
  );

  group('HTML blocks in quotes after an edit', () {
    const MarkdownOptions github = MarkdownOptions.github();
    const String block = '> <div>\n> a <img src="i.png">\n> </div>\n';

    /// [_edit] under [github], checked against a fresh parse at every depth.
    void expectFreshAtDepth(String before, int at, int oldEnd, String insert) {
      final MarkdownDocument inc = _edit(
        before,
        at,
        oldEnd,
        insert,
        options: github,
      );
      final MarkdownDocument fresh = _engine.parse(inc.source, options: github);
      expect(inc.toHtml(), fresh.toHtml());
      _expectSameSpans(inc.blocks, fresh.blocks, 'blocks');
    }

    test('an edit above the block shifts every span inside it', () {
      expectFreshAtDepth('Lead xxxxx\n\n$block\nTail\n', 4, 10, '');
      expectFreshAtDepth('Lead\n\n$block\nTail\n', 4, 4, ' more\n\nmid');
    });

    test('an edit to the quote prefix of the block lines maps every span '
        'through the new prefixes (mutation: the rebind arm skips the map '
        'check)', () {
      const String before = 'Lead\n\n$block\nTail\n';
      final int line2 = before.indexOf('> a');
      final int line3 = before.indexOf('> </div>');
      // The space after the marker belongs to the prefix: dropping it keeps
      // the literal and moves the line's source.
      expectFreshAtDepth(before, line2 + 1, line2 + 2, '');
      // A second space moves into the literal.
      expectFreshAtDepth(before, line2 + 1, line2 + 1, ' ');
      // A space moved from one line's prefix to the next line's keeps the
      // block's span and literal and moves both lines' source.
      expectFreshAtDepth(before, line2, line3 + 2, '>a <img src="i.png">\n > ');
      // Every line's prefix at once.
      expectFreshAtDepth(
        before,
        before.indexOf('> <div>'),
        line3 + 2,
        '><div>\n>a <img src="i.png">\n>',
      );
    });
  });

  group('the HTML rebind arm', () {
    const MarkdownOptions github = MarkdownOptions.github();
    const String literal = '<div><img src="i.png"></div>\n';
    const SourceSpan span = SourceSpan(
      startOffset: 0,
      endOffset: 30,
      startLine: 1,
      endLine: 1,
    );

    HtmlBlockNode node(Int32List? map, {required bool resolved}) =>
        createShiftedHtmlBlockNode(
          blockId: 'b0',
          literal: literal,
          span: span,
          literalMap: map,
          options: github,
          preResolved: resolved
              ? parseHtmlBlockFragment(
                  literal,
                  parentBlockId: 'b0',
                  options: github,
                  baseSpan: span,
                  literalMap: map,
                )
              : null,
          childOffsetDelta: 0,
          childLineDelta: 0,
        );

    for (final bool resolved in <bool>[true, false]) {
      test('a match that differs only in its literal map takes the new map '
          '(${resolved ? 'resolved' : 'unresolved'}; mutation: the arm skips '
          'the map check)', () {
        final Int32List map = Int32List.fromList(<int>[0, 2]);
        final HtmlBlockNode prev = node(null, resolved: resolved);
        final HtmlBlockNode next = node(map, resolved: resolved);
        final HtmlBlockNode rebound =
            rebindMatchedBlock(prev, next) as HtmlBlockNode;
        expect(identical(rebound, prev), isFalse);
        expect(htmlBlockLiteralMapOf(rebound), map);
        expect(rebound, next);
        if (resolved) {
          final AlignedBlockNode div =
              rebound.resolvedBlocks.single as AlignedBlockNode;
          final ImageNode img =
              (div.children.single as ParagraphNode).children.single
                  as ImageNode;
          expect(img.span.startOffset, 7);
        }
        // Equal maps keep the earlier node.
        expect(
          identical(
            rebindMatchedBlock(next, node(map, resolved: resolved)),
            next,
          ),
          isTrue,
        );
      });
    }
  });

  group('a reparsed block keeps its trailing newline', () {
    test('a paragraph before a reused heading', () {
      final MarkdownDocument d = _edit(
        'Lead xxxxx\n\n# www.w.org y\n',
        4,
        10,
        '',
      );
      expect(
        d.blocks.first.span,
        const SourceSpan(
          startOffset: 0,
          endOffset: 5,
          startLine: 1,
          endLine: 1,
        ),
      );
      _expectFresh(d);
    });
    test('a paragraph after a reused heading', () {
      final MarkdownDocument d = _edit(
        '# www.w.org y\n\nLead xxxxx\n',
        19,
        25,
        '',
      );
      expect(
        d.blocks.last.span,
        const SourceSpan(
          startOffset: 15,
          endOffset: 20,
          startLine: 3,
          endLine: 3,
        ),
      );
      _expectFresh(d);
    });
    test(
      'an unclosed fence at the end keeps its content',
      () => _expectFresh(_edit('a\n\n```\n', 6, 6, '\n')),
    );
    test(
      'indented code before trailing blank lines',
      () => _expectFresh(_edit('# H\n\n    code\n\n\n', 1, 1, 'x')),
    );
  });
  group('link definitions after the edit move with it', () {
    test('a left shift moves a suffix definition', () {
      final MarkdownDocument d = _edit(
        'Lead xxxxx\n\nmid\n\n[a]: /u\n\nsee [a]\n',
        4,
        10,
        '',
      );
      expect(
        d.linkDefinitions['a']!.span,
        const SourceSpan(
          startOffset: 11,
          endOffset: 18,
          startLine: 5,
          endLine: 5,
        ),
      );
      _expectFresh(d);
    });
    test(
      'a line shift with no length change moves a suffix definition',
      () => _expectFresh(
        _edit('Lead x\n\nmid\n\n[a]: /u\n\nsee [a]\n', 4, 5, '\n'),
      ),
    );
    test(
      'a definition before the edit stays put while one after it moves',
      () => _expectFresh(
        _edit(
          'see [a] [b]\n\n[a]: /u\n\nLead xxxxx\n\nmid\n\n[b]: /v\n',
          26,
          32,
          '',
        ),
      ),
    );
    test(
      'a definition at the start of the reused suffix moves',
      () =>
          _expectFresh(_edit('Lead xxxxx\n\n[a]: /u\n\nsee [a]\n', 4, 10, '')),
    );
  });
  group('outline items after the edit move with it', () {
    test('a line shift with no length change moves a suffix heading', () {
      final MarkdownDocument d = _edit('Lead x\n\nmid\n\n# H\n', 5, 6, '\n');
      expect(d.outline.single.line, 6);
      expect(
        d.outline.single.span,
        const SourceSpan(
          startOffset: 13,
          endOffset: 17,
          startLine: 6,
          endLine: 6,
        ),
      );
      _expectFresh(d);
    });
    test(
      'a left shift moves a suffix heading and keeps a prefix heading',
      () => _expectFresh(_edit('# A\n\nLead xxxxx\n\nmid\n\n# B\n', 9, 15, '')),
    );
  });
}
