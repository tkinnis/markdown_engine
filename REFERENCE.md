# Reference Specification & Upstream Pins

This document is the **single source of truth** for the upstream CommonMark and GitHub Flavored Markdown (`cmark-gfm`) specifications, the recorded GitHub `/markdown` renderer corpus, fixture counts, and SHA-256 digests that **`markdown_engine`** targets and verifies via `tool/sync_reference.dart`, `tool/capture_github_corpus.dart`, and `tool/verify_spec.dart`.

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
| **GitHub Renderer** | `corpus/github/` | `95` recorded GitHub `/markdown` REST API fixtures (`mode=markdown` and `mode=gfm`) captured via `tool/capture_github_corpus.dart` and evaluated via `tool/verify_spec.dart --github`. |
| **Extensions** | `corpus/extensions/` | GitHub alerts, YAML/TOML frontmatter, footnotes, definition lists, inline/display math in each math syntax, subscript/superscript/highlight/emoji/smartypants formatting, heading slugs, HTML blocks, and the tags and table captions each `htmlTagSet` keeps. |
| **Security** | `corpus/security/` | XSS HTML injection vectors, unsafe URL schemes (`javascript:`, `vbscript:`, `data:`), deep block, Markdown inline and inline HTML nesting stress tests, large GFM (`large_table.md`) and HTML (`html_large_table.md`) table bounds, and handler, style and URL vectors on the tags `MarkdownHtmlTagSet.engine` adds. |
| **Streaming** | `corpus/streaming/` | Chunked streaming response sequences and incremental editor diff updates. |

---

## GitHub Renderer Corpus (`corpus/github/`)

`tool/capture_github_corpus.dart` records verbatim HTML from `gh api markdown` (`X-GitHub-Api-Version: 2022-11-28`) across `95` fixtures (`95` captured, `0` pending), and `tool/sync_reference.dart --verify --require-github-captured` validates every captured digest below:

