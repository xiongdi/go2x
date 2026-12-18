// Copyright 2009 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module typecheck

import fmt
import internal.types.errors
import strings
import cmd.compile.internal.base
import cmd.compile.internal.ir
import cmd.compile.internal.types
import cmd.internal.src
import unsafe as _

//x:linkname tc_shift cmd/compile/internal/typecheck.tcShift
function tc_shift(n: ir::Node, l: ir::Node, mutable r: ir::Node) -> (ir::Node, ir::Node, &types::Type) {
    if (l.type() == nil) or (r.type() == nil) {
        return (l, r, nil)
    }
    r = default_lit(r, types::types[types::TUINT])
    let mutable t = r.type()
    if not t.is_integer() {
        base::errorf("invalid operation: %v (shift count type %v, must be integer)", n, r.type())
        return (l, r, nil)
    }
    t = l.type()
    if (t != nil) and (t.kind() != types::TIDEAL) and not t.is_integer() {
        base::errorf("invalid operation: %v (shift of type %v)", n, t)
        return (l, r, nil)
    }
    t = l.type()
    if ((l.type() == types::untyped_float) or (l.type() == types::untyped_complex)) and (r.op() == ir::OLITERAL) {
        t = types::untyped_int
    }
    return (l, r, t)
}

//x:linkname tc_arith cmd/compile/internal/typecheck.tcArith
// tcArith typechecks operands of a binary arithmetic expression.
// The result of tcArith MUST be assigned back to original operands,
// t is the type of the expression, and should be set by the caller. e.g:
//
//	n.X, n.Y, t = tcArith(n, op, n.X, n.Y)
//	n.SetType(t)
function tc_arith(n: ir::Node, op: ir::Op, mutable l: ir::Node, mutable r: ir::Node) -> (ir::Node, ir::Node, &types::Type) {
    (l, r) = defaultlit2(l, r, false)
    if (l.type() == nil) or (r.type() == nil) {
        return (l, r, nil)
    }
    let mutable t = l.type()
    if t.kind() == types::TIDEAL {
        t = r.type()
    }
    let mutable aop = ir::OXXX
    if n.op().is_cmp() and (t.kind() != types::TIDEAL) and not types::identical(l.type(), r.type()) {
        let mutable converted = false
        if r.type().kind() != types::TBLANK {
            (aop, _) = assign_op(l.type(), r.type())
            if aop != ir::OXXX {
                if r.type().is_interface() and not l.type().is_interface() and not types::is_comparable(l.type()) {
                    base::errorf("invalid operation: %v (operator %v not defined on %s)", n, op, typekind(l.type()))
                    return (l, r, nil)
                }
                types::calc_size(l.type())
                if (r.type().is_interface() == l.type().is_interface()) or (l.type().size() >= (1 << 16)) {
                    l = ir::new_conv_expr(base::pos, aop, r.type(), l)
                    l.set_typecheck(1)
                }
                t = r.type()
                converted = true
            }
        }
        if not converted and (l.type().kind() != types::TBLANK) {
            (aop, _) = assign_op(r.type(), l.type())
            if aop != ir::OXXX {
                if l.type().is_interface() and not r.type().is_interface() and not types::is_comparable(r.type()) {
                    base::errorf("invalid operation: %v (operator %v not defined on %s)", n, op, typekind(r.type()))
                    return (l, r, nil)
                }
                types::calc_size(r.type())
                if (r.type().is_interface() == l.type().is_interface()) or (r.type().size() >= (1 << 16)) {
                    r = ir::new_conv_expr(base::pos, aop, l.type(), r)
                    r.set_typecheck(1)
                }
                t = l.type()
            }
        }
    }
    if (t.kind() != types::TIDEAL) and not types::identical(l.type(), r.type()) {
        (l, r) = defaultlit2(l, r, true)
        if (l.type() == nil) or (r.type() == nil) {
            return (l, r, nil)
        }
        if (l.type().is_interface() == r.type().is_interface()) or (aop == 0) {
            base::errorf("invalid operation: %v (mismatched types %v and %v)", n, l.type(), r.type())
            return (l, r, nil)
        }
    }
    if t.kind() == types::TIDEAL {
        t = mix_untyped(l.type(), r.type())
    }
    {
        let dt = default_type(t)
        if not okfor[op][dt.kind()] {
            base::errorf("invalid operation: %v (operator %v not defined on %s)", n, op, typekind(t))
            return (l, r, nil)
        }
    }
    if l.type().is_array() and not types::is_comparable(l.type()) {
        base::errorf("invalid operation: %v (%v cannot be compared)", n, l.type())
        return (l, r, nil)
    }
    if l.type().is_slice() and not ir::is_nil(l) and not ir::is_nil(r) {
        base::errorf("invalid operation: %v (slice can only be compared to nil)", n)
        return (l, r, nil)
    }
    if l.type().is_map() and not ir::is_nil(l) and not ir::is_nil(r) {
        base::errorf("invalid operation: %v (map can only be compared to nil)", n)
        return (l, r, nil)
    }
    if (l.type().kind() == types::TFUNC) and not ir::is_nil(l) and not ir::is_nil(r) {
        base::errorf("invalid operation: %v (func can only be compared to nil)", n)
        return (l, r, nil)
    }
    if l.type().is_struct() {
        {
            let f = types::incomparable_field(l.type())
            if f != nil {
                base::errorf("invalid operation: %v (struct containing %v cannot be compared)", n, f.type)
                return (l, r, nil)
            }
        }
    }
    return (l, r, t)
}

