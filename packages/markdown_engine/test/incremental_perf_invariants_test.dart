import 'package:markdown_engine/markdown_engine.dart';
import 'package:markdown_engine/src/ast_walkers.dart';
import 'package:markdown_engine/src/block_parser.dart'
    show
        Phase1Result,
        ResumableBoundaryTable,
        TopLevelFinalizeProbe,
        parseBlocks;
import 'package:markdown_engine/src/document.dart';
import 'package:markdown_engine/src/html_fold.dart'
    show countFoldSplitGroupLookups;
import 'package:markdown_engine/src/incremental.dart' show fellBackToFullParse;
import 'package:test/test.dart';

import '../../../tool/src/benchmark_workloads.dart'
    show buildK56DocumentFixture;
import 'support/outline_oracle.dart';

/// Every boundary record of [doc] as `offset/line/blockIndex/blocksBefore/
/// tokensBefore/bytesBefore`, space separated.
String _records(MarkdownDocument doc) =>
    _tableRecords(cachedResumableBoundaries(doc)!);

/// Every record of [t], in the form [_records] uses.
String _tableRecords(ResumableBoundaryTable t) {
  return <String>[
    for (int q = 0; q < t.length; q++)
      '${t.offsetAt(q)}/${t.lineAt(q)}/${t.blockIndexAt(q)}/'
          '${t.blocksBeforeAt(q)}/${t.tokensBeforeAt(q)}/'
          '${t.expandedBytesBeforeAt(q)}',
  ].join(' ');
}

const Map<String, String> _tableCases = <String, String>{
  'blank run of 1': 'a\n\nb\n',
  'blank run of 2': 'a\n\n\nb\n',
  'blank run of 3': 'a\n\n\n\nb\n',
  'blank run of 4': 'a\n\n\n\n\nb\n',
  'blank run of 5': 'a\n\n\n\n\n\nb\n',
  'blank run at EOF': 'a\n\n\n',
  'space and tab blank lines': 'a\n \t\nb\n\t\n  \nc\n',
  'frontmatter then blank line': '---\ntitle: x\n---\n\nbody\n\nmore\n',
  'frontmatter then text': '---\ntitle: x\n---\nbody\n\nmore\n',
  'opens with a blank line': '\nfirst\n\nsecond\n',
  'opens with two blank lines': '\n\nfirst\n\nsecond\n',
  'blank lines inside a list': '- a\n\n- b\n\n\npara\n',
  'blank lines inside a fence': '```\ncode\n\n\nmore\n```\n\nafter\n',
  'blank last line without a newline': 'a\n\n ',
  'blank line after a list line': '- a\n- b\n\npara\n\n\nmore\n',
  'frontmatter then two blank lines': '---\nt: x\n---\n\n\nbody\n',
  'paragraphs after a definition list':
      'Term\n: Definition\n\nAfter one.\n\nAfter two.\n\nAfter three.\n',
  'heading after a definition list': 'Term\n: Def\n\n# H\n\npara\n\nmore\n',
};

/// The boundary records each [_tableCases] document produces, pinned from
/// the block parser's recording rule: a record at document start, at each
/// idle line after a blank line, and once per blank run.
const Map<(String, String), String> _pinnedTables = <(String, String), String>{
  ('default', 'blank run of 1'): '0/1/0/0/0/0 3/3/1/1/1/0',
  ('default', 'blank run of 2'): '0/1/0/0/0/0 3/3/1/1/1/0 4/4/1/1/1/0',
  ('default', 'blank run of 3'): '0/1/0/0/0/0 3/3/1/1/1/0 5/5/1/1/1/0',
  ('default', 'blank run of 4'): '0/1/0/0/0/0 3/3/1/1/1/0 6/6/1/1/1/0',
  ('default', 'blank run of 5'): '0/1/0/0/0/0 3/3/1/1/1/0 7/7/1/1/1/0',
  ('default', 'blank run at EOF'): '0/1/0/0/0/0 3/3/1/1/1/0 4/4/1/1/1/0',
  ('default', 'space and tab blank lines'):
      '0/1/0/0/0/0 5/3/1/1/1/0 9/5/2/2/2/0 12/6/2/2/2/0',
  ('default', 'frontmatter then blank line'):
      '0/1/0/0/0/0 17/4/1/0/0/0 18/5/1/0/0/0 24/7/2/1/1/0',
  ('default', 'frontmatter then text'): '0/1/0/0/0/0 17/4/1/0/0/0 23/6/2/1/1/0',
  ('default', 'opens with a blank line'): '0/1/0/0/0/0 1/2/0/0/0/0 8/4/1/1/1/0',
  ('default', 'opens with two blank lines'):
      '0/1/0/0/0/0 2/3/0/0/0/0 9/5/1/1/1/0',
  ('default', 'blank lines inside a list'): '0/1/0/0/0/0',
  ('default', 'blank lines inside a fence'): '0/1/0/0/0/0 21/8/1/1/0/0',
  ('gfm', 'blank run of 1'): '0/1/0/0/0/0 3/3/1/1/1/0',
  ('gfm', 'blank run of 2'): '0/1/0/0/0/0 3/3/1/1/1/0 4/4/1/1/1/0',
  ('gfm', 'blank run of 3'): '0/1/0/0/0/0 3/3/1/1/1/0 5/5/1/1/1/0',
  ('gfm', 'blank run of 4'): '0/1/0/0/0/0 3/3/1/1/1/0 6/6/1/1/1/0',
  ('gfm', 'blank run of 5'): '0/1/0/0/0/0 3/3/1/1/1/0 7/7/1/1/1/0',
  ('gfm', 'blank run at EOF'): '0/1/0/0/0/0 3/3/1/1/1/0 4/4/1/1/1/0',
  ('gfm', 'space and tab blank lines'):
      '0/1/0/0/0/0 5/3/1/1/1/0 9/5/2/2/2/0 12/6/2/2/2/0',
  ('gfm', 'frontmatter then blank line'):
      '0/1/0/0/0/0 18/5/2/3/1/0 24/7/3/4/2/0',
  ('gfm', 'frontmatter then text'): '0/1/0/0/0/0 23/6/3/4/2/0',
  ('gfm', 'opens with a blank line'): '0/1/0/0/0/0 1/2/0/0/0/0 8/4/1/1/1/0',
  ('gfm', 'opens with two blank lines'): '0/1/0/0/0/0 2/3/0/0/0/0 9/5/1/1/1/0',
  ('gfm', 'blank lines inside a list'): '0/1/0/0/0/0',
  ('gfm', 'blank lines inside a fence'): '0/1/0/0/0/0 21/8/1/1/0/0',
  ('default', 'blank last line without a newline'): '0/1/0/0/0/0 3/3/1/1/1/0',
  ('default', 'blank line after a list line'):
      '0/1/0/0/0/0 15/6/2/6/3/0 16/7/2/6/3/0',
  ('default', 'frontmatter then two blank lines'):
      '0/1/0/0/0/0 13/4/1/0/0/0 15/6/1/0/0/0',
  ('gfm', 'blank last line without a newline'): '0/1/0/0/0/0 3/3/1/1/1/0',
  ('gfm', 'blank line after a list line'):
      '0/1/0/0/0/0 15/6/2/6/3/0 16/7/2/6/3/0',
  ('gfm', 'frontmatter then two blank lines'):
      '0/1/0/0/0/0 14/5/2/3/1/0 15/6/2/3/1/0',
  // The first paragraph after the definition list closes it, so the blank
  // lines after it record again.
  ('default', 'paragraphs after a definition list'):
      '0/1/0/0/0/0 31/6/2/2/3/0 43/8/3/3/4/0',
  ('gfm', 'paragraphs after a definition list'):
      '0/1/0/0/0/0 19/4/1/1/3/0 31/6/2/2/4/0 43/8/3/3/5/0',
  // A heading closes the definition list the same way.
  ('default', 'heading after a definition list'):
      '0/1/0/0/0/0 17/6/2/2/3/0 23/8/3/3/4/0',
  ('gfm', 'heading after a definition list'):
      '0/1/0/0/0/0 12/4/1/1/3/0 17/6/2/2/4/0 23/8/3/3/5/0',
};

