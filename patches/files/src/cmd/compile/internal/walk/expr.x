// Copyright 2009 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module walk

import fmt
import x.constant
import internal.abi
import internal.buildcfg
import strings
import cmd.compile.internal.base
import cmd.compile.internal.ir
import cmd.compile.internal.noder
import cmd.compile.internal.objw
import cmd.compile.internal.reflectdata
import cmd.compile.internal.rttype
import cmd.compile.internal.staticdata
import cmd.compile.internal.typecheck
import cmd.compile.internal.types
import cmd.internal.obj
import cmd.internal.objabi
import unsafe as _

//x:linkname walk_expr cmd/compile/internal/walk.walkExpr
// The result of walkExpr MUST be assigned back to n, e.g.
//
//	n.Left = walkExpr(n.Left, init)
function walk_expr(mutable n: ir::Node, init: &ir::Nodes) -> ir::Node {
    if n == nil {
        return n
    }
    {
        let (mutable n_inner, ok) = try_as<ir::InitNode>(n)
        if ok and (init == n_inner.ptr_init()) {
            base::fatalf("walkExpr init == &n->ninit")
        }
    }
    if n.init().length() != 0 {
        walk_stmt_list(n.init())
        init.append(ir::take_init(n)...)
    }
    let lno = ir::set_pos(n)
    if base::flag.lower_w > 1 {
        ir::dump("before walk expr", n)
    }
    if n.typecheck() != 1 {
        base::fatalf("missed typecheck: %+v", n)
    }
    if n.type().is_untyped() {
        base::fatalf("expression has untyped type: %+v", n)
    }
    n = walk_expr1(n, init)
    {
        let typ = n.type()
        if (typ != nil) and (typ.kind() != types::TBLANK) and not typ.is_func_arg_struct() {
            types::check_size(typ)
        }
    }
    {
        let (mutable n_inner_2, ok_inner) = try_as<&ir::Name>(n)
        if ok_inner and (n_inner_2.heapaddr != nil) {
            types::check_size(n_inner_2.heapaddr.type())
        }
    }
    if ir::is_const(n, constant::STRING) {
        _ = staticdata::string_sym(n.pos(), constant::string_val(n.val()))
    }
    if (base::flag.lower_w != 0) and (n != nil) {
        ir::dump("after walk expr", n)
    }
    base::pos = lno
    return n
}

