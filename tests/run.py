#!/usr/bin/env python3
"""Run the mocked-runtime tests: pip install lupa && python3 -I tests/run.py"""
import base64, json, os, zlib, lupa
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

L = lupa.LuaRuntime()
L.globals().arg = L.table(root)
L.execute(open(os.path.join(root, "tests", "mock_game.lua")).read())

# scripts/params.lua decodes real blueprint strings; give it the string helpers the game has.
P = lupa.LuaRuntime()
P.globals().arg = P.table(root)

def decode_string(s):
    try:
        return zlib.decompress(base64.b64decode(s)).decode()
    except Exception:
        return None

def to_py(v):
    if lupa.lua_type(v) == "table":
        keys = list(v.keys())
        if keys and all(isinstance(k, int) for k in keys) and sorted(keys) == list(range(1, len(keys) + 1)):
            return [to_py(v[k]) for k in sorted(keys)]
        return {str(k): to_py(v[k]) for k in keys}
    return v

def to_lua(v):
    if isinstance(v, list):
        return P.table_from({i + 1: to_lua(x) for i, x in enumerate(v)})
    if isinstance(v, dict):
        return P.table_from({k: to_lua(x) for k, x in v.items()})
    return v

def json_to_table(s):
    try:
        return to_lua(json.loads(s))
    except Exception:
        return None

P.globals().helpers = P.table_from({
    "encode_string": lambda s: base64.b64encode(zlib.compress(s.encode())).decode(),
    "decode_string": decode_string,
    "table_to_json": lambda t: json.dumps(to_py(t), separators=(",", ":")),
    "json_to_table": json_to_table,
})
P.execute(open(os.path.join(root, "tests", "params_test.lua")).read())
