// Copyright 2017 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module astutil

import fmt
import x.ast
import reflect
import sort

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
export function apply(root: ast::Node, pre: ApplyFunc, post: ApplyFunc) -> ast::Node {
    let mutable result: ast::Node = nil
    function() {
        let parent = &struct { export ast::Node } { Node: root }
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
//	p.f            == c.Node()  if c.Index() <  0
//	p.f[c.Index()] == c.Node()  if c.Index() >= 0
//
// The methods Replace, Delete, InsertBefore, and InsertAfter
// can be used to change the AST without disrupting Apply.
//
// This type is not to be confused with [inspector.Cursor] from
// package [golang.org/x/tools/go/ast/inspector], which provides
// stateless navigation of immutable syntax trees.
export struct Cursor {
    parent_field: ast::Node,
    name_field: string,
    iter: &Iterator,
    node_field: ast::Node,
}

// Node returns the current Node.
export function (c: &Cursor).node() -> ast::Node {
    return c.node_field
}

// Parent returns the parent of the current Node.
export function (c: &Cursor).parent() -> ast::Node {
    return c.parent_field
}

// Name returns the name of the parent Node field that contains the current Node.
// If the parent is a *ast.Package and the current Node is a *ast.File, Name returns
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

// go_field_name maps a Go AST field name to its translated X field name.
function go_field_name(name: string) -> string {
    if name == "TypeParams" {
        return "type_params"
    }
    if name.length() == 0 {
        return name
    }
    return fmt::sprintf("%c%s", name[0] + ('a' - 'A'), name[1..])
}

function parent_field_by_name(v: reflect::Value, name: string) -> reflect::Value {
    let xname = go_field_name(name)
    let f = v.field_by_name(xname)
    if f.is_valid() {
        return f
    }
    return v.field_by_name(name)
}

// field returns the current node's parent field value.
function (c: &Cursor).field() -> reflect::Value {
    return parent_field_by_name(reflect::indirect(reflect::value_of(c.parent_field)), c.name_field)
}

// Replace replaces the current Node with n.
// The replacement node is not walked by Apply.
export function (c: &Cursor).replace(n: ast::Node) {
    {
        let (_, ok) = try_as<&ast::File>(c.node_field)
        if ok {
            let (file, ok_1) = try_as<&ast::File>(n)
            if not ok_1 {
                panic("attempt to replace *ast.File with non-*ast.File")
            }
            assert_as<&ast::Package>(c.parent_field).files[c.name_field] = file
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
        let (_, ok) = try_as<&ast::File>(c.node_field)
        if ok {
            assert_as<&ast::Package>(c.parent_field).files.remove(c.name_field)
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
export function (mutable c: &Cursor).insert_after(n: ast::Node) {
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
export function (mutable c: &Cursor).insert_before(n: ast::Node) {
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

function (mutable a: &Application).apply(parent: ast::Node, name: string, iter: &Iterator, mutable n: ast::Node) {
    {
        let v = reflect::value_of(n)
        if (v.kind() == reflect::POINTER) and v.is_nil() {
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
        &ast::Comment => {
        }
        &ast::CommentGroup as n_1 => {
            if n_1 != nil {
                a.apply_list(n_1, "List")
            }
        }
        &ast::Field as n_1 => {
            a.apply(n_1, "Doc", nil, n_1.doc)
            a.apply_list(n_1, "Names")
            a.apply(n_1, "Type", nil, n_1.type)
            a.apply(n_1, "Tag", nil, n_1.tag)
            a.apply(n_1, "Comment", nil, n_1.comment)
        }
        &ast::FieldList as n_1 => {
            a.apply_list(n_1, "List")
        }
        &ast::BadExpr | &ast::Ident | &ast::BasicLit => {
        }
        &ast::Ellipsis as n_1 => {
            a.apply(n_1, "Elt", nil, n_1.elt)
        }
        &ast::FuncLit as n_1 => {
            a.apply(n_1, "Type", nil, n_1.type)
            a.apply(n_1, "Body", nil, n_1.body)
        }
        &ast::CompositeLit as n_1 => {
            a.apply(n_1, "Type", nil, n_1.type)
            a.apply_list(n_1, "Elts")
        }
        &ast::ParenExpr as n_1 => {
            a.apply(n_1, "X", nil, n_1.x)
        }
        &ast::SelectorExpr as n_1 => {
            a.apply(n_1, "X", nil, n_1.x)
            a.apply(n_1, "Sel", nil, n_1.sel)
        }
        &ast::IndexExpr as n_1 => {
            a.apply(n_1, "X", nil, n_1.x)
            a.apply(n_1, "Index", nil, n_1.index)
        }
        &ast::IndexListExpr as n_1 => {
            a.apply(n_1, "X", nil, n_1.x)
            a.apply_list(n_1, "Indices")
        }
        &ast::SliceExpr as n_1 => {
            a.apply(n_1, "X", nil, n_1.x)
            a.apply(n_1, "Low", nil, n_1.low)
            a.apply(n_1, "High", nil, n_1.high)
            a.apply(n_1, "Max", nil, n_1.max)
        }
        &ast::TypeAssertExpr as n_1 => {
            a.apply(n_1, "X", nil, n_1.x)
            a.apply(n_1, "Type", nil, n_1.type)
        }
        &ast::CallExpr as n_1 => {
            a.apply(n_1, "Fun", nil, n_1.fun)
            a.apply_list(n_1, "Args")
        }
        &ast::StarExpr as n_1 => {
            a.apply(n_1, "X", nil, n_1.x)
        }
        &ast::UnaryExpr as n_1 => {
            a.apply(n_1, "X", nil, n_1.x)
        }
        &ast::BinaryExpr as n_1 => {
            a.apply(n_1, "X", nil, n_1.x)
            a.apply(n_1, "Y", nil, n_1.y)
        }
        &ast::KeyValueExpr as n_1 => {
            a.apply(n_1, "Key", nil, n_1.key)
            a.apply(n_1, "Value", nil, n_1.value)
        }
        &ast::ArrayType as n_1 => {
            a.apply(n_1, "Len", nil, n_1.len)
            a.apply(n_1, "Elt", nil, n_1.elt)
        }
        &ast::StructType as n_1 => {
            a.apply(n_1, "Fields", nil, n_1.fields)
        }
        &ast::FuncType as n_1 => {
            {
                let tparams = n_1.type_params
                if tparams != nil {
                    a.apply(n_1, "TypeParams", nil, tparams)
                }
            }
            a.apply(n_1, "Params", nil, n_1.params)
            a.apply(n_1, "Results", nil, n_1.results)
        }
        &ast::InterfaceType as n_1 => {
            a.apply(n_1, "Methods", nil, n_1.methods)
        }
        &ast::MapType as n_1 => {
            a.apply(n_1, "Key", nil, n_1.key)
            a.apply(n_1, "Value", nil, n_1.value)
        }
        &ast::ChanType as n_1 => {
            a.apply(n_1, "Value", nil, n_1.value)
        }
        &ast::BadStmt => {
        }
        &ast::DeclStmt as n_1 => {
            a.apply(n_1, "Decl", nil, n_1.decl)
        }
        &ast::EmptyStmt => {
        }
        &ast::LabeledStmt as n_1 => {
            a.apply(n_1, "Label", nil, n_1.label)
            a.apply(n_1, "Stmt", nil, n_1.stmt)
        }
        &ast::ExprStmt as n_1 => {
            a.apply(n_1, "X", nil, n_1.x)
        }
        &ast::SendStmt as n_1 => {
            a.apply(n_1, "Chan", nil, n_1.chan)
            a.apply(n_1, "Value", nil, n_1.value)
        }
        &ast::IncDecStmt as n_1 => {
            a.apply(n_1, "X", nil, n_1.x)
        }
        &ast::AssignStmt as n_1 => {
            a.apply_list(n_1, "Lhs")
            a.apply_list(n_1, "Rhs")
        }
        &ast::GoStmt as n_1 => {
            a.apply(n_1, "Call", nil, n_1.call)
        }
        &ast::DeferStmt as n_1 => {
            a.apply(n_1, "Call", nil, n_1.call)
        }
        &ast::ReturnStmt as n_1 => {
            a.apply_list(n_1, "Results")
        }
        &ast::BranchStmt as n_1 => {
            a.apply(n_1, "Label", nil, n_1.label)
        }
        &ast::BlockStmt as n_1 => {
            a.apply_list(n_1, "List")
        }
        &ast::IfStmt as n_1 => {
            a.apply(n_1, "Init", nil, n_1.init)
            a.apply(n_1, "Cond", nil, n_1.cond)
            a.apply(n_1, "Body", nil, n_1.body)
            a.apply(n_1, "Else", nil, n_1.else)
        }
        &ast::CaseClause as n_1 => {
            a.apply_list(n_1, "List")
            a.apply_list(n_1, "Body")
        }
        &ast::SwitchStmt as n_1 => {
            a.apply(n_1, "Init", nil, n_1.init)
            a.apply(n_1, "Tag", nil, n_1.tag)
            a.apply(n_1, "Body", nil, n_1.body)
        }
        &ast::TypeSwitchStmt as n_1 => {
            a.apply(n_1, "Init", nil, n_1.init)
            a.apply(n_1, "Assign", nil, n_1.assign)
            a.apply(n_1, "Body", nil, n_1.body)
        }
        &ast::CommClause as n_1 => {
            a.apply(n_1, "Comm", nil, n_1.comm)
            a.apply_list(n_1, "Body")
        }
        &ast::SelectStmt as n_1 => {
            a.apply(n_1, "Body", nil, n_1.body)
        }
        &ast::ForStmt as n_1 => {
            a.apply(n_1, "Init", nil, n_1.init)
            a.apply(n_1, "Cond", nil, n_1.cond)
            a.apply(n_1, "Post", nil, n_1.post)
            a.apply(n_1, "Body", nil, n_1.body)
        }
        &ast::RangeStmt as n_1 => {
            a.apply(n_1, "Key", nil, n_1.key)
            a.apply(n_1, "Value", nil, n_1.value)
            a.apply(n_1, "X", nil, n_1.x)
            a.apply(n_1, "Body", nil, n_1.body)
        }
        &ast::ImportSpec as n_1 => {
            a.apply(n_1, "Doc", nil, n_1.doc)
            a.apply(n_1, "Name", nil, n_1.name)
            a.apply(n_1, "Path", nil, n_1.path)
            a.apply(n_1, "Comment", nil, n_1.comment)
        }
        &ast::ValueSpec as n_1 => {
            a.apply(n_1, "Doc", nil, n_1.doc)
            a.apply_list(n_1, "Names")
            a.apply(n_1, "Type", nil, n_1.type)
            a.apply_list(n_1, "Values")
            a.apply(n_1, "Comment", nil, n_1.comment)
        }
        &ast::TypeSpec as n_1 => {
            a.apply(n_1, "Doc", nil, n_1.doc)
            a.apply(n_1, "Name", nil, n_1.name)
            {
                let tparams_1 = n_1.type_params
                if tparams_1 != nil {
                    a.apply(n_1, "TypeParams", nil, tparams_1)
                }
            }
            a.apply(n_1, "Type", nil, n_1.type)
            a.apply(n_1, "Comment", nil, n_1.comment)
        }
        &ast::BadDecl => {
        }
        &ast::GenDecl as n_1 => {
            a.apply(n_1, "Doc", nil, n_1.doc)
            a.apply_list(n_1, "Specs")
        }
        &ast::FuncDecl as n_1 => {
            a.apply(n_1, "Doc", nil, n_1.doc)
            a.apply(n_1, "Recv", nil, n_1.recv)
            a.apply(n_1, "Name", nil, n_1.name)
            a.apply(n_1, "Type", nil, n_1.type)
            a.apply(n_1, "Body", nil, n_1.body)
        }
        &ast::File as n_1 => {
            a.apply(n_1, "Doc", nil, n_1.doc)
            a.apply(n_1, "Name", nil, n_1.name)
            a.apply_list(n_1, "Decls")
        }
        &ast::Package as n_1 => {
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

function (mutable a: &Application).apply_list(parent: ast::Node, name: string) {
    let saved = a.iter
    a.iter.index = 0
    loop {
        let v = parent_field_by_name(reflect::indirect(reflect::value_of(parent)), name)
        if a.iter.index >= v.len() {
            break
        }
        let mutable x: ast::Node = nil
        {
            let e = v.index(a.iter.index)
            if e.is_valid() {
                x = assert_as<ast::Node>(e.interface())
            }
        }
        a.iter.step = 1
        a.apply(parent, name, &a.iter, x)
        a.iter.index += a.iter.step
    }
    a.iter = saved
}
