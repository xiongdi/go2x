// Copyright 2013 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module cldr

import fmt
import log
import reflect
import regexp
import sort
import strings

// fieldIter iterates over fields in a struct. It includes
// fields of embedded structs.
struct FieldIter {
    v: reflect::Value,
    index: [integer],
    n: [integer],
}

function iter(v: reflect::Value) -> FieldIter {
    if v.kind() != reflect::STRUCT {
        log::panicf("value %v must be a struct", v)
    }
    let i = FieldIter { v: v, index: ([integer]) { 0 }, n: ([integer]) { v.num_field() } }
    i.descent()
    return i
}

function (mutable i: &FieldIter).descent() {
    {
        let mutable f = i.field()
        while f.anonymous and (f.type.num_field() > 0) {
            i.index = i.index.appending(0)
            i.n = i.n.appending(f.type.num_field())
            f = i.field()
        }
    }
}

function (i: &FieldIter).done() -> boolean {
    return (i.index.length() == 1) and (i.index[0] >= i.n[0])
}

function skip(f: reflect::StructField) -> boolean {
    return not f.anonymous and not f.is_exported()
}

function (mutable i: &FieldIter).next() {
    loop {
        let k = i.index.length() - 1
        i.index[k] += 1
        if i.index[k] < i.n[k] {
            if not skip(i.field()) {
                break
            }
        } else {
            if k == 0 {
                return
            }
            i.index = i.index[..<k]
            i.n = i.n[..<k]
        }
    }
    i.descent()
}

function (i: &FieldIter).value_1() -> reflect::Value {
    return i.v.field_by_index(i.index)
}

function (i: &FieldIter).field() -> reflect::StructField {
    return i.v.type().field_by_index(i.index)
}

newtype Visitor = (v: reflect::Value) -> Error

let stop_descent = fmt::errorf("do not recurse")

function (f: Visitor).visit(x: any) -> Error {
    return f.visit_rec(reflect::value_of(x))
}

// visit recursively calls f on all nodes in v.
function (f: Visitor).visit_rec(v: reflect::Value) -> Error {
    if v.kind() == reflect::PTR {
        if v.is_nil() {
            return nil
        }
        return f.visit_rec(v.elem())
    }
    {
        let err = f(v)
        if err != nil {
            if err == stop_descent {
                return nil
            }
            return err
        }
    }
    when v.kind() is {
        reflect::STRUCT => {
            {
                let mutable i = iter(v)
                while not i.done() {
                    {
                        let err_1 = f.visit_rec(i.value_1())
                        if err_1 != nil {
                            return err_1
                        }
                    }
                    i.next()
                }
            }
        }
        reflect::SLICE => {
            {
                let mutable i_1 = 0
                while i_1 < v.len() {
                    {
                        let err_2 = f.visit_rec(v.index(i_1))
                        if err_2 != nil {
                            return err_2
                        }
                    }
                    i_1 += 1
                }
            }
        }
    }
    return nil
}

// getPath is used for error reporting purposes only.
function get_path(e: Elem) -> string {
    if e == nil {
        return "<nil>"
    }
    if e.enclosing() == nil {
        return e.get_common().name
    }
    if e.get_common().type == "" {
        return fmt::sprintf("%s.%s", get_path(e.enclosing()), e.get_common().name)
    }
    return fmt::sprintf("%s.%s[type=%s]", get_path(e.enclosing()), e.get_common().name, e.get_common().type)
}

// xmlName returns the xml name of the element or attribute
function xml_name(f: reflect::StructField) -> (string, boolean) {
    let mutable attr: boolean = false
    _ = attr
    let tags = strings::split(f.tag.get("xml"), ",")
    for s in tags {
        attr = attr or (s == "attr")
    }
    return (tags[0], attr)
}

function find_field(mutable v: reflect::Value, key_1: string) -> (reflect::Value, Error) {
    v = reflect::indirect(v)
    {
        let i = iter(v)
        while not i.done() {
            {
                let (n, _) = xml_name(i.field())
                if n == key_1 {
                    return (i.value_1(), nil)
                }
            }
            i.next()
        }
    }
    return (reflect::Value {}, fmt::errorf("cldr: no field %q in element %#v", key_1, v.interface()))
}

let xpath_part = regexp::must_compile("(\\pL+)(?:\\[@(\\pL+)='([\\w-]+)'\\])?")

