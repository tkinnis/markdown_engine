import 'dart:isolate';
import 'dart:math' as math;

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/html_block_parser.dart'
    show
        debugHtmlInlineTrimSteps,
        debugParseWholePictureFragment,
        debugResetHtmlInlineTrimSteps,
        InlinePictureRun;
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

/// Bounds per unit on what the readings of a run of units in random order
/// hold at n = 100,000: the states they record, and the lists of open
/// elements they come to.
const int _shuffledStatesPerUnit = 4;
const int _shuffledEntriesPerUnit = 10;

/// Bounds per unit at n = 100,000 on what the readings of a run whose
/// readings each hold open elements no earlier one held take and hold: the
/// steps, the states they record, and the lists of open elements and trail
/// steps they keep.
const int _heldStepsPerUnit = 1500;
const int _heldStatesPerUnit = 6;
const int _heldEntriesPerUnit = 20;

/// The most bytes a run may hold for its readings per code unit of its
/// text ([InlinePictureRun.debugBytes]), in every family read here.
const int _bytesPerCodeUnit = 112;

/// Holds the bytes [read] holds for its readings to [_bytesPerCodeUnit]
/// for each code unit of its text.
///
/// Mutation: give each entry a row of its own of the elements the searches
/// find (take `searches != 0` as true in `InlinePictureRun._entryAboveTag`);
/// the entries of tags no search ends at then take nine words more each,
/// past the bound on the style openers before an image and as many closers
/// or 40 closers of each, and on the closing pictures between column groups.
void _expectBoundedBytes(InlinePictureRun read, String reason) {
  expect(
    read.debugBytes,
    lessThanOrEqualTo(_bytesPerCodeUnit * read.html.length),
    reason: reason,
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
    //   each opener then reads to the end of the text (the unclosed runs);
    // - in `InlinePictureRun._read`, never take an earlier reading's state
    //   (drop the `earlier` lookup); each opener whose picture can still
    //   get children then reads to the closer (the `<li>`, `<p>`, `<td>`,
    //   `<tr>`, `<dt>`, `<h1>`, `<a>`, `<thead>`, `<colgroup>` and `<!x`
    //   runs under the GitHub presets);
    // - give the run's tokenizer no `_HtmlScanIndex`; each skipped element
    //   and comment then reads to the end (the `<script>`, `<textarea>`,
    //   `<iframe>` and `<!--` runs);
    // - fold the picture's children from the index on each call of
    //   `_PictureReading._sourcesFrom` (keep the picture in place of the
    //   change points `_keepSources` makes); each reading that stops then
    //   folds the earlier picture's children again (the `<li>` run);
    // - read a nested element's end afresh in `_HtmlScanIndex.nestedEnd`
    //   (drop the `ends` lookups); each `<iframe>` then reads to the end (the
    //   `<iframe>` run);
    // - drop the `_pictureRefusedClose` rule (`<picture>` runs before a
    //   closer under MarkdownOptions()).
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

    // Mutations, each red on the runs named:
    // - drop the stop in `InlinePictureRun._read` once the picture, or the
    //   root, can get no more children (`pos > _heldAfter(...)`); each
    //   reading then reads to the closer (the `<b>, <i> and <u>` and
    //   `<picture-x>` runs);
    // - in `InlinePictureRun._reachFrom`, take every change to the open
    //   elements as leading to a child (`after = html.length` in `leave`);
    //   an element that a later one of its kind replaces in place then
    //   guards nothing below it (the table parts runs);
    // - record every position a reading reads (`_recordEvery = 1`); the
    //   recorded states pass their bound (the `<p>`, table parts, headings
    //   and every kind runs).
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
          InlinePictureRun read(int n, int seed) {
            final String text = shuffledRun(family.value, n, seed).substring(2);
            final InlinePictureRun run = InlinePictureRun(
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
              (int n) =>
                  worstOverSeeds(n, (int seed) => read(n, seed).debugStates),
            ),
            perUnit: _shuffledStatesPerUnit,
            reason: 'recorded states, $options',
          );
          _expectLinear(
            _stepsAt(
              (int n) => worstOverSeeds(n, (int seed) {
                final InlinePictureRun run = read(n, seed);
                _expectBoundedBytes(run, 'bytes at $n, seed $seed, $options');
                return run.debugEntries;
              }),
            ),
            perUnit: _shuffledEntriesPerUnit,
            reason: 'lists of open elements, $options',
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
      // Every reading comes to the same closing tags at once.
      'closers each reading comes to': (math.Random random, int n) =>
          'x ${drawn(random, n, const <String>['<picture><dl>', '<picture><u><x-a><q><em>', '<picture>`c` < < <b>', '<picture><q><em>', '<picture></kbd><span></zz>'])}'
          '${drawn(random, n, const <String>['<img>', '</nav></s></kbd>', '</caption>', '<p/><td/>', '</td></ul></div>', '</em></b></dt>'])}'
          '</picture>',
    };
    // What the readings of every opener of [text] take, and hold.
    InlinePictureRun readAll(String text, {int? cap}) {
      final String run = text.substring(text.indexOf('<picture'));
      final InlinePictureRun read = InlinePictureRun(
        run,
        options: github,
        debugCap: cap,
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

    // Mutations, each red on the runs named:
    // - drop the skip in `InlinePictureRun._read` past the steps that change
    //   no open element (`stack.length > 2 && entry != -1` before
    //   `_nextChange`); each reading then reads every step to the closers
    //   (the runs with an image before closers);
    // - never follow an earlier reading (`_follow` answers `pos`); each
    //   reading then reads every list item (the list items runs);
    // - look a record up among every record of its position in
    //   `InlinePictureRun._follow` in place of by its size and hash; each
    //   reading then looks at every earlier one where all of them come to
    //   the closers (the closers each reading comes to).
    for (final MapEntry<String, String Function(math.Random random, int n)>
        family
        in held.entries) {
      test('${family.key} read the text a bounded number of times', () {
        _expectLinear(
          _stepsAt((int n) => scan(family.value(math.Random(n), n), github)),
          perUnit: _heldStepsPerUnit,
          reason: 'steps',
        );
        final List<InlinePictureRun> reads = <InlinePictureRun>[];
        _expectLinear(
          _stepsAt((int n) {
            reads.add(readAll(family.value(math.Random(n), n)));
            return reads.last.debugStates;
          }),
          perUnit: _heldStatesPerUnit,
          reason: 'recorded states',
        );
        _expectLinear(
          <int>[for (final InlinePictureRun read in reads) read.debugEntries],
          perUnit: _heldEntriesPerUnit,
          reason: 'lists of open elements',
        );
        _expectLinear(
          <int>[for (final InlinePictureRun read in reads) read.debugTrail],
          perUnit: _heldEntriesPerUnit,
          reason: 'trail steps',
        );
        for (final InlinePictureRun read in reads) {
          _expectBoundedBytes(read, 'bytes at ${read.html.length}');
        }
      });
    }

    // Mutation: end every record of a reading where it follows another
    // (`reading.end(pos)` for `reading.close(kept + 1, pos)` in
    // `InlinePictureRun._follow`); a reading that follows one which itself
    // followed another then goes on only to where that one did, so each
    // reading follows a chain that grows with the text.
    test('closing pictures between column groups read the text a bounded '
        'number of times once each depth has a reading', () {
      // Each <colgroup> closes the one before it, and each `</picture >` the
      // picture before it; a reading's own first units hold the elements
      // below its first <colgroup>, at one of up to maxHtmlBlockDepth
      // depths, and the readings that first come to each depth read the
      // text to its end by 10,000 units.
      String text(int n) =>
          'x ${drawn(math.Random(n), n, const <String>['<picture>', '<picture><i>', '<picture></picture >', '<colgroup>', '<b>x', '<em><x-a>'])}'
          '<source srcset="d.png" media="(prefers-color-scheme: dark)">'
          '<img src=x></picture>';
      final List<InlinePictureRun> reads = <InlinePictureRun>[
        for (final int n in <int>[10000, 100000]) readAll(text(n)),
      ];
      _expectLinear(<int>[
        for (final InlinePictureRun read in reads) read.debugSteps,
      ], perUnit: _heldStepsPerUnit);
      for (final InlinePictureRun read in reads) {
        _expectBoundedBytes(read, 'bytes at ${read.html.length}');
      }
    });

    // Mutation: keep the attributes of every tag the readings read (pass
    // `keptAttributes: null` to the run's tokenizer); the tokens of the
    // style tags then hold theirs, one map for each tag.
    test('the readings keep the attributes of <img> and <source> alone', () {
      for (final int n in <int>[10, 1000]) {
        final InlinePictureRun read = readAll(
          'x ${'<picture><b class="c" title=t><i id=q>' * n}'
          '<source srcset="d.png" media="(prefers-color-scheme: dark)">'
          '<img src=x alt=y></picture>',
        );
        expect(read.debugAttributes, 4, reason: '$n');
      }
    });

    // Mutations, each red here:
    // - intern an entry past the cap in `InlinePictureRun._entryAboveTag`
    //   (drop the `_entryCap` check); the entries pass the cap;
    // - record past the cap in `InlinePictureRun._read` (drop
    //   `_recorded < _recordCap`); the recorded states pass it;
    // - keep a trail step past the cap (drop `_trailed >= _entryCap`); the
    //   trail passes it.
    test('a run holds at most its cap of states, entries and trail steps, '
        'and each fragment still gives what the whole fragment gives', () {
      const int cap = 64;
      for (final String text in <String>[
        held['an image before as many closers']!(math.Random(1), 200),
        held['list items over openers of each reading']!(math.Random(2), 200),
        shuffledRun(everyKind, 200, 3),
      ]) {
        final String run = text.substring(text.indexOf('<picture'));
        final InlinePictureRun read = InlinePictureRun(
          run,
          options: github,
          debugCap: cap,
        );
        for (final Match opener in RegExp(
          '<picture',
          caseSensitive: false,
        ).allMatches(run)) {
          expect(
            read.parseAt(opener.start, SourceSpan.zero),
            debugParseWholePictureFragment(
              run.substring(opener.start),
              SourceSpan.zero,
              options: github,
            ),
            reason: '${opener.start} in $run',
          );
        }
        expect(read.debugStates, lessThanOrEqualTo(cap));
        // The root's entry is there before any is interned.
        expect(read.debugEntries, lessThanOrEqualTo(cap + 1));
        expect(read.debugTrail, lessThanOrEqualTo(cap));
      }
    });

    // Mutations, each red here:
    // - in `InlinePictureRun._reachFrom`, leave out the closing tags
    //   (`last = -1` for each element's name); a reading then stops while a
    //   closing tag can still close the element its picture holds open, and
    //   misses the children after it;
    // - start each fragment's reading with no `_PictureReading._rest`
    //   (`_rest = _PictureSources.none` in `join`); a reading that stops
    //   where an earlier one was then misses what that one's picture got
    //   after it.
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
        '<b a="', '"', "<li a='>'>", 'x', ' ', //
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
            final InlinePictureRun run = InlinePictureRun(
              text,
              options: options,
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
          }
        }
      }
    });

    // Mutation: leave `dl` out of the elements an opening `<li>` does not
    // search past (`_openingTagCloseRules`); the `<li>` inside the `<dl>`
    // then closes the outer one and the picture holds the <img>.
    test('each tag in a picture closes the elements the fragment parser '
        'closes', () {
      const MarkdownOptions github = MarkdownOptions.github();
      // Whether the <img> after each tag list is a child of the picture:
      // the opening tag that closes itself, or the closing tag, at the end
      // closes back to the picture unless an element it stops at is open.
      const Map<String, bool> holdsImage = <String, bool>{
        '<a><a/>': true,
        '<a><ul><a/>': false,
        '<li><li/>': true,
        '<li><dl><li/>': false,
        '<li><ul><li/>': false,
        '<dt><dd/>': true,
        '<dd><ol><dt/>': false,
        '<td><th/>': true,
        '<td><table><td/>': false,
        '<tr><tr/>': true,
        '<tr><table><tr/>': false,
        '<th><caption/>': true,
        '<td><table><caption/>': false,
        '<p><div/>': true,
        '<p><li><div/>': false,
        '<h1><h2/>': true,
        '<h1><li><h2/>': false,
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
          InlinePictureRun(html, options: github).parseAt(0, SourceSpan.zero) !=
              null,
          image,
          reason: tags,
        );
      });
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
