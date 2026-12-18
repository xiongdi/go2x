// Copyright 2013 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// This file implements printing of types.

module types2

import bytes
import fmt
import slices
import strconv
import strings
import unicode.utf8
import unsafe as _

// A Qualifier controls how named package-level objects are printed in
// calls to [TypeString], [ObjectString], and [SelectionString].
//
// These three formatting routines call the Qualifier for each
// package-level object O, and if the Qualifier returns a non-empty
// string p, the object is printed in the form p.O.
// If it returns an empty string, only the object name O is printed.
//
// Using a nil Qualifier is equivalent to using (*[Package]).Path: the
// object is qualified by the import path, e.g., "encoding/json.Marshal".
export newtype Qualifier = (&Package) -> string

//x:linkname relative_to cmd/compile/internal/types2.RelativeTo
// RelativeTo returns a [Qualifier] that fully qualifies members of
// all packages other than pkg.
export function relative_to(pkg: &Package) -> Qualifier {
    if pkg == nil {
        return nil
    }
    return function(other: &Package) -> string {
        if pkg == other {
            return ""
        }
        return other.path()
    }
}

//x:linkname type_string cmd/compile/internal/types2.TypeString
// TypeString returns the string representation of typ.
// The [Qualifier] controls the printing of
// package-level objects, and may be nil.
export function type_string(typ_inner: Type, qf: Qualifier) -> string {
    let buf: bytes::Buffer = bytes::Buffer {}
    write_type(&buf, typ_inner, qf)
    return buf.string()
}

//x:linkname write_type cmd/compile/internal/types2.WriteType
// WriteType writes the string representation of typ to buf.
// The [Qualifier] controls the printing of
// package-level objects, and may be nil.
export function write_type(buf: &bytes::Buffer, typ_inner: Type, qf: Qualifier) {
    new_type_writer(buf, qf).typ(typ_inner)
}

//x:linkname write_signature cmd/compile/internal/types2.WriteSignature
// WriteSignature writes the representation of the signature sig to buf,
// without a leading "func" keyword. The [Qualifier] controls the printing
// of package-level objects, and may be nil.
export function write_signature(buf: &bytes::Buffer, sig: &Signature, qf: Qualifier) {
    new_type_writer(buf, qf).signature(sig)
}

struct TypeWriter {
    buf: &bytes::Buffer,
    seen: {Type: boolean},
    qf: Qualifier,
    ctxt: &Context,
    tparams: &TypeParamList,
    param_names: boolean,
    tp_subscripts: boolean,
    pkg_info: boolean,
}

//x:linkname new_type_writer cmd/compile/internal/types2.newTypeWriter
function new_type_writer(buf: &bytes::Buffer, qf: Qualifier) -> &TypeWriter {
    return &TypeWriter { buf: buf, seen: {Type: boolean}::new(), qf: qf, ctxt: nil, tparams: nil, param_names: true, tp_subscripts: false, pkg_info: false }
}

//x:linkname new_type_hasher cmd/compile/internal/types2.newTypeHasher
function new_type_hasher(buf: &bytes::Buffer, ctxt: &Context) -> &TypeWriter {
    assert(ctxt != nil)
    return &TypeWriter { buf: buf, seen: {Type: boolean}::new(), qf: nil, ctxt: ctxt, tparams: nil, param_names: false, tp_subscripts: false, pkg_info: false }
}

function (w: &TypeWriter).byte(mutable b: byte) {
    if w.ctxt != nil {
        if b == ' ' {
            b = '#'
        }
        w.buf.write_byte(b)
        return
    }
    w.buf.write_byte(b)
    if (b == ',') or (b == ';') {
        w.buf.write_byte(' ')
    }
}

function (w: &TypeWriter).string(s: string) {
    w.buf.write_string(s)
}

function (w: &TypeWriter).error(msg: string) {
    if w.ctxt != nil {
        panic(msg)
    }
    w.buf.write_string("<" + msg + ">")
}

