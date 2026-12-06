<!-- paragraph-phrasing -->
A <abbr title="X Y">XY</abbr> <mark>m</mark> <u>u</u> <small>s</small> <cite>c</cite> <dfn>d</dfn>.

<!-- block-phrasing -->
<div>A <abbr title="X Y">XY</abbr> <mark>m</mark> <u>u</u> <small>s</small> <cite>c</cite> <dfn>d</dfn>.</div>

<!-- paragraph-ids -->
<abbr id="a" title="t">A</abbr> <mark id="m">M</mark> <small id="s">S</small> <u id="u">U</u> <cite id="c">C</cite> <dfn id="d">D</dfn>

<!-- block-ids -->
<div><abbr id="a" title="t">A</abbr> <mark id="m">M</mark> <small id="s">S</small> <u id="u">U</u> <cite id="c">C</cite> <dfn id="d">D</dfn></div>

<!-- id-in-markdown-link -->
[see <mark id="x">here</mark> and <abbr id="y" title="t">Y</abbr>](https://example.com)

<!-- id-in-html-link -->
<a href="https://example.com">a <mark id="x">b</mark> <u id="y">c</u></a>

<!-- id-in-html-anchor -->
<a id="k">a <mark id="x">b</mark></a>

<!-- id-in-link-heading-cell -->
## [h <small id="h">s</small>](https://example.com)

| a |
| - |
| [c <dfn id="c">d</dfn>](https://example.com) |

<!-- caption-top -->
<table><caption>Cap</caption><tr><td>a</td></tr></table>

<!-- caption-div -->
<div><table><caption>Cap</caption><tr><td>a</td></tr></table></div>

<!-- caption-section -->
<section><table><caption>Cap</caption><tr><td>a</td></tr></table></section>

<!-- caption-blockquote -->
<blockquote><table><caption>Cap</caption><tr><td>a</td></tr></table></blockquote>

<!-- caption-rowless -->
<table><caption>Cap</caption></table>

<!-- caption-rowless-blockquote -->
<blockquote><table><caption>Cap</caption></table></blockquote>

<!-- caption-unclosed-tbody -->
<table><caption>Cap<tbody><tr><td>a</td></tr></tbody></table>

<!-- caption-unclosed-tr -->
<table><caption>Cap<tr><td>a</td></tr></table>

<!-- caption-unclosed-cell-tbody -->
<table><caption>A<td>x<tbody><tr><td>a</td></tr></tbody></table>

<!-- caption-unclosed-colgroup -->
<table><caption>Cap<colgroup><tr><td>a</td></tr></table>

<!-- caption-nested-table -->
<table><caption>A<table><tr><td>x</td></tr></table>B<tr><td>c</td></tr></caption><tr><td>a</td></tr></table>

<!-- caption-two -->
<table><caption>One</caption><caption>Two</caption><tr><td>a</td></tr></table>

<!-- caption-heading -->
<div><table><caption><h2>Caption heading</h2></caption><tr><td>a</td></tr></table><h2>After</h2></div>

<!-- caption-id -->
<table><caption id="k">Cap</caption><tr><td>a</td></tr></table>

<!-- caption-stray-div -->
<div><caption id="k">Cap</caption></div>

<!-- caption-in-cell -->
<table><tr><td>x<caption>Cap</caption>y</td><td>z</td></tr></table>

<!-- caption-row-before-cell -->
<table><tr><caption>Cap</caption><td>a</td></tr></table>

<!-- caption-after-rows -->
<table><tr><td>a</td></tr><caption>Cap</caption></table>

<!-- caption-in-unlisted-wrapper -->
<table><section><caption>X</caption></section><tr><td>a</td></tr></table>

<!-- center-id -->
<center id="c">Mid</center>

<!-- center-closes-p -->
<p>a<center>b</center>

<!-- center-align -->
<center align="left">Left</center>

<!-- center-split -->
<center>

*between*

</center>

<!-- unwrap-ids -->
<div><svg id="x">t</svg> <label id="y">l</label></div>