//x:linkname walk_expr1 cmd/compile/internal/walk.walkExpr1
function walk_expr1(n: ir::Node, init: &ir::Nodes) -> ir::Node {
    when n.op() is {
        _ => {
            ir::dump("walk", n)
            base::fatalf("walkExpr: switch 1 unknown op %+v", n.op())
            panic("unreachable")
        }
        ir::OGETG, ir::OGETCALLERSP => {
            return n
        }
        ir::OTYPE, ir::ONAME, ir::OLITERAL, ir::ONIL, ir::OLINKSYMOFFSET => {
            return n
        }
        ir::OMETHEXPR => {
            let n_inner = assert_as<&ir::SelectorExpr>(n)
            return n_inner.func_name()
        }
        ir::OMIN, ir::OMAX => {
            let n_inner_2 = assert_as<&ir::CallExpr>(n)
            return walk_min_max(n_inner_2, init)
        }
        ir::ONOT, ir::ONEG, ir::OPLUS, ir::OBITNOT, ir::OREAL, ir::OIMAG, ir::OSPTR, ir::OITAB, ir::OIDATA => {
            let n_inner_3 = assert_as<&ir::UnaryExpr>(n)
            n_inner_3.x = walk_expr(n_inner_3.x, init)
            return n_inner_3
        }
        ir::ODOTMETH, ir::ODOTINTER => {
            let n_inner_4 = assert_as<&ir::SelectorExpr>(n)
            n_inner_4.x = walk_expr(n_inner_4.x, init)
            return n_inner_4
        }
        ir::OADDR => {
            let n_inner_5 = assert_as<&ir::AddrExpr>(n)
            n_inner_5.x = walk_expr(n_inner_5.x, init)
            return n_inner_5
        }
        ir::ODEREF => {
            let n_inner_6 = assert_as<&ir::StarExpr>(n)
            n_inner_6.x = walk_expr(n_inner_6.x, init)
            return n_inner_6
        }
        ir::OMAKEFACE, ir::OAND, ir::OANDNOT, ir::OSUB, ir::OMUL, ir::OADD, ir::OOR, ir::OXOR, ir::OLSH, ir::ORSH, ir::OUNSAFEADD => {
            let n_inner_7 = assert_as<&ir::BinaryExpr>(n)
            n_inner_7.x = walk_expr(n_inner_7.x, init)
            n_inner_7.y = walk_expr(n_inner_7.y, init)
            if (n_inner_7.op() == ir::OUNSAFEADD) and ir::should_check_ptr(ir::cur_func, 1) {
                let x = typecheck::conv_nop(n_inner_7.x, types::types[types::TUINTPTR])
                let y = typecheck::conv(n_inner_7.y, types::types[types::TUINTPTR])
                let conv = typecheck::conv_nop(ir::new_binary_expr(n_inner_7.pos(), ir::OADD, x, y), types::types[types::TUNSAFEPTR])
                walk_expr(conv, init)
            }
            return n_inner_7
        }
        ir::OUNSAFESLICE => {
            let n_inner_8 = assert_as<&ir::BinaryExpr>(n)
            return walk_unsafe_slice(n_inner_8, init)
        }
        ir::OUNSAFESTRING => {
            let n_inner_9 = assert_as<&ir::BinaryExpr>(n)
            return walk_unsafe_string(n_inner_9, init)
        }
        ir::OUNSAFESTRINGDATA, ir::OUNSAFESLICEDATA => {
            let n_inner_10 = assert_as<&ir::UnaryExpr>(n)
            return walk_unsafe_data(n_inner_10, init)
        }
        ir::ODOT, ir::ODOTPTR => {
            let n_inner_11 = assert_as<&ir::SelectorExpr>(n)
            return walk_dot(n_inner_11, init)
        }
        ir::ODOTTYPE, ir::ODOTTYPE2 => {
            let n_inner_12 = assert_as<&ir::TypeAssertExpr>(n)
            return walk_dot_type(n_inner_12, init)
        }
        ir::ODYNAMICDOTTYPE, ir::ODYNAMICDOTTYPE2 => {
            let n_inner_13 = assert_as<&ir::DynamicTypeAssertExpr>(n)
            return walk_dynamic_dot_type(n_inner_13, init)
        }
        ir::OLEN, ir::OCAP => {
            let n_inner_14 = assert_as<&ir::UnaryExpr>(n)
            return walk_len_cap(n_inner_14, init)
        }
        ir::OCOMPLEX => {
            let n_inner_15 = assert_as<&ir::BinaryExpr>(n)
            n_inner_15.x = walk_expr(n_inner_15.x, init)
            n_inner_15.y = walk_expr(n_inner_15.y, init)
            return n_inner_15
        }
        ir::OEQ, ir::ONE, ir::OLT, ir::OLE, ir::OGT, ir::OGE => {
            let n_inner_16 = assert_as<&ir::BinaryExpr>(n)
            return walk_compare(n_inner_16, init)
        }
        ir::OANDAND, ir::OOROR => {
            let n_inner_17 = assert_as<&ir::LogicalExpr>(n)
            return walk_logical(n_inner_17, init)
        }
        ir::OPRINT, ir::OPRINTLN => {
            return walk_print(assert_as<&ir::CallExpr>(n), init)
        }
        ir::OPANIC => {
            let n_inner_18 = assert_as<&ir::UnaryExpr>(n)
            return mkcall("gopanic", nil, init, n_inner_18.x)
        }
        ir::ORECOVER => {
            return walk_recover(assert_as<&ir::CallExpr>(n), init)
        }
        ir::OCFUNC => {
            return n
        }
        ir::OCALLINTER, ir::OCALLFUNC => {
            let n_inner_19 = assert_as<&ir::CallExpr>(n)
            return walk_call(n_inner_19, init)
        }
        ir::OAS, ir::OASOP => {
            return walk_assign(init, n)
        }
        ir::OAS2 => {
            let n_inner_20 = assert_as<&ir::AssignListStmt>(n)
            return walk_assign_list(init, n_inner_20)
        }
        ir::OAS2_FUNC => {
            let n_inner_21 = assert_as<&ir::AssignListStmt>(n)
            return walk_assign_func(init, n_inner_21)
        }
        ir::OAS2_RECV => {
            let n_inner_22 = assert_as<&ir::AssignListStmt>(n)
            return walk_assign_recv(init, n_inner_22)
        }
        ir::OAS2_MAPR => {
            let n_inner_23 = assert_as<&ir::AssignListStmt>(n)
            return walk_assign_map_read(init, n_inner_23)
        }
        ir::ODELETE => {
            let n_inner_24 = assert_as<&ir::CallExpr>(n)
            return walk_delete(init, n_inner_24)
        }
        ir::OAS2_DOTTYPE => {
            let n_inner_25 = assert_as<&ir::AssignListStmt>(n)
            return walk_assign_dot_type(n_inner_25, init)
        }
        ir::OCONVIFACE => {
            let n_inner_26 = assert_as<&ir::ConvExpr>(n)
            return walk_conv_interface(n_inner_26, init)
        }
        ir::OCONV, ir::OCONVNOP => {
            let n_inner_27 = assert_as<&ir::ConvExpr>(n)
            return walk_conv(n_inner_27, init)
        }
        ir::OSLICE2_ARR => {
            let n_inner_28 = assert_as<&ir::ConvExpr>(n)
            return walk_slice_to_array(n_inner_28, init)
        }
        ir::OSLICE2_ARRPTR => {
            let n_inner_29 = assert_as<&ir::ConvExpr>(n)
            n_inner_29.x = walk_expr(n_inner_29.x, init)
            return n_inner_29
        }
        ir::ODIV, ir::OMOD => {
            let n_inner_30 = assert_as<&ir::BinaryExpr>(n)
            return walk_div_mod(n_inner_30, init)
        }
        ir::OINDEX => {
            let n_inner_31 = assert_as<&ir::IndexExpr>(n)
            return walk_index(n_inner_31, init)
        }
        ir::OINDEXMAP => {
            let n_inner_32 = assert_as<&ir::IndexExpr>(n)
            return walk_index_map(n_inner_32, init)
        }
        ir::ORECV => {
            base::fatalf("walkExpr ORECV")
            panic("unreachable")
        }
        ir::OSLICEHEADER => {
            let n_inner_33 = assert_as<&ir::SliceHeaderExpr>(n)
            return walk_slice_header(n_inner_33, init)
        }
        ir::OSTRINGHEADER => {
            let n_inner_34 = assert_as<&ir::StringHeaderExpr>(n)
            return walk_string_header(n_inner_34, init)
        }
        ir::OSLICE, ir::OSLICEARR, ir::OSLICESTR, ir::OSLICE3, ir::OSLICE3_ARR => {
            let n_inner_35 = assert_as<&ir::SliceExpr>(n)
            return walk_slice(n_inner_35, init)
        }
        ir::ONEW => {
            let n_inner_36 = assert_as<&ir::UnaryExpr>(n)
            return walk_new(n_inner_36, init)
        }
        ir::OADDSTR => {
            return walk_add_string(assert_as<&ir::AddStringExpr>(n), init, nil)
        }
        ir::OAPPEND => {
            base::fatalf("append outside assignment")
            panic("unreachable")
        }
        ir::OCOPY => {
            return walk_copy(assert_as<&ir::BinaryExpr>(n), init, base::flag.cfg.instrumenting and not base::flag.compiling_runtime)
        }
        ir::OCLEAR => {
            let n_inner_37 = assert_as<&ir::UnaryExpr>(n)
            return walk_clear(n_inner_37, init)
        }
        ir::OCLOSE => {
            let n_inner_38 = assert_as<&ir::UnaryExpr>(n)
            return walk_close(n_inner_38, init)
        }
        ir::OMAKECHAN => {
            let n_inner_39 = assert_as<&ir::MakeExpr>(n)
            return walk_make_chan(n_inner_39, init)
        }
        ir::OMAKEMAP => {
            let n_inner_40 = assert_as<&ir::MakeExpr>(n)
            return walk_make_map(n_inner_40, init)
        }
        ir::OMAKESLICE => {
            let n_inner_41 = assert_as<&ir::MakeExpr>(n)
            return walk_make_slice(n_inner_41, init)
        }
        ir::OMAKESLICECOPY => {
            let n_inner_42 = assert_as<&ir::MakeExpr>(n)
            return walk_make_slice_copy(n_inner_42, init)
        }
        ir::ORUNESTR => {
            let n_inner_43 = assert_as<&ir::ConvExpr>(n)
            return walk_rune_to_string(n_inner_43, init)
        }
        ir::OBYTES2_STR, ir::ORUNES2_STR => {
            let n_inner_44 = assert_as<&ir::ConvExpr>(n)
            return walk_bytes_runes_to_string(n_inner_44, init)
        }
        ir::OBYTES2_STRTMP => {
            let n_inner_45 = assert_as<&ir::ConvExpr>(n)
            return walk_bytes_to_string_temp(n_inner_45, init)
        }
        ir::OSTR2_BYTES => {
            let n_inner_46 = assert_as<&ir::ConvExpr>(n)
            return walk_string_to_bytes(n_inner_46, init)
        }
        ir::OSTR2_BYTESTMP => {
            let n_inner_47 = assert_as<&ir::ConvExpr>(n)
            return walk_string_to_bytes_temp(n_inner_47, init)
        }
        ir::OSTR2_RUNES => {
            let n_inner_48 = assert_as<&ir::ConvExpr>(n)
            return walk_string_to_runes(n_inner_48, init)
        }
        ir::OARRAYLIT, ir::OSLICELIT, ir::OMAPLIT, ir::OSTRUCTLIT, ir::OPTRLIT => {
            return walk_comp_lit(n, init)
        }
        ir::OSEND => {
            let n_inner_49 = assert_as<&ir::SendStmt>(n)
            return walk_send(n_inner_49, init)
        }
        ir::OCLOSURE => {
            return walk_closure(assert_as<&ir::ClosureExpr>(n), init)
        }
        ir::OMETHVALUE => {
            return walk_method_value(assert_as<&ir::SelectorExpr>(n), init)
        }
        ir::OMOVE2_HEAP => {
            let n_inner_50 = assert_as<&ir::MoveToHeapExpr>(n)
            n_inner_50.slice = walk_expr(n_inner_50.slice, init)
            return n_inner_50
        }
    }
}

