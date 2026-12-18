import 'dart:math';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/streaming.dart';
import 'package:test/test.dart';

import 'support/streamed_table_oracle.dart';

enum _CallKind {
  append,
  postFinishAppend,
  replaceText,
  finish,
  repeatedFinish,
  reset,
}

bool _sameBlockAst(
  MarkdownBlockNode a,
  MarkdownBlockNode b,
  HtmlRenderer htmlRenderer,
) {
  if (a.runtimeType != b.runtimeType ||
      a.span != b.span ||
      a.contentHash != b.contentHash ||
      a.toPlainText() != b.toPlainText() ||
      htmlRenderer.render(<MarkdownBlockNode>[a]) !=
          htmlRenderer.render(<MarkdownBlockNode>[b])) {
    return false;
  }
  if (a is ListNode && b is ListNode) {
    if (a.ordered != b.ordered ||
        a.start != b.start ||
        a.tight != b.tight ||
        a.delimiter != b.delimiter ||
        a.items.length != b.items.length) {
      return false;
    }
    for (int i = 0; i < a.items.length; i++) {
      if (!_sameListItemAst(a.items[i], b.items[i], htmlRenderer)) {
        return false;
      }
    }
  } else if (a is BlockQuoteNode && b is BlockQuoteNode) {
    if (a.children.length != b.children.length) {
      return false;
    }
    for (int i = 0; i < a.children.length; i++) {
      if (!_sameBlockAst(a.children[i], b.children[i], htmlRenderer)) {
        return false;
      }
    }
  } else if (a is AlertNode && b is AlertNode) {
    if (a.kind != b.kind ||
        a.title != b.title ||
        a.children.length != b.children.length) {
      return false;
    }
    for (int i = 0; i < a.children.length; i++) {
      if (!_sameBlockAst(a.children[i], b.children[i], htmlRenderer)) {
        return false;
      }
    }
  } else if (a is DetailsBlockNode && b is DetailsBlockNode) {
    if (a.initiallyOpen != b.initiallyOpen ||
        a.children.length != b.children.length) {
      return false;
    }
    for (int i = 0; i < a.children.length; i++) {
      if (!_sameBlockAst(a.children[i], b.children[i], htmlRenderer)) {
        return false;
      }
    }
  } else if (a is FigureBlockNode && b is FigureBlockNode) {
    if (a.children.length != b.children.length) {
      return false;
    }
    for (int i = 0; i < a.children.length; i++) {
      if (!_sameBlockAst(a.children[i], b.children[i], htmlRenderer)) {
        return false;
      }
    }
  } else if (a is AlignedBlockNode && b is AlignedBlockNode) {
    if (a.alignment != b.alignment || a.children.length != b.children.length) {
      return false;
    }
    for (int i = 0; i < a.children.length; i++) {
      if (!_sameBlockAst(a.children[i], b.children[i], htmlRenderer)) {
        return false;
      }
    }
  }
  return true;
}

bool _sameListItemAst(
  ListItemNode a,
  ListItemNode b,
  HtmlRenderer htmlRenderer,
) {
  if (a.span != b.span ||
      a.taskState != b.taskState ||
      a.contentHash != b.contentHash ||
      a.toPlainText() != b.toPlainText() ||
      htmlRenderer.render(<MarkdownBlockNode>[a]) !=
          htmlRenderer.render(<MarkdownBlockNode>[b]) ||
      a.children.length != b.children.length) {
    return false;
  }
  for (int i = 0; i < a.children.length; i++) {
    if (!_sameBlockAst(a.children[i], b.children[i], htmlRenderer)) {
      return false;
    }
  }
  return true;
}

