// The work of the GitHub presets' resolved-HTML export and of the passes
// that finish each resolved tree: a block carries a bit that is set exactly
// where a run attachment is bound to it, so the export reads no attachment
// for a block without raw HTML and reads each other block's once, a table's
// once whatever its cell count, and a tree whose builder created no list or
// image skips the list-nesting walk and the root-image scan.
//
// Each test names the mutation that fails it.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast.dart'
    show
        countHtmlRunAttachmentReads,
        debugHtmlRunAttachmentStored,
        hasHtmlRunAttachment,
        htmlRunAttachmentOf;
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        HtmlBuilderFacts,
        HtmlTokenProfile,
        HtmlTree,
        buildHtmlTree,
        countResolvedListNestingWalks;
import 'package:markdown_engine/src/security.dart' show countRootImageScans;
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();

const List<MarkdownOptions> _presets = <MarkdownOptions>[
  MarkdownOptions.github(),
  MarkdownOptions.githubComment(),
];

String _html(String source, MarkdownOptions options) =>
    _engine.parse(source, options: options).toHtml();

/// The export of [source] under [options] and the run-attachment lookups it
/// made, the parse left out of the count.
(String, int) _countedExport(String source, MarkdownOptions options) {
  final MarkdownDocument document = _engine.parse(source, options: options);
  return countHtmlRunAttachmentReads(document.toHtml);
}

/// Calls [visit] on every block of [blocks] and on every block inside them.
void _eachBlock(
  List<MarkdownBlockNode> blocks,
  void Function(MarkdownBlockNode block) visit,
) {
  for (final MarkdownBlockNode block in blocks) {
    visit(block);
    switch (block) {
      case ListNode():
        _eachBlock(block.items, visit);
      case TableNode():
        for (final List<MarkdownBlockNode> caption in block.captions) {
          _eachBlock(caption, visit);
        }
        for (final TableCellNode cell in <TableCellNode>[
          ...block.headers,
          for (final List<TableCellNode> row in block.rows) ...row,
        ]) {
          _eachBlock(cell.blocks, visit);
        }
      case FootnoteSectionNode():
        _eachBlock(block.definitions, visit);
      case ListItemNode():
        _eachBlock(block.children, visit);
      case BlockQuoteNode():
        _eachBlock(block.children, visit);
      case AlertNode():
        _eachBlock(block.children, visit);
      case DetailsBlockNode():
        _eachBlock(block.children, visit);
      case AlignedBlockNode():
        _eachBlock(block.children, visit);
      case FigureBlockNode():
        _eachBlock(block.children, visit);
      case FootnoteDefinitionNode():
        _eachBlock(block.children, visit);
      default:
        break;
    }
  }
}

/// The blocks of [document], nested ones included, whose bit and whose
/// stored run attachment disagree, each with what it holds.
List<String> _bitMismatches(MarkdownDocument document) {
  final List<String> out = <String>[];
  _eachBlock(document.blocks, (MarkdownBlockNode block) {
    final bool bit = hasHtmlRunAttachment(block);
    final bool stored = debugHtmlRunAttachmentStored(block);
    if (bit != stored) {
      out.add('${block.runtimeType} ${block.blockId} bit=$bit stored=$stored');
    }
  });
  return out;
}

/// The number of blocks of [document], nested ones included, with the bit.
int _blocksWithBit(MarkdownDocument document) {
  int count = 0;
  _eachBlock(document.blocks, (MarkdownBlockNode block) {
    if (hasHtmlRunAttachment(block)) {
      count++;
    }
  });
  return count;
}

/// A pipe table of [rows] body rows whose every cell holds raw HTML.
String _htmlCellTable(int rows) {
  final StringBuffer out = StringBuffer()
    ..writeln('| <b>a</b> | <i>b</i> | c |')
    ..writeln('|---|---|---|');
  for (int r = 0; r < rows; r++) {
    out.writeln('| <b>$r</b> | <kbd>k</kbd> | <i>$r</i> |');
  }
  return out.toString();
}

