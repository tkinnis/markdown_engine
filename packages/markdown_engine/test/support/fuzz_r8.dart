// Seeded Markdown fuzzer: lazy lines, setext headings, open fences, HTML
// blocks, tables in quotes, alerts, definition lists, details, figures,
// aligned blocks, footnotes, frontmatter, CRLF and tabs.
import 'dart:math';

const List<String> bits = <String>[
  'word',
  'two words',
  '*em*',
  '__strong__',
  '`co|de`',
  '``` x `` y ```',
  '[txt][r1]',
  '[r2][]',
  '[r1]',
  '[inl](</a b> "t")',
  '![al\\]t](i.png "x")',
  '&#x41;&copy;',
  r'\|',
  r'\\',
  r'a\_b',
  '<x@y.zz>',
  'https://e.x/p?q=1.',
  'www.w.org',
  r'$a_1$',
  r'$$b$$',
  '~~s~~',
  '==m==',
  'x^2^',
  '<kbd>K</kbd>',
  'ABR',
  'ABR-x',
  '[^b]',
  '[^a]',
  '[^c]',
  '<b>raw</b>',
  ':+1:',
  "it's -- ok...",
  'end\\',
  'tab\there',
  '😀ü',
  '<!-- c -->',
];

String inl(Random r) => List<String>.generate(
  1 + r.nextInt(3),
  (_) => bits[r.nextInt(bits.length)],
).join(r.nextInt(3) == 0 ? '' : ' ');

String prefixLines(String body, String first, String rest) {
  final List<String> ls = body.split('\n');
  final StringBuffer b = StringBuffer();
  for (int i = 0; i < ls.length; i++) {
    if (i == ls.length - 1 && ls[i].isEmpty) {
      break;
    }
    final String p = i == 0 ? first : rest;
    b.write(ls[i].isEmpty ? p.trimRight() : '$p${ls[i]}');
    b.write('\n');
  }
  return b.toString();
}