//x:linkname tc_comp_lit cmd/compile/internal/typecheck.tcCompLit
// The result of tcCompLit MUST be assigned back to n, e.g.
//
//	n.Left = tcCompLit(n.Left)
function tc_comp_lit(n: &ir::CompLitExpr) -> ir::Node {
    let mutable res: ir::Node = nil
    _ = res
    function() {
        if base::ENABLE_TRACE and base::flag.lower_t {
            defer trace_print("tcCompLit", n)(&res)
        }
        let lno = base::pos
        defer function() {
            base::pos = lno
        }()
        ir::set_pos(n)
        let t = n.type()
        base::assertf_at(t != nil, n.pos(), "missing type in composite literal")
        when t.kind() is {
            _ => {
                base::errorf("invalid composite literal type %v", t)
                n.set_type(nil)
            }
            types::TARRAY => {
                typecheckarraylit(t.elem(), t.num_elem(), n.list, "array literal")
                n.set_op(ir::OARRAYLIT)
            }
            types::TSLICE => {
                let length = typecheckarraylit(t.elem(), -1, n.list, "slice literal")
                n.set_op(ir::OSLICELIT)
                n.len = length
            }
            types::TMAP => {
                for (i3, l) in n.list {
                    ir::set_pos(l)
                    if l.op() != ir::OKEY {
                        n.list[i3] = expr(l)
                        base::errorf("missing key in map literal")
                        continue
                    }
                    let l_inner = assert_as<&ir::KeyExpr>(l)
                    let mutable r = l_inner.key
                    r = expr(r)
                    l_inner.key = assign_conv(r, t.key(), "map key")
                    r = l_inner.value
                    r = expr(r)
                    l_inner.value = assign_conv(r, t.elem(), "map value")
                }
                n.set_op(ir::OMAPLIT)
            }
            types::TSTRUCT => {
                types::calc_size(t)
                let mutable errored = false
                if (n.list.length() != 0) and nokeys(n.list) {
                    let ls = n.list
                    for (i, n1) in ls {
                        ir::set_pos(n1)
                        n1 = expr(n1)
                        ls[i] = n1
                        if i >= t.num_fields() {
                            if not errored {
                                base::errorf("too many values in %v", n)
                                errored = true
                            }
                            continue
                        }
                        let f = t.field(i)
                        let s = f.sym
                        if not ((ir::cur_func != nil) and strings::contains(ir::cur_func.nname.sym().name, "[")) {
                            if (s != nil) and not s.is_exported() and (s.pkg != types::local_pkg) {
                                base::errorf("implicit assignment of unexported field '%s' in %v literal", s.name, t)
                            }
                        }
                        n1 = assign_conv(n1, f.type, "field value")
                        ls[i] = ir::new_struct_key_expr(base::pos, f, n1)
                    }
                    if ls.length() < t.num_fields() {
                        base::errorf("too few values in %v", n)
                    }
                } else {
                    let hash = ({string: boolean})::new()
                    let ls_inner = n.list
                    for (i_inner, n_inner) in ls_inner {
                        ir::set_pos(n_inner)
                        let (mutable sk, ok) = try_as<&ir::StructKeyExpr>(n_inner)
                        if not ok {
                            let (kv, ok_inner) = try_as<&ir::KeyExpr>(n_inner)
                            if not ok_inner {
                                if not errored {
                                    base::errorf("mixture of field:value and value initializers")
                                    errored = true
                                }
                                ls_inner[i_inner] = expr(n_inner)
                                continue
                            }
                            sk = tc_struct_lit_key(t, kv)
                            if sk == nil {
                                continue
                            }
                            fielddup(sk.sym().name, hash)
                        }
                        sk.value = expr(sk.value)
                        sk.value = assign_conv(sk.value, sk.field.type, "field value")
                        ls_inner[i_inner] = sk
                    }
                }
                n.set_op(ir::OSTRUCTLIT)
            }
        }
        res = n
        return
    }()
    return res
}

