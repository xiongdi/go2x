// Copyright 2013 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/types2/resolver.x
module types2

import cmd.compile.internal.syntax
import cmp
import fmt
import x.constant
import internal.types.errors as .
import slices
import strconv
import strings
import unicode

// A declInfo describes a package-level const, type, var, or func declaration.
struct DeclInfo {
    file: &Scope,
    version: GoVersion,
    lhs: [&Var],
    vtyp: syntax::Expr,
    init: syntax::Expr,
    inherited: boolean,
    tdecl: &syntax::TypeDecl,
    fdecl: &syntax::FuncDecl,
    deps: {Object: boolean},
}

// DeclInfo.has_initializer reports whether the declared object has an initialization
// expression or function body.
function (d: &DeclInfo).has_initializer() -> boolean {
    return d.init != nil or (d.fdecl != nil and d.fdecl.body != nil)
}

// DeclInfo.add_dep adds obj to the set of objects d's init expression depends on.
function (mutable d: &DeclInfo).add_dep(obj: Object) {
    let mutable m = d.deps
    if m == nil {
        m = ({Object: boolean})::new()
        d.deps = m
    }
    m[obj] = true
}

// Checker.arity checks that the lhs and rhs of a const or var decl
// have a matching number of names and initialization values.
// If inherited is set, the initialization values are from
// another (constant) declaration.
function (mutable check: &Checker).arity(pos: syntax::Pos, names: [&syntax::Name], inits: [syntax::Expr], const_decl: boolean, inherited: boolean) {
    let l = names.length()
    let r = inits.length()
    const CODE = WRONG_ASSIGN_COUNT
    when {
        l < r => {
            let n = inits[l]
            if inherited {
                check.errorf(pos, CODE, "extra init expr at %s", n.pos())
            } else {
                check.errorf(n, CODE, "extra init expr %s", n)
            }
        }
        l > r and (const_decl or r != 1) => {
            let n = names[r]
            check.errorf(n, CODE, "missing init expr for %s", n.value)
        }
    }
}

function validated_import_path(path: string) -> (string, Error) {
    let (s, err) = strconv::unquote(path)
    if err != nil {
        return ("", err)
    }
    if s == "" {
        return ("", fmt::errorf("empty string"))
    }
    const ILLEGAL_CHARS = "!\"#$%&'()*,:;<=>?[\\]^{|}" + "`\uFFFD"
    for r in s {
        if not unicode::is_graphic(r) or unicode::is_space(r) or strings::contains_rune(ILLEGAL_CHARS, r) {
            return (s, fmt::errorf("invalid character %#U", r))
        }
    }
    return (s, nil)
}

// Checker.declare_pkg_obj declares obj in the package scope, records its ident -> obj mapping,
// and updates check.objMap. The object must not be a function or method.
function (mutable check: &Checker).declare_pkg_obj(ident: &syntax::Name, obj: Object, d: &DeclInfo) {
    assert(ident.value == obj.name())
    if ident.value == "init" {
        check.error(ident, INVALID_INIT_DECL, "cannot declare init - must be func")
        return
    }
    if ident.value == "main" and check.pkg.name_field == "main" {
        check.error(ident, INVALID_MAIN_DECL, "cannot declare main - must be func")
        return
    }
    check.declare(check.pkg.scope_field, ident, obj, nopos)
    check.obj_map[obj] = d
    obj.set_order(check.obj_map.length() as uint32)
}

// Checker.filename returns a filename suitable for debugging output.
function (check: &Checker).filename(file_no: integer) -> string {
    let mutable file = check.files_field[file_no]
    {
        let pos = file.pos()
        if pos.is_known() {
            return pos.rel_filename()
        }
    }
    return fmt::sprintf("file[%d]", file_no)
}

