// A constructive Markdown generator for the line queries. It emits every
// line itself and records the true lines of every block, so the expected
// answer of `blockPathAtLine` and `lineOf` for each line comes from the
// generator, not from the parser.
import 'dart:math';

import 'package:markdown_engine/markdown_engine.dart';

/// A generated block with its true 1-based lines.
final class GNode {
  GNode(this.kind, {List<GNode>? children, this.label})
    : children = children ?? <GNode>[];

  /// One of `para`, `heading`, `fence`, `list`, `item`, `quote`, `alert`,
  /// `details`, `figure`, `dl`, `fn`.
  final String kind;

  /// Block children in document order. Footnote definitions written inside
  /// a container are not children: the parser moves them to the footnote
  /// section.
  final List<GNode> children;

  /// The groups of a `dl` node.
  final List<GGroup> groups = <GGroup>[];

  /// The label of an `fn` node.
  final String? label;

  int start = 0;
  int end = 0;

  /// The parsed node this generated node corresponds to.
  MarkdownBlockNode? actual;

  void shift(int d) {
    start += d;
    end += d;
    for (final GNode c in children) {
      c.shift(d);
    }
    for (final GGroup g in groups) {
      g.start += d;
      g.end += d;
      for (final List<GNode> def in g.defs) {
        for (final GNode b in def) {
          b.shift(d);
        }
      }
    }
  }

  /// The blocks of a `dl` node in document order.
  Iterable<GNode> get definitionBlocks sync* {
    for (final GGroup g in groups) {
      for (final List<GNode> def in g.defs) {
        yield* def;
      }
    }
  }

  @override
  String toString() => '$kind[$start-$end]';
}

/// A generated definition group.
final class GGroup {
  int start = 0;
  int end = 0;
  final List<List<GNode>> defs = <List<GNode>>[];
}

/// A run of generated lines: the block it holds (or none, for a footnote
/// definition alone), and the footnote definitions written inside it, with
/// lines relative to the fragment's first line (0-based).
final class _Frag {
  _Frag(this.lines, this.node, [List<GNode>? fns]) : fns = fns ?? <GNode>[];
  final List<String> lines;
  final GNode? node;
  final List<GNode> fns;
}

/// A generated document.
final class GeneratedDocument {
  GeneratedDocument(this.lines, this.blocks, this.footnotes);

  /// The document's lines, without line endings.
  final List<String> lines;

  /// Top-level blocks, without footnote definitions.
  final List<GNode> blocks;

  /// Every footnote definition.
  final List<GNode> footnotes;

  String source({bool crlf = false, bool tabs = false}) {
    final Iterable<String> ls = tabs
        ? lines.map(
            (String l) => l.startsWith('    ') ? '\t${l.substring(4)}' : l,
          )
        : lines;
    return '${ls.join(crlf ? '\r\n' : '\n')}${crlf ? '\r\n' : '\n'}';
  }
}

const List<String> _words = <String>[
  'alpha',
  'beta *em*',
  'gamma `c d`',
  'delta',
  '**eps**',
  'zeta [l](/u)',
  'eta',
];

final class LineGenerator {
  LineGenerator(int seed, {required this.maxDepth}) : _r = Random(seed);

  final Random _r;
  final int maxDepth;
  int _labelCount = 0;
  int _itemNumber = 10;

  String _text() => List<String>.generate(
    1 + _r.nextInt(3),
    (_) => _words[_r.nextInt(_words.length)],
  ).join(' ');

  _Frag _leaf() {
    switch (_r.nextInt(4)) {
      case 0:
        final GNode n = GNode('heading')..end = 0;
        return _Frag(<String>['## head ${_text()}'], n);
      case 1:
        final int k = 1 + _r.nextInt(2);
        final List<String> ls = <String>[
          '```',
          for (int i = 0; i < k; i++) 'code $i',
          '```',
        ];
        return _Frag(ls, GNode('fence')..end = ls.length - 1);
      default:
        return _para();
    }
  }

