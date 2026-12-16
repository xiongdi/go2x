// Copyright 2011 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
//
// The inlining facility makes 2 passes: first CanInline determines which
// functions are suitable for inlining, and for those that are it
// saves a copy of the body. Then InlineCalls walks each function body to
// expand calls to inlinable functions.
//
// The Debug.l flag controls the aggressiveness. Note that main() swaps level 0 and 1,
// making 1 the default and -l disable. Additional levels (beyond -l) may be buggy and
// are not supported.
//      0: disabled
//      1: 80-nodes leaf functions, oneliners, panic, lazy typechecking (default)
//      2: (unassigned)
//      3: (unassigned)
//      4: allow non-leaf functions
//
// At some point this may get another default and become switch-offable with -N.
//
// The -d typcheckinl flag enables early typechecking of all imported bodies,
// which is useful to flush out bugs.
//
// The Debug.m flag enables diagnostic output.  a single -m is useful for verifying
// which calls get inlined or not, more is for debugging, and may go away at any point.

// X 0.0.3 — src/cmd/compile/internal/inline/inl.x
module inline

import fmt
import x.constant
import internal.buildcfg
import strconv
import strings
import cmd.compile.internal.base
import cmd.compile.internal.inline.inlheur
import cmd.compile.internal.ir
import cmd.compile.internal.logopt
import cmd.compile.internal.pgoir
import cmd.compile.internal.typecheck
import cmd.compile.internal.types
import cmd.internal.obj
import cmd.internal.pgo
import cmd.internal.src
import unsafe as _

const INLINE_MAX_BUDGET = 80

const INLINE_EXTRA_APPEND_COST = 0

// default is to inline if there's at most one call. -l=4 overrides this by using 1 instead.
const INLINE_EXTRA_CALL_COST = 57

const INLINE_PARAM_CALL_COST = 17

const INLINE_EXTRA_PANIC_COST = 1

const INLINE_EXTRA_THROW_COST = INLINE_MAX_BUDGET

const INLINE_BIG_FUNCTION_NODES = 5000

const INLINE_BIG_FUNCTION_MAX_COST = 20

const INLINE_CLOSURE_CALLED_ONCE_COST = 10 * INLINE_MAX_BUDGET

// List of all hot callee nodes.
// TODO(prattmic): Make this non-global.
let mutable cand_hot_callee_map = ({&pgoir::IRNode: struct {}})::new()

// Set of functions that contain hot call sites.
let mutable has_hot_call = ({&ir::Func: struct {}})::new()

// List of all hot call sites. CallSiteInfo.Callee is always nil.
// TODO(prattmic): Make this non-global.
let mutable cand_hot_edge_map = ({pgoir::CallSiteInfo: struct {}})::new()

// Threshold in percentage for hot callsite inlining.
let mutable inline_hot_call_site_threshold_percent: float

// Threshold in CDF percentage for hot callsite inlining,
// that is, for a threshold of X the hottest callsites that
// make up the top X% of total edge weight will be
// considered hot for inlining candidates.
let mutable inline_cdf_hot_call_site_threshold_percent = 99 as float

// Budget increased due to hotness.
let mutable inline_hot_max_budget: int32 = 2000

export function is_pgo_hot_func(fn: &ir::Func, profile: &pgoir::Profile) -> boolean {
    if profile == nil {
        return false
    }
    {
        let (n, ok) = profile.weighted_cg.ir_nodes[ir::link_func_name(fn)]
        if ok {
            let (_, ok) = cand_hot_callee_map[n]
            return ok
        }
    }
    return false
}

export function has_pgo_hot_inline(fn: &ir::Func) -> boolean {
    let (_, has) = has_hot_call[fn]
    return has
}

// pgo_inline_prologue records the hot callsites from ir-graph.
export function pgo_inline_prologue(mutable p: &pgoir::Profile) {
    if base::debug.pgo_inline_cdf_threshold != "" {
        {
            let (s, err) = strconv::parse_float(base::debug.pgo_inline_cdf_threshold, 64)
            if err == nil and s >= 0 and s <= 100 {
                inline_cdf_hot_call_site_threshold_percent = s
            } else {
                base::fatalf("invalid PGOInlineCDFThreshold, must be between 0 and 100")
            }
        }
    }
    let mutable hot_callsites: [pgo::NamedCallEdge] = nil
    (inline_hot_call_site_threshold_percent, hot_callsites) = hot_nodes_from_cdf(p)
    if base::debug.pgo_debug > 0 {
        fmt::printf("hot-callsite-thres-from-CDF=%v\n", inline_hot_call_site_threshold_percent)
    }
    {
        let x = base::debug.pgo_inline_budget
        if x != 0 {
            inline_hot_max_budget = x as int32
        }
    }
    for n in hot_callsites {
        {
            let callee = p.weighted_cg.ir_nodes[n.callee_name]
            if callee != nil {
                cand_hot_callee_map[callee] = struct {}
            }
        }
        {
            let caller = p.weighted_cg.ir_nodes[n.caller_name]
            if caller != nil and caller.ast != nil {
                let csi = pgoir::CallSiteInfo { line_offset: n.call_site_offset, caller: caller.ast }
                cand_hot_edge_map[csi] = struct {}
            }
        }
    }
    if base::debug.pgo_debug >= 3 {
        fmt::printf("hot-cg before inline in dot format:")
        p.print_weighted_call_graph_dot(inline_hot_call_site_threshold_percent)
    }
}

