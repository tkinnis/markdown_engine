// GitHub's list nesting (`MarkdownOptions.listNesting`): a list inside ten
// lists of its own kind does not nest any deeper.
//
// Each test names the mutation that fails it.
import 'dart:io';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart';
import 'package:markdown_engine/src/block_direction.dart' show HtmlDirection;
import 'package:markdown_engine/src/block_parser.dart'
    show ReusableNormalizedBlockParser, TrailingListMeta;
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        HtmlElement,
        HtmlNamespace,
        HtmlNode,
        HtmlTree,
        ResolvedHtmlFragment,
        resolveHtmlTree,
        serializeResolvedHtml;
import 'package:markdown_engine/src/list_nesting.dart';
import 'package:test/test.dart';

import '../../../tool/src/benchmark_workloads.dart'
    show buildK56DocumentFixture;
import '../../../tool/src/github_corpus.dart';
import '../../../tool/src/github_html_normalizer.dart';
import 'support/repo_root.dart';
import 'support/streamed_table_oracle.dart'
    show finishedDocumentDifference, sameContent;

const MarkdownEngine _engine = MarkdownEngine();
const MarkdownOptions _github = MarkdownOptions.github();
final MarkdownOptions _githubAsWritten = _github.copyWith(
  listNesting: MarkdownListNesting.asWritten,
);

final Map<String, GithubCorpusFixture> _fixtures =
    <String, GithubCorpusFixture>{
      for (final GithubCorpusFixture f in loadGithubCorpusManifest(
        repoPath('corpus/github/manifest.json'),
      ).fixtures)
        f.id: f,
    };

String _read(String relative) => File(repoPath(relative)).readAsStringSync();

String _input(String id) => _read(_fixtures[id]!.inputPath);

/// A bullet list nested [levels] deep, `L1` to `L<levels>`, two spaces per
/// level.
String _bulletLevels(int levels, {String Function(int level)? marker}) {
  final StringBuffer out = StringBuffer();
  for (int i = 1; i <= levels; i++) {
    out.writeln('${'  ' * (i - 1)}- ${marker?.call(i) ?? ''}L$i');
  }
  return out.toString();
}

/// The blocks directly inside [b]: a list's items, a container's children,
/// a footnote section's definitions, an HTML block's resolved blocks.
List<MarkdownBlockNode> _childrenOf(MarkdownBlockNode b) => switch (b) {
  ListNode() => b.items,
  HtmlBlockNode() => b.resolvedBlocks,
  ListItemNode() => b.children,
  BlockQuoteNode() => b.children,
  AlertNode() => b.children,
  DetailsBlockNode() => b.children,
  AlignedBlockNode() => b.children,
  FigureBlockNode() => b.children,
  FootnoteSectionNode() => b.definitions,
  FootnoteDefinitionNode() => b.children,
  _ => const <MarkdownBlockNode>[],
};

/// The list items of [blocks] and every block below them, in document order.
Iterable<ListItemNode> _items(List<MarkdownBlockNode> blocks) sync* {
  for (final MarkdownBlockNode b in blocks) {
    if (b is ListItemNode) {
      yield b;
    }
    yield* _items(_childrenOf(b));
  }
}

/// The plain text of [item]'s first block.
String _nameOf(ListItemNode item) =>
    item.children.isEmpty ? '' : item.children.first.toPlainText();

ListItemNode _itemNamed(List<MarkdownBlockNode> blocks, String text) =>
    _items(blocks).firstWhere((ListItemNode i) => _nameOf(i) == text);

/// The list holding the item named [text], found from [blocks].
ListNode _listHolding(List<MarkdownBlockNode> blocks, String text) {
  ListNode? found;
  void walk(List<MarkdownBlockNode> bs) {
    for (final MarkdownBlockNode b in bs) {
      if (b is ListNode &&
          b.items.any((ListItemNode i) => _nameOf(i) == text)) {
        found = b;
      }
      walk(_childrenOf(b));
    }
  }

  walk(blocks);
  return found!;
}

/// The names of the items of the list holding the item named [text].
List<String> _siblingsOf(List<MarkdownBlockNode> blocks, String text) =>
    _listHolding(blocks, text).items.map(_nameOf).toList();

/// The HTML blocks of [blocks] and every block below them, in document
/// order.
Iterable<HtmlBlockNode> _htmlBlocks(List<MarkdownBlockNode> blocks) sync* {
  for (final MarkdownBlockNode b in blocks) {
    if (b is HtmlBlockNode) {
      yield b;
    }
    yield* _htmlBlocks(_childrenOf(b));
  }
}

/// The depth of the deepest list in [blocks]: one for a list that holds no
/// list.
int _listDepth(List<MarkdownBlockNode> blocks) {
  int deepest = 0;
  for (final MarkdownBlockNode b in blocks) {
    final int below = _listDepth(_childrenOf(b));
    final int here = b is ListNode ? below + 1 : below;
    if (here > deepest) {
      deepest = here;
    }
  }
  return deepest;
}

/// Every block of [doc] with its kind and span, one line each, indented by
/// depth: the structure two parses must share, block ids aside.
String _shape(MarkdownDocument doc) {
  final StringBuffer out = StringBuffer();
  void walk(List<MarkdownBlockNode> blocks, String indent) {
    for (final MarkdownBlockNode b in blocks) {
      final SourceSpan s = b.span;
      out.writeln(
        '$indent${b.runtimeType} ${s.startOffset}-${s.endOffset} '
        '${s.startLine}-${s.endLine}',
      );
      switch (b) {
        case ListNode():
          walk(b.items, '$indent  ');
        case ListItemNode():
          walk(b.children, '$indent  ');
        case BlockQuoteNode():
          walk(b.children, '$indent  ');
        case FootnoteSectionNode():
          walk(b.definitions, '$indent  ');
        case FootnoteDefinitionNode():
          walk(b.children, '$indent  ');
        default:
          break;
      }
    }
  }

  walk(doc.blocks, '');
  return out.toString();
}

