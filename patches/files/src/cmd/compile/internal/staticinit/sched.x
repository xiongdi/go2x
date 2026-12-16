// Copyright 2009 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/staticinit/sched.x
module staticinit

import fmt
import x.constant
import x.token
import os
import strings
import cmd.compile.internal.base
import cmd.compile.internal.ir
import cmd.compile.internal.reflectdata
import cmd.compile.internal.staticdata
import cmd.compile.internal.typecheck
import cmd.compile.internal.types
import cmd.internal.obj
import cmd.internal.objabi
import cmd.internal.src

export struct Entry {
    export xoffset: int64,
    export expr: ir::Node,
}

export struct Plan {
    export e: [Entry],
}

// An Schedule is used to decompose assignment statements into
// static and dynamic initialization parts. Static initializations are
// handled by populating variables' linker symbol data, while dynamic
// initializations are accumulated to be executed in order.
export struct Schedule {
    export out: [ir::Node],
    export plans: {ir::Node: &Plan},
    export temps: {ir::Node: &ir::Name},
    seen_mutation: boolean,
}

function (mutable s: &Schedule).append(n: ir::Node) {
    s.out = s.out.appending(n)
}

// Schedule.static_init adds an initialization statement n to the schedule.
export function (mutable s: &Schedule).static_init(n: ir::Node) {
    if not s.try_static_init(n) {
        if base::flag.percent != 0 {
            ir::dump("StaticInit failed", n)
        }
        s.append(n)
    }
}

// var_to_map_init holds book-keeping state for global map initialization;
// it records the init function created by the compiler to host the
// initialization code for the map in question.
let mutable var_to_map_init: {&ir::Name: &ir::Func}

// map_init_to_var is the inverse of VarToMapInit; it maintains a mapping
// from a compiler-generated init function to the map the function is
// initializing.
export let mutable map_init_to_var: {&ir::Func: &ir::Name}

// record_func_for_var establishes a mapping between global map var "v" and
// outlined init function "fn" (and vice versa); so that we can use
// the mappings later on to update relocations.
function record_func_for_var(v: &ir::Name, fn: &ir::Func) {
    if var_to_map_init == nil {
        var_to_map_init = ({&ir::Name: &ir::Func})::new()
        map_init_to_var = ({&ir::Func: &ir::Name})::new()
    }
    var_to_map_init[v] = fn
    map_init_to_var[fn] = v
}

// all_blank reports whether every node in exprs is blank.
function all_blank(exprs: [ir::Node]) -> boolean {
    for expr in exprs {
        if not ir::is_blank(expr) {
            return false
        }
    }
    return true
}

// Schedule.try_static_init attempts to statically execute an initialization
// statement and reports whether it succeeded.
function (mutable s: &Schedule).try_static_init(n: ir::Node) -> boolean {
    let mutable lhs: [ir::Node] = nil
    let mutable rhs: ir::Node = nil
    when n.op() is {
        ir::OAS => {
            let n = assert_as<&ir::AssignStmt>(n)
            (lhs, rhs) = ([n.x], n.y)
        }
        ir::OAS2 => {
            let mutable n = assert_as<&ir::AssignListStmt>(n)
            for rhs in n.rhs {
                while rhs.op() == ir::OCONVNOP or rhs.op() == ir::OCONVIFACE {
                    rhs = (assert_as<&ir::ConvExpr>(rhs)).x
                }
                {
                    let (mutable name, ok) = try_as<&ir::Name>(rhs)
                    if not ok or not name.auto_temp() {
                        base::fatalf_at(n.pos(), "unexpected rhs, not an autotmp: %+v", rhs)
                    }
                }
            }
            return false
        }
        ir::OAS2_DOTTYPE | ir::OAS2_FUNC | ir::OAS2_MAPR | ir::OAS2_RECV => {
            let mutable n = assert_as<&ir::AssignListStmt>(n)
            if n.lhs.length() < 2 or n.rhs.length() != 1 {
                base::fatalf_at(n.pos(), "unexpected shape for %v: %v", n.op(), n)
            }
            (lhs, rhs) = (n.lhs, n.rhs[0])
        }
        ir::OCALLFUNC => {
            return false
        }
        _ => {
            base::fatalf_at(n.pos(), "unexpected initialization statement: %v", n)
        }
    }
    if not s.seen_mutation {
        s.seen_mutation = may_modify_pkg_var(rhs)
    }
    if all_blank(lhs) and not any_side_effects(rhs) {
        return true
    }
    if lhs.length() > 1 {
        return false
    }
    let lno = ir::set_pos(n)
    defer function() {
        base::pos = lno
    }()
    let mutable nam = assert_as<&ir::Name>(lhs[0])
    return s.static_assign(nam, 0, rhs, nam.type())
}

