// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/ssa/poset.x
module ssa

import fmt
import os
import slices
import unsafe as _

//x:linkname debug_poset cmd/compile/internal/ssa.debugPoset
// If true, check poset integrity after every mutation
let mutable debug_poset = false

const UINT_SIZE = 32 << (~(0 as uint) >> 63)

// Bitset is a bit array for dense indexes.
newtype Bitset = [uint]

//x:linkname compute_bitset_size cmd/compile/internal/ssa.computeBitsetSize
function compute_bitset_size(n: integer) -> integer {
    return (n + UINT_SIZE - 1) / UINT_SIZE
}

//x:linkname new_bitset cmd/compile/internal/ssa.newBitset
function new_bitset(n: integer) -> Bitset {
    return Bitset::with_length(compute_bitset_size(n))
}

function (mutable c: &Cache).alloc_bitset(n: integer) -> Bitset {
    return c.alloc_uint_slice(compute_bitset_size(n)) as Bitset
}

function (mutable c: &Cache).free_bitset(bs: Bitset) {
    c.free_uint_slice(bs as [uint])
}

export function (bs: Bitset).reset() {
    clear(bs)
}

export function (mutable bs: Bitset).set(idx: uint32) {
    bs[idx / UINT_SIZE] |= 1 << (idx % UINT_SIZE)
}

export function (mutable bs: Bitset).clear(idx: uint32) {
    bs[idx / UINT_SIZE] &= ~(1 << (idx % UINT_SIZE))
}

export function (bs: Bitset).test(idx: uint32) -> boolean {
    return bs[idx / UINT_SIZE] & (1 << (idx % UINT_SIZE)) != 0
}

newtype UndoType = uint8

const UNDO_INVALID: UndoType = 0

const UNDO_CHECKPOINT: UndoType = 1

const UNDO_SET_CHL: UndoType = 2

const UNDO_SET_CHR: UndoType = 3

const UNDO_NON_EQUAL: UndoType = 4

const UNDO_NEW_NODE: UndoType = 5

const UNDO_ALIAS_NODE: UndoType = 6

const UNDO_NEW_ROOT: UndoType = 7

const UNDO_CHANGE_ROOT: UndoType = 8

const UNDO_MERGE_ROOT: UndoType = 9

// PosetUndo represents an undo pass to be performed.
// It's a union of fields that can be used to store information,
// and typ is the discriminant, that specifies which kind
// of operation must be performed. Not all fields are always used.
struct PosetUndo {
    typ: UndoType,
    idx: uint32,
    export id: ID,
    edge: PosetEdge,
}

// Make poset handle values as unsigned numbers.
// (TODO: remove?)
const POSET_FLAG_UNSIGNED = 1

// A poset edge. The zero value is the null/empty edge.
// Packs target node index (31 bits) and strict flag (1 bit).
newtype PosetEdge = uint32

function newedge(t: uint32, strict: boolean) -> PosetEdge {
    let mutable s = 0 as uint32
    if strict {
        s = 1
    }
    return ((t << 1) | s) as PosetEdge
}

export function (e: PosetEdge).target() -> uint32 {
    return (e as uint32) >> 1
}

export function (e: PosetEdge).strict() -> boolean {
    return (e as uint32) & 1 != 0
}

export function (e: PosetEdge).string() -> string {
    let mutable s = fmt::sprint(e.target())
    if e.strict() {
        s += "*"
    }
    return s
}

// PosetNode is a node of a DAG within the poset.
struct PosetNode {
    l: PosetEdge,
    r: PosetEdge,
}

