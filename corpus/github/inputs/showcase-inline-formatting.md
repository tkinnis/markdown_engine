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
