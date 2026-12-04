import 'dart:math' as math;

import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

/// Collects every [CodeBlockNode] in [doc] across `doc.blocks` and
/// `doc.footnotes` (deduplicating cited footnotes that appear in both
/// `FootnoteSectionNode` and `doc.footnotes`) and sorts them in source order
/// by `span.startOffset`.
List<CodeBlockNode> _collectCodeBlocksInSourceOrder(MarkdownDocument doc) {
  final List<CodeBlockNode> collected = <CodeBlockNode>[];
  final Set<String> seenFootnotes = <String>{};

  void visitBlock(MarkdownBlockNode block) {
    switch (block) {
      case CodeBlockNode():
        collected.add(block);
      case BlockQuoteNode():
        for (final MarkdownBlockNode child in block.children) {
          visitBlock(child);
        }
      case AlertNode():
        for (final MarkdownBlockNode child in block.children) {
          visitBlock(child);
        }
      case ListNode():
        for (final ListItemNode item in block.items) {
          visitBlock(item);
        }
      case ListItemNode():
        for (final MarkdownBlockNode child in block.children) {
          visitBlock(child);
        }
      case DetailsBlockNode():
        for (final MarkdownBlockNode child in block.children) {
          visitBlock(child);
        }
      case AlignedBlockNode():
        for (final MarkdownBlockNode child in block.children) {
          visitBlock(child);
        }
      case FigureBlockNode():
        for (final MarkdownBlockNode child in block.children) {
          visitBlock(child);
        }
      case DefinitionListNode():
        for (final DefinitionGroup group in block.groups) {
          for (final List<MarkdownBlockNode> def in group.definitions) {
            for (final MarkdownBlockNode child in def) {
              visitBlock(child);
            }
          }
        }
      case FootnoteSectionNode():
        for (final FootnoteDefinitionNode def in block.definitions) {
          if (seenFootnotes.add(def.label)) {
            visitBlock(def);
          }
        }
      case FootnoteDefinitionNode():
        for (final MarkdownBlockNode child in block.children) {
          visitBlock(child);
        }
      case FrontmatterNode():
      case HeadingNode():
      case ParagraphNode():
      case TableNode():
      case ThematicBreakNode():
      case HtmlBlockNode():
      case MathBlockNode():
        break;
    }
  }

  for (final MarkdownBlockNode block in doc.blocks) {
    visitBlock(block);
  }
  for (final FootnoteDefinitionNode def in doc.footnotes) {
    if (seenFootnotes.add(def.label)) {
      visitBlock(def);
    }
  }

  collected.sort((CodeBlockNode a, CodeBlockNode b) {
    final int byStart = a.span.startOffset.compareTo(b.span.startOffset);
    if (byStart != 0) {
      return byStart;
    }
    return a.span.endOffset.compareTo(b.span.endOffset);
  });
  return collected;
}

enum _FragmentKind {
  topLevelFenced,
  topLevelIndented,
  blockQuote,
  listItem,
  alert,
  detailsWithBlankLines,
  footnoteDefinition,
}

final class _ExpectedCodeBlock {
  const _ExpectedCodeBlock({
    required this.marker,
    required this.isFenced,
    required this.isFenceClosed,
    required this.containerKind,
  });

  final String marker;
  final bool isFenced;
  final bool isFenceClosed;
  final _FragmentKind containerKind;
}

final class _GeneratedFragment {
  const _GeneratedFragment({
    required this.markdown,
    required this.expectedBlock,
    required this.closingFenceLine,
    required this.bodyTruncateOffset,
  });

  /// Fragment Markdown text ending with `\n`.
  final String markdown;

  /// Ground-truth expected code block emitted by this fragment.
  final _ExpectedCodeBlock expectedBlock;

  /// Valid closing fence line (including container prefix and trailing `\n`)
  /// matching this fragment's opening fence, or `null` for indented blocks.
  final String? closingFenceLine;

  /// Offset inside [markdown] strictly inside the code body (after the marker
  /// line), used for truncation-inside-fence-body edits.
  final int bodyTruncateOffset;
}

final class _GeneratedDocument {
  const _GeneratedDocument({
    required this.source,
    required this.expectedBlocks,
    required this.fragments,
    required this.fragmentStartOffsets,
  });

  final String source;
  final List<_ExpectedCodeBlock> expectedBlocks;
  final List<_GeneratedFragment> fragments;
  final List<int> fragmentStartOffsets;
}

const List<String> _languages = <String>['mermaid', 'dart', 'txt', ''];
const List<String> _alertMarkers = <String>[
  '[!NOTE]',
  '[!TIP]',
  '[!IMPORTANT]',
  '[!WARNING]',
  '[!CAUTION]',
];

