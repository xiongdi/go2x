// Copyright 2009 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/walk/stmt.x
module walk

import cmd.compile.internal.base
import cmd.compile.internal.ir
import cmd.compile.internal.reflectdata

// The result of walkStmt MUST be assigned back to n, e.g.
// n.Left = walkStmt(n.Left)
function walk_stmt(mutable n: ir::Node) -> ir::Node {
    if n == nil {
        return n
    }
    ir::set_pos(n)
    walk_stmt_list(n.init())
    when n.op() is {
        ir::OAS | ir::OASOP | ir::OAS2 | ir::OAS2_DOTTYPE | ir::OAS2_RECV | ir::OAS2_FUNC | ir::OAS2_MAPR | ir::OCLEAR | ir::OCLOSE | ir::OCOPY | ir::OCALLINTER | ir::OCALL | ir::OCALLFUNC | ir::ODELETE | ir::OSEND | ir::OPRINT | ir::OPRINTLN | ir::OPANIC | ir::ORECOVER | ir::OGETG => {
            if n.typecheck() == 0 {
                base::fatalf("missing typecheck: %+v", n)
            }
            let mutable init = ir::take_init(n)
            n = walk_expr(n, &init)
            if n.op() == ir::ONAME {
                n = ir::new_block_stmt(n.pos(), init)
                init = nil
            }
            if init.length() > 0 {
                when n.op() is {
                    ir::OAS | ir::OAS2 | ir::OBLOCK => {
                        (assert_as<ir::InitNode>(n)).ptr_init().prepend(init...)
                    }
                    _ => {
                        init.append(n)
                        n = ir::new_block_stmt(n.pos(), init)
                    }
                }
            }
            return n
        }
        ir::ORECV => {
            let n = assert_as<&ir::UnaryExpr>(n)
            return walk_recv(n)
        }
        ir::OBREAK | ir::OCONTINUE | ir::OFALL | ir::OGOTO | ir::OLABEL | ir::OJUMPTABLE | ir::OINTERFACESWITCH | ir::ODCL | ir::OCHECKNIL => {
            return n
        }
        ir::OBLOCK => {
            let n = assert_as<&ir::BlockStmt>(n)
            walk_stmt_list(n.list)
            return n
        }
        ir::OCASE => {
            base::errorf("case statement out of place")
            panic("unreachable")
        }
        ir::ODEFER => {
            let mutable n = assert_as<&ir::GoDeferStmt>(n)
            ir::cur_func.set_has_defer(true)
            ir::cur_func.num_defers += 1
            if ir::cur_func.num_defers > MAX_OPEN_DEFERS or n.defer_at != nil {
                ir::cur_func.set_open_coded_defer_disallowed(true)
            }
            if n.esc() != ir::ESC_NEVER {
                ir::cur_func.set_open_coded_defer_disallowed(true)
            }
            {
                return walk_go_defer(n)
            }
        }
        ir::OGO => {
            let n = assert_as<&ir::GoDeferStmt>(n)
            return walk_go_defer(n)
        }
        ir::OFOR => {
            let n = assert_as<&ir::ForStmt>(n)
            return walk_for(n)
        }
        ir::OIF => {
            let n = assert_as<&ir::IfStmt>(n)
            return walk_if(n)
        }
        ir::ORETURN => {
            let n = assert_as<&ir::ReturnStmt>(n)
            return walk_return(n)
        }
        ir::OTAILCALL => {
            let mutable n = assert_as<&ir::TailCallStmt>(n)
            if n.call.op() == ir::OCALLINTER {
                usemethod(n.call)
                reflectdata::mark_used_iface_method(n.call)
            }
            let mutable init: ir::Nodes = nil
            n.call.fun = walk_expr(n.call.fun, &init)
            if init.length() > 0 {
                init.append(n)
                return ir::new_block_stmt(n.pos(), init)
            }
            return n
        }
        ir::OINLMARK => {
            let n = assert_as<&ir::InlineMarkStmt>(n)
            return n
        }
        ir::OSELECT => {
            let n = assert_as<&ir::SelectStmt>(n)
            walk_select(n)
            return n
        }
        ir::OSWITCH => {
            let n = assert_as<&ir::SwitchStmt>(n)
            walk_switch(n)
            return n
        }
        ir::ORANGE => {
            let n = assert_as<&ir::RangeStmt>(n)
            return walk_range(n)
        }
        _ => {
            if n.op() == ir::ONAME {
                let mutable n = assert_as<&ir::Name>(n)
                base::errorf("%v is not a top level statement", n.sym())
            } else {
                base::errorf("%v is not a top level statement", n.op())
            }
            ir::dump("nottop", n)
            return n
        }
    }
}

function walk_stmt_list(mutable s: [ir::Node]) {
    for i in 0..<s.length() {
        s[i] = walk_stmt(s[i])
    }
}

// walk_for walks an OFOR node.
function walk_for(mutable n: &ir::ForStmt) -> ir::Node {
    if n.cond != nil {
        let mutable init = ir::take_init(n.cond)
        walk_stmt_list(init)
        n.cond = walk_expr(n.cond, &init)
        n.cond = ir::init_expr(init, n.cond)
    }
    n.post = walk_stmt(n.post)
    walk_stmt_list(n.body)
    return n
}

// valid_go_defer_call reports whether call is a valid call to appear in
// a go or defer statement; that is, whether it's a regular function
// call without arguments or results.
function valid_go_defer_call(call: ir::Node) -> boolean {
    {
        let (mutable call, ok) = try_as<&ir::CallExpr>(call)
        if ok and call.op() == ir::OCALLFUNC and call.keep_alive.length() == 0 {
            let mutable sig = call.fun.type()
            return sig.num_params() + sig.num_results() == 0
        }
    }
    return false
}

// walk_go_defer walks an OGO or ODEFER node.
function walk_go_defer(mutable n: &ir::GoDeferStmt) -> ir::Node {
    if not valid_go_defer_call(n.call) {
        base::fatalf_at(n.pos(), "invalid %v call: %v", n.op(), n.call)
    }
    let mutable init: ir::Nodes = nil
    let mutable call = assert_as<&ir::CallExpr>(n.call)
    call.fun = walk_expr(call.fun, &init)
    if init.length() > 0 {
        init.append(n)
        return ir::new_block_stmt(n.pos(), init)
    }
    return n
}

// walk_if walks an OIF node.
function walk_if(mutable n: &ir::IfStmt) -> ir::Node {
    n.cond = walk_expr(n.cond, n.ptr_init())
    walk_stmt_list(n.body)
    walk_stmt_list(n.else)
    return n
}
