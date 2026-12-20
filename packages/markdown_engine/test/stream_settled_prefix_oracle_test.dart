import 'dart:math';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/streaming.dart';
import 'package:test/test.dart';

import 'support/chunks.dart';
import 'support/streamed_table_oracle.dart';

enum _CallKind {
  append,
  postFinishAppend,
  replaceText,
  finish,
  repeatedFinish,
  reset,
}

/// Chunkings the randomized oracle streams after its seeded documents, each
/// under its options with plain appends, for paths a seeded split reaches
/// only by chance.
final List<({MarkdownOptions options, List<String> chunks})> _pinnedChunkings =
    <({MarkdownOptions options, List<String> chunks})>[
      // The definition completes the reference of the settled paragraph,
      // whose run is written in place, then changes its destination: each
      // append announces the block written in place through the discard pair.
      (
        options: const MarkdownOptions(),
        chunks: <String>[
          'Para [ref] x\n\n## T\n\n',
          '[ref]',
          ': ht',
          'tp://e.com\n\n',
        ],
      ),
    ];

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

/// The two GitHub presets, under which every parse reads raw HTML and the
/// Markdown around it as one HTML5 document.
final List<(String, MarkdownEngine)> _githubEngines =
    <(String, MarkdownEngine)>[
      ('file', MarkdownEngine(defaultOptions: MarkdownOptions.github())),
      (
        'comment',
        MarkdownEngine(defaultOptions: MarkdownOptions.githubComment()),
      ),
    ];

String _kindsOf(MarkdownDocument d) =>
    d.blocks.map((MarkdownBlockNode b) => b.runtimeType.toString()).join(',');

String _shown(String s) => s.replaceAll('\n', r'\n');

/// [text] in [count] chunks of about equal length.
List<String> _equalChunks(String text, int count) {
  final int size = (text.length + count - 1) ~/ count;
  return <String>[
    for (int i = 0; i < text.length; i += size)
      text.substring(i, i + size < text.length ? i + size : text.length),
  ];
}

/// Streams [chunks] under [engine], expecting every published document and
/// the finished one to equal a full parse of the buffer, the settled prefix
/// never to pass the published blocks, and each settled fold-layer node to
/// keep its identity in every later document and to equal the node of the
/// finished stream's full parse at its index: a node settles only once
/// nothing after it can change it. Returns the settled prefix after each
/// append.
List<int> _expectFoldStream(
  MarkdownEngine engine,
  List<String> chunks,
  String why,
) {
  final StreamingMarkdownController c = StreamingMarkdownController(
    engine: engine,
  );
  final List<MarkdownBlockNode> anchors = <MarkdownBlockNode>[];
  final List<int> prefixes = <int>[];
  void check(MarkdownDocument d, String at) {
    final MarkdownDocument full = engine.parse(c.buffer);
    final String reason = '$why at ${_shown(c.buffer)} ($at)';
    expect(_kindsOf(d), _kindsOf(full), reason: reason);
    expect(d.toHtml(), full.toHtml(), reason: reason);
    final int prefix = c.settledPrefixBlockCount;
    expect(prefix, lessThanOrEqualTo(d.blocks.length), reason: reason);
    expect(c.settledBlocks, hasLength(prefix), reason: reason);
    expect(c.activeBlocks, hasLength(d.blocks.length - prefix), reason: reason);
    for (int k = 0; k < prefix; k++) {
      expect(
        identical(d.blocks[k], c.settledBlocks[k]),
        isTrue,
        reason: reason,
      );
      if (k < anchors.length) {
        expect(
          identical(d.blocks[k], anchors[k]),
          isTrue,
          reason: '$reason: settled node $k replaced',
        );
      } else {
        anchors.add(d.blocks[k]);
      }
    }
  }

  for (int i = 0; i < chunks.length; i++) {
    check(c.append(chunks[i]), 'append #$i');
    prefixes.add(c.settledPrefixBlockCount);
  }
  final MarkdownDocument finished = c.finish();
  check(finished, 'finish');
  expect(c.settledPrefixBlockCount, finished.blocks.length, reason: why);
  final MarkdownDocument full = engine.parse(c.buffer);
  for (int k = 0; k < anchors.length; k++) {
    final MarkdownBlockNode settled = anchors[k];
    final MarkdownBlockNode node = full.blocks[k];
    final String reason = '$why: settled node $k';
    expect(settled.runtimeType, node.runtimeType, reason: reason);
    expect(settled.span, node.span, reason: reason);
    expect(settled.toPlainText(), node.toPlainText(), reason: reason);
    expect(settled.contentHash, node.contentHash, reason: reason);
  }
  return prefixes;
}

