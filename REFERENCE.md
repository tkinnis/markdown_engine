# Reference Specification & Upstream Pins

This document is the **single source of truth** for the upstream CommonMark and GitHub Flavored Markdown (`cmark-gfm`) specifications, the recorded GitHub renderer corpus, fixture counts, and SHA-256 digests that **`markdown_engine`** targets and verifies via `tool/sync_reference.dart`, `tool/capture_github_corpus.dart`, and `tool/verify_spec.dart`.

---

## Pinned Versions & Integrity

| Component | Version / Value | Notes |
| :--- | :--- | :--- |
| `markdown_engine` | See `packages/markdown_engine/pubspec.yaml` | Authoritative lockstep pure-Dart core package version (synchronized with `packages/markdown_engine/CHANGELOG.md` via `tool/check_versions.dart`). |
| `markdown_engine_flutter` | See `packages/markdown_engine_flutter/pubspec.yaml` | Authoritative lockstep Flutter rendering package version (synchronized with `packages/markdown_engine_flutter/CHANGELOG.md` via `tool/check_versions.dart`). |
| `commonmark` | `0.31.2` | Pinned CommonMark specification (`https://spec.commonmark.org/0.31.2/spec.json`, `652` official examples). |
| `cmark-gfm` | `0.29.0.gfm.13` | Pinned GitHub Flavored Markdown reference (`github/cmark-gfm` tag `0.29.0.gfm.13`, `test/spec.txt` `672` examples + `test/extensions.txt` `30` examples). |

---

## Vendored Spec Fixtures & SHA-256 Digests

`tool/sync_reference.dart --verify` computes the SHA-256 digest of every vendored file under `corpus/spec/` and enforces an exact match against the hashes recorded below:

| File | Upstream Source | Examples | SHA-256 Digest |
| :--- | :--- | ---: | :--- |
| `corpus/spec/commonmark_0.31.2.json` | `https://spec.commonmark.org/0.31.2/spec.json` | 652 | `d431b29d97b6f73e69d547109cf5081578fac931e72afe95639ebe766c1b2a20` |
| `corpus/spec/gfm_0.29.0_spec.txt` | `github/cmark-gfm` (`0.29.0.gfm.13`) `test/spec.txt` | 672 | `7d8e5814befec287ac116786d81ff14e0adc9b13295b4494649e995408fd871c` |
| `corpus/spec/gfm_0.29.0_extensions.txt` | `github/cmark-gfm` (`0.29.0.gfm.13`) `test/extensions.txt` | 30 | `a2a45e98be9fca95f564f927265a0f63beea6cae5369d1cf4bde44caa51b2a3a` |

---

## Specification Breakdown & Extension Scope

### CommonMark `0.31.2` (`652` Examples)

The official CommonMark 0.31.2 JSON test suite covers:

* **Leaf Blocks**: Tabs, thematic breaks, ATX and setext headings, indented and fenced code blocks, HTML blocks, paragraphs, and blank lines.
* **Container Blocks**: Block quotes, list items, and ordered or bullet lists.
* **Inlines**: Backslash escapes, entity and numeric character references, code spans, emphasis and strong emphasis, links, images, autolinks, raw HTML, hard and soft line breaks, and textual content.
* **References**: Link reference definitions and reference-link resolution across all 652 official examples.

### GitHub Flavored Markdown `0.29.0.gfm.13`

* **`test/spec.txt` (672 examples)**: 648 core CommonMark 0.29 examples, 22 inline GFM extension examples (8 `table`, 2 `strikethrough`, 11 `autolink`, 1 `tagfilter`), and 2 `disabled` task-list examples.
* **`test/extensions.txt` (30 examples)**: Dedicated GFM extension and interoperability suite covering tables, strikethrough, autolinks (including 1 `<IGNORE>` crash-regression fixture), HTML `tagfilter`, footnotes, and task lists.

### Additional Corpus & Engine Suites

| Suite | Path | Scope |
| :--- | :--- | :--- |
| **GitHub Renderer** | `corpus/github/` | `339` recorded GitHub renderer fixtures (the repository file view, read back through the contents API (`Accept: application/vnd.github.html`) for `file` rows and `POST /markdown` with `mode=gfm` for `gfm` rows) captured via `tool/capture_github_corpus.dart` and evaluated via `tool/verify_spec.dart --github`. |
| **Extensions** | `corpus/extensions/` | GitHub alerts, YAML/TOML frontmatter, footnotes, definition lists, inline/display math in each math syntax, subscript/superscript/highlight/emoji/smartypants formatting, heading slugs, HTML blocks, and the tags and table captions each `htmlTagSet` keeps. |
| **Security** | `corpus/security/` | XSS HTML injection vectors, unsafe URL schemes (`javascript:`, `vbscript:`, `data:`), deep block, Markdown inline and inline HTML nesting stress tests, large GFM (`large_table.md`) and HTML (`html_large_table.md`) table bounds, and handler, style and URL vectors on the tags `MarkdownHtmlTagSet.engine` adds. |
| **Streaming** | `corpus/streaming/` | Chunked streaming response sequences and incremental editor diff updates. |

---

## GitHub Renderer Corpus (`corpus/github/`)

`tool/capture_github_corpus.dart` records verbatim GitHub HTML — the repository file view, read back through the contents API (`Accept: application/vnd.github.html`) for `file` rows and `POST /markdown` with `mode=gfm` for `gfm` rows (`X-GitHub-Api-Version: 2022-11-28`) — across `339` fixtures (`339` captured, `0` pending), and `tool/sync_reference.dart --verify --require-github-captured` validates every captured digest below:

