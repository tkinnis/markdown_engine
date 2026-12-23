// GitHub's first-shortcode emoji rule in Markdown text and resolved raw HTML
// text (`MarkdownEmojiRule` and `MarkdownOptions.emojiRule`).
//
// Each row verifies `toHtml()`, node rendered text, streaming at 1 and 7
// UTF-16 code units, and incremental edits that add and remove the character
// before the shortcode.
import 'package:markdown_engine/markdown_engine.dart';
import 'package:test/test.dart';

const MarkdownEngine _engine = MarkdownEngine();
const MarkdownOptions _github = MarkdownOptions.github();
const MarkdownOptions _githubComment = MarkdownOptions.githubComment();

enum _EditKind {
  /// Inserts a character right before the shortcode, then removes it.
  insertThenRemove,

  /// Removes the character immediately before the shortcode, then restores it.
  removeThenInsert,
}

final class _EmojiCase {
  const _EmojiCase({
    required this.name,
    required this.mutation,
    required this.source,
    required this.expectedHtml,
    required this.expectedText,
    this.options = _github,
    this.shortcodeToken,
    this.editKind = _EditKind.insertThenRemove,
    this.editChar = 'z',
    this.wrapBetweenBlocks = true,
    this.verify,
  });

  final String name;
  final String mutation;
  final String source;
  final String expectedHtml;
  final String expectedText;
  final MarkdownOptions options;
  final String? shortcodeToken;
  final _EditKind editKind;
  final String editChar;
  final bool wrapBetweenBlocks;
  final void Function(MarkdownDocument doc)? verify;
}

void _verifyStream(
  String source,
  MarkdownOptions options,
  MarkdownDocument expected,
  int chunkSize,
) {
  final StreamingMarkdownController stream = StreamingMarkdownController(
    engine: _engine,
    options: options,
  );
  for (int i = 0; i < source.length; i += chunkSize) {
    final int end = i + chunkSize < source.length
        ? i + chunkSize
        : source.length;
    stream.append(source.substring(i, end));
  }
  final MarkdownDocument finished = stream.finish();
  expect(
    finished.toHtml(),
    expected.toHtml(),
    reason: 'stream chunkSize=$chunkSize HTML',
  );
  expect(
    finished.toPlainText(style: MarkdownTextStyle.rendered),
    expected.toPlainText(style: MarkdownTextStyle.rendered),
    reason: 'stream chunkSize=$chunkSize rendered text',
  );
  expect(
    finished.outline,
    expected.outline,
    reason: 'stream chunkSize=$chunkSize outline',
  );
}

void _verifyEditPair(
  String source,
  MarkdownOptions options, {
  required int colonIndex,
  required _EditKind kind,
  required String editChar,
}) {
  const IncrementalMarkdownParser parser = IncrementalMarkdownParser(
    engine: _engine,
  );
  final MarkdownDocument initial = _engine.parse(source, options: options);
  if (kind == _EditKind.insertThenRemove) {
    final String step1Source =
        '${source.substring(0, colonIndex)}$editChar${source.substring(colonIndex)}';
    final IncrementalParseResult step1 = parser.parseIncremental(
      step1Source,
      previousDocument: initial,
      edit: MarkdownTextEdit.lengths(
        startOffset: colonIndex,
        insertedLength: editChar.length,
      ),
      options: options,
    );
    final MarkdownDocument expected1 = _engine.parse(
      step1Source,
      options: options,
    );
    expect(step1.document.toHtml(), expected1.toHtml());
    expect(
      step1.document.toPlainText(style: MarkdownTextStyle.rendered),
      expected1.toPlainText(style: MarkdownTextStyle.rendered),
    );
    expect(step1.document.outline, expected1.outline);

    final IncrementalParseResult step2 = parser.parseIncremental(
      source,
      previousResult: step1,
      edit: MarkdownTextEdit.lengths(
        startOffset: colonIndex,
        deletedLength: editChar.length,
      ),
      options: options,
    );
    expect(step2.document.toHtml(), initial.toHtml());
    expect(
      step2.document.toPlainText(style: MarkdownTextStyle.rendered),
      initial.toPlainText(style: MarkdownTextStyle.rendered),
    );
    expect(step2.document.outline, initial.outline);
  } else {
    expect(colonIndex, greaterThan(0));
    final String removed = source.substring(colonIndex - 1, colonIndex);
    final String step1Source =
        '${source.substring(0, colonIndex - 1)}${source.substring(colonIndex)}';
    final IncrementalParseResult step1 = parser.parseIncremental(
      step1Source,
      previousDocument: initial,
      edit: MarkdownTextEdit.lengths(
        startOffset: colonIndex - 1,
        deletedLength: 1,
      ),
      options: options,
    );
    final MarkdownDocument expected1 = _engine.parse(
      step1Source,
      options: options,
    );
    expect(step1.document.toHtml(), expected1.toHtml());
    expect(
      step1.document.toPlainText(style: MarkdownTextStyle.rendered),
      expected1.toPlainText(style: MarkdownTextStyle.rendered),
    );
    expect(step1.document.outline, expected1.outline);

    final IncrementalParseResult step2 = parser.parseIncremental(
      source,
      previousResult: step1,
      edit: MarkdownTextEdit.lengths(
        startOffset: colonIndex - 1,
        insertedLength: 1,
      ),
      options: options,
    );
    expect(removed, hasLength(1));
    expect(step2.document.toHtml(), initial.toHtml());
    expect(
      step2.document.toPlainText(style: MarkdownTextStyle.rendered),
      initial.toPlainText(style: MarkdownTextStyle.rendered),
    );
    expect(step2.document.outline, initial.outline);
  }
}