// like staticassign but we are copying an already
// initialized value r.
function (mutable s: &Schedule).staticcopy(mutable l: &ir::Name, loff: int64, mutable rn: &ir::Name, mutable typ: &types::Type) -> boolean {
    if rn.class == ir::PFUNC {
        staticdata::init_addr(l, loff, staticdata::func_linksym(rn))
        return true
    }
    if rn.class != ir::PEXTERN or rn.sym().pkg != types::local_pkg {
        return false
    }
    if rn.defn == nil {
        return false
    }
    if rn.defn.op() != ir::OAS {
        return false
    }
    if rn.type().is_string() {
        return false
    }
    if rn.embed != nil {
        return false
    }
    let orig = rn
    let mutable r = (assert_as<&ir::AssignStmt>(rn.defn)).y
    if r == nil {
        base::fatalf("unexpected initializer: %v", rn.defn)
    }
    if s.seen_mutation {
        if base::debug.static_copy != 0 {
            base::warnf_at(l.pos(), "skipping static copy of %v+%v with %v", l, loff, r)
        }
        return false
    }
    while r.op() == ir::OCONVNOP and not types::identical(r.type(), typ) {
        r = (assert_as<&ir::ConvExpr>(r)).x
    }
    when r.op() is {
        ir::OMETHEXPR => {
            r = (assert_as<&ir::SelectorExpr>(r)).func_name()
            {
                let r = assert_as<&ir::Name>(r)
                if s.staticcopy(l, loff, r, typ) {
                    return true
                }
                let mutable dst = l as ir::Node
                if loff != 0 or not types::identical(typ, l.type()) {
                    dst = ir::new_name_offset_expr(base::pos, l, loff, typ)
                }
                s.append(ir::new_assign_stmt(base::pos, dst, typecheck::conv(r, typ)))
                return true
            }
        }
        ir::ONAME => {
            let r = assert_as<&ir::Name>(r)
            if s.staticcopy(l, loff, r, typ) {
                return true
            }
            let mutable dst = l as ir::Node
            if loff != 0 or not types::identical(typ, l.type()) {
                dst = ir::new_name_offset_expr(base::pos, l, loff, typ)
            }
            s.append(ir::new_assign_stmt(base::pos, dst, typecheck::conv(r, typ)))
            return true
        }
        ir::ONIL => {
            return true
        }
        ir::OLITERAL => {
            if ir::is_zero(r) {
                return true
            }
            staticdata::init_const(l, loff, r, typ.size() as integer)
            return true
        }
        ir::OADDR => {
            let r = assert_as<&ir::AddrExpr>(r)
            {
                let (mutable a, ok) = try_as<&ir::Name>(r.x)
                if ok and a.op() == ir::ONAME {
                    if a.class != ir::PEXTERN {
                        return false
                    }
                    staticdata::init_addr(l, loff, staticdata::global_linksym(a))
                    return true
                }
            }
        }
        ir::OPTRLIT => {
            let r = assert_as<&ir::AddrExpr>(r)
            when r.x.op() is {
                ir::OARRAYLIT | ir::OSLICELIT | ir::OSTRUCTLIT | ir::OMAPLIT => {
                    staticdata::init_addr(l, loff, staticdata::global_linksym(s.temps[r]))
                    return true
                }
            }
        }
        ir::OSLICELIT => {
            let r = assert_as<&ir::CompLitExpr>(r)
            staticdata::init_slice(l, loff, staticdata::global_linksym(s.temps[r]), r.len)
            return true
        }
        ir::OARRAYLIT | ir::OSTRUCTLIT => {
            let r = assert_as<&ir::CompLitExpr>(r)
            let mutable p = s.plans[r]
            for i in 0..<p.e.length() {
                let e = &p.e[i]
                let mutable typ = e.expr.type()
                if e.expr.op() == ir::OLITERAL or e.expr.op() == ir::ONIL {
                    staticdata::init_const(l, loff + e.xoffset, e.expr, typ.size() as integer)
                    continue
                }
                let mutable x = e.expr
                if x.op() == ir::OMETHEXPR {
                    x = (assert_as<&ir::SelectorExpr>(x)).func_name()
                }
                if x.op() == ir::ONAME and s.staticcopy(l, loff + e.xoffset, assert_as<&ir::Name>(x), typ) {
                    continue
                }
                let ll = ir::new_name_offset_expr(base::pos, l, loff + e.xoffset, typ)
                let rr = ir::new_name_offset_expr(base::pos, orig, e.xoffset, typ)
                ir::set_pos(rr)
                s.append(ir::new_assign_stmt(base::pos, ll, rr))
            }
            return true
        }
    }
    return false
}

