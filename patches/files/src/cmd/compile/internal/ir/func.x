// Copyright 2020 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module ir

import cmd.compile.internal.base
import cmd.compile.internal.types
import cmd.internal.hash
import cmd.internal.obj
import cmd.internal.objabi
import cmd.internal.src
import encoding.base64
import fmt
import unicode.utf8
import unsafe as _
import x.constant as constant

// A Func corresponds to a single function in a Go program
// (and vice versa: each function is denoted by exactly one *Func).
//
// There are multiple nodes that represent a Func in the IR.
//
// The ONAME node (Func.Nname) is used for plain references to it.
// The ODCLFUNC node (the Func itself) is used for its declaration code.
// The OCLOSURE node (Func.OClosure) is used for a reference to a
// function literal.
//
// An imported function will have an ONAME node which points to a Func
// with an empty body.
// A declared function or method has an ODCLFUNC (the Func itself) and an ONAME.
// A function literal is represented directly by an OCLOSURE, but it also
// has an ODCLFUNC (and a matching ONAME) representing the compiled
// underlying form of the closure, which accesses the captured variables
// using a special data structure passed in a register.
//
// A method declaration is represented like functions, except f.Sym
// will be the qualified method name (e.g., "T.m").
//
// A method expression (T.M) is represented as an OMETHEXPR node,
// in which n.Left and n.Right point to the type and method, respectively.
// Each distinct mention of a method expression in the source code
// constructs a fresh node.
//
// A method value (t.M) is represented by ODOTMETH/ODOTINTER
// when it is called directly and by OMETHVALUE otherwise.
// These are like method expressions, except that for ODOTMETH/ODOTINTER,
// the method name is stored in Sym instead of Right.
// Each OMETHVALUE ends up being implemented as a new
// function, a bit like a closure, with its own ODCLFUNC.
// The OMETHVALUE uses n.Func to record the linkage to
// the generated ODCLFUNC, but there is no
// pointer from the Func back to the OMETHVALUE.
export struct Func {
    export mini_node: MiniNode,
    export body: Nodes,
    export nname: &Name,
    export o_closure: &ClosureExpr,
    export dcl: [&Name],
    export closure_vars: [&Name],
    export closures: [&Func],
    export closure_parent: &Func,
    export parents: [ScopeID],
    export marks: [Mark],
    export field_track: {&obj::LSym: struct {}},
    export debug_info: any,
    export l_sym: &obj::LSym,
    export inl: &Inline,
    export range_parent: &Func,
    func_lit_gen: int32,
    range_lit_gen: int32,
    go_defer_gen: int32,
    export label: int32,
    export endlineno: src::XPos,
    export wb_pos: src::XPos,
    export pragma: PragmaFlag,
    flags: Bitset16,
    export abi: obj::ABI,
    export abi_refs: obj::ABISet,
    export num_defers: int32,
    export num_returns: int32,
    export nwbr_calls: &[SymAndPos],
    export wrapped_func: &Func,
    export wasm_import: &WasmImport,
    export wasm_export: &WasmExport,
}
export function (self_recv_1: &Func).esc() -> uint16 {
    return self_recv_1.mini_node.esc()
}


export function (self_recv_1: &Func).init() -> Nodes {
    return self_recv_1.mini_node.init()
}

export function (self_recv_1: &Func).mark_non_nil() {
    self_recv_1.mini_node.mark_non_nil()
}

export function (self_recv_1: &Func).name() -> &Name {
    return self_recv_1.mini_node.name()
}

function (self_recv_1: &Func).no(name: string) -> string {
    return self_recv_1.mini_node.no(name)
}

export function (self_recv_1: &Func).non_nil() -> boolean {
    return self_recv_1.mini_node.non_nil()
}

export function (self_recv_1: &Func).op() -> Op {
    return self_recv_1.mini_node.op()
}

export function (self_recv_1: &Func).pos() -> src::XPos {
    return self_recv_1.mini_node.pos()
}

export function (self_recv_1: &Func).set_esc(x: uint16) {
    self_recv_1.mini_node.set_esc(x)
}

export function (self_recv_1: &Func).set_pos(x: src::XPos) {
    self_recv_1.mini_node.set_pos(x)
}

export function (self_recv_1: &Func).set_type(arg_0: &types::Type) {
    self_recv_1.mini_node.set_type(arg_0)
}

export function (self_recv_1: &Func).set_typecheck(x: uint8) {
    self_recv_1.mini_node.set_typecheck(x)
}

