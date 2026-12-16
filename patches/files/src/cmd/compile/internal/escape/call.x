// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/escape/call.x
module escape

import cmd.compile.internal.base
import cmd.compile.internal.ir
import cmd.compile.internal.typecheck
import cmd.compile.internal.types
import cmd.internal.src
import strings

// Escape.call evaluates a call expressions, including builtin calls. ks
// should contain the holes representing where the function callee's
// results flows.
function (mutable e: &Escape).call(ks: [Hole], call: ir::Node) {
    let argument = function(k: Hole, arg: ir::Node) {
        e.expr(k.note(call, "call parameter"), arg)
    }
    when call.op() is {
        ir::OCALLFUNC | ir::OCALLINTER => {
            let mutable call = assert_as<&ir::CallExpr>(call)
            typecheck::assert_fixed_call(call)
            let mutable fns: [&ir::Name] = nil
            when call.op() is {
                ir::OCALLFUNC => {
                    let mutable ro = e.batch.reassign_oracle(e.curfn)
                    let v = ro.static_value(call.fun)
                    {
                        let fn = ir::static_callee_name(v)
                        if fn != nil {
                            fns = [fn]
                        } else {
                            {
                                let (mutable name, ok) = try_as<&ir::Name>(v)
                                if ok {
                                    fns = resolve_assigned_callees(ro.func_assignments(name.canonical()))
                                }
                            }
                        }
                    }
                }
            }
            let mutable fntype = call.fun.type()
            if fns.length() == 1 {
                fntype = fns[0].type()
            }
            if ks != nil {
                for f in fns {
                    if e.batch.in_mutual_batch(f) {
                        for (i, result) in f.type().results() {
                            e.expr(ks[i], assert_as<&ir::Name>(result.nname))
                        }
                    }
                }
            }
            let mutable recv_arg: ir::Node = nil
            if call.op() == ir::OCALLFUNC {
                let mutable callee_k = e.batch.discard_hole()
                if fns.length() == 0 {
                    for k in ks {
                        if k.dst != &e.batch.blank_loc {
                            callee_k = e.batch.callee_hole().note(call, "callee operand")
                            break
                        }
                    }
                }
                e.expr(callee_k, call.fun)
            } else {
                recv_arg = (assert_as<&ir::SelectorExpr>(call.fun)).x
            }
            let mutable args = call.args
            if fntype.recv() != nil {
                if recv_arg == nil {
                    (recv_arg, args) = (args[0], args[1..])
                }
            }
            if call.is_compiler_var_live {
                if recv_arg != nil {
                    argument(e.batch.discard_hole(), recv_arg)
                }
                for arg in args {
                    argument(e.batch.discard_hole(), arg)
                }
            } else if is_escape_non_string(fns, fntype) {
                let mutable k = e.batch.heap_hole()
                if not has_non_string_pointers(fntype.params()[1].type) {
                    k = e.batch.discard_hole()
                }
                for arg in args {
                    argument(k, arg)
                }
            } else {
                if recv_arg != nil {
                    e.rewrite_argument(recv_arg, call, fns)
                    argument(e.merged_tag_hole(ks, fns, -1, fntype.params().length()), recv_arg)
                }
                for i in 0..<fntype.params().length() {
                    e.rewrite_argument(args[i], call, fns)
                    argument(e.merged_tag_hole(ks, fns, i, fntype.params().length()), args[i])
                }
            }
        }
        ir::OINLCALL => {
            let call = assert_as<&ir::InlinedCallExpr>(call)
            e.stmts(call.body)
            for (i, result) in call.return_vars {
                let mutable k = e.batch.discard_hole()
                if ks != nil {
                    k = ks[i]
                }
                e.expr(k, result)
            }
        }
        ir::OAPPEND => {
            let call = assert_as<&ir::CallExpr>(call)
            let args = call.args
            let mutable appendee_k = e.tee_hole(ks[0], e.batch.mutator_hole())
            if args[0].type().elem().has_pointers() {
                appendee_k = e.tee_hole(appendee_k, e.batch.heap_hole().deref(call, "appendee slice"))
            }
            argument(appendee_k, args[0])
            if call.is_ddd {
                let mutable appended_k = e.batch.discard_hole()
                if args[1].type().is_slice() and args[1].type().elem().has_pointers() {
                    appended_k = e.batch.heap_hole().deref(call, "appended slice...")
                }
                argument(appended_k, args[1])
            } else {
                {
                    let mutable i = 1
                    while i < args.length() {
                        argument(e.batch.heap_hole(), args[i])
                        i += 1
                    }
                }
            }
            e.discard(call.r_type)
            let mutable backing_store = e.spill(ks[0], call)
            backing_store.dst.loop_depth = 0
        }
        ir::OCOPY => {
            let call = assert_as<&ir::BinaryExpr>(call)
            argument(e.batch.mutator_hole(), call.x)
            let mutable copied_k = e.batch.discard_hole()
            if call.y.type().is_slice() and call.y.type().elem().has_pointers() {
                copied_k = e.batch.heap_hole().deref(call, "copied slice")
            }
            argument(copied_k, call.y)
            e.discard(call.r_type)
        }
        ir::OPANIC => {
            let call = assert_as<&ir::UnaryExpr>(call)
            argument(e.batch.heap_hole(), call.x)
        }
        ir::OCOMPLEX => {
            let call = assert_as<&ir::BinaryExpr>(call)
            e.discard(call.x)
            e.discard(call.y)
        }
        ir::ODELETE | ir::OPRINT | ir::OPRINTLN | ir::ORECOVER => {
            let call = assert_as<&ir::CallExpr>(call)
            for arg in call.args {
                e.discard(arg)
            }
            e.discard(call.r_type)
        }
        ir::OMIN | ir::OMAX => {
            let call = assert_as<&ir::CallExpr>(call)
            for arg in call.args {
                argument(ks[0], arg)
            }
            e.discard(call.r_type)
        }
        ir::OLEN | ir::OCAP | ir::OREAL | ir::OIMAG | ir::OCLOSE => {
            let call = assert_as<&ir::UnaryExpr>(call)
            e.discard(call.x)
        }
        ir::OCLEAR => {
            let call = assert_as<&ir::UnaryExpr>(call)
            argument(e.batch.mutator_hole(), call.x)
        }
        ir::OUNSAFESTRINGDATA | ir::OUNSAFESLICEDATA => {
            let call = assert_as<&ir::UnaryExpr>(call)
            argument(ks[0], call.x)
        }
        ir::OUNSAFEADD | ir::OUNSAFESLICE | ir::OUNSAFESTRING => {
            let call = assert_as<&ir::BinaryExpr>(call)
            argument(ks[0], call.x)
            e.discard(call.y)
            e.discard(call.r_type)
        }
        _ => {
            ir::dump("esc", call)
            base::fatalf("unexpected call op: %v", call.op())
        }
    }
}