| Fixture ID | Mode | Authority | Capture Date | Expected HTML SHA-256 |
| :--- | :--- | :--- | :--- | :--- |
| `inline-html-a-href-paragraph` | `file` | `github` | `2026-12-12` | `f72ee22d5e7953da8e356b4253e370e2d2a97935b38c484feb8e28fc30cadc1f` |
| `inline-html-a-href-containers` | `file` | `github` | `2026-12-12` | `70755382cd2362041fde0d6cd0eb427e201be44beb25b66be8e1d845b9ef980d` |
| `nested-links-html-block` | `file` | `github` | `2026-12-12` | `04712787b897c730ad47a2e173d9f0011fb47f06017f8f4a25d0b1ba3054a396` |
| `nested-links-inline-and-markdown` | `file` | `github` | `2026-12-12` | `1bc99dd02d4e625d842c10dadf3bae8d0392a93edb26851339ced303a256d547` |
| `inline-unknown-tags-dropped` | `file` | `github` | `2026-12-12` | `a5af1bf6a9b9241cf2fc4622c59ee666df92b787d88815281270e48e0efd7695` |
| `inline-pi-decl-cdata` | `file` | `github` | `2026-12-12` | `703f21de1fde35a7bdb35e7af06c9b4dfbb5c0b82f2df30a2326cd2c61544627` |
| `inline-unclosed-formatting-tag` | `file` | `github` | `2026-12-12` | `7d53a58a410eb94e866bcaa942510a086947d8282d65f5b4e26334129fcd0d33` |
| `inline-crossed-formatting-tags` | `file` | `github` | `2026-12-12` | `3f3f61b9bb0a1a32e7d303a1d31c45475d2d8036cfcbc2afa6d7199264ed51ca` |
| `inline-cite-dfn-tt` | `file` | `github` | `2026-12-12` | `e4b73e909c1ff6c23bed94e925533a8aa20d981589552de87cec1a083f356f8d` |
| `inline-kbd-bare-vs-attributed` | `file` | `github` | `2026-12-12` | `5079a7fc8ce2b3377c03fe5e7c3d91fb96e4dbcfd9ad673430e9b93b72fbfa17` |
| `inline-abbr-tooltip` | `file` | `github` | `2026-12-12` | `3f49b60b5890c55e635bd0fc0439190264e52fe69476d5f43579e7a09247dde9` |
| `inline-widget-span-runs` | `file` | `preview` | `2026-12-12` | `8b3cc4c72cba19e5b92462ce7cd5ae4d167723c08de7cb4b589798ee0e56b594` |
| `linked-image-focus` | `file` | `github` | `2026-12-12` | `08e0d3dcb18526a2704e372874f0fe55bb6467d9a85f3bf1905407b0da7e62ef` |
| `math-inline-double-dollar` | `gfm` | `github` | `2026-11-28` | `93af4e6633f5497521aeadec8bceaf8ba6a90ca465ef40e283f381b0c7358bd4` |
| `math-escaped-parens-brackets` | `gfm` | `github` | `2026-11-28` | `6ae8913392c7664ea5d021fa6dfb2bae8a2e1a11a8d8e4ed1eb15cab24ff9f94` |
| `math-dollar-currency-probe` | `gfm` | `github` | `2026-11-28` | `92e24a30eda94de4933f8684dd60e596c361dfce95b4338a3046425f8d0d1a86` |
| `math-dollar-spacing-rules` | `gfm` | `github` | `2026-11-28` | `7eb044f5cd9fd8b792784f3e6f15060971704179ac6f486ebb338ad65169c009` |
| `math-backtick-inline` | `gfm` | `github` | `2026-11-28` | `ebba57240e8783e18563688d3baeee9d991ee840a993732901d804d34d8a1bbe` |
| `math-fenced-code-block` | `gfm` | `github` | `2026-11-28` | `42b49b0c5ae346f44ee58f1c6ccd7a73505d65c0ebb93c42800c562c1ec361b7` |
| `tilde-spaced-strikethrough` | `file` | `github` | `2026-12-12` | `2a2b7d817d79bd33a602641705d545117877b1c96409eac8b80e11979b49adb9` |
| `tilde-tight-subscript-vs-strike` | `file` | `github` | `2026-12-12` | `c52e564fd1b7b5c34b0c8e2bd7ff3643e83a02df781175ec46dc8c3f0a0008dc` |
| `superscript-spaces-and-brackets` | `file` | `github` | `2026-12-12` | `65bf6e133db096d644f60aa574dada85287523de7dc034f7ca275bb770f2d609` |
| `emoji-gemoji-sparkles` | `file` | `github` | `2026-12-12` | `9702134a2fcdda28778da6aca5f69c25f4399da9395fb3b6379023f0f7f2c19c` |
| `emoji-image-only-octocat` | `file` | `github` | `2026-12-12` | `3efa730d10127766b779a67d4be7ee15e3978bcaf5d435c460a2d1b4dd4f37fb` |
| `alert-lowercase-marker` | `gfm` | `github` | `2026-11-28` | `b956ce212df2a7df07fce2f7812f819b456c80c434fbd325a5c6d9307ce2114d` |
| `alert-text-on-marker-line` | `gfm` | `github` | `2026-11-28` | `bed25020b18c620e874cbace4dca9055b298ff294e54684bf5ce60ed1f22a81f` |
| `alert-nested-in-list` | `gfm` | `github` | `2026-11-28` | `9f5770b6d86659681c99ab8a2410ba91f681d5fac0aec24a1df665c639fc745d` |
| `alert-nested-in-blockquote` | `gfm` | `github` | `2026-11-28` | `174bce9ad1b95be8a24cb5782a77325999b46d2aeea447b3cc3afbdbff1f4aac` |
| `footnote-case-insensitive-label` | `file` | `github` | `2026-12-12` | `c05dec3b3baa362f75844181725782de19a7aee2a2d92e46a88150eea24f7e30` |
| `footnote-undefined-reference` | `file` | `github` | `2026-12-12` | `2fda37471e459ec4f3f88ce06177484b3ce60f97ccbe7242cd811507d129a662` |
| `container-nesting-cap` | `file` | `github` | `2026-12-12` | `7a36216aecfa431d3385bb13322053e44f3d27bf08239046c7243c455d71724b` |
| `heading-explicit-id-atx` | `file` | `github` | `2026-12-12` | `4517ecab896ecd844147dd1be440ec279345639b95c1228fc35134d383edbfe9` |
| `heading-explicit-id-setext-nested-charset` | `file` | `github` | `2026-12-12` | `fb79ea3c8f5c0333687938db4ae5b60532af8de0d4ec007630af1228e3d8d7ba` |
| `heading-slug-underscore-and-spaces` | `file` | `github` | `2026-12-12` | `7483db893b8c240d42d9643072e021c046ddcdd6878d2c8a460759af501d64d2` |
| `heading-slug-strasse` | `file` | `github` | `2026-12-12` | `0c72df197851e48fb72b05e0a3f836cf2b23933da9f24e915d7c917b10e3392d` |
| `heading-slug-emoji` | `file` | `github` | `2026-12-12` | `be4fe90bdd8fa9d33c9b2b9e87a19ec0a39380c3f35e1769f340e9deb60e7644` |
| `heading-slug-tab` | `file` | `github` | `2026-12-12` | `03b17d7347e43f9344f759a734d5647a42850d60e09889b73afd44c17e0649dd` |
| `heading-slug-empty` | `file` | `github` | `2026-12-12` | `2aeaa41c02792b682d5ef563776719ad617aeaaa8e9f7a127038ed31fba2c964` |
| `heading-slug-duplicate-dedup` | `file` | `github` | `2026-12-12` | `ffdc685bb08ff87a02af8dd00d60334bc2972dd4cf2f133d7fc1608eb4e4e0ce` |
| `smart-punctuation-literal` | `file` | `github` | `2026-12-12` | `0191daad31ff7cfbe0a9a9c0d6cd554846a23ba4b6c90935ff033e48e040c111` |
| `abbreviations-literal` | `file` | `github` | `2026-12-12` | `49039b88e6dc31ed09c2c0099887429381da9d505c95ec599a4f7ccde349ca20` |
| `highlight-and-deflist-literal` | `file` | `github` | `2026-12-12` | `939bc6d698f39b646646eeaeebfad1fe33159814ce0973d456758689da340847` |
| `html-type6-no-markdown` | `file` | `github` | `2026-12-12` | `a78fbe321ba5555a29c5fa5f7702e19b1cc52c9e671be3de783ab79a996d8dd9` |
| `html-td-and-li-no-markdown` | `file` | `github` | `2026-12-12` | `262e5c2ead947bbf08bc02b622fb818b852be8d44a71dd4cf286d522b35213a3` |
| `html-div-align-blank-lines` | `file` | `github` | `2026-12-12` | `4bd482b40776ce7ef9b6e497adf0921da4f00d873c1050d6e12334b9d1827fa7` |
| `html-multi-attr-align-blank-lines` | `file` | `github` | `2026-12-12` | `9852c102f78843d81d7339c892833ec31112a7b8181734599d23003602c7147a` |
| `html-containers-in-list-and-quote` | `file` | `github` | `2026-12-12` | `9e9f8a74e38ad46d89fdf29a47f7b8a1dde3f511414a0040b864971a03825975` |
| `html-unknown-block-elements` | `file` | `github` | `2026-12-12` | `565af1d46926809d7da61a7be8eac0764d4acef88d726f321d8820c2e20869be` |
| `html-svg-stripped` | `file` | `github` | `2026-12-12` | `1c803c00318f03c2d8a005cc39fee0412b31f41061587f63e7b7fa15abfd66c1` |
| `html-inline-script-and-style` | `file` | `github` | `2026-12-12` | `fa07f118b00056d007f033c0f8b37d171e216fa47b570cfa876380ac3ff80861` |
| `html-fieldset-and-label` | `file` | `github` | `2026-12-12` | `961e9eaa4ee7e83d8b1f14f41c93dd29a1a5a7729a9d2dba86274a69e7ecd03f` |
| `html-headings-anchors-and-dedup` | `file` | `github` | `2026-12-12` | `3ee167f0f4c376a27f825d1b5d5decc17048d1020569ca7d4d71b8235d71d348` |
| `html-block-anchor-id` | `file` | `github` | `2026-12-12` | `43d52834b6bdbce9dbc6391cf268ae0ed26275264c85ae66e938fde523a0d953` |
| `html-inline-anchor-name` | `file` | `github` | `2026-12-12` | `682f25ea269841eec726eb672567e003343e98097e329fabdf24ba2fb5b637b7` |
| `html-pre-leading-newline` | `file` | `github` | `2026-12-12` | `c8eb8d9e5cdb85a6a28b3f3358b9fb7398ce135f3ff7fc55439840ed09827c3e` |
| `html-named-entities-full` | `file` | `github` | `2026-12-12` | `b4b3a9077d2a59ff6d70a56faef632c23762f60ed7074646f63953591921a327` |
| `html-img-percent-width` | `file` | `github` | `2026-12-12` | `951886cf62df1c47990f5536d42dcd913b15451cde7384a54217af943d399c18` |
| `html-img-align-attribute` | `file` | `github` | `2026-12-12` | `5c4dbfc813075821b77e161bfc08a9e2bac9e7bac27ebdd56bd9f7aa05aa9769` |
| `img-align` | `file` | `github` | `2026-12-12` | `169a111bccb71567148b719b36ac3e8ec82e6c047e48316ab021fa06cce29088` |
| `html-picture-prefers-color-scheme` | `file` | `github` | `2026-12-12` | `dfae8812f34a0c1e0508d49b08f5ad871816c5e6863185e2e18072b451ebf135` |
| `html-table-structure-and-rows` | `file` | `github` | `2026-12-12` | `b141db36a7bad7c585747338014e1dea7c68d4506fefaff7a7e29ae97565b7e1` |
| `html-ol-start-leading-digits` | `file` | `github` | `2026-12-12` | `4c198caf7f821d154d6e4a89f89f6dc85f08aa7927d1428b123b81813a0c186e` |
| `html-details-no-summary` | `file` | `github` | `2026-12-12` | `ea646ebef6118ad778128870e1b26d0d0fcef5ebf98eb07b8047cb32be9074a0` |
| `html-details-open-attribute` | `file` | `github` | `2026-12-12` | `7bb01b20053d28c48d9bf9e9661f87c889fc96c041baa4291fd3c56f82e05391` |
| `html-img-control-and-bidi-attrs` | `file` | `github` | `2026-12-12` | `33add871e1815ac43a881760a810c2ebab9ba9eb17909976a5505680ef4cbb94` |
| `html-deep-fragment-cap` | `file` | `github` | `2026-12-12` | `96af53933ac59a2c87d8303a182b6898942aa9edf7de2c805e9fd0a0604c02ea` |
| `mailto-links-live` | `file` | `github` | `2026-12-12` | `2919ed41f53d89d0803df3b6ac2a362bbb5d7b56bb0372812ff38fb0c7dfbd82` |
| `comment-soft-break-br` | `gfm` | `github` | `2026-11-28` | `a5cf790d705e375b9450b4c2ed869bb3ec15b59585f8f6aa4edae251394addaf` |
| `comment-headings-no-anchors` | `gfm` | `github` | `2026-11-28` | `b40fbc867cc8823121ec8c857a012edaf6c9106f7d988cea1dd6453bf1c74ac9` |
| `comment-extensions-alerts-math-details-kbd` | `gfm` | `github` | `2026-11-28` | `3ff6e7f4ee46c961826c9167a8ab62dae669f79110682141e562f063b0f0c639` |
| `comment-frontmatter-not-stripped` | `gfm` | `github` | `2026-11-28` | `87f96958dd49ee22fbe80c56ef4c5537242c0755b22d3dddaeb9595e37a56d14` |
| `comment-inline-html-a-href` | `gfm` | `github` | `2026-11-28` | `3b23c21777a817200056bf3045712ce9761cf9808651f7f7859fd398a42e189e` |
| `look-task-checkbox-sizing` | `gfm` | `preview` | `2026-11-28` | `b62fbd2685a6c1daba3562f2aee5e879f777deb16668e0ad58af96b507da947b` |
| `look-list-marker-alignment` | `file` | `preview` | `2026-12-12` | `382f3d4724e0ec792e0fbeaa438aea5ad907125f3e8d1c224772ecf992141060` |
| `heading-weight` | `file` | `github` | `2026-12-12` | `dce5e6e61d042ed3074ca337f57068371bfeab3ac4f070b77aa2eb3ada2d5f40` |
| `look-inline-code-run-colour` | `file` | `preview` | `2026-12-12` | `4ac0602d2c8c4745064656e2b0440917078091b4a4fe5781cad6c25b441bc3cd` |
| `look-footnote-section-muted-gutter` | `file` | `preview` | `2026-12-12` | `e65e362ad0f0ff2f816184f9a0e8a8e091394b4c54a0fc87472c5fc92dd9e3b0` |
| `rtl-blockquote-bar` | `file` | `preview` | `2026-12-12` | `b2fe5bf02308f3c028ef11f6969241363dd028044a593f16d70521e236a86ac6` |
| `rtl-alert-bar-and-corners` | `gfm` | `preview` | `2026-11-28` | `eed398bb66f38cb161f765dc4cad3f92959943269605cc9ab721e0c5805d4bd1` |
| `rtl-definition-list-indent` | `file` | `preview` | `2026-12-12` | `b41f7543cb0d76c6ef44493a71c48e02d99996363e6bc461bbdd6a430f062376` |
| `rtl-footnote-backlink-gap` | `file` | `preview` | `2026-12-12` | `c13e117247273ba03c3af8f86b4a6ebf1605193e89415147125c4a5c9787b6b6` |
| `rtl-unaligned-table-cells` | `file` | `preview` | `2026-12-12` | `8055fd54ad331f15ac6f9119bc71fb06f85c534c7768a759ec866222047a6a2b` |
| `fence-languages` | `file` | `github` | `2026-12-13` | `8251570cd7e97aa3c51dc530ee922bc4edfc78571af53f241ab868671ecf6616` |
| `copy-soft-break-as-space` | `file` | `preview` | `2026-12-12` | `5b676aa76f4fee10efbb907ba0cfe60de9dee72259ab0074b2b5267333002f8c` |
| `copy-alert-title-and-list-markers` | `gfm` | `preview` | `2026-11-28` | `2141ac6b4f33fdad978389e01cc521d69692b08505e55d9ca8bcf62b4ff4aed9` |
| `copy-frontmatter-and-footnote-backlinks` | `file` | `preview` | `2026-12-12` | `d50b7ca182024dcb0585c3767b2c6551c9640bfef92cfc2d421eb08f3fc6bee2` |
| `copy-keyboard-extend-unbuilt` | `file` | `preview` | `2026-12-12` | `f8c7112562685afb16a6cc895a3e93e72be343febf23a5dad817fab473ebc7f9` |
| `nav-anchor-case-sensitivity` | `file` | `github` | `2026-12-12` | `02c93c7cc21c94d50714f6f5de621206b0eb07210c38219618941c018ad301f7` |
| `nav-footnote-anchor-namespace` | `file` | `github` | `2026-12-12` | `0720c78c93a4d35885bb018f1e1cd06883cfaa01dca967ed9157694d16e95575` |
| `nav-jump-to-place-fraction` | `file` | `preview` | `2026-12-12` | `99b865927260deb7de0339f0d8de622275d74f85fdf46728437fa6996617d9c6` |
| `nav-details-closed-anchor-reveal` | `file` | `preview` | `2026-12-12` | `025416800dc4a73ea0192470a25688dc5aab32716f3759aedaffbb627a9ddf7f` |
| `outline-nested-headings-quotes-lists` | `file` | `github` | `2026-12-12` | `4d7678e6ec82f17681ef8fa59e8b4d28aa5a0a46dc204daaf6c94e641dbba7f8` |
| `outline-cr-normalisation-lines` | `file` | `preview` | `2026-12-12` | `c611ae32bb5575f498fa140fe21b6c123a3998a841542de7580e5b0b56c6300d` |
| `frontmatter-nested-yaml` | `file` | `github` | `2026-12-12` | `1ad1ad11ccb05c86c4ea2639be64fb48a4de7bace7859deacadeb744a765f1dd` |
| `perf-keystroke-suffix-identity` | `file` | `preview` | `2026-12-12` | `a760f8c057510263f004fcabc0579f606f5c480bc4e0406752c9a76b9abdbb0f` |
| `perf-virtualization-and-selection-containers` | `file` | `preview` | `2026-12-12` | `78acffd5922e7660e4af71111534bcce25c5a05081e40d12b5b75cfe8172a03a` |
| `perf-heading-semantics-platform` | `file` | `preview` | `2026-12-12` | `2decb87830e87f234acae2f916a5a58995d43335126506a0d62ab7a3f3533a8e` |
| `html5-after-td` | `file` | `github` | `2026-12-12` | `67973985d6ceca1ad05bbaf339470cc56b22a2b545813aec0053cad4b3dee983` |
| `html5-after-td-comment` | `gfm` | `github` | `2026-12-12` | `e94e649ee8c5f3d734efc8f96a532a8c5820263d8172ff76b1260f59f297c6cc` |
| `html5-br-p` | `file` | `github` | `2026-12-12` | `bba388fd09275479c98de6d821f6b664eee1f0b344458f37bee3e483dcfaae9e` |
| `html5-br-p-comment` | `gfm` | `github` | `2026-12-12` | `029e93ef8800fc170743dd9079987aebc449770600416cdecd56132a4027f1de` |
| `html5-captions` | `file` | `github` | `2026-12-12` | `f0bca79e33aa3e6d4261637f7ea114d403ab25ea4217f9cb5af7b09058657cd3` |
| `html5-captions-comment` | `gfm` | `github` | `2026-12-12` | `10e9b3a4f98da53e50cf10c0dbfb1940e903b30b81cfa04d6034707ba098e4ae` |
| `html5-cdata-pi` | `file` | `github` | `2026-12-12` | `4d0dd6d5683f1957279288d477f651cfed7ed07b7bae591b6cd65691f0c7b573` |
| `html5-cdata-pi-comment` | `gfm` | `github` | `2026-12-12` | `b56542554be178b490f6cf0f43ab0e149c06dfed5c7a5969c689d83863d732e3` |
| `html5-cell-markdown` | `file` | `github` | `2026-12-12` | `8f6d42fc62358539959ffe2330799f50583c49cb0f0a4883e4cf0001372302b6` |
| `html5-cell-markdown-comment` | `gfm` | `github` | `2026-12-12` | `5bc7e2a34f4b4df283762cc8d8f57fe4f0eaf37c64e2f8817bf6f8c50b24bb73` |
| `html5-entities` | `file` | `github` | `2026-12-12` | `b3130bb6260c18c7aec8197a30ce293ce87b2baac2fa38e7c4f406ec1acf10e0` |
| `html5-entities-comment` | `gfm` | `github` | `2026-12-12` | `e6c9b1f078c9ca9db71f6cbb502bf0c8779f7e8826b08005747bd8fcd27c5848` |
| `html5-iframe-url` | `file` | `github` | `2026-12-12` | `ab9b3f11e9c21141fb1d472236b1379b2eac382333100916a792dbd2c577c1a7` |
| `html5-iframe-url-comment` | `gfm` | `github` | `2026-12-12` | `78fc88fadcc64615c739cb97b6ee3eb4991da1a39c85819b42b9600d3142dba5` |
| `html5-list-open-td` | `file` | `github` | `2026-12-12` | `63c0ecaa40b1e94020236f289b84165237d555ef007b27a6fac4d97807ed3e8c` |
| `html5-list-open-td-comment` | `gfm` | `github` | `2026-12-12` | `9ce663277dbfb0d5ea0891cd19634f2513d3c8e4a05a3a32526c234016bf363b` |
| `html5-open-b` | `file` | `github` | `2026-12-12` | `bc0507701d03c3c15abeae0c13229086fb035510643c525388ceb20d759ca6f8` |
| `html5-open-b-comment` | `gfm` | `github` | `2026-12-12` | `fa31e214038a0fafd96dcb8801784871b2c04d3dc58be3c06ca0b99328c56b5c` |
| `html5-rowspan` | `file` | `github` | `2026-12-12` | `93257d9558dfec33e57596fcab177e82d1e377cf6e86d153514d45dbc1533f62` |
| `html5-rowspan-comment` | `gfm` | `github` | `2026-12-12` | `40a21078d2d11fd96f2881da0a58ad3b68f851fa2838b62858ac60e102cf3389` |
| `html5-selfclose` | `file` | `github` | `2026-12-12` | `6f3d1ccd8082cace30f1c80cf16566ce9598152a03d8c86299dc566dfad591e3` |
| `html5-selfclose-comment` | `gfm` | `github` | `2026-12-12` | `52cae18ba2f75c26283b0da5535457c3a913c94c2901b2d5b46f0e02a5e23bb3` |
| `html5-table-in-table` | `file` | `github` | `2026-12-12` | `861e3d62735a002d3b0c09db42de53df96a70b579c7948c905c3bf00631a10c2` |
| `html5-table-in-table-comment` | `gfm` | `github` | `2026-12-12` | `0f4e3e87c205e30009f9f85673b1245fa53c10c0dff8ce6b73c8ba25f31040a5` |
| `html5-apos-attr` | `file` | `github` | `2026-12-12` | `5699ea91c4d3056e2141cf87c6fe66d60d038ec45d834099ce0c25c90fe747bf` |
| `html5-apos-attr-comment` | `gfm` | `github` | `2026-12-12` | `41031b017467e0591902a10ae1cf8653630f549d6beff765feccd3465fda06d8` |
| `html5-bare-li-under-b-ol` | `file` | `github` | `2026-12-12` | `929a07e15ca1e26c8d58943ba51fa809c0c26195c9f01df67e9100ded8ffbf3f` |
| `html5-bare-li-under-b-ol-comment` | `gfm` | `github` | `2026-12-12` | `e58f0ec86681f2be5b9da13673160be64ed8cdac0442137f1688323e061b873e` |
| `html5-bare-li-under-b-ul` | `file` | `github` | `2026-12-12` | `7f2f548e2740e1494ebb0090fe1b2a08d11f55d99a52da270515857df202c8f0` |
| `html5-bare-li-under-b-ul-comment` | `gfm` | `github` | `2026-12-12` | `140d3da3c84b04ce71413c680bb3212b7f9434496ccef659334b08159713ab35` |
| `html5-gfm-cell-block` | `file` | `github` | `2026-12-12` | `f661dbef57f9923decc4c3aac9b1cbaf51b61712d6ae193b124b969ff9114792` |
| `html5-gfm-cell-block-comment` | `gfm` | `github` | `2026-12-12` | `46c22110c330578675e821cce4c3df3d90f4650b7f98aa1d49ab4706fd40c304` |
| `html5-li-after-open-div-md` | `file` | `github` | `2026-12-12` | `bcd20ee85ae1a3c07dd77643dea5243456faa1b61f57c97c292de3f2a6759b00` |
| `html5-li-after-open-div-md-comment` | `gfm` | `github` | `2026-12-12` | `d92aa251e31eee9ed78c0df4336091b76c677b8e6b6db5dd8dd9e7d27d505e9e` |
| `html5-li-after-open-div-raw` | `file` | `github` | `2026-12-12` | `12d167abcb02a6245a4f46dbd3d5409723dfc8b386847cf1633386354bf76fcf` |
| `html5-li-after-open-div-raw-comment` | `gfm` | `github` | `2026-12-12` | `45eeae6fe0d3ad697c8c5cd16b5193e29ef99829ba793caaa65bd1cb28cbd42f` |
| `html5-numeric-refs` | `file` | `github` | `2026-12-12` | `7305dbf2816143cc0b84e175261aea375ebbe1f9f0dd7e6d798ae9a81fa73198` |
| `html5-numeric-refs-comment` | `gfm` | `github` | `2026-12-12` | `4c4904d1b578ba3c0e9fa8b71038949f4c76a2360e59a31d1f3602d3a4b40426` |
| `html5-open-b-block-all` | `file` | `github` | `2026-12-12` | `b0eb87fe5b0a6b8479c4eb404561333a24eac1b0bb10df749dbc4e0fa2949dfe` |
| `html5-open-b-block-all-comment` | `gfm` | `github` | `2026-12-12` | `d1e63e40e1b08db2370c829aadb3df48f97058bb2a38c7b12fb5e4306ef03a74` |
| `html5-open-b-block-fence` | `file` | `github` | `2026-12-12` | `7d1952bed0a64acfbe86fcc7b11cd94363bcd3d632a1cc6c7c3d4979252548ed` |
| `html5-open-b-block-fence-comment` | `gfm` | `github` | `2026-12-12` | `7753e7d9b46f3d2ec0f35f71b5fc0373ea7ef67f16422877cb01444fe9685a8d` |
| `html5-open-b-block-heading` | `file` | `github` | `2026-12-12` | `fa73ac3f8943c77b6e3b67ce6274431bef070007b14bdbbd72623637dd98db93` |
| `html5-open-b-block-heading-comment` | `gfm` | `github` | `2026-12-12` | `f97cc2d578f2a1d0bdc92c8ab001cdc9c48b8bebd12bd36102b1d61e3ddfbd09` |
| `html5-open-b-block-list` | `file` | `github` | `2026-12-12` | `b6b8b7be3e8e78f653b5ba52f6a0990f3aac5406eba1a66ba2e8261ba078c50c` |
| `html5-open-b-block-list-comment` | `gfm` | `github` | `2026-12-12` | `a86d5e1a7102ee152513cb6eb7c7e6a69855584553c26d34dc11567c7df9445e` |
| `html5-open-b-block-para` | `file` | `github` | `2026-12-12` | `e6853dd67105ebe84cd7b5e0faf276ec8b774afd5f6c584db82bfd0a1e463ee3` |
| `html5-open-b-block-para-comment` | `gfm` | `github` | `2026-12-12` | `3a1a157c074eaa7cdea3df09730e55b9708b8a3cb6884757ac8858b8aec4552c` |
| `html5-open-b-block-quote` | `file` | `github` | `2026-12-12` | `09c162fa65f7f9f9edfd7ed52e3f874db94fd74a842bb9d2701a77a46032a999` |
| `html5-open-b-block-quote-comment` | `gfm` | `github` | `2026-12-12` | `37ff3056bcd6496987bf0b1b8f5896343cc26a4500d1548dc3bdab40519e29ad` |
| `html5-open-b-block-table` | `file` | `github` | `2026-12-12` | `2d164f83dbdc110fe316f35778e4a2ece363c74fca15d6dae58b5eb7d5fe1e09` |
| `html5-open-b-block-table-comment` | `gfm` | `github` | `2026-12-12` | `7a7e1ff6353231faca79713f80dfe1ab9c2c0b988b647aa2cb06dc2e47580733` |
| `html5-raw-end-blockquote` | `file` | `github` | `2026-12-12` | `0bddc05f79bcadf90ae3f50315c2b0605b9428fa669d806d7c28891c56fd3551` |
| `html5-raw-end-blockquote-comment` | `gfm` | `github` | `2026-12-12` | `d9acee6a471bd354bac2f66f990489b2750622811f449eff44e4bdbbedc8831a` |
| `html5-raw-end-div-align-stray` | `file` | `github` | `2026-12-12` | `7e25c5194eb5254dbbb6a50acaa04681cee79142b2a77ae41c74efa472260178` |
| `html5-raw-end-div-align-stray-comment` | `gfm` | `github` | `2026-12-12` | `fcb1ba42bf1d2ca62331600dc940383837e65c76283555455322f672ef139cc3` |
| `html5-raw-end-div-align` | `file` | `github` | `2026-12-12` | `732bdf5f7ef62760daee8e1c617ce87f22c51a90b517135deec74ca9b699fea3` |
| `html5-raw-end-div-align-comment` | `gfm` | `github` | `2026-12-12` | `5425e9bcd1f51a60332a98ecee11d224b31c821188e74aee65a3bbca5cbaccb6` |
| `html5-raw-end-li` | `file` | `github` | `2026-12-12` | `709113e4d3aaa5c8050247463a999a61aed0996c723b5e4ad4c62ab81d3ec311` |
| `html5-raw-end-li-comment` | `gfm` | `github` | `2026-12-12` | `19bd82bf17a216312dc18d1572b5973f7d6073420bf87331ff413d14d6970fab` |
| `html5-raw-end-ul` | `file` | `github` | `2026-12-12` | `007b211093db5bdadba03b6a775c8b1a7267e447154d7440b091a8d384fe26ff` |
| `html5-raw-end-ul-comment` | `gfm` | `github` | `2026-12-12` | `ebd38093079b23c30dacd600869fc44b3fe9fcb66b8fee6f00df6c403c768e07` |
| `html5-select` | `file` | `github` | `2026-12-12` | `df7f988bfee58968e3f3eb4b4255fe12f21b84f73142d9d0373a4b22bc4a161c` |
| `html5-select-comment` | `gfm` | `github` | `2026-12-12` | `9770c465463777799136d7e23d9216df68ccbb4af89037257423bf573a844c9f` |
| `html5-star-b` | `file` | `github` | `2026-12-12` | `fb4ff690a443c7a18cd4d98b3d6bcffb6ca4bc8cdbf914a058bdb47e8a138db5` |
| `html5-star-b-comment` | `gfm` | `github` | `2026-12-12` | `5861ea36ba9c85943b4a083b178c1c6b4b499f7646770df3c1fc53dc2215dc45` |
| `html5-td-in-b-bare` | `file` | `github` | `2026-12-12` | `dafe6db2b3604718badb3ef1c291f149fd58a23d118ea00b16a771e72444850c` |
| `html5-td-in-b-bare-comment` | `gfm` | `github` | `2026-12-12` | `c229fd81e4d58670844c80cad8b1d6d28b7956e3109cb7c2993c10de6a712263` |
| `html5-td-in-b-cell` | `file` | `github` | `2026-12-12` | `bc79db1627a0feadb3f2fec56e6a7de68287e8cd6e015a5feb5c8781e83040eb` |
| `html5-td-in-b-cell-comment` | `gfm` | `github` | `2026-12-12` | `3b367e66c4da323a0b52af6370297b32f72df305982c09426ee28e4b42649a14` |
| `html5-td-in-b-table` | `file` | `github` | `2026-12-12` | `a0254c30e2261aeabd8ee564087152b811df7e5372d19be5234afd468aa7f712` |
| `html5-td-in-b-table-comment` | `gfm` | `github` | `2026-12-12` | `2c6a4289ecf4de48fcbe0a9e3ee028e28fdf71a83e7038e00a6a5a622db07574` |
| `html5-uri-escape` | `file` | `github` | `2026-12-12` | `bf6737a7b92566fba591b083db7e04ed71ff75b256d1256fd876d809cc25c3aa` |
| `html5-uri-escape-comment` | `gfm` | `github` | `2026-12-12` | `7261441afa1966c1b0195a4099b6875301a5588beaef16d97cf84fcf53422a01` |
| `html5-c0-literal` | `file` | `github` | `2026-12-12` | `0cccd6edb46536627a5e4d275f8b4913257be834fa105b97c0b6f00cbe07992b` |
| `html5-c0-literal-comment` | `gfm` | `github` | `2026-12-12` | `8fa4b6e8ad693a2f55e4e6f2693ae07089707750bf33a42aefda2e635a407abb` |
| `html5-c1-literal` | `file` | `github` | `2026-12-12` | `064cea881ed95945dc667caa0906af0a78fae2d63fc17c683a9c263123a2087c` |
| `html5-c1-literal-comment` | `gfm` | `github` | `2026-12-12` | `839fe025e2c2ac3d60d19e64b714e0d9f6fea1cd5417b539629b1ef728a3c6d4` |
| `html5-list-leading-content` | `file` | `github` | `2026-12-12` | `0f2d12772cef390ae33ef818047506313bc0d5d1e26d9ec7a86b3d969bd81dee` |
| `html5-list-leading-content-comment` | `gfm` | `github` | `2026-12-12` | `261ae686c8fc49c65b768c33029d29e237d567472bd5b13ef12c3919a6fad5eb` |
| `html5-open-a-href-then-link` | `file` | `github` | `2026-12-12` | `346f89b44f259dd074a9c258fd9ff2bb15eee309eab41ddeebdabf6cefd8cdb8` |
| `html5-open-a-href-then-link-comment` | `gfm` | `github` | `2026-12-12` | `e369c5e7fb124dfe7b6ef52e26adf947e518fcd7be1cec533961d1530f9a5a0f` |
| `html5-open-a-name-then-link` | `file` | `github` | `2026-12-12` | `69446241c65834372a20a6cf10c50202e6b2d009427f9da1c0c6afac9f7502ae` |
| `html5-open-a-name-then-link-comment` | `gfm` | `github` | `2026-12-12` | `91ab04e0b37b46466840385ffc5b6dbfa058cd7b45810e4b1c41a48997b18d30` |
| `html5-open-a-name-then-para` | `file` | `github` | `2026-12-12` | `c748190df41e5335b5649f1baaf228fd0d2399b2d2150d538432596276246a2a` |
| `html5-open-a-name-then-para-comment` | `gfm` | `github` | `2026-12-12` | `fe3df74522d5001497bd3344f259bfd7e4bd40f97dfd7c7d5806dbc80ef9c8d0` |
| `html5-open-a-title-then-link` | `file` | `github` | `2026-12-12` | `6ab1561f7c9e540773e9d12bb945f365e349990b81909969f17ee383a4113f11` |
| `html5-open-a-title-then-link-comment` | `gfm` | `github` | `2026-12-12` | `deacaa64603391db74526a22a367aaed8a624fd7ac7b773b2150bdba6b436bce` |
| `html5-pre-newline-1-then-caption` | `file` | `github` | `2026-12-12` | `376b34e1bd447cca1acd3ebb49c35aa95ffa3d46408d33947128e1c0ded31dda` |
| `html5-pre-newline-1-then-caption-comment` | `gfm` | `github` | `2026-12-12` | `36d88f5171f83990a92d83b0046dad894697efaf5233604fdbae689122062a5a` |
| `html5-pre-newline-1` | `file` | `github` | `2026-12-12` | `f808d94e8cda99a10624e1e086887a9f30ee24524bbe5bc16b120e3cc325f15f` |
| `html5-pre-newline-1-comment` | `gfm` | `github` | `2026-12-12` | `afaf3bcaa44a4f4b72fac174bd917c230ae4655a0bbd6913bebf44acef32d685` |
| `html5-pre-newline-2-after-caption-block` | `file` | `github` | `2026-12-12` | `aff131e49fb58a301230edaf493d424d69633e1814cefd04a598cc66dd3eec86` |
| `html5-pre-newline-2-after-caption-block-comment` | `gfm` | `github` | `2026-12-12` | `d27bb804e34a80b9043358b94a8056b62d9bc6a6c831204e8c4e5a9d4f82860f` |
| `html5-pre-newline-2-after-caption-line` | `file` | `github` | `2026-12-12` | `df072dde3c4c2261bbfe583005ee38a51ccf7d2ed10cd3781b17f6cd76b10a53` |
| `html5-pre-newline-2-after-caption-line-comment` | `gfm` | `github` | `2026-12-12` | `d6b2f272e25b9eb2a1150bdab5090218d02fbd86a76c38f46efa43b15be63fae` |
| `html5-pre-newline-2-then-caption` | `file` | `github` | `2026-12-12` | `0496387befa197b62497f34ed035e888f364707169b5e3202389f61a5550abaf` |
| `html5-pre-newline-2-then-caption-comment` | `gfm` | `github` | `2026-12-12` | `36d88f5171f83990a92d83b0046dad894697efaf5233604fdbae689122062a5a` |
| `html5-pre-newline-2` | `file` | `github` | `2026-12-12` | `6f67e4c3abcf354b4b7c7c60bd4b157b65f6fd9195d512e45632a604ebf56f22` |
| `html5-pre-newline-2-comment` | `gfm` | `github` | `2026-12-12` | `afaf3bcaa44a4f4b72fac174bd917c230ae4655a0bbd6913bebf44acef32d685` |
| `html5-pre-newline-3` | `file` | `github` | `2026-12-12` | `8a8f2139ef65e51ee48cf922b27f62e8b925f23ee95389637c6b49d44a927fd8` |
| `html5-pre-newline-3-comment` | `gfm` | `github` | `2026-12-12` | `afaf3bcaa44a4f4b72fac174bd917c230ae4655a0bbd6913bebf44acef32d685` |
| `html5-pre-newline-5` | `file` | `github` | `2026-12-12` | `51ad80969640712fb108f40793a911d7e32857b74ab21e6b1367be9cb8b0c495` |
| `html5-pre-newline-5-comment` | `gfm` | `github` | `2026-12-12` | `e01bc1f99c766fac1f75ef609ad03484aa659587ef1bcc21dc8e830183e60116` |
| `html5-pre-newline-code` | `file` | `github` | `2026-12-12` | `2e16dee7f0111e22dbee359923056d6ed2545940a9cf763aa7f85f7f9c71cb7a` |
| `html5-pre-newline-code-comment` | `gfm` | `github` | `2026-12-12` | `cf1e07e26825ac9c294e5a1b33947a75a0287027810af7127d93944ee06a76a2` |
| `html5-pre-newline-indent` | `file` | `github` | `2026-12-12` | `9878cd9a032a3213ec052612c538813efb9ef4568e0c426e913dac8f50181871` |
| `html5-pre-newline-indent-comment` | `gfm` | `github` | `2026-12-12` | `ed7c9e2ca666ee1acaf092e56005821a30056a237c39fe513f324e0f54c12b8c` |
| `html5-pre-newline-inner` | `file` | `github` | `2026-12-12` | `286f0b8577b5f33a245cde14f57fcc8df3432802370ea60d0fb63b4655d19403` |
| `html5-pre-newline-inner-comment` | `gfm` | `github` | `2026-12-12` | `76c6e3f590291804aa1e9e96f7976d2ddc138b8e9d19d21a0ca0476f9ed4ffa8` |
| `html5-pre-newline-space-line` | `file` | `github` | `2026-12-12` | `15c52623093440044921277daa85e784a7750b6e781159735bb20e9729eb1eab` |
| `html5-pre-newline-space-line-comment` | `gfm` | `github` | `2026-12-12` | `38bb9f10d9533b3bb253a634918e1bf028e5bbc01691f48844791c3cb0e60b96` |
| `html5-quote-open-td-inside` | `file` | `github` | `2026-12-12` | `14656446ad19e6edf09845cff0ecd428141d227903fd99dcc6e46388baa899e3` |
| `html5-quote-open-td-inside-comment` | `gfm` | `github` | `2026-12-12` | `cf9002532c068d2df7afe932c277da77ed9beb28f01ccb59d253b8e31fdb246a` |
| `html5-quote-open-td` | `file` | `github` | `2026-12-12` | `bc6a4ee086614884d596c7f9d903f18deab21e7cfaddf534d4828a5a5585a67c` |
| `html5-quote-open-td-comment` | `gfm` | `github` | `2026-12-12` | `1c5ee5dd3c26fa66acf4bb20869d9712024ed2cd13fe73f15c4bdfbdc4055f77` |
| `html5-real-element-autolink` | `file` | `github` | `2026-12-12` | `e38da07df7c884f6b88e5e28fb0a382a16541b4eb59235aa3446032e8a80fa78` |
| `html5-real-element-autolink-comment` | `gfm` | `github` | `2026-12-12` | `fd57d12516add7afcb51589349ddd56bde3228fbd739279fcd914edcb32f577d` |
| `html5-unclosed-div-align-footnotes` | `file` | `github` | `2026-12-12` | `bdcea95f77ee561e13ef7d6ae07e9b70932b2cf9db6c34f2d327e73c89b4b002` |
| `html5-unclosed-div-align-footnotes-comment` | `gfm` | `github` | `2026-12-12` | `e242cc2a75af7aa38f45d0e3d46e72d34ca54e28fa045a5104d943962848fa53` |
| `html5-unclosed-div-footnotes` | `file` | `github` | `2026-12-12` | `ed591b8cc04549594b7b9f614d4a3d19c807e7eb036b3023df8acc6fb663b4f1` |
| `html5-unclosed-div-footnotes-comment` | `gfm` | `github` | `2026-12-12` | `857e8eaac2de1fd598fa9629c9e6724904de691bc4017ee95f5a8fc75228158a` |
| `html5-unclosed-select-then-para` | `file` | `github` | `2026-12-12` | `3ee440d2273c704e78322ec4f85298dfecd3bf2cee6622ccf2760e9f57003beb` |
| `html5-unclosed-select-then-para-comment` | `gfm` | `github` | `2026-12-12` | `8c15e7b6ef2a327ed496b4ba9e935d93d67aaacfde9f1c2dee317cc4874bcd2e` |
| `html5-unclosed-table-td-then-gfm-table` | `file` | `github` | `2026-12-12` | `bfc2519131a3f21b48e78ebb9349f2a6c826f95a686d9f0c8e7bab78b09aaf30` |
| `html5-unclosed-table-td-then-gfm-table-comment` | `gfm` | `github` | `2026-12-12` | `fd52697858efca14fc4fdd10aa92aea239c2dc9be5750a8df87edb02ea69fc55` |
| `html5-unclosed-table-then-gfm-table` | `file` | `github` | `2026-12-12` | `85caf8a58c277007aa1c93df5ec717be8cae69338c954b1fff414c708298cf01` |
| `html5-unclosed-table-then-gfm-table-comment` | `gfm` | `github` | `2026-12-12` | `bccad254aaa71aa9e1146c4b1340dbce5db228f633b74169aaaf0c6e10df51e4` |
| `html5-align-center-math-p` | `file` | `github` | `2026-12-12` | `54b70920ad1a6b46b26206e3aa73146beaf00fee557f164da3535acae4bafa21` |
| `html5-align-center-math-p-comment` | `gfm` | `github` | `2026-12-12` | `7a9975d91fe077dda7d17eaf2920674191a826b1c54cfe7fa98408cdea649be5` |
| `html5-align-center-math-tight` | `file` | `github` | `2026-12-12` | `bc284de81e106e8131ddb532f2ceace7b95e87510f2518f782ec4b5cc8ac4ff0` |
| `html5-align-center-math-tight-comment` | `gfm` | `github` | `2026-12-12` | `3232fbc950841efcf688b7b521516529da1f2cfaf4a3bb3c75ed20753dfb1b36` |
| `html5-align-center-math` | `file` | `github` | `2026-12-12` | `b962f36f6c3e4f2f8baf6a95996b7b678aaeb636ce15fd4840975179e26a825f` |
| `html5-align-center-math-comment` | `gfm` | `github` | `2026-12-12` | `fcfe1bd62f946cd31e4238bc0cc7e62f02afa8354906340afeb857d033933ca3` |
| `html5-bare-ul-content` | `file` | `github` | `2026-12-12` | `c2b40bc0bd91724be3de8b2c480f6ea0ae48a25e128e20d634339a6b9aa5a8ac` |
| `html5-bare-ul-content-comment` | `gfm` | `github` | `2026-12-12` | `ec79996242a12eaccda22f7fb047ff0af90b7f6ac12af4dce4b85e0dec9c1fbc` |
| `html5-bare-ul-md` | `file` | `github` | `2026-12-12` | `cddf7f7bc96f49e701c460b4194613183ef150971db8b3b5b4f84fde730be7b1` |
| `html5-bare-ul-md-comment` | `gfm` | `github` | `2026-12-12` | `558d0921503da0dbe2ce5eb77f45eeae4e6d774f721d08f0d8bf2156917f9fd8` |
| `github-text-ctl-cr-text` | `file` | `github` | `2026-12-12` | `af1d767edb0def34f6673a8235a6540147a0553344db97eac14e87d03b8a7c99` |
| `github-text-ctl-cr-text-comment` | `gfm` | `github` | `2026-12-12` | `7bf2432b2b1ecf4e88ea0e6daef23a69de10daf45558d5e7018f4ec6e53d08dd` |
| `github-text-ctl-crlf-attr` | `file` | `github` | `2026-12-12` | `5a179bc3185be0aa532be143764213a706201bbfee6e296aeb554a26faf5bf28` |
| `github-text-ctl-crlf-attr-comment` | `gfm` | `github` | `2026-12-12` | `d2db836fdb6dbe2677a3e0ac463c930154deb727a85f4b94b41e8a3e2773cda7` |
| `github-text-ctl-del-c1-attrs` | `file` | `github` | `2026-12-12` | `87b753233580318d34ca0e230da79d2758c360c9bdead577d1325abafdeaab65` |
| `github-text-ctl-del-c1-attrs-comment` | `gfm` | `github` | `2026-12-12` | `e218295ecb2e120ba0a0efb471bb7fa699866e5001ea4148b31ebd693e1a9463` |
| `github-text-ctl-ff-text` | `file` | `github` | `2026-12-12` | `df8e99dbfcfa0e32625235986e69672c8609e09b500fcd7121102acb82a5831e` |
| `github-text-ctl-ff-text-comment` | `gfm` | `github` | `2026-12-12` | `b8c3e3ba5bb13588aab687c8505ce45cbd80e2049c7be9924922226f3e2eeac7` |
| `github-text-ctl-in-attrs` | `file` | `github` | `2026-12-12` | `7a905f74d810ae5ea053878db1a102204add7931b6d230dd28a23f67391d45cb` |
| `github-text-ctl-in-attrs-comment` | `gfm` | `github` | `2026-12-12` | `353bee76b5ff86d1493d7ddfbb35ab6441d4551166d4b6386961eab77cdd6087` |
| `github-text-ctl-in-href-ff-cr` | `file` | `github` | `2026-12-12` | `d9c7c183de03411a02d9afe14348fd20f4b70813fdea9d614eef30040d820184` |
| `github-text-ctl-in-href-ff-cr-comment` | `gfm` | `github` | `2026-12-12` | `6b8fea3a167749382353ce45d60406deee2b4a4e940e2dbc725e1cc0c7b3e682` |
| `github-text-ctl-in-href-tab` | `file` | `github` | `2026-12-12` | `ba11f0c31ac6a097de45414c9e59452c2aa7a334bb5344a3fdeaf32f632bdd32` |
| `github-text-ctl-in-href-tab-comment` | `gfm` | `github` | `2026-12-12` | `889a9dcc9cf097409e63498f217509a3069036be52670ad94a9b455225cd7a67` |
| `github-text-ctl-tab-text` | `file` | `github` | `2026-12-12` | `31757877a2b0e091af690970a3b4e85ce024d521e7ed2da0d9b5cac57a04b5e8` |
| `github-text-ctl-tab-text-comment` | `gfm` | `github` | `2026-12-12` | `e0a457486482330ea0a9770391ca19ea884a094be1d2348102485cf374699ce1` |
| `github-text-id-name-case` | `file` | `github` | `2026-12-12` | `46361264b021664432adc0e84f1569ba395e1778a4ebad8a480facc15faab8e4` |
| `github-text-id-name-case-comment` | `gfm` | `github` | `2026-12-12` | `6095b860961068c0ff2c424d38d14514f39dff5ead1decd9cb45935cf7f2197b` |
| `github-text-id-unicode` | `file` | `github` | `2026-12-12` | `3363148eba5bcfffc73de90e92b1b586ee05ab6fc24141c9f4c1b695e479a067` |
| `github-text-id-unicode-comment` | `gfm` | `github` | `2026-12-12` | `b0605f012f886fd1d72356effbcf37ddd9355af8fa608a4358de9beb4aa8a072` |
| `html5-table-wrapper-caption` | `file` | `github` | `2026-12-12` | `a71fe4c4c3332c8b1b8752f5d837cb4a3190a148e096be3cd823edccbb717d5e` |
| `html5-table-wrapper-caption-comment` | `gfm` | `github` | `2026-12-12` | `5c134c1a22830c3b9380665a77e9f25519edd7750eb6cf171c677081c4ef1256` |
| `html5-table-wrapper` | `file` | `github` | `2026-12-12` | `eccd82140540e73e259d3c01c6f1ac21ba025b4ad16e233bdb31cfe23c9983f7` |
| `html5-table-wrapper-comment` | `gfm` | `github` | `2026-12-12` | `4517c7d574bae40cceaba9a348ca54170d1db03a3a0dbd1012d0fac1f2f3dc4e` |
| `html-tag-set-center-img` | `file` | `github` | `2026-12-12` | `a3b37eb77781e93c00822eaaaedfae47ea568fff48c0fe6a0d8332af195d9055` |
| `html-tag-set-center-img-comment` | `gfm` | `github` | `2026-12-12` | `27cd016d5c81e77b41e115fb8c3a03aff3090ee16edcffefddb8955d5f8b1e46` |
| `html-tag-set-figure-between` | `file` | `github` | `2026-12-12` | `9c39071eb06605550d59b4724c8e06fada4ffe0ebfcda6f4b3088d6fe97deb71` |
| `html-tag-set-figure-between-comment` | `gfm` | `github` | `2026-12-12` | `e89cdedc383db456483f00fa2f500cfd03eff6aa39bc2200d8c0e6ba11b002f8` |
| `html-tag-set-figure-first` | `file` | `github` | `2026-12-12` | `8f7a98ea8c6013bca9f75774f4e97556b324942de9c70740267b3376b2e3f253` |
| `html-tag-set-figure-first-comment` | `gfm` | `github` | `2026-12-12` | `2fde0ee86d3a0d433241560f51c9b58f67fc4123ad04f1a5743adbfaae746e96` |
| `html-tag-set-figure-last` | `file` | `github` | `2026-12-12` | `9e5d9f26341acc893f6c25f11f7a5e08b9906cc64a2082c6db09576bf5a4521b` |
| `html-tag-set-figure-last-comment` | `gfm` | `github` | `2026-12-12` | `8ff1c60221c426f9af3f483c64c3a88210d953d3a9020afee8103cf6277ba0b2` |
| `html-tag-set-figure-markdown` | `file` | `github` | `2026-12-12` | `34e1aa915f42d0e14d26215ab40aaccfff273ecbc3165b44f15c1e06701bf0d4` |
| `html-tag-set-figure-markdown-comment` | `gfm` | `github` | `2026-12-12` | `d8c9b5c43b9d9aeb74644ea69dc990fcfd4aaf01f1aeefd6d662799d7aeb1eca` |
| `html-tag-set-figure-none` | `file` | `github` | `2026-12-12` | `11cebcc113219a263c976fea5893e51abe852b1df09a638e5f19907417a4d20c` |
| `html-tag-set-figure-none-comment` | `gfm` | `github` | `2026-12-12` | `6923a836447d3a4c658e8dbe54b971be7d2650d21a6cadfe4fd153b24023cf71` |
| `html-tag-set-img-root` | `file` | `github` | `2026-12-12` | `2e57f037acc82c489c51563ea9049b17eea9d8d6651ac55280e39438a79fd409` |
| `html-tag-set-img-root-comment` | `gfm` | `github` | `2026-12-12` | `27cd016d5c81e77b41e115fb8c3a03aff3090ee16edcffefddb8955d5f8b1e46` |
| `html-tag-set-reach-beside-text-root` | `file` | `github` | `2026-12-12` | `0ce20dfd59db771f06cb6cc9dc0db799058c466afff472fc463371c6bf9ead68` |
| `html-tag-set-reach-beside-text-root-comment` | `gfm` | `github` | `2026-12-12` | `dc7aac4ea2a4024c0ac8e10ba8ba80375759b95203487f663e6a3a7f54e952d8` |
| `html-tag-set-reach-beside-text` | `file` | `github` | `2026-12-12` | `e1f7c5d6e2cf29e3eeb95b1f32c15862d74dc4886829f8e22ac680b8c107de5f` |
| `html-tag-set-reach-beside-text-comment` | `gfm` | `github` | `2026-12-12` | `64b4eb18c5cad1cdef52816ac9031ba050bde6943617d7a37214882d0537824a` |
| `html-tag-set-reach-blockquote` | `file` | `github` | `2026-12-12` | `3fe018fc03bf3c60925648bce0f433210e38c2e5f196fa1bf24728dbffb9a89c` |
| `html-tag-set-reach-blockquote-comment` | `gfm` | `github` | `2026-12-12` | `261bddf58c902838ee92c2ade67cf6900e4dff45ad45e855e77c68d6b6a9cc98` |
| `html-tag-set-reach-center-b` | `file` | `github` | `2026-12-12` | `93a3180b5ae839d690ae71b509c63a794d58aaf6ba6bfbc0c3e6cfcd1c6c63e1` |
| `html-tag-set-reach-center-b-comment` | `gfm` | `github` | `2026-12-12` | `18555b9e1a4bdd854dc427c09c8b769938504122fdcd0d19a960878fbd37ceb5` |
| `html-tag-set-reach-center-beside-text` | `file` | `github` | `2026-12-12` | `52fb2b4b1414d9de7914f3c70a72a59f97cbc2546b074e77fbf43c99477a850d` |
| `html-tag-set-reach-center-beside-text-comment` | `gfm` | `github` | `2026-12-12` | `a104e7268e378919edc432ff0e26f45789361155736d2d62a70d5167b8aa1154` |
| `html-tag-set-reach-center-linked` | `file` | `github` | `2026-12-12` | `a82914da7f8e4d8435b46eb3afb5ec8cb22e01099a3432876a8ddc9dfb3e613c` |
| `html-tag-set-reach-center-linked-comment` | `gfm` | `github` | `2026-12-12` | `963ef1c3dd90b600c77800a9716845457f54d95d66d52c3561c57d24fc7b4475` |
| `html-tag-set-reach-center-picture` | `file` | `github` | `2026-12-12` | `8227261191b9d6244f2aaad20ee6bc60f912cc305ccc417be5e5ae52365bf81b` |
| `html-tag-set-reach-center-picture-comment` | `gfm` | `github` | `2026-12-12` | `a19d9791b65a75b6e063f17fb1eacded0a92dbe640935b307a9feddcdf46b662` |
| `html-tag-set-reach-center-text` | `file` | `github` | `2026-12-12` | `e09f55f64780eb3e9cb93ee3a96a06a070b9c4901c6bf71d36578d765753c769` |
| `html-tag-set-reach-center-text-comment` | `gfm` | `github` | `2026-12-12` | `f78e21e5656400918200dc775144a56580fb66ad4dc97a539456b91886cbd3b1` |
| `html-tag-set-reach-center-two-imgs` | `file` | `github` | `2026-12-12` | `e8328d930b5340702bd9731bbb1d17285fc74d4dc52fc0a0ab185c0b42c086d6` |
| `html-tag-set-reach-center-two-imgs-comment` | `gfm` | `github` | `2026-12-12` | `0152956344d3feb21a463fea69ea7d4bd44b40baec77bedb7f654249ce762063` |
| `html-tag-set-reach-dd` | `file` | `github` | `2026-12-12` | `a4d1ae90da6174befa81523d29eff4acdc93ae7ed32aea57710b8071bc30e842` |
| `html-tag-set-reach-dd-comment` | `gfm` | `github` | `2026-12-12` | `d4cb6569fa9acad918fadd7e7cc799bd60fda7c42be700a457d252a053cf0b06` |
| `html-tag-set-reach-details` | `file` | `github` | `2026-12-12` | `dcf0a98e6390e0fc6ef80ba5866ef1a98f30c73b9e1b815bee08ef3e9ec2eb47` |
| `html-tag-set-reach-details-comment` | `gfm` | `github` | `2026-12-12` | `09f8235965d3395f58bc73296636edc1efdc2a9ee274848b08ef3fb033118b01` |
| `html-tag-set-reach-div` | `file` | `github` | `2026-12-12` | `986603caaa2fe52f218936ae302007eae848abb07dcaeed82b6d2affe54d9947` |
| `html-tag-set-reach-div-comment` | `gfm` | `github` | `2026-12-12` | `97e5b98a4143866102ffff32181b6dfde917fd1aead5e410a97acd1374bc0fdb` |
| `html-tag-set-reach-figure-text-img` | `file` | `github` | `2026-12-12` | `a159bc06b503aa1a38a4f9ed1cc2ee613f7f6342d47e202803b5bcbe5e5b8c48` |
| `html-tag-set-reach-figure-text-img-comment` | `gfm` | `github` | `2026-12-12` | `a104e7268e378919edc432ff0e26f45789361155736d2d62a70d5167b8aa1154` |
| `html-tag-set-reach-float-alone-tight` | `file` | `github` | `2026-12-12` | `4959e36f968bbf8e482f3875b1e6e3d99eabba17d83f3a664b810511e30b0f9d` |
| `html-tag-set-reach-float-alone-tight-comment` | `gfm` | `github` | `2026-12-12` | `544e24b6139b7f517588c9a362e085b0f7f2a270cc1cf9b7f7c1ad30f2da20c7` |
| `html-tag-set-reach-float-alone` | `file` | `github` | `2026-12-12` | `eb76f232861c4ac87984bec57e5e38e883057ef90b672a2c75099d546b160bdd` |
| `html-tag-set-reach-float-alone-comment` | `gfm` | `github` | `2026-12-12` | `b7cd0d7f18c2294c43b02dd2e4bee041283c91b7be6e2b579507966b2c228b8f` |
| `html-tag-set-reach-li` | `file` | `github` | `2026-12-12` | `4d9167894b7a25f2cad99d66af134bcd6a7d1a94758111682e541a70e121be12` |
| `html-tag-set-reach-li-comment` | `gfm` | `github` | `2026-12-12` | `e49977b51102bbe194cf6226b457dac7377bc8d1260c8bd71262e8a9f4cc300b` |
| `html-tag-set-reach-linked-root` | `file` | `github` | `2026-12-12` | `e2f245bbb4fc788bc3cb0fbf15e86a0cfbeddc9c06ad9f9d99c63a01ce7d533a` |
| `html-tag-set-reach-linked-root-comment` | `gfm` | `github` | `2026-12-12` | `19a00dd75f569c8d966d6685a7a1b0974b6af3628502651dce506b27e12e0c88` |
| `html-tag-set-reach-root-img-then-b` | `file` | `github` | `2026-12-12` | `7d3492f1cc10b19bd98795db365f10f41d9966f2bfe5ae19fac1c60c82de6f9d` |
| `html-tag-set-reach-root-img-then-b-comment` | `gfm` | `github` | `2026-12-12` | `1a921bbaafa1edcca3d998f289c9582efaea26cf5ed6298e7c9145462191447f` |
| `html-tag-set-reach-root-two-imgs` | `file` | `github` | `2026-12-12` | `0db25a72836a021b339dcbe9260f8f5b32e869e04e89de605d255f5004269830` |
| `html-tag-set-reach-root-two-imgs-comment` | `gfm` | `github` | `2026-12-12` | `1801faf526e18adb09d273887a30c8be366d7ad3626836ca1714b5a0202181d1` |
| `html-tag-set-reach-td` | `file` | `github` | `2026-12-12` | `fef610cdddc4487a5cc0bf28d63e57d9a44cf3e3b59e062c0701bb6c9c5dee24` |
| `html-tag-set-reach-td-comment` | `gfm` | `github` | `2026-12-12` | `e5f6a32789ed7bd5fe71b7201b6e3f1a5ac9b8b57ac6b83e3095c6b2f4b9a6ab` |
| `github-text-id-final-sigma` | `file` | `github` | `2026-12-12` | `b53a8ad9afc62d363923b7b91571c3baf4e9bf9dd66133ec81e9b9bb84463145` |
| `github-text-id-final-sigma-comment` | `gfm` | `github` | `2026-12-12` | `cd578eeeebbad8a633f74f8ce56471824e1e2a2631e1961cd7d6d7cdf0f311bf` |
| `github-text-cr-entity-both` | `file` | `github` | `2026-12-14` | `d200a491612c2e926946b7d13f75d3573a18e3faa5fc9c082332b72cb01c06c2` |
| `github-text-cr-entity-both-comment` | `gfm` | `github` | `2026-12-14` | `640b3b4111cced5de4bb980c9bd99453a554d543e597fa199afca2721fd4e1ae` |
| `list-nesting-ten-per-kind` | `file` | `github` | `2026-12-14` | `f0b1cb17bf2e813e90119634e967c3205a35cdeb34bc22716dcedbc4636da085` |
| `list-nesting-ten-per-kind-comment` | `gfm` | `github` | `2026-12-14` | `d9c216fd13b4250a1c623eab722c2ce185c8d2955581f1ac3c657e2cd26be8ee` |
| `list-nesting-mixed-kinds-22` | `file` | `github` | `2026-12-14` | `f67bf8dd297969ea3741c94679c56a18d8d594e0975ada34711016f11121c996` |
| `list-nesting-mixed-kinds-22-comment` | `gfm` | `github` | `2026-12-14` | `5ef6bbe6bc46810ebad689584dd9b6f4fe149e429a33e97594353143cc476ea8` |
| `list-nesting-html-lists` | `file` | `github` | `2026-12-14` | `abbf74f949ecd90146c1cab36069a4536d63c3c44b1baa40e9380b7f91ca86b9` |
| `list-nesting-html-lists-comment` | `gfm` | `github` | `2026-12-14` | `88a86b8f915418a94862ba07f5ac05f2e2c4cb2d28ed8c1a63cf832736e9104b` |
| `list-nesting-html-in-markdown` | `file` | `github` | `2026-12-14` | `ea9dc7e15b4bb2783bab58b97420a48050e706acd0a4f982fc323c9132d95342` |
| `list-nesting-html-in-markdown-comment` | `gfm` | `github` | `2026-12-14` | `085efd917cd69cb58b6fe030247e8477e31c6eef3a1ef6d11630fd6830439caf` |
| `list-nesting-html-tail` | `file` | `github` | `2026-12-14` | `1c411bfa51da977c5d54d89eb8eff20da4b6f265d0b91b8653760301e54ec888` |
| `list-nesting-html-tail-comment` | `gfm` | `github` | `2026-12-14` | `c3216e2ade9422fd093f25800bd41014f47e9dd61d5b96337f8c22d9dc356d3e` |
| `list-nesting-through-quote` | `file` | `github` | `2026-12-14` | `3d155156ab6ed95a2cbac6bbda5d0d4f083c48e73627f8b079f8c28fbe32d3b7` |
| `list-nesting-through-quote-comment` | `gfm` | `github` | `2026-12-14` | `7c466301ec7d7ebf4ef7164a0338b4ec4f0ba699a2927e08e352795c464c160f` |
| `list-nesting-footnote-ordered` | `file` | `github` | `2026-12-14` | `e2cf97117167a2e231be599e13220faf5eb78afd1a92ef066a66cd957d927a46` |
| `list-nesting-footnote-ordered-comment` | `gfm` | `github` | `2026-12-14` | `13cdeb7d4fda3325756bfddbcb7e4d1a48e8ce3607eea48b9a70a4c41d70d4a1` |
| `list-nesting-parent-tail` | `file` | `github` | `2026-12-14` | `ec3100991ec1c65a218fa0257743588248fc33ad246c1fb924d3ce6db55c5e35` |
| `list-nesting-parent-tail-comment` | `gfm` | `github` | `2026-12-14` | `28d1a6cdfbe958886a84d9c8a9a70be92670c26b8dd2233b383dc43b3b25a9b7` |
| `list-nesting-quote-host` | `file` | `github` | `2026-12-14` | `505a11fdc5f2721c24919bdd8a535f38a64f1d1ddabeef08eedb7f7e277d49f3` |
| `list-nesting-quote-host-comment` | `gfm` | `github` | `2026-12-14` | `d46a40c287e5d532a747ecbc6e648d8d8a0f7d40d7953c6317ff426db2dfeceb` |
| `list-nesting-html-top-in-item` | `file` | `github` | `2026-12-14` | `27dcdf8729e6e8ecb834070873ed83ee44c3c3c469e0542c5301aa482f869741` |
| `list-nesting-html-top-in-item-comment` | `gfm` | `github` | `2026-12-14` | `f6b3b35843df8addf65ed38774c21ee6de0eeb9e52cbd14d25ae4a0a1d6a5021` |
| `list-nesting-loose-into-tight` | `file` | `github` | `2026-12-14` | `44bf281b600356d53f295a469230f941c7efde4c6946296665cd6d3ba8844b43` |
| `list-nesting-loose-into-tight-comment` | `gfm` | `github` | `2026-12-14` | `d7058145887710e6282b0f5b465d175b5c503521c8571bcc49d6ac4aff18be26` |

