// Copyright 2009 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module typecheck

import fmt
import x.constant
import strings
import cmd.compile.internal.base
import cmd.compile.internal.ir
import cmd.compile.internal.types
import cmd.internal.src
import unsafe as _

//x:linkname assign_expr cmd/compile/internal/typecheck.AssignExpr
export function assign_expr(n: ir::Node) -> ir::Node {
    return typecheck(n, CTX_EXPR | CTX_ASSIGN)
}

//x:linkname expr cmd/compile/internal/typecheck.Expr
export function expr(n: ir::Node) -> ir::Node {
    return typecheck(n, CTX_EXPR)
}

//x:linkname stmt cmd/compile/internal/typecheck.Stmt
export function stmt(n: ir::Node) -> ir::Node {
    return typecheck(n, CTX_STMT)
}

//x:linkname exprs cmd/compile/internal/typecheck.Exprs
export function exprs(exprs_inner: [ir::Node]) {
    typecheckslice(exprs_inner, CTX_EXPR)
}

//x:linkname stmts cmd/compile/internal/typecheck.Stmts
export function stmts(stmts_inner: [ir::Node]) {
    typecheckslice(stmts_inner, CTX_STMT)
}

//x:linkname call cmd/compile/internal/typecheck.Call
export function call(pos: src::XPos, callee_inner: ir::Node, args: [ir::Node], dots: boolean) -> ir::Node {
    let call_inner = ir::new_call_expr(pos, ir::OCALL, callee_inner, args)
    call_inner.is_ddd = dots
    return typecheck(call_inner, CTX_STMT | CTX_EXPR)
}

//x:linkname callee cmd/compile/internal/typecheck.Callee
export function callee(n: ir::Node) -> ir::Node {
    return typecheck(n, CTX_EXPR | CTX_CALLEE)
}

//x:linkname trace_indent cmd/compile/internal/typecheck.traceIndent
let mutable trace_indent: [byte]

//x:linkname trace_print cmd/compile/internal/typecheck.tracePrint
function trace_print(title: string, mutable n: ir::Node) -> (np: &ir::Node) -> unit {
    let indent = trace_indent
    let mutable pos: string = ""
    let mutable op: string = ""
    let mutable tc: uint8 = 0
    if n != nil {
        pos = base::fmt_pos(n.pos())
        op = n.op().string()
        tc = n.typecheck()
    }
    types::skip_size_for_tracing = true
    defer function() {
        types::skip_size_for_tracing = false
    }()
    fmt::printf("%s: %s%s %p %s %v tc=%d\n", pos, indent, title, n, op, n, tc)
    trace_indent = trace_indent.extend(". ")
    return function(np: &ir::Node) {
        trace_indent = trace_indent[..<trace_indent.length() - 2]
        if np != nil {
            n = *np
        }
        let mutable tc_inner: uint8 = 0
        let mutable typ: &types::Type = nil
        if n != nil {
            pos = base::fmt_pos(n.pos())
            op = n.op().string()
            tc_inner = n.typecheck()
            typ = n.type()
        }
        types::skip_size_for_tracing = true
        defer function() {
            types::skip_size_for_tracing = false
        }()
        fmt::printf("%s: %s=> %p %s %v tc=%d type=%L\n", pos, indent, n, op, n, tc_inner, typ)
    }
}

const CTX_STMT = 1 << 0
const CTX_EXPR = 1 << 1
const CTX_TYPE = 1 << 2
const CTX_CALLEE = 1 << 3
const CTX_MULTI_OK = 1 << 4
const CTX_ASSIGN = 1 << 5

function typecheckslice(l: [ir::Node], top: integer) {
    for i in 0..<l.length() {
        l[i] = typecheck(l[i], top)
    }
}

//x:linkname typekind_inner cmd/compile/internal/typecheck._typekind
let typekind_inner = ([string]) { types::TINT: "int", types::TUINT: "uint", types::TINT8: "int8", types::TUINT8: "uint8", types::TINT16: "int16", types::TUINT16: "uint16", types::TINT32: "int32", types::TUINT32: "uint32", types::TINT64: "int64", types::TUINT64: "uint64", types::TUINTPTR: "uintptr", types::TCOMPLEX64: "complex64", types::TCOMPLEX128: "complex128", types::TFLOAT32: "float32", types::TFLOAT64: "float64", types::TBOOL: "bool", types::TSTRING: "string", types::TPTR: "pointer", types::TUNSAFEPTR: "unsafe.Pointer", types::TSTRUCT: "struct", types::TINTER: "interface", types::TCHAN: "chan", types::TMAP: "map", types::TARRAY: "array", types::TSLICE: "slice", types::TFUNC: "func", types::TNIL: "nil", types::TIDEAL: "untyped number" }

function typekind(t: &types::Type) -> string {
    if t.is_untyped() {
        return fmt::sprintf("%v", t)
    }
    let et = t.kind()
    if (et as integer) < typekind_inner.length() {
        let s = typekind_inner[et]
        if s != "" {
            return s
        }
    }
    return fmt::sprintf("etype=%d", et)
}

