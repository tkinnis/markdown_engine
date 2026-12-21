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