String _generateCliffList(Random rng) {
  final StringBuffer sb = StringBuffer();
  final bool ordered = rng.nextBool();
  final int startNum = ordered ? (1 + rng.nextInt(5)) : 1;
  final String bullet = const <String>['-', '*', '+'][rng.nextInt(3)];
  final int count = rng.nextInt(8) == 0 ? 200 : (6 + rng.nextInt(24));
  for (int i = 0; i < count; i++) {
    final String marker = ordered ? '${startNum + i}.' : bullet;
    final int shape = rng.nextInt(14);
    if (shape == 0) {
      sb.write('$marker [x] task $i with **bold**\n');
    } else if (shape == 1) {
      sb.write('$marker [ ] open task $i\n  continuation line $i\n');
    } else if (shape == 2) {
      sb.write('$marker \$\$ x_$i = $i \$\$\n');
    } else if (shape == 3) {
      sb.write('$marker \$\$ a_$i\n  b_$i\n  \$\$\n');
    } else if (shape == 4) {
      sb.write('$marker outer $i\n  * sub a\n  * sub b\n');
    } else if (shape == 5 && i + 1 < count) {
      sb.write('$marker loose item $i\n\n');
    } else if (shape == 6) {
      sb.write('$marker # Heading item $i\n');
    } else if (shape == 7 && i + 1 < count) {
      // Lazy $$ line at column 0 inside a list item, with a closer arriving
      // after later sibling items.
      final String nextMarker = ordered ? '${startNum + i + 1}.' : bullet;
      final String lead = rng.nextBool()
          ? '$marker item $i\n'
          : '$marker > q $i\n';
      final String openLine = rng.nextBool() ? '\$\$ y_$i\n' : '\$\$y_$i\n';
      final String sibLine = rng.nextBool()
          ? '$nextMarker sib $i\n'
          : '$nextMarker\n';
      sb.write('$lead$openLine$sibLine\$\$\n');
      i++;
    } else if (shape == 8 && i + 1 < count) {
      // Lazy \[ line at column 0 inside a list item, with a closer arriving
      // after a later sibling item.
      final String nextMarker = ordered ? '${startNum + i + 1}.' : bullet;
      final String openLine = rng.nextBool() ? '\\[\n' : '\\[ y_$i\n';
      final String sibLine = rng.nextBool()
          ? '$nextMarker sib $i\n'
          : '$nextMarker\n';
      sb.write('$marker item $i\n$openLine$sibLine\\]\n');
      i++;
    } else if (shape == 9 && i + 1 < count) {
      // Table inside a list item followed by an item with >= 5 spaces after
      // its marker.
      final String pad = ' ' * (marker.length + 1);
      final String nextMarker = ordered ? '${startNum + i + 1}.' : bullet;
      final String spaces = ' ' * (5 + rng.nextInt(4));
      sb.write(
        '$marker a_$i | b_$i\n$pad--- | ---\n$nextMarker${spaces}ind_$i\n',
      );
      i++;
    } else if (shape == 10 && i + 1 < count) {
      // Whitespace-only line (U+00A0, U+2003, \v, \f) directly before a table
      // delimiter row inside a list item, followed by a sibling item.
      const List<String> nonBlankWs = <String>['\u00A0', '\u2003', '\v', '\f'];
      final String ws = nonBlankWs[rng.nextInt(nonBlankWs.length)];
      final String pad = ' ' * (marker.length + 1);
      final String nextMarker = ordered ? '${startNum + i + 1}.' : bullet;
      final String lead = rng.nextBool()
          ? '$marker lead_$i\n$pad| a_$i | b_$i |\n'
          : '$marker | a_$i | b_$i |\n';
      final String delimTail = rng.nextInt(4) == 0 ? ' x' : '';
      sb.write(
        '$lead$pad$ws\n$pad| --- | --- |$delimTail\n$nextMarker sib_$i\n',
      );
      i++;
    } else {
      sb.write('$marker item $i text `code`\n');
    }
  }
  return sb.toString();
}

