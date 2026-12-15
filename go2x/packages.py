"""Project / package discovery, AST loading, and exported symbol metadata."""

from __future__ import annotations

import json
import os
import re
import subprocess
from dataclasses import dataclass, field
from pathlib import Path

from . import astnodes as A
from . import naming

ROOT = Path(__file__).resolve().parent.parent
ASTJSON = ROOT / "astjson.exe"

_ast_cache: dict[str, dict] = {}


def parse_go_file(path: str | Path) -> dict:
    p = str(Path(path).resolve())
    if p in _ast_cache:
        return _ast_cache[p]
    proc = subprocess.run(
        [str(ASTJSON), p], capture_output=True, text=True, encoding="utf-8",
    )
    if proc.returncode != 0:
        raise RuntimeError(f"astjson failed for {path}: {proc.stderr.strip()}")
    try:
        data = json.loads(proc.stdout)
    except json.JSONDecodeError as e:
        raise RuntimeError(f"astjson returned invalid JSON for {path}: {e}")
    _ast_cache[p] = data
    return data


def read_text(path: str | Path) -> str:
    return Path(path).read_text(encoding="utf-8", errors="surrogateescape")


def rename_path_segment(seg: str) -> str:
    if seg == "go":
        return "x"
    if seg == "gofmt":
        return "xfmt"
    if seg == "go.mod":
        return "x.mod"
    if seg == "go.sum":
        return "x.sum"
    if seg == "go.work":
        return "x.work"
    return seg


def rename_rel_path(rel: str) -> str:
    parts = rel.replace("\\", "/").split("/")
    out = []
    for i, p in enumerate(parts):
        q = rename_path_segment(p)
        if i == len(parts) - 1 and q.endswith(".go"):
            q = q[:-3] + ".x"
        out.append(q)
    return "/".join(out)


def rewrite_import_path(path: str, module_path: str | None = None) -> str:
    if path == "C":
        return path
    if module_path and (path == module_path or path.startswith(module_path + "/")):
        rest = path[len(module_path):].lstrip("/")
        if not rest:
            return module_path
        parts = rest.split("/")
        parts = [rename_path_segment(p) for p in parts]
        # source file directories renamed go/gofmt too
        return module_path + "/" + "/".join(parts)
    parts = path.split("/")
    if parts and parts[0] == "go":
        parts[0] = "x"
    elif len(parts) >= 2 and parts[0] == "cmd" and parts[1] in ("go", "gofmt"):
        parts[1] = "x" if parts[1] == "go" else "xfmt"
    elif parts and parts[0] == "gofmt":
        parts[0] = "xfmt"
    # Go standard tool paths under cmd/go, cmd/gofmt
    return "/".join(parts)


def x_import_text(xpath: str) -> str:
    if xpath == "C":
        return '"C"'
    parts = xpath.split("/")
    if "." in parts[0]:
        return '"' + xpath.replace("\\", "/") + '"'
    return ".".join(parts)


def go_unquote(s: str) -> str:
    # Go string literal from BasicLit.Value; handle interpreted and raw.
    if len(s) >= 2 and s[0] == '"' and s[-1] == '"':
        try:
            return json.loads(s)
        except Exception:
            return s[1:-1]
    if len(s) >= 2 and s[0] == "`" and s[-1] == "`":
        return s[1:-1]
    try:
        return json.loads('"' + s + '"')
    except Exception:
        return s


@dataclass
class FieldInfo:
    go_name: str | None
    xname: str
    type_node: dict | None
    embedded: bool = False
    tag: str | None = None
    exported: bool = False
    go_field_names: list[str] = field(default_factory=list)


@dataclass
class MethodInfo:
    go_name: str
    xname: str
    type_node: dict | None
    func_decl: dict | None = None
    recv_ptr: bool = False
    receiver_go_type: str | None = None


@dataclass
class TypeInfo:
    go_name: str
    xname: str
    exported: bool
    spec: dict
    type_node: dict
    kind: str = "other"  # struct/interface/alias/other
    type_params: list[dict] = field(default_factory=list)
    fields: list[FieldInfo] = field(default_factory=list)
    field_by_go: dict[str, FieldInfo] = field(default_factory=dict)
    methods: dict[str, MethodInfo] = field(default_factory=dict)
    method_list: list[MethodInfo] = field(default_factory=list)


