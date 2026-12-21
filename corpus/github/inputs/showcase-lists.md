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
