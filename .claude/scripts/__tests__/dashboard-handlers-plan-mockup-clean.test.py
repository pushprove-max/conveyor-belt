# SPDX-License-Identifier: Apache-2.0
"""Unit tests for mockup_clean() allowlist rewriting in dashboard_server_plans_mockup.py."""
import unittest

from dashboard_handlers import ds


class MockupClean(unittest.TestCase):
    def test_mockup_clean_keeps_only_what_its_allowlist_names(self):
        # Bug it catches: a script, an event handler or an outside URL that gets past the rewrite in a shape a plain
        # pattern misses: a self-closing or SVG script, a CSS escape that spells url(, image-set() of a string, @import,
        # @font-face, or an unclosed ( that hides a url( from the check.
        hostile = ('<!doctype html><style>@import "https://e.example.com/a.css";.a{color:red;background:url(https://e.example.com/x.png)}'
                   '.b{background:u\\72l(https://e.example.com/y)}.c{background-image:image-set("https://e.example.com/z.png" 1x)}'
                   '@font-face{src:url(https://e.example.com/f.woff)}.d{color:calc(1px;background:url(https://e.example.com/q)}'
                   '.e{background:url("data:image/png;base64,AAAA")}@media (min-width: 600px){.f{margin:calc(1px + 2px)}}</style>'
                   '<svg><script>x()</script><a href="https://e.example.com">s</a></svg><script/>'
                   '<p style="color:blue;background:url(https://e.example.com/s)" data-k="1" onmouseover="x()">Hi &lt;b&gt;</p>'
                   '<a href="#top">t</a><a href="https://e.example.com">e</a><img src="data:image/png;base64,AAAA" alt="ok">'
                   '<iframe src="https://e.example.com"></iframe><form action="https://e.example.com"><button formaction="https://e.example.com">b</button></form>'
                   '<!-- note --><div>open')
        want = ('<!DOCTYPE html><style>.a{color:red}\n.b{}\n.c{}\n.d{}\n.e{background:url("data:image/png;base64,AAAA")}\n'
                '@media (min-width: 600px){.f{margin:calc(1px + 2px)}}</style>'
                '<p style="color:blue" data-k="1">Hi &lt;b&gt;</p><a href="#top">t</a><a>e</a>'
                '<img src="data:image/png;base64,AAAA" alt="ok"><button>b</button><div>open</div>')
        got = ds.mockup_clean(hostile)
        self.assertEqual(got, want, f'mockup_clean: of {hostile!r} gave {got!r}')

    def test_mockup_clean_edges(self):
        cases = (
            # Bug it catches: a comment dropped from a url/**/( and the two halves written out again as url(.
            ('comment_split_url', '<style>.g{color:red;background:url/**/("https://e.example.com/u")}</style>',
             '<style>.g{color:red}</style>'),
            # Bug it catches: a comment written out as a space, so .card/**/.active becomes the descendant selector
            # .card .active and no longer styles the element with both classes.
            ('comment_joins_selector', '<style>.card/* x */.active{color:red}</style><p class="card active">Notes</p>',
             '<style>.card/**/.active{color:red}</style><p class="card active">Notes</p>'),
            # Bug it catches: a leading comment hides the name from the start-anchored checks, so /**/@page gets past
            # the at-rule allowlist and /**/padding:1rem is dropped.
            ('comment_before_name', '<style>/* Print */@page{margin:1cm}.card{color:red;/* Layout */padding:1rem}</style>',
             '<style>.card{color:red;padding:1rem}</style>'),
            # Bug it catches: each < of the CSS escaped, so a range query no longer applies; a string's < stays escaped.
            ('media_range', '<style>@media (width < 600px){.h{content:"a<b"}}</style>',
             '<style>@media (width < 600px){.h{content:"a\\3c b"}}</style>'),
            # Bug it catches: an <embed> (no end tag) dropped with all the page after it.
            ('embed_void', '<embed src="preview.pdf"><p>Notes</p>', '<p>Notes</p>'))
        for name, page, want in cases:
            with self.subTest(name):
                got = ds.mockup_clean(page)
                self.assertEqual(got, want, f'mockup_clean_{name}: of {page!r} gave {got!r}')


if __name__ == '__main__':
    unittest.main()
