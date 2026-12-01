// Markdown inputs from the probe and repro files, used as line-query seeds.

/// Fixed inputs: (source file, Markdown).
const List<(String, String)> reproSeeds = <(String, String)>[
  ('r8_abbrdoc_exact.dart', '*[HTML]: Hyper Text\n\nUse HTML here\n'),
  ('r8_abbrdoc_exact.dart', '> *[CSS]: Sheets\n>\n> a CSS b\n'),
  ('r8_apidocs_lines.dart', '> [!NOTE]\n> para\n>\n> ```\n> code\n> ```\n'),
  ('r8_apidocs_lines.dart', '> [!TIP]\n> para\n>\n> - one\n> - two\n'),
  ('r8_apidocs_lines.dart', 'Term\n: def\n\n      code\n\nTerm2\n: two\n'),
  ('r8_apidocs_lines.dart', '# A\n\n\n\nb\n'),
  (
    'r8_apidocs_probe.dart',
    '---\ntitle: Release Notes\n---\n\n# Overview\n\nPure-Dart **CommonMark** and *GFM* with `code`, ~~old~~, and ==highlight==.\n',
  ),
  ('r8_apidocs_probe.dart', '> a **bold** c\n'),
  ('r8_apidocs_probe.dart', '- x *em* y\n'),
  ('r8_apidocs_probe.dart', 'a \\* b\n'),
  ('r8_apidocs_probe.dart', 'a &amp; b\n'),
  ('r8_apidocs_probe.dart', 'see <https://example.com> ok\n'),
  ('r8_apidocs_probe.dart', 'see https://example.com ok\n'),
  ('r8_apidocs_probe.dart', 'see www.example.com ok\n'),
  ('r8_apidocs_probe.dart', 'a \$x+y\$ b\n'),
  ('r8_apidocs_probe.dart', 'a :smile: b\n'),
  ('r8_apidocs_probe.dart', 'a "q" b -- c\n'),
  ('r8_apidocs_probe.dart', 'a `` x `` b\n'),
  ('r8_apidocs_probe.dart', 'a ![alt text](u.png) b\n'),
  ('r8_apidocs_probe.dart', '| a | **b** |\n|---|---|\n| c | d |\n'),
  ('r8_apidocs_probe.dart', '> [!NOTE]\n> body *x*\n>\n> second\n'),
  ('r8_apidocs_probe.dart', 'see [x][r]\n\n[r]: /u\n'),
  ('r8_apidocs_probe.dart', 'a[^1] b\n\n[^1]: note\n'),
  ('r8_apidocs_probe.dart', 'x\r\n\r\n> a **b**\r\n'),
  ('r8_apidocs_probe.dart', 'Term\n: def one\n\n: def two\n'),
  ('r8_apidocs_probe.dart', '# H\n\npara *x*\n'),
  ('r8_apidocs_rendered.dart', '> x &amp; y\n'),
  ('r8_apidocs_rendered.dart', '> x \$a\$ y\n'),
  ('r8_apidocs_rendered.dart', '- <https://e.com> z\n'),
  (
    'r8_apidocs_rendered.dart',
    '---\nt: 1\n---\n\nline one\nline two\n\n***\n\nText[^n].\n\n[^n]: Note.\n',
  ),
  ('r8_apidocs_retain.dart', '```\n'),
  ('r8_apidocs_retain.dart', '```\n\ntail\n'),
  ('r8_apidocsrefute_gap.dart', ' > '),
  ('r8_apidocsrefute_gap.dart', 'Term\n: def one\n'),
  ('r8_apidocsrefute_probe.dart', 'x &amp; y'),
  ('r8_apidocsrefute_probe.dart', '> x &amp; y'),
  ('r8_apidocsrefute_probe.dart', '- <https://e.com> z'),
  ('r8_apidocsrefute_probe.dart', '> x \\* y'),
  ('r8_apidocsrefute_probe.dart', '  x &amp; y'),
  ('r8_fnref_probe.dart', '[^a]: xx yy\n    zz\n\nCite[^a]\n'),
  ('r8_fnref_probe.dart', '1. a\n\n   [^a]: xx yy\n   zz\n\nCite[^a]\n'),
  ('r8_fnref_probe.dart', '1.  a\n\n    [^a]: xx yy\n    zz\n\nCite[^a]\n'),
  ('r8_fnref_probe.dart', '-   a\n\n    [^a]: xx yy\n\nCite[^a]\n'),
  ('r8_fnref_probe.dart', '10. a\n\n    [^a]: xx yy\n\nCite[^a]\n'),
  ('r8_fnref_probe.dart', '> 1.  a\n>\n>     [^a]: xx yy\n\nCite[^a]\n'),
  ('r8_fnsec_onepara.dart', 'Plain first paragraph.\n\n'),
  ('r8_fnsec_onepara.dart', 'Cite [^n0].\n'),
  (
    'r8_nestedrefute_probe_test.dart',
    '<div align="center">\n\nfoo\n  **bar** baz\n\n</div>\n',
  ),
  (
    'r8_nestedrefute_probe_test.dart',
    '<figure>\n\nfoo\n  **bar** baz\n\n<figcaption>c</figcaption>\n</figure>\n',
  ),
  (
    'r8_nestedrefute_probe_test.dart',
    '<details>\n<summary>s</summary>\n\nfoo\n  **bar** baz\n\n</details>\n',
  ),
  (
    'r8_nestedrefute_probe_test.dart',
    'Cite[^1].\n\n[^1]: foo\n  **bar** baz\n',
  ),
  (
    'r8_qcorr_footnote_in_wide_list_item.dart',
    '- a\n  [^a]: xx yy\n\nCite[^a]\n',
  ),
  (
    'r8_qcorr_footnote_in_wide_list_item.dart',
    'Para\n[^a]: xx yy\n\nCite[^a]\n',
  ),
  (
    'r8_qcorr_footnote_in_wide_list_item.dart',
    '> [!NOTE]\n> [^a]: xx yy\n> zz\n\nCite[^a]\n',
  ),
  (
    'r8_qcorr_footnote_in_wide_list_item.dart',
    'Term\n:   d\n\n    [^a]: xx yy\n\nCite[^a]\n',
  ),
  (
    'r8_qcorr_footnote_in_wide_list_item.dart',
    '<details>\n<summary>s</summary>\n\n[^a]: xx yy\n\n</details>\n\nCite[^a]\n',
  ),
  (
    'r8_qcorr_footnote_in_wide_list_item.dart',
    '[^b]: first *b*\n\n[^a]: xx `yy`\n\nCite[^a] and[^b]\n',
  ),
  (
    'r8_qcorr_footnote_in_wide_list_item.dart',
    '[^a]: xx\n    > yy *q*\n\nCite[^a]\n',
  ),
  (
    'r8_qcorr_footnote_in_wide_list_item.dart',
    '- [^a]: xx\n\n      yy *q*\n\nCite[^a]\n',
  ),
  (
    'r8_qcorr_footnote_in_wide_list_item.dart',
    '1.  a\n\n    [^a]: > [!NOTE]\n        > one\n        >\n        > two\n\nCite[^a]\n',
  ),
  (
    'r8_qcorr_footnote_in_wide_list_item.dart',
    '1.  a\n\n    [^a]: Term\n        :   one\n\n            two\n\nCite[^a]\n',
  ),
  (
    'r8_qcorr_footnote_in_wide_list_item.dart',
    '1.  a\n\n    [^a]: lead\n\n        second *para* here\n\nCite[^a]\n',
  ),
  ('r8_r17refute_inline_identity_test.dart', '> lead\n> more *em* tail\n'),
  ('r8_r17refute_inline_identity_test.dart', 'lead\n  more *em* tail\n'),
  ('r8_r17refute_inline_identity_test.dart', '- lead\n  more *em* tail\n'),
  ('r8_refute_tests_probe_test.dart', 'Term\n: first\nsecond *x* end\n'),
  ('r8_refute_tests_probe_test.dart', 'One *a*\n*[HTML]: Hyper\nTwo *b* end\n'),
  (
    'r8_refute_tests_probe_test.dart',
    '| a | b |\n|---|---|\n| x |\n| yy | zz |\n',
  ),
  ('r8_refute_tests_probe_test.dart', 'See <img src="x.png" alt=Cat> tail\n'),
  ('r8_refute_tests_probe_test.dart', 'Term\n:    Def *x*\n'),
  (
    'r8_refute_tests_probe_test.dart',
    '> [ref]: /u\n> Intro *x*\n> | a | b |\n> |---|---|\n> | c | d |\n',
  ),
  ('r8_spanrefute_probe.dart', '| x **b** y | `c` |\n|---|---|\n'),
  (
    'r8_sumrefute_last_match_probe.dart',
    '<details>\n<summary>X</summary>\n\nUse `<summary>X</summary>` here\n\n</details>\n',
  ),
  (
    'r8_sumrefute_last_match_probe.dart',
    '<figure>\n<figcaption>Cap</figcaption>\n\nSee `<figcaption>Cap</figcaption>`\n\n</figure>\n',
  ),
  ('r8_tests_nested_probe_test.dart', 'X\nUse'),
  ('r8_tests_nested_probe_test.dart', 'Term\nDef x'),
  (
    'r8_tests_nested_probe_test.dart',
    '| a | b |\n|---|---|\n| \u{A0}xy | z |\n',
  ),
  ('r8_tests_nested_probe_test.dart', 'Term\nfirst second x end'),
  (
    'r8_tests_picture_ast_probe.dart',
    '<picture><source media="(prefers-color-scheme: dark)" srcset="d.png"><img title="a>b" src="l.png" alt="Cap &amp; tail"></picture>\n',
  ),
  (
    'r8_tests_removed_probe.dart',
    '# Heading\n\nVisit https://example.org today.\n',
  ),
  ('r8_tests_removed_probe.dart', '| Col A | Col B |\n|---|---|\n'),
  ('r8_tests_removed_probe.dart', '| foo | **Col**'),
  ('r8_tests_removed_probe.dart', ' tail |\n| a \\| b | *end* |'),
  ('r8_tests_removed_probe.dart', '| next | `ok` |\n'),
  (
    'r8_tests_removed_probe.dart',
    'Term\n: Def\n\n    <details>\n    <summary>Line 1\n    **bold**</summary>\n\n    Body\n    </details>\n',
  ),
  (
    'r8_tests_removed_probe.dart',
    'Term\n: Def\n\n    <figure>\n\n    Body\n\n    <figcaption>Cap 1\n    *ital*</figcaption>\n    </figure>\n',
  ),
  (
    'r8_tests_removed_probe.dart',
    '> Quote one\n> quote *two* end\n\nPlain **bold** first\nsecond `code` line\n\n| A | B |\n|---|---|\n| x | y |\n',
  ),
  ('r8_tests_removed_probe.dart', '*[HTML]: HyperText\nPlain words only\n'),
  ('r9_cache_detail.dart', '1.  a\n\n    [^a]: xx yy\n  zz  \n\nCite[^a]\n'),
  (
    'r9_cache_detail.dart',
    '[^a]: outer\n\n    [^b]: inner yy\n    zz ww\n\nCite[^a][^b]\n',
  ),
  (
    'r9_cache_detail.dart',
    '[^a]: outer\n\n    [^b]: inner yy\n  zz ww  \n\nCite[^a][^b]\n',
  ),
  (
    'r9_cache_detail.dart',
    '[^a]: outer\n\n    [^b]: inner yy\n      zz ww\n\nCite[^a][^b]\n',
  ),
  (
    'r9_cache_detail.dart',
    'Cite[^a][^b]\n\n[^a]: outer\n\n    [^b]: inner yy\n    zz ww\n',
  ),
  (
    'r9_cache_detail.dart',
    'Cite[^a][^b]\n\n[^a]: outer\n\n    [^b]: inner yy\n  zz ww  \n',
  ),
  ('r9_cache_detail.dart', 'Cite[^a]\n\n[^a]: xx yy\n    zz ww\n'),
  ('r9_cache_detail.dart', 'Cite[^a]\n\n[^a]: xx yy\n  zz ww  \n'),
  ('r9_cache_detail.dart', '> a *x*\n> b c\n'),
  ('r9_cache_detail.dart', '> a *x*\n>  b c\n'),
  ('r9_cache_stale.dart', '1.  a\n\n    [^a]: xx yy\n zz   \n\nCite[^a]\n'),
  ('r9_cache_stale.dart', '1.  a\n\n    [^a]: xx yy\n    zz ww\n\nCite[^a]\n'),
  (
    'r9_cache_stale.dart',
    '1.  a\n\n    [^a]: xx yy\n      zz ww\n\nCite[^a]\n',
  ),
  ('r9_cache_stale.dart', '1.  a\n\n    [^a]:  xx yy\n   zz ww\n\nCite[^a]\n'),
  (
    'r9_cache_stale.dart',
    '1.  a\n\n    [^a]: xx yy  \n    zz ww\n\nCite[^a]\n',
  ),
  (
    'r9_cache_stale.dart',
    '1.  a\n\n    [^a]: xx yy  \n      zz ww\n\nCite[^a]\n',
  ),
  (
    'r9_cache_stale.dart',
    '[^a]: outer\n\n    [^b]: inner yy\n    zz\n\nCite[^a][^b]\n',
  ),
  (
    'r9_cache_stale.dart',
    '[^a]: outer\n\n    [^b]: inner yy\n  zz  \n\nCite[^a][^b]\n',
  ),
  (
    'r9_cache_stale.dart',
    '[^a]: outer\n\n    [^b]:  inner yy\n   zz ww\n\nCite[^a][^b]\n',
  ),
  ('r9_cache_stale.dart', '[^a]: xx yy\n    zz ww\n\nCite[^a]\n'),
  ('r9_cache_stale.dart', '[^a]:  xx yy\n   zz ww\n\nCite[^a]\n'),
  ('r9_cache_stale.dart', '[^a]: xx yy\n  zz ww  \n\nCite[^a]\n'),
  ('r9_cache_stale.dart', '> a *x*\n> b\n'),
  ('r9_cache_stale.dart', '>  a *x*\n> b\n'),
  ('r9_cache_stale.dart', '- a *x*\n  b c\n'),
  ('r9_cache_stale.dart', '- a *x*\n   b c\n'),
  ('r9_cache_stale.dart', '- a *x*\n b c \n'),
  ('r9_cache_stale.dart', '1.  a\n\n    para *x*\n    b c\n'),
  ('r9_cache_stale.dart', '1.  a\n\n    para *x*\n   b c \n'),
  ('r9_cache_stale.dart', '> - a *x*\n>   b c\n'),
  ('r9_cache_stale.dart', '> - a *x*\n>    b c\n'),
  ('r9_cache_stale.dart', '> [!NOTE]\n> a *x*\n> b c\n'),
  ('r9_cache_stale.dart', '> [!NOTE]\n>  a *x*\n> b c\n'),
  ('r9_cache_stale.dart', 'Term\n: a *x*\n  b c\n'),
  ('r9_cache_stale.dart', 'Term\n: a *x*\n   b c\n'),
  ('r9_cache_stale.dart', 'Term\n:   a *x*\n    b c\n'),
  ('r9_cache_stale.dart', 'Term\n:   a *x*\n  b c  \n'),
  ('r9_cache_stale.dart', 'x\n\n> a *x*\n> b\n'),
  ('r9_cache_stale.dart', 'xy\n\n> a *x*\n> b\n'),
  (
    'r9_cache_stale.dart',
    'x\n\n1.  a\n\n    [^a]: xx yy\n    zz\n\nCite[^a]\n',
  ),
  (
    'r9_cache_stale.dart',
    'xy\n\n1.  a\n\n    [^a]: xx yy\n    zz\n\nCite[^a]\n',
  ),
  (
    'r9_cache_stale.dart',
    'x\n\n[^a]: outer\n\n    [^b]: inner yy\n\nCite[^a][^b]\n',
  ),
  (
    'r9_cache_stale.dart',
    'xyz\n\n[^a]: outer\n\n    [^b]: inner yy\n\nCite[^a][^b]\n',
  ),
  ('r9_cache_stale.dart', '- a\n\n  [^a]: xx yy\n\nCite[^a]\n'),
  ('r9_cache_stale.dart', '> [^a]: xx yy\n\nCite[^a]\n'),
  ('r9_cache_stale.dart', '>  [^a]: xx yy\n\nCite[^a]\n'),
  (
    'r9_cache_stale.dart',
    '<details>\n<summary>S *x*</summary>\n\nbody\n\n</details>\n',
  ),
  (
    'r9_cache_stale.dart',
    '<details>\n<summary> S *x*</summary>\n\nbody\n\n</details>\n',
  ),
  (
    'r9_cache_stale.dart',
    '<figure>\n\nbody\n\n<figcaption>C *x*</figcaption>\n</figure>\n',
  ),
  (
    'r9_cache_stale.dart',
    '<figure>\n\nbody\n\n<figcaption>C *x* </figcaption>\n</figure>\n',
  ),
  ('r9_fn_cost.dart', 'Ref[^o].\n\n[^o]: Outer note.\n\n'),
  ('r9_fn_cost.dart', '1.  item\n\n'),
  (
    'r9_fn_holders.dart',
    '1.  a\n\n    [^a]: > [!NOTE]\n        > one\n\nCite[^a]\n',
  ),
  (
    'r9_fn_holders.dart',
    '1.  a\n\n    [^a]: Term\n        : Def one\n\nCite[^a]\n',
  ),
  (
    'r9_fn_holders.dart',
    '1.  a\n\n    [^a]: para one\n\n        para two\n\nCite[^a]\n',
  ),
  ('r9_fn_holders.dart', '1.  a\n\n    > [^a]: xx yy\n    > zz\n\nCite[^a]\n'),
  ('r9_fn_holders.dart', '1.  a\n\n    - [^a]: xx yy\n      zz\n\nCite[^a]\n'),
  (
    'r9_fn_holders.dart',
    '1.  a\n\n    -   b\n\n        [^a]: xx yy\n\nCite[^a]\n',
  ),
  (
    'r9_fn_holders.dart',
    '1.  a\n\n    > [!NOTE]\n    > [^a]: xx yy\n\nCite[^a]\n',
  ),
  (
    'r9_fn_holders.dart',
    '1.  a\n\n    <details>\n    <summary>S</summary>\n\n    [^a]: xx yy\n\n    </details>\n\nCite[^a]\n',
  ),
  (
    'r9_fn_holders.dart',
    '1.  a\n\n    <figure>\n\n    [^a]: xx yy\n\n    <figcaption>c</figcaption>\n    </figure>\n\nCite[^a]\n',
  ),
  ('r9_fn_holders.dart', 'Term\n: [^a]: xx yy\n\nCite[^a]\n'),
  ('r9_fn_holders.dart', 'Term\n:   [^a]: xx yy\n    zz\n\nCite[^a]\n'),
  ('r9_fn_holders.dart', 'Term\n: def\n\n    [^a]: xx yy\n\nCite[^a]\n'),
  (
    'r9_fn_holders.dart',
    '[^a]: outer *x*\n\n    [^b]: inner yy\n    zz\n\nCite[^a] and [^b]\n',
  ),
  ('r9_fn_holders.dart', '[^a]: outer\n\n    [^a]: inner yy\n\nCite[^a]\n'),
  (
    'r9_fn_holders.dart',
    '[^a]: outer\n\n    > [^b]: inner yy\n\nCite[^a][^b]\n',
  ),
  (
    'r9_fn_holders.dart',
    '[^a]: outer\n\n    [^b]: mid\n\n        [^c]: deep yy\n\nCite[^a][^b][^c]\n',
  ),
  (
    'r9_fn_holders.dart',
    '1.  a\n\n    [^a]: outer\n\n        [^b]: inner yy\n\nCite[^a][^b]\n',
  ),
  (
    'r9_fn_holders.dart',
    '[^a]: outer\n[^q] lazy text\n\n    [^b]: inner yy\n\nCite[^a][^b]\n',
  ),
  (
    'r9_fn_holders.dart',
    '[^a]: outer\n  [^q] lazy text\n\n    [^b]: inner yy\n\nCite[^a][^b]\n',
  ),
  (
    'r9_fn_holders.dart',
    '[^a]: outer\n\n    ```\n[^z]: in code\n    ```\n\n    [^b]: inner yy\n\nCite[^a][^b]\n',
  ),
  (
    'r9_fn_holders.dart',
    '[^a]: outer\n\n    ```\n    [^z]: in code\n    ```\n\n    [^b]: inner yy\n\nCite[^a][^b]\n',
  ),
  (
    'r9_fn_holders.dart',
    '[^a]: outer\n\n    <div>\n    [^z]: html\n    </div>\n\n    [^b]: inner yy\n\nCite[^a][^b]\n',
  ),
  (
    'r9_fn_holders.dart',
    'Para\n\n```\n[^z]: in fence\n```\n\n[^a]: top yy\n\n    [^b]: inner yy\n\nCite[^a][^b]\n',
  ),
  (
    'r9_fn_holders.dart',
    'Para\n\n<div>\n[^z]: html\n</div>\n\n[^a]: top yy\n\nCite[^a]\n',
  ),
  (
    'r9_fn_holders.dart',
    'Para\n\n    [^z]: indented code\n\n[^a]: top yy\n\nCite[^a]\n',
  ),
  ('r9_fn_holders.dart', '[^a]: top yy\n\n    code? [^z]: no\n\nCite[^a]\n'),
  (
    'r9_fn_holders.dart',
    '[ref]: /u\n[^a]: top yy\n\n    [^b]: inner zz\n\nCite[^a][^b] [ref]\n',
  ),
  (
    'r9_fn_holders.dart',
    '[ref]: /u\n  "[^t]: title"\n\n    [^b]: inner zz\n\nCite[^b] [ref]\n',
  ),
  (
    'r9_fn_holders.dart',
    '*[HTML]: [^x] Hyper\n\n    [^b]: inner zz\n\nCite[^b] HTML\n',
  ),
  (
    'r9_fn_holders.dart',
    '---\nt: 1\n---\n1.  a\n\n    [^a]: xx yy\n    zz\n\nCite[^a]\n',
  ),
  (
    'r9_fn_holders.dart',
    '1.  a\r\n\r\n    [^a]: xx yy\r\n    zz\r\n\r\nCite[^a]\r\n',
  ),
  (
    'r9_fn_holders.dart',
    '---\r\nt: 1\r\n---\r\n[^a]: outer\r\n\r\n    [^b]: inner yy\r\n\r\nCite[^a][^b]\r\n',
  ),
  (
    'r9_fn_holders.dart',
    '+++\nt = 1\n+++\n[^a]: outer\n\n    [^b]: inner yy\n\nCite[^a][^b]\n',
  ),
  ('r9_fn_holders.dart', '1.  a\n\n    [^Ab]: xx yy\n\nCite[^ab]\n'),
  ('r9_fn_holders.dart', '[^A]: outer\n\n    [^a]: inner yy\n\nCite[^a]\n'),
  ('r9_fn_holders.dart', '1.\ta\n\n\t[^a]: xx yy\n\nCite[^a]\n'),
  ('r9_fn_holders.dart', '[^a]: outer\n\n\t[^b]: inner yy\n\nCite[^a][^b]\n'),
  (
    'r9_fn_holders.dart',
    ' [^a]: outer\n\n     [^b]: inner yy\n\nCite[^a][^b]\n',
  ),
  ('r9_fn_holders.dart', '- a\n[^a]: xx yy\n\nCite[^a]\n'),
  ('r9_fn_holders.dart', '> a\n[^a]: xx yy\n\nCite[^a]\n'),
  (
    'r9_fn_holders.dart',
    '| a | b |\n|---|---|\n| c | d |\n[^a]: xx yy\n\nCite[^a]\n',
  ),
  ('r9_fn_holders.dart', '<div>\nx\n</div>\n[^a]: xx yy\n\nCite[^a]\n'),
  ('r9_fn_holders.dart', 'Term\n: def\n[^a]: xx yy\n\nCite[^a]\n'),
  ('r9_fn_holders.dart', '---\nt: 1\n---\n[^a]: xx yy\n    zz\n\nCite[^a]\n'),
  ('r9_fn_holders.dart', '[^a]: xx yy\n- item\n\nCite[^a]\n'),
  ('r9_fn_holders.dart', '# H\n[^a]: xx yy\n    > q zz\n\nCite[^a]\n'),
  (
    'r9_fn_holders.dart',
    '[^a]: one\n[^b]: two yy\n\n    [^c]: three zz\n\nCite[^a][^b][^c]\n',
  ),
  (
    'r9_fn_holders.dart',
    'Para\n[^a]: outer\n\n    [^b]: inner yy\n\nCite[^a][^b]\n',
  ),
  (
    'r9_fn_holders.dart',
    '- a\n[^a]: outer\n\n    [^b]: inner yy\n\nCite[^a][^b]\n',
  ),
  (
    'r9_fn_holders.dart',
    '> a\n[^a]: outer\n\n    [^b]: inner yy\n\nCite[^a][^b]\n',
  ),
  (
    'r9_fn_holders.dart',
    'Term\n: def\n[^a]: outer\n\n    [^b]: inner yy\n\nCite[^a][^b]\n',
  ),
  (
    'r9_fn_holders.dart',
    '| a | b |\n|---|---|\n[^a]: outer\n\n    [^b]: inner yy\n\nCite[^a][^b]\n',
  ),
  (
    'r9_fn_holders.dart',
    '<div>\nx\n</div>\n[^a]: outer\n\n    [^b]: inner yy\n\nCite[^a][^b]\n',
  ),
  (
    'r9_fn_holders.dart',
    '***\n[^a]: outer\n\n    [^b]: inner yy\n\nCite[^a][^b]\n',
  ),
  (
    'r9_fn_holders.dart',
    '```\nc\n```\n[^a]: outer\n\n    [^b]: inner yy\n\nCite[^a][^b]\n',
  ),
  (
    'r9_fn_holders.dart',
    '# H\n[^a]: outer\n\n    [^b]: inner yy\n\nCite[^a][^b]\n',
  ),
  (
    'r9_fn_holders.dart',
    '[^a]: outer\n    more\n[^q] lazy\n    [^b]: not def yy\n\nCite[^a]\n',
  ),
  (
    'r9_fn_holders.dart',
    '[^a]: > quote\n[^q] lazy\n\n    [^b]: inner yy\n\nCite[^a][^b]\n',
  ),
  (
    'r9_fn_holders.dart',
    '[^a]: - item\n[^q] lazy\n\n    [^b]: inner yy\n\nCite[^a][^b]\n',
  ),
  ('r9_incr_div.dart', 'para text\n'),
  ('r9_incr_div.dart', 'two\nlines\n'),
  ('r9_incr_div.dart', '# Head\n'),
  ('r9_incr_div.dart', 'Setext\n---\n'),
  ('r9_incr_div.dart', '<div>\nhtml x\n</div>\n'),
  ('r9_incr_div.dart', '<div>\n\nmd\n\n</div>\n'),
  ('r9_incr_div.dart', '<!-- c -->\n'),
  ('r9_incr_div.dart', '<!--\nc\n-->\n'),
  ('r9_incr_div.dart', '<?php x ?>\n'),
  ('r9_incr_div.dart', '<pre>\ncode\n</pre>\n'),
  ('r9_incr_div.dart', '<x-y>\n'),
  ('r9_incr_div.dart', '```\ncode\n```\n'),
  ('r9_incr_div.dart', '~~~js\na\n~~~\n'),
  ('r9_incr_div.dart', '    indented\n    code\n'),
  ('r9_incr_div.dart', '- a\n- b\n'),
  ('r9_incr_div.dart', '1. one\n2. two\n'),
  ('r9_incr_div.dart', '- a\n\n      code in item\n'),
  ('r9_incr_div.dart', '> quote\n> more\n'),
  ('r9_incr_div.dart', '> [!NOTE]\n> body\n'),
  ('r9_incr_div.dart', '| a | b |\n|---|---|\n| c | d |\n'),
  ('r9_incr_div.dart', 'Term\n: def\n'),
  ('r9_incr_div.dart', '[^f]: note\n'),
  ('r9_incr_div.dart', 'Cite[^f]\n'),
  ('r9_incr_div.dart', '[r]: /u\n'),
  ('r9_incr_div.dart', '\$\$\nx\n\$\$\n'),
  (
    'r9_incr_div.dart',
    '<details>\n<summary>S</summary>\n\nbody\n\n</details>\n',
  ),
  ('r9_incr_div.dart', '***\n'),
  (
    'r9_incr_div.dart',
    '<figure>\n\nbody\n\n<figcaption>\nc\n</figcaption>\n</figure>\n',
  ),
  (
    'r9_incr_div.dart',
    '<figure>\n\n## h\n\n<figcaption>\nc\n</figcaption>\n</figure>\n',
  ),
  ('r9_incr_div.dart', '<figure>\n<figcaption>c</figcaption>\n</figure>\n'),
  ('r9_incr_div.dart', '```'),
  ('r9_incr_div.dart', '~~~'),
  ('r9_incr_div.dart', '- '),
  ('r9_incr_div.dart', '<div>'),
  ('r9_incr_div.dart', '</div>'),
  ('r9_incr_div.dart', '<!--'),
  ('r9_incr_div.dart', '-->'),
  ('r9_incr_div.dart', '[^f]: '),
  ('r9_incr_div.dart', '    x\n'),
  ('r9_incr_min.dart', '**\n\n\n'),
  ('r9_incr_min.dart', '**\n\n-\n'),
  ('r9_incr_min.dart', 'para\n\n\n'),
  ('r9_incr_min.dart', 'para\n\n- x\n'),
  ('r9_incr_min.dart', '\$\$\$\n\n<x>\n'),
  ('r9_incr_min.dart', '\$\$\$\n\n<x> \n'),
  ('r9_incr_min.dart', '<!-->\n\n*'),
  ('r9_incr_min.dart', '<!--\n\n*'),
  ('r9_incr_min.dart', '~~~\n~~~\n\n<!---\n\n'),
  ('r9_incr_min.dart', '~~~\n~~~\n\n<!--\n\n'),
  ('r9_incr_min.dart', 't\n\n```\n*\n\n'),
  ('r9_incr_min.dart', 't\n\n```*\n\n'),
  (
    'r9_incr_min.dart',
    '<figure>\n<figcaption>c</figcaption>\n</figure>\n<div>\nx\n</div>\n',
  ),
  (
    'r9_incr_min.dart',
    '<figure>\n<figcaption>c</figcaption>\n</figure>\n<div>\nxy\n</div>\n',
  ),
  (
    'r9_lazy_min.dart',
    '[^a]: See\n[^q] too.\n\n    [^b]: beta *em*\n\nCite[^a][^b][^q]\n\n[^q]: q\n',
  ),
  (
    'r9_lazy_min.dart',
    '[^c]: https://e.x/p\n  [^c]\n\n    [^b]: one two\n\nCite[^c][^b]\n',
  ),
  (
    'r9_summary_caption.dart',
    '<details><summary>X</summary>\n\nUse `<summary>X</summary>` here\n\n</details>\n',
  ),
  (
    'r9_summary_caption.dart',
    '<details>\n\n<summary>X</summary>\n\nUse `<summary>X</summary>` here\n\n</details>\n',
  ),
  (
    'r9_summary_caption.dart',
    '> <details>\n> <summary>X</summary>\n>\n> Use `<summary>X</summary>` here\n>\n> </details>\n',
  ),
  (
    'r9_summary_caption.dart',
    '- <details>\n  <summary>X</summary>\n\n  Use `<summary>X</summary>` here\n\n  </details>\n',
  ),
  (
    'r9_summary_caption.dart',
    '1.  <details>\n    <summary>X</summary>\n\n    Use `<summary>X</summary>` here\n\n    </details>\n',
  ),
  (
    'r9_summary_caption.dart',
    '<details>\n<summary>  X  </summary>\n\nUse `<summary>X</summary>`\n\n</details>\n',
  ),
  (
    'r9_summary_caption.dart',
    '<DETAILS>\n<SUMMARY>X</SUMMARY>\n\nUse `<summary>X</summary>`\n\n</DETAILS>\n',
  ),
  (
    'r9_summary_caption.dart',
    '<details>\r\n<summary>X</summary>\r\n\r\nUse `<summary>X</summary>`\r\n\r\n</details>\r\n',
  ),
  (
    'r9_summary_caption.dart',
    '<details>\n<summary>**X** y</summary>\n\nUse `<summary>**X** y</summary>`\n\n</details>\n',
  ),
  (
    'r9_summary_caption.dart',
    '<details>\n<summary>A</summary>\n\n- <details>\n  <summary>A</summary>\n\n  x\n\n  </details>\n\n</details>\n',
  ),
  (
    'r9_summary_caption.dart',
    '<details>\n<summary>C</summary>\n\n<figure>\n<figcaption>C</figcaption>\n</figure>\n\n</details>\n',
  ),
  (
    'r9_summary_caption.dart',
    '<details>\n<summary>C</summary>\n\n<figure>\n\nbody\n\n<figcaption>C</figcaption>\n</figure>\n\n</details>\n',
  ),
  (
    'r9_summary_caption.dart',
    '<figure>\n\n<details>\n<summary>C</summary>\n\nx\n\n</details>\n\n<figcaption>C</figcaption>\n</figure>\n',
  ),
  (
    'r9_summary_caption.dart',
    '<figure>\n\nSee `<figcaption>Cap</figcaption>`\n\n<figcaption>Cap</figcaption>\n</figure>\n',
  ),
  (
    'r9_summary_caption.dart',
    '<figure>\n<figcaption>Cap</figcaption>\n\nbody\n\n<figcaption>Cap</figcaption>\n</figure>\n',
  ),
  (
    'r9_summary_caption.dart',
    '<figure>\n<img src="x">\n<figcaption>Cap</figcaption>\n</figure>\n',
  ),
  (
    'r9_summary_caption.dart',
    '<figure>\n<figcaption>Cap</figcaption>\n<img src="x">\n<figcaption>Cap</figcaption>\n</figure>\n',
  ),
  (
    'r9_summary_caption.dart',
    '<figure><figcaption>Cap</figcaption>\n\nSee `<figcaption>Cap</figcaption>`\n\n</figure>\n',
  ),
  (
    'r9_summary_caption.dart',
    '<figure>\n<figcaption>\nCap\n</figcaption>\n\nSee `<figcaption>Cap</figcaption>`\n\n</figure>\n',
  ),
  (
    'r9_summary_caption.dart',
    '<figure>\n\nbody\n\n<figcaption>Cap</figcaption></figure>\n',
  ),
  (
    'r9_summary_caption.dart',
    '<figure>\n\nSee `<figcaption>Cap</figcaption>`\n\n<figcaption>Cap</figcaption></figure>\n',
  ),
  (
    'r9_summary_caption.dart',
    '> <figure>\n> <figcaption>Cap</figcaption>\n>\n> See `<figcaption>Cap</figcaption>`\n>\n> </figure>\n',
  ),
  (
    'r9_summary_caption.dart',
    '- <figure>\n\n  See `<figcaption>Cap</figcaption>`\n\n  <figcaption>Cap</figcaption>\n  </figure>\n',
  ),
  (
    'r9_summary_caption.dart',
    '1.  <figure>\n\n    See `<figcaption>Cap</figcaption>`\n\n    <figcaption>Cap</figcaption>\n    </figure>\n',
  ),
  (
    'r9_summary_caption.dart',
    '<figure class="a">\n<figcaption class="b">Cap</figcaption>\n\nSee `<figcaption>Cap</figcaption>`\n\n</figure>\n',
  ),
  (
    'r9_summary_caption.dart',
    '<figure>\r\n\r\nSee `<figcaption>Cap</figcaption>`\r\n\r\n<figcaption>Cap</figcaption>\r\n</figure>\r\n',
  ),
  (
    'r9_summary_caption.dart',
    '---\nt: 1\n---\n<figure>\n\nSee `<figcaption>Cap</figcaption>`\n\n<figcaption>Cap</figcaption>\n</figure>\n',
  ),
  (
    'r9_summary_caption.dart',
    '[^n]: <details>\n    <summary>X</summary>\n\n    Use `<summary>X</summary>`\n\n    </details>\n\nCite[^n]\n',
  ),
  (
    'r9_summary_caption.dart',
    '<div align="center">\n\n<details>\n<summary>X</summary>\n\nUse `<summary>X</summary>`\n\n</details>\n\n</div>\n',
  ),
  (
    'r9_survivors.dart',
    '<figure>\n\nbody\n\n<figcaption>\nCap *x*\n</figcaption>\n</figure>\n',
  ),
  (
    'r9_survivors.dart',
    '<figure>\n\nbody text\nmore\n\n<figcaption>Cap</figcaption>\n</figure>\n',
  ),
  (
    'r9_survivors.dart',
    '<details>\n\n<summary>\nS *x*\n</summary>\n\nbody\n\n</details>\n',
  ),
  (
    'r9_survivors.dart',
    '<figure>\n<img src="x">\n<figcaption>\nCap\n</figcaption>\n</figure>\n',
  ),
  (
    'r9_survivors.dart',
    '1.  a\n\n    > [^a]: deep yy\n\n    [^a]: flat zz\n\nCite[^a]\n',
  ),
  (
    'r9_survivors.dart',
    '1.  a\n\n    [^a]: flat zz\n\n    > [^a]: deep yy\n\nCite[^a]\n',
  ),
  ('r9_survivors.dart', '- > [^a]: deep yy\n- [^a]: flat zz\n\nCite[^a]\n'),
  ('r9_survivors.dart', '[^c]: > [!NOTE]\n    > [^c]: xx yy\n\nCite[^c]\n'),
  (
    'r9_survivors.dart',
    '1.  a\n\n    [^b]: one\n\n        [^b]: two yy\n\nCite[^b]\n',
  ),
  ('r9_survivors.dart', 'Term\n: [^a]: d1 yy\n: [^a]: d2 zz\n\nCite[^a]\n'),
  ('r9_survivors.dart', 'x\n\n> [!NOTE]\n> one\n>\n> two\n'),
  ('r11_cost.dart', 'Ref[^o].\n\n[^o]: Outer note.\n[^n0] lazy.\n\n'),
  ('r11_gap_holders.dart', 'Para\n[^a]: xx yy\n    zz\n\nCite[^a]\n'),
  (
    'r11_gap_holders.dart',
    'Para\nlazy\n[^a]: xx yy\n\n    [^b]: in zz\n\nCite[^a][^b]\n',
  ),
  (
    'r11_gap_holders.dart',
    '- a\nlazy\n[^a]: xx yy\n\n    [^b]: in zz\n\nCite[^a][^b]\n',
  ),
  (
    'r11_gap_holders.dart',
    '> a\nlazy\n[^a]: xx yy\n\n    [^b]: in zz\n\nCite[^a][^b]\n',
  ),
  ('r11_gap_holders.dart', '> a\n> b\n[^a]: xx yy\n\nCite[^a]\n'),
  ('r11_gap_holders.dart', '- a\n\n  b\n[^a]: xx yy\n\nCite[^a]\n'),
  ('r11_gap_holders.dart', 'Head\n---\n[^a]: xx yy\n\nCite[^a]\n'),
  ('r11_gap_holders.dart', 'Head\n===\n[^a]: xx yy\n\nCite[^a]\n'),
  ('r11_gap_holders.dart', '[^a]: xx yy\n---\n\nCite[^a]\n'),
  ('r11_gap_holders.dart', '[^a]: xx yy\n===\n\nCite[^a]\n'),
  ('r11_gap_holders.dart', '[^a]: xx yy\n    ---\n\nCite[^a]\n'),
  ('r11_gap_holders.dart', '<pre>\nx\n</pre>\n[^a]: xx yy\n\nCite[^a]\n'),
  ('r11_gap_holders.dart', '<script>\nx\n</script>\n[^a]: xx yy\n\nCite[^a]\n'),
  ('r11_gap_holders.dart', '<!-- c -->\n[^a]: xx yy\n\nCite[^a]\n'),
  ('r11_gap_holders.dart', '<!--\nc\n-->\n[^a]: xx yy\n\nCite[^a]\n'),
  ('r11_gap_holders.dart', '<?x ?>\n[^a]: xx yy\n\nCite[^a]\n'),
  ('r11_gap_holders.dart', '<!X>\n[^a]: xx yy\n\nCite[^a]\n'),
  ('r11_gap_holders.dart', '<![CDATA[x]]>\n[^a]: xx yy\n\nCite[^a]\n'),
  ('r11_gap_holders.dart', '<div>\nx\n\n[^a]: xx yy\n\nCite[^a]\n'),
  ('r11_gap_holders.dart', '<span>\nx\n\n[^a]: xx yy\n\nCite[^a]\n'),
  ('r11_gap_holders.dart', '<!-- c --> tail\n[^a]: xx yy\n\nCite[^a]\n'),
  ('r11_gap_holders.dart', '| a |\n|---|\n| b |\n\n[^a]: xx yy\n\nCite[^a]\n'),
  ('r11_gap_holders.dart', '| a |\n|---|\n[^a]: xx yy\n\nCite[^a]\n'),
  (
    'r11_gap_holders.dart',
    '[r]: /u\n*[ABR]: Abbr\n[^a]: xx ABR [r] yy\n\n    [^b]: in [r] ABR zz\n\nCite[^a][^b]\n',
  ),
  (
    'r11_gap_holders.dart',
    '[^a]: xx yy\n[r]: /u\n*[ABR]: Abbr\n[^b]: ABR [r] zz\n\nCite[^a][^b]\n',
  ),
  (
    'r11_gap_holders.dart',
    '[r]: /u\n"title\n[^a]: x"\n[^b]: real yy\n\nCite[^b] [r]\n',
  ),
  ('r11_gap_holders.dart', '[r]:\n/u\n[^a]: xx yy\n\nCite[^a] [r]\n'),
  ('r11_gap_holders.dart', 'Cite[^a]\n\n[^a]: xx yy'),
  ('r11_gap_holders.dart', 'Cite[^a]\n\n[^a]: xx\n    yy zz'),
  ('r11_gap_holders.dart', '[^a]: xx yy'),
  (
    'r11_gap_holders.dart',
    'Cite[^a]\r\n\r\n[^a]: xx\r\n\r\n    [^b]: yy zz\r\n\r\nCite[^b]',
  ),
  (
    'r11_gap_holders.dart',
    '---\nt: 1\n---\n[^a]: xx yy\n\n    [^b]: in zz\n\nCite[^a][^b]\n',
  ),
  (
    'r11_gap_holders.dart',
    'Term\n: d\n\n[^a]: xx yy\n\nTerm2\n: d2\n\nCite[^a]\n',
  ),
  (
    'r11_gap_holders.dart',
    'Term\n: d\n\n[^a]: xx yy\n\n    [^b]: in zz\n\nTerm2\n: d2\n\nCite[^a][^b]\n',
  ),
  (
    'r11_gap_holders.dart',
    '> [!NOTE]\n> a\n\n[^a]: xx yy\n\n> [!TIP]\n> b\n\nCite[^a]\n',
  ),
  ('r11_gap_holders.dart', '```\ncode\n```\n[^a]: xx yy\n\nCite[^a]\n'),
  ('r11_gap_holders.dart', '    code\n[^a]: xx yy\n\nCite[^a]\n'),
  ('r11_gap_holders.dart', '\$\$\nx\n\$\$\n[^a]: xx yy\n\nCite[^a]\n'),
  (
    'r11_gap_holders.dart',
    '<details>\n<summary>S</summary>\n\nb\n\n</details>\n[^a]: xx yy\n\nCite[^a]\n',
  ),
  (
    'r11_gap_holders.dart',
    '<figure>\n\nb\n\n</figure>\n[^a]: xx yy\n\nCite[^a]\n',
  ),
  (
    'r11_gap_holders.dart',
    '<figure>\n\nb\n\n</figure>[^a]: xx yy\n\nCite[^a]\n',
  ),
  ('r11_gap_holders.dart', '***\n[^a]: xx yy\n***\n\nCite[^a]\n'),
  (
    'r11_gap_holders.dart',
    '[^a]: one\n\n[^b]: two yy\n\n    [^c]: three zz\n\n[^d]: four ww\n\nCite[^a][^b][^c][^d]\n',
  ),
  ('r11_gap_holders.dart', '- a\n\n[^a]: xx yy\n\n- b\n\nCite[^a]\n'),
  ('r11_gap_holders.dart', '1. a\n\n[^a]: xx yy\n\n2. b\n\nCite[^a]\n'),
  ('r11_incr_truth.dart', '- a\nlazy\n'),
  ('r11_incr_truth.dart', '> quote\nlazy\n'),
  ('r11_incr_truth.dart', '*[ABBR]: Ab\n'),
  ('r11_incr_truth.dart', '[^a]: alpha beta\n'),
  ('r11_incr_truth.dart', '[^b]: gamma delta\n    more words\n'),
  ('r11_incr_truth.dart', '[^c]: outer words\n\n    [^d]: inner words\n'),
  ('r11_incr_truth.dart', 'Cite[^a][^b][^c][^d]\n'),
  ('r11_incr_truth.dart', '1.  wide\n\n    [^e]: wide words\n'),
  ('r11_incr_truth.dart', 'Cite[^e]\n'),
  ('r11_incr_truth.dart', '[^a]: new words\n'),
  ('r11_seed_dump.dart', 'Cite[^a][^b][^c][^d][^e]\n\n'),
  ('r11_seed_dump.dart', 'para words\n\n'),
  ('r11_seed_dump.dart', '[^a]: alpha words\n\n'),
  (
    'r11_seed_dump.dart',
    '[^b]: > [!NOTE]\n    > beta words\n    >\n    > more beta\n\n',
  ),
  ('r11_seed_dump.dart', '[^c]: Term\n    : gamma words\n\n'),
  ('r11_seed_dump.dart', '[^d]: outer words\n\n    [^e]: inner words\n\n'),
  (
    'r11_seed_dump.dart',
    '1.  wide\n\n    [^f]: wide words\n\n    [^g]: same words\n\nCite[^f][^g]\n\n',
  ),
  ('r11_seed_dump.dart', '[^h]: same words\n\nCite[^h]\n\n'),
  ('r11_seed_dump.dart', '- a\nlazy\n[^i]: after lazy *x*\n\nCite[^i]\n\n'),
  (
    'r13_child_holder.dart',
    '- a [r] *x*\n- b [^n] *y*\n\n[r]: /u\n[^n]: note\n',
  ),
  (
    'r13_child_holder.dart',
    '> a [r] *x*\n>\n> b [^n] *y*\n\nCite\n\n[r]: /u\n[^n]: note\n',
  ),
  ('r13_child_holder.dart', '- [r]: /u\n- see [r] *x*\n'),
  ('r13_child_holder.dart', '- [r]: /first\n- see [r] *x*\n\n[r]: /second\n'),
  ('r13_child_holder.dart', '- a\n\n- b *x*\n- c *y*\n'),
  ('r13_child_holder.dart', '- a\n- b *x*\n\n  para *y*\n- c *z*\n'),
  ('r13_child_holder.dart', '3. a\n4. b *x*\n'),
  ('r13_child_holder.dart', '1) a\n2) b *x*\n'),
  ('r13_child_holder.dart', '- a\n* b *x*\n+ c *y*\n'),
  ('r13_child_holder.dart', '10. a\n11. b *x*\n'),
  ('r13_child_holder.dart', '> [!NOTE]\n> first *x*\n>\n> second *y*\n'),
  ('r13_child_holder.dart', '> [!TIP] Custom *t*\n> a *x*\n>\n> b *y*\n'),
  ('r13_child_holder.dart', '> intro\n>\n> [!NOTE]\n> x *y*\n'),
  ('r13_child_holder.dart', '> intro\n>\n> [!NOTE]\n> - item *y*\n'),
  ('r13_child_holder.dart', '- a\nlazy *x*\n- b *y*\n'),
  ('r13_child_holder.dart', '> a\nlazy *x*\n>\n> b *y*\n'),
  ('r13_child_holder.dart', '- Foo *x*\n  ---\n- b *y*\n'),
  ('r13_child_holder.dart', '> a\n>\n> Foo *x*\n> ---\n'),
  ('r13_child_holder.dart', '- ```\n  code *x*\n- b *y*\n'),
  ('r13_child_holder.dart', '> a\n>\n> ```\n> code *x*\n'),
  ('r13_child_holder.dart', '> ```\n> code\n> ```\n>\n> after *x*\n'),
  (
    'r13_child_holder.dart',
    '> aaaa *x*\n> bbbb\n> cccc *y*\n>\n> second *z*\n',
  ),
  ('r13_child_holder.dart', '- <div>\n  x\n  </div>\n- b *x*\n'),
  ('r13_child_holder.dart', '- <span>\n  *x*\n- b *y*\n'),
  ('r13_child_holder.dart', '- | a |\n  |---|\n  | *b* |\n- c *x*\n'),
  ('r13_child_holder.dart', '- a\n  - b *x*\n    - c *y*\n- d *z*\n'),
  ('r13_child_holder.dart', '1. a\n   1. b *x*\n2. c *y*\n'),
  ('r13_child_holder.dart', '- a\n\n      code *x*\n- b *y*\n'),
  ('r13_child_holder.dart', '-\ta *x*\n-\tb *y*\n'),
  ('r13_child_holder.dart', '>\ta *x*\n>\n>\tb *y*\n'),
  ('r13_child_holder.dart', '- a *x*\r\n- b *y*\r\n'),
  ('r13_child_holder.dart', '> a *x*\r\n>\r\n> b *y*\r\n'),
  ('r13_child_holder.dart', '---\nt: 1\n---\n- a *x*\n- b *y*\n'),
  ('r13_child_holder.dart', '-\n  foo *x*\n- b *y*\n'),
  ('r13_child_holder.dart', '> > a *x*\n>\n> b *y*\n'),
  ('r13_child_holder.dart', '- > q *x*\n- b *y*\n'),
  ('r13_child_holder.dart', '> - a *x*\n> - b *y*\n>\n> c *z*\n'),
  ('r13_child_holder.dart', '- a &amp; *x*\n- b \\* *y*\n'),
  ('r13_child_holder.dart', '- [ ] task *x*\n- [x] done *y*\n'),
  ('r13_child_holder.dart', '- Term\n  : def *x*\n- b *y*\n'),
  ('r13_child_holder.dart', '- a[^n]\n\n  [^n]: in item *x*\n- b *y*\n'),
  ('r13_child_holder.dart', '> [!NOTE]\n> a\n> b *x*\n'),
  ('r13_child_holder.dart', '> [!NOTE]\n> - a *x*\n> - b *y*\n'),
  (
    'r13_child_holder.dart',
    '> [!WARNING]\n> one *x*\n>\n> ```\n> code\n> ```\n>\n> three *y*\n',
  ),
  ('r13_child_holder.dart', '- a\n  > b *x*\n  lazy *y*\n- c\n'),
  ('r13_child_holder.dart', '1. one\n1. two *x*\n1. three *y*\n'),
  ('r13_child_holder.dart', '0. zero *x*\n1. one *y*\n'),
  ('r13_child_holder.dart', '- a\n-\n- c *x*\n'),
  ('r13_child_holder.dart', '- # Head *x*\n- b\n'),
  ('r13_child_holder.dart', '> # Head *x*\n> para *y*\n'),
  ('r13_child_holder.dart', '* * *\n- a *x*\n'),
  ('r13_child_holder.dart', '- a *x*  \n  b *y*\n- c\n'),
  ('r13_child_holder.dart', '- ABBR *x*\n- b ABBR\n\n*[ABBR]: Abbreviation\n'),
  ('r13_child_holder.dart', '> \$\$\n> x\n> \$\$\n>\n> b *x*\n'),
  ('r13_cost.dart', '> [!NOTE]\n'),
  ('r13_cost.dart', '- outer\n'),
  ('r13_cost.dart', '- first\n- outer\n'),
  ('r13_cost.dart', '<details>\n<summary>S</summary>\n\n'),
  ('r13_cost.dart', '</details>\n'),
  ('r13_cost.dart', 'Term\n'),
  ('r13_cost.dart', 'Cite[^f]\n\n[^f]: note\n\n'),
  ('r13_guard_lazy.dart', '> | h1\n | h2 |\n> |---|\n> | x *y* |\n'),
  ('r13_guard_lazy.dart', '> a\n| b | c |\n> |---|---|\n> | d *x* | e |\n'),
  (
    'r13_guard_lazy.dart',
    '> [!NOTE]\n> a\n| b | c |\n> |---|---|\n> | d *x* | e |\n',
  ),
  ('r13_guard_lazy.dart', '- a\n| b | c |\n  |---|---|\n  | d *x* | e |\n'),
  ('r13_guard_min.dart', '> | a | b |\n> |---|---|\n> | c *x* | d |\n'),
  (
    'r13_guard_min.dart',
    '> [!NOTE]\n> | a | b |\n> |---|---|\n> | c *x* | d |\n',
  ),
  (
    'r13_guard_min.dart',
    '> para\n>\n> | a | b |\n> |---|---|\n> | c *x* | d |\n',
  ),
  ('r13_guard_min.dart', '- | a | b |\n  |---|---|\n  | c *x* | d |\n'),
  ('r13_guard_min2.dart', '> | h\\|2 | b |\n> |---|---|\n> | c *x* | d |\n'),
  ('r13_guard_min2.dart', '> | a | `a|b` |\n> |---|---|\n> | c *x* | d |\n'),
  (
    'r13_guard_min2.dart',
    '> para\n>\n> | h\\|2 | `a|b` |\n> |:--|--:|\n> | x *y* | c\\|d |\n',
  ),
  ('r13_guard_min2.dart', '>| h\\|2 | b |\n>|---|---|\n>| c *x* | d |\n'),
  ('r13_guard_min2.dart', '- | h\\|2 | b |\n  |---|---|\n  | c *x* | d |\n'),
  (
    'zz_adv_fuzz_test.dart',
    '# Title\n\n\$\$\nx + y\n\$\$\n\n## Trailing\n\nBody ![i](https://example.com/a.png)[^1].\n\n[^1]: Note.\n',
  ),
  ('zz_adv_fuzz_test.dart', '# Title\n\nIntro paragraph.\n\n- Suffix item\n'),
  ('zz_adv_fuzz_test.dart', '# Title\n\nParagraph.\n\n    indented code\n'),
  (
    'zz_adv_fuzz_test.dart',
    '# Title\n\nMiddle.\n\n<details>\n<summary>Second</summary>\n\nBody 2\n</details>\n',
  ),
  (
    'zz_adv_fuzz_test.dart',
    '# Title\n\n\$\$\nx + y\n\$\$\n\n## Trailing\n\nBody ![i](https://example.com/a.png).\n',
  ),
  (
    'zz_adv_fuzz_test.dart',
    'Lead.\n\n![line1\nline2[^a]](https://example.com/i.png)\n\n[^a]: A.\n[^b]: B.\n',
  ),
  (
    'zz_adv_fuzz_test.dart',
    '# Doc\n\nLead.\n\nTail[^a].\n\n[^a]: Alpha.\n[^b]: Beta.\n[^u]:\n    ## Note [^a]\n',
  ),
  (
    'zz_adv_fuzz_test.dart',
    '# Doc\n\nLead.\n\n[^a]: Alpha.\n[^u1]: Cites [^u2].\n[^u2]: Target.\n',
  ),
  ('zz_adv_fuzz_test.dart', 'Paragraph 1.\n\nParagraph 2.\n'),
  ('zz_adv_fuzz_test.dart', '---\u{A0}\n\nParagraph 1.\n\nParagraph 2.\n'),
  (
    'zz_adv_fuzz_test.dart',
    '<!-- header -->\n\n# Section\n\nMiddle text.\n\nTail paragraph.\n',
  ),
  (
    'zz_adv_fuzz_test.dart',
    '# [Intro][foo]\n\n# Intro\n\n[foo]: https://example.com\n',
  ),
  (
    'zz_adv_fuzz_test.dart',
    '[x]: https://example.com/01234567890123456789012345\n\nA [x]\n\nB [x]\n',
  ),
  (
    'zz_adv_fuzz_test.dart',
    '<figure>\n\n# Intro[^a]\n\n<figcaption>Cap[^b]</figcaption>\n\n</figure>\n\n# Intro1\n\n[^a]: Alpha.\n',
  ),
  (
    'zz_adv_fuzz_test.dart',
    '<details>\n<summary>Sum[^b]</summary>\n\nBody[^a]\n</details>\n\n# Tail\n\n[^a]: Alpha.\n[^b]: Beta.\n',
  ),
  ('zz_adv_fuzz_test.dart', '\n\$\$'),
  ('zz_adv_fuzz_test.dart', '\n```'),
  ('zz_adv_fuzz_test.dart', '\n~~~'),
  ('zz_adv_fuzz_test.dart', '</details>'),
  ('zz_adv_fuzz_test.dart', '</figure>'),
  ('zz_adv_fuzz_test.dart', '---'),
  ('zz_adv_fuzz_test.dart', '[^1]'),
  ('zz_adv_fuzz_test.dart', '[^1]:'),
  ('zz_adv_fuzz_test.dart', '[^2]'),
  ('zz_adv_fuzz_test.dart', '<figcaption>'),
  ('zz_adv_fuzz_test.dart', '<summary>'),
  ('zz_adv_fuzz_test.dart', '[ref]:'),
  ('zz_adv_fuzz_test.dart', '[foo]:'),
  ('zz_adv_fuzz_test.dart', '[x]:'),
  ('zz_adv_fuzz_test.dart', '*[HTML]:'),
  ('zz_adv_fuzz_test.dart', '\n\n\$\$\na + b\n'),
  ('zz_adv_fuzz_test.dart', '\n```dart\nx\n'),
  ('zz_adv_fuzz_test.dart', '\n: Definition item'),
  ('zz_adv_fuzz_test.dart', '\n==='),
  ('zz_adv_fuzz_test.dart', '\n- First item'),
  ('zz_adv_fuzz_test.dart', '\n---\n'),
  ('zz_adv_fuzz_test.dart', '\r\n> quoted\r\n'),
  ('zz_adv_fuzz_test.dart', ' [^1]'),
  ('zz_adv_fuzz_test.dart', '\n\n[^1]: Footnote note.\n'),
  ('zz_adv_fuzz_test.dart', '\n\n[ref]: https://example.com/ref "Ref"\n'),
  ('zz_adv_fuzz_test.dart', '\n\n*[HTML]: HyperText Markup Language\n'),
  (
    'zz_adv_fuzz_test.dart',
    '\n\n<figure>\n\nFigure body[^1]\n\n<figcaption>Caption[^2]</figcaption>\n\n</figure>\n',
  ),
  ('zz_adv_fuzz_test.dart', '\n\n[^2]: Second note.\n'),
  (
    'zz_adv_fuzz_test.dart',
    '<details>\n<summary>First</summary>\n\n<div>Body 1</div>\n</details>',
  ),
  ('zz_adv_fuzz_test.dart', '\$\$\nx + y'),
  ('zz_adv_fuzz_test.dart', '```dart\nvoid f() {'),
  ('zz_adv_fuzz_test.dart', '---\u{A0}\ntitle: X\n---'),
  ('zz_adv_fuzz_test.dart', '+++\ntitle = "X"\n+++'),
  ('zz_adv_fuzz_test.dart', ': definition body'),
  ('zz_adv_fuzz_test.dart', 'Term\n: Def'),
  ('zz_adv_fuzz_test.dart', '<div align="center">'),
  ('zz_adv_fuzz_test.dart', '<figure>\n<figcaption>Cap</figcaption>'),
  ('zz_adv_fuzz_test.dart', '- List item'),
  ('zz_adv_fuzz_test.dart', '<!-- unclosed comment'),
  (
    'zz_adv_fuzz_test.dart',
    '# Heading\r\n\r\nParagraph ![img](https://example.com/r.png)',
  ),
  ('zz_adv_fuzz_test.dart', 'Paragraph citing [^1] and [ref] with HTML.'),
  ('zz_adv_fuzz_test.dart', '[^1]: Footnote replacement.'),
  ('zz_adv_fuzz_test.dart', '[ref]: https://example.com/updated'),
  ('zz_adv_fuzz_test.dart', '*[HTML]: HyperText Spec'),
  ('zz_adv_fuzz_test.dart', '# [Intro][foo]'),
  ('zz_adv_fuzz_test.dart', '# Intro'),
  ('zz_adv_fuzz_test.dart', 'C [x]'),
  (
    'zz_adv_fuzz_test.dart',
    '<figure>\n\n# Fig[^1]\n\n<figcaption>Cap[^2] [x]</figcaption>\n\n</figure>',
  ),
  (
    'zz_adv_fuzz_test.dart',
    '<details>\n<summary>Sum[^2] [ref]</summary>\n\nBody[^1] [x]\n</details>',
  ),
  ('zz_adv_fuzz_test.dart', '[^2]: Second replacement.'),
  ('zz_adv_fuzz_test.dart', '# Seed\n\nBody.\n'),
  (
    'zz_adv_fuzz_test.dart',
    '[x]: https://example.com/01234567890123456789012345\n\n# Head [x]\n\nPara one [x].\n\n<figure>\n\nFig body [x]\n\n<figcaption>Cap [x]</figcaption>\n\n</figure>\n\nPara two.\n\n<details>\n<summary>Sum [x]</summary>\n\nDetail body [x]\n</details>\n\nTail [x].\n',
  ),
  (
    'zz_adv_fuzz_test.dart',
    '[x]: https://example.com/01234567890123456789012345\n\n<figure>\n\nBody [x] [^1]\n\n<figcaption>Cap [x] [^2]</figcaption>\n\n</figure>\n\n<details>\n<summary>Sum [x] [^2]</summary>\n\nInner [x]\n</details>\n\nTail [x]\n\n[^1]: One [x].\n[^2]: Two.\n',
  ),
  (
    'zz_adv_fuzz_test.dart',
    '# Title *a*\n\nSome *em* and **strong** with `code` here.\n\n- item _one_\n- item **two**\n\n> quote `q` *z*\n\nLast ~~del~~ para.\n',
  ),
  (
    'zz_adv_fuzz_test.dart',
    '# A\n\nB\n\n- c\n- d\n- e\n\n> f\n\nG\n\nH\n\n---\n\nI\n',
  ),
  (
    'zz_adv_fuzz_test.dart',
    '[x]: https://example.com/01234567890123456789012345\n\nOne [x].\n\nTwo [x].\n\n- Three [x]\n\nFour.\n',
  ),
  ('zz_adv_fuzz_test.dart', 'More [x] and [x].'),
  ('zz_adv_fuzz_test.dart', '*a* **b** `c` _d_ [x]'),
  ('zz_adv_fuzz_test.dart', '- one\n- two\n- three'),
  ('zz_adv_fuzz_test.dart', '# Heading [x]'),
  (
    'zz_adv_fuzz_test.dart',
    '<figure>\n\nFig [x] [^1]\n\n<figcaption>Cap [x] [^2]</figcaption>\n\n</figure>',
  ),
  (
    'zz_adv_fuzz_test.dart',
    '<details>\n<summary>Sum [x] [^2]</summary>\n\nBody [x] [^1]\n</details>',
  ),
  ('zz_adv_fuzz_test.dart', '[^1]: Note [x].'),
  ('zz_adv_fuzz_test.dart', '> quote [x] *q*'),
  ('zz_adv_fuzz_test.dart', '# Alpha\n\nBody A.\n'),
  ('zz_adv_fuzz_test.dart', 'Body A.\n'),
  ('zz_adv_fuzz_test.dart', '![img](https://example.com/x.png)\n'),
  ('zz_adv_fuzz_test.dart', 'Plain.\n'),
  (
    'zz_adv_fuzz_test.dart',
    '# Intro\n\n> Nested quote paragraph\n\n- List paragraph\n  ```dart\n  x\n  ```\n\nTerm\n: Definition paragraph\n',
  ),
  ('zz_adv_fuzz_test.dart', '# Heading [x] *e*'),
  (
    'zz_adv_fuzz_test.dart',
    'Para with [x] and *em* **st** `c` ~~d~~ and HTML here.',
  ),
  ('zz_adv_fuzz_test.dart', '- a\n- b [x]\n- c'),
  ('zz_adv_fuzz_test.dart', '1. one\n2. two\n\n   para in item'),
  ('zz_adv_fuzz_test.dart', '> quote [x]\n> more'),
  ('zz_adv_fuzz_test.dart', '| a | b |\n|---|---|\n| 1 [x] | 2 |\n| 3 | 4 |'),
  ('zz_adv_fuzz_test.dart', 'Term\n: Def [x]\n\n        indented code in def'),
  ('zz_adv_fuzz_test.dart', 'Term2\n: one\n: two'),
  (
    'zz_adv_fuzz_test.dart',
    '<figure>\n\nFig body [x]\n\n<figcaption>Cap [x]</figcaption>\n\n</figure>',
  ),
  (
    'zz_adv_fuzz_test.dart',
    '<details>\n<summary>Sum [x]</summary>\n\nBody [x]\n</details>',
  ),
  ('zz_adv_fuzz_test.dart', '<div align="center">\n\nCentered [x]\n\n</div>'),
  ('zz_adv_fuzz_test.dart', '```\ncode\n```'),
  ('zz_adv_fuzz_test.dart', '\$\$\nx^2\n\$\$'),
  ('zz_adv_fuzz_test.dart', '> [!NOTE]\n> alert [x]'),
  ('zz_adv_fuzz_test.dart', 'Setext\n==='),
  ('zz_adv_fuzz_test.dart', '![img](https://example.com/a.png) [x]'),
  ('zz_adv_fuzz_test.dart', '<div>\nhtml\n</div>'),
  ('zz_adv_fuzz_test.dart', '[y]: https://y.example'),
  ('zz_adv_fuzz_test.dart', '*[HTML]: HyperText Markup Language'),
  ('zz_adv_fuzz_test.dart', '[^1]: note [x]'),
  ('zz_adv_fuzz_test.dart', 'cite[^1]'),
  ('zz_adv_fuzz_test.dart', '- [ ] task\n- [x] done'),
  ('zz_adv_fuzz_test.dart', 'Lazy\ncontinuation line'),
  (
    'zz_adv_fuzz_test.dart',
    'Term3\n: Def\n\n    # sub heading [x]\n\n    - sub list [x]\n\n: second def [x]',
  ),
  (
    'zz_adv_fuzz_test.dart',
    'T\n: d *e*\n    lazy [x]\n\n    Sub 1\n\n    Sub 2 [x]',
  ),
  ('zz_adv_fuzz_test.dart', 'Q\n: a\n\n    ```\n    c\n    ```'),
  (
    'zz_adv_fuzz_test.dart',
    '[x]: https://example.com/01234567890123456789012345',
  ),
  ('zz_adv_fuzz_test.dart', '---\ntitle: t\n---\n\n'),
  ('zz_adv_fuzz_test.dart', '[x]'),
  ('zz_adv_fuzz_test.dart', 'a *[]`\n:|>-#x^'),
  ('zz_adv_fuzz_test.dart', ' [x]'),
  ('zz_adv_fuzz_test.dart', ' *a*'),
  ('zz_adv_fuzz_test.dart', ' `c`'),
  ('zz_adv_fuzz_test.dart', ' **b** [x] [x]'),
  ('zz_adv_fuzz_test.dart', 'Text\n\n[^a]: A cites [^b]\n\n[^b]: B body\n'),
  (
    'zz_adv_fuzz_test.dart',
    'Text\n\n[^a]: A cites [^b]\n\n[^b]: B cites [^c]\n\n[^c]: C body\n',
  ),
  (
    'zz_adv_fuzz_test.dart',
    'Text[^z]\n\n[^z]: Z\n\n[^a]: A cites [^b]\n\n[^b]: B cites [^c]\n\n[^c]: C\n',
  ),
  (
    'zz_adv_fuzz_test.dart',
    'Text[^z]\n\n[^z]: Z cites [^b]\n\n[^a]: A cites [^b]\n\n[^b]: B cites [^c]\n\n[^c]: C\n',
  ),
  (
    'zz_adv_fuzz_test.dart',
    'Para one.\n\n[^a]: A cites [^c] and [^b]\n\n[^b]: B\n\n[^c]: C cites [^a]\n\nTail.\n',
  ),
  (
    'zz_adv_fuzz_test.dart',
    '# H[^a]\n\n[^a]: A cites [^b]\n\n[^b]: B cites [^c]\n\n[^c]: C\n\n# H\n',
  ),
  ('zz_adv_fuzz_test.dart', '[^b]: B body\n'),
  ('zz_adv_fuzz_test.dart', '[^c]: C body\n'),
  ('zz_adv_fuzz_test.dart', '[^c]: C\n'),
  ('zz_adv_fuzz_test.dart', '[^c]: C'),
  ('zz_adv_fuzz_test.dart', '[^d]: C'),
  ('zz_adv_fuzz_test.dart', '[^b]:'),
  ('zz_adv_fuzz_test.dart', '[^q]:'),
  ('zz_adv_fuzz_test.dart', '[^b]: B\n'),
  ('zz_adv_fuzz_test.dart', '[^a]:'),
  ('zz_adv_fuzz_test.dart', '[^x]:'),
  ('zz_adv_fuzz_test.dart', 'Para one[^c].'),
  ('zz_adv_fuzz_test.dart', 'Tail[^b].'),
  ('zz_adv_fuzz_test.dart', '# H\n'),
  ('zz_adv_fuzz_test.dart', '# H[^c]\n'),
  ('zz_bound_carry_test.dart', 'P0\n'),
  ('zz_bound_carry_test.dart', 'P0\r\n'),
  (
    'zz_dl_probe_test.dart',
    'A\n\nTerm\n: Def\n\n    Sub 1\n\n    Sub 2\n\nAfter [x]\n\n[x]: https://e.com\n',
  ),
  ('zz_dl_probe_test.dart', 'A\n\nTerm\n: Def\n\n: Def2\n\nAfter\n'),
  (
    'zz_dl_probe_test.dart',
    'Term\n: Def\n\n    Sub\n\nT2\n: D2\n\n    - s\n    - t\n\nEnd\n',
  ),
  ('zz_fallback_count_test.dart', '# Top\n\nIntro para.\n\n'),
  ('zz_fallback_count_test.dart', '\nTail para.\n'),
  ('zz_fm_repro_test.dart', '---\ntitle: t\n---\n\nPara\n\nMore\n'),
  ('zz_fm_repro_test.dart', 'X\n\n---\ntitle: t\n---\n\nPara\n\nMore\n'),
  ('zz_fm_repro_test.dart', '---\ntitle: t\n---\n\nPara\n'),
  ('zz_fm_repro_test.dart', '\n---\ntitle: t\n---\n\nPara\n'),
  (
    'zz_m10_test.dart',
    '[x]: https://example.com/0123456789012345678901234567890123456789\n[y]: https://e.c\n\n',
  ),
  ('zz_m10_test.dart', 'P3 [x]'),
  ('zz_m10_test.dart', 'P3 [y]'),
  ('zz_m10_test.dart', 'P5 [x]'),
  ('zz_m10_test.dart', 'P5 [y]'),
  ('zz_m10_test.dart', 'P1 [x]'),
  ('zz_m10_test.dart', 'P1 [y]'),
  ('zz_m10_test.dart', 'P8 [x] text'),
  ('zz_m10_test.dart', 'P8 [x] text [x] [x] [x]'),
  ('zz_m10_test.dart', 'P9 [x]'),
  ('zz_m10_test.dart', 'P9 [y]'),
  ('zz_m10_test.dart', 'P10 [x] text'),
  ('zz_m10_test.dart', 'P10 [x][x][x][x][x] text'),
  ('zz_m10b_test.dart', 'P2 [x] text\n\nP3 [y] text'),
  ('zz_m10b_test.dart', 'P2 [x] text [x]\n\nP3 [y] text'),
  ('tl_deflist_linkdef_span_test.dart', '[a]: /u\nTerm\n: d\n'),
  ('tl_deflist_linkdef_span_test.dart', '[a]: /u\nTerm\n   : d\n'),
  ('tl_deflist_linkdef_span_test.dart', '[a]: /u\n Term\n : d\n'),
  ('tl_deflist_linkdef_span_test.dart', '[a]: /u\n\tTerm\n: d\n'),
  ('tl_dup_footnote_span_test.dart', 'Hi[^1]\n\n[^1]: a\n\ntext\n\n[^1]: b\n'),
  ('tl_dup_footnote_span_test.dart', 'Hi[^1]\n\n[^1]: a\n\ntext\n'),
  ('tl_footnote_order_test.dart', 'A\nb\n\n[^1]: x\n\nB[^1]\n'),
  ('tl_footnote_span_test.dart', 'Hi[^1]\n\n[^1]: **bold** text\n'),
  ('tl_footnote_span_test.dart', '**bold**'),
  ('tl_gen.dart', '*em*'),
  ('tl_gen.dart', '**strong**'),
  ('tl_gen.dart', '_u_'),
  ('tl_gen.dart', '`code`'),
  ('tl_gen.dart', '`` a`b ``'),
  ('tl_gen.dart', '[link](http://x.y "t")'),
  ('tl_gen.dart', '[ref]'),
  ('tl_gen.dart', '![alt *x*](i.png)'),
  ('tl_gen.dart', '&amp;'),
  ('tl_gen.dart', '&#x41;'),
  ('tl_gen.dart', '\\*esc'),
  ('tl_gen.dart', '<http://auto.link>'),
  ('tl_gen.dart', '\$x^2\$'),
  ('tl_gen.dart', '~~del~~'),
  ('tl_gen.dart', '==hi=='),
  ('tl_gen.dart', 'H~2~O'),
  ('tl_gen.dart', '2^10^'),
  ('tl_gen.dart', '<kbd>Ctrl</kbd>'),
  ('tl_gen.dart', '<span>raw</span>'),
  ('tl_gen.dart', ':smile:'),
  ('tl_gen.dart', '"quoted" -- dash...'),
  ('tl_gen.dart', 'trailing  \nnext'),
  ('tl_gen.dart', 'back\\\nslash'),
  (
    'tl_gen.dart',
    '<picture><source media="(prefers-color-scheme: dark)" srcset="d.png"><img src="l.png" alt="pic"></picture>',
  ),
  ('tl_gen.dart', '    indented code\n\tmore\n'),
  ('tl_gen.dart', '1.'),
  ('tl_gen.dart', '\$\$\nx = y\n\$\$\n'),
  ('tl_gen.dart', '---\ntitle: x\n---\n'),
  ('tl_gen.dart', '[ref]: http://ref.example\n*[HTML]: Hyper\n\n'),
  ('tl_inline_span_print.dart', 'a *b* c\nd e\n'),
  ('tl_inline_span_print.dart', 'one *two* three\n'),
  ('tl_inline_span_print.dart', '- x *y*\n  z\n'),
  (
    'tl_render_forces_resolution_test.dart',
    '> [!NOTE]\n> body line one\n> body line two\n',
  ),
  (
    'tl_render_forces_resolution_test.dart',
    '> [!WARNING]\n> **Bold** body\n> second\n\n> [!TIP] Title\n> body\n',
  ),
  (
    'tl_render_forces_resolution_test.dart',
    'Term\n: def line one\n  continues\n\n    indented para\n    more\n',
  ),
  (
    'tl_render_forces_resolution_test.dart',
    'Term\n\n: def one\n\n: def two\n  more\n',
  ),
  (
    'tl_render_forces_resolution_test.dart',
    '<details>\n<summary>S</summary>\n\nbody\nmore\n\n</details>\n',
  ),
  (
    'tl_render_forces_resolution_test.dart',
    '<figure>\n\n![a](b.png)\n\n<figcaption>cap\nmore</figcaption>\n</figure>\n',
  ),
  ('a14_shapes.dart', '\nsep\n\n'),
  ('a14_line_probe.dart', 'Intro.\n\n> [!NOTE]\n'),
  ('rvb_probe.dart', '>\n> [!NOTE]\n> body *x*\n'),
  ('rvb_probe.dart', '> [!NOTE]\n> body *x*\n'),
  ('rvb_probe.dart', '- > [!NOTE]\n  > body *x*\n'),
  ('rvb_probe.dart', '<!-->\n\nfoo\n\nfoo\n\nfoo\n'),
  ('rvb_probe.dart', '<!--\n\nfoo\n\nfoo\n\nfoo\n'),
  ('rvb_probe.dart', 'para\n\n\n---\n\n---\n'),
  ('rvb_probe.dart', 'para\n\n- x\n---\n\n---\n'),
  ('rvb_probe.dart', '**\n\n\nfoo\n\nfoo\n'),
  ('rvb_probe.dart', '**\n\n-\nfoo\n\nfoo\n'),
  ('rvb_probe.dart', '~~~\n~~~\n\n<!---\n\nfoo\n\nfoo\n'),
  ('rvb_probe.dart', '~~~\n~~~\n\n<!--\n\nfoo\n\nfoo\n'),
  ('r8_qcorr_fuzz.dart', '    indented\n\tcode\n'),
  ('r8_qcorr_fuzz.dart', '<div>\n*not md*\n</div>\n'),
  ('r8_qcorr_fuzz.dart', '---\nt: 1\nlist: [a]\n---\n'),
  ('r8_qcorr_fuzz.dart', '+++\nt = 1\n+++\n'),
  ('r8_qcorr_fuzz.dart', '\n[r1]: /end "T"\n*[ABR]: Late\n'),
  ('r9_fuzz.dart', '---\nt: 1\n---\n'),
  ('r9_fuzz.dart', 'Cite[^a] [^b] [^c] [^d]\n'),
  (
    'r8_qcorr_fuzz_seeds5000-7499.log',
    '<figure>\n\n\$\$\na \\\\ b\n\$\$\n\n<figcaption>\nword\n</figcaption>\n</figure>\n+  ~~s~~\n   ===\n\n+  [ ] 😀üwww.w.org:+1:\n\n+  Term <kbd>K</kbd>``` x `` y ```[inl](</a b> "t")\n   :   <kbd>K</kbd>\n\n\n`co|de`x^2^tab\there\n===\n\n1.  | h1 | h\\|2 | `a|b` |\n    |:--|--:|:-:|\n    | tab\there ``` x `` y ``` `co|de` | c\\|d | e |\n    | f | <x@y.zz> |\n\n\n[r1]: /u1\n*[ABR]: Abbr\n\n***\n\n\n[r1]: /end "T"\n*[ABR]: Late\n',
  ),
  (
    'r8_qcorr_fuzz_seeds5000-7499.log',
    '***\n\n***\n\$\$\nx\n\$\$\n\$\$\na \\\\ b\n\$\$\n\n> \$\$\n> x\n> \$\$\n\n\$\$b\$\$ word\n[^b] end\\ x^2^\n\n\n[r1]: /end "T"\n*[ABR]: Late\n',
  ),
  (
    'r8_qcorr_fuzz_seeds5000-7499.log',
    '-  &#x41;&copy; *em* <!-- c -->\r\n   ===\r\n-  [ ] <!-- c -->[^b]\r\n\r\n<figure>\r\n\r\n<kbd>K</kbd>ABR\r\n===\r\n\r\n<figcaption>\r\n~~s~~ :+1: <kbd>K</kbd>\r\n</figcaption>\r\n</figure>\r\ntab\there ~~s~~ word\r\n[^b] <kbd>K</kbd>\r\n\r\n> [!TIP]\r\n> [r1]: /u3\r\n> *[ABR]: Abbr\r\n\r\nTerm ~~s~~==m==[^c]\r\nSecond www.w.org\r\n:   two words[^c]https://e.x/p?q=1.\r\n\r\n    [^b]: [^c][^c]\r\n        😀ü tab\there\r\n           www.w.org[txt][r1]~~s~~\r\n\r\n        ``` x `` y ```\r\n\r\n',
  ),
  (
    'r8_qcorr_fuzz_seeds5000-7499.log',
    '---\nt: 1\nlist: [a]\n---\n<figure>\n\n> ### [^b] ![al\\]t](i.png "x") [r1] {#h6}\n\n<figcaption>\na\\_b\n</figcaption>\n</figure>\n:+1:\n<x@y.zz>\n\n<figure>\n\n[r2][]*em*\n   tab\there\n  word \$\$b\$\$\n\n<figcaption>\n\$\$b\$\$ \\| ABR\n</figcaption>\n</figure>\n',
  ),
  (
    'r8_qcorr_fuzz_seeds5000-7499.log',
    '<figure>\n\n    indented\n\tcode\n\n<figcaption>\ntab\there \\\\\n</figcaption>\n</figure>\nTerm <b>raw</b>\nSecond tab\there<kbd>K</kbd>\n:   [txt][r1] &#x41;&copy; <!-- c -->\n\n# [^c] {#h1}\n\n',
  ),
  (
    'r8_qcorr_fuzz_seeds5000-7499.log',
    'Term end\\ <kbd>K</kbd> <!-- c -->\n:   [txt][r1] [txt][r1]\n\n    > > <x@y.zz>\n    > >  it\'s -- ok... `co|de` end\\\n:   ABR-x[^b]www.w.org\n\n<figure>\n\n| h1 | h\\|2 | `a|b` |\n|:--|--:|:-:|\n| `co|de` [^c] ![al\\]t](i.png "x") | c\\|d | e |\n| f | https://e.x/p?q=1. |\n\n<figcaption>\n[r2][]\n</figcaption>\n</figure>\n[txt][r1] ![al\\]t](i.png "x")\n===\n\n### <!-- c --> \\| x^2^ {#h2}\n\n[txt][r1] [txt][r1] ABR\n===',
  ),
  (
    'r8_qcorr_fuzz_seeds5000-7499.log',
    '<figure>\n\nword <!-- c -->\n\$\$b\$\$ two words ``` x `` y ```\n   [txt][r1] ABR-x\n\n<figcaption>\nABR-x [^a] __strong__\n</figcaption>\n</figure>\n\$\$\nx\n\$\$\n\n> > [!TIP]\n> > \$\$\n> > x\n> > \$\$\n\n3)  word__strong__<!-- c -->\n\n3)  \$\$\n    x\n    \$\$\n\n\n    indented\n\tcode\n\n[^c]: <div>\n    *not md*\n    </div>\n\n***\n\n\n[r1]: /end "T"\n*[ABR]: Late\n',
  ),
  (
    'r8_qcorr_fuzz_seeds5000-7499.log',
    '~~~\nfenced 4\n~~~\n\n+ <div>\n  *not md*\n  </div>\n\n\n<figure>\n\n<details open>\n<summary>[inl](</a b> "t") ABR-x</summary>\n\n    indented\n\tcode\n\n</details>\n\n<figcaption>\n[inl](</a b> "t")\$\$b\$\$\n</figcaption>\n</figure>\n> <div>\n>*not md*\n></div>\n\n',
  ),
  (
    'r8_qcorr_fuzz_seeds5000-7499.log',
    '+++\nt = 1\n+++\nTerm *em* word ==m==\n:   \\|\n\n    > [!WARNING]\n    > ~~~\n    > fenced 3\n    > ~~~\n    >\n    > ~~~\n    > fenced 4\n    > ~~~\n:   ==m== https://e.x/p?q=1.\n\nTerm 😀ü [^c]\n:   [^b]`co|de`ABR\n\n***\n\n[^c]: > [!WARNING]\n    > [^c]: [r1]: /u0\n    >     *[ABR]: Abbr\n    >\n    >     indented\n    > \tcode\n\n    [r1] [txt][r1]\n\n[r1]: /end "T"\n*[ABR]: Late\n\n[^a]: Late a \$\$b\$\$ two words <b>raw</b>\n',
  ),
  (
    'r8_qcorr_fuzz_seeds5000-7499.log',
    '\$\$\r\nx\r\n\$\$\r\n\r\n<figure>\r\n\r\n:+1: &#x41;&copy;\r\n\r\n<figcaption>\r\n<b>raw</b> [txt][r1] https://e.x/p?q=1.\r\n</figcaption>\r\n</figure>\r\n> \$\$b\$\$ a\\_b tab\there\r\n> &#x41;&copy;``` x `` y ```ABR\r\n><x@y.zz>\\|<x@y.zz>\r\n\r\n~~~\r\nfenced 0\r\n~~~\r\n\r\n> - ###### `co|de`\r\n> - [r2]: /u5\r\n>   *[ABR]: Abbr\r\n> - `co|de`\r\n\r\n[r1]: /u5\r\n*[ABR]: Abbr\r\n<div align="center">\r\n\r\n-  [ ] x^2^ [txt][r1] tab\there\r\n\r\n</div>\r\n',
  ),
  (
    'r8_qcorr_fuzz_seeds5000-7499.log',
    '\$\$\r\nx\r\n\$\$\r\n\r\n<b>raw</b> <!-- c --> ABR-x\r\n   [txt][r1]\r\n  :+1:\r\n<div align="center">\r\n\r\n<details>\r\n<summary>tab\there[inl](</a b> "t")[^b]</summary>\r\n\r\n[r1]: /u2\r\n*[ABR]: Abbr\r\n\r\n</details>\r\n\r\n</div>\r\n\r\n<figure>\r\n\r\n> [!NOTE]\r\n> > \$a_1\$ <x@y.zz>\r\n> >===\r\n>\r\n> <details open>\r\n> <summary>tab\there\$\$b\$\$</summary>\r\n>\r\n> ~~~\r\n> fenced 1\r\n> ~~~\r\n>\r\n> </details>\r\n\r\n<figcaption>\r\n<kbd>K</kbd>\r\n</figcaption>\r\n</figure>\r\nTerm [txt][r1]\r\n:   ![al\\]t](i.png "x")&#x41;&copy;www.w.org\r\n***\r\n\r\n',
  ),
  (
    'r8_qcorr_fuzz_seeds5000-7499.log',
    '<details>\n<summary>\\\\ [inl](</a b> "t") a\\_b</summary>\n\n3)  [ ] www.w.org \\| \$a_1\$\n\n3)  ***\n\n\n</details>\n\nTerm x^2^end\\it\'s -- ok...\n:   two words\n:   __strong__\n<figure>\n\n    indented\n\tcode\n\n<figcaption>\n[txt][r1] \$a_1\$ two words\n</figcaption>\n</figure>\nTerm https://e.x/p?q=1. [r1]\nSecond https://e.x/p?q=1.[^b]word\n:   [^c]:+1:\n\n    ***\n:   __strong__\n\n    ~~~\n    fenced 1\n    ~~~\nTerm <x@y.zz>word\nSecond ``` x `` y ```[^c]two words\n:   www.w.org[r2][]\n:   it\'s -- ok... ![al\\]t](i.png "x") end\\\n\n<b>raw</b> ![al\\]t](i.png "x")\n',
  ),
  (
    'r8_qcorr_fuzz_seeds5000-7499.log',
    '1.  [ ] \$a_1\$\r\n1.  [r2]: /u7\r\n    *[ABR]: Abbr\r\n1.  1.  [ ] ABR x^2^\r\n    1.      indented\r\n        \tcode\r\n\r\n| h1 | h\\|2 | `a|b` |\r\n|:--|--:|:-:|\r\n| https://e.x/p?q=1. ABR-x | c\\|d | e |\r\n\r\n<figure>\r\n\r\n| h1 | h\\|2 | `a|b` |\r\n|:--|--:|:-:|\r\n| [^b] two words <!-- c --> | c\\|d | e |\r\n| f | 😀ü |\r\n\r\n<figcaption>\r\n__strong__ __strong__ two words\r\n</figcaption>\r\n</figure>\r\n| h1 | h\\|2 | `a|b` |\r\n|:--|--:|:-:|\r\n| ABR-x[^c]\\| | c\\|d | e |\r\n\r\n<figure>\r\n\r\n<div>\r\n*not md*\r\n</div>\r\n\r\n<figcaption>\r\nABR\r\n</figcaption>\r\n</figure>\r\n\r\n> [!TIP] Custom\r\n> | h1 | h\\|2 | `a|b` |\r\n> |:--|--:|:-:|\r\n> | end\\ word [inl](</a b> "t") | c\\|d | e |\r\n>\r\n> <details>\r\n> <summary>*em*`co|de`\\\\</summary>\r\n>\r\n> <div align="right">\r\n>\r\n> ~~~\r\n> fenced 4\r\n> ~~~\r\n>\r\n> </div>\r\n>\r\n> </details>\r\n\r\n',
  ),
  (
    'r8_tests_removed_probe.dart',
    '| Col A | Col B |\n|---|---|\n| foo | **Col** mid tail |\n| a \\| b | *end* |\n| next | `ok` |\n',
  ),
  (
    'zz_adv_fuzz_test.dart',
    '# Intro Updated\n\n# Intro\n\n> Nested quote paragraph\n\n- List paragraph\n  ```dart\n  x\n  ```\n\nTerm\n: Definition paragraph\n',
  ),
];

