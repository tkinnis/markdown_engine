// The expected line-query answers for a generated document, from the lines
// the generator wrote, and the binding of generated blocks to parsed ones.
import 'package:markdown_engine/markdown_engine.dart';

import 'line_generator.dart';

/// The block children of [b] through the public getters, with a definition
/// list's definition blocks in document order.
List<MarkdownBlockNode> blockChildren(MarkdownBlockNode b) => switch (b) {
  BlockQuoteNode() => b.children,
  AlertNode() => b.children,
  ListNode() => b.items,
  ListItemNode() => b.children,
  DetailsBlockNode() => b.children,
  AlignedBlockNode() => b.children,
  FigureBlockNode() => b.children,
  FootnoteDefinitionNode() => b.children,
  FootnoteSectionNode() => b.definitions,
  DefinitionListNode() => <MarkdownBlockNode>[
    for (final DefinitionGroup g in b.groups)
      for (final List<MarkdownBlockNode> d in g.definitions) ...d,
  ],
  _ => const <MarkdownBlockNode>[],
};

/// Binds every generated block of [g] to the parsed block of [doc] at the
/// same place, and returns a description of the first difference in shape,
/// or `null`.
String? bindGenerated(
  GeneratedDocument g,
  MarkdownDocument doc,
  GNode section,
) {
  final List<MarkdownBlockNode> blocks = doc.blocks;
  final bool hasNotes = g.footnotes.isNotEmpty;
  final int regular = blocks.length - (hasNotes ? 1 : 0);
  if (regular != g.blocks.length) {
    return 'top-level count ${g.blocks.length} != $regular';
  }
  for (int i = 0; i < regular; i++) {
    final String? e = _bind(g.blocks[i], blocks[i], 'top[$i]');
    if (e != null) {
      return e;
    }
  }
  if (hasNotes) {
    final MarkdownBlockNode last = blocks.last;
    if (last is! FootnoteSectionNode) {
      return 'no footnote section';
    }
    section.actual = last;
    for (final GNode fn in g.footnotes) {
      final List<FootnoteDefinitionNode> hit = last.definitions
          .where((FootnoteDefinitionNode d) => d.label == fn.label)
          .toList();
      if (hit.length != 1) {
        return 'footnote ${fn.label} found ${hit.length} times';
      }
      final String? e = _bind(fn, hit.single, 'fn ${fn.label}');
      if (e != null) {
        return e;
      }
    }
  }
  return null;
}

String? _bind(GNode g, MarkdownBlockNode a, String where) {
  final bool typeOk = switch (g.kind) {
    'para' => a is ParagraphNode,
    'heading' => a is HeadingNode,
    'fence' => a is CodeBlockNode,
    'list' => a is ListNode,
    'item' => a is ListItemNode,
    'quote' => a is BlockQuoteNode,
    'alert' => a is AlertNode,
    'details' => a is DetailsBlockNode,
    'figure' => a is FigureBlockNode,
    'dl' => a is DefinitionListNode,
    'fn' => a is FootnoteDefinitionNode,
    _ => false,
  };
  if (!typeOk) {
    return '$where: ${g.kind} parsed as ${a.runtimeType}';
  }
  g.actual = a;
  if (a is DefinitionListNode) {
    if (a.groups.length != g.groups.length) {
      return '$where: ${g.groups.length} groups parsed as ${a.groups.length}';
    }
    for (int i = 0; i < g.groups.length; i++) {
      final List<List<MarkdownBlockNode>> defs = a.groups[i].definitions;
      final List<List<GNode>> gd = g.groups[i].defs;
      if (defs.length != gd.length) {
        return '$where: group $i has ${gd.length} definitions, parsed ${defs.length}';
      }
      for (int j = 0; j < gd.length; j++) {
        if (defs[j].length != gd[j].length) {
          return '$where: definition $i.$j has ${gd[j].length} blocks, parsed ${defs[j].length}';
        }
        for (int k = 0; k < gd[j].length; k++) {
          final String? e = _bind(gd[j][k], defs[j][k], '$where/$i.$j.$k');
          if (e != null) {
            return e;
          }
        }
      }
    }
    return null;
  }
  final List<MarkdownBlockNode> kids = blockChildren(a);
  if (kids.length != g.children.length) {
    return '$where: ${g.kind} has ${g.children.length} children, parsed ${kids.length}';
  }
  for (int i = 0; i < kids.length; i++) {
    final String? e = _bind(g.children[i], kids[i], '$where/${g.kind}[$i]');
    if (e != null) {
      return e;
    }
  }
  return null;
}

/// The documented answer of `blockPathAtLine(line)` over the generator's
/// lines: a line inside a block resolves to the deepest block holding it; a
/// line in a gap resolves by the gap rule (the container on a leading or
/// trailing gap, else the next child, or a footnote definition starting in
/// the gap).
final class LineOracle {
  LineOracle(this.g, this.section);

  final GeneratedDocument g;
  final GNode section;

