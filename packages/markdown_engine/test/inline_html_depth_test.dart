import 'dart:isolate';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        debugHtmlInlineTrimSteps,
        debugResetHtmlInlineTrimSteps,
        HtmlFragmentOpenTagKind,
        htmlFragmentOpenTagKind,
        parseInlinePictureFragment;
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

/// [_lifted] with no inline HTML depth limit either.
const MarkdownBudgets _liftedDepth = MarkdownBudgets(
  maxInputLength: 1 << 30,
  maxTokens: 1 << 30,
  maxOutputBytes: 1 << 30,
  maxHtmlBytes: 1 << 30,
  maxHtmlInlines: 1 << 30,
  maxHtmlInlineDepth: 1 << 30,
);

String _html(String source, int depth) => _engine
    .parse(
      source,
      options: MarkdownOptions.github(
        budgets: MarkdownBudgets(maxHtmlInlineDepth: depth),
      ),
    )
    .toHtml();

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

    // Mutation: compare with `>` in place of `>=` (one level too many opens),
    // or drop the depth check.
    test('elements nest to the limit and an opening tag past it is text', () {
      expect(_html('<b><i>x</i></b>', 2), '<p><b><i>x</i></b></p>\n');
      expect(
        _html('<b><i><s>x</s></i></b>', 2),
        '<p><b><i>&lt;s&gt;x</i></b></p>\n',
      );
      expect(
        _html('<kbd>a<kbd>b<kbd>c</kbd></kbd></kbd>', 2),
        '<p><kbd>a<kbd>b&lt;kbd&gt;c</kbd></kbd></p>\n',
      );
    });

    // Mutation: drop `!selfClosing &&` from the depth check, so a tag that
    // closes itself at the limit is kept as text.
    test('a tag that closes itself is read at the limit', () {
      expect(_html('<b>x<b/>y</b>', 1), '<p><b>x<b></b>y</b></p>\n');
      final String open = '<b>' * 64;
      final String close = '</b>' * 64;
      final MarkdownDocument doc = _engine.parse(
        'x $open<a id="k"/><kbd/><i/>y$close',
        options: const MarkdownOptions.github(),
      );
      expect(
        doc.toHtml(),
        '<p>x $open<a id="user-content-k"></a><kbd></kbd><i></i>y$close</p>\n',
      );
    });

    // Mutation: drop `- _openHtmlLinks` from the `<a>` case, so an `<a>` at
    // the limit is text though it would replace the open link.
    test('an <a> at the limit replaces the open link', () {
      expect(
        _html(
          '<a href="https://u.example/">x<a href="https://v.example/">y</a>',
          1,
        ),
        '<p><a href="https://u.example/">x</a>'
        '<a href="https://v.example/">y</a></p>\n',
      );
      expect(
        _html('<b><a href="https://u.example/">x</a></b>', 1),
        '<p><b>&lt;a href=&quot;https://u.example/&quot;&gt;x</b></p>\n',
      );
    });

    // Mutation: drop the depth check.
    test('a limit of 0 keeps every opening tag as text', () {
      expect(
        _html('<b>x</b> <kbd>k</kbd> <a href="https://u.example/">l</a>', 0),
        '<p>&lt;b&gt;x &lt;kbd&gt;k '
        '&lt;a href=&quot;https://u.example/&quot;&gt;l</p>\n',
      );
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
      expect(length, greaterThan(keys.length));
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
        for (final MarkdownBudgets budgets in <MarkdownBudgets>[
          _lifted,
          _liftedDepth,
        ]) {
          for (final MarkdownOptions options in <MarkdownOptions>[
            MarkdownOptions.github(budgets: budgets),
            MarkdownOptions.githubComment(budgets: budgets),
          ]) {
            _expectLinear(
              _stepsAt((int n) => pairing(text.value(n), options)),
              perUnit: 12,
              reason: '$options',
            );
          }
        }
      });
    }

    // Mutation: drop the open-element count checks before a closing tag's
    // search (`_openRawTags`, `_openKbd`, `_openHtmlLinks`); each closing tag
    // that matches nothing then walks every open element.
    test('a closing tag that matches no open element searches nothing', () {
      for (final String closer in <String>['</i>', '</kbd>', '</a>']) {
        _expectLinear(
          _stepsAt(
            (int n) => pairing(
              'x ${'<b>' * n}${closer * n}',
              const MarkdownOptions.github(budgets: _liftedDepth),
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

    // Mutations, each red on the texts named:
    // - search afresh in `_NextIndexCache.find` (drop its cached answer);
    //   each opener then reads to the end of the text (every text);
    // - drop the `<img>` and `<source>` rule of `_pictureFragmentRefused`
    //   (the `<picture><p>` run under the GitHub presets, as an opening tag
    //   of another name closes a `<p>`);
    // - drop the nested wrapper rule (the runs before an `<img>` under the
    //   GitHub presets), hold it to a bare `<picture>` opener (the
    //   `<picture class>` run), or to a bare wrapper tag
    //   (the `<picture><b class>` run);
    // - drop the refusal of a `<picture/>` opener (the `<picture/>` run under
    //   the GitHub presets);
    // - in `_pictureHoldsNoImage`, answer false in place of passing a void
    //   tag (the `<br>` run), a closing tag of another name (the `x</b>`
    //   run), a `<` before no tag name (the `a < b` run) or an element
    //   holding text alone (the `<b>x</b>` run), or in place of true at a
    //   closing picture tag (the `</picture >` run), each under the GitHub
    //   presets;
    // - drop the `_pictureRefusedClose` rule (`<picture>` runs before a
    //   closer under MarkdownOptions()).
    const MarkdownOptions plain = MarkdownOptions(budgets: _lifted);
    const MarkdownOptions github = MarkdownOptions.github(budgets: _lifted);
    const MarkdownOptions comment = MarkdownOptions.githubComment(
      budgets: _lifted,
    );
    final List<(String, String Function(int n), List<MarkdownOptions>)>
    openers = <(String, String Function(int n), List<MarkdownOptions>)>[
      (
        'unclosed <picture>',
        (int n) => 'x ${'<picture>' * n}',
        <MarkdownOptions>[plain, github, comment],
      ),
      (
        'unclosed <kbd>',
        (int n) => 'x ${'<kbd>' * n}',
        <MarkdownOptions>[plain],
      ),
      (
        '<picture> before a closer',
        (int n) => 'x ${'<picture>' * n}y</picture>',
        <MarkdownOptions>[plain, github, comment],
      ),
      (
        '<picture> before an <img> and a closer',
        (int n) => 'x ${'<picture>' * n}<img src="a.png"></picture>',
        <MarkdownOptions>[plain, github, comment],
      ),
      (
        '<picture><b> before an <img> and a closer',
        (int n) => 'x ${'<picture><b>' * n}<img src="a.png"></picture>',
        <MarkdownOptions>[plain, github, comment],
      ),
      (
        '<picture class> before an <img> and a closer',
        (int n) => 'x ${'<picture class="c">' * n}<img src="a.png"></picture>',
        <MarkdownOptions>[plain, github, comment],
      ),
      (
        '<picture/> before an <img> and a closer',
        (int n) => 'x ${'<picture/>' * n}<img src="a.png"></picture>',
        <MarkdownOptions>[plain, github, comment],
      ),
      (
        '<picture><b class> before an <img> and a closer',
        (int n) =>
            'x ${'<picture><b class="c">' * n}<img src="a.png"></picture>',
        <MarkdownOptions>[plain, github, comment],
      ),
      (
        '<picture><br> before an <img> and a closer',
        (int n) => 'x ${'<picture><br>' * n}<img src="a.png"></picture>',
        <MarkdownOptions>[plain, github, comment],
      ),
      (
        '<picture>x</b> before an <img> and a closer',
        (int n) => 'x ${'<picture>x</b>' * n}<img src="a.png"></picture>',
        <MarkdownOptions>[plain, github, comment],
      ),
      (
        '<picture><b>x</b> before an <img> and a closer',
        (int n) => 'x ${'<picture><b>x</b>' * n}<img src="a.png"></picture>',
        <MarkdownOptions>[plain, github, comment],
      ),
      (
        '<picture></picture > before an <img> and a closer',
        (int n) => 'x ${'<picture></picture >' * n}<img src="a.png"></picture>',
        <MarkdownOptions>[plain, github, comment],
      ),
      (
        '<picture>a < b before an <img> and a closer',
        (int n) => 'x ${'<picture>a < b' * n}<img src="a.png"></picture>',
        <MarkdownOptions>[plain, github, comment],
      ),
      (
        '<picture><p> before a closer',
        (int n) => 'x ${'<picture><p>' * n}y</picture>',
        <MarkdownOptions>[plain, github, comment],
      ),
    ];
    for (final (
          String name,
          String Function(int n) text,
          List<MarkdownOptions> presets,
        )
        in openers) {
      // Five searches each read the text at most once, and the fragments
      // parsed hold the text at most once more.
      test('$name reads the text a bounded number of times', () {
        final int unit = text(2).length - text(1).length;
        for (final MarkdownOptions options in presets) {
          _expectLinear(
            _stepsAt((int n) => scan(text(n), options)),
            perUnit: 6 * unit,
            reason: '$options',
          );
        }
      });
    }

    // Mutation: drop the closing-tag check (`closeAt`), the
    // `maxHtmlBlockDepth <= 2` check, the first-letter check or the `/>`
    // check of the nested wrapper rule; an outer picture that holds the
    // <img> is then skipped and its `q` drawn.
    test('a nested bare <picture> is skipped only when it holds no image', () {
      String html(String source, MarkdownOptions options) =>
          _engine.parse(source, options: options).toHtml();
      const MarkdownOptions github = MarkdownOptions.github();
      // The outer picture holds `q` and the inner picture alone.
      expect(
        html('x <picture>q<picture><img src="a.png"></picture>', github),
        '<p>x q<img src="a.png" alt="" /></p>\n',
      );
      // `</picture >` closes the inner picture, so the outer one holds the
      // <img>.
      expect(
        html(
          'x <picture>q<picture></picture ><img src="a.png"></picture>',
          github,
        ),
        '<p>x <img src="a.png" alt="" /></p>\n',
      );
      // `<1>` is no tag to the fragment parser, so the outer picture holds
      // the <img>.
      expect(
        html('x <picture>q<1><img src="a.png"></picture>', github),
        '<p>x <img src="a.png" alt="" /></p>\n',
      );
      // `<b/>` closes itself, so the picture holds the <img>.
      expect(
        html('x <picture>q<b/><img src="a.png"></picture>', github),
        '<p>x <img src="a.png" alt="" /></p>\n',
      );
      // `</b>` closes the bold, so the outer picture holds the <img>.
      expect(
        html('x <picture>q<b>z</b><img src="a.png"></picture>', github),
        '<p>x <img src="a.png" alt="" /></p>\n',
      );
      // At a block depth of 2 the inner picture opens no level, so the
      // outer one holds the <img>.
      expect(
        html(
          'x <picture>q<picture><img src="a.png"></picture>',
          const MarkdownOptions.github(
            budgets: MarkdownBudgets(maxHtmlBlockDepth: 2),
          ),
        ),
        '<p>x <img src="a.png" alt="" /></p>\n',
      );
    });

    // Mutation: take `p`, `dd`, `td`, `tr` or `h1` out of
    // `_closedByOtherOpeningTags`; an opening tag of another name then
    // closes the element the picture holds, its own closing tag gives the
    // picture back the <img> after it, and the rule would skip a fragment
    // that gives a picture.
    test('a tag the wrapper rule accepts closes on its own closing tag', () {
      const List<String> tags = <String>[
        'picture', 'b', 'strong', 'i', 'em', 's', 'strike', 'del', 'ins', //
        'sub', 'sup', 'code', 'tt', 'samp', 'var', 'q', 'span', 'bdi', 'bdo',
        'ruby', 'rt', 'rp', 'kbd', 'small', 'mark', 'u', 'abbr', 'div',
        'section', 'article', 'aside', 'header', 'footer', 'nav', 'main',
        'figure', 'figcaption', 'blockquote', 'center', 'details', 'summary',
        'ul', 'ol', 'dl', 'li', 'dt', 'dd', 'table', 'thead', 'tbody',
        'tfoot', 'caption', 'colgroup', 'col', 'tr', 'td', 'th', 'p', 'h1',
        'h2', 'h3', 'h4', 'h5', 'h6', 'a', 'br', 'hr', 'img', 'source', 'pre',
        'address', 'font', 'script', 'style', 'textarea', 'title', 'xmp',
        'iframe', 'noembed', 'noframes', 'plaintext', 'svg', 'template',
        'select', 'option', 'button', 'form', 'object', 'applet', 'input',
        'meta', 'link', 'base', 'embed', 'param', 'track', 'wbr', 'area',
        'noscript', 'x-custom',
      ];
      const MarkdownOptions options = MarkdownOptions.github();
      final List<String> accepted = <String>[];
      for (final String held in tags) {
        if (htmlFragmentOpenTagKind(
              held,
              selfClosing: false,
              resolveHtml: true,
            ) !=
            HtmlFragmentOpenTagKind.closedByOwnTag) {
          continue;
        }
        accepted.add(held);
        for (final String other in tags) {
          for (final String tag in <String>[
            '<$other>',
            if (other != held && other != 'picture') ...<String>[
              '</$other>',
              '<$other></$other>',
            ],
          ]) {
            expect(
              parseInlinePictureFragment(
                '<picture><$held>$tag<img src="a.png"></picture>',
                SourceSpan.zero,
                options: options,
              ),
              isNull,
              reason: '<$held> then $tag',
            );
          }
        }
      }
      expect(accepted, containsAll(<String>['picture', 'b', 'div', 'span']));
      for (final String closedByOther in <String>['p', 'li', 'h1', 'a', 'td']) {
        expect(accepted, isNot(contains(closedByOther)));
      }
    });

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
}
