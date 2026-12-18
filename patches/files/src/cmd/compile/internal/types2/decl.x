// Copyright 2014 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/types2/decl.x
module types2

import cmd.compile.internal.syntax
import fmt
import x.constant
import internal.types.errors as .
import slices

function (mutable check: &Checker).declare(mutable scope: &Scope, id: &syntax::Name, obj: Object, pos: syntax::Pos) {
    if obj.name() != "_" {
        {
            let alt = scope.insert(obj)
            if alt != nil {
                let mutable err = check.new_error(DUPLICATE_DECL)
                err.addf(obj, "%s redeclared in this block", obj.name())
                err.add_alt_decl(alt)
                err.report()
                return
            }
        }
        obj.set_scope_pos(pos)
    }
    if id != nil {
        check.record_def(id, obj)
    }
}

// path_string returns a string of the form a->b-> ... ->g for a path [a, b, ... g].
function path_string(path: [Object]) -> string {
    let mutable s: string = ""
    for (i, p) in path {
        if i > 0 {
            s += "->"
        }
        s += p.name()
    }
    return s
}

// Checker.obj_decl type-checks the declaration of obj in its respective (file) environment.
function (mutable check: &Checker).obj_decl(obj: Object) {
    if TRACE_POS {
        check.push_pos(obj.pos())
        defer function() {
            {
                let p = recover()
                if p != nil {
                    panic(p)
                }
            }
            check.pop_pos()
        }()
    }
    if check.conf.trace and obj.type() == nil {
        if check.indent == 0 {
            fmt::println()
        }
        check.trace(obj.pos(), "-- checking %s (objPath = %s)", obj, path_string(check.obj_path))
        check.indent += 1
        defer function() {
            check.indent -= 1
            check.trace(obj.pos(), "=> %s", obj)
        }()
    }
    {
        let (_, ok) = check.obj_path_idx[obj]
        if ok {
            when obj is type {
                &Const, &Var as obj => {
                    if not check.valid_cycle(obj) or obj.type() == nil {
                        obj.set_type(typ[INVALID])
                    }
                }
                &TypeName as obj => {
                    if not check.valid_cycle(obj) {
                        obj.object.set_type(typ[INVALID])
                    }
                }
                &Func as obj => {
                    if not check.valid_cycle(obj) {
                    }
                }
                _ => {
                    panic("unreachable")
                }
            }
            assert(obj.type() != nil)
            return
        }
    }
    if obj.type() != nil {
        return
    }
    check.push(obj)
    defer check.pop()
    let (d, ok) = check.obj_map[obj]
    assert(ok)
    defer function(env: Environment) {
        check.environment = env
    }(check.environment)
    check.environment = Environment { scope: d.file, version: d.version }
    when obj is type {
        &Const as obj => {
            check.environment.decl = d
            check.const_decl(obj, d.vtyp, d.init, d.inherited)
        }
        &Var as obj => {
            check.environment.decl = d
            check.var_decl(obj, d.lhs, d.vtyp, d.init)
        }
        &TypeName as obj => {
            check.type_decl(obj, d.tdecl)
            check.collect_methods(obj)
        }
        &Func as obj => {
            check.func_decl(obj, d)
        }
        _ => {
            panic("unreachable")
        }
    }
}