_GeneratedFragment _generateFragment(
  math.Random rng, {
  required int index,
  required _FragmentKind kind,
  required bool closed,
  required bool isLast,
}) {
  final String marker = 'MARKER_$index';
  final String fenceChar = rng.nextBool() ? '`' : '~';
  final int openLen = 3 + rng.nextInt(3); // 3..5
  final int closeLen = openLen + rng.nextInt(2); // openLen..openLen+1
  final String openFence = fenceChar * openLen;
  final String closeFence = fenceChar * closeLen;
  final String openIndent = ' ' * rng.nextInt(4); // 0..3
  final String closeIndent = ' ' * rng.nextInt(4); // 0..3
  final String trailingCloseWs = rng.nextBool() ? '  \t' : '';
  final String lang = _languages[rng.nextInt(_languages.length)];
  final String info = lang.isEmpty ? '' : '$lang meta$index';
  final int bodyLineCount = 1 + rng.nextInt(3);

  List<String> buildBodyLines({required bool allowNestedQuoteBackticks}) {
    final List<String> lines = <String>[
      if (lang == 'mermaid') 'flowchart TD',
      '  $marker --> node_$index',
    ];
    for (int i = 1; i < bodyLineCount; i++) {
      if (allowNestedQuoteBackticks && i == 1) {
        lines.add('> ```');
      } else {
        lines.add('  step_${index}_$i');
      }
    }
    return lines;
  }

  switch (kind) {
    case _FragmentKind.topLevelIndented:
      final StringBuffer buf = StringBuffer();
      buf.write('    $marker\n');
      final int truncateOffset = buf.length;
      buf.write('    indented_line_$index\n');
      buf.write('\nAfter indented $index.\n');
      return _GeneratedFragment(
        markdown: buf.toString(),
        expectedBlock: _ExpectedCodeBlock(
          marker: marker,
          isFenced: false,
          isFenceClosed: true,
          containerKind: kind,
        ),
        closingFenceLine: null,
        bodyTruncateOffset: truncateOffset,
      );

    case _FragmentKind.topLevelFenced:
      // Top-level unclosed fence can only appear as the final fragment.
      final bool effectiveClosed = isLast ? closed : true;
      final List<String> body = buildBodyLines(
        allowNestedQuoteBackticks: false,
      );
      final StringBuffer buf = StringBuffer();
      buf.write('$openIndent$openFence$info\n');
      buf.write('${body.first}\n');
      if (body.length > 1) {
        buf.write('${body[1]}\n');
      }
      final int truncateOffset = buf.length;
      for (int i = 2; i < body.length; i++) {
        buf.write('${body[i]}\n');
      }
      final String closingLine = '$closeIndent$closeFence$trailingCloseWs\n';
      if (effectiveClosed) {
        buf.write(closingLine);
        buf.write('\nAfter top $index.\n');
      }
      return _GeneratedFragment(
        markdown: buf.toString(),
        expectedBlock: _ExpectedCodeBlock(
          marker: marker,
          isFenced: true,
          isFenceClosed: effectiveClosed,
          containerKind: kind,
        ),
        closingFenceLine: closingLine,
        bodyTruncateOffset: truncateOffset,
      );

    case _FragmentKind.blockQuote:
      final String quoteLead = ' ' * rng.nextInt(4); // 0..3 leading spaces
      final String prefix = '$quoteLead> ';
      final List<String> body = buildBodyLines(allowNestedQuoteBackticks: true);
      final StringBuffer buf = StringBuffer();
      buf.write('$prefix$openIndent$openFence$info\n');
      buf.write('$prefix${body.first}\n');
      if (body.length > 1) {
        buf.write('$prefix${body[1]}\n');
      }
      final int truncateOffset = buf.length;
      for (int i = 2; i < body.length; i++) {
        buf.write('$prefix${body[i]}\n');
      }
      final String closingLine =
          '$prefix$closeIndent$closeFence$trailingCloseWs\n';
      if (closed) {
        buf.write(closingLine);
      }
      if (!isLast || closed) {
        buf.write('\nAfter quote $index.\n');
      }
      return _GeneratedFragment(
        markdown: buf.toString(),
        expectedBlock: _ExpectedCodeBlock(
          marker: marker,
          isFenced: true,
          isFenceClosed: closed,
          containerKind: kind,
        ),
        closingFenceLine: closingLine,
        bodyTruncateOffset: truncateOffset,
      );

    case _FragmentKind.listItem:
      final bool ordered = rng.nextBool();
      final String itemMarker = ordered ? '1. ' : '- ';
      final String itemIndent = ordered ? '   ' : '  ';
      final List<String> body = buildBodyLines(
        allowNestedQuoteBackticks: false,
      );
      final StringBuffer buf = StringBuffer();
      buf.write('${itemMarker}Item lead $index\n\n');
      buf.write('$itemIndent$openIndent$openFence$info\n');
      buf.write('$itemIndent${body.first}\n');
      if (body.length > 1) {
        buf.write('$itemIndent${body[1]}\n');
      }
      final int truncateOffset = buf.length;
      for (int i = 2; i < body.length; i++) {
        buf.write('$itemIndent${body[i]}\n');
      }
      final String closingLine =
          '$itemIndent$closeIndent$closeFence$trailingCloseWs\n';
      if (closed) {
        buf.write(closingLine);
      }
      if (!isLast || closed) {
        // Non-indented paragraph cleanly terminates the list item container.
        buf.write('\nAfter list $index.\n');
      }
      return _GeneratedFragment(
        markdown: buf.toString(),
        expectedBlock: _ExpectedCodeBlock(
          marker: marker,
          isFenced: true,
          isFenceClosed: closed,
          containerKind: kind,
        ),
        closingFenceLine: closingLine,
        bodyTruncateOffset: truncateOffset,
      );

    case _FragmentKind.alert:
      final String alertTag = _alertMarkers[rng.nextInt(_alertMarkers.length)];
      final List<String> body = buildBodyLines(allowNestedQuoteBackticks: true);
      final StringBuffer buf = StringBuffer();
      buf.write('> $alertTag\n');
      buf.write('> $openIndent$openFence$info\n');
      buf.write('> ${body.first}\n');
      if (body.length > 1) {
        buf.write('> ${body[1]}\n');
      }
      final int truncateOffset = buf.length;
      for (int i = 2; i < body.length; i++) {
        buf.write('> ${body[i]}\n');
      }
      final String closingLine = '> $closeIndent$closeFence$trailingCloseWs\n';
      if (closed) {
        buf.write(closingLine);
      }
      if (!isLast || closed) {
        buf.write('\nAfter alert $index.\n');
      }
      return _GeneratedFragment(
        markdown: buf.toString(),
        expectedBlock: _ExpectedCodeBlock(
          marker: marker,
          isFenced: true,
          isFenceClosed: closed,
          containerKind: kind,
        ),
        closingFenceLine: closingLine,
        bodyTruncateOffset: truncateOffset,
      );

    case _FragmentKind.detailsWithBlankLines:
      final List<String> body = buildBodyLines(
        allowNestedQuoteBackticks: !closed,
      );
      final StringBuffer buf = StringBuffer();
      buf.write('<details>\n<summary>Section $index</summary>\n\n');
      final String closingLine;
      final int truncateOffset;
      if (closed) {
        // Closed fence placed directly inside <details> with blank lines.
        buf.write('$openIndent$openFence$info\n');
        buf.write('${body.first}\n');
        if (body.length > 1) {
          buf.write('${body[1]}\n');
        }
        truncateOffset = buf.length;
        for (int i = 2; i < body.length; i++) {
          buf.write('${body[i]}\n');
        }
        closingLine = '$closeIndent$closeFence$trailingCloseWs\n';
        buf.write(closingLine);
        buf.write('\n</details>\n\nAfter details $index.\n');
      } else {
        // Unclosed fence inside a blockquote within <details> so the blank line
        // closes the blockquote before </details> without swallowing </details>.
        buf.write('> $openIndent$openFence$info\n');
        buf.write('> ${body.first}\n');
        if (body.length > 1) {
          buf.write('> ${body[1]}\n');
        }
        truncateOffset = buf.length;
        for (int i = 2; i < body.length; i++) {
          buf.write('> ${body[i]}\n');
        }
        closingLine = '> $closeIndent$closeFence$trailingCloseWs\n';
        buf.write('\n</details>\n\nAfter details $index.\n');
      }
      return _GeneratedFragment(
        markdown: buf.toString(),
        expectedBlock: _ExpectedCodeBlock(
          marker: marker,
          isFenced: true,
          isFenceClosed: closed,
          containerKind: kind,
        ),
        closingFenceLine: closingLine,
        bodyTruncateOffset: truncateOffset,
      );

    case _FragmentKind.footnoteDefinition:
      final List<String> body = buildBodyLines(
        allowNestedQuoteBackticks: false,
      );
      final StringBuffer buf = StringBuffer();
      buf.write('[^fn$index]:\n');
      buf.write('    $openIndent$openFence$info\n');
      buf.write('    ${body.first}\n');
      if (body.length > 1) {
        buf.write('    ${body[1]}\n');
      }
      final int truncateOffset = buf.length;
      for (int i = 2; i < body.length; i++) {
        buf.write('    ${body[i]}\n');
      }
      final String closingLine =
          '    $closeIndent$closeFence$trailingCloseWs\n';
      if (closed) {
        buf.write(closingLine);
      }
      if (!isLast || closed) {
        // Non-indented paragraph cleanly exits the 4-space footnote body.
        buf.write('\nAfter footnote $index.\n');
      }
      return _GeneratedFragment(
        markdown: buf.toString(),
        expectedBlock: _ExpectedCodeBlock(
          marker: marker,
          isFenced: true,
          isFenceClosed: closed,
          containerKind: kind,
        ),
        closingFenceLine: closingLine,
        bodyTruncateOffset: truncateOffset,
      );
  }
}