// hot_nodes_from_cdf computes an edge weight threshold and the list of hot
// nodes that make up the given percentage of the CDF. The threshold, as
// a percent, is the lower bound of weight for nodes to be considered hot
// (currently only used in debug prints) (in case of equal weights,
// comparing with the threshold may not accurately reflect which nodes are
// considered hot).
function hot_nodes_from_cdf(p: &pgoir::Profile) -> (float, [pgo::NamedCallEdge]) {
    let mutable cum = 0 as int64
    for (i, n) in p.profile.named_edge_map.by_weight {
        let w = p.profile.named_edge_map.weight[n]
        cum += w
        if pgo::weight_in_percentage(cum, p.profile.total_weight) > inline_cdf_hot_call_site_threshold_percent {
            return (pgo::weight_in_percentage(w, p.profile.total_weight), p.profile.named_edge_map.by_weight[..<i + 1])
        }
    }
    return (0, p.profile.named_edge_map.by_weight)
}

// can_inline_funcs computes whether a batch of functions are inlinable.
export function can_inline_funcs(funcs: [&ir::Func], profile: &pgoir::Profile) {
    if profile != nil {
        pgo_inline_prologue(profile)
    }
    if base::flag.lower_l == 0 {
        return
    }
    ir::visit_funcs_bottom_up(funcs, function(funcs: [&ir::Func], recursive: boolean) {
        for fn in funcs {
            can_inline(fn, profile)
            if inlheur::enabled() {
                analyze_func_props(fn, profile)
            }
        }
    })
}

function simd_credit_multiplier(mutable fn: &ir::Func) -> int32 {
    for field in fn.type().recv_params_results() {
        if field.type.is_simd() {
            return 3
        }
    }
    for v in fn.closure_vars {
        if v.type().is_simd() {
            return 16
        }
    }
    return 1
}

// inline_budget determines the max budget for function 'fn' prior to
// analyzing the hairiness of the body of 'fn'. We pass in the pgo
// profile if available (which can change the budget), also a
// 'relaxed' flag, which expands the budget slightly to allow for the
// possibility that a call to the function might have its score
// adjusted downwards. If 'verbose' is set, then print a remark where
// we boost the budget due to PGO.
// Note that inlineCostOk has the final say on whether an inline will
// happen; changes here merely make inlines possible.
function inline_budget(fn: &ir::Func, profile: &pgoir::Profile, relaxed: boolean, verbose: boolean) -> int32 {
    let mutable budget = INLINE_MAX_BUDGET as int32
    budget *= simd_credit_multiplier(fn)
    if is_pgo_hot_func(fn, profile) {
        budget = inline_hot_max_budget
        if verbose {
            fmt::printf("hot-node enabled increased budget=%v for func=%v\n", budget, ir::pkg_func_name(fn))
        }
    }
    if relaxed {
        budget += inlheur::budget_expansion(INLINE_MAX_BUDGET)
    }
    if fn.closure_parent != nil {
        budget = max(budget, INLINE_CLOSURE_CALLED_ONCE_COST)
    }
    return budget
}

// can_inline determines whether fn is inlineable.
// If so, CanInline saves copies of fn.Body and fn.Dcl in fn.Inl.
// fn and fn.Body will already have been typechecked.
export function can_inline(mutable fn: &ir::Func, profile: &pgoir::Profile) {
    if fn.nname == nil {
        base::fatalf("CanInline no nname %+v", fn)
    }
    let mutable reason: string = ""
    if base::flag.lower_m > 1 or logopt::enabled() {
        defer function() {
            if reason != "" {
                if base::flag.lower_m > 1 {
                    fmt::printf("%v: cannot inline %v: %s\n", ir::line(fn), fn.nname, reason)
                }
                if logopt::enabled() {
                    logopt::log_opt(fn.pos(), "cannotInlineFunction", "inline", ir::func_name(fn), reason)
                }
            }
        }()
    }
    reason = inline_impossible(fn)
    if reason != "" {
        return
    }
    if fn.typecheck() == 0 {
        base::fatalf("CanInline on non-typechecked function %v", fn)
    }
    let mutable n = fn.nname
    if n.func.inlinability_checked() {
        return
    }
    defer n.func.set_inlinability_checked(true)
    let mutable cc = INLINE_EXTRA_CALL_COST as int32
    if base::flag.lower_l == 4 {
        cc = 1
    }
    let relaxed = inlheur::enabled()
    let budget = inline_budget(fn, profile, relaxed, base::debug.pgo_debug > 0)
    let dbg = ir::match_ast_dump(fn, "inline")
    let mutable visitor = HairyVisitor {
        cur_func: fn,
        debug: is_debug_fn(fn),
        is_big_func: is_big_func(fn),
        budget: budget,
        max_budget: budget,
        extra_call_cost: cc,
        profile: profile,
        dbg: dbg,
    }
    if visitor.too_hairy(fn) {
        reason = visitor.reason
        if dbg {
            ir::ast_dump(fn, "inline, too hairy because " + visitor.reason + ", " + ir::func_name(fn))
        }
        return
    } else if dbg {
        ir::ast_dump(fn, "inline, OK, " + ir::func_name(fn))
    }
    n.func.inl = &ir::Inline {
        cost: budget - visitor.budget,
        dcl: prune_unused_autos(n.func.dcl, &visitor),
        have_dcl: true,
        can_delay_results: can_delay_results(fn),
    }
    if base::flag.lower_m != 0 or logopt::enabled() {
        note_inlinable_func(n, fn, budget - visitor.budget)
    }
}

