/// Canonicalizes GitHub `/markdown` REST API HTML chrome and engine HTML
/// fragments into a shared semantic form so `verify_spec --github` compares
/// rendered behavior rather than GitHub site wrapper boilerplate.
///
/// Crucially, this normalizer preserves all semantic differences tested by the
/// corpus:
/// - Heading `id="user-content-..."` slugs (and absence of `id` in `gfm` mode)
/// - `<a href>` presence, target URLs, and nested-link collapse
/// - `<del>`, `<sub>`, `<sup>`, `<kbd>`, `<abbr>`, `<cite>`, `<dfn>`, `<tt>`
/// - Inline and display math markers vs literal prose (`\(z\)`, `$5 ... $10`)
/// - Alert containers (`markdown-alert-*`) vs `<blockquote>`
/// - `<br>` hard/soft breaks vs literal newlines
/// - Raw HTML tag stripping (`<foo>`, `<svg>`, `<fieldset>`, `<script>`)
/// - `<img width height align alt title src>` and `<picture><source media>`
/// - `<details open><summary>` and `<ol start>`
/// - `<pre>` inner newlines and HTML5 decoded character content
String normalizeGithubHtmlForComparison(String html, {required String mode}) {
  String out = html.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

  // 1. Unwrap GitHub's heading permalink wrapper:
  //    <div class="markdown-heading" dir="auto"><hN class="heading-element" dir="auto">TEXT</hN><a id="user-content-SLUG" class="anchor" aria-label="..." href="#SLUG"><svg ...>...</svg></a></div>
  //    into `<hN id="user-content-SLUG">TEXT</hN>` (or `<hN>TEXT</hN>` if no anchor).
  final RegExp githubHeadingWrapper = RegExp(
    r'<div\s+class="markdown-heading"[^>]*>\s*'
    r'<h([1-6])\b([^>]*)>([\s\S]*?)</h\1>\s*'
    r'(?:<a\s+id="([^"]*)"\s+class="anchor"[^>]*>[\s\S]*?</a>\s*)?'
    r'</div>',
    caseSensitive: false,
  );
  out = out.replaceAllMapped(githubHeadingWrapper, (Match m) {
    final String level = m.group(1)!;
    final String rawAttrs = m.group(2) ?? '';
    final String inner = m.group(3)!;
    final String? anchorId = m.group(4);
    final String cleanedAttrs = rawAttrs
        .replaceAll(
          RegExp(r'\s*\bclass="heading-element"', caseSensitive: false),
          '',
        )
        .replaceAll(RegExp(r'\s*\bdir="auto"', caseSensitive: false), '');
    if (anchorId != null && !RegExp(r'\bid=').hasMatch(cleanedAttrs)) {
      return '<h$level id="$anchorId"$cleanedAttrs>$inner</h$level>';
    }
    return '<h$level$cleanedAttrs>$inner</h$level>';
  });

  // 2. Strip octicon SVGs injected inside GitHub alert title paragraphs while
  //    leaving user-authored SVGs outside alerts untouched.
  final RegExp alertTitleOcticon = RegExp(
    r'(<p\s+class="markdown-alert-title"[^>]*>)\s*<svg\b[^>]*class="[^"]*\bocticon\b[^"]*"[^>]*>[\s\S]*?</svg>\s*',
    caseSensitive: false,
  );
  out = out.replaceAllMapped(alertTitleOcticon, (Match m) => m.group(1)!);

  // 3. Convert GitHub's `<math-renderer class="js-inline-math">...</math-renderer>`
  //    and `<math-renderer class="js-display-math">...</math-renderer>` (which wrap
  //    `$...$` or `$$...$$` raw source) to `<span class="math math-inline">` and
  //    `<div class="math math-display">`.
  final RegExp inlineMathRenderer = RegExp(
    r'<math-renderer\s+class="js-inline-math"[^>]*>([\s\S]*?)</math-renderer>',
    caseSensitive: false,
  );
  out = out.replaceAllMapped(inlineMathRenderer, (Match m) {
    final String body = _stripOuterMathDelimiters(
      m.group(1)!.trim(),
      display: false,
    );
    return '<span class="math math-inline">$body</span>';
  });

  final RegExp displayMathRenderer = RegExp(
    r'<math-renderer\s+class="js-display-math"[^>]*>([\s\S]*?)</math-renderer>',
    caseSensitive: false,
  );
  out = out.replaceAllMapped(displayMathRenderer, (Match m) {
    final String body = _stripOuterMathDelimiters(
      m.group(1)!.trim(),
      display: true,
    );
    return '<div class="math math-display">$body</div>';
  });

  // 4. Normalize GitHub syntax-highlighted fenced code blocks:
  //    `<div class="highlight highlight-source-LANG..." ...><pre class="notranslate"><code>...</code></pre></div>`
  //    or `<div class="highlight highlight-source-LANG..."><pre class="notranslate">...</pre></div>`.
  final RegExp highlightBlock = RegExp(
    r'<div\s+class="highlight(?:\s+highlight-source-([a-z0-9_+-]+))?[^"]*"[^>]*>\s*'
    r'<pre[^>]*>([\s\S]*?)</pre>\s*</div>',
    caseSensitive: false,
  );
  out = out.replaceAllMapped(highlightBlock, (Match m) {
    final String? lang = m.group(1);
    String codeInner = m.group(2)!;
    final RegExp outerCode = RegExp(r'^<code[^>]*>([\s\S]*)</code>$');
    final RegExpMatch? codeMatch = outerCode.firstMatch(codeInner);
    if (codeMatch != null) {
      codeInner = codeMatch.group(1)!;
    }
    codeInner = codeInner.replaceAll(RegExp(r'</?span\b[^>]*>'), '');
    final String langAttr = (lang != null && lang.isNotEmpty)
        ? ' class="language-$lang"'
        : '';
    return '<pre><code$langAttr>$codeInner</code></pre>';
  });

  // 5. Unwrap GitHub's `<themed-picture data-catalyst-inline="true">...</themed-picture>`
  //    custom element wrapper around `<picture>`.
  out = out.replaceAll(
    RegExp(r'</?themed-picture\b[^>]*>', caseSensitive: false),
    '',
  );

  // 6. Restore `data-canonical-src` on Camo-proxied `<img>` tags before
  //    checking standalone image lightbox wrappers.
  out = out.replaceAllMapped(
    RegExp(r'<img\b([^>]*)>', caseSensitive: false),
    (Match m) => '<img${_restoreCanonicalImgSrc(m.group(1)!)}>',
  );

  // 7. Unwrap GitHub's automatic image lightbox `<a target="_blank" rel="noopener noreferrer..." href="SRC"><img ... src="SRC" ...></a>`
  //    ONLY when `<a ...>` has `target="_blank"` and `href` equals the inner `<img src>`.
  final RegExp autoImageLink = RegExp(
    r'<a\b([^>]*\btarget="_blank"[^>]*)>\s*(<img\b[^>]*>)\s*</a>',
    caseSensitive: false,
  );
  out = out.replaceAllMapped(autoImageLink, (Match m) {
    final String aAttrs = m.group(1)!;
    final String imgTag = m.group(2)!;
    final String? href = _extractAttrValue(aAttrs, 'href');
    final String? src = _extractAttrValue(imgTag, 'src');
    if (href != null && src != null && href == src) {
      return imgTag;
    }
    return m.group(0)!;
  });

  // 8. Strip GitHub's screen-reader-only Footnotes heading inside `<section data-footnotes ...>`.
  out = out.replaceAll(
    RegExp(
      r'<h2\s+id="footnote-label"\s+class="sr-only"[^>]*>[\s\S]*?</h2>\s*',
      caseSensitive: false,
    ),
    '',
  );

  // 9. Canonicalize individual opening/void HTML tags Outside `<pre>...</pre>`.
  out = _transformOutsidePre(out, _canonicalizeTagsInSegment);

  // 10. Trim insignificant inter-block blank lines outside `<pre>`.
  out = _transformOutsidePre(out, (String segment) {
    return segment
        .replaceAll(RegExp(r'\n{2,}'), '\n')
        .replaceAll(
          RegExp(
            r'>\s+<(?=/(div|section|blockquote|ul|ol|dl|table|thead|tbody|tr|details|figure)\b)',
          ),
          '>\n<',
        );
  });

  return out.trim();
}