### Recorded Exceptions

Fixtures whose engine output differs from GitHub's recording. Each carries its engine output in `manifest.json` (`expectedEngineHtml`, or `expectedEngineSha256` of the normalized HTML), so the gate holds the engine to that output. The Area column is the fixture's `targetCard`, the area of the engine whose behaviour the fixture checks; it says where the difference lives. The Reason column states the difference, or why the engine keeps its output.

| Fixture ID | Area | Reason |
| :--- | :--- | :--- |
| `nested-links-html-block` | `engine-html-semantics` | GitHub writes the raw `div`'s first child with no newline after `<div>`; the engine keeps the source newline after `<div>`. |
| `inline-unclosed-formatting-tag` | `engine-html-semantics` | GitHub carries the unclosed `<b>` over the next paragraph and reconstructs `<i>` around the final newline; the engine closes `<b>` and `<i>` at the end of each paragraph. |
| `inline-crossed-formatting-tags` | `engine-html-semantics` | GitHub reconstructs the italic after the crossed `</b>`, giving `<i> italic</i>`; the engine leaves ` italic` outside any element. |
| `emoji-image-only-octocat` | `engine-github-preset-emoji` | GitHub renders :octocat: as a remote githubassets.com <img>; image-only gemoji stay literal text to preserve remote-image privacy. |
| `container-nesting-cap` | `engine-budgets` | maxNestingDepth defaults to 64 as a hostile-input guard, so deeper quotes parse as text while GitHub nests every level. The guard is deliberate, so the output differs from GitHub by design. |
| `heading-slug-empty` | `engine-github-slugs-footnotes` | GitHub gives the third empty-slug heading (`### ***` after `#` and `## 😀`) no anchor and no markdown-heading wrapper; probes of the same text alone and after `#` give an anchor, so no single slug rule derives it. |
| `html-multi-attr-align-blank-lines` | `engine-html-semantics` | GitHub writes `<p></p>` for the unmatched `</p>` after the right-aligned paragraph; the engine writes nothing for it. |
| `html-unknown-block-elements` | `engine-html-semantics` | GitHub's file view removes `<video>` together with its fallback text, leaving `<p></p>`; the engine drops the tags and keeps the text. |
| `html-pre-leading-newline` | `engine-html-core-model` | GitHub's HTML serializer drops the newline after <pre>; toHtml passes HTML blocks through verbatim. |
| `html-named-entities-full` | `engine-html-core-model` | GitHub decodes named entities in HTML blocks; toHtml keeps the source text. |
| `img-align` | `engine-html-semantics` | GitHub wraps each root `<img>` in its own paragraph, keeps each `<picture>` with its `<source>`, and writes no `alt` on an `<img>` written without one; the engine leaves the root images bare, writes each picture as its fallback `<img>`, and gives the images in paragraphs an empty `alt`. Every `align` value matches. |
| `html-table-structure-and-rows` | `engine-html-core-model` | GitHub re-serializes HTML tables (caption, thead and whitespace); toHtml passes them through verbatim. Engine output is held as a SHA-256 of the normalized HTML because it is 36 KB; input is corpus/github/inputs/html-table-structure-and-rows.md. |
| `html-details-no-summary` | `engine-html-semantics` | GitHub inserts `<summary>Details</summary>` into a `<details>` that has none; the engine writes the `<details>` without a summary. |
| `html-deep-fragment-cap` | `engine-html-core-model` | GitHub's re-serialization drops newlines between tags; toHtml passes the fragment through verbatim. |
| `fence-languages` | `engine-flutter-render-options-theme` | GitHub names a highlighted fence by its grammar scope, so `Dart` and `DART` are `dart`, `py` and `python3` are `python`, `rb` and `ruby,linenos` are `ruby`, `C#` is `cs`, `objective-c` is `objc` and `txt` takes a text scope with no source name, and draws `mermaid`, `geojson`, `topojson` and `stl` as diagram placeholders; the engine writes each fence as `<pre><code class="language-…">` with its info string as written. |
| `copy-frontmatter-and-footnote-backlinks` | `engine-text-and-lines` | GitHub's file view draws the YAML frontmatter as a table above the body; `github()` extracts it as a `FrontmatterNode`, which `toHtml` does not write. |
| `frontmatter-nested-yaml` | `engine-flutter-block-builders` | GitHub's file view draws the YAML frontmatter as a table, the nested map as a nested table; `github()` extracts it as a `FrontmatterNode`, which `toHtml` does not write. |
| `html5-after-td` | `engine-html-semantics` | GitHub fosters the text between `</td>` and `<td>` before the table; the engine keeps it inside the row between the cells. |
| `html5-after-td-comment` | `engine-html-semantics` | GitHub fosters the text between `</td>` and `<td>` before the table; the engine keeps it inside the row between the cells. |
| `html5-br-p` | `engine-html-semantics` | GitHub turns `</br>` into `<br>` and splits `<b>x <div>y</div> z</b>` around the `div`, closing the paragraph before it and writing `<p></p>` for its own `</p>`; the engine drops `</br>` and keeps `x y z` in one `<b>` inside the paragraph. |
| `html5-br-p-comment` | `engine-html-semantics` | GitHub turns `</br>` into `<br>` and splits `<b>x <div>y</div> z</b>` around the `div`, closing the paragraph before it and writing `<p></p>` for its own `</p>`; the engine drops `</br>` and keeps `x y z` in one `<b>` inside the paragraph. |
| `html5-captions` | `engine-html-semantics` | GitHub draws a raw `<table>` inside a paragraph, a tight list item and an ATX heading as a table, closing the paragraph first, and fosters the caption-in-cell text before the table as `yCapC2`; the engine keeps only the text of those tables and leaves `C2y` inside the cell. |
| `html5-captions-comment` | `engine-html-semantics` | GitHub draws a raw `<table>` inside a paragraph, a tight list item and an ATX heading as a table, closing the paragraph first, and fosters the caption-in-cell text before the table as `yCapC2`; the engine keeps only the text of those tables and leaves `C2y` inside the cell. |
| `html5-cdata-pi` | `engine-html-semantics` | GitHub writes the text left after a CDATA section or a processing instruction that ends at the first `>` with `>` escaped (`]]&gt;`, `?&gt;`); the engine writes that text of the HTML block through as written. |
| `html5-cdata-pi-comment` | `engine-html-semantics` | GitHub writes the text left after a CDATA section or a processing instruction that ends at the first `>` with `>` escaped (`]]&gt;`, `?&gt;`); the engine writes that text of the HTML block through as written. |
| `html5-cell-markdown` | `engine-html-semantics` | GitHub keeps the Markdown after the blank line inside the open `<td>`; the engine closes the table at the end of its HTML block and draws the Markdown after it, with the second `<td>` left bare. |
| `html5-cell-markdown-comment` | `engine-html-semantics` | GitHub keeps the Markdown after the blank line inside the open `<td>`; the engine closes the table at the end of its HTML block and draws the Markdown after it, with the second `<td>` left bare. |
| `html5-entities` | `engine-html-semantics` | GitHub decodes character references in raw HTML text by HTML5's rules, legacy names without a semicolon included (`&amp c` gives `&`); the engine writes the references as the source spells them. |
| `html5-entities-comment` | `engine-html-semantics` | GitHub decodes character references in raw HTML text by HTML5's rules, legacy names without a semicolon included (`&amp c` gives `&`); the engine writes the references as the source spells them. |
| `html5-iframe-url` | `engine-html-semantics` | GitHub's file view autolinks the escaped text of the tag-filtered `<iframe>`, so the link text holds `&gt;` and the last `href` holds `&lt;/iframe&gt;`; the engine writes `>` in the link text and `&amp;lt;` in that `href`. |
| `html5-iframe-url-comment` | `engine-html-semantics` | GitHub writes the text of the tag-filtered `<iframe>` with `>` escaped as `&gt;`; the engine writes `>` unescaped. |
| `html5-list-open-td` | `engine-html-semantics` | GitHub keeps the rest of the document inside the unclosed `<td>`, starting the cell with `<p></p>`; the engine drops the table markup and continues the list after it. |
| `html5-list-open-td-comment` | `engine-html-semantics` | GitHub keeps the rest of the document inside the unclosed `<td>`, starting the cell with `<p></p>`; the engine drops the table markup and continues the list after it. |
| `html5-open-b` | `engine-html-semantics` | GitHub carries the `<b>` left open in the paragraph over the next paragraph; the engine closes it at the end of its paragraph. |
| `html5-open-b-comment` | `engine-html-semantics` | GitHub carries the `<b>` left open in the paragraph over the next paragraph; the engine closes it at the end of its paragraph. |
| `html5-table-in-table` | `engine-html-semantics` | GitHub closes the first table at a `<table>` that follows `</tr>` and starts a second table beside it; the engine nests the second table inside the first table's body. |
| `html5-table-in-table-comment` | `engine-html-semantics` | GitHub closes the first table at a `<table>` that follows `</tr>` and starts a second table beside it; the engine nests the second table inside the first table's body. |
| `html5-apos-attr` | `engine-html-semantics` | GitHub writes the decoded `'` in the `href` and wraps the root `<img>` in its own paragraph; the engine writes `&#x27;` in the `href` and leaves the `<img>` bare. |
| `html5-apos-attr-comment` | `engine-html-semantics` | GitHub writes the decoded `'` in the `href` and wraps the root `<img>` in its own paragraph; the engine writes `&#x27;` in the `href` and leaves the `<img>` bare. |
| `html5-bare-li-under-b-ol` | `engine-html-semantics` | GitHub reconstructs the open `<b>` inside the ordered list around the second item and carries it past the list over the next paragraph; the engine closes it inside the first item. |
| `html5-bare-li-under-b-ol-comment` | `engine-html-semantics` | GitHub reconstructs the open `<b>` inside the ordered list around the second item and carries it past the list over the next paragraph; the engine closes it inside the first item. |
| `html5-bare-li-under-b-ul` | `engine-html-semantics` | GitHub reconstructs the open `<b>` inside the unordered list around the second item and carries it past the list over the next paragraph; the engine closes it inside the first item. |
| `html5-bare-li-under-b-ul-comment` | `engine-html-semantics` | GitHub reconstructs the open `<b>` inside the unordered list around the second item and carries it past the list over the next paragraph; the engine closes it inside the first item. |
| `html5-gfm-cell-block` | `engine-html-semantics` | GitHub keeps the raw `<ul>` and `<div>` in the GFM pipe cells as block elements; the engine drops their tags and keeps only their text (`ax`, `bdc`). |
| `html5-gfm-cell-block-comment` | `engine-html-semantics` | GitHub keeps the raw `<ul>` and `<div>` in the GFM pipe cells as block elements; the engine drops their tags and keeps only their text (`ax`, `bdc`). |
| `html5-li-after-open-div-md` | `engine-html-semantics` | GitHub writes `</li>` directly after the `div` that the next `<li>` closes; the engine writes a newline between them. |
| `html5-li-after-open-div-md-comment` | `engine-html-semantics` | GitHub writes `</li>` directly after the `div` that the next `<li>` closes; the engine writes a newline between them. |
| `html5-numeric-refs` | `engine-html-semantics` | GitHub writes the characters HTML5 decodes from the numeric references in raw HTML (`&#65` as `A`, `&#0;` as U+FFFD, `&#x80;` as `€`); the engine writes the raw-HTML references as spelled. |
| `html5-numeric-refs-comment` | `engine-html-semantics` | GitHub writes the characters HTML5 decodes from the numeric references in raw HTML (`&#65` as `A`, `&#0;` as U+FFFD, `&#x80;` as `€`); the engine writes the raw-HTML references as spelled. |
| `html5-open-b-block-all` | `engine-html-semantics` | GitHub carries the `<b>` left open in the HTML block over every later block to the end of the document; the engine closes it at the end of its HTML block. |
| `html5-open-b-block-all-comment` | `engine-html-semantics` | GitHub carries the `<b>` left open in the HTML block over every later block to the end of the document; the engine closes it at the end of its HTML block. |
| `html5-open-b-block-fence` | `engine-html-semantics` | GitHub carries the `<b>` left open in the HTML block over the fenced code block and the paragraph after it; the engine closes it at the end of its HTML block. |
| `html5-open-b-block-fence-comment` | `engine-html-semantics` | GitHub carries the `<b>` left open in the HTML block over the fenced code block and the paragraph after it; the engine closes it at the end of its HTML block. |
| `html5-open-b-block-heading` | `engine-html-semantics` | GitHub carries the `<b>` left open in the HTML block over the heading and the paragraph after it; the engine closes it at the end of its HTML block. |
| `html5-open-b-block-heading-comment` | `engine-html-semantics` | GitHub carries the `<b>` left open in the HTML block over the heading and the paragraph after it; the engine closes it at the end of its HTML block. |
| `html5-open-b-block-list` | `engine-html-semantics` | GitHub carries the `<b>` left open in the HTML block over the list and the paragraph after it; the engine closes it at the end of its HTML block. |
| `html5-open-b-block-list-comment` | `engine-html-semantics` | GitHub carries the `<b>` left open in the HTML block over the list and the paragraph after it; the engine closes it at the end of its HTML block. |
| `html5-open-b-block-para` | `engine-html-semantics` | GitHub carries the `<b>` left open in the HTML block over both later paragraphs; the engine closes it at the end of its HTML block. |
| `html5-open-b-block-para-comment` | `engine-html-semantics` | GitHub carries the `<b>` left open in the HTML block over both later paragraphs; the engine closes it at the end of its HTML block. |
| `html5-open-b-block-quote` | `engine-html-semantics` | GitHub carries the `<b>` left open in the HTML block over the block quote and the paragraph after it; the engine closes it at the end of its HTML block. |
| `html5-open-b-block-quote-comment` | `engine-html-semantics` | GitHub carries the `<b>` left open in the HTML block over the block quote and the paragraph after it; the engine closes it at the end of its HTML block. |
| `html5-open-b-block-table` | `engine-html-semantics` | GitHub carries the `<b>` left open in the HTML block over the GFM table and the paragraph after it; the engine closes it at the end of its HTML block. |
| `html5-open-b-block-table-comment` | `engine-html-semantics` | GitHub carries the `<b>` left open in the HTML block over the GFM table and the paragraph after it; the engine closes it at the end of its HTML block. |
| `html5-raw-end-blockquote` | `engine-html-semantics` | GitHub closes the quote at the raw `</blockquote>`, so `still` follows at the top level; the engine keeps `still` inside the quote. |
| `html5-raw-end-blockquote-comment` | `engine-html-semantics` | GitHub closes the quote at the raw `</blockquote>`, so `still` follows at the top level; the engine keeps `still` inside the quote. |
| `html5-raw-end-div-align` | `engine-html-semantics` | GitHub closes the aligned `div` at the stray `</div>` and keeps `two` at the top level after it; the engine drops `two`. |
| `html5-raw-end-div-align-comment` | `engine-html-semantics` | GitHub closes the aligned `div` at the stray `</div>` and keeps `two` at the top level after it; the engine drops `two`. |
| `html5-raw-end-li` | `engine-html-semantics` | GitHub closes the item at the raw `</li>`, leaving `still` a bare child of the list between the items; the engine keeps `still` inside the first item. |
| `html5-raw-end-li-comment` | `engine-html-semantics` | GitHub closes the item at the raw `</li>`, leaving `still` a bare child of the list between the items; the engine keeps `still` inside the first item. |
| `html5-raw-end-ul` | `engine-html-semantics` | GitHub closes the inner list at the raw `</ul>`, and cmark's own end tags then close the outer item and list, so `<li>next</li>` stands bare at the top level; the engine keeps `still` in the inner item and `next` in the outer list. |
| `html5-raw-end-ul-comment` | `engine-html-semantics` | GitHub closes the inner list at the raw `</ul>`, and cmark's own end tags then close the outer item and list, so `<li>next</li>` stands bare at the top level; the engine keeps `still` in the inner item and `next` in the outer list. |
| `html5-select` | `engine-html-semantics` | GitHub drops the `<b>` inside `<select>` and keeps its text; the engine keeps the `<b>` element. |
| `html5-select-comment` | `engine-html-semantics` | GitHub drops the `<b>` inside `<select>` and keeps its text; the engine keeps the `<b>` element. |
| `html5-star-b` | `engine-html-semantics` | GitHub reconstructs `<b>` after the emphasis closes (`<b> c</b>`) and carries it over the next paragraph; the engine leaves ` c` bare and ends `<b>` inside the emphasis. |
| `html5-star-b-comment` | `engine-html-semantics` | GitHub reconstructs `<b>` after the emphasis closes (`<b> c</b>`) and carries it over the next paragraph; the engine leaves ` c` bare and ends `<b>` inside the emphasis. |
| `html5-td-in-b-table` | `engine-html-semantics` | GitHub fosters an empty `<b></b>` before the table and keeps the cell normal; the engine keeps the `<b>` inside the row around the cell. |
| `html5-td-in-b-table-comment` | `engine-html-semantics` | GitHub fosters an empty `<b></b>` before the table and keeps the cell normal; the engine keeps the `<b>` inside the row around the cell. |
| `html5-uri-escape` | `engine-html-semantics` | GitHub writes `href` and `src` values as the author wrote them and wraps each root `<img>` in its own paragraph; the engine percent-encodes spaces and non-ASCII characters, leaves the root images bare and gives the inline images an empty `alt`. |
| `html5-uri-escape-comment` | `engine-html-semantics` | GitHub writes `href` and `src` values as the author wrote them and wraps each root `<img>` in its own paragraph; the engine percent-encodes spaces and non-ASCII characters, leaves the root images bare and gives the inline images an empty `alt`. |
| `html5-c1-literal` | `engine-html-semantics` | GitHub writes the C1 references in raw HTML as the windows-1252 characters they map to (`€`, `…`, `Ÿ`) and wraps the root `<img>` in its own paragraph; the engine writes the raw-HTML references as spelled and leaves the `<img>` bare. |
| `html5-c1-literal-comment` | `engine-html-semantics` | GitHub writes the C1 references in raw HTML as the windows-1252 characters they map to (`€`, `…`, `Ÿ`) and wraps the root `<img>` in its own paragraph; the engine writes the raw-HTML references as spelled and leaves the `<img>` bare. |
| `html5-open-a-href-then-link` | `engine-html-semantics` | GitHub writes the paragraph directly after the closed `</a>` with no newline between; the engine writes a newline there. |
| `html5-open-a-href-then-link-comment` | `engine-html-semantics` | GitHub writes the paragraph directly after the closed `</a>` with no newline between; the engine writes a newline there. |
| `html5-open-a-name-then-link` | `engine-html-semantics` | GitHub writes the paragraph directly after the closed `</a>` with no newline between; the engine writes a newline there. |
| `html5-open-a-name-then-link-comment` | `engine-html-semantics` | GitHub writes the paragraph directly after the closed `</a>` with no newline between; the engine writes a newline there. |
| `html5-open-a-name-then-para` | `engine-html-semantics` | GitHub's open `<a name>` takes in the rest of the document; the engine closes it at the end of its HTML block. |
| `html5-open-a-name-then-para-comment` | `engine-html-semantics` | GitHub's open `<a name>` takes in the rest of the document; the engine closes it at the end of its HTML block. |
| `html5-open-a-title-then-link` | `engine-html-semantics` | GitHub removes an `<a>` with neither `href` nor `name` and keeps its content; the engine keeps the `<a title>`. |
| `html5-open-a-title-then-link-comment` | `engine-html-semantics` | GitHub removes an `<a>` with neither `href` nor `name` and keeps its content; the engine keeps the `<a title>`. |
| `html5-pre-newline-1-then-caption` | `engine-html-semantics` | GitHub drops the line feed after `<pre>` in a block where it also repairs a caption; the engine keeps it. |
| `html5-pre-newline-1-then-caption-comment` | `engine-html-semantics` | GitHub drops the line feed after `<pre>` in a block where it also repairs a caption; the engine keeps it. |
| `html5-pre-newline-1` | `engine-html-semantics` | GitHub drops the line feed after `<pre>`; the engine keeps it. |
| `html5-pre-newline-1-comment` | `engine-html-semantics` | GitHub drops the line feed after `<pre>`; the engine keeps it. |
| `html5-pre-newline-2-after-caption-block` | `engine-html-semantics` | GitHub's `<pre>` takes in the next paragraph and writes `<p></p>` for that paragraph's own end tag; the engine closes the `<pre>` at the end of its HTML block and draws `line` as a paragraph after it. |
| `html5-pre-newline-2-after-caption-block-comment` | `engine-html-semantics` | GitHub's `<pre>` takes in the next paragraph and writes `<p></p>` for that paragraph's own end tag; the engine closes the `<pre>` at the end of its HTML block and draws `line` as a paragraph after it. |
| `html5-pre-newline-2-after-caption-line` | `engine-html-semantics` | GitHub's `<pre>` takes in the next paragraph and writes `<p></p>` for that paragraph's own end tag; the engine closes the `<pre>` at the end of its HTML block and draws `line` as a paragraph after it. |
| `html5-pre-newline-2-after-caption-line-comment` | `engine-html-semantics` | GitHub's `<pre>` takes in the next paragraph and writes `<p></p>` for that paragraph's own end tag; the engine closes the `<pre>` at the end of its HTML block and draws `line` as a paragraph after it. |
| `html5-pre-newline-2-then-caption` | `engine-html-semantics` | GitHub drops both leading line feeds after `<pre>` in a block where it also repairs a caption; the engine keeps them. |
| `html5-pre-newline-2-then-caption-comment` | `engine-html-semantics` | GitHub drops both leading line feeds after `<pre>` in a block where it also repairs a caption; the engine keeps them. |
| `html5-pre-newline-2` | `engine-html-semantics` | GitHub drops both leading line feeds after `<pre>`; the engine keeps them. |
| `html5-pre-newline-2-comment` | `engine-html-semantics` | GitHub drops both leading line feeds after `<pre>`; the engine keeps them. |
| `html5-pre-newline-3` | `engine-html-semantics` | GitHub drops all three leading line feeds after `<pre>`; the engine keeps them. |
| `html5-pre-newline-3-comment` | `engine-html-semantics` | GitHub drops all three leading line feeds after `<pre>`; the engine keeps them. |
| `html5-pre-newline-5` | `engine-html-semantics` | GitHub drops three of the five leading line feeds after `<pre>`; the engine keeps all five. |
| `html5-pre-newline-5-comment` | `engine-html-semantics` | GitHub drops three of the five leading line feeds after `<pre>`; the engine keeps all five. |
| `html5-pre-newline-indent` | `engine-html-semantics` | GitHub drops both leading line feeds after `<pre>` and keeps the indent of the line; the engine keeps the line feeds. |
| `html5-pre-newline-indent-comment` | `engine-html-semantics` | GitHub drops both leading line feeds after `<pre>` and keeps the indent of the line; the engine keeps the line feeds. |
| `html5-pre-newline-inner` | `engine-html-semantics` | GitHub drops both leading line feeds after `<pre>` and keeps the interior blank lines; the engine keeps the leading line feeds too. |
| `html5-pre-newline-inner-comment` | `engine-html-semantics` | GitHub drops both leading line feeds after `<pre>` and keeps the interior blank lines; the engine keeps the leading line feeds too. |
| `html5-pre-newline-space-line` | `engine-html-semantics` | GitHub drops the line feed after `<pre>` and stops at the line of spaces; the engine keeps that line feed. |
| `html5-pre-newline-space-line-comment` | `engine-html-semantics` | GitHub drops the line feed after `<pre>` and stops at the line of spaces; the engine keeps that line feed. |
| `html5-quote-open-td-inside` | `engine-html-semantics` | GitHub keeps the quoted paragraph and the later paragraphs inside the cell opened in the quote, so the quote takes in the rest of the document; the engine closes the table and the quote at the end of their blocks. |
| `html5-quote-open-td-inside-comment` | `engine-html-semantics` | GitHub keeps the quoted paragraph and the later paragraphs inside the cell opened in the quote, so the quote takes in the rest of the document; the engine closes the table and the quote at the end of their blocks. |
| `html5-quote-open-td` | `engine-html-semantics` | GitHub keeps the later paragraphs inside the cell opened in the quote, so the quote takes in the rest of the document; the engine closes the table and the quote at the end of their blocks. |
| `html5-quote-open-td-comment` | `engine-html-semantics` | GitHub keeps the later paragraphs inside the cell opened in the quote, so the quote takes in the rest of the document; the engine closes the table and the quote at the end of their blocks. |
| `html5-unclosed-div-align-footnotes` | `engine-html-semantics` | GitHub's unclosed `<div align>` takes in the rest of the document, the footnote section included; the engine closes it at the end of its HTML block. |
| `html5-unclosed-div-align-footnotes-comment` | `engine-html-semantics` | GitHub's unclosed `<div align>` takes in the rest of the document, the footnote section included; the engine closes it at the end of its HTML block. |
| `html5-unclosed-div-footnotes` | `engine-html-semantics` | GitHub's unclosed `<div>` takes in the rest of the document, the footnote section included; the engine closes it at the end of its HTML block. |
| `html5-unclosed-div-footnotes-comment` | `engine-html-semantics` | GitHub's unclosed `<div>` takes in the rest of the document, the footnote section included; the engine closes it at the end of its HTML block. |
| `html5-unclosed-select-then-para` | `engine-html-semantics` | GitHub's unclosed `<select>` takes the later paragraphs into one `<p>`, dropping their tags and keeping their text joined by newlines; the engine closes the `<select>` at the end of its block and draws the paragraphs. |
| `html5-unclosed-select-then-para-comment` | `engine-html-semantics` | GitHub's unclosed `<select>` takes the later paragraphs into one `<p>`, dropping their tags and keeping their text joined by newlines; the engine closes the `<select>` at the end of its block and draws the paragraphs. |
| `html5-unclosed-table-td-then-gfm-table` | `engine-html-semantics` | GitHub keeps the GFM table and the paragraph inside the unclosed `<td>`; the engine closes the raw table at the end of its HTML block and draws them after it. |
| `html5-unclosed-table-td-then-gfm-table-comment` | `engine-html-semantics` | GitHub keeps the GFM table and the paragraph inside the unclosed `<td>`; the engine closes the raw table at the end of its HTML block and draws them after it. |
| `html5-unclosed-table-then-gfm-table` | `engine-html-semantics` | GitHub writes the GFM table directly after the empty raw table with no newline between; the engine writes a newline there. |
| `html5-unclosed-table-then-gfm-table-comment` | `engine-html-semantics` | GitHub writes the GFM table directly after the empty raw table with no newline between; the engine writes a newline there. |
| `html5-align-center-math-tight` | `engine-html-semantics` | GitHub typesets `$$x$$` inside the unclosed `<p align=center>` as display math; the engine keeps `$$x$$` as raw HTML text. |
| `html5-align-center-math-tight-comment` | `engine-html-semantics` | GitHub typesets `$$x$$` inside the unclosed `<p align=center>` as display math; the engine keeps `$$x$$` as raw HTML text. |
| `html5-align-center-math` | `engine-html-semantics` | GitHub writes the display math directly after the empty aligned paragraph with no newline between; the engine writes a newline there. |
| `html5-align-center-math-comment` | `engine-html-semantics` | GitHub writes the display math directly after the empty aligned paragraph with no newline between; the engine writes a newline there. |
| `html5-bare-ul-md` | `engine-html-semantics` | GitHub keeps the Markdown paragraphs and the item inside the unclosed raw `<ul>`; the engine closes the `<ul>` at the end of its HTML block and draws them after it. |
| `html5-bare-ul-md-comment` | `engine-html-semantics` | GitHub keeps the Markdown paragraphs and the item inside the unclosed raw `<ul>`; the engine closes the `<ul>` at the end of its HTML block and draws them after it. |
| `github-text-ctl-del-c1-attrs` | `engine-html-semantics` | GitHub writes the U+FFFD that replaces U+007F and U+0085 in the `href` of an `<a>` in a paragraph as it is; the engine percent-encodes it. |
| `github-text-ctl-del-c1-attrs-comment` | `engine-html-semantics` | GitHub writes the U+FFFD that replaces U+007F and U+0085 in the `href` of an `<a>` in a paragraph as it is; the engine percent-encodes it. |
| `github-text-ctl-in-attrs` | `engine-html-semantics` | GitHub writes the U+FFFD in the `href` of an `<a>` in a paragraph as it is and wraps the root `<img>` in its own paragraph; the engine percent-encodes the U+FFFD and leaves the `<img>` bare. |
| `github-text-ctl-in-attrs-comment` | `engine-html-semantics` | GitHub writes the U+FFFD in the `href` of an `<a>` in a paragraph as it is and wraps the root `<img>` in its own paragraph; the engine percent-encodes the U+FFFD and leaves the `<img>` bare. |
| `github-text-ctl-in-href-ff-cr` | `engine-html-semantics` | GitHub keeps a form feed and a line feed in the `href` of an `<a>` in a paragraph; the engine percent-encodes them. |
| `github-text-ctl-in-href-ff-cr-comment` | `engine-html-semantics` | GitHub keeps a form feed and a line feed in the `href` of an `<a>` in a paragraph; the engine percent-encodes them. |
| `github-text-ctl-in-href-tab` | `engine-html-semantics` | GitHub keeps the tabs in the `href` of an `<a>` in a paragraph and wraps the root `<img>` in its own paragraph; the engine percent-encodes the tabs and leaves the `<img>` bare. |
| `github-text-ctl-in-href-tab-comment` | `engine-html-semantics` | GitHub keeps the tabs in the `href` of an `<a>` in a paragraph and wraps the root `<img>` in its own paragraph; the engine percent-encodes the tabs and leaves the `<img>` bare. |
| `html-tag-set-center-img` | `engine-html-semantics` | GitHub wraps the `<img>` left at the root once `<center>` is dropped in its own paragraph; the engine leaves the image bare. |
| `html-tag-set-center-img-comment` | `engine-html-semantics` | GitHub wraps the `<img>` left at the root once `<center>` is dropped in its own paragraph; the engine leaves the image bare. |
| `html-tag-set-figure-between` | `engine-html-semantics` | GitHub wraps each image in its own paragraph and keeps the caption text bare between them; the engine drops `<figure>` and `<figcaption>` as GitHub does and leaves both images bare. |
| `html-tag-set-figure-between-comment` | `engine-html-semantics` | GitHub wraps each image in its own paragraph and keeps the caption text bare between them; the engine drops `<figure>` and `<figcaption>` as GitHub does and leaves both images bare. |
| `html-tag-set-figure-first` | `engine-html-semantics` | GitHub keeps the caption text bare and wraps the image in its own paragraph after it; the engine drops `<figure>` and `<figcaption>` as GitHub does and leaves the image bare. |
| `html-tag-set-figure-first-comment` | `engine-html-semantics` | GitHub keeps the caption text bare and wraps the image in its own paragraph after it; the engine drops `<figure>` and `<figcaption>` as GitHub does and leaves the image bare. |
| `html-tag-set-figure-last` | `engine-html-semantics` | GitHub wraps the image in its own paragraph and keeps the caption text bare after it; the engine drops `<figure>` and `<figcaption>` as GitHub does and leaves the image bare. |
| `html-tag-set-figure-last-comment` | `engine-html-semantics` | GitHub wraps the image in its own paragraph and keeps the caption text bare after it; the engine drops `<figure>` and `<figcaption>` as GitHub does and leaves the image bare. |
| `html-tag-set-figure-none` | `engine-html-semantics` | GitHub drops `<figure>` and wraps the image in its own paragraph; the engine drops `<figure>` and leaves the image bare. |
| `html-tag-set-figure-none-comment` | `engine-html-semantics` | GitHub drops `<figure>` and wraps the image in its own paragraph; the engine drops `<figure>` and leaves the image bare. |
| `html-tag-set-img-root` | `engine-html-semantics` | GitHub wraps the root `<img>` in its own paragraph; the engine leaves the image bare. |
| `html-tag-set-img-root-comment` | `engine-html-semantics` | GitHub wraps the root `<img>` in its own paragraph; the engine leaves the image bare. |
| `html-tag-set-reach-center-beside-text` | `engine-html-semantics` | GitHub wraps the root `<img>` beside text in its own paragraph, splitting the bare text; the engine leaves the image inline in the text. |
| `html-tag-set-reach-center-beside-text-comment` | `engine-html-semantics` | GitHub wraps the root `<img>` beside text in its own paragraph, splitting the bare text; the engine leaves the image inline in the text. |
| `html-tag-set-reach-center-two-imgs` | `engine-html-semantics` | GitHub wraps each of the two root images in its own paragraph; the engine leaves both bare. |
| `html-tag-set-reach-center-two-imgs-comment` | `engine-html-semantics` | GitHub wraps each of the two root images in its own paragraph; the engine leaves both bare. |
| `html-tag-set-reach-div` | `engine-html-semantics` | GitHub writes the image directly after `<div>`; the engine writes a newline after `<div>`. |
| `html-tag-set-reach-div-comment` | `engine-html-semantics` | GitHub writes the image directly after `<div>`; the engine writes a newline after `<div>`. |
| `html-tag-set-reach-figure-text-img` | `engine-html-semantics` | GitHub drops `<figure>` and wraps the `<img>` beside text in its own paragraph, splitting the bare text; the engine drops `<figure>` and keeps the image inline in the text. |
| `html-tag-set-reach-figure-text-img-comment` | `engine-html-semantics` | GitHub drops `<figure>` and wraps the `<img>` beside text in its own paragraph, splitting the bare text; the engine drops `<figure>` and keeps the image inline in the text. |
| `html-tag-set-reach-float-alone-tight` | `engine-html-semantics` | GitHub wraps the floated root `<img>` in its own paragraph and leaves the next line of the block bare; the engine leaves the image bare. |
| `html-tag-set-reach-float-alone-tight-comment` | `engine-html-semantics` | GitHub wraps the floated root `<img>` in its own paragraph and leaves the next line of the block bare; the engine leaves the image bare. |
| `html-tag-set-reach-float-alone` | `engine-html-semantics` | GitHub wraps the floated root `<img>` in its own paragraph; the engine leaves the image bare. |
| `html-tag-set-reach-float-alone-comment` | `engine-html-semantics` | GitHub wraps the floated root `<img>` in its own paragraph; the engine leaves the image bare. |
| `html-tag-set-reach-root-img-then-b` | `engine-html-semantics` | GitHub wraps the root `<img>` in its own paragraph and leaves the `<b>` line of the block bare; the engine leaves the image bare. |
| `html-tag-set-reach-root-img-then-b-comment` | `engine-html-semantics` | GitHub wraps the root `<img>` in its own paragraph and leaves the `<b>` line of the block bare; the engine leaves the image bare. |
| `html-tag-set-reach-root-two-imgs` | `engine-html-semantics` | GitHub wraps each of the two root images in its own paragraph; the engine leaves both bare. |
| `html-tag-set-reach-root-two-imgs-comment` | `engine-html-semantics` | GitHub wraps each of the two root images in its own paragraph; the engine leaves both bare. |
| `list-nesting-ten-per-kind` | `engine-list-nesting` | GitHub draws levels eleven to fourteen of each fourteen-level list as items of the tenth list of its kind, right after `L10` and `O10`; the engine nests every level. |
| `list-nesting-ten-per-kind-comment` | `engine-list-nesting` | GitHub draws levels eleven to fourteen of each fourteen-level list as items of the tenth list of its kind, right after `L10` and `O10`; the engine nests every level. |
| `list-nesting-mixed-kinds-22` | `engine-list-nesting` | GitHub draws `M21` and `M22` as items of the tenth bullet list, right after `M20`, with no ordered list around `M21`; the engine nests every level. |
| `list-nesting-mixed-kinds-22-comment` | `engine-list-nesting` | GitHub draws `M21` and `M22` as items of the tenth bullet list, right after `M20`, with no ordered list around `M21`; the engine nests every level. |
| `list-nesting-html-lists` | `engine-list-nesting` | GitHub draws the raw HTML items `H11` to `H14` as items of the tenth `ul`, right after `H10`; the engine nests every raw `ul`. |
| `list-nesting-html-lists-comment` | `engine-list-nesting` | GitHub draws the raw HTML items `H11` to `H14` as items of the tenth `ul`, right after `H10`; the engine nests every raw `ul`. |
| `list-nesting-html-in-markdown` | `engine-list-nesting` | GitHub counts the nine Markdown lists around the raw HTML lists and draws `H2` and `H3` as items of the tenth list, right after `H1`; the engine nests every level. |
| `list-nesting-html-in-markdown-comment` | `engine-list-nesting` | GitHub counts the nine Markdown lists around the raw HTML lists and draws `H2` and `H3` as items of the tenth list, right after `H1`; the engine nests every level. |
| `list-nesting-html-tail` | `engine-list-nesting` | GitHub draws the raw `H11a` and `H11b` as items of the tenth `ul`, right after `H10`, and leaves `tail of H10` as bare text in that list before `H10b`; the engine keeps the eleventh `ul` and the text inside `H10`. |
| `list-nesting-html-tail-comment` | `engine-list-nesting` | GitHub draws the raw `H11a` and `H11b` as items of the tenth `ul`, right after `H10`, and leaves `tail of H10` as bare text in that list before `H10b`; the engine keeps the eleventh `ul` and the text inside `H10`. |
| `list-nesting-through-quote` | `engine-list-nesting` | GitHub counts the five lists around the quote and draws `Q6` and `Q7` as items of the list holding `Q5`, right after it; the engine nests every level. |
| `list-nesting-through-quote-comment` | `engine-list-nesting` | GitHub counts the five lists around the quote and draws `Q6` and `Q7` as items of the list holding `Q5`, right after it; the engine nests every level. |
| `list-nesting-footnote-ordered` | `engine-list-nesting` | GitHub counts the footnotes list as one ordered list and draws `O10` and `O11` as items of the list holding `O9`, right after it; the engine nests every level. |
| `list-nesting-footnote-ordered-comment` | `engine-list-nesting` | GitHub counts the footnotes list as one ordered list and draws `O10` and `O11` as items of the list holding `O9`, right after it; the engine nests every level. |
| `list-nesting-parent-tail` | `engine-list-nesting` | GitHub draws `L11` as an item of the tenth list, right after `L10`, and leaves `Tail of L10.` as a bare paragraph in that list after it; the engine keeps the list holding `L11` and the paragraph inside `L10`. |
| `list-nesting-parent-tail-comment` | `engine-list-nesting` | GitHub draws `L11` as an item of the tenth list, right after `L10`, and leaves `Tail of L10.` as a bare paragraph in that list after it; the engine keeps the list holding `L11` and the paragraph inside `L10`. |
| `list-nesting-quote-host` | `engine-list-nesting` | GitHub drops the eleventh list inside the quote in `L10` and draws `Q11` and `Q12` as bare items in the quote; the engine keeps the `ul` around them. |
| `list-nesting-quote-host-comment` | `engine-list-nesting` | GitHub drops the eleventh list inside the quote in `L10` and draws `Q11` and `Q12` as bare items in the quote; the engine keeps the `ul` around them. |
| `list-nesting-html-top-in-item` | `engine-list-nesting` | GitHub draws the raw `R1` and `R2` as items of the tenth list, right after `L10`; the engine keeps their `ul` inside `L10`. |
| `list-nesting-html-top-in-item-comment` | `engine-list-nesting` | GitHub draws the raw `R1` and `R2` as items of the tenth list, right after `L10`; the engine keeps their `ul` inside `L10`. |
| `list-nesting-loose-into-tight` | `engine-list-nesting` | GitHub draws the loose list's `K1` and `K2` as items of the tight tenth list, right after `L10`, each keeping its paragraph; the engine keeps the loose list inside `L10`. |
| `list-nesting-loose-into-tight-comment` | `engine-list-nesting` | GitHub draws the loose list's `K1` and `K2` as items of the tight tenth list, right after `L10`, each keeping its paragraph; the engine keeps the loose list inside `L10`. |

