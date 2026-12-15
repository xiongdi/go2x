"""Go AST -> X source emitter."""

from __future__ import annotations

import re
from dataclasses import dataclass, field

from . import astnodes as A
from . import naming
from .packages import (
    DeclInfo, FieldInfo, FileModel, ImportSpec, MethodInfo, PackageModel,
    TypeInfo, base_type_name, go_unquote, is_pointer_type, type_params_list,
)


class Unsupported(Exception):
    pass


@dataclass
class Binding:
    go_name: str | None
    xname: str
    type_node: dict | None = None
    mutable: bool = True
    kind: str = "var"


class Scope:
    def __init__(self, parent: "Scope | None" = None):
        self.parent = parent
        self.bindings: dict[str, Binding] = {}
        self.types: dict[str, object] = {}  # name -> xname str or TypeInfo

    def define(self, b: Binding):
        if b.go_name:
            self.bindings[b.go_name] = b

    def lookup(self, name: str) -> Binding | None:
        s = self
        while s is not None:
            if name in s.bindings:
                return s.bindings[name]
            s = s.parent
        return None

    def lookup_type(self, name: str):
        s = self
        while s is not None:
            if name in s.types:
                return s.types[name]
            s = s.parent
        return None


@dataclass
class FuncCtx:
    parent: "FuncCtx | None"
    uniq: naming.UniqueNames
    result_entries: list[dict] = field(default_factory=list)
    result_types: list[dict | None] = field(default_factory=list)
    loops: list[dict] = field(default_factory=list)


def mk_ident(name: str) -> dict:
    return {"name_pos": 0, "name": name, "obj": None}


def mk_selector(xname: str, sel: str) -> dict:
    return {"x": mk_ident(xname), "sel": mk_ident(sel)}


def mk_ptr(inner: dict) -> dict:
    return {"star": 0, "x": inner}


def mk_slice(elt: dict) -> dict:
    return {"lbrack": 0, "len": None, "elt": elt}


def mk_array(elt: dict, length) -> dict:
    return {"lbrack": 0, "len": length, "elt": elt}


def mk_map(key: dict, val: dict) -> dict:
    return {"map": 0, "key": key, "value": val}


def mk_chan(val: dict) -> dict:
    return {"begin": 0, "arrow": 0, "dir": 1, "value": val}


INT_TYPE = mk_ident("int")
STRING_TYPE = mk_ident("string")
BOOL_TYPE = mk_ident("bool")
BYTE_TYPE = mk_ident("byte")
RUNE_TYPE = mk_ident("rune")
ERROR_TYPE = mk_ident("error")


def unwrap_paren(n):
    while n is not None and A.kind(n) == "ParenExpr":
        n = n.get("x")
    return n


def root_ident(n) -> str | None:
    n = unwrap_paren(n)
    k = A.kind(n)
    if k == "Ident":
        return n.get("name")
    if k == "SelectorExpr":
        return root_ident(n.get("x"))
    if k == "IndexExpr":
        return root_ident(n.get("x"))
    if k == "IndexListExpr":
        return root_ident(n.get("x"))
    if k == "SliceExpr":
        return root_ident(n.get("x"))
    if k == "TypeAssertExpr":
        return root_ident(n.get("x"))
    return None


def expand_field_types(fieldlist) -> list[dict | None]:
    """Result types from a FieldList (one entry per named result)."""
    out: list[dict | None] = []
    if not fieldlist:
        return out
    for f in fieldlist.get("list") or []:
        names = f.get("names") or []
        typ = f.get("type")
        if names:
            for _ in names:
                out.append(typ)
        else:
            out.append(typ)
    return out


def expand_result_entries(fieldlist) -> list[dict]:
    out = []
    if not fieldlist:
        return out
    for f in fieldlist.get("list") or []:
        names = f.get("names") or []
        typ = f.get("type")
        if names:
            for nm in names:
                out.append({"go_name": nm.get("name"), "type_node": typ})
        else:
            out.append({"go_name": None, "type_node": typ})
    return out


def string_literal_to_x(value: str) -> str:
    """Convert a Go string literal (interpreted or raw) to X string text."""
    if not value:
        return '""'
    if value[0] == '`' and value[-1] == '`':
        raw = value[1:-1]
        # Go raw strings drop carriage returns.
        raw = raw.replace("\r", "")
        out = ['"']
        for ch in raw:
            if ch == "\\":
                out.append("\\\\")
            elif ch == '"':
                out.append('\\"')
            elif ch == "\n":
                out.append("\\n")
            elif ch == "\t":
                out.append("\\t")
            elif ord(ch) < 0x20:
                out.append("\\x%02x" % ord(ch))
            else:
                out.append(ch)
        out.append('"')
        return "".join(out)
    return value


def comment_group_text(doc) -> list[str]:
    if not doc:
        return []
    lines = []
    for c in doc.get("list") or []:
        text = c.get("text", "")
        for ln in text.splitlines():
            m = re.match(r"^(\s*)//go:(.*)$", ln)
            if m:
                ln = m.group(1) + "//x:" + m.group(2)
            lines.append(ln)
    return lines


def leading_source_comments(source: str) -> list[str]:
    lines = source.splitlines()
    pre = []
    for ln in lines:
        if re.match(r"^\s*package\s+[A-Za-z_]\w*\s*$", ln):
            break
        pre.append(ln)
    else:
        pre = []
    while pre and pre[-1].strip() == "":
        pre.pop()
    out = []
    for ln in pre:
        m = re.match(r"^(\s*)//go:(.*)$", ln)
        if m:
            ln = m.group(1) + "//x:" + m.group(2)
        out.append(ln)
    return out


