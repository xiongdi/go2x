// Copyright 2013 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
// This file implements initialization and assignment checks.

// X 0.0.3 — src/cmd/compile/internal/types2/assignments.x
module types2

import cmd.compile.internal.syntax
import fmt
import internal.types.errors as .
import strings

// Checker.assignment reports whether x can be assigned to a variable of type T,
// if necessary by attempting to convert untyped values to the appropriate
// type. context describes the context in which the assignment takes place.
// Use T == nil to indicate assignment to an untyped blank identifier.
// If the assignment check fails, x.mode is set to invalid.
function (mutable check: &Checker).assignment(mutable x: &Operand, t: Type, context: string) {
    check.single_value(x)
    when x.mode() is {
        INVALID_inner => {
            return
        }
        NILVALUE => {
            assert(IS_TYPES2)
        }
        CONSTANT_, VARIABLE, MAPINDEX, VALUE, COMMAOK, COMMAERR => {
        }
        _ => {
            check.errorf(x, INCOMPATIBLE_ASSIGN, "cannot assign %s to %s in %s", x, t, context)
            x.invalidate()
            return
        }
    }
    if is_untyped(x.typ()) {
        let mutable target = t
        if IS_TYPES2 {
            if x.is_nil() {
                if t == nil {
                    check.errorf(x, UNTYPED_NIL_USE, "use of untyped nil in %s", context)
                    x.invalidate()
                    return
                }
            } else if t == nil or is_non_type_param_interface(t) {
                target = default(x.typ())
            }
        } else {
            if t == nil or is_non_type_param_interface(t) {
                if t == nil and x.typ() == typ[UNTYPED_NIL] {
                    check.errorf(x, UNTYPED_NIL_USE, "use of untyped nil in %s", context)
                    x.invalidate()
                    return
                }
                target = default(x.typ())
            }
        }
        let (new_type, val, mutable code) = check.implicit_type_and_value(x, target)
        if code != 0 {
            let mutable msg = check.sprintf("cannot use %s as %s value in %s", x, target, context)
            when code is {
                TRUNCATED_FLOAT => {
                    msg += " (truncated)"
                }
                NUMERIC_OVERFLOW => {
                    msg += " (overflows)"
                }
                _ => {
                    code = INCOMPATIBLE_ASSIGN
                }
            }
            check.error(x, code, msg)
            x.invalidate()
            return
        }
        if val != nil {
            x.val = val
            check.update_expr_val(x.expr, val)
        }
        if new_type != x.typ() {
            x.typ_ = new_type
            check.update_expr_type(x.expr, new_type, false)
        }
    }
    check.non_generic(new_target(t, context), x)
    if not x.is_valid() {
        return
    }
    if t == nil {
        return
    }
    let mutable cause = ""
    {
        let (ok, code) = x.assignable_to(check, t, &cause)
        if not ok {
            if cause != "" {
                check.errorf(x, code, "cannot use %s as %s value in %s: %s", x, t, context, cause)
            } else {
                check.errorf(x, code, "cannot use %s as %s value in %s", x, t, context)
            }
            x.invalidate()
        }
    }
}

function (mutable check: &Checker).init_const(mutable lhs: &Const, mutable x: &Operand) {
    if not x.is_valid() or not is_valid(x.typ()) or not is_valid(lhs.object.typ) {
        if lhs.object.typ == nil {
            lhs.object.typ = typ[INVALID]
        }
        return
    }
    if x.mode() != CONSTANT_ {
        check.errorf(x, INVALID_CONST_INIT, "%s is not constant", x)
        if lhs.object.typ == nil {
            lhs.object.typ = typ[INVALID]
        }
        return
    }
    assert(is_const_type(x.typ()))
    if lhs.object.typ == nil {
        lhs.object.typ = x.typ()
    }
    check.assignment(x, lhs.object.typ, "constant declaration")
    if not x.is_valid() {
        return
    }
    lhs.val_field = x.val
}

// Checker.init_var checks the initialization lhs = x in a variable declaration.
// If lhs doesn't have a type yet, it is given the type of x,
// or Typ`INVALID` in case of an error.
// If the initialization check fails, x.mode is set to invalid.
function (mutable check: &Checker).init_var(mutable lhs: &Var, mutable x: &Operand, context: string) {
    if not x.is_valid() or not is_valid(x.typ()) or not is_valid(lhs.object.typ) {
        if lhs.object.typ == nil {
            lhs.object.typ = typ[INVALID]
        }
        x.invalidate()
        return
    }
    if lhs.object.typ == nil {
        let mutable typ_1 = x.typ()
        if is_untyped(typ_1) {
            if typ_1 == typ[UNTYPED_NIL] {
                check.errorf(x, UNTYPED_NIL_USE, "use of untyped nil in %s", context)
                lhs.object.typ = typ[INVALID]
                x.invalidate()
                return
            }
            typ_1 = default(typ_1)
        }
        lhs.object.typ = typ_1
    }
    check.assignment(x, lhs.object.typ, context)
}

