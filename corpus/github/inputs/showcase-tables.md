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

[^cell]: A footnote referenced from a table cell.
