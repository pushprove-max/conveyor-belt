# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server_plans.py: HTML and CSS allowlist rewriting for GET /plan/mockup.
import html
import html.parser
import re

# The mockup's HTML is parsed and written out again (mockup_clean()), so only what these lists name reaches the page:
# a tag of no list is left out with its text kept; a tag of MOCKUP_DROP is left out with all it holds.
MOCKUP_VOID = {'br', 'hr', 'img', 'input', 'col', 'wbr'}
MOCKUP_TAGS = MOCKUP_VOID | {
    'html', 'head', 'body', 'title', 'main', 'header', 'footer', 'nav', 'section', 'article', 'aside', 'div', 'span', 'p',
    'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'ul', 'ol', 'li', 'dl', 'dt', 'dd', 'table', 'thead', 'tbody', 'tfoot', 'tr', 'th',
    'td', 'caption', 'colgroup', 'pre', 'code', 'kbd', 'samp', 'var', 'blockquote', 'figure', 'figcaption', 'em', 'strong',
    'b', 'i', 'u', 's', 'small', 'sub', 'sup', 'mark', 'abbr', 'time', 'a', 'button', 'label', 'select', 'option',
    'optgroup', 'textarea', 'fieldset', 'legend', 'details', 'summary', 'progress', 'meter'}
MOCKUP_DROP = {'script', 'iframe', 'object', 'embed', 'noscript', 'noembed', 'noframes', 'template', 'svg', 'math',
               'frameset', 'applet', 'xmp', 'plaintext'}
MOCKUP_DROP_VOID = {'embed'}  # a tag of MOCKUP_DROP with no end tag: it holds nothing, so only the tag is left out
MOCKUP_ATTRS = {'class', 'id', 'title', 'lang', 'dir', 'style', 'role', 'hidden'}  # on any tag, with aria-* and data-*
MOCKUP_TAG_ATTRS = {
    'a': {'href'}, 'img': {'src', 'alt', 'width', 'height'}, 'td': {'colspan', 'rowspan'}, 'th': {'colspan', 'rowspan', 'scope'},
    'col': {'span'}, 'colgroup': {'span'}, 'ol': {'start', 'reversed'}, 'label': {'for'}, 'button': {'type', 'disabled'},
    'input': {'type', 'value', 'placeholder', 'checked', 'disabled', 'readonly', 'name'}, 'select': {'disabled', 'multiple'},
    'option': {'value', 'selected', 'disabled'}, 'optgroup': {'label', 'disabled'}, 'details': {'open'},
    'textarea': {'rows', 'cols', 'placeholder', 'disabled', 'readonly'}, 'time': {'datetime'},
    'progress': {'value', 'max'}, 'meter': {'value', 'min', 'max', 'low', 'high', 'optimum'}}
MOCKUP_DATA_IMAGE = re.compile(r'\s*data:image/(png|gif|jpeg|webp);base64,[A-Za-z0-9+/=\s]*')  # the one URL an image keeps
MOCKUP_CSS_AT = {'media', 'supports', 'keyframes', '-webkit-keyframes', 'layer', 'container'}  # the at-rules kept
MOCKUP_CSS_FUNCS = {  # the CSS functions kept, with url() of a data image; any other one drops its declaration
    '', 'rgb', 'rgba', 'hsl', 'hsla', 'hwb', 'lab', 'lch', 'oklab', 'oklch', 'color-mix', 'calc', 'var', 'min', 'max',
    'clamp', 'linear-gradient', 'radial-gradient', 'conic-gradient', 'repeating-linear-gradient',
    'repeating-radial-gradient', 'repeating-conic-gradient', 'translate', 'translatex', 'translatey', 'translate3d',
    'rotate', 'rotatex', 'rotatey', 'rotatez', 'scale', 'scalex', 'scaley', 'skew', 'skewx', 'skewy', 'matrix',
    'perspective', 'cubic-bezier', 'steps', 'minmax', 'repeat', 'fit-content', 'blur', 'brightness', 'contrast',
    'drop-shadow', 'grayscale', 'hue-rotate', 'invert', 'opacity', 'saturate', 'sepia', 'counter', 'counters', 'attr',
    'not', 'is', 'where', 'has', 'nth-child', 'nth-last-child', 'nth-of-type', 'nth-last-of-type', 'lang', 'dir'}
# A CSS text's tokens: a comment (written out as /**/), one with no end (it and all after it left out), a string, a string with
# no end, { } ;, a url() with no quotes, a url( before a quoted one, other text up to the next of these, a lone /.
MOCKUP_CSS_STRING = r'''"(?:[^"\n\\]|\\[^\n])*"|'(?:[^'\n\\]|\\[^\n])*\''''
MOCKUP_CSS_TOKEN = re.compile(rf'''/\*.*?\*/|/\*.*|{MOCKUP_CSS_STRING}|["'][^\n]*|[{{}};]'''
                              r'''|(?i:url)\(\s*[^)"'\s]*\s*\)|(?i:url)\(|(?:(?!(?i:url)\()[^{};"'/])+|/''', re.DOTALL)