_GeneratedDocument _generateDocument(
  math.Random rng, {
  required int docIndex,
  bool? forceLastUnclosed,
  bool allowBom = true,
  bool allowCrlf = true,
}) {
  final int fragmentCount = 2 + rng.nextInt(5); // 2..6 fragments
  final List<_FragmentKind> kinds = <_FragmentKind>[];
  final List<int> footnoteIndices = <int>[];
  for (int i = 0; i < fragmentCount; i++) {
    final _FragmentKind kind =
        _FragmentKind.values[rng.nextInt(_FragmentKind.values.length)];
    kinds.add(kind);
    if (kind == _FragmentKind.footnoteDefinition) {
      footnoteIndices.add(i);
    }
  }

  final StringBuffer sourceBuf = StringBuffer();
  if (allowBom && rng.nextInt(5) == 0) {
    sourceBuf.write('\uFEFF');
  }
  sourceBuf.write('# Generated doc $docIndex');
  // Cite a shuffled subset of footnote definitions out of source order so
  // FootnoteSectionNode citation order differs from source offset order while
  // leaving some footnote definitions uncited in doc.footnotes.
  if (footnoteIndices.isNotEmpty) {
    final List<int> shuffled = List<int>.of(footnoteIndices)..shuffle(rng);
    final int citeCount = rng.nextInt(shuffled.length + 1);
    for (int i = 0; i < citeCount; i++) {
      sourceBuf.write(' ref[^fn${shuffled[i]}]');
    }
  }
  sourceBuf.write('\n\n');

  final List<_GeneratedFragment> fragments = <_GeneratedFragment>[];
  final List<_ExpectedCodeBlock> expectedBlocks = <_ExpectedCodeBlock>[];
  final List<int> fragmentStartOffsets = <int>[];

  for (int i = 0; i < fragmentCount; i++) {
    final bool isLast = i == fragmentCount - 1;
    final bool closed = (isLast && forceLastUnclosed != null)
        ? !forceLastUnclosed
        : rng.nextBool();
    final _GeneratedFragment fragment = _generateFragment(
      rng,
      index: i,
      kind: kinds[i],
      closed: closed,
      isLast: isLast,
    );
    fragmentStartOffsets.add(sourceBuf.length);
    sourceBuf.write(fragment.markdown);
    if (!isLast) {
      sourceBuf.write('\n');
    }
    fragments.add(fragment);
    expectedBlocks.add(fragment.expectedBlock);
  }

  String source = sourceBuf.toString();
  if (allowCrlf && rng.nextInt(4) == 0) {
    source = source.replaceAll('\n', '\r\n');
  }

  return _GeneratedDocument(
    source: source,
    expectedBlocks: expectedBlocks,
    fragments: fragments,
    fragmentStartOffsets: fragmentStartOffsets,
  );
}