export function (mutable s: &Schedule).static_assign(mutable l: &ir::Name, mutable loff: int64, mutable r: ir::Node, mutable typ: &types::Type) -> boolean {
    let disable_global_addrs = base::ctxt.is_fips()
    if r == nil {
        return true
    }
    while r.op() == ir::OCONVNOP {
        r = (assert_as<&ir::ConvExpr>(r)).x
    }
    let assign = function(pos: src::XPos, a: &ir::Name, aoff: int64, v: ir::Node) {
        if s.static_assign(a, aoff, v, v.type()) {
            return
        }
        let mutable lhs: ir::Node = nil
        if ir::is_blank(a) {
            lhs = ir::blank_node
        } else {
            lhs = ir::new_name_offset_expr(pos, a, aoff, v.type())
        }
        s.append(ir::new_assign_stmt(pos, lhs, v))
    }
    when r.op() is {
        ir::ONAME => {
            if disable_global_addrs {
                return false
            }
            let r = assert_as<&ir::Name>(r)
            return s.staticcopy(l, loff, r, typ)
        }
        ir::OMETHEXPR => {
            if disable_global_addrs {
                return false
            }
            let mutable r = assert_as<&ir::SelectorExpr>(r)
            return s.staticcopy(l, loff, r.func_name(), typ)
        }
        ir::ONIL => {
            return true
        }
        ir::OLITERAL => {
            if ir::is_zero(r) {
                return true
            }
            if disable_global_addrs and r.type().is_string() {
                return false
            }
            staticdata::init_const(l, loff, r, typ.size() as integer)
            return true
        }
        ir::OADDR => {
            if disable_global_addrs {
                return false
            }
            let r = assert_as<&ir::AddrExpr>(r)
            {
                let (mutable name, offset, ok) = static_loc(r.x)
                if ok and name.class == ir::PEXTERN {
                    staticdata::init_addr_offset(l, loff, name.linksym(), offset)
                    return true
                }
            }
            {
                if disable_global_addrs {
                    return false
                }
                when r.x.op() is {
                    ir::OARRAYLIT | ir::OSLICELIT | ir::OMAPLIT | ir::OSTRUCTLIT => {
                        let mutable a = static_name(r.x.type())
                        s.temps[r] = a
                        staticdata::init_addr(l, loff, a.linksym())
                        assign(base::pos, a, 0, r.x)
                        return true
                    }
                }
            }
        }
        ir::OPTRLIT => {
            if disable_global_addrs {
                return false
            }
            let r = assert_as<&ir::AddrExpr>(r)
            when r.x.op() is {
                ir::OARRAYLIT | ir::OSLICELIT | ir::OMAPLIT | ir::OSTRUCTLIT => {
                    let mutable a = static_name(r.x.type())
                    s.temps[r] = a
                    staticdata::init_addr(l, loff, a.linksym())
                    assign(base::pos, a, 0, r.x)
                    return true
                }
            }
        }
        ir::OSTR2_BYTES => {
            if disable_global_addrs {
                return false
            }
            let r = assert_as<&ir::ConvExpr>(r)
            if l.class == ir::PEXTERN and r.x.op() == ir::OLITERAL {
                let sval = ir::string_val(r.x)
                staticdata::init_slice_bytes(l, loff, sval)
                return true
            }
        }
        ir::OSLICELIT => {
            if disable_global_addrs {
                return false
            }
            let mutable r = assert_as<&ir::CompLitExpr>(r)
            s.initplan(r)
            let mutable ta = types::new_array(r.type().elem(), r.len)
            ta.set_noalg(true)
            let mutable a = static_name(ta)
            s.temps[r] = a
            staticdata::init_slice(l, loff, a.linksym(), r.len)
            l = a
            loff = 0
            {
                s.initplan(r)
                let mutable p = s.plans[r]
                for i in 0..<p.e.length() {
                    let e = &p.e[i]
                    if (e.expr.op() == ir::OLITERAL and not disable_global_addrs) or e.expr.op() == ir::ONIL {
                        staticdata::init_const(l, loff + e.xoffset, e.expr, e.expr.type().size() as integer)
                        continue
                    }
                    ir::set_pos(e.expr)
                    assign(base::pos, l, loff + e.xoffset, e.expr)
                }
                return true
            }
        }
        ir::OARRAYLIT | ir::OSTRUCTLIT => {
            let r = assert_as<&ir::CompLitExpr>(r)
            s.initplan(r)
            let mutable p = s.plans[r]
            for i in 0..<p.e.length() {
                let e = &p.e[i]
                if (e.expr.op() == ir::OLITERAL and not disable_global_addrs) or e.expr.op() == ir::ONIL {
                    staticdata::init_const(l, loff + e.xoffset, e.expr, e.expr.type().size() as integer)
                    continue
                }
                ir::set_pos(e.expr)
                assign(base::pos, l, loff + e.xoffset, e.expr)
            }
            return true
        }
        ir::OMAPLIT => {
            break
        }
        ir::OCLOSURE => {
            if disable_global_addrs {
                return false
            }
            let mutable r = assert_as<&ir::ClosureExpr>(r)
            if not r.func.is_closure() {
                if base::debug.closure > 0 {
                    base::warnf_at(r.pos(), "closure converted to global")
                }
                staticdata::init_addr(l, loff, staticdata::func_linksym(r.func.nname))
                return true
            }
            ir::closure_debug_runtime_check(r)
        }
        ir::OCONVIFACE => {
            if disable_global_addrs {
                return false
            }
            let r = assert_as<&ir::ConvExpr>(r)
            let mutable val = r as ir::Node
            while val.op() == ir::OCONVIFACE {
                val = (assert_as<&ir::ConvExpr>(val)).x
            }
            if val.type().is_interface() {
                return val.op() == ir::ONIL
            }
            if val.type().has_shape() {
                return false
            }
            reflectdata::mark_type_used_in_interface(val.type(), l.linksym())
            let mutable itab: &ir::AddrExpr = nil
            if typ.is_empty_interface() {
                itab = reflectdata::type_ptr_at(base::pos, val.type())
            } else {
                itab = reflectdata::i_tab_addr_at(base::pos, val.type(), typ)
            }
            staticdata::init_addr(l, loff, (assert_as<&ir::LinksymOffsetExpr>(itab.x)).linksym)
            if types::is_direct_iface(val.type()) {
                if val.op() == ir::ONIL {
                    return true
                }
                ir::set_pos(val)
                assign(base::pos, l, loff + (types::ptr_size as int64), val)
            } else {
                let mutable a = static_name(val.type())
                s.temps[val] = a
                assign(base::pos, a, 0, val)
                staticdata::init_addr(l, loff + (types::ptr_size as int64), a.linksym())
            }
            return true
        }
        ir::OINLCALL => {
            if disable_global_addrs {
                return false
            }
            let r = assert_as<&ir::InlinedCallExpr>(r)
            return s.static_assign_inlined_call(l, loff, r, typ)
        }
    }
    if base::flag.percent != 0 {
        ir::dump("not static", r)
    }
    return false
}

