// Invariants every line query answer and every rendered text must satisfy,
// on any document. Each check returns its failures as strings whose first
// word names the invariant, so a fuzz run can count failure classes.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/rendered_text.dart'
    show renderBlockPlainText, renderedTextRulesOf;

import 'line_oracle.dart' show blockChildren;

String _norm(String s) => s.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

/// The lines the line queries give [node] under parent [parent]: its
/// parse-time lines, except an alert body carried on in the marker
/// paragraph (one line later) and the first child of a definition carved
/// from a shared paragraph (bottom-aligned, the first one taking the term
/// lines).
(int, int) expectedEffectiveLines(
  MarkdownBlockNode? parent,
  MarkdownBlockNode node,
) {
  final int s = node.span.startLine;
  final int e = node.span.endLine;
  if (parent is AlertNode && s == parent.span.startLine) {
    return (s + 1, e);
  }
  if (parent is DefinitionListNode) {
    for (final DefinitionGroup g in parent.groups) {
      final List<List<MarkdownBlockNode>> defs = g.definitions;
      for (int j = 0; j < defs.length; j++) {
        if (defs[j].isEmpty || defs[j].first.blockId != node.blockId) {
          continue;
        }
        final SourceSpan span = defs[j].first.span;
        int first = j;
        while (first > 0 &&
            defs[first - 1].isNotEmpty &&
            defs[first - 1].first.span == span) {
          first--;
        }
        int last = j;
        while (last + 1 < defs.length &&
            defs[last + 1].isNotEmpty &&
            defs[last + 1].first.span == span) {
          last++;
        }
        final int m = last - first + 1;
        final int index = j - first + 1;
        final int end = e - m + index;
        return (index == 1 ? s : end, end);
      }
    }
  }
  return (s, e);
}

/// Whether [b] is of a type that holds no blocks.
bool _isLeafType(MarkdownBlockNode b) => switch (b) {
  FrontmatterNode() ||
  HeadingNode() ||
  ParagraphNode() ||
  CodeBlockNode() ||
  TableNode() ||
  ThematicBreakNode() ||
  HtmlBlockNode() ||
  MathBlockNode() => true,
  _ => false,
};

/// Every block of [doc] with its path from the top level.
List<List<MarkdownBlockNode>> allPaths(MarkdownDocument doc) {
  final List<List<MarkdownBlockNode>> out = <List<MarkdownBlockNode>>[];
  void walk(List<MarkdownBlockNode> path) {
    out.add(path);
    for (final MarkdownBlockNode c in blockChildren(path.last)) {
      walk(<MarkdownBlockNode>[...path, c]);
    }
  }

  for (final MarkdownBlockNode b in doc.blocks) {
    walk(<MarkdownBlockNode>[b]);
  }
  return out;
}

String _ids(List<MarkdownBlockNode> p) =>
    p.map((MarkdownBlockNode b) => '${b.runtimeType}#${b.blockId}').join(' > ');