// typecheck type checks node n.
// The result of typecheck MUST be assigned back to n, e.g.
//
//	n.Left = typecheck(n.Left, top)
function typecheck(mutable n: ir::Node, top: integer) -> ir::Node {
    let mutable res: ir::Node = nil
    _ = res
    function() {
        if n == nil {
            res = nil
            return
        }
        if base::ENABLE_TRACE and base::flag.lower_t {
            defer trace_print("typecheck", n)(&res)
        }
        let lno = ir::set_pos(n)
        defer function() {
            base::pos = lno
        }()
        if (n.typecheck() == 1) or (n.typecheck() == 3) {
            when n.op() is {
                ir::ONAME => {
                    break
                }
                _ => {
                    res = n
                    return
                }
            }
        }
        if n.typecheck() == 2 {
            base::fatalf_at(n.pos(), "typechecking loop")
        }
        n.set_typecheck(2)
        n = typecheck1(n, top)
        n.set_typecheck(1)
        let t = n.type()
        if (t != nil) and not t.is_func_arg_struct() and (n.op() != ir::OTYPE) {
            when t.kind() is {
                types::TFUNC, types::TANY, types::TFORW, types::TIDEAL, types::TNIL, types::TBLANK => {
                    break
                }
                _ => {
                    types::check_size(t)
                }
            }
        }
        res = n
        return
    }()
    return res
}

// indexlit implements typechecking of untyped values as
// array/slice indexes. It is almost equivalent to DefaultLit
// but also accepts untyped numeric values representable as
// value of type int (see also checkmake for comparison).
// The result of indexlit MUST be assigned back to n, e.g.
//
//	n.Left = indexlit(n.Left)
function indexlit(n: ir::Node) -> ir::Node {
    if (n != nil) and (n.type() != nil) and (n.type().kind() == types::TIDEAL) {
        return default_lit(n, types::types[types::TINT])
    }
    return n
}