function walk_x_path(mutable e: Elem, path: string) -> (Elem, Error) {
    for c in strings::split(path, "/") {
        if c == ".." {
            {
                e = e.enclosing()
                if e == nil {
                    panic("path ..")
                }
            }
            continue
        } else if c == "" {
            continue
        }
        let mutable m = xpath_part.find_string_submatch(c)
        if (m.length() == 0) or (m[0].length() != c.length()) {
            return (nil, fmt::errorf("cldr: syntax error in path component %q", c))
        }
        let (v, err_1) = find_field(reflect::value_of(e), m[1])
        if err_1 != nil {
            return (nil, err_1)
        }
        when v.kind() is {
            reflect::SLICE => {
                let mutable i = 0
                if (m[2] != "") or (v.len() > 1) {
                    if m[2] == "" {
                        m[2] = "type"
                        {
                            m[3] = e.get_common().default()
                            if m[3] == "" {
                                return (nil, fmt::errorf("cldr: type selector or default value needed for element %s", m[1]))
                            }
                        }
                    }
                    while i < v.len() {
                        let vi = v.index(i)
                        let (mutable key_1, err_2) = find_field(vi.elem(), m[2])
                        if err_2 != nil {
                            return (nil, err_2)
                        }
                        key_1 = reflect::indirect(key_1)
                        if (key_1.kind() == reflect::STRING) and (key_1.string() == m[3]) {
                            break
                        }
                        i += 1
                    }
                }
                if (i == v.len()) or v.index(i).is_nil() {
                    return (nil, fmt::errorf("no %s found with %s==%s", m[1], m[2], m[3]))
                }
                e = assert_as<Elem>(v.index(i).interface())
            }
            reflect::PTR => {
                if v.is_nil() {
                    return (nil, fmt::errorf("cldr: element %q not found within element %q", m[1], e.get_common().name))
                }
                let mutable ok: boolean = false
                {
                    (e, ok) = assert_as<Elem>(v.interface())
                    if not ok {
                        return (nil, fmt::errorf("cldr: %q is not an XML element", m[1]))
                    } else if (m[2] != "") or (m[3] != "") {
                        return (nil, fmt::errorf("cldr: no type selector allowed for element %s", m[1]))
                    }
                }
            }
            _ => {
                return (nil, fmt::errorf("cldr: %q is not an XML element", m[1]))
            }
        }
    }
    return (e, nil)
}

const ABS_PREFIX = "//ldml/"

function (cldr: &CLDR).resolve_alias(mutable e: Elem, src: string, mutable path: string) -> (Elem, Error) {
    let mutable err: Error = nil
    _ = err
    if src != "locale" {
        if not strings::has_prefix(path, ABS_PREFIX) {
            return (nil, fmt::errorf("cldr: expected absolute path, found %q", path))
        }
        path = path[ABS_PREFIX.length()..]
        {
            (e, err) = cldr.resolve(src)
            if err != nil {
                return (nil, err)
            }
        }
    }
    return walk_x_path(e, path)
}

function (cldr: &CLDR).resolve_and_merge_alias(e: Elem) -> Error {
    let alias_ = e.get_common().alias
    if alias_ == nil {
        return nil
    }
    let (a, mutable err) = cldr.resolve_alias(e, alias_.source, alias_.path)
    if err != nil {
        return fmt::errorf("%v: error evaluating path %q: %v", get_path(e), alias_.path, err)
    }
    err = cldr.resolve_and_merge_alias(a)
    let v = reflect::value_of(e).elem()
    {
        let i = iter(reflect::value_of(a).elem())
        while not i.done() {
            {
                let vv = i.value_1()
                if (vv.kind() != reflect::PTR) or not vv.is_nil() {
                    {
                        let (_, attr) = xml_name(i.field())
                        if not attr {
                            v.field_by_index(i.index).set(vv)
                        }
                    }
                }
            }
            i.next()
        }
    }
    return err
}

function (cldr: &CLDR).alias_resolver() -> Visitor {
    return function(v: reflect::Value) -> Error {
        let mutable err: Error = nil
        _ = err
        {
            let (e, ok) = try_as<Elem>(v.addr().interface())
            if ok {
                err = cldr.resolve_and_merge_alias(e)
                if (err == nil) and blocking[e.get_common().name] {
                    return stop_descent
                }
            }
        }
        return err
    }
}