String _rep(int n, String Function(int i) f) {
  final StringBuffer b = StringBuffer();
  for (int i = 0; i < n; i++) {
    b.write(f(i));
  }
  return b.toString();
}

/// a14_shapes.dart: five holders joined by a separator paragraph.
String _a14Shape(String kind, int n) {
  final List<String> holders = <String>[];
  for (int k = 0; k < 5; k++) {
    final StringBuffer b = StringBuffer();
    switch (kind) {
      case 'deep3':
        b.write('- a$k\n  - b$k\n');
        for (int i = 0; i < n; i++) {
          b.write('    - leaf *$i* t\n');
        }
      case 'ordered10':
        b.write('10. intro$k\n\n');
        for (int i = 0; i < n; i++) {
          b.write('    para *$i* t\n\n');
        }
    }
    holders.add(b.toString());
  }
  return holders.join('\nsep\n\n');
}

/// fn_probe.dart: paragraphs citing notes, definitions in source order; the
/// citations optionally name a permutation (deterministic shuffle).
String _fnProbeDoc(int f, bool shuffled) {
  final List<int> perm = List<int>.generate(f, (int i) => i);
  if (shuffled) {
    int state = 7;
    for (int i = f - 1; i > 0; i--) {
      state = (state * 1103515245 + 12345) & 0x7fffffff;
      final int j = state % (i + 1);
      final int t = perm[i];
      perm[i] = perm[j];
      perm[j] = t;
    }
  }
  final StringBuffer b = StringBuffer();
  for (int i = 0; i < f; i++) {
    b.write('Paragraph $i cites a note[^a${perm[i]}] with some words.\n\n');
    b.write('[^a$i]: Note $i body text.\n\n');
  }
  return b.toString();
}