String block(Random r, int depth) {
  final int k = r.nextInt(depth >= 3 ? 7 : 19);
  switch (k) {
    case 0:
    case 1:
      // Paragraph, sometimes multi-line with leading spaces on continuation.
      final int n = 1 + r.nextInt(3);
      return List<String>.generate(
            n,
            (int i) => '${i == 0 ? '' : ' ' * r.nextInt(4)}${inl(r)}',
          ).join('\n') +
          '\n';
    case 2:
      return '${'#' * (1 + r.nextInt(6))} ${inl(r)}${r.nextBool() ? ' {#h${r.nextInt(9)}}' : ''}\n';
    case 3:
      return '${inl(r)}\n${r.nextBool() ? '---' : '==='}\n';
    case 4:
      return '| h1 | h\\|2 | `a|b` |\n|:--|--:|:-:|\n'
          '| ${inl(r)} | c\\|d | e |\n${r.nextBool() ? '| f | ${inl(r)} |\n' : ''}';
    case 5:
      return '~~~\nfenced ${r.nextInt(5)}\n~~~\n';
    case 6:
      return '[r${1 + r.nextInt(2)}]: /u${r.nextInt(9)}\n*[ABR]: Abbr\n';
    case 7:
      // Block quote with optional lazy line.
      final String inner = block(r, depth + 1);
      String q = prefixLines(inner, '> ', r.nextBool() ? '>' : '> ');
      if (r.nextInt(3) == 0 &&
          !inner.contains('|') &&
          inner.split('\n').length == 2) {
        q += '${inl(r)}\n';
      }
      return q;
    case 8:
      final String m = <String>['-', '+', '1.', '3)'][r.nextInt(4)];
      final String pad = ' ' * (m.length + 1 + r.nextInt(2));
      final StringBuffer b = StringBuffer();
      final int items = 1 + r.nextInt(3);
      final bool loose = r.nextBool();
      for (int i = 0; i < items; i++) {
        final String body = r.nextInt(3) == 0
            ? '${r.nextBool() ? '[ ] ' : ''}${inl(r)}\n'
            : block(r, depth + 1);
        b.write(prefixLines(body, '$m${pad.substring(m.length)}', pad));
        if (loose) {
          b.write('\n');
        }
      }
      return b.toString();
    case 9:
      final String kind = <String>['NOTE', 'TIP', 'WARNING'][r.nextInt(3)];
      final String inner =
          '${block(r, depth + 1)}${r.nextBool() ? '\n${block(r, depth + 1)}' : ''}';
      return '> [!$kind]${r.nextBool() ? ' Custom' : ''}\n${prefixLines(inner, '> ', '> ')}';
    case 10:
      final StringBuffer b = StringBuffer('Term ${inl(r)}\n');
      if (r.nextBool()) {
        b.write('Second ${inl(r)}\n');
      }
      final int defs = 1 + r.nextInt(2);
      for (int i = 0; i < defs; i++) {
        b.write(':   ${inl(r)}\n');
        if (r.nextBool()) {
          b.write('\n${prefixLines(block(r, depth + 1), '    ', '    ')}');
        }
      }
      return b.toString();
    case 11:
      return '<details${r.nextBool() ? ' open' : ''}>\n'
          '<summary>${inl(r)}</summary>\n\n${block(r, depth + 1)}\n</details>\n';
    case 12:
      return '<figure>\n\n${block(r, depth + 1)}\n'
          '<figcaption>\n${inl(r)}\n</figcaption>\n</figure>\n';
    case 13:
      return '<div align="${r.nextBool() ? 'center' : 'right'}">\n\n${block(r, depth + 1)}\n</div>\n';
    case 14:
      final String l = <String>['a', 'b', 'c'][r.nextInt(3)];
      final String body = block(r, depth + 1);
      return '[^$l]: ${body.trimRight().replaceAll('\n', '\n    ')}\n'
          '${r.nextBool() ? '\n    ${inl(r)}\n' : ''}';
    case 15:
      return '\$\$\n${r.nextBool() ? 'x' : 'a \\\\ b'}\n\$\$\n';
    case 16:
      return '    indented\n\tcode\n';
    case 17:
      return '<div>\n*not md*\n</div>\n';
    default:
      return '***\n';
  }
}

String doc(Random r) {
  final StringBuffer b = StringBuffer();
  if (r.nextInt(5) == 0) {
    b.write(r.nextBool() ? '---\nt: 1\nlist: [a]\n---\n' : '+++\nt = 1\n+++\n');
  }
  final int n = 1 + r.nextInt(7);
  for (int i = 0; i < n; i++) {
    b.write(block(r, 0));
    if (r.nextInt(4) != 0) {
      b.write('\n');
    }
  }
  if (r.nextBool()) {
    b.write('\n[r1]: /end "T"\n*[ABR]: Late\n');
  }
  if (r.nextBool()) {
    b.write('\n[^a]: Late a ${inl(r)}\n');
  }
  String s = b.toString();
  if (r.nextInt(6) == 0) {
    s = s.trimRight();
  }
  if (r.nextInt(4) == 0) {
    s = s.replaceAll('\n', '\r\n');
  }
  return s;
}

String mutate(Random r, String s) {
  if (s.isEmpty) {
    return 'x';
  }
  final int at = r.nextInt(s.length + 1);
  switch (r.nextInt(5)) {
    case 0:
      return s.substring(0, at) +
          bits[r.nextInt(bits.length)] +
          s.substring(at);
    case 1:
      final int end = (at + 1 + r.nextInt(6)).clamp(0, s.length);
      return s.substring(0, at.clamp(0, s.length)) + s.substring(end);
    case 2:
      return 'Lead ${inl(r)}\n\n$s';
    case 3:
      return s.substring(0, at) + '\n' + s.substring(at);
    default:
      return s.substring(0, at) + ' ' + s.substring(at);
  }
}