/// The line-query invariants over every line of [doc].
List<String> lineInvariantFailures(MarkdownDocument doc, String label) {
  final List<String> out = <String>[];
  final List<String> lines = _norm(doc.source).split('\n');
  final int lineCount = lines.length;
  final List<MarkdownBlockNode> blocks = doc.blocks;

  // Effective lines of every block, and lineOf on its path. A line no leaf
  // block holds is a gap line.
  final List<bool> inLeaf = List<bool>.filled(lineCount + 2, false);
  for (final List<MarkdownBlockNode> path in allPaths(doc)) {
    final MarkdownBlockNode node = path.last;
    final MarkdownBlockNode? parent = path.length > 1
        ? path[path.length - 2]
        : null;
    final (int, int) want = expectedEffectiveLines(parent, node);
    if (want.$1 <= 0) {
      continue;
    }
    if (_isLeafType(node)) {
      for (int l = want.$1; l <= want.$2 && l <= lineCount; l++) {
        inLeaf[l] = true;
      }
    }
    final int a = doc.lineOf(path, 0);
    final int m = doc.lineOf(path, 0.5);
    final int b = doc.lineOf(path, 1);
    if ((a, b) != want) {
      out.add('effective-span $label ${_ids(path)} lineOf=($a,$b) want=$want');
    }
    if (!(a <= m && m <= b)) {
      out.add('lineOf-fraction $label ${_ids(path)} $a $m $b');
    }
  }

  List<MarkdownBlockNode>? previous;
  int previousKey = 0;
  for (int line = 1; line <= lineCount; line++) {
    final List<MarkdownBlockNode> p = doc.blockPathAtLine(line);
    if (blocks.isEmpty) {
      if (p.isNotEmpty) {
        out.add('path-valid $label L$line non-empty path on an empty document');
      }
      continue;
    }
    if (p.isEmpty) {
      out.add('path-valid $label L$line empty path');
      continue;
    }
    // Validity: each entry is a child of the one before.
    if (!blocks.any((MarkdownBlockNode b) => b.blockId == p.first.blockId)) {
      out.add(
        'path-valid $label L$line ${p.first.runtimeType} is not top level',
      );
    }
    for (int i = 1; i < p.length; i++) {
      if (!blockChildren(
        p[i - 1],
      ).any((MarkdownBlockNode c) => c.blockId == p[i].blockId)) {
        out.add('path-valid $label L$line ${_ids(p)} entry $i is not a child');
        break;
      }
    }
    final int start = doc.lineOf(p, 0);
    final int end = doc.lineOf(p, 1);
    if (!(start <= line && line <= end) && inLeaf[line]) {
      out.add(
        'contains $label L$line "${lines[line - 1]}" -> ${_ids(p)} lines $start-$end',
      );
    }
    // Round trip: p is a prefix of the path at its own first line.
    final List<MarkdownBlockNode> back = doc.blockPathAtLine(start);
    bool prefix = back.length >= p.length;
    for (int i = 0; prefix && i < p.length; i++) {
      prefix = back[i].blockId == p[i].blockId;
    }
    final bool otherFootnote =
        back.length > 1 &&
        p.first is! FootnoteSectionNode &&
        back.first is FootnoteSectionNode &&
        (p.length < 2 || p[1].blockId != back[1].blockId);
    if (!prefix && otherFootnote) {
      // A container whose first line is, or leads by the gap rule to, a
      // footnote definition it held: the footnote takes that line.
      out.add(
        '~round-trip-footnote-held $label L$line ${_ids(p)} at $start gives ${_ids(back)}',
      );
    } else if (!prefix) {
      out.add(
        'round-trip $label L$line ${_ids(p)} at $start gives ${_ids(back)}',
      );
    }
    // Order: the answer's first line does not go back as the line goes
    // forward, except when it returns to a container holding the previous
    // answer (a gap after a container's last child).
    if (previous != null && start < previousKey) {
      // Returning to a block whose lines enclose the previous answer: a gap
      // after a container's last child, or after a footnote definition the
      // container held.
      final int previousEnd = doc.lineOf(previous, 1);
      final bool encloses = start <= previousKey && end >= previousEnd;
      if (!encloses) {
        out.add(
          'order $label L$line ${_ids(p)} starts $start after ${_ids(previous)} at $previousKey',
        );
      }
    }
    previous = p;
    previousKey = start;
  }
  return out;
}