### Comparison Normalizer Rules

`tool/src/github_html_normalizer.dart` strips presentation chrome before comparing. Two rules compare serialization, not content: rule 7a reads `&quot;` in text nodes as `"` (GitHub escapes only `&`, `<` and `>` there), and rule 7b strips GitHub's `user-content-` prefix from footnote reference and footnote item ids only. `toHtml` writes footnote ids without that prefix, and a test pins this; the six footnote fixtures (`inline-widget-span-runs`, `footnote-case-insensitive-label`, `look-inline-code-run-colour`, `look-footnote-section-muted-gutter`, `rtl-footnote-backlink-gap`, `nav-footnote-anchor-namespace`) compare equal through rule 7b.

## Gemoji Emoji Table

`MarkdownEmojiSet.gemoji` expands GitHub's gemoji Unicode aliases. `packages/markdown_engine/lib/src/emoji_gemoji.dart` is generated by `tool/generate_emoji.dart` from a pinned release of `github/gemoji`, which is MIT licensed (Copyright (c) 2019 GitHub, Inc.; the notice is in the generated file header). Only the alias to Unicode table is committed; no gemoji code and no images. Image-only codes such as `:octocat:` have no `emoji` field in the database and stay typed text.

| Pin | Value |
| :--- | :--- |
| Repository | `github/gemoji` |
| Tag | `v4.1.0` |
| Commit | `5476a66d2794e0d1551b1f96e449afc72e9f7bec` |
| `db/emoji.json` SHA-256 | `b174ae2aeb321b52f64adb9ff412f966a7f338839d780784dd15dcad702c2dd6` |
| `LICENSE` SHA-256 | `7ea1d1fd0602e6623b9a65e791499a0ea5a2f5f60f91bfad78cbaeee19da26e6` |
| Aliases | `1913` |
| Table SHA-256 (sorted `alias=value` lines) | `b57e1122a1ecb7a76aeef9f54fed7e6f941688d6683852d5e4850374237cc7c9` |

