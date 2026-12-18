// Copyright 2009 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module types

import bytes
import encoding.binary
import fmt
import strconv
import strings
import sync
import cmd.compile.internal.base
import cmd.internal.hash
import unsafe as _

//x:linkname builtin_pkg cmd/compile/internal/types.BuiltinPkg
// BuiltinPkg is a fake package that declares the universe block.
export let mutable builtin_pkg: &Pkg

//x:linkname local_pkg cmd/compile/internal/types.LocalPkg
// LocalPkg is the package being compiled.
export let mutable local_pkg: &Pkg

//x:linkname unsafe_pkg cmd/compile/internal/types.UnsafePkg
// UnsafePkg is package unsafe.
export let mutable unsafe_pkg: &Pkg

//x:linkname blank_sym cmd/compile/internal/types.BlankSym
// BlankSym is the blank (_) symbol.
export let mutable blank_sym: &Sym

//x:linkname num_import cmd/compile/internal/types.NumImport
// numImport tracks how often a package with a given name is imported.
// It is used to provide a better error message (by using the package
// path to disambiguate) if a package that appears multiple times with
// the same name appears in an error message.
export let num_import = ({string: integer})::new()

// fmtMode represents the kind of printing being done.
// The default is regular Go syntax (fmtGo).
// fmtDebug is like fmtGo but for debugging dumps and prints the type kind too.
// fmtTypeID and fmtTypeIDName are for generating various unique representations
// of types used in hashes, the linker, and function/method instantiations.
newtype FmtMode = integer

const FMT_GO: FmtMode = 0
const FMT_DEBUG: FmtMode = 1
const FMT_TYPE_ID: FmtMode = 2
const FMT_TYPE_ID_NAME: FmtMode = 3

// Format implements formatting for a Sym.
// The valid formats are:
//
//	%v	Go syntax: Name for symbols in the local package, PkgName.Name for imported symbols.
//	%+v	Debug syntax: always include PkgName. prefix even for local names.
//	%S	Short syntax: Name only, no matter what.
export function (s: &Sym).format(f: fmt::State, verb: character) {
    let mutable mode = FMT_GO
    when verb is {
        'v', 'S' => {
            if (verb == 'v') and f.flag('+') {
                mode = FMT_DEBUG
            }
            fmt::fprint(f, sconv(s, verb, mode))
        }
        _ => {
            fmt::fprintf(f, "%%!%c(*types.Sym=%p)", verb, s)
        }
    }
}

export function (s: &Sym).string() -> string {
    return sconv(s, 0, FMT_GO)
}

// See #16897 for details about performance implications
// before changing the implementation of sconv.
function sconv(s: &Sym, verb: character, mode: FmtMode) -> string {
    if verb == 'L' {
        panic("linksymfmt")
    }
    if s == nil {
        return "<S>"
    }
    let q = pkgqual(s.pkg, verb, mode)
    if q == "" {
        return s.name
    }
    let buf = assert_as<&bytes::Buffer>(fmt_buffer_pool.get())
    buf.reset()
    defer fmt_buffer_pool.put(buf)
    buf.write_string(q)
    buf.write_byte('.')
    buf.write_string(s.name)
    return intern_string(buf.bytes())
}

function sconv2(b: &bytes::Buffer, s: &Sym, verb: character, mode: FmtMode) {
    if verb == 'L' {
        panic("linksymfmt")
    }
    if s == nil {
        b.write_string("<S>")
        return
    }
    symfmt(b, s, verb, mode)
}

function symfmt(b: &bytes::Buffer, s: &Sym, verb: character, mode: FmtMode) {
    let name = s.name
    {
        let q = pkgqual(s.pkg, verb, mode)
        if q != "" {
            b.write_string(q)
            b.write_byte('.')
        }
    }
    b.write_string(name)
}

// pkgqual returns the qualifier that should be used for printing
// symbols from the given package in the given mode.
// If it returns the empty string, no qualification is needed.
function pkgqual(pkg: &Pkg, verb: character, mode: FmtMode) -> string {
    if pkg == nil {
        return ""
    }
    if verb != 'S' {
        when mode is {
            FMT_GO => {
                if (pkg == builtin_pkg) or (pkg == local_pkg) {
                    return ""
                }
                if (pkg.name != "") and (num_import[pkg.name] > 1) {
                    return strconv::quote(pkg.path)
                }
                return pkg.name
            }
            FMT_DEBUG => {
                return pkg.name
            }
            FMT_TYPE_ID_NAME => {
                return pkg.name
            }
            FMT_TYPE_ID => {
                return pkg.prefix
            }
        }
    }
    return ""
}

