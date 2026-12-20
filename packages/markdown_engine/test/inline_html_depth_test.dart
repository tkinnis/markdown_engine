import 'dart:isolate';
import 'dart:math' as math;

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        HtmlBuilderFacts,
        HtmlElement,
        HtmlNode,
        HtmlText,
        HtmlTokenProfile,
        HtmlTree,
        buildHtmlTree,
        debugHtmlInlineTrimSteps,
        debugHtmlSkippedTagOf,
        debugResetHtmlInlineTrimSteps,
        htmlTagNameOf;
import 'package:markdown_engine/src/inline_parser.dart'
    show countInlineHtmlPairingSteps, countInlineHtmlScanSteps;
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();

/// Budgets that let the long texts below be read to their end.
const MarkdownBudgets _lifted = MarkdownBudgets(
  maxInputLength: 1 << 30,
  maxTokens: 1 << 30,
  maxOutputBytes: 1 << 30,
  maxHtmlBytes: 1 << 30,
  maxHtmlInlines: 1 << 30,
);

List<String> _allTextValues(List<MarkdownInlineNode> nodes) {
  final List<String> out = <String>[];
  void walk(List<MarkdownInlineNode> list) {
    for (final MarkdownInlineNode node in list) {
      if (node is TextNode) {
        out.add(node.text);
      } else {
        walk(_childrenOf(node));
      }
    }
  }

  walk(nodes);
  return out;
}

List<MarkdownInlineNode> _childrenOf(MarkdownInlineNode node) => switch (node) {
  KbdInlineNode(:final List<MarkdownInlineNode> children) ||
  EmphasisNode(:final List<MarkdownInlineNode> children) ||
  StrongNode(:final List<MarkdownInlineNode> children) ||
  StrikethroughNode(:final List<MarkdownInlineNode> children) ||
  LinkNode(:final List<MarkdownInlineNode> children) ||
  AnchorInlineNode(:final List<MarkdownInlineNode> children) => children,
  _ => const <MarkdownInlineNode>[],
};

/// The number of inline nodes on the longest path from [nodes] to a leaf,
/// walked without recursion.
int _inlineDepth(List<MarkdownInlineNode> nodes) {
  int deepest = 0;
  final List<(List<MarkdownInlineNode>, int)> pending =
      <(List<MarkdownInlineNode>, int)>[(nodes, 1)];
  while (pending.isNotEmpty) {
    final (List<MarkdownInlineNode> list, int depth) = pending.removeLast();
    for (final MarkdownInlineNode node in list) {
      if (depth > deepest) {
        deepest = depth;
      }
      pending.add((_childrenOf(node), depth + 1));
    }
  }
  return deepest;
}

/// Runs every operation that walks a paragraph's inlines over [source].
void _walkEverything(String source, MarkdownOptions options) {
  final MarkdownDocument doc = _engine.parse(source, options: options);
  final MarkdownDocument again = _engine.parse(source, options: options);
  doc.toHtml();
  doc.toPlainText();
  doc.toJson();
  doc.renderedTextOf(doc.blocks.first);
  expect(doc.blocks.first == again.blocks.first, isTrue);
  expect(doc.blocks.first.hashCode, again.blocks.first.hashCode);
  expect(reconcileBlockIds(doc, again).blocks, hasLength(doc.blocks.length));
  _engine.parse('# $source', options: options).outline;
  final String edited = '$source\n\nz\n';
  const IncrementalMarkdownParser()
      .parseIncremental(
        edited,
        previousDocument: doc,
        edit: MarkdownTextEdit(
          startOffset: source.length,
          oldEndOffset: source.length,
          newEndOffset: edited.length,
        ),
      )
      .document
      .toHtml();
  final StreamingMarkdownController stream = StreamingMarkdownController(
    options: options,
  );
  for (int i = 0; i < source.length; i += 4096) {
    stream.append(
      source.substring(i, i + 4096 > source.length ? source.length : i + 4096),
    );
  }
  stream.finish().toHtml();
}

/// Steps [count] takes for each n in 1,000, 10,000 and 100,000, each
/// counted only once the one before it is read.
Iterable<int> _stepsAt(int Function(int n) count) sync* {
  for (final int n in <int>[1000, 10000, 100000]) {
    yield count(n);
  }
}

