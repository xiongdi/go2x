// Copyright 2012 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
// This file implements typechecking of expressions.

// X 0.0.3 — src/cmd/compile/internal/types2/expr.x
module types2

import cmd.compile.internal.syntax
import fmt
import x.constant
import x.token
import internal.types.errors as .

newtype OpPredicates = {syntax::Operator: (Type) -> boolean}

let mutable unary_op_predicates: OpPredicates

function init() {
    unary_op_predicates = {
        syntax::ADD: all_numeric,
        syntax::SUB: all_numeric,
        syntax::XOR: all_integer,
        syntax::NOT: all_boolean,
    }
}

function (mutable check: &Checker).op(m: OpPredicates, mutable x: &Operand, op: syntax::Operator) -> boolean {
    {
        let pred = m[op]
        if pred != nil {
            if not pred(x.typ()) {
                check.errorf(x, UNDEFINED_OP, INVALID_OP + "operator %s not defined on %s", op, x)
                return false
            }
        } else {
            check.errorf(x, INVALID_SYNTAX_TREE, "unknown operator %s", op)
            return false
        }
    }
    return true
}

// op_pos returns the position of the operator if x is an operation;
// otherwise it returns the start position of x.
function op_pos(x: syntax::Expr) -> syntax::Pos {
    when x is type {
        nil => {
            return nopos
        }
        &syntax::Operation as op => {
            return op.pos()
        }
        _ => {
            return syntax::start_pos(x)
        }
    }
}

// op_name returns the name of the operation if x is an operation
// that might overflow; otherwise it returns the empty string.
function op_name(x: syntax::Expr) -> string {
    {
        let (e, _) = try_as<&syntax::Operation>(x)
        if e != nil {
            let op = e.op as integer
            if e.y == nil {
                if op < op2str1.length() {
                    return op2str1[op]
                }
            } else {
                if op < op2str2.length() {
                    return op2str2[op]
                }
            }
        }
    }
    return ""
}