//x:linkname tc_struct_lit_key cmd/compile/internal/typecheck.tcStructLitKey
// tcStructLitKey typechecks an OKEY node that appeared within a
// struct literal.
function tc_struct_lit_key(typ: &types::Type, kv: &ir::KeyExpr) -> &ir::StructKeyExpr {
    let key = kv.key
    let sym = key.sym()
    if (sym == nil) or (sym.pkg != types::local_pkg) or (key.op() == ir::OXDOT) or sym.is_blank() {
        base::errorf("invalid field name %v in struct initializer", key)
        return nil
    }
    {
        let f = lookdot1(nil, sym, typ, typ.fields(), 0)
        if f != nil {
            return ir::new_struct_key_expr(kv.pos(), f, kv.value)
        }
    }
    let f_inner: &types::Field = nil
    {
        let (p, ambig) = dotpath(sym, typ, &f_inner, false)
        if p != nil {
            if ambig {
                base::errorf("ambiguous promoted field '%v' in struct literal of type %v", sym, typ)
                return nil
            }
            if f_inner.is_method() {
                base::errorf("cannot use method '%v' in struct literal of type %v", sym, typ)
                return nil
            }
            return ir::new_struct_key_expr(kv.pos(), f_inner, kv.value)
        }
    }
    {
        let ci = lookdot1(nil, sym, typ, typ.fields(), 2)
        if ci != nil {
            if visible(ci.sym) {
                base::errorf("unknown field '%v' in struct literal of type %v (but does have %v)", sym, typ, ci.sym)
            } else if nonexported(sym) and (sym.name == ci.sym.name) {
                base::errorf("cannot refer to unexported field '%v' in struct literal of type %v", sym, typ)
            } else {
                base::errorf("unknown field '%v' in struct literal of type %v", sym, typ)
            }
            return nil
        }
    }
    let (p_inner, _) = dotpath(sym, typ, &f_inner, true)
    if (p_inner == nil) or f_inner.is_method() {
        base::errorf("unknown field '%v' in struct literal of type %v", sym, typ)
        return nil
    }
    let mutable ep: [string] = nil
    {
        let mutable ei = p_inner.length() - 1
        while ei >= 0 {
            ep = ep.appending(p_inner[ei].field.sym.name)
            ei -= 1
        }
    }
    ep = ep.appending(f_inner.sym.name)
    base::errorf("unknown field '%v' in struct literal of type %v (but does have %v)", sym, typ, strings::join(ep, "."))
    return nil
}

//x:linkname tc_conv cmd/compile/internal/typecheck.tcConv
// tcConv typechecks an OCONV node.
function tc_conv(n: &ir::ConvExpr) -> ir::Node {
    types::check_size(n.type())
    n.x = expr(n.x)
    n.x = convlit1(n.x, n.type(), true, nil)
    let t = n.x.type()
    if (t == nil) or (n.type() == nil) {
        n.set_type(nil)
        return n
    }
    let (op, why) = convert_op(n.x.op() == ir::OLITERAL, t, n.type())
    if op == ir::OXXX {
        base::errorf_at(n.pos(), errors::INVALID_CONVERSION, "cannot convert %L to type %v%s", n.x, n.type(), why)
        n.set_type(nil)
        return n
    }
    n.set_op(op)
    when n.op() is {
        ir::OCONVNOP => {
            if t.kind() == n.type().kind() {
                when t.kind() is {
                    types::TFLOAT32, types::TFLOAT64, types::TCOMPLEX64, types::TCOMPLEX128 => {
                        n.set_op(ir::OCONV)
                    }
                }
            }
        }
        ir::OSTR2_BYTES => {
        }
        ir::OSTR2_RUNES => {
            if n.x.op() == ir::OLITERAL {
                return stringtoruneslit(n)
            }
        }
        ir::OBYTES2_STR => {
            if (t.elem() != types::byte_type) and (t.elem() != types::types[types::TUINT8]) {
                n.x = ir::new_conv_expr(n.x.pos(), ir::OCONVNOP, types::new_slice(types::byte_type), n.x)
                n.x.set_typecheck(1)
            }
        }
        ir::ORUNES2_STR => {
            if (t.elem() != types::rune_type) and (t.elem() != types::types[types::TINT32]) {
                n.x = ir::new_conv_expr(n.x.pos(), ir::OCONVNOP, types::new_slice(types::rune_type), n.x)
                n.x.set_typecheck(1)
            }
        }
    }
    return n
}

