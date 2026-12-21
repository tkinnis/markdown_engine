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