@dataclass
class DeclInfo:
    go_name: str
    xname: str
    exported: bool
    kind: str  # func/var/const/type
    node: dict | None = None
    spec: dict | None = None
    type_node: dict | None = None


class PackageModel:
    """All information known about one Go/X package."""

    def __init__(self, pkg_name: str, dir_path: str | None = None,
                 module_path: str | None = None):
        self.name = pkg_name
        self.xname = pkg_name
        self.dir = dir_path
        self.module_path = module_path
        self.files: list[FileModel] = []
        self.types: dict[str, TypeInfo] = {}
        self.decls: dict[str, DeclInfo] = {}
        self.reserved_names: set[str] = set()
        self.collision_fields: set[str] = set()
        self.imports_used: dict[str, ImportedPackage] = {}
        self._names_allocated = False

    def add_file(self, fm: "FileModel"):
        self.files.append(fm)


class Environment:
    def __init__(self, xroot: str | None = None, module_path: str | None = None):
        default_xroot = os.environ.get("XROOT") or "C:/Users/ixion/workspace/x-lang"
        if not Path(default_xroot).exists() and Path("/c/Users/ixion/workspace/x-lang").exists():
            default_xroot = "/c/Users/ixion/workspace/x-lang"
        self.xroot = Path(xroot or default_xroot)
        self.module_path = module_path
        self.package_models: dict[str, PackageModel] = {}
        self._x_scan_cache: dict[str, "XPackageSymbols"] = {}

    def std_dir(self, xpath: str) -> Path:
        return self.xroot / "src" / xpath

    def scan_x_package(self, xpath: str) -> "XPackageSymbols":
        if xpath in self._x_scan_cache:
            return self._x_scan_cache[xpath]
        d = self.std_dir(xpath)
        syms = XPackageSymbols(xpath=xpath)
        if d.is_dir():
            for p in sorted(d.glob("*.x")):
                if p.name.endswith("_test.x"):
                    continue
                try:
                    text = p.read_text(encoding="utf-8", errors="replace")
                except OSError:
                    continue
                syms.scan_text(text)
        syms.finish()
        self._x_scan_cache[xpath] = syms
        return syms


@dataclass
class XPackageSymbols:
    xpath: str
    module_name: str | None = None
    module_counts: dict[str, int] = field(default_factory=dict)
    types: set[str] = field(default_factory=set)
    structs: set[str] = field(default_factory=set)
    struct_fields: dict[str, list[str]] = field(default_factory=dict)
    funcs: set[str] = field(default_factory=set)
    vars: set[str] = field(default_factory=set)
    consts: set[str] = field(default_factory=set)

    def scan_text(self, text: str):
        seen_module = False
        cur_struct: str | None = None
        for line in text.splitlines():
            if cur_struct is not None:
                if line.startswith("}"):
                    cur_struct = None
                    continue
                st = line.strip()
                if not st or st.startswith("//"):
                    continue
                body = st.rstrip(",")
                # strip struct tag
                if "`" in body:
                    body = body.split("`", 1)[0].strip()
                if ":" in body:
                    left = body.split(":", 1)[0].strip()
                    for kw in ("export ", "private "):
                        if left.startswith(kw):
                            left = left[len(kw):]
                    fname = left.split()[0] if left else ""
                else:
                    left = body
                    for kw in ("export ", "private "):
                        if left.startswith(kw):
                            left = left[len(kw):]
                    left = left.lstrip("&").strip()
                    fname = left.split("::")[-1].split(".")[-1].strip()
                if fname:
                    self.struct_fields.setdefault(cur_struct, []).append(fname)
                continue
            if not seen_module:
                m = re.match(r"^module\s+([A-Za-z_]\w*)", line)
                if m:
                    seen_module = True
                    mod = m.group(1)
                    self.module_counts[mod] = self.module_counts.get(mod, 0) + 1
                    continue
            m = re.match(r"^export\s+const\s+([A-Za-z_]\w*)", line)
            if m:
                self.consts.add(m.group(1))
                continue
            m = re.match(r"^export\s+let\s+(?:mutable\s+)?([A-Za-z_]\w*)", line)
            if m:
                self.vars.add(m.group(1))
                continue
            m = re.match(r"^export\s+function\s+([A-Za-z_]\w*)", line)
            if m:
                self.funcs.add(m.group(1))
                continue
            m = re.match(r"^export\s+struct\s+([A-Za-z_]\w*)", line)
            if m:
                self.types.add(m.group(1))
                self.structs.add(m.group(1))
                self.struct_fields.setdefault(m.group(1), [])
                cur_struct = m.group(1)
                continue
            m = re.match(r"^export\s+(?:type|interface)\s+([A-Za-z_]\w*)", line)
            if m:
                self.types.add(m.group(1))
                continue

    def finish(self):
        base = self.xpath.rsplit("/", 1)[-1]
        base = re.sub(r"^v\d+$", "", base) or base
        if base in self.module_counts:
            self.module_name = base
        else:
            candidates = [(cnt, mod) for mod, cnt in self.module_counts.items() if mod != "main"]
            if candidates:
                candidates.sort(key=lambda x: (-x[0], x[1]))
                self.module_name = candidates[0][1]
            elif self.module_counts:
                self.module_name = sorted(self.module_counts.items(), key=lambda x: (-x[1], x[0]))[0][0]
            else:
                self.module_name = base