// note_inlinable_func issues a message to the user that the specified
// function is inlinable.
function note_inlinable_func(mutable n: &ir::Name, mutable fn: &ir::Func, cost: int32) {
    if base::flag.lower_m > 1 {
        fmt::printf("%v: can inline %v with cost %d as: %v { %v }\n", ir::line(fn), n.diag_name(), cost, fn.type(), fn.body)
    } else if base::flag.lower_m != 0 {
        fmt::printf("%v: can inline %v\n", ir::line(fn), n.diag_name())
    }
    if logopt::enabled() {
        logopt::log_opt(fn.pos(), "canInlineFunction", "inline", ir::func_name(fn), fmt::sprintf("cost: %d", cost))
    }
}

// inline_impossible returns a non-empty reason string if fn is impossible to
// inline regardless of cost or contents.
export function inline_impossible(fn: &ir::Func) -> string {
    let mutable reason: string = ""
    if fn.nname == nil {
        reason = "no name"
        return reason
    }
    if fn.pragma & ir::NOINLINE != 0 {
        reason = "marked go:noinline"
        return reason
    }
    if base::flag.race and fn.pragma & ir::NORACE != 0 {
        reason = "marked go:norace with -race compilation"
        return reason
    }
    if base::debug.checkptr != 0 and fn.pragma & ir::NO_CHECK_PTR != 0 {
        reason = "marked go:nocheckptr"
        return reason
    }
    if fn.pragma & ir::CX_UNSAFE_ARGS != 0 {
        reason = "marked go:cx_unsafe_args"
        return reason
    }
    if fn.pragma & ir::UINTPTR_KEEP_ALIVE != 0 {
        reason = "marked as having a keep-alive uintptr argument"
        return reason
    }
    if fn.pragma & ir::UINTPTR_ESCAPES != 0 {
        reason = "marked as having an escaping uintptr argument"
        return reason
    }
    if fn.pragma & ir::YESWRITEBARRIERREC != 0 {
        reason = "marked go:yeswritebarrierrec"
        return reason
    }
    if fn.body.length() == 0 and not typecheck::have_inline_body(fn) {
        reason = "no function body"
        return reason
    }
    return ""
}

// can_delay_results reports whether inlined calls to fn can delay
// declaring the result parameter until the "return" statement.
function can_delay_results(mutable fn: &ir::Func) -> boolean {
    let mutable nreturns = 0
    ir::visit_list(fn.body, function(n: ir::Node) {
        {
            let (n, ok) = try_as<&ir::ReturnStmt>(n)
            if ok {
                nreturns += 1
                if n.results.length() == 0 {
                    nreturns += 1
                }
            }
        }
    })
    if nreturns != 1 {
        return false
    }
    for param in fn.type().results() {
        {
            let mutable sym = param.sym
            if sym != nil and not sym.is_blank() {
                return false
            }
        }
    }
    return true
}

// HairyVisitor visits a function body to determine its inlining
// hairiness and whether or not it can be inlined.
struct HairyVisitor {
    cur_func: &ir::Func,
    is_big_func: boolean,
    debug: boolean,
    budget: int32,
    max_budget: int32,
    reason: string,
    extra_call_cost: int32,
    used_locals: ir::NameSet,
    do: (ir::Node) -> boolean,
    profile: &pgoir::Profile,
    dbg: boolean,
}

function is_debug_fn(fn: &ir::Func) -> boolean {
    return false
}

function (mutable v: &HairyVisitor).too_hairy(fn: &ir::Func) -> boolean {
    v.do = v.do_node
    if ir::do_children(fn, v.do) {
        return true
    }
    if v.budget < 0 {
        v.reason = fmt::sprintf("function too complex: cost %d exceeds budget %d", v.max_budget - v.budget, v.max_budget)
        return true
    }
    return false
}