/// The tables an incremental edit produces when it reparses a slice that
/// starts past the document start, pinned per preset, edited paragraph and
/// inserted length. A record kept from the previous document at the edit
/// start stays in the table even where a full parse would not record it,
/// since resuming at any idle line is safe.
const Map<(String, int, int), String>
_pinnedSliceTables = <(String, int, int), String>{
  (
    'default',
    12,
    1,
  ): '0/1/0/0/0/0 20/3/1/1/1/0 21/4/1/1/1/0 41/6/2/2/2/0 44/7/2/2/2/0 64/9/3/3/3/0 84/11/4/4/4/0 85/12/4/4/4/0 105/14/5/5/5/0 108/15/5/5/5/0 128/17/6/6/6/0 148/19/7/7/7/0 149/20/7/7/7/0 169/22/8/8/8/0 172/23/8/8/8/0 192/25/9/9/9/0 212/27/10/10/10/0 213/28/10/10/10/0 234/30/11/11/11/0 237/31/11/11/11/0 258/33/12/12/12/0 280/35/13/13/13/0 281/36/13/13/13/0 302/38/14/14/14/0 305/39/14/14/14/0 326/41/15/15/15/0 347/43/16/16/16/0 348/44/16/16/16/0 369/46/17/17/17/0 372/47/17/17/17/0 393/49/18/18/18/0 414/51/19/19/19/0 415/52/19/19/19/0 436/54/20/20/20/0 439/55/20/20/20/0 460/57/21/21/21/0 481/59/22/22/22/0 482/60/22/22/22/0 503/62/23/23/23/0 506/63/23/23/23/0 527/65/24/24/24/0 548/67/25/25/25/0 549/68/25/25/25/0 570/70/26/26/26/0 573/71/26/26/26/0 594/73/27/27/27/0 615/75/28/28/28/0 616/76/28/28/28/0 637/78/29/29/29/0 640/79/29/29/29/0 661/81/30/30/30/0',
  (
    'default',
    12,
    2,
  ): '0/1/0/0/0/0 20/3/1/1/1/0 21/4/1/1/1/0 41/6/2/2/2/0 44/7/2/2/2/0 64/9/3/3/3/0 84/11/4/4/4/0 85/12/4/4/4/0 105/14/5/5/5/0 108/15/5/5/5/0 128/17/6/6/6/0 148/19/7/7/7/0 149/20/7/7/7/0 169/22/8/8/8/0 172/23/8/8/8/0 192/25/9/9/9/0 212/27/10/10/10/0 213/28/10/10/10/0 234/30/11/11/11/0 237/31/11/11/11/0 258/33/12/12/12/0 260/35/12/12/12/0 281/37/13/13/13/0 282/38/13/13/13/0 303/40/14/14/14/0 306/41/14/14/14/0 327/43/15/15/15/0 348/45/16/16/16/0 349/46/16/16/16/0 370/48/17/17/17/0 373/49/17/17/17/0 394/51/18/18/18/0 415/53/19/19/19/0 416/54/19/19/19/0 437/56/20/20/20/0 440/57/20/20/20/0 461/59/21/21/21/0 482/61/22/22/22/0 483/62/22/22/22/0 504/64/23/23/23/0 507/65/23/23/23/0 528/67/24/24/24/0 549/69/25/25/25/0 550/70/25/25/25/0 571/72/26/26/26/0 574/73/26/26/26/0 595/75/27/27/27/0 616/77/28/28/28/0 617/78/28/28/28/0 638/80/29/29/29/0 641/81/29/29/29/0 662/83/30/30/30/0',
  (
    'default',
    12,
    6,
  ): '0/1/0/0/0/0 20/3/1/1/1/0 21/4/1/1/1/0 41/6/2/2/2/0 44/7/2/2/2/0 64/9/3/3/3/0 84/11/4/4/4/0 85/12/4/4/4/0 105/14/5/5/5/0 108/15/5/5/5/0 128/17/6/6/6/0 148/19/7/7/7/0 149/20/7/7/7/0 169/22/8/8/8/0 172/23/8/8/8/0 192/25/9/9/9/0 212/27/10/10/10/0 213/28/10/10/10/0 234/30/11/11/11/0 237/31/11/11/11/0 258/33/12/12/12/0 263/35/13/13/13/0 264/36/13/13/13/0 285/38/14/14/14/0 286/39/14/14/14/0 307/41/15/15/15/0 310/42/15/15/15/0 331/44/16/16/16/0 352/46/17/17/17/0 353/47/17/17/17/0 374/49/18/18/18/0 377/50/18/18/18/0 398/52/19/19/19/0 419/54/20/20/20/0 420/55/20/20/20/0 441/57/21/21/21/0 444/58/21/21/21/0 465/60/22/22/22/0 486/62/23/23/23/0 487/63/23/23/23/0 508/65/24/24/24/0 511/66/24/24/24/0 532/68/25/25/25/0 553/70/26/26/26/0 554/71/26/26/26/0 575/73/27/27/27/0 578/74/27/27/27/0 599/76/28/28/28/0 620/78/29/29/29/0 621/79/29/29/29/0 642/81/30/30/30/0 645/82/30/30/30/0 666/84/31/31/31/0',
  (
    'default',
    20,
    1,
  ): '0/1/0/0/0/0 20/3/1/1/1/0 21/4/1/1/1/0 41/6/2/2/2/0 44/7/2/2/2/0 64/9/3/3/3/0 84/11/4/4/4/0 85/12/4/4/4/0 105/14/5/5/5/0 108/15/5/5/5/0 128/17/6/6/6/0 148/19/7/7/7/0 149/20/7/7/7/0 169/22/8/8/8/0 172/23/8/8/8/0 192/25/9/9/9/0 212/27/10/10/10/0 213/28/10/10/10/0 234/30/11/11/11/0 237/31/11/11/11/0 258/33/12/12/12/0 279/35/13/13/13/0 280/36/13/13/13/0 301/38/14/14/14/0 304/39/14/14/14/0 325/41/15/15/15/0 346/43/16/16/16/0 347/44/16/16/16/0 368/46/17/17/17/0 371/47/17/17/17/0 392/49/18/18/18/0 413/51/19/19/19/0 414/52/19/19/19/0 435/54/20/20/20/0 438/55/20/20/20/0 460/57/21/21/21/0 481/59/22/22/22/0 482/60/22/22/22/0 503/62/23/23/23/0 506/63/23/23/23/0 527/65/24/24/24/0 548/67/25/25/25/0 549/68/25/25/25/0 570/70/26/26/26/0 573/71/26/26/26/0 594/73/27/27/27/0 615/75/28/28/28/0 616/76/28/28/28/0 637/78/29/29/29/0 640/79/29/29/29/0 661/81/30/30/30/0',
  (
    'default',
    20,
    2,
  ): '0/1/0/0/0/0 20/3/1/1/1/0 21/4/1/1/1/0 41/6/2/2/2/0 44/7/2/2/2/0 64/9/3/3/3/0 84/11/4/4/4/0 85/12/4/4/4/0 105/14/5/5/5/0 108/15/5/5/5/0 128/17/6/6/6/0 148/19/7/7/7/0 149/20/7/7/7/0 169/22/8/8/8/0 172/23/8/8/8/0 192/25/9/9/9/0 212/27/10/10/10/0 213/28/10/10/10/0 234/30/11/11/11/0 237/31/11/11/11/0 258/33/12/12/12/0 279/35/13/13/13/0 280/36/13/13/13/0 301/38/14/14/14/0 304/39/14/14/14/0 325/41/15/15/15/0 346/43/16/16/16/0 347/44/16/16/16/0 368/46/17/17/17/0 371/47/17/17/17/0 392/49/18/18/18/0 413/51/19/19/19/0 414/52/19/19/19/0 435/54/20/20/20/0 438/55/20/20/20/0 440/57/20/20/20/0 461/59/21/21/21/0 482/61/22/22/22/0 483/62/22/22/22/0 504/64/23/23/23/0 507/65/23/23/23/0 528/67/24/24/24/0 549/69/25/25/25/0 550/70/25/25/25/0 571/72/26/26/26/0 574/73/26/26/26/0 595/75/27/27/27/0 616/77/28/28/28/0 617/78/28/28/28/0 638/80/29/29/29/0 641/81/29/29/29/0 662/83/30/30/30/0',
  (
    'default',
    20,
    6,
  ): '0/1/0/0/0/0 20/3/1/1/1/0 21/4/1/1/1/0 41/6/2/2/2/0 44/7/2/2/2/0 64/9/3/3/3/0 84/11/4/4/4/0 85/12/4/4/4/0 105/14/5/5/5/0 108/15/5/5/5/0 128/17/6/6/6/0 148/19/7/7/7/0 149/20/7/7/7/0 169/22/8/8/8/0 172/23/8/8/8/0 192/25/9/9/9/0 212/27/10/10/10/0 213/28/10/10/10/0 234/30/11/11/11/0 237/31/11/11/11/0 258/33/12/12/12/0 279/35/13/13/13/0 280/36/13/13/13/0 301/38/14/14/14/0 304/39/14/14/14/0 325/41/15/15/15/0 346/43/16/16/16/0 347/44/16/16/16/0 368/46/17/17/17/0 371/47/17/17/17/0 392/49/18/18/18/0 413/51/19/19/19/0 414/52/19/19/19/0 435/54/20/20/20/0 438/55/20/20/20/0 443/57/21/21/21/0 444/58/21/21/21/0 465/60/22/22/22/0 486/62/23/23/23/0 487/63/23/23/23/0 508/65/24/24/24/0 511/66/24/24/24/0 532/68/25/25/25/0 553/70/26/26/26/0 554/71/26/26/26/0 575/73/27/27/27/0 578/74/27/27/27/0 599/76/28/28/28/0 620/78/29/29/29/0 621/79/29/29/29/0 642/81/30/30/30/0 645/82/30/30/30/0 666/84/31/31/31/0',
  (
    'default',
    28,
    1,
  ): '0/1/0/0/0/0 20/3/1/1/1/0 21/4/1/1/1/0 41/6/2/2/2/0 44/7/2/2/2/0 64/9/3/3/3/0 84/11/4/4/4/0 85/12/4/4/4/0 105/14/5/5/5/0 108/15/5/5/5/0 128/17/6/6/6/0 148/19/7/7/7/0 149/20/7/7/7/0 169/22/8/8/8/0 172/23/8/8/8/0 192/25/9/9/9/0 212/27/10/10/10/0 213/28/10/10/10/0 234/30/11/11/11/0 237/31/11/11/11/0 258/33/12/12/12/0 279/35/13/13/13/0 280/36/13/13/13/0 301/38/14/14/14/0 304/39/14/14/14/0 325/41/15/15/15/0 346/43/16/16/16/0 347/44/16/16/16/0 368/46/17/17/17/0 371/47/17/17/17/0 392/49/18/18/18/0 413/51/19/19/19/0 414/52/19/19/19/0 435/54/20/20/20/0 438/55/20/20/20/0 459/57/21/21/21/0 480/59/22/22/22/0 481/60/22/22/22/0 502/62/23/23/23/0 505/63/23/23/23/0 526/65/24/24/24/0 547/67/25/25/25/0 548/68/25/25/25/0 569/70/26/26/26/0 572/71/26/26/26/0 593/73/27/27/27/0 614/75/28/28/28/0 615/76/28/28/28/0 637/78/29/29/29/0 640/79/29/29/29/0 661/81/30/30/30/0',
  (
    'default',
    28,
    2,
  ): '0/1/0/0/0/0 20/3/1/1/1/0 21/4/1/1/1/0 41/6/2/2/2/0 44/7/2/2/2/0 64/9/3/3/3/0 84/11/4/4/4/0 85/12/4/4/4/0 105/14/5/5/5/0 108/15/5/5/5/0 128/17/6/6/6/0 148/19/7/7/7/0 149/20/7/7/7/0 169/22/8/8/8/0 172/23/8/8/8/0 192/25/9/9/9/0 212/27/10/10/10/0 213/28/10/10/10/0 234/30/11/11/11/0 237/31/11/11/11/0 258/33/12/12/12/0 279/35/13/13/13/0 280/36/13/13/13/0 301/38/14/14/14/0 304/39/14/14/14/0 325/41/15/15/15/0 346/43/16/16/16/0 347/44/16/16/16/0 368/46/17/17/17/0 371/47/17/17/17/0 392/49/18/18/18/0 413/51/19/19/19/0 414/52/19/19/19/0 435/54/20/20/20/0 438/55/20/20/20/0 459/57/21/21/21/0 480/59/22/22/22/0 481/60/22/22/22/0 502/62/23/23/23/0 505/63/23/23/23/0 526/65/24/24/24/0 547/67/25/25/25/0 548/68/25/25/25/0 569/70/26/26/26/0 572/71/26/26/26/0 593/73/27/27/27/0 614/75/28/28/28/0 615/76/28/28/28/0 617/78/28/28/28/0 638/80/29/29/29/0 641/81/29/29/29/0 662/83/30/30/30/0',
  (
    'default',
    28,
    6,
  ): '0/1/0/0/0/0 20/3/1/1/1/0 21/4/1/1/1/0 41/6/2/2/2/0 44/7/2/2/2/0 64/9/3/3/3/0 84/11/4/4/4/0 85/12/4/4/4/0 105/14/5/5/5/0 108/15/5/5/5/0 128/17/6/6/6/0 148/19/7/7/7/0 149/20/7/7/7/0 169/22/8/8/8/0 172/23/8/8/8/0 192/25/9/9/9/0 212/27/10/10/10/0 213/28/10/10/10/0 234/30/11/11/11/0 237/31/11/11/11/0 258/33/12/12/12/0 279/35/13/13/13/0 280/36/13/13/13/0 301/38/14/14/14/0 304/39/14/14/14/0 325/41/15/15/15/0 346/43/16/16/16/0 347/44/16/16/16/0 368/46/17/17/17/0 371/47/17/17/17/0 392/49/18/18/18/0 413/51/19/19/19/0 414/52/19/19/19/0 435/54/20/20/20/0 438/55/20/20/20/0 459/57/21/21/21/0 480/59/22/22/22/0 481/60/22/22/22/0 502/62/23/23/23/0 505/63/23/23/23/0 526/65/24/24/24/0 547/67/25/25/25/0 548/68/25/25/25/0 569/70/26/26/26/0 572/71/26/26/26/0 593/73/27/27/27/0 614/75/28/28/28/0 615/76/28/28/28/0 620/78/29/29/29/0 621/79/29/29/29/0 642/81/30/30/30/0 645/82/30/30/30/0 666/84/31/31/31/0',
  (
    'gfm',
    12,
    1,
  ): '0/1/0/0/0/0 20/3/1/1/1/0 21/4/1/1/1/0 41/6/2/2/2/0 44/7/2/2/2/0 64/9/3/3/3/0 84/11/4/4/4/0 85/12/4/4/4/0 105/14/5/5/5/0 108/15/5/5/5/0 128/17/6/6/6/0 148/19/7/7/7/0 149/20/7/7/7/0 169/22/8/8/8/0 172/23/8/8/8/0 192/25/9/9/9/0 212/27/10/10/10/0 213/28/10/10/10/0 234/30/11/11/11/0 237/31/11/11/11/0 258/33/12/12/12/0 280/35/13/13/13/0 281/36/13/13/13/0 302/38/14/14/14/0 305/39/14/14/14/0 326/41/15/15/15/0 347/43/16/16/16/0 348/44/16/16/16/0 369/46/17/17/17/0 372/47/17/17/17/0 393/49/18/18/18/0 414/51/19/19/19/0 415/52/19/19/19/0 436/54/20/20/20/0 439/55/20/20/20/0 460/57/21/21/21/0 481/59/22/22/22/0 482/60/22/22/22/0 503/62/23/23/23/0 506/63/23/23/23/0 527/65/24/24/24/0 548/67/25/25/25/0 549/68/25/25/25/0 570/70/26/26/26/0 573/71/26/26/26/0 594/73/27/27/27/0 615/75/28/28/28/0 616/76/28/28/28/0 637/78/29/29/29/0 640/79/29/29/29/0 661/81/30/30/30/0',
  (
    'gfm',
    12,
    2,
  ): '0/1/0/0/0/0 20/3/1/1/1/0 21/4/1/1/1/0 41/6/2/2/2/0 44/7/2/2/2/0 64/9/3/3/3/0 84/11/4/4/4/0 85/12/4/4/4/0 105/14/5/5/5/0 108/15/5/5/5/0 128/17/6/6/6/0 148/19/7/7/7/0 149/20/7/7/7/0 169/22/8/8/8/0 172/23/8/8/8/0 192/25/9/9/9/0 212/27/10/10/10/0 213/28/10/10/10/0 234/30/11/11/11/0 237/31/11/11/11/0 258/33/12/12/12/0 260/35/12/12/12/0 281/37/13/13/13/0 282/38/13/13/13/0 303/40/14/14/14/0 306/41/14/14/14/0 327/43/15/15/15/0 348/45/16/16/16/0 349/46/16/16/16/0 370/48/17/17/17/0 373/49/17/17/17/0 394/51/18/18/18/0 415/53/19/19/19/0 416/54/19/19/19/0 437/56/20/20/20/0 440/57/20/20/20/0 461/59/21/21/21/0 482/61/22/22/22/0 483/62/22/22/22/0 504/64/23/23/23/0 507/65/23/23/23/0 528/67/24/24/24/0 549/69/25/25/25/0 550/70/25/25/25/0 571/72/26/26/26/0 574/73/26/26/26/0 595/75/27/27/27/0 616/77/28/28/28/0 617/78/28/28/28/0 638/80/29/29/29/0 641/81/29/29/29/0 662/83/30/30/30/0',
  (
    'gfm',
    12,
    6,
  ): '0/1/0/0/0/0 20/3/1/1/1/0 21/4/1/1/1/0 41/6/2/2/2/0 44/7/2/2/2/0 64/9/3/3/3/0 84/11/4/4/4/0 85/12/4/4/4/0 105/14/5/5/5/0 108/15/5/5/5/0 128/17/6/6/6/0 148/19/7/7/7/0 149/20/7/7/7/0 169/22/8/8/8/0 172/23/8/8/8/0 192/25/9/9/9/0 212/27/10/10/10/0 213/28/10/10/10/0 234/30/11/11/11/0 237/31/11/11/11/0 258/33/12/12/12/0 263/35/13/13/13/0 264/36/13/13/13/0 285/38/14/14/14/0 286/39/14/14/14/0 307/41/15/15/15/0 310/42/15/15/15/0 331/44/16/16/16/0 352/46/17/17/17/0 353/47/17/17/17/0 374/49/18/18/18/0 377/50/18/18/18/0 398/52/19/19/19/0 419/54/20/20/20/0 420/55/20/20/20/0 441/57/21/21/21/0 444/58/21/21/21/0 465/60/22/22/22/0 486/62/23/23/23/0 487/63/23/23/23/0 508/65/24/24/24/0 511/66/24/24/24/0 532/68/25/25/25/0 553/70/26/26/26/0 554/71/26/26/26/0 575/73/27/27/27/0 578/74/27/27/27/0 599/76/28/28/28/0 620/78/29/29/29/0 621/79/29/29/29/0 642/81/30/30/30/0 645/82/30/30/30/0 666/84/31/31/31/0',
  (
    'gfm',
    20,
    1,
  ): '0/1/0/0/0/0 20/3/1/1/1/0 21/4/1/1/1/0 41/6/2/2/2/0 44/7/2/2/2/0 64/9/3/3/3/0 84/11/4/4/4/0 85/12/4/4/4/0 105/14/5/5/5/0 108/15/5/5/5/0 128/17/6/6/6/0 148/19/7/7/7/0 149/20/7/7/7/0 169/22/8/8/8/0 172/23/8/8/8/0 192/25/9/9/9/0 212/27/10/10/10/0 213/28/10/10/10/0 234/30/11/11/11/0 237/31/11/11/11/0 258/33/12/12/12/0 279/35/13/13/13/0 280/36/13/13/13/0 301/38/14/14/14/0 304/39/14/14/14/0 325/41/15/15/15/0 346/43/16/16/16/0 347/44/16/16/16/0 368/46/17/17/17/0 371/47/17/17/17/0 392/49/18/18/18/0 413/51/19/19/19/0 414/52/19/19/19/0 435/54/20/20/20/0 438/55/20/20/20/0 460/57/21/21/21/0 481/59/22/22/22/0 482/60/22/22/22/0 503/62/23/23/23/0 506/63/23/23/23/0 527/65/24/24/24/0 548/67/25/25/25/0 549/68/25/25/25/0 570/70/26/26/26/0 573/71/26/26/26/0 594/73/27/27/27/0 615/75/28/28/28/0 616/76/28/28/28/0 637/78/29/29/29/0 640/79/29/29/29/0 661/81/30/30/30/0',
  (
    'gfm',
    20,
    2,
  ): '0/1/0/0/0/0 20/3/1/1/1/0 21/4/1/1/1/0 41/6/2/2/2/0 44/7/2/2/2/0 64/9/3/3/3/0 84/11/4/4/4/0 85/12/4/4/4/0 105/14/5/5/5/0 108/15/5/5/5/0 128/17/6/6/6/0 148/19/7/7/7/0 149/20/7/7/7/0 169/22/8/8/8/0 172/23/8/8/8/0 192/25/9/9/9/0 212/27/10/10/10/0 213/28/10/10/10/0 234/30/11/11/11/0 237/31/11/11/11/0 258/33/12/12/12/0 279/35/13/13/13/0 280/36/13/13/13/0 301/38/14/14/14/0 304/39/14/14/14/0 325/41/15/15/15/0 346/43/16/16/16/0 347/44/16/16/16/0 368/46/17/17/17/0 371/47/17/17/17/0 392/49/18/18/18/0 413/51/19/19/19/0 414/52/19/19/19/0 435/54/20/20/20/0 438/55/20/20/20/0 440/57/20/20/20/0 461/59/21/21/21/0 482/61/22/22/22/0 483/62/22/22/22/0 504/64/23/23/23/0 507/65/23/23/23/0 528/67/24/24/24/0 549/69/25/25/25/0 550/70/25/25/25/0 571/72/26/26/26/0 574/73/26/26/26/0 595/75/27/27/27/0 616/77/28/28/28/0 617/78/28/28/28/0 638/80/29/29/29/0 641/81/29/29/29/0 662/83/30/30/30/0',
  (
    'gfm',
    20,
    6,
  ): '0/1/0/0/0/0 20/3/1/1/1/0 21/4/1/1/1/0 41/6/2/2/2/0 44/7/2/2/2/0 64/9/3/3/3/0 84/11/4/4/4/0 85/12/4/4/4/0 105/14/5/5/5/0 108/15/5/5/5/0 128/17/6/6/6/0 148/19/7/7/7/0 149/20/7/7/7/0 169/22/8/8/8/0 172/23/8/8/8/0 192/25/9/9/9/0 212/27/10/10/10/0 213/28/10/10/10/0 234/30/11/11/11/0 237/31/11/11/11/0 258/33/12/12/12/0 279/35/13/13/13/0 280/36/13/13/13/0 301/38/14/14/14/0 304/39/14/14/14/0 325/41/15/15/15/0 346/43/16/16/16/0 347/44/16/16/16/0 368/46/17/17/17/0 371/47/17/17/17/0 392/49/18/18/18/0 413/51/19/19/19/0 414/52/19/19/19/0 435/54/20/20/20/0 438/55/20/20/20/0 443/57/21/21/21/0 444/58/21/21/21/0 465/60/22/22/22/0 486/62/23/23/23/0 487/63/23/23/23/0 508/65/24/24/24/0 511/66/24/24/24/0 532/68/25/25/25/0 553/70/26/26/26/0 554/71/26/26/26/0 575/73/27/27/27/0 578/74/27/27/27/0 599/76/28/28/28/0 620/78/29/29/29/0 621/79/29/29/29/0 642/81/30/30/30/0 645/82/30/30/30/0 666/84/31/31/31/0',
  (
    'gfm',
    28,
    1,
  ): '0/1/0/0/0/0 20/3/1/1/1/0 21/4/1/1/1/0 41/6/2/2/2/0 44/7/2/2/2/0 64/9/3/3/3/0 84/11/4/4/4/0 85/12/4/4/4/0 105/14/5/5/5/0 108/15/5/5/5/0 128/17/6/6/6/0 148/19/7/7/7/0 149/20/7/7/7/0 169/22/8/8/8/0 172/23/8/8/8/0 192/25/9/9/9/0 212/27/10/10/10/0 213/28/10/10/10/0 234/30/11/11/11/0 237/31/11/11/11/0 258/33/12/12/12/0 279/35/13/13/13/0 280/36/13/13/13/0 301/38/14/14/14/0 304/39/14/14/14/0 325/41/15/15/15/0 346/43/16/16/16/0 347/44/16/16/16/0 368/46/17/17/17/0 371/47/17/17/17/0 392/49/18/18/18/0 413/51/19/19/19/0 414/52/19/19/19/0 435/54/20/20/20/0 438/55/20/20/20/0 459/57/21/21/21/0 480/59/22/22/22/0 481/60/22/22/22/0 502/62/23/23/23/0 505/63/23/23/23/0 526/65/24/24/24/0 547/67/25/25/25/0 548/68/25/25/25/0 569/70/26/26/26/0 572/71/26/26/26/0 593/73/27/27/27/0 614/75/28/28/28/0 615/76/28/28/28/0 637/78/29/29/29/0 640/79/29/29/29/0 661/81/30/30/30/0',
  (
    'gfm',
    28,
    2,
  ): '0/1/0/0/0/0 20/3/1/1/1/0 21/4/1/1/1/0 41/6/2/2/2/0 44/7/2/2/2/0 64/9/3/3/3/0 84/11/4/4/4/0 85/12/4/4/4/0 105/14/5/5/5/0 108/15/5/5/5/0 128/17/6/6/6/0 148/19/7/7/7/0 149/20/7/7/7/0 169/22/8/8/8/0 172/23/8/8/8/0 192/25/9/9/9/0 212/27/10/10/10/0 213/28/10/10/10/0 234/30/11/11/11/0 237/31/11/11/11/0 258/33/12/12/12/0 279/35/13/13/13/0 280/36/13/13/13/0 301/38/14/14/14/0 304/39/14/14/14/0 325/41/15/15/15/0 346/43/16/16/16/0 347/44/16/16/16/0 368/46/17/17/17/0 371/47/17/17/17/0 392/49/18/18/18/0 413/51/19/19/19/0 414/52/19/19/19/0 435/54/20/20/20/0 438/55/20/20/20/0 459/57/21/21/21/0 480/59/22/22/22/0 481/60/22/22/22/0 502/62/23/23/23/0 505/63/23/23/23/0 526/65/24/24/24/0 547/67/25/25/25/0 548/68/25/25/25/0 569/70/26/26/26/0 572/71/26/26/26/0 593/73/27/27/27/0 614/75/28/28/28/0 615/76/28/28/28/0 617/78/28/28/28/0 638/80/29/29/29/0 641/81/29/29/29/0 662/83/30/30/30/0',
  (
    'gfm',
    28,
    6,
  ): '0/1/0/0/0/0 20/3/1/1/1/0 21/4/1/1/1/0 41/6/2/2/2/0 44/7/2/2/2/0 64/9/3/3/3/0 84/11/4/4/4/0 85/12/4/4/4/0 105/14/5/5/5/0 108/15/5/5/5/0 128/17/6/6/6/0 148/19/7/7/7/0 149/20/7/7/7/0 169/22/8/8/8/0 172/23/8/8/8/0 192/25/9/9/9/0 212/27/10/10/10/0 213/28/10/10/10/0 234/30/11/11/11/0 237/31/11/11/11/0 258/33/12/12/12/0 279/35/13/13/13/0 280/36/13/13/13/0 301/38/14/14/14/0 304/39/14/14/14/0 325/41/15/15/15/0 346/43/16/16/16/0 347/44/16/16/16/0 368/46/17/17/17/0 371/47/17/17/17/0 392/49/18/18/18/0 413/51/19/19/19/0 414/52/19/19/19/0 435/54/20/20/20/0 438/55/20/20/20/0 459/57/21/21/21/0 480/59/22/22/22/0 481/60/22/22/22/0 502/62/23/23/23/0 505/63/23/23/23/0 526/65/24/24/24/0 547/67/25/25/25/0 548/68/25/25/25/0 569/70/26/26/26/0 572/71/26/26/26/0 593/73/27/27/27/0 614/75/28/28/28/0 615/76/28/28/28/0 620/78/29/29/29/0 621/79/29/29/29/0 642/81/30/30/30/0 645/82/30/30/30/0 666/84/31/31/31/0',
};