/// r8_apidocs_fnparse.dart, r8_fnsec_probe.dart, r9_fn_cost.dart topLevel and
/// r11_cost.dart topLevel: all references, then all definitions.
String _refsThenDefs(int n) =>
    _rep(n, (int i) => 'Ref[^n$i].\n\n') +
    _rep(n, (int i) => '[^n$i]: Note $i.\n\n');

/// r9_fn_cost.dart, r11_cost.dart: definitions inside one wide list item.
String _inWideItem(int n) =>
    _rep(n, (int i) => 'Ref[^n$i].\n\n') +
    '1.  item\n\n' +
    _rep(n, (int i) => '    [^n$i]: Note $i.\n\n');

/// r9_fn_cost.dart, r11_cost.dart: definitions nested in a top-level one.
String _nestedInDef(int n) =>
    _rep(n, (int i) => 'Ref[^n$i].\n\n') +
    'Ref[^o].\n\n[^o]: Outer note.\n\n' +
    _rep(n, (int i) => '    [^n$i]: Note $i.\n\n');

/// r11_cost.dart: a paragraph before every definition.
String _spreadCost(int n) =>
    _rep(n, (int i) => 'Ref[^n$i].\n\n') +
    _rep(n, (int i) => 'Para $i.\n\n[^n$i]: Note $i.\n\n');