TextNode _singleConvertedRawTextNode(MarkdownDocument doc) {
  final HtmlBlockNode html = doc.blocks.single as HtmlBlockNode;
  final AlignedBlockNode div = html.resolvedBlocks.single as AlignedBlockNode;
  final ParagraphNode para = div.children.single as ParagraphNode;
  return para.children.single as TextNode;
}

final List<_EmojiCase> _cases = <_EmojiCase>[
  const _EmojiCase(
    name: 'ratios and times keep digits and colons literal under github()',
    mutation: 'expand :100: when preceded by a digit instead of U+0020',
    source: 'ratio 1:100:2 and at 12:100:30',
    expectedHtml: '<p>ratio 1:100:2 and at 12:100:30</p>\n',
    expectedText: 'ratio 1:100:2 and at 12:100:30',
    shortcodeToken: ':100:',
    editKind: _EditKind.removeThenInsert,
  ),
  const _EmojiCase(
    name: 'a letter immediately before a shortcode closes the gate',
    mutation: 'allow an ASCII letter before the leftmost shortcode',
    source: 'a:smile: b',
    expectedHtml: '<p>a:smile: b</p>\n',
    expectedText: 'a:smile: b',
    editKind: _EditKind.removeThenInsert,
  ),
  const _EmojiCase(
    name: 'an opening parenthesis before a shortcode closes the gate',
    mutation: 'allow punctuation before the leftmost shortcode',
    source: '(:smile:) x',
    expectedHtml: '<p>(:smile:) x</p>\n',
    expectedText: '(:smile:) x',
    editKind: _EditKind.removeThenInsert,
  ),
  const _EmojiCase(
    name: 'a period immediately before a shortcode closes the gate',
    mutation: 'treat sentence punctuation as a shortcode boundary',
    source: 'done.:tada:',
    expectedHtml: '<p>done.:tada:</p>\n',
    expectedText: 'done.:tada:',
    editKind: _EditKind.removeThenInsert,
  ),
  const _EmojiCase(
    name: 'a space before the leftmost shortcode opens the gate',
    mutation: 'require punctuation after the shortcode to be space',
    source: 'x :tada:!',
    expectedHtml: '<p>x \u{1F389}!</p>\n',
    expectedText: 'x \u{1F389}!',
    editKind: _EditKind.removeThenInsert,
  ),
  const _EmojiCase(
    name: 'touching shortcodes convert once the first opens the gate',
    mutation: 're-evaluate the gate before each shortcode in the same text',
    source: ':smile::rocket: two',
    expectedHtml: '<p>\u{1F604}\u{1F680} two</p>\n',
    expectedText: '\u{1F604}\u{1F680} two',
  ),
  const _EmojiCase(
    name: 'emphasis opens a fresh DOM text for its children',
    mutation: 'fail to start a fresh gate inside EmphasisNode',
    source: '*:smile:* x',
    expectedHtml: '<p><em>\u{1F604}</em> x</p>\n',
    expectedText: '\u{1F604} x',
  ),
  _EmojiCase(
    name: 'raw HTML h1 converts text while keeping shortcode name in its id',
    mutation: 'mutate HtmlText.text in HtmlTree before reading heading slug',
    source: '<h1 align="center">:zap: Name</h1>',
    expectedHtml:
        '<h1 align="center" id="user-content-zap-name">\u26A1 Name</h1>\n',
    expectedText: '\u26A1 Name',
    verify: (MarkdownDocument doc) {
      expect(doc.outline, hasLength(1));
      expect(doc.outline.single.slug, 'zap-name');
      expect(doc.outline.single.text, '\u26A1 Name');
    },
  ),
  const _EmojiCase(
    name: 'raw HTML p converts text and b while skipping code',
    mutation: 'skip raw HTML text expansion or expand inside raw code',
    source:
        '<p align="center">:rocket: fast <b>:tada:</b> <code>:x:</code></p>',
    expectedHtml:
        '<p align="center">\u{1F680} fast <b>\u{1F389}</b> <code>:x:</code></p>\n',
    expectedText: '\u{1F680} fast \u{1F389} :x:',
    shortcodeToken: ':rocket:',
  ),
  _EmojiCase(
    name: 'raw HTML div leading newline and spaces open the gate',
    mutation: 'reject leading HTML ASCII white space before first shortcode',
    source: '<div>\n  :rocket: hi\n</div>',
    expectedHtml: '<div>\n  \u{1F680} hi\n</div>\n',
    expectedText: '\u{1F680} hi',
    shortcodeToken: ':rocket:',
    verify: (MarkdownDocument doc) {
      final TextNode node = _singleConvertedRawTextNode(doc);
      expect(node.text, '\u{1F680} hi');
      expect(
        doc.source.substring(node.span.startOffset, node.span.endOffset),
        ':rocket: hi',
      );
    },
  ),
  const _EmojiCase(
    name: 'raw HTML details summary converts shortcodes',
    mutation: 'skip shortcode expansion inside raw summary elements',
    source: '<details><summary>:book: Read</summary>',
    expectedHtml: '<details><summary>\u{1F4D6} Read</summary>\n</details>\n',
    expectedText: '\u{1F4D6} Read',
    wrapBetweenBlocks: false,
  ),
  const _EmojiCase(
    name: 'a double leading colon closes the gate',
    mutation: 'skip past the second colon of ::smile: instead of re-testing it',
    source: '::smile:',
    expectedHtml: '<p>::smile:</p>\n',
    expectedText: '::smile:',
    shortcodeToken: ':smile:',
    editKind: _EditKind.removeThenInsert,
  ),
  const _EmojiCase(
    name: 'an uppercase leftmost match opens the gate and stays typed',
    mutation: 'expand uppercase :Smile: or fail to open the gate on it',
    source: ':Smile: :rocket:',
    expectedHtml: '<p>:Smile: \u{1F680}</p>\n',
    expectedText: ':Smile: \u{1F680}',
  ),
  const _EmojiCase(
    name: 'an uppercase leftmost match after punctuation closes the gate',
    mutation: 'restrict evalEmojiGatePiece to lowercase shortcode names',
    source: '(:Smile:) :rocket:',
    expectedHtml: '<p>(:Smile:) :rocket:</p>\n',
    expectedText: '(:Smile:) :rocket:',
    editKind: _EditKind.removeThenInsert,
  ),
  const _EmojiCase(
    name:
        'an unknown leftmost shortcode at start opens the gate for later ones',
    mutation: 'require the leftmost shortcode to exist in the emoji table',
    source: ':nope: :rocket:',
    expectedHtml: '<p>:nope: \u{1F680}</p>\n',
    expectedText: ':nope: \u{1F680}',
  ),
  const _EmojiCase(
    name: 'an unknown leftmost shortcode after punctuation closes the gate',
    mutation: 'ignore unknown shortcodes when judging the gate',
    source: '(:nope:) :rocket:',
    expectedHtml: '<p>(:nope:) :rocket:</p>\n',
    expectedText: '(:nope:) :rocket:',
    editKind: _EditKind.removeThenInsert,
  ),
  const _EmojiCase(
    name: 'a soft break continues the DOM text as a line feed under github()',
    mutation:
        'reset the gate on SoftBreakNode when softBreakAsHardBreak is off',
    source: 'a\n:smile:',
    expectedHtml: '<p>a\n:smile:</p>\n',
    expectedText: 'a :smile:',
    editKind: _EditKind.insertThenRemove,
    editChar: ' ',
  ),
  const _EmojiCase(
    name: 'a soft break ends the DOM text under githubComment()',
    mutation:
        'carry prevCu across SoftBreakNode when softBreakAsHardBreak is on',
    source: 'a\n:smile:',
    options: _githubComment,
    expectedHtml: '<p>a<br />\n\u{1F604}</p>\n',
    expectedText: 'a\n\u{1F604}',
  ),
  const _EmojiCase(
    name: 'a tab before the leftmost shortcode after text closes the gate',
    mutation: 'accept U+0009 after non-whitespace as opening the gate',
    source: 'a\t:smile:',
    expectedHtml: '<p>a\t:smile:</p>\n',
    expectedText: 'a :smile:',
    editKind: _EditKind.removeThenInsert,
  ),
  const _EmojiCase(
    name: 'a soft break right after an inline element leaves leading ws open',
    mutation: 'overwrite prevCu == -1 with 0x0A on SoftBreakNode',
    source: 'a **b**\n:smile:',
    expectedHtml: '<p>a <strong>b</strong>\n\u{1F604}</p>\n',
    expectedText: 'a b \u{1F604}',
  ),
  const _EmojiCase(
    name: 'a hard break ends the DOM text so the next line converts',
    mutation: 'fail to reset the gate on HardBreakNode',
    source: 'a  \n:smile:',
    expectedHtml: '<p>a<br />\n\u{1F604}</p>\n',
    expectedText: 'a\n\u{1F604}',
  ),
  const _EmojiCase(
    name: 'an escaped colon after a space counts as a colon and opens the gate',
    mutation: 'evaluate the gate before backslash unescaping',
    source: r'a \:smile: b',
    expectedHtml: '<p>a \u{1F604} b</p>\n',
    expectedText: 'a \u{1F604} b',
    shortcodeToken: r'\:smile:',
  ),
  const _EmojiCase(
    name: 'an escaped colon after a letter stays in the same text and closes',
    mutation: 'split TextNodes at backslash escapes before the emoji pass',
    source: r'a\:smile: b',
    expectedHtml: '<p>a:smile: b</p>\n',
    expectedText: 'a:smile: b',
    shortcodeToken: r'\:smile:',
    editKind: _EditKind.insertThenRemove,
    editChar: ' ',
  ),
  const _EmojiCase(
    name: 'a code span ends the DOM text so a following shortcode converts',
    mutation: 'fail to reset the gate after CodeSpanNode',
    source: 'a`x`:smile:',
    expectedHtml: '<p>a<code>x</code>\u{1F604}</p>\n',
    expectedText: 'ax\u{1F604}',
  ),
  const _EmojiCase(
    name: 'strong emphasis ends the DOM text so a following shortcode converts',
    mutation: 'fail to reset the gate after StrongNode',
    source: '**b**:smile:',
    expectedHtml: '<p><strong>b</strong>\u{1F604}</p>\n',
    expectedText: 'b\u{1F604}',
  ),
  const _EmojiCase(
    name: 'a link ends the DOM text so a following shortcode converts',
    mutation: 'fail to reset the gate after LinkNode',
    source: '[x](/u):smile:',
    expectedHtml: '<p><a href="/u">x</a>\u{1F604}</p>\n',
    expectedText: 'x\u{1F604}',
  ),
  _EmojiCase(
    name: 'a Markdown heading converts text and keeps shortcode name in its id',
    mutation: 'capture headingSlugSource after _applyEmojiShortcodes',
    source: '# :zap: Name',
    expectedHtml: '<h1 id="user-content-zap-name">\u26A1 Name</h1>\n',
    expectedText: '\u26A1 Name',
    verify: (MarkdownDocument doc) {
      final HeadingNode heading = doc.blocks.single as HeadingNode;
      expect(heading.slug, 'zap-name');
      expect(heading.text, '\u26A1 Name');
      expect(doc.outline.single.slug, 'zap-name');
    },
  ),
  _EmojiCase(
    name:
        'a gate-closed Markdown heading stays typed and slugs shortcode names',
    mutation: 'bypass the gate inside Markdown headings',
    source: '# (:smile:) :smile:',
    expectedHtml: '<h1 id="user-content-smile-smile">(:smile:) :smile:</h1>\n',
    expectedText: '(:smile:) :smile:',
    editKind: _EditKind.removeThenInsert,
    verify: (MarkdownDocument doc) {
      final HeadingNode heading = doc.blocks.single as HeadingNode;
      expect(heading.slug, 'smile-smile');
      expect(heading.text, '(:smile:) :smile:');
    },
  ),
  const _EmojiCase(
    name: 'each GFM pipe-table cell has its own DOM text gate',
    mutation: 'share one gate across sibling table cells',
    source: '| (:smile:) | :smile: |\n|---|---|',
    expectedHtml:
        '<table>\n<thead>\n<tr>\n<th>(:smile:)</th>\n<th>\u{1F604}</th>\n</tr>\n</thead>\n</table>\n',
    expectedText: '(:smile:)\t\u{1F604}',
    editKind: _EditKind.removeThenInsert,
  ),
  const _EmojiCase(
    name: 'inline kbd converts shortcodes',
    mutation: 'skip KbdInlineNode children in _walkEmojiNodes',
    source: '<kbd>:x:</kbd>',
    expectedHtml: '<p><kbd>\u274C</kbd></p>\n',
    expectedText: '\u274C',
  ),
  const _EmojiCase(
    name: 'raw HTML kbd, samp, var and a convert shortcodes',
    mutation: 'reuse autolink skip tags for raw-HTML emoji suppression',
    source:
        '<div><kbd>:x:</kbd> <samp>:tada:</samp> <var>:rocket:</var> <a href="/u">:smile:</a></div>',
    expectedHtml:
        '<div><kbd>\u274C</kbd> <samp>\u{1F389}</samp> <var>\u{1F680}</var> <a href="/u">\u{1F604}</a></div>\n',
    expectedText: '\u274C \u{1F389} \u{1F680} \u{1F604}',
    shortcodeToken: ':x:',
  ),
  const _EmojiCase(
    name: 'raw HTML pre keeps shortcodes literal',
    mutation: 'drop pre from isEmojiSkipHtmlTag',
    source: '<pre>:x:</pre>',
    expectedHtml: '<pre>:x:</pre>\n',
    expectedText: ':x:',
  ),
  const _EmojiCase(
    name: 'nested element inside inline code keeps shortcodes literal',
    mutation: 'reset _rawSkipDepth on inner phrasing tags inside code',
    source: '<code><b>:x:</b></code>',
    expectedHtml: '<p><code><b>:x:</b></code></p>\n',
    expectedText: ':x:',
  ),
  const _EmojiCase(
    name: 'nested elements inside raw HTML code and tt keep shortcodes literal',
    mutation:
        'omit skipEmoji on the non-simple code/tt branch in _HtmlAstBuilder',
    source: '<div><code><b>:x:</b></code> <tt><b>:x:</b></tt></div>',
    expectedHtml: '<div><code><b>:x:</b></code> <tt><b>:x:</b></tt></div>\n',
    expectedText: ':x: :x:',
    shortcodeToken: ':x:',
  ),
  const _EmojiCase(
    name: 'raw HTML table td converts shortcodes',
    mutation: 'skip shortcode expansion in HTML table cells',
    source: '<table><tr><td>:x:</td></tr></table>',
    expectedHtml: '<table><tbody><tr><td>\u274C</td></tr></tbody></table>\n',
    expectedText: '\u274C',
  ),
  const _EmojiCase(
    name: 'bare td drops its tags and converts shortcodes in raw text',
    mutation: 'skip shortcode expansion on root HtmlText after dropped td tags',
    source: '<td>:x:</td>',
    expectedHtml: '\u274C\n',
    expectedText: '\u274C',
  ),
  const _EmojiCase(
    name: 'raw HTML a\n:smile: judges the gate before DrawnInline collapses ws',
    mutation:
        'evaluate the raw-HTML gate after DrawnInline whitespace collapse',
    source: '<div>a\n:smile:</div>',
    expectedHtml: '<div>a\n:smile:</div>\n',
    expectedText: 'a :smile:',
    editKind: _EditKind.insertThenRemove,
    editChar: ' ',
  ),
  const _EmojiCase(
    name: 'decoded space character reference before shortcode opens raw gate',
    mutation: 'judge the raw-HTML gate on written text before entity decoding',
    source: '<div>a&#32;:smile:</div>',
    expectedHtml: '<div>a \u{1F604}</div>\n',
    expectedText: 'a \u{1F604}',
  ),
  const _EmojiCase(
    name: 'non-breaking space character reference before shortcode closes gate',
    mutation: 'treat U+00A0 as ASCII white space in evalEmojiGatePiece',
    source: '<div>&nbsp;:smile:</div>',
    expectedHtml: '<div>\u00A0:smile:</div>\n',
    expectedText: '\u00A0:smile:',
    editKind: _EditKind.insertThenRemove,
    editChar: ' ',
  ),
  _EmojiCase(
    name: 'character reference beside shortcode in raw text keeps trimmed span',
    mutation: 'compute _trimmedTextSpan after emoji expansion changes length',
    source: '<div>  &amp; :smile:  </div>',
    expectedHtml: '<div>  &amp; \u{1F604}  </div>\n',
    expectedText: '& \u{1F604}',
    verify: (MarkdownDocument doc) {
      final TextNode node = _singleConvertedRawTextNode(doc);
      expect(node.text, '& \u{1F604}');
      expect(
        doc.source.substring(node.span.startOffset, node.span.endOffset),
        '&amp; :smile:',
      );
      final MarkdownRenderedText rendered = doc.renderedTextOf(
        doc.blocks.single,
      );
      expect(rendered.text, '& \u{1F604}');
      final SourceSpan inlineSpan = rendered.spanAt(2)!.inline!.span;
      expect(
        doc.source.substring(inlineSpan.startOffset, inlineSpan.endOffset),
        '&amp; :smile:',
      );
    },
  ),
  _EmojiCase(
    name: 'converted raw text span points at the shortcode in source',
    mutation: 'lose source offsets when DrawnInline trims around raw emoji',
    source: '<div>  :rocket: hi  </div>',
    expectedHtml: '<div>  \u{1F680} hi  </div>\n',
    expectedText: '\u{1F680} hi',
    shortcodeToken: ':rocket:',
    verify: (MarkdownDocument doc) {
      final TextNode node = _singleConvertedRawTextNode(doc);
      expect(node.text, '\u{1F680} hi');
      expect(
        doc.source.substring(node.span.startOffset, node.span.endOffset),
        ':rocket: hi',
      );
      final MarkdownRenderedText rendered = doc.renderedTextOf(
        doc.blocks.single,
      );
      expect(rendered.text, '\u{1F680} hi');
      final SourceSpan inlineSpan = rendered.spanAt(0)!.inline!.span;
      expect(
        doc.source.substring(inlineSpan.startOffset, inlineSpan.endOffset),
        ':rocket: hi',
      );
    },
  ),
  const _EmojiCase(
    name: 'MarkdownEmojiRule.any keeps converting 1:100:2',
    mutation: 'apply GitHub gate when options.emojiRule is any',
    source: 'ratio 1:100:2',
    options: MarkdownOptions(),
    expectedHtml: '<p>ratio 1\u{1F4AF}2</p>\n',
    expectedText: 'ratio 1\u{1F4AF}2',
    shortcodeToken: ':100:',
    editKind: _EditKind.removeThenInsert,
  ),
  const _EmojiCase(
    name: 'resolveHtml with default MarkdownEmojiRule.any converts 1:100:2',
    mutation: 'hardcode MarkdownEmojiRule.github in raw-HTML emoji expansion',
    source: '<div>1:100:2</div>',
    options: MarkdownOptions(resolveHtml: true),
    expectedHtml: '<div>1\u{1F4AF}2</div>\n',
    expectedText: '1\u{1F4AF}2',
    shortcodeToken: ':100:',
    editKind: _EditKind.removeThenInsert,
  ),
];

