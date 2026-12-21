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
