import 'dart:isolate';

import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/html_block_parser.dart'
    show debugHtmlInlineTrimSteps, debugResetHtmlInlineTrimSteps;
import 'package:markdown_engine/src/inline_parser.dart'
    show countInlineHtmlPairingSteps;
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

/// Steps [count] takes for each n in 1,000, 10,000 and 100,000.
List<int> _stepsAt(int Function(int n) count) => <int>[
  for (final int n in <int>[1000, 10000, 100000]) count(n),
];

/// Holds [steps] (from [_stepsAt]) to a linear bound: each tenfold step in n
/// takes at most eleven times the steps, and n = 100,000 takes at most
/// [perUnit] steps per repetition.
void _expectLinear(List<int> steps, {required int perUnit, String? reason}) {
  expect(steps[0], greaterThan(0), reason: reason);
  expect(steps[1], lessThanOrEqualTo(steps[0] * 11), reason: reason);
  expect(steps[2], lessThanOrEqualTo(steps[1] * 11), reason: reason);
  expect(steps[2], lessThanOrEqualTo(100000 * perUnit), reason: reason);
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
      expect(_html('<b>x<b/>y</b>', 1), '<p><b>x&lt;b/&gt;y</b></p>\n');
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

    final Map<String, String Function(int n)> texts =
        <String, String Function(int n)>{
          'unclosed <b>': (int n) => 'x ${'<b>' * n}',
          'unclosed <b>, then as many </b>': (int n) =>
              'x ${'<b>' * n}${'</b>' * n}',
        };

    // Mutation: give a phrasing element its own list and copy it into the
    // list below when it closes (`_countInlineHtmlPairingSteps(ch.length);
    // parentOut.addAll(ch)`, as a bare <a> does); with no depth limit each
    // close copies every element inside it.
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
              perUnit: 6,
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