// typecheck1 should ONLY be called from typecheck.
function typecheck1(mutable n: ir::Node, top: integer) -> ir::Node {
    while n.op() == ir::OPAREN {
        n = assert_as<&ir::ParenExpr>(n).x
    }
    when n.op() is {
        _ => {
            ir::dump("typecheck", n)
            base::fatalf("typecheck %v", n.op())
            panic("unreachable")
        }
        ir::ONAME => {
            let mutable n_inner = assert_as<&ir::Name>(n)
            if n_inner.builtin_op != 0 {
                if (top & CTX_CALLEE) == 0 {
                    base::errorf("use of builtin %v not in function call", n_inner.sym())
                    n_inner.set_type(nil)
                    return n_inner
                }
                return n_inner
            }
            if (top & CTX_ASSIGN) == 0 {
                if ir::is_blank(n_inner) {
                    base::errorf("cannot use _ as value")
                    n_inner.set_type(nil)
                    return n_inner
                }
                n_inner.set_used(true)
            }
            return n_inner
        }
        ir::ODEREF => {
            let mutable n_inner_2 = assert_as<&ir::StarExpr>(n)
            return tc_star(n_inner_2, top)
        }
        ir::OASOP => {
            let mutable n_inner_3 = assert_as<&ir::AssignOpStmt>(n)
            (n_inner_3.x, n_inner_3.y) = (expr(n_inner_3.x), expr(n_inner_3.y))
            checkassign(n_inner_3.x)
            if n_inner_3.inc_dec and not okforarith[n_inner_3.x.type().kind()] {
                base::errorf("invalid operation: %v (non-numeric type %v)", n_inner_3, n_inner_3.x.type())
                return n_inner_3
            }
            when n_inner_3.as_op is {
                ir::OLSH, ir::ORSH => {
                    (n_inner_3.x, n_inner_3.y, _) = tc_shift(n_inner_3, n_inner_3.x, n_inner_3.y)
                }
                ir::OADD, ir::OAND, ir::OANDNOT, ir::ODIV, ir::OMOD, ir::OMUL, ir::OOR, ir::OSUB, ir::OXOR => {
                    (n_inner_3.x, n_inner_3.y, _) = tc_arith(n_inner_3, n_inner_3.as_op, n_inner_3.x, n_inner_3.y)
                }
                _ => {
                    base::fatalf("invalid assign op: %v", n_inner_3.as_op)
                }
            }
            return n_inner_3
        }
        ir::OANDAND, ir::OOROR => {
            let mutable n_inner_4 = assert_as<&ir::LogicalExpr>(n)
            (n_inner_4.x, n_inner_4.y) = (expr(n_inner_4.x), expr(n_inner_4.y))
            if (n_inner_4.x.type() == nil) or (n_inner_4.y.type() == nil) {
                n_inner_4.set_type(nil)
                return n_inner_4
            }
            if not n_inner_4.x.type().is_boolean() {
                base::errorf("invalid operation: %v (operator %v not defined on %s)", n_inner_4, n_inner_4.op(), typekind(n_inner_4.x.type()))
                n_inner_4.set_type(nil)
                return n_inner_4
            }
            if not n_inner_4.y.type().is_boolean() {
                base::errorf("invalid operation: %v (operator %v not defined on %s)", n_inner_4, n_inner_4.op(), typekind(n_inner_4.y.type()))
                n_inner_4.set_type(nil)
                return n_inner_4
            }
            let (l, r, t) = tc_arith(n_inner_4, n_inner_4.op(), n_inner_4.x, n_inner_4.y)
            (n_inner_4.x, n_inner_4.y) = (l, r)
            n_inner_4.set_type(t)
            return n_inner_4
        }
        ir::OLSH, ir::ORSH => {
            let mutable n_inner_5 = assert_as<&ir::BinaryExpr>(n)
            (n_inner_5.x, n_inner_5.y) = (expr(n_inner_5.x), expr(n_inner_5.y))
            let (l_inner, r_inner, t_inner) = tc_shift(n_inner_5, n_inner_5.x, n_inner_5.y)
            (n_inner_5.x, n_inner_5.y) = (l_inner, r_inner)
            n_inner_5.set_type(t_inner)
            return n_inner_5
        }
        ir::OEQ, ir::OGE, ir::OGT, ir::OLE, ir::OLT, ir::ONE => {
            let mutable n_inner_6 = assert_as<&ir::BinaryExpr>(n)
            (n_inner_6.x, n_inner_6.y) = (expr(n_inner_6.x), expr(n_inner_6.y))
            let (l_inner_2, r_inner_2, t_inner_2) = tc_arith(n_inner_6, n_inner_6.op(), n_inner_6.x, n_inner_6.y)
            if t_inner_2 != nil {
                (n_inner_6.x, n_inner_6.y) = (l_inner_2, r_inner_2)
                n_inner_6.set_type(types::untyped_bool)
                (n_inner_6.x, n_inner_6.y) = defaultlit2(l_inner_2, r_inner_2, true)
            }
            return n_inner_6
        }
        ir::OADD, ir::OAND, ir::OANDNOT, ir::ODIV, ir::OMOD, ir::OMUL, ir::OOR, ir::OSUB, ir::OXOR => {
            let mutable n_inner_7 = assert_as<&ir::BinaryExpr>(n)
            (n_inner_7.x, n_inner_7.y) = (expr(n_inner_7.x), expr(n_inner_7.y))
            let (l_inner_3, r_inner_3, t_inner_3) = tc_arith(n_inner_7, n_inner_7.op(), n_inner_7.x, n_inner_7.y)
            if (t_inner_3 != nil) and (t_inner_3.kind() == types::TSTRING) and (n_inner_7.op() == ir::OADD) {
                let mutable add: &ir::AddStringExpr = nil
                if l_inner_3.op() == ir::OADDSTR {
                    add = assert_as<&ir::AddStringExpr>(l_inner_3)
                    add.set_pos(n_inner_7.pos())
                } else {
                    add = ir::new_add_string_expr(n_inner_7.pos(), ([ir::Node]) { l_inner_3 })
                }
                if r_inner_3.op() == ir::OADDSTR {
                    let r_inner_4 = assert_as<&ir::AddStringExpr>(r_inner_3)
                    add.list.append(r_inner_4.list.take()...)
                } else {
                    add.list.append(r_inner_3)
                }
                add.set_type(t_inner_3)
                return add
            }
            (n_inner_7.x, n_inner_7.y) = (l_inner_3, r_inner_3)
            n_inner_7.set_type(t_inner_3)
            return n_inner_7
        }
        ir::OBITNOT, ir::ONEG, ir::ONOT, ir::OPLUS => {
            let mutable n_inner_8 = assert_as<&ir::UnaryExpr>(n)
            return tc_unary_arith(n_inner_8)
        }
        ir::OCOMPLIT => {
            return tc_comp_lit(assert_as<&ir::CompLitExpr>(n))
        }
        ir::OXDOT, ir::ODOT => {
            let mutable n_inner_9 = assert_as<&ir::SelectorExpr>(n)
            return tc_dot(n_inner_9, top)
        }
        ir::ODOTTYPE => {
            let mutable n_inner_10 = assert_as<&ir::TypeAssertExpr>(n)
            return tc_dot_type(n_inner_10)
        }
        ir::OINDEX => {
            let mutable n_inner_11 = assert_as<&ir::IndexExpr>(n)
            return tc_index(n_inner_11)
        }
        ir::ORECV => {
            let mutable n_inner_12 = assert_as<&ir::UnaryExpr>(n)
            return tc_recv(n_inner_12)
        }
        ir::OSEND => {
            let mutable n_inner_13 = assert_as<&ir::SendStmt>(n)
            return tc_send(n_inner_13)
        }
        ir::OSLICEHEADER => {
            let mutable n_inner_14 = assert_as<&ir::SliceHeaderExpr>(n)
            return tc_slice_header(n_inner_14)
        }
        ir::OSTRINGHEADER => {
            let mutable n_inner_15 = assert_as<&ir::StringHeaderExpr>(n)
            return tc_string_header(n_inner_15)
        }
        ir::OMAKESLICECOPY => {
            let mutable n_inner_16 = assert_as<&ir::MakeExpr>(n)
            return tc_make_slice_copy(n_inner_16)
        }
        ir::OSLICE, ir::OSLICE3 => {
            let mutable n_inner_17 = assert_as<&ir::SliceExpr>(n)
            return tc_slice(n_inner_17)
        }
        ir::OCALL => {
            let mutable n_inner_18 = assert_as<&ir::CallExpr>(n)
            return tc_call(n_inner_18, top)
        }
        ir::OCAP, ir::OLEN => {
            let mutable n_inner_19 = assert_as<&ir::UnaryExpr>(n)
            return tc_len_cap(n_inner_19)
        }
        ir::OMIN, ir::OMAX => {
            let mutable n_inner_20 = assert_as<&ir::CallExpr>(n)
            return tc_min_max(n_inner_20)
        }
        ir::OREAL, ir::OIMAG => {
            let mutable n_inner_21 = assert_as<&ir::UnaryExpr>(n)
            return tc_real_imag(n_inner_21)
        }
        ir::OCOMPLEX => {
            let mutable n_inner_22 = assert_as<&ir::BinaryExpr>(n)
            return tc_complex(n_inner_22)
        }
        ir::OCLEAR => {
            let mutable n_inner_23 = assert_as<&ir::UnaryExpr>(n)
            return tc_clear(n_inner_23)
        }
        ir::OCLOSE => {
            let mutable n_inner_24 = assert_as<&ir::UnaryExpr>(n)
            return tc_close(n_inner_24)
        }
        ir::ODELETE => {
            let mutable n_inner_25 = assert_as<&ir::CallExpr>(n)
            return tc_delete(n_inner_25)
        }
        ir::OAPPEND => {
            let mutable n_inner_26 = assert_as<&ir::CallExpr>(n)
            return tc_append(n_inner_26)
        }
        ir::OCOPY => {
            let mutable n_inner_27 = assert_as<&ir::BinaryExpr>(n)
            return tc_copy(n_inner_27)
        }
        ir::OCONV => {
            let mutable n_inner_28 = assert_as<&ir::ConvExpr>(n)
            return tc_conv(n_inner_28)
        }
        ir::OMAKE => {
            let mutable n_inner_29 = assert_as<&ir::CallExpr>(n)
            return tc_make(n_inner_29)
        }
        ir::ONEW => {
            let mutable n_inner_30 = assert_as<&ir::UnaryExpr>(n)
            return tc_new(n_inner_30)
        }
        ir::OPRINT, ir::OPRINTLN => {
            let mutable n_inner_31 = assert_as<&ir::CallExpr>(n)
            return tc_print(n_inner_31)
        }
        ir::OPANIC => {
            let mutable n_inner_32 = assert_as<&ir::UnaryExpr>(n)
            return tc_panic(n_inner_32)
        }
        ir::ORECOVER => {
            let mutable n_inner_33 = assert_as<&ir::CallExpr>(n)
            return tc_recover(n_inner_33)
        }
        ir::OUNSAFEADD => {
            let mutable n_inner_34 = assert_as<&ir::BinaryExpr>(n)
            return tc_unsafe_add(n_inner_34)
        }
        ir::OUNSAFESLICE => {
            let mutable n_inner_35 = assert_as<&ir::BinaryExpr>(n)
            return tc_unsafe_slice(n_inner_35)
        }
        ir::OUNSAFESLICEDATA => {
            let mutable n_inner_36 = assert_as<&ir::UnaryExpr>(n)
            return tc_unsafe_data(n_inner_36)
        }
        ir::OUNSAFESTRING => {
            let mutable n_inner_37 = assert_as<&ir::BinaryExpr>(n)
            return tc_unsafe_string(n_inner_37)
        }
        ir::OUNSAFESTRINGDATA => {
            let mutable n_inner_38 = assert_as<&ir::UnaryExpr>(n)
            return tc_unsafe_data(n_inner_38)
        }
        ir::OITAB => {
            let mutable n_inner_39 = assert_as<&ir::UnaryExpr>(n)
            return tc_i_tab(n_inner_39)
        }
        ir::OIDATA => {
            let mutable n_inner_40 = assert_as<&ir::UnaryExpr>(n)
            base::fatalf("cannot typecheck interface data %v", n_inner_40)
            panic("unreachable")
        }
        ir::OSPTR => {
            let mutable n_inner_41 = assert_as<&ir::UnaryExpr>(n)
            return tc_s_ptr(n_inner_41)
        }
        ir::OCFUNC => {
            let mutable n_inner_42 = assert_as<&ir::UnaryExpr>(n)
            n_inner_42.x = expr(n_inner_42.x)
            n_inner_42.set_type(types::types[types::TUINTPTR])
            return n_inner_42
        }
        ir::OGETCALLERSP => {
            let mutable n_inner_43 = assert_as<&ir::CallExpr>(n)
            if n_inner_43.args.length() != 0 {
                base::fatalf_at(n_inner_43.pos(), "unexpected arguments: %v", n_inner_43)
            }
            n_inner_43.set_type(types::types[types::TUINTPTR])
            return n_inner_43
        }
        ir::OCONVNOP => {
            let mutable n_inner_44 = assert_as<&ir::ConvExpr>(n)
            n_inner_44.x = expr(n_inner_44.x)
            return n_inner_44
        }
        ir::OAS => {
            let mutable n_inner_45 = assert_as<&ir::AssignStmt>(n)
            tc_assign(n_inner_45)
            if (n_inner_45.x.op() == ir::ONAME) and ir::is_auto_tmp(n_inner_45.x) {
                n_inner_45.x.name().defn = n_inner_45
            }
            return n_inner_45
        }
        ir::OAS2 => {
            tc_assign_list(assert_as<&ir::AssignListStmt>(n))
            return n
        }
        ir::OBREAK, ir::OCONTINUE, ir::ODCL, ir::OGOTO, ir::OFALL => {
            return n
        }
        ir::OBLOCK => {
            let mutable n_inner_46 = assert_as<&ir::BlockStmt>(n)
            stmts(n_inner_46.list)
            return n_inner_46
        }
        ir::OLABEL => {
            if n.sym().is_blank() {
                n = ir::new_block_stmt(n.pos(), nil)
            }
            return n
        }
        ir::ODEFER, ir::OGO => {
            let mutable n_inner_47 = assert_as<&ir::GoDeferStmt>(n)
            n_inner_47.call = typecheck(n_inner_47.call, CTX_STMT | CTX_EXPR)
            tc_go_defer(n_inner_47)
            return n_inner_47
        }
        ir::OFOR => {
            let mutable n_inner_48 = assert_as<&ir::ForStmt>(n)
            return tc_for(n_inner_48)
        }
        ir::OIF => {
            let mutable n_inner_49 = assert_as<&ir::IfStmt>(n)
            return tc_if(n_inner_49)
        }
        ir::ORETURN => {
            let mutable n_inner_50 = assert_as<&ir::ReturnStmt>(n)
            return tc_return(n_inner_50)
        }
        ir::OTAILCALL => {
            let mutable n_inner_51 = assert_as<&ir::TailCallStmt>(n)
            n_inner_51.call = assert_as<&ir::CallExpr>(typecheck(n_inner_51.call, CTX_STMT | CTX_EXPR))
            return n_inner_51
        }
        ir::OCHECKNIL => {
            let mutable n_inner_52 = assert_as<&ir::UnaryExpr>(n)
            return tc_check_nil(n_inner_52)
        }
        ir::OSELECT => {
            tc_select(assert_as<&ir::SelectStmt>(n))
            return n
        }
        ir::OSWITCH => {
            tc_switch(assert_as<&ir::SwitchStmt>(n))
            return n
        }
        ir::ORANGE => {
            tc_range(assert_as<&ir::RangeStmt>(n))
            return n
        }
        ir::OTYPESW => {
            let mutable n_inner_53 = assert_as<&ir::TypeSwitchGuard>(n)
            base::fatalf("use of .(type) outside type switch")
            return n_inner_53
        }
        ir::ODCLFUNC => {
            tc_func(assert_as<&ir::Func>(n))
            return n
        }
    }
}