@dataclass
class ImportSpec:
    alias: str | None  # explicit Go alias or None
    path: str          # original Go import path
    xpath: str         # rewritten X import path
    xtext: str         # rendered in import declaration (quoted/unquoted)
    binding: str       # Go identifier used to refer to the package
    xalias: str | None  # explicit X alias to emit (None -> default)
    pkg: PackageModel | None = None
    xsyms: XPackageSymbols | None = None
    dot: bool = False
    blank: bool = False


@dataclass
class FileModel:
    src_path: str
    rel_path: str
    ast: dict
    source: str
    pkg: PackageModel
    imports: list[ImportSpec] = field(default_factory=list)
    import_by_name: dict[str, ImportSpec] = field(default_factory=dict)
    dot_imports: list[ImportSpec] = field(default_factory=list)


def iter_decls(ast_file: dict):
    for d in ast_file.get("decls") or []:
        yield d


def collect_package_models(src_root: Path, env: Environment,
                           only_dir: str | None = None) -> dict[str, PackageModel]:
    """Parse all non-testdata .go files under src_root (or a single dir)."""
    src_root = Path(src_root)
    # Find go.mod/module path
    mod_path = env.module_path
    if mod_path is None:
        gm = src_root / "go.mod"
        if gm.is_file():
            for line in gm.read_text(encoding="utf-8", errors="replace").splitlines():
                m = re.match(r"\s*module\s+(\S+)", line)
                if m:
                    mod_path = m.group(1)
                    break
            env.module_path = mod_path
    files: list[tuple[Path, str]] = []
    if only_dir is not None:
        base = src_root / only_dir
        if base.is_file():
            files = [(base, base.name)]
        else:
            for p in sorted(base.glob("*.go")):
                if p.name.startswith("."):
                    continue
                files.append((p, p.name))
    else:
        for dirpath, dirnames, filenames in os.walk(src_root):
            rel_dir = os.path.relpath(dirpath, src_root).replace("\\", "/")
            parts = [] if rel_dir == "." else rel_dir.split("/")
            dirnames[:] = sorted(
                d for d in dirnames
                if d not in (".git", "testdata", "vendor", "node_modules")
                and not d.startswith(".")
            )
            for fn in sorted(filenames):
                if not fn.endswith(".go") or fn.startswith("."):
                    continue
                rel = fn if not parts else "/".join(parts + [fn])
                files.append((Path(dirpath) / fn, rel))

    models: dict[str, PackageModel] = {}  # key: rel_dir + "\0" + pkgname
    dir_models: dict[str, PackageModel] = {}

    # First load file models grouped by directory/package name
    for path, rel in files:
        try:
            ast_file = parse_go_file(path)
        except Exception as e:
            print(f"warning: cannot parse {path}: {e}")
            continue
        pkg_name = (ast_file.get("name") or {}).get("name", "main")
        # Strip _test external package handling? Keep separate PackageModel if package name differs.
        rel_dir = os.path.dirname(rel).replace("\\", "/")
        key = rel_dir + "\0" + pkg_name
        if key not in models:
            d = str(src_root / rel_dir) if rel_dir else str(src_root)
            pm = PackageModel(pkg_name, dir_path=d,
                              module_path=(mod_path + "/" + rel_dir.replace("/", ".")) if False else mod_path)
            models[key] = pm
        pm = models[key]
        source = read_text(path)
        fm = FileModel(src_path=str(path), rel_path=rel, ast=ast_file,
                       source=source, pkg=pm)
        pm.add_file(fm)

    # Determine import path for each model
    for key, pm in models.items():
        rel_dir = key.split("\0", 1)[0]
        if mod_path:
            pm.import_path = mod_path if not rel_dir else mod_path + "/" + rel_dir
        else:
            pm.import_path = rel_dir.split("/")[-1] if rel_dir else pm.name

    # Register in env by import path: primary package first, not external
    # test package or build-ignored generator main packages.
    def _model_priority(item):
        key, pm = item
        is_aux = 1 if (pm.name == "main" or pm.name.endswith("_test")) else 0
        return (is_aux, key)

    for key, pm in sorted(models.items(), key=_model_priority):
        ip = getattr(pm, "import_path", pm.name)
        if ip not in env.package_models:
            env.package_models[ip] = pm

    # Analyze declarations in each model
    for pm in models.values():
        analyze_package(pm)

    # Resolve imports for all files
    for pm in models.values():
        for fm in pm.files:
            resolve_file_imports(fm, env)

    return models


