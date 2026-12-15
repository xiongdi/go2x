"""Go -> X identifier and module naming rules.

The rules mirror the conventions used by the X toolchain:
  * functions / methods / variables / fields / locals: snake_case
  * constants: UPPER_SNAKE_CASE
  * types (including type parameters): PascalCase
  * X keywords are avoided by appending '_' (except contextual `in`,
    which the X parser accepts as a member/local name and which is common
    in translated standard library code).
"""

from __future__ import annotations

import re

# Exact keyword table of the X compiler (src/cmd/compile/internal/syntax/x_scanner.x)
X_KEYWORDS = {
    "alias", "and", "as", "break", "concurrently", "const", "continue",
    "defer", "else", "export", "extends", "extern", "false", "for",
    "function", "if", "import", "in", "interface", "is", "jump", "label",
    "let", "loop", "module", "mutable", "nil", "not", "or", "private",
    "public", "race", "return", "struct", "true", "type", "wait", "when",
    "while",
}

# `in` works in member and binding positions in golden X files, so it does
# not need escaping.  The remaining words collide in statement/expression
# positions.
ESCAPE_KEYWORDS = X_KEYWORDS - {"in"}

BUILTIN_TYPE_NAMES = {
    "bool", "byte", "complex64", "complex128", "error", "float32", "float64",
    "int", "int8", "int16", "int32", "int64", "rune", "string",
    "uint", "uint8", "uint16", "uint32", "uint64", "uintptr", "any",
}

BUILTIN_FUNCS = {
    "append", "cap", "clear", "close", "complex", "copy", "delete", "imag",
    "len", "make", "max", "min", "new", "panic", "print", "println", "real",
    "recover",
}

BUILTIN_TYPE_MAP = {
    "bool": "boolean",
    "int": "integer",
    "rune": "character",
    "float64": "float",
    "complex64": "complex32",
    "complex128": "complex64",
    "error": "Error",
    "any": "any",
    "byte": "byte",
    "string": "string",
    "uint": "uint",
    "uint8": "uint8",
    "uint16": "uint16",
    "uint32": "uint32",
    "uint64": "uint64",
    "uintptr": "uintptr",
    "int8": "int8",
    "int16": "int16",
    "int32": "int32",
    "int64": "int64",
    "float32": "float32",
}


def snake(name: str) -> str:
    """Encode -> encode, ParseInt -> parse_int, URLPath -> url_path."""
    if not name:
        return name
    # Keep runs of capitals together, non-ASCII letters preserved.
    parts = [m.group(0) for m in re.finditer(
        r"[A-Z]+(?![a-z])|[A-Z][a-z0-9]*|[a-z0-9]+|[^\W\d_][\w]*", name)]
    merged: list[str] = []
    for tok in parts:
        # IOError -> IO + Error; merge a trailing lone capital with a
        # preceding lowercase chunk (NaN stays n_an style? old tool merges).
        if merged and len(tok) == 1 and tok.isupper() and merged[-1][-1:].islower():
            merged[-1] += tok
        else:
            merged.append(tok)
    joined = "_".join(merged)
    joined = re.sub(r"(?<=[A-Z])(?=_[0-9])_", "", joined)
    text = re.sub(r"_+", "_", joined.lower()).strip("_")
    return text or name.lower()


def shouting(name: str) -> str:
    return snake(name).upper()


def pascal(name: str) -> str:
    if not name:
        return name
    stripped = name.lstrip("_")
    if not stripped:
        return "_"
    return stripped[0].upper() + stripped[1:]


RESERVED_TYPE_NAMES = {
    "Error": "ErrorValue",
    "Float": "FloatValue",
    "String": "StringValue",
    "Integer": "IntegerValue",
    "Boolean": "BooleanValue",
    "Character": "CharacterValue",
    "Unit": "UnitType",
    "Any": "AnyType",
    "Never": "NeverType",
    "Dynamic": "DynamicType",
}


def type_xname(go_name: str) -> str:
    p = pascal(go_name)
    if go_name[:1].isupper():
        p = RESERVED_TYPE_NAMES.get(p, p)
    return safe_ident(p)


def safe_ident(name: str) -> str:
    if name in ESCAPE_KEYWORDS:
        return name + "_"
    if not name:
        return "_"
    if name[0].isdigit():
        return "_" + name
    return name


def module_alias(path: str) -> str:
    last = path.rsplit("/", 1)[-1]
    last = re.sub(r"[^0-9A-Za-z_]", "_", last)
    if last in ESCAPE_KEYWORDS:
        return last + "_"
    return last or "pkg"


def snake_kind(kind: str, go_name: str) -> str:
    if kind == "type":
        return type_xname(go_name)
    if kind == "const":
        return safe_ident(shouting(go_name))
    if kind in ("method", "field"):
        # X allows keyword-like member names (e.g. sync.WaitGroup.wait,
        # fps in strings.Builder).  Do not append '_' to member names.
        return snake(go_name)
    # func, var, local
    return safe_ident(snake(go_name))


class UniqueNames:
    """Allocates unique names in a namespace by appending _1, _2, ..."""

    def __init__(self, reserved: set[str] | None = None):
        self.used: set[str] = set(reserved or ())

    def reserve(self, name: str) -> None:
        self.used.add(name)

    def fresh(self, desired: str) -> str:
        if desired not in self.used:
            self.used.add(desired)
            return desired
        i = 1
        while f"{desired}_{i}" in self.used:
            i += 1
        name = f"{desired}_{i}"
        self.used.add(name)
        return name