| Fixture ID | Mode | Authority | Capture Date | Expected HTML SHA-256 |
| :--- | :--- | :--- | :--- | :--- |
| `inline-html-a-href-paragraph` | `markdown` | `github` | `2026-11-28` | `96b60924934a7c491f33d3dcd575528ef834405be49768e41abc7764d688363a` |
| `inline-html-a-href-containers` | `markdown` | `github` | `2026-11-28` | `88e9febc1b081968a2d7df11e4ed220fb42f93da5e4fd309c0eaa6934e45446d` |
| `nested-links-html-block` | `markdown` | `github` | `2026-11-28` | `1234245a9443031fc3ba2964bc4dca5d8fbe3d9abc9ec23e1a34f52f59c37830` |
| `nested-links-inline-and-markdown` | `markdown` | `github` | `2026-11-28` | `027394d6b3935c517ad15092efd133f9a9f3c1d3e9c01bc46345fdad28da325e` |
| `inline-unknown-tags-dropped` | `markdown` | `github` | `2026-11-28` | `69e54a67fe02c45c5f6f0038046cb2333203caa3acfd9d93825194adabe9066a` |
| `inline-pi-decl-cdata` | `markdown` | `github` | `2026-11-28` | `3569b7e11cc1ca15bc49e00d79ccc681f9be553d0c0b1061ee87db7da00baf49` |
| `inline-unclosed-formatting-tag` | `markdown` | `github` | `2026-11-28` | `ef77f6beca0efc9f9e2b11daf1f128baf8741a931e7b925d3e7c82733cef80e0` |
| `inline-crossed-formatting-tags` | `markdown` | `github` | `2026-11-28` | `14e2b08efbe6edd62ea12a42422c75b4b64f42cb8eb8c6eb7cf1b84afef4a1b6` |
| `inline-cite-dfn-tt` | `markdown` | `github` | `2026-11-28` | `36be8337d20ed15950d1999bac0bedc8eeef5c83fbad624f4d6980d76775eb9a` |
| `inline-kbd-bare-vs-attributed` | `markdown` | `github` | `2026-11-28` | `292034fdc8fd8321aaec943d17afefb943a18f19076a6903c69c94099054c15a` |
| `inline-abbr-tooltip` | `markdown` | `github` | `2026-11-28` | `30c8ceec245779395067e98814fe058d4910c3820e733a3f480eb644673fc8c0` |
| `inline-widget-span-runs` | `markdown` | `preview` | `2026-11-28` | `eacc902baa166cd25376fdaa1817dbd0673a7e10b16f28bb56e3cd1428475b63` |
| `linked-image-focus` | `markdown` | `github` | `2026-11-28` | `502cfa0c579883dafe2bbf8ae72824da4a722504cd0b7b17015b18c0a16bc56d` |
| `math-inline-double-dollar` | `gfm` | `github` | `2026-11-28` | `93af4e6633f5497521aeadec8bceaf8ba6a90ca465ef40e283f381b0c7358bd4` |
| `math-escaped-parens-brackets` | `gfm` | `github` | `2026-11-28` | `6ae8913392c7664ea5d021fa6dfb2bae8a2e1a11a8d8e4ed1eb15cab24ff9f94` |
| `math-dollar-currency-probe` | `gfm` | `github` | `2026-11-28` | `92e24a30eda94de4933f8684dd60e596c361dfce95b4338a3046425f8d0d1a86` |
| `math-dollar-spacing-rules` | `gfm` | `github` | `2026-11-28` | `7eb044f5cd9fd8b792784f3e6f15060971704179ac6f486ebb338ad65169c009` |
| `math-backtick-inline` | `gfm` | `github` | `2026-11-28` | `ebba57240e8783e18563688d3baeee9d991ee840a993732901d804d34d8a1bbe` |
| `math-fenced-code-block` | `gfm` | `github` | `2026-11-28` | `42b49b0c5ae346f44ee58f1c6ccd7a73505d65c0ebb93c42800c562c1ec361b7` |
| `tilde-spaced-strikethrough` | `markdown` | `github` | `2026-11-28` | `0fbd68baf267cba4d7df143585a98399ac5c107c2aaf1a7541497e0add9d0e82` |
| `tilde-tight-subscript-vs-strike` | `markdown` | `github` | `2026-11-28` | `68bd7de3ea4ae6858c26ebcbefdaee60b4349c3949e299bf308a5d8b9765b511` |
| `superscript-spaces-and-brackets` | `markdown` | `github` | `2026-11-28` | `07c36631d2234f72d38b97e6e7f16b9053a0978ad86d8b196b55a9cc64594cc3` |
| `emoji-gemoji-sparkles` | `markdown` | `github` | `2026-11-28` | `d9d2ef62df4c4e8ea19b9138de9bd83b56638657a7413c93e6617579316fd479` |
| `emoji-image-only-octocat` | `markdown` | `github` | `2026-11-28` | `6dc5662f1563f053f0dfe8f875ae29f540662be1d26beee1ec02233d4e2a244e` |
| `alert-lowercase-marker` | `gfm` | `github` | `2026-11-28` | `b956ce212df2a7df07fce2f7812f819b456c80c434fbd325a5c6d9307ce2114d` |
| `alert-text-on-marker-line` | `gfm` | `github` | `2026-11-28` | `bed25020b18c620e874cbace4dca9055b298ff294e54684bf5ce60ed1f22a81f` |
| `alert-nested-in-list` | `gfm` | `github` | `2026-11-28` | `9f5770b6d86659681c99ab8a2410ba91f681d5fac0aec24a1df665c639fc745d` |
| `alert-nested-in-blockquote` | `gfm` | `github` | `2026-11-28` | `174bce9ad1b95be8a24cb5782a77325999b46d2aeea447b3cc3afbdbff1f4aac` |
| `footnote-case-insensitive-label` | `markdown` | `github` | `2026-11-28` | `0e011b7df1ab6cdc8054c3ddd62e2211bc485c5742a3c2e41305787c8fcd8e24` |
| `footnote-undefined-reference` | `markdown` | `github` | `2026-11-28` | `e90af04d1962fb66dcba848b1dd07d2f8b1b5411afbe6ceeaebe00d9f5569ed3` |
| `container-nesting-cap` | `markdown` | `github` | `2026-11-28` | `f996877b36a797ae401323e398db8b532804f0083b25ad152e972a696c21beb5` |
| `heading-explicit-id-atx` | `markdown` | `github` | `2026-11-28` | `d6364a23ad55e9ef268e046273f00bc5bba00ea30a62c9ad3a44bf1d2a38c6dc` |
| `heading-explicit-id-setext-nested-charset` | `markdown` | `github` | `2026-11-28` | `11923745d520982fcda8f27cb3f954e04c148d5b65a467f5cf66e010bec89bf4` |
| `heading-slug-underscore-and-spaces` | `markdown` | `github` | `2026-11-28` | `e27bbe889304518c3a985467e945d8076e842fd36311697d8df6de3d65dcf356` |
| `heading-slug-strasse` | `markdown` | `github` | `2026-11-28` | `f90e139cef1f29e4eac2e6506ca4963042f6831eafdca5b0c459206bf397b9b5` |
| `heading-slug-emoji` | `markdown` | `github` | `2026-11-28` | `fee5264122dc7d2013796bf00c84e1d63b1cf2aa8e8104655133cd4cf332c3d7` |
| `heading-slug-tab` | `markdown` | `github` | `2026-11-28` | `9b925469ea378129ca496859bc473cf5735dad73304f4d21ecaaa6c02fa90b10` |
| `heading-slug-empty` | `markdown` | `github` | `2026-11-28` | `0348a692675f0de1e7b6e3e95daaebb2d066b01de1e8186ed59b567406feff4a` |
| `heading-slug-duplicate-dedup` | `markdown` | `github` | `2026-11-28` | `2224946d13827f4db08bc8da458963dc5049c301c5fafc558d9fa1e4727fb610` |
| `smart-punctuation-literal` | `markdown` | `github` | `2026-11-28` | `8ada27970ccb148af76ba6446535b612c8c6c3f557411a44985b54d51e680d43` |
| `abbreviations-literal` | `markdown` | `github` | `2026-11-28` | `65e888c00b471d342ae3f128e60f9614f26bf1a7c48e26905c9dc74b6a22619a` |
| `highlight-and-deflist-literal` | `markdown` | `github` | `2026-11-28` | `15b92d3b9feb56882bb3cf423686ed26a10bc54df6db788ecd3ddd049a790145` |
| `html-type6-no-markdown` | `markdown` | `github` | `2026-11-28` | `c72e59190289ca1528d237d52bbf376199e19cf424333ac68506c9630f0affc1` |
| `html-td-and-li-no-markdown` | `markdown` | `github` | `2026-11-28` | `38f8b1ceb48a217750bcd5be6e52b2d33227be81b6794fd1439fb1fcf7ac4995` |
| `html-div-align-blank-lines` | `markdown` | `github` | `2026-11-28` | `27f6e2ca348f16830940d3ff2a40cfe7c6eb17c48b1839649d80814d7ba363f5` |
| `html-multi-attr-align-blank-lines` | `markdown` | `github` | `2026-11-28` | `ac80a5d48c5d1bb45fd06c587166dbeba53e59199839f7aa1038b07f651db1f1` |
| `html-containers-in-list-and-quote` | `markdown` | `github` | `2026-11-28` | `36fbb9bebba5c4e68ab62cc81617fdf5ea3dc4bc163463caf4a9d0df5baba1f3` |
| `html-unknown-block-elements` | `markdown` | `github` | `2026-11-28` | `80ce2acf44294975953737800f22c52ec8f023f0c4ac68bbfb6a05670b819ff6` |
| `html-svg-stripped` | `markdown` | `github` | `2026-11-28` | `09613e18984dd2d3e7da8cebac059d612aa45a36b36b0af41fb88c70579a4f24` |
| `html-inline-script-and-style` | `markdown` | `github` | `2026-11-28` | `47f0a19c3ff95499204963032d225875daee449df03776d3cc117bfd819a012c` |
| `html-fieldset-and-label` | `markdown` | `github` | `2026-11-28` | `b03c02e37610064208c193490efcc29679db5d7c3e194df4ff42c5f9c23e22ff` |
| `html-headings-anchors-and-dedup` | `markdown` | `github` | `2026-11-28` | `3847da8609517ece4992e8f6a48dfc71fe02556586c8cc0f99563d399a618e08` |
| `html-block-anchor-id` | `markdown` | `github` | `2026-11-28` | `9b28a5a9cc48de8c3b4d16dfeb5f609e41c485da1b30e9171a888d12d15a359c` |
| `html-inline-anchor-name` | `markdown` | `github` | `2026-11-28` | `cc07d935e7df3313488fcc6eaaf6384ee207291aabd2c6153a236666aab915c9` |
| `html-pre-leading-newline` | `markdown` | `github` | `2026-11-28` | `a2faaeb67215671e9d85070ade06f3af9bf9cd66b726cc14f5d7596b010fe073` |
| `html-named-entities-full` | `markdown` | `github` | `2026-11-28` | `2924362a4d511aa1454404c39ef086b70d720bb6da21430b814b4f34f0e1dd1c` |
| `html-img-percent-width` | `markdown` | `github` | `2026-11-28` | `e4d12136ea20e504139adee989b8ce16a36d4da93e5473003ffebd5912fbe7d8` |
| `html-img-align-attribute` | `markdown` | `github` | `2026-11-28` | `0314f61da49b49088c2e5a9a968673904db5ad78d1ae1b38232e2e5837658a3e` |
| `html-picture-prefers-color-scheme` | `markdown` | `github` | `2026-11-28` | `eeb2b777049884ec5d821f676ee428c2123fc69f5be4261658f0ce055784525d` |
| `html-table-structure-and-rows` | `markdown` | `github` | `2026-11-28` | `48a8849ee783885f05de2c76c1641f20800610ed319c85cf3e1904347b503d48` |
| `html-ol-start-leading-digits` | `markdown` | `github` | `2026-11-28` | `a5b4295fc13adde95b50fc742ea9850fc7316458aa7d80869f1018c497a9b6f0` |
| `html-details-no-summary` | `markdown` | `github` | `2026-11-28` | `d15ada9c4062ecd4c49ae7b6828bccf69c4f90f9907be506e8c023ab402c49f0` |
| `html-details-open-attribute` | `markdown` | `github` | `2026-11-28` | `ca981e6fe56f18b3cf7503d3df9a70886676a30f6cc42202236b6d1a2c1e5d72` |
| `html-img-control-and-bidi-attrs` | `markdown` | `github` | `2026-11-28` | `c82ac14dfc969f143343d6e6ed83d10b7384b50ff6b63ac5de7bb4d5b2aeb783` |
| `html-deep-fragment-cap` | `markdown` | `github` | `2026-11-28` | `8fa6b70c56c84947e51eeb42d39d8a8a2e5427c60d670819f4b7b7fac5a8106e` |
| `mailto-links-live` | `markdown` | `github` | `2026-11-28` | `cb28d0c24d44ed61e974a1f362e3151db28e4bd7d6d3626347639c782225f9b5` |
| `comment-soft-break-br` | `gfm` | `github` | `2026-11-28` | `a5cf790d705e375b9450b4c2ed869bb3ec15b59585f8f6aa4edae251394addaf` |
| `comment-headings-no-anchors` | `gfm` | `github` | `2026-11-28` | `b40fbc867cc8823121ec8c857a012edaf6c9106f7d988cea1dd6453bf1c74ac9` |
| `comment-extensions-alerts-math-details-kbd` | `gfm` | `github` | `2026-11-28` | `3ff6e7f4ee46c961826c9167a8ab62dae669f79110682141e562f063b0f0c639` |
| `comment-frontmatter-not-stripped` | `gfm` | `github` | `2026-11-28` | `87f96958dd49ee22fbe80c56ef4c5537242c0755b22d3dddaeb9595e37a56d14` |
| `comment-inline-html-a-href` | `gfm` | `github` | `2026-11-28` | `3b23c21777a817200056bf3045712ce9761cf9808651f7f7859fd398a42e189e` |
| `look-task-checkbox-sizing` | `gfm` | `preview` | `2026-11-28` | `b62fbd2685a6c1daba3562f2aee5e879f777deb16668e0ad58af96b507da947b` |
| `look-list-marker-alignment` | `markdown` | `preview` | `2026-11-28` | `6e627b982d698286565d6f0f12396a6f10970fa40ebdb16070e554d4562dd365` |
| `heading-weight` | `markdown` | `github` | `2026-11-28` | `00f881f2d990be5eb26151512926d5dc80b1cc749230989a8b4c3874a56289bc` |
| `look-inline-code-run-colour` | `markdown` | `preview` | `2026-11-28` | `a97a8257b9d9e0e0108ffd8adfcc13766f24dd6eb0e89824814ee23acbd92bb4` |
| `look-footnote-section-muted-gutter` | `markdown` | `preview` | `2026-11-28` | `899f106232554c09ea6e6cd482b44d27af1524c66011f182f4b0055c10ddd88d` |
| `rtl-blockquote-bar` | `markdown` | `preview` | `2026-11-28` | `c75b051144fef5056bca66c9782727a435e2bd002295c8120a07b23e73f66d9f` |
| `rtl-alert-bar-and-corners` | `gfm` | `preview` | `2026-11-28` | `eed398bb66f38cb161f765dc4cad3f92959943269605cc9ab721e0c5805d4bd1` |
| `rtl-definition-list-indent` | `markdown` | `preview` | `2026-11-28` | `6b2732e9b8047a8bcdac5138cfe523e58b1cf17954c15284fc9beceb107ee109` |
| `rtl-footnote-backlink-gap` | `markdown` | `preview` | `2026-11-28` | `ed5c4b53a1096548f821964ad6b9835e1dcab64f8a5c505f2bf7037106e0664c` |
| `rtl-unaligned-table-cells` | `markdown` | `preview` | `2026-11-28` | `313f4fa1ca1402201c003d629b3e2af308e073e56a16ece6ce3d184fcbd366a5` |
| `copy-soft-break-as-space` | `markdown` | `preview` | `2026-11-28` | `219df0dd66ce057988d63b94ed80fc05acdf1ef0292ba39e7b4a9fb4f35c0d25` |
| `copy-alert-title-and-list-markers` | `gfm` | `preview` | `2026-11-28` | `2141ac6b4f33fdad978389e01cc521d69692b08505e55d9ca8bcf62b4ff4aed9` |
| `copy-frontmatter-and-footnote-backlinks` | `markdown` | `preview` | `2026-11-28` | `83df90d1ad1f2f6fe3a7561e95f10178fd658e8b33c882545063e8d60f32e15b` |
| `copy-keyboard-extend-unbuilt` | `markdown` | `preview` | `2026-11-28` | `64ad8613b43c6b65f9c8e92adbfedc69e45939b416b824b08734248cbef3e35e` |
| `nav-anchor-case-sensitivity` | `markdown` | `github` | `2026-11-28` | `754c3cd3f3867b7badfa6a94a261c265218ac194643f975eddc96da0b77f605d` |
| `nav-footnote-anchor-namespace` | `markdown` | `github` | `2026-11-28` | `a59649a4be4b4ddbf8fbf200a174cdc302ccca09974713a13be81ca4e0d64e96` |
| `nav-jump-to-place-fraction` | `markdown` | `preview` | `2026-11-28` | `f243ed0d55fcc318c9d2610555ac2b01f43716f042095ad22a4f733e27b07e11` |
| `nav-details-closed-anchor-reveal` | `markdown` | `preview` | `2026-11-28` | `cdc41969c96f00915f9d038da8e42471eb4fb4bfe5de9134c67ab1f39ee9a58a` |
| `outline-nested-headings-quotes-lists` | `markdown` | `github` | `2026-11-28` | `19f571a2445098bc5dca12d6eafc2746462a36141e65ee62a7d508910a2b4ace` |
| `outline-cr-normalisation-lines` | `markdown` | `preview` | `2026-11-28` | `50cd401396ed813142c229dc94c90955a7232db4110cad2e4e98e1e0fb901acf` |
| `frontmatter-nested-yaml` | `markdown` | `github` | `2026-11-28` | `aeffc3b37ea6cce7bb3ca8d66f39ba124a548c233f714a09728f10609f0b5be8` |
| `perf-keystroke-suffix-identity` | `markdown` | `preview` | `2026-11-28` | `cdc0d4fb2e269f9237c54dd1fb2d2c02c851396a78f42321d2b90eccea41927b` |
| `perf-virtualization-and-selection-containers` | `markdown` | `preview` | `2026-11-28` | `4c0611f62d883189fcf6f22264e2502009469f2330d013fcc5c8cb779ebfeb1f` |
| `perf-heading-semantics-platform` | `markdown` | `preview` | `2026-11-28` | `1568b373fce67d005752479cc5f99c63e87147793209aaf9b1564aa3b588bf5c` |