def mockup_css_tokens(css):
    """css's tokens. A comment is written out again as an empty one, /**/: the browser then parts the tokens on each
    side just as the first one did (`url/**/(` is no url(, and `.card/**/.active` no descendant selector). A string's
    < is written \\3c, so no string ends the <style> early."""
    out = []
    for m in MOCKUP_CSS_TOKEN.finditer(css):
        t = m.group()
        if t.startswith('/*'):
            if not t.endswith('*/') or len(t) < 4:
                break  # a comment with no end: the browser reads all after it as the comment
            out.append('/**/')
            continue
        out.append(t.replace('<', '\\3c ') if t[0] in '"\'' else t)
    return out


def mockup_css_ok(toks):
    """Whether these tokens (a declaration, or a rule's prelude) load nothing and a browser reads them as they are read
    here: each string ended on its line, no backslash outside a string (it can spell any name), each ( and [ closed,
    each function of MOCKUP_CSS_FUNCS, and each url() a data image."""
    depth = {'(': 0, '[': 0}
    for i, t in enumerate(toks):
        if t[0] in '"\'':
            if not re.fullmatch(MOCKUP_CSS_STRING, t):
                return False
        elif t[:4].lower() == 'url(':
            url = t[4:-1] if t.endswith(')') and len(t) > 4 else mockup_css_quoted(toks, i)
            if url is None or '\\' in url or not MOCKUP_DATA_IMAGE.fullmatch(url):
                return False
            depth['('] += not t.endswith(')')  # a quoted url's ) is in the text after its string
        elif '\\' in t or any(f.lower() not in MOCKUP_CSS_FUNCS for f in re.findall(r'([-\w]*)\(', t)):
            return False
        else:
            for c in t:
                if c in '([)]':
                    depth['(' if c in '()' else '['] += 1 if c in '([' else -1
                    if min(depth.values()) < 0:
                        return False
    return not any(depth.values()) and not mockup_css_split(toks)


def mockup_css_split(toks):
    """Whether a comment (a /**/ token) stands between a name and a (, as in url/**/(: no function in the browser, and
    no valid CSS, so its declaration or rule is left out with the URL it may hold."""
    return any(t == '/**/' and re.search(r'[-\w]$', toks[i - 1]) and toks[i + 1].lstrip().startswith('(')
               for i, t in enumerate(toks[1:-1], 1))


def mockup_css_quoted(toks, i):
    """The text of the string just after the url( at toks[i], or None when no string ended on its line is there."""
    if i + 1 < len(toks) and re.fullmatch(MOCKUP_CSS_STRING, toks[i + 1]):
        return toks[i + 1][1:-1]
    return None


def mockup_css_block(toks, i):
    """The declarations from toks[i] to the } that ends them (or the end): (the ones kept, joined by ;, the index after
    the }). A declaration is kept when it is a name, a colon and a value mockup_css_ok() takes; one that holds a block
    is left out with the block."""
    kept, decl = [], []
    while i < len(toks) and toks[i] != '}':
        t = toks[i]
        i += 1
        if t == '{':
            i, decl = mockup_css_skip(toks, i), [None]  # a nested rule: left out, and the declaration it is in
            continue
        if t != ';':
            decl.append(t)
            continue
        kept.append(decl)
        decl = []
    kept.append(decl)
    out = []
    for d in kept:
        d = mockup_css_lead(d)
        if None in d or not d:
            continue
        text = ''.join(d).strip()
        if re.match(r'(--[-\w]+|-?[A-Za-z][-A-Za-z0-9]*)\s*:', text) and mockup_css_ok(d):
            out.append(text)
    return ';'.join(out), i + 1


def mockup_css_lead(toks):
    """toks without the comments (/**/) and blanks at their start, so the checks anchored at the start read the name
    the browser reads: /**/@page is the at-rule @page, and /**/padding:1rem the declaration padding."""
    i = 0
    while i < len(toks) and toks[i] is not None and (toks[i] == '/**/' or not toks[i].strip()):
        i += 1
    return toks[i:]


def mockup_css_skip(toks, i):
    """The index after the } that closes the block whose { is just before toks[i]."""
    depth = 1
    while i < len(toks) and depth:
        depth += {'{': 1, '}': -1}.get(toks[i], 0)
        i += 1
    return i


