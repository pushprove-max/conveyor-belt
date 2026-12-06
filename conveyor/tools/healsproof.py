# SPDX-License-Identifier: Apache-2.0
"""python3 healsproof.py <before> <after>: the code proof of a Python file for healsproof() (conveyor/lib/healsproof.sh).

The two texts' syntax trees, each docstring (the first statement of a module, class or function when it is a string)
blanked, must be equal; ast.dump leaves out line and column numbers, and comments are not in the tree. Exit 0 when they
are equal, 1 with the reason on stdout when they differ, 2 with the reason when a text does not parse.
"""

import ast
import sys

DOCS = (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)


def shape(data):
    tree = ast.parse(data)
    for node in ast.walk(tree):
        if isinstance(node, DOCS) and node.body:
            first = node.body[0]
            if isinstance(first, ast.Expr) and isinstance(first.value, ast.Constant) and isinstance(first.value.value, str):
                first.value.value = ""
    return ast.dump(tree)


def proof(before, after):
    """(0, "") when the code of the two texts (bytes or str) is equal; (1, why) when it differs; (2, why) when a text
    does not parse."""
    try:
        a, b = shape(before), shape(after)
    except (SyntaxError, ValueError) as e:
        return 2, f"the text does not parse as .py: {e}"
    if a != b:
        return 1, "the code differs, not only its comments (.py syntax tree, docstrings blanked)"
    return 0, ""


def main(argv):
    if len(argv) != 2:
        print("usage: python3 healsproof.py <before> <after>")
        return 2
    try:
        with open(argv[0], "rb") as f:
            before = f.read()
        with open(argv[1], "rb") as f:
            after = f.read()
    except OSError as e:
        print(f"the text cannot be read: {e}")
        return 2
    code, why = proof(before, after)
    if why:
        print(why)
    return code


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
