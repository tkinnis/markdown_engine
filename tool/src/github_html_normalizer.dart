/// Named presentation-chrome rules applied by [normalizeGithubHtmlForComparison].
///
/// Every rule strips only GitHub `/markdown` presentation boilerplate while
/// keeping element structure, non-chrome attributes, attribute values,
/// duplicate attributes, and non-void self-closing slashes intact:
/// 1. [stripHeadingPermalinkChrome]: `<div class="markdown-heading">` wrapper,
///    `class="heading-element"`, empty `<a id="" class="anchor">`, and GitHub's
///    trailing newline before `</hN>`.
/// 2. [stripAlertTitleOcticonAndWhitespace]: Octicon `<svg>` inside
///    `<p class="markdown-alert-title">` and alert container newlines.
/// 3. [stripMathRendererChrome]: `<math-renderer>` wrapper, `data-run-id`, and
///    `style="display: ..."`, preserving `$...$` and `$$\n...\n$$` delimiters.
/// 4. [stripHighlightCodeFenceChrome]: `<div class="highlight ...">` wrapper,
///    PrettyLights `<span class="pl-*">` tokens, and trailing code newline.
/// 5. [stripCamoAndLightboxChrome]: `<themed-picture>`, automatic image
///    lightbox `<a target="_blank">`, `<img data-canonical-src>` and responsive
///    `style`, and `<source srcset data-canonical-src>`.
/// 6. [stripFootnoteSectionHeadingChrome] & [canonicalizeElementChrome]:
///    screen-reader `<h2 id="footnote-label" class="sr-only">` heading, scoped
///    footnote/task-list/code chrome classes and `data-footnote*` attributes,
///    and element-scoped `dir="auto"`, `rel="nofollow"`, `aria-*`,
///    `tabindex="0"`, and task-checkbox `id=""`.
/// 7. Serialization differences that carry no content:
///    a. [decodeTextNodeQuotes]: `&quot;` between a `>` and the next `<`
///    becomes `"` outside `<pre>`, because GitHub escapes only `&`, `<` and
///    `>` in text nodes. Attribute values keep `&quot;`.
///    b. GitHub's `user-content-` id prefix is stripped, inside
///    [canonicalizeElementChrome], from the `id` of a footnote reference
///    `<a data-footnote-ref>` and of a footnote item `<li id="user-content-fn-...">`
///    only. Heading ids and author anchors stay compared as written.
String normalizeGithubHtmlForComparison(String html, {required String mode}) {
  String out = html.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  out = stripHeadingPermalinkChrome(out);
  out = stripAlertTitleOcticonAndWhitespace(out);
  out = stripMathRendererChrome(out);
  out = stripHighlightCodeFenceChrome(out);
  out = stripCamoAndLightboxChrome(out);
  out = stripFootnoteSectionHeadingChrome(out);
  out = _transformOutsidePre(out, canonicalizeElementChrome);
  out = _transformOutsidePre(out, decodeTextNodeQuotes);
  out = _transformOutsidePre(out, _normalizeInterBlockBlankLines);
  return out.trim();
}

/// Rule 7a: Replaces `&quot;` with `"` in text nodes of [segment], the runs
/// between a `>` and the next `<`.
String decodeTextNodeQuotes(String segment) {
  return segment.replaceAllMapped(
    RegExp(r'>([^<>]*&quot;[^<>]*)<'),
    (Match m) => '>${m.group(1)!.replaceAll('&quot;', '"')}<',
  );
}

/// Rule 1: Unwraps GitHub's `<div class="markdown-heading">` permalink chrome,
/// drops empty `<a id="" class="anchor">` anchors, and trims GitHub's
/// pretty-printed newline immediately before `</h1..h6>`.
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
/// `<div class="math math-display">$$\n...\n$$</div>` forms.
String stripMathRendererChrome(String html) {
  final RegExp inlineMathRenderer = RegExp(
    r'<math-renderer\s+class="js-inline-math"[^>]*>([\s\S]*?)</math-renderer>',
    caseSensitive: false,
  );
  String out = html.replaceAllMapped(inlineMathRenderer, (Match m) {
    final String latex = _extractMathBody(m.group(1)!.trim(), display: false);
    return '<span class="math math-inline">\$$latex\$</span>';
  });

  final RegExp displayMathRenderer = RegExp(
    r'<math-renderer\s+class="js-display-math"[^>]*>([\s\S]*?)</math-renderer>',
    caseSensitive: false,
  );
  out = out.replaceAllMapped(displayMathRenderer, (Match m) {
    final String latex = _extractMathBody(m.group(1)!.trim(), display: true);
    return '<div class="math math-display">\$\$\n$latex\n\$\$</div>';
  });
  return out;
}

/// Rule 4: Unwraps GitHub's `<div class="highlight ..."><pre>...</pre></div>`
/// code-fence chrome, strips PrettyLights `<span class="pl-*">` syntax spans,
/// and restores the standard CommonMark trailing newline before `</code>`.
String stripHighlightCodeFenceChrome(String html) {
  final RegExp highlightBlock = RegExp(
    r'<div\s+class="highlight(?:\s+highlight-source-([a-z0-9_+-]+))?[^"]*"[^>]*>\s*'
    r'<pre[^>]*>([\s\S]*?)</pre>\s*</div>',
    caseSensitive: false,
  );
  return html.replaceAllMapped(highlightBlock, (Match m) {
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
}

/// Rule 5: Unwraps `<themed-picture>` and GitHub's automatic image lightbox
/// `<a target="_blank" rel="noopener noreferrer..." href="...">`, and restores
/// `data-canonical-src` on Camo-proxied `<img>` and `<source>` elements.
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
    if (href != null &&
        hasLightboxRel &&
        (href == rawSrc || (canonicalSrc != null && href == canonicalSrc))) {
      return imgTag;
    }
    return m.group(0)!;
  });

  // Restore `data-canonical-src` on `<img>`.
  out = out.replaceAllMapped(
    RegExp(r'<img\b([^>]*?)(/?)>', caseSensitive: false),
    (Match m) => '<img${_restoreCanonicalImgAttrs(m.group(1)!)}${m.group(2)!}>',
  );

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
          value.startsWith('user-content-') &&
          (isFootnoteRefLink ||
              (tagName == 'li' && value.startsWith('user-content-fn-')))) {
        filtered.add((name: name, value: value.substring(13)));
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

const Set<String> _autoDirChromeTags = <String>{
  'p',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'div',
  'ul',
  'ol',
  'li',
  'blockquote',
  'details',
  'summary',
  'table',
  'section',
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
    return _autoDirChromeTags.contains(tagName) &&
        attrValue != null &&
        attrValue.trim().toLowerCase() == 'auto';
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

String _normalizeInterBlockBlankLines(String segment) {
  return segment
      .replaceAll(RegExp(r'\n{2,}'), '\n')
      .replaceAll(
        RegExp(
          r'>\s+<(?=/(div|section|blockquote|ul|ol|dl|table|thead|tbody|tr|details|figure)\b)',
        ),
        '>\n<',
      )
      .replaceAll(RegExp(r'</a>\n+</li>'), '</a></li>')
      .replaceAll(RegExp(r'</p>(?=<p(?:\s|>))'), '</p>\n');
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
    final String preChunk = match.group(0)!;
    final int openClose = preChunk.indexOf('>');
    if (openClose != -1) {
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