def receiver_base_type(recv_field_list) -> tuple[str | None, bool]:
    if not recv_field_list:
        return None, False
    lst = recv_field_list.get("list") or []
    if not lst:
        return None, False
    f = lst[0]
    return base_type_name(f.get("type")), is_pointer_type(f.get("type"))


def is_pointer_type(n) -> bool:
    k = A.kind(n)
    if k == "StarExpr":
        return True
    if k == "ParenExpr":
        return is_pointer_type(n.get("x"))
    return False


def base_type_name(n) -> str | None:
    k = A.kind(n)
    if k == "Ident":
        return n.get("name")
    if k == "StarExpr":
        return base_type_name(n.get("x"))
    if k == "ParenExpr":
        return base_type_name(n.get("x"))
    if k == "SelectorExpr":
        sel = n.get("sel")
        return sel.get("name") if A.kind(sel) == "Ident" else None
    if k in ("IndexExpr", "IndexListExpr"):
        return base_type_name(n.get("x"))
    return None


def type_params_list(spec_or_decl) -> list[dict]:
    lst = spec_or_decl.get("type_params") if spec_or_decl else None
    if not lst:
        return []
    out = []
    for f in lst.get("list") or []:
        names = f.get("names") or []
        typ = f.get("type")
        for nm in names:
            out.append({"go_name": nm.get("name"), "node": typ})
    return out