class Emitter:
    def __init__(self, env, pkg: PackageModel, fm: FileModel):
        self.env = env
        self.pkg = pkg
        self.fm = fm
        self.out: list[str] = []
        self._pkg_mutated: set[str] | None = None
        self._deferred: list[str] = []  # unused
        self._local_anon_counter = 0
        self._fc: FuncCtx | None = None

    # ------------------------------------------------------------------
    # low level output
    # ------------------------------------------------------------------
    @staticmethod
    def ind_s(level: int) -> str:
        return "    " * level

    def emit_line(self, ind: int, text: str):
        self.out.append(self.ind_s(ind) + text)

    def emit_blank(self):
        if self.out and self.out[-1] != "":
            self.out.append("")

    def convert_comment_lines(self, lines: list[str]) -> list[str]:
        out = []
        for ln in lines:
            m = re.match(r"^(\s*)//x:linkname\s+(\S+)(.*)$", ln)
            if m:
                local = m.group(2)
                d = getattr(self.pkg, "decls", {}).get(local)
                if d is not None:
                    xl = d.xname
                else:
                    xl = naming.safe_ident(naming.snake(local))
                ln = f"{m.group(1)}//x:linkname {xl}{m.group(3)}"
            out.append(ln)
        return out

    def emit_comments(self, doc, ind: int):
        for ln in self.convert_comment_lines(comment_group_text(doc)):
            self.emit_line(ind, ln)

    # ------------------------------------------------------------------
    # package helpers
    # ------------------------------------------------------------------
    def pkg_decl_names(self) -> set[str]:
        return {d.xname for d in self.pkg.decls.values()}

    def package_mutated_vars(self) -> set[str]:
        if self._pkg_mutated is not None:
            return self._pkg_mutated
        var_names = {d.go_name for d in self.pkg.decls.values() if d.kind == "var"}
        mutated: set[str] = set()

        def walk(n):
            if isinstance(n, list):
                for it in n:
                    walk(it)
                return
            if not isinstance(n, dict):
                return
            k = A.kind(n)
            if k == "AssignStmt":
                for lhs in n.get("lhs") or []:
                    r = root_ident(lhs)
                    if r in var_names:
                        mutated.add(r)
            elif k == "IncDecStmt":
                r = root_ident(n.get("x"))
                if r in var_names:
                    mutated.add(r)
            elif k == "UnaryExpr":
                if A.tokstr(n, "op") == "&":
                    r = root_ident(n.get("x"))
                    if r in var_names:
                        mutated.add(r)
            for v in n.values():
                walk(v)

        for f in self.pkg.files:
            walk(f.ast)
        self._pkg_mutated = mutated
        return mutated

    def import_binding(self, name: str, scope: Scope | None = None) -> ImportSpec | None:
        if scope is not None:
            b = scope.lookup(name)
            if b is not None:
                return None
        return self.fm.import_by_name.get(name)

    def import_alias(self, imp: ImportSpec) -> str:
        if imp.xalias and imp.xalias not in (".", "_"):
            return imp.xalias
        if imp.xalias == "_":
            return imp.binding
        if imp.pkg is not None:
            return imp.pkg.xname
        if imp.xsyms is not None and imp.xsyms.module_name:
            return imp.xsyms.module_name
        return imp.binding

    def pkg_symbol_is_type(self, imp: ImportSpec, go_name: str) -> bool:
        if imp.pkg is not None:
            d = imp.pkg.decls.get(go_name)
            return d is not None and d.kind == "type"
        if imp.xsyms is not None:
            pa = naming.pascal(go_name)
            pa_res = naming.RESERVED_TYPE_NAMES.get(pa, pa) if go_name[:1].isupper() else pa
            if pa_res in imp.xsyms.types or pa in imp.xsyms.types:
                return True
            # A type could also be scanned without 'export'? fallback no.
            return False
        return False

    def map_pkg_symbol(self, imp: ImportSpec, go_name: str, ctx: str) -> str:
        if imp.pkg is not None:
            d = imp.pkg.decls.get(go_name)
            if d is not None:
                return d.xname
            # Maybe type in another package model or unexported? fallback
        if imp.xsyms is not None:
            sn = naming.snake(go_name)
            pa = naming.pascal(go_name)
            pa_res = naming.RESERVED_TYPE_NAMES.get(pa, pa) if go_name[:1].isupper() else pa
            sh = naming.shouting(go_name)
            if ctx == "type":
                if pa_res in imp.xsyms.types:
                    return pa_res
                if pa in imp.xsyms.types:
                    return pa
                if sn in imp.xsyms.types:
                    return sn
                return naming.safe_ident(pa_res)
            if ctx == "call":
                if sn in imp.xsyms.funcs:
                    return sn
                if sn + "_val" in imp.xsyms.funcs:
                    return sn + "_val"
                if sn in imp.xsyms.vars:
                    return sn
                if pa in imp.xsyms.types:
                    return pa
                if sn in imp.xsyms.consts:
                    return sn
                return naming.safe_ident(sn)
            # value context
            if sn in imp.xsyms.vars:
                return sn
            if sh in imp.xsyms.consts:
                return sh
            if sn in imp.xsyms.consts:
                return sn
            if sn in imp.xsyms.funcs:
                return sn
            if sn + "_val" in imp.xsyms.funcs:
                return sn + "_val"
            if pa in imp.xsyms.types:
                return pa
            if go_name.isupper() or "_" in go_name:
                return naming.safe_ident(sh)
            return naming.safe_ident(sn)
        sn = naming.snake(go_name)
        if ctx == "type":
            return naming.safe_ident(naming.pascal(go_name))
        if ctx == "call":
            return naming.safe_ident(sn)
        if go_name.isupper() or "_" in go_name:
            return naming.safe_ident(naming.shouting(go_name))
        return naming.safe_ident(sn)

    def dot_import_symbol(self, go_name: str, ctx: str) -> str | None:
        for imp in self.fm.dot_imports:
            if imp.pkg is not None:
                d = imp.pkg.decls.get(go_name)
                if d is not None:
                    return d.xname
            elif imp.xsyms is not None:
                sn = naming.snake(go_name)
                pa = naming.pascal(go_name)
                sh = naming.shouting(go_name)
                if (sn in imp.xsyms.funcs or sn in imp.xsyms.vars or
                        pa in imp.xsyms.types or sh in imp.xsyms.consts or
                        sn in imp.xsyms.consts):
                    return self.map_pkg_symbol(imp, go_name, ctx)
        return None

    # ------------------------------------------------------------------
    # type resolution / inference
    # ------------------------------------------------------------------
    def resolve_type_info(self, tnode, scope: Scope) -> TypeInfo | None:
        return self._resolve_type_info(tnode, scope, set())

    def _resolve_type_info(self, tnode, scope: Scope, seen: set[int]) -> TypeInfo | None:
        if tnode is None:
            return None
        n = unwrap_paren(tnode)
        k = A.kind(n)
        if k == "StarExpr":
            return self._resolve_type_info(n.get("x"), scope, seen)
        if k in ("IndexExpr", "IndexListExpr"):
            return self._resolve_type_info(n.get("x"), scope, seen)
        if k == "Ident":
            name = n.get("name")
            lt = scope.lookup_type(name) if scope is not None else None
            if isinstance(lt, TypeInfo):
                if lt.kind in ("alias", "other") and id(lt) not in seen:
                    seen.add(id(lt))
                    sub = self._resolve_type_info(lt.type_node, scope, seen)
                    if sub is not None and sub.kind == "struct":
                        return sub
                return lt
            if isinstance(lt, str):
                return None
            ti = self.pkg.types.get(name)
            if ti is not None:
                if ti.kind in ("alias", "other") and id(ti) not in seen:
                    seen.add(id(ti))
                    sub = self._resolve_type_info(ti.type_node, scope, seen)
                    if sub is not None and sub.kind == "struct":
                        return sub
                return ti
            for imp in getattr(self.fm, "dot_imports", []):
                if imp.pkg is not None:
                    ti2 = imp.pkg.types.get(name)
                    if ti2 is not None:
                        return ti2
            return None
        if k == "SelectorExpr":
            x = n.get("x")
            sel = n.get("sel")
            if A.kind(x) == "Ident" and A.kind(sel) == "Ident":
                imp = self.fm.import_by_name.get(x.get("name"))
                if imp is not None and imp.pkg is not None:
                    ti = imp.pkg.types.get(sel.get("name"))
                    if ti is not None and ti.kind in ("alias", "other") and id(ti) not in seen:
                        seen.add(id(ti))
                        sub = self._resolve_type_info(ti.type_node, scope, seen)
                        if sub is not None and sub.kind == "struct":
                            return sub
                    return ti
            return None
        return None

    def resolve_struct_info(self, tnode, scope: Scope) -> TypeInfo | None:
        ti = self.resolve_type_info(tnode, scope)
        if ti is not None and ti.kind == "struct":
            return ti
        return None

    def unwrap_ptr(self, tnode) -> dict | None:
        if tnode is None:
            return None
        n = unwrap_paren(tnode)
        if A.kind(n) == "StarExpr":
            return self.unwrap_ptr(n.get("x"))
        return n

    def unwrap_ptr_retain(self, tnode) -> tuple[dict | None, bool]:
        if tnode is None:
            return None, False
        n = unwrap_paren(tnode)
        if A.kind(n) == "StarExpr":
            inner, _ = self.unwrap_ptr_retain(n.get("x"))
            return inner, True
        return n, False

    def decl_type(self, decl: DeclInfo, scope: Scope) -> dict | None:
        if decl.type_node is not None:
            return decl.type_node
        if decl.kind == "var" and decl.spec is not None:
            vals = decl.spec.get("values") or []
            if len(vals) == 1:
                ts = self.infer_expr_types(vals[0], scope)
                if ts and ts[0] is not None:
                    decl.type_node = ts[0]
                    return decl.type_node
            elif vals:
                t = self.infer_type(vals[0], scope)
                if t is not None:
                    decl.type_node = t
                    return t
        if decl.kind == "const" and decl.spec is not None:
            vals = decl.spec.get("values") or []
            if len(vals) == 1:
                t = self.infer_type(vals[0], scope)
                if t is not None:
                    return t
        return None

    def infer_type(self, n, scope: Scope, seen: set[int] | None = None) -> dict | None:
        if n is None:
            return None
        if seen is None:
            seen = set()
        if id(n) in seen:
            return None
        seen.add(id(n))
        k = A.kind(n)
        if k == "ParenExpr":
            return self.infer_type(n.get("x"), scope, seen)
        if k == "Ident":
            name = n.get("name")
            b = scope.lookup(name) if scope is not None else None
            if b is not None:
                return b.type_node
            if name in ("true", "false"):
                return BOOL_TYPE
            if name == "nil":
                return None
            if name in ("iota",):
                return INT_TYPE
            imp = self.fm.import_by_name.get(name)
            if imp is not None:
                return None
            d = self.pkg.decls.get(name)
            if d is not None:
                return self.decl_type(d, scope)
            # dot import symbol
            if self.fm.dot_imports:
                sym = self.dot_import_symbol(name, "value")
                if sym is not None:
                    for imp2 in self.fm.dot_imports:
                        if imp2.pkg is not None:
                            d2 = imp2.pkg.decls.get(name)
                            if d2:
                                return self.decl_type(d2, scope)
            return None
        if k == "BasicLit":
            lk = A.node_kind_of_lit(n)
            if lk in ("INT",):
                return INT_TYPE
            if lk == "FLOAT":
                return mk_ident("float64")
            if lk == "IMAG":
                return mk_ident("complex128")
            if lk == "CHAR":
                return RUNE_TYPE
            if lk == "STRING":
                return STRING_TYPE
            return None
        if k == "CompositeLit":
            t = n.get("type")
            if t is not None:
                # may be a composite literal type Ast node (type expr)
                return t
            return None
        if k == "UnaryExpr":
            op = A.tokstr(n, "op")
            if op == "&":
                inner = self.infer_type(n.get("x"), scope, seen)
                return mk_ptr(inner) if inner is not None else None
            if op == "*":
                inner = self.infer_type(n.get("x"), scope, seen)
                if inner is None:
                    return None
                base, isptr = self.unwrap_ptr_retain(inner)
                return base if isptr else None
            if op == "<-":
                inner = self.infer_type(n.get("x"), scope, seen)
                if inner is not None and A.kind(inner) == "ChanType":
                    return inner.get("value")
                return None
            if op in ("+", "-", "^"):
                return self.infer_type(n.get("x"), scope, seen)
            if op == "!":
                return BOOL_TYPE
            return None
        if k == "StarExpr":
            inner = self.infer_type(n.get("x"), scope, seen)
            if inner is None:
                return None
            base, isptr = self.unwrap_ptr_retain(inner)
            return base if isptr else None
        if k == "SelectorExpr":
            x = n.get("x")
            sel = n.get("sel")
            if A.kind(x) == "Ident" and A.kind(sel) == "Ident":
                b = scope.lookup(x.get("name"))
                if b is None:
                    imp = self.fm.import_by_name.get(x.get("name"))
                    if imp is not None:
                        if imp.pkg is not None:
                            d = imp.pkg.decls.get(sel.get("name"))
                            if d is not None:
                                if d.kind == "var" or d.kind == "const":
                                    return self.decl_type(d, scope)
                                if d.kind == "func":
                                    res = self.func_decl_results(d.node)
                                    return res[0] if res else None
                                if d.kind == "type":
                                    return None
                        return None
            recv_t = self.infer_type(x, scope, seen)
            if recv_t is None:
                return None
            ti = self.resolve_type_info(self.unwrap_ptr(recv_t), scope)
            if ti is None:
                return None
            fn = sel.get("name") if A.kind(sel) == "Ident" else None
            if fn:
                fi = ti.field_by_go.get(fn)
                if fi is not None:
                    return fi.type_node
                mi = ti.methods.get(fn)
                if mi is not None:
                    return mi.type_node
            return None
        if k in ("IndexExpr", "IndexListExpr"):
            x = n.get("x")
            # generic instantiation of a named local type?
            if k == "IndexExpr" and A.kind(x) == "Ident" and x.get("name") in self.pkg.types:
                return x
            base_t = self.infer_type(x, scope, seen)
            if base_t is None:
                if A.kind(x) == "Ident" and x.get("name") == "string":
                    return BYTE_TYPE
                return None
            b = unwrap_paren(base_t)
            bk = A.kind(b)
            if bk == "ArrayType":
                return b.get("elt")
            if bk == "MapType":
                if k == "IndexExpr":
                    return b.get("value")
            if bk == "Ident" and b.get("name") in ("string",):
                return BYTE_TYPE
            return None
        if k == "SliceExpr":
            base_t = self.infer_type(n.get("x"), scope, seen)
            if base_t is None:
                return None
            b = unwrap_paren(base_t)
            if A.kind(b) == "ArrayType":
                len_node = b.get("len")
                if len_node is None:
                    return b
                return mk_slice(b.get("elt"))
            return b
        if k == "TypeAssertExpr":
            return n.get("type")
        if k == "BinaryExpr":
            op = A.tokstr(n, "op")
            if op in ("==", "!=", "<", "<=", ">", ">=", "&&", "||"):
                return BOOL_TYPE
            if op == "<<" or op == ">>":
                lt = self.infer_type(n.get("x"), scope, seen)
                if lt is not None:
                    return lt
                return self.infer_type(n.get("y"), scope, seen)
            lt = self.infer_type(n.get("x"), scope, seen)
            if lt is not None:
                return lt
            return self.infer_type(n.get("y"), scope, seen)
        if k == "CallExpr":
            ts = self.call_result_types(n, scope, seen)
            return ts[0] if ts else None
        if k == "FuncLit":
            ft = n.get("type")
            return ft
        return None

    def func_type_results(self, ft) -> list[dict | None]:
        if not ft:
            return []
        return expand_field_types(ft.get("results"))

    def func_decl_results(self, decl) -> list[dict | None]:
        if not decl:
            return []
        return self.func_type_results(decl.get("type"))

    def call_result_types(self, n, scope: Scope, seen: set[int] | None = None) -> list[dict | None]:
        if seen is None:
            seen = set()
        fun = n.get("fun")
        fk = A.kind(fun)
        # conversions
        if self.is_type_expr(fun, scope):
            tn = self.expr_to_type_node(fun, scope)
            return [tn]
        if fk == "Ident":
            name = fun.get("name")
            b = scope.lookup(name)
            if b is None:
                if name == "len" or name == "cap":
                    return [INT_TYPE]
                if name == "make":
                    args = n.get("args") or []
                    if args:
                        return [self.expr_to_type_node(args[0], scope)]
                    return []
                if name == "new":
                    args = n.get("args") or []
                    if args:
                        inner = self.expr_to_type_node(args[0], scope)
                        return [mk_ptr(inner)] if inner is not None else []
                    return []
                if name == "append":
                    args = n.get("args") or []
                    if args:
                        return [self.infer_type(args[0], scope, seen)]
                    return []
                if name in ("min", "max"):
                    args = n.get("args") or []
                    if args:
                        return [self.infer_type(args[0], scope, seen)]
                    return []
                if name in ("copy", "len", "cap"):
                    return [INT_TYPE]
                if name in ("complex", "real", "imag", "close", "delete", "clear", "panic", "print", "println", "recover"):
                    return []
                d = self.pkg.decls.get(name)
                if d is not None:
                    if d.kind == "func":
                        return self.func_decl_results(d.node)
                    if d.kind == "var" and d.type_node:
                        return self.func_type_results(d.type_node)
                    if d.kind == "const" or d.kind == "var":
                        return []
                sym = self.dot_import_symbol(name, "call") if self.fm.dot_imports else None
                if sym is not None:
                    for imp in self.fm.dot_imports:
                        if imp.pkg is not None:
                            d2 = imp.pkg.decls.get(name)
                            if d2 and d2.kind == "func":
                                return self.func_decl_results(d2.node)
            elif b.type_node:
                return self.func_type_results(b.type_node)
            return []
        if fk == "SelectorExpr":
            x = fun.get("x")
            sel = fun.get("sel")
            if A.kind(x) == "Ident" and A.kind(sel) == "Ident":
                b = scope.lookup(x.get("name"))
                if b is None:
                    imp = self.fm.import_by_name.get(x.get("name"))
                    if imp is not None:
                        if imp.pkg is not None:
                            d = imp.pkg.decls.get(sel.get("name"))
                            if d is not None and d.kind == "func":
                                return self.func_decl_results(d.node)
                        return []
            recv_t = self.infer_type(x, scope, seen)
            if recv_t is not None:
                ti = self.resolve_type_info(self.unwrap_ptr(recv_t), scope)
                if ti is not None and A.kind(sel) == "Ident":
                    mi = ti.methods.get(sel.get("name"))
                    if mi is not None:
                        if mi.func_decl is not None:
                            return self.func_decl_results(mi.func_decl)
                        if mi.type_node is not None:
                            return [mi.type_node]
                        return []
            # stdlib method name heuristics useful for range inference
            if A.kind(sel) == "Ident":
                mn = naming.snake(sel.get("name"))
                if mn in ("bytes", "data"):
                    return [mk_slice(BYTE_TYPE)]
                if mn == "string":
                    return [STRING_TYPE]
                if mn in ("len", "cap"):
                    return [INT_TYPE]
            return []
        if fk == "FuncLit":
            return self.func_type_results(fun.get("type"))
        if fk == "ParenExpr":
            return self.call_result_types_for_fun(n, fun.get("x"), scope, seen)
        return []

    def call_result_types_for_fun(self, call_node, fun, scope, seen):
        fake = dict(call_node)
        fake["fun"] = fun
        return self.call_result_types(fake, scope, seen)

    def infer_expr_types(self, n, scope: Scope) -> list[dict | None]:
        k = A.kind(n)
        if k == "CallExpr":
            return self.call_result_types(n, scope)
        if k == "TypeAssertExpr":
            return [n.get("type"), BOOL_TYPE]
        if k == "UnaryExpr" and A.tokstr(n, "op") == "<-":
            t = self.infer_type(n.get("x"), scope)
            elem = t.get("value") if t is not None and A.kind(t) == "ChanType" else None
            return [elem, BOOL_TYPE]
        if k == "IndexExpr":
            # map lookup may be two-valued, but single type is value
            return [self.infer_type(n, scope)]
        return [self.infer_type(n, scope)]

    def expr_to_type_node(self, n, scope: Scope) -> dict | None:
        """Interpret an expression AST node as a type node (for conversions/make/new)."""
        if n is None:
            return None
        k = A.kind(n)
        if k == "ParenExpr":
            return self.expr_to_type_node(n.get("x"), scope)
        if k == "Ident":
            return n
        if k == "SelectorExpr":
            return n
        if k in ("ArrayType", "MapType", "ChanType", "StructType", "InterfaceType", "FuncType", "StarExpr", "IndexExpr", "IndexListExpr", "Ellipsis"):
            return n
        return None

    def is_type_expr(self, n, scope: Scope) -> bool:
        if n is None:
            return False
        n = unwrap_paren(n)
        k = A.kind(n)
        if k in ("ArrayType", "MapType", "ChanType", "StructType", "InterfaceType", "FuncType"):
            return True
        if k == "StarExpr":
            return True  # (*T)(x) conversion
        if k == "Ident":
            name = n.get("name")
            if scope is not None and scope.lookup_type(name) is not None:
                return True
            if name in naming.BUILTIN_TYPE_NAMES:
                return True
            if name in self.pkg.types:
                return True
            if scope is not None and scope.lookup(name) is not None:
                return False
            d = self.pkg.decls.get(name)
            if d is not None:
                return d.kind == "type"
            return False
        if k == "SelectorExpr":
            x = n.get("x")
            sel = n.get("sel")
            if A.kind(x) == "Ident" and A.kind(sel) == "Ident":
                if scope is not None and scope.lookup(x.get("name")) is not None:
                    return False
                imp = self.fm.import_by_name.get(x.get("name"))
                if imp is not None:
                    return self.pkg_symbol_is_type(imp, sel.get("name"))
            return False
        if k in ("IndexExpr", "IndexListExpr"):
            return self.is_type_expr(n.get("x"), scope)
        return False

    # ------------------------------------------------------------------
    # type printer
    # ------------------------------------------------------------------
    def emit_type(self, n, scope: Scope, constraint: bool = False) -> str:
        if n is None:
            return "any"
        k = A.kind(n)
        if k == "ParenExpr":
            return "(" + self.emit_type(n.get("x"), scope, constraint) + ")"
        if k == "Ident":
            name = n.get("name")
            if name == "any":
                return "any"
            if name == "comparable":
                return "Comparable"
            if scope is not None:
                lt = scope.lookup_type(name)
                if isinstance(lt, str):
                    return lt
                if isinstance(lt, TypeInfo):
                    return lt.xname
            if name in self.pkg.types:
                return self.pkg.types[name].xname
            for imp in getattr(self.fm, "dot_imports", []):
                if imp.pkg is not None:
                    ti2 = imp.pkg.types.get(name)
                    if ti2 is not None:
                        return ti2.xname
            if name in naming.BUILTIN_TYPE_MAP:
                return naming.BUILTIN_TYPE_MAP[name]
            # predeclared aliases like `any` covered, maybe `error` in map
            return naming.type_xname(name)
        if k == "SelectorExpr":
            x = n.get("x")
            sel = n.get("sel")
            if A.kind(x) == "Ident" and A.kind(sel) == "Ident":
                imp = self.fm.import_by_name.get(x.get("name"))
                if imp is not None:
                    alias = self.import_alias(imp)
                    name = self.map_pkg_symbol(imp, sel.get("name"), "type")
                    return f"{alias}::{name}"
                # maybe selector in type is not pkg (rare)
                return self.emit_expr(n, scope, 0) if False else (
                    naming.safe_ident(x.get("name")) + "." + naming.pascal(sel.get("name")))
            return self.emit_expr(n, scope, 0)
        if k == "StarExpr":
            inner = self.emit_type(n.get("x"), scope, constraint)
            if A.kind(n.get("x")) in ("FuncType", "ChanType"):
                inner = "(" + inner + ")"
            return "&" + inner
        if k == "ArrayType":
            elt = self.emit_type(n.get("elt"), scope, constraint)
            len_node = n.get("len")
            if len_node is None:
                return "[" + elt + "]"
            if A.kind(len_node) == "Ellipsis":
                return "[...]" + elt
            le = self.emit_expr(len_node, scope, 0)
            return f"[{elt}; {le}]"
        if k == "MapType":
            key = self.emit_type(n.get("key"), scope, constraint)
            val = self.emit_type(n.get("value"), scope, constraint)
            return "{" + key + ": " + val + "}"
        if k == "ChanType":
            return "Channel<" + self.emit_type(n.get("value"), scope, constraint) + ">"
        if k == "Ellipsis":
            return "[" + self.emit_type(n.get("elt"), scope, constraint) + "]..."
        if k == "FuncType":
            return self.emit_func_type(n, scope)
        if k == "StructType":
            return self.emit_inline_struct_type(n, scope)
        if k == "InterfaceType":
            return self.emit_inline_interface_type(n, scope)
        if k in ("IndexExpr", "IndexListExpr"):
            base = self.emit_type(n.get("x"), scope, constraint)
            if k == "IndexExpr":
                args = [self.emit_type(n.get("index"), scope, constraint)]
            else:
                args = [self.emit_type(a, scope, constraint) for a in (n.get("indices") or [])]
            return base + "<" + ", ".join(args) + ">"
        if k == "BinaryExpr":
            # constraint union
            op = A.tokstr(n, "op")
            if op == "|":
                return (self.emit_type(n.get("x"), scope, True) + " | " +
                        self.emit_type(n.get("y"), scope, True))
            if op == "&":
                return (self.emit_type(n.get("x"), scope, True) + " & " +
                        self.emit_type(n.get("y"), scope, True))
            return self.emit_expr(n, scope, 0)
        if k == "UnaryExpr":
            op = A.tokstr(n, "op")
            if op == "~":
                return self.emit_type(n.get("x"), scope, constraint)
            return self.emit_expr(n, scope, 0)
        if k == "BasicLit":
            return string_literal_to_x(n.get("value", '""'))
        return naming.safe_ident(str(n.get("name", "any")))

    def emit_func_type(self, ft, scope: Scope) -> str:
        params = self.emit_type_params_inline(ft.get("params"), scope)
        results = expand_field_types(ft.get("results"))
        if not results:
            res = "unit"
        elif len(results) == 1:
            res = self.emit_type(results[0], scope)
        else:
            res = "(" + ", ".join(self.emit_type(t, scope) for t in results) + ")"
        return f"({params}) -> {res}"

    def emit_type_params_inline(self, params_fieldlist, scope: Scope) -> str:
        parts = []
        if not params_fieldlist:
            return ""
        for f in params_fieldlist.get("list") or []:
            names = f.get("names") or []
            typ = f.get("type")
            if A.kind(typ) == "Ellipsis":
                ts = "[" + self.emit_type(typ.get("elt"), scope) + "]..."
            else:
                ts = self.emit_type(typ, scope)
            if names:
                for nm in names:
                    pn = naming.safe_ident(naming.snake(nm.get("name")))
                    parts.append(f"{pn}: {ts}")
            else:
                parts.append(ts)
        return ", ".join(parts)

    def emit_inline_struct_type(self, st, scope: Scope) -> str:
        fields = (st.get("fields") or {}).get("list") or []
        if not fields:
            return "struct {}"
        parts = []
        for f in fields:
            names = f.get("names") or []
            typ = f.get("type")
            tag_node = f.get("tag")
            tag = (" " + tag_node.get("value")) if tag_node and tag_node.get("value") else ""
            if not names:
                base = base_type_name(typ) or "Embedded"
                exported = base[:1].isupper()
                prefix = "export " if exported else "private "
                parts.append(prefix + self.emit_type(typ, scope) + tag)
            else:
                for nm in names:
                    go = nm.get("name")
                    exp = "export " if go[:1].isupper() else ""
                    xn = naming.safe_ident(naming.snake(go))
                    parts.append(f"{exp}{xn}: {self.emit_type(typ, scope)}{tag}")
        return "struct { " + ", ".join(parts) + " }"

    def emit_inline_interface_type(self, it, scope: Scope) -> str:
        methods_field = it.get("methods") or {}
        lst = methods_field.get("list") or []
        if not lst:
            return "any"
        parts = []
        for f in lst:
            names = f.get("names") or []
            typ = f.get("type")
            if not names:
                # embedded interface / type set
                if A.kind(typ) in ("BinaryExpr", "UnaryExpr"):
                    parts.append(self.emit_type(typ, scope, True))
                else:
                    parts.append(self.emit_type(typ, scope))
                continue
            for nm in names:
                go = nm.get("name")
                pre = "" if go[:1].isupper() else "private "
                ft = typ if A.kind(typ) == "FuncType" else {"params": None, "results": None}
                sig = self.emit_interface_method_sig(ft, scope)
                parts.append(pre + "function " + naming.snake_kind("method", go) + sig)
        if len(parts) == 1 and parts[0].startswith("private ") is False and not parts[0].startswith("function "):
            return parts[0]
        return "interface { " + "; ".join(parts) + " }"

    def emit_interface_method_sig(self, ft, scope: Scope) -> str:
        params = self.emit_type_params_inline(ft.get("params"), scope)
        results = expand_field_types(ft.get("results"))
        if not results:
            return f"({params})"
        if len(results) == 1:
            return f"({params}) -> {self.emit_type(results[0], scope)}"
        return f"({params}) -> (" + ", ".join(self.emit_type(t, scope) for t in results) + ")"

    def emit_constraint_clause(self, tparams: list[dict], scope: Scope) -> str:
        if not tparams:
            return ""
        # register type param names first
        parts = []
        tp_scope = Scope(scope)
        for tp in tparams:
            xname = naming.safe_ident(naming.pascal(tp["go_name"]))
            tp_scope.types[tp["go_name"]] = xname
        for tp in tparams:
            xname = tp_scope.types[tp["go_name"]]
            c = tp.get("node")
            if c is None:
                parts.append(xname)
                continue
            ck = A.kind(c)
            if ck == "Ident" and c.get("name") == "any":
                parts.append(xname)
                continue
            if ck == "InterfaceType":
                methods = (c.get("methods") or {}).get("list") or []
                if not methods:
                    parts.append(xname)
                    continue
                if all(not (f.get("names") or []) for f in methods):
                    # union constraint
                    terms = []
                    for f in methods:
                        terms.append(self.emit_constraint_type(f.get("type"), tp_scope))
                    parts.append(f"{xname}: {' | '.join(terms)}")
                    continue
                parts.append(f"{xname}: {self.emit_inline_interface_type(c, tp_scope)}")
                continue
            parts.append(f"{xname}: {self.emit_constraint_type(c, tp_scope)}")
        return "<" + ", ".join(parts) + ">"

    def emit_constraint_type(self, n, scope: Scope) -> str:
        if n is None:
            return "any"
        k = A.kind(n)
        if k == "UnaryExpr" and A.tokstr(n, "op") == "~":
            return self.emit_constraint_type(n.get("x"), scope)
        if k == "BinaryExpr" and A.tokstr(n, "op") == "|":
            return (self.emit_constraint_type(n.get("x"), scope) + " | " +
                    self.emit_constraint_type(n.get("y"), scope))
        return self.emit_type(n, scope, True)

    def zero_value(self, tnode, scope: Scope) -> str:
        if tnode is None:
            return "nil"
        n = unwrap_paren(tnode)
        k = A.kind(n)
        if k == "StarExpr":
            return "nil"
        if k == "ArrayType":
            if n.get("len") is None:
                return "nil"
            elt = self.emit_type(n.get("elt"), scope)
            ln = self.emit_expr(n.get("len"), scope, 0)
            return f"([{elt}; {ln}])::zero()"
        if k in ("MapType", "ChanType", "FuncType"):
            return "nil"
        if k == "InterfaceType":
            methods = (n.get("methods") or {}).get("list") or []
            return "nil" if not methods else "nil"
        if k == "StructType":
            return self.emit_inline_struct_type(n, scope) + " {}"
        if k in ("IndexExpr", "IndexListExpr"):
            base = self.emit_type(n.get("x"), scope)
            return base + "<" + ", ".join(
                self.emit_type(a, scope) for a in (
                    [n.get("index")] if k == "IndexExpr" else (n.get("indices") or [])
                )
            ) + "> {}"
        if k == "Ident":
            name = n.get("name")
            if name == "boolean" or name == "bool":
                return "false"
            if name in ("string", "String"):
                return '""'
            if name in ("integer", "int", "int8", "int16", "int32", "int64",
                        "uint", "uint8", "uint16", "uint32", "uint64", "uintptr",
                        "byte", "character", "rune"):
                return "0"
            if name in ("float", "float32", "float64", "complex32", "complex64"):
                return "0.0"
            if name in ("Error", "error", "any"):
                return "nil"
            # local named type
            ti = self.resolve_type_info(n, scope)
            if ti is not None:
                tk = ti.kind
                if tk == "struct":
                    tp = self.emit_type_index_params(ti.type_params)
                    return ti.xname + tp + " {}"
                if tk == "interface":
                    return "nil"
                # underlying type
                sub = self.zero_value(ti.type_node, scope)
                if sub != "nil" or A.kind(ti.type_node) in ("Ident",):
                    if A.kind(ti.type_node) == "Ident" and ti.type_node.get("name") in ("error","any"):
                        return "nil"
                if tk == "alias":
                    return self.zero_value(ti.type_node, scope)
                # defined type underlying basic: 0 etc still valid
                return sub
            if name in self.pkg.types:
                return self.zero_value(self.pkg.types[name].type_node, scope)
            return "nil"
        if k == "SelectorExpr":
            ti = self.resolve_type_info(n, scope)
            if ti is not None and ti.kind == "struct":
                return ti.xname + " {}"
            x = n.get("x")
            sel = n.get("sel")
            if A.kind(x) == "Ident" and A.kind(sel) == "Ident":
                imp = self.fm.import_by_name.get(x.get("name"))
                if imp is not None:
                    sname = naming.pascal(sel.get("name"))
                    if imp.pkg is not None:
                        lti = imp.pkg.types.get(sel.get("name"))
                        if lti is not None and lti.kind == "struct":
                            return self.import_alias(imp) + "::" + lti.xname + " {}"
                    if imp.xsyms is not None and sname in imp.xsyms.structs:
                        return self.import_alias(imp) + "::" + sname + " {}"
            return "nil"
        return "nil"

    @staticmethod
    def emit_type_index_params(tparams: list[dict]) -> str:
        if not tparams:
            return ""
        return "<" + ", ".join(naming.pascal(tp["go_name"]) for tp in tparams) + ">"

    # ------------------------------------------------------------------
    # expressions
    # ------------------------------------------------------------------
    # precedence for binary operators
    PREC = {
        "||": 1, "or": 1,
        "&&": 2, "and": 2,
        "==": 3, "!=": 3, "<": 3, "<=": 3, ">": 3, ">=": 3,
        "+": 4, "-": 4, "|": 4, "^": 4,
        "*": 5, "/": 5, "%": 5, "<<": 5, ">>": 5, "&": 5, "&^": 5,
    }

    def emit_expr(self, n, scope: Scope, ind: int, parent_prec: int = 0,
                  expected_type: dict | None = None, hint: str = "value") -> str:
        if n is None:
            return ""
        k = A.kind(n)
        if k == "Ident":
            return self.emit_ident(n, scope, hint)
        if k == "BasicLit":
            if A.node_kind_of_lit(n) == "STRING":
                return string_literal_to_x(n.get("value", '""'))
            return n.get("value", "")
        if k == "ParenExpr":
            inner = self.emit_expr(n.get("x"), scope, ind, 0, expected_type)
            return "(" + inner + ")"
        if k == "SelectorExpr":
            return self.emit_selector(n, scope, ind, hint)
        if k == "CompositeLit":
            return self.emit_composite_lit(n, scope, ind, expected_type)
        if k == "CallExpr":
            return self.emit_call(n, scope, ind)
        if k == "IndexExpr":
            return self.emit_index_expr(n, scope, ind)
        if k == "IndexListExpr":
            # generic function instantiation f<T>
            base = self.emit_expr(n.get("x"), scope, ind, 0, hint="type")
            args = ", ".join(self.emit_type(a, scope) for a in (n.get("indices") or []))
            return base + "<" + args + ">"
        if k == "SliceExpr":
            return self.emit_slice_expr(n, scope, ind)
        if k == "TypeAssertExpr":
            inner = self.emit_expr(n.get("x"), scope, ind)
            if A.kind(n.get("x")) in ("BinaryExpr", "UnaryExpr"):
                inner = "(" + inner + ")"
            tstr = self.emit_type(n.get("type"), scope)
            return f"assert_as<{tstr}>({inner})"
        if k == "StarExpr":
            inner = self.emit_expr(n.get("x"), scope, ind, 6)
            if A.kind(n.get("x")) in ("BinaryExpr", "UnaryExpr"):
                inner = "(" + inner + ")"
            return "*" + inner
        if k == "UnaryExpr":
            return self.emit_unary(n, scope, ind)
        if k == "BinaryExpr":
            return self.emit_binary(n, scope, ind, parent_prec)
        if k == "FuncLit":
            return self.emit_func_lit(n, scope, ind)
        if k == "KeyValueExpr":
            return (self.emit_expr(n.get("key"), scope, ind) + ": " +
                    self.emit_expr(n.get("value"), scope, ind))
        if k == "StarExpr":
            return "*" + self.emit_expr(n.get("x"), scope, ind, 6)
        if k == "Ellipsis":
            return "..."
        if k == "ArrayType":
            return self.emit_type(n, scope)
        if k == "StructType":
            return self.emit_inline_struct_type(n, scope)
        if k == "MapType":
            return self.emit_type(n, scope)
        if k == "ChanType":
            return self.emit_type(n, scope)
        if k == "FuncType":
            return self.emit_type(n, scope)
        if k == "InterfaceType":
            return self.emit_type(n, scope)
        if k == "BasicLit":
            return string_literal_to_x(n.get("value", '""'))
        raise Unsupported(f"unsupported expression node {k}")

    def emit_ident(self, n, scope: Scope, hint: str = "value") -> str:
        name = n.get("name")
        if name in ("true", "false", "nil"):
            return name
        if name == "_":
            return "_"
        b = scope.lookup(name) if scope is not None else None
        if b is not None:
            return b.xname
        imp = self.fm.import_by_name.get(name)
        if imp is not None and hint != "type":
            return self.import_alias(imp)
        if name in self.pkg.decls:
            return self.pkg.decls[name].xname
        if hint == "type":
            if name in naming.BUILTIN_TYPE_MAP:
                return naming.BUILTIN_TYPE_MAP[name]
            return naming.safe_ident(naming.pascal(name))
        if name in ("iota",):
            return "iota"
        # dot imports
        if self.fm.dot_imports:
            sym = self.dot_import_symbol(name, "value")
            if sym is not None:
                return sym
        if name in naming.BUILTIN_TYPE_MAP:
            return naming.BUILTIN_TYPE_MAP[name]
        if name in naming.BUILTIN_FUNCS:
            return name
        return naming.safe_ident(naming.snake(name))

    def emit_receiver(self, n, scope: Scope, ind: int) -> str:
        s = self.emit_expr(n, scope, ind, 6)
        k = A.kind(n)
        if k in ("UnaryExpr", "StarExpr", "BinaryExpr"):
            return "(" + s + ")"
        if s.startswith("&") or s.startswith("*"):
            return "(" + s + ")"
        return s

    def emit_selector(self, n, scope: Scope, ind: int, hint: str = "value") -> str:
        x = n.get("x")
        sel = n.get("sel")
        sel_name = sel.get("name") if A.kind(sel) == "Ident" else str(sel)
        if A.kind(x) == "Ident":
            xname_go = x.get("name")
            b = scope.lookup(xname_go) if scope is not None else None
            if b is None:
                imp = self.fm.import_by_name.get(xname_go)
                if imp is not None:
                    alias = self.import_alias(imp)
                    mapped = self.map_pkg_symbol(imp, sel_name, hint)
                    return f"{alias}::{mapped}"
        xs = self.emit_receiver(x, scope, ind)
        recv_t = self.infer_type(x, scope)
        ti = None
        if recv_t is not None:
            ti = self.resolve_type_info(self.unwrap_ptr(recv_t), scope)
        if ti is not None:
            fi = ti.field_by_go.get(sel_name)
            if fi is not None:
                return xs + "." + fi.xname
            mi = ti.methods.get(sel_name)
            if mi is not None:
                return xs + "." + mi.xname
            # search embedded structs
            found = self._lookup_embedded_member(ti, sel_name, scope, set())
            if found:
                return xs + "." + found
        name = naming.snake_kind("field" if hint != "call" else "method", sel_name)
        if hint != "call" and naming.snake(sel_name) in self.pkg.collision_fields:
            name = naming.snake(sel_name) + "_field"
        return xs + "." + name

    def _lookup_embedded_member(self, ti: TypeInfo, sel_name: str, scope: Scope, seen: set[str]) -> str | None:
        if ti.go_name in seen:
            return None
        seen.add(ti.go_name)
        for fi in ti.fields:
            if not fi.embedded:
                continue
            sub = self.resolve_type_info(fi.type_node, scope)
            if sub is None or sub.kind != "struct":
                continue
            sf = sub.field_by_go.get(sel_name)
            if sf is not None:
                return sf.xname
            sm = sub.methods.get(sel_name)
            if sm is not None:
                return sm.xname
            r = self._lookup_embedded_member(sub, sel_name, scope, seen)
            if r:
                return r
        return None

    def emit_unary(self, n, scope: Scope, ind: int) -> str:
        op = A.tokstr(n, "op")
        x = n.get("x")
        if op == "!":
            inner = self.emit_expr(x, scope, ind, 6)
            if A.kind(x) in ("BinaryExpr",):
                inner = "(" + inner + ")"
            return "not " + inner
        if op == "^":
            return "~" + self.emit_expr(x, scope, ind, 6)
        if op == "&":
            if A.kind(x) == "CompositeLit":
                return "&" + self.emit_composite_lit(x, scope, ind)
            inner = self.emit_expr(x, scope, ind, 6)
            return "&" + inner
        if op == "<-":
            chan_s = self.emit_expr(x, scope, ind, 6)
            if self._needs_paren_chan(x):
                chan_s = "(" + chan_s + ")"
            return chan_s + ".receive()"
        if op in ("+", "-"):
            inner = self.emit_expr(x, scope, ind, 6)
            if A.kind(x) in ("BinaryExpr", "UnaryExpr"):
                inner = "(" + inner + ")"
            return op + inner
        if op == "*":
            return "*" + self.emit_expr(x, scope, ind, 6)
        return op + self.emit_expr(x, scope, ind, 6)

    @staticmethod
    def _needs_paren_chan(x) -> bool:
        k = A.kind(x)
        return k in ("BinaryExpr", "UnaryExpr")

    def emit_binary(self, n, scope: Scope, ind: int, parent_prec: int = 0) -> str:
        op = A.tokstr(n, "op")
        x = n.get("x")
        y = n.get("y")
        if op == "&&":
            opx = "and"
        elif op == "||":
            opx = "or"
        else:
            opx = op
        left = self.emit_expr(x, scope, ind, 0)
        if A.kind(x) == "BinaryExpr":
            left = "(" + left + ")"
        if op == "&^":
            rv = self._bitclear_operand(y, x, scope, ind)
            return f"{left} & ~{rv}"
        right = self.emit_expr(y, scope, ind, 0)
        if A.kind(y) == "BinaryExpr":
            right = "(" + right + ")"
        return f"{left} {opx} {right}"

    def _bitclear_operand(self, y, left_node, scope: Scope, ind: int) -> str:
        rv = self.emit_expr(y, scope, ind, 6)
        if A.kind(y) == "BasicLit" and A.node_kind_of_lit(y) in ("INT", "CHAR"):
            lt = self.infer_type(left_node, scope)
            if lt is not None:
                base = unwrap_paren(lt)
                castable = False
                if A.kind(base) == "Ident":
                    nm = base.get("name")
                    castable = nm in naming.BUILTIN_TYPE_MAP and nm not in ("bool", "string", "error", "any", "uintptr")
                    ti = self.resolve_type_info(base, scope)
                    if ti is not None and ti.kind in ("alias", "other"):
                        castable = True
                if castable:
                    ts = self.emit_type(base, scope)
                    return f"({rv} as {ts})"
        if A.kind(y) == "BinaryExpr":
            rv = "(" + rv + ")"
        return rv

    def emit_index_expr(self, n, scope: Scope, ind: int) -> str:
        x = n.get("x")
        idx = n.get("index")
        # Generic instantiation: x is generic func/type and index is a type
        if self._is_generic_index(x, idx, scope):
            base = self.emit_expr(x, scope, ind, 0, hint="type")
            return base + "<" + self.emit_type(idx, scope) + ">"
        base = self.emit_receiver(x, scope, ind)
        return base + "[" + self.emit_expr(idx, scope, ind) + "]"

    def _is_generic_index(self, x, idx, scope: Scope) -> bool:
        if A.kind(x) == "Ident":
            name = x.get("name")
            if scope is not None and scope.lookup(name) is not None:
                return False
            d = self.pkg.decls.get(name)
            if d is not None and d.kind in ("func", "type"):
                node = d.node if d.kind == "func" else None
                spec = d.spec if d.kind == "type" else None
                # generic if type_params present
                if d.kind == "func" and node and node.get("type", {}).get("type_params"):
                    return True
                if d.kind == "type" and spec and spec.get("type_params"):
                    return True
            if name in self.pkg.types and self.pkg.types[name].type_params:
                return True
        if A.kind(x) == "SelectorExpr":
            xsel = x.get("x")
            sel = x.get("sel")
            if A.kind(xsel) == "Ident" and A.kind(sel) == "Ident":
                imp = self.fm.import_by_name.get(xsel.get("name"))
                if imp is not None and imp.pkg is not None:
                    d = imp.pkg.decls.get(sel.get("name"))
                    if d is not None and d.kind == "func":
                        ft = (d.node or {}).get("type") or {}
                        if ft.get("type_params"):
                            return True
                    if d is not None and d.kind == "type":
                        sp = d.spec or {}
                        if sp.get("type_params"):
                            return True
        return False

    def emit_slice_expr(self, n, scope: Scope, ind: int) -> str:
        x = n.get("x")
        low = n.get("low")
        high = n.get("high")
        mx = n.get("max")
        base = self.emit_receiver(x, scope, ind)
        if n.get("slice3") and mx is not None:
            # X has no 3-index slice; emulate s[low:high:max] as
            # s[low..<max][..<high-low] (length is preserved, cap is max-low).
            mx_s = self.emit_expr(mx, scope, ind)
            if low is None:
                part = f"{base}[..<{mx_s}]"
            else:
                lo = self.emit_expr(low, scope, ind)
                part = f"{base}[{lo}..<{mx_s}]"
            if high is None:
                return part
            hi = self.emit_expr(high, scope, ind)
            if low is None:
                return f"{part}[..<{hi}]"
            lo = self.emit_expr(low, scope, ind)
            if A.kind(high) in ("BasicLit", "Ident") and A.kind(low) in ("BasicLit", "Ident"):
                length = f"{hi} - {lo}"
            else:
                length = f"({hi} - {lo})"
            return f"{part}[..<{length}]"
        if low is None and high is None:
            return base + "[..]"
        if low is None:
            return base + "[..<" + self.emit_expr(high, scope, ind) + "]"
        if high is None:
            if mx is not None:
                return base + "[" + self.emit_expr(low, scope, ind) + ".." + self.emit_expr(mx, scope, ind) + "]"
            return base + "[" + self.emit_expr(low, scope, ind) + "..]"
        lo = self.emit_expr(low, scope, ind)
        hi = self.emit_expr(high, scope, ind)
        return f"{base}[{lo}..<{hi}]"

    def emit_composite_lit(self, n, scope: Scope, ind: int, expected_type: dict | None = None) -> str:
        t = n.get("type")
        if t is None:
            t = expected_type
        if t is None:
            raise Unsupported("composite literal without type")
        elts = n.get("elts") or []
        tk = A.kind(t)
        if tk == "ArrayType":
            elt_type = t.get("elt")
            len_node = t.get("len")
            if len_node is None:
                # slice literal
                tstr = "[" + self.emit_type(elt_type, scope) + "]"
                if not elts:
                    return f"({tstr})::with_length(0)"
                parts = []
                for e in elts:
                    if A.kind(e) == "KeyValueExpr":
                        # indexed slice literal key: value? X may support [i]: v? rare
                        parts.append(self.emit_expr(e, scope, ind))
                    else:
                        parts.append(self.emit_expr(e, scope, ind, 0, expected_type=elt_type))
                return f"({tstr}) {{ {', '.join(parts)} }}"
            # array literal
            if A.kind(len_node) == "Ellipsis":
                length = str(self._array_literal_len(elts))
                tstr = "[" + self.emit_type(elt_type, scope) + "; " + length + "]"
            else:
                tstr = self.emit_type(t, scope)
            if not elts:
                return f"({tstr})::zero()"
            parts = []
            for e in elts:
                if A.kind(e) == "KeyValueExpr":
                    parts.append(self.emit_expr(e.get("key"), scope, ind) + ": " +
                                 self.emit_expr(e.get("value"), scope, ind, 0, expected_type=elt_type))
                else:
                    parts.append(self.emit_expr(e, scope, ind, 0, expected_type=elt_type))
            return f"({tstr}) {{ {', '.join(parts)} }}"
        if tk == "MapType":
            key_t = t.get("key")
            val_t = t.get("value")
            tstr = self.emit_type(t, scope)
            if not elts:
                return f"({tstr})::new()"
            parts = []
            for e in elts:
                if A.kind(e) == "KeyValueExpr":
                    ke = self.emit_expr(e.get("key"), scope, ind, 0, expected_type=key_t)
                    ve = self.emit_expr(e.get("value"), scope, ind, 0, expected_type=val_t)
                    parts.append(ke + ": " + ve)
                else:
                    parts.append(self.emit_expr(e, scope, ind))
            return f"({tstr}) {{ {', '.join(parts)} }}"
        if tk == "StructType":
            tstr = self.emit_inline_struct_type(t, scope)
            return self._emit_struct_literal(tstr, t, elts, scope, ind)
        # named type (or generic instantiation)
        ti = self.resolve_type_info(t, scope)
        tstr = self.emit_expr(t, scope, ind, 0, hint="type") if tk not in ("Ident", "SelectorExpr", "IndexExpr", "IndexListExpr") else self.emit_type(t, scope)
        if ti is not None and ti.kind == "struct":
            return self._emit_struct_literal(tstr, ti.type_node, elts, scope, ind, type_info=ti)
        if ti is not None and ti.kind in ("alias", "other"):
            ut = ti.type_node
            # chase aliases
            seen_t = {id(ti)}
            cur = ti
            while A.kind(ut) not in ("ArrayType", "MapType", "StructType") and A.kind(ut) == "Ident":
                sub = self.resolve_type_info(ut, scope)
                if sub is None or id(sub) in seen_t:
                    break
                seen_t.add(id(sub))
                cur = sub
                ut = sub.type_node
            uk = A.kind(ut)
            if uk == "ArrayType":
                elt_type = ut.get("elt")
                if ut.get("len") is None:
                    if not elts:
                        return f"{tstr}::with_length(0)"
                    parts = []
                    for e in elts:
                        if A.kind(e) == "KeyValueExpr":
                            parts.append(self.emit_expr(e, scope, ind))
                        else:
                            parts.append(self.emit_expr(e, scope, ind, 0, expected_type=elt_type))
                    return f"{tstr} {{ {', '.join(parts)} }}"
                if not elts:
                    return f"{tstr} {{}}"
                parts = []
                for e in elts:
                    if A.kind(e) == "KeyValueExpr":
                        parts.append(self.emit_expr(e.get("key"), scope, ind) + ": " +
                                     self.emit_expr(e.get("value"), scope, ind, 0, expected_type=elt_type))
                    else:
                        parts.append(self.emit_expr(e, scope, ind, 0, expected_type=elt_type))
                return f"{tstr} {{ {', '.join(parts)} }}"
            if uk == "MapType":
                key_t = ut.get("key")
                val_t = ut.get("value")
                if not elts:
                    return f"{tstr}::new()"
                parts = []
                for e in elts:
                    if A.kind(e) == "KeyValueExpr":
                        ke = self.emit_expr(e.get("key"), scope, ind, 0, expected_type=key_t)
                        ve = self.emit_expr(e.get("value"), scope, ind, 0, expected_type=val_t)
                        parts.append(ke + ": " + ve)
                    else:
                        parts.append(self.emit_expr(e, scope, ind))
                return f"{tstr} {{ {', '.join(parts)} }}"
        # external named struct: map positional fields using scanned X layout
        ext_fields = self.external_struct_fields(t, scope)
        if ext_fields is not None and elts and not all(A.kind(e) == "KeyValueExpr" for e in elts):
            parts = []
            for i, e in enumerate(elts):
                if A.kind(e) == "KeyValueExpr":
                    ke = e.get("key")
                    go_key = ke.get("name") if A.kind(ke) == "Ident" else None
                    fname = naming.safe_ident(naming.snake(go_key)) if go_key else self.emit_expr(ke, scope, ind)
                    parts.append(fname + ": " + self.emit_expr(e.get("value"), scope, ind))
                else:
                    fname = ext_fields[i] if i < len(ext_fields) else f"_{i}"
                    parts.append(fname + ": " + self.emit_expr(e, scope, ind))
            return tstr + " { " + ", ".join(parts) + " }"
        # external named struct: assume named fields
        return self._emit_struct_literal(tstr, None, elts, scope, ind)

    def _array_literal_len(self, elts) -> int:
        max_idx = -1
        count = 0
        for i, e in enumerate(elts):
            if A.kind(e) == "KeyValueExpr":
                key = e.get("key")
                if A.kind(key) == "BasicLit":
                    try:
                        idx = int(key.get("value"), 0)
                        max_idx = max(max_idx, idx)
                    except Exception:
                        max_idx = max(max_idx, i)
                else:
                    max_idx = max(max_idx, i)
            else:
                max_idx = max(max_idx, i)
            count += 1
        return max_idx + 1

    def _field_info_for_struct(self, ti: TypeInfo | None, st_node: dict | None,
                               scope: Scope, go_key: str) -> tuple[str | None, dict | None]:
        """Return (xfield_name, field_type_node) for keyed literal."""
        if ti is not None:
            fi = ti.field_by_go.get(go_key)
            if fi is not None:
                return fi.xname, fi.type_node
            if go_key in ti.methods:
                return None, None
            return naming.safe_ident(naming.snake(go_key)), None
        if st_node is not None:
            fields = (st_node.get("fields") or {}).get("list") or []
            idx = 0
            for f in fields:
                names = f.get("names") or []
                typ = f.get("type")
                if not names:
                    base = base_type_name(typ)
                    if base == go_key:
                        return naming.pascal(base), typ
                    idx += 1
                else:
                    for nm in names:
                        if nm.get("name") == go_key:
                            return naming.safe_ident(naming.snake(go_key)), typ
                        idx += 1
            return naming.safe_ident(naming.snake(go_key)), None
        return naming.safe_ident(naming.snake(go_key)), None

    def _struct_fields_ordered(self, ti: TypeInfo | None, st_node: dict | None) -> list[tuple[str, dict | None]]:
        """Return ordered list of (xfield_key, field_type_node)."""
        out = []
        if ti is not None:
            for fi in ti.fields:
                if fi.embedded:
                    key = naming.pascal(fi.go_name or fi.xname)
                    out.append((key, fi.type_node))
                else:
                    out.append((fi.xname, fi.type_node))
            return out
        if st_node is not None:
            for f in (st_node.get("fields") or {}).get("list") or []:
                names = f.get("names") or []
                typ = f.get("type")
                tag_node = f.get("tag")
                if not names:
                    base = base_type_name(typ) or "Embedded"
                    out.append((naming.pascal(base), typ))
                else:
                    for nm in names:
                        go = nm.get("name")
                        out.append((naming.safe_ident(naming.snake(go)), typ))
        return out

    def external_struct_fields(self, tnode, scope: Scope) -> list[str] | None:
        n = unwrap_paren(tnode)
        if A.kind(n) == "Ident":
            name = n.get("name")
            for imp in getattr(self.fm, "dot_imports", []):
                if imp.pkg is not None:
                    ti = imp.pkg.types.get(name)
                    if ti is not None and ti.kind == "struct":
                        return [naming.type_xname(fi.go_name or fi.xname) if fi.embedded else fi.xname
                                for fi in ti.fields]
                if imp.xsyms is not None:
                    pa = naming.RESERVED_TYPE_NAMES.get(naming.pascal(name), naming.pascal(name))
                    if pa in imp.xsyms.struct_fields:
                        return imp.xsyms.struct_fields[pa]
            return None
        if A.kind(n) != "SelectorExpr":
            return None
        x = n.get("x")
        sel = n.get("sel")
        if A.kind(x) != "Ident" or A.kind(sel) != "Ident":
            return None
        imp = self.fm.import_by_name.get(x.get("name"))
        if imp is None:
            return None
        pa = naming.RESERVED_TYPE_NAMES.get(naming.pascal(sel.get("name")), naming.pascal(sel.get("name")))
        if imp.pkg is not None:
            ti = imp.pkg.types.get(sel.get("name"))
            if ti is not None and ti.kind == "struct":
                out = []
                for fi in ti.fields:
                    if fi.embedded:
                        out.append(naming.type_xname(fi.go_name or fi.xname))
                    else:
                        out.append(fi.xname)
                return out
            return None
        if imp.xsyms is not None:
            return imp.xsyms.struct_fields.get(pa)
        return None

    def _emit_struct_literal(self, tstr: str, st_node: dict | None, elts: list,
                             scope: Scope, ind: int, type_info: TypeInfo | None = None) -> str:
        if not elts:
            return tstr + " {}"
        ordered = self._struct_fields_ordered(type_info, st_node)
        parts = []
        all_kv = all(A.kind(e) == "KeyValueExpr" for e in elts)
        if all_kv:
            for e in elts:
                key_node = e.get("key")
                go_key = key_node.get("name") if A.kind(key_node) == "Ident" else None
                val = e.get("value")
                if go_key is not None:
                    xkey, ftype = self._field_info_for_struct(type_info, st_node, scope, go_key)
                    xkey = xkey or naming.safe_ident(naming.snake(go_key))
                    ve = self.emit_expr(val, scope, ind, 0, expected_type=ftype)
                    parts.append(f"{xkey}: {ve}")
                else:
                    ke = self.emit_expr(key_node, scope, ind)
                    ve = self.emit_expr(val, scope, ind)
                    parts.append(f"{ke}: {ve}")
        else:
            for i, e in enumerate(elts):
                if i < len(ordered):
                    xkey, ftype = ordered[i]
                else:
                    xkey, ftype = f"_{i}", None
                ve = self.emit_expr(e, scope, ind, 0, expected_type=ftype)
                parts.append(f"{xkey}: {ve}")
        return tstr + " { " + ", ".join(parts) + " }"

    # ------------------------------------------------------------------
    # calls and builtins
    # ------------------------------------------------------------------
    def emit_call(self, n, scope: Scope, ind: int) -> str:
        fun = n.get("fun")
        args = n.get("args") or []
        ellipsis = n.get("ellipsis", 0)
        # conversions
        if self.is_type_expr(fun, scope):
            tstr = self.emit_type(fun, scope)
            if len(args) == 1:
                arg_s = self.emit_expr(args[0], scope, ind, 0)
                if A.kind(args[0]) in ("BinaryExpr", "UnaryExpr", "StarExpr"):
                    arg_s = "(" + arg_s + ")"
                return f"({arg_s} as {tstr})"
            return tstr + "()"
        # builtins
        if A.kind(fun) == "Ident":
            name = fun.get("name")
            if scope.lookup(name) is None:
                if name == "len" and len(args) == 1:
                    return self._method_on(args[0], "length", scope, ind)
                if name == "cap" and len(args) == 1:
                    return self._method_on(args[0], "capacity", scope, ind)
                if name == "append":
                    if not args:
                        return "nil"
                    base = self.emit_receiver(args[0], scope, ind)
                    rest = args[1:]
                    res = base
                    for i, a in enumerate(rest):
                        astr = self.emit_expr(a, scope, ind)
                        if i == len(rest) - 1 and ellipsis:
                            res = res + ".extend(" + astr + ")"
                        else:
                            res = res + ".appending(" + astr + ")"
                    return res
                if name == "copy" and len(args) == 2:
                    dst = self.emit_receiver(args[0], scope, ind)
                    src = self.emit_expr(args[1], scope, ind)
                    return dst + ".copy_from(" + src + ")"
                if name == "make":
                    return self.emit_make(args, scope, ind)
                if name == "new" and len(args) == 1:
                    return self.emit_new(args[0], scope, ind)
                if name == "delete" and len(args) == 2:
                    m = self.emit_receiver(args[0], scope, ind)
                    k = self.emit_expr(args[1], scope, ind)
                    return f"{m}.remove({k})"
                if name in ("panic", "recover", "print", "println", "close",
                            "complex", "real", "imag", "min", "max", "clear"):
                    return self._emit_plain_call("Ident", name, n, scope, ind)
        # regular call
        callee = self.emit_expr(fun, scope, ind, 0, hint="call")
        arg_strs = []
        for i, a in enumerate(args):
            s = self.emit_expr(a, scope, ind)
            if ellipsis and i == len(args) - 1:
                s = s + "..."
            arg_strs.append(s)
        return callee + "(" + ", ".join(arg_strs) + ")"

    def _emit_plain_call(self, kind, name, n, scope, ind):
        args = n.get("args") or []
        ellipsis = n.get("ellipsis", 0)
        parts = []
        for i, a in enumerate(args):
            s = self.emit_expr(a, scope, ind)
            if ellipsis and i == len(args) - 1:
                s += "..."
            parts.append(s)
        return name + "(" + ", ".join(parts) + ")"

    def _method_on(self, arg, method, scope: Scope, ind: int) -> str:
        s = self.emit_receiver(arg, scope, ind)
        return s + "." + method + "()"

    def emit_make(self, args, scope: Scope, ind: int) -> str:
        if not args:
            return "nil"
        t = self.expr_to_type_node(args[0], scope)
        tk = A.kind(t)
        if tk == "ArrayType" and t.get("len") is None:
            elt = self.emit_type(t.get("elt"), scope)
            tstr = "[" + elt + "]"
            rest = [self.emit_expr(a, scope, ind) for a in args[1:]]
            if not rest:
                return f"({tstr})::with_length(0)"
            if len(rest) == 1:
                return f"({tstr})::with_length({rest[0]})"
            if rest[0].strip() == "0":
                return f"({tstr})::with_capacity({rest[1]})"
            return f"({tstr})::with_length_and_capacity({rest[0]}, {rest[1]})"
        if tk == "MapType":
            tstr = self.emit_type(t, scope)
            return f"({tstr})::new()"
        if tk == "ChanType":
            elem = self.emit_type(t.get("value"), scope)
            if len(args) >= 2:
                size = self.emit_expr(args[1], scope, ind)
                return f"Channel<{elem}>::new({size})"
            return f"Channel<{elem}>::new()"
        # unknown type
        return "make(" + ", ".join(self.emit_expr(a, scope, ind) for a in args) + ")"

    def emit_new(self, type_arg, scope: Scope, ind: int) -> str:
        t = self.expr_to_type_node(type_arg, scope)
        tk = A.kind(t)
        if tk == "StructType":
            return self.emit_inline_struct_type(t, scope) + " {}"
        if tk in ("Ident", "SelectorExpr", "IndexExpr", "IndexListExpr"):
            tstr = self.emit_type(t, scope)
            ti = self.resolve_type_info(t, scope)
            if ti is not None:
                if ti.kind == "struct":
                    return "&" + tstr + " {}"
                if ti.kind == "alias":
                    ut = ti.type_node
                    if A.kind(ut) == "StructType":
                        return "&" + tstr + " {}"
                return f"new({tstr})"
            if tk == "Ident":
                name = t.get("name")
                if name in ("string", "bool", "byte", "rune", "uintptr", "any", "error") or name in naming.BUILTIN_TYPE_MAP:
                    return f"new({tstr})"
                return "&" + tstr + " {}"
            if tk == "SelectorExpr":
                x = t.get("x")
                sel = t.get("sel")
                if A.kind(x) == "Ident" and A.kind(sel) == "Ident":
                    imp = self.fm.import_by_name.get(x.get("name"))
                    if imp is not None and imp.xsyms is not None:
                        pa = naming.RESERVED_TYPE_NAMES.get(naming.pascal(sel.get("name")), naming.pascal(sel.get("name")))
                        if pa in imp.xsyms.structs:
                            return "&" + tstr + " {}"
                        if pa in imp.xsyms.types:
                            return f"new({tstr})"
            return "&" + tstr + " {}"
        return "new(" + self.emit_type(t, scope) + ")"

    # ------------------------------------------------------------------
    # function-like rendering
    # ------------------------------------------------------------------
    def emit_func_lit(self, n, scope: Scope, ind: int) -> str:
        # We need current FuncCtx; stored in self._fc
        parent_fc: FuncCtx | None = self._fc
        if parent_fc is None:
            reserved = set(self.pkg_decl_names())
            reserved.update(self.fm.import_by_name)
            reserved.update(naming.BUILTIN_FUNCS)
            reserved.update(naming.BUILTIN_TYPE_MAP.values())
            parent_fc = FuncCtx(parent=None, uniq=naming.UniqueNames(reserved))
        child_fc = FuncCtx(parent=parent_fc, uniq=parent_fc.uniq,
                           result_entries=[], result_types=[])
        old_fc = self._fc
        self._fc = child_fc
        child_scope = Scope(scope)
        ft = n.get("type") or {}
        # type params on func literal (Go 1.23? rare)
        tp_scope_info = self._register_type_params(ft.get("type_params"), child_scope)
        param_strs = self._bind_params(ft.get("params"), child_scope, child_fc)
        child_fc.result_entries = expand_result_entries(ft.get("results"))
        child_fc.result_types = [e["type_node"] for e in child_fc.result_entries]
        for e in child_fc.result_entries:
            if e.get("go_name"):
                xn = child_fc.uniq.fresh(naming.safe_ident(naming.snake(e["go_name"])))
                e["xname"] = xn
                b = Binding(go_name=e["go_name"], xname=xn, type_node=e["type_node"])
                child_scope.define(b)
                e["binding"] = b
        sig = "(" + ", ".join(param_strs) + ")"
        sig += self._result_signature(ft.get("results"), scope=child_scope)
        body = n.get("body")
        text = self._render_function_body("function" + sig, body, child_fc, child_scope, ind)
        self._fc = old_fc
        return text

    def _register_type_params(self, tparams_field, scope: Scope) -> list[dict]:
        tps = []
        if not tparams_field:
            return tps
        for f in tparams_field.get("list") or []:
            names = f.get("names") or []
            typ = f.get("type")
            for nm in names:
                go = nm.get("name")
                xn = naming.safe_ident(naming.pascal(go))
                scope.types[go] = xn
                tps.append({"go_name": go, "node": typ, "xname": xn})
        return tps

    def _result_signature(self, results_field, scope: Scope) -> str:
        tys = expand_field_types(results_field)
        if not tys:
            return ""
        if len(tys) == 1:
            return " -> " + self.emit_type(tys[0], scope)
        return " -> (" + ", ".join(self.emit_type(t, scope) for t in tys) + ")"

    def _bind_params(self, params_field, scope: Scope, fc: FuncCtx,
                     receiver: bool = False) -> list[str]:
        if not params_field:
            return []
        out = []
        for f in params_field.get("list") or []:
            names = f.get("names") or []
            typ = f.get("type")
            is_variadic = A.kind(typ) == "Ellipsis"
            if is_variadic:
                elem = typ.get("elt")
                ts = "[" + self.emit_type(elem, scope) + "]..."
                bind_type = mk_slice(elem)
            else:
                ts = self.emit_type(typ, scope)
                bind_type = typ
            if names:
                for nm in names:
                    go = nm.get("name")
                    if go == "_":
                        out.append("_: " + ts)
                        continue
                    desired = naming.safe_ident(naming.snake(go))
                    xn = fc.uniq.fresh(desired)
                    b = Binding(go_name=go, xname=xn, type_node=bind_type)
                    scope.define(b)
                    out.append(f"mutable {xn}: {ts}")
            else:
                out.append("_: " + ts)
        return out

    def render_function_decl(self, d, scope: Scope, fc: FuncCtx | None = None) -> str:
        # top-level or method
        if fc is None:
            reserved = set(self.pkg_decl_names())
            reserved.update(imp_binding for imp_binding in self.fm.import_by_name)
            reserved.update(naming.BUILTIN_FUNCS)
            reserved.update(naming.BUILTIN_TYPE_MAP.values())
            uniq = naming.UniqueNames(reserved)
            fc = FuncCtx(parent=None, uniq=uniq)
        self._fc = fc
        func_scope = Scope(scope)
        ft = d.get("type") or {}
        # receiver
        recv = d.get("recv")
        recv_str = None
        recv_base_name = None
        recv_params = []
        if recv and (recv.get("list") or []):
            rf = (recv.get("list") or [])[0]
            recv_base_name = base_type_name(rf.get("type"))
            # register receiver type params (generic receiver)
            self._register_receiver_type_params(rf.get("type"), func_scope)
            names = rf.get("names") or []
            if names:
                go = names[0].get("name")
                if go == "_":
                    go = None
            else:
                go = None
            if go:
                xn = fc.uniq.fresh(naming.safe_ident(naming.snake(go)))
                b = Binding(go_name=go, xname=xn, type_node=rf.get("type"))
                func_scope.define(b)
                recv_name = xn
            else:
                recv_name = "self_recv"
            rtype = rf.get("type")
            is_variadic = A.kind(rtype) == "Ellipsis"
            if is_variadic:
                ts = "[" + self.emit_type(rtype.get("elt"), func_scope) + "]..."
            else:
                ts = self.emit_type(rtype, func_scope)
            recv_str = f"(mutable {recv_name}: {ts})"
        # type params
        tps = self._register_type_params(ft.get("type_params"), func_scope)
        if tps:
            tp_clause = self.emit_constraint_clause(
                [{"go_name": t["go_name"], "node": t["node"]} for t in tps], func_scope)
        else:
            tp_clause = ""
        # params
        param_strs = self._bind_params(ft.get("params"), func_scope, fc)
        # results
        fc.result_entries = expand_result_entries(ft.get("results"))
        fc.result_types = [e["type_node"] for e in fc.result_entries]
        for e in fc.result_entries:
            if e.get("go_name"):
                xn = fc.uniq.fresh(naming.safe_ident(naming.snake(e["go_name"])))
                e["xname"] = xn
                b = Binding(go_name=e["go_name"], xname=xn, type_node=e["type_node"])
                func_scope.define(b)
                e["binding"] = b
        sig = "(" + ", ".join(param_strs) + ")"
        sig += self._result_signature(ft.get("results"), scope=func_scope)
        # name
        if recv_str is not None:
            base = recv_base_name
            ti = self.pkg.types.get(base) if base else None
            go_method = (d.get("name") or {}).get("name")
            if ti is not None and go_method in ti.methods:
                mname = ti.methods[go_method].xname
            else:
                mname = naming.safe_ident(naming.snake(go_method or "method"))
            exported = (go_method or "")[:1].isupper()
            kw = "export function " if exported else "function "
            header = f"{kw}{recv_str}.{mname}{tp_clause}{sig}"
        else:
            go_name = (d.get("name") or {}).get("name") or "anonymous"
            decl = self.pkg.decls.get(go_name)
            xname = decl.xname if decl is not None else naming.safe_ident(naming.snake(go_name))
            exported = go_name[:1].isupper() and go_name != "main"
            kw = "export function " if exported else "function "
            header = f"{kw}{xname}{tp_clause}{sig}"
        body = d.get("body")
        if body is None:
            return "extern " + header
        return self._render_function_body(header, body, fc, func_scope, 0)

    def _register_receiver_type_params(self, recv_type, scope: Scope):
        n = recv_type
        while A.kind(n) in ("StarExpr", "ParenExpr"):
            n = n.get("x")
        if A.kind(n) in ("IndexExpr", "IndexListExpr"):
            if A.kind(n) == "IndexExpr":
                args = [n.get("index")]
            else:
                args = n.get("indices") or []
            for a in args:
                if A.kind(a) == "Ident":
                    name = a.get("name")
                    scope.types[name] = naming.safe_ident(naming.pascal(name))

    def _render_function_body(self, header: str, body, fc: FuncCtx,
                              func_scope: Scope, ind: int) -> str:
        saved_out = self.out
        self.out = []
        body_ind = ind + 1
        # named results declarations
        bare_return = self._has_bare_return(body)
        used_names = self._scan_result_usage(body, [e.get("go_name") for e in fc.result_entries if e.get("go_name")])
        for e in fc.result_entries:
            go = e.get("go_name")
            if not go:
                continue
            if go in used_names:
                xn = e["xname"]
                ts = self.emit_type(e["type_node"], func_scope)
                zv = self.zero_value(e["type_node"], func_scope)
                self.emit_line(body_ind, f"let mutable {xn}: {ts} = {zv}")
                e["declared"] = True
        # body statements
        if body is not None:
            stmts = body.get("list") or []
            self._emit_stmt_list(stmts, func_scope, fc, body_ind)
        body_lines = self.out
        self.out = saved_out
        parts = [header + " {"]
        parts.extend(body_lines)
        parts.append(self.ind_s(ind) + "}")
        return "\n".join(parts)

    def _has_bare_return(self, node) -> bool:
        found = False

        def walk(n):
            nonlocal found
            if found:
                return
            if isinstance(n, list):
                for it in n:
                    walk(it)
                return
            if not isinstance(n, dict):
                return
            k = A.kind(n)
            if k == "FuncLit":
                return
            if k == "ReturnStmt":
                res = n.get("results") or []
                if not res:
                    found = True
                return
            for v in n.values():
                walk(v)

        walk(node)
        return found

    def _scan_result_usage(self, body, names: list[str]) -> set[str]:
        wanted = set(names)
        found: set[str] = set()
        if not wanted or body is None:
            return found
        scopes: list[set[str]] = [set()]

        def shadowed(name: str) -> bool:
            return any(name in sc for sc in scopes[1:]) or name in scopes[0] and False

        def is_local(name: str) -> bool:
            return any(name in sc for sc in scopes)

        def note_ident(name: str):
            if name in wanted and not any(name in sc for sc in scopes):
                found.add(name)

        def walk_expr(n):
            if n is None:
                return
            if isinstance(n, list):
                for it in n:
                    walk_expr(it)
                return
            if not isinstance(n, dict):
                return
            k = A.kind(n)
            if k == "Ident":
                note_ident(n.get("name"))
                return
            if k == "SelectorExpr":
                walk_expr(n.get("x"))
                return
            if k == "KeyValueExpr":
                # struct literal field key is not a variable reference
                if A.kind(n.get("key")) != "Ident":
                    walk_expr(n.get("key"))
                walk_expr(n.get("value"))
                return
            if k in ("CompositeLit",):
                walk_expr(n.get("type"))
                for e in n.get("elts") or []:
                    walk_expr(e)
                return
            if k == "FuncLit":
                scopes.append(set())
                ft = n.get("type") or {}
                for f in (ft.get("params") or {}).get("list") or []:
                    for nm in f.get("names") or []:
                        scopes[-1].add(nm.get("name"))
                for f in (ft.get("results") or {}).get("list") or []:
                    for nm in f.get("names") or []:
                        scopes[-1].add(nm.get("name"))
                if n.get("body"):
                    walk_block(n.get("body"), push=False)
                scopes.pop()
                return
            for key, v in n.items():
                if key in ("doc", "comment", "names", "tag", "type_params"):
                    continue
                walk_expr(v)

        def declare_short(lhs):
            for e in lhs:
                if A.kind(e) == "Ident":
                    nm = e.get("name")
                    if nm == "_":
                        continue
                    if nm in wanted and len(scopes) == 1:
                        # redeclaration of a named result in the function body
                        # acts as assignment to that result.
                        found.add(nm)
                    elif nm in scopes[-1]:
                        # redeclaration in same block acts as assignment/usage
                        note_ident(nm)
                    else:
                        scopes[-1].add(nm)

        def walk_block(block, push=True):
            if block is None:
                return
            if push:
                scopes.append(set())
            for st in block.get("list") or []:
                walk_stmt(st)
            if push:
                scopes.pop()

        def walk_stmt(st):
            if not isinstance(st, dict):
                return
            k = A.kind(st)
            if k == "BlockStmt":
                walk_block(st)
                return
            if k == "AssignStmt":
                tok = A.tokstr(st, "tok")
                lhs = st.get("lhs") or []
                rhs = st.get("rhs") or []
                for r in rhs:
                    walk_expr(r)
                if tok == ":=":
                    # references to LHS in compound? not; declare after RHS
                    declare_short(lhs)
                else:
                    for e in lhs:
                        walk_expr(e)
                return
            if k == "DeclStmt":
                d = st.get("decl") or {}
                for sp in d.get("specs") or []:
                    if A.kind(sp) == "ValueSpec":
                        for v in sp.get("values") or []:
                            walk_expr(v)
                        for nm in sp.get("names") or []:
                            n = nm.get("name")
                            if n and n != "_":
                                if len(scopes) == 1 and n in wanted:
                                    # var in function body shadows too in Go?
                                    scopes[-1].add(n)
                                else:
                                    scopes[-1].add(n)
                    elif A.kind(sp) == "TypeSpec":
                        pass
                return
            if k == "IncDecStmt":
                walk_expr(st.get("x"))
                return
            if k == "ExprStmt":
                walk_expr(st.get("x"))
                return
            if k == "ReturnStmt":
                for r in st.get("results") or []:
                    walk_expr(r)
                return
            if k == "IfStmt":
                scopes.append(set())
                init = st.get("init")
                if init is not None:
                    walk_stmt(init)
                walk_expr(st.get("cond"))
                # body block gets own scope inside init scope
                walk_block(st.get("body"))
                if st.get("else") is not None:
                    els = st.get("else")
                    if A.kind(els) == "BlockStmt":
                        walk_block(els)
                    else:
                        walk_stmt(els)
                scopes.pop()
                return
            if k == "ForStmt":
                scopes.append(set())
                if st.get("init") is not None:
                    walk_stmt(st.get("init"))
                walk_expr(st.get("cond"))
                walk_expr(st.get("post"))
                walk_block(st.get("body"))
                scopes.pop()
                return
            if k == "RangeStmt":
                walk_expr(st.get("x"))
                scopes.append(set())
                if A.tokstr(st, "tok") == ":=":
                    for e in (st.get("key"), st.get("value")):
                        if e is not None and A.kind(e) == "Ident":
                            nm = e.get("name")
                            if nm and nm != "_":
                                scopes[-1].add(nm)
                else:
                    for e in (st.get("key"), st.get("value")):
                        if e is not None:
                            walk_expr(e)
                walk_block(st.get("body"))
                scopes.pop()
                return
            if k in ("SwitchStmt", "TypeSwitchStmt"):
                scopes.append(set())
                init = st.get("init")
                if init is not None:
                    walk_stmt(init)
                if k == "SwitchStmt":
                    walk_expr(st.get("tag"))
                else:
                    walk_expr(st.get("assign"))
                body = st.get("body")
                for cl in (body.get("list") or []) if body else []:
                    if A.kind(cl) == "CaseClause":
                        for p in cl.get("list") or []:
                            walk_expr(p)
                        if k == "TypeSwitchStmt":
                            scopes.append(set())
                            # binding var is declared in each clause
                            assign = st.get("assign")
                            if A.kind(assign) == "AssignStmt":
                                for e in assign.get("lhs") or []:
                                    if A.kind(e) == "Ident" and e.get("name") != "_":
                                        scopes[-1].add(e.get("name"))
                        scopes.append(set())
                        for s2 in cl.get("body") or []:
                            walk_stmt(s2)
                        scopes.pop()
                        if k == "TypeSwitchStmt":
                            scopes.pop()
                scopes.pop()
                return
            if k == "SelectStmt":
                body = st.get("body")
                for cl in (body.get("list") or []) if body else []:
                    if A.kind(cl) == "CommClause":
                        scopes.append(set())
                        comm = cl.get("comm")
                        if comm is not None:
                            ck = A.kind(comm)
                            if ck == "AssignStmt":
                                tok = A.tokstr(comm, "tok")
                                for r in comm.get("rhs") or []:
                                    walk_expr(r)
                                if tok == ":=":
                                    declare_short(comm.get("lhs") or [])
                                else:
                                    for e in comm.get("lhs") or []:
                                        walk_expr(e)
                            else:
                                walk_stmt(comm)
                        for s2 in cl.get("body") or []:
                            walk_stmt(s2)
                        scopes.pop()
                return
            if k == "SendStmt":
                walk_expr(st.get("chan"))
                walk_expr(st.get("value"))
                return
            if k == "DeferStmt" or k == "GoStmt":
                walk_expr(st.get("call"))
                return
            if k == "LabeledStmt":
                walk_stmt(st.get("stmt"))
                return
            if k in ("BranchStmt", "EmptyStmt"):
                return
            for v in st.values():
                walk_expr(v)

        walk_block(body, push=False)
        return found

    # ------------------------------------------------------------------
    # statements
    # ------------------------------------------------------------------
    def _emit_stmt_list(self, stmts, scope: Scope, fc: FuncCtx, ind: int):
        for st in stmts or []:
            self._emit_stmt(st, scope, fc, ind)

    def _emit_block(self, block, scope: Scope, fc: FuncCtx, ind: int,
                    new_scope: bool = True) -> list[str]:
        """Return lines for a block body (without braces) at indent ind."""
        if block is None:
            return []
        sc = Scope(scope) if new_scope else scope
        saved = self.out
        self.out = []
        self._emit_stmt_list(block.get("list") or [], sc, fc, ind)
        lines = self.out
        self.out = saved
        return lines

    def _emit_stmt(self, st, scope: Scope, fc: FuncCtx, ind: int):
        if st is None:
            return
        k = A.kind(st)
        if k == "EmptyStmt":
            return
        if k == "BlockStmt":
            sc = Scope(scope)
            lines = self._emit_block(st, sc, fc, ind + 1, new_scope=False)
            self.emit_line(ind, "{")
            self.out.extend(lines)
            self.emit_line(ind, "}")
            return
        if k == "DeclStmt":
            self._emit_local_decl(st.get("decl"), scope, fc, ind)
            return
        if k == "AssignStmt":
            self._emit_assign(st, scope, fc, ind, local=True)
            return
        if k == "IncDecStmt":
            x = self.emit_expr(st.get("x"), scope, ind)
            op = A.tokstr(st, "tok")
            self.emit_line(ind, x + (" += 1" if op == "++" else " -= 1"))
            return
        if k == "ExprStmt":
            e = st.get("x")
            ek = A.kind(e)
            if ek == "UnaryExpr" and A.tokstr(e, "op") == "<-":
                chan_s = self.emit_expr(e.get("x"), scope, ind, 6)
                if self._needs_paren_chan(e.get("x")):
                    chan_s = "(" + chan_s + ")"
                self.emit_line(ind, chan_s + ".receive()")
            elif ek == "CallExpr" and A.kind(e.get("fun")) == "Ident" and e.get("fun").get("name") in ("copy",) and scope.lookup(e.get("fun").get("name")) is None:
                self.emit_line(ind, self.emit_expr(e, scope, ind))
            else:
                self.emit_line(ind, self.emit_expr(e, scope, ind))
            return
        if k == "ReturnStmt":
            self._emit_return(st, scope, fc, ind)
            return
        if k == "IfStmt":
            self._emit_if(st, scope, fc, ind)
            return
        if k == "ForStmt":
            self._emit_for(st, scope, fc, ind)
            return
        if k == "RangeStmt":
            self._emit_range(st, scope, fc, ind)
            return
        if k == "SwitchStmt":
            self._emit_switch(st, scope, fc, ind)
            return
        if k == "TypeSwitchStmt":
            self._emit_type_switch(st, scope, fc, ind)
            return
        if k == "SelectStmt":
            self._emit_select(st, scope, fc, ind)
            return
        if k == "SendStmt":
            ch = self.emit_expr(st.get("chan"), scope, ind, 6)
            if A.kind(st.get("chan")) in ("BinaryExpr", "UnaryExpr"):
                ch = "(" + ch + ")"
            v = self.emit_expr(st.get("value"), scope, ind)
            self.emit_line(ind, f"{ch}.send({v})")
            return
        if k == "DeferStmt":
            call = st.get("call")
            self.emit_line(ind, "defer " + self.emit_expr(call, scope, ind))
            return
        if k == "GoStmt":
            call = st.get("call")
            call_s = self.emit_expr(call, scope, ind + 1)
            # concurrently { ... } with closing brace at current ind
            if "\n" in call_s:
                # call contains newline; call_s internal lines already indented relative to ind+1? we passed ind+1
                self.emit_line(ind, "concurrently { " + call_s + " }")
            else:
                self.emit_line(ind, "concurrently { " + call_s + " }")
            return
        if k == "BranchStmt":
            tok = A.tokstr(st, "tok")
            label = st.get("label")
            lbl = ""
            if label and A.kind(label) == "Ident":
                lbl = " '" + naming.safe_ident(naming.snake(label.get("name")))
            if tok == "break":
                self.emit_line(ind, "break" + lbl)
            elif tok == "continue":
                target_label = label.get("name") if label and A.kind(label) == "Ident" else None
                target_loop = None
                if target_label:
                    want = naming.safe_ident(naming.snake(target_label))
                    for lp in reversed(fc.loops):
                        if lp.get("label") == want:
                            target_loop = lp
                            break
                else:
                    if fc.loops:
                        target_loop = fc.loops[-1]
                if target_loop is not None and target_loop.get("post") is not None:
                    self._emit_simple_stmt(target_loop["post"], target_loop["scope"], fc, ind)
                self.emit_line(ind, "continue" + lbl)
            elif tok == "goto":
                self.emit_line(ind, "jump" + lbl)
            elif tok == "fallthrough":
                raise Unsupported("fallthrough statement is not supported")
            else:
                raise Unsupported(f"branch statement {tok}")
            return
        if k == "LabeledStmt":
            label = st.get("label")
            nm = naming.safe_ident(naming.snake(label.get("name")))
            target = st.get("stmt")
            if A.kind(target) == "ForStmt":
                self._emit_for(target, scope, fc, ind, label=nm)
                return
            if A.kind(target) == "RangeStmt":
                self._emit_range(target, scope, fc, ind, label=nm)
                return
            self.emit_line(ind, f"label '{nm}:")
            self._emit_stmt(target, scope, fc, ind)
            return
        raise Unsupported(f"unsupported statement {k}")

    def _emit_return(self, st, scope: Scope, fc: FuncCtx, ind: int):
        res = st.get("results") or []
        entries = fc.result_entries
        rtypes = fc.result_types
        if not res:
            if entries:
                names = []
                for e in entries:
                    if e.get("declared"):
                        names.append(e.get("xname"))
                    else:
                        names.append(self.zero_value(e.get("type_node"), scope))
                if len(names) == 1:
                    self.emit_line(ind, "return " + names[0])
                else:
                    self.emit_line(ind, "return (" + ", ".join(names) + ")")
            else:
                self.emit_line(ind, "return")
            return
        if len(res) == 1:
            # If function returns multiple values and a call expression returns them
            expr_s = self.emit_expr(res[0], scope, ind)
            if len(rtypes) > 1:
                self.emit_line(ind, "return " + expr_s)
            else:
                self.emit_line(ind, "return " + expr_s)
            return
        parts = [self.emit_expr(r, scope, ind) for r in res]
        self.emit_line(ind, "return (" + ", ".join(parts) + ")")

    def _emit_if(self, st, scope: Scope, fc: FuncCtx, ind: int):
        init = st.get("init")
        cond = st.get("cond")
        body = st.get("body")
        els = st.get("else")
        if init is not None:
            sc = Scope(scope)
            self.emit_line(ind, "{")
            self._emit_simple_stmt(init, sc, fc, ind + 1)
            self._emit_if_after_init(cond, body, els, sc, fc, ind + 1)
            self.emit_line(ind, "}")
        else:
            self._emit_if_after_init(cond, body, els, scope, fc, ind)

    def _emit_if_after_init(self, cond, body, els, scope, fc, ind):
        cond_s = self.emit_expr(cond, scope, ind)
        self.emit_line(ind, f"if {cond_s} {{")
        lines = self._emit_block(body, scope, fc, ind + 1, new_scope=True)
        self.out.extend(lines)
        self._emit_if_tail(els, scope, fc, ind)

    def _emit_if_tail(self, els, scope, fc, ind):
        if els is None:
            self.emit_line(ind, "}")
            return
        if A.kind(els) == "IfStmt" and els.get("init") is None:
            cond_s = self.emit_expr(els.get("cond"), scope, ind)
            self.emit_line(ind, f"}} else if {cond_s} {{")
            lines = self._emit_block(els.get("body"), scope, fc, ind + 1, new_scope=True)
            self.out.extend(lines)
            self._emit_if_tail(els.get("else"), scope, fc, ind)
            return
        self.emit_line(ind, "} else {")
        if A.kind(els) == "BlockStmt":
            lines = self._emit_block(els, scope, fc, ind + 1, new_scope=True)
            self.out.extend(lines)
        else:
            self._emit_stmt(els, Scope(scope), fc, ind + 1)
        self.emit_line(ind, "}")

    def _emit_for(self, st, scope: Scope, fc: FuncCtx, ind: int, label: str | None = None):
        init = st.get("init")
        cond = st.get("cond")
        post = st.get("post")
        body = st.get("body")
        if label is not None and init is None:
            self.emit_line(ind, f"label '{label}:")
        if init is None and cond is None and post is None:
            self.emit_line(ind, "loop {")
            lp = {"label": label, "post": None, "scope": scope}
            fc.loops.append(lp)
            try:
                lines = self._emit_block(body, scope, fc, ind + 1, new_scope=True)
            finally:
                fc.loops.pop()
            self.out.extend(lines)
            self.emit_line(ind, "}")
            return
        if init is None:
            if cond is not None:
                cond_s = self.emit_expr(cond, scope, ind)
            else:
                cond_s = "true"
            self.emit_line(ind, f"while {cond_s} {{")
            sc = Scope(scope)
            lp = {"label": label, "post": post, "scope": sc}
            fc.loops.append(lp)
            try:
                saved = self.out
                self.out = []
                self._emit_block_list(body, sc, fc, ind + 1)
                if post is not None:
                    self._emit_simple_stmt(post, sc, fc, ind + 1)
                lines = self.out
                self.out = saved
            finally:
                fc.loops.pop()
            self.out.extend(lines)
            self.emit_line(ind, "}")
            return
        # init exists: wrap in block
        self.emit_line(ind, "{")
        sc = Scope(scope)
        self._emit_simple_stmt(init, sc, fc, ind + 1)
        if label is not None:
            self.emit_line(ind + 1, f"label '{label}:")
        lp = {"label": label, "post": post, "scope": sc}
        fc.loops.append(lp)
        try:
            if cond is not None:
                cond_s = self.emit_expr(cond, sc, ind + 1)
                self.emit_line(ind + 1, f"while {cond_s} {{")
                local_sc = Scope(sc)
                saved = self.out
                self.out = []
                self._emit_block_list(body, local_sc, fc, ind + 2)
                if post is not None:
                    self._emit_simple_stmt(post, sc, fc, ind + 2)
                lines = self.out
                self.out = saved
                self.out.extend(lines)
                self.emit_line(ind + 1, "}")
            else:
                self.emit_line(ind + 1, "loop {")
                saved = self.out
                self.out = []
                self._emit_block_list(body, sc, fc, ind + 2)
                if post is not None:
                    self._emit_simple_stmt(post, sc, fc, ind + 2)
                lines = self.out
                self.out = saved
                self.out.extend(lines)
                self.emit_line(ind + 1, "}")
        finally:
            fc.loops.pop()
        self.emit_line(ind, "}")

    def _emit_block_list(self, body, scope: Scope, fc: FuncCtx, ind: int):
        if body is None:
            return
        self._emit_stmt_list(body.get("list") or [], scope, fc, ind)

    def _emit_simple_stmt(self, st, scope: Scope, fc: FuncCtx, ind: int):
        k = A.kind(st)
        if k == "DeclStmt":
            self._emit_local_decl(st.get("decl"), scope, fc, ind)
        elif k == "AssignStmt":
            self._emit_assign(st, scope, fc, ind, local=True)
        elif k == "IncDecStmt":
            x = self.emit_expr(st.get("x"), scope, ind)
            op = A.tokstr(st, "tok")
            self.emit_line(ind, x + (" += 1" if op == "++" else " -= 1"))
        else:
            self._emit_stmt(st, scope, fc, ind)

    def _emit_range(self, st, scope: Scope, fc: FuncCtx, ind: int, label: str | None = None):
        if label is not None:
            self.emit_line(ind, f"label '{label}:")
        key = st.get("key")
        val = st.get("value")
        tok = A.tokstr(st, "tok")
        x = st.get("x")
        body = st.get("body")
        x_s = self.emit_expr(x, scope, ind)
        tx = self.infer_type(x, scope)
        # unwrap named underlying for classification
        kind_class, elem_type, key_type = self._classify_range_type(x, tx, scope)
        # range bindings
        loop_scope = Scope(scope)
        def bind_range_var(expr_node, typ) -> str | None:
            if expr_node is None:
                return None
            if A.kind(expr_node) != "Ident":
                raise Unsupported("non-identifier range variable")
            go = expr_node.get("name")
            if go == "_":
                return "_"
            # create new binding (for = existing could update outer; approximate shadow)
            desired = naming.safe_ident(naming.snake(go))
            xn = fc.uniq.fresh(desired)
            b = Binding(go_name=go, xname=xn, type_node=typ, mutable=True)
            loop_scope.define(b)
            return xn

        kname = vname = None
        kgo = key.get("name") if key is not None and A.kind(key) == "Ident" else None
        vgo = val.get("name") if val is not None and A.kind(val) == "Ident" else None
        if kind_class == "integer":
            kname = bind_range_var(key, INT_TYPE) if key is not None else "_"
            header = f"for {kname} in 0..<{x_s}"
        elif kind_class == "channel":
            kname = bind_range_var(key, elem_type) if key is not None else "_"
            header = f"for {kname} in {x_s}"
        elif kind_class == "map":
            if val is not None and vgo != "_":
                if key is not None and kgo != "_":
                    kname = bind_range_var(key, key_type)
                    vname = bind_range_var(val, elem_type)
                    header = f"for ({kname}, {vname}) in {x_s}"
                else:
                    vname = bind_range_var(val, elem_type)
                    header = f"for {vname} in {x_s}.values()"
            else:
                if key is not None:
                    kname = bind_range_var(key, key_type)
                    header = f"for {kname} in {x_s}.keys()"
                else:
                    header = f"for _ in {x_s}.keys()"
        else:
            # slice / array / string / unknown
            if val is not None:
                if val is not None and vgo != "_":
                    if key is not None and kgo != "_":
                        kname = bind_range_var(key, key_type or INT_TYPE)
                        vname = bind_range_var(val, elem_type)
                        header = f"for ({kname}, {vname}) in {x_s}"
                    else:
                        vname = bind_range_var(val, elem_type)
                        header = f"for {vname} in {x_s}"
                else:
                    # value blank: key used like key-only
                    if key is not None and kgo != "_":
                        kname = bind_range_var(key, key_type or INT_TYPE)
                        header = f"for {kname} in 0..<{x_s}.length()"
                    else:
                        header = f"for _ in {x_s}"
            else:
                if key is not None and kgo != "_":
                    kname = bind_range_var(key, key_type or INT_TYPE)
                    header = f"for {kname} in 0..<{x_s}.length()"
                else:
                    header = f"for _ in {x_s}"
        self.emit_line(ind, header + " {")
        fc.loops.append({"label": label, "post": None, "scope": loop_scope})
        try:
            lines = self._emit_block(body, loop_scope, fc, ind + 1, new_scope=True)
        finally:
            fc.loops.pop()
        self.out.extend(lines)
        self.emit_line(ind, "}")

    def _classify_range_type(self, x, tx, scope: Scope):
        """Return (class, value_type, key_type)."""
        if tx is not None:
            n = unwrap_paren(tx)
            k = A.kind(n)
            if k == "MapType":
                return "map", n.get("value"), n.get("key")
            if k == "ChanType":
                return "channel", n.get("value"), n.get("value")
            if k == "ArrayType":
                len_node = n.get("len")
                elt = n.get("elt")
                if len_node is None:
                    # slice or string?
                    if A.kind(elt) == "Ident" and elt.get("name") in ("byte",):
                        # []byte vs string: slice; string isn't ArrayType
                        return "slice", elt, INT_TYPE
                    return "slice", elt, INT_TYPE
                return "array", elt, INT_TYPE
            if k == "Ident":
                nm = n.get("name")
                if nm in ("string",):
                    return "string", RUNE_TYPE, INT_TYPE
                if nm in ("int", "integer", "int64", "uint", "int32"):
                    return "integer", None, INT_TYPE
                ti = self.resolve_type_info(n, scope)
                if ti is not None and ti.kind in ("alias", "other"):
                    return self._classify_range_type(x, ti.type_node, scope)
            if k == "SelectorExpr":
                nm = n.get("sel", {}).get("name") if A.kind(n.get("sel")) == "Ident" else None
                if nm == "string":
                    return "string", RUNE_TYPE, INT_TYPE
            if k == "BasicLit":
                return "integer", None, INT_TYPE
        # heuristics based on expression syntax
        if A.kind(x) == "BasicLit":
            return "integer", None, INT_TYPE
        return "slice", None, INT_TYPE

    def _emit_switch(self, st, scope: Scope, fc: FuncCtx, ind: int):
        init = st.get("init")
        tag = st.get("tag")
        body = st.get("body")
        if init is not None:
            sc = Scope(scope)
            self.emit_line(ind, "{")
            self._emit_simple_stmt(init, sc, fc, ind + 1)
            self._emit_when(tag, body, sc, fc, ind + 1)
            self.emit_line(ind, "}")
        else:
            self._emit_when(tag, body, scope, fc, ind)

    def _switch_clause_bodies(self, clauses) -> list[list]:
        """Resolve Go fallthrough by splicing the following clause body."""
        bodies = [list(cl.get("body") or []) for cl in clauses]
        resolved: list[list] = [[] for _ in clauses]
        for i in range(len(clauses) - 1, -1, -1):
            b = bodies[i]
            if b and A.kind(b[-1]) == "BranchStmt" and A.tokstr(b[-1], "tok") == "fallthrough":
                tail = b[:-1]
                if i + 1 < len(clauses):
                    nxt = resolved[i + 1]
                    # isolate declarations of the next case body
                    block = {"lbrace": 0, "list": nxt, "rbrace": 0}
                    resolved[i] = tail + [block]
                else:
                    resolved[i] = tail
            else:
                resolved[i] = b
        return resolved

    def _emit_when(self, tag, body, scope: Scope, fc: FuncCtx, ind: int):
        if tag is not None:
            tag_s = self.emit_expr(tag, scope, ind)
            self.emit_line(ind, f"when {tag_s} is {{")
        else:
            self.emit_line(ind, "when {")
        clauses = [cl for cl in ((body.get("list") or []) if body else []) if A.kind(cl) == "CaseClause"]
        resolved = self._switch_clause_bodies(clauses)
        for idx, cl in enumerate(clauses):
            pats = cl.get("list") or []
            if not pats:
                pat_s = "_"
            else:
                pat_s = " | ".join(self.emit_expr(p, scope, ind) for p in pats)
            self.emit_line(ind + 1, f"{pat_s} => {{")
            saved = self.out
            self.out = []
            sc = Scope(scope)
            self._emit_stmt_list(resolved[idx], sc, fc, ind + 2)
            lines = self.out
            self.out = saved
            self.out.extend(lines)
            self.emit_line(ind + 1, "}")
        self.emit_line(ind, "}")

    def _emit_type_switch(self, st, scope: Scope, fc: FuncCtx, ind: int):
        init = st.get("init")
        assign = st.get("assign")
        body = st.get("body")
        if init is not None:
            sc = Scope(scope)
            self.emit_line(ind, "{")
            self._emit_simple_stmt(init, sc, fc, ind + 1)
            self._emit_type_switch_inner(assign, body, sc, fc, ind + 1)
            self.emit_line(ind, "}")
        else:
            self._emit_type_switch_inner(assign, body, scope, fc, ind)

    def _emit_type_switch_inner(self, assign, body, scope, fc, ind):
        # Extract x and binding name
        bind_go = None
        x_expr = None
        if assign is not None:
            ak = A.kind(assign)
            if ak == "AssignStmt":
                lhs = assign.get("lhs") or []
                if lhs and A.kind(lhs[0]) == "Ident":
                    bind_go = lhs[0].get("name")
                rhs = assign.get("rhs") or []
                if rhs and A.kind(rhs[0]) == "TypeAssertExpr":
                    x_expr = rhs[0].get("x")
            elif ak == "ExprStmt":
                expr = assign.get("x")
                if A.kind(expr) == "TypeAssertExpr":
                    x_expr = expr.get("x")
            elif ak == "TypeAssertExpr":
                x_expr = assign.get("x")
        if x_expr is None:
            raise Unsupported("cannot parse type switch guard")
        x_s = self.emit_expr(x_expr, scope, ind)
        self.emit_line(ind, f"when {x_s} is {{")
        bind_xname = None
        if bind_go and bind_go != "_":
            bind_xname = fc.uniq.fresh(naming.safe_ident(naming.snake(bind_go)))
        for cl in (body.get("list") or []) if body else []:
            if A.kind(cl) != "CaseClause":
                continue
            pats = cl.get("list") or []
            if not pats:
                self.emit_line(ind + 1, f"_ => {{")
                sc = Scope(scope)
                saved = self.out
                self.out = []
                if bind_go and bind_go != "_" and bind_xname:
                    arm_uses = self._node_uses_ident(cl.get("body"), bind_go)
                    sc.define(Binding(go_name=bind_go, xname=bind_xname, type_node=None))
                    if arm_uses:
                        self.emit_line(ind + 2, f"let mutable {bind_xname} = {x_s}")
                self._emit_stmt_list(cl.get("body") or [], sc, fc, ind + 2)
                lines = self.out
                self.out = saved
                self.out.extend(lines)
                self.emit_line(ind + 1, "}")
                continue
            pat_strs = []
            case_type = None
            for p in pats:
                if A.kind(p) == "Ident" and p.get("name") == "nil":
                    pat_strs.append("nil")
                    case_type = None
                elif A.is_ident_name(p, "_"):
                    pat_strs.append("_")
                else:
                    pat_strs.append(self.emit_type(p, scope))
                    if len(pats) == 1:
                        case_type = p
            pat_s = " | ".join(pat_strs)
            arm_uses_bind = False
            if bind_go and bind_go != "_":
                arm_uses_bind = self._node_uses_ident(cl.get("body"), bind_go)
            if bind_xname and pat_s != "_" and arm_uses_bind:
                arm_head = f"{pat_s} as {bind_xname} => {{"
            else:
                arm_head = f"{pat_s} => {{"
            self.emit_line(ind + 1, arm_head)
            sc = Scope(scope)
            if bind_go and bind_go != "_" and bind_xname:
                sc.define(Binding(go_name=bind_go, xname=bind_xname, type_node=case_type))
            saved = self.out
            self.out = []
            self._emit_stmt_list(cl.get("body") or [], sc, fc, ind + 2)
            lines = self.out
            self.out = saved
            self.out.extend(lines)
            self.emit_line(ind + 1, "}")
        self.emit_line(ind, "}")

    def _node_uses_ident(self, node, name: str) -> bool:
        found = False

        def walk(n):
            nonlocal found
            if found:
                return
            if isinstance(n, list):
                for it in n:
                    walk(it)
                return
            if not isinstance(n, dict):
                return
            k = A.kind(n)
            if k == "Ident":
                if n.get("name") == name:
                    found = True
                return
            if k == "SelectorExpr":
                walk(n.get("x"))
                return
            if k == "KeyValueExpr":
                if A.kind(n.get("key")) != "Ident":
                    walk(n.get("key"))
                walk(n.get("value"))
                return
            for v in n.values():
                walk(v)

        walk(node)
        return found

    def _emit_select(self, st, scope: Scope, fc: FuncCtx, ind: int):
        body = st.get("body")
        self.emit_line(ind, "wait race {")
        for cl in (body.get("list") or []) if body else []:
            if A.kind(cl) != "CommClause":
                continue
            comm = cl.get("comm")
            sc = Scope(scope)
            if comm is None:
                head = "_ => {"
            else:
                head = self._select_comm_head(comm, sc, fc, ind + 1)
            self.emit_line(ind + 1, head)
            saved = self.out
            self.out = []
            self._emit_stmt_list(cl.get("body") or [], sc, fc, ind + 2)
            lines = self.out
            self.out = saved
            self.out.extend(lines)
            self.emit_line(ind + 1, "}")
        self.emit_line(ind, "}")

    def _select_comm_head(self, comm, scope: Scope, fc: FuncCtx, ind: int) -> str:
        k = A.kind(comm)
        if k == "SendStmt":
            ch = self.emit_expr(comm.get("chan"), scope, ind, 6)
            if A.kind(comm.get("chan")) in ("BinaryExpr", "UnaryExpr"):
                ch = "(" + ch + ")"
            v = self.emit_expr(comm.get("value"), scope, ind)
            return f"{ch}.send({v}) => {{"
        if k == "ExprStmt":
            x = comm.get("x")
            if A.kind(x) == "SendStmt":
                return self._select_comm_head(x, scope, fc, ind)
            if A.kind(x) == "UnaryExpr" and A.tokstr(x, "op") == "<-":
                ch = self.emit_expr(x.get("x"), scope, ind, 6)
                return f"{ch}.receive() => {{"
        if k == "AssignStmt":
            lhs = comm.get("lhs") or []
            rhs = comm.get("rhs") or []
            recv_chan = None
            if len(rhs) == 1 and A.kind(rhs[0]) == "UnaryExpr" and A.tokstr(rhs[0], "op") == "<-":
                recv_chan = self.emit_expr(rhs[0].get("x"), scope, ind, 6)
            if recv_chan is not None:
                tok = A.tokstr(comm, "tok")
                parts = []
                bind_pairs = []
                for e in lhs:
                    if A.kind(e) != "Ident":
                        parts.append(self.emit_expr(e, scope, ind))
                        bind_pairs.append(None)
                        continue
                    go = e.get("name")
                    if go == "_":
                        parts.append("_")
                        bind_pairs.append(None)
                    else:
                        if tok == ":=":
                            xn = fc.uniq.fresh(naming.safe_ident(naming.snake(go)))
                            scope.define(Binding(go_name=go, xname=xn, type_node=None))
                            parts.append(xn)
                        else:
                            parts.append(self.emit_ident(e, scope))
                        bind_pairs.append((go, parts[-1]))
                if tok == ":=":
                    if len(parts) == 1:
                        return f"let {parts[0]} = {recv_chan}.receive() => {{"
                    return f"let ({', '.join(parts)}) = {recv_chan}.receive() => {{"
                else:
                    if len(parts) == 1:
                        return f"{parts[0]} = {recv_chan}.receive() => {{"
                    return f"({', '.join(parts)}) = {recv_chan}.receive() => {{"
        raise Unsupported(f"unsupported select comm {k}")

    # ------------------------------------------------------------------
    # declarations
    # ------------------------------------------------------------------
    def _emit_local_decl(self, d, scope: Scope, fc: FuncCtx, ind: int):
        if d is None:
            return
        tok = A.tokstr(d)
        if tok == "type":
            for sp in d.get("specs") or []:
                if A.kind(sp) == "TypeSpec":
                    self._emit_type_spec(sp, scope, ind, local=True, fc=fc)
        elif tok == "const":
            self._emit_const_gen(d, scope, ind, local=True, fc=fc)
        elif tok == "var":
            self._emit_var_gen(d, scope, ind, local=True, fc=fc)
        else:
            raise Unsupported(f"local decl {tok}")

    def _emit_local_type_info(self, sp, scope: Scope, fc: FuncCtx) -> TypeInfo:
        go_name = (sp.get("name") or {}).get("name")
        xname = fc.uniq.fresh(naming.snake_kind("type", go_name))
        tnode = sp.get("type")
        ti = TypeInfo(go_name=go_name, xname=xname, exported=False, spec=sp,
                      type_node=tnode, type_params=type_params_list(sp))
        tk = A.kind(tnode)
        if tk == "StructType":
            ti.kind = "struct"
            fields = (tnode.get("fields") or {}).get("list") or []
            funiq = naming.UniqueNames()
            for f in fields:
                names = f.get("names") or []
                typ = f.get("type")
                tag_node = f.get("tag")
                tag = tag_node.get("value") if tag_node else None
                if not names:
                    base = base_type_name(typ) or "Embedded"
                    xn = naming.pascal(base)
                    fi = FieldInfo(go_name=base, xname=xn, type_node=typ,
                                   embedded=True, tag=tag,
                                   exported=base[:1].isupper())
                    ti.fields.append(fi)
                    ti.field_by_go[base] = fi
                else:
                    for nm in names:
                        go = nm.get("name")
                        xn = funiq.fresh(naming.snake_kind("field", go))
                        fi = FieldInfo(go_name=go, xname=xn, type_node=typ,
                                       tag=tag, exported=go[:1].isupper())
                        ti.fields.append(fi)
                        ti.field_by_go[go] = fi
        elif tk == "InterfaceType":
            ti.kind = "interface"
        else:
            ti.kind = "alias" if sp.get("assign") else "other"
        scope.types[go_name] = ti
        return ti

    def _emit_type_spec(self, sp, scope: Scope, ind: int, local: bool = False,
                        fc: FuncCtx | None = None, pkg_export: bool | None = None):
        go_name = (sp.get("name") or {}).get("name")
        if local:
            ti = self._emit_local_type_info(sp, scope, fc)
        else:
            ti = self.pkg.types[go_name]
        tnode = sp.get("type")
        exported = ti.exported if pkg_export is None else pkg_export
        prefix = ("export " if (exported and not local) else "")
        # temp scope with type params
        tp_scope = Scope(scope)
        tparams = type_params_list(sp)
        for tp in tparams:
            tp_scope.types[tp["go_name"]] = naming.safe_ident(naming.pascal(tp["go_name"]))
        tp_clause = self.emit_constraint_clause(
            [{"go_name": tp["go_name"], "node": tp["node"]} for tp in tparams], tp_scope)
        tk = A.kind(tnode)
        if tk == "StructType":
            self.emit_line(ind, f"{prefix}struct {ti.xname}{tp_clause} {{")
            for fi in ti.fields:
                if fi.embedded:
                    ts = self.emit_type(fi.type_node, tp_scope)
                    kw = "export " if fi.exported else "private "
                    tag = (" " + fi.tag) if fi.tag else ""
                    self.emit_line(ind + 1, f"{kw}{ts}{tag},")
                else:
                    ts = self.emit_type(fi.type_node, tp_scope)
                    exp = "export " if fi.exported else ""
                    tag = (" " + fi.tag) if fi.tag else ""
                    self.emit_line(ind + 1, f"{exp}{fi.xname}: {ts}{tag},")
            self.emit_line(ind, "}")
            return
        if tk == "InterfaceType":
            extends = []
            method_lines = []
            for fi in ti.fields:
                if fi.embedded:
                    extends.append(self.emit_type(fi.type_node, tp_scope))
                else:
                    go_m = fi.go_name or ""
                    pre = "" if fi.exported else "private "
                    ft = fi.type_node if A.kind(fi.type_node) == "FuncType" else {
                        "params": None, "results": None}
                    sig = self._emit_interface_full_sig(ft, tp_scope)
                    method_lines.append(f"{pre}function {fi.xname}{sig}")
            head = f"{prefix}interface {ti.xname}{tp_clause}"
            if extends:
                head += " extends " + ", ".join(extends)
            if method_lines:
                self.emit_line(ind, head + " {")
                for ml in method_lines:
                    self.emit_line(ind + 1, ml)
                self.emit_line(ind, "}")
            else:
                self.emit_line(ind, head + " {}")
            return
        # alias / defined type
        rhs = self.emit_type(tnode, tp_scope)
        # constraints interface with union terms
        if tk == "InterfaceType":
            pass
        self.emit_line(ind, f"{prefix}type {ti.xname}{tp_clause} = {rhs}")

    def _emit_interface_full_sig(self, ft, scope: Scope) -> str:
        # params with snake names, results types
        params = []
        pf = ft.get("params")
        if pf:
            for f in pf.get("list") or []:
                names = f.get("names") or []
                typ = f.get("type")
                if A.kind(typ) == "Ellipsis":
                    ts = "[" + self.emit_type(typ.get("elt"), scope) + "]..."
                else:
                    ts = self.emit_type(typ, scope)
                if names:
                    for nm in names:
                        pn = naming.safe_ident(naming.snake(nm.get("name")))
                        params.append(f"{pn}: {ts}")
                else:
                    params.append(ts)
        res = expand_field_types(ft.get("results"))
        sig = "(" + ", ".join(params) + ")"
        if res:
            if len(res) == 1:
                sig += " -> " + self.emit_type(res[0], scope)
            else:
                sig += " -> (" + ", ".join(self.emit_type(t, scope) for t in res) + ")"
        return sig

    def _emit_const_gen(self, d, scope: Scope, ind: int, local: bool = False,
                        fc: FuncCtx | None = None):
        prev_values = None
        prev_type = None
        iota_val = 0
        for sp in d.get("specs") or []:
            if A.kind(sp) != "ValueSpec":
                continue
            names = sp.get("names") or []
            values = sp.get("values") or []
            spec_type = sp.get("type")
            if values:
                expr_list = values
                prev_values = values
                prev_type = spec_type
            else:
                expr_list = prev_values or []
                spec_type = prev_type
            if sp.get("doc"):
                self.emit_comments(sp.get("doc"), ind)
            for i, nm in enumerate(names):
                go = nm.get("name")
                val_node = expr_list[i] if i < len(expr_list) else (
                    expr_list[0] if expr_list else None)
                if local:
                    xn = naming.safe_ident(naming.shouting(go))
                    b = Binding(go_name=go, xname=xn, kind="const")
                    scope.define(b)
                else:
                    xn = self.pkg.decls[go].xname
                if val_node is None:
                    continue
                val_s = self._emit_const_expr(val_node, scope, ind, iota_val)
                tstr = ""
                if spec_type is not None:
                    tstr = ": " + self.emit_type(spec_type, scope)
                if local:
                    self.emit_line(ind, f"const {xn}{tstr} = {val_s}")
                else:
                    exp = "export " if go[:1].isupper() else ""
                    self.emit_line(ind, f"{exp}const {xn}{tstr} = {val_s}")
            iota_val += 1

    def _emit_const_expr(self, node, scope: Scope, ind: int, iota_val: int) -> str:
        old = getattr(self, "_iota_value", None)
        self._iota_value = iota_val
        try:
            return self.emit_const_expr(node, scope, ind)
        finally:
            self._iota_value = old

    def emit_const_expr(self, n, scope: Scope, ind: int) -> str:
        if n is None:
            return ""
        k = A.kind(n)
        if k == "Ident" and n.get("name") == "iota":
            return str(getattr(self, "_iota_value", 0))
        if k == "Ident":
            name = n.get("name")
            if name in ("true", "false", "nil"):
                return name
            b = scope.lookup(name)
            if b is not None:
                return b.xname
            if name in self.pkg.decls:
                return self.pkg.decls[name].xname
            if self.fm.import_by_name.get(name) is not None:
                return self.emit_expr(n, scope, ind)
            if self.fm.dot_imports:
                sym = self.dot_import_symbol(name, "value")
                if sym is not None:
                    return sym
            return naming.safe_ident(naming.snake(name))
        if k == "BasicLit":
            if A.node_kind_of_lit(n) == "STRING":
                return string_literal_to_x(n.get("value", '""'))
            return n.get("value", "")
        if k == "ParenExpr":
            return "(" + self.emit_const_expr(n.get("x"), scope, ind) + ")"
        if k == "UnaryExpr":
            op = A.tokstr(n, "op")
            inner = self.emit_const_expr(n.get("x"), scope, ind)
            if A.kind(n.get("x")) in ("BinaryExpr", "UnaryExpr"):
                inner = "(" + inner + ")"
            if op == "^":
                return "~" + inner
            if op == "!":
                return "not " + inner
            return op + inner
        if k == "BinaryExpr":
            return self._emit_const_binary(n, scope, ind)
        return self.emit_expr(n, scope, ind)

    def _emit_const_binary(self, n, scope, ind, parent_prec=0):
        op = A.tokstr(n, "op")
        x, y = n.get("x"), n.get("y")
        if op == "&&":
            opx = "and"
        elif op == "||":
            opx = "or"
        else:
            opx = op
        left = self._emit_const_binary_or(n.get("x"), scope, ind, 0)
        if A.kind(x) == "BinaryExpr":
            left = "(" + left + ")"
        right = self._emit_const_binary_or(n.get("y"), scope, ind, 0)
        if A.kind(y) == "BinaryExpr":
            right = "(" + right + ")"
        if op == "&^":
            return f"{left} & ~{right}"
        return f"{left} {opx} {right}"

    def _emit_const_binary_or(self, n, scope, ind, prec):
        if A.kind(n) == "BinaryExpr":
            return self._emit_const_binary(n, scope, ind, prec)
        return self.emit_const_expr(n, scope, ind)

    def _emit_var_gen(self, d, scope: Scope, ind: int, local: bool = False,
                      fc: FuncCtx | None = None):
        mutated_vars = set() if local else self.package_mutated_vars()
        for sp in d.get("specs") or []:
            if A.kind(sp) != "ValueSpec":
                continue
            if sp.get("doc"):
                self.emit_comments(sp.get("doc"), ind)
            names = sp.get("names") or []
            if not names:
                continue
            typ = sp.get("type")
            values = sp.get("values") or []
            if local:
                self._emit_local_var_spec(sp, scope, ind, fc)
                continue
            # package-level
            if len(names) == 1:
                go = names[0].get("name")
                xn = self.pkg.decls[go].xname if go in self.pkg.decls else naming.safe_ident(naming.snake(go))
                exp = "export " if go[:1].isupper() else ""
                mut = "mutable " if go in mutated_vars else ""
                if values:
                    val = self._package_var_expr(values[0], scope, ind)
                    tstr = (": " + self.emit_type(typ, scope)) if typ is not None else ""
                    self.emit_line(ind, f"{exp}let {mut}{xn}{tstr} = {val}")
                else:
                    tstr = (": " + self.emit_type(typ, scope)) if typ is not None else ""
                    self.emit_line(ind, f"{exp}let mutable {xn}{tstr}")
            else:
                if values and len(values) == len(names):
                    for nm, valn in zip(names, values):
                        go = nm.get("name")
                        xn = self.pkg.decls[go].xname
                        exp = "export " if go[:1].isupper() else ""
                        mut = "mutable " if go in mutated_vars else ""
                        val = self.emit_expr(valn, scope, ind)
                        tstr = (": " + self.emit_type(typ, scope)) if typ is not None else ""
                        self.emit_line(ind, f"{exp}let {mut}{xn}{tstr} = {val}")
                elif len(values) == 1:
                    comps = []
                    for nm in names:
                        go = nm.get("name")
                        if go == "_":
                            comps.append("_")
                        else:
                            xn = self.pkg.decls[go].xname
                            mut = "mutable " if go in mutated_vars else ""
                            comps.append(mut + xn)
                    val = self.emit_expr(values[0], scope, ind)
                    self.emit_line(ind, f"let ({', '.join(comps)}) = {val}")
                else:
                    for nm in names:
                        go = nm.get("name")
                        xn = self.pkg.decls[go].xname if go in self.pkg.decls else naming.safe_ident(naming.snake(go))
                        exp = "export " if go[:1].isupper() else ""
                        tstr = (": " + self.emit_type(typ, scope)) if typ is not None else ""
                        head = exp + "let mutable " + xn + tstr
                        val = self._package_var_expr(values[0], scope, ind) if values else None
                        if val is not None:
                            self.emit_line(ind, f"{head} = {val}")
                        else:
                            self.emit_line(ind, head)
            continue

    def _package_var_expr(self, node, scope, ind):
        return self.emit_expr(node, scope, ind)

    def _emit_local_var_spec(self, sp, scope: Scope, ind: int, fc: FuncCtx):
        names = sp.get("names") or []
        typ = sp.get("type")
        values = sp.get("values") or []
        # translate RHS before defining bindings (Go scoping)
        val_strs = []
        inferred: list[dict | None] = []
        if len(values) == 1 and len(names) > 1:
            # multi-value RHS
            rhs_node = values[0]
            rhs_s = self.emit_expr(rhs_node, scope, ind)
            ts = self.infer_expr_types(rhs_node, scope)
            for i in range(len(names)):
                inferred.append(ts[i] if i < len(ts) else None)
            comps = []
            for nm in names:
                go = nm.get("name")
                if go == "_":
                    comps.append("_")
                    continue
                xn = fc.uniq.fresh(naming.safe_ident(naming.snake(go)))
                if typ is not None:
                    scope.define(Binding(go_name=go, xname=xn, type_node=typ, mutable=True))
                else:
                    scope.define(Binding(go_name=go, xname=xn, type_node=inferred[len(comps)] if len(comps) < len(inferred) else None, mutable=True))
                comps.append("mutable " + xn)
            self.emit_line(ind, f"let ({', '.join(comps)}) = {rhs_s}")
            return
        if len(values) == len(names) and len(values) > 0:
            for i, (nm, vn) in enumerate(zip(names, values)):
                ts = self.infer_type(vn, scope)
                val_strs.append(self.emit_expr(vn, scope, ind, 0, expected_type=typ or ts))
                inferred.append(ts)
        elif values:
            for i, vn in enumerate(values):
                val_strs.append(self.emit_expr(vn, scope, ind))
                inferred.append(self.infer_type(vn, scope))
        # emit declarations
        if len(names) == 1:
            go = names[0].get("name")
            if go == "_":
                if val_strs:
                    self.emit_line(ind, f"_ = {val_strs[0]}")
                return
            xn = fc.uniq.fresh(naming.safe_ident(naming.snake(go)))
            t = typ if typ is not None else (inferred[0] if inferred else None)
            if val_strs:
                tstr = (": " + self.emit_type(t, scope)) if typ is not None else ""
                self.emit_line(ind, f"let mutable {xn}{tstr} = {val_strs[0]}")
            else:
                tstr = ": " + self.emit_type(t, scope) if t is not None else ""
                zv = self.zero_value(t, scope)
                self.emit_line(ind, f"let mutable {xn}{tstr} = {zv}")
            scope.define(Binding(go_name=go, xname=xn, type_node=t, mutable=True))
            return
        # multiple names with multiple values -> tuple
        if len(values) == len(names) and len(values) > 1:
            comps = []
            infos = []
            for i, nm in enumerate(names):
                go = nm.get("name")
                if go == "_":
                    comps.append("_")
                    infos.append(None)
                    continue
                xn = fc.uniq.fresh(naming.safe_ident(naming.snake(go)))
                comps.append("mutable " + xn)
                t = typ if typ is not None else (inferred[i] if i < len(inferred) else None)
                infos.append((go, xn, t))
            self.emit_line(ind, f"let ({', '.join(comps)}) = ({', '.join(val_strs)})")
            for info in infos:
                if info:
                    scope.define(Binding(go_name=info[0], xname=info[1], type_node=info[2], mutable=True))
            return
        # multiple names, no values -> separate zero declarations
        for nm in names:
            go = nm.get("name")
            if go == "_":
                continue
            xn = fc.uniq.fresh(naming.safe_ident(naming.snake(go)))
            t = typ
            tstr = ": " + self.emit_type(t, scope) if t is not None else ""
            zv = self.zero_value(t, scope)
            self.emit_line(ind, f"let mutable {xn}{tstr} = {zv}")
            scope.define(Binding(go_name=go, xname=xn, type_node=t, mutable=True))

    def _emit_assign(self, st, scope: Scope, fc: FuncCtx, ind: int, local: bool = True):
        lhs = st.get("lhs") or []
        rhs = st.get("rhs") or []
        tok = A.tokstr(st, "tok")
        if tok == ":=":
            self._emit_define(st, lhs, rhs, scope, fc, ind)
            return
        # normal/compound assignment
        if len(lhs) == 1 and len(rhs) == 1:
            l = self.emit_expr(lhs[0], scope, ind)
            if tok in ("&^=",):
                r = self._bitclear_operand(rhs[0], lhs[0], scope, ind)
                self.emit_line(ind, f"{l} &= ~{r}")
                return
            r = self.emit_expr(rhs[0], scope, ind)
            if tok == "=":
                self.emit_line(ind, f"{l} = {r}")
            else:
                self.emit_line(ind, f"{l} {tok} {r}")
            return
        # multi assignment
        lhs_parts = [self.emit_expr(e, scope, ind) for e in lhs]
        if len(rhs) == 1:
            rhs_s = self.emit_expr(rhs[0], scope, ind)
        else:
            rhs_s = "(" + ", ".join(self.emit_expr(r, scope, ind) for r in rhs) + ")"
        if tok == "=":
            self.emit_line(ind, f"({', '.join(lhs_parts)}) = {rhs_s}")
        else:
            raise Unsupported(f"multi compound assignment {tok}")

    def _emit_define(self, st, lhs, rhs, scope: Scope, fc: FuncCtx, ind: int):
        # Special 2-value type assertion or receive; RHS expr printing handled normally
        if len(lhs) == 1 and len(rhs) == 1:
            e = lhs[0]
            if A.kind(e) != "Ident":
                # e.g. `a[i], ok := ...` invalid Go for :=? actually allowed? no lhs existing? ignore
                l = self.emit_expr(e, scope, ind)
                r = self.emit_expr(rhs[0], scope, ind)
                self.emit_line(ind, f"{l} = {r}")
                return
            go = e.get("name")
            if go == "_":
                r = self.emit_expr(rhs[0], scope, ind)
                self.emit_line(ind, f"_ = {r}")
                return
            # check existing in current scope (redeclaration)
            existing = None
            if go in scope.bindings:
                existing = scope.bindings[go]
            r = self.emit_expr(rhs[0], scope, ind)
            if existing is not None:
                self.emit_line(ind, f"{existing.xname} = {r}")
            else:
                desired = naming.safe_ident(naming.snake(go))
                xn = fc.uniq.fresh(desired)
                t = self.infer_type(rhs[0], scope)
                self.emit_line(ind, f"let mutable {xn} = {r}")
                scope.define(Binding(go_name=go, xname=xn, type_node=t, mutable=True))
            return
        # multiple lhs
        # rhs special type assertion try_as
        if len(rhs) == 1:
            rnode = rhs[0]
            if A.kind(rnode) == "TypeAssertExpr":
                inner = self.emit_expr(rnode.get("x"), scope, ind)
                if A.kind(rnode.get("x")) in ("BinaryExpr", "UnaryExpr"):
                    inner = "(" + inner + ")"
                tstr = self.emit_type(rnode.get("type"), scope)
                rhs_s = f"try_as<{tstr}>({inner})"
            else:
                rhs_s = self.emit_expr(rnode, scope, ind)
            rhs_types = self.infer_expr_types(rnode, scope)
            if A.kind(rnode) == "TypeAssertExpr":
                rhs_types = [rnode.get("type"), BOOL_TYPE]
            elif A.kind(rnode) == "UnaryExpr" and A.tokstr(rnode, "op") == "<-":
                chan_t = self.infer_type(rnode.get("x"), scope)
                elem = chan_t.get("value") if chan_t is not None and A.kind(chan_t) == "ChanType" else None
                rhs_types = [elem, BOOL_TYPE]
        else:
            rhs_s = "(" + ", ".join(self.emit_expr(r, scope, ind) for r in rhs) + ")"
            rhs_types = [self.infer_type(r, scope) for r in rhs]
        # Determine existing/new
        new_infos = []
        comps = []
        assignments = []  # (existing_lhs_str, temp_or_component_index)
        has_existing = False
        for i, e in enumerate(lhs):
            if A.kind(e) == "Ident":
                go = e.get("name")
                if go == "_":
                    comps.append("_")
                    new_infos.append(None)
                    continue
                if go in scope.bindings:
                    has_existing = True
                    tmp = fc.uniq.fresh("_tmp")
                    comps.append(tmp)
                    assignments.append((e, tmp))
                    new_infos.append(None)
                    continue
                # new binding
                desired = naming.safe_ident(naming.snake(go))
                xn = fc.uniq.fresh(desired)
                comps.append("mutable " + xn)
                t = rhs_types[i] if i < len(rhs_types) else None
                new_infos.append((go, xn, t))
            else:
                has_existing = True
                tmp = fc.uniq.fresh("_tmp")
                comps.append(tmp)
                assignments.append((e, tmp))
                new_infos.append(None)
        if not has_existing:
            self.emit_line(ind, f"let ({', '.join(comps)}) = {rhs_s}")
            for info in new_infos:
                if info:
                    scope.define(Binding(go_name=info[0], xname=info[1], type_node=info[2], mutable=True))
        elif not any(i is not None for i in new_infos):
            # all existing: plain tuple assignment
            lhs_parts = [self.emit_expr(e, scope, ind) for e in lhs]
            self.emit_line(ind, f"({', '.join(lhs_parts)}) = {rhs_s}")
        else:
            # mixed: let tuple with temps for existing then assign
            self.emit_line(ind, f"let ({', '.join(comps)}) = {rhs_s}")
            for info in new_infos:
                if info:
                    scope.define(Binding(go_name=info[0], xname=info[1], type_node=info[2], mutable=True))
            for e, tmp in assignments:
                l = self.emit_expr(e, scope, ind)
                self.emit_line(ind, f"{l} = {tmp}")

    def _emit_package_gen_decl(self, d, scope: Scope):
        doc = d.get("doc")
        if doc:
            self.emit_comments(doc, 0)
        tok = A.tokstr(d)
        if tok == "type":
            for i, sp in enumerate(d.get("specs") or []):
                if A.kind(sp) == "TypeSpec":
                    if i > 0 and sp.get("doc"):
                        self.emit_comments(sp.get("doc"), 0)
                    self._emit_type_spec(sp, scope, 0, local=False)
        elif tok == "const":
            self._emit_const_gen(d, scope, 0, local=False)
        elif tok == "var":
            self._emit_var_gen(d, scope, 0, local=False)
        elif tok == "import":
            pass
        else:
            raise Unsupported(f"package decl {tok}")

    # ------------------------------------------------------------------
    # file
    # ------------------------------------------------------------------
    def emit_file(self) -> str:
        prefix = self.convert_comment_lines(leading_source_comments(self.fm.source))
        for ln in prefix:
            self.out.append(ln)
        if prefix:
            self.out.append("")
        module_name = self.pkg.name
        # banner comment with output path?
        self.emit_line(0, f"module {module_name}")
        self.out.append("")
        # imports
        if self.fm.imports:
            for imp in self.fm.imports:
                if imp.path == "C":
                    # cgo import: emit as X C binding
                    target = '"C"'
                    alias = imp.xalias or imp.alias or "c"
                    if alias == "_":
                        self.emit_line(0, f"import {target} as _")
                    else:
                        self.emit_line(0, f"import {target} as {naming.safe_ident(naming.snake(alias))}")
                    continue
                line = f"import {imp.xtext}"
                if imp.xalias is not None:
                    line += f" as {imp.xalias}"
                self.emit_line(0, line)
            self.out.append("")
        pkg_scope = Scope(None)
        # emit top-level decls in original order
        for d in self.fm.ast.get("decls") or []:
            dk = A.kind(d)
            if dk == "GenDecl" and A.tokstr(d) == "import":
                continue
            if dk == "GenDecl":
                self._emit_package_gen_decl(d, pkg_scope)
                self.out.append("")
            elif dk == "FuncDecl":
                if d.get("doc"):
                    self.emit_comments(d.get("doc"), 0)
                self._fc = None
                text = self.render_function_decl(d, pkg_scope)
                self.emit_line(0, text)
                self.out.append("")
            else:
                raise Unsupported(f"file decl {dk}")
        # collapse multiple blank lines at end
        while self.out and self.out[-1] == "":
            self.out.pop()
        return "\n".join(self.out) + "\n"