// Checker.valid_cycle reports whether the cycle starting with obj is valid and
// reports an error if it is not.
function (mutable check: &Checker).valid_cycle(obj: Object) -> (mutable valid: boolean) {
    if DEBUG {
        let info = check.obj_map[obj]
        let in_obj_map = info != nil and (info.fdecl == nil or info.fdecl.recv == nil)
        let is_pkg_obj = obj.parent() == check.pkg.scope_field
        if is_pkg_obj != in_obj_map {
            check.dump("%v: inconsistent object map for %s (isPkgObj = %v, inObjMap = %v)", obj.pos(), obj, is_pkg_obj, in_obj_map)
            panic("unreachable")
        }
    }
    let (start, found) = check.obj_path_idx[obj]
    assert(found)
    let cycle = check.obj_path[start..]
    let mutable tpar_cycle = false
    let mutable nval = 0
    let mutable ndef = 0
    label loop_:
    for obj in cycle {
        when obj is type {
            &Const, &Var => {
                nval += 1
            }
            &TypeName as obj => {
                if check.environment.in_t_param_list and is_generic(obj.object.typ) {
                    tpar_cycle = true
                    break loop_
                }
                if not obj.is_alias() {
                    ndef += 1
                }
            }
            &Func => {
            }
            _ => {
                panic("unreachable")
            }
        }
    }
    if check.conf.trace {
        check.trace(obj.pos(), "## cycle detected: objPath = %s->%s (len = %d)", path_string(cycle), obj.name(), cycle.length())
        if tpar_cycle {
            check.trace(obj.pos(), "## cycle contains: generic type in a type parameter list")
        } else {
            check.trace(obj.pos(), "## cycle contains: %d values, %d type definitions", nval, ndef)
        }
        defer function() {
            if valid {
                check.trace(obj.pos(), "=> cycle is valid")
            } else {
                check.trace(obj.pos(), "=> error: cycle is invalid")
            }
        }()
    }
    if tpar_cycle {
        return true
    }
    if nval == cycle.length() {
        return true
    }
    if nval == 0 and ndef > 0 {
        return true
    }
    check.cycle_error(cycle, first_in_src(cycle))
    return false
}

// Checker.cycle_error reports a declaration cycle starting with the object at cycle[start].
function (mutable check: &Checker).cycle_error(cycle: [Object], start: integer) {
    let name = function(obj: Object) -> string {
        {
            let n = as_named(obj.type())
            if n != nil and n.inst != nil {
                return type_string(n, check.qualifier)
            }
        }
        return package_prefix(obj.pkg(), check.qualifier) + obj.name()
    }
    let mutable obj = cycle[start]
    let (mutable tname, _) = try_as<&TypeName>(obj)
    if tname != nil {
        {
            let (mutable a, ok) = try_as<&Alias>(tname.object.type())
            if ok {
                a.from_rhs = typ[INVALID]
            }
        }
    }
    if cycle.length() == 1 {
        if tname != nil {
            check.errorf(obj, INVALID_DECL_CYCLE, "invalid recursive type: %s refers to itself", name(obj))
        } else {
            check.errorf(obj, INVALID_DECL_CYCLE, "invalid cycle in declaration: %s refers to itself", name(obj))
        }
        return
    }
    let mutable err = check.new_error(INVALID_DECL_CYCLE)
    if tname != nil {
        err.addf(obj, "invalid recursive type %s", name(obj))
    } else {
        err.addf(obj, "invalid cycle in declaration of %s", name(obj))
    }
    for i in 0..<cycle.length() {
        let next = cycle[(start + i + 1) % cycle.length()]
        err.addf(obj, "%s refers to %s", name(obj), name(next))
        obj = next
    }
    err.report()
}

// first_in_src reports the index of the object with the "smallest"
// source position in path. path must not be empty.
function first_in_src(path: [Object]) -> integer {
    let mutable fst = 0
    let mutable pos = path[0].pos()
    for (i, t) in path[1..] {
        if cmp_pos_inner(t.pos(), pos) < 0 {
            (fst, pos) = (i + 1, t.pos())
        }
    }
    return fst
}

function (mutable check: &Checker).const_decl(mutable obj: &Const, typ_1: syntax::Expr, init: syntax::Expr, inherited: boolean) {
    assert(obj.object.typ == nil)
    defer function(iota: constant::Value, errpos: syntax::Pos) {
        check.environment.iota = iota
        check.environment.errpos = errpos
    }(check.environment.iota, check.environment.errpos)
    check.environment.iota = obj.val_field
    check.environment.errpos = nopos
    obj.val_field = constant::make_unknown()
    if typ_1 != nil {
        let t = check.typ(typ_1)
        if not is_const_type(t) {
            if is_valid(t.underlying()) {
                check.errorf(typ_1, INVALID_CONST_TYPE, "invalid constant type %s", t)
            }
            obj.object.typ = typ[INVALID]
            return
        }
        obj.object.typ = t
    }
    let mutable x = Operand {}
    if init != nil {
        if inherited {
            check.environment.errpos = obj.object.pos_field
        }
        check.expr(nil, &x, init)
    }
    check.init_const(obj, &x)
}

