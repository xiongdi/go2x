// Copyright 2012 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
// This file implements typechecking of statements.

// X 0.0.3 — src/cmd/compile/internal/types2/stmt.x
module types2

import cmd.compile.internal.syntax
import x.constant
import internal.types.errors as .
import slices

// decl may be nil
function (mutable check: &Checker).func_body(decl: &DeclInfo, name: string, mutable sig: &Signature, mutable body: &syntax::BlockStmt, iota: constant::Value) {
    if check.conf.ignore_func_bodies {
        panic("function body not ignored")
    }
    if check.conf.trace {
        check.trace(body.pos(), "-- %s: %s", name, sig)
    }
    defer function(env: Environment, indent: integer) {
        check.environment = env
        check.indent = indent
    }(check.environment, check.indent)
    check.environment = Environment { decl: decl, scope: sig.scope, version: check.environment.version, iota: iota, sig: sig }
    check.indent = 0
    check.stmt_list(0, body.list)
    if check.environment.has_label and not check.conf.ignore_branch_errors {
        check.labels(body)
    }
    if sig.results_field.len() > 0 and not check.is_terminating(body, "") {
        check.error(body.rbrace, MISSING_RETURN, "missing return")
    }
    check.usage(sig.scope)
}

function (mutable check: &Checker).usage(scope: &Scope) {
    let need_use = function(kind: VarKind) -> boolean {
        return not (kind == RECV_VAR or kind == PARAM_VAR or kind == RESULT_VAR)
    }
    let mutable unused: [&Var] = nil
    for (name, elem) in scope.elems {
        elem = resolve(name, elem)
        {
            let (v, _) = try_as<&Var>(elem)
            if v != nil and need_use(v.kind_field) and not check.used_vars[v] {
                unused = unused.appending(v)
            }
        }
    }
    slices::sort_func(unused, function(a: &Var, b: &Var) -> integer {
        return cmp_pos_inner(a.object.pos_field, b.object.pos_field)
    })
    for v in unused {
        check.soft_errorf(v.object.pos_field, UNUSED_VAR, "declared and not used: %s", v.object.name_field)
    }
    for scope in scope.children {
        if not scope.is_func {
            check.usage(scope)
        }
    }
}

// StmtContext is a bitset describing which
// control-flow statements are permissible,
// and provides additional context information
// for better error messages.
newtype StmtContext = uint

// permissible control-flow statements
const BREAK_OK: StmtContext = 1

const CONTINUE_OK: StmtContext = 2

const FALLTHROUGH_OK: StmtContext = 4

// additional context information
const FINAL_SWITCH_CASE: StmtContext = 8

const IN_TYPE_SWITCH: StmtContext = 16

function (mutable check: &Checker).simple_stmt(s: syntax::Stmt) {
    if s != nil {
        check.stmt(0, s)
    }
}

function trim_trailing_empty_stmts(list: [syntax::Stmt]) -> [syntax::Stmt] {
    {
        let mutable i = list.length()
        while i > 0 {
            {
                let (_, ok) = try_as<&syntax::EmptyStmt>(list[i - 1])
                if not ok {
                    return list[..<i]
                }
            }
            i -= 1
        }
    }
    return nil
}

function (mutable check: &Checker).stmt_list(ctxt: StmtContext, mutable list: [syntax::Stmt]) {
    let ok = ctxt & FALLTHROUGH_OK != 0
    let inner = ctxt & ~(FALLTHROUGH_OK as StmtContext)
    list = trim_trailing_empty_stmts(list)
    for (i, s) in list {
        let mutable inner = inner
        if ok and i + 1 == list.length() {
            inner |= FALLTHROUGH_OK
        }
        check.stmt(inner, s)
    }
}

function (mutable check: &Checker).multiple_switch_defaults(list: [&syntax::CaseClause]) {
    let mutable first: &syntax::CaseClause = nil
    for c in list {
        if c.cases == nil {
            if first != nil {
                check.errorf(c, DUPLICATE_DEFAULT, "multiple defaults (first at %s)", first.pos())
            } else {
                first = c
            }
        }
    }
}