/// The tables a whole-text block parse records when it starts past the
/// document start (base offset 100, base line 3), where no document-start
/// record seeds the first blank run.
const Map<String, (String, String)> _pinnedBaseOffsetTables =
    <String, (String, String)>{
      'blank run of 4': (
        'a\n\n\n\n\nb\n',
        '100/3/0/0/0/0 103/5/0/1/0/0 106/8/0/1/0/0',
      ),
      'opens with two blank lines': (
        '\n\nfirst\n\nsecond\n',
        '100/3/0/0/0/0 102/5/0/0/0/0 109/7/0/1/0/0',
      ),
      'blank last line': (
        'x\n\ny\n\n',
        '100/3/0/0/0/0 103/5/0/1/0/0 106/7/0/2/0/0',
      ),
    };

const List<(String, MarkdownOptions)> _presets = <(String, MarkdownOptions)>[
  ('default', MarkdownOptions()),
  ('gfm', MarkdownOptions.gfm()),
];

/// One option set per HTML-container or definition-list extension, each on
/// top of GFM with the other three off, so the idle rules of each extension
/// are exercised on their own.
final List<(String, MarkdownOptions)> _singleExtensionPresets =
    <(String, MarkdownOptions)>[
      (
        'gfm + definitionLists',
        const MarkdownOptions.gfm().copyWith(definitionLists: true),
      ),
      (
        'gfm + detailsBlocks',
        const MarkdownOptions.gfm().copyWith(detailsBlocks: true),
      ),
      (
        'gfm + figureBlocks',
        const MarkdownOptions.gfm().copyWith(figureBlocks: true),
      ),
      (
        'gfm + alignedBlocks',
        const MarkdownOptions.gfm().copyWith(alignedBlocks: true),
      ),
    ];