void main() {
  group("the export reads each block's run attachment once", () {
    // A paragraph, a heading and a list item with raw HTML each read their
    // attachment once: the open-block run check and the block's inline
    // writer ask for the same block's. Blocks without raw HTML read none,
    // in a document of their own or beside blocks with raw HTML, and after
    // other documents bound attachments in this isolate.
    // Mutations: answer from the attachment store without the bit's test
    // (red: each block without raw HTML counts one); read the attachment
    // again in the inline writer (red: each block with raw HTML counts
    // two).
    test('a block with raw HTML reads its own once, one without none', () {
      for (final MarkdownOptions options in _presets) {
        expect(
          _html('<b>x</b> y\n\n| <i>a</i> |\n|---|\n', options),
          isNotEmpty,
        );
        final (String plainHtml, int plainReads) = _countedExport(
          'plain\n\n# H\n\n- one\n- two\n\n| a |\n|---|\n| b |\n',
          options,
        );
        expect(plainReads, 0);
        expect(plainHtml, contains('<li>two</li>'));
        final (String htmlOnly, int htmlReads) = _countedExport(
          'a <b>x</b>\n\n# H <i>y</i>\n\n- one <b>z</b>\n',
          options,
        );
        expect(htmlReads, 3);
        expect(htmlOnly, contains('<p>a <b>x</b></p>'));
        final (String mixed, int mixedReads) = _countedExport(
          'a <b>x</b>\n\nplain\n\n# H <i>y</i>\n\n- one <b>z</b>\n- two\n',
          options,
        );
        expect(mixedReads, 3);
        expect(mixed, contains('<p>a <b>x</b></p>'));
        expect(mixed, contains('<li>one <b>z</b></li>'));
      }
    });

    // Mutation: look the cell trees up once per cell (red: one more lookup
    // per cell, so the counts differ with the row count).
    test("a table's cells read the table's attachment once", () {
      for (final MarkdownOptions options in _presets) {
        final (String oneRow, int oneRowReads) = _countedExport(
          _htmlCellTable(1),
          options,
        );
        final (String tenRows, int tenRowReads) = _countedExport(
          _htmlCellTable(10),
          options,
        );
        expect(oneRowReads, 1);
        expect(tenRowReads, 1);
        expect(oneRow, contains('<td><b>0</b></td>'));
        expect(tenRows, contains('<td><kbd>k</kbd></td>'));
        expect(tenRows, contains('<td><i>9</i></td>'));
      }
    });

    // A cell whose raw HTML gives it block content takes the placed-cell
    // writer.
    // Mutation: look the cell trees up once per placed cell (red: as
    // above).
    test("a table with a block cell reads the table's attachment once", () {
      for (final MarkdownOptions options in _presets) {
        final (String html, int reads) = _countedExport(
          '| a | b |\n|---|---|\n| <ul><li>x</li></ul> | <b>y</b> |\n'
          '| <b>1</b> | <i>2</i> |\n',
          options,
        );
        expect(reads, 1);
        expect(html, contains('<li>x</li>'));
        expect(html, contains('<i>2</i>'));
      }
    });
  });

  group('a block carries the bit exactly where an attachment is bound', () {
    // Open-block paragraphs, headings, list items and tables, an open block
    // that raw block elements split, a fallback for a split that maps to no
    // block, and nested containers; then the same documents after an edit
    // that shifts every block, and each attached block shifted on its own.
    // Mutations: bind an attachment to a node without setting its bit, as
    // a copy that clears it (red: stored without the bit); build a parsed
    // block with the bit and bind nothing (red: the bit without an
    // attachment); carry a shifted block's attachment without the bit
    // (red: the shifted count).
    const List<String> sources = <String>[
      'a <b>x</b>\n\nplain\n\n# H <i>y</i>\n\n- one <b>z</b>\n- two\n',
      'a <div>b</div> c\n\n> q <span>r</span>\n> <div>s</div>\n',
      '| <b>a</b> | b |\n|---|---|\n| <ul><li>x</li></ul> | <i>y</i> |\n',
      '- item <div>block</div> tail\n- <b>two</b>\n\n<div align="center">\n\nin *div*\n\n</div>\n',
      'x <div></div>\n\n[^1]: note <b>n</b>\n\nref[^1]\n',
    ];
    for (int preset = 0; preset < _presets.length; preset++) {
      final MarkdownOptions options = _presets[preset];
      test('parsed, edited and shifted, preset $preset', () {
        const IncrementalMarkdownParser parser = IncrementalMarkdownParser(
          engine: _engine,
        );
        int withBit = 0;
        for (final String source in sources) {
          final MarkdownDocument document = _engine.parse(
            source,
            options: options,
          );
          expect(_bitMismatches(document), isEmpty, reason: source);
          withBit += _blocksWithBit(document);
          final String edited = 'lead\n\n$source';
          final MarkdownDocument reparsed = parser
              .parseIncremental(
                edited,
                previousDocument: document,
                editStartOffset: 0,
                editOldEndOffset: 0,
                editNewEndOffset: 6,
                options: options,
              )
              .document;
          expect(_bitMismatches(reparsed), isEmpty, reason: edited);
          expect(reparsed.toHtml(), _html(edited, options), reason: edited);
          _eachBlock(document.blocks, (MarkdownBlockNode block) {
            if (!hasHtmlRunAttachment(block)) {
              return;
            }
            final MarkdownBlockNode shifted = block.shiftSpan(7, 2);
            expect(hasHtmlRunAttachment(shifted), isTrue, reason: source);
            expect(debugHtmlRunAttachmentStored(shifted), isTrue);
            expect(
              htmlRunAttachmentOf(shifted)!.offsetDelta,
              htmlRunAttachmentOf(block)!.offsetDelta + 7,
            );
          });
        }
        expect(withBit, greaterThan(5));
      });
    }

    // The first block an open block split by raw block elements gives is
    // built by the HTML converter and bound as a copy, which is its own
    // content identity as the converter's block was.
    // Mutation: give the copy its source's identity (red).
    test('a bound copy of a block that is its own identity is its own', () {
      for (final MarkdownOptions options in _presets) {
        final MarkdownDocument document = _engine.parse(
          '<b>a <div>b</div> c</b>\n',
          options: options,
        );
        final MarkdownBlockNode first = document.blocks.first;
        expect(hasHtmlRunAttachment(first), isTrue);
        expect(identical(first.contentIdentity, first), isTrue);
      }
    });

    // A pipe table whose cells hold no `<` builds every cell as it does
    // without `resolveHtml`, and binds no cell trees to the table.
    // Mutation: capture a tree for a cell whose scan met no raw tag (red).
    test('a table with no raw tag binds no cell trees', () {
      for (final MarkdownOptions options in _presets) {
        final MarkdownDocument document = _engine.parse(
          '| a | *b* |\n|---|---|\n| `c` | d |\n',
          options: options,
        );
        final TableNode table = document.blocks.single as TableNode;
        expect(hasHtmlRunAttachment(table), isFalse);
        expect(htmlRunAttachmentOf(table), isNull);
        expect(debugHtmlRunAttachmentStored(table), isFalse);
      }
    });
  });

  group('the tree builder records the lists and images it creates', () {
    // Mutation: set no bit when the builder creates a `ul`, `ol` or `img`
    // (red), or set one for any other element (red: the plain tree).
    test('a bit for each kind the builder created', () {
      const MarkdownOptions options = MarkdownOptions.github();
      HtmlTree build(String html) => buildHtmlTree(
        html,
        profile: HtmlTokenProfile.html5,
        gfmTagFilter: false,
        facts: HtmlBuilderFacts.github,
        budgets: options.budgets,
        surface: options.githubSurface,
      );
      expect(build('<p><b>x</b></p>').elementKinds, 0);
      expect(build('<ul><li>x</li></ul>').elementKinds, HtmlTree.listElements);
      expect(build('<ol><li>x</li></ol>').elementKinds, HtmlTree.listElements);
      expect(build('<img src="a">').elementKinds, HtmlTree.imageElements);
      // The builder creates an `img` for an `image` start tag.
      expect(build('<image src="a">').elementKinds, HtmlTree.imageElements);
      // An `img` inside `svg` stays foreign content.
      expect(build('<svg><image href="a"/></svg>').elementKinds, 0);
      expect(
        build('<ul><li><img src="a"></li></ul>').elementKinds,
        HtmlTree.listElements | HtmlTree.imageElements,
      );
    });
  });

  group('a tree with no list or image skips its passes', () {
    // Mutation: walk every tree for over-deep lists (red: one walk per
    // block), or scan every root for images (red: one scan per block).
    test('a paired paragraph and an HTML block with neither', () {
      for (final MarkdownOptions options in _presets) {
        for (final String source in <String>[
          'a <b>x</b> <kbd>y</kbd>',
          '<div>\n<b>x</b>\n</div>',
        ]) {
          final ((String html, int walks), int scans) = countRootImageScans(
            () => countResolvedListNestingWalks(() => _html(source, options)),
          );
          expect(walks, 0, reason: source);
          expect(scans, 0, reason: source);
          expect(html, contains('<b>x</b>'), reason: source);
        }
      }
    });

    // Mutation: skip the walk or the scan whatever the tree holds (red: the
    // list's tree is not walked, or the root image goes unwrapped).
    test('a tree with a list or an image takes them', () {
      for (final MarkdownOptions options in _presets) {
        final (
          (String listHtml, int listWalks),
          int listScans,
        ) = countRootImageScans(
          () => countResolvedListNestingWalks(
            () => _html('<ul><li>x</li></ul>', options),
          ),
        );
        expect(listWalks, 1);
        expect(listScans, 0);
        expect(listHtml, '<ul><li>x</li></ul>\n');

        final (
          (String imageHtml, int imageWalks),
          int imageScans,
        ) = countRootImageScans(
          () => countResolvedListNestingWalks(
            () => _html('<image src="a.png">', options),
          ),
        );
        expect(imageWalks, 0);
        expect(imageScans, 1);
        expect(imageHtml, '<p><img src="a.png"></p>\n');
      }
    });

    // The second pass rebuilds a tree the sanitizer unwrapped a formatting
    // element in: the rebuilt tree's builder records the list again.
    // Mutation: build the second pass's tree with no bits (red: the list
    // in the unwrapped `font` is not walked).
    test('the second pass keeps the bit', () {
      for (final MarkdownOptions options in _presets) {
        final (String html, int walks) = countResolvedListNestingWalks(
          () => _html('<font color="red"><ul><li>x</li></ul></font>', options),
        );
        expect(walks, 1);
        expect(html, contains('<li>x</li>'));
      }
    });
  });
}