function (mutable check: &Checker).var_decl(mutable obj: &Var, lhs: [&Var], typ_1: syntax::Expr, init: syntax::Expr) {
    assert(obj.object.typ == nil)
    if typ_1 != nil {
        obj.object.typ = check.var_type(typ_1)
    }
    if init == nil {
        if typ_1 == nil {
            obj.object.typ = typ[INVALID]
        }
        return
    }
    if lhs == nil or lhs.length() == 1 {
        assert(lhs == nil or lhs[0] == obj)
        let mutable x = Operand {}
        check.expr(check.new_x_target(obj.object.typ, obj.object.name_field), &x, init)
        check.init_var(obj, &x, "variable declaration")
        return
    }
    if DEBUG {
        if not slices::contains(lhs, obj) {
            panic("inconsistent lhs")
        }
    }
    if typ_1 != nil {
        for lhs in lhs {
            lhs.object.typ = obj.object.typ
        }
    }
    check.init_vars(lhs, [init], nil)
}

// Checker.is_imported_constraint reports whether typ is an imported type constraint.
function (check: &Checker).is_imported_constraint(typ: Type) -> boolean {
    let mutable named = as_named(typ)
    if named == nil or named.obj_field.object.pkg_field == check.pkg or named.obj_field.object.pkg_field == nil {
        return false
    }
    let (mutable u, _) = try_as<&Interface>(named.underlying())
    return u != nil and not u.is_method_set()
}

function (mutable check: &Checker).type_decl(mutable obj: &TypeName, tdecl: &syntax::TypeDecl) {
    assert(obj.object.typ == nil)
    let mutable version_err = false
    let mutable rhs: Type = nil
    check.later(function() {
        {
            let t = as_named(obj.object.typ)
            if t != nil {
                check.valid_type(t)
            }
        }
        _ = not version_err and check.is_imported_constraint(rhs) and check.verify_versionf(tdecl.type, go1_18, "using type constraint %s", rhs)
    }).describef(obj, "validType(%s)", obj.object.name())
    let mutable tparam0: &syntax::Field = nil
    if tdecl.t_param_list.length() > 0 {
        tparam0 = tdecl.t_param_list[0]
    }
    if tdecl.alias {
        if not version_err and tparam0 != nil and not check.verify_versionf(tparam0, go1_23, "generic type alias") {
            version_err = true
        }
        if not version_err and not check.verify_versionf(tdecl, go1_9, "type alias") {
            version_err = true
        }
        let mutable alias = check.new_alias(obj, nil)
        defer function() {
            if alias.from_rhs == nil {
                alias.from_rhs = typ[INVALID]
                unalias_inner(alias)
            }
        }()
        if tparam0 != nil {
            check.open_scope(tdecl, "type parameters")
            defer check.close_scope()
            check.collect_type_params(&alias.tparams, tdecl.t_param_list)
        }
        rhs = check.declared_type(tdecl.type, obj)
        assert(rhs != nil)
        alias.from_rhs = rhs
        {
            let (tpar, ok) = try_as<&TypeParam>(rhs)
            if ok and alias.tparams != nil and slices::index(alias.tparams.list(), tpar) >= 0 {
                check.error(tdecl.type, MISPLACED_TYPE_PARAM, "cannot use type parameter declared in alias declaration as RHS")
                alias.from_rhs = typ[INVALID]
            }
        }
        return
    }
    if not version_err and tparam0 != nil and not check.verify_versionf(tparam0, go1_18, "type parameter") {
        version_err = true
    }
    let mutable named = check.new_named(obj, nil, nil)
    if tdecl.t_param_list != nil {
        check.open_scope(tdecl, "type parameters")
        defer check.close_scope()
        check.collect_type_params(&named.tparams, tdecl.t_param_list)
    }
    rhs = check.declared_type(tdecl.type, obj)
    assert(rhs != nil)
    named.from_rhs = rhs
    if is_type_param(rhs) {
        check.error(tdecl.type, MISPLACED_TYPE_PARAM, "cannot use a type parameter as RHS in type declaration")
        named.from_rhs = typ[INVALID]
    }
}

