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
        debugParseWholePictureFragment,
        debugResetHtmlInlineTrimSteps,
        debugWholePictureFragmentTokens,
        htmlTagNameOf,
        InlinePictureSweeps;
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

/// Bound per unit at n = 100,000 on the steps the readings of a run whose
/// readings each hold open elements no earlier one held take.
const int _heldStepsPerUnit = 1500;

/// The words of open elements the left readings of a run keep, at most, for
/// each opener: the elements, and a reading and index for each.
const int _snapshotWordsPerOpener =
    3 * MarkdownBudgets.defaultMaxHtmlBlockDepth + 4;

/// The most bytes a run holds for each code unit of its text besides its
/// tokens: the steps (8), the notes of open elements and the summaries of
/// elements.
const int _bytesPerCodeUnit = 37;

/// Holds the bytes [read] holds for its readings ([InlinePictureSweeps.
/// debugBytes]) to [_bytesPerCodeUnit] for each code unit of its text, and
/// [_snapshotWordsPerOpener] words and a reading's own fields for each
/// opener.
void _expectBoundedBytes(InlinePictureSweeps read, String reason) {
  final int openers = RegExp(
    '<picture',
    caseSensitive: false,
  ).allMatches(read.html).length;
  expect(
    read.debugBytes,
    lessThanOrEqualTo(
      _bytesPerCodeUnit * read.html.length +
          (4 * _snapshotWordsPerOpener + 80) * openers,
    ),
    reason: reason,
  );
}

/// The tokens the fragment parser reads for each reading of [read] at
/// [asked], each fragment parsed apart from its opener to the end of the
/// run.
int _fragmentTokens(
  InlinePictureSweeps read,
  Iterable<int> asked,
  MarkdownOptions options,
) {
  int tokens = 0;
  for (final int at in asked) {
    tokens += debugWholePictureFragmentTokens(
      read.html.substring(at),
      options: options,
    );
  }
  return tokens;
}

/// The most work the sweeps of a run take for each token the fragment
/// parser reads for the readings asked of it, besides two steps for each
/// code unit: the steps the run comes to, the tokens the sweeps read and
/// the summaries they take ([_expectWorkBound]).
const int _workPerFragmentToken = 10;