Regenerate with `dart run tool/generate_emoji.dart` and verify the committed file with `dart run tool/generate_emoji.dart --check`; both fetch the pinned commit and fail when a digest differs.

## Unicode Bidi Class Table

The engine reads the Unicode Bidi_Class of a code point to find the first strong direction of text and the direction a code point gives the neutrals beside it. `packages/markdown_engine/lib/src/unicode_bidi.dart` is generated by `tool/generate_bidi_classes.dart` from the Unicode Character Database file `DerivedBidiClass.txt`, its `@missing` defaults included. The data is licensed under the Unicode License v3 (Copyright © 2001-2024 Unicode, Inc.); the licence text is in the generated file header. Only the seven-class run table is committed: L, R, AL, AN, EN and NSM keep their own class and every other Bidi_Class reads as other. No other UCD data and no Unicode code is committed.

| Pin | Value |
| :--- | :--- |
| Unicode version | `16.0.0` |
| `DerivedBidiClass.txt` URL | `https://www.unicode.org/Public/16.0.0/ucd/extracted/DerivedBidiClass.txt` |
| `DerivedBidiClass.txt` SHA-256 | `71ed943a49c58568d8d92e80ecc2ba2f06e62aee9c8ebb0e6e8bd2c3ed8b180e` |
| Unicode License v3 URL | `https://raw.githubusercontent.com/unicode-org/unicodetools/addf0c992050b10a0bfe8647f90fcc8fdbfe71fc/LICENSE` |
| Unicode License v3 SHA-256 | `fe5c62b543e287981db198f2acfa0ca732d12591a1024536dc8fd85dacd77104` |
| Runs | `1157` |
| Table bytes | `4628` |
| Table SHA-256 (one `XXXX;class` line per run) | `fd9e9aee9428757b7db3f2f1ae91a5b9309f1802f57af838e1fe442dcbb4d8ff` |

