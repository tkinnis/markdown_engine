# `markdown_engine` Verification Corpus

The `corpus/` directory stores vendored CommonMark and GitHub Flavored Markdown specification fixtures, the recorded GitHub renderer corpus, and extension, security, and streaming test suites used by `tool/verify_spec.dart`, `tool/capture_github_corpus.dart`, and `tool/sync_reference.dart`.

## Directory Layout

| Directory | Contents | Verification Scope |
| :--- | :--- | :--- |
| `corpus/spec/` | `commonmark_0.31.2.json` (`652` examples), `gfm_0.29.0_spec.txt` (`672` examples), `gfm_0.29.0_extensions.txt` (`30` examples) | Official CommonMark `0.31.2` and `github/cmark-gfm` `0.29.0.gfm.13` parity suites tracked in [`REFERENCE.md`](../REFERENCE.md). |
| `corpus/github/` | `manifest.json`, `inputs/*.md`, `expected/*.html` | Recorded GitHub renderer corpus (the repository file view in `file` mode and `POST /markdown` with `mode=gfm` in `gfm` mode) captured via `tool/capture_github_corpus.dart`, tracked in [`REFERENCE.md`](../REFERENCE.md), and evaluated via `tool/verify_spec.dart --github`. |
| `corpus/extensions/` | `alerts.md`, `definition_list_bodies.md`, `definition_lists.md`, `figure-two-captions.md`, `footnotes.md`, `formatting.md`, `frontmatter.md`, `heading_slugs.md`, `html_blocks.md`, `html_direction.md`, `html_tag_sets.md`, `math.md`, `math_syntaxes.md` | Extended Markdown block and inline syntax fixtures, including definitions whose bodies hold blocks, each math form under each math syntax, a `<figure>` with two `<figcaption>` elements on each path the block parser reads a figure's caption from and on one line, the cases of each `htmlTagSet` (phrasing tags, ids, table captions, `<center>`), and HTML elements carrying `dir` on blocks, block parts and inline elements, with `<bdi>` and `<bdo>`. |
| `corpus/security/` | `deep_nesting.md`, `html_large_table.md`, `html_tag_set_vectors.md`, `inline_html_nesting.md`, `large_table.md`, `unsafe_urls.md`, `xss_vectors.md` | HTML/XSS sanitization, URL scheme filtering, block, Markdown inline and inline HTML nesting depth limits, runs of unclosed inline HTML openers, GFM and HTML table complexity guards, and attacks through the tags `MarkdownHtmlTagSet.engine` adds. |
| `corpus/streaming/` | `incremental_edits.json` (`14` edit sequences), `llm_response_chunks.json` | Progressive chunked streaming and differential incremental editor sequences (inserts, deletes, and replacements across top/middle/end, setext headings, frontmatter, definitions, empty documents, display math, footnotes, lists, fences, tables, HTML blocks and containers, and CRLF). |

See [`REFERENCE.md`](../REFERENCE.md), [`doc/COVERAGE.md`](../doc/COVERAGE.md), and [`doc/REFERENCE_SYNC.md`](../doc/REFERENCE_SYNC.md) for integrity hashes, live parity totals, and fixture synchronization steps.