void _assertMatchesGeneratorOracle(
  MarkdownDocument doc,
  List<_ExpectedCodeBlock> expected, {
  required String context,
}) {
  final List<CodeBlockNode> actual = _collectCodeBlocksInSourceOrder(doc);
  expect(
    actual.length,
    expected.length,
    reason: '$context: code block count mismatch',
  );
  for (int i = 0; i < expected.length; i++) {
    final CodeBlockNode node = actual[i];
    final _ExpectedCodeBlock exp = expected[i];
    expect(
      node.literal,
      contains(exp.marker),
      reason: '$context[$i] (${exp.containerKind}): wrong block matched',
    );
    expect(
      node.isFenced,
      exp.isFenced,
      reason: '$context[$i] (${exp.containerKind}): isFenced mismatch',
    );
    expect(
      node.isFenceClosed,
      exp.isFenceClosed,
      reason: '$context[$i] (${exp.containerKind}): isFenceClosed mismatch',
    );
  }
}

void _assertCodeBlocksMatchReference(
  MarkdownDocument actualDoc,
  MarkdownDocument referenceDoc, {
  required String context,
}) {
  final List<CodeBlockNode> actual = _collectCodeBlocksInSourceOrder(actualDoc);
  final List<CodeBlockNode> reference = _collectCodeBlocksInSourceOrder(
    referenceDoc,
  );
  expect(actual.length, reference.length, reason: '$context: count mismatch');
  for (int i = 0; i < reference.length; i++) {
    expect(
      actual[i].isFenced,
      reference[i].isFenced,
      reason: '$context[$i]: isFenced mismatch vs full parse',
    );
    expect(
      actual[i].isFenceClosed,
      reference[i].isFenceClosed,
      reason: '$context[$i]: isFenceClosed mismatch vs full parse',
    );
    expect(
      actual[i].literal,
      reference[i].literal,
      reason: '$context[$i]: literal mismatch vs full parse',
    );
    expect(
      actual[i].span,
      reference[i].span,
      reason: '$context[$i]: span mismatch vs full parse',
    );
  }
}