/// r11_cost.dart: a lazy line starting with a reference inside a definition.
String _lazyNested(int n) =>
    _rep(n, (int i) => 'Ref[^n$i].\n\n') +
    'Ref[^o].\n\n[^o]: Outer note.\n[^n0] lazy.\n\n' +
    _rep(n, (int i) => '    [^n$i]: Note $i.\n\n');

/// r13_cost.dart shape(kind, n); [edited] inserts the probe's single `x`.
String _r13Shape(String kind, int n, {bool edited = false}) {
  final StringBuffer b = StringBuffer();
  switch (kind) {
    case 'tightList':
      for (int i = 0; i < n; i++) {
        b.write('- item *$i* text\n');
      }
    case 'looseList':
      for (int i = 0; i < n; i++) {
        b.write('- item *$i* text\n\n');
      }
    case 'ordered':
      for (int i = 0; i < n; i++) {
        b.write('${i + 1}. item *$i* text\n');
      }
    case 'task':
      for (int i = 0; i < n; i++) {
        b.write('- [ ] item *$i* text\n');
      }
    case 'quote':
      for (int i = 0; i < n; i++) {
        b.write('> para *$i* text\n>\n');
      }
    case 'alert':
      b.write('> [!NOTE]\n');
      for (int i = 0; i < n; i++) {
        b.write('> para *$i* text\n>\n');
      }
    case 'nestedInItem':
      b.write('- outer\n');
      for (int i = 0; i < n; i++) {
        b.write('  - item *$i* text\n');
      }
    case 'quoteList':
      for (int i = 0; i < n; i++) {
        b.write('> - item *$i* text\n');
      }
    case 'outerTwo':
      b.write('- first\n- outer\n');
      for (int i = 0; i < n; i++) {
        b.write('  - item *$i* text\n');
      }
    case 'details':
      b.write('<details>\n<summary>S</summary>\n\n');
      for (int i = 0; i < n; i++) {
        b.write('para *$i* text\n\n');
      }
      b.write('</details>\n');
    case 'defList':
      b.write('Term\n');
      for (int i = 0; i < n; i++) {
        b.write(': def *$i* text\n');
      }
    case 'footnoteList':
      b.write('Cite[^f]\n\n[^f]: note\n\n');
      for (int i = 0; i < n; i++) {
        b.write('    - item *$i* text\n');
      }
  }
  final String src = b.toString();
  if (!edited) return src;
  final int at = src.indexOf('*${n ~/ 2}*');
  return '${src.substring(0, at)}x${src.substring(at)}';
}

