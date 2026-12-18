// Copyright 2013 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// This file implements Scopes.

module types2

import cmd.compile.internal.syntax
import fmt
import io
import slices
import strings
import sync
import unsafe as _

// A Scope maintains a set of objects and links to its containing
// (parent) and contained (children) scopes. Objects may be inserted
// and looked up by name. The zero value for Scope is a ready-to-use
// empty scope.
export struct Scope {
    parent_field: &Scope,
    children: [&Scope],
    number: integer,
    elems: {string: Object},
    pos: syntax::Pos,
    end: syntax::Pos,
    comment_field: string,
    is_func: boolean,
}

//x:linkname new_scope cmd/compile/internal/types2.NewScope
// NewScope returns a new, empty scope contained in the given parent
// scope, if any. The comment is for debugging only.
export function new_scope(parent: &Scope, pos: syntax::Pos, end: syntax::Pos, comment: string) -> &Scope {
    let s = &Scope { parent_field: parent, children: nil, number: 0, elems: nil, pos: pos, end: end, comment_field: comment, is_func: false }
    if (parent != nil) and (parent != universe) {
        parent.children = parent.children.appending(s)
        s.number = parent.children.length()
    }
    return s
}

// Parent returns the scope's containing (parent) scope.
export function (s: &Scope).parent() -> &Scope {
    return s.parent_field
}

// Len returns the number of scope elements.
export function (s: &Scope).len() -> integer {
    return s.elems.length()
}

// Names returns the scope's element names in sorted order.
export function (s: &Scope).names() -> [string] {
    let names = ([string])::with_length(s.elems.length())
    let mutable i = 0
    for name in s.elems.keys() {
        names[i] = name
        i += 1
    }
    slices::sort(names)
    return names
}

// NumChildren returns the number of scopes nested in s.
export function (s: &Scope).num_children() -> integer {
    return s.children.length()
}

// Child returns the i'th child scope for 0 <= i < NumChildren().
export function (s: &Scope).child(i: integer) -> &Scope {
    return s.children[i]
}

// Lookup returns the object in scope s with the given name if such an
// object exists; otherwise the result is nil.
export function (s: &Scope).lookup(name: string) -> Object {
    return resolve(name, s.elems[name])
}

// lookupIgnoringCase returns the objects in scope s whose names match
// the given name ignoring case. If exported is set, only exported names
// are returned.
function (s: &Scope).lookup_ignoring_case(name: string, exported: boolean) -> [Object] {
    let mutable matches: [Object] = nil
    for n in s.names() {
        if strings::equal_fold(n, name) {
            {
                let obj = s.lookup(n)
                if obj != nil and (not exported or obj.exported()) {
                    matches = matches.appending(obj)
                }
            }
        }
    }
    return matches
}

// Insert attempts to insert an object obj into scope s.
// If s already contains an alternative object alt with
// the same name, Insert leaves s unchanged and returns alt.
// Otherwise it inserts obj, sets the object's parent scope
// if not already set, and returns nil.
export function (s: &Scope).insert(obj: Object) -> Object {
    let name = obj.name()
    {
        let alt = s.lookup(name)
        if alt != nil {
            return alt
        }
    }
    s.insert_inner(name, obj)
    if obj.parent() == nil {
        obj.set_parent(s)
    }
    return nil
}

// InsertLazy is like Insert, but allows deferring construction of the
// inserted object until it's accessed with Lookup. The Object
// returned by resolve must have the same name as given to InsertLazy.
// If s already contains an alternative object with the same name,
// InsertLazy leaves s unchanged and returns false. Otherwise it
// records the binding and returns true. The object's parent scope
// will be set to s after resolve is called.
export function (s: &Scope).insert_lazy(name: string, resolve_inner: () -> Object) -> boolean {
    if s.elems[name] != nil {
        return false
    }
    s.insert_inner(name, &LazyObject { parent_field: s, resolve: resolve_inner })
    return true
}