function (w: &TypeWriter).typ(typ_inner: Type) {
    if w.seen[typ_inner] {
        w.error("cycle to " + go_type_name(typ_inner))
        return
    }
    w.seen[typ_inner] = true
    defer w.seen.remove(typ_inner)
    when typ_inner is type {
        nil => {
            w.error("nil")
        }
        &Basic as t => {
            if is_exported(t.name_field) {
                {
                    let (obj, _) = try_as<&TypeName>(unsafe.scope_field.lookup(t.name_field))
                    if obj != nil {
                        w.type_name(obj)
                        break
                    }
                }
            }
            w.string(t.name_field)
        }
        &Array as t => {
            w.byte('[')
            w.string(strconv::format_int(t.len_field, 10))
            w.byte(']')
            w.typ(t.elem_field)
        }
        &Slice as t => {
            w.string("[]")
            w.typ(t.elem_field)
        }
        &Struct as t => {
            w.string("struct{")
            for (i, f) in t.fields {
                if i > 0 {
                    w.byte(';')
                }
                let mutable pkg_annotate = false
                if (w.qf == nil) and w.pkg_info and not f.object.exported() {
                    pkg_annotate = true
                    w.pkg_info = false
                }
                if not f.embedded_field {
                    w.string(f.object.name_field)
                    w.byte(' ')
                }
                w.typ(f.object.typ)
                if pkg_annotate {
                    w.string(" /* package ")
                    w.string(f.object.pkg_field.path())
                    w.string(" */ ")
                }
                {
                    let tag = t.tag(i)
                    if tag != "" {
                        w.byte(' ')
                        w.string(strconv::quote(tag))
                    }
                }
            }
            w.byte('}')
        }
        &Pointer as t => {
            w.byte('*')
            w.typ(t.base)
        }
        &Tuple as t => {
            w.tuple(t, false)
        }
        &Signature as t => {
            w.string("func")
            w.signature(t)
        }
        &Union as t => {
            if t.len() == 0 {
                w.error("empty union")
                break
            }
            for (i_inner, t_inner) in t.terms {
                if i_inner > 0 {
                    w.string(TERM_SEP)
                }
                if t_inner.tilde_field {
                    w.byte('~')
                }
                w.typ(t_inner.typ)
            }
        }
        &Interface as t => {
            if w.ctxt == nil {
                if t == as_named(universe_comparable.type()).underlying_field {
                    w.string("interface{comparable}")
                    break
                }
            }
            if t.implicit {
                if (t.methods.length() == 0) and (t.embeddeds.length() == 1) {
                    w.typ(t.embeddeds[0])
                    break
                }
                w.string("/* implicit */ ")
            }
            w.string("interface{")
            let mutable first = true
            if w.ctxt != nil {
                w.type_set(t.type_set())
            } else {
                for m in t.methods {
                    if not first {
                        w.byte(';')
                    }
                    first = false
                    w.string(m.object.name_field)
                    w.signature(assert_as<&Signature>(m.object.typ))
                }
                for typ_inner_2 in t.embeddeds {
                    if not first {
                        w.byte(';')
                    }
                    first = false
                    w.typ(typ_inner_2)
                }
            }
            w.byte('}')
        }
        &Map as t => {
            w.string("map[")
            w.typ(t.key_field)
            w.byte(']')
            w.typ(t.elem_field)
        }
        &Chan as t => {
            let mutable s: string = ""
            let mutable parens: boolean = false
            when t.dir_field is {
                SEND_RECV => {
                    s = "chan "
                    {
                        let (c, _) = try_as<&Chan>(t.elem_field)
                        if (c != nil) and (c.dir_field == RECV_ONLY) {
                            parens = true
                        }
                    }
                }
                SEND_ONLY => {
                    s = "chan<- "
                }
                RECV_ONLY => {
                    s = "<-chan "
                }
                _ => {
                    w.error("unknown channel direction")
                }
            }
            w.string(s)
            if parens {
                w.byte('(')
            }
            w.typ(t.elem_field)
            if parens {
                w.byte(')')
            }
        }
        &Named as t => {
            if w.ctxt != nil {
                w.string(strconv::itoa(w.ctxt.get_id(t)))
            }
            w.type_name(t.obj_field)
            if t.inst != nil {
                w.type_list(t.inst.targs.list())
            } else if (w.ctxt == nil) and (t.type_params().len() != 0) {
                w.t_param_list(t.type_params().list())
            }
        }
        &TypeParam as t => {
            if t.obj_field == nil {
                w.error("unnamed type parameter")
                break
            }
            {
                let i_inner_2 = slices::index(w.tparams.list(), t)
                if i_inner_2 >= 0 {
                    w.string(fmt::sprintf("$%d", i_inner_2))
                } else {
                    w.string(t.obj_field.object.name_field)
                    if w.tp_subscripts or (w.ctxt != nil) {
                        w.string(subscript(t.id))
                    }
                    if (w.ctxt == nil) and (universe.lookup(t.obj_field.object.name_field) != nil) {
                        if IS_TYPES2 {
                            w.string(fmt::sprintf(" /* with %s declared at %v */", t.obj_field.object.name_field, t.obj_field.pos()))
                        } else {
                            w.string("/* type parameter */")
                        }
                    }
                }
            }
        }
        &Alias as t => {
            w.type_name(t.obj_field)
            {
                let list = t.targs.list()
                if list.length() != 0 {
                    w.type_list(list)
                } else if (w.ctxt == nil) and (t.type_params().len() != 0) {
                    w.t_param_list(t.type_params().list())
                }
            }
            if w.ctxt != nil {
                let typ_inner_3 = unalias(t.obj_field.object.typ)
                if typ_inner_3 == nil {
                    panic("known implementation limitation: encountered an incomplete alias (see go.dev/issue/78296)")
                }
                w.typ(typ_inner_3)
            }
        }
        _ => {
            let t = typ_inner
            w.string(t.string())
        }
    }
}