def analyze_package(pm: PackageModel):
    # ---- collect raw declarations ----
    types_raw: dict[str, tuple[dict, dict]] = {}  # spec, type_node
    funcs_raw: dict[str, tuple[dict]] = {}
    vars_raw: dict[str, dict] = {}
    consts_raw: dict[str, dict] = {}
    methods_raw: list[tuple[str, dict]] = []

    for fm in pm.files:
        for d in iter_decls(fm.ast):
            dk = A.kind(d)
            if dk == "FuncDecl":
                name = (d.get("name") or {}).get("name")
                if not name:
                    continue
                recv = d.get("recv")
                if recv and (recv.get("list") or []):
                    base, ptr = receiver_base_type(recv)
                    if base:
                        methods_raw.append((base, d))
                else:
                    funcs_raw[name] = d
            elif dk == "GenDecl":
                tok = A.tokstr(d)
                for sp in d.get("specs") or []:
                    sk = A.kind(sp)
                    if tok == "type" and sk == "TypeSpec":
                        nm = (sp.get("name") or {}).get("name")
                        if nm:
                            types_raw[nm] = (sp, sp.get("type"))
                    elif tok == "var" and sk == "ValueSpec":
                        for nmn in sp.get("names") or []:
                            nm = nmn.get("name")
                            if nm:
                                vars_raw[nm] = sp
                    elif tok == "const" and sk == "ValueSpec":
                        for nmn in sp.get("names") or []:
                            nm = nmn.get("name")
                            if nm:
                                consts_raw[nm] = sp

    # ---- allocate package-level names ----
    uniq = naming.UniqueNames()
    # types first
    for go_name in sorted(types_raw, key=lambda s: (not s[:1].isupper(), s)):
        xname = uniq.fresh(naming.snake_kind("type", go_name))
        spec, tnode = types_raw[go_name]
        ti = TypeInfo(go_name=go_name, xname=xname,
                      exported=go_name[:1].isupper(), spec=spec,
                      type_node=tnode, type_params=type_params_list(spec))
        tk = A.kind(tnode)
        if tk == "StructType":
            ti.kind = "struct"
        elif tk == "InterfaceType":
            ti.kind = "interface"
        else:
            ti.kind = "alias" if spec.get("assign") else "other"
        pm.types[go_name] = ti
        pm.decls[go_name] = DeclInfo(go_name, xname, ti.exported, "type",
                                     spec=spec, type_node=tnode)

    # package functions
    for go_name in sorted(funcs_raw, key=lambda s: (not s[:1].isupper(), s)):
        xname = uniq.fresh(naming.snake_kind("func", go_name))
        d = funcs_raw[go_name]
        pm.decls[go_name] = DeclInfo(go_name, xname, go_name[:1].isupper(),
                                     "func", node=d)
    # vars
    for go_name in sorted(vars_raw, key=lambda s: (not s[:1].isupper(), s)):
        xname = uniq.fresh(naming.snake_kind("var", go_name))
        sp = vars_raw[go_name]
        pm.decls[go_name] = DeclInfo(go_name, xname, go_name[:1].isupper(),
                                     "var", spec=sp, type_node=sp.get("type"))
    # consts
    for go_name in sorted(consts_raw, key=lambda s: (not s[:1].isupper(), s)):
        xname = uniq.fresh(naming.snake_kind("const", go_name))
        sp = consts_raw[go_name]
        pm.decls[go_name] = DeclInfo(go_name, xname, go_name[:1].isupper(),
                                     "const", spec=sp, type_node=sp.get("type"))

    # ---- methods ----
    # Group methods by receiver type, allocate unique method names per type
    for base, d in methods_raw:
        ti = pm.types.get(base)
        if ti is None:
            continue
        # type params on receiver? methods inherit receiver's type params
        if ti.kind != "struct" and ti.kind != "interface" and ti.kind != "other":
            pass
        mname = (d.get("name") or {}).get("name")
        if not mname:
            continue
        recv_list = (d.get("recv") or {}).get("list") or []
        ptr = False
        if recv_list:
            ptr = is_pointer_type(recv_list[0].get("type"))
        mi = MethodInfo(go_name=mname, xname="", type_node=None,
                        func_decl=d, recv_ptr=ptr, receiver_go_type=base)
        ti.methods[mname] = mi
        ti.method_list.append(mi)

    for ti in pm.types.values():
        muniq = naming.UniqueNames()
        # exported methods first for stable clean names
        for m in sorted(ti.method_list, key=lambda m: (not m.go_name[:1].isupper(), m.go_name)):
            m.xname = muniq.fresh(naming.snake_kind("method", m.go_name))
            # result type node for inference
            ft = (m.func_decl or {}).get("type")
            if ft:
                res = ft.get("results")
                if res:
                    rl = res.get("list") or []
                    if len(rl) == 1:
                        m.type_node = rl[0].get("type")

        # fields for structs
        if ti.kind == "struct":
            fields = (ti.type_node.get("fields") or {}).get("list") or []
            expand: list[dict] = []
            for f in fields:
                names = f.get("names") or []
                typ = f.get("type")
                tag_node = f.get("tag")
                tag = tag_node.get("value") if tag_node else None
                if not names:
                    base = base_type_name(typ) or "_embedded"
                    exported = bool(base[:1].isupper())
                    xname = naming.pascal(base) if base else "Embedded"
                    expand.append({"names": [{"name": base or "Embedded", "embedded": True}],
                                   "type": typ, "tag": tag, "exported": exported,
                                   "embedded": True, "base": base})
                else:
                    for nm in names:
                        go = nm.get("name")
                        expand.append({"names": [nm], "type": typ, "tag": tag,
                                       "exported": bool(go[:1].isupper()),
                                       "embedded": False, "base": go})
            # field names
            method_names = {m.xname for m in ti.method_list}
            funiq = naming.UniqueNames(method_names)
            # also avoid type's own reserved top names? fields are type-scoped
            for e in expand:
                go = e["names"][0]["name"]
                if e["embedded"]:
                    desired = naming.pascal(e["base"])
                    xname = funiq.fresh(desired) if desired in funiq.used else desired
                    # embedded fields keep Pascal; if collision, suffix
                    funiq.reserve(xname)
                else:
                    desired = naming.snake_kind("field", go)
                    if desired in method_names:
                        desired = desired + "_field"
                        pm.collision_fields.add(naming.snake(go))
                    xname = funiq.fresh(desired)
                fi = FieldInfo(go_name=go, xname=xname, type_node=e["type"],
                               embedded=e["embedded"], tag=e["tag"],
                               exported=e["exported"], go_field_names=[go])
                ti.fields.append(fi)
                ti.field_by_go[go] = fi

        elif ti.kind == "interface":
            methods = (ti.type_node.get("methods") or {}).get("list") or []
            muniq = naming.UniqueNames()
            for f in methods:
                names = f.get("names") or []
                typ = f.get("type")
                if not names:
                    # embedded interface: store FieldInfo embedded with xname=""
                    base = base_type_name(typ) or "_"
                    fi = FieldInfo(go_name=base, xname="", type_node=typ,
                                   embedded=True, exported=base[:1].isupper())
                    ti.fields.append(fi)
                    ti.field_by_go[base] = fi
                    continue
                for nm in names:
                    go = nm.get("name")
                    xname = muniq.fresh(naming.snake_kind("method", go))
                    mi = MethodInfo(go_name=go, xname=xname, type_node=None,
                                    func_decl=None)
                    ft = typ
                    if A.kind(ft) == "FuncType":
                        res = ft.get("results")
                        if res:
                            rl = res.get("list") or []
                            if len(rl) == 1:
                                mi.type_node = rl[0].get("type")
                    ti.methods[go] = mi
                    ti.method_list.append(mi)
                    fi = FieldInfo(go_name=go, xname=xname, type_node=typ,
                                   exported=go[:1].isupper())
                    ti.fields.append(fi)
                    ti.field_by_go[go] = fi

    pm.reserved_names = set(uniq.used)


