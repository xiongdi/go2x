"""Helpers for working with the JSON AST emitted by astjson.exe."""

from __future__ import annotations

TOK = {
    1: "EOF", 2: "COMMENT", 4: "IDENT", 5: "INT", 6: "FLOAT", 7: "IMAG",
    8: "CHAR", 9: "STRING", 12: "+", 13: "-", 14: "*", 15: "/", 16: "%",
    17: "&", 18: "|", 19: "^", 20: "<<", 21: ">>", 22: "&^",
    23: "+=", 24: "-=", 25: "*=", 26: "/=", 27: "%=", 28: "&=",
    29: "|=", 30: "^=", 31: "<<=", 32: ">>=", 33: "&^=",
    34: "&&", 35: "||", 36: "<-", 37: "++", 38: "--", 39: "==",
    40: "<", 41: ">", 42: "=", 43: "!", 44: "!=", 45: "<=", 46: ">=",
    47: ":=", 48: "...", 49: "(", 50: "[", 51: "{", 52: ",", 53: ".",
    54: ")", 55: "]", 56: "}", 57: ";", 58: ":",
    61: "break", 62: "case", 63: "chan", 64: "const", 65: "continue",
    66: "default", 67: "defer", 68: "else", 69: "fallthrough", 70: "for",
    71: "func", 72: "go", 73: "goto", 74: "if", 75: "import",
    76: "interface", 77: "map", 78: "package", 79: "range", 80: "return",
    81: "select", 82: "struct", 83: "switch", 84: "type", 85: "var",
    88: "~",
}


def kind(n) -> str:
    """Classify an ast.Node JSON dict by its field signature."""
    if n is None:
        return "Nil"
    if isinstance(n, list):
        return "List"
    if not isinstance(n, dict):
        return "Other"
    k = set(n.keys())
    if "name_pos" in k and "name" in k:
        return "Ident"
    if "value_pos" in k and "value" in k and "kind" in k:
        return "BasicLit"
    if "path" in k and "end_pos" in k:
        return "ImportSpec"
    if "values" in k and "names" in k:
        return "ValueSpec"
    if "type_params" in k and "assign" in k:
        return "TypeSpec"
    if "specs" in k and "tok" in k:
        return "GenDecl"
    if "recv" in k and "type" in k and "name" in k:
        return "FuncDecl"
    if "file_start" in k and "decls" in k:
        return "File"
    if "names" in k and "type" in k and "tag" in k:
        return "Field"
    if "opening" in k and "closing" in k and "list" in k:
        return "FieldList"
    if "elt" in k and "ellipsis" in k:
        return "Ellipsis"
    if "type" in k and "body" in k and "lparen" not in k:
        return "FuncLit"
    if "lbrace" in k and "elts" in k:
        return "CompositeLit"
    if "lparen" in k and "rparen" in k and "x" in k and "type" in k:
        return "TypeAssertExpr"
    if "lparen" in k and "rparen" in k and "x" in k:
        return "ParenExpr"
    if "sel" in k and "x" in k:
        return "SelectorExpr"
    if "lbrack" in k and "rbrack" in k and "indices" in k:
        return "IndexListExpr"
    if "lbrack" in k and "rbrack" in k and "slice3" in k:
        return "SliceExpr"
    if "lbrack" in k and "rbrack" in k and "index" in k:
        return "IndexExpr"
    if "fun" in k and "args" in k:
        return "CallExpr"
    if "star" in k and "x" in k:
        return "StarExpr"
    if "op_pos" in k and "op" in k and "x" in k and "y" not in k:
        return "UnaryExpr"
    if "op_pos" in k and "op" in k and "x" in k and "y" in k:
        return "BinaryExpr"
    if "key" in k and "colon" in k and "value" in k:
        return "KeyValueExpr"
    if "lbrack" in k and "elt" in k and "len" in k:
        return "ArrayType"
    if "struct" in k and "fields" in k:
        return "StructType"
    if "func" in k and "params" in k:
        return "FuncType"
    if "interface" in k and "methods" in k:
        return "InterfaceType"
    if "map" in k and "key" in k and "value" in k:
        return "MapType"
    if "begin" in k and "arrow" in k and "dir" in k and "value" in k:
        return "ChanType"
    if "lbrace" in k and "list" in k:
        return "BlockStmt"
    if "if" in k and "cond" in k and "body" in k:
        return "IfStmt"
    if "for" in k and "init" in k and "post" in k:
        return "ForStmt"
    if "for" in k and "key" in k and "range" in k and "x" in k:
        return "RangeStmt"
    if "lhs" in k and "tok" in k and "rhs" in k:
        return "AssignStmt"
    if "return" in k and "results" in k:
        return "ReturnStmt"
    if "tok" in k and "label" in k and "tok_pos" in k:
        return "BranchStmt"
    if "switch" in k and "tag" in k and "body" in k:
        return "SwitchStmt"
    if "switch" in k and "assign" in k and "body" in k:
        return "TypeSwitchStmt"
    if "case" in k and "list" in k and "body" in k:
        return "CaseClause"
    if "case" in k and "comm" in k and "body" in k:
        return "CommClause"
    if "select" in k and "body" in k:
        return "SelectStmt"
    if "defer" in k and "call" in k:
        return "DeferStmt"
    if "go" in k and "call" in k:
        return "GoStmt"
    if "chan" in k and "arrow" in k and "value" in k:
        return "SendStmt"
    if "x" in k and "tok" in k and "tok_pos" in k:
        return "IncDecStmt"
    if "x" in k and len(k) == 1:
        return "ExprStmt"
    if "label" in k and "colon" in k and "stmt" in k:
        return "LabeledStmt"
    if "decl" in k:
        return "DeclStmt"
    if "semicolon" in k and "implicit" in k:
        return "EmptyStmt"
    return "Unknown:" + ",".join(sorted(k))


def tokstr(n, field="tok") -> str:
    return TOK.get(n.get(field), str(n.get(field)))


def node_kind_of_lit(n) -> str:
    k = n.get("kind")
    if k == 5:
        return "INT"
    if k == 6:
        return "FLOAT"
    if k == 7:
        return "IMAG"
    if k == 8:
        return "CHAR"
    if k == 9:
        return "STRING"
    return str(k)


def is_ident_name(n, name: str) -> bool:
    return kind(n) == "Ident" and n.get("name") == name


def field_names(field) -> list[dict]:
    return field.get("names") or []


def ident_name(expr) -> str | None:
    return expr.get("name") if kind(expr) == "Ident" else None