void main() {
  group('listNesting option', () {
    // Mutations: omit `listNesting` from `==`, `copyWith`, `hashCode` or
    // `toString`; default a non-GitHub preset to `github`; leave it
    // `asWritten` in `.github()` or `.githubComment()`.
    test(
      'defaults per preset and participates in copyWith, equality, hashCode, and toString',
      () {
        for (final MarkdownOptions preset in const <MarkdownOptions>[
          MarkdownOptions(),
          MarkdownOptions.commonMark(),
          MarkdownOptions.gfm(),
          MarkdownOptions.extended(),
        ]) {
          expect(preset.listNesting, MarkdownListNesting.asWritten);
        }
        expect(
          const MarkdownOptions.github().listNesting,
          MarkdownListNesting.github,
        );
        expect(
          const MarkdownOptions.githubComment().listNesting,
          MarkdownListNesting.github,
        );
        expect(
          const MarkdownOptions.gfm(
            listNesting: MarkdownListNesting.github,
          ).listNesting,
          MarkdownListNesting.github,
        );

        for (final MarkdownOptions preset in const <MarkdownOptions>[
          MarkdownOptions(),
          MarkdownOptions.commonMark(),
          MarkdownOptions.gfm(),
          MarkdownOptions.extended(),
          MarkdownOptions.github(),
          MarkdownOptions.githubComment(),
        ]) {
          final MarkdownListNesting other =
              preset.listNesting == MarkdownListNesting.github
              ? MarkdownListNesting.asWritten
              : MarkdownListNesting.github;
          final MarkdownOptions flipped = preset.copyWith(listNesting: other);
          expect(flipped.listNesting, other);
          expect(flipped, isNot(equals(preset)));
          expect(flipped.hashCode, isNot(equals(preset.hashCode)));
          expect(flipped.copyWith(listNesting: preset.listNesting), preset);
        }
        expect(
          const MarkdownOptions().toString(),
          contains('listNesting: MarkdownListNesting.asWritten'),
        );
        expect(
          const MarkdownOptions.github().toString(),
          contains('listNesting: MarkdownListNesting.github'),
        );
      },
    );

    // Mutations: limit 9 or 11; count both kinds together; start a footnote
    // at `none`; splice when the parent is not an item.
    test('the ancestry counts each kind up to ten', () {
      ListAncestry a = ListAncestry.none;
      for (int i = 0; i < 9; i++) {
        a = a.enter(ordered: false);
      }
      expect(a, const ListAncestry(9, 0));
      expect(a.overDeep(ordered: false), isFalse);
      a = a.enter(ordered: false);
      expect(a.overDeep(ordered: false), isTrue);
      expect(a.overDeep(ordered: true), isFalse);
      expect(ListAncestry.footnote, const ListAncestry(0, 1));
      expect(
        placementOf(parentIsItem: true),
        ListPlacement.spliceIntoParentList,
      );
      expect(placementOf(parentIsItem: false), ListPlacement.keepAsHost);
    });
  });

  group('corpus fixtures', () {
    // The corpus gate compares the same fixtures; these cases name the
    // input a mutation of the rule fails.
    //
    // Mutations: count both kinds together (mixed-kinds-22 red); limit 9 or
    // 11 (ten-per-kind red); reset the count in quotes (through-quote red);
    // start a footnote definition at `none` (footnote-ordered red); pass
    // `ListAncestry.none` to the export's scanner (html-in-markdown red: the
    // nine Markdown lists around its HTML lists go uncounted); let the end
    // tag a spliced list owes close the written host list (html-tail red:
    // `tail of H10` and `H10b` leave the tenth list).
    for (final String name in const <String>[
      'list-nesting-ten-per-kind',
      'list-nesting-mixed-kinds-22',
      'list-nesting-through-quote',
      'list-nesting-footnote-ordered',
      'list-nesting-html-lists',
      'list-nesting-html-in-markdown',
      'list-nesting-html-tail',
      'list-nesting-loose-into-tight',
    ]) {
      for (final String id in <String>[name, '$name-comment']) {
        test('$id draws as GitHub draws it', () {
          final GithubCorpusFixture fixture = _fixtures[id]!;
          final MarkdownOptions options = fixture.mode == 'gfm'
              ? const MarkdownOptions.githubComment()
              : _github;
          String comparable(String html) =>
              normalizeGithubHtmlForComparison(html, mode: fixture.mode);
          expect(
            comparable(_engine.renderToHtml(_input(id), options: options)),
            comparable(_read(fixture.expectedPath)),
          );
        });
      }
    }

    // Mutations: skip `resolvedBlocks` in the pass (red: the HTML items stay
    // nested); drop the trigger an HTML block sets (red: html-in-markdown
    // holds no over-deep Markdown list, so its block is never walked).
    test('raw HTML lists flatten in the parsed tree', () {
      const Map<String, List<String>> tenthLists = <String, List<String>>{
        'list-nesting-html-lists': <String>['H10', 'H11', 'H12', 'H13', 'H14'],
        'list-nesting-html-in-markdown': <String>['H1', 'H2', 'H3'],
        'list-nesting-html-tail': <String>['H10', 'H11a', 'H11b', 'H10b'],
      };
      for (final MapEntry<String, List<String>> row in tenthLists.entries) {
        for (final MarkdownOptions options in const <MarkdownOptions>[
          MarkdownOptions.github(),
          MarkdownOptions.githubComment(),
        ]) {
          final MarkdownDocument doc = _engine.parse(
            _input(row.key),
            options: options,
          );
          expect(
            _siblingsOf(doc.blocks, row.value.first),
            row.value,
            reason: row.key,
          );
          expect(_listDepth(doc.blocks), 10, reason: row.key);
        }
      }
      final MarkdownDocument tail = _engine.parse(
        _input('list-nesting-html-tail'),
        options: _github,
      );
      final ListItemNode h11b = _itemNamed(tail.blocks, 'H11b');
      expect(h11b.children.last.toPlainText(), 'tail of H10');
      expect(_itemNamed(tail.blocks, 'H10').children, hasLength(1));
    });

    // Mutation: pass `block.tight` instead of `block.isItemTight(i)` in
    // `HtmlRenderer`, or drop per-item tightness in `_nestItem` (red: hoisted
    // `K1` and `K2` lose their loose flag and render without `<p>`).
    test(
      'hoisting a loose list into a tight tenth list preserves item tightness',
      () {
        final MarkdownDocument doc = _engine.parse(
          _input('list-nesting-loose-into-tight'),
          options: _github,
        );
        for (int level = 1; level <= 10; level++) {
          final ListNode holder = _listHolding(doc.blocks, 'L$level');
          final int idx = holder.items.indexWhere(
            (ListItemNode item) => _nameOf(item) == 'L$level',
          );
          expect(holder.isItemTight(idx), isTrue, reason: 'L$level');
        }
        final ListNode tenth = _listHolding(doc.blocks, 'L10');
        expect(tenth.tight, isTrue);
        expect(tenth.items.map(_nameOf).toList(), <String>['L10', 'K1', 'K2']);
        expect(tenth.items[0].tight, isNull);
        expect(tenth.isItemTight(0), isTrue);
        for (int idx = 1; idx <= 2; idx++) {
          expect(tenth.items[idx].tight, isFalse);
          expect(tenth.isItemTight(idx), isFalse);
        }
      },
    );

    // Mutation: omit `tight` when `_nestItem` appends loose parent tail blocks
    // into a hoisted tight item (red: `L11` stays `tight: true` and drops `<p>`
    // around `L11` and `Tail of L10.`).
    test(
      'hoisted tight item absorbing loose parent tail becomes loose while un-grown tight item stays tight',
      () {
        final MarkdownDocument tailDoc = _engine.parse(
          _input('list-nesting-parent-tail'),
          options: _github,
        );
        final ListNode tailTenth = _listHolding(tailDoc.blocks, 'L10');
        expect(tailTenth.tight, isFalse);
        expect(tailTenth.items.map(_nameOf).toList(), <String>['L10', 'L11']);
        expect(tailTenth.items[0].tight, isNull);
        expect(tailTenth.isItemTight(0), isFalse);
        expect(tailTenth.items[1].tight, isNull);
        expect(tailTenth.isItemTight(1), isFalse);

        final StringBuffer tightIntoLoose = StringBuffer();
        for (int level = 1; level <= 10; level++) {
          tightIntoLoose.writeln('${'  ' * (level - 1)}- L$level');
        }
        tightIntoLoose
          ..writeln('${'  ' * 10}- K1')
          ..writeln()
          ..writeln('${'  ' * 9}- L10b');
        final MarkdownDocument doc = _engine.parse(
          tightIntoLoose.toString(),
          options: _github,
        );
        final ListNode tenth = _listHolding(doc.blocks, 'L10');
        expect(tenth.tight, isFalse);
        expect(tenth.items.map(_nameOf).toList(), <String>[
          'L10',
          'K1',
          'L10b',
        ]);
        expect(tenth.isItemTight(0), isFalse);
        expect(tenth.items[1].tight, isTrue);
        expect(tenth.isItemTight(1), isTrue);
        expect(tenth.isItemTight(2), isFalse);
      },
    );

    // Mutation: none of the rule's; the engine's HTML for an edge drifting
    // from its recording.
    for (final String name in const <String>[
      'list-nesting-parent-tail',
      'list-nesting-quote-host',
      'list-nesting-html-top-in-item',
    ]) {
      for (final String id in <String>[name, '$name-comment']) {
        test('$id draws its recorded engine HTML', () {
          final GithubCorpusFixture fixture = _fixtures[id]!;
          expect(fixture.recordedException, isNotNull);
          expect(fixture.expectedEngineHtml, isNotNull);
          final MarkdownOptions options = fixture.mode == 'gfm'
              ? const MarkdownOptions.githubComment()
              : _github;
          String comparable(String html) =>
              normalizeGithubHtmlForComparison(html, mode: fixture.mode);
          expect(
            comparable(_engine.renderToHtml(_input(id), options: options)),
            comparable(fixture.expectedEngineHtml!),
          );
        });
      }
    }

    // Mutation: none of the rule's; the tree the edge's recorded HTML stands
    // for drifting.
    test('a raw list opening an HTML block in an item stays a list', () {
      final MarkdownDocument doc = _engine.parse(
        _input('list-nesting-html-top-in-item'),
        options: _github,
      );
      expect(_siblingsOf(doc.blocks, 'R1'), <String>['R1', 'R2']);
      expect(_siblingsOf(doc.blocks, 'L10'), <String>['L10']);
      final ListItemNode l10 = _itemNamed(doc.blocks, 'L10');
      expect(l10.children.last, isA<HtmlBlockNode>());
    });

    // Mutation: the rule off in `.github()`.
    test(
      'container-nesting-cap: L10 to L32 are siblings and L33 to L35 are text in L32',
      () {
        final GithubCorpusFixture fixture = _fixtures['container-nesting-cap']!;
        final String html = _engine.renderToHtml(
          _input(fixture.id),
          options: _github,
        );
        expect(
          normalizeGithubHtmlForComparison(html, mode: fixture.mode),
          normalizeGithubHtmlForComparison(
            fixture.expectedEngineHtml!,
            mode: fixture.mode,
          ),
        );
        final int l1 = html.indexOf('<li>L1\n');
        final int l10 = html.indexOf('<li>L10');
        final int l32 = html.indexOf('<li>L32');
        expect('<ul>'.allMatches(html.substring(l1, l10)), hasLength(9));
        expect(html.substring(l10, l32), isNot(contains('<ul>')));
        for (int i = 11; i <= 32; i++) {
          expect(html, contains('<li>L$i'));
        }
        final String tail = html.substring(
          l32 + '<li>'.length,
          html.indexOf('</li>', l32),
        );
        expect(tail, allOf(contains('L33'), contains('L35')));
        expect(tail, isNot(contains('<li>')));
      },
    );
  });

  group('default options and spans', () {
    // Mutation: flip the default of `MarkdownOptions()`, `.gfm()` or
    // `.extended()` to `github`.
    test('every other preset nests as written', () {
      final List<String> inputs = Directory(repoPath('corpus/github/inputs'))
          .listSync()
          .whereType<File>()
          .where(
            (File f) => f.uri.pathSegments.last.startsWith('list-nesting-'),
          )
          .map((File f) => f.readAsStringSync())
          .toList();
      expect(inputs, hasLength(11));
      for (final MarkdownOptions options in const <MarkdownOptions>[
        MarkdownOptions(),
        MarkdownOptions.gfm(),
        MarkdownOptions.extended(),
      ]) {
        final MarkdownOptions asWritten = options.copyWith(
          listNesting: MarkdownListNesting.asWritten,
        );
        for (final String input in inputs) {
          expect(
            _engine.renderToHtml(input, options: options),
            _engine.renderToHtml(input, options: asWritten),
          );
        }
      }
    });

    // Mutation: evaluate `overDeep` in the export's scanner whatever
    // `listNesting` is (red: the export drops the tags of the lists past
    // the tenth).
    test('raw HTML lists nest as written without the rule', () {
      const Map<String, int> bulletLists = <String, int>{
        'list-nesting-html-lists': 14,
        'list-nesting-html-in-markdown': 12,
        'list-nesting-html-tail': 11,
        'list-nesting-html-top-in-item': 11,
      };
      for (final MarkdownOptions options in <MarkdownOptions>[
        const MarkdownOptions(resolveHtml: true),
        _githubAsWritten,
      ]) {
        for (final MapEntry<String, int> row in bulletLists.entries) {
          final MarkdownDocument doc = _engine.parse(
            _input(row.key),
            options: options,
          );
          expect(_listDepth(doc.blocks), row.value, reason: row.key);
          final String html = doc.toHtml();
          expect('<ul'.allMatches(html), hasLength(row.value), reason: row.key);
          expect(
            '</ul>'.allMatches(html),
            hasLength(row.value),
            reason: row.key,
          );
        }
      }
    });

    // Mutations: rebuild the HTML block without its literal map, through
    // `createFrozenHtmlBlockNode(literalMap: null, …)` (red: the map reads
    // null); rebuild an HTML item's paragraph (red: its inline spans move).
    test(
      'a hoisted item\'s rebuilt HTML block keeps its literal map and inline spans',
      () {
        final String indent = ' ' * 22;
        final String source =
            '${_bulletLevels(11)}'
            '$indent<ul><li>A<ul><li>B\n'
            '$indent</li></ul></li></ul>\n';
        final MarkdownDocument doc = _engine.parse(source, options: _github);
        final MarkdownDocument asWritten = _engine.parse(
          source,
          options: _githubAsWritten,
        );
        expect(_siblingsOf(doc.blocks, 'L10'), <String>['L10', 'L11']);
        expect(_siblingsOf(doc.blocks, 'A'), <String>['A', 'B']);
        expect(_siblingsOf(asWritten.blocks, 'B'), <String>['B']);
        final HtmlBlockNode block = _htmlBlocks(doc.blocks).single;
        final HtmlBlockNode before = _htmlBlocks(asWritten.blocks).single;
        expect(_itemNamed(doc.blocks, 'L11').children.last, same(block));
        expect(htmlBlockLiteralMapOf(before), isNotNull);
        expect(htmlBlockLiteralMapOf(block), htmlBlockLiteralMapOf(before));
        expect(block.literal, before.literal);
        expect(block.span, before.span);
        // Under `resolveHtml` an HTML block's content identity holds the
        // lists around it, which the hoist changes.
        expect(block.contentIdentity, isNot(before.contentIdentity));
        for (final String name in const <String>['A', 'B']) {
          final ParagraphNode paragraph =
              _itemNamed(doc.blocks, name).children.first as ParagraphNode;
          final ParagraphNode written =
              _itemNamed(asWritten.blocks, name).children.first
                  as ParagraphNode;
          expect(paragraph, written);
          expect(
            paragraph.children.map((MarkdownInlineNode n) => n.span),
            written.children.map((MarkdownInlineNode n) => n.span),
          );
        }
      },
    );

    // Mutation: drop `maxUlDepth` and `maxOlDepth` from
    // `shiftResolvedHtmlFragment` (red: the shifted fragment reads 0).
    test('a fragment\'s list depths survive a shift', () {
      const String html =
          '<ul><li>a<ul><li>b<ul><li>c</li></ul></li></ul></li></ul>\n'
          '<ol><li>x<ol><li>y</li></ol></li></ol>\n';
      const IncrementalMarkdownParser parser = IncrementalMarkdownParser(
        engine: _engine,
      );
      const String source = 'Intro\n\n$html';
      final IncrementalParseResult first = parser.parseIncremental(
        source,
        options: _github,
      );
      final HtmlBlockNode parsed = first.document.blocks.last as HtmlBlockNode;
      expect(rawPreResolvedHtmlFragment(parsed)!.maxUlDepth, 3);
      expect(rawPreResolvedHtmlFragment(parsed)!.maxOlDepth, 2);
      final IncrementalParseResult edited = parser.parseIncremental(
        'Intro, longer\n\nMore\n\n$html',
        previousResult: first,
        options: _github,
      );
      final HtmlBlockNode shifted =
          edited.document.blocks.last as HtmlBlockNode;
      expect(rawHtmlChildOffsetDelta(shifted), isNot(0));
      final ResolvedHtmlFragment fragment = resolveHtmlBlockFragment(shifted);
      expect(
        fragment.blocks.first.span,
        isNot(parsed.resolvedBlocks.first.span),
      );
      expect(fragment.maxUlDepth, 3);
      expect(fragment.maxOlDepth, 2);
      expect(
        edited.document.toHtml(),
        _engine
            .parse('Intro, longer\n\nMore\n\n$html', options: _github)
            .toHtml(),
      );
    });

    // Mutation: skip the parent-span trim (red: L10 still spans L11's line,
    // so the path and the disjoint spans fail).
    test('a hoisted line resolves to its hoisted item', () {
      final String source = _input('list-nesting-ten-per-kind');
      final MarkdownDocument doc = _engine.parse(source, options: _github);
      final MarkdownDocument asWritten = _engine.parse(
        source,
        options: _githubAsWritten,
      );
      final ListNode tenth = _listHolding(doc.blocks, 'L10');
      expect(
        tenth.items.map((ListItemNode i) => i.children.first.toPlainText()),
        <String>['L10', 'L11', 'L12', 'L13', 'L14'],
      );
      for (int i = 1; i < tenth.items.length; i++) {
        final SourceSpan a = tenth.items[i - 1].span;
        final SourceSpan b = tenth.items[i].span;
        expect(a.endOffset, lessThanOrEqualTo(b.startOffset));
        expect(a.endLine, lessThan(b.startLine));
      }

      final List<MarkdownBlockNode> path = doc.blockPathAtLine(11);
      expect(path[path.length - 2], same(tenth.items[1]));
      expect(path[path.length - 3], same(tenth));
      expect(
        doc.lineOf(<MarkdownBlockNode>[...path.take(path.length - 1)]),
        11,
      );

      // A hoisted item's blocks keep their ids, lines and inline spans.
      for (final String name in const <String>['L11', 'L12', 'L14']) {
        expect(
          _itemNamed(doc.blocks, name).children.first,
          _itemNamed(asWritten.blocks, name).children.first,
        );
      }
    });

    // Mutation: rebuild an item without `rebindFrozenListItem`, through
    // `createFrozenListItemNode(taskState: null, …)` (red: the trimmed L10
    // loses its packed task state).
    test('a trimmed parent keeps its id and task state', () {
      final String source = _bulletLevels(
        12,
        marker: (int level) => level == 10 ? '[x] ' : '',
      );
      final MarkdownDocument doc = _engine.parse(source, options: _github);
      final MarkdownDocument asWritten = _engine.parse(
        source,
        options: _githubAsWritten,
      );
      final ListItemNode before = _itemNamed(asWritten.blocks, 'L10');
      final ListItemNode after = _itemNamed(doc.blocks, 'L10');
      expect(before.taskState, isTrue);
      expect(after.taskState, isTrue);
      expect(after.blockId, before.blockId);
      expect(after.children, hasLength(1));
      expect(after.span.startLine, 10);
      expect(after.span.endLine, 10);
      expect(
        after.span.endOffset,
        _itemNamed(doc.blocks, 'L11').span.startOffset,
      );
    });
  });

  group('containers and edges', () {
    /// [lines] each written after [prefix].
    String prefixed(String prefix, String lines) => lines
        .split('\n')
        .map((String l) => l.isEmpty ? l : '$prefix$l')
        .join('\n');

    // Mutation: count no ordered list for the open footnote definition in
    // the block parser (red: ten ordered levels in a definition never set
    // the block's bit, so `O10` stays nested inside `O9`).
    test('a footnote definition counts as one ordered list', () {
      final StringBuffer source = StringBuffer('Text[^n]\n\n[^n]: Note\n');
      for (int i = 1; i <= 10; i++) {
        source.writeln('${' ' * (4 + 3 * (i - 1))}1. O$i');
      }
      final MarkdownDocument doc = _engine.parse(
        source.toString(),
        options: _github,
      );
      expect(_siblingsOf(doc.blocks, 'O10'), <String>['O9', 'O10']);
      expect(_listDepth(doc.blocks), 9);
      final MarkdownDocument asWritten = _engine.parse(
        source.toString(),
        options: _githubAsWritten,
      );
      expect(_listDepth(asWritten.blocks), 10);
    });

    // Mutations: leave the blocks the top-level folds make unmarked (red:
    // the disclosure and the aligned block lose the bit, so `L11` stays
    // nested); return an alert unchanged from the pass (red: the alert's
    // `L11` stays nested).
    test('a disclosure, an aligned block and an alert pass the count on', () {
      final String list = _bulletLevels(11);
      final List<(String, MarkdownOptions, Type)> cases =
          <(String, MarkdownOptions, Type)>[
            (
              '<details>\n<summary>S</summary>\n\n$list\n</details>\n',
              _github,
              DetailsBlockNode,
            ),
            (
              '<div align="center">\n\n$list\n</div>\n',
              _github.copyWith(alignedBlocks: true),
              AlignedBlockNode,
            ),
            ('> [!NOTE]\n${prefixed('> ', list)}', _github, AlertNode),
          ];
      for (final (String source, MarkdownOptions options, Type kind) in cases) {
        final MarkdownDocument doc = _engine.parse(source, options: options);
        expect(doc.blocks.first.runtimeType, kind, reason: source);
        expect(_siblingsOf(doc.blocks, 'L11'), <String>[
          'L10',
          'L11',
        ], reason: source);
        expect(_listDepth(doc.blocks), 10, reason: source);
      }
    });

    // Mutation: drop the hoisted item a second over-deep list follows (red:
    // `A2` is lost).
    test('two over-deep lists in one item keep every item in order', () {
      final String indent = ' ' * 20;
      final String source =
          '${_bulletLevels(10)}'
          '$indent- A1\n$indent- A2\n$indent* B1\n$indent* B2\n';
      final MarkdownDocument doc = _engine.parse(source, options: _github);
      expect(_siblingsOf(doc.blocks, 'L10'), <String>[
        'L10',
        'A1',
        'A2',
        'B1',
        'B2',
      ]);
    });

    /// Raw HTML lists of [tag] nested [levels] deep, item `i` named
    /// `<prefix><i>`, with [inner] written at the end of the deepest item.
    String rawLevels(int levels, String tag, String prefix, String inner) {
      String out = inner;
      for (int i = levels; i >= 1; i--) {
        out = '<$tag><li>$prefix$i$out</li></$tag>';
      }
      return out;
    }

    // Mutation: start the HTML renderer's footnote ancestry at none (red:
    // the export draws `O10` nested inside `O9` while the tree splices it).
    test('a raw HTML list in a footnote definition counts the definition', () {
      final String source =
          'x[^1]\n\n[^1]: Note\n\n    ${rawLevels(10, 'ol', 'O', '')}\n';
      final MarkdownDocument doc = _engine.parse(source, options: _github);
      expect(_siblingsOf(doc.blocks, 'O10'), <String>['O9', 'O10']);
      expect(
        _engine.renderToHtml(source, options: _github),
        contains('<li>O9</li><li>O10</li></ol>'),
      );
    });

    // Mutation: leave the HTML renderer's ancestry as the list set it after
    // the list ends (red: the later block's inner list counts ten more
    // lists around it, so the export splices `b` while the tree nests it).
    test('a raw HTML list after a deep Markdown list nests as written', () {
      final String source =
          '${_bulletLevels(10)}\n<ul><li>a<ul><li>b</li></ul></li></ul>\n';
      final MarkdownDocument doc = _engine.parse(source, options: _github);
      expect(_siblingsOf(doc.blocks, 'a'), <String>['a']);
      expect(_siblingsOf(doc.blocks, 'b'), <String>['b']);
      expect(
        _engine.renderToHtml(source, options: _github),
        contains('<ul><li>a<ul><li>b</li></ul></li></ul>'),
      );
    });

    // Mutation: place an over-deep raw list by the export's top frame alone,
    // without the parent item whose tail the export is in (red: `B` keeps
    // its list inside the tenth list while the tree splices it).
    test('two over-deep raw lists in one item both join the tenth list', () {
      for (final (String between, String drawn) in const <(String, String)>[
        ('mid', '<li>H10</li><li>A</li>mid<li>B</li></ul>'),
        ('', '<li>H10</li><li>A</li><li>B</li></ul>'),
      ]) {
        final String source =
            '${rawLevels(9, 'ul', 'H', '<ul><li>H10<ul><li>A</li></ul>$between<ul><li>B</li></ul></li></ul>')}\n';
        final MarkdownDocument doc = _engine.parse(source, options: _github);
        expect(_siblingsOf(doc.blocks, 'H10'), <String>[
          'H10',
          'A',
          'B',
        ], reason: between);
        expect(
          _engine.renderToHtml(source, options: _github),
          contains(drawn),
          reason: between,
        );
      }
    });

    // Mutation: keep the last hoisted item's own span when the parent's
    // later blocks join it (red: `L11` ends on its own line while it holds
    // the tail paragraph, so the tail line resolves to no item).
    test('the item a parent\'s tail joins spans to the parent\'s end', () {
      final String source = _input('list-nesting-parent-tail');
      final MarkdownDocument doc = _engine.parse(source, options: _github);
      final MarkdownDocument asWritten = _engine.parse(
        source,
        options: _githubAsWritten,
      );
      final ListItemNode l11 = _itemNamed(doc.blocks, 'L11');
      final SourceSpan parent = _itemNamed(asWritten.blocks, 'L10').span;
      expect(l11.children.last.toPlainText(), 'Tail of L10.');
      expect(l11.span.endOffset, parent.endOffset);
      expect(l11.span.endLine, parent.endLine);
      final int tailLine =
          source.split('\n').indexOf('${' ' * 20}Tail of L10.') + 1;
      expect(parent.endLine, tailLine);
      final List<MarkdownBlockNode> path = doc.blockPathAtLine(tailLine);
      expect(path.last, same(l11.children.last));
      expect(path[path.length - 2], same(l11));
    });
  });

  group('identity of a rebuilt node', () {
    // Mutation: pass the input node's `contentIdentity` to
    // `createFrozenListNode` (red: the identity is the input's and the hash
    // is the input's cached hash); record no rebuilt block (red).
    test(
      'an unchanged list is the parser\'s node; a rebuilt one is its own',
      () {
        final ListNode shallow =
            _engine
                    .parse(_bulletLevels(10), options: _githubAsWritten)
                    .blocks
                    .single
                as ListNode;
        expect(applyGitHubListNesting(shallow), same(shallow));
        expect(isListNestingRebuilt(shallow), isFalse);

        final ListNode deep =
            _engine
                    .parse(_bulletLevels(11), options: _githubAsWritten)
                    .blocks
                    .single
                as ListNode;
        final int deepHash = deep.contentHash;
        final ListNode nested = applyGitHubListNesting(deep) as ListNode;
        expect(nested.blockId, deep.blockId);
        expect(nested.span, deep.span);
        expect(
          identical(nested.contentIdentity, deep.contentIdentity),
          isFalse,
        );
        final ListNode fresh = createFrozenListNode(
          blockId: nested.blockId,
          ordered: nested.ordered,
          start: nested.start,
          tight: nested.tight,
          delimiter: nested.delimiter,
          items: nested.items,
          span: nested.span,
        );
        expect(nested.contentHash, fresh.contentHash);
        expect(nested.contentHash, isNot(deepHash));
        expect(isListNestingRebuilt(nested), isTrue);
        expect(isListNestingRebuilt(nested.shiftSpan(3, 1)), isTrue);
        expect(isListNestingRebuilt(deep), isFalse);
      },
    );

    // Mutation: rebuild an item through `createFrozenListItemNode` with the
    // default (none) direction instead of `rebindFrozenListItem` (red: the
    // tenth-level item reads none).
    test('a rebuilt and a hoisted item keep their directions', () {
      SourceSpan lines(int first, int last) => SourceSpan(
        startOffset: (first - 1) * 10,
        endOffset: last * 10,
        startLine: first,
        endLine: last,
      );
      ParagraphNode para(int level) => createFrozenParagraphNode(
        blockId: 'p$level',
        children: freezeFreshList(<MarkdownInlineNode>[TextNode('L$level')]),
        span: lines(level, level),
      );
      HtmlDirection directionOf(int level) => switch (level) {
        10 => HtmlDirection.ltr,
        11 => HtmlDirection.rtl,
        _ => HtmlDirection.none,
      };
      ListNode list(int level) {
        final ListItemNode item = createFrozenListItemNode(
          blockId: 'i$level',
          taskState: level == 10 ? false : null,
          children: freezeFreshList(<MarkdownBlockNode>[
            para(level),
            if (level < 11) list(level + 1),
          ]),
          span: lines(level, 11),
          direction: directionOf(level),
        );
        return createFrozenListNode(
          blockId: 'l$level',
          ordered: false,
          start: 1,
          tight: true,
          delimiter: '-',
          items: freezeFreshList(<ListItemNode>[item]),
          span: lines(level, 11),
        );
      }

      final MarkdownBlockNode nested = applyGitHubListNesting(list(1));
      final ListNode tenth = _listHolding(<MarkdownBlockNode>[nested], 'L10');
      expect(tenth.items, hasLength(2));
      final ListItemNode tenthItem = tenth.items[0];
      final ListItemNode hoisted = tenth.items[1];
      expect(tenthItem.children, hasLength(1));
      expect(rawListItemDirection(tenthItem), HtmlDirection.ltr);
      expect(tenthItem.taskState, isFalse);
      expect(rawListItemDirection(hoisted), HtmlDirection.rtl);
      expect(tenthItem.span, lines(10, 10));
    });
  });

  group('incremental and streaming', () {
    const IncrementalMarkdownParser parser = IncrementalMarkdownParser(
      engine: _engine,
    );

    // Mutation: apply the pass only in `MarkdownEngine.parse` (the edits
    // red). The carry guards on a rebuilt block (`isListNestingRebuilt`)
    // are not what keeps these edits equal to a full parse: an edited raw
    // block matches a rebuilt previous block only when it is written in the
    // shape the pass drew, and carrying into that shape draws the same
    // tree, so dropping the guards leaves this case green.
    test('incremental edits equal a full parse', () {
      final String source = _input('list-nesting-ten-per-kind');
      final List<String> lines = source.split('\n');
      final int bulletEnd = lines.indexOf('');
      final String shallower = <String>[
        lines.first,
        for (int i = 1; i < bulletEnd; i++) lines[i].substring(2),
        ...lines.skip(bulletEnd),
      ].join('\n');
      final List<String> versions = <String>[
        source.replaceFirst('L12', 'L12 edited'),
        shallower,
        source,
      ];
      IncrementalParseResult previous = parser.parseIncremental(
        source,
        options: _github,
      );
      for (final String next in versions) {
        final IncrementalParseResult result = parser.parseIncremental(
          next,
          previousResult: previous,
          options: _github,
        );
        final MarkdownDocument full = _engine.parse(next, options: _github);
        expect(result.document.toHtml(), full.toHtml());
        expect(_shape(result.document), _shape(full));
        previous = result;
      }
      expect(_itemNamed(previous.document.blocks, 'L11'), isNotNull);
      expect(
        _listHolding(previous.document.blocks, 'L11'),
        same(_listHolding(previous.document.blocks, 'L10')),
      );
    });

    // Mutation: drop the trigger an HTML block sets (red: the last version's
    // HTML items stay nested). The carry guard on a rebuilt block is not
    // what keeps these edits equal to a full parse: a carried fragment the
    // pass flattened holds no over-deep list, so the pass draws it again
    // unchanged.
    test('an HTML block moving out of range and back equals a full parse', () {
      final String source = _input('list-nesting-html-in-markdown');
      final List<String> lines = source.split('\n');
      final String shallower = <String>[
        for (int i = 1; i < lines.length; i++)
          lines[i].isEmpty ? lines[i] : lines[i].substring(2),
      ].join('\n');
      final String followed = '$source\nAfter.\n';
      IncrementalParseResult previous = parser.parseIncremental(
        source,
        options: _github,
      );
      for (final String next in <String>[
        'Before.\n\n$source',
        shallower,
        source,
        followed,
      ]) {
        final IncrementalParseResult result = parser.parseIncremental(
          next,
          previousResult: previous,
          options: _github,
        );
        final MarkdownDocument full = _engine.parse(next, options: _github);
        expect(result.document.toHtml(), full.toHtml());
        expect(_shape(result.document), _shape(full));
        expect(
          _siblingsOf(result.document.blocks, 'H1'),
          _siblingsOf(full.blocks, 'H1'),
        );
        previous = result;
      }
      final List<MarkdownBlockNode> eightLevels = _engine
          .parse(shallower, options: _github)
          .blocks;
      expect(_siblingsOf(eightLevels, 'H1'), <String>['H1']);
      expect(_siblingsOf(eightLevels, 'H2'), <String>['H2', 'H3']);
      expect(_siblingsOf(previous.document.blocks, 'H1'), <String>[
        'H1',
        'H2',
        'H3',
      ]);
    });

    // Mutation: let the trailing-list fast path ignore the bit (red: the
    // streamed trailing list nests as written while it is open).
    test('a one-byte stream equals a full parse', () {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: _github);
      for (final String source in <String>[
        _input('list-nesting-ten-per-kind'),
        '${_bulletLevels(13)}- after\n- last\n',
      ]) {
        final StreamingMarkdownController c = StreamingMarkdownController(
          engine: engine,
        );
        for (int i = 0; i < source.length; i++) {
          c.append(source[i]);
          expect(
            sameContent(c.currentDocument, engine.parse(c.buffer)),
            isTrue,
            reason: 'after ${i + 1} bytes',
          );
        }
        final MarkdownDocument finished = c.finish();
        final MarkdownDocument full = engine.parse(source);
        expect(finishedDocumentDifference(finished, full), isEmpty);
        expect(_shape(finished), _shape(full));
      }
    });
  });

  group('cost', () {
    // Mutation: drop the bit and always walk (red: the workload walks every
    // top-level block).
    test('a document with shallow lists walks no block', () {
      final String workload = buildK56DocumentFixture().baseSource;
      expect(workload.split('\n').length, greaterThan(5000));
      final (MarkdownDocument github, int githubWalks) = countListNestingWalks(
        () => _engine.parse(workload, options: _github),
      );
      expect(github.blocks, isNotEmpty);
      expect(githubWalks, 0);
      final (_, int defaultWalks) = countListNestingWalks(
        () => _engine.parse(
          _input('list-nesting-ten-per-kind'),
          options: const MarkdownOptions(),
        ),
      );
      expect(defaultWalks, 0);
      final (_, int deepWalks) = countListNestingWalks(
        () => _engine.parse(
          _input('list-nesting-ten-per-kind'),
          options: _github,
        ),
      );
      expect(deepWalks, 2);
    });

    // Mutations: give the trailing list its metadata whatever HTML it holds
    // (red: the list holding a `div` gets one); withhold it after any HTML
    // block of the parse (red: the list after the paragraph gets none).
    test('a trailing list holding a read HTML block takes the general '
        'streaming path', () {
      TrailingListMeta? meta(String source, MarkdownOptions options) {
        final ReusableNormalizedBlockParser parser =
            ReusableNormalizedBlockParser(options)..streamRecording = true;
        parser.parse(source, reportBlockUse: true);
        return parser.trailingListMeta;
      }

      const String htmlInList = '- a\n\n  <div>x</div>\n- b\n';
      expect(meta(htmlInList, _github), isNull);
      expect(meta(htmlInList, const MarkdownOptions.gfm()), isNotNull);
      expect(meta('- a\n- b\n', _github), isNotNull);
      expect(meta('$htmlInList\npara\n\n- c\n- d\n', _github), isNotNull);
    });

    /// Raw HTML lists of [tag] nested [levels] deep, item `i` named
    /// `<prefix><i>`.
    String rawLists(int levels, String tag, String prefix) {
      String out = '';
      for (int i = levels; i >= 1; i--) {
        out = '<$tag><li>$prefix$i$out</li></$tag>';
      }
      return out;
    }

    int walks(String source, [MarkdownOptions options = _github]) =>
        countListNestingWalks(() => _engine.parse(source, options: options)).$2;

    // Mutations: walk a finished HTML block a second time in the top-level
    // pass (red: the deep blocks walk one each); skip the nesting rule while
    // converting an HTML list (red: the sibling lists stay nested).
    test(
      'an HTML block nests its lists while converting, never in a second walk',
      () {
        expect(walks('<div>\n<p>text</p>\n</div>\n'), 0);
        expect(walks('${rawLists(10, 'ul', 'U')}\n'), 0);
        expect(walks('${rawLists(11, 'ul', 'U')}\n'), 0);
        final String upper = '${rawLists(11, 'UL', 'U')}\n';
        expect(walks(upper), 0);
        expect(
          _siblingsOf(_engine.parse(upper, options: _github).blocks, 'U11'),
          <String>['U10', 'U11'],
        );
        String inNine(int levels) =>
            '${_bulletLevels(9)}\n${' ' * 18}${rawLists(levels, 'ul', 'H')}\n';
        expect(walks(inNine(1)), 0);
        expect(walks(inNine(2)), 0);
        expect(
          _siblingsOf(_engine.parse(inNine(2), options: _github).blocks, 'H2'),
          <String>['H1', 'H2'],
        );
        final String disclosure =
            '<details>\n<summary>S</summary>\n\n'
            '${rawLists(11, 'ul', 'D')}\n\n</details>\n';
        final MarkdownOptions folding = _github.copyWith(detailsBlocks: true);
        final MarkdownDocument folded = _engine.parse(
          disclosure,
          options: folding,
        );
        expect(folded.blocks.single, isA<DetailsBlockNode>());
        expect(walks(disclosure, folding), 0);
        expect(_siblingsOf(folded.blocks, 'D11'), <String>['D10', 'D11']);
        // A footnote definition holding an HTML block is walked whatever the
        // block holds.
        String inDefinition(int levels) =>
            'x[^1]\n\n[^1]: Note\n\n    ${rawLists(levels, 'ol', 'O')}\n';
        expect(walks(inDefinition(1)), 1);
        expect(walks(inDefinition(10)), 1);
      },
    );

    // Mutations: read every block's mark whatever the document's bit says
    // (red: the workload reads one per top-level block); read a carried
    // block's rebuilt mark under any options (red: the default edit reads
    // one per carried block and definition).
    test('a parse reads no list-nesting mark it cannot need', () {
      final String workload = buildK56DocumentFixture().baseSource;
      final (_, int githubReads) = countListNestingMarkReads(
        () => _engine.parse(workload, options: _github),
      );
      expect(githubReads, 0);
      final (MarkdownDocument deep, int deepReads) = countListNestingMarkReads(
        () => _engine.parse(
          _input('list-nesting-ten-per-kind'),
          options: _github,
        ),
      );
      expect(deepReads, deep.blocks.length);

      final String notes = <String>[
        for (int i = 0; i < 8; i++) 'Paragraph $i cites [^n$i].',
        for (int i = 0; i < 8; i++) '[^n$i]: Note $i\n\n    - item $i',
      ].join('\n\n');
      final String edited = notes.replaceFirst('Paragraph 4', 'Paragraph 4x');
      const IncrementalMarkdownParser parser = IncrementalMarkdownParser();
      int editReads(MarkdownOptions options) {
        final IncrementalParseResult first = parser.parseIncremental(
          notes,
          options: options,
        );
        final (
          IncrementalParseResult result,
          int reads,
        ) = countListNestingMarkReads(
          () => parser.parseIncremental(
            edited,
            previousResult: first,
            options: options,
          ),
        );
        expect(
          result.document.toHtml(),
          _engine.parse(edited, options: options).toHtml(),
        );
        return reads;
      }

      expect(editReads(const MarkdownOptions.extended()), 0);
      expect(editReads(_github), greaterThan(0));
    });

    // Mutation: skip recursing into an over-deep `ul`/`ol` child inside
    // `spliceOverDeepList` -> `<ul><li>A<ul><ul><li>B</li></ul></ul></li></ul>`
    // leaves an 11th nested `<ul>` inside `<li>A`.
    test(
      'splices an over-deep list directly inside an over-deep list while host li is open',
      () {
        final HtmlTree tree = resolveHtmlTree(
          '<ul><li>A<ul><ul><li>B</li></ul></ul></li></ul>',
          _github,
          inheritedListAncestry: const ListAncestry(9, 0),
        );
        expect(
          serializeResolvedHtml(tree, options: _github),
          '<ul><li>A</li><li>B</li></ul>',
        );
        bool hasListInsideLi(HtmlElement elem, {required bool insideLi}) {
          final bool isList =
              elem.namespace == HtmlNamespace.html &&
              (tree.names.nameOf(elem.tagId) == 'ul' ||
                  tree.names.nameOf(elem.tagId) == 'ol');
          if (insideLi && isList) {
            return true;
          }
          final bool nextInsideLi =
              insideLi ||
              (elem.namespace == HtmlNamespace.html &&
                  tree.names.nameOf(elem.tagId) == 'li');
          for (final HtmlNode child in elem.children) {
            if (child is HtmlElement &&
                hasListInsideLi(child, insideLi: nextInsideLi)) {
              return true;
            }
          }
          return false;
        }

        expect(hasListInsideLi(tree.root, insideLi: false), isFalse);
      },
    );
  });
}
