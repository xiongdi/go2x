// Copyright 2020 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module ir

import bytes
import cmd.compile.internal.base
import cmd.compile.internal.types
import cmd.internal.obj
import cmd.internal.src
import fmt
import x.constant
import x.token
import unsafe as _

// An Expr is a Node that can appear as an expression.
export interface Expr extends Node {
    private function is_expr()
}

// A miniExpr is a miniNode with extra fields common to expressions.
// TODO(rsc): Once we are sure about the contents, compact the bools
// into a bit field and leave extra bits available for implementations
// embedding miniExpr. Right now there are ~24 unused bits sitting here.
struct MiniExpr {
    export mini_node: MiniNode,
    flags: Bitset8,
    typ: &types::Type,
    init_field: Nodes,
}
export function (self_recv_1: &MiniExpr).esc() -> uint16 {
    return self_recv_1.mini_node.esc()
}


export function (self_recv_1: &MiniExpr).name() -> &Name {
    return self_recv_1.mini_node.name()
}

function (self_recv_1: &MiniExpr).no(name: string) -> string {
    return self_recv_1.mini_node.no(name)
}

export function (self_recv_1: &MiniExpr).op() -> Op {
    return self_recv_1.mini_node.op()
}

export function (self_recv_1: &MiniExpr).pos() -> src::XPos {
    return self_recv_1.mini_node.pos()
}

export function (self_recv_1: &MiniExpr).set_esc(x: uint16) {
    self_recv_1.mini_node.set_esc(x)
}

export function (self_recv_1: &MiniExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_node.set_pos(x)
}

export function (self_recv_1: &MiniExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_node.set_typecheck(x)
}

export function (self_recv_1: &MiniExpr).set_val(v: constant::Value) {
    self_recv_1.mini_node.set_val(v)
}

export function (self_recv_1: &MiniExpr).set_walked(x: boolean) {
    self_recv_1.mini_node.set_walked(x)
}

export function (self_recv_1: &MiniExpr).sym() -> &types::Sym {
    return self_recv_1.mini_node.sym()
}

export function (self_recv_1: &MiniExpr).typecheck() -> uint8 {
    return self_recv_1.mini_node.typecheck()
}

export function (self_recv_1: &MiniExpr).val() -> constant::Value {
    return self_recv_1.mini_node.val()
}

export function (self_recv_1: &MiniExpr).walked() -> boolean {
    return self_recv_1.mini_node.walked()
}


const MINI_EXPR_NON_NIL = 1 << 0
const MINI_EXPR_TRANSIENT = 1 << 1
const MINI_EXPR_BOUNDED = 1 << 2
const MINI_EXPR_IMPLICIT = 1 << 3
const MINI_EXPR_CHECK_PTR = 1 << 4

function (self_recv: &MiniExpr).is_expr() {
}

export function (n: &MiniExpr).type() -> &types::Type {
    return n.typ
}

export function (n: &MiniExpr).set_type(x: &types::Type) {
    n.typ = x
}

export function (n: &MiniExpr).non_nil() -> boolean {
    return (n.flags & MINI_EXPR_NON_NIL) != 0
}

export function (n: &MiniExpr).mark_non_nil() {
    n.flags |= MINI_EXPR_NON_NIL
}

export function (n: &MiniExpr).transient() -> boolean {
    return (n.flags & MINI_EXPR_TRANSIENT) != 0
}

export function (n: &MiniExpr).set_transient(b: boolean) {
    n.flags.set(MINI_EXPR_TRANSIENT, b)
}

export function (n: &MiniExpr).bounded() -> boolean {
    return (n.flags & MINI_EXPR_BOUNDED) != 0
}

export function (n: &MiniExpr).set_bounded(b: boolean) {
    n.flags.set(MINI_EXPR_BOUNDED, b)
}

export function (n: &MiniExpr).init() -> Nodes {
    return n.init_field
}

export function (n: &MiniExpr).ptr_init() -> &Nodes {
    return &n.init_field
}

export function (n: &MiniExpr).set_init(x: Nodes) {
    n.init_field = x
}

// An AddStringExpr is a string concatenation List[0] + List[1] + ... + List[len(List)-1].
export struct AddStringExpr {
    export mini_expr: MiniExpr,
    export list: Nodes `json:"List"`,
    export prealloc: &Name `json:"Prealloc"`,
}
export function (self_recv_1: &AddStringExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &AddStringExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &AddStringExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &AddStringExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &AddStringExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &AddStringExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &AddStringExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &AddStringExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &AddStringExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &AddStringExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &AddStringExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &AddStringExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &AddStringExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &AddStringExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &AddStringExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &AddStringExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &AddStringExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &AddStringExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &AddStringExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &AddStringExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &AddStringExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &AddStringExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &AddStringExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &AddStringExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &AddStringExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &AddStringExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_add_string_expr cmd/compile/internal/ir.NewAddStringExpr
export function new_add_string_expr(pos: src::XPos, list: [Node]) -> &AddStringExpr {
    let n = &AddStringExpr {}
    n.mini_expr.mini_node.pos_field = pos
    n.mini_expr.mini_node.op_field = OADDSTR
    n.list = list
    return n
}

// An AddrExpr is an address-of expression &X.
// It may end up being a normal address-of or an allocation of a composite literal.
export struct AddrExpr {
    export mini_expr: MiniExpr,
    export x: Node `json:"X"`,
    export prealloc: &Name `json:"Prealloc"`,
}
export function (self_recv_1: &AddrExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &AddrExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &AddrExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &AddrExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &AddrExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &AddrExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &AddrExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &AddrExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &AddrExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &AddrExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &AddrExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &AddrExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &AddrExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &AddrExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &AddrExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &AddrExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &AddrExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &AddrExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &AddrExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &AddrExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &AddrExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &AddrExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &AddrExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &AddrExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &AddrExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &AddrExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_addr_expr cmd/compile/internal/ir.NewAddrExpr
export function new_addr_expr(pos: src::XPos, x: Node) -> &AddrExpr {
    if (x == nil) or (x.typecheck() != 1) {
        base::fatalf_at(pos, "missed typecheck: %L", x)
    }
    let n = &AddrExpr { x: x }
    n.mini_expr.mini_node.pos_field = pos
    when x.op() is {
        OARRAYLIT, OMAPLIT, OSLICELIT, OSTRUCTLIT => {
            n.mini_expr.mini_node.op_field = OPTRLIT
        }
        _ => {
            n.mini_expr.mini_node.op_field = OADDR
            {
                let (r, ok) = try_as<&Name>(outer_value(x))
                if ok and (r.op() == ONAME) {
                    r.set_addrtaken(true)
                    if r.is_closure_var() and not r.byval() {
                        r.canonical().set_addrtaken(true)
                    }
                }
            }
        }
    }
    n.set_type(types::new_ptr(x.type()))
    n.set_typecheck(1)
    return n
}

export function (n: &AddrExpr).implicit() -> boolean {
    return (n.mini_expr.flags & MINI_EXPR_IMPLICIT) != 0
}

export function (n: &AddrExpr).set_implicit(b: boolean) {
    n.mini_expr.flags.set(MINI_EXPR_IMPLICIT, b)
}

export function (n: &AddrExpr).set_op(op: Op) {
    when op is {
        _ => {
            panic(n.no("SetOp " + op.string()))
        }
        OADDR, OPTRLIT => {
            n.mini_expr.mini_node.op_field = op
        }
    }
}

// A BasicLit is a literal of basic type.
export struct BasicLit {
    export mini_expr: MiniExpr,
    val_field: constant::Value,
}
export function (self_recv_1: &BasicLit).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &BasicLit).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &BasicLit).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &BasicLit).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &BasicLit).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &BasicLit).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &BasicLit).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &BasicLit).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &BasicLit).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &BasicLit).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &BasicLit).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &BasicLit).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &BasicLit).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &BasicLit).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &BasicLit).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &BasicLit).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &BasicLit).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &BasicLit).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &BasicLit).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &BasicLit).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &BasicLit).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &BasicLit).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &BasicLit).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &BasicLit).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_basic_lit cmd/compile/internal/ir.NewBasicLit
// NewBasicLit returns an OLITERAL representing val with the given type.
export function new_basic_lit(pos: src::XPos, typ: &types::Type, val: constant::Value) -> Node {
    assert_valid_type_for_const(typ, val)
    let n = &BasicLit { val_field: val }
    n.mini_expr.mini_node.op_field = OLITERAL
    n.mini_expr.mini_node.pos_field = pos
    n.set_type(typ)
    n.set_typecheck(1)
    return n
}

export function (n: &BasicLit).val() -> constant::Value {
    return n.val_field
}