// Poset is a union-find data structure that can represent a partially ordered set
// of SSA values. Given a binary relation that creates a partial order (eg: '<'),
// clients can record relations between SSA values using SetOrder, and later
// check relations (in the transitive closure) with Ordered. For instance,
// if SetOrder is called to record that A<B and B<C, Ordered will later confirm
// that A<C.
// It is possible to record equality relations between SSA values with SetEqual and check
// equality with Equal. Equality propagates into the transitive closure for the partial
// order so that if we know that A<B<C and later learn that A==D, Ordered will return
// true for D<C.
// It is also possible to record inequality relations between nodes with SetNonEqual;
// non-equality relations are not transitive, but they can still be useful: for instance
// if we know that A<=B and later we learn that A!=B, we can deduce that A<B.
// NonEqual can be used to check whether it is known that the nodes are different, either
// because SetNonEqual was called before, or because we know that they are strictly ordered.
// poset will refuse to record new relations that contradict existing relations:
// for instance if A<B<C, calling SetOrder for C<A will fail returning false; also
// calling SetEqual for C==A will fail.
// poset is implemented as a forest of DAGs; in each DAG, if there is a path (directed)
// from node A to B, it means that A<B (or A<=B). Equality is represented by mapping
// two SSA values to the same DAG node; when a new equality relation is recorded
// between two existing nodes, the nodes are merged, adjusting incoming and outgoing edges.
// poset is designed to be memory efficient and do little allocations during normal usage.
// Most internal data structures are pre-allocated and flat, so for instance adding a
// new relation does not cause any allocation. For performance reasons,
// each node has only up to two outgoing edges (like a binary tree), so intermediate
// "extra" nodes are required to represent more than two relations. For instance,
// to record that A<I, A<J, A<K (with no known relation between I,J,K), we create the
// following DAG:
// A
// / \
// I  extra
// /  \
// J    K
struct Poset {
    lastidx: uint32,
    flags: uint8,
    values: {ID: uint32},
    nodes: [PosetNode],
    roots: [uint32],
    noneq: {uint32: Bitset},
    undo_field: [PosetUndo],
}

//x:linkname new_poset cmd/compile/internal/ssa.newPoset
function new_poset() -> &Poset {
    return &Poset {
        values: ({ID: uint32})::new(),
        nodes: ([PosetNode])::with_length_and_capacity(1, 16),
        roots: ([uint32])::with_capacity(4),
        noneq: ({uint32: Bitset})::new(),
        undo_field: ([PosetUndo])::with_capacity(4),
    }
}

export function (mutable po: &Poset).set_unsigned(uns: boolean) {
    if uns {
        po.flags |= POSET_FLAG_UNSIGNED
    } else {
        po.flags &= ~(POSET_FLAG_UNSIGNED as byte)
    }
}

// Handle children
function (mutable po: &Poset).setchl(i: uint32, l: PosetEdge) {
    po.nodes[i].l = l
}

function (mutable po: &Poset).setchr(i: uint32, r: PosetEdge) {
    po.nodes[i].r = r
}

function (po: &Poset).chl(i: uint32) -> uint32 {
    return po.nodes[i].l.target()
}

function (po: &Poset).chr(i: uint32) -> uint32 {
    return po.nodes[i].r.target()
}

function (po: &Poset).children(i: uint32) -> (PosetEdge, PosetEdge) {
    return (po.nodes[i].l, po.nodes[i].r)
}

// Poset.upush records a new undo step. It can be used for simple
// undo passes that record up to one index and one edge.
function (mutable po: &Poset).upush(typ: UndoType, p: uint32, e: PosetEdge) {
    po.undo_field = po.undo_field.appending(PosetUndo { typ: typ, idx: p, edge: e })
}

// Poset.upushnew pushes an undo pass for a new node
function (mutable po: &Poset).upushnew(id: ID, idx: uint32) {
    po.undo_field = po.undo_field.appending(PosetUndo { typ: UNDO_NEW_NODE, id: id, idx: idx })
}

// Poset.upushneq pushes a new undo pass for a nonequal relation
function (mutable po: &Poset).upushneq(idx1: uint32, idx2: uint32) {
    po.undo_field = po.undo_field.appending(PosetUndo { typ: UNDO_NON_EQUAL, id: idx1 as ID, idx: idx2 })
}

// Poset.upushalias pushes a new undo pass for aliasing two nodes
function (mutable po: &Poset).upushalias(id: ID, i2: uint32) {
    po.undo_field = po.undo_field.appending(PosetUndo { typ: UNDO_ALIAS_NODE, id: id, idx: i2 })
}

