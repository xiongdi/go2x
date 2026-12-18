// Copyright 2017 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module types

import cmd.compile.internal.base
import cmd.internal.obj
import strings
import unicode
import unicode.utf8
import unsafe as _

// Sym represents an object name in a segmented (pkg, name) namespace.
// Most commonly, this is a Go identifier naming an object declared within a package,
// but Syms are also used to name internal synthesized objects.
//
// As an exception, field and method names that are exported use the Sym
// associated with localpkg instead of the package that declared them. This
// allows using Sym pointer equality to test for Go identifier uniqueness when
// handling selector expressions.
//
// Ideally, Sym should be used for representing Go language constructs,
// while cmd/internal/obj.LSym is used for representing emitted artifacts.
//
// NOTE: In practice, things can be messier than the description above
// for various reasons (historical, convenience).
export struct Sym {
    export linkname: string `json:"Linkname"`,
    export pkg: &Pkg `json:"Pkg"`,
    export name: string `json:"Name"`,
    export def: Object `json:"Def"`,
    flags: Bitset8,
}

const SYM_ON_EXPORT_LIST = 1 << 0
const SYM_UNIQ = 1 << 1
const SYM_SIGGEN = 1 << 2
const SYM_ASM = 1 << 3
const SYM_FUNC = 1 << 4
const SYM_EXPORT_OVERRIDE = 32
const SYM_EXPORT_VALUE = 64

export function (sym: &Sym).on_export_list() -> boolean {
    return (sym.flags & SYM_ON_EXPORT_LIST) != 0
}

export function (sym: &Sym).uniq() -> boolean {
    return (sym.flags & SYM_UNIQ) != 0
}

export function (sym: &Sym).siggen() -> boolean {
    return (sym.flags & SYM_SIGGEN) != 0
}

export function (sym: &Sym).asm() -> boolean {
    return (sym.flags & SYM_ASM) != 0
}

export function (sym: &Sym).func() -> boolean {
    return (sym.flags & SYM_FUNC) != 0
}

export function (sym: &Sym).set_on_export_list(b: boolean) {
    sym.flags.set(SYM_ON_EXPORT_LIST, b)
}

export function (sym: &Sym).set_uniq(b: boolean) {
    sym.flags.set(SYM_UNIQ, b)
}

export function (sym: &Sym).set_siggen(b: boolean) {
    sym.flags.set(SYM_SIGGEN, b)
}

export function (sym: &Sym).set_asm(b: boolean) {
    sym.flags.set(SYM_ASM, b)
}

export function (sym: &Sym).set_func(b: boolean) {
    sym.flags.set(SYM_FUNC, b)
}

export function (sym: &Sym).set_exported(b: boolean) {
    sym.flags.set(SYM_EXPORT_OVERRIDE, true)
    sym.flags.set(SYM_EXPORT_VALUE, b)
}

export function (sym: &Sym).is_exported() -> boolean {
    if (sym.flags & SYM_EXPORT_OVERRIDE) != 0 {
        return (sym.flags & SYM_EXPORT_VALUE) != 0
    }
    return is_exported(sym.name)
}

export function (sym: &Sym).is_blank() -> boolean {
    return (sym != nil) and (sym.name == "_")
}

// Deprecated: This method should not be used directly. Instead, use a
// higher-level abstraction that directly returns the linker symbol
// for a named object. For example, reflectdata.TypeLinksym(t) instead
// of reflectdata.TypeSym(t).Linksym().
export function (sym: &Sym).linksym() -> &obj::LSym {
    let mutable abi = obj::ABI0
    if sym.func() {
        abi = obj::ABI_INTERNAL
    }
    return sym.linksym_abi(abi)
}

// Deprecated: This method should not be used directly. Instead, use a
// higher-level abstraction that directly returns the linker symbol
// for a named object. For example, (*ir.Name).LinksymABI(abi) instead
// of (*ir.Name).Sym().LinksymABI(abi).
export function (sym: &Sym).linksym_abi(abi: obj::ABI) -> &obj::LSym {
    if sym == nil {
        base::fatalf("nil symbol")
    }
    if sym.linkname != "" {
        return base::linkname(sym.linkname, abi)
    }
    return base::pkg_linksym(sym.pkg.prefix, sym.name, abi)
}

//x:linkname compare_syms cmd/compile/internal/types.CompareSyms
// CompareSyms return the ordering of a and b, as for [cmp.Compare].
//
// Symbols are ordered exported before non-exported, then by name, and
// finally (for non-exported symbols) by package path.
export function compare_syms(a: &Sym, b: &Sym) -> integer {
    if a == b {
        return 0
    }
    if a == nil {
        return -1
    }
    if b == nil {
        return +1
    }
    let ea = a.is_exported()
    let eb = b.is_exported()
    if ea != eb {
        if ea {
            return -1
        } else {
            return +1
        }
    }
    {
        let r = strings::compare(a.name, b.name)
        if r != 0 {
            return r
        }
    }
    if not ea {
        return strings::compare(a.pkg.path, b.pkg.path)
    }
    return 0
}

//x:linkname is_exported cmd/compile/internal/types.IsExported
// IsExported reports whether name is an exported Go symbol (that is,
// whether it begins with an upper-case letter).
export function is_exported(name: string) -> boolean {
    {
        let r = name[0]
        if r < utf8::RUNE_SELF {
            return ('A' <= r) and (r <= 'Z')
        }
    }
    let (r_inner, _) = utf8::decode_rune_in_string(name)
    return unicode::is_upper(r_inner)
}