// Checker.lhs_var checks a lhs variable in an assignment and returns its type.
// lhsVar takes care of not counting a lhs identifier as a "use" of
// that identifier. The result is nil if it is the blank identifier,
// and Typ`INVALID` if it is an invalid lhs expression.
function (mutable check: &Checker).lhs_var(lhs: syntax::Expr) -> Type {
    let (ident, _) = try_as<&syntax::Name>(syntax::unparen(lhs))
    if ident != nil and ident.value == "_" {
        check.record_def(ident, nil)
        return nil
    }
    let mutable v: &Var = nil
    let mutable v_used: boolean = false
    if ident != nil {
        {
            let obj = check.environment.lookup(ident.value)
            if obj != nil {
                {
                    let (w, _) = try_as<&Var>(obj)
                    if w != nil and w.object.pkg_field == check.pkg {
                        v = w
                        v_used = check.used_vars[v]
                    }
                }
            }
        }
    }
    let mutable x = Operand {}
    check.expr(nil, &x, lhs)
    if v != nil {
        check.used_vars[v] = v_used
    }
    if not x.is_valid() or not is_valid(x.typ()) {
        return typ[INVALID]
    }
    if check.is_x_file() and v != nil and v.immutable and x.mode() == VARIABLE {
        let mutable hint = "declare with 'let mutable'"
        if v.kind_field == PARAM_VAR {
            hint = "declare the parameter as 'mutable name: Type'"
        } else if v.kind_field == RECV_VAR {
            hint = "declare the receiver as '(mutable name: Type)'"
        }
        check.errorf(lhs, UNASSIGNABLE_OPERAND, "cannot assign to immutable variable %s (%s)", v.object.name_field, hint)
        return typ[INVALID]
    }
    when x.mode() is {
        INVALID_inner => {
            return typ[INVALID]
        }
        VARIABLE, MAPINDEX => {
        }
        _ => {
            {
                let (sel, ok) = try_as<&syntax::SelectorExpr>(x.expr)
                if ok {
                    let mutable op = Operand {}
                    check.expr(nil, &op, sel.x)
                    if op.mode() == MAPINDEX {
                        check.errorf(&x, UNADDRESSABLE_FIELD_ASSIGN, "cannot assign to struct field %s in map", expr_string(x.expr))
                        return typ[INVALID]
                    }
                }
            }
            check.errorf(&x, UNASSIGNABLE_OPERAND, "cannot assign to %s (neither addressable nor a map index expression)", x.expr)
            return typ[INVALID]
        }
    }
    return x.typ()
}

// Checker.assign_var checks the assignment lhs = rhs (if x == nil), or lhs = x (if x != nil).
// If x != nil, it must be the evaluation of rhs (and rhs will be ignored).
// If the assignment check fails and x != nil, x.mode is set to invalid.
function (mutable check: &Checker).assign_var(lhs: syntax::Expr, rhs: syntax::Expr, mutable x: &Operand, mutable context: string) {
    let t = check.lhs_var(lhs)
    if not is_valid(t) {
        if x != nil {
            x.invalidate()
        } else {
            check.use(rhs)
        }
        return
    }
    if x == nil {
        let mutable target: &Target = nil
        if t != nil {
            {
                let (_, ok) = try_as<&Signature>(t.underlying())
                if ok or check.is_x_file() {
                    target = check.new_x_target(t, expr_string(lhs))
                }
            }
        }
        x = &Operand {}
        check.expr(target, x, rhs)
    }
    if t == nil and context == "assignment" {
        context = "assignment to _ identifier"
    }
    check.assignment(x, t, context)
}

// operand_types returns the list of types for the given operands.
function operand_types(list: [&Operand]) -> [Type] {
    let mutable res: [Type] = nil
    for x in list {
        res = res.appending(x.typ())
    }
    return res
}

// var_types returns the list of types for the given variables.
function var_types(list: [&Var]) -> [Type] {
    let mutable res: [Type] = nil
    for x in list {
        res = res.appending(x.object.typ)
    }
    return res
}