// Poset.addchild adds i2 as direct child of i1.
function (mutable po: &Poset).addchild(i1: uint32, i2: uint32, strict: boolean) {
    let (i1l, i1r) = po.children(i1)
    let e2 = newedge(i2, strict)
    if i1l == 0 {
        po.setchl(i1, e2)
        po.upush(UNDO_SET_CHL, i1, 0)
    } else if i1r == 0 {
        po.setchr(i1, e2)
        po.upush(UNDO_SET_CHR, i1, 0)
    } else {
        let extra = po.newnode(nil)
        if (i1 ^ i2) & 1 != 0 {
            po.setchl(extra, i1r)
            po.setchr(extra, e2)
            po.setchr(i1, newedge(extra, false))
            po.upush(UNDO_SET_CHR, i1, i1r)
        } else {
            po.setchl(extra, i1l)
            po.setchr(extra, e2)
            po.setchl(i1, newedge(extra, false))
            po.upush(UNDO_SET_CHL, i1, i1l)
        }
    }
}

// Poset.newnode allocates a new node bound to SSA value n.
// If n is nil, this is an extra node (= only used internally).
function (mutable po: &Poset).newnode(n: &Value) -> uint32 {
    let i = po.lastidx + 1
    po.lastidx += 1
    po.nodes = po.nodes.appending(PosetNode {})
    if n != nil {
        if po.values[n.id] != 0 {
            panic("newnode for Value already inserted")
        }
        po.values[n.id] = i
        po.upushnew(n.id, i)
    } else {
        po.upushnew(0, i)
    }
    return i
}

// Poset.lookup searches for a SSA value into the forest of DAGS, and return its node.
function (po: &Poset).lookup(n: &Value) -> (uint32, boolean) {
    let (i, f) = po.values[n.id]
    return (i, f)
}

// Poset.aliasnewnode records that a single node n2 (not in the poset yet) is an alias
// of the master node n1.
function (mutable po: &Poset).aliasnewnode(n1: &Value, n2: &Value) {
    let i1 = po.values[n1.id]
    let i2 = po.values[n2.id]
    if i1 == 0 or i2 != 0 {
        panic("aliasnewnode invalid arguments")
    }
    po.values[n2.id] = i1
    po.upushalias(n2.id, 0)
}

// Poset.aliasnodes records that all the nodes i2s are aliases of a single master node n1.
// aliasnodes takes care of rearranging the DAG, changing references of parent/children
// of nodes in i2s, so that they point to n1 instead.
// Complexity is O(n) (with n being the total number of nodes in the poset, not just
// the number of nodes being aliased).
function (mutable po: &Poset).aliasnodes(n1: &Value, i2s: Bitset) {
    let i1 = po.values[n1.id]
    if i1 == 0 {
        panic("aliasnode for non-existing node")
    }
    if i2s.test(i1) {
        panic("aliasnode i2s contains n1 node")
    }
    for (idx, n) in po.nodes {
        if idx as uint32 == i1 {
            continue
        }
        let l = n.l
        let r = n.r
        if i2s.test(l.target()) {
            po.setchl(idx as uint32, newedge(i1, l.strict()))
            po.upush(UNDO_SET_CHL, idx as uint32, l)
        }
        if i2s.test(r.target()) {
            po.setchr(idx as uint32, newedge(i1, r.strict()))
            po.upush(UNDO_SET_CHR, idx as uint32, r)
        }
        if i2s.test(idx as uint32) {
            if l != 0 and not i2s.test(l.target()) {
                po.addchild(i1, l.target(), l.strict())
            }
            if r != 0 and not i2s.test(r.target()) {
                po.addchild(i1, r.target(), r.strict())
            }
            po.setchl(idx as uint32, 0)
            po.setchr(idx as uint32, 0)
            po.upush(UNDO_SET_CHL, idx as uint32, l)
            po.upush(UNDO_SET_CHR, idx as uint32, r)
        }
    }
    for (k, v) in po.values {
        if i2s.test(v) {
            po.values[k] = i1
            po.upushalias(k, v)
        }
    }
}

function (po: &Poset).isroot(r: uint32) -> boolean {
    for i in 0..<po.roots.length() {
        if po.roots[i] == r {
            return true
        }
    }
    return false
}

function (mutable po: &Poset).changeroot(oldr: uint32, newr: uint32) {
    for i in 0..<po.roots.length() {
        if po.roots[i] == oldr {
            po.roots[i] = newr
            return
        }
    }
    panic("changeroot on non-root")
}

function (mutable po: &Poset).removeroot(r: uint32) {
    for i in 0..<po.roots.length() {
        if po.roots[i] == r {
            po.roots = slices::delete(po.roots, i, i + 1)
            return
        }
    }
    panic("removeroot on non-root")
}

