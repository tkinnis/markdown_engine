import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/raw_inline_directive.dart';
import 'package:test/test.dart';

typedef _Kinds = (RawInlineDirectiveKind open, RawInlineDirectiveKind close);

/// Every name the directive parser recognises under both profiles, with
/// the kinds its start and end tags read as.
const Map<String, _Kinds> _styleNames = <String, _Kinds>{
  'u': (
    RawInlineDirectiveKind.openUnderline,
    RawInlineDirectiveKind.closeUnderline,
  ),
  'ins': (
    RawInlineDirectiveKind.openUnderline,
    RawInlineDirectiveKind.closeUnderline,
  ),
  'del': (
    RawInlineDirectiveKind.openStrikethrough,
    RawInlineDirectiveKind.closeStrikethrough,
  ),
  's': (
    RawInlineDirectiveKind.openStrikethrough,
    RawInlineDirectiveKind.closeStrikethrough,
  ),
  'strike': (
    RawInlineDirectiveKind.openStrikethrough,
    RawInlineDirectiveKind.closeStrikethrough,
  ),
  'strong': (
    RawInlineDirectiveKind.openStrong,
    RawInlineDirectiveKind.closeStrong,
  ),
  'b': (RawInlineDirectiveKind.openStrong, RawInlineDirectiveKind.closeStrong),
  'em': (
    RawInlineDirectiveKind.openEmphasis,
    RawInlineDirectiveKind.closeEmphasis,
  ),
  'i': (
    RawInlineDirectiveKind.openEmphasis,
    RawInlineDirectiveKind.closeEmphasis,
  ),
  'cite': (RawInlineDirectiveKind.openCite, RawInlineDirectiveKind.closeCite),
  'dfn': (RawInlineDirectiveKind.openDfn, RawInlineDirectiveKind.closeDfn),
  'small': (
    RawInlineDirectiveKind.openSmall,
    RawInlineDirectiveKind.closeSmall,
  ),
  'q': (RawInlineDirectiveKind.openQuote, RawInlineDirectiveKind.closeQuote),
  'code': (RawInlineDirectiveKind.openCode, RawInlineDirectiveKind.closeCode),
  'samp': (RawInlineDirectiveKind.openSamp, RawInlineDirectiveKind.closeSamp),
  'var': (RawInlineDirectiveKind.openVar, RawInlineDirectiveKind.closeVar),
  'mark': (
    RawInlineDirectiveKind.openHighlight,
    RawInlineDirectiveKind.closeHighlight,
  ),
  'sub': (
    RawInlineDirectiveKind.openSubscript,
    RawInlineDirectiveKind.closeSubscript,
  ),
  'sup': (
    RawInlineDirectiveKind.openSuperscript,
    RawInlineDirectiveKind.closeSuperscript,
  ),
  'abbr': (RawInlineDirectiveKind.openAbbr, RawInlineDirectiveKind.closeAbbr),
};

/// `name` with every other letter upper case, starting with the first.
String _mixedCase(String name) {
  final StringBuffer out = StringBuffer();
  for (int i = 0; i < name.length; i++) {
    out.write(i.isEven ? name[i].toUpperCase() : name[i]);
  }
  return out.toString();
}

/// One row: the tag, then the kind and value it reads as.
typedef _Row = (String tag, RawInlineDirectiveKind kind, String? value);

