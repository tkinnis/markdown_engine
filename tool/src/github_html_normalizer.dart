// ignore: implementation_imports
import 'package:markdown_engine/src/block_direction.dart'
    show GithubDirectionMark, githubAutoDirectionTags, githubFileViewWrappers;

/// Named presentation-chrome rules applied by [normalizeGithubHtmlForComparison].
///
/// Every rule strips only GitHub `/markdown` and file-view presentation
/// boilerplate while keeping element structure, non-chrome attributes,
/// attribute values, duplicate attributes, and non-void self-closing slashes
/// intact:
/// 1. [stripHeadingPermalinkChrome]: `<div class="markdown-heading">` wrapper,
///    `class="heading-element"`, permalink `<a class="anchor">` (with a
///    `<span>` or `<svg>` octicon, or empty `id=""`), and GitHub's trailing
///    newline before `</hN>`.
/// 2. [stripAlertTitleOcticonAndWhitespace]: Octicon `<svg>` inside
///    `<p class="markdown-alert-title">` and alert container newlines.
/// 3. [stripMathRendererChrome]: `<math-renderer>` wrapper, `data-run-id`,
///    `style="display: ..."`, and an attribute-free `<p>` (or `<p dir="auto">`)
///    whose sole non-whitespace content is one display `<math-renderer>`,
///    preserving `$...$` and `$$\n...\n$$` delimiters.
/// 4. [stripHighlightCodeFenceChrome]: `<div class="highlight ...">` and
///    `<div class="snippet-clipboard-content ...">` wrappers, `<pre lang="...">`
///    inside the clipboard wrapper to `<code class="language-...">`,
///    PrettyLights `<span class="pl-*">` tokens, and a highlighted fence's
///    trailing code newline.
/// 5. [stripCamoAndLightboxChrome]: `<themed-picture>`, automatic image
///    lightbox `<a target="_blank">` (its `href` the image's source, or empty
///    around an image GitHub writes with no source), `<img data-canonical-src>`
///    and responsive
///    `style`, sized-image fallback `class="js-gh-image-fallback"` and fallback
///    `style` declarations (`aspect-ratio`, `background-color: var(--bgColor-muted)`,
///    `border-radius: 6px`), and `<source srcset data-canonical-src>`.
/// 6. [stripFootnoteSectionHeadingChrome] & [canonicalizeElementChrome]:
///    screen-reader `<h2 id="footnote-label" class="sr-only">` heading, scoped
///    footnote/task-list/code chrome classes and `data-footnote*` attributes,
///    `rel="nofollow"`, `aria-*`, `tabindex="0"`, task-checkbox `id=""`, and
///    `dir="auto"` written exactly so on an element GitHub's file view marks:
///    a tag of `githubAutoDirectionTags` or of a `githubFileViewWrappers`
///    element whose mark is auto. A `dir="auto"` on any other element, or
///    written any other way, is compared.
/// 7. Serialization differences that carry no content:
///    a. [decodeTextNodeQuotes]: `&quot;` between a `>` and the next `<`
///    becomes `"` outside `<pre>`, because GitHub escapes only `&`, `<` and
///    `>` in text nodes. Attribute values keep `&quot;`.
///    b. GitHub's `user-content-` prefix and, when that prefix is present, one
///    per-render trailing `-[0-9a-f]{32}` digest are stripped, inside
///    [canonicalizeElementChrome], from the `id` and `#...` `href` fragment of
///    a footnote reference `<a data-footnote-ref>`, a footnote item
///    `<li id="user-content-fn-...">`, and a footnote back-reference
///    `<a data-footnote-backref>` only (preserving repeat suffixes such as `-2`
///    and unprefixed footnote labels). Heading ids, author anchors, and
///    non-footnote links stay compared as written.
///    c. [collapseListItemWhiteSpace]: white space right before a `</li>`
///    is removed and white space between a `</li>` and the next `<li>`
///    becomes one line feed, because a browser draws neither: the first is
///    collapsible white space at the end of the item's last line, the second
///    sits between two list items.
/// 8. [stripFileViewPageWrapper]: file-view outer `<div id="file" class="md"
///    data-path="..."><article class="markdown-body ..." itemprop="text">` ...
///    `</article></div>` document wrapper (applied first).
/// 9. [stripAccessibilityTableChrome]: `<markdown-accessiblity-table>` custom
///    element wrapper (preserving inner content and fostered caption text) and
///    `role="table"` on `<table>` outside `<pre>`.
/// 10. [stripMermaidEnrichmentChrome]: the file view's Mermaid enrichment
///    `<section>`, keyed on its `data-type="mermaid"` attribute, written as
///    `<pre><code class="language-mermaid">` holding the text of its hidden
///    `<pre lang="mermaid">` (an inner `<code>` optional) with a final line
///    feed, the form rule 4 gives the comment view's highlighted fence
///    (applied before rule 4). The `geojson`, `topojson` and `stl`
///    placeholders and every other `<section>` stay compared.
/// 11. [stripPreParagraphAutoDirection]: `dir="auto"` written exactly so on
///    a `<p>` inside a `<pre>`, which the file view marks as it marks every
///    paragraph (rule 6 reads only what lies outside `<pre>`). A `<p>` that
///    a `<pre>` takes in from a later block is a paragraph of the document,
///    so its mark is chrome there too. A `dir="auto"` on any other element
///    inside `<pre>` stays compared.
/// 12. [stripBareTaggedFenceChrome]: a `<pre lang="...">` holding one
///    `<code>` outside the clipboard wrapper, as the comment view writes an
///    unhighlighted tagged fence and the file view writes one inside a
///    footnote, written as the `<pre><code class="language-...">` rule 4
///    gives inside the wrapper. Only GitHub's `notranslate` class may stand
///    beside `lang` on the `pre` and alone on the `code`; any other
///    attribute keeps the element compared (applied after rule 4).
/// 13. [decodePreTextQuotes]: `&quot;` in the text inside a `<pre>` becomes
///    `"`, as rule 7a does outside it, because GitHub writes a quote in code
///    as written and the engine escapes it. Attribute values keep `&quot;`.
/// 14. [stripFootnoteRefCellLineFeed]: the line feed GitHub writes between a
///    footnote reference's `</sup>` and the `</td>` that closes its cell,
///    white space at the end of the cell's last line that a browser does not
///    draw. The reference is read by its `data-footnote-ref` attribute, so
///    the rule runs before rule 6 removes it.
///
/// [keepListItemWhiteSpace] skips rule 7c, for a caller that builds a tree
/// from the result and compares its text nodes, white space ones included.
String normalizeGithubHtmlForComparison(
  String html, {
  required String mode,
  bool keepListItemWhiteSpace = false,
}) {
  String out = html.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  out = stripFileViewPageWrapper(out);
  out = stripAccessibilityTableChrome(out);
  out = stripMermaidEnrichmentChrome(out);
  out = stripHeadingPermalinkChrome(out);
  out = stripAlertTitleOcticonAndWhitespace(out);
  out = stripMathRendererChrome(out);
  out = stripHighlightCodeFenceChrome(out);
  out = stripBareTaggedFenceChrome(out);
  out = stripCamoAndLightboxChrome(out);
  out = stripFootnoteSectionHeadingChrome(out);
  out = stripPreParagraphAutoDirection(out);
  out = decodePreTextQuotes(out);
  out = stripFootnoteRefCellLineFeed(out);
  out = _transformOutsidePre(out, canonicalizeElementChrome);
  out = _transformOutsidePre(out, decodeTextNodeQuotes);
  out = _transformOutsidePre(out, _normalizeInterBlockBlankLines);
  if (!keepListItemWhiteSpace) {
    out = _transformOutsidePre(out, collapseListItemWhiteSpace);
  }
  return out.trim();
}