//x:linkname dot_field cmd/compile/internal/typecheck.DotField
// DotField returns a field selector expression that selects the
// index'th field of the given expression, which must be of struct or
// pointer-to-struct type.
export function dot_field(pos: src::XPos, x: ir::Node, index: integer) -> &ir::SelectorExpr {
    let (mutable op, mutable typ) = (ir::ODOT, x.type())
    if typ.is_ptr() {
        (op, typ) = (ir::ODOTPTR, typ.elem())
    }
    if not typ.is_struct() {
        base::fatalf_at(pos, "DotField of non-struct: %L", x)
    }
    types::calc_size(typ)
    let field = typ.field(index)
    return dot(pos, field.type, op, x, field)
}

function dot(pos: src::XPos, typ: &types::Type, op: ir::Op, x: ir::Node, selection: &types::Field) -> &ir::SelectorExpr {
    let n = ir::new_selector_expr(pos, op, x, selection.sym)
    n.selection = selection
    n.set_type(typ)
    n.set_typecheck(1)
    return n
}

//x:linkname x_dot_field cmd/compile/internal/typecheck.XDotField
// XDotField returns an expression representing the field selection
// x.sym. If any implicit field selection are necessary, those are
// inserted too.
export function x_dot_field(pos: src::XPos, x: ir::Node, sym: &types::Sym) -> &ir::SelectorExpr {
    let n = assert_as<&ir::SelectorExpr>(expr(ir::new_selector_expr(pos, ir::OXDOT, x, sym)))
    if (n.op() != ir::ODOT) and (n.op() != ir::ODOTPTR) {
        base::fatalf_at(pos, "unexpected result op: %v (%v)", n.op(), n)
    }
    return n
}

//x:linkname x_dot_method cmd/compile/internal/typecheck.XDotMethod
// XDotMethod returns an expression representing the method value
// x.sym (i.e., x is a value, not a type). If any implicit field
// selection are necessary, those are inserted too.
//
// If callee is true, the result is an ODOTMETH/ODOTINTER, otherwise
// an OMETHVALUE.
export function x_dot_method(pos: src::XPos, x: ir::Node, sym: &types::Sym, callee_inner: boolean) -> &ir::SelectorExpr {
    let mutable n = ir::new_selector_expr(pos, ir::OXDOT, x, sym)
    if callee_inner {
        n = assert_as<&ir::SelectorExpr>(callee(n))
        if (n.op() != ir::ODOTMETH) and (n.op() != ir::ODOTINTER) {
            base::fatalf_at(pos, "unexpected result op: %v (%v)", n.op(), n)
        }
    } else {
        n = assert_as<&ir::SelectorExpr>(expr(n))
        if n.op() != ir::OMETHVALUE {
            base::fatalf_at(pos, "unexpected result op: %v (%v)", n.op(), n)
        }
    }
    return n
}

