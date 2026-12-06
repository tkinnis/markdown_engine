// `MarkdownOptions.htmlTagSet`: the tag allowlist `resolveHtml` applies.
//
// Each test names the mutation that fails it.
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show
        rawAlignedAnchorId,
        rawHtmlBlockOptions,
        resolveHtmlBlockFragment,
        sameHtmlResolutionOptions;
import 'package:markdown_engine/src/security.dart'
    show engineHtmlBlockTags, engineHtmlPhrasingTags;
import 'package:test/test.dart';

import '../../../tool/src/default_options_golden.dart';

const MarkdownEngine _engine = MarkdownEngine();

const MarkdownOptions _github = MarkdownOptions.github();
final MarkdownOptions _engineSet = const MarkdownOptions.github().copyWith(
  htmlTagSet: MarkdownHtmlTagSet.engine,
);

/// A captioned table with one row.
const String _t = '<table><caption>Cap</caption><tr><td>a</td></tr></table>';

/// A captioned table with no rows.
const String _r = '<table><caption>Cap</caption></table>';

String _repoRoot() => File('corpus/github/manifest.json').existsSync()
    ? Directory.current.path
    : Directory.current.parent.parent.path;

/// The cases of `corpus/extensions/html_tag_sets.md`, by the name in the
/// `<!-- name -->` line before each.
Map<String, String> _loadCases() {
  final String text = File(
    '${_repoRoot()}/corpus/extensions/html_tag_sets.md',
  ).readAsStringSync();
  final Map<String, String> cases = <String, String>{};
  final RegExp marker = RegExp(r'^<!-- ([a-z0-9-]+) -->$', multiLine: true);
  final List<RegExpMatch> matches = marker.allMatches(text).toList();
  for (int i = 0; i < matches.length; i++) {
    final int start = matches[i].end + 1;
    final int end = i + 1 < matches.length ? matches[i + 1].start : text.length;
    cases[matches[i].group(1)!] = text.substring(start, end).trimRight();
  }
  return cases;
}

final Map<String, String> _cases = _loadCases();

String _case(String name) =>
    _cases[name] ?? (throw StateError('No case $name in html_tag_sets.md'));

String _inlineText(List<MarkdownInlineNode> inlines) =>
    inlines.map((MarkdownInlineNode n) => n.toPlainText()).join();

String _spanOf(MarkdownBlockNode b) =>
    b.span == SourceSpan.zero ? 'zero' : 'L${b.span.startLine}';

/// One line per block: its type, the facts the cases pin, and its id with
/// the HTML block's id [base] cut off.
String _describe(MarkdownBlockNode b, String base) {
  final String id = b.blockId.startsWith(base)
      ? b.blockId.substring(base.length)
      : b.blockId;
  String list(List<MarkdownBlockNode> children) =>
      children.map((MarkdownBlockNode c) => _describe(c, base)).join(', ');
  return switch (b) {
    AlignedBlockNode() =>
      'Aligned(${b.alignment.name}, ${rawAlignedAnchorId(b)}, ${_spanOf(b)})'
          '$id[${list(b.children)}]',
    ParagraphNode() => 'P(${_inlineText(b.children)}, ${_spanOf(b)})$id',
    TableNode() =>
      'Table(${b.rows.map((List<TableCellNode> r) => r.map((TableCellNode c) => _inlineText(c.children)).join('|')).join('/')})$id',
    BlockQuoteNode() => 'Quote$id[${list(b.children)}]',
    _ => '${b.runtimeType}$id',
  };
}

HtmlBlockNode _htmlBlock(String source, MarkdownOptions options) =>
    _engine.parse(source, options: options).blocks.single as HtmlBlockNode;

String _resolved(String source, MarkdownOptions options) {
  final HtmlBlockNode node = _htmlBlock(source, options);
  return node.resolvedBlocks
      .map((MarkdownBlockNode b) => _describe(b, node.blockId))
      .join(', ');
}