// typeSet writes a canonical hash for an interface type set.
function (w: &TypeWriter).type_set(s: &TypeSet) {
    assert(w.ctxt != nil)
    let mutable first = true
    for m in s.methods {
        if not first {
            w.byte(';')
        }
        first = false
        w.string(m.object.name_field)
        w.signature(assert_as<&Signature>(m.object.typ))
    }
    when {
        s.terms.is_all() => {
        }
        s.terms.is_empty() => {
            w.string(s.terms.string())
        }
        _ => {
            let mutable term_hashes: [string] = nil
            for term in s.terms {
                let buf: bytes::Buffer = bytes::Buffer {}
                if term.tilde_field {
                    buf.write_byte('~')
                }
                new_type_hasher(&buf, w.ctxt).typ(term.typ)
                term_hashes = term_hashes.appending(buf.string())
            }
            slices::sort(term_hashes)
            if not first {
                w.byte(';')
            }
            w.string(strings::join(term_hashes, "|"))
        }
    }
}

function (w: &TypeWriter).type_list(list: [Type]) {
    w.byte('[')
    for (i, typ_inner) in list {
        if i > 0 {
            w.byte(',')
        }
        w.typ(typ_inner)
    }
    w.byte(']')
}

function (w: &TypeWriter).t_param_list(list: [&TypeParam]) {
    w.byte('[')
    let mutable prev: Type = nil
    for (i, tpar) in list {
        if tpar == nil {
            w.error("nil type parameter")
            continue
        }
        if i > 0 {
            if tpar.bound != prev {
                w.byte(' ')
                w.typ(prev)
            }
            w.byte(',')
        }
        prev = tpar.bound
        w.typ(tpar)
    }
    if prev != nil {
        w.byte(' ')
        w.typ(prev)
    }
    w.byte(']')
}

function (w: &TypeWriter).type_name(obj: &TypeName) {
    w.string(package_prefix(obj.object.pkg_field, w.qf))
    w.string(obj.object.name_field)
}

function (w: &TypeWriter).tuple(tup: &Tuple, variadic: boolean) {
    w.byte('(')
    if tup != nil {
        for (i, v) in tup.vars {
            if i > 0 {
                w.byte(',')
            }
            if (w.ctxt == nil) and (v.object.name_field != "") and w.param_names {
                w.string(v.object.name_field)
                w.byte(' ')
            }
            let typ_inner = v.object.typ
            if variadic and (i == (tup.vars.length() - 1)) {
                {
                    let (slice, ok) = try_as<&Slice>(typ_inner)
                    if ok {
                        w.string("...")
                        w.typ(slice.elem_field)
                    } else {
                        w.typ(typ_inner)
                        w.string("...")
                    }
                }
            } else {
                w.typ(typ_inner)
            }
        }
    }
    w.byte(')')
}

function (w: &TypeWriter).signature(sig: &Signature) {
    if sig.type_params().len() != 0 {
        if w.ctxt != nil {
            assert(w.tparams == nil)
            w.tparams = sig.type_params()
            defer function() {
                w.tparams = nil
            }()
        }
        w.t_param_list(sig.type_params().list())
    }
    w.tuple(sig.params_field, sig.variadic_field)
    let n = sig.results_field.len()
    if n == 0 {
        return
    }
    w.byte(' ')
    if (n == 1) and ((w.ctxt != nil) or (sig.results_field.vars[0].object.name_field == "")) {
        w.typ(sig.results_field.vars[0].object.typ)
        return
    }
    w.tuple(sig.results_field, false)
}

// subscript returns the decimal (utf8) representation of x using subscript digits.
function subscript(mutable x: uint64) -> string {
    const W = "₀".length()
    let buf: [byte; 32 * W] = [byte; 32 * W]::zero()
    let mutable i = buf.length()
    loop {
        i -= W
        utf8::encode_rune(buf[i..], '₀' + ((x % 10) as character))
        x /= 10
        if x == 0 {
            break
        }
    }
    return (buf[i..] as string)
}
