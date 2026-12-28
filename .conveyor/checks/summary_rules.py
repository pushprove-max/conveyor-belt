# SPDX-License-Identifier: Apache-2.0
"""Compare the rules that produce persisted values, ignoring comments and unrelated readers."""
import ast
import subprocess
import sys
from functools import lru_cache
from pathlib import Path


def imports(module, nodes):
    for node in nodes:
        if isinstance(node, ast.ImportFrom) and node.level:
            parent = module.split("/")[:-node.level]
            for item in node.names:
                source = parent + (node.module.split(".") if node.module else [])
                if not node.module or node.module == "snapshot":
                    yield item.asname or item.name, ("/".join([*source, item.name]), None)
                else:
                    yield item.asname or item.name, ("/".join(source), item.name)


def rules(read):
    @lru_cache(None)
    def definitions(module):
        folder = ".claude/scripts" if module.startswith("dashboard_") else "conveyor/pylib"
        path = f"{folder}/{module}.py"
        tree = ast.parse(read(path), filename=path)
        for node in ast.walk(tree):
            if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)) and ast.get_docstring(node) is not None:
                del node.body[0]
        defs = {}
        for node in tree.body:
            if isinstance(node, (ast.FunctionDef, ast.ClassDef)):
                defs[node.name] = node
                if isinstance(node, ast.ClassDef):
                    for method in node.body:
                        if isinstance(method, ast.FunctionDef):
                            defs[f"{node.name}.{method.name}"] = method
            elif isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name):
                defs[node.target.id] = node
            elif isinstance(node, ast.Assign):
                for target in node.targets:
                    for name in ast.walk(target):
                        if isinstance(name, ast.Name) and isinstance(name.ctx, ast.Store):
                            defs[name.id] = node
        if module == "dashboard_limit_pricing":
            # builtin_prices_key already sends these tables through project() for repricing.
            for table in defs["_MUTABLE_DICTS"].value.values:
                del defs[table.id]
            del defs["OVERRIDDEN"], defs["PRICES_FROM"]
        return defs, dict(imports(module, tree.body))

    version = definitions("summaries")[0].get("RULE_VERSION")
    revision = ast.literal_eval(version.value) if version else 0
    result = {}
    todo = [("summaries", "refresh"), ("summaries", "endlog"), ("summaries", "months"),
            ("summarybuild", "batches"), ("summarybuild", "fold"), ("summarybuild", "project"),
            ("snapshot/testhist", "Owners.failedrun"), ("snapshot/testhist", "Owners.failedfiles"),
            ("dashboard_limit_pricing", "card_costs")]
    while todo:
        module, name = todo.pop()
        if (module, name) == ("snapshot/testhist", "Owners"):
            name = "Owners.__init__"
        if (module, name) in result:
            continue
        defs, links = definitions(module)
        if name not in defs:  # Re-export, e.g. jqv.unique from rowsview.
            result[module, name] = links[name]
            if links[name][1] is not None:
                todo.append(links[name])
            continue
        node = defs[name]
        result[module, name] = ast.dump(node)
        links = {**links, **dict(imports(module, ast.walk(node)))}
        for ref in ast.walk(node):
            if isinstance(ref, ast.Name) and isinstance(ref.ctx, ast.Load):
                if ref.id in defs:
                    todo.append((module, ref.id))
                elif ref.id in links and links[ref.id][1]:
                    todo.append(links[ref.id])
            if isinstance(ref, ast.Attribute) and isinstance(ref.value, ast.Name):
                obj = ref.value.id
                if obj == "self":
                    method = name.split(".")[0] + "." + ref.attr
                    if method in defs:
                        todo.append((module, method))
                elif obj in links and links[obj][1] is None and ref.attr != "__file__":
                    todo.append((links[obj][0], ref.attr))
    return revision, result


if __name__ == "__main__":
    base = sys.argv[1]
    old, before = rules(lambda path: subprocess.check_output(["git", "show", f"{base}:{path}"]))
    new, after = rules(lambda path: Path(path).read_bytes())
    if type(new) is not int or new < old or (new == old and before != after):
        sys.exit("conveyor/pylib/summaries.py: increase RULE_VERSION when the stored card values change")