def mockup_css_rules(toks, i, out, depth):
    """The rules from toks[i] to the } that ends them (depth > 0) or the end; each one kept appended to out. Returns
    the index after the }. A rule is kept when its prelude passes mockup_css_ok(); an at-rule only of MOCKUP_CSS_AT
    and with a block (an @import, @font-face or @charset is left out)."""
    while i < len(toks):
        if toks[i] in (';', '}'):
            i += 1
            if toks[i - 1] == '}' and depth:
                return i
            continue
        j = i
        while j < len(toks) and toks[j] not in ('{', ';', '}'):
            j += 1
        pre = mockup_css_lead(toks[i:j])
        if j == len(toks) or toks[j] != '{':
            i = j  # a statement (@import "x";) or text with no block: left out
            continue
        text = ''.join(pre).strip()
        at = re.match(r'@([-A-Za-z]+)', text)
        if not mockup_css_ok(pre) or text.startswith('@') and (not at or at.group(1).lower() not in MOCKUP_CSS_AT or depth > 8):
            i = mockup_css_skip(toks, j + 1)
        elif at:
            inner = []
            i = mockup_css_rules(toks, j + 1, inner, depth + 1)
            out.append(f'{text}{{{"".join(inner)}}}')
        else:
            decls, i = mockup_css_block(toks, j + 1)
            out.append(f'{text}{{{decls}}}')
    return i


def mockup_css(css, decls=False):
    """css written out again with only what mockup_css_ok() takes: a style sheet, or the declarations of a style
    attribute (decls). A < outside a string is kept (`@media (width < 600px)`), but never just before a /: no text
    ends the <style> early."""
    toks = mockup_css_tokens(css)
    if decls:
        text = mockup_css_block(toks, 0)[0]
    else:
        out = []
        mockup_css_rules(toks, 0, out, 0)
        text = '\n'.join(out)
    return text.replace('</', '< /')


class MockupClean(html.parser.HTMLParser):
    """The HTML parsed and written out again (out): only the tags of MOCKUP_TAGS and the attributes of MOCKUP_ATTRS,
    MOCKUP_TAG_ATTRS, aria-* and data-*; an href only to a #place on the page, an img src only a data image, CSS by
    mockup_css(); text and values escaped, each tag closed. No comment, no tag of MOCKUP_DROP and nothing in one."""

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.out, self.open, self.skip, self.css = [], [], None, None

    def handle_decl(self, decl):
        if decl.lower().startswith('doctype') and not self.out:
            self.out.append('<!DOCTYPE html>')

    def handle_starttag(self, tag, attrs):
        if self.skip:
            self.skip[1] += tag == self.skip[0]
            return
        if tag in MOCKUP_DROP:
            if tag not in MOCKUP_DROP_VOID:
                self.skip = [tag, 1]
        elif tag == 'style':
            self.css = []
        elif tag in MOCKUP_TAGS:
            self.out.append(f'<{tag}{mockup_attrs(tag, attrs)}>')
            if tag not in MOCKUP_VOID:
                self.open.append(tag)

    def handle_startendtag(self, tag, attrs):
        if tag in MOCKUP_DROP or tag == 'style':
            return
        self.handle_starttag(tag, attrs)
        if tag not in MOCKUP_VOID:
            self.handle_endtag(tag)

    def handle_endtag(self, tag):
        if self.skip:
            self.skip[1] -= tag == self.skip[0]
            if not self.skip[1]:
                self.skip = None
        elif tag == 'style' and self.css is not None:
            self.out.append(f'<style>{mockup_css("".join(self.css))}</style>')
            self.css = None
        elif tag in self.open:
            while self.open:
                t = self.open.pop()
                self.out.append(f'</{t}>')
                if t == tag:
                    break

    def handle_data(self, data):
        if self.skip:
            return
        if self.css is not None:
            self.css.append(data)
        else:
            self.out.append(html.escape(data, quote=False))


def mockup_attrs(tag, attrs):
    """The attributes of tag kept, written out: ' name="value"' each."""
    out = []
    for name, value in attrs:
        if name not in MOCKUP_ATTRS and name not in MOCKUP_TAG_ATTRS.get(tag, ()) and not re.fullmatch(r'(aria|data)-[a-z0-9-]+', name):
            continue
        value = value or ''
        if name == 'style':
            value = mockup_css(value, decls=True)
        elif (name == 'href' and not re.fullmatch(r'#[-\w.:]*', value)) or (name == 'src' and not MOCKUP_DATA_IMAGE.fullmatch(value)):
            continue
        out.append(f' {name}="{html.escape(value)}"')
    return ''.join(out)


def mockup_clean(text):
    """The mockup's HTML written out again by MockupClean: a <style> or tag left open at the end is closed."""
    p = MockupClean()
    p.feed(text)
    p.close()
    if p.css is not None and not p.skip:
        p.handle_endtag('style')
    p.skip = None
    while p.open:
        p.out.append(f'</{p.open.pop()}>')
    return ''.join(p.out)