function (mutable check: &Checker).multiple_select_defaults(list: [&syntax::CommClause]) {
    let mutable first: &syntax::CommClause = nil
    for c in list {
        if c.comm == nil {
            if first != nil {
                check.errorf(c, DUPLICATE_DEFAULT, "multiple defaults (first at %s)", first.pos())
            } else {
                first = c
            }
        }
    }
}

function (mutable check: &Checker).open_scope(node: syntax::Node, comment: string) {
    let scope = new_scope(check.environment.scope, node.pos(), syntax::end_pos(node), comment)
    check.record_scope(node, scope)
    check.environment.scope = scope
}

function (mutable check: &Checker).close_scope() {
    check.environment.scope = check.environment.scope.parent()
}

function (mutable check: &Checker).suspended_call(keyword: string, call: syntax::Expr) {
    let mutable code = INVALID_DEFER
    if keyword == "go" {
        code = INVALID_GO
    }
    {
        let (_, ok) = try_as<&syntax::CallExpr>(call)
        if not ok {
            check.errorf(call, code, "expression in %s must be function call", keyword)
            check.use(call)
            return
        }
    }
    let mutable x = Operand {}
    let mutable msg: string = ""
    when check.raw_expr(nil, &x, call, nil, false) is {
        CONVERSION => {
            msg = "requires function call, not conversion"
        }
        EXPRESSION => {
            msg = "discards result of"
            code = UNUSED_RESULTS
        }
        STATEMENT => {
            return
        }
        _ => {
            panic("unreachable")
        }
    }
    check.errorf(&x, code, "%s %s %s", keyword, msg, &x)
}

// go_val returns the Go value for val, or nil.
function go_val(val: constant::Value) -> any {
    if val == nil {
        return nil
    }
    when val.kind() is {
        constant::INT => {
            {
                let (x, ok) = constant::int64_val(val)
                if ok {
                    return x
                }
            }
            {
                let (x, ok) = constant::uint64_val(val)
                if ok {
                    return x
                }
            }
        }
        constant::FLOAT => {
            {
                let (x, ok) = constant::float64_val(val)
                if ok {
                    return x
                }
            }
        }
        constant::STRING => {
            return constant::string_val(val)
        }
    }
    return nil
}

newtype ValueMap = {any: [ValueType]}

struct ValueType {
    pos: syntax::Pos,
    typ: Type,
}

function (mutable check: &Checker).case_values(mutable x: &Operand, values: [syntax::Expr], mutable seen: ValueMap) {
    label l:
    for e in values {
        let mutable v = Operand {}
        check.expr(nil, &v, e)
        if not x.is_valid() or not v.is_valid() {
            continue l
        }
        check.convert_untyped(&v, x.typ())
        if not v.is_valid() {
            continue l
        }
        let mutable res = v
        check.comparison(&res, x, syntax::EQL, true)
        if not res.is_valid() {
            continue l
        }
        if v.mode() != CONSTANT_ {
            continue l
        }
        {
            let val = go_val(v.val)
            if val != nil {
                for vt in seen[val] {
                    if identical(v.typ(), vt.typ) {
                        let mutable err = check.new_error(DUPLICATE_CASE)
                        err.addf(&v, "duplicate case %s in expression switch", &v)
                        err.addf(vt.pos, "previous case")
                        err.report()
                        continue l
                    }
                }
                seen[val] = seen[val].appending(ValueType { pos: v.pos(), typ: v.typ() })
            }
        }
    }
}

// Checker.is_nil reports whether the expression e denotes the predeclared value nil.
function (mutable check: &Checker).is_nil(e: syntax::Expr) -> boolean {
    {
        let (name, _) = try_as<&syntax::Name>(syntax::unparen(e))
        if name != nil {
            let (_, ok) = try_as<&Nil>(check.environment.lookup(name.value))
            return ok
        }
    }
    return false
}