// Poset.dfs performs a depth-first search within the DAG whose root is r.
// f is the visit function called for each node; if it returns true,
// the search is aborted and true is returned. The root node is
// visited too.
// If strict, ignore edges across a path until at least one
// strict edge is found. For instance, for a chain A<=B<=C<D<=E<F,
// a strict walk visits D,E,F.
// If the visit ends, false is returned.
function (mutable po: &Poset).dfs(r: uint32, strict: boolean, f: (uint32) -> boolean) -> boolean {
    let closed = new_bitset((po.lastidx + 1) as integer)
    let mutable open = ([uint32])::with_length_and_capacity(1, 64)
    open[0] = r
    if strict {
        let mutable next = ([uint32])::with_capacity(64)
        while open.length() > 0 {
            let i = open[open.length() - 1]
            open = open[..<open.length() - 1]
            if not closed.test(i) {
                closed.set(i)
                let (l, r) = po.children(i)
                if l != 0 {
                    if l.strict() {
                        next = next.appending(l.target())
                    } else {
                        open = open.appending(l.target())
                    }
                }
                if r != 0 {
                    if r.strict() {
                        next = next.appending(r.target())
                    } else {
                        open = open.appending(r.target())
                    }
                }
            }
        }
        open = next
        closed.reset()
    }
    while open.length() > 0 {
        let i = open[open.length() - 1]
        open = open[..<open.length() - 1]
        if not closed.test(i) {
            if f(i) {
                return true
            }
            closed.set(i)
            let (l, r) = po.children(i)
            if l != 0 {
                open = open.appending(l.target())
            }
            if r != 0 {
                open = open.appending(r.target())
            }
        }
    }
    return false
}

// Returns true if there is a path from i1 to i2.
// If strict ==  true: if the function returns true, then i1 <  i2.
// If strict == false: if the function returns true, then i1 <= i2.
// If the function returns false, no relation is known.
function (mutable po: &Poset).reaches(i1: uint32, i2: uint32, strict: boolean) -> boolean {
    return po.dfs(i1, strict, function(n: uint32) -> boolean {
        return n == i2
    })
}

// Poset.findroot finds i's root, that is which DAG contains i.
// Returns the root; if i is itself a root, it is returned.
// Panic if i is not in any DAG.
function (mutable po: &Poset).findroot(i: uint32) -> uint32 {
    for r in po.roots {
        if po.reaches(r, i, false) {
            return r
        }
    }
    panic("findroot didn't find any root")
}

// Poset.mergeroot merges two DAGs into one DAG by creating a new extra root
function (mutable po: &Poset).mergeroot(r1: uint32, r2: uint32) -> uint32 {
    let r = po.newnode(nil)
    po.setchl(r, newedge(r1, false))
    po.setchr(r, newedge(r2, false))
    po.changeroot(r1, r)
    po.removeroot(r2)
    po.upush(UNDO_MERGE_ROOT, r, 0)
    return r
}

// Poset.collapsepath marks n1 and n2 as equal and collapses as equal all
// nodes across all paths between n1 and n2. If a strict edge is
// found, the function does not modify the DAG and returns false.
// Complexity is O(n).
function (mutable po: &Poset).collapsepath(n1: &Value, n2: &Value) -> boolean {
    let i1 = po.values[n1.id]
    let i2 = po.values[n2.id]
    if po.reaches(i1, i2, true) {
        return false
    }
    let paths = po.findpaths(i1, i2)
    paths.clear(i1)
    po.aliasnodes(n1, paths)
    return true
}

// Poset.findpaths is a recursive function that calculates all paths from cur to dst
// and return them as a bitset (the index of a node is set in the bitset if
// that node is on at least one path from cur to dst).
// We do a DFS from cur (stopping going deep any time we reach dst, if ever),
// and mark as part of the paths any node that has a children which is already
// part of the path (or is dst itself).
function (mutable po: &Poset).findpaths(cur: uint32, dst: uint32) -> Bitset {
    let seen = new_bitset((po.lastidx + 1) as integer)
    let path = new_bitset((po.lastidx + 1) as integer)
    path.set(dst)
    po.findpaths1(cur, dst, seen, path)
    return path
}