function (mutable check: &Checker).collect_type_params(mutable dst: &&TypeParamList, mutable list: [&syntax::Field]) {
    let mutable tparams = ([&TypeParam])::with_length(list.length())
    if list.length() > 0 {
        let scope_pos = list[0].pos()
        for (i, f) in list {
            tparams[i] = check.declare_type_param(f.name, scope_pos)
        }
    }
    *dst = bind_t_params(tparams)
    assert(not check.environment.in_t_param_list)
    check.environment.in_t_param_list = true
    defer function() {
        check.environment.in_t_param_list = false
    }()
    let mutable bound: Type = nil
    for (i, f) in list {
        if i == 0 or f.type != list[i - 1].type {
            bound = check.bound(f.type)
            if is_type_param(bound) {
                check.error(f.type, MISPLACED_TYPE_PARAM, "cannot use a type parameter as constraint")
                bound = typ[INVALID]
            }
        }
        tparams[i].bound = bound
    }
}

function (mutable check: &Checker).bound(x: syntax::Expr) -> Type {
    {
        let (op, _) = try_as<&syntax::Operation>(x)
        if op != nil and (op.op == syntax::TILDE or op.op == syntax::OR) {
            let t = check.typ(&syntax::InterfaceType { method_list: [&syntax::Field { type: x }] })
            {
                let (mutable t, _) = try_as<&Interface>(t)
                if t != nil {
                    t.implicit = true
                }
            }
            return t
        }
    }
    return check.typ(x)
}

function (mutable check: &Checker).declare_type_param(mutable name: &syntax::Name, scope_pos: syntax::Pos) -> &TypeParam {
    let tname = new_type_name(name.pos(), check.pkg, name.value, nil)
    let tpar = check.new_type_param(tname, typ[INVALID])
    check.declare(check.environment.scope, name, tname, scope_pos)
    return tpar
}

function (mutable check: &Checker).collect_methods(mutable obj: &TypeName) {
    let methods = check.methods[obj]
    if methods == nil {
        return
    }
    check.methods.remove(obj)
    assert(not check.obj_map[obj].tdecl.alias)
    let mutable mset: Objset = nil
    let mutable base = as_named(obj.object.typ)
    if base != nil {
        assert(base.type_args().len() == 0)
        check.later(function() {
            check.check_field_uniqueness(base)
        }).describef(obj, "verifying field uniqueness for %v", base)
        {
            let mutable i = 0
            while i < base.num_methods() {
                let m = base.method(i)
                assert(m.object.name_field != "_")
                assert(mset.insert(m) == nil)
                i += 1
            }
        }
    }
    for m in methods {
        assert(m.object.name_field != "_")
        {
            let alt = mset.insert(m)
            if alt != nil {
                if alt.pos().is_known() {
                    check.errorf(m.object.pos_field, DUPLICATE_METHOD, "method %s.%s already declared at %v", obj.object.name(), m.object.name_field, alt.pos())
                } else {
                    check.errorf(m.object.pos_field, DUPLICATE_METHOD, "method %s.%s already declared", obj.object.name(), m.object.name_field)
                }
                continue
            }
        }
        if base != nil {
            base.add_method(m)
        }
    }
}

function (mutable check: &Checker).check_field_uniqueness(mutable base: &Named) {
    {
        let (t, _) = try_as<&Struct>(base.underlying())
        if t != nil {
            let mutable mset: Objset = nil
            {
                let mutable i = 0
                while i < base.num_methods() {
                    let m = base.method(i)
                    assert(m.object.name_field != "_")
                    assert(mset.insert(m) == nil)
                    i += 1
                }
            }
            for fld in t.fields {
                if fld.object.name_field != "_" {
                    {
                        let alt = mset.insert(fld)
                        if alt != nil {
                            _ = assert_as<&Func>(alt)
                            let mutable err = check.new_error(DUPLICATE_FIELD_AND_METHOD)
                            err.addf(alt, "field and method with the same name %s", fld.object.name_field)
                            err.add_alt_decl(fld)
                            err.report()
                        }
                    }
                }
            }
        }
    }
}