/// The rows of a recognised name [name] whose tags read as [kinds]. The
/// values of `<abbr>` rows are its title; other names carry none.
List<_Row> _rowsOf(String name, _Kinds kinds) {
  final bool abbr = name == 'abbr';
  String? title(String t) => abbr ? t : null;
  final (RawInlineDirectiveKind open, RawInlineDirectiveKind close) = kinds;
  final List<_Row> rows = <_Row>[];
  for (final String n in <String>[name, name.toUpperCase(), _mixedCase(name)]) {
    rows.addAll(<_Row>[
      ('<$n>', open, null),
      ('</$n>', close, null),
      ('</$n >', close, null),
      ('</$n\t>', close, null),
      ('</$n\n>', close, null),
      ('<$n/>', RawInlineDirectiveKind.none, null),
      ('<$n />', RawInlineDirectiveKind.none, null),
      ('<$n title="t"/>', RawInlineDirectiveKind.none, null),
      // An unquoted value runs on over `/`, so this start tag holds no
      // closing slash as HTML reads it; the directive keeps reading a
      // start tag that ends with `/>` as asking nothing.
      ('<$n title=x/>', RawInlineDirectiveKind.none, null),
      ('<$n title="t">', open, title('t')),
      ("<$n title='t'>", open, title('t')),
      ('<$n title=t>', open, title('t')),
      ('<$n title="a>b">', open, title('a>b')),
      ('<$n\ttitle="t">', open, title('t')),
      ('<$n\ntitle="t">', open, title('t')),
      ('<$n title = "t">', open, title('t')),
      ('<$n/x>', open, null),
      ('</$n x>', RawInlineDirectiveKind.none, null),
      ('</$n/>', RawInlineDirectiveKind.none, null),
      ('<$n>x>', RawInlineDirectiveKind.none, null),
      ('<$n\x0btitle="t">', RawInlineDirectiveKind.none, null),
      ('<$n', RawInlineDirectiveKind.none, null),
      ('$n>', RawInlineDirectiveKind.none, null),
    ]);
  }
  return rows;
}

/// The rows that read the same under both profiles.
List<_Row> _sharedRows() => <_Row>[
  for (final MapEntry<String, _Kinds> e in _styleNames.entries)
    ..._rowsOf(e.key, e.value),
  for (final String name in <String>['span', 'bdi', 'bdo', 'kbd', 'img', 'br'])
    for (final String tag in <String>[
      '<$name>',
      '</$name>',
      '<$name/>',
      '<${name.toUpperCase()} title="t">',
      '<$name id="x">',
    ])
      (tag, RawInlineDirectiveKind.none, null),
  ('<abbr title="  x ">', RawInlineDirectiveKind.openAbbr, 'x'),
  ('<abbr title="a&amp;b">', RawInlineDirectiveKind.openAbbr, 'a&b'),
  ('<abbr title="&#x41;">', RawInlineDirectiveKind.openAbbr, 'A'),
  ('<abbr title="">', RawInlineDirectiveKind.openAbbr, ''),
  ('<abbr title>', RawInlineDirectiveKind.openAbbr, ''),
  ('<abbr title="t" title="u">', RawInlineDirectiveKind.openAbbr, 't'),
  ('<abbr x title="t">', RawInlineDirectiveKind.openAbbr, 't'),
  ('<abbr lang="en">', RawInlineDirectiveKind.openAbbr, null),
  ('<a id="x">', RawInlineDirectiveKind.anchor, 'x'),
  ('<a name="x">', RawInlineDirectiveKind.anchor, 'x'),
  ("<a id='x'>", RawInlineDirectiveKind.anchor, 'x'),
  ('<A ID="x">', RawInlineDirectiveKind.anchor, 'x'),
  ('<a\tid="x">', RawInlineDirectiveKind.anchor, 'x'),
  ('<a href="u" id="x">', RawInlineDirectiveKind.anchor, 'x'),
  ('<a id="a&amp;b">', RawInlineDirectiveKind.anchor, 'a&b'),
  ('<a name="a&amp;b">', RawInlineDirectiveKind.anchor, 'a&b'),
  ('<a id="x" name="y">', RawInlineDirectiveKind.anchor, 'y'),
  ('<a name="y" id="x">', RawInlineDirectiveKind.anchor, 'x'),
  ('<a id="x" name="">', RawInlineDirectiveKind.anchor, 'x'),
  ('<a id="x"/>', RawInlineDirectiveKind.anchor, 'x'),
  // An `<a>` is an anchor when `id` or `name` stands in its text at a word
  // boundary before `=` and a non-empty quoted value, with no `>` before
  // it. The tag reader reads each of the five tags below as another kind:
  // the first two as anchors, the last three as nothing.
  ('<a id=x>', RawInlineDirectiveKind.none, null),
  ('<a title="x>" id="y">', RawInlineDirectiveKind.none, null),
  ('<a data-id="x">', RawInlineDirectiveKind.anchor, 'x'),
  ('<a aria-name="q">', RawInlineDirectiveKind.anchor, 'q'),
  ('<a title="id=\'z\'">', RawInlineDirectiveKind.anchor, 'z'),
  ('<a id="x>y">', RawInlineDirectiveKind.anchor, 'x>y'),
  ('<a\x0bid="x">', RawInlineDirectiveKind.none, null),
  ('<a id="">', RawInlineDirectiveKind.none, null),
  ('<a href="u">', RawInlineDirectiveKind.none, null),
  ('<a>', RawInlineDirectiveKind.none, null),
  ('</a>', RawInlineDirectiveKind.none, null),
  ('', RawInlineDirectiveKind.none, null),
  ('<', RawInlineDirectiveKind.none, null),
  ('<>', RawInlineDirectiveKind.none, null),
  ('</>', RawInlineDirectiveKind.none, null),
  ('< u>', RawInlineDirectiveKind.none, null),
  ('</ u>', RawInlineDirectiveKind.none, null),
  ('<1>', RawInlineDirectiveKind.none, null),
  ('<u-x>', RawInlineDirectiveKind.none, null),
  ('<!-- u -->', RawInlineDirectiveKind.none, null),
  ('<?u?>', RawInlineDirectiveKind.none, null),
];