//x:linkname basic_type_names cmd/compile/internal/types.BasicTypeNames
export let basic_type_names = ([string]) { TINT: "int", TUINT: "uint", TINT8: "int8", TUINT8: "uint8", TINT16: "int16", TUINT16: "uint16", TINT32: "int32", TUINT32: "uint32", TINT64: "int64", TUINT64: "uint64", TUINTPTR: "uintptr", TFLOAT32: "float32", TFLOAT64: "float64", TCOMPLEX64: "complex64", TCOMPLEX128: "complex128", TBOOL: "bool", TANY: "any", TSTRING: "string", TNIL: "nil", TIDEAL: "untyped number", TBLANK: "blank" }

//x:linkname fmt_buffer_pool cmd/compile/internal/types.fmtBufferPool
let fmt_buffer_pool = sync::Pool { new: function() -> any {
    return &bytes::Buffer {}
} }

// Format implements formatting for a Type.
// The valid formats are:
//
//	%v	Go syntax
//	%+v	Debug syntax: Go syntax with a KIND- prefix for all but builtins.
//	%L	Go syntax for underlying type if t is named
//	%S	short Go syntax: drop leading "func" in function type
//	%-S	special case for method receiver symbol
export function (t: &Type).format(s: fmt::State, verb: character) {
    let mutable mode = FMT_GO
    when verb is {
        'v', 'S', 'L' => {
            if (verb == 'v') and s.flag('+') {
                mode = FMT_DEBUG
            }
            if (verb == 'S') and s.flag('-') {
                mode = FMT_TYPE_ID
            }
            fmt::fprint(s, tconv(t, verb, mode))
        }
        _ => {
            fmt::fprintf(s, "%%!%c(*Type=%p)", verb, t)
        }
    }
}

// String returns the Go syntax for the type t.
export function (t: &Type).string() -> string {
    return tconv(t, 0, FMT_GO)
}

// LinkString returns a string description of t, suitable for use in
// link symbols.
//
// The description corresponds to type identity. That is, for any pair
// of types t1 and t2, Identical(t1, t2) == (t1.LinkString() ==
// t2.LinkString()) is true. Thus it's safe to use as a map key to
// implement a type-identity-keyed map.
export function (t: &Type).link_string() -> string {
    return tconv(t, 0, FMT_TYPE_ID)
}

// NameString generates a user-readable, mostly unique string
// description of t. NameString always returns the same description
// for identical types, even across compilation units.
//
// NameString qualifies identifiers by package name, so it has
// collisions when different packages share the same names and
// identifiers. It also does not distinguish function-scope defined
// types from package-scoped defined types or from each other.
export function (t: &Type).name_string() -> string {
    return tconv(t, 0, FMT_TYPE_ID_NAME)
}

function tconv(t: &Type, verb: character, mode: FmtMode) -> string {
    let buf = assert_as<&bytes::Buffer>(fmt_buffer_pool.get())
    buf.reset()
    defer fmt_buffer_pool.put(buf)
    tconv2(buf, t, verb, mode, nil)
    return intern_string(buf.bytes())
}