  _Frag _para([int? lines]) {
    final int k = lines ?? 1 + _r.nextInt(3);
    final List<String> ls = <String>[
      for (int i = 0; i < k; i++) 'p ${_text()}',
    ];
    return _Frag(ls, GNode('para')..end = k - 1);
  }

  /// [bare]: the fragment's lines get no prefix, so HTML-tag containers can
  /// be written.
  _Frag _block(int depth, {required bool bare, bool allowFootnote = false}) {
    if (depth >= maxDepth) {
      return _leaf();
    }
    // Details and figure blocks parse only at the top level.
    final int k = _r.nextInt(depth == 0 ? 11 : 9);
    switch (k) {
      case 0:
        return _list(depth, ordered: false);
      case 1:
        return _list(depth, ordered: true);
      case 2:
        return _quote(depth);
      case 3:
        return _alert(depth);
      case 4:
        // Definition lists parse only where lines carry no container prefix.
        return bare ? _definitionList(depth) : _leaf();
      case 5:
        if (allowFootnote) {
          return _footnote();
        }
        return _leaf();
      case 9:
        return _details(depth);
      case 10:
        return _figure(depth);
      default:
        return _leaf();
    }
  }

  /// Places [frags] one after another, separated by [blank] lines, each
  /// line prefixed.
  static (List<String>, List<GNode>, List<GNode>) _stack(
    List<_Frag> frags, {
    required int startAt,
    required String blank,
    required String first,
    required String rest,
    bool separate = true,
  }) {
    final List<String> lines = <String>[];
    final List<GNode> nodes = <GNode>[];
    final List<GNode> fns = <GNode>[];
    for (int f = 0; f < frags.length; f++) {
      if (f > 0 && separate) {
        lines.add(blank);
      }
      final _Frag frag = frags[f];
      final int at = startAt + lines.length;
      for (int i = 0; i < frag.lines.length; i++) {
        final String p = (f == 0 && i == 0) ? first : rest;
        lines.add(frag.lines[i].isEmpty ? blank : '$p${frag.lines[i]}');
      }
      if (frag.node != null) {
        frag.node!.shift(at);
        nodes.add(frag.node!);
      }
      for (final GNode fn in frag.fns) {
        fn.shift(at);
        fns.add(fn);
      }
    }
    return (lines, nodes, fns);
  }

  List<_Frag> _children(int depth, {required bool bare, int max = 2}) {
    final int n = 1 + _r.nextInt(max);
    return _apart(<_Frag>[
      for (int i = 0; i < n; i++)
        _block(depth + 1, bare: bare, allowFootnote: true),
    ]);
  }

  /// Two lists, or two definition lists, one after the other would parse as
  /// one, so the second
  /// of any such pair becomes a paragraph.
  List<_Frag> _apart(List<_Frag> frags) {
    // A footnote definition between them moves out, so it does not count.
    String? previous;
    for (int i = 0; i < frags.length; i++) {
      final String? kind = frags[i].node?.kind;
      if (frags[i].node == null) {
        continue;
      }
      if ((kind == 'list' || kind == 'dl') && previous == kind) {
        frags[i] = _para();
      }
      previous = frags[i].node!.kind;
    }
    return frags;
  }

  _Frag _list(int depth, {required bool ordered}) {
    final int items = 1 + _r.nextInt(3);
    final List<_Frag> itemFrags = <_Frag>[];
    bool loose = _r.nextBool();
    for (int i = 0; i < items; i++) {
      final List<_Frag> kids = _children(depth, bare: false);
      final GNode? lead = kids.first.node;
      if (lead == null || lead.kind == 'list' || lead.kind == 'dl') {
        kids[0] = _para();
      }
      if (kids.length > 1) {
        loose = true;
      }
      final String marker = ordered ? '${_itemNumber++}. ' : '- ';
      final (List<String> ls, List<GNode> nodes, List<GNode> fns) = _stack(
        kids,
        startAt: 0,
        blank: '',
        first: marker,
        rest: ' ' * marker.length,
      );
      final GNode item = GNode('item', children: nodes)..end = ls.length - 1;
      itemFrags.add(_Frag(ls, item, fns));
    }
    final (List<String> ls, List<GNode> nodes, List<GNode> fns) = _stack(
      itemFrags,
      startAt: 0,
      blank: '',
      first: '',
      rest: '',
      separate: loose,
    );
    final GNode list = GNode('list', children: nodes)..end = ls.length - 1;
    return _Frag(ls, list, fns);
  }