void main() {
  const MarkdownEngine engine = MarkdownEngine();
  const IncrementalMarkdownParser incremental = IncrementalMarkdownParser();

  group('CodeBlockNode.isFenceClosed contract, hash & reconciliation', () {
    test(
      'closed and indented CodeBlockNodes keep base contentHash while unclosed flips contentHash, equality, and reconcileBlockIds identity',
      () {
        // Mutations that fail this test:
        // 1. Omit `if (!isFenceClosed) { h = _hashCombine(h, 1); }` in
        //    `CodeBlockNode._computeContentHash` or `a.isFenceClosed == b.isFenceClosed`
        //    in `_blockFieldsContentEqual` (`ast.dart`).
        // 2. Omit `isFenceClosed` from `CodeBlockNode.operator ==` or `shiftSpan`
        //    or `rebindMatchedBlock` or `rebindBlockIdsWithAllocator`.
        const String openSrc = 'Lead\n\n```mermaid\nflowchart TD\n  A --> B\n';
        const String closedSrc =
            'Lead\n\n```mermaid\nflowchart TD\n  A --> B\n```\n';

        final MarkdownDocument openDoc = engine.parse(openSrc);
        final MarkdownDocument closedDoc = engine.parse(closedSrc);
        final CodeBlockNode openNode = openDoc.blocks[1] as CodeBlockNode;
        final CodeBlockNode closedNode = closedDoc.blocks[1] as CodeBlockNode;

        expect(openNode.literal, equals(closedNode.literal));
        expect(openNode.info, equals(closedNode.info));
        expect(openNode.language, equals(closedNode.language));
        expect(openNode.isFenced, isTrue);
        expect(closedNode.isFenced, isTrue);
        expect(openNode.isFenceClosed, isFalse);
        expect(closedNode.isFenceClosed, isTrue);
        expect(openNode.contentHash, isNot(equals(closedNode.contentHash)));
        expect(
          const CodeBlockNode(
            blockId: 'b-1',
            literal: 'x\n',
            info: 'dart',
            language: 'dart',
            isFenced: true,
            isFenceClosed: false,
          ),
          isNot(
            equals(
              const CodeBlockNode(
                blockId: 'b-1',
                literal: 'x\n',
                info: 'dart',
                language: 'dart',
                isFenced: true,
                isFenceClosed: true,
              ),
            ),
          ),
        );

        // reconcileBlockIds where ONLY the closing fence differs (identical literal).
        final MarkdownDocument reconciled = reconcileBlockIds(
          openDoc,
          closedDoc,
        );
        final CodeBlockNode recNode = reconciled.blocks[1] as CodeBlockNode;
        expect(recNode.isFenceClosed, isTrue);
        expect(
          identical(recNode.contentIdentity, openNode.contentIdentity),
          isFalse,
        );

        // Closing the fence via parseIncremental also yields a fresh contentIdentity.
        final MarkdownDocument incClosed = incremental
            .parseIncremental(closedSrc, previousDocument: openDoc)
            .document;
        final CodeBlockNode incNode = incClosed.blocks[1] as CodeBlockNode;
        expect(incNode.isFenceClosed, isTrue);
        expect(
          identical(incNode.contentIdentity, openNode.contentIdentity),
          isFalse,
        );

        // Shifting an unclosed fence preserves isFenceClosed == false and contentIdentity.
        final CodeBlockNode shiftedOpen = openNode.shiftSpan(10, 2);
        expect(shiftedOpen.isFenceClosed, isFalse);
        expect(
          identical(shiftedOpen.contentIdentity, openNode.contentIdentity),
          isTrue,
        );

        // reconcileBlockIds on a shifted unclosed fence preserves isFenceClosed == false
        // through rebindMatchedBlock, and unmatched unclosed fence preserves it through
        // rebindBlockIdsWithAllocator.
        final MarkdownDocument shiftedOpenDoc = engine.parse(
          'Prep\n\n$openSrc',
        );
        final MarkdownDocument recShifted = reconcileBlockIds(
          openDoc,
          shiftedOpenDoc,
        );
        final CodeBlockNode recShiftedCode =
            recShifted.blocks[2] as CodeBlockNode;
        expect(recShiftedCode.blockId, equals(openNode.blockId));
        expect(recShiftedCode.isFenceClosed, isFalse);
        expect(
          identical(recShiftedCode.contentIdentity, openNode.contentIdentity),
          isTrue,
        );

        final MarkdownDocument unmatchedOpen = engine.parse(
          'Lead\n\n```dart\nbrandNew\n',
        );
        final MarkdownDocument recUnmatched = reconcileBlockIds(
          openDoc,
          unmatchedOpen,
        );
        final CodeBlockNode recUnmatchedCode =
            recUnmatched.blocks[1] as CodeBlockNode;
        expect(recUnmatchedCode.isFenceClosed, isFalse);
      },
    );

    test(
      'FallbackIdCarryOver preserves isFenceClosed == false on suffix-shifted unclosed fences',
      () {
        // Mutation that fails this test: omit `isFenceClosed: raw.isClosed` in
        // `_resolveCarriedBlock` (`inline_parser.dart:2008`).
        const String doc0Src =
            'Ref[^1]\n\n[^1]: first\n\n> ```mermaid\n> flowchart TD\n>   A --> B\n';
        const String doc1Src =
            'Ref[^1]\n\n[^1]: updated line 1\n    updated line 2\n\n> ```mermaid\n> flowchart TD\n>   A --> B\n';

        final MarkdownDocument doc0 = engine.parse(doc0Src);
        final BlockQuoteNode bq0 = doc0.blocks[1] as BlockQuoteNode;
        final CodeBlockNode code0 = bq0.children.single as CodeBlockNode;
        expect(code0.isFenceClosed, isFalse);

        final MarkdownDocument doc1 = incremental
            .parseIncremental(doc1Src, previousDocument: doc0)
            .document;
        final BlockQuoteNode bq1 = doc1.blocks[1] as BlockQuoteNode;
        final CodeBlockNode code1 = bq1.children.single as CodeBlockNode;
        expect(code1.blockId, equals(code0.blockId));
        expect(code1.span.startOffset, greaterThan(code0.span.startOffset));
        expect(code1.isFenceClosed, isFalse);
        expect(identical(code1.contentIdentity, code0.contentIdentity), isTrue);
      },
    );

    test(
      'table of edge cases: container exit, nested quote backticks, deep indents, BOM, CRLF, and details swallowing',
      () {
        // Mutation that fails this test: set `tip.isClosed = true` on container
        // exit or EOF in `_closeStackDownTo`, or omit `isFenceClosed: raw.isClosed`
        // in `_resolveBlockFresh`.
        final List<({String name, String source, List<bool> expectedClosed})>
        cases = <({String name, String source, List<bool> expectedClosed})>[
          (
            name: 'blockquote exit without closing fence',
            source: '> ```mermaid\n> A\n\nOutside\n',
            expectedClosed: <bool>[false],
          ),
          (
            name: 'list item exit without closing fence',
            source: '- ```mermaid\n  A\n- Next\n',
            expectedClosed: <bool>[false],
          ),
          (
            name: 'alert exit without closing fence',
            source: '> [!NOTE]\n> ```mermaid\n> A\n\nOutside\n',
            expectedClosed: <bool>[false],
          ),
          (
            name: 'details with inner blockquote unclosed fence',
            source:
                '<details>\n<summary>S</summary>\n\n> ```mermaid\n> A\n\n</details>\n',
            expectedClosed: <bool>[false],
          ),
          (
            name: 'details unclosed fence swallowing </details>',
            source:
                '<details>\n<summary>S</summary>\n\n```mermaid\nA\n</details>\n',
            expectedClosed: <bool>[false],
          ),
          (
            name: 'footnote exit without closing fence',
            source: 'Cite[^1]\n\n[^1]:\n    ```mermaid\n    A\n\nOutside\n',
            expectedClosed: <bool>[false],
          ),
          (
            name: 'nested > > ``` literal line inside single blockquote',
            source: '> ```mermaid\n> > ```\n',
            expectedClosed: <bool>[false],
          ),
          (
            name: 'closed fence inside deep list indentation',
            source: '-   ```mermaid\n    A\n      ```\n',
            expectedClosed: <bool>[true],
          ),
          (
            name: 'closed fence inside deep footnote indentation',
            source: 'Cite[^1]\n\n[^1]:\n    ```mermaid\n    A\n      ```\n',
            expectedClosed: <bool>[true],
          ),
          (
            name: 'closing fence with trailing info text stays unclosed',
            source: '```mermaid\nA\n``` not-a-close\n',
            expectedClosed: <bool>[false],
          ),
          (
            name: 'shorter closing fence stays unclosed',
            source: '````mermaid\nA\n```\n',
            expectedClosed: <bool>[false],
          ),
          (
            name: 'tilde fence closed by longer tilde fence with BOM and CRLF',
            source: '\uFEFF~~~mermaid\r\nA\r\n~~~~~\r\n',
            expectedClosed: <bool>[true],
          ),
          (
            name: 'indented code block defaults to isFenceClosed == true',
            source: 'Lead\n\n    indented()\n',
            expectedClosed: <bool>[true],
          ),
        ];

        for (final ({String name, String source, List<bool> expectedClosed}) c
            in cases) {
          final MarkdownDocument doc = engine.parse(c.source);
          final List<CodeBlockNode> codes = _collectCodeBlocksInSourceOrder(
            doc,
          );
          expect(
            codes.map((CodeBlockNode n) => n.isFenceClosed).toList(),
            equals(c.expectedClosed),
            reason: c.name,
          );
        }
      },
    );
  });

  group('Generator-driven closure oracle across parse, incremental & streaming', () {
    test(
      '120 generated multi-container documents match generator closure oracle under parse',
      () {
        // Mutation that fails this test: fail to propagate `raw.isClosed` in
        // `_resolveBlockFresh` or mark container-exited / EOF fences closed.
        final math.Random rng = math.Random(0xC105ED);
        for (int i = 0; i < 120; i++) {
          final _GeneratedDocument gen = _generateDocument(rng, docIndex: i);
          final MarkdownDocument doc = engine.parse(gen.source);
          _assertMatchesGeneratorOracle(
            doc,
            gen.expectedBlocks,
            context: 'parse doc#$i',
          );
        }
      },
    );

    test(
      'generated documents match generator oracle under parseIncremental (truncate body, append closing fence, prepend text)',
      () {
        // Mutations that fail this test:
        // 1. Omit `isFenceClosed` in `CodeBlockNode.shiftSpan` or
        //    `rebindMatchedBlock` (prepended text flips unclosed fences to true).
        // 2. Omit `isFenceClosed` from `_blockFieldsContentEqual` or
        //    `_computeContentHash` (appending closing fence keeps stale contentIdentity).
        final math.Random rng = math.Random(0xED17C105);
        for (int i = 0; i < 60; i++) {
          // Use LF-only for clean fragment-offset splicing.
          final _GeneratedDocument gen = _generateDocument(
            rng,
            docIndex: i,
            forceLastUnclosed: i.isEven,
            allowBom: i % 5 == 0,
            allowCrlf: false,
          );
          final MarkdownDocument baseDoc = engine.parse(gen.source);
          _assertMatchesGeneratorOracle(
            baseDoc,
            gen.expectedBlocks,
            context: 'inc base#$i',
          );

          // Edit 1: Insert text before the first block (exercises shiftSpan /
          // rebindMatchedBlock across every fenced and indented block).
          final bool hadBom = gen.source.startsWith('\uFEFF');
          final String bodyWithoutBom = hadBom
              ? gen.source.substring(1)
              : gen.source;
          final String prependedSrc =
              '${hadBom ? '\uFEFF' : ''}Prepended lead $i.\n\n$bodyWithoutBom';
          final MarkdownDocument prependedDoc = incremental
              .parseIncremental(prependedSrc, previousDocument: baseDoc)
              .document;
          _assertMatchesGeneratorOracle(
            prependedDoc,
            gen.expectedBlocks,
            context: 'inc prepend#$i',
          );
          _assertCodeBlocksMatchReference(
            prependedDoc,
            engine.parse(prependedSrc),
            context: 'inc prepend ref#$i',
          );

          // Edit 2: Truncate inside a randomly chosen fenced fragment's body.
          final List<int> fencedIndices = <int>[
            for (int f = 0; f < gen.fragments.length; f++)
              if (gen.fragments[f].expectedBlock.isFenced) f,
          ];
          if (fencedIndices.isNotEmpty) {
            final int targetIdx =
                fencedIndices[rng.nextInt(fencedIndices.length)];
            final int cutOffset =
                gen.fragmentStartOffsets[targetIdx] +
                gen.fragments[targetIdx].bodyTruncateOffset;
            final String truncatedSrc = gen.source.substring(0, cutOffset);
            final List<_ExpectedCodeBlock> truncatedExpected =
                <_ExpectedCodeBlock>[
                  for (int f = 0; f < targetIdx; f++) gen.expectedBlocks[f],
                  _ExpectedCodeBlock(
                    marker: gen.expectedBlocks[targetIdx].marker,
                    isFenced: true,
                    isFenceClosed: false,
                    containerKind: gen.expectedBlocks[targetIdx].containerKind,
                  ),
                ];
            final MarkdownDocument truncatedDoc = incremental
                .parseIncremental(truncatedSrc, previousDocument: baseDoc)
                .document;
            _assertMatchesGeneratorOracle(
              truncatedDoc,
              truncatedExpected,
              context: 'inc truncate#$i(frag=$targetIdx)',
            );
            _assertCodeBlocksMatchReference(
              truncatedDoc,
              engine.parse(truncatedSrc),
              context: 'inc truncate ref#$i(frag=$targetIdx)',
            );

            // Edit 3: Append the matching closing fence line onto the truncated
            // unclosed fence, flipping isFenceClosed false -> true.
            final String closeLine = gen.fragments[targetIdx].closingFenceLine!;
            final String reclosedSrc = '$truncatedSrc$closeLine';
            final List<_ExpectedCodeBlock> reclosedExpected =
                <_ExpectedCodeBlock>[
                  for (int f = 0; f < targetIdx; f++) gen.expectedBlocks[f],
                  _ExpectedCodeBlock(
                    marker: gen.expectedBlocks[targetIdx].marker,
                    isFenced: true,
                    isFenceClosed: true,
                    containerKind: gen.expectedBlocks[targetIdx].containerKind,
                  ),
                ];
            final MarkdownDocument reclosedDoc = incremental
                .parseIncremental(reclosedSrc, previousDocument: truncatedDoc)
                .document;
            _assertMatchesGeneratorOracle(
              reclosedDoc,
              reclosedExpected,
              context: 'inc reclose#$i(frag=$targetIdx)',
            );
            _assertCodeBlocksMatchReference(
              reclosedDoc,
              engine.parse(reclosedSrc),
              context: 'inc reclose ref#$i(frag=$targetIdx)',
            );

            final CodeBlockNode beforeClose = _collectCodeBlocksInSourceOrder(
              truncatedDoc,
            ).last;
            final CodeBlockNode afterClose = _collectCodeBlocksInSourceOrder(
              reclosedDoc,
            ).last;
            expect(beforeClose.isFenceClosed, isFalse);
            expect(afterClose.isFenceClosed, isTrue);
            expect(
              identical(
                afterClose.contentIdentity,
                beforeClose.contentIdentity,
              ),
              isFalse,
              reason:
                  'inc reclose#$i: closing fence must yield fresh contentIdentity',
            );
          }
        }
      },
    );

    test(
      'generated documents and 1-code-unit edge streams match oracle and full parse on every chunk',
      () {
        // Mutations that fail this test:
        // 1. Omit `isFenceClosed: false` in `StreamingMarkdownController._tryFastOpenCodeAppend`
        //    (`streaming.dart:1731`).
        // 2. Flip `tip.isClosed = true` on container exit (`> ```mermaid\n> A\n > ```\n`
        //    oscillates false -> true -> false on 1-code-unit chunks).
        final math.Random rng = math.Random(0x57BEA3);

        // Dedicated 1-code-unit stream verifying zero false->true->false
        // oscillation across `'\n'`, `' '`, `'>'`, `' ```\n'`.
        const String oneByteQuoteSrc = '> ```mermaid\n> A\n > ```\n';
        final StreamingMarkdownController quoteStream =
            StreamingMarkdownController();
        bool sawClosed = false;
        for (int i = 0; i < oneByteQuoteSrc.length; i++) {
          final MarkdownDocument snap = quoteStream.append(
            oneByteQuoteSrc.substring(i, i + 1),
          );
          final MarkdownDocument ref = engine.parse(quoteStream.buffer);
          _assertCodeBlocksMatchReference(
            snap,
            ref,
            context: '1-byte quote chunk#$i',
          );
          final List<CodeBlockNode> codes = _collectCodeBlocksInSourceOrder(
            snap,
          );
          if (codes.isNotEmpty) {
            if (sawClosed) {
              expect(
                codes.single.isFenceClosed,
                isTrue,
                reason: 'isFenceClosed must not oscillate true -> false',
              );
            }
            if (codes.single.isFenceClosed) {
              sawClosed = true;
            }
          }
        }
        final MarkdownDocument finishedQuote = quoteStream.finish();
        expect(
          _collectCodeBlocksInSourceOrder(finishedQuote).single.isFenceClosed,
          isTrue,
        );
        quoteStream.dispose();

        // Dedicated top-level open-code fast-path stream (`_tryFastOpenCodeAppend`)
        // plus link-definition cold-fallback stream.
        const List<String> fastCodeChunks = <String>[
          '```mermaid\n',
          'flowchart TD\n',
          '  A --> B\n',
          '  B --> C\n',
        ];
        final StreamingMarkdownController fastStream =
            StreamingMarkdownController();
        for (int i = 0; i < fastCodeChunks.length; i++) {
          final MarkdownDocument snap = fastStream.append(fastCodeChunks[i]);
          final CodeBlockNode node = snap.blocks.single as CodeBlockNode;
          expect(
            node.isFenceClosed,
            isFalse,
            reason: 'fast open code chunk#$i must keep isFenceClosed == false',
          );
          _assertCodeBlocksMatchReference(
            snap,
            engine.parse(fastStream.buffer),
            context: 'fast open code chunk#$i',
          );
        }
        final MarkdownDocument fastClosed = fastStream.append('```\n');
        expect(
          (fastClosed.blocks.single as CodeBlockNode).isFenceClosed,
          isTrue,
        );
        fastStream.dispose();

        // 40 randomized multi-container documents streamed in random chunk
        // sizes (1..17 code units), checking every intermediate snapshot
        // against full parse and finish() against the generator oracle.
        for (int i = 0; i < 40; i++) {
          final _GeneratedDocument gen = _generateDocument(rng, docIndex: i);
          final String source = i % 7 == 0
              ? '[def]: https://example.com\n\n${gen.source}'
              : gen.source;
          final StreamingMarkdownController ctrl =
              StreamingMarkdownController();
          int pos = 0;
          int chunkIdx = 0;
          while (pos < source.length) {
            final int size = 1 + rng.nextInt(17);
            final int end = math.min(source.length, pos + size);
            final MarkdownDocument snap = ctrl.append(
              source.substring(pos, end),
            );
            _assertCodeBlocksMatchReference(
              snap,
              engine.parse(ctrl.buffer),
              context: 'stream doc#$i chunk#$chunkIdx',
            );
            pos = end;
            chunkIdx++;
          }
          final MarkdownDocument done = ctrl.finish();
          _assertMatchesGeneratorOracle(
            done,
            gen.expectedBlocks,
            context: 'stream finish doc#$i',
          );
          _assertCodeBlocksMatchReference(
            done,
            engine.parse(ctrl.buffer),
            context: 'stream finish ref doc#$i',
          );
          ctrl.dispose();
        }
      },
    );
  });
}