// tconv2 writes a string representation of t to b.
// flag and mode control exactly what is printed.
// Any types x that are already in the visited map get printed as @%d where %d=visited[x].
// See #16897 before changing the implementation of tconv.
function tconv2(b: &bytes::Buffer, mutable t: &Type, mutable verb: character, mode: FmtMode, mutable visited: {&Type: integer}) {
    {
        let (off, ok) = visited[t]
        if ok {
            fmt::fprintf(b, "@%d", off)
            return
        }
    }
    if t == nil {
        b.write_string("<T>")
        return
    }
    if t.kind() == TSSA {
        b.write_string(assert_as<string>(t.extra))
        return
    }
    if t.kind() == TTUPLE {
        b.write_string(t.field_type(0).string())
        b.write_byte(',')
        b.write_string(t.field_type(1).string())
        return
    }
    if t.kind() == TRESULTS {
        let tys = assert_as<&Results>(t.extra).types
        for (i, et) in tys {
            if i > 0 {
                b.write_byte(',')
            }
            b.write_string(et.string())
        }
        return
    }
    if (t == any_type) or (t == byte_type) or (t == rune_type) {
        when mode is {
            FMT_TYPE_ID_NAME, FMT_TYPE_ID => {
                t = types[t.kind()]
            }
            _ => {
                sconv2(b, t.sym(), 'S', mode)
                return
            }
        }
    }
    if t == error_type {
        b.write_string("error")
        return
    }
    if t == x_error_type {
        b.write_string("Error")
        return
    }
    if (verb != 'L') and (t.sym() != nil) and (t != types[t.kind()]) {
        if verb != 'S' {
            verb = 'v'
        }
        let mutable sym = t.sym()
        if mode != FMT_TYPE_ID {
            let (base_inner, _) = split_vargen_suffix(sym.name)
            if base_inner.length() < sym.name.length() {
                sym = &Sym { pkg: sym.pkg, name: base_inner }
            }
        }
        sconv2(b, sym, verb, mode)
        return
    }
    if ((t.kind() as integer) < basic_type_names.length()) and (basic_type_names[t.kind()] != "") {
        let mutable name: string = ""
        when t is {
            untyped_bool => {
                name = "untyped bool"
            }
            untyped_string => {
                name = "untyped string"
            }
            untyped_int => {
                name = "untyped int"
            }
            untyped_rune => {
                name = "untyped rune"
            }
            untyped_float => {
                name = "untyped float"
            }
            untyped_complex => {
                name = "untyped complex"
            }
            _ => {
                name = basic_type_names[t.kind()]
            }
        }
        b.write_string(name)
        return
    }
    if mode == FMT_DEBUG {
        b.write_string(t.kind().string())
        b.write_byte('-')
        tconv2(b, t, 'v', FMT_GO, visited)
        return
    }
    if visited == nil {
        visited = ({&Type: integer})::new()
    }
    visited[t] = b.len()
    defer visited.remove(t)
    when t.kind() is {
        TPTR => {
            b.write_byte('*')
            when mode is {
                FMT_TYPE_ID, FMT_TYPE_ID_NAME => {
                    if verb == 'S' {
                        tconv2(b, t.elem(), 'S', mode, visited)
                        return
                    }
                }
            }
            tconv2(b, t.elem(), 'v', mode, visited)
        }
        TARRAY => {
            b.write_byte('[')
            b.write_string(strconv::format_int(t.num_elem(), 10))
            b.write_byte(']')
            tconv2(b, t.elem(), 0, mode, visited)
        }
        TSLICE => {
            b.write_string("[]")
            tconv2(b, t.elem(), 0, mode, visited)
        }
        TCHAN => {
            when t.chan_dir() is {
                CRECV => {
                    b.write_string("<-chan ")
                    tconv2(b, t.elem(), 0, mode, visited)
                }
                CSEND => {
                    b.write_string("chan<- ")
                    tconv2(b, t.elem(), 0, mode, visited)
                }
                _ => {
                    b.write_string("chan ")
                    if (t.elem() != nil) and t.elem().is_chan() and (t.elem().sym() == nil) and (t.elem().chan_dir() == CRECV) {
                        b.write_byte('(')
                        tconv2(b, t.elem(), 0, mode, visited)
                        b.write_byte(')')
                    } else {
                        tconv2(b, t.elem(), 0, mode, visited)
                    }
                }
            }
        }
        TMAP => {
            b.write_string("map[")
            tconv2(b, t.key(), 0, mode, visited)
            b.write_byte(']')
            tconv2(b, t.elem(), 0, mode, visited)
        }
        TINTER => {
            if t.is_empty_interface() {
                b.write_string("interface {}")
                break
            }
            b.write_string("interface {")
            for (i_inner, f) in t.all_methods() {
                if i_inner != 0 {
                    b.write_byte(';')
                }
                b.write_byte(' ')
                when {
                    (f.sym == nil) => {
                        break
                    }
                    f.sym.is_exported() => {
                        sconv2(b, f.sym, 'S', mode)
                    }
                    _ => {
                        let mutable smode = mode
                        if mode != FMT_TYPE_ID_NAME {
                            smode = FMT_TYPE_ID
                        }
                        sconv2(b, f.sym, 'v', smode)
                    }
                }
                tconv2(b, f.type, 'S', mode, visited)
            }
            if t.all_methods().length() != 0 {
                b.write_byte(' ')
            }
            b.write_byte('}')
        }
        TFUNC => {
            if verb == 'S' {
            } else {
                if t.recv() != nil {
                    b.write_string("method")
                    format_params(b, t.recvs(), mode, visited)
                    b.write_byte(' ')
                }
                b.write_string("func")
            }
            format_params(b, t.params(), mode, visited)
            when t.num_results() is {
                0 => {
                }
                1 => {
                    b.write_byte(' ')
                    tconv2(b, t.result(0).type, 0, mode, visited)
                }
                _ => {
                    b.write_byte(' ')
                    format_params(b, t.results(), mode, visited)
                }
            }
        }
        TSTRUCT => {
            {
                let m = t.struct_type().map
                if m != nil {
                    let mt = m.map_type()
                    when t is {
                        mt.group => {
                            b.write_string("map.group[")
                        }
                        _ => {
                            base::fatalf("unknown internal map type")
                        }
                    }
                    tconv2(b, m.key(), 0, mode, visited)
                    b.write_byte(']')
                    tconv2(b, m.elem(), 0, mode, visited)
                    break
                }
            }
            b.write_string("struct {")
            for (i_inner_2, f_inner) in t.fields() {
                if i_inner_2 != 0 {
                    b.write_byte(';')
                }
                b.write_byte(' ')
                fldconv(b, f_inner, 'L', mode, visited, false)
            }
            if t.num_fields() != 0 {
                b.write_byte(' ')
            }
            b.write_byte('}')
        }
        TFORW => {
            b.write_string("undefined")
            if t.sym() != nil {
                b.write_byte(' ')
                sconv2(b, t.sym(), 'v', mode)
            }
        }
        TUNSAFEPTR => {
            b.write_string("unsafe.Pointer")
        }
        TXXX => {
            b.write_string("Txxx")
        }
        _ => {
            b.write_string(t.kind().string())
            b.write_string(" <")
            sconv2(b, t.sym(), 'v', mode)
            b.write_string(">")
        }
    }
}