//x:linkname tc_dot cmd/compile/internal/typecheck.tcDot
// tcDot typechecks an OXDOT or ODOT node.
function tc_dot(mutable n: &ir::SelectorExpr, top: integer) -> ir::Node {
    if n.op() == ir::OXDOT {
        n = add_implicit_dots(n)
        n.set_op(ir::ODOT)
        if n.x == nil {
            n.set_type(nil)
            return n
        }
    }
    n.x = expr(n.x)
    n.x = default_lit(n.x, nil)
    let mutable t = n.x.type()
    if t == nil {
        base::update_error_dot(ir::line(n), fmt::sprint(n.x), fmt::sprint(n))
        n.set_type(nil)
        return n
    }
    if n.x.op() == ir::OTYPE {
        base::fatalf_at(n.pos(), "use NewMethodExpr to construct OMETHEXPR")
    }
    if t.is_ptr() and not t.elem().is_interface() {
        t = t.elem()
        if t == nil {
            n.set_type(nil)
            return n
        }
        n.set_op(ir::ODOTPTR)
        types::check_size(t)
    }
    if n.sel.is_blank() {
        base::errorf("cannot refer to blank field or method")
        n.set_type(nil)
        return n
    }
    if lookdot(n, t, 0) == nil {
        when {
            t.is_empty_interface() => {
                base::errorf("%v undefined (type %v is interface with no methods)", n, n.x.type())
            }
            (t.is_ptr() and t.elem().is_interface()) => {
                base::errorf("%v undefined (type %v is pointer to interface, not interface)", n, n.x.type())
            }
            (lookdot(n, t, 1) != nil) => {
                base::errorf("%v undefined (cannot refer to unexported field or method %v)", n, n.sel)
            }
            _ => {
                {
                    let mt = lookdot(n, t, 2)
                    if (mt != nil) and visible(mt.sym) {
                        base::errorf("%v undefined (type %v has no field or method %v, but does have %v)", n, n.x.type(), n.sel, mt.sym)
                    } else {
                        base::errorf("%v undefined (type %v has no field or method %v)", n, n.x.type(), n.sel)
                    }
                }
            }
        }
        n.set_type(nil)
        return n
    }
    if ((n.op() == ir::ODOTINTER) or (n.op() == ir::ODOTMETH)) and ((top & CTX_CALLEE) == 0) {
        n.set_op(ir::OMETHVALUE)
        n.set_type(new_method_type(n.type(), nil))
    }
    return n
}

//x:linkname tc_dot_type cmd/compile/internal/typecheck.tcDotType
// tcDotType typechecks an ODOTTYPE node.
function tc_dot_type(n: &ir::TypeAssertExpr) -> ir::Node {
    n.x = expr(n.x)
    n.x = default_lit(n.x, nil)
    let l = n.x
    let t = l.type()
    if t == nil {
        n.set_type(nil)
        return n
    }
    if not t.is_interface() {
        base::errorf("invalid type assertion: %v (non-interface type %v on left)", n, t)
        n.set_type(nil)
        return n
    }
    base::assertf_at(n.type() != nil, n.pos(), "missing type: %v", n)
    if (n.type() != nil) and not n.type().is_interface() {
        let why = implements_explain(n.type(), t)
        if why != "" {
            base::fatalf("impossible type assertion:\n\t%s", why)
            n.set_type(nil)
            return n
        }
    }
    return n
}

//x:linkname tc_i_tab cmd/compile/internal/typecheck.tcITab
// tcITab typechecks an OITAB node.
function tc_i_tab(n: &ir::UnaryExpr) -> ir::Node {
    n.x = expr(n.x)
    let t = n.x.type()
    if t == nil {
        n.set_type(nil)
        return n
    }
    if not t.is_interface() {
        base::fatalf("OITAB of %v", t)
    }
    n.set_type(types::new_ptr(types::types[types::TUINTPTR]))
    return n
}

//x:linkname tc_index cmd/compile/internal/typecheck.tcIndex
// tcIndex typechecks an OINDEX node.
function tc_index(n: &ir::IndexExpr) -> ir::Node {
    n.x = expr(n.x)
    n.x = default_lit(n.x, nil)
    n.x = implicitstar(n.x)
    let l = n.x
    n.index = expr(n.index)
    let r = n.index
    let t = l.type()
    if (t == nil) or (r.type() == nil) {
        n.set_type(nil)
        return n
    }
    when t.kind() is {
        _ => {
            base::errorf("invalid operation: %v (type %v does not support indexing)", n, t)
            n.set_type(nil)
            return n
        }
        types::TSTRING, types::TARRAY, types::TSLICE => {
            n.index = indexlit(n.index)
            if t.is_string() {
                n.set_type(types::byte_type)
            } else {
                n.set_type(t.elem())
            }
            let mutable why = "string"
            if t.is_array() {
                why = "array"
            } else if t.is_slice() {
                why = "slice"
            }
            if (n.index.type() != nil) and not n.index.type().is_integer() {
                base::errorf("non-integer %s index %v", why, n.index)
                return n
            }
        }
        types::TMAP => {
            n.index = assign_conv(n.index, t.key(), "map index")
            n.set_type(t.elem())
            n.set_op(ir::OINDEXMAP)
            n.assigned = false
        }
    }
    return n
}