function (s: &Scope).insert_inner(name: string, obj: Object) {
    if s.elems == nil {
        s.elems = ({string: Object})::new()
    }
    s.elems[name] = obj
}

// WriteTo writes a string representation of the scope to w,
// with the scope elements sorted by name.
// The level of indentation is controlled by n >= 0, with
// n == 0 for no indentation.
// If recurse is set, it also writes nested (children) scopes.
export function (s: &Scope).write_to(w: io::Writer, n: integer, recurse: boolean) {
    const IND = ".  "
    let indn = strings::repeat(IND, n)
    fmt::fprintf(w, "%s%s scope %p {\n", indn, s.comment_field, s)
    let indn1 = indn + IND
    for name in s.names() {
        fmt::fprintf(w, "%s%s\n", indn1, s.lookup(name))
    }
    if recurse {
        for s_inner in s.children {
            s_inner.write_to(w, n + 1, recurse)
        }
    }
    fmt::fprintf(w, "%s}\n", indn)
}

// String returns a string representation of the scope, for debugging.
export function (s: &Scope).string() -> string {
    let buf: strings::Builder = strings::Builder {}
    s.write_to(&buf, 0, false)
    return buf.string()
}

// A lazyObject represents an imported Object that has not been fully
// resolved yet by its importer.
struct LazyObject {
    parent_field: &Scope,
    resolve: () -> Object,
    obj: Object,
    once: sync::Once,
}

// resolve returns the Object represented by obj, resolving lazy
// objects as appropriate.
function resolve(name: string, mutable obj: Object) -> Object {
    {
        let (lazy, ok) = try_as<&LazyObject>(obj)
        if ok {
            lazy.once.do(function() {
                let obj_inner = lazy.resolve()
                {
                    let (_, ok_inner) = try_as<&LazyObject>(obj_inner)
                    if ok_inner {
                        panic("recursive lazy object")
                    }
                }
                if obj_inner.name() != name {
                    panic("lazy object has unexpected name")
                }
                if obj_inner.parent() == nil {
                    obj_inner.set_parent(lazy.parent_field)
                }
                lazy.obj = obj_inner
            })
            obj = lazy.obj
        }
    }
    return obj
}

// stub implementations so *lazyObject implements Object and we can
// store them directly into Scope.elems.
export function (self_recv: &LazyObject).parent() -> &Scope {
    panic("unreachable")
}

export function (self_recv: &LazyObject).pos() -> syntax::Pos {
    panic("unreachable")
}

export function (self_recv: &LazyObject).pkg() -> &Package {
    panic("unreachable")
}

export function (self_recv: &LazyObject).name() -> string {
    panic("unreachable")
}

export function (self_recv: &LazyObject).type() -> Type {
    panic("unreachable")
}

export function (self_recv: &LazyObject).exported() -> boolean {
    panic("unreachable")
}

export function (self_recv: &LazyObject).set_exported(_: boolean) {
    panic("unreachable")
}

export function (self_recv: &LazyObject).set_export_flag(_: uint8) {
    panic("unreachable")
}

export function (self_recv: &LazyObject).id() -> string {
    panic("unreachable")
}

export function (self_recv: &LazyObject).string() -> string {
    panic("unreachable")
}

function (self_recv: &LazyObject).order() -> uint32 {
    panic("unreachable")
}

function (self_recv: &LazyObject).set_type(_: Type) {
    panic("unreachable")
}

function (self_recv: &LazyObject).set_order(_: uint32) {
    panic("unreachable")
}

function (self_recv: &LazyObject).set_parent(_: &Scope) {
    panic("unreachable")
}

function (self_recv: &LazyObject).same_id(_: &Package, _: string, _: boolean) -> boolean {
    panic("unreachable")
}

function (self_recv: &LazyObject).scope_pos() -> syntax::Pos {
    panic("unreachable")
}

function (self_recv: &LazyObject).set_scope_pos(_: syntax::Pos) {
    panic("unreachable")
}
