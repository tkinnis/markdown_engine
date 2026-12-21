---
title: Markdown showcase
version: 3
tags: [markdown, showcase]
author:
  name: Test Author
  roles:
    - writer
    - reviewer
published: true
ratio: 0.75
---

# Markdown showcase

Every construct `markdown_engine` parses and `markdown_engine_flutter` draws, alone and in combination. It is both a tour of what is supported and the document the rendering audit draws, so each section says what the construct should look like where that is not obvious.

The document is written for GitHub's preset with the engine's extensions switched on:

```dart
final MarkdownOptions options = const MarkdownOptions.github().copyWith(
  definitionLists: true,
  highlight: true,
  subscript: true,
  superscript: true,
  smartPunctuation: true,
  explicitHeadingIds: true,
  abbreviations: true,
  mathSyntax: MarkdownMathSyntax.both,
  alertPlacement: MarkdownAlertPlacement.anyDepth,
  emojiSet: MarkdownEmojiSet.gemojiPlusCompact,
  htmlTagSet: MarkdownHtmlTagSet.engine,
);
```

A construct that needs one of these options names it; GitHub, which has none of them, reads that syntax as the [option reference](API_MANUAL.md#complete-option-reference) describes. Where the engine draws a construct in its own style or reads it differently from GitHub, the section links to [the differences](API_MANUAL.md#differences-from-github), which also name the theme setting that draws GitHub's look. The frontmatter above draws as a card of its fields.

## 1. Headings

# ATX heading 1
## ATX heading 2
### ATX heading 3
#### ATX heading 4
##### ATX heading 5
###### ATX heading 6

Setext heading 1
================

Setext heading 2
----------------

### Heading with <kbd>K</kbd>, a footnote[^heading] and<br>a break

### Heading with an image ![Blue](showcase/blue.png)

Setext heading
over two lines
--------------

### Heading with `code`, *emphasis*, **strong**, a [link](https://example.org) and :rocket:

### Heading with an explicit id {#custom-id}

The heading above takes the id `custom-id` and does not show `{#custom-id}` (`explicitHeadingIds`).

### Closing hashes are not shown ###

#### A very long heading that has to wrap onto a second line at a narrow width because it keeps going and going

####### Seven hashes is a paragraph, not a heading

\# An escaped hash is a paragraph

Headings are drawn in the engine's style ([differences](API_MANUAL.md#differences-from-github)).

## 2. Paragraphs, breaks and rules

A paragraph with a soft
line break, which renders as a space.

A hard break with two trailing spaces  
and one with a backslash\
and an HTML break<br>in the middle of a line.

    An indented line is a code block.

Thematic breaks in three forms:

---

***

___

The rules and the space between blocks are drawn in the engine's style ([differences](API_MANUAL.md#differences-from-github)).

## 3. Inline formatting

*Emphasis* and _emphasis_, **strong** and __strong__, ***both*** and ___both___, ~~strikethrough~~, ==highlight== (`highlight`), H~2~O (`subscript`) and x^2^ (`superscript`), `inline code`, `` code with ` backtick ``, and a mix: **bold with *nested emphasis* and `code` inside**.

Intra-word: snake_case_name stays literal, but intra*word*emphasis works. Unicode: café, naïve, Ελληνικά, Русский, 日本語のテキスト, 한국어, emoji 👍🏽 🇳🇿 👩‍💻.

Smart punctuation (`smartPunctuation`): "double quotes", 'single quotes', it's, an en dash -- and an em dash --- and an ellipsis...

Escapes: \*not emphasis\*, \_not\_, \`not code\`, \[not a link\], \# \> \- \+ \! \| \\ and entities &amp; &lt; &gt; &copy; &nbsp;x &#35; &#x1F600; &unknownentity;

A very long unbroken token that must wrap or scroll without overflowing the page: https://example.org/a/very/long/path/that/keeps/going/and/going/without/any/spaces/to/break/on/at/all/0123456789/abcdefghijklmnopqrstuvwxyz

AVeryLongWordWithoutAnyBreakOpportunityAVeryLongWordWithoutAnyBreakOpportunityAVeryLongWordWithoutAnyBreakOpportunity

Literal inside code: `:tada: -- "quotes" ... HTML ==no mark== H~2~O x^2^`. No emoji, smart punctuation, abbreviation, mark, subscript or superscript applies inside a code span.

A long code span wraps inside the column rather than widening the page: `an_extremely_long_identifier_without_any_break_opportunity_at_all_0123456789_abcdefghij`.

A tab inside a code span advances to the next eight-column stop: `name	value`.

Crossings: ==a [link in a mark](https://example.org)==, ~~==struck mark==~~, ==~~marked strike~~==, x^2*k*^, Ca^2+^, [<kbd>Ctrl</kbd> in a link](https://example.org), **bold with a hard\
break**, [link with a soft
break](https://example.org), and ***strong emphasis with `code`***. `x^2*k*^` is a superscript holding emphasis and `Ca^2+^` a superscript `2+` (`superscript`, read as Pandoc reads `^…^`). A spaced pair is not a script: ~a struck phrase~ is struck through, and H~2~O holds a subscript.

## 4. Links

Inline [link](https://example.org), [link with title](https://example.org "The title"), reference [full][ref], [collapsed][], [shortcut], autolink <https://example.org/auto>, email autolink <someone@example.org>, bare www.example.org and https://example.org/bare extended autolinks, a [relative link](../README.md), a [fragment link](#5-lists), a link to [the custom heading id](#custom-id), and [**bold link text** with `code`](https://example.org).

A link with an image inside: [![logo](showcase/blue.png)](https://example.org).

An unresolved [reference][missing] stays as text.

[ref]: https://example.org/ref "Reference title"
[collapsed]: https://example.org/collapsed
[shortcut]: https://example.org/shortcut

Autolink edges: (https://example.org/paren). www.example.org/a_b_ and https://example.org/path), end. The closing parenthesis, the full stop and the trailing underscore stay outside each link.

A reference image ![Reference image][blue] and a [reference link to it][blue].

[blue]: showcase/blue.png "Reference title"

## 5. Lists

- Bullet one
- Bullet two with a long line that wraps onto the next line at a narrow width so the hanging indent can be checked
  - Nested bullet
    - Third level
      - Fourth level
- Bullet three

* Star bullets
+ Plus bullets start a new list

1. First
2. Second
3. Third
   1. Nested ordered
   2. Second nested

7. A list starting at seven
8. Eight
9. Nine
10. Ten, which widens the marker column
11. Eleven

1) Parenthesis delimiters
2) Second

- Loose list item one

- Loose list item two, with a second paragraph:

  The second paragraph of item two.

- Item with a code block:

  ```dart
  void main() => print('in a list');
  ```

- Item with a quote:

  > Quoted inside a list item.

- [ ] Task to do
- [x] Task done
- [ ] Task with **formatting** and a [link](https://example.org)
  - [x] Nested done task
  - [ ] Nested open task

Ordered task items (`gfmTaskLists`):

1. [ ] Ordered open task
2. [x] Ordered done task, long enough to wrap at a narrow width so the text lines up after the checkbox
3. [ ] `code` first, then [a link](https://example.org)

A start of seven digits widens the marker column:

1234567. Seven digits
1234568. Next

Nine digits is the most CommonMark reads as a start:

123456789. Nine digits

1234567890. Ten digits is a paragraph, not a list item.

An empty item, then items that open with a heading and with a fence:

-
- The item above is empty.

* # A heading opening a list item
* ```text
  A fence opening a list item
  ```

Ordered lists inside ordered lists and bullets:

1. Ordered
   1. Ordered in ordered
      1. Third level
   - Bullet in ordered
     1. Ordered in a bullet

A bullet list nested eleven levels; the eleventh level draws as an item of the tenth list, as GitHub draws it:

- 1
  - 2
    - 3
      - 4
        - 5
          - 6
            - 7
              - 8
                - 9
                  - 10
                    - 11

List markers are drawn in the engine's style ([differences](API_MANUAL.md#differences-from-github)).

## 6. Block quotes and alerts

> A block quote with **formatting**.
>
> A second paragraph in the quote.
>
> > A nested quote.
> >
> > > Three levels deep.

> A quote holding a list:
>
> 1. One
> 2. Two
>
> and code:
>
> ```text
> quoted code
> ```

> [!NOTE]
> A note alert.

> [!TIP]
> A tip alert with a list:
> - one
> - two

> [!IMPORTANT]
> An important alert with `code` and a [link](https://example.org).

> [!WARNING]
> A warning alert.
>
> With a second paragraph.

> [!CAUTION]
> A caution alert with a table:
>
> | A | B |
> |---|---|
> | 1 | 2 |

- A list item holding an alert (`alertPlacement: anyDepth`):

  > [!NOTE]
  > Nested in a list.

> [!NOTE]
> An alert holding display math, code, a diagram, a wide table and an image ![Gradient](showcase/gradient.png):
>
> $$
> \sum_{k=1}^{n} k = \frac{n(n+1)}{2}
> $$
>
> ```dart
> void main() {}
> ```
>
> ```mermaid
> flowchart LR
>   N[Alert] --> D[Diagram]
> ```
>
> | Wide | Table | Inside | An | Alert | That | Must | Scroll |
> |---|---|---|---|---|---|---|---|
> | aaaaaaaa | bbbbbbbb | cccccccc | dddddddd | eeeeeeee | ffffffff | gggggggg | hhhhhhhh |

> A quote holding a diagram:
>
> ```mermaid
> flowchart LR
>   Q[Quote] --> D[Diagram]
> ```

- A list item holding display math and a diagram:

  $$
  a^2 + b^2 = c^2
  $$

  ```mermaid
  flowchart LR
    A[One] --> B[Two] --> C[Three] --> D[Four] --> E[Five] --> F[Six]
  ```

- A list item holding a table:

  | A | B |
  |---|---|
  | 1 | 2 |

Alerts and block quotes are drawn in the engine's style ([differences](API_MANUAL.md#differences-from-github)).

## 7. Tables

| Left | Center | Right | Default |
|:-----|:------:|------:|---------|
| a | b | c | d |
| longer cell text | `code` | **bold** | [link](https://example.org) |
| escaped \| pipe | :tada: | 1,234.56 | ~~struck~~ |
| | empty first cell | | |

Markdown inside cells, in the header row and the body:

| **Bold header** | *Em header* | `code header` | [Link header](https://example.org) | ~~Struck~~ | $x^2$ | :tada: | <b>HTML</b> |
|---|---|---|---|---|---|---|---|
| **bold** | *em* | `a \| b` | ![Blue](showcase/blue.png) | <kbd>K</kbd> | line one<br>line two | ==mark== | H~2~O |
| ***both*** | [**bold link**](https://example.org) | `` ` `` | <https://example.org> | <sub>sub</sub> | \(y_1\) | 👍🏽 | <a href="https://example.org">HTML link</a> |

An HTML table whose cells hold Markdown: on the line of an opening tag it stays literal, and after a blank line inside the cell it is Markdown, drawn inside the cell:

<table>
<tr><th>**literal on the tag's line**</th><th>Second header</th></tr>
<tr>
<td>

**Bold** paragraph inside the cell, with a list:

- one
- two

</td>
<td>

```text
code inside a cell
```

</td>
</tr>
</table>

A wide table that must scroll sideways, with a scrollbar:

| Column 1 | Column 2 | Column 3 | Column 4 | Column 5 | Column 6 | Column 7 | Column 8 | Column 9 | Column 10 | Column 11 | Column 12 |
|---|---|---|---|---|---|---|---|---|---|---|---|
| value one | value two | value three | value four | value five | value six | value seven | value eight | value nine | value ten | value eleven | value twelve |
| a much longer cell that keeps going | b | c | d | e | f | g | h | i | j | k | l |

Math, a footnote, long code and an image in cells. A `|` inside a cell is escaped, inside math too:

| Math with escaped pipes | Footnote | Long code | Image |
|---|---|---|---|
| $\|x\| + \|y\|$ | note[^cell] | `an_extremely_long_identifier_without_any_break_opportunity_at_all_0123456789` | ![Gradient](showcase/gradient.png) |

An unescaped `|` ends the cell, inside math too, so this cell holds only `$`:

| Unescaped pipe in math |
|---|
| $|x|$ |

A table with a header row only:

| Only | Header |
|------|--------|

A table cell with a very long word:

| x |
|---|
| Supercalifragilisticexpialidocious-and-then-some-more-text-without-spaces |

An HTML table whose cells span rows and columns. The last row spans five columns, so the table is five columns wide and the shorter rows end early, as a browser draws it:

<table>
  <tr><th rowspan="3">Tall</th><th colspan="2">Wide</th><th>Last</th></tr>
  <tr><td rowspan="2" colspan="2">Both spans</td><td>c</td></tr>
  <tr><td>d</td></tr>
  <tr><td>e</td><td colspan="3">Spans the last three columns</td></tr>
  <tr><td colspan="5">Spans five columns</td></tr>
</table>

## 8. Code

```dart
// Dart with syntax highlighting.
class Greeter {
  const Greeter(this.name);
  final String name;
  String greet() => 'Hello, $name!';
}
```

```python
def fib(n: int) -> int:
    return n if n < 2 else fib(n - 1) + fib(n - 2)
```

```json
{"name": "example", "version": [0, 3, 0], "nested": {"ok": true, "value": null}}
```

```diff
- removed line
+ added line
  unchanged line
```

```bash
echo "shell" | grep -c shell && exit 0
```

```unknownlang
A fence with an unknown language.
```

```
A fence with no language.
```

~~~
A tilde fence holding ``` backticks.
~~~

````markdown
A four-backtick fence holding a three-backtick fence:
```js
console.log('inner');
```
````

```dart title="main.dart"
void main() {}
```

```js {1,3}
const a = 1;
```

Language aliases a highlighter resolves (`sh`, `yml`, `ts`):

```sh
echo alias
```

```yml
key: value
```

```ts
const n: number = 1;
```

The language is the info string's first word; the rest (`title="main.dart"`, `{1,3}`) is not drawn.

Tabs stop every eight columns:

```text
name	value	note
a	bb	ccc
```

Code blocks are drawn in the engine's style ([differences](API_MANUAL.md#differences-from-github)).

```text
A code line that is far too long to fit in the view and must scroll sideways rather than wrap or be clipped: 0123456789 0123456789 0123456789 0123456789 0123456789
	A line starting with a tab.
```

## 9. Images

A local image: ![Gradient](showcase/gradient.png)

A local image with a title: ![Blue box](showcase/blue.png "A title")

A data image: ![Data image](data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAADAAAAAYCAIAAAAzn+mLAAAAMElEQVR4nO3OQQ0AMAgEMJSgGcebC45Hkwpo9bxTKj4QEhISSg+EhISE0gMhIaFlH3fYiurU3cTAAAAAAElFTkSuQmCC)

A missing local image: ![Missing image alt text](showcase/does-not-exist.png)

A remote image: ![Remote image](https://upload.wikimedia.org/wikipedia/commons/4/47/PNG_transparency_demonstration_1.png)

An HTML image with a width: <img src="showcase/gradient.png" width="120" alt="Sized">

An HTML image at half width: <img src="showcase/gradient.png" width="50%" alt="Half width">

<p align="center"><img src="showcase/blue.png" alt="Centred image"></p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="showcase/blue.png">
  <img alt="Picture element" src="showcase/gradient.png">
</picture>

A local SVG image: ![Vector shape](showcase/shape.svg)

<img src="showcase/blue.png" align="left" alt="Floated left"> Text beside a left-aligned image wraps around it, as a browser draws it. At a narrow width the lines beside the image are shorter, and once the text passes the image's lower edge it runs the full width of the column again.

<img src="showcase/gradient.png" align="right" alt="Floated right on its own line">

A right-aligned image written on its own line floats into the paragraph after it, which wraps around it on the left ([floating images](API_MANUAL.md#floating-images)).

Local, SVG and remote images draw as the image settings allow, and an image is not a link ([differences](API_MANUAL.md#differences-from-github)).

## 10. HTML

<details>
<summary>A closed disclosure with <b>formatting</b></summary>

Hidden content with a list:

- one
- two

</details>

<details open>
<summary>An open disclosure</summary>

Visible content, with a nested disclosure:

<details>
<summary>Nested</summary>

Nested content.

</details>

</details>

<details open>
<summary>Details with <code>code</code>, <kbd>K</kbd>, <b>bold</b> and a <a href="https://example.org">link</a> in the summary</summary>

A table, a code block and a diagram inside a disclosure:

| A | B |
|---|---|
| 1 | 2 |

```text
code in a disclosure
```

```mermaid
pie title In a disclosure
  "A" : 60
  "B" : 40
```

</details>

<details>
<summary>A closed disclosure holding a jump target</summary>

### A heading inside a closed disclosure

Section 17 links here; following the link opens this disclosure.

</details>

Three nested keys: <kbd><kbd><kbd>K</kbd> inner</kbd> outer</kbd>, and <a name="named-anchor"></a>a named anchor.

<div align="center">

**A centred block** with a [link](https://example.org).

</div>

<div align="right">Right-aligned text.</div>

<center>Centre tag text.</center>

<figure>
  <img src="showcase/blue.png" alt="Figure image">
  <figcaption>A caption written last.</figcaption>
</figure>

<figure>
  <figcaption>A caption written <b>first</b>, with a <a href="https://example.org">link</a></figcaption>
  <img src="showcase/gradient.png" alt="Figure with the caption first">
</figure>

<figure>
  <img src="showcase/blue.png" alt="Before the caption">
  <figcaption>A caption written between two images.</figcaption>
  <img src="showcase/gradient.png" alt="After the caption">
</figure>

<figure>
  <img src="showcase/blue.png" alt="Figure without a caption">
</figure>

<figure>

![Markdown image in a figure](showcase/gradient.png)

<figcaption>A caption after Markdown content.</figcaption>
</figure>

Each caption sits where it is written. Under GitHub's tag set a figure is not a card: its image and its caption are paragraphs in source order.

Inline tags (`<abbr>`, `<u>`, `<small>`, `<cite>`, `<dfn>`, `<caption>` and `<center>` need `htmlTagSet: engine`): <kbd>Ctrl</kbd>+<kbd>Shift</kbd>+<kbd>P</kbd>, <kbd><kbd>Cmd</kbd>+<kbd>K</kbd></kbd>, <sub>sub</sub>, <sup>sup</sup>, <mark>mark</mark>, <u>underline</u>, <del>del</del>, <ins>ins</ins>, <s>s</s>, <abbr title="HyperText Markup Language">HTML</abbr>, <small>small</small>, <q>quote</q>, <samp>samp</samp>, <var>var</var>, <cite>cite</cite>, <dfn>dfn</dfn>, <b>b</b>, <i>i</i>, <strong>strong</strong>, <em>em</em>, <code>code</code>, <a href="https://example.org">HTML link</a>, <a id="anchor-here"></a>an anchor, <span>span</span>, and <!-- a comment --> a comment.

<table>
  <caption>An HTML table with a caption</caption>
  <thead>
    <tr><th>Name</th><th colspan="2">Spanning header</th></tr>
  </thead>
  <tbody>
    <tr><td rowspan="2">Row span</td><td>a</td><td>b</td></tr>
    <tr><td>c</td><td align="right">d</td></tr>
  </tbody>
</table>

<ul>
<li><p>An item written as a paragraph</p></li>
<li>A bare item</li>
<li><p>Another paragraph item</p></li>
</ul>

Only the items written as paragraphs are spaced, as a browser draws them.

<p>An HTML paragraph with <em>emphasis</em> and *Markdown that is not parsed here*.</p>

<script>alert('script must not run or show as code')</script>

<style>body { color: red; }</style>

<iframe src="https://example.org"></iframe>

Disclosures, figure cards, `<samp>` and nested `<kbd>` are drawn in the engine's style ([differences](API_MANUAL.md#differences-from-github)).

## 11. Footnotes

A footnote reference[^1], a named one[^named], the same one again[^1], and one with blocks[^blocks].

[^1]: A simple footnote.
[^named]: A named footnote with **formatting** and a [link](https://example.org).
[^blocks]: A footnote with more than one block.

    Its second paragraph.

    ```text
    footnote code
    ```

A footnote holding a list, a table and display math[^rich]. A reference stays with the word before it when the line wraps, as this one does at the end of a long line of text in a narrow column[^1]. The footnote section is drawn in the engine's style, and math inside a footnote draws ([differences](API_MANUAL.md#differences-from-github)).

[^cell]: A footnote referenced from a table cell.

[^heading]: A footnote referenced from a heading.

[^rich]: A footnote holding a list, a table and display math:

    - one
    - two

    | A | B |
    |---|---|
    | 1 | 2 |

    $$
    e^{i\pi} + 1 = 0
    $$

## 12. Definition lists, abbreviations and emoji

A definition list (`definitionLists`):

Term one
: Definition of term one.

Term two
: First definition of term two.
: Second definition of term two, with **formatting**.

Term with a code block
:   A definition holding a code block:

    ```text
    code in a definition
    ```

Term with a list
:   - a list
    - in a definition

An HTML description list, drawn by the same builder as the Markdown one ([differences](API_MANUAL.md#differences-from-github)):

<dl>
<dt>HTML term</dt>
<dd>HTML description with <b>formatting</b>.</dd>
</dl>

Abbreviations (`abbreviations`): the HTML and CSS specs are maintained by the W3C, and hovering either shows its expansion.

*[HTML]: HyperText Markup Language
*[W3C]: World Wide Web Consortium

Emoji shortcodes: :smile: :heart: :+1: :tada:, the four codes only `emojiSet: gemojiPlusCompact` adds :check_mark: :pin: :clock: :info:, an unknown code :not_a_real_emoji: that stays literal, and Unicode 🎉.

## 13. Math

Inline $E = mc^2$, $`a^2 + b^2`$, \(x_i\) (`mathSyntax: both`), and display blocks (the `\[` form needs `mathSyntax: both`):

$$
\int_{-\infty}^{\infty} e^{-x^2}\,dx = \sqrt{\pi}
$$

\[
\begin{pmatrix} a & b \\ c & d \end{pmatrix}
\]

```math
\frac{a}{b} + \sqrt[3]{x} \ne \sum_{n=0}^{\infty} \frac{x^n}{n!}
```

Math in a table:

| Formula | Value |
|---|---|
| $\pi$ | 3.14159 |
| $\sqrt{2}$ | 1.41421 |

- Math in a list item: $a \le b$, and in a heading below.

### The formula $e^{i\pi}$ in a heading

Long inline math stays one formula; the line breaks before or after it, not inside: $a_1 + a_2 + a_3 + a_4 + a_5 + a_6 + a_7 + a_8 + a_9 + a_{10} + a_{11} + a_{12} + a_{13} + a_{14}$ then text.

A display formula wider than the column scrolls sideways:

$$
f(x) = a_0 + a_1x + a_2x^2 + a_3x^3 + a_4x^4 + a_5x^5 + a_6x^6 + a_7x^7 + a_8x^8 + a_9x^9 + a_{10}x^{10} + a_{11}x^{11}
$$

A `multline` formula:

$$
\begin{multline}
a + b + c + d \\
+ e + f + g + h \\
+ i + j + k + l
\end{multline}
$$

## 14. Diagrams

```mermaid
flowchart LR
  A[Start] --> B{Choice}
  B -->|yes| C[Done]
  B -->|no| D[Retry]
  D --> A
```

```mermaid
sequenceDiagram
  Alice->>Bob: Hello
  Bob-->>Alice: Hi
```

```mermaid
pie title Shares
  "A" : 40
  "B" : 35
  "C" : 25
```

```mermaid
this is not a valid diagram
```

A diagram wider than the column is scaled to fit it; its viewer shows it at full size. Some diagram layouts have known limitations ([differences](API_MANUAL.md#differences-from-github)).

## 15. Deep nesting

> Level 1 quote
> > Level 2
> > > Level 3
> > > > Level 4
> > > > > Level 5
> > > > > > Level 6
> > > > > > > Level 7
> > > > > > > > Level 8, with a sentence long enough to wrap several times at the narrow width so the minimum text width is exercised.

- L1
  - L2
    - L3
      - L4
        - L5
          - L6
            - L7
              - L8
                - L9
                  - L10, a sentence long enough to wrap several times at the narrow width so the minimum text width is exercised.

## 16. Right-to-left and mixed text

مرحبا بالعالم، هذه فقرة باللغة العربية مع **نص عريض** و`كود`.

שלום עולם, זו פסקה בעברית עם [קישור](https://example.org).

- عنصر قائمة أول
- عنصر قائمة ثان

Mixed: English then العربية then English again.

## 17. Navigation targets

Each link jumps to a target of a different kind:

- [A heading slug](#4-links)
- [An explicit heading id](#custom-id)
- [An `<a id>` anchor](#anchor-here)
- [An `<a name>` anchor](#named-anchor)
- [A heading inside a closed disclosure](#a-heading-inside-a-closed-disclosure), which the jump opens

## 18. Edge cases

An empty link [](https://example.org), an empty image ![](showcase/blue.png), empty emphasis ** **, and a lone backtick `.

A line ending in a backslash at the end of a paragraph\

<https://example.org/trailing?query=1&b=2#frag>

Text immediately after a table:
| a | b |
|---|---|
| 1 | 2 |
Lazy continuation line after the table.

1. List
2. Then a paragraph without a blank line
Lazy continuation of item two.

```dart
An unclosed fence runs to the end of the document.