final RegExp _spaceBeforeItemEnd = RegExp(r'\s+</li>', caseSensitive: false);

final RegExp _spaceBetweenItems = RegExp(
  r'</li>\s*<li\b',
  caseSensitive: false,
);

/// Rule 7c: removes the white space right before each `</li>` in [segment]
/// and writes the white space between a `</li>` and the next `<li>` as one
/// line feed. A browser draws neither: the first is collapsible white space
/// at the end of the item's last line, the second sits between two list
/// items. Applied outside `<pre>` only.
String collapseListItemWhiteSpace(String segment) => segment
    .replaceAll(_spaceBeforeItemEnd, '</li>')
    .replaceAll(_spaceBetweenItems, '</li>\n<li');

final RegExp _fileViewPageWrapper = RegExp(
  r'^\s*<div\s+id="file"\s+class="md"\s+data-path="[^"]*"\s*>\s*'
  r'<article\s+class="markdown-body(?:\s+[^"]*)?"\s+itemprop="text"\s*>'
  r'([\s\S]*)'
  r'</article>\s*</div>\s*$',
  caseSensitive: false,
);

final RegExp _articleTagToken = RegExp(
  r'<(/?)article\b[^>]*>',
  caseSensitive: false,
);

/// Rule 8: Removes GitHub's file-view outer `<div id="file" class="md"
/// data-path="..."><article class="markdown-body ..." itemprop="text">` ...
/// `</article></div>` wrapper when it encloses the whole document.
String stripFileViewPageWrapper(String html) {
  final RegExpMatch? match = _fileViewPageWrapper.firstMatch(html);
  if (match == null) {
    return html;
  }
  final String inner = match.group(1)!;
  int depth = 1;
  for (final RegExpMatch tag in _articleTagToken.allMatches(inner)) {
    if (tag.group(1)!.isNotEmpty) {
      depth--;
      if (depth == 0) {
        return html;
      }
    } else {
      depth++;
    }
  }
  if (depth != 1) {
    return html;
  }
  return inner;
}

/// Rule 9: Unwraps GitHub's `<markdown-accessiblity-table>` wrapper while
/// keeping its content (including fostered caption text) in place, and strips
/// `role="table"` from `<table>` start tags outside `<pre>`.
String stripAccessibilityTableChrome(String html) {
  return _applyOutsidePre(html, (String segment) {
    final String unwrapped = segment.replaceAll(
      RegExp(r'</?markdown-accessiblity-table\b[^>]*>', caseSensitive: false),
      '',
    );
    return unwrapped.replaceAllMapped(
      RegExp(
        r'''<table\b((?:[^>"']|"[^"]*"|'[^']*')*)>''',
        caseSensitive: false,
      ),
      (Match m) {
        final List<_HtmlAttr> attrs = _parseAttributes(m.group(1)!);
        bool dropped = false;
        final List<_HtmlAttr> kept = <_HtmlAttr>[];
        for (final _HtmlAttr attr in attrs) {
          if (attr.name.toLowerCase() == 'role' &&
              attr.value != null &&
              attr.value!.trim().toLowerCase() == 'table') {
            dropped = true;
            continue;
          }
          kept.add(attr);
        }
        if (!dropped) {
          return m.group(0)!;
        }
        return '<table${_serializeAttributes(kept)}>';
      },
    );
  });
}

final RegExp _sectionTagToken = RegExp(
  r'''<(/?)section(?=[\s/>])((?:[^>"']|"[^"]*"|'[^']*')*)>''',
  caseSensitive: false,
);

final RegExp _preElement = RegExp(
  r'''<pre\b((?:[^>"']|"[^"]*"|'[^']*')*)>([\s\S]*?)</pre>''',
  caseSensitive: false,
);

final RegExp _wholeCodeElement = RegExp(
  r'^<code\b[^>]*>([\s\S]*)</code>$',
  caseSensitive: false,
);

/// Rule 10: Writes each GitHub file-view Mermaid enrichment section, a
/// `<section>` whose start tag carries the attribute `data-type="mermaid"`,
/// as `<pre><code class="language-mermaid">TEXT</code></pre>`, where TEXT is
/// the text of the first `<pre lang="mermaid">` inside the section (an inner
/// `<code>` around it removed), entities kept as written and a final line
/// feed added when it has none.
///
/// The attribute is read as an attribute, so the same text inside another
/// attribute's value does not match. A section with another `data-type`, an
/// author `<section>`, and a Mermaid section holding no `<pre lang="mermaid">`
/// are returned as written.
String stripMermaidEnrichmentChrome(String html) {
  final List<RegExpMatch> tags = _sectionTagToken.allMatches(html).toList();
  StringBuffer? out;
  int cursor = 0;
  for (int i = 0; i < tags.length; i++) {
    final RegExpMatch open = tags[i];
    if (open.start < cursor ||
        open.group(1)!.isNotEmpty ||
        _extractAttrValue(open.group(2)!, 'data-type') != 'mermaid') {
      continue;
    }
    int depth = 1;
    int close = i + 1;
    for (; close < tags.length; close++) {
      depth += tags[close].group(1)!.isEmpty ? 1 : -1;
      if (depth == 0) {
        break;
      }
    }
    if (close == tags.length) {
      continue;
    }
    final String? source = _mermaidEnrichmentSource(
      html.substring(open.end, tags[close].start),
    );
    if (source == null) {
      continue;
    }
    (out ??= StringBuffer())
      ..write(html.substring(cursor, open.start))
      ..write('<pre><code class="language-mermaid">$source</code></pre>');
    cursor = tags[close].end;
  }
  if (out == null) {
    return html;
  }
  out.write(html.substring(cursor));
  return out.toString();
}