function (mutable po: &Poset).findpaths1(cur: uint32, dst: uint32, seen: Bitset, path: Bitset) {
    if cur == dst {
        return
    }
    seen.set(cur)
    let l = po.chl(cur)
    let r = po.chr(cur)
    if not seen.test(l) {
        po.findpaths1(l, dst, seen, path)
    }
    if not seen.test(r) {
        po.findpaths1(r, dst, seen, path)
    }
    if path.test(l) or path.test(r) {
        path.set(cur)
    }
}

// Check whether it is recorded that i1!=i2
function (po: &Poset).isnoneq(mutable i1: uint32, mutable i2: uint32) -> boolean {
    if i1 == i2 {
        return false
    }
    if i1 < i2 {
        (i1, i2) = (i2, i1)
    }
    {
        let (bs, ok) = po.noneq[i1]
        if ok and bs.test(i2) {
            return true
        }
    }
    return false
}

// Record that i1!=i2
function (mutable po: &Poset).setnoneq(n1: &Value, n2: &Value) {
    let (mutable i1, f1) = po.lookup(n1)
    let (mutable i2, f2) = po.lookup(n2)
    if not f1 {
        i1 = po.newnode(n1)
        po.roots = po.roots.appending(i1)
        po.upush(UNDO_NEW_ROOT, i1, 0)
    }
    if not f2 {
        i2 = po.newnode(n2)
        po.roots = po.roots.appending(i2)
        po.upush(UNDO_NEW_ROOT, i2, 0)
    }
    if i1 == i2 {
        panic("setnoneq on same node")
    }
    if i1 < i2 {
        (i1, i2) = (i2, i1)
    }
    let mutable bs = po.noneq[i1]
    if bs == nil {
        bs = new_bitset(i1 as integer)
        po.noneq[i1] = bs
    } else if bs.test(i2) {
        return
    }
    bs.set(i2)
    po.upushneq(i1, i2)
}

// Poset.check_integrity verifies internal integrity of a poset. It is intended
// for debugging purposes.
export function (mutable po: &Poset).check_integrity() {
    let seen = new_bitset((po.lastidx + 1) as integer)
    for r in po.roots {
        if r == 0 {
            panic("empty root")
        }
        po.dfs(r, false, function(i: uint32) -> boolean {
            if seen.test(i) {
                panic("duplicate node")
            }
            seen.set(i)
            return false
        })
    }
    for (id, idx) in po.values {
        if not seen.test(idx) {
            panic(fmt::errorf("spurious value [%d]=%d", id, idx))
        }
    }
    for (i, n) in po.nodes {
        if n.l | n.r != 0 {
            if not seen.test(i as uint32) {
                panic(fmt::errorf("children of unknown node %d->%v", i, n))
            }
            if n.l.target() == i as uint32 or n.r.target() == i as uint32 {
                panic(fmt::errorf("self-loop on node %d", i))
            }
        }
    }
}

// Poset.check_empty checks that a poset is completely empty.
// It can be used for debugging purposes, as a poset is supposed to
// be empty after it's fully rolled back through Undo.
export function (po: &Poset).check_empty() -> Error {
    if po.nodes.length() != 1 {
        return fmt::errorf("non-empty nodes list: %v", po.nodes)
    }
    if po.values.length() != 0 {
        return fmt::errorf("non-empty value map: %v", po.values)
    }
    if po.roots.length() != 0 {
        return fmt::errorf("non-empty root list: %v", po.roots)
    }
    if po.undo_field.length() != 0 {
        return fmt::errorf("non-empty undo list: %v", po.undo_field)
    }
    if po.lastidx != 0 {
        return fmt::errorf("lastidx index is not zero: %v", po.lastidx)
    }
    for bs in po.noneq.values() {
        for x in bs {
            if x != 0 {
                return fmt::errorf("non-empty noneq map")
            }
        }
    }
    return nil
}