// Checker.case_types typechecks the type expressions of a type case, checks for duplicate types
// using the seen map, and verifies that each type is valid with respect to the type of
// the operand x corresponding to the type switch expression. If that expression is not
// valid, x must be nil.
// switch <x>.(type) {
// case <types>: ...
// ...
// }
// caseTypes returns the case-specific type for a variable v introduced through a short
// variable declaration by the type switch:
// switch v := <x>.(type) {
// case <types>: // T is the type of <v> in this case
// ...
// }
// If there is exactly one type expression, T is the type of that expression. If there
// are multiple type expressions, or if predeclared nil is among the types, the result
// is the type of x. If x is invalid (nil), the result is the invalid type.
function (mutable check: &Checker).case_types(mutable x: &Operand, types: [syntax::Expr], mutable seen: {Type: syntax::Expr}) -> Type {
    let mutable t_1: Type = nil
    let mutable dummy = Operand {}
    label l:
    for e in types {
        if check.is_nil(e) {
            t_1 = nil
            check.expr(nil, &dummy, e)
        } else {
            t_1 = check.var_type(e)
            if not is_valid(t_1) {
                continue l
            }
        }
        for (t, other) in seen {
            if (t_1 == nil and t == nil) or (t_1 != nil and t != nil and identical(t_1, t)) {
                let mutable ts = "nil"
                if t_1 != nil {
                    ts = type_string(t_1, check.qualifier)
                }
                let mutable err = check.new_error(DUPLICATE_CASE)
                err.addf(e, "duplicate case %s in type switch", ts)
                err.addf(other, "previous case")
                err.report()
                continue l
            }
        }
        seen[t_1] = e
        if x != nil and t_1 != nil {
            check.type_assertion(e, x, t_1, true)
        }
    }
    if types.length() != 1 or t_1 == nil {
        t_1 = typ[INVALID]
        if x != nil {
            t_1 = x.typ()
        }
    }
    assert(t_1 != nil)
    return t_1
}

// TODO(gri) Once we are certain that typeHash is correct in all situations, use this version of caseTypes instead.
// (Currently it may be possible that different types have identical names and import paths due to ImporterFrom.)
function (mutable check: &Checker).case_types_currently_unused(mutable x: &Operand, xtyp: &Interface, types: [syntax::Expr], mutable seen: {string: syntax::Expr}) -> Type {
    let mutable t: Type = nil
    let mutable dummy = Operand {}
    label l:
    for e in types {
        let mutable hash: string = ""
        if check.is_nil(e) {
            check.expr(nil, &dummy, e)
            t = nil
            hash = "<nil>"
        } else {
            t = check.var_type(e)
            if not is_valid(t) {
                continue l
            }
            panic("enable typeHash(T, nil)")
        }
        {
            let other = seen[hash]
            if other != nil {
                let mutable ts = "nil"
                if t != nil {
                    ts = type_string(t, check.qualifier)
                }
                let mutable err = check.new_error(DUPLICATE_CASE)
                err.addf(e, "duplicate case %s in type switch", ts)
                err.addf(other, "previous case")
                err.report()
                continue l
            }
        }
        seen[hash] = e
        if t != nil {
            check.type_assertion(e, x, t, true)
        }
    }
    if types.length() != 1 or t == nil {
        t = typ[INVALID]
        if x != nil {
            t = x.typ()
        }
    }
    assert(t != nil)
    return t
}