function typecheckargs(n: ir::InitNode) {
    let mutable list: [ir::Node] = nil
    when n is type {
        _ => {
            let n_inner = n
            base::fatalf("typecheckargs %+v", n_inner.op())
        }
        &ir::CallExpr as n_inner => {
            list = n_inner.args
            if n_inner.is_ddd {
                exprs(list)
                return
            }
        }
        &ir::ReturnStmt as n_inner => {
            list = n_inner.results
        }
    }
    if list.length() != 1 {
        exprs(list)
        return
    }
    typecheckslice(list, CTX_EXPR | CTX_MULTI_OK)
    let t = list[0].type()
    if (t == nil) or not t.is_func_arg_struct() {
        return
    }
    rewrite_multi_value_call(n, list[0])
}

//x:linkname rewrite_non_name_call cmd/compile/internal/typecheck.RewriteNonNameCall
// RewriteNonNameCall replaces non-Name call expressions with temps,
// rewriting f()(...) to t0 := f(); t0(...).
export function rewrite_non_name_call(n: &ir::CallExpr) {
    let mutable np = &n.fun
    {
        let (dot_inner, ok) = try_as<&ir::SelectorExpr>((*np))
        if ok and ((dot_inner.op() == ir::ODOTMETH) or (dot_inner.op() == ir::ODOTINTER) or (dot_inner.op() == ir::OMETHVALUE)) {
            np = &dot_inner.x
        }
    }
    if not ir::any_val(*np, function(n_inner: ir::Node) -> boolean {
        return (n_inner.op() != ir::ONEW) and call_or_chan(n_inner)
    }) {
        return
    }
    let tmp = temp_at(base::pos, ir::cur_func, (*np).type())
    let as_ = ir::new_assign_stmt(base::pos, tmp, *np)
    as_.ptr_init().append(stmt(ir::new_decl(n.pos(), ir::ODCL, tmp)))
    *np = tmp
    n.ptr_init().append(stmt(as_))
}