function (mutable s: &Schedule).initplan(n: ir::Node) {
    if s.plans[n] != nil {
        return
    }
    let p = &Plan {}
    s.plans[n] = p
    when n.op() is {
        ir::OARRAYLIT | ir::OSLICELIT => {
            let mutable n = assert_as<&ir::CompLitExpr>(n)
            let mutable k: int64 = 0
            for a in n.list {
                if a.op() == ir::OKEY {
                    let kv = assert_as<&ir::KeyExpr>(a)
                    k = typecheck::index_const(kv.key)
                    a = kv.value
                }
                s.addvalue(p, k * n.type().elem().size(), a)
                k += 1
            }
        }
        ir::OSTRUCTLIT => {
            let mutable n = assert_as<&ir::CompLitExpr>(n)
            for a in n.list {
                if a.op() != ir::OSTRUCTKEY {
                    base::fatalf("initplan structlit")
                }
                let mutable a = assert_as<&ir::StructKeyExpr>(a)
                if a.sym().is_blank() {
                    continue
                }
                s.addvalue(p, typecheck::field_offset(n.type(), a.field), a.value)
            }
        }
        ir::OMAPLIT => {
            let n = assert_as<&ir::CompLitExpr>(n)
            for a in n.list {
                if a.op() != ir::OKEY {
                    base::fatalf("initplan maplit")
                }
                let a = assert_as<&ir::KeyExpr>(a)
                s.addvalue(p, -1, a.value)
            }
        }
        _ => {
            base::fatalf("initplan")
        }
    }
}

function (mutable s: &Schedule).addvalue(mutable p: &Plan, xoffset: int64, n: ir::Node) {
    if ir::is_zero(n) {
        return
    }
    if isvaluelit(n) {
        s.initplan(n)
        let q = s.plans[n]
        for qe in q.e {
            qe.xoffset += xoffset
            p.e = p.e.appending(qe)
        }
        return
    }
    p.e = p.e.appending(Entry { xoffset: xoffset, expr: n })
}