function (mutable check: &Checker).func_decl(mutable obj: &Func, decl: &DeclInfo) {
    assert(obj.object.typ == nil)
    assert(check.environment.iota == nil)
    let mutable sig = &Signature {}
    obj.object.typ = sig
    let mutable fdecl = decl.fdecl
    check.func_type(sig, fdecl.recv, fdecl.t_param_list, fdecl.type)
    if fdecl.pragma != nil {
        {
            let (p, ok) = try_as<interface { function nointerface() -> boolean }>(fdecl.pragma)
            if ok and p.nointerface() {
                obj.nointerface = true
            }
        }
    }
    sig.scope.pos = fdecl.pos()
    sig.scope.end = syntax::end_pos(fdecl)
    if fdecl.t_param_list.length() > 0 and fdecl.body == nil {
        check.soft_errorf(fdecl, BAD_DECL, "generic function is missing function body")
    }
    if not check.conf.ignore_func_bodies and fdecl.body != nil {
        check.later(function() {
            check.func_body(decl, obj.object.name_field, sig, fdecl.body, nil)
        }).describef(obj, "func %s", obj.object.name_field)
    }
}

function (mutable check: &Checker).decl_stmt(list: [syntax::Decl]) {
    let pkg = check.pkg
    let mutable first = -1
    let mutable last: &syntax::ConstDecl = nil
    for (index, decl) in list {
        {
            let (_, ok) = try_as<&syntax::ConstDecl>(decl)
            if not ok {
                first = -1
            }
        }
        {
            let s = decl
            when s is type {
                &syntax::ConstDecl as s => {
                    let top = check.delayed.length()
                    if first < 0 or s.group == nil or (assert_as<&syntax::ConstDecl>(list[index - 1])).group != s.group {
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
                    let mutable lhs = ([&Const])::with_length(s.name_list.length())
                    let values = syntax::unpack_list_expr(last.values)
                    for (i, name) in s.name_list {
                        let obj = new_const(name.pos(), pkg, name.value, nil, iota)
                        lhs[i] = obj
                        let mutable init: syntax::Expr = nil
                        if i < values.length() {
                            init = values[i]
                        }
                        check.const_decl(obj, last.type, init, inherited)
                    }
                    check.arity(s.pos(), s.name_list, values, true, inherited)
                    check.process_delayed(top)
                    let scope_pos = syntax::end_pos(s)
                    for (i, name) in s.name_list {
                        check.declare(check.environment.scope, name, lhs[i], scope_pos)
                    }
                }
                &syntax::VarDecl as s => {
                    let top = check.delayed.length()
                    let mutable lhs0 = ([&Var])::with_length(s.name_list.length())
                    for (i, name) in s.name_list {
                        let mutable v = new_var_inner(LOCAL_VAR, name.pos(), pkg, name.value, nil)
                        if is_x_pos(name.pos()) and not name.mutable and name.value != "_" {
                            v.immutable = true
                        }
                        lhs0[i] = v
                    }
                    let values = syntax::unpack_list_expr(s.values)
                    for (i, obj) in lhs0 {
                        let mutable lhs: [&Var] = nil
                        let mutable init: syntax::Expr = nil
                        when values.length() is {
                            s.name_list.length() => {
                                init = values[i]
                            }
                            1 => {
                                lhs = lhs0
                                init = values[0]
                            }
                            _ => {
                                if i < values.length() {
                                    init = values[i]
                                }
                            }
                        }
                        check.var_decl(obj, lhs, s.type, init)
                        if values.length() == 1 {
                            if DEBUG {
                                for obj in lhs0 {
                                    assert(obj.object.typ != nil)
                                }
                            }
                            break
                        }
                    }
                    if s.type == nil or values != nil {
                        check.arity(s.pos(), s.name_list, values, false, false)
                    }
                    check.process_delayed(top)
                    let scope_pos = syntax::end_pos(s)
                    for (i, name) in s.name_list {
                        check.declare(check.environment.scope, name, lhs0[i], scope_pos)
                    }
                }
                &syntax::TypeDecl as s => {
                    let obj = new_type_name(s.name.pos(), pkg, s.name.value, nil)
                    let scope_pos = s.name.pos()
                    check.declare(check.environment.scope, s.name, obj, scope_pos)
                    check.push(obj)
                    check.type_decl(obj, s)
                    check.pop()
                }
                _ => {
                    check.errorf(s, INVALID_SYNTAX_TREE, "unknown syntax.Decl node %T", s)
                }
            }
        }
    }
}