/// The text of the first `<pre lang="mermaid">` in [sectionBody], without an
/// inner `<code>` around it and ending with a line feed when not empty, or
/// `null` when the body holds no such `pre`.
String? _mermaidEnrichmentSource(String sectionBody) {
  for (final RegExpMatch pre in _preElement.allMatches(sectionBody)) {
    if (_extractAttrValue(pre.group(1)!, 'lang') != 'mermaid') {
      continue;
    }
    String text = pre.group(2)!;
    final RegExpMatch? code = _wholeCodeElement.firstMatch(text);
    if (code != null) {
      text = code.group(1)!;
    }
    if (text.isNotEmpty && !text.endsWith('\n')) {
      text = '$text\n';
    }
    return text;
  }
  return null;
}

/// Rule 7a: Replaces `&quot;` with `"` in text nodes of [segment], the runs
/// between a `>` and the next `<`.
String decodeTextNodeQuotes(String segment) {
  return segment.replaceAllMapped(
    RegExp(r'>([^<>]*&quot;[^<>]*)<'),
    (Match m) => '>${m.group(1)!.replaceAll('&quot;', '"')}<',
  );
}

/// Rule 1: Unwraps GitHub's `<div class="markdown-heading">` permalink chrome
/// (whether its `<a class="anchor">` body is an API `<span>`, a file-view
/// `<svg>`, or empty), drops empty `<a id="" class="anchor">` anchors, and
/// trims GitHub's pretty-printed newline immediately before `</h1..h6>`.
String stripHeadingPermalinkChrome(String html) {
  final RegExp githubHeadingWrapper = RegExp(
    r'<div\s+class="markdown-heading"(?:\s+dir="auto")?\s*>\s*'
    r'<h([1-6])\b([^>]*)>([\s\S]*?)</h\1>\s*'
    r'(?:<a\s+id="([^"]*)"\s+class="anchor"[^>]*>[\s\S]*?</a>\s*)?'
    r'</div>',
    caseSensitive: false,
  );
  return html.replaceAllMapped(githubHeadingWrapper, (Match m) {
    final String level = m.group(1)!;
    final String rawAttrs = m.group(2) ?? '';
    final String inner = m.group(3)!.replaceFirst(RegExp(r'\n+$'), '');
    final String? anchorId = m.group(4);
    final String cleanedAttrs = rawAttrs
        .replaceAll(
          RegExp(r'\s*\bclass="heading-element"', caseSensitive: false),
          '',
        )
        .replaceAll(RegExp(r'\s*\bdir="auto"', caseSensitive: false), '');
    if (anchorId != null &&
        anchorId.isNotEmpty &&
        !RegExp(r'\bid=', caseSensitive: false).hasMatch(cleanedAttrs)) {
      return '<h$level id="$anchorId"$cleanedAttrs>$inner</h$level>';
    }
    return '<h$level$cleanedAttrs>$inner</h$level>';
  });
}

/// Rule 2: Strips injected Octicon `<svg>` icons inside
/// `<p class="markdown-alert-title">` and normalizes newlines immediately after
/// `<div class="markdown-alert ...">` and `<p class="markdown-alert-title">...</p>`.
String stripAlertTitleOcticonAndWhitespace(String html) {
  final RegExp alertTitleOcticon = RegExp(
    r'(<p\s+class="markdown-alert-title"[^>]*>)\s*<svg\b[^>]*class="[^"]*\bocticon\b[^"]*"[^>]*>[\s\S]*?</svg>\s*',
    caseSensitive: false,
  );
  String out = html.replaceAllMapped(alertTitleOcticon, (Match m) {
    return m.group(1)!;
  });
  out = out.replaceAllMapped(
    RegExp(
      r'(<div\s+class="markdown-alert\b[^"]*"[^>]*>)\s*(?=<)',
      caseSensitive: false,
    ),
    (Match m) => '${m.group(1)!}\n',
  );
  out = out.replaceAllMapped(
    RegExp(
      r'(<p\s+class="markdown-alert-title"[^>]*>[\s\S]*?</p>)\s*(?=<)',
      caseSensitive: false,
    ),
    (Match m) => '${m.group(1)!}\n',
  );
  out = out.replaceAllMapped(
    RegExp(
      r'(<div\s+class="markdown-alert\b[^"]*"[^>]*>[\s\S]*?</p>)\s*(?=</div>)',
      caseSensitive: false,
    ),
    (Match m) => '${m.group(1)!}\n',
  );
  return out;
}