function (mutable check: &Checker).import_package(pos: syntax::Pos, path: string, dir: string) -> &Package {
    let key = ImportKey { path: path, dir: dir }
    let mutable imp = check.imp_map[key]
    if imp != nil {
        return imp
    }
    if path == "C" and (check.conf.fake_import_c or check.conf.go115_uses_cx) {
        if check.conf.fake_import_c and check.conf.go115_uses_cx {
            check.error(pos, BAD_IMPORT_PATH, "cannot use FakeImportC and go115UsesCx together")
        }
        imp = new_package("C", "C")
        imp.fake = true
        imp.cx = check.conf.go115_uses_cx
    } else {
        let mutable err: Error = nil
        {
            let importer = check.conf.importer
            if importer == nil {
                err = fmt::errorf("Config.Importer not installed")
            } else {
                {
                    let (importer_from, ok) = try_as<ImporterFrom>(importer)
                    if ok {
                        (imp, err) = importer_from.import_from(path, dir, 0)
                        if imp == nil and err == nil {
                            err = fmt::errorf("Config.Importer.ImportFrom(%s, %s, 0) returned nil but no error", path, dir)
                        }
                    } else {
                        (imp, err) = importer.import(path)
                        if imp == nil and err == nil {
                            err = fmt::errorf("Config.Importer.Import(%s) returned nil but no error", path)
                        }
                    }
                }
            }
        }
        if err == nil and imp != nil and (imp.name_field == "_" or imp.name_field == "") {
            err = fmt::errorf("invalid package name: %q", imp.name_field)
            imp = nil
        }
        if err != nil {
            check.errorf(pos, BROKEN_IMPORT, "could not import %s (%s)", path, err)
            if imp == nil {
                let mutable name = strings::trim_suffix(path, "/")
                {
                    let i = strings::last_index(name, "/")
                    if i >= 0 {
                        name = name[i + 1..]
                    }
                }
                imp = new_package(path, name)
            }
            imp.fake = true
        }
    }
    if imp.complete_field or imp.fake {
        check.imp_map[key] = imp
        if check.pkg_path_map != nil {
            check.mark_imports(imp)
        }
        return imp
    }
    return nil
}