export function (n: &BasicLit).set_val(val: constant::Value) {
    n.val_field = val
}

//x:linkname new_const_expr cmd/compile/internal/ir.NewConstExpr
// NewConstExpr returns an OLITERAL representing val, copying the
// position and type from orig.
export function new_const_expr(val: constant::Value, orig: Node) -> Node {
    return new_basic_lit(orig.pos(), orig.type(), val)
}

// A BinaryExpr is a binary expression X Op Y,
// or Op(X, Y) for builtin functions that do not become calls.
export struct BinaryExpr {
    export mini_expr: MiniExpr,
    export x: Node `json:"X"`,
    export y: Node `json:"Y"`,
    export r_type: Node `mknode:"-" json:"RType"`,
}
export function (self_recv_1: &BinaryExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &BinaryExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &BinaryExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &BinaryExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &BinaryExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &BinaryExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &BinaryExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &BinaryExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &BinaryExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &BinaryExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &BinaryExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &BinaryExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &BinaryExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &BinaryExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &BinaryExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &BinaryExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &BinaryExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &BinaryExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &BinaryExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &BinaryExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &BinaryExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &BinaryExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &BinaryExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &BinaryExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &BinaryExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &BinaryExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_binary_expr cmd/compile/internal/ir.NewBinaryExpr
export function new_binary_expr(pos: src::XPos, op: Op, x: Node, y: Node) -> &BinaryExpr {
    let n = &BinaryExpr { x: x, y: y }
    n.mini_expr.mini_node.pos_field = pos
    n.set_op(op)
    return n
}

export function (n: &BinaryExpr).set_op(op: Op) {
    when op is {
        _ => {
            panic(n.no("SetOp " + op.string()))
        }
        OADD, OADDSTR, OAND, OANDNOT, ODIV, OEQ, OGE, OGT, OLE, OLSH, OLT, OMOD, OMUL, ONE, OOR, ORSH, OSUB, OXOR, OCOPY, OCOMPLEX, OUNSAFEADD, OUNSAFESLICE, OUNSAFESTRING, OMAKEFACE => {
            n.mini_expr.mini_node.op_field = op
        }
    }
}

// A CallExpr is a function call Fun(Args).
export struct CallExpr {
    export mini_expr: MiniExpr,
    export fun: Node `json:"Fun"`,
    export args: Nodes `json:"Args"`,
    export defer_at: Node `json:"DeferAt"`,
    export r_type: Node `mknode:"-" json:"RType"`,
    export keep_alive: [&Name] `json:"KeepAlive"`,
    export is_ddd: boolean `json:"IsDDD"`,
    export go_defer: boolean `json:"GoDefer"`,
    export no_inline: boolean `json:"NoInline"`,
    export use_buf: boolean `json:"UseBuf"`,
    export append_no_alias: boolean `json:"AppendNoAlias"`,
    export is_compiler_var_live: boolean `json:"IsCompilerVarLive"`,
    export reshape: boolean `json:"Reshape"`,
}
export function (self_recv_1: &CallExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &CallExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &CallExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &CallExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &CallExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &CallExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &CallExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &CallExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &CallExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &CallExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &CallExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &CallExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &CallExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &CallExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &CallExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &CallExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &CallExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &CallExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &CallExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &CallExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &CallExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &CallExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &CallExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &CallExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &CallExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &CallExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_call_expr cmd/compile/internal/ir.NewCallExpr
export function new_call_expr(pos: src::XPos, op: Op, fun: Node, args: [Node]) -> &CallExpr {
    let n = &CallExpr { fun: fun }
    n.mini_expr.mini_node.pos_field = pos
    n.set_op(op)
    n.args = args
    return n
}

function (self_recv: &CallExpr).is_stmt() {
}

export function (n: &CallExpr).set_op(op: Op) {
    when op is {
        _ => {
            panic(n.no("SetOp " + op.string()))
        }
        OAPPEND, OCALL, OCALLFUNC, OCALLINTER, OCALLMETH, ODELETE, OGETG, OGETCALLERSP, OMAKE, OMAX, OMIN, OPRINT, OPRINTLN, ORECOVER => {
            n.mini_expr.mini_node.op_field = op
        }
    }
}

// A ClosureExpr is a function literal expression.
export struct ClosureExpr {
    export mini_expr: MiniExpr,
    export func: &Func `mknode:"-" json:"Func"`,
    export prealloc: &Name `json:"Prealloc"`,
    export is_go_wrap: boolean `json:"IsGoWrap"`,
}
export function (self_recv_1: &ClosureExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &ClosureExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &ClosureExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &ClosureExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &ClosureExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &ClosureExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &ClosureExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &ClosureExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &ClosureExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &ClosureExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &ClosureExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &ClosureExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &ClosureExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &ClosureExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &ClosureExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &ClosureExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &ClosureExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &ClosureExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &ClosureExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &ClosureExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &ClosureExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &ClosureExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &ClosureExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &ClosureExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &ClosureExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &ClosureExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


// A CompLitExpr is a composite literal Type{Vals}.
// Before type-checking, the type is Ntype.
export struct CompLitExpr {
    export mini_expr: MiniExpr,
    export list: Nodes `json:"List"`,
    export r_type: Node `mknode:"-" json:"RType"`,
    export prealloc: &Name `json:"Prealloc"`,
    export len: int64 `json:"Len"`,
}
export function (self_recv_1: &CompLitExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &CompLitExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &CompLitExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &CompLitExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &CompLitExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &CompLitExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &CompLitExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &CompLitExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &CompLitExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &CompLitExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &CompLitExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &CompLitExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &CompLitExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &CompLitExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &CompLitExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &CompLitExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &CompLitExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &CompLitExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &CompLitExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &CompLitExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &CompLitExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &CompLitExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &CompLitExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &CompLitExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &CompLitExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &CompLitExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_comp_lit_expr cmd/compile/internal/ir.NewCompLitExpr
export function new_comp_lit_expr(pos: src::XPos, op: Op, typ: &types::Type, list: [Node]) -> &CompLitExpr {
    let n = &CompLitExpr { list: list }
    n.mini_expr.mini_node.pos_field = pos
    n.set_op(op)
    if typ != nil {
        n.set_type(typ)
    }
    return n
}

export function (n: &CompLitExpr).implicit() -> boolean {
    return (n.mini_expr.flags & MINI_EXPR_IMPLICIT) != 0
}

export function (n: &CompLitExpr).set_implicit(b: boolean) {
    n.mini_expr.flags.set(MINI_EXPR_IMPLICIT, b)
}

export function (n: &CompLitExpr).set_op(op: Op) {
    when op is {
        _ => {
            panic(n.no("SetOp " + op.string()))
        }
        OARRAYLIT, OCOMPLIT, OMAPLIT, OSTRUCTLIT, OSLICELIT => {
            n.mini_expr.mini_node.op_field = op
        }
    }
}

// A ConvExpr is a conversion Type(X).
// It may end up being a value or a type.
export struct ConvExpr {
    export mini_expr: MiniExpr,
    export x: Node `json:"X"`,
    export type_word: Node `mknode:"-" json:"TypeWord"`,
    export src_r_type: Node `mknode:"-" json:"SrcRType"`,
    export elem_r_type: Node `mknode:"-" json:"ElemRType"`,
    export elem_elem_r_type: Node `mknode:"-" json:"ElemElemRType"`,
}
export function (self_recv_1: &ConvExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &ConvExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &ConvExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &ConvExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &ConvExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &ConvExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &ConvExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &ConvExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &ConvExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &ConvExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &ConvExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &ConvExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &ConvExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &ConvExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &ConvExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &ConvExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &ConvExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &ConvExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &ConvExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &ConvExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &ConvExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &ConvExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &ConvExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &ConvExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &ConvExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &ConvExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_conv_expr cmd/compile/internal/ir.NewConvExpr
export function new_conv_expr(pos: src::XPos, op: Op, typ: &types::Type, x: Node) -> &ConvExpr {
    let n = &ConvExpr { x: x }
    n.mini_expr.mini_node.pos_field = pos
    n.mini_expr.typ = typ
    n.set_op(op)
    return n
}

export function (n: &ConvExpr).implicit() -> boolean {
    return (n.mini_expr.flags & MINI_EXPR_IMPLICIT) != 0
}

export function (n: &ConvExpr).set_implicit(b: boolean) {
    n.mini_expr.flags.set(MINI_EXPR_IMPLICIT, b)
}

export function (n: &ConvExpr).check_ptr() -> boolean {
    return (n.mini_expr.flags & MINI_EXPR_CHECK_PTR) != 0
}

export function (n: &ConvExpr).set_check_ptr(b: boolean) {
    n.mini_expr.flags.set(MINI_EXPR_CHECK_PTR, b)
}

export function (n: &ConvExpr).set_op(op: Op) {
    when op is {
        _ => {
            panic(n.no("SetOp " + op.string()))
        }
        OCONV, OCONVIFACE, OCONVNOP, OBYTES2_STR, OBYTES2_STRTMP, ORUNES2_STR, OSTR2_BYTES, OSTR2_BYTESTMP, OSTR2_RUNES, ORUNESTR, OSLICE2_ARR, OSLICE2_ARRPTR => {
            n.mini_expr.mini_node.op_field = op
        }
    }
}

// An IndexExpr is an index expression X[Index].
export struct IndexExpr {
    export mini_expr: MiniExpr,
    export x: Node `json:"X"`,
    export index: Node `json:"Index"`,
    export r_type: Node `mknode:"-" json:"RType"`,
    export assigned: boolean `json:"Assigned"`,
}
export function (self_recv_1: &IndexExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &IndexExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &IndexExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &IndexExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &IndexExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &IndexExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &IndexExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &IndexExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &IndexExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &IndexExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &IndexExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &IndexExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &IndexExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &IndexExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &IndexExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &IndexExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &IndexExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &IndexExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &IndexExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &IndexExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &IndexExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &IndexExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &IndexExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &IndexExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &IndexExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &IndexExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_index_expr cmd/compile/internal/ir.NewIndexExpr
export function new_index_expr(pos: src::XPos, x: Node, index: Node) -> &IndexExpr {
    let n = &IndexExpr { x: x, index: index }
    n.mini_expr.mini_node.pos_field = pos
    n.mini_expr.mini_node.op_field = OINDEX
    return n
}

export function (n: &IndexExpr).set_op(op: Op) {
    when op is {
        _ => {
            panic(n.no("SetOp " + op.string()))
        }
        OINDEX, OINDEXMAP => {
            n.mini_expr.mini_node.op_field = op
        }
    }
}

// A KeyExpr is a Key: Value composite literal key.
export struct KeyExpr {
    export mini_expr: MiniExpr,
    export key: Node `json:"Key"`,
    export value: Node `json:"Value"`,
}
export function (self_recv_1: &KeyExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &KeyExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &KeyExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &KeyExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &KeyExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &KeyExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &KeyExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &KeyExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &KeyExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &KeyExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &KeyExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &KeyExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &KeyExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &KeyExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &KeyExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &KeyExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &KeyExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &KeyExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &KeyExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &KeyExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &KeyExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &KeyExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &KeyExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &KeyExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &KeyExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &KeyExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_key_expr cmd/compile/internal/ir.NewKeyExpr
export function new_key_expr(pos: src::XPos, key: Node, value: Node) -> &KeyExpr {
    let n = &KeyExpr { key: key, value: value }
    n.mini_expr.mini_node.pos_field = pos
    n.mini_expr.mini_node.op_field = OKEY
    return n
}

// A StructKeyExpr is a Field: Value composite literal key.
export struct StructKeyExpr {
    export mini_expr: MiniExpr,
    export field: &types::Field `json:"Field"`,
    export value: Node `json:"Value"`,
}
export function (self_recv_1: &StructKeyExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &StructKeyExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &StructKeyExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &StructKeyExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &StructKeyExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &StructKeyExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &StructKeyExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &StructKeyExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &StructKeyExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &StructKeyExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &StructKeyExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &StructKeyExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &StructKeyExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &StructKeyExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &StructKeyExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &StructKeyExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &StructKeyExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &StructKeyExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &StructKeyExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &StructKeyExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &StructKeyExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &StructKeyExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &StructKeyExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &StructKeyExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &StructKeyExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_struct_key_expr cmd/compile/internal/ir.NewStructKeyExpr
export function new_struct_key_expr(pos: src::XPos, field: &types::Field, value: Node) -> &StructKeyExpr {
    let n = &StructKeyExpr { field: field, value: value }
    n.mini_expr.mini_node.pos_field = pos
    n.mini_expr.mini_node.op_field = OSTRUCTKEY
    return n
}

export function (n: &StructKeyExpr).sym() -> &types::Sym {
    return n.field.sym
}

// An InlinedCallExpr is an inlined function call.
export struct InlinedCallExpr {
    export mini_expr: MiniExpr,
    export body: Nodes `json:"Body"`,
    export return_vars: Nodes `json:"ReturnVars"`,
    export reshape: boolean `json:"Reshape"`,
}
export function (self_recv_1: &InlinedCallExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &InlinedCallExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &InlinedCallExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &InlinedCallExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &InlinedCallExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &InlinedCallExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &InlinedCallExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &InlinedCallExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &InlinedCallExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &InlinedCallExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &InlinedCallExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &InlinedCallExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &InlinedCallExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &InlinedCallExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &InlinedCallExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &InlinedCallExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &InlinedCallExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &InlinedCallExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &InlinedCallExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &InlinedCallExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &InlinedCallExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &InlinedCallExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &InlinedCallExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &InlinedCallExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &InlinedCallExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &InlinedCallExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_inlined_call_expr cmd/compile/internal/ir.NewInlinedCallExpr
export function new_inlined_call_expr(pos: src::XPos, body: [Node], retvars: [Node]) -> &InlinedCallExpr {
    let n = &InlinedCallExpr {}
    n.mini_expr.mini_node.pos_field = pos
    n.mini_expr.mini_node.op_field = OINLCALL
    n.body = body
    n.return_vars = retvars
    return n
}

export function (n: &InlinedCallExpr).single_result() -> Node {
    {
        let have = n.return_vars.length()
        if have != 1 {
            base::fatalf_at(n.pos(), "inlined call has %v results, expected 1", have)
        }
    }
    let mutable need_implicit_conv = not n.type().has_shape() and n.return_vars[0].type().has_shape()
    if n.reshape {
        need_implicit_conv = true
    }
    if need_implicit_conv {
        let r = new_conv_expr(n.pos(), OCONVNOP, n.type(), n.return_vars[0])
        r.set_typecheck(1)
        return r
    }
    return n.return_vars[0]
}

// A LogicalExpr is an expression X Op Y where Op is && or ||.
// It is separate from BinaryExpr to make room for statements
// that must be executed before Y but after X.
export struct LogicalExpr {
    export mini_expr: MiniExpr,
    export x: Node `json:"X"`,
    export y: Node `json:"Y"`,
}
export function (self_recv_1: &LogicalExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &LogicalExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &LogicalExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &LogicalExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &LogicalExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &LogicalExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &LogicalExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &LogicalExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &LogicalExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &LogicalExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &LogicalExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &LogicalExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &LogicalExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &LogicalExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &LogicalExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &LogicalExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &LogicalExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &LogicalExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &LogicalExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &LogicalExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &LogicalExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &LogicalExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &LogicalExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &LogicalExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &LogicalExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &LogicalExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_logical_expr cmd/compile/internal/ir.NewLogicalExpr
export function new_logical_expr(pos: src::XPos, op: Op, x: Node, y: Node) -> &LogicalExpr {
    let n = &LogicalExpr { x: x, y: y }
    n.mini_expr.mini_node.pos_field = pos
    n.set_op(op)
    return n
}

export function (n: &LogicalExpr).set_op(op: Op) {
    when op is {
        _ => {
            panic(n.no("SetOp " + op.string()))
        }
        OANDAND, OOROR => {
            n.mini_expr.mini_node.op_field = op
        }
    }
}

// A MakeExpr is a make expression: make(Type[, Len[, Cap]]).
// Op is OMAKECHAN, OMAKEMAP, OMAKESLICE, or OMAKESLICECOPY,
// but *not* OMAKE (that's a pre-typechecking CallExpr).
export struct MakeExpr {
    export mini_expr: MiniExpr,
    export r_type: Node `mknode:"-" json:"RType"`,
    export len: Node `json:"Len"`,
    export cap: Node `json:"Cap"`,
}
export function (self_recv_1: &MakeExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &MakeExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &MakeExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &MakeExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &MakeExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &MakeExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &MakeExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &MakeExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &MakeExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &MakeExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &MakeExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &MakeExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &MakeExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &MakeExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &MakeExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &MakeExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &MakeExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &MakeExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &MakeExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &MakeExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &MakeExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &MakeExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &MakeExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &MakeExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &MakeExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &MakeExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_make_expr cmd/compile/internal/ir.NewMakeExpr
export function new_make_expr(pos: src::XPos, op: Op, len_inner: Node, cap_inner: Node) -> &MakeExpr {
    let n = &MakeExpr { len: len_inner, cap: cap_inner }
    n.mini_expr.mini_node.pos_field = pos
    n.set_op(op)
    return n
}

export function (n: &MakeExpr).set_op(op: Op) {
    when op is {
        _ => {
            panic(n.no("SetOp " + op.string()))
        }
        OMAKECHAN, OMAKEMAP, OMAKESLICE, OMAKESLICECOPY => {
            n.mini_expr.mini_node.op_field = op
        }
    }
}

// A NilExpr represents the predefined untyped constant nil.
export struct NilExpr {
    export mini_expr: MiniExpr,
}
export function (self_recv_1: &NilExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &NilExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &NilExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &NilExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &NilExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &NilExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &NilExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &NilExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &NilExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &NilExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &NilExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &NilExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &NilExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &NilExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &NilExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &NilExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &NilExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &NilExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &NilExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &NilExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &NilExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &NilExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &NilExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &NilExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &NilExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &NilExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_nil_expr cmd/compile/internal/ir.NewNilExpr
export function new_nil_expr(pos: src::XPos, typ: &types::Type) -> &NilExpr {
    if typ == nil {
        base::fatalf_at(pos, "missing type")
    }
    let n = &NilExpr {}
    n.mini_expr.mini_node.pos_field = pos
    n.mini_expr.mini_node.op_field = ONIL
    n.set_type(typ)
    n.set_typecheck(1)
    return n
}

// A ParenExpr is a parenthesized expression (X).
// It may end up being a value or a type.
export struct ParenExpr {
    export mini_expr: MiniExpr,
    export x: Node `json:"X"`,
}
export function (self_recv_1: &ParenExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &ParenExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &ParenExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &ParenExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &ParenExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &ParenExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &ParenExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &ParenExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &ParenExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &ParenExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &ParenExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &ParenExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &ParenExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &ParenExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &ParenExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &ParenExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &ParenExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &ParenExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &ParenExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &ParenExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &ParenExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &ParenExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &ParenExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &ParenExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &ParenExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &ParenExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_paren_expr cmd/compile/internal/ir.NewParenExpr
export function new_paren_expr(pos: src::XPos, x: Node) -> &ParenExpr {
    let n = &ParenExpr { x: x }
    n.mini_expr.mini_node.op_field = OPAREN
    n.mini_expr.mini_node.pos_field = pos
    return n
}

export function (n: &ParenExpr).implicit() -> boolean {
    return (n.mini_expr.flags & MINI_EXPR_IMPLICIT) != 0
}

export function (n: &ParenExpr).set_implicit(b: boolean) {
    n.mini_expr.flags.set(MINI_EXPR_IMPLICIT, b)
}

// A ResultExpr represents a direct access to a result.
export struct ResultExpr {
    export mini_expr: MiniExpr,
    export index: int64 `json:"Index"`,
}
export function (self_recv_1: &ResultExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &ResultExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &ResultExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &ResultExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &ResultExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &ResultExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &ResultExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &ResultExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &ResultExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &ResultExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &ResultExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &ResultExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &ResultExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &ResultExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &ResultExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &ResultExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &ResultExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &ResultExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &ResultExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &ResultExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &ResultExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &ResultExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &ResultExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &ResultExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &ResultExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &ResultExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_result_expr cmd/compile/internal/ir.NewResultExpr
export function new_result_expr(pos: src::XPos, typ: &types::Type, index: int64) -> &ResultExpr {
    let n = &ResultExpr { index: index }
    n.mini_expr.mini_node.pos_field = pos
    n.mini_expr.mini_node.op_field = ORESULT
    n.mini_expr.typ = typ
    return n
}

// A LinksymOffsetExpr refers to an offset within a global variable.
// It is like a SelectorExpr but without the field name.
export struct LinksymOffsetExpr {
    export mini_expr: MiniExpr,
    export linksym: &obj::LSym `json:"Linksym"`,
    export offset_: int64 `json:"Offset_"`,
}
export function (self_recv_1: &LinksymOffsetExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &LinksymOffsetExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &LinksymOffsetExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &LinksymOffsetExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &LinksymOffsetExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &LinksymOffsetExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &LinksymOffsetExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &LinksymOffsetExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &LinksymOffsetExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &LinksymOffsetExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &LinksymOffsetExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &LinksymOffsetExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &LinksymOffsetExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &LinksymOffsetExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &LinksymOffsetExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &LinksymOffsetExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &LinksymOffsetExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &LinksymOffsetExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &LinksymOffsetExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &LinksymOffsetExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &LinksymOffsetExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &LinksymOffsetExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &LinksymOffsetExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &LinksymOffsetExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &LinksymOffsetExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &LinksymOffsetExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_linksym_offset_expr cmd/compile/internal/ir.NewLinksymOffsetExpr
export function new_linksym_offset_expr(pos: src::XPos, lsym: &obj::LSym, offset: int64, typ: &types::Type) -> &LinksymOffsetExpr {
    if typ == nil {
        base::fatalf_at(pos, "nil type")
    }
    let n = &LinksymOffsetExpr { linksym: lsym, offset_: offset }
    n.mini_expr.typ = typ
    n.mini_expr.mini_node.op_field = OLINKSYMOFFSET
    n.set_typecheck(1)
    return n
}

//x:linkname new_linksym_expr cmd/compile/internal/ir.NewLinksymExpr
// NewLinksymExpr is NewLinksymOffsetExpr, but with offset fixed at 0.
export function new_linksym_expr(pos: src::XPos, lsym: &obj::LSym, typ: &types::Type) -> &LinksymOffsetExpr {
    return new_linksym_offset_expr(pos, lsym, 0, typ)
}

//x:linkname new_name_offset_expr cmd/compile/internal/ir.NewNameOffsetExpr
// NewNameOffsetExpr is NewLinksymOffsetExpr, but taking a *Name
// representing a global variable instead of an *obj.LSym directly.
export function new_name_offset_expr(pos: src::XPos, name: &Name, offset: int64, typ: &types::Type) -> &LinksymOffsetExpr {
    if (name == nil) or is_blank(name) or not ((name.op() == ONAME) and (name.class == PEXTERN)) {
        base::fatalf_at(pos, "cannot take offset of nil, blank name or non-global variable: %v", name)
    }
    return new_linksym_offset_expr(pos, name.linksym(), offset, typ)
}

// A SelectorExpr is a selector expression X.Sel.
export struct SelectorExpr {
    export mini_expr: MiniExpr,
    export x: Node `json:"X"`,
    export sel: &types::Sym `json:"Sel"`,
    export selection: &types::Field `json:"Selection"`,
    export prealloc: &Name `json:"Prealloc"`,
}
export function (self_recv_1: &SelectorExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &SelectorExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &SelectorExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &SelectorExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &SelectorExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &SelectorExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &SelectorExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &SelectorExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &SelectorExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &SelectorExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &SelectorExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &SelectorExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &SelectorExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &SelectorExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &SelectorExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &SelectorExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &SelectorExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &SelectorExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &SelectorExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &SelectorExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &SelectorExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &SelectorExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &SelectorExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &SelectorExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &SelectorExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_selector_expr cmd/compile/internal/ir.NewSelectorExpr
export function new_selector_expr(pos: src::XPos, op: Op, x: Node, sel: &types::Sym) -> &SelectorExpr {
    let n = &SelectorExpr { x: x, sel: sel }
    n.mini_expr.mini_node.pos_field = pos
    n.set_op(op)
    return n
}

export function (n: &SelectorExpr).set_op(op: Op) {
    when op is {
        _ => {
            panic(n.no("SetOp " + op.string()))
        }
        OXDOT, ODOT, ODOTPTR, ODOTMETH, ODOTINTER, OMETHVALUE, OMETHEXPR => {
            n.mini_expr.mini_node.op_field = op
        }
    }
}

export function (n: &SelectorExpr).sym() -> &types::Sym {
    return n.sel
}

export function (n: &SelectorExpr).implicit() -> boolean {
    return (n.mini_expr.flags & MINI_EXPR_IMPLICIT) != 0
}

export function (n: &SelectorExpr).set_implicit(b: boolean) {
    n.mini_expr.flags.set(MINI_EXPR_IMPLICIT, b)
}

export function (n: &SelectorExpr).offset() -> int64 {
    return n.selection.offset
}

export function (n: &SelectorExpr).func_name() -> &Name {
    if n.op() != OMETHEXPR {
        panic(n.no("FuncName"))
    }
    let fn = new_name_at(n.selection.pos, method_sym(n.x.type(), n.sel), n.type())
    fn.class = PFUNC
    if n.selection.nname != nil {
        fn.func = assert_as<&Name>(n.selection.nname).func
    }
    return fn
}

// A SliceExpr is a slice expression X[Low:High] or X[Low:High:Max].
export struct SliceExpr {
    export mini_expr: MiniExpr,
    export x: Node `json:"X"`,
    export low: Node `json:"Low"`,
    export high: Node `json:"High"`,
    export max: Node `json:"Max"`,
}
export function (self_recv_1: &SliceExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &SliceExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &SliceExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &SliceExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &SliceExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &SliceExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &SliceExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &SliceExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &SliceExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &SliceExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &SliceExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &SliceExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &SliceExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &SliceExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &SliceExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &SliceExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &SliceExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &SliceExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &SliceExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &SliceExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &SliceExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &SliceExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &SliceExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &SliceExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &SliceExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &SliceExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_slice_expr cmd/compile/internal/ir.NewSliceExpr
export function new_slice_expr(pos: src::XPos, op: Op, x: Node, low: Node, high: Node, max_inner: Node) -> &SliceExpr {
    let n = &SliceExpr { x: x, low: low, high: high, max: max_inner }
    n.mini_expr.mini_node.pos_field = pos
    n.mini_expr.mini_node.op_field = op
    return n
}

export function (n: &SliceExpr).set_op(op: Op) {
    when op is {
        _ => {
            panic(n.no("SetOp " + op.string()))
        }
        OSLICE, OSLICEARR, OSLICESTR, OSLICE3, OSLICE3_ARR => {
            n.mini_expr.mini_node.op_field = op
        }
    }
}

// IsSlice3 reports whether o is a slice3 op (OSLICE3, OSLICE3ARR).
// o must be a slicing op.
export function (o: Op).is_slice3() -> boolean {
    when o is {
        OSLICE, OSLICEARR, OSLICESTR => {
            return false
        }
        OSLICE3, OSLICE3_ARR => {
            return true
        }
    }
    base::fatalf("IsSlice3 op %v", o)
    return false
}

// A SliceHeaderExpr constructs a slice header from its parts.
export struct SliceHeaderExpr {
    export mini_expr: MiniExpr,
    export ptr: Node `json:"Ptr"`,
    export len: Node `json:"Len"`,
    export cap: Node `json:"Cap"`,
}
export function (self_recv_1: &SliceHeaderExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &SliceHeaderExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &SliceHeaderExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &SliceHeaderExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &SliceHeaderExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &SliceHeaderExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &SliceHeaderExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &SliceHeaderExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &SliceHeaderExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &SliceHeaderExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &SliceHeaderExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &SliceHeaderExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &SliceHeaderExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &SliceHeaderExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &SliceHeaderExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &SliceHeaderExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &SliceHeaderExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &SliceHeaderExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &SliceHeaderExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &SliceHeaderExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &SliceHeaderExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &SliceHeaderExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &SliceHeaderExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &SliceHeaderExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &SliceHeaderExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &SliceHeaderExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_slice_header_expr cmd/compile/internal/ir.NewSliceHeaderExpr
export function new_slice_header_expr(pos: src::XPos, typ: &types::Type, ptr: Node, len_inner: Node, cap_inner: Node) -> &SliceHeaderExpr {
    let n = &SliceHeaderExpr { ptr: ptr, len: len_inner, cap: cap_inner }
    n.mini_expr.mini_node.pos_field = pos
    n.mini_expr.mini_node.op_field = OSLICEHEADER
    n.mini_expr.typ = typ
    return n
}

// A StringHeaderExpr expression constructs a string header from its parts.
export struct StringHeaderExpr {
    export mini_expr: MiniExpr,
    export ptr: Node `json:"Ptr"`,
    export len: Node `json:"Len"`,
}
export function (self_recv_1: &StringHeaderExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &StringHeaderExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &StringHeaderExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &StringHeaderExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &StringHeaderExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &StringHeaderExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &StringHeaderExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &StringHeaderExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &StringHeaderExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &StringHeaderExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &StringHeaderExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &StringHeaderExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &StringHeaderExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &StringHeaderExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &StringHeaderExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &StringHeaderExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &StringHeaderExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &StringHeaderExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &StringHeaderExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &StringHeaderExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &StringHeaderExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &StringHeaderExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &StringHeaderExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &StringHeaderExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &StringHeaderExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &StringHeaderExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_string_header_expr cmd/compile/internal/ir.NewStringHeaderExpr
export function new_string_header_expr(pos: src::XPos, ptr: Node, len_inner: Node) -> &StringHeaderExpr {
    let n = &StringHeaderExpr { ptr: ptr, len: len_inner }
    n.mini_expr.mini_node.pos_field = pos
    n.mini_expr.mini_node.op_field = OSTRINGHEADER
    n.mini_expr.typ = types::types[types::TSTRING]
    return n
}

// A StarExpr is a dereference expression *X.
// It may end up being a value or a type.
export struct StarExpr {
    export mini_expr: MiniExpr,
    export x: Node `json:"X"`,
}
export function (self_recv_1: &StarExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &StarExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &StarExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &StarExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &StarExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &StarExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &StarExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &StarExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &StarExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &StarExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &StarExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &StarExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &StarExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &StarExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &StarExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &StarExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &StarExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &StarExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &StarExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &StarExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &StarExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &StarExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &StarExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &StarExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &StarExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &StarExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_star_expr cmd/compile/internal/ir.NewStarExpr
export function new_star_expr(pos: src::XPos, x: Node) -> &StarExpr {
    let n = &StarExpr { x: x }
    n.mini_expr.mini_node.op_field = ODEREF
    n.mini_expr.mini_node.pos_field = pos
    return n
}

export function (n: &StarExpr).implicit() -> boolean {
    return (n.mini_expr.flags & MINI_EXPR_IMPLICIT) != 0
}

export function (n: &StarExpr).set_implicit(b: boolean) {
    n.mini_expr.flags.set(MINI_EXPR_IMPLICIT, b)
}

// A TypeAssertExpr is a selector expression X.(Type).
// Before type-checking, the type is Ntype.
export struct TypeAssertExpr {
    export mini_expr: MiniExpr,
    export x: Node `json:"X"`,
    export i_tab: Node `mknode:"-" json:"ITab"`,
    export descriptor: &obj::LSym `json:"Descriptor"`,
    export use_nil_panic: boolean `json:"UseNilPanic"`,
}
export function (self_recv_1: &TypeAssertExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &TypeAssertExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &TypeAssertExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &TypeAssertExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &TypeAssertExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &TypeAssertExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &TypeAssertExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &TypeAssertExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &TypeAssertExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &TypeAssertExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &TypeAssertExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &TypeAssertExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &TypeAssertExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &TypeAssertExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &TypeAssertExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &TypeAssertExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &TypeAssertExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &TypeAssertExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &TypeAssertExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &TypeAssertExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &TypeAssertExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &TypeAssertExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &TypeAssertExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &TypeAssertExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &TypeAssertExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &TypeAssertExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_type_assert_expr cmd/compile/internal/ir.NewTypeAssertExpr
export function new_type_assert_expr(pos: src::XPos, x: Node, typ: &types::Type) -> &TypeAssertExpr {
    let n = &TypeAssertExpr { x: x }
    n.mini_expr.mini_node.pos_field = pos
    n.mini_expr.mini_node.op_field = ODOTTYPE
    if typ != nil {
        n.set_type(typ)
    }
    return n
}

export function (n: &TypeAssertExpr).set_op(op: Op) {
    when op is {
        _ => {
            panic(n.no("SetOp " + op.string()))
        }
        ODOTTYPE, ODOTTYPE2 => {
            n.mini_expr.mini_node.op_field = op
        }
    }
}

// A DynamicTypeAssertExpr asserts that X is of dynamic type RType.
export struct DynamicTypeAssertExpr {
    export mini_expr: MiniExpr,
    export x: Node `json:"X"`,
    export src_r_type: Node `json:"SrcRType"`,
    export r_type: Node `json:"RType"`,
    export i_tab: Node `json:"ITab"`,
}
export function (self_recv_1: &DynamicTypeAssertExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &DynamicTypeAssertExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &DynamicTypeAssertExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &DynamicTypeAssertExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &DynamicTypeAssertExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &DynamicTypeAssertExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &DynamicTypeAssertExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &DynamicTypeAssertExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &DynamicTypeAssertExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &DynamicTypeAssertExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &DynamicTypeAssertExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &DynamicTypeAssertExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &DynamicTypeAssertExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &DynamicTypeAssertExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &DynamicTypeAssertExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &DynamicTypeAssertExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &DynamicTypeAssertExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &DynamicTypeAssertExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &DynamicTypeAssertExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &DynamicTypeAssertExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &DynamicTypeAssertExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &DynamicTypeAssertExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &DynamicTypeAssertExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &DynamicTypeAssertExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &DynamicTypeAssertExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &DynamicTypeAssertExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_dynamic_type_assert_expr cmd/compile/internal/ir.NewDynamicTypeAssertExpr
export function new_dynamic_type_assert_expr(pos: src::XPos, op: Op, x: Node, rtype: Node) -> &DynamicTypeAssertExpr {
    let n = &DynamicTypeAssertExpr { x: x, r_type: rtype }
    n.mini_expr.mini_node.pos_field = pos
    n.mini_expr.mini_node.op_field = op
    return n
}

export function (n: &DynamicTypeAssertExpr).set_op(op: Op) {
    when op is {
        _ => {
            panic(n.no("SetOp " + op.string()))
        }
        ODYNAMICDOTTYPE, ODYNAMICDOTTYPE2 => {
            n.mini_expr.mini_node.op_field = op
        }
    }
}

// A UnaryExpr is a unary expression Op X,
// or Op(X) for a builtin function that does not end up being a call.
export struct UnaryExpr {
    export mini_expr: MiniExpr,
    export x: Node `json:"X"`,
}
export function (self_recv_1: &UnaryExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &UnaryExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &UnaryExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &UnaryExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &UnaryExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &UnaryExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &UnaryExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &UnaryExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &UnaryExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &UnaryExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &UnaryExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &UnaryExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &UnaryExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &UnaryExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &UnaryExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &UnaryExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &UnaryExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &UnaryExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &UnaryExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &UnaryExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &UnaryExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &UnaryExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &UnaryExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &UnaryExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &UnaryExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &UnaryExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_unary_expr cmd/compile/internal/ir.NewUnaryExpr
export function new_unary_expr(pos: src::XPos, op: Op, x: Node) -> &UnaryExpr {
    let n = &UnaryExpr { x: x }
    n.mini_expr.mini_node.pos_field = pos
    n.set_op(op)
    return n
}

export function (n: &UnaryExpr).set_op(op: Op) {
    when op is {
        _ => {
            panic(n.no("SetOp " + op.string()))
        }
        OBITNOT, ONEG, ONOT, OPLUS, ORECV, OCAP, OCLEAR, OCLOSE, OIMAG, OLEN, ONEW, OPANIC, OREAL, OCHECKNIL, OCFUNC, OIDATA, OITAB, OSPTR, OUNSAFESTRINGDATA, OUNSAFESLICEDATA => {
            n.mini_expr.mini_node.op_field = op
        }
    }
}

//x:linkname is_zero cmd/compile/internal/ir.IsZero
export function is_zero(n: Node) -> boolean {
    when n.op() is {
        ONIL => {
            return true
        }
        OLITERAL => {
            {
                let u = n.val()
                when u.kind() is {
                    constant::STRING => {
                        return constant::string_val(u) == ""
                    }
                    constant::BOOL => {
                        return not constant::bool_val(u)
                    }
                    _ => {
                        return constant::sign(u) == 0
                    }
                }
            }
        }
        OARRAYLIT => {
            let n_inner = assert_as<&CompLitExpr>(n)
            for n1 in n_inner.list {
                if n1.op() == OKEY {
                    n1 = assert_as<&KeyExpr>(n1).value
                }
                if not is_zero(n1) {
                    return false
                }
            }
            return true
        }
        OSTRUCTLIT => {
            let n_inner_2 = assert_as<&CompLitExpr>(n)
            for n1_inner in n_inner_2.list {
                let mutable n1_inner_2 = assert_as<&StructKeyExpr>(n1_inner)
                if not is_zero(n1_inner_2.value) {
                    return false
                }
            }
            return true
        }
    }
    return false
}

//x:linkname is_addressable cmd/compile/internal/ir.IsAddressable
// lvalue etc
export function is_addressable(n: Node) -> boolean {
    when n.op() is {
        OINDEX => {
            let n_inner = assert_as<&IndexExpr>(n)
            if (n_inner.x.type() != nil) and n_inner.x.type().is_array() {
                return is_addressable(n_inner.x)
            }
            if (n_inner.x.type() != nil) and n_inner.x.type().is_string() {
                return false
            }
            {
                return true
            }
        }
        ODEREF, ODOTPTR => {
            return true
        }
        ODOT => {
            let n_inner_2 = assert_as<&SelectorExpr>(n)
            return is_addressable(n_inner_2.x)
        }
        ONAME => {
            let n_inner_3 = assert_as<&Name>(n)
            if n_inner_3.class == PFUNC {
                return false
            }
            return true
        }
        OLINKSYMOFFSET => {
            return true
        }
    }
    return false
}

//x:linkname static_value cmd/compile/internal/ir.StaticValue
// StaticValue analyzes n to find the earliest expression that always
// evaluates to the same value as n, which might be from an enclosing
// function.
//
// For example, given:
//
//	var x int = g()
//	func() {
//		y := x
//		*p = int(y)
//	}
//
// calling StaticValue on the "int(y)" expression returns the outer
// "g()" expression.
//
// NOTE: StaticValue can return a result with a different type than
// n's type because it can traverse through OCONVNOP operations.
// TODO: consider reapplying OCONVNOP operations to the result. See https://go.dev/cl/676517.
export function static_value(mutable n: Node) -> Node {
    loop {
        when n is type {
            &ConvExpr as n1 => {
                if n1.op() == OCONVNOP {
                    n = n1.x
                    continue
                }
            }
            &InlinedCallExpr as n1 => {
                if n1.op() == OINLCALL {
                    n = n1.single_result()
                    continue
                }
            }
            &ParenExpr as n1 => {
                n = n1.x
                continue
            }
        }
        let n1_inner = static_value1(n)
        if n1_inner == nil {
            return n
        }
        n = n1_inner
    }
}

//x:linkname static_value1 cmd/compile/internal/ir.staticValue1
function static_value1(nn: Node) -> Node {
    if nn.op() != ONAME {
        return nil
    }
    let n = assert_as<&Name>(nn).canonical()
    if n.class != PAUTO {
        return nil
    }
    let defn = n.defn
    if defn == nil {
        return nil
    }
    let mutable rhs: Node = nil
    label find_rhs:
    when defn.op() is {
        OAS => {
            let defn_inner = assert_as<&AssignStmt>(defn)
            rhs = defn_inner.y
        }
        OAS2 => {
            let defn_inner_2 = assert_as<&AssignListStmt>(defn)
            for (i, lhs) in defn_inner_2.lhs {
                if lhs == n {
                    rhs = defn_inner_2.rhs[i]
                    break find_rhs
                }
            }
            base::fatalf_at(defn_inner_2.pos(), "%v missing from LHS of %v", n, defn_inner_2)
        }
        _ => {
            return nil
        }
    }
    if rhs == nil {
        base::fatalf_at(defn.pos(), "RHS is nil: %v", defn)
    }
    if reassigned(n) {
        return nil
    }
    return rhs
}

//x:linkname reassigned cmd/compile/internal/ir.Reassigned
// Reassigned takes an ONAME node, walks the function in which it is
// defined, and returns a boolean indicating whether the name has any
// assignments other than its declaration.
// NB: global variables are always considered to be re-assigned.
// TODO: handle initial declaration not including an assignment and
// followed by a single assignment?
// NOTE: any changes made here should also be made in the corresponding
// code in the ReassignOracle.Init method.
export function reassigned(name: &Name) -> boolean {
    if name.op() != ONAME {
        base::fatalf("reassigned %v", name)
    }
    if name.curfn == nil {
        return true
    }
    if name.addrtaken() {
        return true
    }
    let is_name = function(x: Node) -> boolean {
        if x == nil {
            return false
        }
        let (n, ok) = try_as<&Name>(outer_value(x))
        return ok and (n.canonical() == name)
    }
    let mutable do: (n: Node) -> boolean = nil
    do = function(n_inner: Node) -> boolean {
        when n_inner.op() is {
            OAS => {
                let n_inner_2 = assert_as<&AssignStmt>(n_inner)
                if is_name(n_inner_2.x) and (n_inner_2 != name.defn) {
                    return true
                }
            }
            OAS2, OAS2_FUNC, OAS2_MAPR, OAS2_DOTTYPE, OAS2_RECV, OSELRECV2 => {
                let n_inner_3 = assert_as<&AssignListStmt>(n_inner)
                for p in n_inner_3.lhs {
                    if is_name(p) and (n_inner_3 != name.defn) {
                        return true
                    }
                }
            }
            OASOP => {
                let n_inner_4 = assert_as<&AssignOpStmt>(n_inner)
                if is_name(n_inner_4.x) {
                    return true
                }
            }
            OADDR => {
                let n_inner_5 = assert_as<&AddrExpr>(n_inner)
                if is_name(n_inner_5.x) {
                    base::fatalf_at(n_inner_5.pos(), "%v not marked addrtaken", name)
                }
            }
            ORANGE => {
                let n_inner_6 = assert_as<&RangeStmt>(n_inner)
                if is_name(n_inner_6.key) or is_name(n_inner_6.value) {
                    return true
                }
            }
            OCLOSURE => {
                let n_inner_7 = assert_as<&ClosureExpr>(n_inner)
                if any_val(n_inner_7.func, do) {
                    return true
                }
            }
        }
        return false
    }
    return any_val(name.curfn, do)
}

//x:linkname static_callee_name cmd/compile/internal/ir.StaticCalleeName
// StaticCalleeName returns the ONAME/PFUNC for n, if known.
export function static_callee_name(n: Node) -> &Name {
    when n.op() is {
        OMETHEXPR => {
            let n_inner = assert_as<&SelectorExpr>(n)
            return method_expr_name(n_inner)
        }
        ONAME => {
            let n_inner_2 = assert_as<&Name>(n)
            if n_inner_2.class == PFUNC {
                return n_inner_2
            }
        }
        OCLOSURE => {
            return assert_as<&ClosureExpr>(n).func.nname
        }
    }
    return nil
}

//x:linkname is_intrinsic_call cmd/compile/internal/ir.IsIntrinsicCall
// IsIntrinsicCall reports whether the compiler back end will treat the call as an intrinsic operation.
export let is_intrinsic_call = function(_: &CallExpr) -> boolean {
    return false
}

//x:linkname is_intrinsic_sym cmd/compile/internal/ir.IsIntrinsicSym
// IsIntrinsicSym reports whether the compiler back end will treat a call to this symbol as an intrinsic operation.
export let is_intrinsic_sym = function(_: &types::Sym) -> boolean {
    return false
}

//x:linkname same_safe_expr cmd/compile/internal/ir.SameSafeExpr
// SameSafeExpr checks whether it is safe to reuse one of l and r
// instead of computing both. SameSafeExpr assumes that l and r are
// used in the same statement or expression. In order for it to be
// safe to reuse l or r, they must:
//   - be the same expression
//   - not have side-effects (no function calls, no channel ops);
//     however, panics are ok
//   - not cause inappropriate aliasing; e.g. two string to []byte
//     conversions, must result in two distinct slices
//
// The handling of OINDEXMAP is subtle. OINDEXMAP can occur both
// as an lvalue (map assignment) and an rvalue (map access). This is
// currently OK, since the only place SameSafeExpr gets used on an
// lvalue expression is for OSLICE and OAPPEND optimizations, and it
// is correct in those settings.
export function same_safe_expr(mutable l: Node, mutable r: Node) -> boolean {
    while l.op() == OCONVNOP {
        l = assert_as<&ConvExpr>(l).x
    }
    while r.op() == OCONVNOP {
        r = assert_as<&ConvExpr>(r).x
    }
    if (l.op() != r.op()) or not types::identical(l.type(), r.type()) {
        return false
    }
    when l.op() is {
        ONAME => {
            return l == r
        }
        ODOT, ODOTPTR => {
            let mutable l_inner = assert_as<&SelectorExpr>(l)
            let mutable r_inner = assert_as<&SelectorExpr>(r)
            return (l_inner.sel != nil) and (r_inner.sel != nil) and (l_inner.sel == r_inner.sel) and same_safe_expr(l_inner.x, r_inner.x)
        }
        ODEREF => {
            let mutable l_inner_2 = assert_as<&StarExpr>(l)
            let mutable r_inner_2 = assert_as<&StarExpr>(r)
            return same_safe_expr(l_inner_2.x, r_inner_2.x)
        }
        ONOT, OBITNOT, OPLUS, ONEG => {
            let mutable l_inner_3 = assert_as<&UnaryExpr>(l)
            let mutable r_inner_3 = assert_as<&UnaryExpr>(r)
            return same_safe_expr(l_inner_3.x, r_inner_3.x)
        }
        OCONV => {
            let mutable l_inner_4 = assert_as<&ConvExpr>(l)
            let mutable r_inner_4 = assert_as<&ConvExpr>(r)
            return types::is_simple[l_inner_4.type().kind()] and same_safe_expr(l_inner_4.x, r_inner_4.x)
        }
        OINDEX, OINDEXMAP => {
            let mutable l_inner_5 = assert_as<&IndexExpr>(l)
            let mutable r_inner_5 = assert_as<&IndexExpr>(r)
            return same_safe_expr(l_inner_5.x, r_inner_5.x) and same_safe_expr(l_inner_5.index, r_inner_5.index)
        }
        OADD, OSUB, OOR, OXOR, OMUL, OLSH, ORSH, OAND, OANDNOT, ODIV, OMOD => {
            let mutable l_inner_6 = assert_as<&BinaryExpr>(l)
            let mutable r_inner_6 = assert_as<&BinaryExpr>(r)
            return same_safe_expr(l_inner_6.x, r_inner_6.x) and same_safe_expr(l_inner_6.y, r_inner_6.y)
        }
        OLITERAL => {
            return constant::compare(l.val(), token::EQL, r.val())
        }
        ONIL => {
            return true
        }
    }
    return false
}

//x:linkname should_check_ptr cmd/compile/internal/ir.ShouldCheckPtr
// ShouldCheckPtr reports whether pointer checking should be enabled for
// function fn at a given level. See debugHelpFooter for defined
// levels.
export function should_check_ptr(fn: &Func, level: integer) -> boolean {
    return (base::debug.checkptr >= level) and ((fn.pragma & NO_CHECK_PTR) == 0)
}

//x:linkname should_asan_check_ptr cmd/compile/internal/ir.ShouldAsanCheckPtr
// ShouldAsanCheckPtr reports whether pointer checking should be enabled for
// function fn when -asan is enabled.
export function should_asan_check_ptr(fn: &Func) -> boolean {
    return base::flag.a_san and ((fn.pragma & NO_CHECK_PTR) == 0)
}

//x:linkname is_reflect_header_data_field cmd/compile/internal/ir.IsReflectHeaderDataField
// IsReflectHeaderDataField reports whether l is an expression p.Data
// where p has type reflect.SliceHeader or reflect.StringHeader.
export function is_reflect_header_data_field(l: Node) -> boolean {
    if l.type() != types::types[types::TUINTPTR] {
        return false
    }
    let mutable tsym: &types::Sym = nil
    when l.op() is {
        ODOT => {
            let l_inner = assert_as<&SelectorExpr>(l)
            tsym = l_inner.x.type().sym()
        }
        ODOTPTR => {
            let l_inner_2 = assert_as<&SelectorExpr>(l)
            tsym = l_inner_2.x.type().elem().sym()
        }
        _ => {
            return false
        }
    }
    if (tsym == nil) or (l.sym().name != "Data") or (tsym.pkg.path != "reflect") {
        return false
    }
    return (tsym.name == "SliceHeader") or (tsym.name == "StringHeader")
}

//x:linkname param_names cmd/compile/internal/ir.ParamNames
export function param_names(ft: &types::Type) -> [Node] {
    let args = ([Node])::with_length(ft.num_params())
    for (i, f) in ft.params() {
        args[i] = assert_as<&Name>(f.nname)
    }
    return args
}

//x:linkname recv_param_names cmd/compile/internal/ir.RecvParamNames
export function recv_param_names(ft: &types::Type) -> [Node] {
    let args = ([Node])::with_length(ft.num_recvs() + ft.num_params())
    for (i, f) in ft.recv_params() {
        args[i] = assert_as<&Name>(f.nname)
    }
    return args
}

//x:linkname method_sym cmd/compile/internal/ir.MethodSym
// MethodSym returns the method symbol representing a method name
// associated with a specific receiver type.
//
// Method symbols can be used to distinguish the same method appearing
// in different method sets. For example, T.M and (*T).M have distinct
// method symbols.
//
// The returned symbol will be marked as a function.
export function method_sym(recv: &types::Type, msym: &types::Sym) -> &types::Sym {
    let sym = method_sym_suffix(recv, msym, "")
    sym.set_func(true)
    return sym
}

//x:linkname method_sym_suffix cmd/compile/internal/ir.MethodSymSuffix
// MethodSymSuffix is like MethodSym, but allows attaching a
// distinguisher suffix. To avoid collisions, the suffix must not
// start with a letter, number, or period.
export function method_sym_suffix(recv: &types::Type, msym: &types::Sym, suffix: string) -> &types::Sym {
    if msym.is_blank() {
        base::fatalf("blank method name")
    }
    let mutable rsym = recv.sym()
    if recv.is_ptr() {
        if rsym != nil {
            base::fatalf("declared pointer receiver type: %v", recv)
        }
        rsym = recv.elem().sym()
    }
    let mutable rpkg = pkgs.go
    if rsym != nil {
        rpkg = rsym.pkg
    }
    let b: bytes::Buffer = bytes::Buffer {}
    if recv.is_ptr() {
        fmt::fprintf(&b, "(%-S)", recv)
    } else {
        fmt::fprintf(&b, "%-S", recv)
    }
    if not msym.is_exported() and (msym.pkg != rpkg) {
        b.write_string(".")
        b.write_string(msym.pkg.prefix)
    }
    b.write_string(".")
    b.write_string(msym.name)
    b.write_string(suffix)
    return rpkg.lookup_bytes(b.bytes())
}

//x:linkname lookup_method_selector cmd/compile/internal/ir.LookupMethodSelector
// LookupMethodSelector returns the types.Sym of the selector for a method
// named in local symbol name, as well as the types.Sym of the receiver.
//
// TODO(prattmic): this does not attempt to handle method suffixes (wrappers).
export function lookup_method_selector(pkg: &types::Pkg, name: string) -> (&types::Sym, &types::Sym, Error) {
    let mutable typ: &types::Sym = nil
    let mutable meth: &types::Sym = nil
    let (mutable type_name, meth_name) = split_type(name)
    if type_name == "" {
        return (nil, nil, fmt::errorf("%s doesn't contain type split", name))
    }
    if (type_name.length() > 3) and (type_name[..<2] == "(*") and (type_name[type_name.length() - 1] == ')') {
        type_name = type_name[2..<type_name.length() - 1]
    }
    typ = pkg.lookup(type_name)
    meth = pkg.selector(meth_name)
    return (typ, meth, nil)
}

//x:linkname split_type cmd/compile/internal/ir.splitType
// splitType splits a local symbol name into type and method (fn). If this a
// free function, typ == "".
//
// N.B. closures and methods can be ambiguous (e.g., bar.func1). These cases
// are returned as methods.
function split_type(name: string) -> (string, string) {
    let mutable bracket = 0
    for (i, r) in name {
        if (r == '.') and (bracket == 0) {
            return (name[..<i], name[i + 1..])
        }
        if r == '[' {
            bracket += 1
        }
        if r == ']' {
            bracket -= 1
        }
    }
    return ("", name)
}

//x:linkname method_expr_name cmd/compile/internal/ir.MethodExprName
// MethodExprName returns the ONAME representing the method
// referenced by expression n, which must be a method selector,
// method expression, or method value.
export function method_expr_name(n: Node) -> &Name {
    let (name, _) = try_as<&Name>(method_expr_func(n).nname)
    return name
}

//x:linkname method_expr_func cmd/compile/internal/ir.MethodExprFunc
// MethodExprFunc is like MethodExprName, but returns the types.Field instead.
export function method_expr_func(n: Node) -> &types::Field {
    when n.op() is {
        ODOTMETH, OMETHEXPR, OMETHVALUE => {
            return assert_as<&SelectorExpr>(n).selection
        }
    }
    base::fatalf("unexpected node: %v (%v)", n, n.op())
    panic("unreachable")
}

// A MoveToHeapExpr takes a slice as input and moves it to the
// heap (by copying the backing store if it is not already
// on the heap).
export struct MoveToHeapExpr {
    export mini_expr: MiniExpr,
    export slice: Node `json:"Slice"`,
    export r_type: Node `json:"RType"`,
    export preserve_capacity: boolean `json:"PreserveCapacity"`,
}
export function (self_recv_1: &MoveToHeapExpr).bounded() -> boolean {
    return self_recv_1.mini_expr.bounded()
}


export function (self_recv_1: &MoveToHeapExpr).esc() -> uint16 {
    return self_recv_1.mini_expr.mini_node.esc()
}

export function (self_recv_1: &MoveToHeapExpr).init() -> Nodes {
    return self_recv_1.mini_expr.init()
}

function (self_recv_1: &MoveToHeapExpr).is_expr() {
    self_recv_1.mini_expr.is_expr()
}

export function (self_recv_1: &MoveToHeapExpr).mark_non_nil() {
    self_recv_1.mini_expr.mark_non_nil()
}

export function (self_recv_1: &MoveToHeapExpr).name() -> &Name {
    return self_recv_1.mini_expr.mini_node.name()
}

function (self_recv_1: &MoveToHeapExpr).no(name: string) -> string {
    return self_recv_1.mini_expr.mini_node.no(name)
}

export function (self_recv_1: &MoveToHeapExpr).non_nil() -> boolean {
    return self_recv_1.mini_expr.non_nil()
}

export function (self_recv_1: &MoveToHeapExpr).op() -> Op {
    return self_recv_1.mini_expr.mini_node.op()
}

export function (self_recv_1: &MoveToHeapExpr).pos() -> src::XPos {
    return self_recv_1.mini_expr.mini_node.pos()
}

export function (self_recv_1: &MoveToHeapExpr).ptr_init() -> &Nodes {
    return self_recv_1.mini_expr.ptr_init()
}

export function (self_recv_1: &MoveToHeapExpr).set_bounded(b: boolean) {
    self_recv_1.mini_expr.set_bounded(b)
}

export function (self_recv_1: &MoveToHeapExpr).set_esc(x: uint16) {
    self_recv_1.mini_expr.mini_node.set_esc(x)
}

export function (self_recv_1: &MoveToHeapExpr).set_init(x: Nodes) {
    self_recv_1.mini_expr.set_init(x)
}

export function (self_recv_1: &MoveToHeapExpr).set_pos(x: src::XPos) {
    self_recv_1.mini_expr.mini_node.set_pos(x)
}

export function (self_recv_1: &MoveToHeapExpr).set_transient(b: boolean) {
    self_recv_1.mini_expr.set_transient(b)
}

export function (self_recv_1: &MoveToHeapExpr).set_type(x: &types::Type) {
    self_recv_1.mini_expr.set_type(x)
}

export function (self_recv_1: &MoveToHeapExpr).set_typecheck(x: uint8) {
    self_recv_1.mini_expr.mini_node.set_typecheck(x)
}

export function (self_recv_1: &MoveToHeapExpr).set_val(v: constant::Value) {
    self_recv_1.mini_expr.mini_node.set_val(v)
}

export function (self_recv_1: &MoveToHeapExpr).set_walked(x: boolean) {
    self_recv_1.mini_expr.mini_node.set_walked(x)
}

export function (self_recv_1: &MoveToHeapExpr).sym() -> &types::Sym {
    return self_recv_1.mini_expr.mini_node.sym()
}

export function (self_recv_1: &MoveToHeapExpr).transient() -> boolean {
    return self_recv_1.mini_expr.transient()
}

export function (self_recv_1: &MoveToHeapExpr).type() -> &types::Type {
    return self_recv_1.mini_expr.type()
}

export function (self_recv_1: &MoveToHeapExpr).typecheck() -> uint8 {
    return self_recv_1.mini_expr.mini_node.typecheck()
}

export function (self_recv_1: &MoveToHeapExpr).val() -> constant::Value {
    return self_recv_1.mini_expr.mini_node.val()
}

export function (self_recv_1: &MoveToHeapExpr).walked() -> boolean {
    return self_recv_1.mini_expr.mini_node.walked()
}


//x:linkname new_move_to_heap_expr cmd/compile/internal/ir.NewMoveToHeapExpr
export function new_move_to_heap_expr(pos: src::XPos, slice: Node) -> &MoveToHeapExpr {
    let n = &MoveToHeapExpr { slice: slice }
    n.mini_expr.mini_node.pos_field = pos
    n.mini_expr.mini_node.op_field = OMOVE2_HEAP
    return n
}