// HairyVisitor.do_node visits n and its children, updates the state in v, and returns true if
// n makes the current function too hairy for inlining.
function (mutable v: &HairyVisitor).do_node(n: ir::Node) -> boolean {
    if n == nil {
        return false
    }
    if v.debug {
        fmt::printf("%v: doNode %v budget is %d\n", ir::line(n), n.op(), v.budget)
    }
    label 'op_switch:
    when n.op() is {
        ir::OCALLFUNC => {
            let n = assert_as<&ir::CallExpr>(n)
            let mutable cheap: boolean = false
            if n.fun.op() == ir::ONAME {
                let mutable name = assert_as<&ir::Name>(n.fun)
                if name.class == ir::PFUNC {
                    let s = name.sym()
                    let fn = s.name
                    when s.pkg.path is {
                        "internal/abi" => {
                            when fn is {
                                "NoEscape" => {
                                    cheap = true
                                }
                            }
                            if strings::has_prefix(fn, "EscapeNonString[") or strings::has_prefix(fn, "escape_non_string[") {
                                cheap = true
                            }
                        }
                        "internal/runtime/sys" => {
                            when fn is {
                                "GetCallerPC" | "GetCallerSP" => {
                                    v.reason = "call to " + fn
                                    return true
                                }
                            }
                        }
                        "go.runtime" => {
                            when fn is {
                                "throw" => {
                                    v.budget -= INLINE_EXTRA_THROW_COST
                                    break 'op_switch
                                }
                                "panicrangestate" => {
                                    cheap = true
                                }
                                "deferrangefunc" => {
                                    v.reason = "defer call in range func"
                                    return true
                                }
                            }
                        }
                    }
                }
                if is_atomic_coverage_counter_update(n) {
                    return false
                }
            }
            if n.fun.op() == ir::OMETHEXPR {
                {
                    let meth = ir::method_expr_name(n.fun)
                    if meth != nil {
                        {
                            let mutable fn = meth.func
                            if fn != nil {
                                let s = fn.sym()
                                if types::runtime_sym_name(s) == "heapBits.nextArena" {
                                    cheap = true
                                }
                                if base::ctxt.arch.arch.can_merge_loads and s.pkg.path == "encoding/binary" {
                                    when s.name is {
                                        "littleEndian.Uint64" | "littleEndian.Uint32" | "littleEndian.Uint16" | "bigEndian.Uint64" | "bigEndian.Uint32" | "bigEndian.Uint16" | "littleEndian.PutUint64" | "littleEndian.PutUint32" | "littleEndian.PutUint16" | "bigEndian.PutUint64" | "bigEndian.PutUint32" | "bigEndian.PutUint16" | "littleEndian.AppendUint64" | "littleEndian.AppendUint32" | "littleEndian.AppendUint16" | "bigEndian.AppendUint64" | "bigEndian.AppendUint32" | "bigEndian.AppendUint16" | "little_endian.uint64" | "little_endian.uint32" | "little_endian.uint16" | "big_endian.uint64" | "big_endian.uint32" | "big_endian.uint16" | "little_endian.put_uint64" | "little_endian.put_uint32" | "little_endian.put_uint16" | "big_endian.put_uint64" | "big_endian.put_uint32" | "big_endian.put_uint16" | "little_endian.append_uint64" | "little_endian.append_uint32" | "little_endian.append_uint16" | "big_endian.append_uint64" | "big_endian.append_uint32" | "big_endian.append_uint16" => {
                                            cheap = true
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            let mutable extra_cost = v.extra_call_cost
            if n.fun.op() == ir::ONAME {
                let mutable name = assert_as<&ir::Name>(n.fun)
                if name.class == ir::PFUNC {
                    if base::ctxt.arch.arch.can_merge_loads and name.sym().pkg.path == "internal/byteorder" {
                        when name.sym().name is {
                            "LEUint64" | "LEUint32" | "LEUint16" | "BEUint64" | "BEUint32" | "BEUint16" | "LEPutUint64" | "LEPutUint32" | "LEPutUint16" | "BEPutUint64" | "BEPutUint32" | "BEPutUint16" | "LEAppendUint64" | "LEAppendUint32" | "LEAppendUint16" | "BEAppendUint64" | "BEAppendUint32" | "BEAppendUint16" | "le_uint64" | "le_uint32" | "le_uint16" | "be_uint64" | "be_uint32" | "be_uint16" | "le_put_uint64" | "le_put_uint32" | "le_put_uint16" | "be_put_uint64" | "be_put_uint32" | "be_put_uint16" | "le_append_uint64" | "le_append_uint32" | "le_append_uint16" | "be_append_uint64" | "be_append_uint32" | "be_append_uint16" => {
                                cheap = true
                            }
                        }
                    }
                }
                if name.class == ir::PPARAM or (name.class == ir::PAUTOHEAP and name.is_closure_var()) {
                    extra_cost = min(extra_cost, INLINE_PARAM_CALL_COST)
                }
            }
            if cheap {
                if v.debug {
                    if ir::is_intrinsic_call(n) {
                        fmt::printf("%v: cheap call is also intrinsic, %v\n", ir::line(n), n)
                    }
                }
                break
            }
            if ir::is_intrinsic_call(n) {
                if v.debug {
                    fmt::printf("%v: intrinsic call, %v\n", ir::line(n), n)
                }
                break
            }
            {
                let callee = inl_callee(v.cur_func, n.fun, v.profile, false)
                if callee != nil and typecheck::have_inline_body(callee) {
                    {
                        let (ok, _, _) = can_inline_call_expr(v.cur_func, n, callee, v.is_big_func, false, false)
                        if ok {
                            v.budget -= callee.inl.cost
                            break
                        }
                    }
                }
            }
            if v.debug {
                fmt::printf("%v: costly OCALLFUNC %v\n", ir::line(n), n)
            }
            v.budget -= extra_cost
        }
        ir::OCALLMETH => {
            base::fatalf_at(n.pos(), "OCALLMETH missed by typecheck")
        }
        ir::OCALL | ir::OCALLINTER => {
            if v.debug {
                fmt::printf("%v: costly OCALL %v\n", ir::line(n), n)
            }
            v.budget -= v.extra_call_cost
        }
        ir::OPANIC => {
            let n = assert_as<&ir::UnaryExpr>(n)
            if n.x.op() == ir::OCONVIFACE and (assert_as<&ir::ConvExpr>(n.x)).implicit() {
                v.budget += 1
            }
            v.budget -= INLINE_EXTRA_PANIC_COST
        }
        ir::ORECOVER => {
            v.reason = "call to recover"
            return true
        }
        ir::OCLOSURE => {
            if base::debug.inl_funcs_with_closures == 0 {
                v.reason = "not inlining functions with closures"
                return true
            }
            v.budget -= 15
        }
        ir::OGO | ir::ODEFER | ir::OTAILCALL => {
            v.reason = "unhandled op " + n.op().string()
            return true
        }
        ir::OAPPEND => {
            v.budget -= INLINE_EXTRA_APPEND_COST
        }
        ir::OADDR => {
            let n = assert_as<&ir::AddrExpr>(n)
            {
                let (mutable dot, ok) = try_as<&ir::SelectorExpr>(n.x)
                if ok and (dot.op() == ir::ODOT or dot.op() == ir::ODOTPTR) {
                    {
                        let (_, ok) = try_as<&ir::Name>(dot.x)
                        if ok and dot.selection.offset == 0 {
                            v.budget += 2
                        }
                    }
                }
            }
        }
        ir::ODEREF => {
            let n = assert_as<&ir::StarExpr>(n)
            let mutable ptr = n.x
            while ptr.op() == ir::OCONVNOP {
                ptr = (assert_as<&ir::ConvExpr>(ptr)).x
            }
            if ptr.op() == ir::OADDR {
                v.budget += 1
            }
        }
        ir::OCONVNOP => {
            v.budget += 1
        }
        ir::OFALL | ir::OTYPE => {
            return false
        }
        ir::OIF => {
            let mutable n = assert_as<&ir::IfStmt>(n)
            if ir::is_const(n.cond, constant::BOOL) {
                if do_list(n.init(), v.do) {
                    return true
                }
                if ir::bool_val(n.cond) {
                    return do_list(n.body, v.do)
                } else {
                    return do_list(n.else, v.do)
                }
            }
        }
        ir::ONAME => {
            let n = assert_as<&ir::Name>(n)
            if n.class == ir::PAUTO {
                v.used_locals.add(n)
            }
        }
        ir::OBLOCK => {
            v.budget += 1
        }
        ir::OMETHVALUE | ir::OSLICELIT => {
            v.budget -= 1
        }
        ir::OMETHEXPR => {
            v.budget += 1
        }
        ir::OAS2 => {
            let n = assert_as<&ir::AssignListStmt>(n)
            if n.rhs.length() > 0 {
                {
                    let init = n.rhs[0].init()
                    if init.length() == 1 {
                        {
                            let (_, ok) = try_as<&ir::AssignListStmt>(init[0])
                            if ok {
                                v.budget += 4 * (n.lhs.length() as int32) + 1
                            }
                        }
                    }
                }
            }
        }
        ir::OAS => {
            let n = assert_as<&ir::AssignStmt>(n)
            if n.x.op() == ir::OINDEX and is_indexing_coverage_counter(n.x) {
                return false
            }
        }
        ir::OSLICE | ir::OSLICEARR | ir::OSLICESTR | ir::OSLICE3 | ir::OSLICE3_ARR => {
            let n = assert_as<&ir::SliceExpr>(n)
            if n.low != nil and n.low.op() == ir::OLITERAL and ir::int64_val(n.low) == 0 {
                v.budget += 1
            }
            if n.high != nil and n.high.op() == ir::OLEN and (assert_as<&ir::UnaryExpr>(n.high)).x == n.x {
                v.budget += 2
            }
        }
    }
    v.budget -= 1
    if v.budget < 0 and base::flag.lower_m < 2 and not logopt::enabled() and not v.debug {
        v.reason = "too expensive"
        return true
    }
    return ir::do_children(n, v.do)
}

// is_big_func reports whether fn is a "big" function.
// Note: The criteria for "big" is heuristic and subject to change.
export function is_big_func(fn: &ir::Func) -> boolean {
    let mutable budget = INLINE_BIG_FUNCTION_NODES
    return ir::any_val(fn, function(n: ir::Node) -> boolean {
        {
            let (mutable n, ok) = try_as<&ir::AssignListStmt>(n)
            if ok and n.op() == ir::OAS2 and n.rhs.length() > 0 {
                {
                    let init = n.rhs[0].init()
                    if init.length() == 1 {
                        {
                            let (_, ok) = try_as<&ir::AssignListStmt>(init[0])
                            if ok {
                                budget += 4 * n.lhs.length() + 1
                            }
                        }
                    }
                }
            }
        }
        budget -= 1
        return budget <= 0
    })
}

// inline_call_check returns whether a call will never be inlineable
// for basic reasons, and whether the call is an intrinisic call.
// The intrinsic result singles out intrinsic calls for debug logging.
function inline_call_check(callerfn: &ir::Func, mutable call: &ir::CallExpr) -> (boolean, boolean) {
    if base::flag.lower_l == 0 {
        return (false, false)
    }
    if call.op() != ir::OCALLFUNC {
        return (false, false)
    }
    if call.go_defer or call.no_inline {
        return (false, false)
    }
    if base::debug.checkptr != 0 and call.fun.op() == ir::OMETHEXPR {
        {
            let mutable method = ir::method_expr_name(call.fun)
            if method != nil {
                when types::reflect_sym_name(method.sym()) is {
                    "Value.UnsafeAddr" | "Value.Pointer" | "Value.unsafe_addr" | "Value.pointer" => {
                        return (false, false)
                    }
                }
            }
        }
    }
    {
        let mutable fn = ir::static_callee_name(call.fun)
        if fn != nil and fn.sym().pkg.path == "internal/abi" and (strings::has_prefix(fn.sym().name, "EscapeNonString[") or strings::has_prefix(fn.sym().name, "escape_non_string[")) {
            return (false, true)
        }
    }
    if ir::is_intrinsic_call(call) {
        return (false, true)
    }
    return (true, false)
}

// inline_call_target returns the resolved-for-inlining target of a call.
// It does not necessarily guarantee that the target can be inlined, though
// obvious exclusions are applied.
export function inline_call_target(callerfn: &ir::Func, call: &ir::CallExpr, profile: &pgoir::Profile) -> &ir::Func {
    {
        let (might_inline, _) = inline_call_check(callerfn, call)
        if not might_inline {
            return nil
        }
    }
    return inl_callee(callerfn, call.fun, profile, true)
}

// try_inline_call returns an inlined call expression for call, or nil
// if inlining is not possible.
export function try_inline_call(callerfn: &ir::Func, call: &ir::CallExpr, big_caller: boolean, profile: &pgoir::Profile, closure_called_once: boolean) -> &ir::InlinedCallExpr {
    let (might_inline, is_intrinsic) = inline_call_check(callerfn, call)
    if (might_inline or is_intrinsic) and base::flag.lower_m > 3 {
        fmt::printf("%v:call to func %+v\n", ir::line(call), call.fun)
    }
    if not might_inline {
        return nil
    }
    {
        let fn = inl_callee(callerfn, call.fun, profile, false)
        if fn != nil and typecheck::have_inline_body(fn) {
            return mkinlcall(callerfn, call, fn, big_caller, closure_called_once, profile)
        }
    }
    return nil
}

// inl_callee takes a function-typed expression and returns the underlying function ONAME
// that it refers to if statically known. Otherwise, it returns nil.
// resolveOnly skips cost-based inlineability checks for closures; the result may not actually be inlineable.
function inl_callee(caller: &ir::Func, mutable fn: ir::Node, profile: &pgoir::Profile, resolve_only: boolean) -> &ir::Func {
    fn = ir::static_value(fn)
    when fn.op() is {
        ir::OMETHEXPR => {
            let fn = assert_as<&ir::SelectorExpr>(fn)
            let mutable n = ir::method_expr_name(fn)
            if n == nil or not types::identical(n.type().recv().type, fn.x.type()) {
                return nil
            }
            return n.func
        }
        ir::ONAME => {
            let fn = assert_as<&ir::Name>(fn)
            if fn.class == ir::PFUNC {
                return fn.func
            }
        }
        ir::OCLOSURE => {
            let fn = assert_as<&ir::ClosureExpr>(fn)
            let c = fn.func
            if c.closure_vars.length() != 0 and c.closure_vars[0].outer.curfn != caller {
                return nil
            }
            if not resolve_only {
                can_inline(c, profile)
            }
            return c
        }
    }
    return nil
}

let mutable inlgen: integer

// ssa_dump_inline gives the SSA back end a chance to dump the function
// when producing output for debugging the compiler itself.
export let ssa_dump_inline = function(_: &ir::Func) {
}

// inline_call allows the inliner implementation to be overridden.
// If it returns nil, the function will not be inlined.
export let inline_call = function(callerfn: &ir::Func, call: &ir::CallExpr, fn: &ir::Func, inl_index: integer, profile: &pgoir::Profile) -> &ir::InlinedCallExpr {
    base::fatalf("inline.InlineCall not overridden")
    panic("unreachable")
}

// inline_cost_ok returns true if call n from caller to callee is cheap enough to
// inline. bigCaller indicates that caller is a big function.
// In addition to the "cost OK" boolean, it also returns
// - the "max cost" limit used to make the decision (which may differ depending on func size)
// - the score assigned to this specific callsite
// - whether the inlined function is "hot" according to PGO.
function inline_cost_ok(mutable n: &ir::CallExpr, caller: &ir::Func, callee: &ir::Func, big_caller: boolean, closure_called_once: boolean) -> (boolean, int32, int32, boolean) {
    let mutable max_cost = INLINE_MAX_BUDGET as int32
    if big_caller {
        max_cost = INLINE_BIG_FUNCTION_MAX_COST
    }
    let simd_max_cost = simd_credit_multiplier(callee) * max_cost
    if callee.closure_parent != nil {
        max_cost *= 2
        if closure_called_once {
            max_cost = max(max_cost, INLINE_CLOSURE_CALLED_ONCE_COST)
        }
    }
    max_cost = max(max_cost, simd_max_cost)
    let mutable metric = callee.inl.cost
    if inlheur::enabled() {
        let (score, ok) = inlheur::get_call_site_score(caller, n)
        if ok {
            metric = score as int32
        }
    }
    let line_offset = pgoir::node_line_offset(n, caller)
    let csi = pgoir::CallSiteInfo { line_offset: line_offset, caller: caller }
    let (_, hot) = cand_hot_edge_map[csi]
    if metric <= max_cost {
        return (true, 0, metric, hot)
    }
    if not hot {
        return (false, max_cost, metric, false)
    }
    if big_caller {
        if base::debug.pgo_debug > 0 {
            fmt::printf("hot-big check disallows inlining for call %s (cost %d) at %v in big function %s\n", ir::pkg_func_name(callee), callee.inl.cost, ir::line(n), ir::pkg_func_name(caller))
        }
        return (false, max_cost, metric, false)
    }
    if metric > inline_hot_max_budget {
        return (false, inline_hot_max_budget, metric, false)
    }
    if not base::pgo_hash.match_pos_with_info(n.pos(), "inline", nil) {
        return (false, max_cost, metric, false)
    }
    if base::debug.pgo_debug > 0 {
        fmt::printf("hot-budget check allows inlining for call %s (cost %d) at %v in function %s\n", ir::pkg_func_name(callee), callee.inl.cost, ir::line(n), ir::pkg_func_name(caller))
    }
    return (true, 0, metric, hot)
}

// parse_pos returns all the inlining positions and the innermost position.
function parse_pos(pos: src::XPos, mutable pos_tmp: [src::Pos]) -> ([src::Pos], src::Pos) {
    let mutable ctxt = base::ctxt
    ctxt.all_pos(pos, function(p: src::Pos) {
        pos_tmp = pos_tmp.appending(p)
    })
    let l = pos_tmp.length() - 1
    return (pos_tmp[..<l], pos_tmp[l])
}

// can_inline_call_expr returns true if the call n from caller to callee
// can be inlined, plus the score computed for the call expr in question,
// and whether the callee is hot according to PGO.
// bigCaller indicates that caller is a big function. log
// indicates that the 'cannot inline' reason should be logged.
// Preconditions: CanInline(callee) has already been called.
function can_inline_call_expr(callerfn: &ir::Func, mutable n: &ir::CallExpr, mutable callee: &ir::Func, big_caller: boolean, closure_called_once: boolean, log: boolean) -> (boolean, int32, boolean) {
    if callee.inl == nil {
        if log and logopt::enabled() {
            logopt::log_opt(n.pos(), "cannotInlineCall", "inline", ir::func_name(callerfn), fmt::sprintf("%s cannot be inlined", ir::pkg_func_name(callee)))
        }
        return (false, 0, false)
    }
    let (ok, max_cost, call_site_score, hot) = inline_cost_ok(n, callerfn, callee, big_caller, closure_called_once)
    if not ok {
        if log and logopt::enabled() {
            logopt::log_opt(n.pos(), "cannotInlineCall", "inline", ir::func_name(callerfn), fmt::sprintf("cost %d of %s exceeds max caller cost %d", callee.inl.cost, ir::pkg_func_name(callee), max_cost))
        }
        return (false, 0, false)
    }
    let (callees, callee_inner) = parse_pos(n.pos(), ([src::Pos])::with_capacity(10))
    for p in callees {
        if p.line() == callee_inner.line() and p.col() == callee_inner.col() and p.abs_filename() == callee_inner.abs_filename() {
            if log and logopt::enabled() {
                logopt::log_opt(n.pos(), "cannotInlineCall", "inline", fmt::sprintf("recursive call to %s", ir::func_name(callerfn)))
            }
            return (false, 0, false)
        }
    }
    if base::flag.cfg.instrumenting and types::is_no_instrument_pkg(callee.sym().pkg) {
        if log and logopt::enabled() {
            logopt::log_opt(n.pos(), "cannotInlineCall", "inline", ir::func_name(callerfn), fmt::sprintf("call to runtime function %s in instrumented build", ir::pkg_func_name(callee)))
        }
        return (false, 0, false)
    }
    if base::flag.race and types::is_no_race_pkg(callee.sym().pkg) {
        if log and logopt::enabled() {
            logopt::log_opt(n.pos(), "cannotInlineCall", "inline", ir::func_name(callerfn), fmt::sprintf("call to into \"no-race\" package function %s in race build", ir::pkg_func_name(callee)))
        }
        return (false, 0, false)
    }
    if base::debug.checkptr != 0 and types::is_runtime_pkg(callee.sym().pkg) {
        if log and logopt::enabled() {
            logopt::log_opt(n.pos(), "cannotInlineCall", "inline", ir::func_name(callerfn), fmt::sprintf("call to into runtime package function %s in -d=checkptr build", ir::pkg_func_name(callee)))
        }
        return (false, 0, false)
    }
    let parent = base::ctxt.pos_table.pos(n.pos()).base().inlining_index()
    let sym = callee.linksym()
    {
        let mutable inl_index = parent
        while inl_index >= 0 {
            if base::ctxt.inl_tree.inlined_function(inl_index) == sym {
                if log {
                    if base::flag.lower_m > 1 {
                        fmt::printf("%v: cannot inline %v into %v: repeated recursive cycle\n", ir::line(n), callee, ir::func_name(callerfn))
                    }
                    if logopt::enabled() {
                        logopt::log_opt(n.pos(), "cannotInlineCall", "inline", ir::func_name(callerfn), fmt::sprintf("repeated recursive cycle to %s", ir::pkg_func_name(callee)))
                    }
                }
                return (false, 0, false)
            }
            inl_index = base::ctxt.inl_tree.parent(inl_index)
        }
    }
    return (true, call_site_score, hot)
}

// mkinlcall returns an OINLCALL node that can replace OCALLFUNC n, or
// nil if it cannot be inlined. callerfn is the function that contains
// n, and fn is the function being called.
// The result of mkinlcall MUST be assigned back to n, e.g.
// n.Left = mkinlcall(n.Left, fn, isddd)
function mkinlcall(callerfn: &ir::Func, mutable n: &ir::CallExpr, mutable fn: &ir::Func, big_caller: boolean, closure_called_once: boolean, profile: &pgoir::Profile) -> &ir::InlinedCallExpr {
    let (ok, score, hot) = can_inline_call_expr(callerfn, n, fn, big_caller, closure_called_once, true)
    if not ok {
        return nil
    }
    if hot {
        has_hot_call[callerfn] = struct {}
    }
    typecheck::assert_fixed_call(n)
    let parent = base::ctxt.pos_table.pos(n.pos()).base().inlining_index()
    let mutable sym = fn.linksym()
    let inl_index = base::ctxt.inl_tree.add(parent, n.pos(), sym, ir::func_name(fn))
    let closure_init_l_sym = function(mutable n: &ir::CallExpr, fn: &ir::Func) {
        if n.op() != ir::OCALLFUNC {
            return
        }
        let mutable nf = n.fun
        while nf.op() == ir::OCONVNOP {
            nf = (assert_as<&ir::ConvExpr>(nf)).x
        }
        if nf.op() != ir::OCLOSURE {
            return
        }
        let mutable clo = assert_as<&ir::ClosureExpr>(nf)
        if not clo.func.is_closure() {
            return
        }
        ir::init_l_sym(fn, true)
    }
    closure_init_l_sym(n, fn)
    if base::flag.gen_dwarf_inl > 0 {
        if not sym.attribute.was_inlined() {
            base::ctxt.dw_fixups.set_precursor_func(sym, fn)
            sym.attribute.set(obj::ATTR_WAS_INLINED, true)
        }
    }
    if base::flag.lower_m != 0 {
        if buildcfg::experiment.flags.new_inliner {
            fmt::printf("%v: inlining call to %v with score %d\n", ir::line(n), fn.nname.diag_name(), score)
        } else {
            fmt::printf("%v: inlining call to %v\n", ir::line(n), fn.nname.diag_name())
        }
    }
    if base::flag.lower_m > 2 {
        fmt::printf("%v: Before inlining: %+v\n", ir::line(n), n)
    }
    let res = inline_call(callerfn, n, fn, inl_index, profile)
    if res == nil {
        base::fatalf_at(n.pos(), "inlining call to %v failed", fn.nname.diag_name())
    }
    if base::flag.lower_m > 2 {
        fmt::printf("%v: After inlining %+v\n\n", ir::line(res), res)
    }
    if inlheur::enabled() {
        inlheur::update_callsite_table(callerfn, n, res)
    }
    return res
}

// callee_effects appends any side effects from evaluating callee to init.
export function callee_effects(mutable init: &ir::Nodes, mutable callee: ir::Node) {
    loop {
        init.append(ir::take_init(callee)...)
        when callee.op() is {
            ir::ONAME | ir::OCLOSURE | ir::OMETHEXPR => {
                return
            }
            ir::OCONVNOP => {
                let conv = assert_as<&ir::ConvExpr>(callee)
                callee = conv.x
            }
            ir::OINLCALL => {
                let mutable ic = assert_as<&ir::InlinedCallExpr>(callee)
                init.append(ic.body.take()...)
                callee = ic.single_result()
            }
            _ => {
                base::fatalf_at(callee.pos(), "unexpected callee expression: %v", callee)
            }
        }
    }
}

function prune_unused_autos(ll: [&ir::Name], vis: &HairyVisitor) -> [&ir::Name] {
    let mutable s = ([&ir::Name])::with_capacity(ll.length())
    for n in ll {
        if n.class == ir::PAUTO {
            if not vis.used_locals.has(n) {
                base::fatalf_at(n.pos(), "unused auto: %v", n)
                continue
            }
        }
        s = s.appending(n)
    }
    return s
}

function do_list(list: [ir::Node], do: (ir::Node) -> boolean) -> boolean {
    for x in list {
        if x != nil {
            if do(x) {
                return true
            }
        }
    }
    return false
}

// is_indexing_coverage_counter returns true if the specified node 'n' is indexing
// into a coverage counter array.
function is_indexing_coverage_counter(n: ir::Node) -> boolean {
    if n.op() != ir::OINDEX {
        return false
    }
    let ixn = assert_as<&ir::IndexExpr>(n)
    if ixn.x.op() != ir::ONAME or not ixn.x.type().is_array() {
        return false
    }
    let mutable nn = assert_as<&ir::Name>(ixn.x)
    return nn.coverage_aux_var()
}

// is_atomic_coverage_counter_update examines the specified node to
// determine whether it represents a call to sync/atomic.AddUint32 to
// increment a coverage counter.
function is_atomic_coverage_counter_update(cn: &ir::CallExpr) -> boolean {
    if cn.fun.op() != ir::ONAME {
        return false
    }
    let mutable name = assert_as<&ir::Name>(cn.fun)
    if name.class != ir::PFUNC {
        return false
    }
    let fn = name.sym().name
    if name.sym().pkg.path != "sync/atomic" or (fn != "AddUint32" and fn != "StoreUint32") {
        return false
    }
    if cn.args.length() != 2 or cn.args[0].op() != ir::OADDR {
        return false
    }
    let adn = assert_as<&ir::AddrExpr>(cn.args[0])
    let v = is_indexing_coverage_counter(adn.x)
    return v
}

export function post_process_call_sites(profile: &pgoir::Profile) {
    if base::debug.dump_inl_call_site_scores != 0 {
        let budget_callback = function(fn: &ir::Func, prof: &pgoir::Profile) -> (int32, boolean) {
            let v = inline_budget(fn, prof, false, false)
            return (v, v == inline_hot_max_budget)
        }
        inlheur::dump_inl_call_site_scores(profile, budget_callback)
    }
}

function analyze_func_props(fn: &ir::Func, p: &pgoir::Profile) {
    let can_inline_1 = function(fn: &ir::Func) {
        can_inline(fn, p)
    }
    let budget_for_func = function(fn: &ir::Func) -> int32 {
        return inline_budget(fn, p, true, false)
    }
    inlheur::analyze_func(fn, can_inline_1, budget_for_func, INLINE_MAX_BUDGET)
}