// Checker.stmt typechecks statement s.
function (mutable check: &Checker).stmt(ctxt: StmtContext, s: syntax::Stmt) {
    if DEBUG {
        defer function(scope: &Scope) {
            {
                let p = recover()
                if p != nil {
                    panic(p)
                }
            }
            assert(scope == check.environment.scope)
        }(check.environment.scope)
    }
    defer check.process_delayed(check.delayed.length())
    let mutable inner = ctxt & ~((FALLTHROUGH_OK | FINAL_SWITCH_CASE | IN_TYPE_SWITCH) as StmtContext)
    {
        let s = s
        when s is type {
            &syntax::EmptyStmt => {
            }
            &syntax::DeclStmt as s => {
                check.decl_stmt(s.decl_list)
            }
            &syntax::LabeledStmt as s => {
                check.environment.has_label = true
                check.stmt(ctxt, s.stmt)
            }
            &syntax::ExprStmt as s => {
                if check.is_x_file() and check.try_x_chan_send_stmt(s) {
                    return
                }
                let mutable x = Operand {}
                let kind = check.raw_expr(nil, &x, s.x, nil, false)
                let mutable msg: string = ""
                let mutable code: Code = 0
                when x.mode() is {
                    BUILTIN => {
                        msg = "must be called"
                        code = UNCALLED_BUILTIN
                    }
                    TYPEXPR => {
                        msg = "is not an expression"
                        code = NOT_AN_EXPR
                    }
                    _ => {
                        if kind == STATEMENT {
                            return
                        }
                        msg = "is not used"
                        code = UNUSED_EXPR
                    }
                }
                check.errorf(&x, code, "%s %s", &x, msg)
            }
            &syntax::SendStmt as s => {
                let mutable ch = Operand {}
                let mutable val = Operand {}
                check.expr(nil, &ch, s.chan)
                check.generic_expr(&val, s.value, nil)
                if not ch.is_valid() or not val.is_valid() {
                    return
                }
                {
                    let elem = check.chan_elem(s, &ch, false)
                    if elem != nil {
                        check.assignment(&val, elem, "send")
                    }
                }
            }
            &syntax::AssignStmt as s => {
                if s.rhs == nil {
                    let mutable x = Operand {}
                    check.expr(nil, &x, s.lhs)
                    if not x.is_valid() {
                        return
                    }
                    if not all_numeric(x.typ()) {
                        check.errorf(s.lhs, NON_NUMERIC_INC_DEC, INVALID_OP + "%s%s%s (non-numeric type %s)", s.lhs, s.op, s.op, x.typ())
                        return
                    }
                    check.assign_var(s.lhs, nil, &x, "assignment")
                    return
                }
                let lhs = syntax::unpack_list_expr(s.lhs)
                let rhs = syntax::unpack_list_expr(s.rhs)
                when s.op is {
                    0 => {
                        check.assign_vars(lhs, rhs)
                        return
                    }
                    syntax::DEF => {
                        check.short_var_decl(s.pos(), lhs, rhs)
                        return
                    }
                }
                if lhs.length() != 1 or rhs.length() != 1 {
                    check.errorf(s, MULTI_VAL_ASSIGN_OP, "assignment operation %s requires single-valued expressions", s.op)
                    return
                }
                let mutable x = Operand {}
                check.binary(&x, nil, lhs[0], rhs[0], s.op)
                check.assign_var(lhs[0], nil, &x, "assignment")
            }
            &syntax::CallStmt as s => {
                let mutable kind = "go"
                if s.tok == syntax::DEFER {
                    kind = "defer"
                }
                check.suspended_call(kind, s.call)
            }
            &syntax::ReturnStmt as s => {
                let mutable res = check.environment.sig.results_field
                let results = syntax::unpack_list_expr(s.results)
                if results.length() == 0 and res.len() > 0 and res.vars[0].object.name_field != "" {
                    for obj in res.vars {
                        {
                            let alt = check.environment.lookup(obj.object.name_field)
                            if alt != nil and alt != obj {
                                let mutable err = check.new_error(OUT_OF_SCOPE_RESULT)
                                err.addf(s, "result parameter %s not in scope at return", obj.object.name_field)
                                err.addf(alt, "inner declaration of %s", obj)
                                err.report()
                            }
                        }
                    }
                } else {
                    let mutable lhs: [&Var] = nil
                    if res.len() > 0 {
                        lhs = res.vars
                    }
                    check.init_vars(lhs, results, s)
                }
            }
            &syntax::BranchStmt as s => {
                if s.label != nil {
                    check.environment.has_label = true
                    break
                }
                if check.conf.ignore_branch_errors {
                    break
                }
                when s.tok is {
                    syntax::BREAK => {
                        if ctxt & BREAK_OK == 0 {
                            check.error(s, MISPLACED_BREAK, "break not in for, switch, or select statement")
                        }
                    }
                    syntax::CONTINUE => {
                        if ctxt & CONTINUE_OK == 0 {
                            check.error(s, MISPLACED_CONTINUE, "continue not in for statement")
                        }
                    }
                    syntax::FALLTHROUGH => {
                        if ctxt & FALLTHROUGH_OK == 0 {
                            let mutable msg: string = ""
                            when {
                                ctxt & FINAL_SWITCH_CASE != 0 => {
                                    msg = "cannot fallthrough final case in switch"
                                }
                                ctxt & IN_TYPE_SWITCH != 0 => {
                                    msg = "cannot fallthrough in type switch"
                                }
                                _ => {
                                    msg = "fallthrough statement out of place"
                                }
                            }
                            check.error(s, MISPLACED_FALLTHROUGH, msg)
                        }
                    }
                    syntax::GOTO => {
                        check.errorf(s, INVALID_SYNTAX_TREE, "branch statement: %s", s.tok)
                    }
                    _ => {
                        check.errorf(s, INVALID_SYNTAX_TREE, "branch statement: %s", s.tok)
                    }
                }
            }
            &syntax::BlockStmt as s => {
                check.open_scope(s, "block")
                defer check.close_scope()
                check.stmt_list(inner, s.list)
            }
            &syntax::IfStmt as s => {
                check.open_scope(s, "if")
                defer check.close_scope()
                check.simple_stmt(s.init)
                let mutable x = Operand {}
                check.expr(nil, &x, s.cond)
                if x.is_valid() and not all_boolean(x.typ()) {
                    check.error(s.cond, INVALID_COND, "non-boolean condition in if statement")
                }
                check.stmt(inner, s.then)
                when s.else is type {
                    nil => {
                    }
                    &syntax::IfStmt, &syntax::BlockStmt => {
                        check.stmt(inner, s.else)
                    }
                    _ => {
                        check.error(s.else, INVALID_SYNTAX_TREE, "invalid else branch in if statement")
                    }
                }
            }
            &syntax::SwitchStmt as s => {
                inner |= BREAK_OK
                check.open_scope(s, "switch")
                defer check.close_scope()
                check.simple_stmt(s.init)
                {
                    let (g, _) = try_as<&syntax::TypeSwitchGuard>(s.tag)
                    if g != nil {
                        check.type_switch_stmt(inner | IN_TYPE_SWITCH, s, g)
                    } else {
                        check.switch_stmt(inner, s)
                    }
                }
            }
            &syntax::SelectStmt as s => {
                inner |= BREAK_OK
                check.multiple_select_defaults(s.body)
                for clause in s.body {
                    if clause == nil {
                        continue
                    }
                    let mutable valid = false
                    let mutable rhs: syntax::Expr = nil
                    when clause.comm is type {
                        nil, &syntax::SendStmt => {
                            valid = true
                        }
                        &syntax::AssignStmt as s => {
                            {
                                let (_, ok) = try_as<&syntax::ListExpr>(s.rhs)
                                if not ok {
                                    rhs = s.rhs
                                }
                            }
                        }
                        &syntax::ExprStmt as s => {
                            if check.is_x_file() and check.is_x_chan_send_expr(s.x) {
                                valid = true
                            } else {
                                rhs = s.x
                            }
                        }
                    }
                    if rhs != nil {
                        {
                            let (x, _) = try_as<&syntax::Operation>(syntax::unparen(rhs))
                            if x != nil and x.y == nil and x.op == syntax::RECV {
                                valid = true
                            } else if check.is_x_file() and check.is_x_chan_recv_expr(rhs) {
                                valid = true
                            }
                        }
                    }
                    if not valid {
                        check.error(clause.comm, INVALID_SELECT_CASE, "select case must be send or receive (possibly with assignment)")
                        continue
                    }
                    check.open_scope(clause, "case")
                    if clause.comm != nil {
                        check.stmt(inner, clause.comm)
                    }
                    check.stmt_list(inner, clause.body)
                    check.close_scope()
                }
            }
            &syntax::ForStmt as s => {
                inner |= BREAK_OK | CONTINUE_OK
                {
                    let (rclause, _) = try_as<&syntax::RangeClause>(s.init)
                    if rclause != nil {
                        let mutable s_key = rclause.lhs
                        let mutable s_value: syntax::Expr = nil
                        let mutable s_extra: syntax::Expr = nil
                        {
                            let (p, _) = try_as<&syntax::ListExpr>(s_key)
                            if p != nil {
                                if p.elem_list.length() < 2 {
                                    check.error(s, INVALID_SYNTAX_TREE, "invalid lhs in range clause")
                                    return
                                }
                                s_key = p.elem_list[0]
                                s_value = p.elem_list[1]
                                if p.elem_list.length() > 2 {
                                    s_extra = p.elem_list[2]
                                }
                            }
                        }
                        check.range_stmt(inner, s, s, s_key, s_value, s_extra, rclause.x, rclause.def)
                        break
                    }
                }
                check.open_scope(s, "for")
                defer check.close_scope()
                check.simple_stmt(s.init)
                if s.cond != nil {
                    let mutable x = Operand {}
                    check.expr(nil, &x, s.cond)
                    if x.is_valid() and not all_boolean(x.typ()) {
                        check.error(s.cond, INVALID_COND, "non-boolean condition in for statement")
                    }
                }
                check.simple_stmt(s.post)
                {
                    let (s, _) = try_as<&syntax::AssignStmt>(s.post)
                    if s != nil and s.op == syntax::DEF {
                        check.use(s.lhs)
                    }
                }
                check.stmt(inner, s.body)
            }
            _ => {
                check.error(s, INVALID_SYNTAX_TREE, "invalid statement")
            }
        }
    }
}