//x:linkname walk_expr_list cmd/compile/internal/walk.walkExprList
// walk the whole tree of the body of an
// expression or simple statement.
// the types expressions are calculated.
// compile-time constants are evaluated.
// complex side effects like statements are appended to init.
function walk_expr_list(s: [ir::Node], init: &ir::Nodes) {
    for i in 0..<s.length() {
        s[i] = walk_expr(s[i], init)
    }
}

//x:linkname walk_expr_list_cheap cmd/compile/internal/walk.walkExprListCheap
function walk_expr_list_cheap(s: [ir::Node], init: &ir::Nodes) {
    for (i, n) in s {
        s[i] = cheap_expr(n, init)
        s[i] = walk_expr(s[i], init)
    }
}

//x:linkname walk_expr_list_safe cmd/compile/internal/walk.walkExprListSafe
function walk_expr_list_safe(s: [ir::Node], init: &ir::Nodes) {
    for (i, n) in s {
        s[i] = safe_expr(n, init)
        s[i] = walk_expr(s[i], init)
    }
}

//x:linkname cheap_expr cmd/compile/internal/walk.cheapExpr
// return side-effect free and cheap n, appending side effects to init.
// result may not be assignable.
function cheap_expr(n: ir::Node, init: &ir::Nodes) -> ir::Node {
    when n.op() is {
        ir::ONAME, ir::OLITERAL, ir::ONIL => {
            return n
        }
    }
    return copy_expr(n, n.type(), init)
}