function (mutable s: &Schedule).static_assign_inlined_call(l: &ir::Name, loff: int64, mutable call: &ir::InlinedCallExpr, typ: &types::Type) -> boolean {
    if base::debug.inl_static_init == 0 {
        return false
    }
    let init = call.init()
    if init.length() != 2 or init[0].op() != ir::OAS2 or init[1].op() != ir::OINLMARK {
        return false
    }
    let as2init = assert_as<&ir::AssignListStmt>(init[0])
    if call.body.length() != 2 or call.body[0].op() != ir::OBLOCK or call.body[1].op() != ir::OLABEL {
        return false
    }
    let label = (assert_as<&ir::LabelStmt>(call.body[1])).label
    let block = assert_as<&ir::BlockStmt>(call.body[0])
    let list = block.list
    if list.length() != 3 or list[0].op() != ir::ODCL or list[1].op() != ir::OAS2 or list[2].op() != ir::OGOTO or (assert_as<&ir::BranchStmt>(list[2])).label != label {
        return false
    }
    let dcl = assert_as<&ir::Decl>(list[0])
    let as2body = assert_as<&ir::AssignListStmt>(list[1])
    if as2body.lhs.length() != 1 or as2body.lhs[0] != dcl.x {
        return false
    }
    for v in as2init.lhs {
        if (assert_as<&ir::Name>(v)).addrtaken() {
            return false
        }
    }
    for r in as2init.rhs {
        if any_side_effects(r) {
            return false
        }
    }
    let mutable count = ({&ir::Name: integer})::new()
    for x in as2init.lhs {
        count[assert_as<&ir::Name>(x)] = 0
    }
    let mutable has_closure = false
    ir::visit(as2body.rhs[0], function(n: ir::Node) {
        {
            let (name, ok) = try_as<&ir::Name>(n)
            if ok {
                {
                    let (c, ok) = count[name]
                    if ok {
                        count[name] = c + 1
                    }
                }
            }
        }
        {
            let (mutable clo, ok) = try_as<&ir::ClosureExpr>(n)
            if ok {
                has_closure = has_closure or clo.func.is_closure()
            }
        }
    })
    if has_closure {
        return false
    }
    for (name, c) in count {
        if c > 1 {
            for (i, n) in as2init.lhs {
                if n == name and not can_repeat(as2init.rhs[i]) {
                    return false
                }
            }
        }
    }
    let mutable args = ({&ir::Name: ir::Node})::new()
    for (i, v) in as2init.lhs {
        if ir::is_blank(v) {
            continue
        }
        args[assert_as<&ir::Name>(v)] = as2init.rhs[i]
    }
    let (r, mutable ok) = subst(as2body.rhs[0], args)
    if not ok {
        return false
    }
    ok = s.static_assign(l, loff, r, typ)
    if ok and base::flag.percent != 0 {
        ir::dump("static inlined-LEFT", l)
        ir::dump("static inlined-ORIG", call)
        ir::dump("static inlined-RIGHT", r)
    }
    return ok
}

let mutable statuniqgen: integer

// static_name returns a name backed by a (writable) static data symbol.
export function static_name(mutable t: &types::Type) -> &ir::Name {
    let mutable sym = typecheck::lookup(fmt::sprintf("%s%d", obj::STATIC_NAME_PREFIX, statuniqgen))
    statuniqgen += 1
    let mutable n = ir::new_name_at(base::pos, sym, t)
    sym.def = n
    n.class = ir::PEXTERN
    typecheck::target.externs = typecheck::target.externs.appending(n)
    n.linksym().attribute.set(obj::ATTR_STATIC, true)
    n.linksym().align = t.alignment() as int16
    return n
}

// static_loc returns the static address of n, if n has one, or else nil.
export function static_loc(n: ir::Node) -> (&ir::Name, int64, boolean) {
    let mutable name: &ir::Name = nil
    let mutable offset: int64 = 0
    let mutable ok: boolean = false
    if n == nil {
        return (nil, 0, false)
    }
    when n.op() is {
        ir::ONAME => {
            let n = assert_as<&ir::Name>(n)
            return (n, 0, true)
        }
        ir::OMETHEXPR => {
            let mutable n = assert_as<&ir::SelectorExpr>(n)
            return static_loc(n.func_name())
        }
        ir::ODOT => {
            let mutable n = assert_as<&ir::SelectorExpr>(n)
            {
                (name, offset, ok) = static_loc(n.x)
                if not ok {
                    break
                }
            }
            offset += n.offset()
            return (name, offset, true)
        }
        ir::OINDEX => {
            let mutable n = assert_as<&ir::IndexExpr>(n)
            if n.x.type().is_slice() {
                break
            }
            {
                (name, offset, ok) = static_loc(n.x)
                if not ok {
                    break
                }
            }
            let l = getlit(n.index)
            if l < 0 {
                break
            }
            if n.type().size() != 0 and types::max_width / n.type().size() <= l as int64 {
                break
            }
            offset += (l as int64) * n.type().size()
            return (name, offset, true)
        }
    }
    return (nil, 0, false)
}