/// The `<tt>` rows: code under `resolveHtml`, nothing without it.
List<_Row> _ttRows({required bool resolveHtml}) {
  if (resolveHtml) {
    return _rowsOf('tt', (
      RawInlineDirectiveKind.openCode,
      RawInlineDirectiveKind.closeCode,
    ));
  }
  return <_Row>[
    for (final _Row row in _rowsOf('tt', (
      RawInlineDirectiveKind.openCode,
      RawInlineDirectiveKind.closeCode,
    )))
      (row.$1, RawInlineDirectiveKind.none, null),
  ];
}

String _show(String tag) => tag
    .replaceAll('\t', r'\t')
    .replaceAll('\n', r'\n')
    .replaceAll('\x0b', r'\v');

List<MarkdownInlineNode> _nodes(List<String> items) => <MarkdownInlineNode>[
  for (final String item in items)
    item.startsWith('<') ? RawHtmlInlineNode(item) : TextNode(item),
];

String _renderedText(String source, MarkdownOptions options) {
  final MarkdownDocument doc = MarkdownEngine(
    defaultOptions: options,
  ).parse(source);
  return doc.renderedTextOf(doc.blocks.single).text;
}

/// For each raw tag that makes an inline widget: `outer` nested tags of it
/// around one more pair crossed with `<q>...</q>`, so the innermost pair is
/// at depth `outer`.
final Map<String, String Function(int outer)> _rawWidgetNests =
    <String, String Function(int outer)>{
      'raw <sub>': (int outer) =>
          '${'<sub>' * outer}<sub><q>x</sub>y</q>z${'</sub>' * outer}',
      'raw <sup>': (int outer) =>
          '${'<sup>' * outer}<sup><q>x</sup>y</q>z${'</sup>' * outer}',
      'raw titled <abbr>': (int outer) =>
          '${'<abbr title="t">' * outer}<abbr title="t"><q>x</abbr>y</q>z'
          '${'</abbr>' * outer}',
    };

/// For each parsed node that makes an inline widget, the node around
/// `children`.
final Map<String, MarkdownInlineNode Function(List<MarkdownInlineNode>)>
_parsedWidgets =
    <String, MarkdownInlineNode Function(List<MarkdownInlineNode>)>{
      'parsed subscript': (List<MarkdownInlineNode> children) =>
          SubscriptNode(children: children),
      'parsed superscript': (List<MarkdownInlineNode> children) =>
          SuperscriptNode(children: children),
      'parsed abbreviation': (List<MarkdownInlineNode> children) =>
          AbbrInlineNode(title: 't', children: children),
    };

/// A document of one paragraph that nests [outer] parsed widgets built with
/// [wrap] around raw `<sub><q>x</sub>y</q>z`, so the innermost raw `<sub>`
/// pair sits at depth [outer].
MarkdownDocument _parsedWidgetNest(
  MarkdownInlineNode Function(List<MarkdownInlineNode>) wrap,
  int outer,
) {
  List<MarkdownInlineNode> children = _nodes(const <String>[
    '<sub>',
    '<q>',
    'x',
    '</sub>',
    'y',
    '</q>',
    'z',
  ]);
  for (int i = 0; i < outer; i++) {
    children = <MarkdownInlineNode>[wrap(children)];
  }
  return MarkdownDocument(
    source: '',
    blocks: <MarkdownBlockNode>[
      ParagraphNode(blockId: 'p', children: children),
    ],
  );
}