/// Rule 3: Unwraps GitHub's `<math-renderer>` custom element (and its
/// per-request `data-run-id` and `style="display: ..."` attributes) into the
/// engine's `<span class="math math-inline">$...$</span>` and
/// `<div class="math math-display">$$\n...\n$$</div>` forms, and unwraps an
/// attribute-free `<p>` (or `<p dir="auto">`) whose only non-whitespace
/// content is one display `<math-renderer>`.
String stripMathRendererChrome(String html) {
  final RegExp inlineMathRenderer = RegExp(
    r'<math-renderer\s+class="js-inline-math"[^>]*>([\s\S]*?)</math-renderer>',
    caseSensitive: false,
  );
  final RegExp displayMathRenderer = RegExp(
    r'<math-renderer\s+class="js-display-math"[^>]*>([\s\S]*?)</math-renderer>',
    caseSensitive: false,
  );
  final RegExp paragraphWrap = RegExp(
    r'<p\b([^>]*)>((?:(?!</?p\b)[\s\S])*?)</p>',
    caseSensitive: false,
  );

  String out = _applyOutsidePre(html, (String segment) {
    return segment.replaceAllMapped(paragraphWrap, (Match m) {
      final List<_HtmlAttr> attrs = _parseAttributes(m.group(1) ?? '');
      final bool isAttrFree = attrs.every(
        (_HtmlAttr a) =>
            a.name.toLowerCase() == 'dir' &&
            a.value != null &&
            a.value!.trim().toLowerCase() == 'auto',
      );
      if (!isAttrFree) {
        return m.group(0)!;
      }
      final String trimmedInner = m.group(2)!.trim();
      final RegExpMatch? dm = displayMathRenderer.firstMatch(trimmedInner);
      if (dm == null || dm.start != 0 || dm.end != trimmedInner.length) {
        return m.group(0)!;
      }
      return dm.group(0)!;
    });
  });

  out = out.replaceAllMapped(inlineMathRenderer, (Match m) {
    final String latex = _extractMathBody(m.group(1)!.trim(), display: false);
    return '<span class="math math-inline">\$$latex\$</span>';
  });

  out = out.replaceAllMapped(displayMathRenderer, (Match m) {
    final String latex = _extractMathBody(m.group(1)!.trim(), display: true);
    return '<div class="math math-display">\$\$\n$latex\n\$\$</div>';
  });
  return out;
}

/// Rule 4: Unwraps GitHub's `<div class="highlight ..."><pre>...</pre></div>`
/// and `<div class="snippet-clipboard-content ..."><pre ...><code>...</code></pre></div>`
/// code-fence chrome, converts `<pre lang="...">` inside the clipboard wrapper
/// to `<code class="language-...">`, strips PrettyLights `<span class="pl-*">`
/// syntax spans, and restores the standard CommonMark trailing newline before
/// `</code>` of a highlighted fence. The clipboard wrapper's code keeps its text
/// as written: GitHub writes a Markdown fence's trailing newline there, and a
/// raw-HTML `<pre><code>` it wraps has only the newlines its author wrote.
String stripHighlightCodeFenceChrome(String html) {
  final RegExp highlightBlock = RegExp(
    r'<div\s+class="highlight(?:\s+highlight-source-([a-z0-9_+-]+))?[^"]*"[^>]*>\s*'
    r'<pre[^>]*>([\s\S]*?)</pre>\s*</div>',
    caseSensitive: false,
  );
  String out = html.replaceAllMapped(highlightBlock, (Match m) {
    final String? lang = m.group(1);
    String codeInner = m.group(2)!;
    final RegExp outerCode = RegExp(r'^<code[^>]*>([\s\S]*)</code>$');
    final RegExpMatch? codeMatch = outerCode.firstMatch(codeInner);
    if (codeMatch != null) {
      codeInner = codeMatch.group(1)!;
    }
    codeInner = _stripPrettyLightsSpans(codeInner);
    if (codeInner.isNotEmpty && !codeInner.endsWith('\n')) {
      codeInner = '$codeInner\n';
    }
    final String langAttr = (lang != null && lang.isNotEmpty)
        ? ' class="language-$lang"'
        : '';
    return '<pre><code$langAttr>$codeInner</code></pre>';
  });

  final RegExp clipboardFenceBlock = RegExp(
    r'''<div\b((?:[^>"']|"[^"]*"|'[^']*')*)>\s*'''
    r'<pre\b([^>]*)>\s*<code(?:\s+[^>]*)?>([\s\S]*?)</code>\s*</pre>\s*</div>',
    caseSensitive: false,
  );
  out = out.replaceAllMapped(clipboardFenceBlock, (Match m) {
    final List<_HtmlAttr> divAttrs = _parseAttributes(m.group(1) ?? '');
    final bool hasClipboardClass = _hasClassToken(
      divAttrs,
      'snippet-clipboard-content',
    );
    final bool hasClipboardCopyAttr = divAttrs.any(
      (_HtmlAttr a) =>
          a.name.toLowerCase() == 'data-snippet-clipboard-copy-content',
    );
    if (!hasClipboardClass || !hasClipboardCopyAttr) {
      return m.group(0)!;
    }
    final String preAttrs = m.group(2) ?? '';
    final String? lang = _extractAttrValue(preAttrs, 'lang');
    final String codeInner = m.group(3)!;
    final String langAttr = (lang != null && lang.isNotEmpty)
        ? ' class="language-$lang"'
        : '';
    return '<pre><code$langAttr>$codeInner</code></pre>';
  });
  return out;
}

final RegExp _bareTaggedFence = RegExp(
  r'<pre\b([^>]*)>(\s*)<code\b([^>]*)>([\s\S]*?)</code>(\s*)</pre>',
  caseSensitive: false,
);

/// Whether [attrs] holds only `class` attributes whose tokens are all
/// `notranslate`, the class GitHub adds to a fence's `pre` and `code`.
bool _holdsOnlyNotranslateClass(List<_HtmlAttr> attrs) => attrs.every(
  (_HtmlAttr a) =>
      a.name.toLowerCase() == 'class' &&
      (a.value ?? '')
          .split(RegExp(r'\s+'))
          .where((String token) => token.isNotEmpty)
          .every((String token) => token == 'notranslate'),
);

/// Rule 12: writes each `<pre lang="X"><code>TEXT</code></pre>` outside
/// GitHub's clipboard wrapper as `<pre><code class="language-X">TEXT</code>`
/// `</pre>`, the form [stripHighlightCodeFenceChrome] gives the same fence
/// inside the wrapper, with TEXT and the white space around the `code` kept
/// as written.
///
/// The `pre` holds one `lang` with a value and at most `class="notranslate"`
/// beside it, and the `code` nothing but `class="notranslate"`; a `pre` with
/// any other attribute, a `code` with a class of its own, and a `pre`
/// holding more than one `code` are returned as written.
String stripBareTaggedFenceChrome(String html) =>
    html.replaceAllMapped(_bareTaggedFence, (Match m) {
      final String inner = m.group(4)!;
      if (inner.contains(RegExp(r'<(?:/?pre|code)\b', caseSensitive: false))) {
        return m.group(0)!;
      }
      final List<_HtmlAttr> preAttrs = _parseAttributes(m.group(1)!);
      final List<_HtmlAttr> langs = <_HtmlAttr>[
        for (final _HtmlAttr a in preAttrs)
          if (a.name.toLowerCase() == 'lang') a,
      ];
      final String? lang = langs.length == 1 ? langs.single.value : null;
      if (lang == null ||
          lang.isEmpty ||
          !_holdsOnlyNotranslateClass(<_HtmlAttr>[
            for (final _HtmlAttr a in preAttrs)
              if (a.name.toLowerCase() != 'lang') a,
          ]) ||
          !_holdsOnlyNotranslateClass(_parseAttributes(m.group(3)!))) {
        return m.group(0)!;
      }
      return '<pre>${m.group(2)}<code class="language-$lang">$inner</code>'
          '${m.group(5)}</pre>';
    });