String _stripOuterMathDelimiters(String text, {required bool display}) {
  if (display &&
      text.startsWith(r'$$') &&
      text.endsWith(r'$$') &&
      text.length >= 4) {
    return text.substring(2, text.length - 2).trim();
  }
  if (!display) {
    if (text.startsWith(r'$`') && text.endsWith(r'`$') && text.length >= 4) {
      return text.substring(2, text.length - 2);
    }
    if (text.startsWith(r'$$') && text.endsWith(r'$$') && text.length >= 4) {
      return text.substring(2, text.length - 2);
    }
    if (text.startsWith(r'$') && text.endsWith(r'$') && text.length >= 2) {
      return text.substring(1, text.length - 1);
    }
  }
  return text;
}

String _restoreCanonicalImgSrc(String rawAttrs) {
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

String? _extractAttrValue(String attrs, String name) {
  final RegExp pattern = RegExp(
    '\\b${RegExp.escape(name)}\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\'|([^\\s>]+))',
    caseSensitive: false,
  );
  final RegExpMatch? match = pattern.firstMatch(attrs);
  if (match == null) {
    return null;
  }
  return match.group(1) ?? match.group(2) ?? match.group(3);
}

String _transformOutsidePre(String html, String Function(String) fn) {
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
    // Canonicalize only the opening `<pre ...>` and `<code ...>` tag attributes
    // while keeping preformatted inner text verbatim.
    final String preChunk = match.group(0)!;
    final int openClose = preChunk.indexOf('>');
    if (openClose != -1) {
      final String openPre = _canonicalizeTagsInSegment(
        preChunk.substring(0, openClose + 1),
      );
      String rest = preChunk.substring(openClose + 1);
      if (rest.startsWith('<code')) {
        final int codeClose = rest.indexOf('>');
        if (codeClose != -1) {
          final String openCode = _canonicalizeTagsInSegment(
            rest.substring(0, codeClose + 1),
          );
          rest = '$openCode${rest.substring(codeClose + 1)}';
        }
      }
      out.write('$openPre$rest');
    } else {
      out.write(preChunk);
    }
    cursor = match.end;
  }
  if (cursor < html.length) {
    out.write(fn(html.substring(cursor)));
  }
  return out.toString();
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

const Set<String> _ignoredGithubChromeAttrs = <String>{
  'dir',
  'rel',
  'data-footnotes',
  'data-footnote-ref',
  'data-footnote-backref',
  'aria-describedby',
  'aria-label',
  'tabindex',
};

const Set<String> _ignoredGithubChromeClasses = <String>{
  'notranslate',
  'task-list-item',
  'task-list-item-checkbox',
  'contains-task-list',
  'footnotes',
  'data-footnote-backref',
};

String _canonicalizeTagsInSegment(String segment) {
  final RegExp tagPattern = RegExp(
    r'<(/?)([a-zA-Z][a-zA-Z0-9:-]*)((?:\s+[^<>]*?)?)\s*(/?)>',
  );
  return segment.replaceAllMapped(tagPattern, (Match m) {
    final String closingSlash = m.group(1)!;
    final String tagName = m.group(2)!.toLowerCase();
    final String rawAttrs = m.group(3) ?? '';
    if (closingSlash.isNotEmpty) {
      return '</$tagName>';
    }

    final List<({String name, String? value})> parsedAttrs = _parseAttributes(
      rawAttrs,
    );
    final Map<String, String?> kept = <String, String?>{};

    for (final ({String name, String? value}) attr in parsedAttrs) {
      final String name = attr.name.toLowerCase();
      if (_ignoredGithubChromeAttrs.contains(name)) {
        continue;
      }
      if (name == 'style' && attr.value != null) {
        final String styleVal = attr.value!.trim().toLowerCase();
        if (styleVal == 'max-width: 100%;' || styleVal == 'max-width:100%;') {
          continue;
        }
      }
      if (name == 'class' && attr.value != null) {
        final List<String> tokens = attr.value!
            .split(RegExp(r'\s+'))
            .where(
              (String c) =>
                  c.isNotEmpty && !_ignoredGithubChromeClasses.contains(c),
            )
            .toList();
        if (tokens.isEmpty) {
          continue;
        }
        tokens.sort();
        kept['class'] = tokens.join(' ');
        continue;
      }
      kept[name] = attr.value;
    }

    final List<String> sortedNames = kept.keys.toList()..sort();
    final StringBuffer attrBuf = StringBuffer();
    for (final String name in sortedNames) {
      final String? val = kept[name];
      if (val == null || (val.isEmpty && _isBooleanHtmlAttr(name))) {
        attrBuf.write(' $name=""');
      } else {
        attrBuf.write(' $name="$val"');
      }
    }

    if (_voidTags.contains(tagName)) {
      return '<$tagName$attrBuf>';
    }
    return '<$tagName$attrBuf>';
  });
}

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
