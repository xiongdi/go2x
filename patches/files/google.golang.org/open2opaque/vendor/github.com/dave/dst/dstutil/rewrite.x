// Copyright 2017 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module dstutil

import fmt
import reflect
import sort
import strings
import "github.com/dave/dst"

// An ApplyFunc is invoked by Apply for each node n, even if n is nil,
// before and/or after the node's children, using a Cursor describing
// the current node and providing operations on it.
//
// The return value of ApplyFunc controls the syntax tree traversal.
// See Apply for details.
export type ApplyFunc = (&Cursor) -> boolean

// Apply traverses a syntax tree recursively, starting with root,
// and calling pre and post for each node as described below.
// Apply returns the syntax tree, possibly modified.
//
// If pre is not nil, it is called for each node before the node's
// children are traversed (pre-order). If pre returns false, no
// children are traversed, and post is not called for that node.
//
// If post is not nil, and a prior call of pre didn't return false,
// post is called for each node after its children are traversed
// (post-order). If post returns false, traversal is terminated and
// Apply returns immediately.
//
// Only fields that refer to AST nodes are considered children;
// i.e., token.Pos, Scopes, Objects, and fields of basic types
// (strings, etc.) are ignored.
//
// Children are traversed in the order in which they appear in the
// respective node's struct definition. A package's files are
// traversed in the filenames' alphabetical order.
//
export function apply(root: dst::Node, pre: ApplyFunc, post: ApplyFunc) -> dst::Node {
    let mutable result: dst::Node = nil
    function() {
        let parent = &struct { export dst::Node } { Node: root }
        defer function() {
            {
                let r = recover()
                if (r != nil) and (r != abort) {
                    panic(r)
                }
            }
            result = parent.Node
        }()
        let a = &Application { pre: pre, post: post }
        a.apply(parent, "Node", nil, root)
        return
    }()
    return result
}

let abort = new(integer)

// A Cursor describes a node encountered during Apply.
// Information about the node and its parent is available
// from the Node, Parent, Name, and Index methods.
//
// If p is a variable of type and value of the current parent node
// c.Parent(), and f is the field identifier with name c.Name(),
// the following invariants hold:
//
//   p.f            == c.Node()  if c.Index() <  0
//   p.f[c.Index()] == c.Node()  if c.Index() >= 0
//
// The methods Replace, Delete, InsertBefore, and InsertAfter
// can be used to change the AST without disrupting Apply.
export struct Cursor {
    parent_field: dst::Node,
    name_field: string,
    iter: &Iterator,
    node_field: dst::Node,
}

// Node returns the current Node.
export function (c: &Cursor).node() -> dst::Node {
    return c.node_field
}

// Parent returns the parent of the current Node.
export function (c: &Cursor).parent() -> dst::Node {
    return c.parent_field
}

// Name returns the name of the parent Node field that contains the current Node.
// If the parent is a *dst.Package and the current Node is a *dst.File, Name returns
// the filename for the current Node.
export function (c: &Cursor).name() -> string {
    return c.name_field
}

// Index reports the index >= 0 of the current Node in the slice of Nodes that
// contains it, or a value < 0 if the current Node is not part of a slice.
// The index of the current node changes if InsertBefore is called while
// processing the current node.
export function (c: &Cursor).index() -> integer {
    if c.iter != nil {
        return c.iter.index
    }
    return -1
}

// field returns the current node's parent field value.
function field_name(name: string) -> string {
    if name == "TypeParams" {
        return "type_params"
    }
    return strings::to_lower(name)
}

function (c: &Cursor).field() -> reflect::Value {
    return reflect::indirect(reflect::value_of(c.parent_field)).field_by_name(field_name(c.name_field))
}

// Replace replaces the current Node with n.
// The replacement node is not walked by Apply.
export function (c: &Cursor).replace(n: dst::Node) {
    {
        let (_, ok) = try_as<&dst::File>(c.node_field)
        if ok {
            let (file, ok_1) = try_as<&dst::File>(n)
            if not ok_1 {
                panic("attempt to replace *dst.File with non-*dst.File")
            }
            assert_as<&dst::Package>(c.parent_field).files[c.name_field] = file
            return
        }
    }
    let mutable v = c.field()
    {
        let i = c.index()
        if i >= 0 {
            v = v.index(i)
        }
    }
    v.set(reflect::value_of(n))
}