/// The rendered text of the nests when the innermost raw pair sits below
/// [maxInlineHtmlWidgetDepth]: it opens a sub-frame whose scope closes `<q>`
/// at its end tag, leaving the later `</q>` unmatched.
const String _quotedInWidgetScope = '${quoteOpenMark}x${quoteCloseMark}yz';

/// The rendered text of the nests when the innermost raw pair sits at or past
/// [maxInlineHtmlWidgetDepth]: it is transparent, so `<q>` stays open across
/// the raw close tag and closes at `</q>`.
const String _quotedInLine = '${quoteOpenMark}xy${quoteCloseMark}z';

void main() {
  group('parseRawInlineDirective', () {
    for (final bool resolveHtml in <bool>[false, true]) {
      test('reads every raw tag as its kind and value with resolveHtml: '
          '$resolveHtml', () {
        final List<_Row> rows = <_Row>[
          ..._sharedRows(),
          ..._ttRows(resolveHtml: resolveHtml),
        ];
        final List<String> wrong = <String>[];
        for (final (String tag, RawInlineDirectiveKind kind, String? value)
            in rows) {
          final RawInlineDirective read = parseRawInlineDirective(
            tag,
            resolveHtml: resolveHtml,
          );
          if (read.kind != kind || read.value != value) {
            wrong.add(
              '${_show(tag)}: ${read.kind.name} ${read.value} '
              '(expected ${kind.name} $value)',
            );
          }
        }
        expect(wrong, isEmpty);
        expect(rows.length, greaterThan(1500));
      });
    }

    test('reads <tt> as code only with resolveHtml', () {
      expect(
        parseRawInlineDirective('<tt>', resolveHtml: false).kind,
        RawInlineDirectiveKind.none,
      );
      expect(
        parseRawInlineDirective('</tt>', resolveHtml: false).kind,
        RawInlineDirectiveKind.none,
      );
      expect(
        parseRawInlineDirective('<tt>', resolveHtml: true).kind,
        RawInlineDirectiveKind.openCode,
      );
      expect(
        parseRawInlineDirective('</tt>', resolveHtml: true).kind,
        RawInlineDirectiveKind.closeCode,
      );
    });

    test('decodes an anchor name and an abbreviation title by the profile', () {
      for (final bool resolveHtml in <bool>[false, true]) {
        final RawInlineDirective anchor = parseRawInlineDirective(
          '<a id="x&amp;y&#x41;">',
          resolveHtml: resolveHtml,
        );
        expect(anchor.kind, RawInlineDirectiveKind.anchor);
        expect(anchor.value, 'x&yA');
        expect(
          parseRawInlineDirective(
            '<abbr\ttitle="x&lt;y">',
            resolveHtml: resolveHtml,
          ).value,
          'x<y',
        );
      }
    });

    // Mutation: read a document without resolveHtml through the html5
    // cursor and one with it through the legacy cursor; every row below
    // then reads the other profile's value.
    test('decodes a value by the profile of the document', () {
      const String euro = '€';
      const String replacement = '�';
      for (final (String tag, String legacy, String html5)
          in const <(String, String, String)>[
            ('<abbr title="&#x80;">', '\u0080', euro),
            ('<a id="&#x80;">', '\u0080', euro),
            // Under resolveHtml a control character in a value is written
            // as the tokenizer writes it.
            ('<abbr title="x&#1;">', 'x\u0001', 'x$replacement'),
            ('<a id="x&#1;">', 'x\u0001', 'x$replacement'),
          ]) {
        expect(
          parseRawInlineDirective(tag, resolveHtml: false).value,
          legacy,
          reason: tag,
        );
        expect(
          parseRawInlineDirective(tag, resolveHtml: true).value,
          html5,
          reason: tag,
        );
      }
    });
  });

  group('rawWidgetPairCloses', () {
    for (final bool resolveHtml in <bool>[false, true]) {
      Map<int, int> pairs(List<String> items, [int start = 0, int? end]) =>
          rawWidgetPairCloses(
            _nodes(items),
            start,
            end ?? items.length,
            resolveHtml: resolveHtml,
          );

      test('pairs <sub> and nested <sup> with resolveHtml: $resolveHtml', () {
        expect(pairs(<String>['<sub>', 'a', '</sub>']), <int, int>{0: 2});
        expect(
          pairs(<String>['<SUP>', '<sup>', 'x', '</sup>', '</Sup >']),
          <int, int>{1: 3, 0: 4},
        );
        expect(
          pairs(<String>['<sub>', '<sup>', 'x', '</sub>', '</sup>']),
          <int, int>{0: 3, 1: 4},
        );
      });

      test('skips an unmatched or self-closing tag with resolveHtml: '
          '$resolveHtml', () {
        expect(
          pairs(<String>['</sub>', '<sub>', 'a', '</sub>', '</sub>']),
          <int, int>{1: 3},
        );
        expect(pairs(<String>['<sub>', 'a']), isEmpty);
        expect(pairs(<String>['<sub/>', 'a', '</sub>']), isEmpty);
        expect(pairs(<String>['<sub>', 'a', '</sup>']), isEmpty);
      });

      test('pairs a titled and an untitled <abbr> with resolveHtml: '
          '$resolveHtml', () {
        expect(
          pairs(<String>[
            '<abbr title="t">',
            'A',
            '</abbr>',
            '<abbr>',
            'B',
            '</abbr>',
            '<abbr title="">',
            'C',
            '</abbr>',
          ]),
          <int, int>{0: 2, 3: 5, 6: 8},
        );
      });

      test('pairs only within [start, end) with resolveHtml: $resolveHtml', () {
        const List<String> items = <String>[
          '<sub>',
          'a',
          '<sub>',
          'b',
          '</sub>',
          '</sub>',
        ];
        expect(pairs(items), <int, int>{2: 4, 0: 5});
        expect(pairs(items, 1, 5), <int, int>{2: 4});
        expect(pairs(items, 0, 4), isEmpty);
        expect(pairs(items, 3), isEmpty);
      });
    }
  });

  group('raw tag scope', () {
    /// Reads each of [tags] under [scope]'s profile, pushing an opening tag
    /// and popping a closing one, and answers what each push or pop
    /// reported: the opening order of the tag pushed or popped, or `null`.
    List<int?> step(RawTagScope scope, List<String> tags) {
      final List<int?> reported = <int?>[];
      for (final String tag in tags) {
        final RawInlineDirective directive = scope.read(tag);
        final RawOpenTag? opened = scope.push(directive);
        reported.add(opened?.order ?? scope.pop(directive.kind)?.order);
      }
      return reported;
    }

    for (final bool resolveHtml in <bool>[false, true]) {
      // Mutation: pop the top of the stack whatever its kind. The `</b>`
      // then pops the `<i>` opened after it, and the `<b>` stays open.
      test('a closing tag pops the latest open tag of its own kind with '
          'resolveHtml: $resolveHtml', () {
        final RawTagScope scope = RawTagScope(resolveHtml: resolveHtml);
        expect(step(scope, <String>['<b>', '<i>']), <int?>[0, 1]);
        final RawOpenTag? bold = scope.pop(scope.read('</b>').kind);
        expect(bold?.kind, RawInlineDirectiveKind.openStrong);
        expect(bold?.order, 0);
        expect(scope.openKinds, <RawInlineDirectiveKind>[
          RawInlineDirectiveKind.openEmphasis,
        ]);
        final RawOpenTag? italic = scope.pop(scope.read('</i>').kind);
        expect(italic?.kind, RawInlineDirectiveKind.openEmphasis);
        expect(italic?.order, 1);
        expect(scope.openKinds, isEmpty);

        final RawOpenTag? cite = RawTagScope(
          resolveHtml: resolveHtml,
        ).pop(RawInlineDirectiveKind.closeCite);
        expect(cite, isNull);
        expect(
          step(RawTagScope(resolveHtml: resolveHtml), <String>[
            '<em>',
            '<code>',
            '<b>',
            '</em>',
            '<strong>',
            '</b>',
            '</code>',
            '</strong>',
          ]),
          <int?>[0, 1, 2, 0, 3, 3, 1, 2],
        );
      });

      // Mutation: let an unmatched close pop the top. The `</u>` then pops
      // the `<b>`, and the scope holds no open tag.
      test('an unmatched closing tag is ignored with resolveHtml: '
          '$resolveHtml', () {
        final RawTagScope scope = RawTagScope(resolveHtml: resolveHtml);
        expect(step(scope, <String>['</u>', '<b>', '</u>']), <int?>[
          null,
          0,
          null,
        ]);
        expect(scope.openKinds, <RawInlineDirectiveKind>[
          RawInlineDirectiveKind.openStrong,
        ]);
        expect(step(scope, <String>['</b>', '</b>', '</q>']), <int?>[
          0,
          null,
          null,
        ]);
        expect(scope.openKinds, isEmpty);
      });

      // Mutations: treat `<tt>` as preserve under `resolveHtml: false`,
      // which makes `<tt>` open a preserve region there; clear the state on
      // the first of two closes, which ends the region while one `<code>`
      // is still open.
      test('opensPreserve holds while a raw <code>, or <tt> under '
          'resolveHtml, is open with resolveHtml: $resolveHtml', () {
        final RawTagScope scope = RawTagScope(resolveHtml: resolveHtml);
        expect(scope.opensPreserve, isFalse);
        step(scope, <String>['<code>']);
        expect(scope.opensPreserve, isTrue);
        step(scope, <String>['<b>', '</b>']);
        expect(scope.opensPreserve, isTrue);
        step(scope, <String>['</code>']);
        expect(scope.opensPreserve, isFalse);

        final RawTagScope tt = RawTagScope(resolveHtml: resolveHtml);
        step(tt, <String>['<tt>']);
        expect(tt.opensPreserve, resolveHtml);
        step(tt, <String>['</tt>']);
        expect(tt.opensPreserve, isFalse);

        final RawTagScope nested = RawTagScope(resolveHtml: resolveHtml);
        step(nested, <String>['<code>', '<CODE >', '</code>']);
        expect(nested.opensPreserve, isTrue);
        step(nested, <String>['</code>']);
        expect(nested.opensPreserve, isFalse);
        step(nested, <String>['</code>']);
        expect(nested.opensPreserve, isFalse);
      });

      // Mutation: read the child's state from its own scope alone. The
      // child list under the open `<code>` then reads as outside a
      // preserve region.
      test('a frame below a preserve region is in it with resolveHtml: '
          '$resolveHtml', () {
        final RawTagScope parent = RawTagScope(resolveHtml: resolveHtml);
        expect(parent.inPreserve(false), isFalse);
        step(parent, <String>['<code>']);
        final bool parentInPreserve = parent.inPreserve(false);
        expect(parentInPreserve, isTrue);
        final RawTagScope child = RawTagScope(resolveHtml: resolveHtml);
        expect(child.opensPreserve, isFalse);
        expect(child.inPreserve(parentInPreserve), isTrue);
        final RawTagScope grandchild = RawTagScope(resolveHtml: resolveHtml);
        expect(
          grandchild.inPreserve(child.inPreserve(parentInPreserve)),
          isTrue,
        );

        step(parent, <String>['</code>']);
        final RawTagScope sibling = RawTagScope(resolveHtml: resolveHtml);
        expect(sibling.inPreserve(parent.inPreserve(false)), isFalse);
        step(sibling, <String>['<code>']);
        expect(sibling.inPreserve(parent.inPreserve(false)), isTrue);
      });

      // Mutation: push `<span>`. The scope then holds an open tag after
      // `<span>`, and its `</span>` pops it.
      test('tags that open no style or quote push and pop nothing with '
          'resolveHtml: $resolveHtml', () {
        const List<String> transparent = <String>[
          '<span>',
          '<span class="x">',
          '<bdi>',
          '<bdo dir="rtl">',
          '<kbd>',
          '<!-- c -->',
          '<sub>',
          '<sup>',
          '<abbr title="t">',
          '<a id="x">',
          '<b/>',
          '</kbd>',
          '</bdo>',
          '</bdi>',
          '</span>',
          '</sub>',
          '</sup>',
          '</abbr>',
          '</a>',
        ];
        final RawTagScope scope = RawTagScope(resolveHtml: resolveHtml);
        expect(step(scope, transparent), everyElement(isNull));
        expect(scope.openKinds, isEmpty);
        expect(scope.opensPreserve, isFalse);

        step(scope, <String>['<b>']);
        expect(step(scope, transparent), everyElement(isNull));
        expect(scope.openKinds, <RawInlineDirectiveKind>[
          RawInlineDirectiveKind.openStrong,
        ]);
      });
    }

    test('openKinds lists the open tags in opening order', () {
      final RawTagScope scope = RawTagScope(resolveHtml: false);
      step(scope, <String>['<q>', '<u>', '<mark>', '<u>', '<small>']);
      step(scope, <String>['</mark>', '</u>']);
      expect(scope.openKinds, <RawInlineDirectiveKind>[
        RawInlineDirectiveKind.openQuote,
        RawInlineDirectiveKind.openUnderline,
        RawInlineDirectiveKind.openSmall,
      ]);
    });
  });

  group('depth bounds', () {
    test('are the hostile-input bounds', () {
      expect(maxVisualKbdDepth, 2);
      expect(maxInlineHtmlWidgetDepth, 32);
    });

    test('rendered text draws a keycap at the kbd bound flat', () {
      String nested(int outer) =>
          '${'<kbd>' * outer}a<kbd> b</kbd>${'</kbd>' * outer}';
      // A keycap below the bound is its own context and trims its edges; at
      // the bound it is flat text and shares white space with its neighbours.
      expect(
        _renderedText(
          nested(maxVisualKbdDepth - 1),
          const MarkdownOptions.github(),
        ),
        'ab',
      );
      expect(
        _renderedText(
          nested(maxVisualKbdDepth),
          const MarkdownOptions.github(),
        ),
        'a b',
      );
    });

    // Mutations:
    // - change `frame.inlineHtmlDepth >= maxInlineHtmlWidgetDepth` to `>` in
    //   `DrawnInline.widgetPairCloseAt` (or `<` to `<=` in
    //   `_classifyRawDirective`), so depth `maxInlineHtmlWidgetDepth` still
    //   opens a sub-frame and closes `<q>` early (`“x”yz` instead of `“xy”z`);
    // - change `inlineHtmlDepth + 1` to `inlineHtmlDepth` in the raw pair or
    //   parsed `SubscriptNode`/`SuperscriptNode`/`AbbrInlineNode` rendered-text
    //   callers, so depth never reaches the bound (`“x”yz` at the bound);
    // - reset the `: inlineHtmlDepth` cap branch to `0`, so depth
    //   `maxInlineHtmlWidgetDepth + 1` opens a sub-frame (`“x”yz`).
    for (final MapEntry<String, String Function(int outer)> kind
        in _rawWidgetNests.entries) {
      test('rendered text stops making ${kind.key} widgets at the bound', () {
        expect(
          _renderedText(
            kind.value(maxInlineHtmlWidgetDepth - 1),
            const MarkdownOptions(),
          ),
          _quotedInWidgetScope,
        );
        expect(
          _renderedText(
            kind.value(maxInlineHtmlWidgetDepth),
            const MarkdownOptions(),
          ),
          _quotedInLine,
        );
        expect(
          _renderedText(
            kind.value(maxInlineHtmlWidgetDepth + 1),
            const MarkdownOptions(),
          ),
          _quotedInLine,
        );
      });
    }
    for (final MapEntry<
          String,
          MarkdownInlineNode Function(List<MarkdownInlineNode>)
        >
        kind
        in _parsedWidgets.entries) {
      test('rendered text stops making ${kind.key} widgets at the bound', () {
        String rendered(int outer) {
          final MarkdownDocument doc = _parsedWidgetNest(kind.value, outer);
          return doc.renderedTextOf(doc.blocks.single).text;
        }

        expect(rendered(maxInlineHtmlWidgetDepth - 1), _quotedInWidgetScope);
        expect(rendered(maxInlineHtmlWidgetDepth), _quotedInLine);
        expect(rendered(maxInlineHtmlWidgetDepth + 1), _quotedInLine);
      });
    }
  });
}