/// zz_m10_test.dart, zz_m10b_test.dart: two definitions, then paragraphs
/// using one of them. [variant] 0 is the base, 1 swaps P3's reference, 2 also
/// appends a reference to P2.
String _m10Doc(int n, int variant) {
  const String defs =
      '[x]: https://example.com/0123456789012345678901234567890123456789\n[y]: https://e.c\n\n';
  String s = defs + _rep(n, (int i) => 'P$i [x] text\n\n');
  if (variant >= 1) s = s.replaceFirst('P3 [x]', 'P3 [y]');
  if (variant >= 2) {
    s = s.replaceFirst(
      'P2 [x] text\n\nP3 [y] text',
      'P2 [x] text [x]\n\nP3 [y] text',
    );
  }
  return s;
}

/// zz_bound_carry_test.dart: paras(n); [variant] 0 base, 1 first char
/// replaced, 2 that plus three trailing paragraphs, 3 first line CRLF, 4 CRLF
/// plus three trailing paragraphs.
String _boundCarry(int n, int variant) {
  String paras = '${List<String>.generate(n, (int i) => 'P$i').join('\n\n')}\n';
  switch (variant) {
    case 1:
      paras = 'Q${paras.substring(1)}';
    case 2:
      paras = 'Q${paras.substring(1)}';
      paras = '$paras\nX1\n\nX2\n\nX3\n';
    case 3:
      paras = paras.replaceFirst('P0\n', 'P0\r\n');
    case 4:
      paras = paras.replaceFirst('P0\n', 'P0\r\n');
      paras = '$paras\nX1\n\nX2\n\nX3\n';
  }
  return paras;
}