/// Node types and raw HTML strings of [inlines], walked in order.
List<String> _inlineShape(List<MarkdownInlineNode> inlines) {
  final List<String> out = <String>[];
  void walk(List<MarkdownInlineNode> nodes) {
    for (final MarkdownInlineNode n in nodes) {
      switch (n) {
        case RawHtmlInlineNode():
          out.add('Raw(${n.html})');
        case TextNode():
          out.add('Text(${n.text})');
        case AbbrInlineNode():
          out.add('Abbr(${n.title})');
          walk(n.children);
        case AnchorInlineNode():
          out.add('Anchor(${n.id})');
          walk(n.children);
        case EmphasisNode():
          out.add('Em');
          walk(n.children);
        case HighlightNode():
          out.add('Mark');
          walk(n.children);
        default:
          out.add('${n.runtimeType}');
      }
    }
  }

  walk(inlines);
  return out;
}

/// The ids of the anchors in [blocks]' paragraphs, headings and table cells
/// that sit inside a link or inside an anchor with content.
List<String> _anchorIdsInsideLinks(List<MarkdownBlockNode> blocks) {
  final List<String> out = <String>[];
  void walk(List<MarkdownInlineNode> nodes, {required bool inLink}) {
    for (final MarkdownInlineNode n in nodes) {
      switch (n) {
        case AnchorInlineNode():
          if (inLink) {
            out.add(n.id);
          }
          walk(n.children, inLink: true);
        case LinkNode():
          walk(n.children, inLink: true);
        case HighlightNode():
          walk(n.children, inLink: inLink);
        case AbbrInlineNode():
          walk(n.children, inLink: inLink);
        default:
          break;
      }
    }
  }

  for (final MarkdownBlockNode b in blocks) {
    switch (b) {
      case ParagraphNode():
        walk(b.children, inLink: false);
      case HeadingNode():
        walk(b.children, inLink: false);
      case TableNode():
        for (final TableCellNode cell in <TableCellNode>[
          ...b.headers,
          for (final List<TableCellNode> row in b.rows) ...row,
        ]) {
          walk(cell.children, inLink: false);
        }
      default:
        break;
    }
  }
  return out;
}

/// The deepest nesting of `<a>` elements in [html].
int _maxAnchorElementDepth(String html) {
  int depth = 0;
  int deepest = 0;
  for (final RegExpMatch m in RegExp(r'<(/?)a[\s>]').allMatches(html)) {
    depth += m.group(1)!.isEmpty ? 1 : -1;
    if (depth > deepest) {
      deepest = depth;
    }
  }
  return deepest;
}

/// The inlines of the single paragraph [blocks] resolve to.
List<MarkdownInlineNode> _onlyParagraph(List<MarkdownBlockNode> blocks) =>
    (blocks.single as ParagraphNode).children;

/// Every `HtmlBlockNode` in [blocks], container children included.
Iterable<HtmlBlockNode> _htmlBlocks(List<MarkdownBlockNode> blocks) sync* {
  for (final MarkdownBlockNode b in blocks) {
    switch (b) {
      case HtmlBlockNode():
        yield b;
      case BlockQuoteNode():
        yield* _htmlBlocks(b.children);
      case ListNode():
        for (final ListItemNode item in b.items) {
          yield* _htmlBlocks(item.children);
        }
      case AlertNode():
        yield* _htmlBlocks(b.children);
      case DetailsBlockNode():
        yield* _htmlBlocks(b.children);
      case FigureBlockNode():
        yield* _htmlBlocks(b.children);
      case AlignedBlockNode():
        yield* _htmlBlocks(b.children);
      case FootnoteDefinitionNode():
        yield* _htmlBlocks(b.children);
      case FootnoteSectionNode():
        yield* _htmlBlocks(b.definitions);
      case DefinitionListNode():
        for (final DefinitionGroup g in b.groups) {
          for (final List<MarkdownBlockNode> d in g.definitions) {
            yield* _htmlBlocks(d);
          }
        }
      default:
        break;
    }
  }
}

/// Every observable output of [doc]: HTML, JSON, rendered text, outline
/// slugs, remote images, and each HTML block's resolved blocks.
List<Object?> _outputs(MarkdownDocument doc) => <Object?>[
  doc.toHtml(),
  doc.toJson().toString(),
  doc.toPlainText(style: MarkdownTextStyle.rendered),
  doc.outline.map((MarkdownOutlineItem o) => o.slug).toList(),
  doc.remoteImageAddresses,
  for (final HtmlBlockNode h in _htmlBlocks(doc.blocks)) h.resolvedBlocks,
];