String _generateCliffDocument(Random rng) {
  final StringBuffer sb = StringBuffer();
  final int openerRoll = rng.nextInt(8);
  if (openerRoll == 0) {
    sb.write('---\ntitle: doc\n---\n');
  } else if (openerRoll == 1) {
    sb.write('---\ntitle: unclosed\n\n');
  } else if (openerRoll == 2) {
    sb.write('+++\ntitle = "toml"\n\n');
  } else if (openerRoll == 3) {
    sb.write('---\n  \n');
  }

  final int blocks = 3 + rng.nextInt(8);
  for (int b = 0; b < blocks; b++) {
    final String gap = switch (rng.nextInt(8)) {
      0 => '',
      1 => '\n',
      2 => '  \n',
      3 => ' \t \n\n',
      4 => '\u00A0\n',
      5 => '\u2003\n',
      6 => '\n\u00A0\n',
      _ => '\n\n',
    };
    switch (rng.nextInt(22)) {
      case 0:
        sb.write('# Heading $b\nIntro without blank line $b.\n$gap');
      case 1:
        sb.write('## Code Intro $b\n```dart\nfinal int v$b = $b;\n```\n$gap');
      case 2:
        sb.write(
          'Table lead $b\n| A | B |\n| --- | :---: |\n| 1 | 2 |\n| 3 | 4 |\n$gap',
        );
      case 3:
        sb.write('\$\$ x_$b + y_$b \$\$\n$gap');
      case 4:
        sb.write('\$\$ m_$b\nrow 2\n\$\$\n$gap');
      case 5:
        sb.write('\\[\nb_$b = 1\n\\]\n$gap');
      case 6:
        sb.write('\$\$ unclosed_$b\n# Interrupt $b\n$gap');
      case 7:
        sb.write(
          '<details>\n<summary>Sum $b</summary>\n\nInner $b\n\n</details>\n$gap',
        );
      case 8:
        sb.write(
          '<figure>\n<img src="https://example.com/$b.png">\n</figure>\n$gap',
        );
      case 9:
        sb.write('${_generateCliffList(rng)}$gap');
      case 10:
        // Paragraph followed by a split table whose header would open another
        // block from a fresh root (4-space indent, != 1 ordered marker, empty
        // bullet, Type 7 HTML tag, or leading link definition).
        final String splitTable = switch (rng.nextInt(5)) {
          0 => 'Para $b\n    | A | B |\n| --- | --- |\n| 1 | 2 |\n',
          1 =>
            'Para $b\n${2 + rng.nextInt(8)}. a | b\n| --- | --- |\n| 1 | 2 |\n',
          2 =>
            'Para $b\n${const <String>['+', '-', '*'][rng.nextInt(3)]}\n| --- |\n| 1 |\n',
          3 => 'Para $b\n<span>\n| --- |\n| 1 |\n',
          _ => 'Para $b\n[ref$b]: /u\n| --- |\n| 1 |\n',
        };
        sb.write('$splitTable$gap');
      case 11:
        // Table inside a quote, alert, or list item followed by 4-space indent.
        final String containerTable = switch (rng.nextInt(3)) {
          0 => '> | X | Y |\n> | - | - |\n    indented quote $b\n',
          1 => '> [!NOTE]\n> | X | Y |\n> | - | - |\n    indented alert $b\n',
          _ => '100.  | X | Y |\n      | - | - |\n    indented item $b\n',
        };
        sb.write('$containerTable$gap');
      case 12:
        // Top-level table (including at maxTableRows) followed by 4-space
        // indent or container-prefixed 4-space indent.
        final String tailLine = switch (rng.nextInt(3)) {
          0 => '    indented after table $b\n',
          1 => '>     indented in quote $b\n',
          _ => '-     indented in list $b\n',
        };
        sb.write('| X | Y |\n| - | - |\n| 1 | 2 |\n$tailLine$gap');
      case 13:
        // Loose or tight list followed by non-ASCII whitespace lines.
        final String wsLine = rng.nextBool() ? '\u00A0\n' : '\u2003\n';
        sb.write('- a $b\n\n- # Heading $b\n$wsLine$gap');
      case 14:
        // Paragraph followed by non-ASCII whitespace lines.
        final String wsLine = rng.nextBool() ? '\u00A0\n' : '\u2003\n';
        sb.write('Paragraph $b line one.\n$wsLine$gap');
      case 15:
        final String wsLine = rng.nextBool() ? '\n\u00A0\n' : '\n\u2003\n';
        sb.write('- item a $b\n- item b $b$wsLine$gap');
      case 16:
        // Lazy $$ and \[ lines at column 0 inside list items, with a closer
        // arriving after subsequent items.
        final String lazyListMath = switch (rng.nextInt(6)) {
          0 => '- a $b\n\$\$ y_$b\n- b $b\n\$\$\n',
          1 => '- a $b\n\$\$y_$b\n-\n\$\$\n',
          2 => '- a $b\n\\[\n-\n\\]\n',
          3 => '- a $b\n\\[ y_$b\n- b $b\n\\]\n',
          4 => '1. a $b\n\$\$ y_$b\n2. b $b\n3. c $b\n\$\$\n',
          _ => '- > a $b\n\$\$ y_$b\n- b $b\n\$\$\n',
        };
        sb.write('$lazyListMath$gap');
      case 17:
        // Table inside a list item followed by a sibling item whose marker has
        // 5 or more spaces after it.
        final String spaces = ' ' * (5 + rng.nextInt(4));
        final String tableList = switch (rng.nextInt(4)) {
          0 => '- a|b\n  -|-\n-${spaces}4_$b\n',
          1 => '* a|b\n  -|-\n*${spaces}4_$b\n*\n',
          2 => '1. | x | y |\n   | - | - |\n2.${spaces}ind_$b\n3. next $b\n',
          _ => '  - a|b\n    -|-\n  -${spaces}4_$b\n  - next $b\n',
        };
        sb.write('$tableList$gap');
      case 18:
        // Math whose body holds a fence, a fence opener ending in $$, or a \]
        // or $$ inside ~~~ (both confirmed and unconfirmed on the final line).
        final String tail = rng.nextBool() ? '' : 'y';
        final String fencedMath = switch (rng.nextInt(6)) {
          0 => '\$\$y_$b\n```\$\$\n```\n\$\$$tail\n',
          1 => '\\[\n~~~\n\\]\n~~~\n\\]$tail\n',
          2 => '\$\$y_$b\n~~~\n\$\$\n~~~\n\$\$$tail\n',
          3 => '\$\$y_$b\n```\na = $b\n```\n\$\$$tail\n',
          4 => '\$\$y_$b\n~~~\$\$\n~~~ a\n~~~\n# Next $b\n\$\$$tail\n',
          _ => '\$\$y_$b\n```\$\$\n- b $b\n- c $b\n```\n\$\$$tail\n',
        };
        sb.write('$fencedMath$gap');
      case 19:
        // Whitespace-only lines of U+00A0, U+2003, \v, and \f directly before
        // table delimiter rows, inside and outside quotes and list items.
        const List<String> nonBlankWs = <String>[
          '\u00A0',
          '\u2003',
          '\v',
          '\f',
        ];
        final String ws = nonBlankWs[rng.nextInt(nonBlankWs.length)];
        final String delimTail = rng.nextInt(4) == 0 ? ' x' : '';
        final String wsTable = switch (rng.nextInt(7)) {
          0 => 'Hello $b\n| a | b |\n$ws\n| --- | --- |$delimTail\n',
          1 => 'x_$b\na\n$ws\n|-$delimTail\n',
          2 => '> # H $b\n| a | b |\n$ws\n| --- | --- |$delimTail\n',
          3 => '> Lead $b\n> | a | b |\n> $ws\n> | --- | --- |$delimTail\n',
          4 => '> | a | b |\n> $ws\n> | --- | --- |$delimTail\n',
          5 =>
            '- Lead $b\n  | a | b |\n  $ws\n  | --- | --- |$delimTail\n- Next $b\n',
          _ => '- | a | b |\n  $ws\n  | --- | --- |$delimTail\n- Next $b\n',
        };
        sb.write('$wsTable$gap');
      case 20:
        // Multi-line tables (top-level, after headings/quotes, and in lists)
        // whose delimiter rows are targeted by delimiter-boundary splits.
        final String delimTail = rng.nextInt(4) == 0 ? ' x' : '';
        final String splitDelimTable = switch (rng.nextInt(5)) {
          0 =>
            'Intro $b\n| c1 | c2 |\n| :--- | ---: |$delimTail\n| v1 | v2 |\n',
          1 => '# Pre $b\nLead $b\n| a | b |\n| --- | --- |$delimTail\n',
          2 => '> # QH $b\n| a | b |\n| --- | --- |$delimTail\n# After $b\n',
          3 => '- z $b\n- a $b\n- | x | y |\n  | - | - |$delimTail\n- d $b\n',
          _ => 'x\na\n\u00A0\n|-$delimTail\n# Next $b\n',
        };
        sb.write('$splitDelimTable$gap');
      default:
        sb.write('> Quote $b line 1\n> line 2\n$gap');
    }
  }

  if (openerRoll == 1 && rng.nextBool()) {
    sb.write('---\n\nAfter yaml closer.\n');
  } else if (openerRoll == 2 && rng.nextBool()) {
    sb.write('+++\n\nAfter toml closer.\n');
  }

  String doc = sb.toString();
  final int ending = rng.nextInt(5);
  if (ending == 1) {
    doc = doc.replaceAll('\n', '\r\n');
  } else if (ending == 2) {
    doc = doc.replaceAll('\n', '\r');
  }
  return doc;
}

