// Copyright 2013 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// This file implements method sets.

module types

import fmt
import sort
import strings
import unsafe as _

// A MethodSet is an ordered set of concrete or abstract (interface) methods;
// a method is a [MethodVal] selection, and they are ordered by ascending m.Obj().Id().
// The zero value for a MethodSet is a ready-to-use empty method set.
export struct MethodSet {
    list: [&Selection],
}

export function (s: &MethodSet).string() -> string {
    if s.len() == 0 {
        return "MethodSet {}"
    }
    let buf: strings::Builder = strings::Builder {}
    fmt::fprintln(&buf, "MethodSet {")
    for f in s.list {
        fmt::fprintf(&buf, "\t%s\n", f)
    }
    fmt::fprintln(&buf, "}")
    return buf.string()
}

// Len returns the number of methods in s.
export function (s: &MethodSet).len() -> integer {
    return s.list.length()
}

// At returns the i'th method in s for 0 <= i < s.Len().
export function (s: &MethodSet).at(i: integer) -> &Selection {
    return s.list[i]
}

// Lookup returns the method with matching package and name, or nil if not found.
export function (s: &MethodSet).lookup(pkg: &Package, name: string) -> &Selection {
    if s.len() == 0 {
        return nil
    }
    let key = id(pkg, name)
    let i_inner = sort::search(s.list.length(), function(i: integer) -> boolean {
        let m = s.list[i]
        return m.obj_field.id() >= key
    })
    if i_inner < s.list.length() {
        let m_inner = s.list[i_inner]
        if m_inner.obj_field.id() == key {
            return m_inner
        }
    }
    // X explicit export states allow lowercase exported methods whose id is the bare name.
    for m in s.list {
        let obj = m.obj_field
        if obj.name() == name {
            if obj.exported() or same_pkg(obj.pkg(), pkg) {
                return m
            }
        }
    }
    return nil
}

//x:linkname empty_method_set go/types.emptyMethodSet
// Shared empty method set.
let mutable empty_method_set: MethodSet

//x:linkname new_method_set go/types.NewMethodSet
// NewMethodSet returns the method set for the given type T.
// It always returns a non-nil method set, even if it is empty.
export function new_method_set(t: Type) -> &MethodSet {
    {
        let t_inner = as_named(t)
        if (t_inner != nil) and is_pointer(t_inner) {
            return &empty_method_set
        }
    }
    let mutable base: MethodSet_inner = nil
    let (typ_inner, is_ptr) = deref(t)
    if is_ptr and is_interface(typ_inner) {
        return &empty_method_set
    }
    let mutable current = [EmbeddedType] { EmbeddedType { typ: typ_inner, index: nil, indirect: is_ptr, multiples: false } }
    let seen: InstanceLookup = InstanceLookup {}
    while current.length() > 0 {
        let mutable next: [EmbeddedType] = nil
        let mutable fset: {string: boolean} = nil
        let mutable mset: MethodSet_inner = nil
        for e in current {
            let typ_inner_2 = e.typ
            {
                let named = as_named(typ_inner_2)
                if named != nil {
                    {
                        let alt = seen.lookup(named)
                        if alt != nil {
                            continue
                        }
                    }
                    seen.add(named)
                    {
                        let mutable i = 0
                        while i < named.num_methods() {
                            mset = mset.add_one(named.method(i), concat(e.index, i), e.indirect, e.multiples)
                            i += 1
                        }
                    }
                }
            }
            when typ_inner_2.underlying() is type {
                &Struct as t_inner_2 => {
                    for (i_inner, f) in t_inner_2.fields_field {
                        if fset == nil {
                            fset = {string: boolean}::new()
                        }
                        fset[f.id()] = true
                        if f.embedded_field {
                            let (typ_inner_3, is_ptr_inner) = deref(f.object.typ)
                            next = next.appending(EmbeddedType { typ: typ_inner_3, index: concat(e.index, i_inner), indirect: e.indirect or is_ptr_inner, multiples: e.multiples })
                        }
                    }
                }
                &Interface as t_inner_2 => {
                    mset = mset.add(t_inner_2.type_set().methods, e.index, true, e.multiples)
                }
            }
        }
        for (k, m) in mset {
            {
                let (_, found) = base[k]
                if not found {
                    if fset[k] {
                        m = nil
                    }
                    if base == nil {
                        base = MethodSet_inner::new()
                    }
                    base[k] = m
                }
            }
        }
        for k_inner in fset.keys() {
            {
                let (_, found_inner) = base[k_inner]
                if not found_inner {
                    if base == nil {
                        base = MethodSet_inner::new()
                    }
                    base[k_inner] = nil
                }
            }
        }
        current = consolidate_multiples(next)
    }
    if base.length() == 0 {
        return &empty_method_set
    }
    let mutable list: [&Selection] = nil
    for m_inner in base.values() {
        if m_inner != nil {
            m_inner.recv_field = t
            list = list.appending(m_inner)
        }
    }
    sort::slice(list, function(i_inner_2: integer, j: integer) -> boolean {
        return list[i_inner_2].obj_field.id() < list[j].obj_field.id()
    })
    return &MethodSet { list: list }
}

// A methodSet is a set of methods and name collisions.
// A collision indicates that multiple methods with the
// same unique id, or a field with that id appeared.
newtype MethodSet_inner = {string: &Selection}

// Add adds all functions in list to the method set s.
// If multiples is set, every function in list appears multiple times
// and is treated as a collision.
function (mutable s: MethodSet_inner).add(list: [&Func], index: [integer], indirect: boolean, multiples: boolean) -> MethodSet_inner {
    if list.length() == 0 {
        return s
    }
    for (i, f) in list {
        s = s.add_one(f, concat(index, i), indirect, multiples)
    }
    return s
}

function (mutable s: MethodSet_inner).add_one(f: &Func, index: [integer], indirect: boolean, multiples: boolean) -> MethodSet_inner {
    if s == nil {
        s = MethodSet_inner::new()
    }
    let key = f.id()
    if not multiples {
        {
            let (_, found) = s[key]
            if not found and (indirect or not f.has_ptr_recv()) {
                s[key] = &Selection { kind_field: METHOD_VAL, recv_field: nil, obj_field: f, index_field: index, indirect_field: indirect }
                return s
            }
        }
    }
    s[key] = nil
    return s
}