// elements within blocking elements do not inherit.
// Taken from CLDR's supplementalMetaData.xml.
let blocking = ({string: boolean}) { "identity": true, "supplementalData": true, "cldrTest": true, "collation": true, "transform": true }

// Distinguishing attributes affect inheritance; two elements with different
// distinguishing attributes are treated as different for purposes of inheritance,
// except when such attributes occur in the indicated elements.
// Taken from CLDR's supplementalMetaData.xml.
let distinguishing = ({string: [string]}) { "key": nil, "request_id": nil, "id": nil, "registry": nil, "alt": nil, "iso4217": nil, "iso3166": nil, "mzone": nil, "from": nil, "to": nil, "type": ([string]) { "abbreviationFallback", "default", "mapping", "measurementSystem", "preferenceOrdering" }, "numberSystem": nil }

function in(set: [string], s: string) -> boolean {
    for v in set {
        if v == s {
            return true
        }
    }
    return false
}

// attrKey computes a key based on the distinguishable attributes of
// an element and its values.
function attr_key(mutable v: reflect::Value, exclude: [string]...) -> string {
    let mutable parts = ([string])::with_length(0)
    let ename = assert_as<Elem>(v.interface()).get_common().name
    v = v.elem()
    {
        let i = iter(v)
        while not i.done() {
            {
                let (name, attr) = xml_name(i.field())
                if attr {
                    {
                        let (except, ok) = distinguishing[name]
                        if ok and not in(exclude, name) and not in(except, ename) {
                            let mutable v_1 = i.value_1()
                            if v_1.kind() == reflect::PTR {
                                v_1 = v_1.elem()
                            }
                            if v_1.is_valid() {
                                parts = parts.appending(fmt::sprintf("%s=%s", name, v_1.string()))
                            }
                        }
                    }
                }
            }
            i.next()
        }
    }
    sort::strings(parts)
    return strings::join(parts, ";")
}

// Key returns a key for e derived from all distinguishing attributes
// except those specified by exclude.
export function key(e: Elem, exclude: [string]...) -> string {
    return attr_key(reflect::value_of(e), exclude...)
}

// linkEnclosing sets the enclosing element as well as the name
// for all sub-elements of child, recursively.
function link_enclosing(parent: Elem, child: Elem) {
    child.set_enclosing(parent)
    let v = reflect::value_of(child).elem()
    {
        let i = iter(v)
        while not i.done() {
            let vf = i.value_1()
            if vf.kind() == reflect::SLICE {
                {
                    let mutable j = 0
                    while j < vf.len() {
                        link_enclosing(child, assert_as<Elem>(vf.index(j).interface()))
                        j += 1
                    }
                }
            } else if (vf.kind() == reflect::PTR) and not vf.is_nil() and (vf.elem().kind() == reflect::STRUCT) {
                link_enclosing(child, assert_as<Elem>(vf.interface()))
            }
            i.next()
        }
    }
}

function set_names(e: Elem, mutable name: string) {
    e.set_name(name)
    let v = reflect::value_of(e).elem()
    {
        let i = iter(v)
        while not i.done() {
            let vf = i.value_1()
            (name, _) = xml_name(i.field())
            if vf.kind() == reflect::SLICE {
                {
                    let mutable j = 0
                    while j < vf.len() {
                        set_names(assert_as<Elem>(vf.index(j).interface()), name)
                        j += 1
                    }
                }
            } else if (vf.kind() == reflect::PTR) and not vf.is_nil() and (vf.elem().kind() == reflect::STRUCT) {
                set_names(assert_as<Elem>(vf.interface()), name)
            }
            i.next()
        }
    }
}

// deepCopy copies elements of v recursively.  All elements of v that may
// be modified by inheritance are explicitly copied.
function deep_copy(v: reflect::Value) -> reflect::Value {
    when v.kind() is {
        reflect::PTR => {
            if v.is_nil() or (v.elem().kind() != reflect::STRUCT) {
                return v
            }
            let nv = reflect::new(v.elem().type())
            nv.elem().set(v.elem())
            deep_copy_rec(nv.elem(), v.elem())
            return nv
        }
        reflect::SLICE => {
            let nv_1 = reflect::make_slice(v.type(), v.len(), v.len())
            {
                let mutable i = 0
                while i < v.len() {
                    deep_copy_rec(nv_1.index(i), v.index(i))
                    i += 1
                }
            }
            return nv_1
        }
    }
    panic("deepCopy: must be called with pointer or slice")
}