// Escape.go_defer_stmt analyzes a "go" or "defer" statement.
function (mutable e: &Escape).go_defer_stmt(mutable n: &ir::GoDeferStmt) {
    let mutable k = e.batch.heap_hole()
    if n.op() == ir::ODEFER and e.loop_depth == 1 and n.defer_at == nil {
        k = e.later(e.batch.discard_hole())
        n.set_esc(ir::ESC_NEVER)
    }
    let (mutable call, ok) = try_as<&ir::CallExpr>(n.call)
    if not ok or call.op() != ir::OCALLFUNC {
        base::fatalf_at(n.pos(), "expected function call: %v", n.call)
    }
    {
        let mutable sig = call.fun.type()
        if sig.num_params() + sig.num_results() != 0 {
            base::fatalf_at(n.pos(), "expected signature without parameters or results: %v", sig)
        }
    }
    {
        let (mutable clo, ok) = try_as<&ir::ClosureExpr>(call.fun)
        if ok and n.op() == ir::OGO {
            clo.is_go_wrap = true
        }
    }
    e.expr(k, call.fun)
}

// Escape.rewrite_argument rewrites the argument arg of the given call expression.
// fns is the list of statically known callees, if any.
function (mutable e: &Escape).rewrite_argument(arg: ir::Node, mutable call: &ir::CallExpr, fns: [&ir::Name]) {
    let mutable pragma: ir::PragmaFlag = 0
    for fn in fns {
        if fn.func != nil {
            pragma |= fn.func.pragma
        }
    }
    if pragma & (ir::UINTPTR_KEEP_ALIVE | ir::UINTPTR_ESCAPES) == 0 {
        return
    }
    let unsafe_uintptr = function(arg: ir::Node) {
        let (mutable conv, ok) = try_as<&ir::ConvExpr>(arg)
        if not ok or conv.op() != ir::OCONVNOP {
            return
        }
        if not conv.x.type().is_unsafe_ptr() or not conv.type().is_uintptr() {
            return
        }
        let mutable tmp = e.copy_expr(conv.pos(), conv.x, call.ptr_init())
        conv.x = tmp
        let mutable k = e.batch.mutator_hole()
        if pragma & ir::UINTPTR_ESCAPES != 0 {
            k = e.batch.heap_hole().note(conv, "//go:uintptrescapes")
        }
        e.batch.flow(k, e.batch.old_loc(tmp))
        if pragma & ir::UINTPTR_KEEP_ALIVE != 0 {
            tmp.set_addrtaken(true)
            call.keep_alive = call.keep_alive.appending(tmp)
        }
    }
    if arg.op() == ir::OSLICELIT {
        let list = (assert_as<&ir::CompLitExpr>(arg)).list
        for el in list {
            if el.op() == ir::OKEY {
                el = (assert_as<&ir::KeyExpr>(el)).value
            }
            unsafe_uintptr(el)
        }
    } else {
        unsafe_uintptr(arg)
    }
}