The licence URL is the Unicode tools repository at the commit tagged `final-16.0-20240912`, the Unicode 16.0 release. Regenerate with `dart run tool/generate_bidi_classes.dart` and verify the committed file with `dart run tool/generate_bidi_classes.dart --check`; both fetch the pinned files (or read local copies given with `--ucd=<path>` and `--license=<path>`) and fail when a digest differs.

## GitHub Highlighted Fence Languages

GitHub highlights a fenced code block when Linguist's `languages.yml` gives its language a grammar, and `githubHighlightsFence` answers that for a `CodeBlockNode`. `packages/markdown_engine/lib/src/github_languages.dart` is generated by `tool/generate_github_languages.dart` from a pinned release of `github-linguist/linguist`, which is MIT licensed (Copyright (c) 2017 GitHub, Inc.; the notice is in the generated file header). Only three lower-cased key sets are committed: the names, aliases and implicit aliases (the name with each space as `-`) of the languages whose `tm_scope` is not `none`; the same keys of the languages whose `tm_scope` is `none`; and every extension, without its dot, that a language with a grammar claims. No other Linguist data and no Linguist code is committed.

The lookup key is the fence's language up to the first `,`, with ASCII letters lower-cased. A key that names a language decides first, as Linguist's lookup does: a language with a grammar is highlighted and one whose `tm_scope` is `none` is not. A key that names no language is highlighted when a language with a grammar claims it as an extension, so `txt` is highlighted (Adblock Filter List claims `.txt`) while `text` is not (Text has no grammar). An indented code block, and a fence with no language, is not highlighted.