// Poset.dot_dump dumps the poset in graphviz format to file fn, with the specified title.
export function (mutable po: &Poset).dot_dump(fn: string, title: string) -> Error {
    let (mutable f, err) = os::create(fn)
    if err != nil {
        return err
    }
    defer f.close()
    let mutable names = ({uint32: string})::new()
    for (id, i) in po.values {
        let mutable s = names[i]
        if s == "" {
            s = fmt::sprintf("v%d", id)
        } else {
            s += fmt::sprintf(", v%d", id)
        }
        names[i] = s
    }
    fmt::fprintf(f, "digraph poset {\n")
    fmt::fprintf(f, "\tedge [ fontsize=10 ]\n")
    for (ridx, r) in po.roots {
        fmt::fprintf(f, "\tsubgraph root%d {\n", ridx)
        po.dfs(r, false, function(i: uint32) -> boolean {
            fmt::fprintf(f, "\t\tnode%d [label=<%s <font point-size=\"6\">[%d]</font>>]\n", i, names[i], i)
            let (chl, chr) = po.children(i)
            for ch in (([PosetEdge]) { chl, chr }) {
                if ch != 0 {
                    if ch.strict() {
                        fmt::fprintf(f, "\t\tnode%d -> node%d [label=\" <\" color=\"red\"]\n", i, ch.target())
                    } else {
                        fmt::fprintf(f, "\t\tnode%d -> node%d [label=\" <=\" color=\"green\"]\n", i, ch.target())
                    }
                }
            }
            return false
        })
        fmt::fprintf(f, "\t}\n")
    }
    fmt::fprintf(f, "\tlabelloc=\"t\"\n")
    fmt::fprintf(f, "\tlabeldistance=\"3.0\"\n")
    fmt::fprintf(f, "\tlabel=%q\n", title)
    fmt::fprintf(f, "}\n")
    return nil
}

// Poset.ordered reports whether n1<n2. It returns false either when it is
// certain that n1<n2 is false, or if there is not enough information
// to tell.
// Complexity is O(n).
export function (mutable po: &Poset).ordered(n1: &Value, n2: &Value) -> boolean {
    if debug_poset {
        defer po.check_integrity()
    }
    if n1.id == n2.id {
        panic("should not call Ordered with n1==n2")
    }
    let (i1, f1) = po.lookup(n1)
    let (i2, f2) = po.lookup(n2)
    if not f1 or not f2 {
        return false
    }
    return i1 != i2 and po.reaches(i1, i2, true)
}

// Poset.ordered_or_equal reports whether n1<=n2. It returns false either when it is
// certain that n1<=n2 is false, or if there is not enough information
// to tell.
// Complexity is O(n).
export function (mutable po: &Poset).ordered_or_equal(n1: &Value, n2: &Value) -> boolean {
    if debug_poset {
        defer po.check_integrity()
    }
    if n1.id == n2.id {
        panic("should not call Ordered with n1==n2")
    }
    let (i1, f1) = po.lookup(n1)
    let (i2, f2) = po.lookup(n2)
    if not f1 or not f2 {
        return false
    }
    return i1 == i2 or po.reaches(i1, i2, false)
}

// Poset.equal reports whether n1==n2. It returns false either when it is
// certain that n1==n2 is false, or if there is not enough information
// to tell.
// Complexity is O(1).
export function (mutable po: &Poset).equal(n1: &Value, n2: &Value) -> boolean {
    if debug_poset {
        defer po.check_integrity()
    }
    if n1.id == n2.id {
        panic("should not call Equal with n1==n2")
    }
    let (i1, f1) = po.lookup(n1)
    let (i2, f2) = po.lookup(n2)
    return f1 and f2 and i1 == i2
}

// Poset.non_equal reports whether n1!=n2. It returns false either when it is
// certain that n1!=n2 is false, or if there is not enough information
// to tell.
// Complexity is O(n) (because it internally calls Ordered to see if we
// can infer n1!=n2 from n1<n2 or n2<n1).
export function (mutable po: &Poset).non_equal(n1: &Value, n2: &Value) -> boolean {
    if debug_poset {
        defer po.check_integrity()
    }
    if n1.id == n2.id {
        panic("should not call NonEqual with n1==n2")
    }
    let (i1, f1) = po.lookup(n1)
    let (i2, f2) = po.lookup(n2)
    if not f1 or not f2 {
        return false
    }
    if po.isnoneq(i1, i2) {
        return true
    }
    if po.ordered(n1, n2) or po.ordered(n2, n1) {
        return true
    }
    return false
}