export function (self_recv_1: &Func).set_val(v: constant::Value) {
    self_recv_1.mini_node.set_val(v)
}

export function (self_recv_1: &Func).set_walked(x: boolean) {
    self_recv_1.mini_node.set_walked(x)
}

export function (self_recv_1: &Func).typecheck() -> uint8 {
    return self_recv_1.mini_node.typecheck()
}

export function (self_recv_1: &Func).val() -> constant::Value {
    return self_recv_1.mini_node.val()
}

export function (self_recv_1: &Func).walked() -> boolean {
    return self_recv_1.mini_node.walked()
}


// WasmImport stores metadata associated with the //go:wasmimport pragma.
export struct WasmImport {
    export module: string,
    export name: string,
}

// WasmExport stores metadata associated with the //go:wasmexport pragma.
export struct WasmExport {
    export name: string,
}

//x:linkname new_func cmd/compile/internal/ir.NewFunc
// NewFunc returns a new Func with the given name and type.
//
// fpos is the position of the "func" token, and npos is the position
// of the name identifier.
//
// TODO(mdempsky): I suspect there's no need for separate fpos and
// npos.
export function new_func(fpos: src::XPos, npos: src::XPos, sym: &types::Sym, typ: &types::Type) -> &Func {
    let name = new_name_at(npos, sym, typ)
    name.class = PFUNC
    sym.set_func(true)
    let fn = &Func { nname: name }
    fn.mini_node.pos_field = fpos
    fn.mini_node.op_field = ODCLFUNC
    fn.abi = obj::ABI_INTERNAL
    fn.set_typecheck(1)
    name.func = fn
    return fn
}

function (f: &Func).is_stmt() {
}

function (n: &Func).copy() -> Node {
    panic(n.no("copy"))
}

function (n: &Func).do_children(do: (Node) -> boolean) -> boolean {
    return do_nodes(n.body, do)
}

function (n: &Func).do_children_with_hidden(do: (Node) -> boolean) -> boolean {
    return do_nodes(n.body, do)
}

function (n: &Func).edit_children(edit: (Node) -> Node) {
    edit_nodes(n.body, edit)
}

function (n: &Func).edit_children_with_hidden(edit: (Node) -> Node) {
    edit_nodes(n.body, edit)
}

export function (f: &Func).type() -> &types::Type {
    return f.nname.type()
}

export function (f: &Func).sym() -> &types::Sym {
    return f.nname.sym()
}

export function (f: &Func).linksym() -> &obj::LSym {
    return f.nname.linksym()
}

export function (f: &Func).linksym_abi(abi: obj::ABI) -> &obj::LSym {
    return f.nname.linksym_abi(abi)
}

// An Inline holds fields used for function bodies that can be inlined.
export struct Inline {
    export cost: int32,
    export dcl: [&Name],
    export have_dcl: boolean,
    export properties: string,
    export can_delay_results: boolean,
}

// A Mark represents a scope boundary.
export struct Mark {
    export pos: src::XPos,
    export scope: ScopeID,
}

// A ScopeID represents a lexical scope within a function.
export newtype ScopeID = int32

const FUNC_DUPOK = 1 << 0
const FUNC_WRAPPER = 1 << 1
const FUNC_ABI_WRAPPER = 1 << 2
const FUNC_NEEDCTXT = 1 << 3
const FUNC_HAS_DEFER = 1 << 4
const FUNC_NIL_CHECK_DISABLED = 1 << 5
const FUNC_INLINABILITY_CHECKED = 1 << 6
const FUNC_NEVER_RETURNS = 1 << 7
const FUNC_OPEN_CODED_DEFER_DISALLOWED = 1 << 8
const FUNC_CLOSURE_RESULTS_LOST = 1 << 9
const FUNC_PACKAGE_INIT = 1 << 10

export struct SymAndPos {
    export sym: &obj::LSym,
    export pos: src::XPos,
}

export function (f: &Func).dupok() -> boolean {
    return (f.flags & FUNC_DUPOK) != 0
}

export function (f: &Func).wrapper() -> boolean {
    return (f.flags & FUNC_WRAPPER) != 0
}

export function (f: &Func).abi_wrapper() -> boolean {
    return (f.flags & FUNC_ABI_WRAPPER) != 0
}

export function (f: &Func).needctxt() -> boolean {
    return (f.flags & FUNC_NEEDCTXT) != 0
}

export function (f: &Func).has_defer() -> boolean {
    return (f.flags & FUNC_HAS_DEFER) != 0
}