  _Frag _quote(int depth) {
    final List<_Frag> kids = _children(depth, bare: false);
    if (kids.every((_Frag k) => k.node == null)) {
      kids.insert(0, _para());
    }
    final (List<String> ls, List<GNode> nodes, List<GNode> fns) = _stack(
      kids,
      startAt: 0,
      blank: '>',
      first: '> ',
      rest: '> ',
    );
    final GNode q = GNode('quote', children: nodes)..end = ls.length - 1;
    return _Frag(ls, q, fns);
  }

  _Frag _alert(int depth) {
    final List<String> lines = <String>['> [!NOTE]'];
    final GNode alert = GNode('alert');
    final List<GNode> fns = <GNode>[];
    final int form = _r.nextInt(3);
    final List<_Frag> kids = <_Frag>[];
    bool attached = false;
    if (form == 0) {
      // The body carries on in the marker paragraph.
      kids.add(_para());
      attached = true;
    } else if (form == 2) {
      kids.add(_list(depth + 1, ordered: false));
      attached = true;
    } else {
      kids.add(_block(depth + 1, bare: false));
      if (kids.first.node == null) {
        kids[0] = _para();
      }
    }
    if (_r.nextBool()) {
      kids.add(_block(depth + 1, bare: false, allowFootnote: true));
    }
    _apart(kids);
    if (!attached) {
      lines.add('>');
    }
    final (List<String> ls, List<GNode> nodes, List<GNode> f) = _stack(
      kids,
      startAt: lines.length,
      blank: '>',
      first: '> ',
      rest: '> ',
    );
    lines.addAll(ls);
    alert.children.addAll(nodes);
    fns.addAll(f);
    alert.end = lines.length - 1;
    return _Frag(lines, alert, fns);
  }

  _Frag _details(int depth) {
    final List<String> lines = <String>[];
    switch (_r.nextInt(3)) {
      case 0:
        lines.add('<details><summary>Sum ${_r.nextInt(9)}</summary>');
      case 1:
        lines
          ..add('<details>')
          ..add('<summary>Sum</summary>');
      default:
        lines
          ..add('<details>')
          ..add('<summary>')
          ..add('multi ${_r.nextInt(9)}')
          ..add('line')
          ..add('</summary>');
    }
    lines.add('');
    final List<_Frag> kids = _children(depth, bare: true);
    if (kids.first.node == null) {
      kids[0] = _para();
    }
    final (List<String> ls, List<GNode> nodes, List<GNode> fns) = _stack(
      kids,
      startAt: lines.length,
      blank: '',
      first: '',
      rest: '',
    );
    lines
      ..addAll(ls)
      ..add('')
      ..add('</details>');
    final GNode d = GNode('details', children: nodes)..end = lines.length - 1;
    return _Frag(lines, d, fns);
  }

  _Frag _figure(int depth) {
    final bool before = _r.nextBool();
    final List<String> lines = <String>['<figure>'];
    if (before) {
      lines.add('<figcaption>Cap ${_r.nextInt(9)}</figcaption>');
    }
    lines.add('');
    final List<_Frag> kids = <_Frag>[
      _Frag(<String>['![alt ${_r.nextInt(9)}](i.png)'], GNode('para')),
      if (_r.nextBool()) _block(depth + 1, bare: false),
    ];
    final (List<String> ls, List<GNode> nodes, List<GNode> fns) = _stack(
      kids,
      startAt: lines.length,
      blank: '',
      first: '',
      rest: '',
    );
    lines
      ..addAll(ls)
      ..add('');
    if (!before) {
      lines.add('<figcaption>Cap</figcaption>');
    }
    lines.add('</figure>');
    final GNode f = GNode('figure', children: nodes)..end = lines.length - 1;
    return _Frag(lines, f, fns);
  }