//x:linkname safe_expr cmd/compile/internal/walk.safeExpr
// return side effect-free n, appending side effects to init.
// result is assignable if n is.
function safe_expr(n: ir::Node, init: &ir::Nodes) -> ir::Node {
    if n == nil {
        return nil
    }
    if n.init().length() != 0 {
        walk_stmt_list(n.init())
        init.append(ir::take_init(n)...)
    }
    when n.op() is {
        ir::ONAME, ir::OLITERAL, ir::ONIL, ir::OLINKSYMOFFSET => {
            return n
        }
        ir::OLEN, ir::OCAP => {
            let n_inner = assert_as<&ir::UnaryExpr>(n)
            let l = safe_expr(n_inner.x, init)
            if l == n_inner.x {
                return n_inner
            }
            let a = assert_as<&ir::UnaryExpr>(ir::copy(n_inner))
            a.x = l
            return walk_expr(typecheck::expr(a), init)
        }
        ir::ODOT, ir::ODOTPTR => {
            let n_inner_2 = assert_as<&ir::SelectorExpr>(n)
            let l_inner = safe_expr(n_inner_2.x, init)
            if l_inner == n_inner_2.x {
                return n_inner_2
            }
            let a_inner = assert_as<&ir::SelectorExpr>(ir::copy(n_inner_2))
            a_inner.x = l_inner
            return walk_expr(typecheck::expr(a_inner), init)
        }
        ir::ODEREF => {
            let n_inner_3 = assert_as<&ir::StarExpr>(n)
            let l_inner_2 = safe_expr(n_inner_3.x, init)
            if l_inner_2 == n_inner_3.x {
                return n_inner_3
            }
            let a_inner_2 = assert_as<&ir::StarExpr>(ir::copy(n_inner_3))
            a_inner_2.x = l_inner_2
            return walk_expr(typecheck::expr(a_inner_2), init)
        }
        ir::OINDEX, ir::OINDEXMAP => {
            let n_inner_4 = assert_as<&ir::IndexExpr>(n)
            let l_inner_3 = safe_expr(n_inner_4.x, init)
            let r = safe_expr(n_inner_4.index, init)
            if (l_inner_3 == n_inner_4.x) and (r == n_inner_4.index) {
                return n_inner_4
            }
            let a_inner_3 = assert_as<&ir::IndexExpr>(ir::copy(n_inner_4))
            a_inner_3.x = l_inner_3
            a_inner_3.index = r
            return walk_expr(typecheck::expr(a_inner_3), init)
        }
        ir::OSTRUCTLIT, ir::OARRAYLIT, ir::OSLICELIT => {
            let n_inner_5 = assert_as<&ir::CompLitExpr>(n)
            if is_static_composite_literal(n_inner_5) {
                return n_inner_5
            }
        }
    }
    if ir::is_addressable(n) {
        base::fatalf("missing lvalue case in safeExpr: %v", n)
    }
    return cheap_expr(n, init)
}

//x:linkname copy_expr cmd/compile/internal/walk.copyExpr
function copy_expr(n: ir::Node, t: &types::Type, init: &ir::Nodes) -> ir::Node {
    let l = typecheck::temp_at(base::pos, ir::cur_func, t)
    append_walk_stmt(init, ir::new_assign_stmt(base::pos, l, n))
    return l
}

//x:linkname walk_add_string cmd/compile/internal/walk.walkAddString
// walkAddString walks a string concatenation expression x.
// If conv is non nil, x is the conv.X field.
function walk_add_string(x: &ir::AddStringExpr, init: &ir::Nodes, conv: &ir::ConvExpr) -> ir::Node {
    let c = x.list.length()
    if c < 2 {
        base::fatalf("walkAddString count %d too small", c)
    }
    let mutable typ = x.type()
    if conv != nil {
        typ = conv.type()
    }
    let mutable args: [ir::Node] = nil
    let mutable fn: string = ""
    let mutable fnsmall: string = ""
    let mutable fnbig: string = ""
    let mutable buf = typecheck::nod_nil()
    when {
        _ => {
            base::fatalf_at(x.pos(), "unexpected type: %v", typ)
        }
        typ.is_string() => {
            if x.esc() == ir::ESC_NONE {
                let mutable sz = (0 as int64)
                for n1 in x.list {
                    if n1.op() == ir::OLITERAL {
                        sz += (ir::string_val(n1).length() as int64)
                    }
                }
                if sz < TMPSTRINGBUFSIZE {
                    buf = stack_buf_addr(TMPSTRINGBUFSIZE, types::types[types::TUINT8])
                }
            }
            args = ([ir::Node]) { buf }
            (fnsmall, fnbig) = ("concatstring%d", "concatstrings")
        }
        (typ.is_slice() and typ.elem().is_kind(types::TUINT8)) => {
            if (conv != nil) and (conv.esc() == ir::ESC_NONE) {
                buf = stack_buf_addr(TMPSTRINGBUFSIZE, types::types[types::TUINT8])
            }
            args = ([ir::Node]) { buf }
            (fnsmall, fnbig) = ("concatbyte%d", "concatbytes")
        }
    }
    if c <= 5 {
        fn = fmt::sprintf(fnsmall, c)
        for n2 in x.list {
            args = args.appending(typecheck::conv(n2, types::types[types::TSTRING]))
        }
    } else {
        fn = fnbig
        let t = types::new_slice(types::types[types::TSTRING])
        let slargs = ([ir::Node])::with_length(x.list.length())
        for (i, n2_inner) in x.list {
            slargs[i] = typecheck::conv(n2_inner, types::types[types::TSTRING])
        }
        let slice = ir::new_comp_lit_expr(base::pos, ir::OCOMPLIT, t, slargs)
        slice.prealloc = x.prealloc
        args = args.appending(slice)
        slice.set_esc(ir::ESC_NONE)
    }
    let cat = typecheck::lookup_runtime(fn)
    let r = ir::new_call_expr(base::pos, ir::OCALL, cat, nil)
    r.args = args
    let mutable r1 = typecheck::expr(r)
    r1 = walk_expr(r1, init)
    r1.set_type(typ)
    return r1
}

struct HookInfo {
    param_type: types::Kind,
    args_num: integer,
    runtime_func: string,
}