function is_side_effect(n: ir::Node) -> boolean {
    when n.op() is {
        ir::ONAME | ir::ONONAME | ir::OTYPE | ir::OLITERAL | ir::ONIL | ir::OADD | ir::OSUB | ir::OOR | ir::OXOR | ir::OADDSTR | ir::OADDR | ir::OANDAND | ir::OBYTES2_STR | ir::ORUNES2_STR | ir::OSTR2_BYTES | ir::OSTR2_RUNES | ir::OCAP | ir::OCOMPLIT | ir::OMAPLIT | ir::OSTRUCTLIT | ir::OARRAYLIT | ir::OSLICELIT | ir::OPTRLIT | ir::OCONV | ir::OCONVIFACE | ir::OCONVNOP | ir::ODOT | ir::OEQ | ir::ONE | ir::OLT | ir::OLE | ir::OGT | ir::OGE | ir::OKEY | ir::OSTRUCTKEY | ir::OLEN | ir::OMUL | ir::OLSH | ir::ORSH | ir::OAND | ir::OANDNOT | ir::ONEW | ir::ONOT | ir::OBITNOT | ir::OPLUS | ir::ONEG | ir::OOROR | ir::OPAREN | ir::ORUNESTR | ir::OREAL | ir::OIMAG | ir::OCOMPLEX => {
            return false
        }
        ir::ODIV | ir::OMOD => {
            let n = assert_as<&ir::BinaryExpr>(n)
            if n.y.op() != ir::OLITERAL or constant::sign(n.y.val()) == 0 {
                return true
            }
        }
        ir::OMAKECHAN | ir::OMAKEMAP => {
            let n = assert_as<&ir::MakeExpr>(n)
            if not ir::is_const(n.len, constant::INT) or constant::sign(n.len.val()) != 0 {
                return true
            }
        }
        ir::OMAKESLICE | ir::OMAKESLICECOPY => {
            return true
        }
        _ => {
            return true
        }
    }
    return false
}

// any_side_effects reports whether n contains any operations that could have observable side effects.
export function any_side_effects(n: ir::Node) -> boolean {
    return ir::any_val(n, is_side_effect)
}

// may_modify_pkg_var reports whether expression n may modify any
// package-scope variables declared within the current package.
function may_modify_pkg_var(n: ir::Node) -> boolean {
    let safe_lhs = function(lhs: ir::Node) -> boolean {
        let mutable outer = ir::outer_value(lhs)
        while outer.op() == ir::ODEREF {
            outer = (assert_as<&ir::StarExpr>(outer)).x
        }
        let (mutable v, ok) = try_as<&ir::Name>(outer)
        return ok and v.op() == ir::ONAME and not (v.class == ir::PEXTERN and v.sym().pkg == types::local_pkg)
    }
    return ir::any_val(n, function(n: ir::Node) -> boolean {
        when n.op() is {
            ir::OCALLFUNC | ir::OCALLINTER => {
                return not ir::is_func_pc_intrinsic(assert_as<&ir::CallExpr>(n))
            }
            ir::OAPPEND | ir::OCLEAR | ir::OCOPY => {
                return true
            }
            ir::OASOP => {
                let n = assert_as<&ir::AssignOpStmt>(n)
                if not safe_lhs(n.x) {
                    return true
                }
            }
            ir::OAS => {
                let n = assert_as<&ir::AssignStmt>(n)
                if not safe_lhs(n.x) {
                    return true
                }
            }
            ir::OAS2 | ir::OAS2_DOTTYPE | ir::OAS2_FUNC | ir::OAS2_MAPR | ir::OAS2_RECV => {
                let n = assert_as<&ir::AssignListStmt>(n)
                for lhs in n.lhs {
                    if not safe_lhs(lhs) {
                        return true
                    }
                }
            }
        }
        return false
    })
}

