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