export function (f: &Func).nil_check_disabled() -> boolean {
    return (f.flags & FUNC_NIL_CHECK_DISABLED) != 0
}

export function (f: &Func).inlinability_checked() -> boolean {
    return (f.flags & FUNC_INLINABILITY_CHECKED) != 0
}

export function (f: &Func).never_returns() -> boolean {
    return (f.flags & FUNC_NEVER_RETURNS) != 0
}

export function (f: &Func).open_coded_defer_disallowed() -> boolean {
    return (f.flags & FUNC_OPEN_CODED_DEFER_DISALLOWED) != 0
}

export function (f: &Func).closure_results_lost() -> boolean {
    return (f.flags & FUNC_CLOSURE_RESULTS_LOST) != 0
}

export function (f: &Func).is_package_init() -> boolean {
    return (f.flags & FUNC_PACKAGE_INIT) != 0
}

export function (f: &Func).set_dupok(b: boolean) {
    f.flags.set(FUNC_DUPOK, b)
}

export function (f: &Func).set_wrapper(b: boolean) {
    f.flags.set(FUNC_WRAPPER, b)
}

export function (f: &Func).set_abi_wrapper(b: boolean) {
    f.flags.set(FUNC_ABI_WRAPPER, b)
}

export function (f: &Func).set_needctxt(b: boolean) {
    f.flags.set(FUNC_NEEDCTXT, b)
}

export function (f: &Func).set_has_defer(b: boolean) {
    f.flags.set(FUNC_HAS_DEFER, b)
}

export function (f: &Func).set_nil_check_disabled(b: boolean) {
    f.flags.set(FUNC_NIL_CHECK_DISABLED, b)
}

export function (f: &Func).set_inlinability_checked(b: boolean) {
    f.flags.set(FUNC_INLINABILITY_CHECKED, b)
}

export function (f: &Func).set_never_returns(b: boolean) {
    f.flags.set(FUNC_NEVER_RETURNS, b)
}

export function (f: &Func).set_open_coded_defer_disallowed(b: boolean) {
    f.flags.set(FUNC_OPEN_CODED_DEFER_DISALLOWED, b)
}

export function (f: &Func).set_closure_results_lost(b: boolean) {
    f.flags.set(FUNC_CLOSURE_RESULTS_LOST, b)
}

export function (f: &Func).set_is_package_init(b: boolean) {
    f.flags.set(FUNC_PACKAGE_INIT, b)
}

export function (f: &Func).set_wb_pos(pos: src::XPos) {
    if base::debug.wb != 0 {
        base::warnf_at(pos, "write barrier")
    }
    if not f.wb_pos.is_known() {
        f.wb_pos = pos
    }
}

// IsClosure reports whether f is a function literal that captures at least one value.
export function (f: &Func).is_closure() -> boolean {
    if f.o_closure == nil {
        return false
    }
    return f.closure_vars.length() > 0
}

//x:linkname func_name cmd/compile/internal/ir.FuncName
// FuncName returns the name (without the package) of the function f.
export function func_name(f: &Func) -> string {
    if (f == nil) or (f.nname == nil) {
        return "<nil>"
    }
    return f.sym().name
}

//x:linkname pkg_func_name cmd/compile/internal/ir.PkgFuncName
// PkgFuncName returns the name of the function referenced by f, with package
// prepended.
//
// This differs from the compiler's internal convention where local functions
// lack a package. This is primarily useful when the ultimate consumer of this
// is a human looking at message.
export function pkg_func_name(f: &Func) -> string {
    if (f == nil) or (f.nname == nil) {
        return "<nil>"
    }
    let s = f.sym()
    let pkg = s.pkg
    if pkg == nil {
        return "<nil>." + s.name
    }
    return pkg.path + "." + s.name
}

//x:linkname link_func_name cmd/compile/internal/ir.LinkFuncName
// LinkFuncName returns the name of the function f, as it will appear in the
// symbol table of the final linked binary.
export function link_func_name(f: &Func) -> string {
    if (f == nil) or (f.nname == nil) {
        return "<nil>"
    }
    let s = f.sym()
    let pkg = s.pkg
    return objabi::path_to_prefix(pkg.path) + "." + s.name
}