// Checker.types_summary returns a string of the form "(t1, t2, ...)" where the
// ti's are user-friendly string representations for the given types.
// If variadic is set and the last type is a slice, its string is of
// the form "...E" where E is the slice's element type.
// If hasDots is set, the last argument string is of the form "T..."
// where T is the last type.
// Only one of variadic and hasDots may be set.
function (mutable check: &Checker).types_summary(list: [Type], variadic: boolean, has_dots: boolean) -> string {
    assert(not (variadic and has_dots))
    let mutable res: [string] = nil
    for (i, t) in list {
        let mutable s: string = ""
        when {
            t == nil => {
                s = "unknown type"
            }
            not is_valid(t) => {
                s = "unknown type"
            }
            is_untyped(t) => {
                if is_numeric(t) {
                    s = "number"
                } else {
                    s = strings::replace_all((assert_as<&Basic>(t)).name_field, "untyped ", "")
                }
            }
            _ => {
                s = check.sprintf("%s", t)
            }
        }
        if i == list.length() - 1 {
            when {
                variadic => {
                    {
                        let (t, _) = try_as<&Slice>(t)
                        if t != nil {
                            s = check.sprintf("%s", t.elem_field)
                        }
                    }
                    s = "..." + s
                }
                has_dots => {
                    s += "..."
                }
            }
        }
        res = res.appending(s)
    }
    return "(" + strings::join(res, ", ") + ")"
}

function measure(x: integer, mutable unit_val: string) -> string {
    if x != 1 {
        unit_val += "s"
    }
    return fmt::sprintf("%d %s", x, unit_val)
}

function (mutable check: &Checker).assign_error(rhs: [syntax::Expr], l: integer, r: integer) {
    let vars = measure(l, "variable")
    let vals = measure(r, "value")
    let rhs0 = rhs[0]
    if rhs.length() == 1 {
        {
            let (call, _) = try_as<&syntax::CallExpr>(syntax::unparen(rhs0))
            if call != nil {
                check.errorf(rhs0, WRONG_ASSIGN_COUNT, "assignment mismatch: %s but %s returns %s", vars, call.fun, vals)
                return
            }
        }
    }
    check.errorf(rhs0, WRONG_ASSIGN_COUNT, "assignment mismatch: %s but %s", vars, vals)
}

function (mutable check: &Checker).return_error(mutable at: Poser, lhs: [&Var], rhs: [&Operand]) {
    let l = lhs.length()
    let r = rhs.length()
    let mutable qualifier = "not enough"
    if r > l {
        at = rhs[l]
        qualifier = "too many"
    } else if r > 0 {
        at = rhs[r - 1]
    }
    let mutable err = check.new_error(WRONG_RESULT_COUNT)
    err.addf(at, "%s return values", qualifier)
    err.addf(nopos, "have %s", check.types_summary(operand_types(rhs), false, false))
    err.addf(nopos, "want %s", check.types_summary(var_types(lhs), false, false))
    err.report()
}

// Checker.init_vars type-checks assignments of initialization expressions orig_rhs
// to variables lhs.
// If returnStmt is non-nil, initVars type-checks the implicit assignment
// of result expressions orig_rhs to function result parameters lhs.
function (mutable check: &Checker).init_vars(lhs: [&Var], orig_rhs: [syntax::Expr], return_stmt: syntax::Stmt) {
    let l = lhs.length()
    let mutable r = orig_rhs.length()
    let mutable context = "assignment"
    if return_stmt != nil {
        context = "return statement"
    } else if l > 1 {
        context = "multiple assignment"
    }
    let mutable is_call = false
    if r == 1 {
        (_, is_call) = try_as<&syntax::CallExpr>(syntax::unparen(orig_rhs[0]))
    }
    if l == r and not is_call {
        let mutable x = Operand {}
        for (i, lhs) in lhs {
            let mutable desc = lhs.object.name_field
            if return_stmt != nil and desc == "" {
                desc = "result variable"
            }
            check.expr(check.new_x_target(lhs.object.typ, desc), &x, orig_rhs[i])
            check.init_var(lhs, &x, context)
        }
        return
    }
    if r != 1 {
        if check.use(orig_rhs...) {
            if return_stmt != nil {
                let rhs = check.expr_list(orig_rhs)
                check.return_error(return_stmt, lhs, rhs)
            } else {
                check.assign_error(orig_rhs, l, r)
            }
        }
        for v in lhs {
            if v.object.typ == nil {
                v.object.typ = typ[INVALID]
            }
        }
        return
    }
    let (mutable rhs, comma_ok) = check.multi_expr(orig_rhs[0], l == 2 and return_stmt == nil)
    r = rhs.length()
    if l == r {
        for (i, lhs) in lhs {
            check.init_var(lhs, rhs[i], context)
        }
        if comma_ok and rhs[0].mode() != INVALID_inner and rhs[1].mode() != INVALID_inner {
            check.record_comma_ok_types(orig_rhs[0], rhs)
        }
        return
    }
    if rhs[0].mode() != INVALID_inner {
        if return_stmt != nil {
            check.return_error(return_stmt, lhs, rhs)
        } else {
            check.assign_error(orig_rhs, l, r)
        }
    }
    for v in lhs {
        if v.object.typ == nil {
            v.object.typ = typ[INVALID]
        }
    }
}

