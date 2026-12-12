# GitHub Renderer Oracle Corpus (`corpus/github/`)

`corpus/github/` holds the recorded GitHub renderer fixture suite that serves as the parity oracle for GitHub repository file rendering (`file` and `markdown` modes, compared with `MarkdownOptions.github()`) and GitHub comment rendering (`gfm` mode, compared with `MarkdownOptions.githubComment()`).

Recordings and engine output are compared after `normalizeGithubHtmlForComparison` ([`tool/src/github_html_normalizer.dart`](../../tool/src/github_html_normalizer.dart)), whose dartdoc lists every presentation-chrome rule.

## Layout

| Path | Role |
| :--- | :--- |
| `corpus/github/manifest.json` | Authoritative fixture manifest listing every fixture ID, capture mode (`file`, `markdown`, or `gfm`), `capturedMode`, authority (`github` or `preview`), mapped difference IDs, optional `recordedException`, capture date, `inputSha256`, and `expectedSha256`. |
| `corpus/github/inputs/<id>.md` | Raw Markdown input written to the capture repository for `file` fixtures or passed verbatim as `text` to `gh api markdown` for `markdown` and `gfm` fixtures. |
| `corpus/github/expected/<id>.html` | Verbatim HTML returned by GitHub's contents API (`Accept: application/vnd.github.html`) or `gh api markdown`, written by `tool/capture_github_corpus.dart` and verified by `tool/sync_reference.dart --verify --require-github-captured` and `tool/verify_spec.dart --github`. |

## Capture Modes (`file`, `gfm`, and `markdown`)

`file` fixtures record GitHub's file view, read back through the contents API (`Accept: application/vnd.github.html`) from a capture repository that `tool/capture_github_corpus.dart` takes as `--capture-repo` or `MARKDOWN_ENGINE_CAPTURE_REPO`, and are compared with `MarkdownOptions.github()`.

`gfm` fixtures record `POST /markdown` with `mode=gfm` and are compared with `MarkdownOptions.githubComment()`; because `mode="gfm"` turns soft line breaks inside paragraphs into `<br>`, fixtures in `gfm` mode avoid soft line breaks inside paragraphs (keeping each paragraph on one line or separating blocks with blank lines) unless soft-break conversion itself is what the fixture tests.

Both the file view and `mode=gfm` read raw HTML as HTML5 and render alerts, math, and task-list checkboxes; they differ in Markdown-level traits (soft breaks, raw-HTML text autolinks, the final newline, `<video>`, and heading and fence decorations).

`markdown` fixtures record `POST /markdown` with `mode=markdown` (where alerts return plain `<blockquote>` elements, math expressions return literal dollar delimiters or plain code blocks without `<math-renderer>`, and task items return literal bracket text) and are compared with `MarkdownOptions.github()`.

GitHub's file view parses leading YAML frontmatter above the body, whereas the `POST /markdown` endpoint in `mode=markdown` and `mode=gfm` does not strip frontmatter and renders leading `---` fences as `<hr>` and Setext `<h2>` while `MarkdownOptions.github()` parses `FrontmatterNode`.

## Capturing & Verifying

Capture missing or stale expected HTML outputs (whenever a fixture's live `inputSha256` or `mode` differs from `manifest.json`, or pass `--all` to refresh every fixture) using an authenticated GitHub CLI (`gh`) session, supplying `--capture-repo=<owner/name>` (or `MARKDOWN_ENGINE_CAPTURE_REPO`) when capturing `file` fixtures, which updates both `manifest.json` and [`REFERENCE.md`](../../REFERENCE.md) only for fixtures captured in that run:

```bash
dart run tool/capture_github_corpus.dart --capture-repo=<owner/name>
dart run tool/sync_reference.dart --verify --require-github-captured
dart run tool/verify_spec.dart --github
```