  /// The last line a gap before [next] searches for a footnote definition:
  /// [next]'s first line when it holds blocks (a definition the parse moved
  /// out can start there), else the line before it.
  static int _gapEnd(GNode next) =>
      const <String>{'para', 'heading', 'fence'}.contains(next.kind)
      ? next.start - 1
      : next.start;

  GNode? _innermostNote(int line) {
    GNode? best;
    for (final GNode fn in g.footnotes) {
      if (fn.start <= line && line <= fn.end) {
        if (best == null || fn.start > best.start) {
          best = fn;
        }
      }
    }
    return best;
  }

  GNode? _firstNoteStartingIn(int lo, int hi) {
    GNode? best;
    for (final GNode fn in g.footnotes) {
      if (fn.start >= lo && fn.start <= hi) {
        if (best == null || fn.start < best.start) {
          best = fn;
        }
      }
    }
    return best;
  }

  List<GNode> pathAt(int line) {
    final GNode? exact = _innermostNote(line);
    if (exact != null) {
      return _note(exact, line);
    }
    for (final GNode b in g.blocks) {
      if (b.end >= line) {
        if (line >= b.start) {
          return _then(b, line);
        }
        final GNode? fn = _firstNoteStartingIn(line + 1, _gapEnd(b));
        if (fn != null) {
          return _note(fn, fn.start);
        }
        return _then(b, b.start);
      }
    }
    final GNode? next = _firstNoteStartingIn(line + 1, 1 << 30);
    if (next != null) {
      return _note(next, next.start);
    }
    GNode? latest;
    for (final GNode fn in g.footnotes) {
      if (latest == null || fn.end > latest.end) {
        latest = fn;
      }
    }
    final GNode last = g.blocks.last;
    if (latest != null && latest.end > last.end) {
      return _note(latest, latest.end);
    }
    return _then(last, last.end);
  }

  List<GNode> _redirect(GNode fn) => _note(fn, fn.start);

  List<GNode> _note(GNode fn, int line) {
    final List<GNode> r = _then(fn, line);
    return identical(r.first, section) ? r : <GNode>[section, ...r];
  }

  /// The descent below [p] at [line]; a redirect to a footnote definition
  /// returns a path starting at the footnote section.
  List<GNode> _descend(GNode p, int line) {
    if (p.kind == 'dl') {
      return _descendDefinitions(p, line);
    }
    final List<GNode> kids = p.children;
    final bool leading = switch (p.kind) {
      'alert' => line > p.start,
      'details' || 'figure' => false,
      _ => true,
    };
    final int trailingMax = switch (p.kind) {
      'details' || 'figure' => 0,
      _ => p.end,
    };
    if (kids.isEmpty) {
      return const <GNode>[];
    }
    if (line < kids.first.start) {
      if (leading) {
        final GNode? fn = _firstNoteStartingIn(line + 1, _gapEnd(kids.first));
        if (fn != null) {
          return _redirect(fn);
        }
      }
      return const <GNode>[];
    }
    if (line > kids.last.end) {
      final GNode? fn = _firstNoteStartingIn(line + 1, trailingMax);
      if (fn != null) {
        return _redirect(fn);
      }
      return const <GNode>[];
    }
    final GNode c = kids.firstWhere((GNode k) => k.end >= line);
    if (c.start > line) {
      final GNode? fn = _firstNoteStartingIn(line + 1, _gapEnd(c));
      if (fn != null) {
        return _redirect(fn);
      }
    }
    return _then(c, c.start > line ? c.start : line);
  }

  List<GNode> _then(GNode c, int line) {
    final List<GNode> below = _descend(c, line);
    if (below.isNotEmpty && identical(below.first, section)) {
      return below;
    }
    return <GNode>[c, ...below];
  }

  List<GNode> _descendDefinitions(GNode dl, int line) {
    if (line < dl.groups.first.start || line > dl.groups.last.end) {
      return const <GNode>[];
    }
    final GGroup group = dl.groups.firstWhere((GGroup x) => x.end >= line);
    if (group.start > line) {
      final GNode? fn = _firstNoteStartingIn(line + 1, group.start - 1);
      if (fn != null) {
        return _redirect(fn);
      }
    }
    int at = group.start > line ? group.start : line;
    // A line in the group after its last block (the blank line a group
    // ending in indented code keeps) resolves at that block's last line.
    if (group.defs.last.last.end < at) {
      at = group.defs.last.last.end;
    }
    final List<GNode> def = group.defs.firstWhere(
      (List<GNode> d) => d.last.end >= at,
    );
    final GNode b = def.firstWhere((GNode x) => x.end >= at);
    final bool notFirst =
        !identical(def, group.defs.first) || !identical(b, def.first);
    if (notFirst && b.start > at) {
      final GNode? fn = _firstNoteStartingIn(at + 1, _gapEnd(b));
      if (fn != null) {
        return _redirect(fn);
      }
    }
    return _then(b, b.start > at ? b.start : at);
  }
}