  _Frag _definitionList(int depth) {
    final GNode dl = GNode('dl');
    final List<String> lines = <String>[];
    final int groups = 1 + _r.nextInt(3);
    for (int g = 0; g < groups; g++) {
      if (g > 0) {
        lines.add('');
      }
      final GGroup group = GGroup()..start = lines.length;
      final int termStart = lines.length;
      lines.add('Term $g ${_words[_r.nextInt(3)]}');
      if (_r.nextInt(4) == 0) {
        lines.add('Second $g');
      }
      final int m = 1 + _r.nextInt(6);
      for (int j = 0; j < m; j++) {
        final GNode b = GNode('para')
          ..start = j == 0 ? termStart : lines.length
          ..end = lines.length;
        lines.add(':   def $g.$j ${_text()}');
        group.defs.add(<GNode>[b]);
      }
      if (_r.nextBool()) {
        lines
          ..add('')
          ..add(':   more $g');
        final GNode b = GNode('para')
          ..start = lines.length - 1
          ..end = lines.length - 1;
        group.defs.add(<GNode>[b]);
      }
      // The parse-time span of a group whose last definition ends in an
      // indented code block takes in the blank line after it, so that line
      // resolves into the group; the last group gets no code definition,
      // so this does not depend on what follows the list.
      final bool code = g < groups - 1 && _r.nextBool();
      if (code) {
        lines
          ..add('')
          ..add('        code $g');
        final GNode c = GNode('fence')
          ..start = lines.length - 1
          ..end = lines.length - 1;
        group.defs.last.add(c);
      }
      group.end = lines.length - (code ? 0 : 1);
      dl.groups.add(group);
    }
    dl.end = lines.length - 1;
    return _Frag(lines, dl);
  }

  _Frag _footnote() {
    final String label = 'n${_labelCount++}';
    final List<String> lines = <String>['[^$label]: note ${_text()}'];
    final GNode fn = GNode('fn', label: label);
    final GNode p1 = GNode('para');
    final int extra = _r.nextInt(2);
    for (int i = 0; i < extra; i++) {
      lines.add('    more ${_text()}');
    }
    p1.end = lines.length - 1;
    fn.children.add(p1);
    if (_r.nextBool()) {
      lines
        ..add('')
        ..add('    second ${_text()}');
      fn.children.add(
        GNode('para')
          ..start = lines.length - 1
          ..end = lines.length - 1,
      );
    }
    fn.end = lines.length - 1;
    return _Frag(lines, null, <GNode>[fn]);
  }

  GeneratedDocument document() {
    final int n = 2 + _r.nextInt(4);
    final List<_Frag> frags = _apart(<_Frag>[
      for (int i = 0; i < n; i++) _block(0, bare: true, allowFootnote: true),
    ]);
    final List<GNode> allFns = <GNode>[
      for (final _Frag f in frags) ...f.fns,
      ...<GNode>[],
    ];
    // Footnotes nested in containers are collected after stacking; build the
    // citation paragraph from every label, shuffled.
    final (List<String> ls, List<GNode> nodes, List<GNode> fns) = _stack(
      <_Frag>[
        _Frag(<String>['Cite'], GNode('para')),
        ...frags,
      ],
      startAt: 0,
      blank: '',
      first: '',
      rest: '',
    );
    allFns
      ..clear()
      ..addAll(fns);
    final List<String> labels = <String>[
      for (final GNode fn in allFns) fn.label!,
    ]..shuffle(_r);
    ls[0] = labels.isEmpty
        ? 'Cite nothing'
        : 'Cite ${labels.map((String l) => '[^$l]').join(' ')}';
    for (final GNode node in nodes) {
      node.shift(1);
    }
    for (final GNode fn in allFns) {
      fn.shift(1);
    }
    return GeneratedDocument(ls, nodes, allFns);
  }
}