//x:linkname rewrite_multi_value_call cmd/compile/internal/typecheck.RewriteMultiValueCall
// RewriteMultiValueCall rewrites multi-valued f() to use temporaries,
// so the backend wouldn't need to worry about tuple-valued expressions.
export function rewrite_multi_value_call(n: ir::InitNode, call_inner: ir::Node) {
    let as_ = ir::new_assign_list_stmt(base::pos, ir::OAS2, nil, ([ir::Node]) { call_inner })
    let results = call_inner.type().fields()
    let list = ([ir::Node])::with_length(results.length())
    for (i, result) in results {
        let tmp = temp_at(base::pos, ir::cur_func, result.type)
        as_.ptr_init().append(ir::new_decl(base::pos, ir::ODCL, tmp))
        as_.lhs.append(tmp)
        list[i] = tmp
    }
    n.ptr_init().append(stmt(as_))
    when n is type {
        _ => {
            let n_inner = n
            base::fatalf("RewriteMultiValueCall %+v", n_inner.op())
        }
        &ir::CallExpr as n_inner => {
            n_inner.args = list
        }
        &ir::ReturnStmt as n_inner => {
            n_inner.results = list
        }
        &ir::AssignListStmt as n_inner => {
            if n_inner.op() != ir::OAS2_FUNC {
                base::fatalf("RewriteMultiValueCall: invalid op %v", n_inner.op())
            }
            as_.set_op(ir::OAS2_FUNC)
            n_inner.set_op(ir::OAS2)
            n_inner.rhs = ([ir::Node])::with_length(list.length())
            for (i_inner, tmp_inner) in list {
                n_inner.rhs[i_inner] = assign_conv(tmp_inner, n_inner.lhs[i_inner].type(), "assignment")
            }
        }
    }
}

function checksliceindex(r: ir::Node) -> boolean {
    let t = r.type()
    if t == nil {
        return false
    }
    if not t.is_integer() {
        base::errorf("invalid slice index %v (type %v)", r, t)
        return false
    }
    return true
}

// The result of implicitstar MUST be assigned back to n, e.g.
//
//	n.Left = implicitstar(n.Left)
function implicitstar(n: ir::Node) -> ir::Node {
    let mutable t = n.type()
    if (t == nil) or not t.is_ptr() {
        return n
    }
    t = t.elem()
    if t == nil {
        return n
    }
    if not t.is_array() {
        return n
    }
    let star = ir::new_star_expr(base::pos, n)
    star.set_implicit(true)
    return expr(star)
}