function (mutable check: &Checker).switch_stmt(inner: StmtContext, mutable s: &syntax::SwitchStmt) {
    let mutable x = Operand {}
    if s.tag != nil {
        check.expr(nil, &x, s.tag)
        check.assignment(&x, nil, "switch expression")
        if x.is_valid() and not comparable_val(x.typ()) and not has_nil(x.typ()) {
            check.errorf(&x, INVALID_EXPR_SWITCH, "cannot switch on %s (%s is not comparable)", &x, x.typ())
            x.invalidate()
        }
    } else {
        x.mode_ = CONSTANT_
        x.typ_ = typ[BOOL]
        x.val = constant::make_bool(true)
        let mutable pos = s.rbrace
        if s.body.length() > 0 {
            pos = s.body[0].pos()
        }
        x.expr = syntax::new_name(pos, "true")
    }
    check.multiple_switch_defaults(s.body)
    let seen = ValueMap::new()
    for (i, clause) in s.body {
        if clause == nil {
            check.error(clause, INVALID_SYNTAX_TREE, "incorrect expression switch case")
            continue
        }
        let mutable inner = inner
        if i + 1 < s.body.length() {
            inner |= FALLTHROUGH_OK
        } else {
            inner |= FINAL_SWITCH_CASE
        }
        check.case_values(&x, syntax::unpack_list_expr(clause.cases), seen)
        check.open_scope(clause, "case")
        check.stmt_list(inner, clause.body)
        check.close_scope()
    }
}