/// Rule 13: decodes `&quot;` to `"` in the text inside each `<pre>` element
/// ([decodeTextNodeQuotes] over the element), leaving every attribute value
/// and everything outside `<pre>` as written.
String decodePreTextQuotes(String html) => _applyOutsidePre(
  html,
  (String outside) => outside,
  onPre: decodeTextNodeQuotes,
);

final RegExp _footnoteRefCellLineFeed = RegExp(
  r'(<sup\b[^>]*>\s*<a\b[^>]*\sdata-footnote-ref\b[^>]*>[^<]*</a>\s*</sup>)'
  r'\n(</td>)',
  caseSensitive: false,
);

/// Rule 14: removes the one line feed between a footnote reference's
/// `</sup>` and a `</td>` right after it. The reference is a `sup` holding
/// one `<a data-footnote-ref>`; a line feed after any other element, and
/// any other white space, stays compared.
String stripFootnoteRefCellLineFeed(String html) => html.replaceAllMapped(
  _footnoteRefCellLineFeed,
  (Match m) => '${m.group(1)}${m.group(2)}',
);

/// Rule 5: Unwraps `<themed-picture>` and GitHub's automatic image lightbox
/// `<a target="_blank" rel="noopener noreferrer..." href="...">` whose
/// `href` is the image's source, or is empty around an image with no
/// source, restores
/// `data-canonical-src` on Camo-proxied `<img>` and `<source>` elements, and
/// strips file-view fallback `class="js-gh-image-fallback"` and fallback
/// `style` declarations on sized `<img>` elements (those with both `width` and
/// `height`).
String stripCamoAndLightboxChrome(String html) {
  String out = html.replaceAll(
    RegExp(r'</?themed-picture\b[^>]*>', caseSensitive: false),
    '',
  );

  // Unwrap automatic image lightbox `<a target="_blank" ...><img ...></a>`
  // BEFORE rewriting `<img src>` so Camo `href == src` matches cleanly.
  final RegExp autoImageLink = RegExp(
    r'<a\b([^>]*\btarget="_blank"[^>]*)>\s*(<img\b[^>]*>)\s*</a>',
    caseSensitive: false,
  );
  out = out.replaceAllMapped(autoImageLink, (Match m) {
    final String aAttrs = m.group(1)!;
    final String imgTag = m.group(2)!;
    final String? href = _extractAttrValue(aAttrs, 'href');
    final String? rel = _extractAttrValue(aAttrs, 'rel')?.toLowerCase();
    final String? rawSrc = _extractAttrValue(imgTag, 'src');
    final String? canonicalSrc = _extractAttrValue(
      imgTag,
      'data-canonical-src',
    );
    final bool hasLightboxRel = rel != null && rel.contains('noopener');
    // GitHub writes the link's address from the source it keeps: an image
    // whose source it drops (a `data:` URI) has no `src` and an empty `href`.
    if (href != null &&
        hasLightboxRel &&
        (href == rawSrc ||
            (canonicalSrc != null && href == canonicalSrc) ||
            (rawSrc == null && href.isEmpty))) {
      return imgTag;
    }
    return m.group(0)!;
  });

  // Restore `data-canonical-src` on `<img>`.
  out = out.replaceAllMapped(
    RegExp(r'<img\b([^>]*?)(/?)>', caseSensitive: false),
    (Match m) => '<img${_restoreCanonicalImgAttrs(m.group(1)!)}${m.group(2)!}>',
  );

  // Strip file-view image fallback chrome on sized `<img>` elements outside `<pre>`.
  out = _applyOutsidePre(out, (String segment) {
    return segment.replaceAllMapped(
      RegExp(
        r'''<img\b((?:[^>/"']|/(?!>)|"[^"]*"|'[^']*')*)(/?)>''',
        caseSensitive: false,
      ),
      (Match m) => '<img${_stripSizedImgAttrs(m.group(1)!)}${m.group(2)!}>',
    );
  });

  // Restore `data-canonical-src` on `<source srcset="...">`.
  out = out.replaceAllMapped(
    RegExp(r'<source\b([^>]*?)(/?)>', caseSensitive: false),
    (Match m) =>
        '<source${_restoreCanonicalSourceSrcset(m.group(1)!)}${m.group(2)!}>',
  );

  return out;
}

/// Rule 6a: Strips GitHub's screen-reader-only Footnotes heading injected
/// inside `<section data-footnotes>`.
String stripFootnoteSectionHeadingChrome(String html) {
  return html.replaceAllMapped(
    RegExp(
      r'(<section\b[^>]*\bdata-footnotes\b[^>]*>)\s*'
      r'<h2\s+id="footnote-label"\s+class="sr-only"[^>]*>[\s\S]*?</h2>\s*',
      caseSensitive: false,
    ),
    (Match m) => '${m.group(1)!}\n',
  );
}

typedef _HtmlAttr = ({String name, String? value});