bool _looksLikeTableDelimiterLineStart(String text, int lineStart) {
  int i = lineStart;
  final int len = text.length;
  while (i < len) {
    final int cu = text.codeUnitAt(i);
    if (cu == 0x20 || cu == 0x09 || cu == 0x3E) {
      i++;
    } else {
      break;
    }
  }
  if (i >= len) {
    return false;
  }
  final int first = text.codeUnitAt(i);
  if (first != 0x7C && first != 0x2D && first != 0x3A) {
    return false;
  }
  int lineEnd = i;
  bool sawDash = false;
  while (lineEnd < len) {
    final int cu = text.codeUnitAt(lineEnd);
    if (cu == 0x0A || cu == 0x0D) {
      break;
    }
    if (cu == 0x2D) {
      sawDash = true;
    }
    lineEnd++;
  }
  return sawDash;
}

List<String> _splitRandomChunks(String text, Random rng, int splitIndex) {
  if (text.isEmpty) {
    return const <String>[];
  }
  final List<String> out = <String>[];
  int cursor = 0;
  while (cursor < text.length) {
    final int maxStep = splitIndex == 0 ? 4 : (splitIndex == 1 ? 16 : 64);
    final int step = 1 + rng.nextInt(maxStep);
    int next = cursor + step < text.length ? cursor + step : text.length;
    if (splitIndex >= 1 && rng.nextBool()) {
      if (_looksLikeTableDelimiterLineStart(text, cursor)) {
        // Sometimes end the chunk on the unterminated delimiter row before its
        // line ending or trailing suffix so confirmation/reversion arrives in
        // the next chunk.
        int eol = cursor;
        while (eol < next) {
          final int cu = text.codeUnitAt(eol);
          if (cu == 0x0A || cu == 0x0D) {
            break;
          }
          eol++;
        }
        if (eol > cursor && eol < next) {
          int cut = eol;
          if (cut >= cursor + 2 &&
              text.codeUnitAt(cut - 1) == 0x78 &&
              text.codeUnitAt(cut - 2) == 0x20) {
            cut -= 2;
          }
          if (cut > cursor) {
            next = cut;
          }
        }
      } else {
        // Cut immediately before a table delimiter row so the delimiter row
        // arrives in a later chunk.
        for (int p = cursor; p + 1 < next; p++) {
          if (text.codeUnitAt(p) == 0x0A &&
              _looksLikeTableDelimiterLineStart(text, p + 1)) {
            next = p + 1;
            break;
          }
        }
      }
    }
    out.add(text.substring(cursor, next));
    cursor = next;
  }
  return out;
}