// can_repeat reports whether executing n multiple times has the same effect as
// assigning n to a single variable and using that variable multiple times.
function can_repeat(n: ir::Node) -> boolean {
    let bad = function(n: ir::Node) -> boolean {
        if is_side_effect(n) {
            return true
        }
        when n.op() is {
            ir::OMAKECHAN | ir::OMAKEMAP | ir::OMAKESLICE | ir::OMAKESLICECOPY | ir::OMAPLIT | ir::ONEW | ir::OPTRLIT | ir::OSLICELIT | ir::OSTR2_BYTES | ir::OSTR2_RUNES => {
                return true
            }
        }
        return false
    }
    return not ir::any_val(n, bad)
}

function getlit(lit: ir::Node) -> integer {
    if ir::is_small_int_const(lit) {
        return ir::int64_val(lit) as integer
    }
    return -1
}

function isvaluelit(n: ir::Node) -> boolean {
    return n.op() == ir::OARRAYLIT or n.op() == ir::OSTRUCTLIT
}

function subst(mutable n: ir::Node, m: {&ir::Name: ir::Node}) -> (ir::Node, boolean) {
    let mutable valid = true
    let mutable edit: (ir::Node) -> ir::Node = nil
    edit = function(mutable x: ir::Node) -> ir::Node {
        when x.op() is {
            ir::ONAME => {
                let x = assert_as<&ir::Name>(x)
                {
                    let (v, ok) = m[x]
                    if ok {
                        return ir::deep_copy(v.pos(), v)
                    }
                }
                return x
            }
            ir::ONONAME | ir::OLITERAL | ir::ONIL | ir::OTYPE => {
                return x
            }
        }
        x = ir::copy(x)
        ir::edit_children_with_hidden(x, edit)
        when x.op() is {
            ir::OCONV => {
                let mutable x = assert_as<&ir::ConvExpr>(x)
                if x.x.op() == ir::OLITERAL {
                    {
                        let (x, ok) = truncate(x.x, x.type())
                        if ok {
                            return x
                        }
                    }
                    valid = false
                    return x
                }
            }
            ir::OADDSTR => {
                return add_str(assert_as<&ir::AddStringExpr>(x))
            }
        }
        return x
    }
    n = edit(n)
    return (n, valid)
}

// truncate returns the result of force converting c to type t,
// truncating its value as needed, like a conversion of a variable.
// If the conversion is too difficult, truncate returns nil, false.
function truncate(mutable c: ir::Node, mutable t: &types::Type) -> (ir::Node, boolean) {
    let mutable ct = c.type()
    let mutable cv = c.val()
    if ct.kind() != t.kind() {
        when {
            ct.is_integer() and t.is_integer() => {
                let bits = t.size() * 8
                cv = constant::binary_op(cv, token::AND, constant::make_uint64((1 << bits) - 1))
                if t.is_signed() and constant::compare(cv, token::GEQ, constant::make_uint64(1 << (bits - 1))) {
                    cv = constant::binary_op(cv, token::OR, constant::make_int64(-1 << (bits - 1)))
                }
            }
            _ => {
                return (nil, false)
            }
        }
    }
    c = ir::new_const_expr(cv, c)
    c.set_type(t)
    return (c, true)
}

function add_str(n: &ir::AddStringExpr) -> ir::Node {
    let s = n.list
    let mutable need = 0
    {
        let mutable i = 0
        while i < s.length() {
            if i == 0 or not ir::is_const(s[i - 1], constant::STRING) or not ir::is_const(s[i], constant::STRING) {
                need += 1
            }
            i += 1
        }
    }
    if need == s.length() {
        return n
    }
    if need == 1 {
        let mutable strs: [string] = nil
        for c in s {
            strs = strs.appending(ir::string_val(c))
        }
        return ir::new_const_expr(constant::make_string(strings::join(strs, "")), n)
    }
    let mutable new_list = ([ir::Node])::with_capacity(need)
    {
        let mutable i = 0
        while i < s.length() {
            if ir::is_const(s[i], constant::STRING) and i + 1 < s.length() and ir::is_const(s[i + 1], constant::STRING) {
                let mutable strs: [string] = nil
                let mutable i2 = i
                while i2 < s.length() and ir::is_const(s[i2], constant::STRING) {
                    strs = strs.appending(ir::string_val(s[i2]))
                    i2 += 1
                }
                new_list = new_list.appending(ir::new_const_expr(constant::make_string(strings::join(strs, "")), s[i]))
                i = i2 - 1
            } else {
                new_list = new_list.appending(s[i])
            }
            i += 1
        }
    }
    let mutable nn = assert_as<&ir::AddStringExpr>(ir::copy(n))
    nn.list = new_list
    return nn
}