//x:linkname parse_link_func_name cmd/compile/internal/ir.ParseLinkFuncName
// ParseLinkFuncName parsers a symbol name (as returned from LinkFuncName) back
// to the package path and local symbol name.
export function parse_link_func_name(name: string) -> (string, string, Error) {
    let mutable pkg: string = ""
    let mutable sym: string = ""
    let mutable err: Error = nil
    (pkg, sym) = split_pkg(name)
    if pkg == "" {
        return ("", "", fmt::errorf("no package path in name"))
    }
    (pkg, err) = objabi::prefix_to_path(pkg)
    if err != nil {
        return ("", "", fmt::errorf("malformed package path: %v", err))
    }
    return (pkg, sym, nil)
}

//x:linkname mod_path_ok cmd/compile/internal/ir.modPathOK
// Borrowed from x/mod.
function mod_path_ok(r: character) -> boolean {
    if r < utf8::RUNE_SELF {
        return (r == '-') or (r == '.') or (r == '_') or (r == '~') or (('0' <= r) and (r <= '9')) or (('A' <= r) and (r <= 'Z')) or (('a' <= r) and (r <= 'z'))
    }
    return false
}

//x:linkname escaped_import_path_ok cmd/compile/internal/ir.escapedImportPathOK
function escaped_import_path_ok(r: character) -> boolean {
    return mod_path_ok(r) or (r == '+') or (r == '/') or (r == '%')
}

//x:linkname split_pkg cmd/compile/internal/ir.splitPkg
// splitPkg splits the full linker symbol name into package and local symbol
// name.
function split_pkg(name: string) -> (string, string) {
    let mutable last_slash_idx = 0
    for (i, r) in name {
        if not escaped_import_path_ok(r) {
            break
        }
        if r == '/' {
            last_slash_idx = i
        }
    }
    {
        let mutable i_inner = last_slash_idx
        while i_inner < name.length() {
            let r_inner = name[i_inner]
            if r_inner == '.' {
                return (name[..<i_inner], name[i_inner + 1..])
            }
            i_inner += 1
        }
    }
    return ("", name)
}

//x:linkname cur_func cmd/compile/internal/ir.CurFunc
export let mutable cur_func: &Func

//x:linkname with_func cmd/compile/internal/ir.WithFunc
// WithFunc invokes do with CurFunc and base.Pos set to curfn and
// curfn.Pos(), respectively, and then restores their previous values
// before returning.
export function with_func(curfn: &Func, do: () -> unit) {
    let (oldfn, oldpos) = (cur_func, base::pos)
    defer function() {
        (cur_func, base::pos) = (oldfn, oldpos)
    }()
    (cur_func, base::pos) = (curfn, curfn.pos())
    do()
}

//x:linkname func_sym_name cmd/compile/internal/ir.FuncSymName
export function func_sym_name(s: &types::Sym) -> string {
    return s.name + "·f"
}

//x:linkname closure_debug_runtime_check cmd/compile/internal/ir.ClosureDebugRuntimeCheck
// ClosureDebugRuntimeCheck applies boilerplate checks for debug flags
// and compiling runtime.
export function closure_debug_runtime_check(clo: &ClosureExpr) {
    if base::debug.closure > 0 {
        if clo.esc() == ESC_HEAP {
            base::warnf_at(clo.pos(), "heap closure, captured vars = %v", clo.func.closure_vars)
        } else {
            base::warnf_at(clo.pos(), "stack closure, captured vars = %v", clo.func.closure_vars)
        }
    }
    if base::flag.compiling_runtime and (clo.esc() == ESC_HEAP) and not clo.is_go_wrap {
        base::errorf_at(clo.pos(), 0, "heap-allocated closure %s, not allowed in runtime", func_name(clo.func))
    }
}

//x:linkname glob_closgen cmd/compile/internal/ir.globClosgen
// globClosgen is like Func.Closgen, but for the global scope.
let mutable glob_closgen: int32