/// Documents holding a construct of each extension that is still open, or
/// that closes later, so a resumable boundary inside it would be wrong.
const List<String> _unclosedContainerDocs = <String>[
  'intro\n\nTerm\n: definition one\n\n    indented body\n\n: definition two\n\nafter\n\ntail\n',
  'intro\n\n<details>\n<summary>Sum</summary>\n\ninside one\n\ninside two\n\nnever closed\n\ntail\n',
  'intro\n\n<details>\n\ninside\n\n</details>\n\nafter\n\ntail\n',
  'intro\n\n<figure>\n\nbody one\n\nbody two\n\n<figcaption>cap</figcaption>\n\n</figure>\n\nafter\n',
  'intro\n\n<figure>\n\nnever closed\n\nmore\n\ntail\n',
  'intro\n\n<div align="center">\n\ncentered one\n\ncentered two\n\n</div>\n\nafter\n',
  'intro\n\n<div align="right">\n\nnever closed\n\nmore\n\ntail\n',
];

/// Container documents for the outline oracle: each container kind holding
/// a heading, plus documents whose only headings sit in footnotes, in an
/// uncited footnote, or only inside nested containers.
const List<String> _outlineDocs = <String>[
  '# Top\n\n> ## Quoted\n\ntext\n',
  '# Top\n\n> [!NOTE]\n> ## In alert\n\ntext\n',
  '# Top\n\n- ## In bullet item\n- plain\n\ntext\n',
  '# Top\n\n1. ## In ordered item\n2. plain\n\ntext\n',
  '# Top\n\n- [ ] ## In task item\n\ntext\n',
  '# Top\n\n<details>\n<summary>S</summary>\n\n## In details\n\n</details>\n\ntext\n',
  '# Top\n\n<div align="center">\n\n## In aligned\n\n</div>\n\ntext\n',
  '# Top\n\n<figure>\n\n## In figure\n\n</figure>\n\ntext\n',
  '# Top\n\nTerm\n: definition\n\n    ## In definition body\n\ntext\n',
  '# Top\n\nSee[^a].\n\n[^a]: note\n\n    ## In cited footnote\n',
  '# Top\n\ntext\n\n[^u]: note\n\n    ## In uncited footnote\n',
  '# Top\n\n> - > ## Deeply nested\n\ntext\n',
  '> ## Only nested one\n\n- ## Only nested two\n',
  'Ref[^f].\n\n[^f]: body\n\n    # Only in a footnote\n',
  'text\n\n[^g]: body\n\n    # Only in an uncited footnote\n',
  '# A\n\n## B\n\n### C\n\nplain\n',
];

