// Seeded Markdown fuzzer: footnote definitions in wide items, quotes and
// lists, definitions in definitions, lazy lines, summary and caption tags
// with repeated markup, CRLF and frontmatter.
import 'dart:math';

const List<String> words = <String>[
  'alpha',
  'beta *em*',
  '`co de`',
  '[^a]',
  '[^b]',
  '[^c]',
  'x &amp; y',
  r'a\*b',
  '**st**',
  'https://e.x/p',
  '[^q] lazy',
];

bool noLazyRef = false;

String line(Random r) {
  final int n = 1 + r.nextInt(3);
  final String s = List<String>.generate(
    n,
    (_) => words[r.nextInt(words.length)],
  ).join(' ');
  return noLazyRef ? 'w $s' : s;
}

String def(Random r, String label, int depth) {
  final StringBuffer b = StringBuffer('[^$label]: ${line(r)}\n');
  final int k = r.nextInt(4);
  for (int i = 0; i < k; i++) {
    switch (r.nextInt(7)) {
      case 0:
        b.write('    ${line(r)}\n');
      case 1:
        b.write('${line(r)}\n'); // lazy
      case 2:
        b.write('\n    ${line(r)}\n');
      case 3:
        if (depth < 2) {
          final String inner = def(
            r,
            String.fromCharCode(97 + r.nextInt(4)),
            depth + 1,
          );
          b.write('\n');
          for (final String l in inner.split('\n')) {
            if (l.isNotEmpty) b.write('    $l\n');
          }
        }
      case 4:
        b.write('\n    > ${line(r)}\n');
      case 5:
        b.write('\n    - ${line(r)}\n');
      default:
        b.write('  ${line(r)}\n');
    }
  }
  return b.toString();
}

String indentAll(String s, String pre, {String first = ''}) {
  final List<String> ls = s.split('\n');
  final StringBuffer b = StringBuffer();
  for (int i = 0; i < ls.length; i++) {
    if (ls[i].isEmpty) {
      if (i < ls.length - 1) {
        b.write(pre.trimRight().isEmpty ? '\n' : '${pre.trimRight()}\n');
      }
      continue;
    }
    b.write(i == 0 && first.isNotEmpty ? first : pre);
    b.write('${ls[i]}\n');
  }
  return b.toString();
}

String block(Random r) {
  final String label = String.fromCharCode(97 + r.nextInt(4));
  switch (r.nextInt(16)) {
    case 0:
      return '${line(r)}\n';
    case 1:
      return def(r, label, 0);
    case 2:
      return '1.  ${line(r)}\n\n${indentAll(def(r, label, 1), '    ')}';
    case 3:
      return '-   ${line(r)}\n\n${indentAll(def(r, label, 1), '    ')}';
    case 4:
      return '> 1.  ${line(r)}\n>\n${indentAll(def(r, label, 1), '>     ')}';
    case 5:
      return '1.  ${line(r)}\n\n    > ${def(r, label, 2).split('\n').first}\n';
    case 6:
      return '<details>\n<summary>${line(r)}</summary>\n\nUse `<summary>X</summary>` ${line(r)}\n\n</details>\n';
    case 7:
      return '<figure>\n\nSee `<figcaption>Cap</figcaption>` ${line(r)}\n\n<figcaption>Cap</figcaption>\n</figure>\n';
    case 8:
      return '<figure>\n<figcaption>Cap</figcaption>\n\nSee `<figcaption>Cap</figcaption>`\n\n</figure>\n';
    case 9:
      return 'Term\n: ${def(r, label, 2).split('\n').first}\n';
    case 10:
      return '> ${line(r)}\n${r.nextBool() ? 'lazy ' : '> '}${line(r)}\n${r.nextBool() ? def(r, label, 0) : ''}';
    case 11:
      return '- ${line(r)}\n  ${line(r)}\n';
    case 12:
      return 'Head\n${r.nextBool() ? '---' : '==='}\n${def(r, label, 0)}';
    case 13:
      return '${['<!-- c -->', '<pre>\nx\n</pre>', '<?x ?>', '<!X>', '<![CDATA[x]]>', '<div>\nx\n', '<span>\nx\n'][r.nextInt(7)]}\n${def(r, label, 0)}';
    case 14:
      return '[r]: /u\n*[ALPHA]: A\n${def(r, label, 0)}';
    default:
      return '| a |\n|---|\n| ${line(r)} |\n\n${def(r, label, 0)}';
  }
}

String doc(Random r) {
  final StringBuffer b = StringBuffer();
  if (r.nextInt(6) == 0) b.write('---\nt: 1\n---\n');
  final int n = 2 + r.nextInt(5);
  for (int i = 0; i < n; i++) {
    b.write(block(r));
    b.write('\n');
  }
  b.write('Cite[^a] [^b] [^c] [^d]\n');
  String s = b.toString();
  if (r.nextInt(4) == 0) s = s.substring(0, s.length - 1);
  if (r.nextInt(5) == 0) s = s.replaceAll('\n', '\r\n');
  return s;
}

String mutate(Random r, String s) {
  final List<String> ls = s.split('\n');
  final int i = r.nextInt(ls.length);
  switch (r.nextInt(5)) {
    case 0: // re-indent a line by one space
      ls[i] = ls[i].startsWith(' ') && r.nextBool()
          ? ls[i].substring(1)
          : ' ${ls[i]}';
    case 1: // move a space to another line's end
      if (ls[i].startsWith(' ')) {
        ls[i] = ls[i].substring(1);
        final int j = r.nextInt(ls.length);
        ls[j] = '${ls[j]} ';
      }
    case 2: // insert a char
      final int at = r.nextInt(ls[i].length + 1);
      ls[i] =
          '${ls[i].substring(0, at)}${'x *`['[r.nextInt(5)]}${ls[i].substring(at)}';
    case 3: // insert a line
      ls.insert(i, r.nextBool() ? '' : line(r));
    default: // delete a char
      if (ls[i].isNotEmpty) {
        final int at = r.nextInt(ls[i].length);
        ls[i] = ls[i].substring(0, at) + ls[i].substring(at + 1);
      }
  }
  return ls.join('\n');
}