const WRAP_GLOBAL_MAP_INIT_SIZE_THRESHOLD = 20

// try_wrap_global_init returns a new outlined function to contain global
// initializer statement n, if possible and worthwhile. Otherwise, it
// returns nil.
// Currently, it outlines map assignment statements with large,
// side-effect-free RHS expressions.
function try_wrap_global_init(n: ir::Node) -> &ir::Func {
    if n.op() != ir::OAS {
        return nil
    }
    let as = assert_as<&ir::AssignStmt>(n)
    if ir::is_blank(as.x) or as.x.op() != ir::ONAME {
        return nil
    }
    let mutable nm = assert_as<&ir::Name>(as.x)
    if not nm.type().is_map() {
        return nil
    }
    let mutable rsiz = 0
    ir::any_val(as.y, function(n: ir::Node) -> boolean {
        rsiz += 1
        return false
    })
    if base::debug.wrap_global_map_dbg > 0 {
        fmt::fprintf(os::stderr, "=-= mapassign %s %v rhs size %d\n", base::ctxt.pkgpath, n, rsiz)
    }
    if rsiz < WRAP_GLOBAL_MAP_INIT_SIZE_THRESHOLD and base::debug.wrap_global_map_ctl != 2 {
        if base::debug.wrap_global_map_dbg > 1 {
            fmt::fprintf(os::stderr, "=-= skipping %v size too small at %d\n", nm, rsiz)
        }
        return nil
    }
    if any_side_effects(as.y) {
        if base::debug.wrap_global_map_dbg > 0 {
            fmt::fprintf(os::stderr, "=-= rejected %v due to side effects\n", nm)
        }
        return nil
    }
    if base::debug.wrap_global_map_dbg > 1 {
        fmt::fprintf(os::stderr, "=-= committed for: %+v\n", n)
    }
    let minitsym = typecheck::lookup_num("map.init.", mapinitgen)
    mapinitgen += 1
    let mutable fn = ir::new_func(n.pos(), n.pos(), minitsym, types::new_signature(nil, nil, nil))
    fn.set_inlinability_checked(true)
    typecheck::decl_func(fn)
    if base::debug.wrap_global_map_dbg > 0 {
        fmt::fprintf(os::stderr, "=-= generated func is %v\n", fn)
    }
    fn.body = ([ir::Node]) { as }
    typecheck::finish_func_body()
    if base::debug.wrap_global_map_dbg > 1 {
        fmt::fprintf(os::stderr, "=-= mapvar is %v\n", nm)
        fmt::fprintf(os::stderr, "=-= newfunc is %+v\n", fn)
    }
    record_func_for_var(nm, fn)
    return fn
}

// mapinitgen is a counter used to uniquify compiler-generated
// map init functions.
let mutable mapinitgen: integer

// add_keep_relocations adds a dummy "R_KEEP" relocation from each
// global map variable V to its associated outlined init function.
// These relocation ensure that if the map var itself is determined to
// be reachable at link time, we also mark the init function as
// reachable.
export function add_keep_relocations() {
    if var_to_map_init == nil {
        return
    }
    for (k, v) in var_to_map_init {
        let fs = v.linksym()
        if fs == nil {
            base::fatalf("bad: func %v has no linksym", v)
        }
        let mutable vs = k.linksym()
        if vs == nil {
            base::fatalf("bad: mapvar %v has no linksym", k)
        }
        vs.add_rel(base::ctxt, obj::Reloc { type: objabi::R_KEEP, sym: fs })
        if base::debug.wrap_global_map_dbg > 1 {
            fmt::fprintf(os::stderr, "=-= add R_KEEP relo from %s to %s\n", vs.name, fs.name)
        }
    }
    var_to_map_init = nil
}

// outline_map_inits replaces global map initializers with outlined
// calls to separate "map init" functions (where possible and
// profitable), to facilitate better dead-code elimination by the
// linker.
export function outline_map_inits(mutable fn: &ir::Func) {
    if base::debug.wrap_global_map_ctl == 1 {
        return
    }
    let mutable outlined = 0
    for (i, stmt) in fn.body {
        {
            let wrapper_fn = try_wrap_global_init(stmt)
            if wrapper_fn != nil {
                ir::with_func(fn, function() {
                    fn.body[i] = typecheck::call(stmt.pos(), wrapper_fn.nname, nil, false)
                })
                outlined += 1
            }
        }
    }
    if base::debug.wrap_global_map_dbg > 1 {
        fmt::fprintf(os::stderr, "=-= outlined %v map initializations\n", outlined)
    }
}