/// Generated inputs: (source file, builder) where builder(n) rebuilds the
/// document the probe builds, at size n.
final List<(String, String Function(int))>
reproShapes = <(String, String Function(int))>[
  ('a14_shapes.dart deep3', (int n) => _a14Shape('deep3', n)),
  ('a14_shapes.dart ordered10', (int n) => _a14Shape('ordered10', n)),
  (
    'a14_line_probe.dart paragraphs',
    (int n) => _rep(n, (int i) => 'Para $i text here.\n\n'),
  ),
  (
    'a14_line_probe.dart footnotes',
    (int n) => _rep(n, (int i) => 'P$i [^n$i].\n\n[^n$i]: d\n\n'),
  ),
  (
    'a14_line_probe.dart alert',
    (int n) =>
        'Intro.\n\n> [!NOTE]\n${_rep(n, (int i) => '> line *$i* text\n>\n')}',
  ),
  ('fn_probe.dart footnotes', (int n) => _fnProbeDoc(n, false)),
  ('fn_probe.dart footnotesShuffled', (int n) => _fnProbeDoc(n, true)),
  (
    'lens_all.dart deflist',
    (int n) => 'Term\n${_rep(n, (int i) => ': def *$i* words\n')}',
  ),
  (
    'lens_fn.dart footnotesReversed',
    (int n) {
      final String refs = List<String>.generate(
        n,
        (int i) => 'See[^n$i].',
      ).join(' ');
      final StringBuffer defs = StringBuffer();
      for (int i = n - 1; i >= 0; i--) {
        defs.write('[^n$i]: note $i text\n');
      }
      return '$refs\n\n$defs';
    },
  ),
  (
    'lens_probe.dart quotePara',
    (int n) => _rep(n, (int i) => '> para *$i* words\n>\n'),
  ),
  (
    'lens_probe.dart alertPara',
    (int n) => '> [!NOTE]\n${_rep(n, (int i) => '> para *$i* words\n>\n')}',
  ),
  ('r8_apidocs_fnparse.dart refsThenDefs', _refsThenDefs),
  (
    'r8_fnsec_onepara.dart definitionsFirst',
    (int n) =>
        'Plain first paragraph.\n\n${_rep(n, (int i) => '[^n$i]: Note $i.\n\n')}Cite [^n0].\n',
  ),
  (
    'r8_apidocs_retain.dart fencedBlock',
    (int n) =>
        '${_rep(155, (int i) => 'para $i *x*\n\n')}```\n${_rep(n, (int i) => '${'y' * 79}\n')}```\n\ntail\n',
  ),
  (
    'r8_apidocs-refute_retain.dart paragraphs',
    (int n) => _rep(
      n,
      (int i) =>
          'Paragraph $i with *emphasis* and `code` ${'lorem ipsum dolor sit amet ' * 110}\n\n',
    ),
  ),
  ('r9_fn_cost.dart inWideItem', _inWideItem),
  ('r9_fn_cost.dart nestedInDef', _nestedInDef),
  ('r11_cost.dart spread', _spreadCost),
  ('r11_cost.dart lazyNested', _lazyNested),
  (
    'r11_def_identity.dart before',
    (int n) =>
        'Intro words here.\n\n${_rep(n, (int i) => 'Para $i[^n$i].\n\n')}${_rep(n, (int i) => '[^n$i]: Note $i.\n\n')}',
  ),
  (
    'r11_def_identity.dart after',
    (int n) =>
        'Intro xwords here.\n\n${_rep(n, (int i) => 'Para $i[^n$i].\n\n')}${_rep(n, (int i) => '[^n$i]: Note $i.\n\n')}',
  ),
  (
    'r11_spread_cost.dart spread',
    (int n) => _rep(n, (int i) => 'Para $i[^n$i].\n\n[^n$i]: Note $i.\n\n'),
  ),
  (
    'r11_edit_in_notes.dart trailing',
    (int n) =>
        _rep(n, (int i) => 'Para $i[^n$i].\n\n') +
        _rep(n, (int i) => '[^n$i]: Note $i.\n\n'),
  ),
  (
    'r11_edit_in_notes.dart trailing, edit inside a note',
    (int n) {
      final String s =
          _rep(n, (int i) => 'Para $i[^n$i].\n\n') +
          _rep(n, (int i) => '[^n$i]: Note $i.\n\n');
      final int at =
          s.indexOf('[^n${n ~/ 2}]: Note') + '[^n${n ~/ 2}]: Note'.length;
      return '${s.substring(0, at)}x${s.substring(at)}';
    },
  ),
  (
    'r11_retain.dart trailing',
    (int n) =>
        _rep(n, (int i) => 'Para $i[^n$i].\n\n') +
        _rep(n, (int i) => '[^n$i]: Note $i with some words.\n\n'),
  ),
  for (final String kind in <String>[
    'tightList',
    'looseList',
    'ordered',
    'task',
    'quote',
    'alert',
    'nestedInItem',
    'quoteList',
    'outerTwo',
    'details',
    'defList',
    'footnoteList',
  ]) ...<(String, String Function(int))>[
    ('r13_cost.dart $kind', (int n) => _r13Shape(kind, n)),
    ('r13_cost.dart $kind edited', (int n) => _r13Shape(kind, n, edited: true)),
  ],
  (
    'r13_retain.dart bigDoc',
    (int n) => _rep(
      n,
      (int i) =>
          '- item 0-$i with *emphasis* and words words words words words words\n  > quoted $i text text text text text text text text text text\n',
    ),
  ),
  (
    'tl_footnote_quadratic.dart footnotes',
    (int n) =>
        _rep(n, (int i) => 'Para $i line one *em*\nline two[^f$i].\n\n') +
        _rep(
          n,
          (int i) =>
              '[^f$i]: Footnote $i body with *emphasis*\n  and a second line.\n\n',
        ),
  ),
  (
    'zz_fallback_count_test.dart looseList',
    (int n) =>
        '# Top\n\nIntro para.\n\n${_rep(n, (int i) => '- item $i with some words\n\n  continuation para $i\n')}\nTail para.\n',
  ),
  (
    'zz_fallback_count_test.dart paragraphs',
    (int n) => _rep(n, (int i) => 'Paragraph $i words.\n\n'),
  ),
  (
    'zz_fallback_count_test.dart paragraphsThenLooseList',
    (int n) =>
        _rep(n, (int i) => 'Paragraph $i words.\n\n') +
        _rep(300, (int i) => '- item $i\n\n  more $i\n'),
  ),
  for (int v = 0; v < 3; v++)
    ('zz_m10_test.dart variant $v', (int n) => _m10Doc(n, v)),
  for (int v = 0; v < 5; v++)
    ('zz_bound_carry_test.dart variant $v', (int n) => _boundCarry(n, v)),
];