/// A document under a stray `<b>`, or the start tag [open]: the element
/// stays open to the end, so every later block is fed to the one run it
/// opens, each its own mapped node with the element in its inherited
/// context, or with none where the sanitizer unwraps it.
String _strayBoldDocument({int sections = 3, String open = '<b>'}) {
  final StringBuffer out = StringBuffer('$open\n\n');
  for (int i = 0; i < sections; i++) {
    out
      ..write('## Section $i\n\n')
      ..write('Paragraph $i with *emphasis*, `code` and a [link](/x$i).\n\n')
      ..write('- item $i\n- second $i\n\n')
      ..write('```\ncode $i\n```\n\n')
      ..write('| a | b |\n| - | - |\n| $i | x |\n\n')
      ..write('> quote $i\n\n');
  }
  return out.toString();
}

/// A `<div>` across blank lines over [inside] one-line paragraphs, then
/// `</div>` and [after] paragraphs.
String _divDocument(int inside, int after) {
  final StringBuffer out = StringBuffer('<div>\n\n');
  for (int i = 0; i < inside; i++) {
    out.write('Inside $i.\n\n');
  }
  out.write('</div>\n\n');
  for (int i = 0; i < after; i++) {
    out.write('After $i.\n\n');
  }
  return out.toString();
}

