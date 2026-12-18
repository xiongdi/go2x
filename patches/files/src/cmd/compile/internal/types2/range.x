// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
// This file implements typechecking of range statements.

// X 0.0.3 — src/cmd/compile/internal/types2/range.x
module types2

import cmd.compile.internal.syntax
import x.constant
import internal.types.errors as .

// Checker.range_stmt type-checks a range statement of form
// for sKey, sValue = range rangeVar { ... }
// where sKey, sValue, sExtra may be nil. isDef indicates whether these
// variables are assigned to only (=) or whether there is a short variable
// declaration (:=). If the latter and there are no variables, an error is
// reported at noNewVarPos.
function (mutable check: &Checker).range_stmt(inner: StmtContext, mutable range_stmt: &syntax::ForStmt, no_new_var_pos: Poser, mutable s_key: syntax::Expr, mutable s_value: syntax::Expr, s_extra: syntax::Expr, mutable range_var: syntax::Expr, is_def: boolean) {
    let mutable x = Operand {}
    check.environment.has_call_or_recv = false
    if check.is_x_file() {
        {
            let (call, ok) = try_as<&syntax::CallExpr>(syntax::unparen(range_var))
            if ok and call.arg_list.length() == 0 and not has_dots(call) {
                {
                    let (sel, ok) = try_as<&syntax::SelectorExpr>(syntax::unparen(call.fun))
                    if ok and (sel.sel.value == "keys" or sel.sel.value == "values") {
                        let mutable mx = Operand {}
                        check.expr(nil, &mx, sel.x)
                        if mx.is_valid() {
                            {
                                let (obj, _, indirect) = lookup_field_or_method_inner(mx.typ(), mx.mode() == VARIABLE, check.pkg, sel.sel.value, false)
                                if obj == nil and not indirect {
                                    {
                                        let (u, _) = common_under(mx.typ(), nil)
                                        if u != nil {
                                            {
                                                let (_, is_map) = try_as<&Map>(u)
                                                if is_map {
                                                    range_var = sel.x
                                                    {
                                                        let (mutable rclause, _) = try_as<&syntax::RangeClause>(range_stmt.init)
                                                        if rclause != nil {
                                                            rclause.x = sel.x
                                                            if sel.sel.value == "values" and s_key != nil and s_value == nil {
                                                                s_value = s_key
                                                                let blank = syntax::new_name(s_key.pos(), "_")
                                                                s_key = blank
                                                                let mutable le = &syntax::ListExpr { elem_list: [blank, s_value] }
                                                                le.set_pos(s_value.pos())
                                                                rclause.lhs = le
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    check.expr(nil, &x, range_var)
    if check.is_x_file() and x.is_valid() and s_key != nil and s_value == nil {
        {
            let (ident, _) = try_as<&syntax::Name>(syntax::unparen(s_key))
            if ident == nil or ident.value != "_" {
                let (mutable u, _) = common_under(x.typ(), nil)
                if u != nil {
                    u = array_ptr_deref(u)
                }
                let mutable is_elem_container = false
                when u is type {
                    &Slice, &Array => {
                        is_elem_container = true
                    }
                    _ => {
                        if is_string(u) {
                            is_elem_container = true
                        }
                    }
                }
                if is_elem_container {
                    s_value = s_key
                    let blank = syntax::new_name(s_key.pos(), "_")
                    s_key = blank
                    {
                        let (mutable rclause, _) = try_as<&syntax::RangeClause>(range_stmt.init)
                        if rclause != nil {
                            let mutable le = &syntax::ListExpr { elem_list: [blank, s_value] }
                            le.set_pos(s_value.pos())
                            rclause.lhs = le
                        }
                    }
                }
            }
        }
    }
    if IS_TYPES2 and x.is_valid() and s_value == nil and not check.environment.has_call_or_recv {
        {
            let (t, ok) = try_as<&Array>(array_ptr_deref(x.typ().underlying()))
            if ok {
                loop {
                    let (p, ok) = try_as<&syntax::ParenExpr>(range_var)
                    if not ok {
                        break
                    }
                    range_var = p.x
                }
                check.record(&Operand { mode_: CONSTANT_, expr: range_var, typ_: typ[INT], val: constant::make_int64(t.len_field), id: x.id })
            }
        }
    }
    let mutable key: Type = nil
    let mutable val: Type = nil
    if x.is_valid() {
        let (k, v, cause, ok) = range_key_val_inner(check, x.typ(), function(v: GoVersion) -> boolean {
            return check.allow_version(v)
        })
        when {
            not ok and cause != "" => {
                check.soft_errorf(&x, INVALID_RANGE_EXPR, "cannot range over %s: %s", &x, cause)
            }
            not ok => {
                check.soft_errorf(&x, INVALID_RANGE_EXPR, "cannot range over %s", &x)
            }
            k == nil and s_key != nil => {
                check.soft_errorf(s_key, INVALID_ITER_VAR, "range over %s permits no iteration variables", &x)
            }
            v == nil and s_value != nil => {
                check.soft_errorf(s_value, INVALID_ITER_VAR, "range over %s permits only one iteration variable", &x)
            }
            s_extra != nil => {
                check.soft_errorf(s_extra, INVALID_ITER_VAR, "range clause permits at most two iteration variables")
            }
        }
        (key, val) = (k, v)
    }
    check.open_scope(range_stmt, "range")
    defer check.close_scope()
    let lhs = ([syntax::Expr; 2]) { s_key, s_value }
    let rhs = ([Type; 2]) { key, val }
    let range_over_int = is_integer(x.typ())
    if is_def {
        let mutable vars: [&Var] = nil
        for (i, lhs) in lhs {
            if lhs == nil {
                continue
            }
            let mutable obj: &Var = nil
            {
                let (mutable ident, _) = try_as<&syntax::Name>(lhs)
                if ident != nil {
                    let name = ident.value
                    obj = new_var_inner(LOCAL_VAR, ident.pos(), check.pkg, name, nil)
                    check.record_def(ident, obj)
                    if name != "_" {
                        vars = vars.appending(obj)
                    }
                } else {
                    check.errorf(lhs, INVALID_SYNTAX_TREE, "cannot declare %s", lhs)
                    obj = new_var_inner(LOCAL_VAR, lhs.pos(), check.pkg, "_", nil)
                }
            }
            assert(obj.object.typ == nil)
            let typ_1 = rhs[i]
            if typ_1 == nil or typ_1 == typ[INVALID] {
                obj.object.typ = typ[INVALID]
                check.used_vars[obj] = true
                continue
            }
            if range_over_int {
                assert(i == 0)
                check.init_var(obj, &x, "range clause")
            } else {
                let mutable y = Operand {}
                y.mode_ = VALUE
                y.expr = lhs
                y.typ_ = typ_1
                check.init_var(obj, &y, "assignment")
            }
            assert(obj.object.typ != nil)
        }
        if vars.length() > 0 {
            let scope_pos = range_stmt.body.pos()
            for obj in vars {
                check.declare(check.environment.scope, nil, obj, scope_pos)
            }
        } else {
            check.error(no_new_var_pos, NO_NEW_VAR, "no new variables on left side of :=")
        }
    } else if s_key != nil {
        for (i, lhs) in lhs {
            if lhs == nil {
                continue
            }
            let typ_1 = rhs[i]
            if typ_1 == nil or typ_1 == typ[INVALID] {
                continue
            }
            if range_over_int {
                assert(i == 0)
                check.assign_var(lhs, nil, &x, "range clause")
                if x.is_valid() and not is_integer(x.typ()) {
                    check.soft_errorf(lhs, INVALID_RANGE_EXPR, "cannot use iteration variable of type %s", x.typ())
                }
            } else {
                let mutable y = Operand {}
                y.mode_ = VALUE
                y.expr = lhs
                y.typ_ = typ_1
                check.assign_var(lhs, nil, &y, "assignment")
            }
        }
    } else if range_over_int {
        check.assignment(&x, nil, "range clause")
    }
    check.stmt(inner, range_stmt.body)
}

// range_key_val_inner returns the key and value type produced by a range clause
// over an expression of type orig.
// If allowVersion != nil, it is used to check the required language version.
// If the range clause is not permitted, rangeKeyVal returns ok = false.
// When ok = false, rangeKeyVal may also return a reason in cause.
// The check parameter is only used in case of an error; it may be nil.
function range_key_val_inner(mutable check: &Checker, orig: Type, allow_version: (GoVersion) -> boolean) -> (Type, Type, string, boolean) {
    let mutable key: Type = nil
    let mutable val: Type = nil
    let cause: string = ""
    let ok: boolean = false
    let bad = function(cause: string) -> (Type, Type, string, boolean) {
        return (typ[INVALID], typ[INVALID], cause, false)
    }
    let (rtyp, mutable err) = common_under(orig, function(t: Type, u: Type) -> &TypeError {
        {
            let (ch, _) = try_as<&Chan>(u)
            if ch != nil and ch.dir_field == SEND_ONLY {
                return type_errorf("receive from send-only channel %s", t)
            }
        }
        return nil
    })
    if rtyp == nil {
        return bad(err.format(check))
    }
    when array_ptr_deref(rtyp) is type {
        &Basic as typ_1 => {
            if is_string(typ_1) {
                return (typ[INT], universe_rune, "", true)
            }
            if is_integer(typ_1) {
                if allow_version != nil and not allow_version(go1_22) {
                    return bad("requires go1.22 or later")
                }
                return (orig, nil, "", true)
            }
        }
        &Array as typ_1 => {
            return (typ[INT], typ_1.elem_field, "", true)
        }
        &Slice as typ_1 => {
            return (typ[INT], typ_1.elem_field, "", true)
        }
        &Map as typ_1 => {
            return (typ_1.key_field, typ_1.elem_field, "", true)
        }
        &Chan as typ_1 => {
            assert(typ_1.dir_field != SEND_ONLY)
            return (typ_1.elem_field, nil, "", true)
        }
        &Signature as typ_1 => {
            if allow_version != nil and not allow_version(go1_23) {
                return bad("requires go1.23 or later")
            }
            when {
                typ_1.params().len() != 1 => {
                    return bad("func must be func(yield func(...) bool): wrong argument count")
                }
                typ_1.results().len() != 0 => {
                    return bad("func must be func(yield func(...) bool): unexpected results")
                }
            }
            assert(typ_1.recv() == nil)
            let (u, mutable err) = common_under(typ_1.params().at(0).object.type(), nil)
            let (mutable cb, _) = try_as<&Signature>(u)
            when {
                cb == nil => {
                    if err != nil {
                        return bad(check.sprintf("func must be func(yield func(...) bool): in yield type, %s", err.format(check)))
                    } else {
                        return bad("func must be func(yield func(...) bool): argument is not func")
                    }
                }
                cb.params().len() > 2 => {
                    return bad("func must be func(yield func(...) bool): yield func has too many parameters")
                }
                cb.results().len() != 1 or not identical(cb.results().at(0).object.type(), universe_bool) => {
                    if cb.results().len() == 1 and is_boolean(cb.results().at(0).object.type()) {
                        return bad("func must be func(yield func(...) bool): yield func returns user-defined boolean, not bool")
                    } else {
                        return bad("func must be func(yield func(...) bool): yield func does not return bool")
                    }
                }
                cb.variadic() => {
                    return bad(check.sprintf("yield func of type %s cannot be variadic", cb))
                }
            }
            assert(cb.recv() == nil)
            if cb.params().len() >= 1 {
                key = cb.params().at(0).object.type()
            }
            if cb.params().len() >= 2 {
                val = cb.params().at(1).object.type()
            }
            return (key, val, "", true)
        }
    }
    return (key, val, cause, ok)
}
