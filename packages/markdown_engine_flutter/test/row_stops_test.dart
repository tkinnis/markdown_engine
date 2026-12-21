// Which blocks a scrolling view's Tab passes without building them: a block
// is free of focus stops only when its text and its children draw no link,
// control or scrolling box under the view's settings.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_engine_flutter/markdown_engine_flutter.dart';
// ignore: implementation_imports
import 'package:markdown_engine_flutter/src/row_stops.dart'
    show RowStopSettings, blockMayHoldStop;

/// Whether each top-level block of [source], parsed under [options] and
/// drawn with [delegates] and [remoteImagesApproved], may hold a stop.
List<bool> _answers(
  String source, {
  MarkdownOptions options = const MarkdownOptions.github(),
  MarkdownBuilderDelegates delegates = const MarkdownBuilderDelegates(),
  bool remoteImagesApproved = false,
}) {
  final RowStopSettings settings = RowStopSettings(
    delegates: delegates,
    urlPolicy: delegates.resolveUrlPolicy(options.urlPolicy),
    remoteImagesApproved: remoteImagesApproved,
    documentOptions: options,
  );
  return <bool>[
    for (final MarkdownBlockNode block in MarkdownEngine(
      defaultOptions: options,
    ).parse(source).blocks)
      blockMayHoldStop(block, settings),
  ];
}

const String _remoteImage = 'An ![image](https://example.com/a.png).';

void main() {
  // Mutation: answer `true` for a paragraph (every plain row is built on the
  // way to the next stop).
  test('plain text, headings, breaks, quotes and lists hold no stop', () {
    expect(
      _answers(
        '# A *heading* with `code`\n\n'
        'Text with **strong**, ~~struck~~ and a hard  \nbreak.\n\n'
        '---\n\n'
        '> A quote\n>\n> - with a list\n\n'
        '1. One\n2. Two\n   - [ ] A task\n',
      ),
      everyElement(isFalse),
    );
  });

  // Mutation: answer `false` for a link (Tab passes the rows of links and
  // footnote references without building them).
  test('a link or a footnote reference in the text may hold a stop', () {
    for (final String source in <String>[
      'A [link](https://example.com).',
      'An autolink https://example.com here.',
      'A note[^1].\n\n[^1]: The note.',
      'A [![linked image](a.png)](https://example.com).',
      '# A heading with a [link](#a)',
      '> A quote with a [link](#a)',
      '- An item with a [link](#a)',
    ]) {
      expect(_answers(source).first, isTrue, reason: source);
    }
  });

  // Mutation: answer `true` for an image, inline math or inline HTML (Tab
  // builds every row of them on the way to the next stop).
  test('an image outside a link, inline math, formatting HTML and an anchor '
      'target hold no stop the engine draws', () {
    for (final String source in <String>[
      'A local ![image](a.png).',
      _remoteImage,
      r'Math $x^{2}$ inline.',
      'Inline <b>bold</b>, <span>span</span>, <sub>low</sub>, '
          '<kbd>K</kbd> and <mark>mark</mark>.',
      'A line<br>break.',
      'An <a id="target">anchor target</a>.',
      '<picture><img src="a.png" alt="Picture"></picture> text.',
    ]) {
      expect(_answers(source).first, isFalse, reason: source);
    }
  });

  // Mutation: answer `false` for an image that waits for approval (Tab passes
  // its Load remote images button).
  test('a remote image that waits for approval may hold its Load button', () {
    const MarkdownBuilderDelegates ask = MarkdownBuilderDelegates(
      imagePolicy: MarkdownImagePolicy.ask,
    );
    expect(_answers(_remoteImage, delegates: ask).first, isTrue);
    expect(
      _answers(_remoteImage, delegates: ask, remoteImagesApproved: true).first,
      isFalse,
    );
  });

  // Mutation: ignore the view's builders (Tab passes a widget a builder
  // draws for an image, inline math or an abbreviation).
  test('an image, inline math or an abbreviation a builder draws may hold a '
      'stop', () {
    expect(
      _answers(
        'A local ![image](a.png).',
        delegates: MarkdownBuilderDelegates(
          imageBuilder: (BuildContext _, ImageNode _) => const SizedBox(),
        ),
      ).first,
      isTrue,
    );
    expect(
      _answers(
        r'Math $x^{2}$ inline.',
        delegates: MarkdownBuilderDelegates(
          mathInlineBuilder: (
            BuildContext _,
            MathInlineNode node,
            TextStyle _,
            _,
          ) => TextSpan(text: node.latex),
        ),
      ).first,
      isTrue,
    );
    expect(
      _answers(
        'Inline <b>bold</b>.',
        delegates: MarkdownBuilderDelegates(
          abbrBuilder: (BuildContext _, AbbrInlineNode _, Widget child) =>
              child,
        ),
      ).first,
      isTrue,
    );
  });

  // Mutation: answer `false` for a plain container at any depth (Tab passes
  // the sideways scroll of a deeply nested quote).
  test('a container nested deeply enough to scroll sideways may hold a '
      'stop', () {
    expect(_answers('${'> ' * 6}Deep.').first, isTrue);
    expect(_answers('> > Shallow.').first, isFalse);
  });

  // Mutation: answer `false` for a block that is not a paragraph, heading,
  // break, quote or list (Tab passes a code block's Copy control).
  test('code blocks, tables, HTML blocks and footnote sections may hold a '
      'stop', () {
    for (final String source in <String>[
      '```\ncode\n```',
      '| a | b |\n|---|---|\n| 1 | 2 |',
      '<div>\nHTML\n</div>',
      '<details><summary>More</summary>\n\nBody\n\n</details>',
    ]) {
      expect(_answers(source), contains(isTrue), reason: source);
    }
    expect(_answers('Text[^1].\n\n[^1]: Note.').last, isTrue);
  });
}