// Checker.collect_objects collects all file and package objects and inserts them
// into their respective scopes. It also performs imports and associates
// methods with receiver base type names.
function (mutable check: &Checker).collect_objects() {
    let mutable pkg = check.pkg
    let mutable pkg_imports = ({&Package: boolean})::new()
    for imp in pkg.imports_field {
        pkg_imports[imp] = true
    }
    struct MethodInfo {
        obj: &Func,
        ptr: boolean,
        recv: &syntax::Name,
    }
    let mutable methods: [MethodInfo] = nil
    let mutable file_scopes = ([&Scope])::with_length(check.files_field.length())
    for (file_no, file) in check.files_field {
        check.environment.version = as_go_version(check.versions[file.pos().file_base()])
        check.record_def(file.pkg_name, nil)
        let mutable file_scope = new_scope(pkg.scope_field, syntax::start_pos(file), syntax::end_pos(file), check.filename(file_no))
        file_scopes[file_no] = file_scope
        check.record_scope(file, file_scope)
        let file_dir = dir(file.pkg_name.pos().rel_filename())
        let mutable first = -1
        let mutable last: &syntax::ConstDecl = nil
        for (index, decl) in file.decl_list {
            {
                let (_, ok) = try_as<&syntax::ConstDecl>(decl)
                if not ok {
                    first = -1
                }
            }
            {
                let s = decl
                when s is type {
                    &syntax::ImportDecl as s => {
                        if s.path == nil or s.path.bad {
                            continue
                        }
                        let (path, err) = validated_import_path(s.path.value)
                        if err != nil {
                            check.errorf(s.path, BAD_IMPORT_PATH, "invalid import path (%s)", err)
                            continue
                        }
                        let imp = check.import_package(s.path.pos(), path, file_dir)
                        if imp == nil {
                            continue
                        }
                        let mutable name = imp.name_field
                        if s.local_pkg_name != nil {
                            name = s.local_pkg_name.value
                            if path == "C" {
                                check.error(s.local_pkg_name, IMPORT_C_RENAMED, "cannot rename import \"C\"")
                                continue
                            }
                        }
                        if name == "init" {
                            check.error(s, INVALID_INIT_DECL, "cannot import package as init - init must be a func")
                            continue
                        }
                        if not pkg_imports[imp] {
                            pkg_imports[imp] = true
                            pkg.imports_field = pkg.imports_field.appending(imp)
                        }
                        let pkg_name = new_pkg_name(s.pos(), pkg, name, imp)
                        if s.local_pkg_name != nil {
                            check.record_def(s.local_pkg_name, pkg_name)
                        } else {
                            check.record_implicit(s, pkg_name)
                        }
                        if imp.fake {
                            check.used_pkg_names[pkg_name] = true
                        }
                        check.imports = check.imports.appending(pkg_name)
                        if name == "." {
                            if check.dot_import_map == nil {
                                check.dot_import_map = ({DotImportKey: &PkgName})::new()
                            }
                            for (name, elem) in imp.scope_field.elems {
                                {
                                    let obj = resolve(name, elem)
                                    if obj != nil and obj.exported() {
                                        {
                                            let alt = file_scope.lookup(name)
                                            if alt != nil {
                                                let mutable err = check.new_error(DUPLICATE_DECL)
                                                err.addf(s.local_pkg_name, "%s redeclared in this block", alt.name())
                                                err.add_alt_decl(alt)
                                                err.report()
                                            } else {
                                                file_scope.insert_inner(name, obj)
                                                check.dot_import_map[DotImportKey { scope: file_scope, name: name }] = pkg_name
                                            }
                                        }
                                    }
                                }
                            }
                        } else {
                            check.declare(file_scope, nil, pkg_name, nopos)
                        }
                    }
                    &syntax::ConstDecl as s => {
                        if first < 0 or s.group == nil or (assert_as<&syntax::ConstDecl>(file.decl_list[index - 1])).group != s.group {
                            first = index
                            last = nil
                        }
                        let iota = constant::make_int64((index - first) as int64)
                        let mutable inherited = true
                        when {
                            s.type != nil or s.values != nil => {
                                last = s
                                inherited = false
                            }
                            last == nil => {
                                last = &syntax::ConstDecl {}
                                inherited = false
                            }
                        }
                        let values = syntax::unpack_list_expr(last.values)
                        for (i, name) in s.name_list {
                            let mutable obj = new_const(name.pos(), pkg, name.value, nil, iota)
                            obj.object.set_export_flag(name.export_flag)
                            let mutable init: syntax::Expr = nil
                            if i < values.length() {
                                init = values[i]
                            }
                            let d = &DeclInfo { file: file_scope, version: check.environment.version, vtyp: last.type, init: init, inherited: inherited }
                            check.declare_pkg_obj(name, obj, d)
                        }
                        check.arity(s.pos(), s.name_list, values, true, inherited)
                    }
                    &syntax::VarDecl as s => {
                        let mutable lhs = ([&Var])::with_length(s.name_list.length())
                        let mutable d1: &DeclInfo = nil
                        {
                            let (_, ok) = try_as<&syntax::ListExpr>(s.values)
                            if not ok {
                                d1 = &DeclInfo { file: file_scope, version: check.environment.version, lhs: lhs, vtyp: s.type, init: s.values }
                            }
                        }
                        let values = syntax::unpack_list_expr(s.values)
                        for (i, name) in s.name_list {
                            let mutable obj = new_var_inner(PACKAGE_VAR, name.pos(), pkg, name.value, nil)
                            obj.object.set_export_flag(name.export_flag)
                            lhs[i] = obj
                            let mutable d = d1
                            if d == nil {
                                let mutable init: syntax::Expr = nil
                                if i < values.length() {
                                    init = values[i]
                                }
                                d = &DeclInfo { file: file_scope, version: check.environment.version, vtyp: s.type, init: init }
                            }
                            check.declare_pkg_obj(name, obj, d)
                        }
                        if s.type == nil or values != nil {
                            check.arity(s.pos(), s.name_list, values, false, false)
                        }
                    }
                    &syntax::TypeDecl as s => {
                        let mutable obj = new_type_name(s.name.pos(), pkg, s.name.value, nil)
                        obj.object.set_export_flag(s.name.export_flag)
                        check.declare_pkg_obj(s.name, obj, &DeclInfo { file: file_scope, version: check.environment.version, tdecl: s })
                    }
                    &syntax::FuncDecl as s => {
                        let name = s.name.value
                        let mutable obj = new_func(s.name.pos(), pkg, name, nil)
                        obj.object.set_export_flag(s.name.export_flag)
                        let mutable tparam0: &syntax::Field = nil
                        if s.t_param_list.length() > 0 {
                            tparam0 = s.t_param_list[0]
                        }
                        if s.recv == nil {
                            let is_package_init = name == "init" and not (check.is_x_file() and s.name.export_flag == syntax::EXPORT_PUBLIC)
                            if is_package_init or (name == "main" and pkg.name_field == "main") {
                                let mutable code = INVALID_INIT_DECL
                                if name == "main" {
                                    code = INVALID_MAIN_DECL
                                }
                                if tparam0 != nil {
                                    check.soft_errorf(tparam0, code, "func %s must have no type parameters", name)
                                }
                                {
                                    let t = s.type
                                    if t.param_list.length() != 0 or t.result_list.length() != 0 {
                                        check.soft_errorf(s.name, code, "func %s must have no arguments and no return values", name)
                                    }
                                }
                            } else {
                                _ = tparam0 != nil and check.verify_versionf(tparam0, go1_18, "type parameter")
                            }
                            if is_package_init {
                                obj.object.parent_field = pkg.scope_field
                                check.record_def(s.name, obj)
                                if s.body == nil {
                                    check.soft_errorf(obj.object.pos_field, MISSING_INIT_BODY, "func init must have a body")
                                }
                            } else {
                                check.declare(pkg.scope_field, s.name, obj, nopos)
                            }
                        } else {
                            let (ptr, base, _) = check.unpack_recv(s.recv.type, false)
                            {
                                let (recv, _) = try_as<&syntax::Name>(base)
                                if recv != nil and name != "_" {
                                    methods = methods.appending(MethodInfo { obj: obj, ptr: ptr, recv: recv })
                                }
                            }
                            _ = tparam0 != nil and check.verify_versionf(tparam0, go1_27, "generic method")
                            check.record_def(s.name, obj)
                        }
                        let info = &DeclInfo { file: file_scope, version: check.environment.version, fdecl: s }
                        check.obj_map[obj] = info
                        obj.object.set_order(check.obj_map.length() as uint32)
                    }
                    _ => {
                        check.errorf(s, INVALID_SYNTAX_TREE, "unknown syntax.Decl node %T", s)
                    }
                }
            }
        }
    }
    for scope in file_scopes {
        for (name, obj) in scope.elems {
            {
                let alt = pkg.scope_field.lookup(name)
                if alt != nil {
                    obj = resolve(name, obj)
                    let mutable err = check.new_error(DUPLICATE_DECL)
                    {
                        let (mutable pkg, ok) = try_as<&PkgName>(obj)
                        if ok {
                            err.addf(alt, "%s already declared through import of %s", alt.name(), pkg.imported())
                            err.add_alt_decl(pkg)
                        } else {
                            err.addf(alt, "%s already declared through dot-import of %s", alt.name(), obj.pkg())
                            err.add_alt_decl(obj)
                        }
                    }
                    err.report()
                }
            }
        }
    }
    if methods == nil {
        return
    }
    check.methods = ({&TypeName: [&Func]})::new()
    for i in 0..<methods.length() {
        let mutable m = &methods[i]
        let (ptr, base) = check.resolve_base_type_name(m.ptr, m.recv)
        if base != nil {
            m.obj.has_ptr_recv_ = ptr
            check.methods[base] = check.methods[base].appending(m.obj)
        }
    }
}