/// [text] in chunks of one block each: a chunk ends after each blank line.
List<String> _blockChunks(String text) => <String>[
  for (final String block in text.split('\n\n'))
    if (block.isNotEmpty) '$block\n\n',
];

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

      const int seededDocuments = 1500;
      for (
        int docIdx = 0;
        docIdx < seededDocuments + _pinnedChunkings.length;
        docIdx++
      ) {
        // The pinned chunkings run after the seeded documents, so the seeded
        // draws are the same with or without them.
        final ({MarkdownOptions options, List<String> chunks})? pinned =
            docIdx < seededDocuments
            ? null
            : _pinnedChunkings[docIdx - seededDocuments];
        final MarkdownOptions options =
            pinned?.options ?? optionsPool[docIdx % optionsPool.length];
        final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
        final HtmlRenderer htmlRenderer = HtmlRenderer(options: options);
        final String baseDoc = pinned != null
            ? pinned.chunks.join()
            : (docIdx % 5 == 0)
            ? randomOracleDocument(rng)
            : _generateCliffDocument(rng);
        if (baseDoc.isEmpty) {
          continue;
        }

        for (int split = 0; split < (pinned == null ? 3 : 1); split++) {
          final List<String> chunks =
              pinned?.chunks ?? splitRandomChunks(baseDoc, rng, split);
          final StreamingMarkdownController c = StreamingMarkdownController(
            engine: engine,
          );

          _CallKind activeCall = _CallKind.append;
          int restartsBeforeCall = 0;
          int definitionDiscardsBeforeCall = 0;
          int replacedRunsBeforeCall = 0;
          int prevPrefix = 0;
          // The kind and block id at each settled index when a discard pair
          // announced only settled runs a definition wrote in place: the
          // pair's second notification holds the same kinds and ids.
          List<(Type, String)>? keptInPlace;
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
            // A definition changed what a settled run read and the run was
            // written in place, its blocks keeping their kinds, spans and
            // block ids: the replacement is announced through the discard
            // pair.
            final bool writtenInPlace =
                debugStreamingReplacedRuns > replacedRunsBeforeCall;
            final bool discardsBlocks =
                activeCall == _CallKind.reset ||
                activeCall == _CallKind.replaceText ||
                activeCall == _CallKind.postFinishAppend ||
                activeCall == _CallKind.repeatedFinish ||
                enteredDefs ||
                restarted ||
                closedOnLastLine;
            final bool allowedDiscardCause = discardsBlocks || writtenInPlace;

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
              if (!discardsBlocks) {
                keptInPlace = <(Type, String)>[
                  for (final MarkdownBlockNode block in epochSettled)
                    (block.runtimeType, block.blockId),
                ];
              }
              epochSettled.clear();
              epochFrozen.clear();
              epochFrozenIdx = -1;
              hadSettledInEpoch = false;
            }

            final List<(Type, String)>? kept = keptInPlace;
            if (!isDiscardSignal && kept != null) {
              keptInPlace = null;
              expect(
                prefix,
                greaterThanOrEqualTo(kept.length),
                reason:
                    'a settled run written in place shrank the settled prefix on doc=$docIdx split=$split',
              );
              for (int k = 0; k < kept.length; k++) {
                expect(
                  (docBlocks[k].runtimeType, docBlocks[k].blockId),
                  kept[k],
                  reason:
                      'a settled block written in place changed its kind or block id at k=$k doc=$docIdx split=$split',
                );
              }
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
            replacedRunsBeforeCall = debugStreamingReplacedRuns;
            fn();
          }

          debugResetStreamingCounters();
          final int lifecycle = pinned != null ? 0 : (docIdx + split) % 8;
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

  // Under resolveHtml the stream folds its Markdown layer through the fold
  // cursor: the snapshot stored with the last settled block, from which
  // each chunk's tail is folded again. A fold-layer node settles once the
  // settled input closed it, and the settled prefix counts fold-layer nodes.
  group('the fold cursor', () {
    // Mutations: settle the fold-layer nodes the tail's fold closed rather
    // than those the settled input closed (the joins below and the
    // settled-node checks redden); settle Markdown-layer blocks by
    // fold-layer index (every case reddens).
    test('chunked appends equal a full parse and settle closed nodes', () {
      final List<(String, String)> sources = <(String, String)>[
        ('stray b', _strayBoldDocument(sections: 2)),
        ('div', _divDocument(4, 2)),
        ('open b in an item', '- <b>x\n- y\n- z\n\nAfter list.\n'),
        ('span join', '<span>\na</span>\n\n<span>\nb</span>\n\nend\n'),
        (
          'definition join',
          '<span>\na</span>\n\n[ref]: /x\n\n<span>\nb</span>\n\nend\n',
        ),
        ('open td', '<table><tr><td>\n\ncell\n\n- item\n\nmore\n'),
        ('details', '<details>\n\nbody\n\n</details>\n\nafter\n\nend\n'),
        ('para tags', 'Para <b>x\n\nnext\n\n| a<ul><li>x</li>\n\nend\n'),
      ];
      for (final (String name, MarkdownEngine engine) in _githubEngines) {
        for (final (String what, String source) in sources) {
          for (final List<String> chunks in <List<String>>[
            _blockChunks(source),
            _equalChunks(source, 7),
            _equalChunks(source, source.length ~/ 3),
          ]) {
            _expectFoldStream(
              engine,
              chunks,
              '$what ($name, ${chunks.length})',
            );
          }
        }
      }
    });

    // A stray `<b>` stays open to the end; each block under it is its own
    // mapped node, which settles once the next block settles. A stray `<u>`
    // or `<font>`, which the sanitizer unwraps, settles each block the same
    // way: the walk leaves the tree the run's snapshots describe as built.
    // Mutations: settle nothing a run holds (the prefix stays 0); let the
    // sanitizer's walk write the builder's tree (red: the `<u>` and
    // `<font>` documents after a resume differ from a full parse).
    test('a stray <b> stream settles each closed block', () {
      for (final String open in <String>['<b>', '<u>', '<font color="red">']) {
        final String source = _strayBoldDocument(sections: 4, open: open);
        for (final (String name, MarkdownEngine engine) in _githubEngines) {
          final List<int> prefixes = _expectFoldStream(
            engine,
            _equalChunks(source, 50),
            'stray $open in 50 chunks ($name)',
          );
          final int blocks = engine.parse(source).blocks.length;
          for (int i = 1; i < prefixes.length; i++) {
            expect(prefixes[i], greaterThanOrEqualTo(prefixes[i - 1]));
          }
          // Every block but the open one and the one the fold holds back
          // has settled before the last chunk arrives.
          expect(
            prefixes[prefixes.length - 2],
            greaterThan(blocks - 6),
            reason: '$open ($name)',
          );
          expect(prefixes.toSet().length, greaterThan(blocks ~/ 2));
          _expectFoldStream(engine, <String>[
            for (int i = 0; i < source.length; i++) source[i],
          ], 'stray $open by character ($name)');
        }
      }
    });

    // A `<div>` across blank lines is one aligned block holding the rest:
    // its node settles once `</div>` and a block after it settled, while
    // the blocks inside it settle in the Markdown layer and the tail stays
    // one block. Mutations: settle a container before its end tag settled
    // (red: the node is replaced); keep the blocks of an open fold-layer
    // node in the tail (red: the tail-parse probe).
    test('a div settles its aligned block after </div>, its tail bounded', () {
      final String source = _divDocument(40, 10);
      final List<String> chunks = _blockChunks(source);
      for (final (String name, MarkdownEngine engine) in _githubEngines) {
        debugResetStreamingCounters();
        final List<int> prefixes = _expectFoldStream(
          engine,
          chunks,
          'div ($name)',
        );
        // The chunks up to `</div>` and the one after it settle no node;
        // from then on the aligned block and each paragraph after it do.
        final int closeAt = chunks.indexOf('</div>\n\n');
        for (int i = 0; i <= closeAt; i++) {
          expect(prefixes[i], 0, reason: 'chunk $i ($name)');
        }
        expect(prefixes[closeAt + 1], 1, reason: name);
        expect(prefixes.last, 10, reason: name);
        // Each tail parse reads the blocks since the last cut: a bounded
        // multiple of the document, where a tail holding the div's content
        // reads it again on every chunk.
        expect(
          debugStreamingTailParseUnits,
          lessThan(4 * source.length),
          reason: name,
        );
      }
    });

    // The settled prefix counts fold-layer nodes: the aligned block counts
    // once for the 40 paragraphs it holds, and the prefix never passes the
    // published blocks. Mutation: count settled Markdown-layer blocks (red:
    // the prefix passes the settled nodes the controller lists).
    test('the settled prefix counts fold-layer nodes', () {
      final String source = _divDocument(40, 10);
      for (final (String name, MarkdownEngine engine) in _githubEngines) {
        final StreamingMarkdownController c = StreamingMarkdownController(
          engine: engine,
        );
        bool sawAligned = false;
        c.addListener(() {
          final int prefix = c.settledPrefixBlockCount;
          final List<MarkdownBlockNode> blocks = c.currentDocument.blocks;
          expect(prefix, lessThanOrEqualTo(blocks.length), reason: name);
          expect(c.settledBlockCount, prefix, reason: name);
          expect(c.settledBlocks, hasLength(prefix), reason: name);
          if (prefix > 0) {
            expect(blocks.first, isA<AlignedBlockNode>(), reason: name);
            expect(identical(c.settledBlocks.first, blocks.first), isTrue);
            sawAligned = true;
          }
        });
        for (final String chunk in _blockChunks(source)) {
          c.append(chunk);
        }
        expect(sawAligned, isTrue, reason: name);
        expect(c.settledPrefixBlockCount, 10, reason: name);
        expect(c.finish().blocks, hasLength(11), reason: name);
        expect(c.settledPrefixBlockCount, 11, reason: name);
      }
    });

    // replaceText that keeps the settled prefix unsettles a trailing list
    // that can reopen: the fold cursor rolls back to the snapshot stored
    // with the last block it keeps. Mutation: keep the cursor where it
    // stood (red: the fold goes on after the list it read before).
    test('replaceText after a settled <b> rolls the fold cursor back', () {
      for (final (String name, MarkdownEngine engine) in _githubEngines) {
        final StreamingMarkdownController c = StreamingMarkdownController(
          engine: engine,
        );
        for (final String chunk in <String>[
          '<b>\n\n',
          'p1\n\n',
          '- item\n\n',
          'p3',
        ]) {
          c.append(chunk);
        }
        expect(c.settledPrefixBlockCount, greaterThan(0), reason: name);
        void expectFull(MarkdownDocument d, String at) {
          final MarkdownDocument full = engine.parse(c.buffer);
          expect(_kindsOf(d), _kindsOf(full), reason: '$name $at');
          expect(d.toHtml(), full.toHtml(), reason: '$name $at');
        }

        expectFull(
          c.replaceText('<b>\n\np1\n\n- item\n\n- more\n\nq\n'),
          'replaceText',
        );
        expectFull(c.append('\nr\n\ns\n'), 'append');
        expectFull(c.finish(), 'finish');
      }
    });
  });
}