/// Holds the sweeps of [read] to the work bound. Each token a sweep reads
/// is one the fragment parser reads for a reading asked of it, or for one
/// such a reading takes the state of, and each reading is swept at most
/// twice, so the sweeps read at most twice the [fragmentTokens] of the
/// readings asked (T). Each step a sweep reads from reads a token, so it
/// comes to at most T such steps. On from each, and from each summary, it
/// looks at the step it lands on and passes at most one step that reads no
/// token and that an earlier sweep passed, and each other such step once
/// in all: at most 2 T and a step for each code unit. Each summary is
/// taken at a token a sweep read, at most T, and the steps from the start
/// of the run are walked once, a step for each code unit. That is at most
/// 5 T and two steps for each code unit.
void _expectWorkBound(
  InlinePictureSweeps read,
  int fragmentTokens,
  String reason,
) {
  expect(
    read.debugSweptTokens,
    lessThanOrEqualTo(2 * fragmentTokens),
    reason: 'tokens, $reason',
  );
  expect(
    read.debugVisitedSteps + read.debugSweptTokens + read.debugJumps,
    lessThanOrEqualTo(
      _workPerFragmentToken * fragmentTokens + 2 * read.html.length,
    ),
    reason: 'work, $reason',
  );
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

    // Mutation: treat `/>` on an element that is not void as empty under
    // html5, so `<b/>`, `<a id="k"/>`, `<kbd/>` and `<i/>` at the limit are
    // read as empty elements instead of kept as text.
    test('a tag written with /> that is not void opens an element and is text '
        'past the limit', () {
      expect(_html('<b>x<b/>y</b>', 1), '<p><b>x&lt;b/&gt;y</b></p>\n');
      final String open = '<b>' * 64;
      final String close = '</b>' * 64;
      final MarkdownDocument doc = _engine.parse(
        'x $open<a id="k"/><kbd/><i/>y$close',
        options: const MarkdownOptions.github(),
      );
      expect(
        doc.toHtml(),
        '<p>x $open&lt;a id=&quot;k&quot;/&gt;&lt;kbd/&gt;&lt;i/&gt;y$close</p>\n',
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

    // Mutation: the depth check reading GitHub's phrasing tags in place of
    // the tags the tag set keeps, so the marks past the limit open.
    test('the engine tag set nests its phrasing tags to the limit', () {
      final MarkdownOptions engine = const MarkdownOptions.github().copyWith(
        htmlTagSet: MarkdownHtmlTagSet.engine,
      );
      final String html = _engine
          .parse('x ${'<mark>' * 1000}y', options: engine)
          .toHtml();
      expect('<mark>'.allMatches(html), hasLength(64));
      expect('&lt;mark&gt;'.allMatches(html), hasLength(1000 - 64));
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
    //   each opener then reads to the end of the text (the unclosed runs);
    // - never give the run's tokenizer its index of patterns (no
    //   `_scanIndex` in `InlinePictureSweeps._stepFrom`); each skipped
    //   element and comment then reads to the end (the `<script>`,
    //   `<textarea>`, `<iframe>` and `<!--` runs);
    // - read a nested element's end afresh in `_HtmlScanIndex.nestedEnd`
    //   (drop the `ends` lookups); each `<iframe>` then reads to the end (the
    //   `<iframe>` run);
    // - drop the `_pictureRefusedClose` rule (`<picture>` runs before a
    //   closer under MarkdownOptions());
    // - pass each step that reads no token one at a time on every walk
    //   (drop the second loop of `InlinePictureSweeps._land`); each reading
    //   of the `<picture><!x` run, whose `<!x<picture>` steps are bogus
    //   comments, then walks every one after it, and each is counted where
    //   it is looked up.
    const MarkdownOptions plain = MarkdownOptions(budgets: _lifted);
    const MarkdownOptions github = MarkdownOptions.github(budgets: _lifted);
    const MarkdownOptions comment = MarkdownOptions.githubComment(
      budgets: _lifted,
    );
    const List<MarkdownOptions> presets = <MarkdownOptions>[
      plain,
      github,
      comment,
    ];
    // Each run repeats its unit n times between `x ` and its end.
    const String image = '<img src="a.png"></picture>';
    final List<(String, String)> openers = <(String, String)>[
      ('<picture>', ''),
      ('<kbd>', ''),
      ('<picture>', 'y</picture>'),
      ('<picture>', image),
      ('<picture><b>', image),
      ('<picture class="c">', image),
      ('<picture/>', image),
      ('<picture><b class="c">', image),
      ('<picture><br>', image),
      ('<picture>x</b>', image),
      ('<picture><b>x</b>', image),
      ('<picture></picture >', image),
      ('<picture>a < b', image),
      ('<picture><p>', 'y</picture>'),
      ('<picture><li>', image),
      ('<picture><p>', image),
      ('<picture><td>', image),
      ('<picture><tr>', image),
      ('<picture><dt>', image),
      ('<picture><h1>', image),
      ('<picture><a>', image),
      ('<picture><thead>', image),
      ('<picture><colgroup>', image),
      ('<picture-x>', image),
      ('<picture><img>', '</picture>'),
      ('<picture><img src="">', '</picture>'),
      ('<picture><source>', '</picture>'),
      ('<picture><script>', image),
      ('<picture><textarea>', image),
      ('<picture><iframe>', image),
      ('<picture><!--', image),
      ('<picture><!-- a --!>', image),
      ('<picture><!-- -- --', image),
      ('<picture><![CDATA[a>b', image),
      ('<picture><?pi a>b', image),
      ('<picture><!x', image),
      ('<picture><b a="', image),
      ('<picture><b a="', 'x"$image'),
    ];
    for (final (String unit, String end) in openers) {
      // Each opener's reading goes at most `maxHtmlBlockDepth` levels deep
      // before it comes to open elements an earlier reading had or its
      // picture can get no more children, and each level reads a unit.
      test('$unit runs before ${end.isEmpty ? 'no closer' : end} read the '
          'text a bounded number of times', () {
        String text(int n) => 'x ${unit * n}$end';
        final int perUnit =
            MarkdownBudgets.defaultMaxHtmlBlockDepth * unit.length;
        // `<kbd>` reads ahead only when the fragment parser does not read it.
        for (final MarkdownOptions options
            in unit == '<kbd>' ? const <MarkdownOptions>[plain] : presets) {
          _expectLinear(
            _stepsAt((int n) => scan(text(n), options)),
            perUnit: perUnit,
            reason: '$options',
          );
        }
      });
    }

    // Units of two or more kinds in an order a seed picks, between `x ` and
    // an image and a closer: no reading comes to the open elements of an
    // earlier one, so each stops once its picture, or before it has one the
    // root, can get no more children.
    const List<String> everyKind = <String>[
      '<picture>', '<picture><b>', '<picture><i>', '<picture class="c">',
      '<picture/>', '<picture-x>', '<picture><b class="c">', '<picture><br>',
      '<picture>x</b>', '<picture><b>x</b>', '<picture></picture >',
      '<picture>a < b', '<picture><p>', '<picture><li>', '<picture><li/>',
      '<picture><ul>', '<picture><ol>', '<picture><dl>', '<picture><dt>',
      '<picture><dd>', '<picture><td>', '<picture><th>', '<picture><tr>',
      '<picture><thead>', '<picture><caption>', '<picture><colgroup>',
      '<picture><table>', '<picture><h1>', '<picture><h2>', '<picture><div>',
      '<picture><hr>', '<picture><a>', '<picture><span>', '<picture><img>',
      '<picture><img src="">', '<picture><source>', '<picture><script>',
      '<picture><textarea>', '<picture><iframe>', '<picture><!--',
      '<picture><!x', '<picture><b a="', //
    ];
    final Map<String, List<String>> shuffled = <String, List<String>>{
      '<b>, <i> and <u>': <String>[
        '<picture><b>', '<picture><i>', '<picture><u>', //
      ],
      '<p>, <li> and <b>': <String>[
        '<picture><p>', '<picture><li>', '<picture><b>', //
      ],
      'table parts and <b>': <String>[
        '<picture><td>', '<picture><th>', '<picture><tr>', '<picture><thead>',
        '<picture><caption>', '<picture><b>', //
      ],
      'list parts and <i>': <String>[
        '<picture><li>', '<picture><ul>', '<picture><ol>', '<picture><dl>',
        '<picture><dt>', '<picture><dd>', '<picture><i>', //
      ],
      'headings, <p>, <div>, <a> and <b>': <String>[
        '<picture><h1>', '<picture><h2>', '<picture><p>', '<picture><div>',
        '<picture><a>', '<picture><b>', //
      ],
      '<picture-x>, <b> and <i>': <String>[
        '<picture-x>', '<picture><b>', '<picture><i>', //
      ],
      'every kind': everyKind,
    };
    String shuffledRun(List<String> units, int n, int seed) {
      final math.Random random = math.Random(seed);
      final StringBuffer text = StringBuffer('x ');
      for (int i = 0; i < n; i++) {
        text.write(units[random.nextInt(units.length)]);
      }
      return '$text$image';
    }

    // The worst count over the seeds read at [n]: more at the smaller n.
    int worstOverSeeds(int n, int Function(int seed) count) {
      int worst = 0;
      for (
        int seed = 0;
        seed <
            (n == 1000
                ? 12
                : n == 10000
                ? 3
                : 1);
        seed++
      ) {
        worst = math.max(worst, count(seed));
      }
      return worst;
    }

    // Mutation: never stop a sweep where its reading's picture, or the
    // root, can get no more children (`_kindPass` and `_held` in
    // `InlinePictureSweeps._sweep` never asked); each reading then reads to
    // the closer (the `<p>, <li> and <b>`, table parts, list parts and
    // headings runs).
    for (final MapEntry<String, List<String>> family in shuffled.entries) {
      final int longest = family.value.fold(
        0,
        (int longest, String unit) => math.max(longest, unit.length),
      );
      test('${family.key} in random orders read the text a bounded number '
          'of times', () {
        for (final MarkdownOptions options in presets) {
          _expectLinear(
            _stepsAt(
              (int n) => worstOverSeeds(
                n,
                (int seed) => scan(shuffledRun(family.value, n, seed), options),
              ),
            ),
            perUnit: MarkdownBudgets.defaultMaxHtmlBlockDepth * longest,
            reason: '$options',
          );
        }
        for (final MarkdownOptions options in <MarkdownOptions>[
          github,
          comment,
        ]) {
          InlinePictureSweeps read(int n, int seed) {
            final String text = shuffledRun(family.value, n, seed).substring(2);
            final InlinePictureSweeps run = InlinePictureSweeps(
              text,
              options: options,
            );
            for (final Match opener in RegExp(
              '<picture',
              caseSensitive: false,
            ).allMatches(text)) {
              run.parseAt(opener.start, SourceSpan.zero);
            }
            return run;
          }

          _expectLinear(
            _stepsAt(
              (int n) => worstOverSeeds(n, (int seed) {
                final InlinePictureSweeps run = read(n, seed);
                _expectBoundedBytes(run, 'bytes at $n, seed $seed, $options');
                return run.debugSnapshotWords;
              }),
            ),
            perUnit: _snapshotWordsPerOpener,
            reason: 'kept open elements, $options',
          );
        }
      });
    }

    String drawn(math.Random random, int n, List<String> units) {
      final StringBuffer text = StringBuffer();
      for (int i = 0; i < n; i++) {
        text.write(units[random.nextInt(units.length)]);
      }
      return text.toString();
    }

    const List<String> styleOpeners = <String>[
      '<picture><b>', '<picture><i>', '<picture><u>', //
    ];
    const List<String> styleClosers = <String>['</b>', '</i>', '</u>'];
    // Runs whose readings each hold open elements no earlier reading held:
    // the style openers fill each reading's to maxHtmlBlockDepth on its own
    // first units and keep them past the image, while closing tags after it
    // can still close what each holds. The last three come from a search
    // over random mixes of every kind of tag a run reads.
    final Map<String, String Function(math.Random random, int n)>
    held = <String, String Function(math.Random random, int n)>{
      'an image before as many closers': (math.Random random, int n) =>
          'x ${drawn(random, n, styleOpeners)}<img src=x>'
          '${drawn(random, n, styleClosers)}</picture>',
      'an image before 40 closers of each': (math.Random random, int n) =>
          'x ${drawn(random, n, styleOpeners)}<img src=x>'
          '${'</b></i></u>' * 40}</picture>',
      'as many closers before an image': (math.Random random, int n) =>
          'x ${drawn(random, n, styleOpeners)}'
          '${drawn(random, n, styleClosers)}<img src=x></picture>',
      'an image before as many <b></b>': (math.Random random, int n) =>
          'x ${drawn(random, n, styleOpeners)}<img src=x>'
          '${'<b></b>' * n}</picture>',
      // Each <li> closes the one before it above the reading's own first
      // style tags.
      'list items over openers of each reading': (math.Random random, int n) {
        final StringBuffer text = StringBuffer('x ');
        for (int i = 0; i < n; i++) {
          text.write('<picture>');
          for (int j = random.nextInt(6); j >= 0; j--) {
            text.write(const <String>['<b>', '<i>', '<u>'][random.nextInt(3)]);
          }
          text.write('<li>');
        }
        return '$text<img src=x>${'</b></i></u>' * 40}</picture>';
      },
      // Every reading comes to the same closing tags at once. The closers
      // open nothing that stays open: under html5 `<p/>` opens a `p`, so the
      // `p` and `td` closers are written as an element and its end tag.
      'closers each reading comes to': (math.Random random, int n) =>
          'x ${drawn(random, n, const <String>['<picture><dl>', '<picture><u><x-a><q><em>', '<picture>`c` < < <b>', '<picture><q><em>', '<picture></kbd><span></zz>'])}'
          '${drawn(random, n, const <String>['<img>', '</nav></s></kbd>', '</caption>', '<p></p>', '<td></td>', '</td></ul></div>', '</em></b></dt>'])}'
          '</picture>',
    };
    // What the readings of every opener of [text] take, and hold.
    InlinePictureSweeps readAll(String text) {
      final String run = text.substring(text.indexOf('<picture'));
      final InlinePictureSweeps read = InlinePictureSweeps(
        run,
        options: github,
      );
      for (final Match opener in RegExp(
        '<picture',
        caseSensitive: false,
      ).allMatches(run)) {
        if (read.parseAt(opener.start, SourceSpan.zero) != null) {
          break;
        }
      }
      return read;
    }

    // Mutation: never stop a sweep where its reading's picture can get no
    // more children (`_kindPass` and `_held` in `InlinePictureSweeps._sweep`
    // never asked); each reading then reads to the closer (the list items
    // over openers and the closers each reading comes to).
    for (final MapEntry<String, String Function(math.Random random, int n)>
        family
        in held.entries) {
      test('${family.key} read the text a bounded number of times', () {
        _expectLinear(
          _stepsAt((int n) => scan(family.value(math.Random(n), n), github)),
          perUnit: _heldStepsPerUnit,
          reason: 'steps',
        );
        final List<InlinePictureSweeps> reads = <InlinePictureSweeps>[];
        _expectLinear(
          _stepsAt((int n) {
            reads.add(readAll(family.value(math.Random(n), n)));
            return reads.last.debugSweptTokens;
          }),
          perUnit: _heldStepsPerUnit,
          reason: 'tokens',
        );
        _expectLinear(
          <int>[
            for (final InlinePictureSweeps read in reads)
              read.debugSnapshotWords,
          ],
          perUnit: _snapshotWordsPerOpener,
          reason: 'kept open elements',
        );
        for (final InlinePictureSweeps read in reads) {
          _expectBoundedBytes(read, 'bytes at ${read.html.length}');
        }
      });
    }

    // What the readings the inline parser asks of [run] take, in its order
    // (each opener until one gives a node), and where those readings begin.
    (InlinePictureSweeps, List<int>) readAsked(
      String run,
      MarkdownOptions options, {
      bool armed = false,
    }) {
      final InlinePictureSweeps read = InlinePictureSweeps(
        run,
        options: options,
        debugArmed: armed,
      );
      final List<int> asked = <int>[];
      for (final Match opener in RegExp(
        '<picture',
        caseSensitive: false,
      ).allMatches(run)) {
        asked.add(opener.start);
        if (read.parseAt(opener.start, SourceSpan.zero) != null) {
          break;
        }
      }
      return (read, asked);
    }

    // Parked: each opener's fragment parsed apart reads this family in time
    // that grows faster than the text, and so do the sweeps. Each
    // <colgroup> closes the one before it, and each `</picture >` the
    // picture before it; a reading whose element above its picture is a
    // later picture or a <colgroup> reads to the end, since a closing
    // `</picture >` or a <colgroup> can still come, and no summary passes
    // a picture element whose open elements above it reach
    // maxHtmlBlockDepth. The sweeps are held to the work bound here, not
    // to a linear one; their work is an eighth to a fifth of the fragment
    // parser's tokens on it, a fiftieth of the bound or less, so the
    // mutation that reddens the work bound is the one on the `<picture><!x`
    // run below.
    // Mutation: note the open elements four times as often (a
    // `_windowShift` of 3 in [InlinePictureSweeps]); the notes then take
    // more bytes for each code unit than the bound leaves them.
    test('closing pictures between column groups work within a bound of the '
        "fragment parser's tokens", () {
      String text(int n) =>
          '${drawn(math.Random(n), n, const <String>['<picture>', '<picture><i>', '<picture></picture >', '<colgroup>', '<b>x', '<em><x-a>'])}'
          '<source srcset="d.png" media="(prefers-color-scheme: dark)">'
          '<img src=x></picture>';
      for (final int n in <int>[1000, 4000]) {
        final (InlinePictureSweeps read, List<int> asked) = readAsked(
          text(n),
          github,
        );
        _expectWorkBound(read, _fragmentTokens(read, asked, github), 'n = $n');
        _expectBoundedBytes(read, 'bytes at n = $n');
      }
    });

    // Parked: random runs of picture openers, each followed by elements of
    // its own, among closing tags that close an element in some readings
    // and match none in others. Each reading keeps coming to open elements
    // no earlier reading had, so the readings share little, and each
    // opener's fragment parsed apart reads these runs in time that grows
    // faster than the text, as the sweeps do. The sweeps are held to the
    // work bound here, not to a linear one; their work is 0.4 to 0.9 of the
    // fragment parser's tokens on these runs, under a tenth of the bound,
    // and they hold no step that reads no token, so the mutation that
    // reddens the work bound is the one on the `<picture><!x` run below.
    // Mutation: note the open elements four times as often (a
    // `_windowShift` of 3 in [InlinePictureSweeps]); the notes then take
    // more bytes for each code unit than the bound leaves them.
    final Map<String, String Function(math.Random random, int n)>
    parked = <String, String Function(math.Random random, int n)>{
      // n units of `<picture><span><td/>`, `<picture>`, `<picture><i><b>`,
      // `</tr><b class="c"></div>`, `</h1></thead><span>` and
      // `<span></span></q>`, each followed one time in four by a closer
      // unit (`` `c` ``, `</ul></q></thead>`, `</ul>` or `</h1>`); then an
      // image, n / 4 closer units, `</b></i></u>` 40 times and the closer.
      'openers and stray closers before an image and more closers':
          (math.Random random, int n) {
            const List<String> units = <String>[
              '<picture><span><td/>', '<picture>', '<picture><i><b>',
              '</tr><b class="c"></div>', '</h1></thead><span>',
              '<span></span></q>', //
            ];
            const List<String> closers = <String>[
              '`c` ', '</ul></q></thead>', '</ul>', '</h1>', //
            ];
            final StringBuffer text = StringBuffer();
            for (int i = 0; i < n; i++) {
              text.write(units[random.nextInt(units.length)]);
              if (random.nextInt(4) == 0) {
                text.write(closers[random.nextInt(closers.length)]);
              }
            }
            text
              ..write('<img src="a.png" alt="q">')
              ..write(drawn(random, n ~/ 4, closers))
              ..write('</b></i></u>' * 40)
              ..write('</picture>');
            return text.toString();
          },
      // n units, each with even odds an opener unit (`<picture>` twice
      // over, `<picture><q>&amp;<span><b class="c">`,
      // `<picture><i><b class="c">`, `<picture class="c"><h1><blockquote>`,
      // `<picture></picture ><kbd><kbd>` or `<picture><i><u><x-a>`) or a
      // closer unit (`</u></dl></li>`, `</yy1>` or `</yy1></yy1>`); then an
      // image and the closer.
      'openers mixed with closers of other elements':
          (math.Random random, int n) {
            const List<String> units = <String>[
              '<picture>', '<picture><q>&amp;<span><b class="c">',
              '<picture><i><b class="c">',
              '<picture class="c"><h1><blockquote>',
              '<picture>', '<picture></picture ><kbd><kbd>',
              '<picture><i><u><x-a>', //
            ];
            const List<String> closers = <String>[
              '</u></dl></li>', '</yy1>', '</yy1></yy1>', //
            ];
            final StringBuffer text = StringBuffer();
            for (int i = 0; i < n; i++) {
              text.write(
                random.nextBool()
                    ? units[random.nextInt(units.length)]
                    : closers[random.nextInt(closers.length)],
              );
            }
            return '$text<img src=x></picture>';
          },
      // n units of `<picture><q>`, `<picture><b class="c">`,
      // `<picture></picture ><span><b class="c">`, `<picture>`,
      // `<picture><x-a>*e* ` and `</p></caption>`; then a source,
      // `</picture >` 40 times and the closer.
      'openers and closing pictures before a source and 40 closing pictures':
          (math.Random random, int n) =>
              '${drawn(random, n, const <String>['<picture><q>', '<picture><b class="c">', '<picture></picture ><span><b class="c">', '<picture>', '<picture><x-a>*e* ', '</p></caption>'])}'
              '<source srcset="e.png">${'</picture >' * 40}</picture>',
    };
    for (final MapEntry<String, String Function(math.Random random, int n)>
        family
        in parked.entries) {
      test("${family.key} work within a bound of the fragment parser's "
          'tokens', () {
        for (final int n in <int>[1000, 2000]) {
          final String text = family.value(math.Random(n), n);
          final (InlinePictureSweeps read, List<int> asked) = readAsked(
            text.substring(text.indexOf('<picture')),
            github,
          );
          _expectWorkBound(
            read,
            _fragmentTokens(read, asked, github),
            'n = $n',
          );
          _expectBoundedBytes(read, 'bytes at n = $n');
        }
      });
    }

    // Runs of every family the tests above read, and of nested pictures
    // and pre-picture openers, each read in the inline parser's order.
    final Map<String, String Function(int n)>
    workFamilies = <String, String Function(int n)>{
      for (final (String unit, String end) in openers)
        '$unit before $end': (int n) => '${unit * n}$end',
      for (final MapEntry<String, List<String>> family in shuffled.entries)
        family.key: (int n) => shuffledRun(family.value, n, 1).substring(2),
      for (final MapEntry<String, String Function(math.Random random, int n)>
          family
          in held.entries)
        family.key: (int n) {
          final String text = family.value(math.Random(n), n);
          return text.substring(text.indexOf('<picture'));
        },
      // Pictures nested past maxHtmlBlockDepth with closers among them:
      // each reading's picture stays open to the end (parked).
      'nested pictures': (int n) =>
          '<picture>${drawn(math.Random(n), n, <String>[...List<String>.filled(15, '<picture>'), ...List<String>.filled(4, '</picture >'), '<k1>'])}'
          '<source srcset=t.png><img src=t></picture>',
      // Openers whose element is popped before they get a picture.
      'emptied pre-picture openers': (int n) =>
          '<picture>${'<picturex></picturex>' * n}${'<img src=a>' * n}'
          '</picture>',
      'emptied pre-picture openers before sources': (int n) =>
          '<picture>${'<picturex></picturex>' * n}'
          '${'<source srcset=a>' * n}</picture>',
    };

    // The work bound ([_expectWorkBound]) holds on every family: those
    // the tests above hold to a linear bound, and those parked here, whose
    // fragments parsed apart read in time that grows faster than the text.
    // Mutation: pass each step that reads no token one at a time on every
    // walk (drop the second loop of `InlinePictureSweeps._land`); each
    // reading of the `<picture><!x` run then walks every bogus comment
    // after it.
    test('the sweeps of every family work within a bound of the fragment '
        "parser's tokens", () {
      for (final MapEntry<String, String Function(int n)> family
          in workFamilies.entries) {
        final (InlinePictureSweeps read, List<int> asked) = readAsked(
          family.value(400),
          github,
        );
        _expectWorkBound(
          read,
          _fragmentTokens(read, asked, github),
          family.key,
        );
      }
    });

    // Mutation: note the open elements four times as often (a
    // `_windowShift` of 3 in [InlinePictureSweeps]); the notes then take
    // more bytes for each code unit than the bound leaves them.
    test('the runs of every family hold a bounded number of bytes', () {
      for (final MapEntry<String, String Function(int n)> family
          in workFamilies.entries) {
        for (final MarkdownOptions options in <MarkdownOptions>[
          github,
          comment,
        ]) {
          _expectBoundedBytes(
            readAsked(family.value(2000), options).$1,
            '${family.key}, $options',
          );
        }
      }
    });

    // Mutation: let a reading that read again alone take another's state
    // again (drop `!_rAlone[own]` before `_tryMerge` in
    // `InlinePictureSweeps._sweep`); the second reading then takes the
    // first's state at the same note each time it reads again, and the
    // sweeps pass twice the readings (the assert in `_sweep`).
    test('a reading that took a state whose picture got children after it '
        'reads again once, alone', () {
      final String text =
          "<picture><b title='<picture>'></b>${'<i>x</i>' * 40}"
          '<img src=a.png></picture>';
      final InlinePictureSweeps run = InlinePictureSweeps(
        text,
        options: github,
        debugArmed: true,
      );
      for (final Match opener in RegExp('<picture').allMatches(text)) {
        expect(
          run.parseAt(opener.start, SourceSpan.zero),
          debugParseWholePictureFragment(
            text.substring(opener.start),
            SourceSpan.zero,
            options: github,
          ),
          reason: '${opener.start}',
        );
      }
      expect(run.debugSweeps, lessThanOrEqualTo(2 * run.debugReadings));
    }, timeout: const Timeout(Duration(seconds: 20)));

    // Mutation: carry a fresh opener whose element is added where a group
    // of readings with no element yet has its first one as a reading of
    // its own (drop the `_join` in `InlinePictureSweeps._open`); each
    // emptied opener then stays carried, and each giving tag and each
    // added element looks at every one.
    test('the sweeps carry at most one reading for each depth', () {
      for (final String family in <String>[
        'emptied pre-picture openers',
        'emptied pre-picture openers before sources',
      ]) {
        final List<InlinePictureSweeps> reads = <InlinePictureSweeps>[];
        _expectLinear(
          _stepsAt((int n) {
            reads.add(readAsked(workFamilies[family]!(n), github).$1);
            return reads.last.debugCarriedVisits;
          }),
          perUnit: 4,
          reason: family,
        );
        for (final InlinePictureSweeps read in reads) {
          expect(
            read.debugCarriedVisits,
            lessThanOrEqualTo(2 * (read.debugSweptTokens + read.debugReadings)),
            reason: '$family at ${read.html.length}',
          );
        }
      }
    });

    // Mutation: build the run's own tables when it is made (call `_arm`,
    // `_scanTags` and `_buildChain` in the [InlinePictureSweeps]
    // constructor); a run whose sweeps read fewer tokens than its text has
    // code units then reads its text again for them.
    test('a run whose sweeps read less than its length builds no table of '
        'its own', () {
      final math.Random random = math.Random(3);
      for (final String run in <String>[
        '<picture>${drawn(random, 20000, const <String>['<b>', '</b>', '<td>', '<li>', '<x-a>', '</x-a>', '<p>', 'te ', '<br>', '<!-- n -->', '<i k=v>', '</table>'])}'
            '<img src=x></picture>',
        workFamilies['emptied pre-picture openers']!(5000),
        workFamilies['emptied pre-picture openers before sources']!(5000),
      ]) {
        final InlinePictureSweeps read = readAsked(run, github).$1;
        expect(read.debugSweptTokens, lessThan(run.length));
        expect(
          <bool>[
            read.debugBuiltScan,
            read.debugBuiltChain,
            read.debugBuiltNotes,
            read.debugBuiltIndex,
            read.debugSummaryWords > 0,
          ],
          everyElement(isFalse),
          reason: run.substring(0, 40),
        );
      }
    });

    // Mutation: read a tag's name in the run's scan of the tags left with a
    // reader of its own that stops at `-` or `:` (in place of
    // `_tagNameEnd` in `InlinePictureSweeps._scanTags`); `</x-a>` and
    // `</b:x>` are then left out, and a sweep stops while one can still
    // close the element its picture holds open.
    test("the run's scan of the tags left holds every tag a step reads", () {
      const List<String> pieces = <String>[
        '<b>', '</b>', '<x-a>', '</x-a>', '<X-A k=v>', '</X-a >', '<b:x>',
        '</b:x>', '<li>', '</li>', '<td/>', '<tr>', '<p a="<b>">', "<i b='",
        "'>", '"', '<!--', '-->', '<script>', '</script>', '<1>', '< b>',
        '</ x>', 'x', ' ', '<picture>', '</picture >', '<img src=a>', //
      ];
      final math.Random random = math.Random(7);
      for (int round = 0; round < 40; round++) {
        final StringBuffer html = StringBuffer('<picture>');
        for (int i = random.nextInt(400); i >= 0; i--) {
          html.write(pieces[random.nextInt(pieces.length)]);
        }
        html.write('<img src=a></picture>');
        final String text = html.toString();
        final InlinePictureSweeps read = InlinePictureSweeps(
          text,
          options: github,
        );
        final int horizon = read.debugHorizon;
        final List<int> searches = read.debugLastSearches;
        for (
          int lt = text.indexOf('<');
          lt != -1;
          lt = text.indexOf('<', lt + 1)
        ) {
          for (final (String name, bool closing, List<int> rules, int at)
              in read.debugStepTags(lt)) {
            if (at >= horizon) {
              continue;
            }
            if (closing) {
              expect(
                read.debugLastClose(name),
                greaterThanOrEqualTo(at),
                reason: '</$name> at $at in $text',
              );
            }
            for (final int rule in rules) {
              expect(
                searches[rule],
                greaterThanOrEqualTo(at),
                reason: '<$name> at $at in $text',
              );
            }
          }
        }
      }
      // A closing tag whose name holds `-` or `:` can still close the
      // element above the picture.
      for (final String name in <String>['x-a', 'b:x']) {
        final String text =
            '<picture><$name>${'<b></b>' * 200}</$name><img src=a.png>'
            '</picture>';
        expect(
          InlinePictureSweeps(
            text,
            options: github,
            debugArmed: true,
          ).parseAt(0, SourceSpan.zero),
          debugParseWholePictureFragment(
            text,
            SourceSpan.zero,
            options: github,
          ),
          reason: name,
        );
      }
    });

    // Mutation: keep a summary of an element after an element above it was
    // left out for want of room (drop the `_droppedBit` return of
    // `InlinePictureSweeps._ended`); the last fragment's reading, which
    // adds the first `<u>` one level lower, then takes an earlier reading's
    // summary of it, passes the `<i>` and the second `<u>` it has room
    // for, and gives the picture the <img>. Each `%` makes a tag the
    // inline parser leaves as text, so it asks each opener inside one; the
    // thirty-two hidden openers before the `<u>` read the text often
    // enough for the run to build its summaries itself.
    test('a summary is taken only where the element had room for every one '
        'above it', () {
      const String tail =
          "<b title='<picture>' %><u><i><u></u><img src=a.png></i></u>"
          '</picture>';
      const MarkdownOptions options = MarkdownOptions.github(
        budgets: MarkdownBudgets(maxHtmlBlockDepth: 5),
      );
      for (final (String text, bool armed) in <(String, bool)>[
        ('<picture>$tail', true),
        ("<picture>${"<br title='<picture>' %>" * 32}$tail", false),
      ]) {
        final (InlinePictureSweeps run, List<int> asked) = readAsked(
          text,
          options,
          armed: armed,
        );
        expect(asked, hasLength(RegExp('<picture').allMatches(text).length));
        for (final int at in asked) {
          expect(
            run.parseAt(at, SourceSpan.zero),
            debugParseWholePictureFragment(
              text.substring(at),
              SourceSpan.zero,
              options: options,
            ),
            reason: '$at in $text',
          );
        }
        expect(run.debugSummaryWords, greaterThan(0), reason: text);
        expect(
          _engine.parse('x $text', options: options).toHtml(),
          contains('<i><img src="a.png" alt="" /></i>'),
          reason: text,
        );
      }
    });

    // Mutation: give each reading left at a position a copy of its own of
    // the sweep's open elements (make a new one on every
    // `InlinePictureSweeps._snapshot`); the readings the `</div>` leaves
    // then keep one copy each.
    test('the readings left at one position keep one copy of the open '
        'elements', () {
      final int pictures = MarkdownBudgets.defaultMaxHtmlBlockDepth - 3;
      final String text =
          '<picture><div>${'<picture>' * pictures}</div><img src=a.png>'
          '</picture>';
      final InlinePictureSweeps run = readAll(text);
      expect(run.debugReadings, pictures + 1);
      expect(
        run.debugSnapshotWords,
        inInclusiveRange(1, _snapshotWordsPerOpener),
      );
    });

    // Mutation: keep the attributes of every tag the readings read (pass
    // `keptAttributes: null` to the run's tokenizer); the tokens of the
    // style tags then hold theirs, one map for each tag.
    test('the readings keep the attributes of <img> and <source> alone', () {
      for (final int n in <int>[10, 1000]) {
        final InlinePictureSweeps read = readAll(
          'x ${'<picture><b class="c" title=t><i id=q>' * n}'
          '<source srcset="d.png" media="(prefers-color-scheme: dark)">'
          '<img src=x alt=y></picture>',
        );
        expect(read.debugAttributes, 4, reason: '$n');
      }
    });

    // Mutations, each red here:
    // - leave the closing tags out of the run's scan of the tags left (no
    //   `closes[name]` or `_lastEnds[name]` for a closing tag in
    //   `InlinePictureSweeps._scanTags`); a sweep then stops while a
    //   closing tag can still close the element its picture holds open, and
    //   misses the children after it;
    // - keep a summary of an element after an element above it was left
    //   out for want of room (drop the `_droppedBit` return of
    //   `InlinePictureSweeps._ended`); the summary then differs from its
    //   element's steps read alone at depths 2, 3 and 5.
    // Half the rounds build the run's own tables from the start
    // ([InlinePictureSweeps] `debugArmed`).
    test('each fragment of a run, read in any order, gives what the whole '
        'fragment gives', () {
      const List<String> pieces = <String>[
        '<picture>', '<picture>', '<picture>', '<PICTURE>', '<picture/>',
        '<picture-x>', '</picture >', '</picture-x>', '<b>', '</b>', '<i>',
        '</i>', '<u>', '<p>', '</p>', '<p/>', '<li>', '</li>', '<li/>', '<ul>',
        '</ul>', '<ol>', '<dl>', '</dl>', '<dt>', '<dd>', '<td>', '</td>',
        '<td/>', '<th>', '<tr>', '</tr>', '<thead>', '<tbody>', '<caption>',
        '<colgroup>', '<table>', '</table>', '<h1>', '<h2>', '</h2>', '<div>',
        '</div>', '<hr>', '<a>', '</a>', '<br>', '<img>', '<img src="a.png">',
        '<source srcset="d.png" media="(prefers-color-scheme: dark)">',
        '<script>', '</script>', '<iframe>', '</iframe>', '<!--', '-->',
        '--!>', '<![CDATA[', '<?x ', '<b a="', '"', "<li a='>'>", 'x', ' ', //
      ];
      final math.Random random = math.Random(11);
      for (final int depth in <int>[2, 3, 5, 32]) {
        for (final MarkdownOptions options in <MarkdownOptions>[
          MarkdownOptions.github(
            budgets: MarkdownBudgets(maxHtmlBlockDepth: depth),
          ),
          MarkdownOptions.githubComment(
            budgets: MarkdownBudgets(maxHtmlBlockDepth: depth),
          ),
        ]) {
          for (int round = 0; round < 300; round++) {
            final StringBuffer html = StringBuffer('<picture>');
            for (int i = random.nextInt(40); i >= 0; i--) {
              html.write(pieces[random.nextInt(pieces.length)]);
            }
            html.write('</picture>');
            final String text = html.toString();
            final List<int> openers = <int>[
              for (final Match m in RegExp(
                '<picture',
                caseSensitive: false,
              ).allMatches(text))
                m.start,
            ];
            if (round.isOdd) {
              openers.shuffle(random);
            }
            final InlinePictureSweeps run = InlinePictureSweeps(
              text,
              options: options,
              debugArmed: round % 4 >= 2,
            );
            for (final int at in openers) {
              expect(
                run.parseAt(at, SourceSpan.zero),
                debugParseWholePictureFragment(
                  text.substring(at),
                  SourceSpan.zero,
                  options: options,
                ),
                reason: 'depth $depth, $at in $text',
              );
            }
            // Each summary the sweeps made is what its element's steps
            // give read again alone.
            run.debugCheckSummaries();
          }
        }
      }
    });

    // Mutation: in the scan index's branch of the comment end, find no
    // `--!>` (`final int bang = -1;`) -> the armed run reads the comment on
    // to the end of the text and gives no picture, where the whole
    // fragment's reading ends the comment at `--!>` and gives the image.
    // Mutation: take the later of the two closers (`close > bang`) -> the
    // armed run ends the comment at the `-->` after the image and so reads
    // the image as comment text, where the whole fragment's reading ends it
    // at the `--!>` before the image.
    test('an armed run ends a comment at --!> as the whole fragment does', () {
      for (final MarkdownOptions options in <MarkdownOptions>[
        const MarkdownOptions.github(),
        const MarkdownOptions.githubComment(),
      ]) {
        for (final String text in <String>[
          '<picture><!-- a --!><img src="a.png"></picture>',
          '<picture><!-- a --!> b --><img src="a.png"></picture>',
          '<picture><!-- a --!><img src="a.png"> --></picture>',
          '<picture><![CDATA[ a ><img src="a.png"> ]]></picture>',
          '<picture><?x ><img src="a.png"> ?></picture>',
        ]) {
          final MarkdownInlineNode? whole = debugParseWholePictureFragment(
            text,
            SourceSpan.zero,
            options: options,
          );
          expect(whole, isA<ImageNode>(), reason: text);
          expect(
            InlinePictureSweeps(
              text,
              options: options,
              debugArmed: true,
            ).parseAt(0, SourceSpan.zero),
            whole,
            reason: text,
          );
        }
      }
    });

    // Mutation: let a summary take a sweep past a carried reading's first
    // element (drop the `_cBase.last != _top` check before `_jump` in
    // `InlinePictureSweeps._open`); the first fragment's reading, whose
    // first element is then the picture the later opener's sweep summed up,
    // misses the children of its picture.
    test('a reading whose first element an earlier sweep summed up reads the '
        'children of its picture', () {
      for (final String text in <String>[
        '<picture-x></picture-x><picture><img src=a></picture>',
        '<picture-x></picture-x><picture>'
            '<source srcset="d.png" media="(prefers-color-scheme: dark)">'
            '<img src=a></picture>',
      ]) {
        final InlinePictureSweeps run = InlinePictureSweeps(
          text,
          options: github,
          debugArmed: true,
        );
        for (final Match opener in RegExp(
          '<picture',
          caseSensitive: false,
        ).allMatches(text).toList().reversed) {
          expect(
            run.parseAt(opener.start, SourceSpan.zero),
            debugParseWholePictureFragment(
              text.substring(opener.start),
              SourceSpan.zero,
              options: github,
            ),
            reason: '${opener.start} in $text',
          );
        }
        expect(run.debugCheckSummaries(), greaterThan(0), reason: text);
      }
    });

    // Mutation: leave `dl` out of the elements an opening `<li>` does not
    // search past (`_openingTagCloseRules`); the `<li>` inside the `<dl>`
    // then closes the outer one and the picture holds the <img>.
    test('each tag in a picture closes the elements the fragment parser '
        'closes', () {
      const MarkdownOptions github = MarkdownOptions.github();
      // Whether the <img> after each tag list is a child of the picture:
      // the closed replacement tag, or the closing tag, at the end closes
      // back to the picture unless an element it stops at is open.
      const Map<String, bool> holdsImage = <String, bool>{
        '<a><a></a>': true,
        '<a><a/>': false,
        '<a><ul><a></a>': false,
        '<li><li></li>': true,
        '<li><dl><li></li>': false,
        '<li><ul><li></li>': false,
        '<dt><dd></dd>': true,
        '<dd><ol><dt></dt>': false,
        '<td><th></th>': true,
        '<td><table><td></td>': false,
        '<tr><tr></tr>': true,
        '<tr><table><tr></tr>': false,
        '<th><caption></caption>': true,
        '<td><table><caption></caption>': false,
        '<p><div></div>': true,
        '<p><li><div></div>': false,
        '<h1><h2></h2>': true,
        '<h1><li><h2></h2>': false,
        '<li><ul></li>': false,
        '<li><dl></li>': true,
        '<ul><dl></ul>': false,
        '<ul><li></ul>': true,
        '<td><table></td>': false,
        '<b><caption></b>': false,
        '<b><div></b>': true,
        '<table><tr><td></table>': true,
        '<dt><dl></dt>': false,
        '<dl><ul></dl>': false,
        '<tr><table></tr>': false,
        '<thead><table></thead>': false,
      };
      holdsImage.forEach((String tags, bool image) {
        final String html = '<picture>$tags<img src="a.png"></picture>';
        expect(
          debugParseWholePictureFragment(
                html,
                SourceSpan.zero,
                options: github,
              ) !=
              null,
          image,
          reason: tags,
        );
        expect(
          InlinePictureSweeps(
                html,
                options: github,
              ).parseAt(0, SourceSpan.zero) !=
              null,
          image,
          reason: tags,
        );
      });

      // Mutation: bypass `_openingTagCloseRules` for `'colgroup'` in
      // `InlinePictureSweeps` -> armed sweeps diverge from
      // `debugParseWholePictureFragment` on `<colgroup><tr>` and `<td><caption>`.
      const List<String> colgroupCases = <String>[
        '<table><caption><picture><colgroup><tr><picture><img src="https://example.com/a.png"></picture>',
        '<table><tr><td><picture><caption><picture><img src="https://example.com/b.png"></picture>',
      ];
      for (final String text in colgroupCases) {
        final List<int> openers = <int>[
          for (final Match m in RegExp('<picture').allMatches(text)) m.start,
        ];
        for (final bool armed in <bool>[false, true]) {
          final InlinePictureSweeps sweeps = InlinePictureSweeps(
            text,
            options: github,
            debugArmed: armed,
          );
          for (final int at in openers) {
            expect(
              sweeps.parseAt(at, SourceSpan.zero),
              debugParseWholePictureFragment(
                text.substring(at),
                SourceSpan.zero,
                options: github,
              ),
              reason: 'armed=$armed at=$at in $text',
            );
          }
        }
      }
    });

    // Mutation: drop the `maxHtmlBlockDepth` budget from the tree builder's
    // push (`stack.length < maxDepth`); the outer picture then holds no
    // image at a block depth of 2.
    test('a nested <picture> holds what the fragment parser puts in it', () {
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
      // Void `<br/>` closes itself, so the picture holds the <img>; under
      // html5 `<b/>` stays open, so `<b>` holds the <img> instead.
      expect(
        html('x <picture>q<br/><img src="a.png"></picture>', github),
        '<p>x <img src="a.png" alt="" /></p>\n',
      );
      expect(
        html('x <picture>q<b/><img src="a.png"></picture>', github),
        '<p>x q<b><img src="a.png" alt="" /></b></p>\n',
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