let hooks = ({string: HookInfo}) { "strings.EqualFold": HookInfo { param_type: types::TSTRING, args_num: 2, runtime_func: "libfuzzerHookEqualFold" } }

//x:linkname walk_call cmd/compile/internal/walk.walkCall
// walkCall walks an OCALLFUNC or OCALLINTER node.
function walk_call(n: &ir::CallExpr, init: &ir::Nodes) -> ir::Node {
    if n.op() == ir::OCALLMETH {
        base::fatalf_at(n.pos(), "OCALLMETH missed by typecheck")
    }
    if (n.op() == ir::OCALLINTER) or (n.fun.op() == ir::OMETHEXPR) {
        usemethod(n)
    }
    if n.op() == ir::OCALLINTER {
        reflectdata::mark_used_iface_method(n)
    }
    if (n.op() == ir::OCALLFUNC) and (n.fun.op() == ir::OCLOSURE) {
        direct_closure_call(n)
    }
    if ir::is_func_pc_intrinsic(n) {
        let name = assert_as<&ir::Name>(n.fun).sym().name
        let arg = n.args[0]
        let mutable want_abi: obj::ABI = 0
        when name is {
            "FuncPCABI0", "func_pcabi0" => {
                want_abi = obj::ABI0
            }
            "FuncPCABIInternal", "func_pcabi_internal" => {
                want_abi = obj::ABI_INTERNAL
            }
        }
        if n.type() != types::types[types::TUINTPTR] {
            base::fatalf_at(n.pos(), "FuncPC intrinsic should return uintptr, got %v", n.type())
        }
        let n_inner = ir::func_pc(n.pos(), arg, want_abi)
        return walk_expr(n_inner, init)
    }
    if n.op() == ir::OCALLFUNC {
        let fn = ir::static_callee_name(n.fun)
        if (fn != nil) and (fn.sym().pkg.path == "internal/abi") and (strings::has_prefix(fn.sym().name, "EscapeNonString[") or strings::has_prefix(fn.sym().name, "escape_non_string[")) {
            let ps = fn.type().params()
            if (ps.length() == 2) and ps[1].type.is_shape() {
                return walk_expr(n.args[1], init)
            }
        }
    }
    {
        let (name_inner, ok) = try_as<&ir::Name>(n.fun)
        if ok {
            let sym = name_inner.sym()
            if (sym.pkg.path == "go.runtime") and (sym.name == "deferrangefunc") {
                ir::cur_func.set_has_defer(true)
                ir::cur_func.set_open_coded_defer_disallowed(true)
            }
        }
    }
    walk_call1(n, init)
    return n
}

//x:linkname walk_call1 cmd/compile/internal/walk.walkCall1
function walk_call1(n: &ir::CallExpr, init: &ir::Nodes) {
    if n.walked() {
        return
    }
    n.set_walked(true)
    if n.op() == ir::OCALLMETH {
        base::fatalf_at(n.pos(), "OCALLMETH missed by typecheck")
    }
    let args = n.args
    let params = n.fun.type().params()
    n.fun = walk_expr(n.fun, init)
    walk_expr_list(args, init)
    for (i, arg) in args {
        let param = params[i]
        if not types::identical(arg.type(), param.type) {
            base::fatalf_at(n.pos(), "assigning %L to parameter %v (type %v)", arg, param.sym, param.type)
        }
        if may_call(arg) {
            let tmp = typecheck::temp_at(base::pos, ir::cur_func, param.type)
            init.append(convas(assert_as<&ir::AssignStmt>(typecheck::stmt(ir::new_assign_stmt(base::pos, tmp, arg))), init))
            args[i] = tmp
        }
    }
    let fun_sym = n.fun.sym()
    if (base::debug.libfuzzer != 0) and (fun_sym != nil) {
        {
            let (hook, found) = hooks[fun_sym.pkg.path + "." + fun_sym.name]
            if found {
                if args.length() != hook.args_num {
                    panic(fmt::sprintf("%s.%s expects %d arguments, but received %d", fun_sym.pkg.path, fun_sym.name, hook.args_num, args.length()))
                }
                let mutable hook_args: [ir::Node] = nil
                for arg_inner in args {
                    hook_args = hook_args.appending(tracecmp_arg(arg_inner, types::types[hook.param_type], init))
                }
                hook_args = hook_args.appending(fake_pc(n))
                init.append(mkcall(hook.runtime_func, nil, init, hook_args...))
            }
        }
    }
}

//x:linkname walk_div_mod cmd/compile/internal/walk.walkDivMod
// walkDivMod walks an ODIV or OMOD node.
function walk_div_mod(n: &ir::BinaryExpr, init: &ir::Nodes) -> ir::Node {
    n.x = walk_expr(n.x, init)
    n.y = walk_expr(n.y, init)
    let et = n.x.type().kind()
    if types::is_complex[et] and (n.op() == ir::ODIV) {
        let t = n.type()
        let call = mkcall("complex128div", types::types[types::TCOMPLEX128], init, typecheck::conv(n.x, types::types[types::TCOMPLEX128]), typecheck::conv(n.y, types::types[types::TCOMPLEX128]))
        return typecheck::conv(call, t)
    }
    if types::is_float[et] {
        return n
    }
    if (types::reg_size < 8) and ((et == types::TINT64) or (et == types::TUINT64)) {
        if n.y.op() == ir::OLITERAL {
            when et is {
                types::TINT64 => {
                    if ir::int64_val(n.y) != 0 {
                        return n
                    }
                }
                types::TUINT64 => {
                    if ir::uint64_val(n.y) != 0 {
                        return n
                    }
                }
            }
        }
        let mutable fn: string = ""
        if et == types::TINT64 {
            fn = "int64"
        } else {
            fn = "uint64"
        }
        if n.op() == ir::ODIV {
            fn += "div"
        } else {
            fn += "mod"
        }
        return mkcall(fn, n.type(), init, typecheck::conv(n.x, types::types[et]), typecheck::conv(n.y, types::types[et]))
    }
    return n
}