// Checker.sort_objects sorts package-level objects by source-order for reproducible processing
function (mutable check: &Checker).sort_objects() {
    check.obj_list = ([Object])::with_length(check.obj_map.length())
    let mutable i = 0
    for obj in check.obj_map.keys() {
        check.obj_list[i] = obj
        i += 1
    }
    slices::sort_func(check.obj_list, function(a: Object, b: Object) -> integer {
        return cmp::compare(a.order(), b.order())
    })
}

// Checker.unpack_recv unpacks a receiver type expression and returns its components: ptr indicates
// whether rtyp is a pointer receiver, base is the receiver base type expression stripped
// of its type parameters (if any), and tparams are its type parameter names, if any. The
// type parameters are only unpacked if unpackParams is set. For instance, given the rtyp
// *T[A, _]
// ptr is true, base is T, and tparams is [A, _] (assuming unpackParams is set).
// Note that base may not be a *syntax.Name for erroneous programs.
function (mutable check: &Checker).unpack_recv(rtyp: syntax::Expr, unpack_params: boolean) -> (boolean, syntax::Expr, [&syntax::Name]) {
    let mutable ptr: boolean = false
    let mutable base: syntax::Expr = nil
    let mutable tparams: [&syntax::Name] = nil
    base = syntax::unparen(rtyp)
    {
        let (t, _) = try_as<&syntax::Operation>(base)
        if t != nil and t.op == syntax::MUL and t.y == nil {
            ptr = true
            base = syntax::unparen(t.x)
        }
    }
    {
        let (ptyp, _) = try_as<&syntax::IndexExpr>(base)
        if ptyp != nil {
            base = ptyp.x
            if unpack_params {
                for arg in syntax::unpack_list_expr(ptyp.index) {
                    let mutable par: &syntax::Name = nil
                    {
                        let arg = arg
                        when arg is type {
                            &syntax::Name as arg => {
                                par = arg
                            }
                            &syntax::BadExpr => {
                            }
                            nil => {
                                check.error(ptyp, INVALID_SYNTAX_TREE, "parameterized receiver contains nil parameters")
                            }
                            _ => {
                                check.errorf(arg, BAD_DECL, "receiver type parameter %s must be an identifier", arg)
                            }
                        }
                    }
                    if par == nil {
                        par = syntax::new_name(arg.pos(), "_")
                    }
                    tparams = tparams.appending(par)
                }
            }
        }
    }
    return (ptr, base, tparams)
}