| Pin | Value |
| :--- | :--- |
| Repository | `github-linguist/linguist` |
| Tag | `v9.8.2` |
| Commit | `ebda35ed17a8c60935e25f0a9845507b1417e479` |
| `lib/linguist/languages.yml` SHA-256 | `bd94f41e98cbba24ccd0aa4349fa785a908e0a00dafdca878b14ba3d14f2b0ef` |
| `LICENSE` SHA-256 | `7717070c5a8c85440ff2312930bb30dd19002ab5bc235c9800042767f6f5242f` |
| Highlighted aliases | `1433` |
| Plain aliases | `104` |
| Highlighted extensions | `1462` |
| Key bytes (UTF-8 size of every key of the three sets) | `19564` |
| Table SHA-256 (one `<set> <key>` line per key, each set sorted) | `2d1a84d18f7b58bdc07983503c13673c2b8c88c298f96a9e3c1689ff48e58389` |

The generator reads the regular shape of `languages.yml` (language names at column 0, and `tm_scope`, `aliases` and `extensions` two spaces in) and stops with the line number on a shape it does not know in those fields. Regenerate with `dart run tool/generate_github_languages.dart` and verify the committed file with `dart run tool/generate_github_languages.dart --check`; both fetch the pinned commit's `lib/linguist/languages.yml` and `LICENSE` (or read local copies given with `--languages=<path>` and `--license=<path>`) and fail when a digest differs.

