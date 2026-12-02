# Streamed boundary table tests

`streamed_boundary_table_repro_test.dart` holds named cases and `streamed_boundary_table_oracle_test.dart` the generated oracles, both for the boundary table `StreamingMarkdownController.finish()` attaches and for the streamed document it belongs to. The generators live in `support/streamed_table_oracle.dart`.

## The oracle invariant

`checkStreamedDocument` requires every finished stream, in every preset (the tiny-budget one included), every lifecycle and both oracles, to equal `MarkdownEngine.parse` of its text in HTML, plain text, outline (text, level, slug, offset and line of every entry), top-level block spans (offsets and lines), frontmatter (null-ness and raw text), `source`, and the counts of footnotes, link definitions and abbreviations, whether or not it carries a table. A difference is a failure; there is no tolerated count. A stream that carries a table must also match the full parse's budget totals, its table record for record and in order, and the cached fields `parseIncremental` reads.

The coverage count of streams that settled under an unclosed frontmatter opener tests the text with the engine's own opener rule (`hasFrontmatterOpenerLine` on the normalized text), so a `---` followed by a blank line, which opens no frontmatter, is not counted, and a first line ending in U+00A0, VT or FF is. One block-oracle document in four, and one answer in six, comes from a frontmatter opener generator (TOML openers, YAML openers with a key on line 2 or a first line ending in U+00A0, VT or FF, and `---` followed by a blank or whitespace-only line), so the generators reach the restart at a frontmatter closer after settled blocks and after a block-budget stop. The block generator also writes `<details>` and `<figure>` blocks holding a definition list, whose definitions the post-pass charges to the block budget after every line, so the tiny-budget preset reaches a stream whose container would keep a definition the full parse drops if it settled. The minimum counts for streams settled at a budget, settled under an unclosed opener, restarted at a closer and restarted after a stop were set from the counts of the default seeds with that generator; the comment beside them in the oracle test gives the counts and the margin.

## Mutation record

Each mutant below was applied on its own, to `lib/src` or, where the row says so, to the oracle in `support/`, both test files were run at their default scale, and the file was restored. Every mutant fails at least one test.

| Mutant | What it changes | Tests that fail |
|---|---|---|
| Open-state flag | `_tbCheck` ignores the close log's open definition list or HTML container flag | the white-box test with the settle deferral off |
| First-record blocks-before | `_tbTake` leaves the first copied record's blocks-before at the parser's value instead of the close log's | both oracles, the list settle cases, the table and fallback cases |
| Table kept on `replaceText` | `replaceText` leaves the table valid | the block oracle, the `replaceText` fallback and re-check cases |
| Horizon | tail parses record boundaries at and before the horizon | both oracles, the list settle cases, the table and fallback cases |
| Post-pass total check | `_tbCheck` ignores a post-pass that adds blocks after the last close | the block oracle, the definition-list post-pass case |
| `_sawNormalization` ordering | `replaceText` records normalization before the clear that resets it, and nothing else | the case that a replaced CRLF text caches no raw source |
| Records written twice | `_tbTake` copies every record twice | both oracles, the list settle cases, the table and fallback cases |
| Totals against the budget | `finish()` attaches a table when the totals reach a budget limit | both oracles, the totals-at-a-budget case |
| Heading list reused | `_clearParsingState` clears the settled-heading list instead of replacing it, so its slug memo outlives `reset()` | the outlines-across-`reset()` case |
| Unclosed frontmatter check | `_tbCheck` ignores an unclosed frontmatter opener at the document start | both oracles, the unclosed frontmatter case |
| List settle rule | a list settles whenever the next block is not a list | both oracles, the list settle cases |
| List settle rule, digits | an unterminated line of digits never holds a list open | both oracles, the list settle cases |
| List settle rule, bullets | an unterminated bullet thematic break never holds a list open | the list settle cases |
| `replaceText` re-check | `replaceText` keeps a settled trailing list | the `replaceText` re-check cases |
| `replaceText` re-check, line | unsettling a trailing list keeps the settled line after the list | the `replaceText` re-check cases (top-level lines) |
| `replaceText` re-check, offset | unsettling a trailing list keeps the settled offset after the list | the `replaceText` re-check cases |
| `replaceText` re-check, headings | unsettling a trailing list keeps its headings in the settled-heading list | the `replaceText` re-check case with headings |
| Oracle opener predicate (in `support/`) | the unclosed-opener coverage count tests for `---` or `+++` by the text's raw prefix, with a BOM stripped, instead of the engine's opener rule | the block oracle (its unclosed-opener minimum count) |
| `replaceText` re-check, line, against the oracle | unsettling a trailing list keeps the settled line after the list | the block oracle, through top-level spans on streams without a table and through outline lines; with both comparisons taken out of the oracle it passes the oracle |
| Container settle deferral | an HTML container holding a definition list settles, and the settle assert looks only at a top-level definition list | the block oracle (tiny-budget streams of a `<details>` or `<figure>` holding a definition list differ in HTML and plain text) |
