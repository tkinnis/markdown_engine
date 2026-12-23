// `MarkdownOptions.htmlTagSet`: the tag allowlist `resolveHtml` applies.
//
// Each test names the mutation that fails it.
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show
        isAnonymousParagraph,
        rawAlignedAnchorId,
        rawAlignedHasExplicitAlign,
        rawAlignedIsCenterTag,
        rawHtmlBlockOptions,
        sameHtmlResolutionOptions;
import 'package:markdown_engine/src/security.dart'
    show
        engineHtmlBlockTags,
        engineHtmlPhrasingTags,
        foldsFigureContainers,
        keepsHtmlElement,
        sanitizeRawHtml;
import 'package:test/test.dart';

import '../../../tool/src/default_options_golden.dart';
import '../../../tool/src/github_corpus.dart';
import '../../../tool/src/github_html_normalizer.dart';
import 'support/html_block_shape.dart';
import 'support/repo_root.dart' show readRepoFile;
import 'support/showcase.dart' show showcaseMainPath, showcaseOptions;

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
    TableNode() => _describeTable(b, id, list),
    BlockQuoteNode() => 'Quote$id[${list(b.children)}]',
    _ => '${b.runtimeType}$id',
  };
}

String _describeTable(
  TableNode b,
  String id,
  String Function(List<MarkdownBlockNode>) list,
) {
  final String rows = b.rows
      .map(
        (List<TableCellNode> r) =>
            r.map((TableCellNode c) => _inlineText(c.children)).join('|'),
      )
      .join('/');
  final String caps = b.captions.isEmpty
      ? ''
      : '{${b.captions.map(list).join('; ')}}';
  return 'Table($rows)$caps$id';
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

/// The inlines of the single paragraph [blocks] resolve to, unwrapping a
/// single `div`-scoped [AlignedBlockNode] when present.
List<MarkdownInlineNode> _onlyParagraph(List<MarkdownBlockNode> blocks) {
  final MarkdownBlockNode single = blocks.single;
  if (single is AlignedBlockNode && single.alignment == TableAlignment.none) {
    return (single.children.single as ParagraphNode).children;
  }
  return (single as ParagraphNode).children;
}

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

/// Every block in [blocks] at any depth, an HTML block's resolved blocks and
/// container children included, parents before their children. With
/// [intoFigures] false a figure is listed and its children are not.
Iterable<MarkdownBlockNode> _allBlocks(
  List<MarkdownBlockNode> blocks, {
  bool intoFigures = true,
}) sync* {
  Iterable<MarkdownBlockNode> walk(List<MarkdownBlockNode> children) =>
      _allBlocks(children, intoFigures: intoFigures);
  for (final MarkdownBlockNode b in blocks) {
    yield b;
    if (b is FigureBlockNode && !intoFigures) {
      continue;
    }
    switch (b) {
      case HtmlBlockNode():
        yield* walk(b.resolvedBlocks);
      case BlockQuoteNode():
        yield* walk(b.children);
      case ListNode():
        for (final ListItemNode item in b.items) {
          yield* walk(item.children);
        }
      case AlertNode():
        yield* walk(b.children);
      case DetailsBlockNode():
        yield* walk(b.children);
      case FigureBlockNode():
        yield* walk(b.children);
      case AlignedBlockNode():
        yield* walk(b.children);
      case FootnoteSectionNode():
        yield* walk(b.definitions);
      case FootnoteDefinitionNode():
        yield* walk(b.children);
      default:
        break;
    }
  }
}

/// The block types of [blocks] at any depth, in order.
List<String> _deepShape(List<MarkdownBlockNode> blocks) => _allBlocks(
  blocks,
).map((MarkdownBlockNode b) => '${b.runtimeType}').toList();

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

    // Mutation: drop the `resolveHtml` term from `keepsHtmlElement` (the
    // block parser's figure fold then reads the tag set).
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

    // Mutations: build `_engineResolvedHtmlTags` without spreading
    // `_githubAllowedHtmlTags`; write the pattern as a literal list of tag
    // names that leaves out `figure` (a corpus input holding `<figure>`
    // reads differently under the two sets).
    test('input with no engine-only tag reads as under github', () {
      final RegExp engineOnly = RegExp(
        '<(${<String>[...engineHtmlPhrasingTags, ...engineHtmlBlockTags].join('|')})[\\s/>]',
        caseSensitive: false,
      );
      int compared = 0;
      for (final MapEntry<String, String> e in corpus.entries) {
        if (engineOnly.hasMatch(e.value)) {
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
    // GitHub's file view and comments keep `<mark>`, with its `id`, in
    // paragraphs and HTML blocks. Mutation: leave `mark` out of
    // `_githubAllowedHtmlTags` (every GitHub preset drops the element).
    test('the GitHub tag set keeps <mark> on every path', () {
      for (final MarkdownOptions options in <MarkdownOptions>[
        const MarkdownOptions.github(),
        const MarkdownOptions.githubComment(),
        const MarkdownOptions(resolveHtml: true),
      ]) {
        expect(
          _engine
              .parse('a <mark id="m">b</mark> c\n', options: options)
              .toHtml(),
          '<p>a <mark id="user-content-m">b</mark> c</p>\n',
          reason: '$options',
        );
        expect(
          _engine
              .parse('<div><mark>b</mark></div>\n', options: options)
              .toHtml(),
          '<div><mark>b</mark></div>\n',
          reason: '$options',
        );
        expect(keepsHtmlElement(options, 'mark'), isTrue, reason: '$options');
      }
      expect(engineHtmlPhrasingTags, isNot(contains('mark')));
    });

    // GitHub's file view scrolls `#x` to the element holding
    // `id="user-content-x"`, whichever kept tag holds it. Mutations: no
    // anchor for a GitHub tag's `id` in a paragraph, heading or cell (the
    // view loses the target); `HtmlRenderer` writing that anchor as well as
    // the tag's `id` (two ids in the paragraph written from its nodes).
    test('an id on a GitHub phrasing tag is an anchor the export writes on '
        'the tag', () {
      const String source =
          'a <b id="x">b</b> <mark id="m">M</mark> <span id="s">s</span>\n'
          '\n'
          '## H <sup id="h">1</sup>\n'
          '\n'
          '| <em id="c">c</em> |\n'
          '| --- |\n'
          '| [l <code id="k">k</code>](https://example.com) |\n';
      for (final MarkdownOptions options in <MarkdownOptions>[
        _github,
        const MarkdownOptions.githubComment(),
        _engineSet,
      ]) {
        final MarkdownDocument doc = _engine.parse(source, options: options);
        final List<String> anchors = <String>[];
        void collect(List<MarkdownInlineNode> inlines) {
          for (final MarkdownInlineNode n in inlines) {
            if (n is AnchorInlineNode) {
              anchors.add(n.id);
            } else if (n is LinkNode) {
              collect(n.children);
            }
          }
        }

        for (final MarkdownBlockNode b in doc.blocks) {
          switch (b) {
            case ParagraphNode(:final List<MarkdownInlineNode> children):
              collect(children);
            case HeadingNode(:final List<MarkdownInlineNode> children):
              collect(children);
            case TableNode(
              :final List<TableCellNode> headers,
              :final List<List<TableCellNode>> rows,
            ):
              for (final List<TableCellNode> row in <List<TableCellNode>>[
                headers,
                ...rows,
              ]) {
                for (final TableCellNode cell in row) {
                  collect(cell.children);
                }
              }
            default:
          }
        }
        expect(anchors, <String>[
          'x',
          'm',
          's',
          'h',
          'c',
          'k',
        ], reason: '$options');
        final String html = doc.toHtml();
        for (final (String tag, String id) in <(String, String)>[
          ('b', 'x'),
          ('mark', 'm'),
          ('span', 's'),
          ('sup', 'h'),
          ('em', 'c'),
          ('code', 'k'),
        ]) {
          expect(
            RegExp('id="user-content-$id"').allMatches(html),
            hasLength(1),
            reason: '$options $id: $html',
          );
          expect(
            html,
            contains('<$tag id="user-content-$id">'),
            reason: '$options $id',
          );
        }
        final ParagraphNode paragraph = doc.blocks.first as ParagraphNode;
        expect(
          HtmlRenderer(options: options).render(<MarkdownBlockNode>[
            ParagraphNode(blockId: 'p', children: paragraph.children),
          ]),
          '<p>a <b id="user-content-x">b</b> <mark id="user-content-m">M</mark> '
          '<span id="user-content-s">s</span></p>\n',
          reason: '$options',
        );
      }
    });

    // Mutation: remove `u` from `engineHtmlPhrasingTags`.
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
      expect(off, contains('Raw(<u>)'));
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

    // Mutations: the opposite choice (no anchor, `id` kept on the tag);
    // in paragraphs, emit the anchor while the open tag keeps `id` (two ids
    // in the export). `<mark>` is a GitHub tag: its `id` is an anchor the
    // export writes on the tag, as GitHub writes it.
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
        contains('<mark id="user-content-m">M</mark>'),
      );
    });

    // Mutation: the HTML export writing an anchor inside a link as `<a id>`,
    // as it does outside one (an `<a>` nests in the `<a href>`). The `id` on
    // a `<mark>`, a GitHub tag, stays on the tag inside a link too.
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
        expect(
          RegExp('<mark id="user-content-x">').allMatches(html),
          hasLength(e.value.contains('x') ? 1 : 0),
          reason: '${e.key}: $html',
        );
        for (final String id in e.value.where((String id) => id != 'x')) {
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
        '<p><a href="https://example.com">see <mark id="user-content-x">'
        'here</mark> and <span id="user-content-y"></span>'
        '<abbr title="t">Y</abbr></a></p>\n',
      );
    });

    // The engine set keeps `u`, `cite` and `dfn` with their ids; GitHub's
    // sanitizer unwraps them, and their ids go with them, in the AST as in
    // the export. Mutation: drop `_appendElementIdAnchor` from the engine
    // set's phrasing arm (the engine set loses its targets).
    test('<u id>, <cite id> and <dfn id> keep their targets where the tag '
        'set keeps the element', () {
      const String source =
          '<div><u id="x">u</u> <cite id="y">c</cite> <dfn id="z">d</dfn></div>';
      for (final MarkdownOptions options in <MarkdownOptions>[
        _github,
        _engineSet,
      ]) {
        final bool kept = options.htmlTagSet == MarkdownHtmlTagSet.engine;
        final List<String> shape = _inlineShape(
          _onlyParagraph(_htmlBlock(source, options).resolvedBlocks),
        );
        final String html = _engine.parse(source, options: options).toHtml();
        for (final String id in <String>['x', 'y', 'z']) {
          expect(
            shape.contains('Anchor($id)'),
            kept,
            reason: '$options: $shape',
          );
          expect(
            html.contains('id="user-content-$id"'),
            kept,
            reason: '$options: $html',
          );
        }
      }
    });

    // An element no tag set keeps is unwrapped by the sanitizer with its
    // id, so the AST, like the export, holds no target for it. Mutation:
    // put `label` in GitHub's tag allowlist (its id is drawn and written).
    test('an unwrapped element gives no anchor', () {
      for (final MarkdownOptions options in <MarkdownOptions>[
        _github,
        _engineSet,
      ]) {
        final List<String> shape = _inlineShape(
          _onlyParagraph(
            _htmlBlock(_case('unwrap-ids'), options).resolvedBlocks,
          ),
        );
        expect(shape.where((String s) => s.startsWith('Anchor(')), isEmpty);
        expect(
          _engine.parse(_case('unwrap-ids'), options: options).toHtml(),
          isNot(contains('id=')),
        );
      }
    });
  });

  group('captions in the AST', () {
    const String engineInner = 'Table(a){P(Cap, L1)-b0}-b1';

    // Mutations: drop TableNode.captions in `_convertTable` (the engine-set
    // cases lose `{P(Cap, L1)-b0}`); drop rowless captioned tables when
    // `maxCols == 0` (the rowless cases fail).
    test('one case per resolver branch', () {
      expect(
        _resolved(_case('caption-top'), _engineSet),
        'Table(a){P(Cap, L1)-b0}-h0',
      );
      expect(
        _resolved(_case('caption-top'), _github),
        'P(Cap, L1)-h0, Table(a)-h1',
      );
      expect(
        _resolved(_case('caption-div'), _engineSet),
        'Aligned(none, null, L1)-h0[$engineInner]',
      );
      expect(
        _resolved(_case('caption-div'), _github),
        'Aligned(none, null, L1)-h0[P(Cap, L1)-b0, Table(a)-b1]',
      );
      // Neither tag set keeps `section`: the sanitizer unwraps it, and its
      // table resolves as a top-level one.
      expect(
        _resolved(_case('caption-section'), _engineSet),
        'Table(a){P(Cap, L1)-b0}-h0',
      );
      expect(
        _resolved(_case('caption-section'), _github),
        'P(Cap, L1)-h0, Table(a)-h1',
      );
      expect(
        _resolved(_case('caption-blockquote'), _engineSet),
        'Quote-h0[$engineInner]',
      );
      // GitHub's set unwraps the caption; the second pass fosters its text
      // before the table, so the paragraph comes first.
      expect(
        _resolved(_case('caption-blockquote'), _github),
        'Quote-h0[P(Cap, L1)-b0, Table(a)-b1]',
      );
      expect(
        _resolved(_case('caption-rowless-blockquote'), _engineSet),
        'Quote-h0[Table(){P(Cap, L1)-b0}-b1]',
      );
      expect(
        _resolved(_case('caption-rowless-blockquote'), _github),
        'Quote-h0[P(Cap, L1)-b0]',
      );
      expect(
        _resolved(_case('caption-rowless'), _engineSet),
        'Table(){P(Cap, L1)-b0}-h0',
      );
      expect(_resolved(_case('caption-rowless'), _github), 'P(Cap, L1)-h0');
    });

    // Mutation: omit TableNode.captions from childBlockListsOf or renderedText
    // (the rendered text and block path lose the caption).
    test('caption lives on TableNode.captions in reading order', () {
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
        final TableNode table = node.resolvedBlocks.single as TableNode;
        expect(table.captions, hasLength(1), reason: name);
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
        expect(path[path.length - 2], same(table), reason: name);
        expect(table.span.startLine, 1, reason: name);
        // The table's own span: from `<table` to the end of `</table>`.
        expect(
          table.span.startOffset,
          _case(name).indexOf('<table'),
          reason: name,
        );
        expect(
          table.span.endOffset,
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

    // Mutation: write no generated id on a heading inside a caption.
    test(
      'a heading inside a caption keeps its block node and exports its id',
      () {
        final MarkdownDocument doc = _engine.parse(
          _case('caption-heading'),
          options: _engineSet,
        );
        final String out = doc.toHtml();
        expect(doc.outline.map((MarkdownOutlineItem o) => o.slug), <String>[
          'caption-heading',
          'after',
        ]);
        expect(
          out,
          contains(
            '<caption><h2 id="user-content-caption-heading">Caption heading</h2>'
            '</caption>',
          ),
        );
        expect(out, contains('<h2 id="user-content-after">After</h2>'));
      },
    );

    // Mutation: keep only the first caption in `_convertTable`.
    test('every caption is kept in DOM order in both export and AST', () {
      expect(
        html(_case('caption-two')),
        '<table><caption>One</caption><caption>Two</caption>'
        '<tbody><tr><td>a</td></tr></tbody></table>',
      );
      expect(
        _resolved(_case('caption-two'), _engineSet),
        'Table(a){P(One, L1)-b0; P(Two, L1)-b1}-h0',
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
      // HTML5's "in caption" mode closes the caption at `<tr>` and at a
      // cell, so the view keeps the row the export (read by its frames)
      // writes into the caption.
      expect(
        _resolved(_case('caption-unclosed-tr'), _engineSet),
        'Table(a){P(Cap, L1)-b0}-h0',
      );
      expect(
        html(_case('caption-unclosed-tr')),
        '<table><caption>Cap</caption><tbody><tr><td>a</td></tr></tbody></table>',
      );
      expect(
        _resolved(_case('caption-unclosed-cell-tbody'), _engineSet),
        'Table(x/a){P(A, L1)-b0}-h0',
      );
      expect(
        html(_case('caption-unclosed-cell-tbody')),
        '<table><caption>A</caption><tbody><tr><td>x</td></tr></tbody>'
        '<tbody><tr><td>a</td></tr></tbody></table>',
      );
      // `<tr>` closes an open `<colgroup>` while leaving an open `<caption>`
      // intact, so `caption-unclosed-colgroup` keeps both its caption and row.
      // Mutation: omit `'colgroup'` from `_openingTagCloseRules['tr']` (loses
      // row `a`) or add `'caption'` (breaks `caption-unclosed-tr` above).
      expect(
        _resolved(_case('caption-unclosed-colgroup'), _engineSet),
        'Table(a){P(Cap, L1)-b0}-h0',
      );
      expect(
        html(_case('caption-unclosed-colgroup')),
        '<table><caption>Cap</caption><tbody><tr><td>a</td></tr></tbody></table>',
      );
      // A table inside the caption keeps its rows as a real nested TableNode;
      // once it closes, the row after it is the caption's again, as in the
      // tree builder.
      expect(
        _resolved(_case('caption-nested-table'), _engineSet),
        'Table(c/a){P(A, L1)-b0, Table(x)-b1, P(B, L1)-b2}-h0',
      );
      expect(
        html(_case('caption-nested-table')),
        '<table><caption>A<table><tbody><tr><td>x</td></tr></tbody></table>B'
        '</caption><tbody><tr><td>c</td></tr><tr><td>a</td></tr></tbody>'
        '</table>',
      );
    });

    // Mutations: keep a caption whenever a table frame is open anywhere on
    // the stack (the cell case writes a caption the AST lacks); run the
    // tree builder's closings for a caption that is not kept (the cell case
    // writes bare text in a row); count an implicit tbody frame in the keep
    // test (the row-before-cell case drops its caption); drop post-cell stray
    // nodes in `parseTr` (`caption-in-cell` renders `'x'` instead of `'xCapy'`);
    // skip unlisted wrapper elements in `_convertTable`
    // (`caption-in-unlisted-wrapper` drops `'X'`).
    test('a caption is kept where the export frames make it the table\'s', () {
      expect(
        html(_case('caption-stray-div')),
        html(_case('caption-stray-div'), _github),
      );
      expect(html(_case('caption-stray-div')), '<div>Cap</div>');
      expect(
        _resolved(_case('caption-stray-div'), _engineSet),
        'Aligned(none, null, L1)-h0[P(Cap, L1)-b0]',
      );

      // HTML5 closes the cell and the row at the caption. The engine tag set
      // keeps the caption on the table; GitHub's tag set drops the caption
      // element and fosters its text before the table.
      expect(
        html(_case('caption-in-cell')),
        'y<table><tbody><tr><td>x</td></tr></tbody><caption>Cap</caption>'
        '<tbody><tr><td>z</td></tr></tbody></table>',
      );
      expect(
        html(_case('caption-in-cell'), _github),
        'yCap<table><tbody><tr><td>x</td></tr></tbody>'
        '<tbody><tr><td>z</td></tr></tbody></table>',
      );
      // HTML5 closes the cell and the row at the caption: `y` is fostered
      // before the table and `z` starts a row of its own.
      expect(
        _resolved(_case('caption-in-cell'), _engineSet),
        'P(y, L1)-h0, Table(x/z){P(Cap, L1)-b1}-h1',
      );

      expect(
        _resolved(_case('caption-row-before-cell'), _engineSet),
        'Table(a){P(Cap, L1)-b0}-h0',
      );
      expect(
        html(_case('caption-row-before-cell')),
        '<table><tbody><tr></tr></tbody><caption>Cap</caption>'
        '<tbody><tr><td>a</td></tr></tbody></table>',
      );

      expect(
        _resolved(_case('caption-after-rows'), _engineSet),
        'Table(a){P(Cap, L1)-b0}-h0',
      );
      expect(
        html(_case('caption-after-rows')),
        '<table><tbody><tr><td>a</td></tr></tbody><caption>Cap</caption></table>',
      );

      // Unlisted wrapper elements inside `<table>` resolve the nested caption
      // under `_engineSet` and foster-parent its text as a preceding paragraph
      // under `_github`.
      expect(
        html(_case('caption-in-unlisted-wrapper')),
        '<table><caption>X</caption><tbody><tr><td>a</td></tr></tbody></table>',
      );
      expect(
        html(_case('caption-in-unlisted-wrapper'), _github),
        'X<table><tbody><tr><td>a</td></tr></tbody></table>',
      );
      expect(
        _resolved(_case('caption-in-unlisted-wrapper'), _engineSet),
        'Table(a){P(X, L1)-b0}-h0',
      );
      expect(
        _resolved(_case('caption-in-unlisted-wrapper'), _github),
        'P(X, L1)-h0, Table(a)-h1',
      );

      // Mutation: leave `'colgroup'` out of the tree builder's cell and row
      // close targets -> `<tbody>` pops the silent `<colgroup>` instead of
      // `<caption>`, swallowing row `C` into the caption.
      const String colgroupInCaptionTr =
          '<table><caption>A<td>x<colgroup><tr><td>B</td></tr>'
          '<tbody><tr><td>C</td></tr></tbody></table>';
      expect(
        html(colgroupInCaptionTr),
        '<table><caption>A</caption><tbody><tr><td>x</td></tr></tbody>'
        '<tbody><tr><td>B</td></tr></tbody>'
        '<tbody><tr><td>C</td></tr></tbody></table>',
      );
      // HTML5 closes the caption at the cell and the cell at the colgroup,
      // so the view keeps every row.
      expect(
        _resolved(colgroupInCaptionTr, _engineSet),
        'Table(x/B/C){P(A, L1)-b0}-h0',
      );

      const String colgroupInCaptionTd =
          '<table><caption>A<td>x<colgroup><td>B</td>'
          '<tbody><tr><td>C</td></tr></tbody></table>';
      expect(
        html(colgroupInCaptionTd),
        '<table><caption>A</caption><tbody><tr><td>x</td></tr></tbody>'
        '<tbody><tr><td>B</td></tr></tbody>'
        '<tbody><tr><td>C</td></tr></tbody></table>',
      );
      expect(
        _resolved(colgroupInCaptionTd, _engineSet),
        'Table(x/B/C){P(A, L1)-b0}-h0',
      );

      const String colgroupThenDirectCell =
          '<table><caption>Cap<colgroup><td>a</td></table>';
      expect(
        html(colgroupThenDirectCell),
        '<table><caption>Cap</caption><tbody><tr><td>a</td></tr></tbody></table>',
      );
      expect(
        _resolved(colgroupThenDirectCell, _engineSet),
        'Table(a){P(Cap, L1)-b0}-h0',
      );

      // A `<div>` or `<blockquote>` met in a table is fostered before it, and
      // HTML5 clears the stack back to the table at `<caption>`, so the
      // caption is the table's: kept in TableNode.captions under the engine
      // set, its text fostered by the second pass under GitHub's, which
      // unwraps it. The export writes the same tree: the caption inside the
      // table under the engine set, its text before the table under GitHub's.
      const String captionInAllowedDiv =
          '<table><div><caption>X</caption></div><tr><td>a</td></tr></table>';
      expect(
        html(captionInAllowedDiv),
        '<div></div><table><caption>X</caption><tbody><tr><td>a</td></tr>'
        '</tbody></table>',
      );
      expect(
        html(captionInAllowedDiv, _github),
        '<div></div>X<table><tbody><tr><td>a</td></tr></tbody></table>',
      );
      expect(
        _resolved(captionInAllowedDiv, _engineSet),
        'Aligned(none, null, L1)-h0[], Table(a){P(X, L1)-b1}-h1',
      );
      expect(
        _resolved(captionInAllowedDiv, _github),
        'Aligned(none, null, L1)-h0[], P(X, L1)-h1, Table(a)-h2',
      );

      const String captionInAllowedQuote =
          '<table><blockquote><caption>X</caption></blockquote>'
          '<tr><td>a</td></tr></table>';
      expect(
        _resolved(captionInAllowedQuote, _engineSet),
        'Table(a){P(X, L1)-b0}-h0',
      );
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
        _resolved(_case('center-align'), const MarkdownOptions()),
      );
      expect(_resolved(_case('center-id'), _github), 'P(Mid, L1)-h0');
    });

    // Mutation: build the converter's `center` arm with `isCenterTag: false`
    // -> the split `<center>` reads as no center tag.
    test('folds split <center> across blank lines under engine tag set only', () {
      final String splitSrc = _case('center-split');
      final MarkdownDocument engineDoc = _engine.parse(
        splitSrc,
        options: _engineSet,
      );
      expect(engineDoc.blocks.length, 1);
      expect(engineDoc.blocks.single, isA<AlignedBlockNode>());
      final AlignedBlockNode aligned =
          engineDoc.blocks.single as AlignedBlockNode;
      expect(aligned.alignment, TableAlignment.center);
      expect(rawAlignedAnchorId(aligned), isNull);
      expect(rawAlignedIsCenterTag(aligned), isTrue);
      expect(rawAlignedHasExplicitAlign(aligned), isFalse);
      expect(aligned.children.single, isA<ParagraphNode>());
      expect(aligned.children.single.toPlainText(), 'between');
      expect(
        engineDoc.toHtml(),
        '<center>\n<p><em>between</em></p>\n</center>\n',
      );

      final MarkdownDocument withId = _engine.parse(
        '<center id="hero">\n\n*between*\n\n</center>\n',
        options: _engineSet,
      );
      expect(withId.blocks.single, isA<AlignedBlockNode>());
      expect(
        rawAlignedAnchorId(withId.blocks.single as AlignedBlockNode),
        'hero',
      );
      expect(
        withId.toHtml(),
        '<center id="user-content-hero">\n<p><em>between</em></p>\n</center>\n',
      );

      final MarkdownDocument withAlign = _engine.parse(
        '<center align="left" id="hero">\n\n*between*\n\n</center>\n',
        options: _engineSet,
      );
      // A `<center>` centres whatever its `align` says, as a browser draws
      // it and as a `<center>` inside one HTML block reads; the export keeps
      // the attribute the author wrote.
      final AlignedBlockNode alignedLeft =
          withAlign.blocks.single as AlignedBlockNode;
      expect(alignedLeft.alignment, TableAlignment.center);
      expect(rawAlignedIsCenterTag(alignedLeft), isTrue);
      expect(rawAlignedHasExplicitAlign(alignedLeft), isFalse);
      expect(
        withAlign.toHtml(),
        '<center align="left" id="user-content-hero">\n<p><em>between</em></p>\n</center>\n',
      );

      final MarkdownDocument githubDoc = _engine.parse(
        splitSrc,
        options: _github,
      );
      // The github set drops the `<center>` and keeps its content: the run
      // maps to the one paragraph it holds.
      expect(githubDoc.blocks.single, isA<ParagraphNode>());
      expect(githubDoc.toHtml(), '\n<p><em>between</em></p>\n\n');

      final MarkdownDocument defaultDoc = _engine.parse(splitSrc);
      expect(defaultDoc.blocks.length, 3);
      expect(defaultDoc.blocks[0], isA<HtmlBlockNode>());
    });

    // Mutation: drop `isCenterTag` or `hasExplicitAlign` in
    // `ast_walkers.dart`'s `createFrozenAlignedBlockNode` rebuilds ->
    // rebuilding the split `<center>` during heading slug resolution turns
    // `<center>` into `<div align="center">` in `toHtml()`.
    test(
      'split <center> holding a heading preserves center tag across slug walks',
      () {
        const String source =
            '<center id="hero">\n\n# Centered Title\n\n</center>\n\n# Centered Title\n';
        final MarkdownDocument doc = _engine.parse(source, options: _engineSet);
        expect(doc.blocks.length, 2);
        expect(doc.blocks.first, isA<AlignedBlockNode>());
        final AlignedBlockNode aligned = doc.blocks.first as AlignedBlockNode;
        expect(rawAlignedIsCenterTag(aligned), isTrue);
        expect(rawAlignedHasExplicitAlign(aligned), isFalse);
        final HeadingNode inner = aligned.children.single as HeadingNode;
        final HeadingNode outer = doc.blocks[1] as HeadingNode;
        expect(inner.slug, 'centered-title');
        expect(outer.slug, 'centered-title-1');
        expect(
          doc.toHtml(),
          '<center id="user-content-hero">\n<h1 id="user-content-centered-title">Centered Title</h1>\n</center>\n<h1 id="user-content-centered-title-1">Centered Title</h1>\n',
        );
        expect(
          doc.toHtml(
            render: const MarkdownHtmlRenderOptions(
              headingIds: MarkdownHtmlHeadingIds.none,
            ),
          ),
          '<center id="user-content-hero">\n<h1>Centered Title</h1>\n</center>\n<h1>Centered Title</h1>\n',
        );

        // Incremental edit inserting a duplicate heading ahead of the split
        // `<center>` triggers `recomputeSlugsAndOutline` rebuilds on the
        // shifted `AlignedBlockNode`.
        const IncrementalMarkdownParser inc = IncrementalMarkdownParser();
        const String edited = '# Centered Title\n\n$source';
        final IncrementalParseResult incRes = inc.parseIncremental(
          edited,
          previousDocument: doc,
          options: _engineSet,
        );
        final AlignedBlockNode shiftedAligned =
            incRes.document.blocks[1] as AlignedBlockNode;
        expect(rawAlignedIsCenterTag(shiftedAligned), isTrue);
        expect(
          (shiftedAligned.children.single as HeadingNode).slug,
          'centered-title-1',
        );
        expect(
          incRes.document.toHtml(),
          _engine.parse(edited, options: _engineSet).toHtml(),
        );
      },
    );

    // Mutation: keep 2-bit `state & 3` mask with `kind == 4` in
    // `_advanceHtmlContainerState` -> settles `<center>` prematurely before
    // `</center>`; omit `isCenterTag` / `hasExplicitAlign` in
    // `inline_parser.dart`'s `_rawBlockMatches` / `_resolveCarriedBlock` ->
    // drops `<center>` to `<div align="center">` or keeps stale identity on
    // carry-over.
    test(
      'split <center> stays open while streaming and preserves center tag on carry-over',
      () {
        const String source =
            '<center id="hero">\n\n*between*\n\n</center>\n\nAfter.\n';
        final StreamingMarkdownController stream = StreamingMarkdownController(
          options: _engineSet,
        );
        stream.append('<center id="hero">\n\n');
        expect(stream.settledPrefixBlockCount, 0);
        stream.append('*between*\n\n');
        expect(stream.settledPrefixBlockCount, 0);
        stream.append('</center>\n\n');
        stream.append('After.\n');
        final MarkdownDocument finished = stream.finish();
        final MarkdownDocument full = _engine.parse(
          source,
          options: _engineSet,
        );
        expect(finished.toHtml(), full.toHtml());
        expect(
          finished.toHtml(),
          '<center id="user-content-hero">\n<p><em>between</em></p>\n</center>\n<p>After.</p>\n',
        );
        expect(finished.blocks.first, isA<AlignedBlockNode>());
        expect(
          rawAlignedIsCenterTag(finished.blocks.first as AlignedBlockNode),
          isTrue,
        );

        // Carry-over through `IncrementalMarkdownParser` fallback (adding a
        // link definition triggers `FallbackIdCarryOver` -> `_rawBlockMatches`
        // and `_resolveCarriedBlock` in `inline_parser.dart`).
        const IncrementalMarkdownParser inc = IncrementalMarkdownParser();
        final AlignedBlockNode prevCenter =
            full.blocks.first as AlignedBlockNode;
        const String withDef =
            '<center id="hero">\n\n*between*\n\n</center>\n\n[ref]: https://example.com\n\nAfter.\n';
        final IncrementalParseResult carriedRes = inc.parseIncremental(
          withDef,
          previousDocument: full,
          options: _engineSet,
        );
        final AlignedBlockNode carried =
            carriedRes.document.blocks.first as AlignedBlockNode;
        expect(carried.blockId, prevCenter.blockId);
        expect(
          identical(carried.contentIdentity, prevCenter.contentIdentity),
          isTrue,
        );
        expect(rawAlignedIsCenterTag(carried), isTrue);
        expect(
          carriedRes.document.toHtml(),
          '<center id="user-content-hero">\n<p><em>between</em></p>\n</center>\n<p>After.</p>\n',
        );

        // Changing `<center>` to `<div align="center">` must not reuse
        // `_isCenterTag` or `contentIdentity`.
        const String swappedToDiv =
            '<div align="center" id="hero">\n\n*between*\n\n</div>\n\nAfter.\n';
        final IncrementalParseResult swappedRes = inc.parseIncremental(
          swappedToDiv,
          previousDocument: full,
          options: _engineSet,
        );
        final AlignedBlockNode swapped =
            swappedRes.document.blocks.first as AlignedBlockNode;
        expect(rawAlignedIsCenterTag(swapped), isFalse);
        expect(
          identical(swapped.contentIdentity, prevCenter.contentIdentity),
          isFalse,
        );
        expect(
          swappedRes.document.toHtml(),
          '<div align="center" id="user-content-hero">\n<p><em>between</em></p>\n</div>\n<p>After.</p>\n',
        );
      },
    );

    // Mutation: ignore the end tag of a block container in the tree
    // builder's "in body" end-tag arm (no `_popUntil`) -> each `<center>`
    // stays open past its end tag.
    test(
      'split <center> closes cleanly inside multi-line HTML blocks without dropping content or merging siblings',
      () {
        final MarkdownDocument withPre = _engine.parse(
          '<center>\n\n*between*\n\n<p>inside</p>\n</center>\n',
          options: _engineSet,
        );
        expect(withPre.blocks.length, 1);
        final AlignedBlockNode preAligned =
            withPre.blocks.single as AlignedBlockNode;
        expect(preAligned.children.length, 2);
        expect(preAligned.children[0], isA<ParagraphNode>());
        // The raw `<p>` the run holds maps to a paragraph of its own.
        expect(preAligned.children[1], isA<ParagraphNode>());
        expect(preAligned.children[1].toPlainText(), 'inside');
        expect(
          withPre.toHtml(),
          '<center>\n<p><em>between</em></p>\n<p>inside</p>\n</center>\n',
        );

        final MarkdownDocument withPost = _engine.parse(
          '<center>\n\n*between*\n\n</center>\n<p>after</p>\n',
          options: _engineSet,
        );
        expect(withPost.blocks.length, 2);
        expect(withPost.blocks[0], isA<AlignedBlockNode>());
        expect((withPost.blocks[0] as AlignedBlockNode).children.length, 1);
        expect(withPost.blocks[1], isA<HtmlBlockNode>());
        expect(
          withPost.toHtml(),
          '<center>\n<p><em>between</em></p>\n</center>\n<p>after</p>\n',
        );

        final MarkdownDocument withBoth = _engine.parse(
          '<center>\n\n*between*\n\n<p>inside</p>\n</center>\n<p>after</p>\n',
          options: _engineSet,
        );
        expect(withBoth.blocks.length, 2);
        expect((withBoth.blocks[0] as AlignedBlockNode).children.length, 2);
        expect(
          withBoth.toHtml(),
          '<center>\n<p><em>between</em></p>\n<p>inside</p>\n</center>\n<p>after</p>\n',
        );

        final MarkdownDocument siblings = _engine.parse(
          '<center>\n\n*one*\n\n</center>\n<center>\n\n*two*\n\n</center>\n',
          options: _engineSet,
        );
        expect(siblings.blocks.length, 2);
        expect(siblings.blocks[0], isA<AlignedBlockNode>());
        expect(siblings.blocks[1], isA<AlignedBlockNode>());
        expect(
          rawAlignedIsCenterTag(siblings.blocks[0] as AlignedBlockNode),
          isTrue,
        );
        expect(
          rawAlignedIsCenterTag(siblings.blocks[1] as AlignedBlockNode),
          isTrue,
        );
        expect(
          siblings.toHtml(),
          '<center>\n<p><em>one</em></p>\n</center>\n<center>\n<p><em>two</em></p>\n</center>\n',
        );

        final MarkdownDocument sameLine = _engine.parse(
          '<center>\n\n*between*\n\n<p>inside</p></center><p>after</p>\n',
          options: _engineSet,
        );
        expect(sameLine.blocks.length, 2);
        expect(sameLine.blocks[1], isA<HtmlBlockNode>());
        // The run writes the HTML block's tags as written.
        expect(
          sameLine.toHtml(),
          '<center>\n<p><em>between</em></p>\n<p>inside</p></center><p>after</p>\n',
        );
      },
    );

    // Mutation: drop the previous document's run index from the full-parse
    // route of `parseIncremental` -> the edit inside the `<center>` splices
    // the Markdown layer and stops equal to a full parse.
    test(
      'split <center> edited inside and after its run equals a full parse and keeps its ids',
      () {
        const IncrementalMarkdownParser inc = IncrementalMarkdownParser();
        const String source =
            'Intro.\n\n<center align="left" id="hero">\n\n*para one*\n\n*para two*\n\n</center>\n\nMiddle.\n\nTail.\n';
        final MarkdownDocument doc = _engine.parse(source, options: _engineSet);
        expect(doc.blocks.length, 4);

        final String editedInside = source.replaceFirst(
          '*para two*',
          '*para two edited*',
        );
        final IncrementalParseResult incInside = inc.parseIncremental(
          editedInside,
          previousDocument: doc,
          options: _engineSet,
        );
        expect(
          incInside.document.toHtml(),
          _engine.parse(editedInside, options: _engineSet).toHtml(),
        );
        final AlignedBlockNode editedCenter =
            incInside.document.blocks[1] as AlignedBlockNode;
        expect(editedCenter.alignment, TableAlignment.center);
        expect(rawAlignedIsCenterTag(editedCenter), isTrue);
        expect(rawAlignedHasExplicitAlign(editedCenter), isFalse);
        expect(editedCenter.blockId, doc.blocks[1].blockId);
        expect(
          incInside.document.blocks.first.blockId,
          doc.blocks.first.blockId,
        );

        final String editedTail = source.replaceFirst('Tail.', 'Tail edited.');
        final IncrementalParseResult incTail = inc.parseIncremental(
          editedTail,
          previousDocument: doc,
          options: _engineSet,
        );
        expect(
          incTail.document.toHtml(),
          _engine.parse(editedTail, options: _engineSet).toHtml(),
        );
        for (int i = 0; i < 3; i++) {
          expect(incTail.document.blocks[i].blockId, doc.blocks[i].blockId);
          expect(
            identical(
              incTail.document.blocks[i].contentIdentity,
              doc.blocks[i].contentIdentity,
            ),
            isTrue,
          );
        }

        const String siblingSource =
            'Intro.\n\n<center>\n\n*one*\n\n</center>\n<center>\n\n*two*\n\n</center>\n\nTail.\n';
        final MarkdownDocument sibDoc = _engine.parse(
          siblingSource,
          options: _engineSet,
        );
        expect(sibDoc.blocks.length, 4);

        final String sibEdited = siblingSource.replaceFirst(
          '*two*',
          '*two edited*',
        );
        final IncrementalParseResult incSib = inc.parseIncremental(
          sibEdited,
          previousDocument: sibDoc,
          options: _engineSet,
        );
        expect(
          incSib.document.toHtml(),
          _engine.parse(sibEdited, options: _engineSet).toHtml(),
        );
        expect(incSib.document.blocks[2], isA<AlignedBlockNode>());

        final String sibTailEdited = siblingSource.replaceFirst(
          'Tail.',
          'Tail edited.',
        );
        final IncrementalParseResult incSibTail = inc.parseIncremental(
          sibTailEdited,
          previousDocument: sibDoc,
          options: _engineSet,
        );
        expect(
          incSibTail.document.toHtml(),
          _engine.parse(sibTailEdited, options: _engineSet).toHtml(),
        );
        for (int i = 0; i < 3; i++) {
          expect(
            incSibTail.document.blocks[i].blockId,
            sibDoc.blocks[i].blockId,
          );
        }
      },
    );

    // Mutation: ignore the end tag of a block container in the tree
    // builder's "in body" end-tag arm (no `_popUntil`) -> the inner
    // `<center>` takes in `After inner.`.
    test(
      'nested split <center> preserves depth, and an alert inside it is a blockquote under topLevel and an alert under anyDepth',
      () {
        const String nestedSrc =
            '<center id="outer">\n\nOuter.\n\n<center id="inner">\n\n*inner*\n\n</center>\n\nAfter inner.\n\n</center>\n';
        final MarkdownDocument nestedDoc = _engine.parse(
          nestedSrc,
          options: _engineSet,
        );
        expect(nestedDoc.blocks.length, 1);
        final AlignedBlockNode outer =
            nestedDoc.blocks.single as AlignedBlockNode;
        expect(rawAlignedIsCenterTag(outer), isTrue);
        expect(rawAlignedAnchorId(outer), 'outer');
        expect(outer.children.length, 3);
        expect(outer.children[1], isA<AlignedBlockNode>());
        final AlignedBlockNode inner = outer.children[1] as AlignedBlockNode;
        expect(rawAlignedIsCenterTag(inner), isTrue);
        expect(rawAlignedAnchorId(inner), 'inner');
        expect(
          nestedDoc.toHtml(),
          '<center id="user-content-outer">\n<p>Outer.</p>\n<center id="user-content-inner">\n<p><em>inner</em></p>\n</center>\n<p>After inner.</p>\n</center>\n',
        );

        final MarkdownDocument stackedClose = _engine.parse(
          '<center>\n\n<center>\n\n*inner*\n\n</center>\n</center>\n',
          options: _engineSet,
        );
        expect(
          stackedClose.toHtml(),
          '<center>\n<center>\n<p><em>inner</em></p>\n</center>\n</center>\n',
        );

        const String alertSrc =
            '<center>\n\n> [!NOTE]\n> Inside center.\n\n</center>\n';
        final MarkdownDocument topLevelAlert = _engine.parse(
          alertSrc,
          options: _engineSet,
        );
        // The engine tag set keeps `<center>`, so the quote is not at the
        // top level of the run's HTML, and GitHub draws an alert only from a
        // blockquote its HTML leaves there: under topLevel the quote inside
        // the element starts with the marker line as written, as one inside
        // a raw `<div>` does; anyDepth keeps it an alert.
        expect(
          (topLevelAlert.blocks.single as AlignedBlockNode).children.single,
          isA<BlockQuoteNode>(),
        );
        expect(
          topLevelAlert.toHtml(),
          '<center>\n<blockquote>\n<p>[!NOTE]\nInside center.</p>\n'
          '</blockquote>\n</center>\n',
        );

        final MarkdownDocument anyDepthAlert = _engine.parse(
          alertSrc,
          options: _engineSet.copyWith(
            alertPlacement: MarkdownAlertPlacement.anyDepth,
          ),
        );
        expect(
          (anyDepthAlert.blocks.single as AlignedBlockNode).children.single,
          isA<AlertNode>(),
        );
        expect(
          anyDepthAlert.toHtml(),
          '<center>\n<div class="markdown-alert markdown-alert-note">\n'
          '<p class="markdown-alert-title">Note</p>\n<p>Inside center.</p>\n'
          '</div>\n</center>\n',
        );
      },
    );

    // Mutation: return `rebindMatchedBlock`'s body without
    // `carryRunAttachment` -> a matched `<center>` loses its run attachment,
    // which the debug check after `reconcileBlockIds` reports.
    test(
      'split <center> keeps its center tag and the attributes it was written with across shiftSpan, hashing, equality, reconciliation, slug walks, and carry-over',
      () {
        const IncrementalMarkdownParser inc = IncrementalMarkdownParser();
        // Both lines are 23 chars so blockId, span and children match while
        // only the `align` the author wrote differs.
        const String explicitCenter =
            '<center align="center">\n\n*x*\n\n</center>\n';
        const String implicitCenter =
            '<center               >\n\n*x*\n\n</center>\n';
        final AlignedBlockNode bExp =
            _engine.parse(explicitCenter, options: _engineSet).blocks.single
                as AlignedBlockNode;
        final AlignedBlockNode bImp =
            _engine.parse(implicitCenter, options: _engineSet).blocks.single
                as AlignedBlockNode;
        // A `<center>` centres whatever its `align` says, so the two read as
        // one node; each run's export writes the tag as written.
        expect(bExp.blockId, bImp.blockId);
        expect(bExp.span, bImp.span);
        expect(bExp.alignment, TableAlignment.center);
        expect(bImp.alignment, TableAlignment.center);
        expect(rawAlignedIsCenterTag(bExp), isTrue);
        expect(rawAlignedIsCenterTag(bImp), isTrue);
        expect(rawAlignedHasExplicitAlign(bExp), isFalse);
        expect(rawAlignedHasExplicitAlign(bImp), isFalse);
        expect(bExp.contentHash, bImp.contentHash);
        expect(bExp == bImp, isTrue);

        final AlignedBlockNode shifted = bExp.shiftSpan(5, 1);
        expect(rawAlignedIsCenterTag(shifted), isTrue);
        expect(shifted.span.startOffset, bExp.span.startOffset + 5);

        // Matched prefix and shifted suffix -> rebindMatchedBlock.
        final MarkdownDocument prev = _engine.parse(
          '$explicitCenter\nTail 1.\n',
          options: _engineSet,
        );
        final MarkdownDocument nextSame = _engine.parse(
          '$explicitCenter\nTail 2.\n',
          options: _engineSet,
        );
        final MarkdownDocument recSame = reconcileBlockIds(prev, nextSame);
        final AlignedBlockNode matched =
            recSame.blocks.first as AlignedBlockNode;
        expect(matched.blockId, prev.blocks.first.blockId);
        expect(
          identical(matched.contentIdentity, prev.blocks.first.contentIdentity),
          isTrue,
        );
        expect(rawAlignedIsCenterTag(matched), isTrue);
        expect(recSame.toHtml(), startsWith('<center align="center">\n'));

        final MarkdownDocument nextShiftedSame = _engine.parse(
          'Lead.\n\n$explicitCenter\nTail 1.\n',
          options: _engineSet,
        );
        final MarkdownDocument recShiftedSame = reconcileBlockIds(
          prev,
          nextShiftedSame,
        );
        final AlignedBlockNode matchedShifted =
            recShiftedSame.blocks[1] as AlignedBlockNode;
        expect(matchedShifted.blockId, prev.blocks.first.blockId);
        expect(matchedShifted.span, isNot(prev.blocks.first.span));
        expect(
          identical(
            matchedShifted.contentIdentity,
            prev.blocks.first.contentIdentity,
          ),
          isTrue,
        );
        expect(rawAlignedIsCenterTag(matchedShifted), isTrue);
        expect(recShiftedSame.toHtml(), contains('<center align="center">\n'));

        // The written `align` changes and the node is matched by content:
        // it keeps its id and identity, and exports the next document's tag.
        final MarkdownDocument nextImp = _engine.parse(
          '$implicitCenter\nTail 1.\n',
          options: _engineSet,
        );
        final MarkdownDocument recToImp = reconcileBlockIds(prev, nextImp);
        final AlignedBlockNode changedToImp =
            recToImp.blocks.first as AlignedBlockNode;
        expect(changedToImp.blockId, prev.blocks.first.blockId);
        expect(rawAlignedIsCenterTag(changedToImp), isTrue);
        expect(recToImp.toHtml(), startsWith('<center>\n'));
        expect(recToImp.toHtml(), nextImp.toHtml());

        final MarkdownDocument recToExp = reconcileBlockIds(nextImp, prev);
        final AlignedBlockNode changedToExp =
            recToExp.blocks.first as AlignedBlockNode;
        expect(changedToExp.blockId, nextImp.blocks.first.blockId);
        expect(rawAlignedIsCenterTag(changedToExp), isTrue);
        expect(recToExp.toHtml(), startsWith('<center align="center">\n'));
        expect(recToExp.toHtml(), prev.toHtml());

        // Unmatched newly inserted block -> rebindBlockIdsWithAllocator.
        final MarkdownDocument prevIntro = _engine.parse(
          'Intro.\n',
          options: _engineSet,
        );
        final MarkdownDocument nextInserted = _engine.parse(
          'Intro.\n\n$explicitCenter',
          options: _engineSet,
        );
        final MarkdownDocument recIns = reconcileBlockIds(
          prevIntro,
          nextInserted,
        );
        final AlignedBlockNode allocated = recIns.blocks[1] as AlignedBlockNode;
        expect(rawAlignedIsCenterTag(allocated), isTrue);
        expect(recIns.toHtml(), contains('<center align="center">\n'));

        // Child edit inside `<center align="center">` -> rebindChangedBlock.
        final MarkdownDocument prevChild = _engine.parse(
          '<center align="center">\n\nOne.\n\nTwo.\n\n</center>\n',
          options: _engineSet,
        );
        final MarkdownDocument nextChild = _engine.parse(
          '<center align="center">\n\nOne.\n\nTwo edited.\n\n</center>\n',
          options: _engineSet,
        );
        final MarkdownDocument recChild = reconcileBlockIds(
          prevChild,
          nextChild,
        );
        final AlignedBlockNode rebound =
            recChild.blocks.single as AlignedBlockNode;
        expect(rebound.blockId, prevChild.blocks.single.blockId);
        expect(rawAlignedIsCenterTag(rebound), isTrue);
        expect(
          rebound.children.first.blockId,
          (prevChild.blocks.single as AlignedBlockNode).children.first.blockId,
        );
        expect(recChild.toHtml(), nextChild.toHtml());

        // Slug walk rebuild on `<center align="left">` -> recomputeSlugsAndOutline.
        const String slugBase =
            '<center align="left" id="hero">\n\n# Centered Title\n\n</center>\n\n# Centered Title\n';
        final MarkdownDocument slugDoc = _engine.parse(
          slugBase,
          options: _engineSet,
        );
        final IncrementalParseResult slugInc = inc.parseIncremental(
          '# Centered Title\n\n$slugBase',
          previousDocument: slugDoc,
          options: _engineSet,
        );
        final AlignedBlockNode slugCenter =
            slugInc.document.blocks[1] as AlignedBlockNode;
        expect(slugCenter.alignment, TableAlignment.center);
        expect(rawAlignedIsCenterTag(slugCenter), isTrue);
        expect(
          (slugCenter.children.single as HeadingNode).slug,
          'centered-title-1',
        );
        expect(
          slugInc.document.toHtml(),
          contains('<center align="left" id="user-content-hero">\n'),
        );

        // Carry-over fallback -> _rawBlockMatches and _resolveCarriedBlock.
        final MarkdownDocument carryBase = _engine.parse(
          '<center align="center" id="hero">\n\n*between*\n\n</center>\n\nAfter.\n',
          options: _engineSet,
        );
        final IncrementalParseResult carrySame = inc.parseIncremental(
          '<center align="center" id="hero">\n\n*between*\n\n</center>\n\n[ref]: https://example.com\n\nAfter.\n',
          previousDocument: carryBase,
          options: _engineSet,
        );
        final AlignedBlockNode carriedSame =
            carrySame.document.blocks.first as AlignedBlockNode;
        expect(carriedSame.blockId, carryBase.blocks.first.blockId);
        expect(
          identical(
            carriedSame.contentIdentity,
            carryBase.blocks.first.contentIdentity,
          ),
          isTrue,
        );
        expect(rawAlignedIsCenterTag(carriedSame), isTrue);
        expect(
          carrySame.document.toHtml(),
          startsWith('<center align="center" id="user-content-hero">\n'),
        );

        final IncrementalParseResult carryDropped = inc.parseIncremental(
          '<center id="hero">\n\n*between*\n\n</center>\n\n[ref]: https://example.com\n\nAfter.\n',
          previousDocument: carryBase,
          options: _engineSet,
        );
        final AlignedBlockNode carriedDropped =
            carryDropped.document.blocks.first as AlignedBlockNode;
        expect(rawAlignedIsCenterTag(carriedDropped), isTrue);
        expect(
          carryDropped.document.toHtml(),
          startsWith('<center id="user-content-hero">\n'),
        );
      },
    );
  });

  group('figure', () {
    // `<figure>` under each configuration: one figure per input.
    const Map<String, String> inputs = <String, String>{
      'compact':
          '<figure><img src="i.png" alt="a"><figcaption>c</figcaption></figure>\n',
      'multi-line':
          '<figure>\n<img src="i.png" alt="a">\n<figcaption>c</figcaption>\n</figure>\n',
      'multi-block':
          '<figure>\n\n![a](i.png)\n\n<figcaption>c</figcaption>\n</figure>\n',
      'multi-block in a quote':
          '> <figure>\n>\n> ![a](i.png)\n>\n> <figcaption>c</figcaption>\n'
          '> </figure>\n',
      'multi-block in a list item':
          '- <figure>\n\n  ![a](i.png)\n\n  <figcaption>c</figcaption>\n'
          '  </figure>\n',
      'multi-block in a footnote':
          'Note[^1]\n\n[^1]: <figure>\n\n    ![a](i.png)\n\n'
          '    <figcaption>c</figcaption>\n    </figure>\n',
      'two children': '<figure><p>one</p><p>two</p></figure>\n',
      'two children, nested':
          '<blockquote><figure><p>one</p><p>two</p></figure></blockquote>\n',
      'aligned, root': '<figure align="center"><p>x</p></figure>\n',
      'aligned, in a div':
          '<div><figure align="center"><p>x</p></figure></div>\n',
      'aligned, in a quote':
          '<blockquote><figure align="center"><p>x</p></figure></blockquote>\n',
    };

    /// The dropped `figure` or `center` inputs and the blocks each resolves
    /// to under the GitHub tag set, ids and spans left out.
    final Map<String, String> dropped = <String, String>{
      inputs['aligned, root']!: 'P(x)',
      inputs['aligned, in a div']!: 'Aligned(none, null)[P(x)]',
      inputs['aligned, in a quote']!: 'Quote[P(x)]',
      _case('center-align'): 'P(Left)',
      '<blockquote><center align="left">Left</center></blockquote>':
          'Quote[P(Left)]',
    };

    MarkdownOptions withFigureBlocks(MarkdownOptions o, bool on) =>
        o.copyWith(figureBlocks: on);

    final Map<String, MarkdownOptions> githubSets = <String, MarkdownOptions>{
      for (final bool on in <bool>[true, false]) ...<String, MarkdownOptions>{
        'github() figureBlocks: $on': withFigureBlocks(_github, on),
        'githubComment() figureBlocks: $on': withFigureBlocks(
          const MarkdownOptions.githubComment(),
          on,
        ),
        'MarkdownOptions(resolveHtml: true) figureBlocks: $on':
            withFigureBlocks(const MarkdownOptions(resolveHtml: true), on),
      },
    };

    final Map<String, MarkdownOptions> engineSets = <String, MarkdownOptions>{
      'engine set': _engineSet,
      'engine set figureBlocks: false': withFigureBlocks(_engineSet, false),
    };

    /// Under resolveHtml with the four container options off, nothing but
    /// the tag set turns on the block parser's top-level finalize hook or
    /// widens streaming's boundary deferral.
    const MarkdownOptions engineNoContainers = MarkdownOptions(
      resolveHtml: true,
      htmlTagSet: MarkdownHtmlTagSet.engine,
      figureBlocks: false,
      detailsBlocks: false,
      alignedBlocks: false,
      definitionLists: false,
    );

    String shape(String source, MarkdownOptions options) => _resolved(
      source,
      options,
    ).replaceAll(RegExp(r'-[hb]\d+|, (zero|L\d+)'), '');

    // Mutations: drop the `resolveHtml` term from `keepsHtmlElement`; read
    // `figureBlocks` in `foldsFigureContainers` under resolveHtml.
    test('keepsHtmlElement and foldsFigureContainers truth tables', () {
      const List<String> dropTags = <String>['figure', 'figcaption', 'center'];
      for (final MarkdownHtmlTagSet set in MarkdownHtmlTagSet.values) {
        for (final String tag in <String>[...dropTags, 'div', 'details']) {
          expect(
            keepsHtmlElement(MarkdownOptions(htmlTagSet: set), tag),
            isTrue,
            reason: '$tag $set without resolveHtml',
          );
          expect(
            keepsHtmlElement(
              MarkdownOptions(resolveHtml: true, htmlTagSet: set),
              tag,
            ),
            set == MarkdownHtmlTagSet.engine || !dropTags.contains(tag),
            reason: '$tag $set',
          );
        }
      }
      for (final MarkdownOptions o in <MarkdownOptions>[
        _github,
        const MarkdownOptions.githubComment(),
      ]) {
        for (final String tag in dropTags) {
          expect(keepsHtmlElement(o, tag), isFalse, reason: '$tag $o');
          expect(
            keepsHtmlElement(
              o.copyWith(htmlTagSet: MarkdownHtmlTagSet.engine),
              tag,
            ),
            isTrue,
            reason: '$tag engine',
          );
        }
      }
      for (final bool resolveHtml in <bool>[false, true]) {
        for (final MarkdownHtmlTagSet set in MarkdownHtmlTagSet.values) {
          for (final bool figureBlocks in <bool>[false, true]) {
            expect(
              foldsFigureContainers(
                MarkdownOptions(
                  resolveHtml: resolveHtml,
                  htmlTagSet: set,
                  figureBlocks: figureBlocks,
                ),
              ),
              resolveHtml ? set == MarkdownHtmlTagSet.engine : figureBlocks,
              reason:
                  'resolveHtml: $resolveHtml $set figureBlocks: '
                  '$figureBlocks',
            );
          }
        }
      }
    });

    bool hasNonNoneAlignedBlock(List<MarkdownBlockNode> blocks) {
      for (final MarkdownBlockNode b in blocks) {
        if (b is AlignedBlockNode && b.alignment != TableAlignment.none) {
          return true;
        }
        if (b is HtmlBlockNode && hasNonNoneAlignedBlock(b.resolvedBlocks)) {
          return true;
        }
        if (b is AlignedBlockNode && hasNonNoneAlignedBlock(b.children)) {
          return true;
        }
        if (b is BlockQuoteNode && hasNonNoneAlignedBlock(b.children)) {
          return true;
        }
      }
      return false;
    }

    // Mutations: put `figure` back in `_githubAllowedHtmlTags`; have the
    // block parser's fold read `figureBlocks`; drop the `figure` clause from
    // the dropped-element arm of `_convertBlockChildren` (the nested
    // two-child figure becomes an `AlignedBlockNode`) or of
    // `_collectTopLevelEntries`.
    test('the GitHub tag set builds no figure, and the export writes none', () {
      for (final MapEntry<String, MarkdownOptions> o in githubSets.entries) {
        for (final MapEntry<String, String> input in inputs.entries) {
          final MarkdownDocument doc = _engine.parse(
            input.value,
            options: o.value,
          );
          final List<String> types = _deepShape(doc.blocks);
          final String html = doc.toHtml();
          final String reason = '${o.key}, ${input.key}: $types $html';
          expect(types, isNot(contains('FigureBlockNode')), reason: reason);
          if (input.key == 'aligned, in a div') {
            expect(hasNonNoneAlignedBlock(doc.blocks), isFalse, reason: reason);
          } else {
            expect(types, isNot(contains('AlignedBlockNode')), reason: reason);
          }
          expect(html, isNot(contains('<figure')), reason: reason);
          expect(html, isNot(contains('<figcaption')), reason: reason);
          expect(html, isNot(contains('align=')), reason: reason);
        }
      }
    });

    // Mutations: put the dropped-element arm back inside the alignment gate
    // of `_collectTopLevelEntries` (the root aligned figure and
    // `center-align` become `AlignedBlockNode`s) or of
    // `_convertBlockChildren` (the quoted ones do, the root ones stay
    // paragraphs).
    test('a dropped figure or center takes its align with it', () {
      for (final MapEntry<String, MarkdownOptions> o in githubSets.entries) {
        for (final MapEntry<String, String> input in dropped.entries) {
          final MarkdownDocument doc = _engine.parse(
            input.key,
            options: o.value,
          );
          final String reason = '${o.key}, ${input.key}';
          expect(shape(input.key, o.value), input.value, reason: reason);
          if (input.key == inputs['aligned, in a div']) {
            expect(hasNonNoneAlignedBlock(doc.blocks), isFalse, reason: reason);
          } else {
            expect(
              _deepShape(doc.blocks),
              isNot(contains('AlignedBlockNode')),
              reason: reason,
            );
          }
          final String html = doc.toHtml();
          expect(html, isNot(contains('<figure')), reason: reason);
          expect(html, isNot(contains('<center')), reason: reason);
          expect(html, isNot(contains('align=')), reason: reason);
        }
      }
    });

    // Mutation: have the block parser's fold, or its container pass at the
    // top level, in a quote, in a list item or in a footnote, read
    // `figureBlocks` under resolveHtml (a multi-block figure is no card with
    // `figureBlocks: false`).
    test(
      'the engine tag set builds every figure, and the export writes it',
      () {
        for (final MapEntry<String, MarkdownOptions> o
            in <String, MarkdownOptions>{
              ...engineSets,
              'no containers': engineNoContainers,
            }.entries) {
          for (final MapEntry<String, String> input in inputs.entries) {
            final MarkdownDocument doc = _engine.parse(
              input.value,
              options: o.value,
            );
            final List<String> types = _deepShape(doc.blocks);
            final String html = doc.toHtml();
            final String reason = '${o.key}, ${input.key}: $types $html';
            expect(
              types.where((String t) => t == 'FigureBlockNode'),
              hasLength(1),
              reason: reason,
            );
            expect(
              _allBlocks(
                doc.blocks,
                intoFigures: false,
              ).whereType<ParagraphNode>().where(
                (ParagraphNode p) => !p.toPlainText().startsWith('Note'),
              ),
              isEmpty,
              reason: '$reason: content outside the figure',
            );
            expect(
              RegExp('<figure[ >]').allMatches(html),
              hasLength(1),
              reason: reason,
            );
          }
        }
      },
    );

    // Mutation: drop the `resolveHtml` term from `keepsHtmlElement` (with
    // `resolveHtml` off the AST drops a figure the export keeps).
    test('the AST and the export agree on every figure', () {
      for (final MapEntry<String, MarkdownOptions> o
          in <String, MarkdownOptions>{
            ...githubSets,
            ...engineSets,
            'no containers': engineNoContainers,
            'MarkdownOptions()': const MarkdownOptions(),
            'gfm()': const MarkdownOptions.gfm(),
          }.entries) {
        for (final MapEntry<String, String> input in <String, String>{
          ...inputs,
          'paragraph closed by figure': '<p>a<figure>b</figure>',
        }.entries) {
          final MarkdownDocument doc = _engine.parse(
            input.value,
            options: o.value,
          );
          final int cards = _deepShape(
            doc.blocks,
          ).where((String t) => t == 'FigureBlockNode').length;
          final int tags = RegExp(
            '<figure[ >]',
          ).allMatches(doc.toHtml()).length;
          expect(cards, tags, reason: '${o.key}, ${input.key}');
        }
      }
    });

    // Mutation: have streaming's boundary deferral read `figureBlocks` (with
    // the four container options off, the stream settles the `<figure>`
    // line before the full parse folds it).
    test(
      'a multi-block figure streamed a line at a time equals the full parse',
      () {
        final String source = inputs['multi-block']!;
        for (final MapEntry<String, MarkdownOptions> o
            in <String, MarkdownOptions>{
              'github()': _github,
              ...engineSets,
              'no containers': engineNoContainers,
            }.entries) {
          final StreamingMarkdownController stream =
              StreamingMarkdownController(options: o.value);
          final List<String> lines = source.split('\n');
          for (int i = 0; i < lines.length; i++) {
            stream.append(i == lines.length - 1 ? lines[i] : '${lines[i]}\n');
          }
          final MarkdownDocument streamed = stream.finish();
          final MarkdownDocument full = _engine.parse(source, options: o.value);
          expect(
            _deepShape(streamed.blocks),
            _deepShape(full.blocks),
            reason: o.key,
          );
          expect(streamed.toHtml(), full.toHtml(), reason: o.key);
          expect(
            _deepShape(full.blocks).contains('FigureBlockNode'),
            o.value.htmlTagSet == MarkdownHtmlTagSet.engine,
            reason: o.key,
          );
        }
      },
    );

    // Mutations: have the block parser's figure-open detection or container
    // state read `figureBlocks` (with `figureBlocks: false` under the engine
    // tag set, the lines inside the figure are recorded as resumable
    // boundaries and an edit there reparses as if no figure were open);
    // leave `foldsFigureContainers` out of the top-level finalize hook's
    // flag (with the four container options off the hook never runs, so the
    // same happens).
    test('an edit inside a multi-block figure equals the full parse', () {
      const String before =
          'Intro.\n\n<figure>\n\n![a](i.png)\n\n'
          '<figcaption>c</figcaption>\n</figure>\n\nAfter.\n';
      final String after = before.replaceFirst('![a]', '![b]');
      const IncrementalMarkdownParser inc = IncrementalMarkdownParser();
      for (final MapEntry<String, MarkdownOptions> o
          in <String, MarkdownOptions>{
            'github()': _github,
            ...engineSets,
            'no containers': engineNoContainers,
          }.entries) {
        final MarkdownDocument previous = _engine.parse(
          before,
          options: o.value,
        );
        final MarkdownDocument edited = inc
            .parseIncremental(
              after,
              previousDocument: previous,
              options: o.value,
            )
            .document;
        final MarkdownDocument full = _engine.parse(after, options: o.value);
        expect(
          _deepShape(edited.blocks),
          _deepShape(full.blocks),
          reason: o.key,
        );
        expect(edited.toHtml(), full.toHtml(), reason: o.key);
        expect(
          _deepShape(full.blocks).contains('FigureBlockNode'),
          o.value.htmlTagSet == MarkdownHtmlTagSet.engine,
          reason: o.key,
        );
      }
    });

    // Mutations: remove `figure`, `center`, `figcaption`, `summary` or any
    // other name of the HTML5 list from the HTML tree builder's opening-tag
    // close rules (the AST keeps `b` in the paragraph); skip a dropped tag
    // before its paragraph closure, or have the export's dropped-tag closure
    // read the GitHub allowlist's paragraph closers, which hold no `center`
    // or `section` (the export keeps `b` in the paragraph the AST closes);
    // remove `summary` from those closers (the same, for a kept tag). Remove
    // `figure` from `sanitizeRawHtml`'s allowlist.
    test('every HTML5 paragraph closer closes a paragraph in the AST and the '
        'export alike, and figure passes sanitizeRawHtml', () {
      // The start tags HTML5's in-body rules close an open `<p>` for, each
      // read with block content.
      const List<String> closers = <String>[
        'address', 'article', 'aside', 'blockquote', 'center', 'details',
        'dialog', 'dir', 'div', 'dl', 'fieldset', 'figcaption', 'figure',
        'footer', 'h1', 'h6', 'header', 'hgroup', 'listing', 'main',
        'menu', 'nav', 'ol', 'p', 'pre', 'search', 'section', 'summary',
        'ul', //
      ];
      for (final MapEntry<String, MarkdownOptions> o
          in <String, MarkdownOptions>{
            'github()': _github,
            'engine set': _engineSet,
          }.entries) {
        for (final String tag in closers) {
          final String source = '<p>a<$tag>b</$tag>';
          final String reason = '${o.key}, $tag';
          final List<MarkdownBlockNode> resolved = _htmlBlock(
            source,
            o.value,
          ).resolvedBlocks;
          expect(resolved.first, isA<ParagraphNode>(), reason: reason);
          expect(
            (resolved.first as ParagraphNode).toPlainText(),
            'a',
            reason: reason,
          );
          final String html = _engine.parse(source, options: o.value).toHtml();
          expect(html, startsWith('<p>a</p>'), reason: reason);
          if (!keepsHtmlElement(o.value, tag)) {
            expect(html, '<p>a</p>b\n', reason: reason);
            expect(shape(source, o.value), 'P(a), P(b)', reason: reason);
          }
        }
      }
      expect(
        sanitizeRawHtml(
          '<figure><img src="i.png"><figcaption>c</figcaption></figure>',
          const MarkdownUrlPolicy(),
        ),
        allOf(contains('<figure>'), contains('<figcaption>')),
      );
    });
  });

  group('one owner across paths', () {
    MarkdownOptions on(MarkdownHtmlTagSet set) =>
        MarkdownOptions(resolveHtml: true, htmlTagSet: set);

    String open(String tag) => tag == 'abbr' ? '<abbr title="t">' : '<$tag>';

    List<String> blockShape(String source, MarkdownOptions options) {
      final HtmlBlockNode node = _htmlBlock(source, options);
      List<MarkdownBlockNode> resolved = node.resolvedBlocks;
      if (options.resolveHtml &&
          resolved.length == 1 &&
          resolved.single is AlignedBlockNode &&
          (resolved.single as AlignedBlockNode).alignment ==
              TableAlignment.none) {
        resolved = (resolved.single as AlignedBlockNode).children;
      }
      return resolved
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

    // Mutation: put `u` in GitHub's tag allowlist (the GitHub set keeps it
    // on every path).
    test('every engine tag is kept on every path, and only there', () {
      final Set<String> union = <String>{
        ...engineHtmlPhrasingTags,
        ...engineHtmlBlockTags,
      };
      for (final String tag in union) {
        final bool phrasing = engineHtmlPhrasingTags.contains(tag);
        final String block = switch (tag) {
          'caption' => '<div>$_t</div>',
          'figcaption' => '<div><figure>${open(tag)}kept</$tag></figure></div>',
          _ => '<div>${open(tag)}kept</$tag></div>',
        };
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
              engine ? 'Table(a){P(Cap)}' : 'Text(Cap)',
              reason: '$tag $set',
            );
          } else {
            final List<String> off = blockShape(block, const MarkdownOptions());
            expect(
              shape.join() == off.join(),
              engine,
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
      expect(block.resolvedBlocks.single, isA<TableNode>());
      expect((block.resolvedBlocks.single as TableNode).captions, hasLength(1));
    });
  });

  group('default-path caption shape', () {
    const Map<String, MarkdownOptions> presets = <String, MarkdownOptions>{
      'MarkdownOptions()': MarkdownOptions(),
      'commonMark': MarkdownOptions.commonMark(),
      'gfm': MarkdownOptions.gfm(),
      'extended': MarkdownOptions.extended(),
    };

    // Mutations: drop TableNode.captions when resolveHtml is false, or return
    // null for rowless captioned tables.
    for (final MapEntry<String, MarkdownOptions> preset in presets.entries) {
      test('${preset.key}: nested, row-less and top-level captions', () {
        final MarkdownOptions options = preset.value;
        const String inner = 'Table(a){P(Cap, L1)-b0}-b1';
        expect(
          _resolved('<section>$_t</section>', options),
          'Table(a){P(Cap, L1)-b0}-h0',
        );
        expect(
          _resolved('<blockquote>$_t</blockquote>', options),
          'Quote-h0[$inner]',
        );
        expect(
          _resolved('<blockquote>$_r</blockquote>', options),
          'Quote-h0[Table(){P(Cap, L1)-b0}-b1]',
        );
        final HtmlBlockNode top = _htmlBlock('<div>$_t</div>', options);
        expect(
          _resolved('<div>$_t</div>', options),
          'Table(a){P(Cap, L1)-b0}-h0',
        );
        final TableNode topTable = top.resolvedBlocks.single as TableNode;
        expect(topTable.captions, hasLength(1));
        expect(
          _inlineText(
            (topTable.captions.single.single as ParagraphNode).children,
          ),
          'Cap',
        );
        expect(
          _resolved('<div>$_r</div>', options),
          'Table(){P(Cap, L1)-b0}-h0',
        );
      });
    }
  });

  group('a top-level image is its own paragraph', () {
    const Map<String, MarkdownOptions> presets = <String, MarkdownOptions>{
      'github': MarkdownOptions.github(),
      'githubComment': MarkdownOptions.githubComment(),
    };
    const String img = '<img src="a.png">';

    // Each figure capture as GitHub's file view draws it: the caption is
    // bare text and each image a paragraph of its own, in source order.
    const Map<String, ({String source, List<String> shape})> figures =
        <String, ({String source, List<String> shape})>{
          'figure-between': (
            source:
                '<figure>\n<img src="a.png" alt="A">\n'
                '<figcaption>Caption between</figcaption>\n'
                '<img src="b.png" alt="B">\n</figure>\n\nAfter.\n',
            shape: <String>[
              'P($img)',
              'P(Caption between)',
              'P(<img src="b.png">)',
              'P(After.)',
            ],
          ),
          'figure-first': (
            source:
                '<figure>\n<figcaption>Caption first</figcaption>\n'
                '<img src="a.png" alt="A">\n</figure>\n\nAfter.\n',
            shape: <String>['P(Caption first)', 'P($img)', 'P(After.)'],
          ),
          'figure-last': (
            source:
                '<figure>\n<img src="a.png" alt="A">\n'
                '<figcaption>Caption last</figcaption>\n</figure>\n\n'
                'After.\n',
            shape: <String>['P($img)', 'P(Caption last)', 'P(After.)'],
          ),
          'figure-markdown': (
            source:
                '<figure>\n\n![x](a.png)\n\n'
                '<figcaption>Markdown figure caption</figcaption>\n'
                '</figure>\n\nAfter.\n',
            shape: <String>[
              'P($img)',
              'P(Markdown figure caption)',
              'P(After.)',
            ],
          ),
          'figure-none': (
            source:
                '<figure>\n<img src="a.png" alt="A">\n</figure>\n\n'
                'After.\n',
            shape: <String>['P($img)', 'P(After.)'],
          ),
        };

    for (final MapEntry<String, MarkdownOptions> preset in presets.entries) {
      final MarkdownOptions options = preset.value;

      test('${preset.key}: a root image is one paragraph', () {
        final List<MarkdownBlockNode> blocks = resolvedBlocksOf(
          '$img\n',
          options,
        );
        expect(blocks.map(blockShape), <String>['P($img)']);
        expect(
          (blocks.single as ParagraphNode).children.single,
          isA<ImageNode>(),
        );
      });

      // Mutation: wrap before tag filtering (the image is in the `center`
      // until the filter unwraps it, so text and image stay one run).
      test('${preset.key}: an image a dropped center leaves at the top', () {
        expect(
          resolvedShapeOf('<center>text $img more</center>\n', options),
          <String>['P(text)', 'P($img)', 'P(more)'],
        );
      });

      test('${preset.key}: two root images are two paragraphs', () {
        expect(resolvedShapeOf('$img\n<img src="b.png">\n', options), <String>[
          'P($img)',
          'P(<img src="b.png">)',
        ]);
      });

      // Mutations: wrap images inside a kept container, or inside an `a` at
      // the top of the block (the text around each image becomes
      // paragraphs of its own).
      test('${preset.key}: an image in a container or a link is not '
          'wrapped', () {
        expect(
          resolvedShapeOf('<div>text $img more</div>\n', options),
          <String>['Div[P(text $img more)]'],
        );
        expect(resolvedShapeOf('<div>$img</div>\n', options), <String>[
          'Div[P($img)]',
        ]);
        // A line that starts with an `a` holding the image is a Markdown
        // paragraph; the `a` alone on its first line starts an HTML block
        // whose root is the `a`.
        expect(
          resolvedShapeOf(
            '<a href="https://example.com/u">\n$img\n</a>\n',
            options,
          ),
          <String>['P(<a href="https://example.com/u">$img</a>)'],
        );
        expect(
          resolvedShapeOf(
            '<a href="https://example.com/u">\nx $img y\n</a>\n',
            options,
          ),
          <String>['P(<a href="https://example.com/u">x $img y</a>)'],
        );
        expect(
          resolvedShapeOf(
            '<div><a href="https://example.com/u">x $img y</a></div>\n',
            options,
          ),
          <String>['Div[P(<a href="https://example.com/u">x $img y</a>)]'],
        );
      });

      figures.forEach((
        String name,
        ({String source, List<String> shape}) figure,
      ) {
        test('${preset.key}: $name draws its caption and image paragraphs', () {
          expect(documentShapeOf(figure.source, options), figure.shape);
        });
      });
    }
  });

  group('figure under GitHub vs engine tag sets', () {
    final GithubCorpusManifest manifest = loadGithubCorpusManifest(
      '${_repoRoot()}/corpus/github/manifest.json',
    );
    const String a = '<img src="a.png">';
    const String b = '<img src="b.png">';
    const String after = 'p(After.)';

    // Each figure and root-image capture as GitHub's file view draws it, in
    // source order: `p` is a paragraph GitHub writes as `<p>`, `run` is
    // bare text between block siblings. An image inside a kept element
    // stays in that element's run.
    const Map<String, List<String>> drawn = <String, List<String>>{
      'figure-last': <String>['p($a)', 'run(Caption last)', after],
      'figure-first': <String>['run(Caption first)', 'p($a)', after],
      'figure-between': <String>[
        'p($a)',
        'run(Caption between)',
        'p($b)',
        after,
      ],
      'figure-none': <String>['p($a)', after],
      'figure-markdown': <String>[
        'p($a)',
        'run(Markdown figure caption)',
        after,
      ],
      'img-root': <String>['p($a)', after],
      'center-img': <String>['p($a)', after],
      'reach-beside-text-root': <String>['p($a text after the image)', after],
      'reach-beside-text': <String>['Div[run(text $a more)]', after],
      'reach-blockquote': <String>['Quote[run($a)]', after],
      'reach-center-b': <String>['run(<b>bold</b>)', after],
      'reach-center-beside-text': <String>[
        'run(text)',
        'p($a)',
        'run(more)',
        after,
      ],
      'reach-center-linked': <String>[
        'run(<a href="https://example.com">$a</a>)',
        after,
      ],
      'reach-center-picture': <String>['run($a)', after],
      'reach-center-text': <String>['run(just text)', after],
      'reach-center-two-imgs': <String>['p($a)', 'p($b)', after],
      'reach-dd': <String>['Dl[T: run($a)]', after],
      'reach-details': <String>['Details(S)[run($a)]', after],
      'reach-div': <String>['Div[run($a)]', after],
      'reach-figure-text-img': <String>[
        'run(text)',
        'p($a)',
        'run(more)',
        after,
      ],
      'reach-float-alone-tight': <String>[
        'p($a)',
        'run(A line in the same HTML block.)',
        'p(A paragraph that follows.)',
      ],
      'reach-float-alone': <String>[
        'p($a)',
        'p(A paragraph that follows the floated image.)',
      ],
      'reach-li': <String>['List[run($a)]', after],
      'reach-linked-root': <String>[
        'p(<a href="https://example.com">$a</a>)',
        after,
      ],
      'reach-root-img-then-b': <String>[
        'p($a)',
        'run(<b>bold</b> tail)',
        after,
      ],
      'reach-root-two-imgs': <String>['p($a)', 'p($b)', after],
      'reach-td': <String>['Table[$a]', after],
    };

    String baseOf(GithubCorpusFixture f) => f.id
        .substring('html-tag-set-'.length)
        .replaceFirst(RegExp(r'-comment$'), '');

    final List<GithubCorpusFixture> fixtures = manifest.fixtures
        .where(
          (GithubCorpusFixture f) => RegExp(
            r'^html-tag-set-(figure|img-root|center-img|reach)',
          ).hasMatch(f.id),
        )
        .toList();

    test('every figure and reach capture is drawn here, in both modes', () {
      expect(
        fixtures.map(baseOf).toSet(),
        drawn.keys.toSet(),
        reason: 'a new capture needs its drawing in this table',
      );
      for (final String base in drawn.keys) {
        expect(
          fixtures
              .where((GithubCorpusFixture f) => baseOf(f) == base)
              .map((GithubCorpusFixture f) => f.mode)
              .toSet(),
          <String>{'file', 'gfm'},
          reason: base,
        );
      }
    });

    // Mutations: add `figure` and `figcaption` back to GitHub's tag
    // allowlist (a figure card is built and the export writes `<figure>`);
    // skip the root-image paragraph in `resolveHtmlTree` (the image and the
    // caption join one run, and the export loses the image's `<p>`).
    for (final GithubCorpusFixture f in fixtures) {
      test('${f.id} draws as GitHub does', () {
        final MarkdownOptions options = f.mode == 'gfm'
            ? const MarkdownOptions.githubComment()
            : const MarkdownOptions.github();
        final MarkdownDocument doc = _engine.parse(
          File('${_repoRoot()}/${f.inputPath}').readAsStringSync(),
          options: options,
        );
        expect(_deepShape(doc.blocks), isNot(contains('FigureBlockNode')));
        expect(_drawnShape(doc.blocks), drawn[baseOf(f)]);
        final String expected =
            f.expectedEngineHtml ??
            File('${_repoRoot()}/${f.expectedPath}').readAsStringSync();
        expect(
          normalizeGithubHtmlForComparison(doc.toHtml(), mode: f.mode),
          normalizeGithubHtmlForComparison(expected, mode: f.mode),
        );
      });
    }

    // Each figure capture under the engine tag set: one card holding its
    // images, with the caption at its place among them.
    const Map<String, ({List<String> children, int at, String caption})> cards =
        <String, ({List<String> children, int at, String caption})>{
          'figure-last': (
            children: <String>['run($a)'],
            at: 1,
            caption: 'Caption last',
          ),
          'figure-first': (
            children: <String>['run($a)'],
            at: 0,
            caption: 'Caption first',
          ),
          'figure-between': (
            children: <String>['run($a)', 'run($b)'],
            at: 1,
            caption: 'Caption between',
          ),
          'figure-none': (children: <String>['run($a)'], at: 1, caption: ''),
          'figure-markdown': (
            children: <String>['p($a)'],
            at: 1,
            caption: 'Markdown figure caption',
          ),
          'reach-figure-text-img': (
            children: <String>['run(text $a more)'],
            at: 1,
            caption: '',
          ),
        };

    // Mutation: have the converter's `figure` arm read `figureBlocks`
    // instead of `keepsHtmlElement` (with `figureBlocks: false` the engine
    // set unwraps the figure, so no card is built).
    for (final MapEntry<String, MarkdownOptions> o in <String, MarkdownOptions>{
      'engine set': _engineSet,
      'engine set figureBlocks: false': _engineSet.copyWith(
        figureBlocks: false,
      ),
    }.entries) {
      test('${o.key}: each figure capture is a card with its caption in '
          'place', () {
        for (final MapEntry<
              String,
              ({List<String> children, int at, String caption})
            >
            card
            in cards.entries) {
          final MarkdownDocument doc = _engine.parse(
            File(
              '${_repoRoot()}/corpus/github/inputs/'
              'html-tag-set-${card.key}.md',
            ).readAsStringSync(),
            options: o.value,
          );
          final List<FigureBlockNode> figures = _allBlocks(
            doc.blocks,
          ).whereType<FigureBlockNode>().toList();
          expect(figures, hasLength(1), reason: card.key);
          final FigureBlockNode figure = figures.single;
          expect(
            _drawnShape(figure.children),
            card.value.children,
            reason: card.key,
          );
          expect(figure.captionPosition, card.value.at, reason: card.key);
          expect(_captionText(figure), card.value.caption, reason: card.key);
          expect(figure.hasCaption, card.value.caption.isNotEmpty);
        }
      });
    }

    // The five figures of the showcase's section 10, between the centre tag
    // line before them and the sentence after them.
    List<String> showcaseFigures(MarkdownOptions options) {
      final List<String> shape = _drawnShape(
        _engine.parse(readRepoFile(showcaseMainPath), options: options).blocks,
      );
      final int start = shape.indexWhere(
        (String s) => s.contains('Centre tag text.'),
      );
      final int end = shape.indexWhere(
        (String s) => s.startsWith('p(Each caption sits where it is written.'),
      );
      expect(start, isNonNegative, reason: 'the centre tag line');
      expect(end, greaterThan(start), reason: 'the sentence after the figures');
      return shape.sublist(start + 1, end);
    }

    const String blue = '<img src="showcase/blue.png">';
    const String gradient = '<img src="showcase/gradient.png">';

    // Mutations: as for the captures above.
    test('the showcase under github() draws its figures as GitHub does', () {
      final MarkdownDocument doc = _engine.parse(
        readRepoFile(showcaseMainPath),
        options: _github,
      );
      expect(_deepShape(doc.blocks), isNot(contains('FigureBlockNode')));
      expect(showcaseFigures(_github), <String>[
        'p($blue)',
        'run(A caption written last.)',
        'run(A caption written <b>first</b>, with a '
            '<a href="https://example.org">link</a>)',
        'p($gradient)',
        'p($blue)',
        'run(A caption written between two images.)',
        'p($gradient)',
        'p($blue)',
        'p($gradient)',
        'run(A caption after Markdown content.)',
      ]);
      expect(
        _drawnShape(doc.blocks),
        contains(
          "p(Each caption sits where it is written. Under GitHub's tag set "
          'a figure is not a card: its image and its caption are paragraphs '
          'in source order.)',
        ),
        reason: 'the sentence after the figures says how GitHub draws them',
      );
    });

    test('the showcase under its own options draws five figure cards', () {
      // An image written inside a figure's HTML is inline content of the
      // figure, drawn in an anonymous paragraph; one written as Markdown
      // between the figure's lines is its own paragraph.
      expect(showcaseFigures(showcaseOptions), <String>[
        'Figure@1(A caption written last.)[run($blue)]',
        'Figure@0(A caption written first, with a link)[run($gradient)]',
        'Figure@1(A caption written between two images.)'
            '[run($blue), run($gradient)]',
        'Figure@1()[run($blue)]',
        'Figure@1(A caption after Markdown content.)[p($gradient)]',
      ]);
    });
  });
}

/// [blocks] in source order, each HTML block replaced by the blocks it
/// resolves to, as [_drawn] writes each.
List<String> _drawnShape(List<MarkdownBlockNode> blocks) => <String>[
  for (final MarkdownBlockNode block in blocks)
    if (block is HtmlBlockNode)
      ..._drawnShape(block.resolvedBlocks)
    else
      _drawn(block),
];

/// [block] as a browser draws it: `p(...)` for a paragraph written as `<p>`,
/// `run(...)` for an anonymous paragraph (bare text between block
/// siblings), `Figure@<captionPosition>(<caption>)[...]` for a figure card,
/// and each container with its children written the same way. Inline
/// content is written as [inlineMarkup] writes it.
String _drawn(MarkdownBlockNode block) {
  String inner(List<MarkdownBlockNode> children) =>
      _drawnShape(children).join(', ');
  return switch (block) {
    ParagraphNode(:final List<MarkdownInlineNode> children) =>
      '${isAnonymousParagraph(block) ? 'run' : 'p'}(${inlineMarkup(children)})',
    AlignedBlockNode(:final List<MarkdownBlockNode> children) =>
      'Div[${inner(children)}]',
    BlockQuoteNode(:final List<MarkdownBlockNode> children) =>
      'Quote[${inner(children)}]',
    DetailsBlockNode(:final List<MarkdownBlockNode> children) =>
      'Details(${_inlineText(block.summaryInlines)})[${inner(children)}]',
    ListNode(:final List<ListItemNode> items) =>
      'List[${items.map((ListItemNode i) => inner(i.children)).join('; ')}]',
    DefinitionListNode(:final List<DefinitionGroup> groups) =>
      'Dl[${groups.map((DefinitionGroup g) => '${inlineMarkup(g.term)}: ${g.definitions.map(inner).join('; ')}').join('; ')}]',
    FigureBlockNode(:final List<MarkdownBlockNode> children) =>
      'Figure@${block.captionPosition}'
          '(${_captionText(block)})[${inner(children)}]',
    _ => blockShape(block),
  };
}

/// [figure]'s caption as plain text, empty when it has none.
String _captionText(FigureBlockNode figure) => figure.captionInlines.isNotEmpty
    ? _inlineText(figure.captionInlines)
    : figure.caption ?? '';
