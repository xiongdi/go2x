// Copyright 2017, The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module cmpopts

import fmt
import reflect
import strings
import "github.com/google/go-cmp/cmp"

// filterField returns a new Option where opt is only evaluated on paths that
// include a specific exported field on a single struct type.
// The struct type is specified by passing in a value of that type.
//
// The name may be a dot-delimited string (e.g., "Foo.Bar") to select a
// specific sub-field that is embedded or nested within the parent struct.
function filter_field(typ: any, name: string, opt: cmp::Option) -> cmp::Option {
    let sf = new_struct_filter(typ, name)
    return cmp::filter_path(sf.filter, opt)
}

struct StructFilter {
    t: reflect::Type,
    ft: FieldTree,
}

function new_struct_filter(typ: any, names: [string]...) -> StructFilter {
    let t = reflect::type_of(typ)
    if (t == nil) or (t.kind() != reflect::STRUCT) {
        panic(fmt::sprintf("%T must be a non-pointer struct", typ))
    }
    let ft: FieldTree = FieldTree {}
    for name in names {
        let (cname, err) = canonical_name(t, name)
        if err != nil {
            panic(fmt::sprintf("%s: %v", strings::join(cname, "."), err))
        }
        ft.insert(cname)
    }
    return StructFilter { t: t, ft: ft }
}

function (sf: StructFilter).filter(p: cmp::Path) -> boolean {
    for (i, ps) in p {
        if ps.type().assignable_to(sf.t) and sf.ft.match_prefix(p[i + 1..]) {
            return true
        }
    }
    return false
}

// fieldTree represents a set of dot-separated identifiers.
//
// For example, inserting the following selectors:
//
//	Foo
//	Foo.Bar.Baz
//	Foo.Buzz
//	Nuka.Cola.Quantum
//
// Results in a tree of the form:
//
//	{sub: {
//		"Foo": {ok: true, sub: {
//			"Bar": {sub: {
//				"Baz": {ok: true},
//			}},
//			"Buzz": {ok: true},
//		}},
//		"Nuka": {sub: {
//			"Cola": {sub: {
//				"Quantum": {ok: true},
//			}},
//		}},
//	}}
struct FieldTree {
    ok: boolean,
    sub: {string: FieldTree},
}

// insert inserts a sequence of field accesses into the tree.
function (mutable ft: &FieldTree).insert(cname: [string]) {
    if ft.sub == nil {
        ft.sub = ({string: FieldTree})::new()
    }
    if cname.length() == 0 {
        ft.ok = true
        return
    }
    let sub = ft.sub[cname[0]]
    sub.insert(cname[1..])
    ft.sub[cname[0]] = sub
}

// matchPrefix reports whether any selector in the fieldTree matches
// the start of path p.
function (mutable ft: FieldTree).match_prefix(p: cmp::Path) -> boolean {
    for ps in p {
        when ps is {
            cmp::StructField as ps_1 => {
                ft = ft.sub[ps_1.name()]
                if ft.ok {
                    return true
                }
                if ft.sub.length() == 0 {
                    return false
                }
            }
            cmp::Indirect => {
            }
            _ => {
                return false
            }
        }
    }
    return false
}

// snake_field_name converts a Go exported field name to the translated X
// snake_case field name used by reflect.
function snake_field_name(name: string) -> string {
    let rs = (name as [character])
    let n = rs.length()
    let mutable parts: [string] = nil
    let mutable i = 0
    while i < n {
        let start = i
        let mutable matched = -1
        let c = rs[i]
        if (c >= 'A') and (c <= 'Z') {
            let mutable j = i
            while (j < n) and (rs[j] >= 'A') and (rs[j] <= 'Z') {
                j += 1
            }
            let run_len = j - i
            if run_len > 0 {
                if (j == n) or not ((rs[j] >= 'a') and (rs[j] <= 'z')) {
                    matched = run_len
                } else if run_len > 1 {
                    matched = run_len - 1
                }
            }
        }
        if matched < 0 {
            if (c >= 'A') and (c <= 'Z') {
                let mutable j = i + 1
                while (j < n) and (((rs[j] >= 'a') and (rs[j] <= 'z')) or ((rs[j] >= '0') and (rs[j] <= '9'))) {
                    j += 1
                }
                matched = j - i
            } else if ((c >= 'a') and (c <= 'z')) or ((c >= '0') and (c <= '9')) {
                let mutable j = i
                while (j < n) and (((rs[j] >= 'a') and (rs[j] <= 'z')) or ((rs[j] >= '0') and (rs[j] <= '9'))) {
                    j += 1
                }
                matched = j - i
            }
        }
        if matched > 0 {
            parts = parts.appending(((rs[start..<start + matched]) as string))
            i = start + matched
        } else {
            i += 1
        }
    }
    return strings::to_lower(strings::join(parts, "_"))
}

// canonicalName returns a list of identifiers where any struct field access
// through an embedded field is expanded to include the names of the embedded
// types themselves.
//
// For example, suppose field "Foo" is not directly in the parent struct,
// but actually from an embedded struct of type "Bar". Then, the canonical name
// of "Foo" is actually "Bar.Foo".
//
// Suppose field "Foo" is not directly in the parent struct, but actually
// a field in two different embedded structs of types "Bar" and "Baz".
// Then the selector "Foo" causes a panic since it is ambiguous which one it
// refers to. The user must specify either "Bar.Foo" or "Baz.Foo".
function canonical_name(mutable t: reflect::Type, mutable sel: string) -> ([string], Error) {
    let mutable name: string = ""
    sel = strings::trim_prefix(sel, ".")
    if sel == "" {
        return (nil, fmt::errorf("name must not be empty"))
    }
    {
        let mutable i = strings::index_byte(sel, '.')
        if i < 0 {
            (name, sel) = (sel, "")
        } else {
            (name, sel) = (sel[..<i], sel[i..])
        }
    }
    if t.kind() == reflect::PTR {
        t = t.elem()
    }
    if t.kind() != reflect::STRUCT {
        return (nil, fmt::errorf("%v must be a struct", t))
    }
    let xname = snake_field_name(name)
    let (mutable sf, _) = t.field_by_name(xname)
    if not is_exported(name) {
        sf = reflect::StructField {}
        {
            let mutable i_1 = 0
            while (i_1 < t.num_field()) and (sf.name == "") {
                if t.field(i_1).name == xname {
                    sf = t.field(i_1)
                }
                i_1 += 1
            }
        }
    }
    if sf.name == "" {
        return (([string]) { name }, fmt::errorf("does not exist"))
    }
    let mutable ss: [string] = nil
    for i_2 in 0..<sf.index.length() {
        ss = ss.appending(t.field_by_index(sf.index[..<i_2 + 1]).name)
    }
    if sel == "" {
        return (ss, nil)
    }
    let (ss_post, err) = canonical_name(sf.type, sel)
    return (ss.extend(ss_post), err)
}