//x:linkname walk_dot cmd/compile/internal/walk.walkDot
// walkDot walks an ODOT or ODOTPTR node.
function walk_dot(n: &ir::SelectorExpr, init: &ir::Nodes) -> ir::Node {
    usefield(n)
    n.x = walk_expr(n.x, init)
    return n
}

//x:linkname walk_dot_type cmd/compile/internal/walk.walkDotType
// walkDotType walks an ODOTTYPE or ODOTTYPE2 node.
function walk_dot_type(n: &ir::TypeAssertExpr, init: &ir::Nodes) -> ir::Node {
    n.x = walk_expr(n.x, init)
    if not n.type().is_interface() and not n.x.type().is_empty_interface() {
        n.i_tab = reflectdata::i_tab_addr_at(base::pos, n.type(), n.x.type())
    }
    if n.x.type().is_interface() and n.type().is_interface() and not n.type().is_empty_interface() {
        n.descriptor = make_type_assert_descriptor(n.type(), n.op() == ir::ODOTTYPE2)
    }
    return n
}

//x:linkname shape_type_assert_impossible cmd/compile/internal/walk.shapeTypeAssertImpossible
// shapeTypeAssertImpossible reports whether a type assertion from src
// to concrete type dst can never succeed because they have
// incompatible shape types.
function shape_type_assert_impossible(src: ir::Node, dst: &types::Type) -> boolean {
    if dst.is_interface() {
        return false
    }
    let src_shape = conv_iface_shape_type(src)
    if src_shape == nil {
        return false
    }
    return not types::identical(src_shape, noder::shapify(dst, false)) and not types::identical(src_shape, noder::shapify(dst, true))
}

//x:linkname conv_iface_shape_type cmd/compile/internal/walk.convIfaceShapeType
// convIfaceShapeType returns the shape type from which src was
// created via OCONVIFACE, or nil.
function conv_iface_shape_type(mutable src: ir::Node) -> &types::Type {
    loop {
        when src is type {
            &ir::ParenExpr as s => {
                src = s.x
                continue
            }
            &ir::ConvExpr as s => {
                if s.op() == ir::OCONVNOP {
                    src = s.x
                    continue
                }
                if s.op() == ir::OCONVIFACE {
                    let src_type = s.x.type()
                    if (src_type != nil) and not src_type.is_interface() and src_type.is_shape() {
                        return src_type
                    }
                    return nil
                }
            }
        }
        break
    }
    {
        let (name, ok) = try_as<&ir::Name>(src)
        if ok and (shape_conv_sources != nil) {
            return shape_conv_sources[name.canonical()]
        }
    }
    return nil
}

//x:linkname make_type_assert_descriptor cmd/compile/internal/walk.makeTypeAssertDescriptor
function make_type_assert_descriptor(target: &types::Type, can_fail: boolean) -> &obj::LSym {
    let lsym = types::local_pkg.lookup(fmt::sprintf(".typeAssert.%d", type_assert_gen)).linksym_abi(obj::ABI0)
    type_assert_gen += 1
    let c = rttype::new_cursor(lsym, 0, rttype::type_assert)
    c.field("Cache").write_ptr(typecheck::lookup_runtime_var("emptyTypeAssertCache"))
    c.field("Inter").write_ptr(reflectdata::type_linksym(target))
    c.field("CanFail").write_bool(can_fail)
    objw::global(lsym, (rttype::type_assert.size() as int32), obj::LOCAL)
    lsym.gotype = reflectdata::type_linksym(rttype::type_assert)
    return lsym
}

//x:linkname type_assert_gen cmd/compile/internal/walk.typeAssertGen
let mutable type_assert_gen: integer

//x:linkname walk_dynamic_dot_type cmd/compile/internal/walk.walkDynamicDotType
// walkDynamicDotType walks an ODYNAMICDOTTYPE or ODYNAMICDOTTYPE2 node.
function walk_dynamic_dot_type(n: &ir::DynamicTypeAssertExpr, init: &ir::Nodes) -> ir::Node {
    n.x = walk_expr(n.x, init)
    n.r_type = walk_expr(n.r_type, init)
    n.i_tab = walk_expr(n.i_tab, init)
    if (n.r_type != nil) and (n.r_type.op() == ir::OADDR) {
        let addr = assert_as<&ir::AddrExpr>(n.r_type)
        if addr.x.op() == ir::OLINKSYMOFFSET {
            let r = ir::new_type_assert_expr(n.pos(), n.x, n.type())
            if n.op() == ir::ODYNAMICDOTTYPE2 {
                r.set_op(ir::ODOTTYPE2)
            }
            r.set_type(n.type())
            r.set_typecheck(1)
            return walk_expr(r, init)
        }
    }
    return n
}

