// Copyright 2017 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module types

import cmd.internal.obj
import cmd.internal.objabi
import fmt
import strconv
import sync
import unsafe as _

//x:linkname pkg_map_inner cmd/compile/internal/types.pkgMap
// pkgMap maps a package path to a package.
let mutable pkg_map_inner = ({string: &Pkg})::new()

export struct Pkg {
    export path: string `json:"Path"`,
    export name: string `json:"Name"`,
    export prefix: string `json:"Prefix"`,
    export syms: {string: &Sym} `json:"Syms"`,
    unexported_syms: {string: &Sym},
    export pathsym: &obj::LSym `json:"Pathsym"`,
    export direct: boolean `json:"Direct"`,
}

//x:linkname new_pkg cmd/compile/internal/types.NewPkg
// NewPkg returns a new Pkg for the given package path and name.
// Unless name is the empty string, if the package exists already,
// the existing package name and the provided name must match.
export function new_pkg(path: string, name: string) -> &Pkg {
    {
        let p = pkg_map_inner[path]
        if p != nil {
            if (name != "") and (p.name != name) {
                panic(fmt::sprintf("conflicting package names %s and %s for path %q", p.name, name, path))
            }
            return p
        }
    }
    let p_inner = &Pkg {}
    p_inner.path = path
    p_inner.name = name
    if path == "go.shape" {
        p_inner.prefix = path
    } else {
        p_inner.prefix = objabi::path_to_prefix(path)
    }
    p_inner.syms = ({string: &Sym})::new()
    pkg_map_inner[path] = p_inner
    return p_inner
}

//x:linkname pkg_map cmd/compile/internal/types.PkgMap
export function pkg_map() -> {string: &Pkg} {
    return pkg_map_inner
}

let nopkg = &Pkg { syms: ({string: &Sym})::new() }

export function (pkg: &Pkg).lookup(name: string) -> &Sym {
    let (s, _) = pkg.lookup_ok(name)
    return s
}

// LookupOK looks up name in pkg and reports whether it previously existed.
export function (mutable pkg: &Pkg).lookup_ok(name: string) -> (&Sym, boolean) {
    let mutable s: &Sym = nil
    if pkg == nil {
        pkg = nopkg
    }
    {
        let mutable s_inner = pkg.syms[name]
        if s_inner != nil {
            return (s_inner, true)
        }
    }
    s = &Sym { name: name, pkg: pkg }
    pkg.syms[name] = s
    return (s, false)
}

// lookup_unexported returns a package-scoped unexported symbol for name in pkg,
// keeping it distinct from exported selector symbols that may share LocalPkg.
export function (mutable pkg: &Pkg).lookup_unexported(name: string) -> &Sym {
    if pkg == nil {
        pkg = nopkg
    }
    if pkg.unexported_syms == nil {
        pkg.unexported_syms = ({string: &Sym})::new()
    }
    {
        let s = pkg.unexported_syms[name]
        if s != nil {
            return s
        }
    }
    let s = &Sym { name: name, pkg: pkg }
    s.set_exported(false)
    pkg.unexported_syms[name] = s
    return s
}

export function (mutable pkg: &Pkg).lookup_bytes(name: [byte]) -> &Sym {
    if pkg == nil {
        pkg = nopkg
    }
    {
        let s = pkg.syms[(name as string)]
        if s != nil {
            return s
        }
    }
    let str = intern_string(name)
    return pkg.lookup(str)
}

// LookupNum looks up the symbol starting with prefix and ending with
// the decimal n. If prefix is too long, LookupNum panics.
export function (pkg: &Pkg).lookup_num(prefix: string, n: integer) -> &Sym {
    let buf: [byte; 20] = ([byte; 20])::zero()
    buf[..].copy_from(prefix)
    let b = strconv::append_int(buf[..<prefix.length()], (n as int64), 10)
    return pkg.lookup_bytes(b)
}

// Selector looks up a selector identifier.
export function (mutable pkg: &Pkg).selector(name: string) -> &Sym {
    if is_exported(name) {
        pkg = local_pkg
    }
    return pkg.lookup(name)
}

//x:linkname interned_stringsmu cmd/compile/internal/types.internedStringsmu
let mutable interned_stringsmu: sync::Mutex
//x:linkname interned_strings cmd/compile/internal/types.internedStrings
let mutable interned_strings = ({string: string})::new()

//x:linkname intern_string cmd/compile/internal/types.InternString
export function intern_string(b: [byte]) -> string {
    interned_stringsmu.lock()
    let (mutable s, ok) = interned_strings[(b as string)]
    if not ok {
        s = (b as string)
        interned_strings[s] = s
    }
    interned_stringsmu.unlock()
    return s
}