void main() {
  // The streamed tail reads the script rule through the same resolver
  // options a full parse does, and an options change has no incremental
  // path to take, so each chunk's document equals a full parse of the
  // buffer it holds.
  test('spaced and tight script spans stream as a full parse reads them', () {
    const String source =
        'Single-tilde ~a phrase~ and ~**marked**~ alongside double-tilde '
        '~~struck text~~.\n\n'
        'Caret x^2^, spaced ^a b^, bracketed x^[1]^, and undefined footnote '
        '[^missing]^2^.\n\n'
        '^a b^c^ and ^*a b*^ end\n';
    for (final MarkdownOptions options in <MarkdownOptions>[
      const MarkdownOptions(),
      const MarkdownOptions.extended(),
      const MarkdownOptions.github().copyWith(
        subscript: true,
        superscript: true,
      ),
    ]) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      for (final int size in <int>[1, 2, 5, 13, source.length]) {
        final StreamingMarkdownController c = StreamingMarkdownController(
          engine: engine,
        );
        for (int i = 0; i < source.length; i += size) {
          c.append(source.substring(i, min(i + size, source.length)));
          final MarkdownDocument full = engine.parse(c.buffer);
          expect(
            sameContent(c.currentDocument, full),
            isTrue,
            reason: 'chunk $size at ${c.buffer.length} under $options',
          );
        }
        final MarkdownDocument finished = c.finish();
        expect(
          finishedDocumentDifference(finished, engine.parse(source)),
          isEmpty,
          reason: 'chunk $size under $options',
        );
        expect(finished.toHtml(), isNot(contains('<sup>a b</sup>')));
        expect(finished.toHtml(), contains('<del>a phrase</del>'));
      }
    }
  });

  test(
    'randomized mid-stream settled-prefix and frozen-item oracle across 1,500 documents x 3 splits',
    () {
      final List<MarkdownOptions> optionsPool = <MarkdownOptions>[
        const MarkdownOptions(),
        const MarkdownOptions.gfm(),
        const MarkdownOptions.commonMark(),
        const MarkdownOptions(frontmatter: false),
        const MarkdownOptions(definitionLists: false),
        const MarkdownOptions(
          budgets: MarkdownBudgets(maxBlocks: 18, maxTokens: 45),
        ),
        const MarkdownOptions(budgets: MarkdownBudgets(maxTableRows: 1)),
      ];

      final Random rng = Random(20261202);
      final StreamOracleTally tally = StreamOracleTally();

      for (int docIdx = 0; docIdx < 1500; docIdx++) {
        final MarkdownOptions options =
            optionsPool[docIdx % optionsPool.length];
        final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
        final HtmlRenderer htmlRenderer = HtmlRenderer(options: options);
        final String baseDoc = (docIdx % 5 == 0)
            ? randomOracleDocument(rng)
            : _generateCliffDocument(rng);
        if (baseDoc.isEmpty) {
          continue;
        }

        for (int split = 0; split < 3; split++) {
          final List<String> chunks = _splitRandomChunks(baseDoc, rng, split);
          final StreamingMarkdownController c = StreamingMarkdownController(
            engine: engine,
          );

          _CallKind activeCall = _CallKind.append;
          int restartsBeforeCall = 0;
          int definitionDiscardsBeforeCall = 0;
          int prevPrefix = 0;
          bool hadSettledInEpoch = false;
          // The first node seen at each settled index, and the first item
          // seen at each frozen position, in the current epoch. Every frame
          // must hold these same objects, which by transitivity is identity
          // across all frames of the epoch, and the anchors alone go to the
          // final full-parse comparison.
          final List<MarkdownBlockNode> epochSettled = <MarkdownBlockNode>[];
          final List<ListItemNode> epochFrozen = <ListItemNode>[];
          int epochFrozenIdx = -1;

          c.addListener(() {
            final int prefix = c.settledPrefixBlockCount;
            final List<MarkdownBlockNode> settledSnap =
                List<MarkdownBlockNode>.of(c.settledBlocks);
            expect(settledSnap.length, prefix);
            final List<MarkdownBlockNode> docBlocks = c.currentDocument.blocks;
            for (int k = 0; k < prefix; k++) {
              expect(identical(docBlocks[k], settledSnap[k]), isTrue);
            }

            // A definition changed what a settled block or frozen item read.
            final bool enteredDefs =
                debugStreamingDefinitionDiscards > definitionDiscardsBeforeCall;
            final bool restarted = debugStreamingRestarts > restartsBeforeCall;
            // The document is the full parse of a buffer whose unterminated
            // last line closes the frontmatter opener: it holds the
            // frontmatter alone, and the settled blocks and frozen items
            // kept for the line as text come back when it turns to text.
            final bool closedOnLastLine = debugStreamingEndsOnFrontmatterCloser(
              c,
            );
            final bool allowedDiscardCause =
                activeCall == _CallKind.reset ||
                activeCall == _CallKind.replaceText ||
                activeCall == _CallKind.postFinishAppend ||
                activeCall == _CallKind.repeatedFinish ||
                enteredDefs ||
                restarted ||
                closedOnLastLine;

            final bool isDiscardSignal = prefix == 0 && prevPrefix > 0;
            final int frozenCount =
                (!isDiscardSignal && !c.isFinished && !closedOnLastLine)
                ? debugFrozenListItemCount(c)
                : 0;

            if (isDiscardSignal && hadSettledInEpoch) {
              expect(
                allowedDiscardCause,
                isTrue,
                reason:
                    'unexpected settled discard on doc=$docIdx split=$split call=$activeCall',
              );
              epochSettled.clear();
              epochFrozen.clear();
              epochFrozenIdx = -1;
              hadSettledInEpoch = false;
            }

            // Frozen items vanished while their list is still the first active
            // block: only a lifecycle call or a restart may do that.
            final bool frozenClearedInActiveList =
                frozenCount == 0 &&
                epochFrozenIdx >= prefix &&
                prefix == prevPrefix &&
                !c.isFinished;
            if (!isDiscardSignal &&
                (activeCall == _CallKind.reset ||
                    activeCall == _CallKind.replaceText ||
                    enteredDefs ||
                    restarted ||
                    frozenClearedInActiveList)) {
              if (frozenClearedInActiveList) {
                expect(
                  allowedDiscardCause,
                  isTrue,
                  reason:
                      'unexpected frozen-item clear on doc=$docIdx split=$split call=$activeCall',
                );
              }
              epochFrozen.clear();
              epochFrozenIdx = -1;
            }

            List<ListItemNode> frozenSnap = const <ListItemNode>[];
            int frozenBlockIdx = -1;
            if (frozenCount > 0 && prefix < docBlocks.length) {
              final MarkdownBlockNode activeFirst = docBlocks[prefix];
              expect(activeFirst, isA<ListNode>());
              final List<ListItemNode> items = (activeFirst as ListNode).items;
              expect(items.length, greaterThanOrEqualTo(frozenCount));
              frozenSnap = items.sublist(0, frozenCount);
              frozenBlockIdx = prefix;
            }

            if (prefix > 0) {
              hadSettledInEpoch = true;
            }

            // Settled blocks stay identical to the epoch's anchors.
            for (int k = 0; k < prefix; k++) {
              if (k < epochSettled.length) {
                expect(
                  identical(settledSnap[k], epochSettled[k]),
                  isTrue,
                  reason: 'settled identity lost at k=$k doc=$docIdx',
                );
              } else {
                epochSettled.add(settledSnap[k]);
              }
            }

            // Frozen items stay identical to the epoch's anchors, while the
            // list is active and in the frame where it settles.
            if (epochFrozenIdx >= 0 &&
                epochFrozenIdx < docBlocks.length &&
                docBlocks[epochFrozenIdx] is ListNode) {
              final List<ListItemNode> curItems =
                  (docBlocks[epochFrozenIdx] as ListNode).items;
              expect(
                curItems.length,
                greaterThanOrEqualTo(epochFrozen.length),
                reason: 'frozen items shrank at doc=$docIdx split=$split',
              );
              for (int j = 0; j < epochFrozen.length; j++) {
                expect(
                  identical(curItems[j], epochFrozen[j]),
                  isTrue,
                  reason:
                      'frozen item identity lost at j=$j doc=$docIdx split=$split',
                );
              }
            }
            if (frozenSnap.isNotEmpty) {
              if (epochFrozenIdx >= 0 && epochFrozenIdx != frozenBlockIdx) {
                // Items of a later list froze in the frame where the list
                // holding the anchors settled; the check above compared that
                // settled list with the anchors, so a new epoch starts here.
                expect(
                  frozenBlockIdx,
                  greaterThan(epochFrozenIdx),
                  reason:
                      'frozen items moved to another list before theirs settled at doc=$docIdx split=$split',
                );
                epochFrozen.clear();
              }
              epochFrozenIdx = frozenBlockIdx;
              for (int j = epochFrozen.length; j < frozenSnap.length; j++) {
                epochFrozen.add(frozenSnap[j]);
              }
            }

            // The list holding the frozen items settled into the prefix. The
            // check above compared its items with the frozen anchors, and the
            // settled anchors cover it from here on.
            if (frozenCount == 0 &&
                epochFrozenIdx >= 0 &&
                prefix > epochFrozenIdx) {
              epochFrozen.clear();
              epochFrozenIdx = -1;
            }

            prevPrefix = prefix;
          });

          void runCall(_CallKind kind, void Function() fn) {
            activeCall = kind;
            restartsBeforeCall = debugStreamingRestarts;
            definitionDiscardsBeforeCall = debugStreamingDefinitionDiscards;
            fn();
          }

          debugResetStreamingCounters();
          final int lifecycle = (docIdx + split) % 8;
          if (lifecycle == 1 && chunks.length >= 3) {
            final int cut = chunks.length >> 1;
            for (int i = 0; i < cut; i++) {
              runCall(_CallKind.append, () => c.append(chunks[i]));
            }
            runCall(_CallKind.reset, c.reset);
            for (final String ch in chunks) {
              runCall(_CallKind.append, () => c.append(ch));
            }
          } else if (lifecycle == 2 && chunks.length >= 3) {
            final int cut = chunks.length >> 1;
            for (int i = 0; i < cut; i++) {
              runCall(_CallKind.append, () => c.append(chunks[i]));
            }
            final String prefixText = chunks.sublist(0, cut).join();
            runCall(_CallKind.replaceText, () => c.replaceText(prefixText));
            for (int i = cut; i < chunks.length; i++) {
              runCall(_CallKind.append, () => c.append(chunks[i]));
            }
          } else if (lifecycle == 3 && chunks.length >= 3) {
            final int cut = chunks.length >> 1;
            for (int i = 0; i < cut; i++) {
              runCall(_CallKind.append, () => c.append(chunks[i]));
            }
            runCall(_CallKind.finish, c.finish);
            for (int i = cut; i < chunks.length; i++) {
              runCall(
                i == cut ? _CallKind.postFinishAppend : _CallKind.append,
                () => c.append(chunks[i]),
              );
            }
          } else {
            for (final String ch in chunks) {
              runCall(_CallKind.append, () => c.append(ch));
            }
          }

          MarkdownDocument finished = c.currentDocument;
          runCall(_CallKind.finish, () {
            finished = c.finish();
          });
          if (lifecycle == 4) {
            runCall(_CallKind.repeatedFinish, () {
              finished = c.finish();
            });
          }

          final String finalBuffer = c.buffer;
          final MarkdownDocument full = engine.parse(finalBuffer);

          // Every settled block and frozen item of the final epoch matches
          // the full parse.
          expect(
            epochSettled.length,
            lessThanOrEqualTo(full.blocks.length),
            reason: 'doc=$docIdx split=$split prefix exceeded full.blocks',
          );
          for (int k = 0; k < epochSettled.length; k++) {
            expect(
              _sameBlockAst(epochSettled[k], full.blocks[k], htmlRenderer),
              isTrue,
              reason:
                  'settled block $k diverged from full parse at doc=$docIdx split=$split',
            );
          }
          if (epochFrozen.isNotEmpty) {
            expect(epochFrozenIdx, lessThan(full.blocks.length));
            expect(full.blocks[epochFrozenIdx], isA<ListNode>());
            final ListNode fullList = full.blocks[epochFrozenIdx] as ListNode;
            expect(
              fullList.items.length,
              greaterThanOrEqualTo(epochFrozen.length),
            );
            for (int j = 0; j < epochFrozen.length; j++) {
              expect(
                _sameListItemAst(
                  epochFrozen[j],
                  fullList.items[j],
                  htmlRenderer,
                ),
                isTrue,
                reason:
                    'frozen list item $j diverged from full parse at doc=$docIdx split=$split',
              );
            }
          }

          checkStreamedDocument(
            tally,
            engine,
            finished,
            finalBuffer,
            rng,
            1,
            'doc=$docIdx split=$split lifecycle=$lifecycle src="${escapeForReport(finalBuffer)}"',
          );
          expect(tally.failures, isEmpty, reason: tally.failures.join('\n'));
        }
      }
      expect(tally.failures, isEmpty, reason: tally.failures.join('\n'));
    },
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