// Poset.set_order_inner records that n1<n2 or n1<=n2 (depending on strict). Returns false
// if this is a contradiction.
// Implements SetOrder() and SetOrderOrEqual()
function (mutable po: &Poset).set_order_inner(n1: &Value, n2: &Value, mutable strict: boolean) -> boolean {
    let (mutable i1, f1) = po.lookup(n1)
    let (mutable i2, f2) = po.lookup(n2)
    when {
        not f1 and not f2 => {
            (i1, i2) = (po.newnode(n1), po.newnode(n2))
            po.roots = po.roots.appending(i1)
            po.upush(UNDO_NEW_ROOT, i1, 0)
            po.addchild(i1, i2, strict)
        }
        f1 and not f2 => {
            i2 = po.newnode(n2)
            po.addchild(i1, i2, strict)
        }
        not f1 and f2 => {
            i1 = po.newnode(n1)
            if po.isroot(i2) {
                po.changeroot(i2, i1)
                po.upush(UNDO_CHANGE_ROOT, i1, newedge(i2, strict))
                po.addchild(i1, i2, strict)
                return true
            }
            let r = po.findroot(i2)
            let extra = po.newnode(nil)
            po.changeroot(r, extra)
            po.upush(UNDO_CHANGE_ROOT, extra, newedge(r, false))
            po.addchild(extra, r, false)
            po.addchild(extra, i1, false)
            po.addchild(i1, i2, strict)
        }
        f1 and f2 => {
            if i1 == i2 {
                return not strict
            }
            if not strict and po.isnoneq(i1, i2) {
                strict = true
            }
            if po.reaches(i1, i2, false) {
                if strict and not po.reaches(i1, i2, true) {
                    po.addchild(i1, i2, true)
                    return true
                }
                return true
            }
            if po.reaches(i2, i1, false) {
                if strict {
                    return false
                }
                return po.collapsepath(n2, n1)
            }
            let r1 = po.findroot(i1)
            let r2 = po.findroot(i2)
            if r1 != r2 {
                po.mergeroot(r1, r2)
            }
            po.addchild(i1, i2, strict)
        }
    }
    return true
}

// Poset.set_order records that n1<n2. Returns false if this is a contradiction
// Complexity is O(1) if n2 was never seen before, or O(n) otherwise.
export function (mutable po: &Poset).set_order(n1: &Value, n2: &Value) -> boolean {
    if debug_poset {
        defer po.check_integrity()
    }
    if n1.id == n2.id {
        panic("should not call SetOrder with n1==n2")
    }
    return po.set_order_inner(n1, n2, true)
}

// Poset.set_order_or_equal records that n1<=n2. Returns false if this is a contradiction
// Complexity is O(1) if n2 was never seen before, or O(n) otherwise.
export function (mutable po: &Poset).set_order_or_equal(n1: &Value, n2: &Value) -> boolean {
    if debug_poset {
        defer po.check_integrity()
    }
    if n1.id == n2.id {
        panic("should not call SetOrder with n1==n2")
    }
    return po.set_order_inner(n1, n2, false)
}

// Poset.set_equal records that n1==n2. Returns false if this is a contradiction
// (that is, if it is already recorded that n1<n2 or n2<n1).
// Complexity is O(1) if n2 was never seen before, or O(n) otherwise.
export function (mutable po: &Poset).set_equal(n1: &Value, n2: &Value) -> boolean {
    if debug_poset {
        defer po.check_integrity()
    }
    if n1.id == n2.id {
        panic("should not call Add with n1==n2")
    }
    let (mutable i1, f1) = po.lookup(n1)
    let (i2, f2) = po.lookup(n2)
    when {
        not f1 and not f2 => {
            i1 = po.newnode(n1)
            po.roots = po.roots.appending(i1)
            po.upush(UNDO_NEW_ROOT, i1, 0)
            po.aliasnewnode(n1, n2)
        }
        f1 and not f2 => {
            po.aliasnewnode(n1, n2)
        }
        not f1 and f2 => {
            po.aliasnewnode(n2, n1)
        }
        f1 and f2 => {
            if i1 == i2 {
                return true
            }
            if po.isnoneq(i1, i2) {
                return false
            }
            if po.reaches(i1, i2, false) {
                return po.collapsepath(n1, n2)
            }
            if po.reaches(i2, i1, false) {
                return po.collapsepath(n2, n1)
            }
            let r1 = po.findroot(i1)
            let r2 = po.findroot(i2)
            if r1 != r2 {
                po.mergeroot(r1, r2)
            }
            let i2s = new_bitset((po.lastidx as integer) + 1)
            i2s.set(i2)
            po.aliasnodes(n1, i2s)
        }
    }
    return true
}