/// Rule 6b: Canonicalizes opening and void tags in [segment] while scoping
/// chrome attribute/class removal strictly to the specific elements where
/// GitHub or the engine injects them.
///
/// Duplicate attribute names on the same element are preserved verbatim in
/// source order so duplicate attributes never silently collapse via last-wins,
/// and a trailing `/` on a non-void element is preserved as `<tag />`.
String canonicalizeElementChrome(String segment) {
  final RegExp tagPattern = RegExp(
    r'<(/?)([a-zA-Z][a-zA-Z0-9:-]*)((?:\s+[^<>]*?)?)\s*(/?)>',
  );
  return segment.replaceAllMapped(tagPattern, (Match m) {
    final String closingSlash = m.group(1)!;
    final String tagName = m.group(2)!.toLowerCase();
    final String rawAttrs = m.group(3) ?? '';
    final String selfClosingSlash = m.group(4)!;
    if (closingSlash.isNotEmpty) {
      return '</$tagName>';
    }

    final List<_HtmlAttr> parsedAttrs = _parseAttributes(rawAttrs);

    final Set<String> lowerNames = <String>{};
    bool hasDuplicateAttrName = false;
    for (final _HtmlAttr attr in parsedAttrs) {
      if (!lowerNames.add(attr.name.toLowerCase())) {
        hasDuplicateAttrName = true;
      }
    }

    final bool isFootnoteSection =
        tagName == 'section' && lowerNames.contains('data-footnotes');
    final bool isFootnoteRefLink =
        tagName == 'a' && lowerNames.contains('data-footnote-ref');
    final bool isFootnoteBackrefLink =
        tagName == 'a' && lowerNames.contains('data-footnote-backref');
    final String? hrefVal = tagName == 'a'
        ? _firstAttrValue(parsedAttrs, 'href')
        : null;
    final bool isExternalHttpAnchor =
        hrefVal != null &&
        (hrefVal.startsWith('http://') || hrefVal.startsWith('https://'));
    final bool isTaskCheckboxInput =
        tagName == 'input' &&
        _firstAttrValue(parsedAttrs, 'type')?.trim().toLowerCase() ==
            'checkbox' &&
        _hasClassToken(parsedAttrs, 'task-list-item-checkbox');

    final List<_HtmlAttr> filtered = <_HtmlAttr>[];

    for (final _HtmlAttr attr in parsedAttrs) {
      final String name = attr.name.toLowerCase();
      final String? value = attr.value;

      if (_shouldStripScopedChromeAttr(
        tagName: tagName,
        attrName: name,
        attrValue: value,
        isFootnoteSection: isFootnoteSection,
        isFootnoteRefLink: isFootnoteRefLink,
        isFootnoteBackrefLink: isFootnoteBackrefLink,
        isExternalHttpAnchor: isExternalHttpAnchor,
        isTaskCheckboxInput: isTaskCheckboxInput,
      )) {
        continue;
      }

      if (name == 'id' &&
          value != null &&
          (isFootnoteRefLink ||
              isFootnoteBackrefLink ||
              (tagName == 'li' && value.startsWith('user-content-fn-')))) {
        filtered.add((name: name, value: _canonicalizeFootnoteId(value)));
        continue;
      }

      if (name == 'href' &&
          value != null &&
          (isFootnoteRefLink || isFootnoteBackrefLink)) {
        filtered.add((name: name, value: _canonicalizeFootnoteHref(value)));
        continue;
      }

      if (name == 'class' && value != null) {
        final List<String> tokens = value
            .split(RegExp(r'\s+'))
            .where(
              (String c) =>
                  c.isNotEmpty &&
                  !_shouldStripScopedChromeClass(
                    tagName: tagName,
                    className: c,
                    isFootnoteSection: isFootnoteSection,
                    isFootnoteRefLink: isFootnoteRefLink,
                    isFootnoteBackrefLink: isFootnoteBackrefLink,
                    isTaskCheckboxInput: isTaskCheckboxInput,
                  ),
            )
            .toList();
        if (tokens.isEmpty) {
          continue;
        }
        if (!hasDuplicateAttrName) {
          tokens.sort();
        }
        filtered.add((name: 'class', value: tokens.join(' ')));
        continue;
      }

      filtered.add((name: name, value: value));
    }

    if (!hasDuplicateAttrName) {
      filtered.sort((_HtmlAttr a, _HtmlAttr b) => a.name.compareTo(b.name));
    }

    final StringBuffer attrBuf = StringBuffer();
    for (final _HtmlAttr attr in filtered) {
      final String name = attr.name;
      final String? val = attr.value;
      if (val == null || (val.isEmpty && _isBooleanHtmlAttr(name))) {
        attrBuf.write(' $name=""');
      } else {
        attrBuf.write(' $name="$val"');
      }
    }

    if (_voidTags.contains(tagName)) {
      return '<$tagName$attrBuf>';
    }
    if (selfClosingSlash.isNotEmpty) {
      return '<$tagName$attrBuf />';
    }
    return '<$tagName$attrBuf>';
  });
}

/// The tags whose `dir="auto"` rule 6 strips: [githubAutoDirectionTags],
/// and the tag of every element of [githubFileViewWrappers] marked auto.
final Set<String> _autoDirectionMarkTags = <String>{
  ...githubAutoDirectionTags,
  for (final wrapper in githubFileViewWrappers) ...<String>[
    if (wrapper.mark == GithubDirectionMark.auto) wrapper.tag,
    for (final element in wrapper.inner)
      if (element.mark == GithubDirectionMark.auto) element.tag,
  ],
};

final RegExp _githubResponsiveImgStyle = RegExp(
  r'^max-width:\s*100%;(?:\s*height:\s*auto;\s*max-height:\s*\d+px;)?$',
  caseSensitive: false,
);

const Set<String> _taskCheckboxChromeAriaLabels = <String>{
  'Completed task',
  'Incomplete task',
};

bool _shouldStripScopedChromeAttr({
  required String tagName,
  required String attrName,
  required String? attrValue,
  required bool isFootnoteSection,
  required bool isFootnoteRefLink,
  required bool isFootnoteBackrefLink,
  required bool isExternalHttpAnchor,
  required bool isTaskCheckboxInput,
}) {
  if (attrName == 'dir') {
    return attrValue == 'auto' && _autoDirectionMarkTags.contains(tagName);
  }
  if (attrName == 'rel') {
    return tagName == 'a' &&
        isExternalHttpAnchor &&
        attrValue != null &&
        attrValue.trim().toLowerCase() == 'nofollow';
  }
  if (attrName == 'tabindex') {
    return tagName == 'pre' && attrValue != null && attrValue.trim() == '0';
  }
  if (attrName == 'id') {
    return isTaskCheckboxInput && attrValue != null && attrValue.isEmpty;
  }
  if (attrName == 'aria-describedby') {
    return isFootnoteRefLink &&
        attrValue != null &&
        attrValue.trim() == 'footnote-label';
  }
  if (attrName == 'aria-label') {
    if (isFootnoteBackrefLink &&
        attrValue != null &&
        attrValue.trim().startsWith('Back to reference')) {
      return true;
    }
    if (isTaskCheckboxInput &&
        attrValue != null &&
        _taskCheckboxChromeAriaLabels.contains(attrValue.trim())) {
      return true;
    }
    return false;
  }
  if (attrName == 'data-footnotes') {
    return isFootnoteSection;
  }
  if (attrName == 'data-footnote-ref') {
    return isFootnoteRefLink;
  }
  if (attrName == 'data-footnote-backref' ||
      attrName == 'data-footnote-backref-idx') {
    return isFootnoteBackrefLink;
  }
  if (attrName == 'style' && tagName == 'img' && attrValue != null) {
    return _githubResponsiveImgStyle.hasMatch(attrValue.trim());
  }
  return false;
}