void _expectOutlineMatchesOracle(MarkdownDocument doc, String label) {
  final List<MarkdownOutlineItem> expected = referenceOutline(
    doc.blocks,
    options: doc.options,
  );
  expect(
    collectOutlineFromBlocks(doc.blocks, options: doc.options),
    equals(expected),
    reason: '$label: collectOutlineFromBlocks',
  );
  expect(doc.outline, equals(expected), reason: '$label: document.outline');
}

void main() {
  group(
    'Boundary tables at blank runs, blank-line forms and document starts',
    () {
      for (final (String preset, MarkdownOptions options) in _presets) {
        final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
        for (final MapEntry<String, String> c in _tableCases.entries) {
          test('$preset: ${c.key}', () {
            // Mutation: record every blank line of a run, drop the record at
            // the line after a blank run, treat the first body line as not
            // after a blank line, or skip the definition-list update for a
            // block closed while a definition list is open.
            expect(
              _records(engine.parse(c.value)),
              equals(_pinnedTables[(preset, c.key)]),
            );
          });
        }
      }

      for (final MapEntry<String, (String, String)> c
          in _pinnedBaseOffsetTables.entries) {
        test('a block parse past the document start: ${c.key}', () {
          // Mutation: record a line at its offset in the slice instead of its
          // document offset.
          final Phase1Result r = parseBlocks(
            c.value.$1,
            const MarkdownOptions(),
            baseOffset: 100,
            baseLine: 3,
          );
          expect(_tableRecords(r.resumableBoundaries!), equals(c.value.$2));
        });
      }

      test(
        'a slice reparsed from a boundary past the document start keeps its recorded table',
        () {
          // Mutation: compute the previous line's blankness from the slice
          // start instead of the line before, or drop the base offset from a
          // slice record's offset.
          final StringBuffer sb = StringBuffer();
          for (int i = 0; i < 30; i++) {
            sb.write('Paragraph $i words.\n');
            sb.write(i % 3 == 0 ? '\n\n' : (i % 3 == 1 ? '\n \t\n' : '\n'));
          }
          final String base = sb.toString();
          for (final (String preset, MarkdownOptions options) in _presets) {
            final MarkdownEngine engine = MarkdownEngine(
              defaultOptions: options,
            );
            final IncrementalMarkdownParser parser = IncrementalMarkdownParser(
              engine: engine,
            );
            final MarkdownDocument prev = engine.parse(base);
            for (final int para in <int>[12, 20, 28]) {
              final int at = base.indexOf('Paragraph $para');
              for (final String insert in <String>['x', '\n\n', 'new\n\n\n']) {
                final String next =
                    base.substring(0, at) + insert + base.substring(at);
                final IncrementalParseResult res = parser.parseIncremental(
                  next,
                  previousDocument: prev,
                  editStartOffset: at,
                  editOldEndOffset: at,
                  editNewEndOffset: at + insert.length,
                );
                final String label =
                    '$preset at paragraph $para, insert ${insert.length}';
                expect(res.reusedBlockCount, greaterThan(0), reason: label);
                expect(
                  res.document.toHtml(),
                  equals(engine.parse(next).toHtml()),
                  reason: label,
                );
                expect(
                  _records(res.document),
                  equals(_pinnedSliceTables[(preset, para, insert.length)]),
                  reason: label,
                );
              }
            }
          }
        },
      );
    },
  );

  group('Convergence-loop records at the start and end of input', () {
    for (final (String preset, MarkdownOptions options) in _presets) {
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      final IncrementalMarkdownParser parser = IncrementalMarkdownParser(
        engine: engine,
      );

      test(
        '$preset: a last blank line without a newline records no end-of-input boundary',
        () {
          // Mutation: take the end-of-input after-blank state from the last
          // line's blankness alone, without checking that it ends in a
          // newline.
          final IncrementalParseResult first = parser.parseIncremental(
            'x y\n ',
            previousDocument: engine.parse('x y\n\t'),
            editStartOffset: 4,
            editOldEndOffset: 5,
            editNewEndOffset: 5,
          );
          expect(_records(first.document), equals('0/1/0/0/0/0'));
          final IncrementalParseResult second = parser.parseIncremental(
            'x y\n z',
            previousResult: first,
            editStartOffset: 5,
            editOldEndOffset: 5,
            editNewEndOffset: 6,
          );
          expect(
            second.document.toHtml(),
            equals(engine.parse('x y\n z').toHtml()),
          );
        },
      );

      test(
        '$preset: a blank first line of the document starts a run that already holds the document-start record',
        () {
          // Mutation: leave the blank run unmarked after the document-start
          // record in the convergence loop, so the next blank line records.
          final IncrementalParseResult res = parser.parseIncremental(
            ' \n\nfoo',
            previousDocument: engine.parse('\n\nfoo'),
            editStartOffset: 0,
            editOldEndOffset: 0,
            editNewEndOffset: 1,
          );
          expect(_records(res.document), equals('0/1/0/0/0/0 3/3/0/0/0/0'));
        },
      );
    }
  });

  group('Routing around unclosed containers with one extension on', () {
    for (final (String preset, MarkdownOptions options)
        in _singleExtensionPresets) {
      test(
        '$preset: edits before, inside and after each container match a full parse',
        () {
          // Mutation: leave one extension out of the finalize-hook switch, so
          // its container state never blocks a boundary inside it.
          final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
          final IncrementalMarkdownParser parser = IncrementalMarkdownParser(
            engine: engine,
          );
          for (final String doc in _unclosedContainerDocs) {
            final MarkdownDocument prev = engine.parse(doc);
            final List<int> offsets = <int>[
              doc.indexOf('intro') + 2,
              doc.length ~/ 2,
              doc.lastIndexOf('\n\n') + 1,
              doc.length,
            ];
            for (final int at in offsets) {
              for (final String insert in <String>['z', '\n\nnew\n\n', '\n']) {
                final String next =
                    doc.substring(0, at) + insert + doc.substring(at);
                final MarkdownDocument full = engine.parse(next);
                final IncrementalParseResult res = parser.parseIncremental(
                  next,
                  previousDocument: prev,
                  editStartOffset: at,
                  editOldEndOffset: at,
                  editNewEndOffset: at + insert.length,
                );
                final String label = '$preset doc ${doc.hashCode} at $at';
                expect(
                  res.document.toHtml(),
                  equals(full.toHtml()),
                  reason: label,
                );
                expect(
                  res.document.outline,
                  equals(full.outline),
                  reason: label,
                );
                expect(
                  res.reparsedBlockCount + res.reusedBlockCount,
                  greaterThan(0),
                  reason: label,
                );
              }
            }
          }
        },
      );
    }
  });

  group('Outline against the unpruned reference walk', () {
    test(
      'fresh, shifted and double-shifted documents over every container kind',
      () {
        // Mutation: drop the child-delta shift from the outline walk, skip
        // footnote bodies in the heading count, or accept a top-level scan
        // that found at least, not exactly, the counted headings.
        for (final (String preset, MarkdownOptions options)
            in <(String, MarkdownOptions)>[
              ..._presets,
              ..._singleExtensionPresets,
            ]) {
          final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
          final IncrementalMarkdownParser parser = IncrementalMarkdownParser(
            engine: engine,
          );
          for (final String doc in _outlineDocs) {
            final MarkdownDocument fresh = engine.parse(doc);
            _expectOutlineMatchesOracle(fresh, '$preset fresh');
            final MarkdownDocument shifted = parser
                .parseIncremental(
                  'Lead.\n\n$doc',
                  previousDocument: fresh,
                  editStartOffset: 0,
                  editOldEndOffset: 0,
                  editNewEndOffset: 7,
                )
                .document;
            _expectOutlineMatchesOracle(shifted, '$preset shifted');
            final MarkdownDocument twice = parser
                .parseIncremental(
                  'Lead.\n\nMore lead.\n\n$doc',
                  previousDocument: shifted,
                  editStartOffset: 7,
                  editOldEndOffset: 7,
                  editNewEndOffset: 19,
                )
                .document;
            _expectOutlineMatchesOracle(twice, '$preset double-shifted');
            expect(
              twice.outline,
              equals(engine.parse('Lead.\n\nMore lead.\n\n$doc').outline),
              reason: '$preset double-shifted against a full parse',
            );
          }
        }
      },
    );

    test('a 500-blockquote document of depth 6 matches the reference walk', () {
      final StringBuffer sb = StringBuffer('# Title\n\n');
      for (int i = 0; i < 500; i++) {
        sb.write('> > > > > > line $i\n\n');
      }
      sb.write('> > ## Nested heading\n');
      for (final (String preset, MarkdownOptions options) in _presets) {
        _expectOutlineMatchesOracle(
          MarkdownEngine(defaultOptions: options).parse(sb.toString()),
          '$preset deep quotes',
        );
      }
    });
  });

  group('Top-level finalize work during boundary recording', () {
    test('a K56 parse makes no definition-list or HTML-container updates', () {
      // Mutation: call the update for every top-level block closed while
      // recording, as a parse with these extensions on did before narrowing.
      final k56 = buildK56DocumentFixture();
      for (final String source in <String>[k56.baseSource, k56.editedSource]) {
        TopLevelFinalizeProbe.calls = 0;
        final Phase1Result r = parseBlocks(source, const MarkdownOptions());
        expect(r.resumableBoundaries, isNotNull);
        expect(TopLevelFinalizeProbe.calls, 0);
      }
    });

    test(
      'a mixed document updates once per starter paragraph, HTML block and block closed in a definition list',
      () {
        // Mutation: drop the HTML-block term, the open-definition-list term,
        // or the starter-paragraph term from the call condition.
        const String source =
            '# Title\n'
            '\n'
            'Plain paragraph.\n'
            '\n'
            'Term\n'
            ': Definition one\n'
            '\n'
            ': Definition two\n'
            '\n'
            '    indented code\n'
            '\n'
            'Next paragraph.\n'
            '\n'
            '<div>\n'
            'html\n'
            '</div>\n'
            '\n'
            '<details>\n'
            '<summary>S</summary>\n'
            '\n'
            'Body\n'
            '\n'
            '</details>\n'
            '\n'
            'Final paragraph.\n';
        // One starter paragraph (`Term`), three HTML blocks (`<div>`,
        // `<details>` with its summary, `</details>`), and three blocks closed
        // while the definition list is open (`: Definition two`, the indented
        // code, `Next paragraph.`). The heading, the first and last plain
        // paragraphs and `Body` close with no definition list open.
        const int starterParagraphs = 1;
        const int htmlBlocks = 3;
        const int closedInDefinitionList = 3;
        TopLevelFinalizeProbe.calls = 0;
        parseBlocks(source, const MarkdownOptions());
        expect(
          TopLevelFinalizeProbe.calls,
          starterParagraphs + htmlBlocks + closedInDefinitionList,
        );
        TopLevelFinalizeProbe.calls = 0;
        parseBlocks(source, const MarkdownOptions(), recordBoundaries: false);
        expect(TopLevelFinalizeProbe.calls, 0);
      },
    );
  });

  group('Split-group upkeep without resolveHtml', () {
    // A document with headings a slug pass renames, raw HTML inside
    // paragraphs and a footnote: the shapes whose blocks a parse or an edit
    // rebuilds, and the raw tags a resolution under resolveHtml splits.
    const String source =
        '# Title\n'
        '\n'
        'Intro <b>bold\n'
        '\n'
        'text</b> after.\n'
        '\n'
        '# Title\n'
        '\n'
        'Body paragraph one.\n'
        '\n'
        'Body <div>inner</div> paragraph two.\n'
        '\n'
        '## Section\n'
        '\n'
        'Last paragraph.\n';
    const String withFootnote = '$source\nSee[^n].\n\n[^n]: A note.\n';

    ({String next, int start, int oldEnd, int newEnd}) replace(
      String text,
      String from,
      String to,
    ) {
      final int at = text.indexOf(from);
      return (
        next: text.replaceRange(at, at + from.length, to),
        start: at,
        oldEnd: at + from.length,
        newEnd: at + to.length,
      );
    }

    for (final (String preset, MarkdownOptions options)
        in <(String, MarkdownOptions)>[
          ('default', const MarkdownOptions()),
          ('gfm', const MarkdownOptions.gfm()),
          ('extended', const MarkdownOptions.extended()),
        ]) {
      // Only a resolution under resolveHtml records a split group, so a
      // document without it carries none from one block list to the next.
      // Mutation: carry the split groups in a document's creation whatever
      // its options (red: every parse and edit looks up its rebuilt
      // blocks).
      test('$preset: a parse and its edits look up no split group', () {
        expect(options.resolveHtml, isFalse);
        final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
        final IncrementalMarkdownParser parser = IncrementalMarkdownParser(
          engine: engine,
        );
        for (final String text in <String>[source, withFootnote]) {
          final (MarkdownDocument doc, int parsed) = countFoldSplitGroupLookups(
            () => engine.parse(text),
          );
          expect(parsed, 0, reason: '$preset parse');
          expect(doc.outline, isNotEmpty);
          for (final (String from, String to) in <(String, String)>[
            ('Body paragraph one.', 'Body paragraph *one* edited.'),
            ('## Section', '## Renamed section'),
            ('Last paragraph.', '# Title\n\nLast paragraph.'),
          ]) {
            final edit = replace(text, from, to);
            final (
              IncrementalParseResult result,
              int edited,
            ) = countFoldSplitGroupLookups(
              () => parser.parseIncremental(
                edit.next,
                previousDocument: doc,
                editStartOffset: edit.start,
                editOldEndOffset: edit.oldEnd,
                editNewEndOffset: edit.newEnd,
              ),
            );
            expect(edited, 0, reason: '$preset edit "$from"');
            expect(
              result.document.toHtml(),
              engine.parse(edit.next).toHtml(),
              reason: '$preset edit "$from"',
            );
          }
        }
      });

      // An edit whose previous document was parsed under other options is a
      // full reparse whose blocks are reconciled with the previous
      // document's, and the document the reconciled blocks make stands for
      // a Markdown layer only under resolveHtml.
      // Mutation: write the reconciled blocks back into a Markdown layer
      // whatever the options (red: the reparse looks up every block the
      // reconciliation rebuilt).
      test('$preset: a full reparse looks up no split group', () {
        expect(options.resolveHtml, isFalse);
        final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
        final IncrementalMarkdownParser parser = IncrementalMarkdownParser(
          engine: engine,
        );
        final MarkdownOptions previousOptions =
            options == const MarkdownOptions()
            ? const MarkdownOptions.gfm()
            : const MarkdownOptions();
        final MarkdownDocument previous = MarkdownEngine(
          defaultOptions: previousOptions,
        ).parse(withFootnote);
        for (final (String from, String to) in <(String, String)>[
          ('Body paragraph one.', 'Body paragraph *one* edited.'),
          ('## Section', '## Renamed section'),
          ('[^n]: A note.', '[^n]: A rewritten note.'),
        ]) {
          final edit = replace(withFootnote, from, to);
          final (
            IncrementalParseResult result,
            int lookups,
          ) = countFoldSplitGroupLookups(
            () => parser.parseIncremental(
              edit.next,
              previousDocument: previous,
              options: options,
              editStartOffset: edit.start,
              editOldEndOffset: edit.oldEnd,
              editNewEndOffset: edit.newEnd,
            ),
          );
          expect(fellBackToFullParse(result), isTrue);
          expect(lookups, 0, reason: '$preset reparse "$from"');
          expect(
            result.document.toHtml(),
            engine.parse(edit.next).toHtml(),
            reason: '$preset reparse "$from"',
          );
        }
      });
    }

    // The counter's positive control: under resolveHtml, in a document whose
    // raw tags all close in their own block, a heading edit rebuilds the
    // headings for their slugs, and the rebuilt blocks carry the split
    // groups recorded on the blocks they stand for.
    test('github: a heading edit looks up the blocks it rebuilt', () {
      const MarkdownOptions options = MarkdownOptions.github();
      final MarkdownEngine engine = MarkdownEngine(defaultOptions: options);
      final IncrementalMarkdownParser parser = IncrementalMarkdownParser(
        engine: engine,
      );
      final String text = source.replaceFirst('bold\n\ntext', 'bold text');
      expect(text, isNot(source));
      final MarkdownDocument doc = engine.parse(text);
      expect(doc.outline, isNotEmpty);
      final edit = replace(text, '## Section', '# Title');
      final (
        IncrementalParseResult result,
        int edited,
      ) = countFoldSplitGroupLookups(
        () => parser.parseIncremental(
          edit.next,
          previousDocument: doc,
          editStartOffset: edit.start,
          editOldEndOffset: edit.oldEnd,
          editNewEndOffset: edit.newEnd,
        ),
      );
      expect(edited, greaterThan(0));
      expect(result.document.toHtml(), engine.parse(edit.next).toHtml());
    });
  });
}