//x:linkname need_one_arg cmd/compile/internal/typecheck.needOneArg
function need_one_arg(n: &ir::CallExpr, f: string, args: [any]...) -> (ir::Node, boolean) {
    if n.args.length() == 0 {
        let p = fmt::sprintf(f, args...)
        base::errorf("missing argument to %s: %v", p, n)
        return (nil, false)
    }
    if n.args.length() > 1 {
        let p_inner = fmt::sprintf(f, args...)
        base::errorf("too many arguments to %s: %v", p_inner, n)
        return (n.args[0], false)
    }
    return (n.args[0], true)
}

//x:linkname need_two_args cmd/compile/internal/typecheck.needTwoArgs
function need_two_args(n: &ir::CallExpr) -> (ir::Node, ir::Node, boolean) {
    if n.args.length() != 2 {
        if n.args.length() < 2 {
            base::errorf("not enough arguments in call to %v", n)
        } else {
            base::errorf("too many arguments in call to %v", n)
        }
        return (nil, nil, false)
    }
    return (n.args[0], n.args[1], true)
}

//x:linkname lookdot1 cmd/compile/internal/typecheck.Lookdot1
// Lookdot1 looks up the specified method s in the list fs of methods, returning
// the matching field or nil. If dostrcmp is 0, it matches the symbols. If
// dostrcmp is 1, it matches by name exactly. If dostrcmp is 2, it matches names
// with case folding.
export function lookdot1(errnode: ir::Node, s: &types::Sym, t: &types::Type, fs: [&types::Field], dostrcmp: integer) -> &types::Field {
    let mutable r: &types::Field = nil
    for f in fs {
        if (dostrcmp != 0) and (f.sym.name == s.name) {
            return f
        }
        if (dostrcmp == 2) and strings::equal_fold(f.sym.name, s.name) {
            return f
        }
        if f.sym != s {
            continue
        }
        if r != nil {
            if errnode != nil {
                base::errorf("ambiguous selector %v", errnode)
            } else if t.is_ptr() {
                base::errorf("ambiguous selector (%v).%v", t, s)
            } else {
                base::errorf("ambiguous selector %v.%v", t, s)
            }
            break
        }
        r = f
    }
    return r
}

//x:linkname new_method_expr cmd/compile/internal/typecheck.NewMethodExpr
// NewMethodExpr returns an OMETHEXPR node representing method
// expression "recv.sym".
export function new_method_expr(pos: src::XPos, recv: &types::Type, sym: &types::Sym) -> &ir::SelectorExpr {
    let mutable ms: [&types::Field] = nil
    if recv.is_interface() {
        ms = recv.all_methods()
    } else {
        let mt = types::receiver_base_type(recv)
        if mt == nil {
            base::fatalf_at(pos, "type %v has no receiver base type", recv)
        }
        calc_methods(mt)
        ms = mt.all_methods()
    }
    let m = lookdot1(nil, sym, recv, ms, 0)
    if m == nil {
        base::fatalf_at(pos, "type %v has no method %v", recv, sym)
    }
    if not types::is_method_applicable(recv, m) {
        base::fatalf_at(pos, "invalid method expression %v.%v (needs pointer receiver)", recv, sym)
    }
    let n = ir::new_selector_expr(pos, ir::OMETHEXPR, ir::type_node(recv), sym)
    n.selection = m
    n.set_type(new_method_type(m.type, recv))
    n.set_typecheck(1)
    return n
}

function derefall(mutable t: &types::Type) -> &types::Type {
    while (t != nil) and t.is_ptr() {
        t = t.elem()
    }
    return t
}