bool _shouldStripScopedChromeClass({
  required String tagName,
  required String className,
  required bool isFootnoteSection,
  required bool isFootnoteRefLink,
  required bool isFootnoteBackrefLink,
  required bool isTaskCheckboxInput,
}) {
  switch (className) {
    case 'notranslate':
      return tagName == 'pre' || tagName == 'code';
    case 'contains-task-list':
      return tagName == 'ul' || tagName == 'ol';
    case 'task-list-item':
      return tagName == 'li';
    case 'task-list-item-checkbox':
      return isTaskCheckboxInput;
    case 'footnotes':
      return isFootnoteSection;
    case 'footnote-ref':
      return tagName == 'sup' || isFootnoteRefLink;
    case 'footnote-backref':
    case 'data-footnote-backref':
      return isFootnoteBackrefLink;
    default:
      return false;
  }
}

String _extractMathBody(String text, {required bool display}) {
  if (display) {
    if (text.startsWith(r'$$') && text.endsWith(r'$$') && text.length >= 4) {
      return text.substring(2, text.length - 2).trim();
    }
    return text.trim();
  }
  if (text.startsWith(r'$`') && text.endsWith(r'`$') && text.length >= 4) {
    return text.substring(2, text.length - 2);
  }
  if (text.startsWith(r'$$') && text.endsWith(r'$$') && text.length >= 4) {
    return text.substring(2, text.length - 2);
  }
  if (text.startsWith(r'$') && text.endsWith(r'$') && text.length >= 2) {
    return text.substring(1, text.length - 1);
  }
  return text;
}

String _stripPrettyLightsSpans(String codeHtml) {
  final RegExp spanTag = RegExp(r'<(/?)span\b([^>]*)>', caseSensitive: false);
  final RegExp plClass = RegExp(r'\bclass="pl-[^"]*"', caseSensitive: false);
  final StringBuffer out = StringBuffer();
  final List<bool> strippedStack = <bool>[];
  int cursor = 0;

  for (final RegExpMatch m in spanTag.allMatches(codeHtml)) {
    out.write(codeHtml.substring(cursor, m.start));
    cursor = m.end;
    final bool isClosing = m.group(1)!.isNotEmpty;
    final String attrs = m.group(2) ?? '';
    if (!isClosing) {
      final bool isPl = plClass.hasMatch(attrs);
      strippedStack.add(isPl);
      if (!isPl) {
        out.write(m.group(0)!);
      }
    } else {
      final bool wasStripped = strippedStack.isNotEmpty
          ? strippedStack.removeLast()
          : false;
      if (!wasStripped) {
        out.write(m.group(0)!);
      }
    }
  }
  out.write(codeHtml.substring(cursor));
  return out.toString();
}

final RegExp _trailingFootnoteHexDigest = RegExp(r'-[0-9a-f]{32}$');

String _canonicalizeFootnoteId(String value) {
  if (!value.startsWith('user-content-')) {
    return value;
  }
  return value
      .substring('user-content-'.length)
      .replaceFirst(_trailingFootnoteHexDigest, '');
}

String _canonicalizeFootnoteHref(String value) {
  if (!value.startsWith('#')) {
    return value;
  }
  return '#${_canonicalizeFootnoteId(value.substring(1))}';
}

final RegExp _imgFallbackAspectRatioDecl = RegExp(
  r'^aspect-ratio\s*:\s*.+$',
  caseSensitive: false,
);
final RegExp _imgFallbackBgColorDecl = RegExp(
  r'^background-color\s*:\s*var\(\s*--bgColor-muted\s*\)$',
  caseSensitive: false,
);
final RegExp _imgFallbackBorderRadiusDecl = RegExp(
  r'^border-radius\s*:\s*6px$',
  caseSensitive: false,
);

bool _isSizedImgFallbackStyleDecl(String decl) {
  return _imgFallbackAspectRatioDecl.hasMatch(decl) ||
      _imgFallbackBgColorDecl.hasMatch(decl) ||
      _imgFallbackBorderRadiusDecl.hasMatch(decl);
}

String _stripSizedImgAttrs(String rawAttrs) {
  final List<_HtmlAttr> attrs = _parseAttributes(rawAttrs);
  final String? width = _firstAttrValue(attrs, 'width');
  final String? height = _firstAttrValue(attrs, 'height');
  if (width == null ||
      width.trim().isEmpty ||
      height == null ||
      height.trim().isEmpty) {
    return rawAttrs;
  }
  bool changed = false;
  final List<_HtmlAttr> updated = <_HtmlAttr>[];
  for (final _HtmlAttr attr in attrs) {
    final String lowerName = attr.name.toLowerCase();
    final String? val = attr.value;
    if (lowerName == 'class' && val != null) {
      final List<String> tokens = val
          .split(RegExp(r'\s+'))
          .where((String t) => t.isNotEmpty)
          .toList();
      if (tokens.contains('js-gh-image-fallback')) {
        changed = true;
        final List<String> kept = tokens
            .where((String t) => t != 'js-gh-image-fallback')
            .toList();
        if (kept.isNotEmpty) {
          updated.add((name: attr.name, value: kept.join(' ')));
        }
        continue;
      }
    } else if (lowerName == 'style' && val != null) {
      final List<String> keptDecls = <String>[];
      bool removedAny = false;
      for (final String part in val.split(';')) {
        final String decl = part.trim();
        if (decl.isEmpty) {
          continue;
        }
        if (_isSizedImgFallbackStyleDecl(decl)) {
          removedAny = true;
        } else {
          keptDecls.add(decl);
        }
      }
      if (removedAny) {
        changed = true;
        if (keptDecls.isNotEmpty) {
          final String joined = keptDecls.join('; ');
          final bool isResponsive = _githubResponsiveImgStyle.hasMatch(
            '$joined;',
          );
          final String normalizedStyle = isResponsive ? '$joined;' : joined;
          updated.add((name: attr.name, value: normalizedStyle));
        }
        continue;
      }
    }
    updated.add(attr);
  }
  if (!changed) {
    return rawAttrs;
  }
  return _serializeAttributes(updated);
}