### Recorded Exceptions

Fixtures where `MarkdownOptions.github()` or `MarkdownOptions.githubComment()` differs from GitHub by a serialization, budget or privacy difference no option removes. Each carries its engine output in `manifest.json` (`expectedEngineHtml`, or `expectedEngineSha256` of the normalized HTML for a large output), so the gate holds the engine to that output. The Area column is the fixture's `targetCard`, the area of the engine whose behaviour the fixture checks, which every fixture in the manifest names; it says where the difference lives, not that it will be removed. The Reason column says why the engine keeps its output.

| Fixture ID | Area | Reason |
| :--- | :--- | :--- |
| `emoji-image-only-octocat` | `engine-github-preset-emoji` | GitHub renders :octocat: as a remote githubassets.com <img>; image-only gemoji stay literal text to preserve remote-image privacy. |
| `container-nesting-cap` | `engine-budgets` | maxNestingDepth defaults to 64 as a hostile-input guard, so deeper quotes parse as text while GitHub nests every level. The guard is deliberate, so the output differs from GitHub by design. |
| `heading-slug-empty` | `engine-github-slugs-footnotes` | GitHub gives the third empty-slug heading (`### ***` after `#` and `## 😀`) no anchor and no markdown-heading wrapper; probes of the same text alone and after `#` give an anchor, so no single slug rule derives it. |
| `html-pre-leading-newline` | `engine-html-core-model` | GitHub's HTML serializer drops the newline after <pre>; toHtml passes HTML blocks through verbatim. |
| `html-named-entities-full` | `engine-html-core-model` | GitHub decodes named entities in HTML blocks; toHtml keeps the source text. |
| `html-table-structure-and-rows` | `engine-html-core-model` | GitHub re-serializes HTML tables (caption, thead and whitespace); toHtml passes them through verbatim. Engine output is held as a SHA-256 of the normalized HTML because it is 36 KB; input is corpus/github/inputs/html-table-structure-and-rows.md. |
| `html-deep-fragment-cap` | `engine-html-core-model` | GitHub's re-serialization drops newlines between tags; toHtml passes the fragment through verbatim. |
| `copy-frontmatter-and-footnote-backlinks` | `engine-text-and-lines` | github.com's blob viewer handles frontmatter above /markdown, which renders <hr> and <h2>; github() extracts a FrontmatterNode. |
| `frontmatter-nested-yaml` | `engine-flutter-block-builders` | github.com's blob viewer handles frontmatter above /markdown, which renders <hr> and <h2>; github() extracts a FrontmatterNode. |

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