/// Holds [steps] (from [_stepsAt]) to a linear bound: each tenfold step in n
/// takes at most eleven times the steps, and n = 100,000 takes at most
/// [perUnit] steps per repetition. A step past the bound fails before the
/// next n is counted.
void _expectLinear(
  Iterable<int> steps, {
  required int perUnit,
  String? reason,
}) {
  int? previous;
  for (final int count in steps) {
    if (previous == null) {
      expect(count, greaterThan(0), reason: reason);
    } else {
      expect(count, lessThanOrEqualTo(previous * 11), reason: reason);
    }
    previous = count;
  }
  expect(previous, lessThanOrEqualTo(100000 * perUnit), reason: reason);
}

void main() {
  group('maxHtmlInlineDepth', () {
    // Mutation: leave maxHtmlInlineDepth out of `==` or `copyWith`.
    test('is a budget field with a default of 64', () {
      const MarkdownBudgets budgets = MarkdownBudgets();
      expect(MarkdownBudgets.defaultMaxHtmlInlineDepth, 64);
      expect(budgets.maxHtmlInlineDepth, 64);
      final MarkdownBudgets lowered = budgets.copyWith(maxHtmlInlineDepth: 8);
      expect(lowered.maxHtmlInlineDepth, 8);
      expect(lowered, isNot(budgets));
      expect(lowered.copyWith(maxHtmlInlineDepth: 64), budgets);
      expect(
        lowered.copyWith(maxHtmlInlineDepth: 64).hashCode,
        budgets.hashCode,
      );
      expect(budgets.toString(), contains('maxHtmlInlineDepth: 64'));
    });

    // Mutations: emit past-limit tags as TextNode in paragraphs (red: `<`
    // appears in TextNodes / renderedTextOf); omit skipped-tag markers from
    // open-block export (red: toHtml writes fewer than 70 `<b>` / `</b>` tags).
    test('70 nested <b> in a paragraph cap AST depth with zero tag text while '
        'export keeps all 70 tags', () {
      final String source =
          '${'<b>' * 70}x'
          '${<String>[for (int k = 0; k < 70; k++) '</b>t$k'].join()}\n';
      final String expectedText = <String>[
        'x',
        for (int k = 0; k < 70; k++) 't$k',
      ].join();
      for (final MarkdownOptions options in const <MarkdownOptions>[
        MarkdownOptions.github(),
        MarkdownOptions.githubComment(),
      ]) {
        final MarkdownDocument doc = _engine.parse(source, options: options);
        final ParagraphNode para = doc.blocks.single as ParagraphNode;
        final List<String> texts = _allTextValues(para.children);
        expect(texts.where((String t) => t.contains('<')), isEmpty);
        expect(texts.join(), expectedText);
        expect(doc.renderedTextOf(para).text, expectedText);
        expect(
          para.children.whereType<RawHtmlInlineNode>().where(
            (RawHtmlInlineNode n) => n.html == '<b>',
          ),
          hasLength(MarkdownBudgets.defaultMaxHtmlInlineDepth),
        );
        expect(
          para.children.whereType<RawHtmlInlineNode>().where(
            (RawHtmlInlineNode n) => n.html == '</b>',
          ),
          hasLength(MarkdownBudgets.defaultMaxHtmlInlineDepth),
        );
        final String html = doc.toHtml();
        expect('<b>'.allMatches(html), hasLength(70));
        expect('</b>'.allMatches(html), hasLength(70));
        expect(html, isNot(contains('&lt;')));
      }
    });

    // Mutations: emit past-limit `<kbd/>` tags as TextNode (red: `<` in AST)
    // or omit skipped-tag markers on export (red: fewer than 70 `<kbd>` tags).
    test('70 nested <kbd/> in a paragraph cap KbdInlineNode depth at 64 while '
        'export writes all 70 pairs', () {
      final String source = '${'<kbd/>' * 70}x\n';
      for (final MarkdownOptions options in const <MarkdownOptions>[
        MarkdownOptions.github(),
        MarkdownOptions.githubComment(),
      ]) {
        final MarkdownDocument doc = _engine.parse(source, options: options);
        final ParagraphNode para = doc.blocks.single as ParagraphNode;
        expect(_inlineDepth(para.children), 65);
        final List<String> texts = _allTextValues(para.children);
        expect(texts, <String>['x']);
        expect(doc.renderedTextOf(para).text, 'x');
        final String html = doc.toHtml();
        expect('<kbd>'.allMatches(html), hasLength(70));
        expect('</kbd>'.allMatches(html), hasLength(70));
        expect(html, '<p>${'<kbd>' * 70}x${'</kbd>' * 70}</p>\n');
      }
    });

    // Mutations: emit past-limit `<mark>` tags as text or skip markers in
    // open-block export.
    test('the engine tag set caps <mark> AST depth with zero tag text and '
        'exports all 1,000 tags in linear steps', () {
      final MarkdownOptions engine = const MarkdownOptions.github().copyWith(
        htmlTagSet: MarkdownHtmlTagSet.engine,
      );
      final MarkdownDocument doc = _engine.parse(
        'x ${'<mark>' * 1000}y\n',
        options: engine,
      );
      final ParagraphNode para = doc.blocks.single as ParagraphNode;
      final List<String> texts = _allTextValues(para.children);
      expect(texts.where((String t) => t.contains('<')), isEmpty);
      expect(doc.renderedTextOf(para).text, 'x y');
      expect(
        para.children.whereType<RawHtmlInlineNode>().where(
          (RawHtmlInlineNode n) => n.html == '<mark>',
        ),
        hasLength(64),
      );
      final String html = doc.toHtml();
      expect('<mark>'.allMatches(html), hasLength(1000));
      expect('</mark>'.allMatches(html), hasLength(1000));
      expect(html, isNot(contains('&lt;')));
      _expectLinear(
        _stepsAt(
          (int n) => countInlineHtmlPairingSteps(
            () => _engine.parse(
              'x ${'<mark>' * n}${'</mark>' * n}',
              options: engine.copyWith(budgets: _lifted),
            ),
          ).$2,
        ),
        perUnit: 12,
      );
    });

    // Mutations: emit past-limit tags as text in AST (red: `<` in AST text) or
    // drop skipped-tag markers on export (red: tags missing from toHtml).
    test('a limit of 0 leaves zero tag text in the AST while export keeps all '
        'sanitized tags', () {
      const String source =
          '<b>x</b> <kbd>k</kbd> <a href="https://u.example/">l</a>\n';
      final MarkdownDocument doc = _engine.parse(
        source,
        options: const MarkdownOptions.github(
          budgets: MarkdownBudgets(maxHtmlInlineDepth: 0),
        ),
      );
      final ParagraphNode para = doc.blocks.single as ParagraphNode;
      expect(para.children.whereType<RawHtmlInlineNode>(), isEmpty);
      expect(para.children.whereType<KbdInlineNode>(), isEmpty);
      expect(para.children.whereType<LinkNode>(), isEmpty);
      final List<String> texts = _allTextValues(para.children);
      expect(texts.where((String t) => t.contains('<')), isEmpty);
      expect(doc.renderedTextOf(para).text, 'x k l');
      expect(
        doc.toHtml(),
        '<p><b>x</b> <kbd>k</kbd> <a href="https://u.example/">l</a></p>\n',
      );
    });

    // Mutation: keep a skipped-tag marker's attributes as written instead of
    // passing them through the sanitizer's attribute filter (red: the export
    // writes `javascript:` and `onclick`).
    test('a tag past the bound, exported from its skipped-tag marker, keeps '
        'no unsafe URL or event handler under every sanitizing preset', () {
      const String source =
          'p <b><b><a href="javascript:x" onclick=y title=t>l</a></b></b> '
          'end\n';
      for (final MapEntry<String, MarkdownOptions> preset
          in <String, MarkdownOptions>{
            'default': const MarkdownOptions(sanitizeHtml: true),
            'default, resolveHtml': const MarkdownOptions(
              sanitizeHtml: true,
              resolveHtml: true,
            ),
            'github': const MarkdownOptions.github(),
            'githubComment': const MarkdownOptions.githubComment(),
          }.entries) {
        final MarkdownOptions options = preset.value.copyWith(
          budgets: const MarkdownBudgets(maxHtmlInlineDepth: 2),
        );
        final MarkdownDocument doc = _engine.parse(source, options: options);
        final ParagraphNode para = doc.blocks.single as ParagraphNode;
        if (options.resolveHtml) {
          // The two `<b>` are elements; the `<a>` past them is a marker only.
          expect(
            para.children.whereType<RawHtmlInlineNode>().map(
              (RawHtmlInlineNode n) => n.html,
            ),
            <String>['<b>', '<b>', '</b>', '</b>'],
            reason: preset.key,
          );
          expect(
            para.children.whereType<LinkNode>(),
            isEmpty,
            reason: preset.key,
          );
        }
        expect(doc.renderedTextOf(para).text, 'p l end', reason: preset.key);
        final String html = doc.toHtml();
        expect(html, isNot(contains('javascript:')), reason: preset.key);
        expect(html, isNot(contains('onclick')), reason: preset.key);
        expect(
          html,
          '<p>p <b><b><a title="t">l</a></b></b> end</p>\n',
          reason: preset.key,
        );
      }
    });
  });

  group('unclosed inline elements', () {
    final String keys = 'x ${'<kbd a=1 b=2>' * 20000}y';

    // Mutation: drop the depth check; the keys nest 20,000 deep and toHtml
    // overflows the stack at about 5,300 levels.
    test('20,000 unclosed <kbd> nest to the limit and every walk ends', () {
      const MarkdownOptions options = MarkdownOptions.githubComment(
        budgets: _lifted,
      );
      final MarkdownDocument doc = _engine.parse(keys, options: options);
      final ParagraphNode paragraph = doc.blocks.single as ParagraphNode;
      // The text, 64 keys, and the text of the rest.
      expect(_inlineDepth(paragraph.children), 65);
      _walkEverything(keys, options);
    });

    // Mutation: drop the depth check.
    test('20,000 unclosed <kbd> are read in a background isolate', () async {
      final int length = await Isolate.run(() {
        final MarkdownDocument doc = _engine.parse(
          keys,
          options: const MarkdownOptions.githubComment(budgets: _lifted),
        );
        return doc.toHtml().length + doc.toPlainText().length;
      });
      expect(length, greaterThan(20000 * '<kbd></kbd>'.length));
    });

    // Mutation: put back the trim that trims the list before a trailing
    // anchor by calling itself on a copy of it, one call per anchor.
    test('20,000 <a id> lines in one HTML block are read to the end', () {
      final String source = '<div>\n${'<a id="x">\n' * 20000}</div>\n';
      final String html = _engine
          .parse(
            source,
            options: const MarkdownOptions.github(budgets: _lifted),
          )
          .toHtml();
      expect(RegExp('<a ').allMatches(html), hasLength(20000));
    });
  });

  group('linear step counts', () {
    int pairing(String source, MarkdownOptions options) =>
        countInlineHtmlPairingSteps(
          () => _engine.parse(source, options: options),
        ).$2;

    // Mutations, each red on the texts named:
    // - give a phrasing element its own list and copy it into the list below
    //   when it closes (`_countInlineHtmlPairingSteps(ch.length);
    //   parentOut.addAll(ch)`, as a bare <a> does); with no depth limit each
    //   close copies every element inside it (the two <b> runs);
    // - drop the `_openLinks == 0` return of `_closeEnclosingLink`; each
    //   Markdown link or <a> opened with no link open then walks every open
    //   element (the two link texts, under both budgets);
    // - find a Markdown frame in `_closeMdFrame` by walking the stack down
    //   from the top in place of `_mdFrameIndex`; a frame a closing tag
    //   popped is then looked for through every open element (the two
    //   `</b>` inside Markdown texts, with the depth lifted).
    final Map<String, String Function(int n)> texts =
        <String, String Function(int n)>{
          'unclosed <b>': (int n) => 'x ${'<b>' * n}',
          'unclosed <b>, then as many </b>': (int n) =>
              'x ${'<b>' * n}${'</b>' * n}',
          'unclosed <b>, then as many Markdown links': (int n) =>
              'x ${'<b>' * n}${'[a](https://e.x/) ' * n}',
          'unclosed <b>, then as many <a href> links': (int n) =>
              'x ${'<b>' * n}${'<a href="https://e.x/">a</a> ' * n}',
          'unclosed <b>, then as many </b> in emphasis': (int n) =>
              'x ${'<b>' * n}${'*</b>* ' * n}',
          'unclosed <b>, then as many </b> in link text': (int n) =>
              'x ${'<b>' * n}${'[</b>](https://e.x/) ' * n}',
        };

    for (final MapEntry<String, String Function(int n)> text in texts.entries) {
      test('${text.key} is paired in linear steps on every HTML preset', () {
        for (final MarkdownOptions options in const <MarkdownOptions>[
          MarkdownOptions.github(budgets: _lifted),
          MarkdownOptions.githubComment(budgets: _lifted),
        ]) {
          _expectLinear(
            _stepsAt((int n) => pairing(text.value(n), options)),
            perUnit: 12,
            reason: '$options',
          );
        }
      });
    }

    // Mutation: drop the open-element count check in `_otherEndTag` so each
    // closing tag that matches no open element walks the open-element stack.
    test('a closing tag that matches no open element searches nothing', () {
      for (final String closer in <String>['</i>', '</kbd>', '</a>']) {
        _expectLinear(
          _stepsAt(
            (int n) => pairing(
              'x ${'<b>' * n}${closer * n}',
              const MarkdownOptions.github(budgets: _lifted),
            ),
          ),
          perUnit: 6,
          reason: closer,
        );
      }
    });

    int scan(String source, MarkdownOptions options) =>
        countInlineHtmlScanSteps(
          () => _engine.parse(source, options: options),
        ).$2;

    const MarkdownOptions plain = MarkdownOptions(budgets: _lifted);
    const MarkdownOptions github = MarkdownOptions.github(budgets: _lifted);
    const MarkdownOptions comment = MarkdownOptions.githubComment(
      budgets: _lifted,
    );

    // Mutation: drop `_NextIndexCache` caching or `_pictureRefusedClose` under
    // `resolveHtml: false` -> unclosed `<picture>` / `<kbd>` runs scan
    // quadratically.
    test('legacy inline <picture> and <kbd> closer scans stay linear', () {
      for (final (String unit, String end) in const <(String, String)>[
        ('<picture>', ''),
        ('<kbd>', ''),
        ('<picture>', 'y</picture>'),
        ('<picture>', '<img src="a.png"></picture>'),
      ]) {
        _expectLinear(
          _stepsAt((int n) => scan('x ${unit * n}$end', plain)),
          perUnit: MarkdownBudgets.defaultMaxHtmlBlockDepth * unit.length,
          reason: '$unit .. $end',
        );
      }
    });

    test('inline <picture> through HtmlTreeBuilder resolves PictureInlineNode '
        'and nested/raw HTML shapes', () {
      const String dark =
          '<source srcset="dark.png" media="(prefers-color-scheme: dark)">';
      const String light = '<img src="light.png" alt="p">';
      for (final MarkdownOptions options in const <MarkdownOptions>[
        MarkdownOptions.github(),
        MarkdownOptions.githubComment(),
      ]) {
        final MarkdownDocument picDoc = _engine.parse(
          '<picture>$dark$light</picture>\n',
          options: options,
        );
        final ParagraphNode picPara = picDoc.blocks.single as ParagraphNode;
        final PictureInlineNode pic =
            picPara.children.single as PictureInlineNode;
        expect(pic.darkSource, 'dark.png');
        expect(pic.lightSource, 'light.png');
        expect(pic.alt, 'p');
        expect(picDoc.toHtml(), '<p><picture>$dark$light</picture></p>\n');

        // Nested `<picture>`: inner `<picture>` holds the `<img>`.
        final MarkdownDocument nestedDoc = _engine.parse(
          'x <picture>q<picture><img src="a.png"></picture></picture>\n',
          options: options,
        );
        final ParagraphNode nestedPara =
            nestedDoc.blocks.single as ParagraphNode;
        expect(nestedPara.children.whereType<ImageNode>(), hasLength(1));
        expect(
          nestedDoc.toHtml(),
          '<p>x <picture>q<picture><img src="a.png"></picture></picture></p>\n',
        );

        // Under HTML5 `<b/>` opens `<b>` instead of closing itself, so
        // `<img>` is inside `<b>`, not a direct child of `<picture>`.
        final MarkdownDocument boldDoc = _engine.parse(
          'x <picture>q<b/><img src="a.png"></picture>\n',
          options: options,
        );
        final ParagraphNode boldPara = boldDoc.blocks.single as ParagraphNode;
        expect(boldPara.children.whereType<ImageNode>(), hasLength(1));
        expect(
          boldPara.children
              .whereType<RawHtmlInlineNode>()
              .map((RawHtmlInlineNode n) => n.html)
              .toList(),
          <String>['<b>', '</b>'],
        );
        // The `b` is still open after the paragraph, so the file view,
        // which writes the line feed after it, reconstructs it there.
        expect(
          boldDoc.toHtml(),
          '<p>x <picture>q<b><img src="a.png"></b></picture></p>'
          '${options.githubSurface == MarkdownGithubSurface.comment ? '' : '<b>\n</b>'}'
          '\n',
        );

        // `</b>` closes `<b>`, so `<picture>` holds `<img>` directly.
        final MarkdownDocument closedBoldDoc = _engine.parse(
          'x <picture>q<b>z</b><img src="a.png"></picture>\n',
          options: options,
        );
        final ParagraphNode closedBoldPara =
            closedBoldDoc.blocks.single as ParagraphNode;
        expect(closedBoldPara.children.whereType<ImageNode>(), hasLength(1));
        expect(
          closedBoldDoc.toHtml(),
          '<p>x <picture>q<b>z</b><img src="a.png"></picture></p>\n',
        );
      }
    });

    test(
      'repeated unclosed <picture>, <script>, and comment runs in paragraphs '
      'pair in linear steps',
      () {
        for (final (String unit, String end) in const <(String, String)>[
          ('<picture>', ''),
          ('<picture>', '<img src="a.png"></picture>'),
          ('<picture><script>', '<img src="a.png"></picture>'),
          ('<picture><!--', '<img src="a.png"></picture>'),
        ]) {
          for (final MarkdownOptions options in const <MarkdownOptions>[
            github,
            comment,
          ]) {
            _expectLinear(
              _stepsAt((int n) => pairing('x ${unit * n}$end', options)),
              perUnit: 12,
              reason: '$unit .. $end ($options)',
            );
          }
        }
      },
    );

    int trim(String source) {
      debugResetHtmlInlineTrimSteps();
      _engine
          .parse(
            source,
            options: const MarkdownOptions.github(budgets: _lifted),
          )
          .toHtml();
      return debugHtmlInlineTrimSteps;
    }

    // Mutation: trim the whole list again at each <br> (copy it, trim the
    // copy, and replace the list with it), or put back the trim that calls
    // itself on a copy of the list before each trailing anchor.
    test('the trailing-space trim of an HTML block passes each node once', () {
      for (final String Function(int n) text in <String Function(int n)>[
        (int n) => '<div>\n${'<a id="x">\n' * n}</div>\n',
        (int n) => '<div>\n${'x<br>\n' * n}</div>\n',
        (int n) => '<p>\n${'<a id="x"> \n' * n}</p>\n',
      ]) {
        _expectLinear(
          _stepsAt((int n) => trim(text(n))),
          perUnit: 4,
          reason: text(1),
        );
      }
    });
  });

  // The tree half of the inline bound inside an HTML block: the builder
  // creates at most `maxHtmlInlineDepth` phrasing elements and writes a
  // marker for each tag past the bound; no tag's text is ever text.
  group('builder', () {
    HtmlTree build(String html, MarkdownBudgets budgets) => buildHtmlTree(
      html,
      profile: HtmlTokenProfile.html5,
      gfmTagFilter: true,
      facts: HtmlBuilderFacts.github,
      budgets: budgets,
      surface: MarkdownGithubSurface.fileView,
    );

    /// The tags of the elements nested from the fragment's `div` down
    /// along each first child element, and the markers and texts of the
    /// deepest, in order.
    ({List<String> chain, List<String> deepest}) shape(HtmlTree tree) {
      final List<String> chain = <String>[];
      HtmlElement at = tree.root.children.whereType<HtmlElement>().single;
      while (true) {
        final Iterable<HtmlElement> next = at.children.whereType<HtmlElement>();
        if (next.isEmpty) {
          break;
        }
        at = next.first;
        chain.add(htmlTagNameOf(at.tagId, tree.names));
      }
      return (
        chain: chain,
        deepest: <String>[
          for (final HtmlNode node in at.children)
            if (node is HtmlText)
              '"${node.text}"'
            else if (debugHtmlSkippedTagOf(node) case final marker?)
              '[${marker.isEnd ? '/' : ''}'
                  '${htmlTagNameOf(marker.tagId, tree.names)}]',
        ],
      );
    }

    /// Every text of [tree] in document order.
    List<String> texts(HtmlTree tree) {
      final List<String> out = <String>[];
      void walk(HtmlElement element) {
        for (final HtmlNode node in element.children) {
          if (node is HtmlText) {
            out.add(node.text);
          } else if (node is HtmlElement) {
            walk(node);
          }
        }
      }

      walk(tree.root);
      return out;
    }

    // Mutations: create elements past the inline bound (red: 70 `b`s);
    // drop text past the bound (red: the texts after the excess `</b>`s are
    // missing).
    test('70 nested <b> with text after each excess </b>: 64 elements, '
        'then markers', () {
      final String html =
          '<div>${'<b>' * 70}x'
          '${<String>[for (int k = 0; k < 70; k++) '</b>t$k'].join()}</div>';
      final HtmlTree tree = build(html, const MarkdownBudgets());
      final ({List<String> chain, List<String> deepest}) built = shape(tree);
      expect(built.chain, List<String>.filled(64, 'b'));
      expect(built.deepest, <String>[
        ...List<String>.filled(6, '[b]'),
        '"x"',
        for (int k = 0; k < 6; k++) ...<String>['[/b]', '"t$k"'],
      ]);
      expect(texts(tree), <String>['x', for (int k = 0; k < 70; k++) 't$k']);
      expect(texts(tree).where((String t) => t.contains('<')), isEmpty);
    });

    // Mutation: create elements past the inline bound (red: 70 `kbd`s).
    test('70 nested <kbd/>: 64 elements, then markers', () {
      final HtmlTree tree = build(
        '<div>${'<kbd/>' * 70}x</div>',
        const MarkdownBudgets(),
      );
      final ({List<String> chain, List<String> deepest}) built = shape(tree);
      expect(built.chain, List<String>.filled(64, 'kbd'));
      expect(built.deepest, <String>[
        ...List<String>.filled(6, '[kbd]'),
        '"x"',
        ...List<String>.filled(6, '[/kbd]'),
      ]);
      expect(texts(tree), <String>['x']);
    });

    // Mutation: create elements past the inline bound (red: the chain
    // runs past 64).
    test('alternating <b><i> 70 deep keeps an unbounded build\'s structure '
        'to depth 64', () {
      final String html = '<div>${'<b><i>' * 35}x${'</i></b>' * 35}tail</div>';
      final ({List<String> chain, List<String> deepest}) bounded = shape(
        build(html, const MarkdownBudgets()),
      );
      final ({List<String> chain, List<String> deepest}) unbounded = shape(
        build(html, const MarkdownBudgets(maxHtmlInlineDepth: 1 << 20)),
      );
      expect(unbounded.chain, hasLength(70));
      expect(bounded.chain, unbounded.chain.sublist(0, 64));
      expect(bounded.deepest, <String>[
        for (int k = 0; k < 3; k++) ...<String>['[b]', '[i]'],
        '"x"',
        for (int k = 0; k < 3; k++) ...<String>['[/i]', '[/b]'],
      ]);
      expect(texts(build(html, const MarkdownBudgets())), <String>[
        'x',
        'tail',
      ]);
    });

    // 62 `b`s, each with its own attributes, stay on the list of active
    // formatting elements when the `p` holding them closes; text inside a
    // second `foreignObject`, under the `svg` and 61 `g`s, reconstructs
    // them there, 63 phrasing levels down. Mutation: reconstruct every
    // pending entry whatever the depth (red: 62 `b`s open there, 61 past
    // the bound).
    test('reconstruction creates no element past the bound', () {
      final String formatting = <String>[
        for (int k = 0; k < 62; k++) '<b class="c$k">',
      ].join();
      final String html =
          '<svg><foreignObject><p>$formatting</p></foreignObject>'
          '${'<g>' * 61}<foreignObject>x';
      final HtmlTree tree = buildHtmlTree(
        html,
        profile: HtmlTokenProfile.html5,
        gfmTagFilter: true,
        facts: HtmlBuilderFacts.github,
        budgets: const MarkdownBudgets(),
        surface: MarkdownGithubSurface.fileView,
        trackLines: true,
      );
      String name(int tagId) => htmlTagNameOf(tagId, tree.names);

      // The most phrasing elements on any path: every element of the
      // fragment but the `p` is one.
      int deepest = 0;
      void walk(HtmlElement element, int levels) {
        for (final HtmlElement child
            in element.children.whereType<HtmlElement>()) {
          final int inside = levels + (name(child.tagId) == 'p' ? 0 : 1);
          deepest = math.max(deepest, inside);
          walk(child, inside);
        }
      }

      walk(tree.root, 0);
      expect(deepest, MarkdownBudgets.defaultMaxHtmlInlineDepth);

      HtmlElement at = tree.root.children.single as HtmlElement;
      expect(name(at.tagId), 'svg');
      for (int k = 0; k < 61; k++) {
        at = at.children.whereType<HtmlElement>().last;
        expect(name(at.tagId), 'g');
      }
      at = at.children.single as HtmlElement;
      expect(name(at.tagId), 'foreignObject');
      final HtmlElement kept = at.children.single as HtmlElement;
      expect(name(kept.tagId), 'b');
      expect(kept.attr('class'), 'c0');

      // The other 61 are zero-width start markers where the text begins,
      // each with its entry's attributes, closed at the fragment's end.
      final int x = html.length - 1;
      final List<HtmlNode> children = kept.children;
      expect(children, hasLength(61 + 1 + 61));
      for (int k = 0; k < 61; k++) {
        final marker = debugHtmlSkippedTagOf(children[k])!;
        expect(marker.isEnd, isFalse);
        expect(name(marker.tagId), 'b');
        expect(marker.attrs.single.value, 'c${k + 1}');
        expect((marker.literalStart, marker.literalEnd), (x, x));
        final end = debugHtmlSkippedTagOf(children[61 + 1 + k])!;
        expect(end.isEnd, isTrue);
        expect((end.literalStart, end.literalEnd), (html.length, html.length));
      }
      expect((children[61] as HtmlText).text, 'x');
    });
  });

  group('view', () {
    /// Each text of [nodes] in order, with the number of strong nodes
    /// around it.
    List<(String, int)> boldDepths(List<MarkdownInlineNode> nodes) {
      final List<(String, int)> out = <(String, int)>[];
      void walk(List<MarkdownInlineNode> list, int bold) {
        for (final MarkdownInlineNode node in list) {
          switch (node) {
            case TextNode(:final String text):
              out.add((text, bold));
            case StrongNode(:final List<MarkdownInlineNode> children):
              walk(children, bold + 1);
            default:
              walk(_childrenOf(node), bold);
          }
        }
      }

      walk(nodes, 0);
      return out;
    }

    // The tree past the inline bound holds markers where its elements
    // would be, and their text in the deepest open element: the view draws
    // that text, every piece in order, bold as deep as the elements go.
    // Mutation: write tags past the bound as text (the AST holds `<b>`).
    for (final MapEntry<String, MarkdownOptions> preset
        in <String, MarkdownOptions>{
          'github': const MarkdownOptions.github(),
          'githubComment': const MarkdownOptions.githubComment(),
        }.entries) {
      test('${preset.key}: 70 nested <b> in a div draw every text, bold to '
          'the bound', () {
        final String source =
            '<div>${'<b>' * 70}x'
            '${<String>[for (int k = 0; k < 70; k++) '</b>t$k'].join()}'
            '</div>\n';
        final MarkdownDocument doc = _engine.parse(
          source,
          options: preset.value,
        );
        final List<MarkdownBlockNode> blocks =
            (doc.blocks.single as HtmlBlockNode).resolvedBlocks;
        final AlignedBlockNode div = blocks.single as AlignedBlockNode;
        final List<(String, int)> texts = boldDepths(
          (div.children.single as ParagraphNode).children,
        );
        expect(
          texts.map(((String, int) t) => t.$1).join(),
          <String>['x', for (int k = 0; k < 70; k++) 't$k'].join(),
        );
        expect(texts.where(((String, int) t) => t.$1.contains('<')), isEmpty);
        const int bound = MarkdownBudgets.defaultMaxHtmlInlineDepth;
        // `x` and the texts after the six excess `</b>`s are in the
        // deepest `b`, one run.
        expect(texts.first, ('xt0t1t2t3t4t5', bound));
        expect(texts.last, ('t69', 0));
        expect(texts.map(((String, int) t) => t.$2).reduce(math.max), bound);
      });
    }
  });
}
