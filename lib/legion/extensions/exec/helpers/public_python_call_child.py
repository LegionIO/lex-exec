"""Permanent, isolated CPython keyword adapter. No project or answer resolver."""
import importlib
import inspect
import json
import os
import sys


def main():
    envelope = json.loads(sys.stdin.buffer.read().decode("utf-8"))
    if envelope["envelope"] != "exec_manifest_v1":
        raise ValueError("unsupported envelope")
    root = envelope["source_dir"]
    sys.path.insert(0, root)
    module = importlib.import_module(envelope["receiver"])
    declared = {os.path.join(root, entry["path"]) for entry in envelope["files"]}
    entry = os.path.join(root, envelope["entry"])
    if os.path.realpath(module.__file__) != entry or entry not in declared:
        raise ValueError("undeclared entry")
    name = envelope["method"]
    if name.startswith("_"):
        raise ValueError("private callable")
    callable_value = vars(module)[name]
    if not inspect.isfunction(callable_value) or callable_value.__module__ != module.__name__:
        raise ValueError("undeclared callable")
    if os.path.realpath(inspect.getsourcefile(callable_value)) not in declared:
        raise ValueError("undeclared callable source")
    payload = json.loads(envelope["public_input"])
    before = json.dumps(payload, ensure_ascii=False, separators=(",", ":"))
    output = callable_value(**payload)
    unchanged = before == json.dumps(payload, ensure_ascii=False, separators=(",", ":"))
    sys.stdout.write(json.dumps({"output": output, "unchanged": unchanged}, ensure_ascii=False, allow_nan=False, separators=(",", ":")))


if __name__ == "__main__":
    main()