//x:linkname closure_name cmd/compile/internal/ir.closureName
// closureName generates a new unique name for a closure within outerfn at pos.
// gen is an optional counter for the closure name. If it is 0, the counter
// will be computed based on outerfn.
function closure_name(outerfn: &Func, pos: src::XPos, why: Op, mutable gen: integer) -> &types::Sym {
    let mutable pkg = types::local_pkg
    let mutable outer = "glob."
    let mutable suffix: string = "."
    when why is {
        _ => {
            base::fatalf_at(pos, "closureName: bad Op: %v", why)
        }
        OCLOSURE => {
            if outerfn.o_closure == nil {
                suffix = ".func"
            }
        }
        ORANGE => {
            suffix = "-range"
        }
        OGO => {
            suffix = ".gowrap"
        }
        ODEFER => {
            suffix = ".deferwrap"
        }
    }
    if not is_blank(outerfn.nname) {
        pkg = outerfn.sym().pkg
        outer = func_name(outerfn)
    }
    let mutable inl_hash: string = ""
    {
        let inl_index = base::ctxt.innermost_pos(pos).base().inlining_index()
        if inl_index >= 0 {
            let h = hash::new32()
            fmt::fprint(h, inl_index)
            base::ctxt.inl_tree.all_parents(inl_index, function(call: obj::InlinedCall) {
                if call.parent >= 0 {
                    fmt::fprint(h, " ", call.parent)
                }
            })
            inl_hash = base64::std_encoding.encode_to_string(h.sum(nil)[..<8])
            outer = base::ctxt.inl_tree.inlined_func_name(inl_index)
            {
                let pkg_path = base::ctxt.inl_tree.inlined_func_pkg(inl_index)
                if pkg_path != "" {
                    pkg = types::new_pkg(pkg_path, "")
                }
            }
        }
    }
    if gen == 0 {
        let mutable p = &glob_closgen
        if not is_blank(outerfn.nname) {
            when why is {
                OCLOSURE => {
                    p = &outerfn.func_lit_gen
                }
                ORANGE => {
                    p = &outerfn.range_lit_gen
                }
                _ => {
                    p = &outerfn.go_defer_gen
                }
            }
        }
        *p += 1
        gen = ((*p) as integer)
    }
    let mutable name = fmt::sprintf("%s%s%d", outer, suffix, gen)
    if inl_hash != "" {
        name = obj::trim_inline_hash(name) + "#" + inl_hash + "#"
    }
    return pkg.lookup(name)
}

//x:linkname new_closure_func cmd/compile/internal/ir.NewClosureFunc
// NewClosureFunc creates a new Func to represent a function literal
// with the given type.
//
// fpos the position used for the underlying ODCLFUNC and ONAME,
// whereas cpos is the position used for the OCLOSURE. They're
// separate because in the presence of inlining, the OCLOSURE node
// should have an inline-adjusted position, whereas the ODCLFUNC and
// ONAME must not.
//
// outerfn is the enclosing function. The returned function is
// appending to pkg.Funcs.
//
// why is the reason we're generating this Func. It can be OCLOSURE
// (for a normal function literal) or OGO or ODEFER (for wrapping a
// call expression that has parameters or results).
//
// gen is an optional counter for the closure name. If it is 0,
// the counter will be computed based on outerfn.
export function new_closure_func(fpos: src::XPos, cpos: src::XPos, why: Op, typ: &types::Type, outerfn: &Func, pkg: &Package, gen: integer) -> &Func {
    if outerfn == nil {
        base::fatalf_at(fpos, "outerfn is nil")
    }
    let fn = new_func(fpos, fpos, closure_name(outerfn, cpos, why, gen), typ)
    fn.set_dupok(outerfn.dupok())
    fn.linksym().set(obj::ATTR_CONTENT_ADDRESSABLE, true)
    let clo = &ClosureExpr { func: fn }
    clo.mini_expr.mini_node.op_field = OCLOSURE
    clo.mini_expr.mini_node.pos_field = cpos
    clo.set_type(typ)
    clo.set_typecheck(1)
    if why == ORANGE {
        clo.func.range_parent = outerfn
        if (outerfn.o_closure != nil) and (outerfn.o_closure.func.range_parent != nil) {
            clo.func.range_parent = outerfn.o_closure.func.range_parent
        }
    }
    fn.o_closure = clo
    fn.nname.defn = fn
    pkg.funcs = pkg.funcs.appending(fn)
    fn.closure_parent = outerfn
    return fn
}

//x:linkname is_func_pc_intrinsic cmd/compile/internal/ir.IsFuncPCIntrinsic
// IsFuncPCIntrinsic returns whether n is a direct call of internal/abi.FuncPCABIxxx functions.
export function is_func_pc_intrinsic(n: &CallExpr) -> boolean {
    if (n.op() != OCALLFUNC) or (n.fun.op() != ONAME) {
        return false
    }
    let fn = assert_as<&Name>(n.fun).sym()
    return ((fn.name == "FuncPCABI0") or (fn.name == "func_pcabi0") or (fn.name == "FuncPCABIInternal") or (fn.name == "func_pcabi_internal")) and (fn.pkg.path == "internal/abi")
}