//x:linkname lookdot cmd/compile/internal/typecheck.Lookdot
// Lookdot looks up field or method n.Sel in the type t and returns the matching
// field. It transforms the op of node n to ODOTINTER or ODOTMETH, if appropriate.
// It also may add a StarExpr node to n.X as needed for access to non-pointer
// methods. If dostrcmp is 0, it matches the field/method with the exact symbol
// as n.Sel (appropriate for exported fields). If dostrcmp is 1, it matches by name
// exactly. If dostrcmp is 2, it matches names with case folding.
export function lookdot(n: &ir::SelectorExpr, t: &types::Type, dostrcmp: integer) -> &types::Field {
    let s = n.sel
    types::calc_size(t)
    let mutable f1: &types::Field = nil
    if t.is_struct() {
        f1 = lookdot1(n, s, t, t.fields(), dostrcmp)
    } else if t.is_interface() {
        f1 = lookdot1(n, s, t, t.all_methods(), dostrcmp)
    }
    let mutable f2: &types::Field = nil
    if (n.x.type() == t) or (n.x.type().sym() == nil) {
        let mt = types::receiver_base_type(t)
        if mt != nil {
            f2 = lookdot1(n, s, mt, mt.methods(), dostrcmp)
        }
    }
    if f1 != nil {
        if dostrcmp > 1 {
            return f1
        }
        if f2 != nil {
            base::errorf("%v is both field and method", n.sel)
        }
        if f1.offset == types::BADWIDTH {
            base::fatalf("Lookdot badwidth t=%v, f1=%v@%p", t, f1, f1)
        }
        n.selection = f1
        n.set_type(f1.type)
        if t.is_interface() {
            if n.x.type().is_ptr() {
                let star = ir::new_star_expr(base::pos, n.x)
                star.set_implicit(true)
                n.x = expr(star)
            }
            n.set_op(ir::ODOTINTER)
        }
        return f1
    }
    if f2 != nil {
        if dostrcmp > 1 {
            return f2
        }
        let orig = n.x
        let mutable tt = n.x.type()
        types::calc_size(tt)
        let rcvr = f2.type.recv().type
        if not types::identical(rcvr, tt) {
            if rcvr.is_ptr() and types::identical(rcvr.elem(), tt) {
                checklvalue(n.x, "call pointer method on")
                let addr = nod_addr(n.x)
                addr.set_implicit(true)
                n.x = typecheck(addr, CTX_TYPE | CTX_EXPR)
            } else if tt.is_ptr() and (not rcvr.is_ptr() or (rcvr.is_ptr() and rcvr.elem().not_in_heap())) and types::identical(tt.elem(), rcvr) {
                let star_inner = ir::new_star_expr(base::pos, n.x)
                star_inner.set_implicit(true)
                n.x = typecheck(star_inner, CTX_TYPE | CTX_EXPR)
            } else if tt.is_ptr() and tt.elem().is_ptr() and types::identical(derefall(tt), derefall(rcvr)) {
                base::errorf("calling method %v with receiver %L requires explicit dereference", n.sel, n.x)
                while tt.is_ptr() {
                    if rcvr.is_ptr() and not tt.elem().is_ptr() {
                        break
                    }
                    let star_inner_2 = ir::new_star_expr(base::pos, n.x)
                    star_inner_2.set_implicit(true)
                    n.x = typecheck(star_inner_2, CTX_TYPE | CTX_EXPR)
                    tt = tt.elem()
                }
            } else {
                base::fatalf("method mismatch: %v for %v", rcvr, tt)
            }
        }
        {
            let mutable x = n.x
            loop {
                let mutable inner: ir::Node = nil
                let mutable implicit = false
                when x is type {
                    &ir::AddrExpr as x_inner => {
                        (inner, implicit) = (x_inner.x, x_inner.implicit())
                    }
                    &ir::SelectorExpr as x_inner => {
                        (inner, implicit) = (x_inner.x, x_inner.implicit())
                    }
                    &ir::StarExpr as x_inner => {
                        (inner, implicit) = (x_inner.x, x_inner.implicit())
                    }
                }
                if not implicit {
                    break
                }
                if (inner.type().sym() != nil) and ((x.op() == ir::ODEREF) or (x.op() == ir::ODOTPTR)) {
                    n.x = orig
                    return nil
                }
                x = inner
            }
        }
        n.selection = f2
        n.set_type(f2.type)
        n.set_op(ir::ODOTMETH)
        return f2
    }
    return nil
}

function nokeys(l: ir::Nodes) -> boolean {
    for n in l {
        if (n.op() == ir::OKEY) or (n.op() == ir::OSTRUCTKEY) {
            return false
        }
    }
    return true
}

function hasddd(params_inner: [&types::Field]) -> boolean {
    for tl in params_inner {
        if tl.is_ddd() {
            return true
        }
    }
    return false
}

// typecheck assignment: type list = expression list
function typecheckaste(op: ir::Op, call_inner: ir::Node, isddd: boolean, params_inner: [&types::Field], nl: ir::Nodes, desc: () -> string) {
    let mutable t: &types::Type = nil
    let mutable i: integer = 0
    let lno = base::pos
    defer function() {
        base::pos = lno
    }()
    let mutable n: ir::Node = nil
    if nl.length() == 1 {
        n = nl[0]
    }
    let n1 = params_inner.length()
    let n2 = nl.length()
    if not hasddd(params_inner) {
        if isddd {
            jump invalidddd
        }
        if n2 > n1 {
            jump toomany
        }
        if n2 < n1 {
            jump notenough
        }
    } else {
        if not isddd {
            if n2 < (n1 - 1) {
                jump notenough
            }
        } else {
            if n2 > n1 {
                jump toomany
            }
            if n2 < n1 {
                jump notenough
            }
        }
    }
    i = 0
    for tl in params_inner {
        t = tl.type
        if tl.is_ddd() {
            if isddd {
                if i >= nl.length() {
                    jump notenough
                }
                if (nl.length() - i) > 1 {
                    jump toomany
                }
                n = nl[i]
                ir::set_pos(n)
                if n.type() != nil {
                    nl[i] = assignconvfn(n, t, desc)
                }
                return
            }
            while i < nl.length() {
                n = nl[i]
                ir::set_pos(n)
                if n.type() != nil {
                    nl[i] = assignconvfn(n, t.elem(), desc)
                }
                i += 1
            }
            return
        }
        if i >= nl.length() {
            jump notenough
        }
        n = nl[i]
        ir::set_pos(n)
        if n.type() != nil {
            nl[i] = assignconvfn(n, t, desc)
        }
        i += 1
    }
    if i < nl.length() {
        jump toomany
    }
    label invalidddd:
    if isddd {
        if call_inner != nil {
            base::errorf("invalid use of ... in call to %v", call_inner)
        } else {
            base::errorf("invalid use of ... in %v", op)
        }
    }
    return
    label notenough:
    if (n == nil) or (n.type() != nil) {
        base::fatalf("not enough arguments to %v", op)
    }
    return
    label toomany:
    base::fatalf("too many arguments to %v", op)
}

// type check composite.
function fielddup(name: string, hash: {string: boolean}) {
    if hash[name] {
        base::errorf("duplicate field name in struct literal: %s", name)
        return
    }
    hash[name] = true
}