//x:linkname walk_index cmd/compile/internal/walk.walkIndex
// walkIndex walks an OINDEX node.
function walk_index(n: &ir::IndexExpr, init: &ir::Nodes) -> ir::Node {
    n.x = walk_expr(n.x, init)
    let r = n.index
    n.index = walk_expr(n.index, init)
    if n.bounded() {
        return n
    }
    let mutable t = n.x.type()
    if (t != nil) and t.is_ptr() {
        t = t.elem()
    }
    if t.is_array() {
        n.set_bounded(bounded(r, t.num_elem()))
        if (base::flag.lower_m != 0) and n.bounded() and not ir::is_const(n.index, constant::INT) {
            base::warn("index bounds check elided")
        }
    } else if ir::is_const(n.x, constant::STRING) {
        n.set_bounded(bounded(r, (ir::string_val(n.x).length() as int64)))
        if (base::flag.lower_m != 0) and n.bounded() and not ir::is_const(n.index, constant::INT) {
            base::warn("index bounds check elided")
        }
    }
    return n
}

//x:linkname map_key_arg cmd/compile/internal/walk.mapKeyArg
// mapKeyArg returns an expression for key that is suitable to be passed
// as the key argument for runtime map* functions.
// n is the map indexing or delete Node (to provide Pos).
function map_key_arg(fast: integer, n: ir::Node, key: ir::Node, assigned: boolean) -> ir::Node {
    if fast == MAPSLOW {
        return typecheck::nod_addr(key)
    }
    if assigned {
        return key
    }
    when fast is {
        MAPFAST32PTR => {
            return ir::new_conv_expr(n.pos(), ir::OCONVNOP, types::types[types::TUINT32], key)
        }
        MAPFAST64PTR => {
            return ir::new_conv_expr(n.pos(), ir::OCONVNOP, types::types[types::TUINT64], key)
        }
        _ => {
            return key
        }
    }
}

//x:linkname walk_index_map cmd/compile/internal/walk.walkIndexMap
// walkIndexMap walks an OINDEXMAP node.
// It replaces m[k] with *map{access1,assign}(maptype, m, &k)
function walk_index_map(n: &ir::IndexExpr, init: &ir::Nodes) -> ir::Node {
    n.x = walk_expr(n.x, init)
    n.index = walk_expr(n.index, init)
    let map_ = n.x
    let t = map_.type()
    let fast = mapfast(t)
    let key = map_key_arg(fast, n, n.index, n.assigned)
    let mutable args = ([ir::Node]) { reflectdata::index_map_r_type(base::pos, n), map_, key }
    let mutable map_fn: ir::Node = nil
    when {
        n.assigned => {
            map_fn = mapfn(mapassign[fast], t, false)
        }
        (t.elem().size() > abi::ZERO_VAL_SIZE) => {
            args = args.appending(reflectdata::zero_addr(t.elem().size()))
            map_fn = mapfn("mapaccess1_fat", t, true)
        }
        _ => {
            map_fn = mapfn(mapaccess1[fast], t, false)
        }
    }
    let call = mkcall1(map_fn, nil, init, args...)
    call.set_type(types::new_ptr(t.elem()))
    call.mark_non_nil()
    let star = ir::new_star_expr(base::pos, call)
    star.set_type(t.elem())
    star.set_typecheck(1)
    return star
}

//x:linkname walk_logical cmd/compile/internal/walk.walkLogical
// walkLogical walks an OANDAND or OOROR node.
function walk_logical(n: &ir::LogicalExpr, init: &ir::Nodes) -> ir::Node {
    n.x = walk_expr(n.x, init)
    let ll: ir::Nodes = nil
    n.y = walk_expr(n.y, &ll)
    n.y = ir::init_expr(ll, n.y)
    return n
}

//x:linkname walk_send cmd/compile/internal/walk.walkSend
// walkSend walks an OSEND node.
function walk_send(n: &ir::SendStmt, init: &ir::Nodes) -> ir::Node {
    let mutable n1 = n.value
    n1 = typecheck::assign_conv(n1, n.chan.type().elem(), "chan send")
    n1 = walk_expr(n1, init)
    n1 = typecheck::nod_addr(n1)
    return mkcall1(chanfn("chansend1", 2, n.chan.type()), nil, init, n.chan, n1)
}

//x:linkname walk_slice cmd/compile/internal/walk.walkSlice
// walkSlice walks an OSLICE, OSLICEARR, OSLICESTR, OSLICE3, or OSLICE3ARR node.
function walk_slice(n: &ir::SliceExpr, init: &ir::Nodes) -> ir::Node {
    n.x = walk_expr(n.x, init)
    n.low = walk_expr(n.low, init)
    if (n.low != nil) and ir::is_zero(n.low) {
        n.low = nil
    }
    n.high = walk_expr(n.high, init)
    n.max = walk_expr(n.max, init)
    if ((n.op() == ir::OSLICE) or (n.op() == ir::OSLICESTR)) and (n.low == nil) and (n.high == nil) {
        if base::debug.slice > 0 {
            base::warn("slice: omit slice operation")
        }
        return n.x
    }
    return n
}

//x:linkname walk_slice_header cmd/compile/internal/walk.walkSliceHeader
// walkSliceHeader walks an OSLICEHEADER node.
function walk_slice_header(n: &ir::SliceHeaderExpr, init: &ir::Nodes) -> ir::Node {
    n.ptr = walk_expr(n.ptr, init)
    n.len = walk_expr(n.len, init)
    n.cap = walk_expr(n.cap, init)
    return n
}

//x:linkname walk_string_header cmd/compile/internal/walk.walkStringHeader
// walkStringHeader walks an OSTRINGHEADER node.
function walk_string_header(n: &ir::StringHeaderExpr, init: &ir::Nodes) -> ir::Node {
    n.ptr = walk_expr(n.ptr, init)
    n.len = walk_expr(n.len, init)
    return n
}