// Escape.copy_expr creates and returns a new temporary variable within fn;
// appends statements to init to declare and initialize it to expr;
// and escape analyzes the data flow.
function (mutable e: &Escape).copy_expr(mutable pos: src::XPos, expr: ir::Node, mutable init: &ir::Nodes) -> &ir::Name {
    if ir::has_unique_pos(expr) {
        pos = expr.pos()
    }
    let tmp = typecheck::temp_at(pos, e.curfn, expr.type())
    let stmts: [ir::Node] = [ir::new_decl(pos, ir::ODCL, tmp), ir::new_assign_stmt(pos, tmp, expr)]
    typecheck::stmts(stmts)
    init.append(stmts...)
    e.new_loc(tmp, true)
    e.stmts(stmts)
    return tmp
}

function (mutable e: &Escape).merged_tag_hole(ks: [Hole], fns: [&ir::Name], param_idx: integer, n_params: integer) -> Hole {
    if fns.length() == 0 {
        return e.batch.heap_hole()
    }
    let mutable holes = ([Hole])::with_capacity(fns.length())
    for f in fns {
        let offset = n_params - f.type().params().length()
        let j = param_idx - offset
        let mutable p: &types::Field = nil
        if j >= 0 {
            p = f.type().params()[j]
        } else {
            p = f.type().recv()
        }
        holes = holes.appending(e.tag_hole(ks, f, p))
    }
    return e.tee_hole(holes...)
}

// Escape.tag_hole returns a hole for evaluating an argument passed to param.
// ks should contain the holes representing where the function
// callee's results flows. fn is the statically-known callee function,
// if any.
function (mutable e: &Escape).tag_hole(ks: [Hole], fn: &ir::Name, param: &types::Field) -> Hole {
    if fn == nil {
        return e.batch.heap_hole()
    }
    if e.batch.in_mutual_batch(fn) {
        if param.nname == nil {
            return e.batch.discard_hole()
        }
        return e.addr(assert_as<&ir::Name>(param.nname))
    }
    let mutable tag_ks: [Hole] = nil
    let esc = parse_leaks_inner(param.note)
    {
        let x = esc.heap()
        if x >= 0 {
            tag_ks = tag_ks.appending(e.batch.heap_hole().shift(x))
        }
    }
    {
        let x = esc.mutator()
        if x >= 0 {
            tag_ks = tag_ks.appending(e.batch.mutator_hole().shift(x))
        }
    }
    {
        let x = esc.callee()
        if x >= 0 {
            tag_ks = tag_ks.appending(e.batch.callee_hole().shift(x))
        }
    }
    if ks != nil {
        {
            let mutable i = 0
            while i < NUM_ESC_RESULTS {
                {
                    let x = esc.result(i)
                    if x >= 0 {
                        tag_ks = tag_ks.appending(ks[i].shift(x))
                    }
                }
                i += 1
            }
        }
    }
    return e.tee_hole(tag_ks...)
}

// resolve_assigned_callees resolves all assignment RHS values to static
// callee names, skipping zero-value assignments since nil panics on
// call and can't cause escape.
function resolve_assigned_callees(assigns: [&ir::AssignStmt]) -> [&ir::Name] {
    let mutable fns = ([&ir::Name])::with_capacity(assigns.length())
    for as in assigns {
        if ir::is_zero(as.y) {
            continue
        }
        let callee = ir::static_callee_name(as.y)
        if callee == nil {
            return nil
        }
        if callee.func != nil and callee.func.pragma & (ir::UINTPTR_KEEP_ALIVE | ir::UINTPTR_ESCAPES) != 0 {
            return nil
        }
        fns = fns.appending(callee)
    }
    return fns
}

function is_escape_non_string(mutable fns: [&ir::Name], mutable fntype: &types::Type) -> boolean {
    return fns.length() == 1 and fns[0].sym().pkg.path == "internal/abi" and (strings::has_prefix(fns[0].sym().name, "EscapeNonString[") or strings::has_prefix(fns[0].sym().name, "escape_non_string[")) and fntype.params().length() == 2 and fntype.params()[1].type.is_shape()
}

function has_non_string_pointers(mutable t: &types::Type) -> boolean {
    if not t.has_pointers() {
        return false
    }
    when t.kind() is {
        types::TSTRING => {
            return false
        }
        types::TSTRUCT => {
            for f in t.fields() {
                if has_non_string_pointers(f.type) {
                    return true
                }
            }
            return false
        }
        types::TARRAY => {
            return has_non_string_pointers(t.elem())
        }
    }
    return true
}