void main() {
  for (final _EmojiCase c in _cases) {
    // Mutation: ${c.mutation}.
    test(c.name, () {
      final MarkdownDocument doc = _engine.parse(c.source, options: c.options);
      expect(doc.toHtml(), c.expectedHtml, reason: c.mutation);
      expect(
        doc.toPlainText(style: MarkdownTextStyle.rendered),
        c.expectedText,
        reason: c.mutation,
      );
      c.verify?.call(doc);

      _verifyStream(c.source, c.options, doc, 1);
      _verifyStream(c.source, c.options, doc, 7);

      final int colonIndex = c.shortcodeToken != null
          ? c.source.indexOf(c.shortcodeToken!)
          : c.source.indexOf(':');
      expect(colonIndex, greaterThanOrEqualTo(0));
      _verifyEditPair(
        c.source,
        c.options,
        colonIndex: colonIndex,
        kind: c.editKind,
        editChar: c.editChar,
      );

      if (c.wrapBetweenBlocks) {
        const String prefix = 'Lead.\n\n';
        const String suffix = '\n\nTail.\n';
        _verifyEditPair(
          '$prefix${c.source}$suffix',
          c.options,
          colonIndex: prefix.length + colonIndex,
          kind: c.editKind,
          editChar: c.editChar,
        );
      }
    });
  }
}