/// Default size n for each shape in [reproShapes].
const Map<String, int> reproShapeDefaultN = <String, int>{
  'a14_shapes.dart deep3': 500,
  'a14_shapes.dart ordered10': 500,
  'a14_line_probe.dart paragraphs': 5000,
  'a14_line_probe.dart footnotes': 1000,
  'a14_line_probe.dart alert': 5000,
  'fn_probe.dart footnotes': 1000,
  'fn_probe.dart footnotesShuffled': 1000,
  'lens_all.dart deflist': 4000,
  'lens_fn.dart footnotesReversed': 4000,
  'lens_probe.dart quotePara': 4000,
  'lens_probe.dart alertPara': 4000,
  'r8_apidocs_fnparse.dart refsThenDefs': 1000,
  'r8_fnsec_onepara.dart definitionsFirst': 1000,
  'r8_apidocs_retain.dart fencedBlock': 2000,
  'r8_apidocs-refute_retain.dart paragraphs': 50,
  'r9_fn_cost.dart inWideItem': 1000,
  'r9_fn_cost.dart nestedInDef': 1000,
  'r11_cost.dart spread': 1000,
  'r11_cost.dart lazyNested': 1000,
  'r11_def_identity.dart before': 5,
  'r11_def_identity.dart after': 5,
  'r11_spread_cost.dart spread': 2000,
  'r11_edit_in_notes.dart trailing': 2000,
  'r11_edit_in_notes.dart trailing, edit inside a note': 2000,
  'r11_retain.dart trailing': 2000,
  'r13_cost.dart tightList': 2000,
  'r13_cost.dart tightList edited': 2000,
  'r13_cost.dart looseList': 2000,
  'r13_cost.dart looseList edited': 2000,
  'r13_cost.dart ordered': 2000,
  'r13_cost.dart ordered edited': 2000,
  'r13_cost.dart task': 2000,
  'r13_cost.dart task edited': 2000,
  'r13_cost.dart quote': 2000,
  'r13_cost.dart quote edited': 2000,
  'r13_cost.dart alert': 2000,
  'r13_cost.dart alert edited': 2000,
  'r13_cost.dart nestedInItem': 1000,
  'r13_cost.dart nestedInItem edited': 1000,
  'r13_cost.dart quoteList': 1000,
  'r13_cost.dart quoteList edited': 1000,
  'r13_cost.dart outerTwo': 1000,
  'r13_cost.dart outerTwo edited': 1000,
  'r13_cost.dart details': 2000,
  'r13_cost.dart details edited': 2000,
  'r13_cost.dart defList': 2000,
  'r13_cost.dart defList edited': 2000,
  'r13_cost.dart footnoteList': 2000,
  'r13_cost.dart footnoteList edited': 2000,
  'r13_retain.dart bigDoc': 1000,
  'tl_footnote_quadratic.dart footnotes': 800,
  'zz_fallback_count_test.dart looseList': 2000,
  'zz_fallback_count_test.dart paragraphs': 5000,
  'zz_fallback_count_test.dart paragraphsThenLooseList': 5000,
  'zz_m10_test.dart variant 0': 12,
  'zz_m10_test.dart variant 1': 12,
  'zz_m10_test.dart variant 2': 12,
  'zz_bound_carry_test.dart variant 0': 18,
  'zz_bound_carry_test.dart variant 1': 18,
  'zz_bound_carry_test.dart variant 2': 18,
  'zz_bound_carry_test.dart variant 3': 18,
  'zz_bound_carry_test.dart variant 4': 18,
};