// deepCopyRec is only called by deepCopy.
function deep_copy_rec(nv: reflect::Value, v: reflect::Value) {
    if v.kind() == reflect::STRUCT {
        let t = v.type()
        {
            let mutable i = 0
            while i < v.num_field() {
                {
                    let (name, attr) = xml_name(t.field(i))
                    if (name != "") and not attr {
                        deep_copy_rec(nv.field(i), v.field(i))
                    }
                }
                i += 1
            }
        }
    } else {
        nv.set(deep_copy(v))
    }
}

// newNode is used to insert a missing node during inheritance.
function (cldr: &CLDR).new_node(v: reflect::Value, enc: reflect::Value) -> reflect::Value {
    let n = reflect::new(v.type())
    {
        let i = iter(v)
        while not i.done() {
            {
                let (name, attr) = xml_name(i.field())
                if (name == "") or attr {
                    n.elem().field_by_index(i.index).set(i.value_1())
                }
            }
            i.next()
        }
    }
    assert_as<Elem>(n.interface()).get_common().set_enclosing(assert_as<Elem>(enc.addr().interface()))
    return n
}

// v, parent must be pointers to struct
function (cldr: &CLDR).inherit_fields(v: reflect::Value, parent: reflect::Value) -> (reflect::Value, Error) {
    let mutable err: Error = nil
    _ = err
    let t = v.type()
    let nv = reflect::new(t)
    nv.elem().set(v)
    {
        let i = iter(v)
        while not i.done() {
            let mutable vf = i.value_1()
            let f = i.field()
            let (name, attr) = xml_name(f)
            if (name == "") or attr {
                i.next()
                continue
            }
            let pf = parent.field_by_index(i.index)
            if blocking[name] {
                if vf.is_nil() {
                    vf = pf
                }
                nv.elem().field_by_index(i.index).set(deep_copy(vf))
                i.next()
                continue
            }
            when f.type.kind() is {
                reflect::PTR => {
                    if f.type.elem().kind() == reflect::STRUCT {
                        if not vf.is_nil() {
                            {
                                (vf, err) = cldr.inherit_struct_ptr(vf, pf)
                                if err != nil {
                                    return (reflect::Value {}, err)
                                }
                            }
                            assert_as<Elem>(vf.interface()).set_enclosing(assert_as<Elem>(nv.interface()))
                            nv.elem().field_by_index(i.index).set(vf)
                        } else if not pf.is_nil() {
                            let n = cldr.new_node(pf.elem(), v)
                            {
                                (vf, err) = cldr.inherit_struct_ptr(n, pf)
                                if err != nil {
                                    return (reflect::Value {}, err)
                                }
                            }
                            assert_as<Elem>(vf.interface()).set_enclosing(assert_as<Elem>(nv.interface()))
                            nv.elem().field_by_index(i.index).set(vf)
                        }
                    }
                }
                reflect::SLICE => {
                    let (mutable vf_1, mutable err_1) = cldr.inherit_slice(nv.elem(), vf, pf)
                    if err_1 != nil {
                        return (reflect::zero(t), err_1)
                    }
                    nv.elem().field_by_index(i.index).set(vf_1)
                }
            }
            i.next()
        }
    }
    return (nv, nil)
}

function root(mutable e: Elem) -> &LDML {
    while e.enclosing() != nil {
        e = e.enclosing()
    }
    return assert_as<&LDML>(e)
}

// inheritStructPtr first merges possible aliases in with v and then inherits
// any underspecified elements from parent.
function (cldr: &CLDR).inherit_struct_ptr(mutable v: reflect::Value, parent: reflect::Value) -> (reflect::Value, Error) {
    if not v.is_nil() {
        let e = assert_as<Elem>(v.interface()).get_common()
        let mutable alias_ = e.alias
        if (alias_ == nil) and not parent.is_nil() {
            alias_ = assert_as<Elem>(parent.interface()).get_common().alias
        }
        if alias_ != nil {
            let (a, mutable err_1) = cldr.resolve_alias(assert_as<Elem>(v.interface()), alias_.source, alias_.path)
            if a != nil {
                {
                    (v, err_1) = cldr.inherit_fields(v.elem(), reflect::value_of(a).elem())
                    if err_1 != nil {
                        return (reflect::Value {}, err_1)
                    }
                }
            }
        }
        if not parent.is_nil() {
            return cldr.inherit_fields(v.elem(), parent.elem())
        }
    } else if parent.is_nil() {
        panic("should not reach here")
    }
    return (v, nil)
}