/// The rendered-text invariants over every block of [doc].
List<String> renderedTextFailures(MarkdownDocument doc, String label) {
  final List<String> out = <String>[];
  final List<String> parts = <String>[];
  for (final List<MarkdownBlockNode> path in allPaths(doc)) {
    final MarkdownBlockNode b = path.last;
    final MarkdownRenderedText rt;
    try {
      rt = doc.renderedTextOf(b);
    } on AssertionError catch (e) {
      // An assert that fails while building a block's rendered text reports
      // as a crash of that block.
      out.add('crash $label ${_ids(path)} $e');
      continue;
    }
    if (path.length == 1 && rt.text.isNotEmpty) {
      parts.add(rt.text);
    }
    if (rt.text !=
        renderBlockPlainText(b, rules: renderedTextRulesOf(doc.options))) {
      out.add('copy-text $label ${_ids(path)}');
    }
    int at = 0;
    for (final MarkdownRenderedSpan s in rt.spans) {
      if (s.renderedStart != at || s.renderedEnd <= s.renderedStart) {
        out.add('partition $label ${_ids(path)} span $s at $at');
        break;
      }
      at = s.renderedEnd;
    }
    if (at != rt.length) {
      out.add('partition $label ${_ids(path)} ends at $at of ${rt.length}');
    }
    for (int i = 0; i < rt.length; i++) {
      final MarkdownInlineNode? inline = rt.spanAt(i)?.inline;
      final List<MarkdownInlineNode> inRange = rt.inlinesInRange(i, i + 1);
      final bool agrees = inline == null
          ? inRange.isEmpty
          : inRange.length == 1 && identical(inRange.single, inline);
      if (!agrees || !identical(rt.inlineAt(i), inline)) {
        out.add('inlines-in-range $label ${_ids(path)} at $i');
        break;
      }
    }
  }
  final String whole = doc.toPlainText(style: MarkdownTextStyle.rendered);
  if (parts.join('\n\n') != whole) {
    out.add('copy-text $label document');
  }
  return out;
}

/// The parity of [doc] with [fresh], a fresh parse of the same source: every
/// block, nested ones included, has the same kind and span, the same
/// rendered text with the same spans and mapped inline nodes, and every line
/// resolves to a path of the same kinds and spans.
List<String> freshParityFailures(
  MarkdownDocument doc,
  MarkdownDocument fresh,
  String label,
) {
  final List<String> out = <String>[];
  final List<List<MarkdownBlockNode>> paths = allPaths(doc);
  final List<List<MarkdownBlockNode>> freshPaths = allPaths(fresh);
  if (paths.length != freshPaths.length) {
    out.add(
      'fresh-blocks $label ${paths.length} blocks, fresh ${freshPaths.length}',
    );
    return out;
  }
  for (int i = 0; i < paths.length; i++) {
    final MarkdownBlockNode b = paths[i].last;
    final MarkdownBlockNode f = freshPaths[i].last;
    if (b.runtimeType != f.runtimeType || b.span != f.span) {
      out.add('fresh-blocks $label ${_ids(paths[i])} ${b.span} vs ${f.span}');
      continue;
    }
    final MarkdownRenderedText rt;
    try {
      rt = doc.renderedTextOf(b);
    } on AssertionError catch (e) {
      out.add('crash $label ${_ids(paths[i])} $e');
      continue;
    }
    if (rt != fresh.renderedTextOf(f)) {
      out.add('fresh-rendered $label ${_ids(paths[i])}');
    }
  }
  String shape(List<MarkdownBlockNode> path) => <String>[
    for (final MarkdownBlockNode n in path) '${n.runtimeType}${n.span}',
  ].join(' > ');
  final int lines = _norm(doc.source).split('\n').length + 1;
  for (int line = 1; line <= lines; line++) {
    final String got = shape(doc.blockPathAtLine(line));
    final String want = shape(fresh.blockPathAtLine(line));
    if (got != want) {
      out.add('fresh-path $label line $line: $got vs $want');
      break;
    }
  }
  return out;
}

/// The inline lists of [b] itself through the public getters.
List<List<MarkdownInlineNode>> blockInlines(MarkdownBlockNode b) => switch (b) {
  HeadingNode() => <List<MarkdownInlineNode>>[b.children],
  ParagraphNode() => <List<MarkdownInlineNode>>[b.children],
  TableNode() => <List<MarkdownInlineNode>>[
    for (final TableCellNode c in b.headers) c.children,
    for (final List<TableCellNode> row in b.rows)
      for (final TableCellNode c in row) c.children,
  ],
  DetailsBlockNode() => <List<MarkdownInlineNode>>[b.summaryInlines],
  FigureBlockNode() => <List<MarkdownInlineNode>>[b.captionInlines],
  DefinitionListNode() => <List<MarkdownInlineNode>>[
    for (final DefinitionGroup g in b.groups) g.term,
  ],
  _ => const <List<MarkdownInlineNode>>[],
};