String _serializeAttributes(List<_HtmlAttr> attrs) {
  final StringBuffer out = StringBuffer();
  for (final _HtmlAttr attr in attrs) {
    final String? val = attr.value;
    if (val == null) {
      out.write(' ${attr.name}');
    } else if (val.contains('"')) {
      out.write(" ${attr.name}='$val'");
    } else {
      out.write(' ${attr.name}="$val"');
    }
  }
  return out.toString();
}

String _restoreCanonicalImgAttrs(String rawAttrs) {
  final String? canonical = _extractAttrValue(rawAttrs, 'data-canonical-src');
  if (canonical == null) {
    return rawAttrs;
  }
  String updated = rawAttrs.replaceAll(
    RegExp(r'\s*\bdata-canonical-src="[^"]*"', caseSensitive: false),
    '',
  );
  updated = updated.replaceAllMapped(
    RegExp(r'\bsrc="[^"]*"', caseSensitive: false),
    (Match _) => 'src="$canonical"',
  );
  return updated;
}

String _restoreCanonicalSourceSrcset(String rawAttrs) {
  final String? canonical = _extractAttrValue(rawAttrs, 'data-canonical-src');
  if (canonical == null) {
    return rawAttrs;
  }
  String updated = rawAttrs.replaceAll(
    RegExp(r'\s*\bdata-canonical-src="[^"]*"', caseSensitive: false),
    '',
  );
  updated = updated.replaceAllMapped(
    RegExp(r'\bsrcset="[^"]*"', caseSensitive: false),
    (Match _) => 'srcset="$canonical"',
  );
  return updated;
}

bool _hasClassToken(
  List<({String name, String? value})> attrs,
  String targetClass,
) {
  for (final ({String name, String? value}) attr in attrs) {
    if (attr.name.toLowerCase() != 'class' || attr.value == null) {
      continue;
    }
    for (final String token in attr.value!.split(RegExp(r'\s+'))) {
      if (token == targetClass) {
        return true;
      }
    }
  }
  return false;
}

String? _firstAttrValue(
  List<({String name, String? value})> attrs,
  String targetName,
) {
  for (final ({String name, String? value}) attr in attrs) {
    if (attr.name.toLowerCase() == targetName) {
      return attr.value;
    }
  }
  return null;
}

String? _extractAttrValue(String attrs, String name) {
  return _firstAttrValue(_parseAttributes(attrs), name.toLowerCase());
}

String _normalizeInterBlockBlankLines(String segment) {
  return segment
      .replaceAll(RegExp(r'\n{2,}'), '\n')
      .replaceAll(
        RegExp(
          r'>\s+<(?=/(div|section|blockquote|ul|ol|dl|table|thead|tbody|tr|details|figure)\b)',
        ),
        '>\n<',
      )
      .replaceAll(RegExp(r'</p>(?=<p(?:\s|>))'), '</p>\n');
}

/// Applies [fn] to every run of [html] outside a `<pre>...</pre>` element and
/// [onPre] (identity when omitted) to each `<pre>` element.
String _applyOutsidePre(
  String html,
  String Function(String) fn, {
  String Function(String)? onPre,
}) {
  final RegExp preBlock = RegExp(
    r'<pre\b[^>]*>[\s\S]*?</pre>',
    caseSensitive: false,
  );
  final StringBuffer out = StringBuffer();
  int cursor = 0;
  for (final RegExpMatch match in preBlock.allMatches(html)) {
    if (match.start > cursor) {
      out.write(fn(html.substring(cursor, match.start)));
    }
    final String preChunk = match.group(0)!;
    out.write(onPre == null ? preChunk : onPre(preChunk));
    cursor = match.end;
  }
  if (cursor < html.length) {
    out.write(fn(html.substring(cursor)));
  }
  return out.toString();
}

/// Rule 11: writes each `<p dir="auto">` inside a `<pre>` element as `<p>`,
/// leaving everything outside `<pre>` and every other start tag as written.
String stripPreParagraphAutoDirection(String html) => _applyOutsidePre(
  html,
  (String outside) => outside,
  onPre: (String pre) => pre.replaceAll('<p dir="auto">', '<p>'),
);

/// Applies [fn] outside `<pre>` and canonicalizes each `<pre>` element's
/// opening `<pre>` and `<code>` tags with [canonicalizeElementChrome].
String _transformOutsidePre(String html, String Function(String) fn) {
  return _applyOutsidePre(html, fn, onPre: _canonicalizePreOpeningTags);
}

String _canonicalizePreOpeningTags(String preChunk) {
  final int openClose = preChunk.indexOf('>');
  if (openClose == -1) {
    return preChunk;
  }
  final String openPre = canonicalizeElementChrome(
    preChunk.substring(0, openClose + 1),
  );
  String rest = preChunk.substring(openClose + 1);
  if (rest.startsWith('<code')) {
    final int codeClose = rest.indexOf('>');
    if (codeClose != -1) {
      final String openCode = canonicalizeElementChrome(
        rest.substring(0, codeClose + 1),
      );
      rest = '$openCode${rest.substring(codeClose + 1)}';
    }
  }
  return '$openPre$rest';
}

const Set<String> _voidTags = <String>{
  'area',
  'base',
  'br',
  'col',
  'embed',
  'hr',
  'img',
  'input',
  'link',
  'meta',
  'param',
  'source',
  'track',
  'wbr',
};

bool _isBooleanHtmlAttr(String name) {
  return name == 'open' || name == 'disabled' || name == 'checked';
}

List<({String name, String? value})> _parseAttributes(String rawAttrs) {
  final List<({String name, String? value})> result =
      <({String name, String? value})>[];
  final RegExp attrRegex = RegExp(
    r'''([a-zA-Z_:][a-zA-Z0-9_.:-]*)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?''',
  );
  for (final RegExpMatch m in attrRegex.allMatches(rawAttrs)) {
    final String name = m.group(1)!;
    final String? val = m.group(2) ?? m.group(3) ?? m.group(4);
    result.add((name: name, value: val));
  }
  return result;
}