// Must be slice of struct pointers.
function (cldr: &CLDR).inherit_slice(enc: reflect::Value, v: reflect::Value, parent: reflect::Value) -> (reflect::Value, Error) {
    let mutable err: Error = nil
    _ = err
    let t = v.type()
    let mutable index = ({string: reflect::Value})::new()
    if not v.is_nil() {
        {
            let mutable i = 0
            while i < v.len() {
                let vi = v.index(i)
                let key_1 = attr_key(vi)
                index[key_1] = vi
                i += 1
            }
        }
    }
    if not parent.is_nil() {
        {
            let mutable i_1 = 0
            while i_1 < parent.len() {
                let vi_1 = parent.index(i_1)
                let key_2 = attr_key(vi_1)
                {
                    let (w, ok) = index[key_2]
                    if ok {
                        (index[key_2], err) = cldr.inherit_struct_ptr(w, vi_1)
                    } else {
                        let n = cldr.new_node(vi_1.elem(), enc)
                        (index[key_2], err) = cldr.inherit_struct_ptr(n, vi_1)
                    }
                }
                assert_as<Elem>(index[key_2].interface()).set_enclosing(assert_as<Elem>(enc.addr().interface()))
                if err != nil {
                    return (v, err)
                }
                i_1 += 1
            }
        }
    }
    let mutable keys = ([string])::with_capacity(index.length())
    for k in index.keys() {
        keys = keys.appending(k)
    }
    sort::strings(keys)
    let sl = reflect::make_slice(t, index.length(), index.length())
    for (i_2, k_1) in keys {
        sl.index(i_2).set(index[k_1])
    }
    return (sl, nil)
}

function parent_locale(loc: string) -> string {
    let mutable parts = strings::split(loc, "_")
    if parts.length() == 1 {
        return "root"
    }
    parts = parts[..<parts.length() - 1]
    let key_1 = strings::join(parts, "_")
    return key_1
}

function (mutable cldr: &CLDR).resolve(loc: string) -> (&LDML, Error) {
    let mutable err: Error = nil
    _ = err
    {
        let r = cldr.resolved[loc]
        if r != nil {
            return (r, nil)
        }
    }
    let mutable x = cldr.raw_ldml(loc)
    if x == nil {
        return (nil, fmt::errorf("cldr: unknown locale %q", loc))
    }
    let mutable v: reflect::Value = reflect::Value {}
    if loc == "root" {
        x = assert_as<&LDML>(deep_copy(reflect::value_of(x)).interface())
        link_enclosing(nil, x)
        err = cldr.alias_resolver().visit(x)
    } else {
        let mutable key_1 = parent_locale(loc)
        let mutable parent: &LDML = nil
        while cldr.locale[key_1] == nil {
            key_1 = parent_locale(key_1)
        }
        {
            (parent, err) = cldr.resolve(key_1)
            if err != nil {
                return (nil, err)
            }
        }
        (v, err) = cldr.inherit_fields(reflect::value_of(x).elem(), reflect::value_of(parent).elem())
        x = assert_as<&LDML>(v.interface())
        link_enclosing(nil, x)
    }
    if err != nil {
        return (nil, err)
    }
    cldr.resolved[loc] = x
    return (x, err)
}

// finalize finalizes the initialization of the raw LDML structs.  It also
// removed unwanted fields, as specified by filter, so that they will not
// be unnecessarily evaluated.
function (cldr: &CLDR).finalize(filter: [string]) {
    for x in cldr.locale.values() {
        if filter != nil {
            let v = reflect::value_of(x).elem()
            let t = v.type()
            {
                let mutable i = 0
                while i < v.num_field() {
                    let f = t.field(i)
                    let (name, _) = xml_name(f)
                    if (name != "") and (name != "identity") and not in(filter, name) {
                        v.field(i).set(reflect::zero(f.type))
                    }
                    i += 1
                }
            }
        }
        link_enclosing(nil, x)
        set_names(x, "ldml")
    }
}