// Checker.assign_vars type-checks assignments of expressions orig_rhs to variables lhs.
function (mutable check: &Checker).assign_vars(lhs: [syntax::Expr], orig_rhs: [syntax::Expr]) {
    let l = lhs.length()
    let mutable r = orig_rhs.length()
    let mutable context = "assignment"
    if l > 1 {
        context = "multiple assignment"
    }
    let mutable is_call = false
    if r == 1 {
        (_, is_call) = try_as<&syntax::CallExpr>(syntax::unparen(orig_rhs[0]))
    }
    if l == r and not is_call {
        for (i, lhs) in lhs {
            check.assign_var(lhs, orig_rhs[i], nil, context)
        }
        return
    }
    if r != 1 {
        let ok_lhs = check.use_lhs(lhs...)
        let ok_rhs = check.use(orig_rhs...)
        if ok_lhs and ok_rhs {
            check.assign_error(orig_rhs, l, r)
        }
        return
    }
    let (mutable rhs, comma_ok) = check.multi_expr(orig_rhs[0], l == 2)
    r = rhs.length()
    if l == r {
        for (i, lhs) in lhs {
            check.assign_var(lhs, nil, rhs[i], context)
        }
        if comma_ok and rhs[0].mode() != INVALID_inner and rhs[1].mode() != INVALID_inner {
            check.record_comma_ok_types(orig_rhs[0], rhs)
        }
        return
    }
    if rhs[0].mode() != INVALID_inner {
        check.assign_error(orig_rhs, l, r)
    }
    check.use_lhs(lhs...)
}

function (mutable check: &Checker).short_var_decl(pos: Poser, lhs: [syntax::Expr], rhs: [syntax::Expr]) {
    let top = check.delayed.length()
    let mutable scope = check.environment.scope
    let mutable seen = ({string: boolean})::with_capacity(lhs.length())
    let mutable lhs_vars = ([&Var])::with_length(lhs.length())
    let mutable new_vars = ([&Var])::with_capacity(lhs.length())
    let mutable has_err = false
    for (i, lhs) in lhs {
        let (mutable ident, _) = try_as<&syntax::Name>(lhs)
        if ident == nil {
            check.use_lhs(lhs)
            check.errorf(lhs, BAD_DECL, "non-name %s on left side of :=", lhs)
            has_err = true
            continue
        }
        let name = ident.value
        if name != "_" {
            if seen[name] {
                check.errorf(lhs, REPEATED_DECL, "%s repeated on left side of :=", lhs)
                has_err = true
                continue
            }
            seen[name] = true
        }
        {
            let alt = scope.lookup(name)
            if alt != nil {
                check.record_use(ident, alt)
                {
                    let (obj, _) = try_as<&Var>(alt)
                    if obj != nil {
                        lhs_vars[i] = obj
                    } else {
                        check.errorf(lhs, UNASSIGNABLE_OPERAND, "cannot assign to %s", lhs)
                        has_err = true
                    }
                }
                continue
            }
        }
        let obj = new_var_inner(LOCAL_VAR, ident.pos(), check.pkg, name, nil)
        lhs_vars[i] = obj
        if name != "_" {
            new_vars = new_vars.appending(obj)
        }
        check.record_def(ident, obj)
    }
    for (i, obj) in lhs_vars {
        if obj == nil {
            lhs_vars[i] = new_var_inner(LOCAL_VAR, lhs[i].pos(), check.pkg, "_", nil)
        }
    }
    check.init_vars(lhs_vars, rhs, nil)
    check.process_delayed(top)
    if new_vars.length() == 0 and not has_err {
        check.soft_errorf(pos, NO_NEW_VAR, "no new variables on left side of :=")
        return
    }
    let scope_pos = end_pos(rhs[rhs.length() - 1])
    for obj in new_vars {
        check.declare(scope, nil, obj, scope_pos)
    }
}