// Delete deletes the current Node from its containing slice.
// If the current Node is not part of a slice, Delete panics.
// As a special case, if the current node is a package file,
// Delete removes it from the package's Files map.
export function (mutable c: &Cursor).delete() {
    {
        let (_, ok) = try_as<&dst::File>(c.node_field)
        if ok {
            assert_as<&dst::Package>(c.parent_field).files.remove(c.name_field)
            return
        }
    }
    let i = c.index()
    if i < 0 {
        panic("Delete node not contained in slice")
    }
    let v = c.field()
    let l = v.len()
    reflect::copy(v.slice(i, l), v.slice(i + 1, l))
    v.index(l - 1).set(reflect::zero(v.type().elem()))
    v.set_len(l - 1)
    c.iter.step -= 1
}

// InsertAfter inserts n after the current Node in its containing slice.
// If the current Node is not part of a slice, InsertAfter panics.
// Apply does not walk n.
export function (mutable c: &Cursor).insert_after(n: dst::Node) {
    let i = c.index()
    if i < 0 {
        panic("InsertAfter node not contained in slice")
    }
    let v = c.field()
    v.set(reflect::append(v, reflect::zero(v.type().elem())))
    let l = v.len()
    reflect::copy(v.slice(i + 2, l), v.slice(i + 1, l))
    v.index(i + 1).set(reflect::value_of(n))
    c.iter.step += 1
}

// InsertBefore inserts n before the current Node in its containing slice.
// If the current Node is not part of a slice, InsertBefore panics.
// Apply will not walk n.
export function (mutable c: &Cursor).insert_before(n: dst::Node) {
    let i = c.index()
    if i < 0 {
        panic("InsertBefore node not contained in slice")
    }
    let v = c.field()
    v.set(reflect::append(v, reflect::zero(v.type().elem())))
    let l = v.len()
    reflect::copy(v.slice(i + 1, l), v.slice(i, l))
    v.index(i).set(reflect::value_of(n))
    c.iter.index += 1
}

// application carries all the shared data so we can pass it around cheaply.
struct Application {
    pre: ApplyFunc,
    post: ApplyFunc,
    cursor: Cursor,
    iter: Iterator,
}