let op2str1 = ([string; 17]) { "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "bitwise complement" }

// This is only used for operations that may cause overflow.
let op2str2 = ([string; 23]) { "", "", "", "", "", "", "", "", "", "", "", "", "", "addition", "subtraction", "", "bitwise XOR", "multiplication", "", "", "", "", "shift" }

function (mutable check: &Checker).unary(mutable x: &Operand, e: &syntax::Operation) {
    check.expr(nil, x, e.x)
    if not x.is_valid() {
        return
    }
    let mutable op = e.op
    when op is {
        syntax::AND => {
            {
                let (_, ok) = try_as<&syntax::CompositeLit>(syntax::unparen(e.x))
                if not ok and x.mode() != VARIABLE {
                    check.errorf(x, UNADDRESSABLE_OPERAND, INVALID_OP + "cannot take address of %s", x)
                    x.invalidate()
                    return
                }
            }
            x.mode_ = VALUE
            x.typ_ = &Pointer { base: x.typ() }
            return
        }
        syntax::RECV => {
            {
                let elem = check.chan_elem(x, x, true)
                if elem != nil and check.is_complete(elem) {
                    x.mode_ = COMMAOK
                    x.typ_ = elem
                    check.environment.has_call_or_recv = true
                    return
                }
            }
            x.invalidate()
            return
        }
        syntax::TILDE => {
            if not all_integer(x.typ()) {
                check.error(e, UNDEFINED_OP, "cannot use ~ outside of interface or type constraint")
                x.invalidate()
                return
            }
            check.error(e, UNDEFINED_OP, "cannot use ~ outside of interface or type constraint (use ^ for bitwise complement)")
            op = syntax::XOR
        }
    }
    if not check.op(unary_op_predicates, x, op) {
        x.invalidate()
        return
    }
    if x.mode() == CONSTANT_ {
        if x.val.kind() == constant::UNKNOWN {
            return
        }
        let mutable prec: uint = 0
        if is_unsigned(x.typ()) {
            prec = (check.conf.sizeof(x.typ()) * 8) as uint
        }
        x.val = constant::unary_op(op2tok[op], x.val, prec)
        x.expr = e
        check.overflow(x, op_pos(x.expr))
        return
    }
    x.mode_ = VALUE
}

// Checker.chan_elem returns the channel element type of x for a receive from x (recv == true)
// or send to x (recv == false) operation. If the operation is not valid, chanElem
// reports an error and returns nil.
function (mutable check: &Checker).chan_elem(pos: Poser, mutable x: &Operand, recv: boolean) -> Type {
    let (u, mutable err) = common_under(x.typ(), function(t: Type, u: Type) -> &TypeError {
        if u == nil {
            return type_errorf("no specific channel type")
        }
        let (ch, _) = try_as<&Chan>(u)
        if ch == nil {
            return type_errorf("non-channel %s", t)
        }
        if recv and ch.dir_field == SEND_ONLY {
            return type_errorf("send-only channel %s", t)
        }
        if not recv and ch.dir_field == RECV_ONLY {
            return type_errorf("receive-only channel %s", t)
        }
        return nil
    })
    if u != nil {
        return (assert_as<&Chan>(u)).elem_field
    }
    let cause = err.format(check)
    if recv {
        if is_type_param(x.typ()) {
            check.errorf(pos, INVALID_RECEIVE, INVALID_OP + "cannot receive from %s: %s", x, cause)
        } else {
            check.errorf(pos, INVALID_RECEIVE, INVALID_OP + "cannot receive from %s %s", cause, x)
        }
    } else {
        if is_type_param(x.typ()) {
            check.errorf(pos, INVALID_SEND, INVALID_OP + "cannot send to %s: %s", x, cause)
        } else {
            check.errorf(pos, INVALID_SEND, INVALID_OP + "cannot send to %s %s", cause, x)
        }
    }
    return nil
}

function is_shift(op: syntax::Operator) -> boolean {
    return op == syntax::SHL or op == syntax::SHR
}

function is_comparison(op: syntax::Operator) -> boolean {
    when op is {
        syntax::EQL, syntax::NEQ, syntax::LSS, syntax::LEQ, syntax::GTR, syntax::GEQ => {
            return true
        }
    }
    return false
}

// Checker.update_expr_type updates the type of x to typ and invokes itself
// recursively for the operands of x, depending on expression kind.
// If typ is still an untyped and not the final type, updateExprType
// only updates the recorded untyped type for x and possibly its
// operands. Otherwise (i.e., typ is not an untyped type anymore,
// or it is the final type for x), the type and value are recorded.
// Also, if x is a constant, it must be representable as a value of typ,
// and if x is the (formerly untyped) lhs operand of a non-constant
// shift, it must be an integer value.
function (mutable check: &Checker).update_expr_type(x: syntax::Expr, typ: Type, final: boolean) {
    let (mutable old, found) = check.untyped[x]
    if not found {
        return
    }
    when x is type {
        &syntax::BadExpr, &syntax::FuncLit, &syntax::CompositeLit, &syntax::IndexExpr, &syntax::SliceExpr, &syntax::AssertExpr, &syntax::ListExpr, &syntax::KeyValueExpr, &syntax::ArrayType, &syntax::StructType, &syntax::FuncType, &syntax::InterfaceType, &syntax::MapType, &syntax::ChanType as x => {
            if DEBUG {
                check.dump("%v: found old type(%s): %s (new: %s)", at_pos(x), x, old.typ, typ)
                panic("unreachable")
            }
            return
        }
        &syntax::CallExpr => {
        }
        &syntax::Name, &syntax::BasicLit, &syntax::SelectorExpr => {
        }
        &syntax::ParenExpr as x => {
            check.update_expr_type(x.x, typ, final)
        }
        &syntax::Operation as x => {
            if x.y == nil {
                if x.op == syntax::MUL {
                    if DEBUG {
                        panic("unimplemented")
                    }
                    return
                }
                if old.val != nil {
                    break
                }
                check.update_expr_type(x.x, typ, final)
                break
            }
            if old.val != nil {
                break
            }
            if is_comparison(x.op) {
            } else if is_shift(x.op) {
                check.update_expr_type(x.x, typ, final)
            } else {
                check.update_expr_type(x.x, typ, final)
                check.update_expr_type(x.y, typ, final)
            }
        }
        _ => {
            panic("unreachable")
        }
    }
    if not final and is_untyped(typ) {
        old.typ = assert_as<&Basic>(typ.underlying())
        check.untyped[x] = old
        return
    }
    check.untyped.remove(x)
    if old.is_lhs {
        if not all_integer(typ) {
            check.errorf(x, INVALID_SHIFT_OPERAND, INVALID_OP + "shifted operand %s (type %s) must be integer", x, typ)
            return
        }
    }
    if old.val != nil {
        let mutable c = Operand { mode_: old.mode, expr: x, typ_: old.typ, val: old.val, id: 0 }
        check.convert_untyped(&c, typ)
        if not c.is_valid() {
            return
        }
    }
    check.record_type_and_value(x, old.mode, typ, old.val)
}

// Checker.update_expr_val updates the value of x to val.
function (mutable check: &Checker).update_expr_val(x: syntax::Expr, val: constant::Value) {
    {
        let (mutable info, ok) = check.untyped[x]
        if ok {
            info.val = val
            check.untyped[x] = info
        }
    }
}

// Checker.implicit_type_and_value returns the implicit type of x when used in a context
// where the target type is expected. If no such implicit conversion is
// possible, it returns a nil Type and non-zero error code.
// If x is a constant operand, the returned constant.Value will be the
// representation of x in this context.
function (mutable check: &Checker).implicit_type_and_value(mutable x: &Operand, target: Type) -> (Type, constant::Value, Code) {
    if not x.is_valid() or is_typed(x.typ()) or not is_valid(target) {
        return (x.typ(), nil, 0)
    }
    if is_untyped(target) {
        {
            let m = max_type(x.typ(), target)
            if m != nil {
                return (m, nil, 0)
            }
        }
        return (nil, nil, INVALID_UNTYPED_CONVERSION)
    }
    if x.is_nil() {
        assert(is_untyped(x.typ()))
        if has_nil(target) {
            return (target, nil, 0)
        }
        return (nil, nil, INVALID_UNTYPED_CONVERSION)
    }
    when target.underlying() is type {
        &Basic as u => {
            if x.mode() == CONSTANT_ {
                let (v, code) = check.representation(x, u)
                if code != 0 {
                    return (nil, nil, code)
                }
                return (target, v, code)
            }
            when (assert_as<&Basic>(x.typ())).kind_field is {
                UNTYPED_BOOL => {
                    if not is_boolean(target) {
                        return (nil, nil, INVALID_UNTYPED_CONVERSION)
                    }
                }
                UNTYPED_INT, UNTYPED_RUNE, UNTYPED_FLOAT, UNTYPED_COMPLEX => {
                    if not is_numeric(target) {
                        return (nil, nil, INVALID_UNTYPED_CONVERSION)
                    }
                }
                UNTYPED_STRING => {
                    if not is_string(target) {
                        return (nil, nil, INVALID_UNTYPED_CONVERSION)
                    }
                }
                _ => {
                    return (nil, nil, INVALID_UNTYPED_CONVERSION)
                }
            }
        }
        &Interface as u => {
            if is_type_param(target) {
                if not under_is(target, function(u: Type) -> boolean {
                    if u == nil {
                        return false
                    }
                    let (t, _, _) = check.implicit_type_and_value(x, u)
                    return t != nil
                }) {
                    return (nil, nil, INVALID_UNTYPED_CONVERSION)
                }
                break
            }
            if not u.empty() {
                return (nil, nil, INVALID_UNTYPED_CONVERSION)
            }
            return (default(x.typ()), nil, 0)
        }
        _ => {
            return (nil, nil, INVALID_UNTYPED_CONVERSION)
        }
    }
    return (target, nil, 0)
}

// If switchCase is true, the operator op is ignored.
function (mutable check: &Checker).comparison(mutable x: &Operand, mutable y: &Operand, mutable op: syntax::Operator, switch_case: boolean) {
    if not is_valid(x.typ()) or not is_valid(y.typ()) {
        x.invalidate()
        return
    }
    if switch_case {
        op = syntax::EQL
    }
    let mutable err_op = x
    let mutable cause = ""
    let mutable code = MISMATCHED_TYPES
    let (mutable ok, _) = x.assignable_to(check, y.typ(), nil)
    if not ok {
        (ok, _) = y.assignable_to(check, x.typ(), nil)
    }
    if not ok {
        err_op = y
        cause = check.sprintf("mismatched types %s and %s", x.typ(), y.typ())
        jump error
    }
    code = UNDEFINED_OP
    when op is {
        syntax::EQL, syntax::NEQ => {
            when {
                x.is_nil() or y.is_nil() => {
                    let mutable typ_1 = x.typ()
                    if x.is_nil() {
                        typ_1 = y.typ()
                    }
                    if not has_nil(typ_1) {
                        err_op = y
                        jump error
                    }
                }
                not comparable_val(x.typ()) => {
                    err_op = x
                    cause = check.incomparable_cause(x.typ())
                    jump error
                }
                not comparable_val(y.typ()) => {
                    err_op = y
                    cause = check.incomparable_cause(y.typ())
                    jump error
                }
            }
        }
        syntax::LSS, syntax::LEQ, syntax::GTR, syntax::GEQ => {
            when {
                not all_ordered(x.typ()) => {
                    err_op = x
                    jump error
                }
                not all_ordered(y.typ()) => {
                    err_op = y
                    jump error
                }
            }
        }
        _ => {
            panic("unreachable")
        }
    }
    if x.mode() == CONSTANT_ and y.mode() == CONSTANT_ {
        x.val = constant::make_bool(constant::compare(x.val, op2tok[op], y.val))
    } else {
        x.mode_ = VALUE
        check.update_expr_type(x.expr, default(x.typ()), true)
        check.update_expr_type(y.expr, default(y.typ()), true)
    }
    x.typ_ = typ[UNTYPED_BOOL]
    return
    label error:
    if cause == "" {
        if is_type_param(x.typ()) or is_type_param(y.typ()) {
            if not is_type_param(x.typ()) {
                err_op = y
            }
            cause = check.sprintf("type parameter %s cannot use operator %s", err_op.typ(), op)
        } else {
            let mutable what = composite_kind(err_op.typ())
            if what == "" {
                what = check.sprintf("%s", err_op.typ())
            }
            cause = check.sprintf("operator %s not defined on %s", op, what)
        }
    }
    if switch_case {
        check.errorf(x, code, "invalid case %s in switch on %s (%s)", x.expr, y.expr, cause)
    } else {
        check.errorf(err_op, code, INVALID_OP + "%s %s %s (%s)", x.expr, op, y.expr, cause)
    }
    x.invalidate()
}

// Checker.incomparable_cause returns a more specific cause why typ is not comparable.
// If there is no more specific cause, the result is "".
function (check: &Checker).incomparable_cause(typ: Type) -> string {
    when typ.underlying() is type {
        &Slice, &Signature, &Map => {
            return composite_kind(typ) + " can only be compared to nil"
        }
    }
    return comparable_type(typ, true, nil).format(check)
}

// If e != nil, it must be the shift expression; it may be nil for non-constant shifts.
function (mutable check: &Checker).shift(mutable x: &Operand, mutable y: &Operand, e: syntax::Expr, op: syntax::Operator) {
    let mutable xval: constant::Value = nil
    if x.mode() == CONSTANT_ {
        xval = constant::to_int(x.val)
    }
    if all_integer(x.typ()) or (is_untyped(x.typ()) and xval != nil and xval.kind() == constant::INT) {
    } else {
        check.errorf(x, INVALID_SHIFT_OPERAND, INVALID_OP + "shifted operand %s must be integer", x)
        x.invalidate()
        return
    }
    let mutable yval: constant::Value = nil
    if y.mode() == CONSTANT_ {
        yval = constant::to_int(y.val)
        if yval.kind() == constant::INT and constant::sign(yval) < 0 {
            check.errorf(y, INVALID_SHIFT_COUNT, INVALID_OP + "negative shift count %s", y)
            x.invalidate()
            return
        }
        if is_untyped(y.typ()) {
            check.representable(y, typ[UINT])
            if not y.is_valid() {
                x.invalidate()
                return
            }
        }
    } else {
        when {
            all_integer(y.typ()) => {
                if not all_unsigned(y.typ()) and not check.verify_versionf(y, go1_13, INVALID_OP + "signed shift count %s", y) {
                    x.invalidate()
                    return
                }
            }
            is_untyped(y.typ()) => {
                check.convert_untyped(y, typ[UINT])
                if not y.is_valid() {
                    x.invalidate()
                    return
                }
            }
            _ => {
                check.errorf(y, INVALID_SHIFT_COUNT, INVALID_OP + "shift count %s must be integer", y)
                x.invalidate()
                return
            }
        }
    }
    if x.mode() == CONSTANT_ {
        if y.mode() == CONSTANT_ {
            if x.val.kind() == constant::UNKNOWN or y.val.kind() == constant::UNKNOWN {
                x.val = constant::make_unknown()
                if not is_integer(x.typ()) {
                    x.typ_ = typ[UNTYPED_INT]
                }
                return
            }
            // rhs must be within reasonable bounds in constant shifts
            const SHIFT_BOUND = 1023 - 1 + 52
            let (s, ok) = constant::uint64_val(yval)
            if not ok or s > SHIFT_BOUND {
                check.errorf(y, INVALID_SHIFT_COUNT, INVALID_OP + "invalid shift count %s", y)
                x.invalidate()
                return
            }
            if not is_integer(x.typ()) {
                x.typ_ = typ[UNTYPED_INT]
            }
            x.val = constant::shift(xval, op2tok[op], s as uint)
            x.expr = e
            check.overflow(x, op_pos(x.expr))
            return
        }
        if is_untyped(x.typ()) {
            {
                let (mutable info, found) = check.untyped[x.expr]
                if found {
                    info.is_lhs = true
                    check.untyped[x.expr] = info
                }
            }
            x.mode_ = VALUE
            return
        }
    }
    if not all_integer(x.typ()) {
        check.errorf(x, INVALID_SHIFT_OPERAND, INVALID_OP + "shifted operand %s must be integer", x)
        x.invalidate()
        return
    }
    x.mode_ = VALUE
}

let mutable binary_op_predicates: OpPredicates

function init() {
    binary_op_predicates = {
        syntax::ADD: all_numeric_or_string,
        syntax::SUB: all_numeric,
        syntax::MUL: all_numeric,
        syntax::DIV: all_numeric,
        syntax::REM: all_integer,
        syntax::AND: all_integer,
        syntax::OR: all_integer,
        syntax::XOR: all_integer,
        syntax::AND_NOT: all_integer,
        syntax::AND_AND: all_boolean,
        syntax::OR_OR: all_boolean,
    }
}

// If e != nil, it must be the binary expression; it may be nil for non-constant expressions
// (when invoked for an assignment operation where the binary expression is implicit).
function (mutable check: &Checker).binary(mutable x: &Operand, e: syntax::Expr, lhs: syntax::Expr, rhs: syntax::Expr, op: syntax::Operator) {
    let mutable y = Operand {}
    check.expr(nil, x, lhs)
    check.expr(nil, &y, rhs)
    if not x.is_valid() {
        return
    }
    if not y.is_valid() {
        x.invalidate()
        x.expr = y.expr
        return
    }
    if is_shift(op) {
        check.shift(x, &y, e, op)
        return
    }
    check.match_types(x, &y)
    if not x.is_valid() {
        return
    }
    if is_comparison(op) {
        check.comparison(x, &y, op, false)
        return
    }
    if not identical(x.typ(), y.typ()) {
        if is_valid(x.typ()) and is_valid(y.typ()) {
            if e != nil {
                check.errorf(x, MISMATCHED_TYPES, INVALID_OP + "%s (mismatched types %s and %s)", e, x.typ(), y.typ())
            } else {
                check.errorf(x, MISMATCHED_TYPES, INVALID_OP + "%s %s= %s (mismatched types %s and %s)", lhs, op, rhs, x.typ(), y.typ())
            }
        }
        x.invalidate()
        return
    }
    if not check.op(binary_op_predicates, x, op) {
        x.invalidate()
        return
    }
    if op == syntax::DIV or op == syntax::REM {
        if (x.mode() == CONSTANT_ or all_integer(x.typ())) and y.mode() == CONSTANT_ and constant::sign(y.val) == 0 {
            check.error(&y, DIV_BY_ZERO, INVALID_OP + "division by zero")
            x.invalidate()
            return
        }
        if x.mode() == CONSTANT_ and y.mode() == CONSTANT_ and is_complex(x.typ()) {
            let re = constant::real(y.val)
            let im = constant::imag(y.val)
            let re2 = constant::binary_op(re, token::MUL, re)
            let im2 = constant::binary_op(im, token::MUL, im)
            if constant::sign(re2) == 0 and constant::sign(im2) == 0 {
                check.error(&y, DIV_BY_ZERO, INVALID_OP + "division by zero")
                x.invalidate()
                return
            }
        }
    }
    if x.mode() == CONSTANT_ and y.mode() == CONSTANT_ {
        if x.val.kind() == constant::UNKNOWN or y.val.kind() == constant::UNKNOWN {
            x.val = constant::make_unknown()
            return
        }
        let mutable tok = op2tok[op]
        if op == syntax::DIV and is_integer(x.typ()) {
            tok = token::QUO_ASSIGN
        }
        x.val = constant::binary_op(x.val, tok, y.val)
        x.expr = e
        check.overflow(x, op_pos(x.expr))
        return
    }
    x.mode_ = VALUE
}

// Checker.match_types attempts to convert any untyped types x and y such that they match.
// If an error occurs, x.mode is set to invalid.
function (mutable check: &Checker).match_types(mutable x: &Operand, mutable y: &Operand) {
    let may_convert = function(mutable x: &Operand, mutable y: &Operand) -> boolean {
        if is_typed(x.typ()) and is_typed(y.typ()) {
            return false
        }
        if all_numeric(x.typ()) != all_numeric(y.typ()) {
            return false
        }
        if is_non_type_param_interface(x.typ()) or is_non_type_param_interface(y.typ()) {
            return true
        }
        if all_boolean(x.typ()) != all_boolean(y.typ()) {
            return false
        }
        if all_string(x.typ()) != all_string(y.typ()) {
            return false
        }
        if x.is_nil() {
            return has_nil(y.typ())
        }
        if y.is_nil() {
            return has_nil(x.typ())
        }
        if is_pointer(x.typ()) or is_pointer(y.typ()) {
            return false
        }
        return true
    }
    if may_convert(x, y) {
        check.convert_untyped(x, y.typ())
        if not x.is_valid() {
            return
        }
        check.convert_untyped(y, x.typ())
        if not y.is_valid() {
            x.invalidate()
            return
        }
    }
}

// ExprKind describes the kind of an expression; the kind
// determines if an expression is valid in 'statement context'.
newtype ExprKind = integer

const CONVERSION: ExprKind = 0

const EXPRESSION: ExprKind = 1

const STATEMENT: ExprKind = 2

// Target represent the (signature) type and description of the LHS
// variable of an assignment, or of a function result variable.
struct Target {
    sig: &Signature,
    typ: Type,
    desc: string,
}

// new_target creates a new target for the given type and description.
// The result is nil if typ is not a signature.
function new_target(typ: Type, desc: string) -> &Target {
    if typ != nil {
        {
            let (u, _) = common_under(typ, nil)
            if u != nil {
                {
                    let (sig, _) = try_as<&Signature>(u)
                    if sig != nil {
                        return &Target { sig: sig, typ: typ, desc: desc }
                    }
                }
            }
        }
    }
    return nil
}

function (mutable check: &Checker).new_x_target(typ: Type, desc: string) -> &Target {
    {
        let t = new_target(typ, desc)
        if t != nil {
            return t
        }
    }
    if check.is_x_file() and typ != nil {
        return &Target { typ: typ, desc: desc }
    }
    return nil
}

// Checker.raw_expr typechecks expression e and initializes x with the expression
// value or type. If an error occurred, x.mode is set to invalid.
// If a non-nil target T is given and e is a generic function,
// T is used to infer the type arguments for e.
// If hint != nil, it is the type of a composite literal element.
// If allowGeneric is set, the operand type may be an uninstantiated
// parameterized type or function value.
function (mutable check: &Checker).raw_expr(t: &Target, x: &Operand, e: syntax::Expr, hint: Type, allow_generic: boolean) -> ExprKind {
    if check.conf.trace {
        check.trace(e.pos(), "-- expr %s", e)
        check.indent += 1
        defer function() {
            check.indent -= 1
            check.trace(e.pos(), "=> %s", x)
        }()
    }
    let kind = check.expr_internal(t, x, e, hint)
    if not allow_generic {
        check.non_generic(t, x)
    }
    check.record(x)
    return kind
}

// If x is a generic type, or a generic function whose type arguments cannot be inferred
// from a non-nil target T, nonGeneric reports an error and invalidates x.mode and x.typ.
// Otherwise it leaves x alone.
function (mutable check: &Checker).non_generic(t_1: &Target, mutable x: &Operand) {
    if not x.is_valid() or x.mode() == NOVALUE {
        return
    }
    let mutable what: string = ""
    when x.typ() is type {
        &Alias, &Named as t => {
            if is_generic(t) {
                what = "type"
            }
        }
        &Signature as t => {
            if t.tparams != nil {
                if ENABLE_REVERSE_TYPE_INFERENCE and t_1 != nil and t_1.sig != nil {
                    check.func_inst(t_1, x.pos(), x, nil, true)
                    return
                }
                what = "function"
            }
        }
    }
    if what != "" {
        check.errorf(x.expr, WRONG_TYPE_ARG_COUNT, "cannot use generic %s %s without instantiation", what, x.expr)
        x.invalidate()
        x.typ_ = typ[INVALID]
    }
}

// Checker.expr_internal contains the core of type checking of expressions.
// Must only be called by rawExpr.
// (See rawExpr for an explanation of the parameters.)
function (mutable check: &Checker).expr_internal(mutable t: &Target, mutable x: &Operand, e: syntax::Expr, hint: Type) -> ExprKind {
    x.invalidate()
    x.typ_ = typ[INVALID]
    {
        let e = e
        when e is type {
            nil => {
                panic("unreachable")
            }
            &syntax::BadExpr => {
                jump error
            }
            &syntax::Name as e => {
                check.ident(x, e, false)
            }
            &syntax::DotsType as e => {
                check.error(e, INVALID_SYNTAX_TREE, "invalid use of ...")
                jump error
            }
            &syntax::BasicLit as e => {
                if e.bad {
                    jump error
                }
                check.basic_lit(x, e)
                if not x.is_valid() {
                    jump error
                }
            }
            &syntax::FuncLit as e => {
                check.func_lit(x, e)
                if not x.is_valid() {
                    jump error
                }
            }
            &syntax::CompositeLit as e => {
                let mutable h = hint
                if h == nil and check.is_x_file() and t != nil {
                    h = t.typ
                }
                check.composite_lit(x, e, h)
                if not x.is_valid() {
                    jump error
                }
            }
            &syntax::ParenExpr as e => {
                let kind = check.raw_expr(nil, x, e.x, nil, false)
                x.expr = e
                return kind
            }
            &syntax::SelectorExpr as e => {
                check.selector(x, e, false)
            }
            &syntax::IndexExpr as e => {
                if check.index_expr(x, e) {
                    if not ENABLE_REVERSE_TYPE_INFERENCE {
                        t = nil
                    }
                    check.func_inst(t, e.pos(), x, e, true)
                }
                if not x.is_valid() {
                    jump error
                }
            }
            &syntax::SliceExpr as e => {
                check.slice_expr(x, e)
                if not x.is_valid() {
                    jump error
                }
            }
            &syntax::AssertExpr as e => {
                check.expr(nil, x, e.x)
                if not x.is_valid() {
                    jump error
                }
                if e.type == nil {
                    check.error(e, INVALID_SYNTAX_TREE, "invalid use of AssertExpr")
                    jump error
                }
                if is_type_param(x.typ()) {
                    check.errorf(x, INVALID_ASSERT, INVALID_OP + "cannot use type assertion on type parameter value %s", x)
                    jump error
                }
                {
                    let (_, ok) = try_as<&Interface>(x.typ().underlying())
                    if not ok {
                        check.errorf(x, INVALID_ASSERT, INVALID_OP + "%s is not an interface", x)
                        jump error
                    }
                }
                let t = check.var_type(e.type)
                if not is_valid(t) {
                    jump error
                }
                if not check.is_complete(t) {
                    jump error
                }
                check.type_assertion(e, x, t, false)
                x.mode_ = COMMAOK
                x.typ_ = t
            }
            &syntax::TypeSwitchGuard as e => {
                check.error(e, INVALID_SYNTAX_TREE, "use of .(type) outside type switch")
                check.use(e.x)
                jump error
            }
            &syntax::CallExpr as e => {
                return check.call_expr(x, e)
            }
            &syntax::ListExpr as e => {
                check.error(e, INVALID_SYNTAX_TREE, "unexpected list of expressions")
                jump error
            }
            &syntax::Operation as e => {
                if e.y == nil {
                    if e.op == syntax::MUL {
                        check.expr_or_type(x, e.x, false)
                        when x.mode() is {
                            INVALID_inner => {
                                jump error
                            }
                            TYPEXPR => {
                                check.valid_var_type(e.x, x.typ())
                                x.typ_ = &Pointer { base: x.typ() }
                            }
                            _ => {
                                let mutable base: Type = nil
                                if not under_is(x.typ(), function(u: Type) -> boolean {
                                    let (p, _) = try_as<&Pointer>(u)
                                    if p == nil {
                                        check.errorf(x, INVALID_INDIRECTION, INVALID_OP + "cannot indirect %s", x)
                                        return false
                                    }
                                    if base != nil and not identical(p.base, base) {
                                        check.errorf(x, INVALID_INDIRECTION, INVALID_OP + "pointers of %s must have identical base types", x)
                                        return false
                                    }
                                    base = p.base
                                    return true
                                }) {
                                    jump error
                                }
                                if not check.is_complete(base) {
                                    jump error
                                }
                                x.mode_ = VARIABLE
                                x.typ_ = base
                            }
                        }
                        break
                    }
                    check.unary(x, e)
                    if not x.is_valid() {
                        jump error
                    }
                    if e.op == syntax::RECV {
                        x.expr = e
                        return STATEMENT
                    }
                    break
                }
                check.binary(x, e, e.x, e.y, e.op)
                if not x.is_valid() {
                    jump error
                }
            }
            &syntax::KeyValueExpr as e => {
                check.error(e, INVALID_SYNTAX_TREE, "no key:value expected")
                jump error
            }
            &syntax::ArrayType, &syntax::SliceType, &syntax::StructType, &syntax::FuncType, &syntax::InterfaceType, &syntax::MapType, &syntax::ChanType as e => {
                x.mode_ = TYPEXPR
                x.typ_ = check.typ(e)
            }
            _ => {
                panic(fmt::sprintf("%s: unknown expression type %T", at_pos(e), e))
            }
        }
    }
    x.expr = e
    return EXPRESSION
    label error:
    x.invalidate()
    x.expr = e
    return STATEMENT
}

// key_val maps a complex, float, integer, string or boolean constant value
// to the corresponding complex128, float64, int64, uint64, string, or bool
// Go value if possible; otherwise it returns x.
// A complex constant that can be represented as a float (such as 1.2 + 0i)
// is returned as a floating point value; if a floating point value can be
// represented as an integer (such as 1.0) it is returned as an integer value.
// This ensures that constants of different kind but equal value (such as
// 1.0 + 0i, 1.0, 1) result in the same value.
function key_val(mutable x: constant::Value) -> any {
    when x.kind() is {
        constant::COMPLEX => {
            let f = constant::to_float(x)
            if f.kind() != constant::FLOAT {
                let (r, _) = constant::float64_val(constant::real(x))
                let (i, _) = constant::float64_val(constant::imag(x))
                return complex(r, i)
            }
            x = f
            {
                let i = constant::to_int(x)
                if i.kind() != constant::INT {
                    let (v, _) = constant::float64_val(x)
                    return v
                }
                x = i
            }
            {
                {
                    let (v, ok) = constant::int64_val(x)
                    if ok {
                        return v
                    }
                }
                {
                    let (v, ok) = constant::uint64_val(x)
                    if ok {
                        return v
                    }
                }
            }
        }
        constant::FLOAT => {
            let i = constant::to_int(x)
            if i.kind() != constant::INT {
                let (v, _) = constant::float64_val(x)
                return v
            }
            x = i
            {
                {
                    let (v, ok) = constant::int64_val(x)
                    if ok {
                        return v
                    }
                }
                {
                    let (v, ok) = constant::uint64_val(x)
                    if ok {
                        return v
                    }
                }
            }
        }
        constant::INT => {
            {
                let (v, ok) = constant::int64_val(x)
                if ok {
                    return v
                }
            }
            {
                let (v, ok) = constant::uint64_val(x)
                if ok {
                    return v
                }
            }
        }
        constant::STRING => {
            return constant::string_val(x)
        }
        constant::BOOL => {
            return constant::bool_val(x)
        }
    }
    return x
}

// Checker.type_assertion checks x.(T). The type of x must be an interface.
function (mutable check: &Checker).type_assertion(e: syntax::Expr, mutable x: &Operand, t: Type, type_switch: boolean) {
    let mutable cause: string = ""
    if check.assertable_to(x.typ(), t, &cause) {
        return
    }
    if type_switch {
        check.errorf(e, IMPOSSIBLE_ASSERT, "impossible type switch case: %s\n\t%s cannot have dynamic type %s %s", e, x, t, cause)
        return
    }
    check.errorf(e, IMPOSSIBLE_ASSERT, "impossible type assertion: %s\n\t%s does not implement %s %s", e, t, x.typ(), cause)
}

// Checker.expr typechecks expression e and initializes x with the expression value.
// If a non-nil target T is given and e is a generic function or
// a function call, T is used to infer the type arguments for e.
// The result must be a single value.
// If an error occurred, x.mode is set to invalid.
function (mutable check: &Checker).expr(t: &Target, x: &Operand, e: syntax::Expr) {
    check.raw_expr(t, x, e, nil, false)
    check.exclude(x, (1 << NOVALUE) | (1 << BUILTIN) | (1 << TYPEXPR))
    check.single_value(x)
}

// Checker.generic_expr is like expr but the result may also be generic.
function (mutable check: &Checker).generic_expr(x: &Operand, e: syntax::Expr, hint: Type) {
    check.raw_expr(nil, x, e, hint, true)
    check.exclude(x, (1 << NOVALUE) | (1 << BUILTIN) | (1 << TYPEXPR))
    check.single_value(x)
}

// Checker.multi_expr typechecks e and returns its value (or values) in list.
// If allowCommaOk is set and e is a map index, comma-ok, or comma-err
// expression, the result is a two-element list containing the value
// of e, and an untyped bool value or an error value, respectively.
// If an error occurred, list[0] is not valid.
function (mutable check: &Checker).multi_expr(e: syntax::Expr, allow_comma_ok: boolean) -> ([&Operand], boolean) {
    let mutable list: [&Operand] = nil
    let mutable comma_ok: boolean = false
    let mutable x = Operand {}
    check.raw_expr(nil, &x, e, nil, false)
    check.exclude(&x, (1 << NOVALUE) | (1 << BUILTIN) | (1 << TYPEXPR))
    {
        let (mutable t, ok) = try_as<&Tuple>(x.typ())
        if ok and x.is_valid() {
            list = ([&Operand])::with_length(t.len())
            for (i, v) in t.vars {
                let dummy = syntax::new_name(syntax::start_pos(e), nth(i + 1, "function result"))
                list[i] = &Operand { mode_: VALUE, expr: dummy, typ_: v.object.typ }
            }
            return (list, comma_ok)
        }
    }
    list = [&x]
    if allow_comma_ok and (x.mode() == MAPINDEX or x.mode() == COMMAOK or x.mode() == COMMAERR) {
        let mutable what: string = "ok value of (comma, ok) expression"
        let mutable typ_1: Type = typ[UNTYPED_BOOL]
        if x.mode() == COMMAERR {
            what = "err value of (comma, err) expression"
            typ_1 = universe_error
        }
        let dummy = syntax::new_name(syntax::start_pos(e), what)
        let x2 = &Operand { mode_: VALUE, expr: dummy, typ_: typ_1 }
        list = list.appending(x2)
        comma_ok = true
    }
    return (list, comma_ok)
}

// nth returns a string of the form "nth " + what, where nth
// stands for 1st, 2nd, 3rd, 4th, etc. depending on n.
function nth(n: integer, what: string) -> string {
    let mutable ext: string = ""
    when n is {
        1 => {
            ext = "st"
        }
        2 => {
            ext = "nd"
        }
        3 => {
            ext = "rd"
        }
        _ => {
            ext = "th"
        }
    }
    return fmt::sprintf("%d%s %s", n, ext, what)
}

// Checker.expr_or_type typechecks expression or type e and initializes x with the expression value or type.
// If allowGeneric is set, the operand type may be an uninstantiated parameterized type or function
// value.
// If an error occurred, x.mode is set to invalid.
function (mutable check: &Checker).expr_or_type(x: &Operand, e: syntax::Expr, allow_generic: boolean) {
    check.raw_expr(nil, x, e, nil, allow_generic)
    check.exclude(x, 1 << NOVALUE)
    check.single_value(x)
}

// Checker.exclude reports an error if x.mode is in modeset and sets x.mode to invalid.
// The modeset may contain any of 1<<novalue, 1<<builtin, 1<<typexpr.
function (mutable check: &Checker).exclude(mutable x: &Operand, modeset: uint) {
    if modeset & (1 << x.mode()) != 0 {
        let mutable msg: string = ""
        let mutable code: Code = 0
        when x.mode() is {
            NOVALUE => {
                if modeset & (1 << TYPEXPR) != 0 {
                    msg = "%s used as value"
                } else {
                    msg = "%s used as value or type"
                }
                code = TOO_MANY_VALUES
            }
            BUILTIN => {
                msg = "%s must be called"
                code = UNCALLED_BUILTIN
            }
            TYPEXPR => {
                msg = "%s is not an expression"
                code = NOT_AN_EXPR
            }
            _ => {
                panic("unreachable")
            }
        }
        check.errorf(x, code, msg, x)
        x.invalidate()
    }
}

// Checker.single_value reports an error if x describes a tuple and sets x.mode to invalid.
function (mutable check: &Checker).single_value(mutable x: &Operand) {
    if x.mode() == VALUE {
        {
            let (mutable t, ok) = try_as<&Tuple>(x.typ())
            if ok {
                assert(t.len() != 1)
                check.errorf(x, TOO_MANY_VALUES, "multiple-value %s in single-value context", x)
                x.invalidate()
            }
        }
    }
}

// op2tok translates syntax.Operators into token.Tokens.
let op2tok = ([token::Token; 24]) { 0, token::ILLEGAL, token::NOT, token::ILLEGAL, 0, token::LOR, token::LAND, token::EQL, token::NEQ, token::LSS, token::LEQ, token::GTR, token::GEQ, token::ADD, token::SUB, token::OR, token::XOR, token::MUL, token::QUO, token::REM, token::AND, token::AND_NOT, token::SHL, token::SHR }