// bounded reports whether integer n must be in range [0, max).
function bounded(n: ir::Node, max_inner: int64) -> boolean {
    if (n.type() == nil) or not n.type().is_integer() {
        return false
    }
    let sign = n.type().is_signed()
    let mutable bits = ((8 * n.type().size()) as int32)
    if ir::is_small_int_const(n) {
        let mutable v = ir::int64_val(n)
        return (0 <= v) and (v < max_inner)
    }
    when n.op() is {
        ir::OAND, ir::OANDNOT => {
            let n_inner = assert_as<&ir::BinaryExpr>(n)
            let mutable v_inner = ((-1) as int64)
            when {
                ir::is_small_int_const(n_inner.x) => {
                    v_inner = ir::int64_val(n_inner.x)
                }
                ir::is_small_int_const(n_inner.y) => {
                    v_inner = ir::int64_val(n_inner.y)
                    if n_inner.op() == ir::OANDNOT {
                        v_inner = ~v_inner
                        if not sign {
                            v_inner &= (1 << (bits as uint)) - 1
                        }
                    }
                }
            }
            if (0 <= v_inner) and (v_inner < max_inner) {
                return true
            }
        }
        ir::OMOD => {
            let n_inner_2 = assert_as<&ir::BinaryExpr>(n)
            if not sign and ir::is_small_int_const(n_inner_2.y) {
                let mutable v_inner_2 = ir::int64_val(n_inner_2.y)
                if (0 <= v_inner_2) and (v_inner_2 <= max_inner) {
                    return true
                }
            }
        }
        ir::ODIV => {
            let n_inner_3 = assert_as<&ir::BinaryExpr>(n)
            if not sign and ir::is_small_int_const(n_inner_3.y) {
                let mutable v_inner_3 = ir::int64_val(n_inner_3.y)
                while (bits > 0) and (v_inner_3 >= 2) {
                    bits -= 1
                    v_inner_3 >>= 1
                }
            }
        }
        ir::ORSH => {
            let n_inner_4 = assert_as<&ir::BinaryExpr>(n)
            if not sign and ir::is_small_int_const(n_inner_4.y) {
                let mutable v_inner_4 = ir::int64_val(n_inner_4.y)
                if v_inner_4 > (bits as int64) {
                    return max_inner > 0
                }
                bits -= (v_inner_4 as int32)
            }
        }
    }
    if not sign and (bits <= 62) and ((1 << (bits as uint)) <= max_inner) {
        return true
    }
    return false
}

// usemethod checks calls for uses of Method and MethodByName of reflect.Value,
// reflect.Type, reflect.(*rtype), and reflect.(*interfaceType).
function usemethod(n: &ir::CallExpr) {
    if base::ctxt.pkgpath == "reflect" {
        {
            let fn = ir::cur_func.nname.sym().name
            when {
                (fn == "(*rtype).Method"), (fn == "(*rtype).MethodByName") => {
                    return
                }
                (fn == "(*interfaceType).Method"), (fn == "(*interfaceType).MethodByName") => {
                    return
                }
                (fn == "Value.Method"), (fn == "Value.MethodByName") => {
                    return
                }
            }
        }
    }
    let (dot, ok) = try_as<&ir::SelectorExpr>(n.fun)
    if not ok {
        return
    }
    let method_name = dot.sel.name
    let t = dot.selection.type
    if (t.num_params() != 1) or ((t.num_results() != 1) and (t.num_results() != 2)) {
        return
    }
    {
        let p_kind = t.param(0).type.kind()
        when {
            ((method_name == "Method") and (p_kind == types::TINT)), ((method_name == "MethodByName") and (p_kind == types::TSTRING)) => {
            }
            _ => {
                return
            }
        }
    }
    {
        let s = t.result(0).type.sym()
        when {
            ((s != nil) and (types::reflect_sym_name(s) == "Method")), ((s != nil) and (types::reflect_sym_name(s) == "Value")) => {
            }
            _ => {
                return
            }
        }
    }
    let mutable target_name: ir::Node = nil
    when dot.op() is {
        ir::ODOTINTER => {
            if method_name == "MethodByName" {
                target_name = n.args[0]
            }
        }
        ir::OMETHEXPR => {
            if method_name == "MethodByName" {
                target_name = n.args[1]
            }
        }
        _ => {
            base::fatalf_at(dot.pos(), "usemethod: unexpected dot.Op() %s", dot.op())
        }
    }
    if ir::is_const(target_name, constant::STRING) {
        let name = constant::string_val(target_name.val())
        ir::cur_func.l_sym.add_rel(base::ctxt, obj::Reloc { type: objabi::R_USENAMEDMETHOD, sym: staticdata::string_sym_no_common(name) })
    } else {
        ir::cur_func.l_sym.set(obj::ATTR_REFLECT_METHOD, true)
    }
}

function usefield(n: &ir::SelectorExpr) {
    if not buildcfg::experiment.flags.field_track {
        return
    }
    when n.op() is {
        _ => {
            base::fatalf("usefield %v", n.op())
        }
        ir::ODOT, ir::ODOTPTR => {
            break
        }
    }
    let field = n.selection
    if field == nil {
        base::fatalf("usefield %v %v without paramfld", n.x.type(), n.sel)
    }
    if field.sym != n.sel {
        base::fatalf("field inconsistency: %v != %v", field.sym, n.sel)
    }
    if not strings::contains(field.note, "go:\"track\"") {
        return
    }
    let mutable outer = n.x.type()
    if outer.is_ptr() {
        outer = outer.elem()
    }
    if outer.sym() == nil {
        base::errorf("tracked field must be in named struct type")
    }
    let sym = reflectdata::track_sym(outer, field)
    if ir::cur_func.field_track == nil {
        ir::cur_func.field_track = ({&obj::LSym: struct {}})::new()
    }
    ir::cur_func.field_track[sym] = struct {} {}
}