//x:linkname tc_len_cap cmd/compile/internal/typecheck.tcLenCap
// tcLenCap typechecks an OLEN or OCAP node.
function tc_len_cap(n: &ir::UnaryExpr) -> ir::Node {
    n.x = expr(n.x)
    n.x = default_lit(n.x, nil)
    let l = n.x
    let t = l.type()
    if t == nil {
        n.set_type(nil)
        return n
    }
    let mutable ok: boolean = false
    if t.is_ptr() and t.elem().is_array() {
        ok = true
    } else if n.op() == ir::OLEN {
        ok = okforlen[t.kind()]
    } else {
        ok = okforcap[t.kind()]
    }
    if not ok {
        base::errorf("invalid argument %L for %v", l, n.op())
        n.set_type(nil)
        return n
    }
    n.set_type(types::types[types::TINT])
    return n
}

//x:linkname tc_unsafe_data cmd/compile/internal/typecheck.tcUnsafeData
// tcUnsafeData typechecks an OUNSAFESLICEDATA or OUNSAFESTRINGDATA node.
function tc_unsafe_data(n: &ir::UnaryExpr) -> ir::Node {
    n.x = expr(n.x)
    n.x = default_lit(n.x, nil)
    let l = n.x
    let mutable t = l.type()
    if t == nil {
        n.set_type(nil)
        return n
    }
    let mutable kind: types::Kind = 0
    if n.op() == ir::OUNSAFESLICEDATA {
        kind = types::TSLICE
    } else {
        kind = types::TSTRING
    }
    if t.kind() != kind {
        base::errorf("invalid argument %L for %v", l, n.op())
        n.set_type(nil)
        return n
    }
    if kind == types::TSTRING {
        t = types::byte_type
    } else {
        t = t.elem()
    }
    n.set_type(types::new_ptr(t))
    return n
}

//x:linkname tc_recv cmd/compile/internal/typecheck.tcRecv
// tcRecv typechecks an ORECV node.
function tc_recv(n: &ir::UnaryExpr) -> ir::Node {
    n.x = expr(n.x)
    n.x = default_lit(n.x, nil)
    let l = n.x
    let t = l.type()
    if t == nil {
        n.set_type(nil)
        return n
    }
    if not t.is_chan() {
        base::errorf("invalid operation: %v (receive from non-chan type %v)", n, t)
        n.set_type(nil)
        return n
    }
    if not t.chan_dir().can_recv() {
        base::errorf("invalid operation: %v (receive from send-only type %v)", n, t)
        n.set_type(nil)
        return n
    }
    n.set_type(t.elem())
    return n
}

//x:linkname tc_s_ptr cmd/compile/internal/typecheck.tcSPtr
// tcSPtr typechecks an OSPTR node.
function tc_s_ptr(n: &ir::UnaryExpr) -> ir::Node {
    n.x = expr(n.x)
    let t = n.x.type()
    if t == nil {
        n.set_type(nil)
        return n
    }
    if not t.is_slice() and not t.is_string() {
        base::fatalf("OSPTR of %v", t)
    }
    if t.is_string() {
        n.set_type(types::new_ptr(types::types[types::TUINT8]))
    } else {
        n.set_type(types::new_ptr(t.elem()))
    }
    return n
}