// typecheckarraylit type-checks a sequence of slice/array literal elements.
function typecheckarraylit(elem_type: &types::Type, mutable bound: int64, elts: [ir::Node], ctx: string) -> int64 {
    let mutable indices: {int64: boolean} = nil
    for elt in elts {
        if elt.op() == ir::OKEY {
            indices = ({int64: boolean})::new()
            break
        }
    }
    let mutable key: int64 = 0
    let mutable length: int64 = 0
    for (i, elt_inner) in elts {
        ir::set_pos(elt_inner)
        let mutable r = elts[i]
        let mutable kv: &ir::KeyExpr = nil
        if elt_inner.op() == ir::OKEY {
            let elt_inner_2 = assert_as<&ir::KeyExpr>(elt_inner)
            elt_inner_2.key = expr(elt_inner_2.key)
            key = index_const(elt_inner_2.key)
            kv = elt_inner_2
            r = elt_inner_2.value
        }
        r = expr(r)
        r = assign_conv(r, elem_type, ctx)
        if kv != nil {
            kv.value = r
        } else {
            elts[i] = r
        }
        if key >= 0 {
            if indices != nil {
                if indices[key] {
                    base::errorf("duplicate index in %s: %d", ctx, key)
                } else {
                    indices[key] = true
                }
            }
            if (bound >= 0) and (key >= bound) {
                base::errorf("array index %d out of bounds [0:%d]", key, bound)
                bound = -1
            }
        }
        key += 1
        if key > length {
            length = key
        }
    }
    return length
}

// visible reports whether sym is exported or locally defined.
function visible(sym: &types::Sym) -> boolean {
    return (sym != nil) and (sym.is_exported() or (sym.pkg == types::local_pkg))
}

// nonexported reports whether sym is an unexported field.
function nonexported(sym: &types::Sym) -> boolean {
    return (sym != nil) and not sym.is_exported()
}

function checklvalue(n: ir::Node, verb: string) {
    if not ir::is_addressable(n) {
        base::errorf("cannot %s %v", verb, n)
    }
}

function checkassign(n: ir::Node) {
    if n.type() == nil {
        if base::errors() == 0 {
            base::fatalf("expected an error about %v", n)
        }
        return
    }
    if ir::is_addressable(n) {
        return
    }
    if n.op() == ir::OINDEXMAP {
        let n_inner = assert_as<&ir::IndexExpr>(n)
        n_inner.assigned = true
        return
    }
    defer n.set_type(nil)
    when {
        ((n.op() == ir::ODOT) and (assert_as<&ir::SelectorExpr>(n).x.op() == ir::OINDEXMAP)) => {
            base::errorf("cannot assign to struct field %v in map", n)
        }
        (((n.op() == ir::OINDEX) and assert_as<&ir::IndexExpr>(n).x.type().is_string()) or (n.op() == ir::OSLICESTR)) => {
            base::errorf("cannot assign to %v (strings are immutable)", n)
        }
        ((n.op() == ir::OLITERAL) and (n.sym() != nil) and ir::is_const_node(n)) => {
            base::errorf("cannot assign to %v (declared const)", n)
        }
        _ => {
            base::errorf("cannot assign to %v", n)
        }
    }
}

function checkassignto(src_inner: &types::Type, dst: ir::Node) {
    if (src_inner == types::untyped_bool) and dst.type().is_boolean() {
        return
    }
    {
        let (op, why) = assign_op(src_inner, dst.type())
        if op == ir::OXXX {
            base::errorf("cannot assign %v to %L in multiple assignment%s", src_inner, dst, why)
            return
        }
    }
}

// The result of stringtoruneslit MUST be assigned back to n, e.g.
//
//	n.Left = stringtoruneslit(n.Left)
function stringtoruneslit(n: &ir::ConvExpr) -> ir::Node {
    if (n.x.op() != ir::OLITERAL) or (n.x.val().kind() != constant::STRING) {
        base::fatalf("stringtoarraylit %v", n)
    }
    let mutable l: [ir::Node] = nil
    let mutable i = 0
    for r in ir::string_val(n.x) {
        l = l.appending(ir::new_key_expr(base::pos, ir::new_int(base::pos, (i as int64)), ir::new_int(base::pos, (r as int64))))
        i += 1
    }
    return expr(ir::new_comp_lit_expr(base::pos, ir::OCOMPLIT, n.type(), l))
}

function checkmake(t: &types::Type, arg: string, np: &ir::Node) -> boolean {
    let mutable n = *np
    if not n.type().is_integer() and (n.type().kind() != types::TIDEAL) {
        base::errorf("non-integer %s argument in make(%v) - %v", arg, t, n.type())
        return false
    }
    n = default_lit(n, types::types[types::TINT])
    *np = n
    return true
}

// checkunsafesliceorstring is like checkmake but for unsafe.{Slice,String}.
function checkunsafesliceorstring(op: ir::Op, np: &ir::Node) -> boolean {
    let mutable n = *np
    if not n.type().is_integer() and (n.type().kind() != types::TIDEAL) {
        base::errorf("non-integer len argument in %v - %v", op, n.type())
        return false
    }
    n = default_lit(n, types::types[types::TINT])
    *np = n
    return true
}

//x:linkname conv cmd/compile/internal/typecheck.Conv
export function conv(mutable n: ir::Node, t: &types::Type) -> ir::Node {
    if types::identical_strict(n.type(), t) {
        return n
    }
    n = ir::new_conv_expr(base::pos, ir::OCONV, nil, n)
    n.set_type(t)
    n = expr(n)
    return n
}

//x:linkname conv_nop cmd/compile/internal/typecheck.ConvNop
// ConvNop converts node n to type t using the OCONVNOP op
// and typechecks the result with ctxExpr.
export function conv_nop(mutable n: ir::Node, t: &types::Type) -> ir::Node {
    if types::identical_strict(n.type(), t) {
        return n
    }
    n = ir::new_conv_expr(base::pos, ir::OCONVNOP, nil, n)
    n.set_type(t)
    n = expr(n)
    return n
}
