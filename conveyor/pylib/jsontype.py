# SPDX-License-Identifier: Apache-2.0
"""A JSON value read against a Python type: the reader of the dataclass schemas of pylib/schema.py.

A type is written as Python's typing writes it, and conform() reads it as jq tests a value: float is any JSON number,
X | None is X or null, Literal[...] one of those values (of the same JSON type), list[X] and dict[str, X] each item
of type X, a Shape (a dataclass) an object of its fields, Any any value. Annotated[X, ALT] is jq's `.k // d`: null and
false take the default d, which passes. Annotated[X, f] adds the test f, on a value of type X.

A Shape's fields are its object's keys (key() names one that Python keeps as a word: from, class, pass): a field with
no default must be there, one with default ABSENT may be left out. An object with OPEN set may have other keys, and a
field it leaves out reads as null, as jq reads it. A Shape's rule() tests what joins its fields, on an object whose
fields are each of their type. A field with metadata extra is no key: it keeps what a reader did not know.

The engine runs on Python 3 older than 3.10 too (lib/records.sh, PYMOD), which has no `X | Y` of types: a module of
Shapes starts `from __future__ import annotations`, so its fields' types stay text, and spec() reads `X | Y` in that
text as Union[X, Y]. No `X | Y` of types is written outside an annotation.
"""
import ast
import json
import math
import sys
import types
from dataclasses import MISSING, dataclass, field, fields
from typing import (
    TYPE_CHECKING,
    Annotated,
    Any,
    ClassVar,
    Literal,
    Union,
    get_args,
    get_origin,
)

# Python 3.10's type of `X | Y`; Union alone before it.
UnionType = getattr(types, "UnionType", Union)

if TYPE_CHECKING:
    from typing import dataclass_transform
else:
    def dataclass_transform(**_):
        """typing's own from Python 3.11, for a type checker alone: Shape makes each subclass a dataclass itself."""
        return lambda c: c

# A field's default when its key may be left out. Typed Any, as it stands in a field of any type.
ABSENT: Any = type("Absent", (), {"__repr__": lambda self: "ABSENT"})()
# jq's `.k // d`: null and false take d, which passes the field's test.
ALT = object()


class SchemaError(ValueError):
    """A record whose known field is not of its type: field names that field."""

    def __init__(self, field_name, msg):
        super().__init__(msg)
        self.field = field_name


def wrongtype(k, tp, v):
    return f"field {k}: {json.dumps(v)[:80]} is not of its type ({describe(tp)})"


def nonempty(v):
    return len(v) > 0


def whole(v):
    """jq's `. == floor`: a number past a float's range is its own floor, NaN never is."""
    return math.isinf(v) or (not math.isnan(v) and v == math.floor(v))


def key(name, default=MISSING):
    """A field whose key is a word Python keeps (from, class, pass)."""
    return field(default=default, metadata={"key": name})


@dataclass_transform(field_specifiers=(field, key))
class Shape:
    """An object of a schema: each subclass is a dataclass of its fields (the module's docstring)."""
    OPEN: ClassVar[bool] = False

    def __init_subclass__(cls, **kw):
        super().__init_subclass__(**kw)
        dataclass(cls)

    @staticmethod
    def rule(d):
        return True


def conform(tp, v):
    """True when the JSON value v is of the type tp (the module's docstring)."""
    o = get_origin(tp)
    if o is Annotated:
        base, *marks = get_args(tp)
        if ALT in marks and (v is None or v is False):
            return True
        return conform(base, v) and all(m(v) for m in marks if m is not ALT)
    if o in (Union, UnionType):
        return any(conform(a, v) for a in get_args(tp))
    if o is Literal:
        return any(type(v) is type(x) and v == x for x in get_args(tp))
    if o in (list, dict):
        return isinstance(v, o) and all(conform(get_args(tp)[-1], x) for x in (v if o is list else v.values()))
    return plain(tp, v)


def plain(tp, v):
    """conform() of a type with no arguments."""
    if tp is Any:
        return True
    if tp is float:
        return isinstance(v, (int, float)) and not isinstance(v, bool)
    if tp in (str, bool, dict, list, type(None)):
        return isinstance(v, tp)
    if isinstance(tp, type) and issubclass(tp, Shape):
        return shaped(tp, v)
    raise TypeError(f"jsontype.py: no test for the type {tp!r}")


SPECS = {}


class Unions(ast.NodeTransformer):
    """`X | Y` in a type's text as Union[X, Y] (the module's docstring)."""

    def visit_BinOp(self, node):
        self.generic_visit(node)
        if not isinstance(node.op, ast.BitOr):
            raise TypeError(f"jsontype.py: a type's text has an operator other than |: {ast.dump(node)}")
        return ast.Subscript(value=ast.Name(id="Union", ctx=ast.Load()), slice=ast.Tuple(elts=[node.left, node.right], ctx=ast.Load()),
                             ctx=ast.Load())


def resolved(cls, f):
    """The type of the field f of the Shape cls: its annotation, read from its text in the module of the class that
    declares it when it is text."""
    if not isinstance(f.type, str):
        return f.type
    owner = next(c for c in cls.__mro__ if f.name in vars(c).get("__annotations__", {}))
    tree = ast.fix_missing_locations(ast.Expression(Unions().visit(ast.parse(f.type, mode="eval").body)))
    return eval(compile(tree, f"<type of {owner.__name__}.{f.name}>", "eval"), vars(sys.modules[owner.__module__]), {"Union": Union})


def spec(cls):
    """[(key, type, required, attribute name)] of the Shape cls's fields."""
    if cls not in SPECS:
        SPECS[cls] = [(f.metadata.get("key", f.name), resolved(cls, f), f.default is MISSING and f.default_factory is MISSING, f.name)
                      for f in fields(cls) if not f.metadata.get("extra")]
    return SPECS[cls]


def shaped(cls, d):
    if not isinstance(d, dict):
        return False
    s = spec(cls)
    if not cls.OPEN and not set(d) <= {k for k, *_ in s}:
        return False
    for k, tp, req, _ in s:
        if k in d:
            if not conform(tp, d[k]):
                return False
        elif req and (not cls.OPEN or not conform(tp, None)):
            return False
    return cls.rule(d)


def describe(tp):
    """The type tp in words, for an error."""
    o, a = get_origin(tp), get_args(tp)
    if o is Annotated:
        tests = [m.__name__ for m in a[1:] if m is not ALT and m.__name__ != "<lambda>"]
        return describe(a[0]) + "".join(f" ({t})" for t in tests) + (", null or false" if ALT in a[1:] else "")
    if o in (Union, UnionType):
        return " or ".join(describe(x) for x in a)
    if o is Literal:
        return " or ".join(json.dumps(x) for x in a)
    if o in (list, dict):
        return f"{'list' if o is list else 'object'} of {describe(a[-1])}"
    names = {float: "number", str: "text", bool: "boolean", dict: "object", list: "list", type(None): "null"}
    return "any value" if tp is Any else names.get(tp) or f"object {tp.__name__}"