function (mutable a: &Application).apply(parent: dst::Node, name: string, iter: &Iterator, mutable n: dst::Node) {
    {
        let v = reflect::value_of(n)
        if (v.kind() == reflect::PTR) and v.is_nil() {
            n = nil
        }
    }
    let saved = a.cursor
    a.cursor.parent_field = parent
    a.cursor.name_field = name
    a.cursor.iter = iter
    a.cursor.node_field = n
    if (a.pre != nil) and not a.pre(&a.cursor) {
        a.cursor = saved
        return
    }
    when n is {
        nil => {
        }
        &dst::Field as n_1 => {
            a.apply_list(n_1, "Names")
            a.apply(n_1, "Type", nil, n_1.type)
            a.apply(n_1, "Tag", nil, n_1.tag)
        }
        &dst::FieldList as n_1 => {
            a.apply_list(n_1, "List")
        }
        &dst::BadExpr | &dst::Ident | &dst::BasicLit => {
        }
        &dst::Ellipsis as n_1 => {
            a.apply(n_1, "Elt", nil, n_1.elt)
        }
        &dst::FuncLit as n_1 => {
            a.apply(n_1, "Type", nil, n_1.type)
            a.apply(n_1, "Body", nil, n_1.body)
        }
        &dst::CompositeLit as n_1 => {
            a.apply(n_1, "Type", nil, n_1.type)
            a.apply_list(n_1, "Elts")
        }
        &dst::ParenExpr as n_1 => {
            a.apply(n_1, "X", nil, n_1.x)
        }
        &dst::SelectorExpr as n_1 => {
            a.apply(n_1, "X", nil, n_1.x)
            a.apply(n_1, "Sel", nil, n_1.sel)
        }
        &dst::IndexExpr as n_1 => {
            a.apply(n_1, "X", nil, n_1.x)
            a.apply(n_1, "Index", nil, n_1.index)
        }
        &dst::IndexListExpr as n_1 => {
            a.apply(n_1, "X", nil, n_1.x)
            a.apply_list(n_1, "Indices")
        }
        &dst::SliceExpr as n_1 => {
            a.apply(n_1, "X", nil, n_1.x)
            a.apply(n_1, "Low", nil, n_1.low)
            a.apply(n_1, "High", nil, n_1.high)
            a.apply(n_1, "Max", nil, n_1.max)
        }
        &dst::TypeAssertExpr as n_1 => {
            a.apply(n_1, "X", nil, n_1.x)
            a.apply(n_1, "Type", nil, n_1.type)
        }
        &dst::CallExpr as n_1 => {
            a.apply(n_1, "Fun", nil, n_1.fun)
            a.apply_list(n_1, "Args")
        }
        &dst::StarExpr as n_1 => {
            a.apply(n_1, "X", nil, n_1.x)
        }
        &dst::UnaryExpr as n_1 => {
            a.apply(n_1, "X", nil, n_1.x)
        }
        &dst::BinaryExpr as n_1 => {
            a.apply(n_1, "X", nil, n_1.x)
            a.apply(n_1, "Y", nil, n_1.y)
        }
        &dst::KeyValueExpr as n_1 => {
            a.apply(n_1, "Key", nil, n_1.key)
            a.apply(n_1, "Value", nil, n_1.value)
        }
        &dst::ArrayType as n_1 => {
            a.apply(n_1, "Len", nil, n_1.len)
            a.apply(n_1, "Elt", nil, n_1.elt)
        }
        &dst::StructType as n_1 => {
            a.apply(n_1, "Fields", nil, n_1.fields)
        }
        &dst::FuncType as n_1 => {
            a.apply(n_1, "TypeParams", nil, n_1.type_params)
            a.apply(n_1, "Params", nil, n_1.params)
            a.apply(n_1, "Results", nil, n_1.results)
        }
        &dst::InterfaceType as n_1 => {
            a.apply(n_1, "Methods", nil, n_1.methods)
        }
        &dst::MapType as n_1 => {
            a.apply(n_1, "Key", nil, n_1.key)
            a.apply(n_1, "Value", nil, n_1.value)
        }
        &dst::ChanType as n_1 => {
            a.apply(n_1, "Value", nil, n_1.value)
        }
        &dst::BadStmt => {
        }
        &dst::DeclStmt as n_1 => {
            a.apply(n_1, "Decl", nil, n_1.decl)
        }
        &dst::EmptyStmt => {
        }
        &dst::LabeledStmt as n_1 => {
            a.apply(n_1, "Label", nil, n_1.label)
            a.apply(n_1, "Stmt", nil, n_1.stmt)
        }
        &dst::ExprStmt as n_1 => {
            a.apply(n_1, "X", nil, n_1.x)
        }
        &dst::SendStmt as n_1 => {
            a.apply(n_1, "Chan", nil, n_1.chan)
            a.apply(n_1, "Value", nil, n_1.value)
        }
        &dst::IncDecStmt as n_1 => {
            a.apply(n_1, "X", nil, n_1.x)
        }
        &dst::AssignStmt as n_1 => {
            a.apply_list(n_1, "Lhs")
            a.apply_list(n_1, "Rhs")
        }
        &dst::GoStmt as n_1 => {
            a.apply(n_1, "Call", nil, n_1.call)
        }
        &dst::DeferStmt as n_1 => {
            a.apply(n_1, "Call", nil, n_1.call)
        }
        &dst::ReturnStmt as n_1 => {
            a.apply_list(n_1, "Results")
        }
        &dst::BranchStmt as n_1 => {
            a.apply(n_1, "Label", nil, n_1.label)
        }
        &dst::BlockStmt as n_1 => {
            a.apply_list(n_1, "List")
        }
        &dst::IfStmt as n_1 => {
            a.apply(n_1, "Init", nil, n_1.init)
            a.apply(n_1, "Cond", nil, n_1.cond)
            a.apply(n_1, "Body", nil, n_1.body)
            a.apply(n_1, "Else", nil, n_1.else)
        }
        &dst::CaseClause as n_1 => {
            a.apply_list(n_1, "List")
            a.apply_list(n_1, "Body")
        }
        &dst::SwitchStmt as n_1 => {
            a.apply(n_1, "Init", nil, n_1.init)
            a.apply(n_1, "Tag", nil, n_1.tag)
            a.apply(n_1, "Body", nil, n_1.body)
        }
        &dst::TypeSwitchStmt as n_1 => {
            a.apply(n_1, "Init", nil, n_1.init)
            a.apply(n_1, "Assign", nil, n_1.assign)
            a.apply(n_1, "Body", nil, n_1.body)
        }
        &dst::CommClause as n_1 => {
            a.apply(n_1, "Comm", nil, n_1.comm)
            a.apply_list(n_1, "Body")
        }
        &dst::SelectStmt as n_1 => {
            a.apply(n_1, "Body", nil, n_1.body)
        }
        &dst::ForStmt as n_1 => {
            a.apply(n_1, "Init", nil, n_1.init)
            a.apply(n_1, "Cond", nil, n_1.cond)
            a.apply(n_1, "Post", nil, n_1.post)
            a.apply(n_1, "Body", nil, n_1.body)
        }
        &dst::RangeStmt as n_1 => {
            a.apply(n_1, "Key", nil, n_1.key)
            a.apply(n_1, "Value", nil, n_1.value)
            a.apply(n_1, "X", nil, n_1.x)
            a.apply(n_1, "Body", nil, n_1.body)
        }
        &dst::ImportSpec as n_1 => {
            a.apply(n_1, "Name", nil, n_1.name)
            a.apply(n_1, "Path", nil, n_1.path)
        }
        &dst::ValueSpec as n_1 => {
            a.apply_list(n_1, "Names")
            a.apply(n_1, "Type", nil, n_1.type)
            a.apply_list(n_1, "Values")
        }
        &dst::TypeSpec as n_1 => {
            a.apply(n_1, "Name", nil, n_1.name)
            a.apply(n_1, "TypeParams", nil, n_1.type_params)
            a.apply(n_1, "Type", nil, n_1.type)
        }
        &dst::BadDecl => {
        }
        &dst::GenDecl as n_1 => {
            a.apply_list(n_1, "Specs")
        }
        &dst::FuncDecl as n_1 => {
            a.apply(n_1, "Recv", nil, n_1.recv)
            a.apply(n_1, "Name", nil, n_1.name)
            a.apply(n_1, "Type", nil, n_1.type)
            a.apply(n_1, "Body", nil, n_1.body)
        }
        &dst::File as n_1 => {
            a.apply(n_1, "Name", nil, n_1.name)
            a.apply_list(n_1, "Decls")
        }
        &dst::Package as n_1 => {
            let mutable names: [string] = nil
            for (name_1, _) in n_1.files {
                names = names.appending(name_1)
            }
            sort::strings(names)
            for name_2 in names {
                a.apply(n_1, name_2, nil, n_1.files[name_2])
            }
        }
        _ => {
            let mutable n_1 = n
            panic(fmt::sprintf("Apply: unexpected node type %T", n_1))
        }
    }
    if (a.post != nil) and not a.post(&a.cursor) {
        panic(abort)
    }
    a.cursor = saved
}

// An iterator controls iteration over a slice of nodes.
struct Iterator {
    index: integer,
    step: integer,
}

function (mutable a: &Application).apply_list(parent: dst::Node, name: string) {
    let saved = a.iter
    a.iter.index = 0
    loop {
        let v = reflect::indirect(reflect::value_of(parent)).field_by_name(field_name(name))
        if a.iter.index >= v.len() {
            break
        }
        let mutable x: dst::Node = nil
        {
            let e = v.index(a.iter.index)
            if e.is_valid() {
                x = assert_as<dst::Node>(e.interface())
            }
        }
        a.iter.step = 1
        a.apply(parent, name, &a.iter, x)
        a.iter.index += a.iter.step
    }
    a.iter = saved
}