//x:linkname tc_slice cmd/compile/internal/typecheck.tcSlice
// tcSlice typechecks an OSLICE or OSLICE3 node.
function tc_slice(n: &ir::SliceExpr) -> ir::Node {
    n.x = default_lit(expr(n.x), nil)
    n.low = indexlit(expr(n.low))
    n.high = indexlit(expr(n.high))
    n.max = indexlit(expr(n.max))
    let hasmax = n.op().is_slice3()
    let mutable l = n.x
    if l.type() == nil {
        n.set_type(nil)
        return n
    }
    if l.type().is_array() {
        if not ir::is_addressable(n.x) {
            base::errorf("invalid operation %v (slice of unaddressable value)", n)
            n.set_type(nil)
            return n
        }
        let addr = nod_addr(n.x)
        addr.set_implicit(true)
        n.x = expr(addr)
        l = n.x
    }
    let t = l.type()
    let mutable tp: &types::Type = nil
    if t.is_string() {
        if hasmax {
            base::errorf("invalid operation %v (3-index slice of string)", n)
            n.set_type(nil)
            return n
        }
        n.set_type(t)
        n.set_op(ir::OSLICESTR)
    } else if t.is_ptr() and t.elem().is_array() {
        tp = t.elem()
        n.set_type(types::new_slice(tp.elem()))
        types::calc_size(n.type())
        if hasmax {
            n.set_op(ir::OSLICE3_ARR)
        } else {
            n.set_op(ir::OSLICEARR)
        }
    } else if t.is_slice() {
        n.set_type(t)
    } else {
        base::errorf("cannot slice %v (type %v)", l, t)
        n.set_type(nil)
        return n
    }
    if (n.low != nil) and not checksliceindex(n.low) {
        n.set_type(nil)
        return n
    }
    if (n.high != nil) and not checksliceindex(n.high) {
        n.set_type(nil)
        return n
    }
    if (n.max != nil) and not checksliceindex(n.max) {
        n.set_type(nil)
        return n
    }
    return n
}

//x:linkname tc_slice_header cmd/compile/internal/typecheck.tcSliceHeader
// tcSliceHeader typechecks an OSLICEHEADER node.
function tc_slice_header(n: &ir::SliceHeaderExpr) -> ir::Node {
    let t = n.type()
    if t == nil {
        base::fatalf("no type specified for OSLICEHEADER")
    }
    if not t.is_slice() {
        base::fatalf("invalid type %v for OSLICEHEADER", n.type())
    }
    if (n.ptr == nil) or (n.ptr.type() == nil) or not n.ptr.type().is_unsafe_ptr() {
        base::fatalf("need unsafe.Pointer for OSLICEHEADER")
    }
    n.ptr = expr(n.ptr)
    n.len = default_lit(expr(n.len), types::types[types::TINT])
    n.cap = default_lit(expr(n.cap), types::types[types::TINT])
    return n
}

//x:linkname tc_string_header cmd/compile/internal/typecheck.tcStringHeader
// tcStringHeader typechecks an OSTRINGHEADER node.
function tc_string_header(n: &ir::StringHeaderExpr) -> ir::Node {
    let t = n.type()
    if t == nil {
        base::fatalf("no type specified for OSTRINGHEADER")
    }
    if not t.is_string() {
        base::fatalf("invalid type %v for OSTRINGHEADER", n.type())
    }
    if (n.ptr == nil) or (n.ptr.type() == nil) or not n.ptr.type().is_unsafe_ptr() {
        base::fatalf("need unsafe.Pointer for OSTRINGHEADER")
    }
    n.ptr = expr(n.ptr)
    n.len = default_lit(expr(n.len), types::types[types::TINT])
    return n
}

//x:linkname tc_star cmd/compile/internal/typecheck.tcStar
// tcStar typechecks an ODEREF node, which may be an expression or a type.
function tc_star(n: &ir::StarExpr, top: integer) -> ir::Node {
    n.x = typecheck(n.x, CTX_EXPR | CTX_TYPE)
    let l = n.x
    let t = l.type()
    if t == nil {
        n.set_type(nil)
        return n
    }
    if l.op() == ir::OTYPE {
        base::fatalf("unexpected type in deref expression: %v", l)
    }
    if not t.is_ptr() {
        if (top & (CTX_EXPR | CTX_STMT)) != 0 {
            base::errorf("invalid indirect of %L", n.x)
            n.set_type(nil)
            return n
        }
        base::errorf("%v is not a type", l)
        return n
    }
    n.set_type(t.elem())
    return n
}

//x:linkname tc_unary_arith cmd/compile/internal/typecheck.tcUnaryArith
// tcUnaryArith typechecks a unary arithmetic expression.
function tc_unary_arith(n: &ir::UnaryExpr) -> ir::Node {
    n.x = expr(n.x)
    let l = n.x
    let t = l.type()
    if t == nil {
        n.set_type(nil)
        return n
    }
    if not okfor[n.op()][default_type(t).kind()] {
        base::errorf("invalid operation: %v (operator %v not defined on %s)", n, n.op(), typekind(t))
        n.set_type(nil)
        return n
    }
    n.set_type(t)
    return n
}