void main() {
  group('htmlTagSet option', () {
    // Mutations: default `htmlTagSet` to engine in MarkdownOptions(); leave
    // it out of `==`; have copyWith ignore the parameter.
    test('defaults to github everywhere and takes part in equality', () {
      for (final MarkdownOptions o in <MarkdownOptions>[
        const MarkdownOptions(),
        const MarkdownOptions.commonMark(),
        const MarkdownOptions.gfm(),
        const MarkdownOptions.extended(),
        const MarkdownOptions.github(),
        const MarkdownOptions.githubComment(),
      ]) {
        expect(o.htmlTagSet, MarkdownHtmlTagSet.github);
        final MarkdownOptions engine = o.copyWith(
          htmlTagSet: MarkdownHtmlTagSet.engine,
        );
        expect(engine.htmlTagSet, MarkdownHtmlTagSet.engine);
        expect(engine, isNot(o.copyWith()));
        expect(engine.hashCode, isNot(o.copyWith().hashCode));
        expect(
          engine.copyWith(htmlTagSet: MarkdownHtmlTagSet.github),
          o.copyWith(),
        );
      }
      expect(
        const MarkdownOptions(htmlTagSet: MarkdownHtmlTagSet.engine),
        const MarkdownOptions().copyWith(htmlTagSet: MarkdownHtmlTagSet.engine),
      );
    });
  });

  group('off the engine set nothing changes', () {
    final Map<String, String> corpus = loadAllCorpusMarkdownInputs(
      workspaceRoot: _repoRoot(),
    );

    // Mutation: gate the abbr branch on `!_engineKeepsPhrasing(tag)` alone,
    // without `_resolveHtml`.
    test('htmlTagSet is ignored without resolveHtml', () {
      const MarkdownOptions engine = MarkdownOptions(
        htmlTagSet: MarkdownHtmlTagSet.engine,
      );
      for (final MapEntry<String, String> e in corpus.entries) {
        expect(
          _outputs(_engine.parse(e.value, options: engine)),
          _outputs(_engine.parse(e.value)),
          reason: e.key,
        );
      }
    });

    // Mutation: build `_engineResolvedHtmlTags` without spreading
    // `_githubAllowedHtmlTags`.
    test('input with none of the eight tags reads as under github', () {
      final RegExp eight = RegExp(
        r'<(abbr|caption|center|cite|dfn|mark|small|u)[\s/>]',
        caseSensitive: false,
      );
      int compared = 0;
      for (final MapEntry<String, String> e in corpus.entries) {
        if (eight.hasMatch(e.value)) {
          continue;
        }
        compared++;
        expect(
          _outputs(_engine.parse(e.value, options: _engineSet)),
          _outputs(_engine.parse(e.value, options: _github)),
          reason: e.key,
        );
      }
      expect(compared, greaterThan(1000));
    });
  });

  group('phrasing tags', () {
    // Mutation: remove `mark` from `engineHtmlPhrasingTags`.
    test('a paragraph keeps the pairs resolveHtml off keeps', () {
      final String source = _case('paragraph-phrasing');
      List<String> shape(MarkdownOptions options) => _inlineShape(
        (_engine.parse(source, options: options).blocks.single as ParagraphNode)
            .children,
      );
      final List<String> off = shape(const MarkdownOptions());
      expect(
        shape(
          const MarkdownOptions(
            resolveHtml: true,
            htmlTagSet: MarkdownHtmlTagSet.engine,
          ),
        ),
        off,
      );
      expect(off, contains('Raw(<mark>)'));
      expect(shape(const MarkdownOptions(resolveHtml: true)), isNot(off));
    });

    // Mutation: leave the abbr branch on `_resolveHtml` alone.
    test('an HTML block resolves them as resolveHtml off does', () {
      final String source = _case('block-phrasing');
      final HtmlBlockNode off = _htmlBlock(source, const MarkdownOptions());
      final HtmlBlockNode on = _htmlBlock(source, _engineSet);
      final List<String> shape = _inlineShape(
        _onlyParagraph(on.resolvedBlocks),
      );
      expect(shape, _inlineShape(_onlyParagraph(off.resolvedBlocks)));
      expect(shape, <String>[
        'Text(A )',
        'Abbr(X Y)',
        'Text(XY)',
        'Text( )',
        'Mark',
        'Text(m)',
        'Text( )',
        'Raw(<u>)',
        'Text(u)',
        'Raw(</u>)',
        'Text( )',
        'Raw(<small>)',
        'Text(s)',
        'Raw(</small>)',
        'Text( )',
        'Em',
        'Text(c)',
        'Text( )',
        'Em',
        'Text(d)',
        'Text(.)',
      ]);
      final SourceSpan span = on.resolvedBlocks.single.span;
      expect(span.startLine, greaterThan(0));
      expect(span.endOffset, greaterThan(span.startOffset));
    });

    // Mutations: the opposite choice (no anchor, `id` kept on the tag, as
    // for `<span id>`); in paragraphs, emit the anchor while the open tag
    // keeps `id` (two ids in the export).
    test('each id is one anchor and one exported id', () {
      for (final String name in <String>['paragraph-ids', 'block-ids']) {
        final MarkdownDocument doc = _engine.parse(
          _case(name),
          options: _engineSet,
        );
        final List<MarkdownInlineNode> inlines = switch (doc.blocks.single) {
          final ParagraphNode p => p.children,
          final HtmlBlockNode h => _onlyParagraph(h.resolvedBlocks),
          _ => throw StateError('unexpected block'),
        };
        final String html = doc.toHtml();
        for (final String id in <String>['a', 'm', 's', 'u', 'c', 'd']) {
          expect(
            _inlineShape(inlines).where((String s) => s == 'Anchor($id)'),
            hasLength(1),
            reason: '$name $id',
          );
          expect(
            RegExp('id="user-content-$id"').allMatches(html),
            hasLength(1),
            reason: '$name $id: $html',
          );
        }
      }
      expect(
        _engine.parse(_case('paragraph-ids'), options: _engineSet).toHtml(),
        contains('<a id="user-content-m"></a><mark>M</mark>'),
      );
    });

    // Mutation: the HTML export writing an anchor inside a link as `<a id>`,
    // as it does outside one (an `<a>` nests in the `<a href>`).
    test('an id inside a link is an anchor the export writes as a span', () {
      const Map<String, List<String>> ids = <String, List<String>>{
        'id-in-markdown-link': <String>['x', 'y'],
        'id-in-html-link': <String>['x', 'y'],
        'id-in-html-anchor': <String>['x'],
        'id-in-link-heading-cell': <String>['h', 'c'],
      };
      for (final MapEntry<String, List<String>> e in ids.entries) {
        final MarkdownDocument doc = _engine.parse(
          _case(e.key),
          options: _engineSet,
        );
        final String html = doc.toHtml();
        expect(_maxAnchorElementDepth(html), 1, reason: '${e.key}: $html');
        expect(_anchorIdsInsideLinks(doc.blocks), e.value, reason: e.key);
        for (final String id in e.value) {
          expect(
            RegExp('<span id="user-content-$id"></span>').allMatches(html),
            hasLength(1),
            reason: '${e.key} $id: $html',
          );
        }
      }
      expect(
        _engine
            .parse(_case('id-in-markdown-link'), options: _engineSet)
            .toHtml(),
        '<p><a href="https://example.com">see <span id="user-content-x">'
        '</span><mark>here</mark> and <span id="user-content-y"></span>'
        '<abbr title="t">Y</abbr></a></p>\n',
      );
    });

    // Mutation: drop `_appendElementIdAnchor` from the engine arm of the
    // unwrap branch.
    test('<u id>, <cite id> and <dfn id> keep their targets', () {
      const String source =
          '<div><u id="x">u</u> <cite id="y">c</cite> <dfn id="z">d</dfn></div>';
      for (final MarkdownOptions options in <MarkdownOptions>[
        _github,
        _engineSet,
      ]) {
        final List<String> shape = _inlineShape(
          _onlyParagraph(_htmlBlock(source, options).resolvedBlocks),
        );
        for (final String id in <String>['x', 'y', 'z']) {
          expect(shape, contains('Anchor($id)'), reason: '$options');
        }
      }
    });

    // Mutation: gate the whole ten-tag unwrap branch on the engine set, so
    // the `switch` default emits the anchor a second time.
    test('an unwrapped element gives one anchor', () {
      final List<String> shape = _inlineShape(
        _onlyParagraph(
          _htmlBlock(_case('unwrap-ids'), _engineSet).resolvedBlocks,
        ),
      );
      expect(shape.where((String s) => s == 'Anchor(x)'), hasLength(1));
      expect(shape.where((String s) => s == 'Anchor(y)'), hasLength(1));
    });
  });

  group('captions in the AST', () {
    const String engineInner =
        'Aligned(center, null, L1)-b1[P(Cap, L1)-b2], Table(a)-b0';

    // Mutations: leave the engine nested arm on the paragraph (the
    // <section> and <blockquote> cases fail); leave the engine row-less arm
    // on the paragraph (the row-less cases fail); route the engine top-level
    // table through `_convertBlockElement` (the top-level and <div> cases
    // fail); build the paragraph before the aligned block in
    // `_engineCaptionBlock` (the <blockquote> ids fail).
    test('one case per resolver branch', () {
      for (final String name in <String>['caption-top', 'caption-div']) {
        expect(
          _resolved(_case(name), _engineSet),
          'Aligned(center, null, L1)-h0[P(Cap, L1)-b2], Table(a)-h1',
          reason: name,
        );
        expect(
          _resolved(_case(name), _github),
          'P(Cap, L1)-h0, Table(a)-h1',
          reason: name,
        );
      }
      expect(
        _resolved(_case('caption-section'), _engineSet),
        'Aligned(none, null, L1)-h0[$engineInner]',
      );
      expect(
        _resolved(_case('caption-section'), _github),
        'Aligned(none, null, L1)-h0[P(Cap, L1)-b1, Table(a)-b0]',
      );
      expect(
        _resolved(_case('caption-blockquote'), _engineSet),
        'Quote-h0[$engineInner]',
      );
      expect(
        _resolved(_case('caption-blockquote'), _github),
        'Quote-h0[P(Cap, L1)-b1, Table(a)-b0]',
      );
      expect(
        _resolved(_case('caption-rowless-blockquote'), _engineSet),
        'Quote-h0[Aligned(center, null, L1)-b0[P(Cap, L1)-b1]]',
      );
      expect(
        _resolved(_case('caption-rowless-blockquote'), _github),
        'Quote-h0[P(Cap, L1)-b0]',
      );
      expect(
        _resolved(_case('caption-rowless'), _engineSet),
        'Aligned(center, null, L1)-h0[P(Cap, L1)-b1]',
      );
      expect(_resolved(_case('caption-rowless'), _github), 'P(Cap, L1)-h0');
    });

    // Mutation: route the engine top-level table through
    // `_convertBlockElement` (the caption moves to `entries`, and the
    // rendered text and block path lose it).
    test('the caption has the table span and is read in reading order', () {
      for (final String name in <String>[
        'caption-top',
        'caption-section',
        'caption-rowless',
      ]) {
        final MarkdownDocument doc = _engine.parse(
          _case(name),
          options: _engineSet,
        );
        final HtmlBlockNode node = doc.blocks.single as HtmlBlockNode;
        expect(resolveHtmlBlockFragment(node).entries, isNull, reason: name);
        expect(
          doc.toPlainText(style: MarkdownTextStyle.rendered),
          startsWith('Cap'),
          reason: name,
        );
        final List<MarkdownBlockNode> path = doc.blockPathAtLine(1);
        expect(path.last, isA<ParagraphNode>(), reason: name);
        expect(
          _inlineText((path.last as ParagraphNode).children),
          'Cap',
          reason: name,
        );
        final AlignedBlockNode caption =
            path[path.length - 2] as AlignedBlockNode;
        expect(caption.alignment, TableAlignment.center, reason: name);
        expect(caption.span, path.last.span, reason: name);
        expect(caption.span.startLine, 1, reason: name);
        // The table's own span: from `<table` to the end of `</table>`.
        expect(
          caption.span.startOffset,
          _case(name).indexOf('<table'),
          reason: name,
        );
        expect(
          caption.span.endOffset,
          _case(name).indexOf('</table>') + '</table>'.length,
          reason: name,
        );
      }
    });
  });

  group('captions in the export', () {
    String html(String source, [MarkdownOptions? options]) => _engine
        .parse(source, options: options ?? _engineSet)
        .toHtml()
        .trimRight();

    // Mutations: leave `caption` out of the table-structural tags (it is
    // foster-parented: `Cap<table>`); keep `id` on caption.
    test('a caption is kept in its table, without id', () {
      expect(
        html(_case('caption-top')),
        '<table><caption>Cap</caption><tbody><tr><td>a</td></tr></tbody></table>',
      );
      expect(
        html(_case('caption-unclosed-tbody')),
        '<table><caption>Cap</caption><tbody><tr><td>a</td></tr></tbody></table>',
      );
      expect(
        html(_case('caption-id')),
        '<table><caption>Cap</caption><tbody><tr><td>a</td></tr></tbody></table>',
      );
    });

    // Mutation: do not count caption frames as cells.
    test('a heading inside a caption takes no slug', () {
      final MarkdownDocument doc = _engine.parse(
        _case('caption-heading'),
        options: _engineSet,
      );
      final String out = doc.toHtml();
      expect(doc.outline.map((MarkdownOutlineItem o) => o.slug), <String>[
        'after',
      ]);
      expect(out, contains('<caption><h2>Caption heading</h2></caption>'));
      expect(out, contains('<h2 id="user-content-after">After</h2>'));
    });

    // Mutation: the table reader keeping the last caption in place of the
    // first.
    test('every caption is kept in the export, the first in the AST', () {
      expect(
        html(_case('caption-two')),
        '<table><caption>One</caption><caption>Two</caption>'
        '<tbody><tr><td>a</td></tr></tbody></table>',
      );
      expect(
        _resolved(_case('caption-two'), _engineSet),
        'Aligned(center, null, L1)-h0[P(One, L1)-b2], Table(a)-h1',
      );
    });

    // Mutations: add `tr` to the export's caption-closing test only (the
    // first case writes a row the AST lacks); have a section opener close
    // the open caption frame directly in place of the tree builder's
    // closings on the silent frames (the second case writes a row the AST
    // lacks); run the caption-closing step after the allowlist drop (the
    // third case's caption reads `Capa`); leave a popped table's caption
    // scope open (the nested-table case writes the outer caption's row
    // inside it and the outer row's text in a bare <tbody>).
    test('the caption ends where the tree builder ends it', () {
      expect(
        _resolved(_case('caption-unclosed-tr'), _engineSet),
        'Aligned(center, null, L1)-h0[P(Capa, L1)-b1]',
      );
      expect(
        html(_case('caption-unclosed-tr')),
        '<table><caption>Capa</caption></table>',
      );
      expect(
        _resolved(_case('caption-unclosed-cell-tbody'), _engineSet),
        'Aligned(center, null, L1)-h0[P(Axa, L1)-b1]',
      );
      expect(
        html(_case('caption-unclosed-cell-tbody')),
        '<table><caption>Axa</caption></table>',
      );
      // The tree builder nests the row in the open <colgroup> and the table
      // reader skips a colgroup's children, so the AST has no table under
      // every set; the export keeps the row.
      expect(
        _resolved(_case('caption-unclosed-colgroup'), _engineSet),
        'Aligned(center, null, L1)-h0[P(Cap, L1)-b1]',
      );
      expect(
        html(_case('caption-unclosed-colgroup')),
        '<table><caption>Cap</caption><tbody><tr><td>a</td></tr></tbody></table>',
      );
      // A table inside the caption keeps its rows; once it closes, the row
      // after it is the caption's again, as in the tree builder.
      expect(
        _resolved(_case('caption-nested-table'), _engineSet),
        'Aligned(center, null, L1)-h0[P(AxBc, L1)-b2], Table(a)-h1',
      );
      expect(
        html(_case('caption-nested-table')),
        '<table><caption>A<table><tbody><tr><td>x</td></tr></tbody></table>Bc'
        '</caption><tbody><tr><td>a</td></tr></tbody></table>',
      );
    });

    // Mutations: keep a caption whenever a table frame is open anywhere on
    // the stack (the cell case writes a caption the AST lacks); run the
    // tree builder's closings for a caption that is not kept (the cell case
    // writes bare text in a row); count an implicit tbody frame in the keep
    // test (the row-before-cell case drops its caption); have the table
    // reader read a caption nested in another child of the table (the
    // unlisted-wrapper case gains the caption the export writes).
    test('a caption is kept where the export frames make it the table\'s', () {
      expect(
        html(_case('caption-stray-div')),
        html(_case('caption-stray-div'), _github),
      );
      expect(html(_case('caption-stray-div')), '<div>Cap</div>');
      expect(
        _resolved(_case('caption-stray-div'), _engineSet),
        'P(Cap, L1)-h0',
      );

      // The tree builder pops only the cell at the caption, and the row
      // reader drops what follows it, so the AST loses `Cap` and `y` under
      // every set while the export keeps them in the cell.
      expect(
        html(_case('caption-in-cell')),
        html(_case('caption-in-cell'), _github),
      );
      expect(
        html(_case('caption-in-cell')),
        '<table><tbody><tr><td>xCapy</td><td>z</td></tr></tbody></table>',
      );
      expect(_resolved(_case('caption-in-cell'), _engineSet), 'Table(x|z)-h0');

      expect(
        _resolved(_case('caption-row-before-cell'), _engineSet),
        'Aligned(center, null, L1)-h0[P(Cap, L1)-b2], Table(a)-h1',
      );
      expect(
        html(_case('caption-row-before-cell')),
        '<table><tbody><tr></tr></tbody><caption>Cap</caption><td>a</td></table>',
      );

      expect(
        _resolved(_case('caption-after-rows'), _engineSet),
        'Aligned(center, null, L1)-h0[P(Cap, L1)-b2], Table(a)-h1',
      );
      expect(
        html(_case('caption-after-rows')),
        '<table><tbody><tr><td>a</td></tr></tbody><caption>Cap</caption></table>',
      );

      // The export keeps no frame for a tag outside the tag set, so a
      // caption inside such an element opened in a table is the table's
      // there. The tree builder makes it that element's child and the table
      // reader skips the element, so the AST has neither the caption nor its
      // text, under every set.
      expect(
        html(_case('caption-in-unlisted-wrapper')),
        '<table><caption>X</caption><tbody><tr><td>a</td></tr></tbody></table>',
      );
      expect(
        html(_case('caption-in-unlisted-wrapper'), _github),
        'X<table><tbody><tr><td>a</td></tr></tbody></table>',
      );
      for (final MarkdownOptions options in <MarkdownOptions>[
        _engineSet,
        _github,
      ]) {
        expect(
          _resolved(_case('caption-in-unlisted-wrapper'), options),
          'Table(a)-h0',
        );
      }
    });
  });

  group('center', () {
    // Mutation: drop the engine term from the export's paragraph-closer
    // test.
    test('centres, keeps its id and closes an open <p>', () {
      final MarkdownDocument doc = _engine.parse(
        _case('center-id'),
        options: _engineSet,
      );
      expect(
        _resolved(_case('center-id'), _engineSet),
        'Aligned(center, c, L1)-h0[P(Mid, L1)-b0]',
      );
      expect(
        doc.toHtml().trimRight(),
        '<center id="user-content-c">Mid</center>',
      );
      expect(
        _engine
            .parse(_case('center-closes-p'), options: _engineSet)
            .toHtml()
            .trimRight(),
        '<p>a</p><center>b</center>',
      );
      expect(
        _resolved(_case('center-align'), _engineSet),
        _resolved(
          _case('center-align'),
          const MarkdownOptions(),
        ).replaceAll('zero', 'L1'),
      );
      expect(_resolved(_case('center-id'), _github), 'P(Mid, L1)-h0');
    });
  });

  group('one owner across paths', () {
    MarkdownOptions on(MarkdownHtmlTagSet set) =>
        MarkdownOptions(resolveHtml: true, htmlTagSet: set);

    String open(String tag) => tag == 'abbr' ? '<abbr title="t">' : '<$tag>';

    List<String> blockShape(String source, MarkdownOptions options) {
      final HtmlBlockNode node = _htmlBlock(source, options);
      return node.resolvedBlocks
          .map(
            (MarkdownBlockNode b) => b is ParagraphNode
                ? _inlineShape(b.children).join(' ')
                : _describe(
                    b,
                    node.blockId,
                  ).replaceAll(RegExp(r'-[hb]\d+|, (zero|L\d+)'), ''),
          )
          .toList();
    }

    // Mutation: the engine arm of the unwrap branch reading the literal
    // {'cite', 'u'} in place of `engineHtmlPhrasingTags` (`<dfn>` then
    // unwraps in HTML blocks only).
    test('every engine tag is kept on every path, and only there', () {
      final Set<String> union = <String>{
        ...engineHtmlPhrasingTags,
        ...engineHtmlBlockTags,
      };
      const Set<String> githubBlockPhrasing = <String>{'mark', 'small'};
      for (final String tag in union) {
        final bool phrasing = engineHtmlPhrasingTags.contains(tag);
        final String block = tag == 'caption'
            ? '<div>$_t</div>'
            : '<div>${open(tag)}kept</$tag></div>';
        for (final MarkdownHtmlTagSet set in MarkdownHtmlTagSet.values) {
          final bool engine = set == MarkdownHtmlTagSet.engine;
          final String exported = _engine
              .parse(block, options: on(set))
              .toHtml();
          expect(exported.contains('<$tag'), engine, reason: '$tag $set');
          if (phrasing) {
            final MarkdownDocument para = _engine.parse(
              'x ${open(tag)}kept</$tag> y',
              options: on(set),
            );
            expect(
              para.toHtml().contains('<$tag'),
              engine,
              reason: '$tag $set paragraph',
            );
          }
          final List<String> shape = blockShape(block, on(set));
          if (tag == 'caption') {
            expect(
              shape.first,
              engine ? 'Aligned(center, null)[P(Cap)]' : 'Text(Cap)',
              reason: '$tag $set',
            );
          } else {
            final List<String> off = blockShape(block, const MarkdownOptions());
            final bool same = engine || githubBlockPhrasing.contains(tag);
            expect(
              shape.join() == off.join(),
              same,
              reason: '$tag $set $shape',
            );
          }
        }
      }
    });
  });

  group('re-resolution', () {
    // Mutation: omit the htmlTagSet compare from `_sameHtmlResolutionConfig`.
    test('a changed tag set re-resolves an HTML block', () {
      final HtmlBlockNode node = _htmlBlock('<div>x</div>', _github);
      expect(identical(rawHtmlBlockOptions(node), _github), isTrue);
      expect(sameHtmlResolutionOptions(node, _engineSet), isFalse);
      expect(
        sameHtmlResolutionOptions(
          node,
          const MarkdownOptions.github().copyWith(),
        ),
        isTrue,
      );
      final HtmlBlockNode plain = _htmlBlock(
        '<div>x</div>',
        const MarkdownOptions(),
      );
      expect(
        sameHtmlResolutionOptions(
          plain,
          const MarkdownOptions(htmlTagSet: MarkdownHtmlTagSet.engine),
        ),
        isTrue,
      );

      final MarkdownDocument previous = _engine.parse(_t, options: _github);
      final MarkdownDocument next = _engine.parse(_t, options: _engineSet);
      final MarkdownDocument reconciled = reconcileBlockIds(previous, next);
      final HtmlBlockNode block = reconciled.blocks.single as HtmlBlockNode;
      expect(block.resolvedBlocks.first, isA<AlignedBlockNode>());
    });
  });

  group('default-path caption shape', () {
    const Map<String, MarkdownOptions> presets = <String, MarkdownOptions>{
      'MarkdownOptions()': MarkdownOptions(),
      'commonMark': MarkdownOptions.commonMark(),
      'gfm': MarkdownOptions.gfm(),
      'extended': MarkdownOptions.extended(),
    };

    // Mutations: build the paragraph before the aligned block in the nested
    // `resolveHtml: false` branch (the <section> and <blockquote> ids swap)
    // or in the row-less branch (the row-less ids swap); have the nested
    // default branch emit the `resolveHtml` paragraph shape.
    for (final MapEntry<String, MarkdownOptions> preset in presets.entries) {
      test('${preset.key}: nested, row-less and top-level captions', () {
        final MarkdownOptions options = preset.value;
        const String inner =
            'Aligned(center, null, zero)-b1[P(Cap, zero)-b2], Table(a)-b0';
        expect(
          _resolved('<section>$_t</section>', options),
          'Aligned(none, null, zero)-h0[$inner]',
        );
        expect(
          _resolved('<blockquote>$_t</blockquote>', options),
          'Quote-h0[$inner]',
        );
        expect(
          _resolved('<blockquote>$_r</blockquote>', options),
          'Quote-h0[Aligned(center, null, zero)-b0[P(Cap, zero)-b1]]',
        );
        final HtmlBlockNode top = _htmlBlock('<div>$_t</div>', options);
        expect(_resolved('<div>$_t</div>', options), 'Table(a)-h0');
        expect(
          _inlineText(
            resolveHtmlBlockFragment(top).entries!.single.tableCaption!,
          ),
          'Cap',
        );
        expect(
          _resolved('<div>$_r</div>', options),
          'Aligned(center, null, zero)-h0[P(Cap, zero)-b1]',
        );
      });
    }
  });
}