//x:linkname is_iface_of_func cmd/compile/internal/ir.IsIfaceOfFunc
// IsIfaceOfFunc inspects whether n is an interface conversion from a direct
// reference of a func. If so, it returns referenced Func; otherwise nil.
//
// This is only usable before walk.walkConvertInterface, which converts to an
// OMAKEFACE.
export function is_iface_of_func(n: Node) -> &Func {
    {
        let (n_inner, ok) = try_as<&ConvExpr>(n)
        if ok and (n_inner.op() == OCONVIFACE) {
            {
                let (name, ok_inner) = try_as<&Name>(n_inner.x)
                if ok_inner and (name.op() == ONAME) and (name.class == PFUNC) {
                    return name.func
                }
            }
        }
    }
    return nil
}

//x:linkname func_pc cmd/compile/internal/ir.FuncPC
// FuncPC returns a uintptr-typed expression that evaluates to the PC of a
// function as uintptr, as returned by internal/abi.FuncPC{ABI0,ABIInternal}.
//
// n should be a Node of an interface type, as is passed to
// internal/abi.FuncPC{ABI0,ABIInternal}.
//
// TODO(prattmic): Since n is simply an interface{} there is no assertion that
// it is actually a function at all. Perhaps we should emit a runtime type
// assertion?
export function func_pc(pos: src::XPos, n: Node, want_abi: obj::ABI) -> Node {
    if not n.type().is_interface() {
        base::errorf_at(pos, 0, "internal/abi.FuncPC%s expects an interface value, got %v", want_abi, n.type())
    }
    {
        let fn = is_iface_of_func(n)
        if fn != nil {
            let name = fn.nname
            let abi = fn.abi
            if abi != want_abi {
                base::errorf_at(pos, 0, "internal/abi.FuncPC%s expects an %v function, %s is defined as %v", want_abi, want_abi, name.sym().name, abi)
            }
            let mutable e: Node = new_linksym_expr(pos, name.linksym_abi(abi), types::types[types::TUINTPTR])
            e = new_addr_expr(pos, e)
            e.set_type(types::types[types::TUINTPTR].ptr_to())
            e = new_conv_expr(pos, OCONVNOP, types::types[types::TUINTPTR], e)
            e.set_typecheck(1)
            return e
        }
    }
    if want_abi != obj::ABI_INTERNAL {
        base::errorf_at(pos, 0, "internal/abi.FuncPC%s does not accept func expression, which is ABIInternal", want_abi)
    }
    let mutable e_inner: Node = new_unary_expr(pos, OIDATA, n)
    e_inner.set_type(types::types[types::TUINTPTR].ptr_to())
    e_inner.set_typecheck(1)
    e_inner = new_star_expr(pos, e_inner)
    e_inner.set_type(types::types[types::TUINTPTR])
    e_inner.set_typecheck(1)
    return e_inner
}

// DeclareParams creates Names for all of the parameters in fn's
// signature and adds them to fn.Dcl.
//
// If setNname is true, then it also sets types.Field.Nname for each
// parameter.
export function (fn: &Func).declare_params(set_nname: boolean) {
    if fn.dcl != nil {
        base::fatalf_at(fn.pos(), "%v already has Dcl", fn)
    }
    let declare_params = function(params: [&types::Field], ctxt: Class, prefix: string, offset: integer) {
        for (i, param) in params {
            let mutable sym = param.sym
            if (sym == nil) or sym.is_blank() {
                sym = fn.sym().pkg.lookup_num(prefix, i)
            }
            let name = new_name_at(param.pos, sym, param.type)
            name.class = ctxt
            name.curfn = fn
            fn.dcl[offset + i] = name
            if set_nname {
                param.nname = name
            }
        }
    }
    let sig = fn.type()
    let params_inner = sig.recv_params()
    let results = sig.results()
    fn.dcl = ([&Name])::with_length(params_inner.length() + results.length())
    declare_params(params_inner, PPARAM, "~p", 0)
    declare_params(results, PPARAMOUT, "~r", params_inner.length())
}

//x:linkname contains_closure cmd/compile/internal/ir.ContainsClosure
// ContainsClosure reports whether c is a closure contained within f.
export function contains_closure(f: &Func, c: &Func) -> boolean {
    if (f == c) or (c.o_closure == nil) {
        return false
    }
    {
        let mutable p = c.closure_parent
        while p != nil {
            if p == f {
                return true
            }
            p = p.closure_parent
        }
    }
    return false
}