// Poset.set_non_equal records that n1!=n2. Returns false if this is a contradiction
// (that is, if it is already recorded that n1==n2).
// Complexity is O(n).
export function (mutable po: &Poset).set_non_equal(n1: &Value, n2: &Value) -> boolean {
    if debug_poset {
        defer po.check_integrity()
    }
    if n1.id == n2.id {
        panic("should not call SetNonEqual with n1==n2")
    }
    let (i1, f1) = po.lookup(n1)
    let (i2, f2) = po.lookup(n2)
    if not f1 or not f2 {
        po.setnoneq(n1, n2)
        return true
    }
    if po.isnoneq(i1, i2) {
        return true
    }
    if po.equal(n1, n2) {
        return false
    }
    po.setnoneq(n1, n2)
    if po.reaches(i1, i2, false) and not po.reaches(i1, i2, true) {
        po.addchild(i1, i2, true)
    }
    if po.reaches(i2, i1, false) and not po.reaches(i2, i1, true) {
        po.addchild(i2, i1, true)
    }
    return true
}

// Poset.checkpoint saves the current state of the DAG so that it's possible
// to later undo this state.
// Complexity is O(1).
export function (mutable po: &Poset).checkpoint() {
    po.undo_field = po.undo_field.appending(PosetUndo { typ: UNDO_CHECKPOINT })
}

// Poset.undo restores the state of the poset to the previous checkpoint.
// Complexity depends on the type of operations that were performed
// since the last checkpoint; each Set* operation creates an undo
// pass which Undo has to revert with a worst-case complexity of O(n).
export function (mutable po: &Poset).undo() {
    if po.undo_field.length() == 0 {
        panic("empty undo stack")
    }
    if debug_poset {
        defer po.check_integrity()
    }
    while po.undo_field.length() > 0 {
        let pass = po.undo_field[po.undo_field.length() - 1]
        po.undo_field = po.undo_field[..<po.undo_field.length() - 1]
        when pass.typ is {
            UNDO_CHECKPOINT => {
                return
            }
            UNDO_SET_CHL => {
                po.setchl(pass.idx, pass.edge)
            }
            UNDO_SET_CHR => {
                po.setchr(pass.idx, pass.edge)
            }
            UNDO_NON_EQUAL => {
                po.noneq[pass.id as uint32].clear(pass.idx)
            }
            UNDO_NEW_NODE => {
                if pass.idx != po.lastidx {
                    panic("invalid newnode index")
                }
                if pass.id != 0 {
                    if po.values[pass.id] != pass.idx {
                        panic("invalid newnode undo pass")
                    }
                    po.values.remove(pass.id)
                }
                po.setchl(pass.idx, 0)
                po.setchr(pass.idx, 0)
                po.nodes = po.nodes[..<pass.idx]
                po.lastidx -= 1
            }
            UNDO_ALIAS_NODE => {
                let id = pass.id
                let prev = pass.idx
                let cur = po.values[id]
                if prev == 0 {
                    po.values.remove(id)
                } else {
                    if cur == prev {
                        panic("invalid aliasnode undo pass")
                    }
                    po.values[id] = prev
                }
            }
            UNDO_NEW_ROOT => {
                let i = pass.idx
                let (l, r) = po.children(i)
                if l | r != 0 {
                    panic("non-empty root in undo newroot")
                }
                po.removeroot(i)
            }
            UNDO_CHANGE_ROOT => {
                let i = pass.idx
                let (l, r) = po.children(i)
                if l | r != 0 {
                    panic("non-empty root in undo changeroot")
                }
                po.changeroot(i, pass.edge.target())
            }
            UNDO_MERGE_ROOT => {
                let i = pass.idx
                let (l, r) = po.children(i)
                po.changeroot(i, l.target())
                po.roots = po.roots.appending(r.target())
            }
            _ => {
                panic(pass.typ)
            }
        }
    }
    if debug_poset and po.check_empty() != nil {
        panic("poset not empty at the end of undo")
    }
}