//x:linkname format_params cmd/compile/internal/types.formatParams
function format_params(b: &bytes::Buffer, params: [&Field], mode: FmtMode, visited: {&Type: integer}) {
    b.write_byte('(')
    let mutable field_verb = 'v'
    when mode is {
        FMT_TYPE_ID, FMT_TYPE_ID_NAME, FMT_GO => {
            field_verb = 'S'
        }
    }
    for (i, param) in params {
        if i != 0 {
            b.write_string(", ")
        }
        fldconv(b, param, field_verb, mode, visited, true)
    }
    b.write_byte(')')
}

function fldconv(b: &bytes::Buffer, f: &Field, verb: character, mode: FmtMode, visited: {&Type: integer}, is_param: boolean) {
    if f == nil {
        b.write_string("<T>")
        return
    }
    let mutable name: string = ""
    let mutable name_sep = " "
    if verb != 'S' {
        let mutable s = f.sym
        if f.embedded != 0 {
            if mode == FMT_TYPE_ID {
                name_sep = " = "
                let mutable typ = f.type
                if typ.is_ptr() {
                    base::assertf(typ.sym() == nil, "embedded pointer type has name: %L", typ)
                    typ = typ.elem()
                }
                let tsym = typ.sym()
                if (tsym != nil) and ((s == tsym) or (tsym.is_exported() and (s.name == tsym.name))) {
                    s = nil
                }
            } else {
                s = nil
            }
        }
        if s != nil {
            if is_param {
                name = fmt::sprint(f.nname)
            } else if verb == 'L' {
                name = s.name
                if not s.is_exported() and (mode != FMT_TYPE_ID_NAME) {
                    name = sconv(s, 0, mode)
                }
            } else {
                name = sconv(s, 0, mode)
            }
        }
    }
    if name != "" {
        b.write_string(name)
        b.write_string(name_sep)
    }
    if f.is_ddd() {
        let mutable et: &Type = nil
        if f.type != nil {
            et = f.type.elem()
        }
        b.write_string("...")
        tconv2(b, et, 0, mode, visited)
    } else {
        tconv2(b, f.type, 0, mode, visited)
    }
    if (verb != 'S') and not is_param and (f.note != "") {
        b.write_string(" ")
        b.write_string(strconv::quote(f.note))
    }
}

//x:linkname split_vargen_suffix cmd/compile/internal/types.SplitVargenSuffix
// SplitVargenSuffix returns name split into a base string and a ·N
// suffix, if any.
export function split_vargen_suffix(name: string) -> (string, string) {
    let mutable i = name.length()
    while (i > 0) and (name[i - 1] >= '0') and (name[i - 1] <= '9') {
        i -= 1
    }
    const DOT = "·"
    if (i >= DOT.length()) and (name[i - DOT.length()..<i] == DOT) {
        i -= DOT.length()
        return (name[..<i], name[i..])
    }
    return (name, "")
}

//x:linkname split_meth_suffix cmd/compile/internal/types.SplitMethSuffix
// SplitMethSuffix returns name split into a defining type name and a .m
// suffix, if any.
export function split_meth_suffix(name: string) -> (string, string) {
    let i = strings::last_index(name, ".")
    if i >= 0 {
        return (name[..<i], name[i..])
    }
    return (name, "")
}

//x:linkname type_hash cmd/compile/internal/types.TypeHash
// TypeHash computes a hash value for type t to use in type switch statements.
export function type_hash(t: &Type) -> uint32 {
    let p = t.link_string()
    let h = hash::sum32((p as [byte]))
    return binary::little_endian.uint32(h[..<4])
}