## HTML5 Tree-Construction Conformance Data

The HTML5 tree builder's conformance suite reads the tree-construction cases of `html5lib/html5lib-tests`, which is MIT licensed (Copyright (c) 2006-2013 James Graham, Geoffrey Sneddon, and other contributors). The `tree-construction/*.dat` files and the licence are vendored unchanged under `packages/markdown_engine/test/fixtures/html5lib/`, which `.pubignore` keeps out of the published package; `packages/markdown_engine/test/html_tree_builder_test.dart` runs them. The pinned commit is the last commit of that repository that holds the tree-construction suite; the repository's later commits keep the suite in web-platform-tests.

| Pin | Value |
| :--- | :--- |
| Repository | `html5lib/html5lib-tests` |
| Commit | `9329e64694e7835d0dcff9811e22856ef6ad16f9` |
| `LICENSE` SHA-256 | `ff512aac9ef231d504be5afaf4429005024e4b2aaf257be39524f37b8402aaf2` |
| Files | `57` |

| File | SHA-256 |
| :--- | :--- |
| `tree-construction/adoption01.dat` | `b2aba05bd1d832f73a0c6103b3c8b151b283bab7c56887274d81f3a062c4963e` |
| `tree-construction/adoption02.dat` | `b73bf9b375e8ee4b1e4364a7d6fec4eaf862930c26fdbdb59b87b75e468fd3dd` |
| `tree-construction/blocks.dat` | `e3b7da1b57a4ec6991443dfc7ab3270f41d0f5959092a49be3e0edca0dae2104` |
| `tree-construction/comments01.dat` | `79a7a42412b6dc48fa0c779dd8ba48d4d50033e7e9e417619288eec1e59d8db2` |
| `tree-construction/doctype01.dat` | `f3a286c09d729eeed9aa63e0aec13ab12336af04590c169543e6d1e1ef4723b2` |
| `tree-construction/domjs-unsafe.dat` | `eef4fb719e027ffaadfb854787d172893850fc561c29efe72d90c5bfa3c8b7ac` |
| `tree-construction/entities01.dat` | `b73605caac5aed5656184ab8db3f08edff5457ac3186cb04afa28384bca955e3` |
| `tree-construction/entities02.dat` | `f4e0cd461204b0184709be040c00811b776fbde1a6d002bb1c75d02056d9e54a` |
| `tree-construction/foreign-fragment.dat` | `73e1785753c66420c067e5b29f89b17e7ebe1079687a512040ef19c6d42ac2c2` |
| `tree-construction/html5test-com.dat` | `71d2ecbd0947599e82c876ce0300ecfc3a8cafd9d1736b33913f6a6152993bde` |
| `tree-construction/inbody01.dat` | `cb722f2853ec9613b71ea68e8bb26f474cc450b64612930591ab2656406222fe` |
| `tree-construction/isindex.dat` | `d152de773e276a07a1cfc91e93f01f3ce52c447c110192f2828dab51be2721b6` |
| `tree-construction/main-element.dat` | `d56e382994e1a5228ddb2ea49a5ff51ab68487f9a8f79ad34bcad05d40dc1e8f` |
| `tree-construction/math.dat` | `3c2ecc07272c175676ecfafa0cf6e18e74c3293075703702a4b7929fcb0d07bd` |
| `tree-construction/menuitem-element.dat` | `08e5e25f38bbc181c840ce5c5203b2566dc03129aeaf105ca2311645d40aae4d` |
| `tree-construction/namespace-sensitivity.dat` | `318fbc9926eddf5863524f1503c711ddaea93b55bcbd1eaab71b7e354ddfeb09` |
| `tree-construction/noscript01.dat` | `e82449304a6371c14ed490384b6d814b7b1eeb1022dbc5caa2045fc8400655d7` |
| `tree-construction/pending-spec-changes-plain-text-unsafe.dat` | `f45151f8dc7a4fe1a4b36710cf33606ff43cc98a42f1d2f085a77680683b0c99` |
| `tree-construction/pending-spec-changes.dat` | `a6b7c4ecccabe70de2f24184245e4a73a8d12ed44ee658c3d5d25cce04c9d27f` |
| `tree-construction/plain-text-unsafe.dat` | `1aef5e36b7ea04bb1d70684b33529a183938b7604283c562c698d6dad4e3878d` |
| `tree-construction/quirks01.dat` | `b6717cc15d4ed573ccf6755bc9d52073e675b4d09f23bde07961e27592b9717c` |
| `tree-construction/ruby.dat` | `5ae76ac4570d40e6648066798dd3ff729231bec98d3e010fdd67e0257f23a742` |
| `tree-construction/scriptdata01.dat` | `e32ea3adc3d68c90e62ea50b3a41bf80369d1491958532bf00787b3509667322` |
| `tree-construction/search-element.dat` | `30be0e9e8cbeea825e0323a7a3a518ab88f44fcada9b4f82b0cc7bbeb9334b76` |
| `tree-construction/svg.dat` | `4c819b8dbdfbd98cfbce9a535a304b0a16597eb29ccc04077131a62810f309cd` |
| `tree-construction/tables01.dat` | `bfd4a53246e3acc527c8bb214cc743082e19260e72365001aad3f1d8f4bd08dc` |
| `tree-construction/template.dat` | `74bc8308e673589d81b63eb71411a6f8ecea6fd6af649b5802c22615b7102a03` |
| `tree-construction/tests_innerHTML_1.dat` | `acb9f835119e302d33204f437d54637a84ae26608ccb7bc961c6f7f44202a44c` |
| `tree-construction/tests1.dat` | `8438d7948b366c77821cff1fc71826a8090759a78ac8a691a5c82a51fc7e5d57` |
| `tree-construction/tests10.dat` | `2d2624a819c323661e396d864ac23440053127b5ea7adb44a5904f5ceee5fa64` |
| `tree-construction/tests11.dat` | `276190e2a7b97e8fcf3bd863a4b4b5346b555a8336c00143cb1d0e8956b94a07` |
| `tree-construction/tests12.dat` | `e6c506cea74979a0d6ca47f6b175c7b6177d6e57db708920a89694e31dfd8a42` |
| `tree-construction/tests14.dat` | `d151b2426f38de40a5d4ae726e2a56dbc7742a9b1c95299d60c1e2e0fdad1f98` |
| `tree-construction/tests15.dat` | `ef784ece74cbd760da3a6947aaf4478810246b73c753f25a04be4d11dd806b2d` |
| `tree-construction/tests16.dat` | `3350be682713afc1f6dad37059f2551709497a3643c38c26e1fe36fd07d23745` |
| `tree-construction/tests17.dat` | `0567680775f58a5b2ad24e234f41d53f68fb2fc3ef7809bebaec0920e2f13c89` |
| `tree-construction/tests18.dat` | `5d0019ae43bb4e0b0da9f2e1d57ac0618a607bd8a1324b163ec7a23a1dc120f3` |
| `tree-construction/tests19.dat` | `a9316b1eb4d2821a18e2c840394c6218bfcdb598857b92631490d9c3c1840ce4` |
| `tree-construction/tests2.dat` | `9cf76b5f4890065c04fc82ae828379a55b85cbe76f584fb1ef23dcef0a77b86b` |
| `tree-construction/tests20.dat` | `07f7661690c4cd7cc0bbb0f1b9c1e1d65135e07c4dde8bbf106692f687e7d33d` |
| `tree-construction/tests21.dat` | `b1a67420c79a5131002fefc987084ffb6b6094a3a74b272c6f545a47df06452c` |
| `tree-construction/tests22.dat` | `78488328181d0f82f34b1a5e9e456ff7c713b3ff86dab6ace1530f6f07d5370d` |
| `tree-construction/tests23.dat` | `2e4752ff4ef898e4a0cf9a450e481440095163d45075a662846a062552afe148` |
| `tree-construction/tests24.dat` | `fdd5c21f60f42235ded224a03e7182d289088328f460525adaf3c14e772a24ac` |
| `tree-construction/tests25.dat` | `f2e08fda6d15a08faf9ff0001ec38560d942069cee6b4e264aeedbbacde7da8d` |
| `tree-construction/tests26.dat` | `d55d24dfca2444fba759d59346cbab21f7e70340dbb14e2c7af8da3d44abd4ab` |
| `tree-construction/tests3.dat` | `c4b4d8e0ea3d978c49d1e6a985d427164858b71ec980153c4526ed0c398f43b9` |
| `tree-construction/tests4.dat` | `e6003a52e1cbffc361eca7c739cdd4459074ac8c59766d1eb171b9c9eb42f517` |
| `tree-construction/tests5.dat` | `bf80b927082290541781844906abdcb72f091488f7a11e8b7d9ac00076dd4fce` |
| `tree-construction/tests6.dat` | `be16c74d2a9862283262968439c95b9bfce6182ea61055a3c886c28d14f3e01a` |
| `tree-construction/tests7.dat` | `aeb9569589c809b1a563c0b163173e8cf980a6a4028cb7c210f19c181b56999a` |
| `tree-construction/tests8.dat` | `f3c8b1baece162e7e8c394540cdf9057266bb738bb0ad539a9d9b2f9d365f162` |
| `tree-construction/tests9.dat` | `857820f088506a6d20ea6acefbf19c0a6c4de87a39b24988878066397516b36f` |
| `tree-construction/tricky01.dat` | `3fb6d24c5e371860d096ef07f5fff38be3ceaa85f1239bee35cce548b596198a` |
| `tree-construction/void-in-phrasing.dat` | `c8855173aca8ecbd218abc26db34a631393ce0285fffebffdaf69b8bdd6224e9` |
| `tree-construction/webkit01.dat` | `063ca232535a792fa238ae769eeb0ddcc9bd2ee961d3da327ca134612d35d93c` |
| `tree-construction/webkit02.dat` | `03b215350d352faf110df2cc6eac23a44a7f70945b4ea962f0b17bed103459f7` |