def resolve_file_imports(fm: FileModel, env: Environment):
    pkg = fm.pkg
    module_path = env.module_path or pkg.module_path
    for d in iter_decls(fm.ast):
        if A.kind(d) != "GenDecl" or A.tokstr(d) != "import":
            continue
        for sp in d.get("specs") or []:
            if A.kind(sp) != "ImportSpec":
                continue
            pnode = sp.get("path") or {}
            orig = go_unquote(pnode.get("value", '""'))
            xpath = rewrite_import_path(orig, module_path)
            alias_node = sp.get("name")
            alias = alias_node.get("name") if A.kind(alias_node) == "Ident" else None
            xtext = x_import_text(xpath)
            blank = alias == "_"
            dot = alias == "."
            local_pkg = env.package_models.get(orig)
            xsyms = None
            if local_pkg is None and not blank:
                # standard library / X std dir
                scan_path = orig
                if scan_path.startswith("go/"):
                    scan_path = "x/" + scan_path[3:]
                xsyms = env.scan_x_package(scan_path)
            if local_pkg is not None:
                declared = local_pkg.name
            elif xsyms is not None and xsyms.module_name:
                declared = xsyms.module_name
            else:
                declared = naming.module_alias(orig)
                if declared.startswith("go_") and orig.startswith("go/"):
                    declared = declared[3:]
            if alias and not blank and not dot:
                binding = alias
                xalias = naming.safe_ident(naming.snake(alias)) if alias != "_" else "_"
            else:
                binding = declared
                xalias = None
                if dot:
                    xalias = "."
                elif blank:
                    xalias = "_"
            # If blank import, binding unused but keep spec.
            imp = ImportSpec(alias=alias, path=orig, xpath=xpath, xtext=xtext,
                             binding=binding, xalias=xalias, pkg=local_pkg,
                             xsyms=xsyms, dot=dot, blank=blank)
            fm.imports.append(imp)
            if not blank and not dot:
                fm.import_by_name[binding] = imp
            if dot:
                fm.dot_imports.append(imp)
            pkg.imports_used[binding] = imp
    # explicitly referenced imports without selector? Go compiler tracks usages; all ours via selectors