function (mutable check: &Checker).type_switch_stmt(inner: StmtContext, s: &syntax::SwitchStmt, guard: &syntax::TypeSwitchGuard) {
    let mutable lhs = guard.lhs
    if lhs != nil {
        if lhs.value == "_" {
            check.soft_errorf(lhs, NO_NEW_VAR, "no new variable on left side of :=")
            lhs = nil
        } else {
            check.record_def(lhs, nil)
        }
    }
    let mutable sx: &Operand = nil
    {
        let mutable x = Operand {}
        check.expr(nil, &x, guard.x)
        if x.is_valid() {
            if is_type_param(x.typ()) {
                check.errorf(&x, INVALID_TYPE_SWITCH, "cannot use type switch on type parameter value %s", &x)
            } else if is_interface(x.typ()) {
                sx = &x
            } else {
                check.errorf(&x, INVALID_TYPE_SWITCH, "%s is not an interface", &x)
            }
        }
    }
    check.multiple_switch_defaults(s.body)
    let mutable lhs_vars: [&Var] = nil
    let seen = ({Type: syntax::Expr})::new()
    for clause in s.body {
        if clause == nil {
            check.error(s, INVALID_SYNTAX_TREE, "incorrect type switch case")
            continue
        }
        let cases = syntax::unpack_list_expr(clause.cases)
        let t = check.case_types(sx, cases, seen)
        check.open_scope(clause, "case")
        if lhs != nil {
            let obj = new_var_inner(LOCAL_VAR, lhs.pos(), check.pkg, lhs.value, t)
            check.declare(check.environment.scope, nil, obj, clause.colon)
            check.record_implicit(clause, obj)
            lhs_vars = lhs_vars.appending(obj)
        }
        check.stmt_list(inner, clause.body)
        check.close_scope()
    }
    if lhs != nil {
        let mutable used: boolean = false
        for v in lhs_vars {
            if check.used_vars[v] {
                used = true
            }
            check.used_vars[v] = true
        }
        if not used {
            check.soft_errorf(lhs, UNUSED_VAR, "%s declared and not used", lhs.value)
        }
    }
}