// Checker.resolve_base_type_name returns the non-alias base type name for the given name, and whether
// there was a pointer indirection to get to it. The base type name must be declared
// in package scope, and there can be at most one pointer indirection. Traversals
// through generic alias types are not permitted. If no such type name exists, the
// returned base is nil.
function (mutable check: &Checker).resolve_base_type_name(mutable ptr: boolean, mutable name: &syntax::Name) -> (boolean, &TypeName) {
    let mutable seen: {&TypeName: boolean} = nil
    while name != nil {
        let obj = check.pkg.scope_field.lookup(name.value)
        if obj == nil {
            break
        }
        let (tname, _) = try_as<&TypeName>(obj)
        if tname == nil {
            break
        }
        if seen[tname] {
            break
        }
        let tdecl = check.obj_map[tname].tdecl
        if not tdecl.alias {
            return (ptr, tname)
        }
        if tdecl.t_param_list != nil {
            break
        }
        if seen == nil {
            seen = ({&TypeName: boolean})::new()
        }
        seen[tname] = true
        let mutable typ = syntax::unparen(tdecl.type)
        {
            let (pexpr, _) = try_as<&syntax::Operation>(typ)
            if pexpr != nil and pexpr.op == syntax::MUL and pexpr.y == nil {
                if ptr {
                    break
                }
                ptr = true
                typ = syntax::unparen(pexpr.x)
            }
        }
        (name, _) = try_as<&syntax::Name>(typ)
    }
    return (false, nil)
}

// Checker.package_objects typechecks all package objects, but not function bodies.
function (mutable check: &Checker).package_objects() {
    for obj in check.obj_list {
        {
            let (obj, _) = try_as<&TypeName>(obj)
            if obj != nil and obj.object.typ != nil {
                check.collect_methods(obj)
            }
        }
    }
    if false {
        for obj in check.obj_list {
            check.obj_decl(obj)
        }
    } else {
        let mutable alias_list: [&TypeName] = nil
        let mutable others_list: [Object] = nil
        for obj in check.obj_list {
            {
                let (tname, _) = try_as<&TypeName>(obj)
                if tname != nil {
                    if check.obj_map[tname].tdecl.alias {
                        alias_list = alias_list.appending(tname)
                    } else {
                        check.obj_decl(obj)
                    }
                } else {
                    others_list = others_list.appending(obj)
                }
            }
        }
        for obj in alias_list {
            check.obj_decl(obj)
        }
        for obj in others_list {
            check.obj_decl(obj)
        }
    }
    check.methods = nil
}

// Checker.unused_imports checks for unused imports.
function (mutable check: &Checker).unused_imports() {
    if check.conf.ignore_func_bodies {
        return
    }
    let mutable skipped_bases: {&syntax::PosBase: boolean} = nil
    for f in check.files_field {
        if f.has_skipped_targets {
            if skipped_bases == nil {
                skipped_bases = ({&syntax::PosBase: boolean})::new()
            }
            skipped_bases[f.pos().base()] = true
        }
    }
    for obj in check.imports {
        if obj.object.name_field != "_" and not check.used_pkg_names[obj] {
            if skipped_bases != nil and skipped_bases[obj.object.pos_field.base()] {
                continue
            }
            check.error_unused_pkg(obj)
        }
    }
}

function (mutable check: &Checker).error_unused_pkg(obj: &PkgName) {
    let path = obj.imported_field.path_field
    let mutable elem = path
    {
        let i = strings::last_index(elem, "/")
        if i >= 0 {
            elem = elem[i + 1..]
        }
    }
    if obj.object.name_field == "" or obj.object.name_field == "." or obj.object.name_field == elem {
        check.soft_errorf(obj, UNUSED_IMPORT, "%q imported and not used", path)
    } else {
        check.soft_errorf(obj, UNUSED_IMPORT, "%q imported as %s and not used", path, obj.object.name_field)
    }
}

// dir makes a good-faith attempt to return the directory
// portion of path. If path is empty, the result is ".".
// (Per the go/build package dependency tests, we cannot import
// path/filepath and simply use filepath.Dir.)
function dir(path: string) -> string {
    {
        let i = strings::last_index_any(path, "/\\")
        if i > 0 {
            return path[..<i]
        }
    }
    return "."
}
