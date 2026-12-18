// Copyright 2009 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module reflectdata

import encoding.binary
import fmt
import internal.abi
import slices
import sort
import strings
import sync
import cmd.compile.internal.base
import cmd.compile.internal.bitvec
import cmd.compile.internal.compare
import cmd.compile.internal.ir
import cmd.compile.internal.objw
import cmd.compile.internal.rttype
import cmd.compile.internal.staticdata
import cmd.compile.internal.typebits
import cmd.compile.internal.typecheck
import cmd.compile.internal.types
import cmd.internal.obj
import cmd.internal.objabi
import cmd.internal.src
import unsafe as _

struct PtabEntry {
    s: &types::Sym,
    t: &types::Type,
}

// runtime interface and reflection data structures
// protects signatset and signatslice
let mutable signatmu: sync::Mutex
// Tracking which types need runtime type descriptor
let mutable signatset = ({&types::Type: struct {}})::new()
// Queue of types wait to be generated runtime type descriptor
let mutable signatslice: [TypeAndStr]
let mutable gcsymmu: sync::Mutex
let mutable gcsymset = ({&types::Type: struct {}})::new()

struct TypeSig {
    name: &types::Sym,
    isym: &obj::LSym,
    tsym: &obj::LSym,
    type_: &types::Type,
    mtype: &types::Type,
}

//x:linkname common_size cmd/compile/internal/reflectdata.commonSize
function common_size() -> integer {
    return (rttype::type_.size() as integer)
}

//x:linkname uncommon_size cmd/compile/internal/reflectdata.uncommonSize
function uncommon_size(t: &types::Type) -> integer {
    if (t.sym() == nil) and (methods(t).length() == 0) {
        return 0
    }
    return (rttype::uncommon_type.size() as integer)
}

function makefield(name: string, t: &types::Type) -> &types::Field {
    let sym = (nil as (&types::Pkg)).lookup(name)
    return types::new_field(src::no_x_pos, sym, t)
}

// methods returns the methods of the non-interface type t, sorted by name.
// Generates stub functions as needed.
function methods(t: &types::Type) -> [&TypeSig] {
    if t.has_shape() {
        return nil
    }
    let mt = types::receiver_base_type(t)
    if mt == nil {
        return nil
    }
    typecheck::calc_methods(mt)
    let mutable ms: [&TypeSig] = nil
    for f in mt.all_methods() {
        if f.sym == nil {
            base::fatalf("method with no sym on %v", mt)
        }
        if not f.is_method() {
            base::fatalf("non-method on %v method %v %v", mt, f.sym, f)
        }
        if f.type.recv() == nil {
            base::fatalf("receiver with no type on %v method %v %v", mt, f.sym, f)
        }
        if f.nointerface() and not t.is_fully_instantiated() {
            continue
        }
        if not types::is_method_applicable(t, f) {
            continue
        }
        let sig = &TypeSig { name: f.sym, isym: method_wrapper(t, f, true), tsym: method_wrapper(t, f, false), type_: typecheck::new_method_type(f.type, t), mtype: typecheck::new_method_type(f.type, nil) }
        if f.nointerface() {
            continue
        }
        ms = ms.appending(sig)
    }
    return ms
}

// imethods returns the methods of the interface type t, sorted by name.
function imethods(t: &types::Type) -> [&TypeSig] {
    let mutable methods_inner: [&TypeSig] = nil
    for f in t.all_methods() {
        if (f.type.kind() != types::TFUNC) or (f.sym == nil) {
            continue
        }
        if f.sym.is_blank() {
            base::fatalf("unexpected blank symbol in interface method set")
        }
        {
            let n = methods_inner.length()
            if n > 0 {
                let last = methods_inner[n - 1]
                if types::compare_syms(last.name, f.sym) >= 0 {
                    base::fatalf("sigcmp vs sortinter %v %v", last.name, f.sym)
                }
            }
        }
        let sig = &TypeSig { name: f.sym, mtype: f.type, type_: typecheck::new_method_type(f.type, nil) }
        methods_inner = methods_inner.appending(sig)
        method_wrapper(t, f, false)
    }
    return methods_inner
}

function dimportpath(p: &types::Pkg) {
    if p.pathsym != nil {
        return
    }
    if (p == types::local_pkg) and (base::ctxt.pkgpath == "") {
        panic("missing pkgpath")
    }
    if (base::ctxt.pkgpath == "runtime") and (p == ir::pkgs.runtime) {
        return
    }
    let s = base::ctxt.lookup("type:.importpath." + p.prefix + ".")
    let ot = dname_data(s, 0, p.path, "", nil, false, false)
    objw::global(s, (ot as int32), obj::DUPOK | obj::RODATA)
    s.set(obj::ATTR_CONTENT_ADDRESSABLE, true)
    s.align = 1
    p.pathsym = s
}

function dgopkgpath(mutable c: rttype::Cursor, pkg: &types::Pkg) {
    c = c.field("Bytes")
    if pkg == nil {
        c.write_ptr(nil)
        return
    }
    dimportpath(pkg)
    c.write_ptr(pkg.pathsym)
}

//x:linkname dgopkgpath_off cmd/compile/internal/reflectdata.dgopkgpathOff
// dgopkgpathOff writes an offset relocation to the pkg path symbol to c.
function dgopkgpath_off(c: rttype::Cursor, pkg: &types::Pkg) {
    if pkg == nil {
        c.write_int32(0)
        return
    }
    dimportpath(pkg)
    c.write_sym_ptr_off(pkg.pathsym, false)
}

//x:linkname dname_field cmd/compile/internal/reflectdata.dnameField
// dnameField dumps a reflect.name for a struct field.
function dname_field(c: rttype::Cursor, spkg: &types::Pkg, ft: &types::Field) {
    if not ft.sym.is_exported() and (ft.sym.pkg != spkg) {
        base::fatalf("package mismatch for %v", ft.sym)
    }
    let nsym = dname(ft.sym.name, ft.note, nil, ft.sym.is_exported(), ft.embedded != 0)
    c.field("Bytes").write_ptr(nsym)
}

//x:linkname dname_data cmd/compile/internal/reflectdata.dnameData
// dnameData writes the contents of a reflect.name into s at offset ot.
function dname_data(s: &obj::LSym, mutable ot: integer, name: string, tag: string, pkg: &types::Pkg, exported: boolean, embedded: boolean) -> integer {
    if name.length() >= (1 << 29) {
        base::fatalf("name too long: %d %s...", name.length(), name[..<1024])
    }
    if tag.length() >= (1 << 29) {
        base::fatalf("tag too long: %d %s...", tag.length(), tag[..<1024])
    }
    let name_len: [byte; binary::MAX_VARINT_LEN64] = ([byte; binary::MAX_VARINT_LEN64])::zero()
    let name_len_len = binary::put_uvarint(name_len[..], (name.length() as uint64))
    let tag_len: [byte; binary::MAX_VARINT_LEN64] = ([byte; binary::MAX_VARINT_LEN64])::zero()
    let tag_len_len = binary::put_uvarint(tag_len[..], (tag.length() as uint64))
    let mutable bits: byte = 0
    let mutable l = 1 + name_len_len + name.length()
    if exported {
        bits |= 1 << 0
    }
    if tag.length() > 0 {
        l += tag_len_len + tag.length()
        bits |= 1 << 1
    }
    if pkg != nil {
        bits |= 1 << 2
    }
    if embedded {
        bits |= 1 << 3
    }
    let b = ([byte])::with_length(l)
    b[0] = bits
    b[1..].copy_from(name_len[..<name_len_len])
    b[1 + name_len_len..].copy_from(name)
    if tag.length() > 0 {
        let tb = b[1 + name_len_len + name.length()..]
        tb.copy_from(tag_len[..<tag_len_len])
        tb[tag_len_len..].copy_from(tag)
    }
    ot = (s.write_bytes(base::ctxt, (ot as int64), b) as integer)
    if pkg != nil {
        let c = rttype::new_cursor(s, (ot as int64), types::types[types::TUINT32])
        dgopkgpath_off(c, pkg)
        ot += 4
    }
    return ot
}

//x:linkname dname_count cmd/compile/internal/reflectdata.dnameCount
let mutable dname_count: integer

// dname creates a reflect.name for a struct field or method.
function dname(name: string, tag: string, pkg: &types::Pkg, exported: boolean, embedded: boolean) -> &obj::LSym {
    let mutable sname = "type:.namedata."
    if pkg == nil {
        if name == "" {
            if exported {
                sname += "-noname-exported." + tag
            } else {
                sname += "-noname-unexported." + tag
            }
        } else {
            if exported {
                sname += name + "." + tag
            } else {
                sname += name + "-" + tag
            }
        }
    } else {
        sname = fmt::sprintf("%s%s.%d", sname, types::local_pkg.prefix, dname_count)
        dname_count += 1
    }
    if embedded {
        sname += ".embedded"
    }
    let s = base::ctxt.lookup(sname)
    if s.p.length() > 0 {
        return s
    }
    let ot = dname_data(s, 0, name, tag, pkg, exported, embedded)
    objw::global(s, (ot as int32), obj::DUPOK | obj::RODATA)
    s.set(obj::ATTR_CONTENT_ADDRESSABLE, true)
    s.align = 1
    return s
}

// dextratype dumps the fields of a runtime.uncommontype.
// dataAdd is the offset in bytes after the header where the
// backing array of the []method field should be written.
function dextratype(lsym: &obj::LSym, off: int64, t: &types::Type, mutable data_add: integer) {
    let m = methods(t)
    if (t.sym() == nil) and (m.length() == 0) {
        base::fatalf("extra requested of type with no extra info %v", t)
    }
    let noff = types::round_up(off, (types::ptr_size as int64))
    if noff != off {
        base::fatalf("unexpected alignment in dextratype for %v", t)
    }
    for a in m {
        write_type(a.type_)
    }
    let c = rttype::new_cursor(lsym, off, rttype::uncommon_type)
    dgopkgpath_off(c.field("PkgPath"), type_pkg(t))
    data_add += uncommon_size(t)
    let mcount = m.length()
    if mcount != ((mcount as uint16) as integer) {
        base::fatalf("too many methods on %v: %d", t, mcount)
    }
    let xcount = sort::search(mcount, function(i: integer) -> boolean {
        return not m[i].name.is_exported()
    })
    if data_add != ((data_add as uint32) as integer) {
        base::fatalf("methods are too far away on %v: %d", t, data_add)
    }
    c.field("Mcount").write_uint16((mcount as uint16))
    c.field("Xcount").write_uint16((xcount as uint16))
    c.field("Moff").write_uint32((data_add as uint32))
    let array = rttype::new_array_cursor(lsym, off + (data_add as int64), rttype::method, mcount)
    for (i_inner, a_inner) in m {
        let exported = a_inner.name.is_exported()
        let mutable pkg: &types::Pkg = nil
        if not exported and (a_inner.name.pkg != type_pkg(t)) {
            pkg = a_inner.name.pkg
        }
        let nsym = dname(a_inner.name.name, "", pkg, exported, false)
        let e = array.elem(i_inner)
        e.field("Name").write_sym_ptr_off(nsym, false)
        dmethodptr_off(e.field("Mtyp"), write_type(a_inner.mtype))
        dmethodptr_off(e.field("Ifn"), a_inner.isym)
        dmethodptr_off(e.field("Tfn"), a_inner.tsym)
    }
}

//x:linkname type_pkg cmd/compile/internal/reflectdata.typePkg
function type_pkg(t: &types::Type) -> &types::Pkg {
    let mutable tsym = t.sym()
    if tsym == nil {
        when t.kind() is {
            types::TARRAY, types::TSLICE, types::TPTR, types::TCHAN => {
                if t.elem() != nil {
                    tsym = t.elem().sym()
                }
            }
        }
    }
    if (tsym != nil) and (tsym.pkg != types::builtin_pkg) {
        return tsym.pkg
    }
    return nil
}

//x:linkname dmethodptr_off cmd/compile/internal/reflectdata.dmethodptrOff
function dmethodptr_off(c: rttype::Cursor, x: &obj::LSym) {
    c.write_int32(0)
    c.reloc(obj::Reloc { type: objabi::R_METHODOFF, sym: x })
}

let kinds = ([abi::Kind]) { types::TINT: abi::INT, types::TUINT: abi::UINT, types::TINT8: abi::INT8, types::TUINT8: abi::UINT8, types::TINT16: abi::INT16, types::TUINT16: abi::UINT16, types::TINT32: abi::INT32, types::TUINT32: abi::UINT32, types::TINT64: abi::INT64, types::TUINT64: abi::UINT64, types::TUINTPTR: abi::UINTPTR, types::TFLOAT32: abi::FLOAT32, types::TFLOAT64: abi::FLOAT64, types::TBOOL: abi::BOOL, types::TSTRING: abi::STRING, types::TPTR: abi::POINTER, types::TSTRUCT: abi::STRUCT, types::TINTER: abi::INTERFACE, types::TCHAN: abi::CHAN, types::TMAP: abi::MAP, types::TARRAY: abi::ARRAY, types::TSLICE: abi::SLICE, types::TFUNC: abi::FUNC, types::TCOMPLEX64: abi::COMPLEX64, types::TCOMPLEX128: abi::COMPLEX128, types::TUNSAFEPTR: abi::UNSAFE_POINTER }

//x:linkname abi_kind_of_type cmd/compile/internal/reflectdata.ABIKindOfType
export function abi_kind_of_type(t: &types::Type) -> abi::Kind {
    return kinds[t.kind()]
}

let mutable memhashvarlen: &obj::LSym
let mutable memequalvarlen: &obj::LSym

// dcommontype dumps the contents of a reflect.rtype (runtime._type) to c.
function dcommontype(c: rttype::Cursor, t: &types::Type) {
    types::calc_size(t)
    let eqfunc = geneq(t)
    let mutable sptr_weak = true
    let mutable sptr: &obj::LSym = nil
    if not t.is_ptr() or t.is_ptr_elem() {
        let tptr = types::new_ptr(t)
        if (t.sym() != nil) or (methods(tptr) != nil) {
            sptr_weak = false
        }
        sptr = write_type(tptr)
    }
    let (gcsym, on_demand, ptrdata) = dgcsym(t, true, true)
    if not on_demand {
        gcsymset.remove(t)
    }
    c.field("Size_").write_uintptr((t.size() as uint64))
    c.field("PtrBytes").write_uintptr((ptrdata as uint64))
    c.field("Hash").write_uint32(types::type_hash(t))
    let mutable tflag: abi::TFlag = 0
    if uncommon_size(t) != 0 {
        tflag |= abi::T_FLAG_UNCOMMON
    }
    if (t.sym() != nil) and (t.sym().name != "") {
        tflag |= abi::T_FLAG_NAMED
    }
    if compare::is_regular_memory(t) {
        tflag |= abi::T_FLAG_REGULAR_MEMORY
    }
    if on_demand {
        tflag |= abi::T_FLAG_GC_MASK_ON_DEMAND
    }
    let mutable exported = false
    let mutable p = t.name_string()
    if not strings::has_prefix(p, "*") {
        p = "*" + p
        tflag |= abi::T_FLAG_EXTRA_STAR
        if t.sym() != nil {
            exported = t.sym().is_exported()
        }
    } else {
        if (t.elem() != nil) and (t.elem().sym() != nil) {
            exported = t.elem().sym().is_exported()
        }
    }
    if types::is_direct_iface(t) {
        tflag |= abi::T_FLAG_DIRECT_IFACE
    }
    if tflag != ((tflag as uint8) as abi::TFlag) {
        panic("Unexpected change in size of abi.TFlag")
    }
    c.field("TFlag").write_uint8((tflag as uint8))
    let mutable i = ((t.alignment() as uint8) as integer)
    if i == 0 {
        i = 1
    }
    if (i & (i - 1)) != 0 {
        base::fatalf("invalid alignment %d for %v", (t.alignment() as uint8), t)
    }
    c.field("Align_").write_uint8((t.alignment() as uint8))
    c.field("FieldAlign_").write_uint8((t.alignment() as uint8))
    c.field("Kind_").write_uint8((abi_kind_of_type(t) as uint8))
    c.field("Equal").write_ptr(eqfunc)
    c.field("GCData").write_ptr(gcsym)
    let nsym = dname(p, "", nil, exported, false)
    c.field("Str").write_sym_ptr_off(nsym, false)
    c.field("PtrToThis").write_sym_ptr_off(sptr, sptr_weak)
}

//x:linkname track_sym cmd/compile/internal/reflectdata.TrackSym
// TrackSym returns the symbol for tracking use of field/method f, assumed
// to be a member of struct/interface type t.
export function track_sym(t: &types::Type, f: &types::Field) -> &obj::LSym {
    return base::pkg_linksym("go:track", t.link_string() + "." + f.sym.name, obj::ABI0)
}

//x:linkname type_sym_prefix cmd/compile/internal/reflectdata.TypeSymPrefix
export function type_sym_prefix(prefix: string, t: &types::Type) -> &types::Sym {
    let p = prefix + "." + t.link_string()
    let s = types::type_sym_lookup(p)
    signatmu.lock()
    need_runtime_type(t)
    signatmu.unlock()
    return s
}

//x:linkname type_sym cmd/compile/internal/reflectdata.TypeSym
export function type_sym(t: &types::Type) -> &types::Sym {
    if (t == nil) or (t.is_ptr() and (t.elem() == nil)) or t.is_untyped() {
        base::fatalf("TypeSym %v", t)
    }
    if (t.kind() == types::TFUNC) and (t.recv() != nil) {
        base::fatalf("misuse of method type: %v", t)
    }
    let s = types::type_sym(t)
    signatmu.lock()
    need_runtime_type(t)
    signatmu.unlock()
    return s
}

//x:linkname type_linksym_prefix cmd/compile/internal/reflectdata.TypeLinksymPrefix
export function type_linksym_prefix(prefix: string, t: &types::Type) -> &obj::LSym {
    return type_sym_prefix(prefix, t).linksym()
}

//x:linkname type_linksym_lookup cmd/compile/internal/reflectdata.TypeLinksymLookup
export function type_linksym_lookup(name: string) -> &obj::LSym {
    return types::type_sym_lookup(name).linksym()
}

//x:linkname type_linksym cmd/compile/internal/reflectdata.TypeLinksym
export function type_linksym(t: &types::Type) -> &obj::LSym {
    let lsym = type_sym(t).linksym()
    signatmu.lock()
    if lsym.extra == nil {
        let ti = lsym.new_type_info()
        ti.type = t
    }
    signatmu.unlock()
    return lsym
}

//x:linkname type_ptr_at cmd/compile/internal/reflectdata.TypePtrAt
// TypePtrAt returns an expression that evaluates to the
// *runtime._type value for t.
export function type_ptr_at(pos: src::XPos, t: &types::Type) -> &ir::AddrExpr {
    return typecheck::linksym_addr(pos, type_linksym(t), types::types[types::TUINT8])
}

//x:linkname i_tab_lsym cmd/compile/internal/reflectdata.ITabLsym
// ITabLsym returns the LSym representing the itab for concrete type typ implementing
// interface iface. A dummy tab will be created in the unusual case where typ doesn't
// implement iface. Normally, this wouldn't happen, because the typechecker would
// have reported a compile-time error. This situation can only happen when the
// destination type of a type assert or a type in a type switch is parameterized, so
// it may sometimes, but not always, be a type that can't implement the specified
// interface.
export function i_tab_lsym(typ: &types::Type, iface: &types::Type) -> &obj::LSym {
    return itab_lsym(typ, iface, true)
}

//x:linkname itab_lsym cmd/compile/internal/reflectdata.itabLsym
function itab_lsym(typ: &types::Type, iface: &types::Type, allow_non_implement: boolean) -> &obj::LSym {
    let (s, existed) = ir::pkgs.itab.lookup_ok(typ.link_string() + "," + iface.link_string())
    let lsym = s.linksym()
    signatmu.lock()
    if lsym.extra == nil {
        let ii = lsym.new_itab_info()
        ii.type = typ
    }
    signatmu.unlock()
    if not existed {
        write_i_tab(lsym, typ, iface, allow_non_implement)
    }
    return lsym
}

//x:linkname i_tab_addr_at cmd/compile/internal/reflectdata.ITabAddrAt
// ITabAddrAt returns an expression that evaluates to the
// *runtime.itab value for concrete type typ implementing interface
// iface.
export function i_tab_addr_at(pos: src::XPos, typ: &types::Type, iface: &types::Type) -> &ir::AddrExpr {
    let lsym = itab_lsym(typ, iface, false)
    return typecheck::linksym_addr(pos, lsym, types::types[types::TUINT8])
}

// needkeyupdate reports whether map updates with t as a key
// need the key to be updated.
function needkeyupdate(t: &types::Type) -> boolean {
    when t.kind() is {
        types::TBOOL, types::TINT, types::TUINT, types::TINT8, types::TUINT8, types::TINT16, types::TUINT16, types::TINT32, types::TUINT32, types::TINT64, types::TUINT64, types::TUINTPTR, types::TPTR, types::TUNSAFEPTR, types::TCHAN => {
            return false
        }
        types::TFLOAT32, types::TFLOAT64, types::TCOMPLEX64, types::TCOMPLEX128, types::TINTER, types::TSTRING => {
            return true
        }
        types::TARRAY => {
            return needkeyupdate(t.elem())
        }
        types::TSTRUCT => {
            for t1 in t.fields() {
                if needkeyupdate(t1.type) {
                    return true
                }
            }
            return false
        }
        _ => {
            base::fatalf("bad type for map key: %v", t)
            return true
        }
    }
}

//x:linkname hash_might_panic cmd/compile/internal/reflectdata.hashMightPanic
// hashMightPanic reports whether the hash of a map key of type t might panic.
function hash_might_panic(t: &types::Type) -> boolean {
    when t.kind() is {
        types::TINTER => {
            return true
        }
        types::TARRAY => {
            return hash_might_panic(t.elem())
        }
        types::TSTRUCT => {
            for t1 in t.fields() {
                if hash_might_panic(t1.type) {
                    return true
                }
            }
            return false
        }
        _ => {
            return false
        }
    }
}

//x:linkname formal_type cmd/compile/internal/reflectdata.formalType
// formalType replaces predeclared aliases with real types.
// They've been separate internally to make error messages
// better, but we have to merge them in the reflect tables.
function formal_type(t: &types::Type) -> &types::Type {
    when t is {
        types::any_type, types::byte_type, types::rune_type => {
            return types::types[t.kind()]
        }
    }
    return t
}

//x:linkname write_type cmd/compile/internal/reflectdata.writeType
function write_type(mutable t: &types::Type) -> &obj::LSym {
    t = formal_type(t)
    if t.is_untyped() {
        base::fatalf("writeType %v", t)
    }
    let s = types::type_sym(t)
    let lsym = s.linksym()
    let mutable tbase = t
    if t.is_ptr() and (t.sym() == nil) and (t.elem().sym() != nil) {
        tbase = t.elem()
    }
    if tbase.kind() == types::TFORW {
        base::fatalf("unresolved defined type: %v", tbase)
    }
    {
        let sym = tbase.sym()
        if (sym != nil) and (sym.pkg == ir::pkgs.runtime) {
            return lsym
        }
    }
    if s.siggen() {
        return lsym
    }
    s.set_siggen(true)
    if not tbase.has_shape() {
        type_linksym(t)
    }
    if not need_emit(tbase) {
        {
            let i = typecheck::base_type_index(t)
            if i >= 0 {
                lsym.pkg = tbase.sym().pkg.prefix
                lsym.sym_idx = (i as int32)
                lsym.set(obj::ATTR_INDEXED, true)
            }
        }
        return lsym
    }
    let extra = (t.sym() != nil) or (methods(t).length() != 0)
    let mutable rt: &types::Type = nil
    let mutable data_add = 0
    when t.kind() is {
        _ => {
            rt = rttype::type_
        }
        types::TARRAY => {
            rt = rttype::array_type
        }
        types::TSLICE => {
            rt = rttype::slice_type
        }
        types::TCHAN => {
            rt = rttype::chan_type
        }
        types::TFUNC => {
            rt = rttype::func_type
            data_add = (t.num_recvs() + t.num_params() + t.num_results()) * types::ptr_size
        }
        types::TINTER => {
            rt = rttype::interface_type
            data_add = imethods(t).length() * (rttype::i_method.size() as integer)
        }
        types::TMAP => {
            rt = rttype::map_type
        }
        types::TPTR => {
            rt = rttype::ptr_type
        }
        types::TSTRUCT => {
            rt = rttype::struct_type
            data_add = t.num_fields() * (rttype::struct_field.size() as integer)
        }
    }
    let b = rt.size()
    let mutable c = b
    if extra {
        c = b + rttype::uncommon_type.size()
    }
    let d = c + (data_add as int64)
    let e = d + ((methods(t).length() as int64) * rttype::method.size())
    let c_inner = rttype::new_cursor(lsym, 0, rt)
    if rt == rttype::type_ {
        dcommontype(c_inner, t)
    } else {
        dcommontype(c_inner.field("Type"), t)
    }
    when t.kind() is {
        types::TARRAY => {
            let s1 = write_type(t.elem())
            let t2 = types::new_slice(t.elem())
            let s2 = write_type(t2)
            c_inner.field("Elem").write_ptr(s1)
            c_inner.field("Slice").write_ptr(s2)
            c_inner.field("Len").write_uintptr((t.num_elem() as uint64))
        }
        types::TSLICE => {
            let s1_inner = write_type(t.elem())
            c_inner.field("Elem").write_ptr(s1_inner)
        }
        types::TCHAN => {
            let s1_inner_2 = write_type(t.elem())
            c_inner.field("Elem").write_ptr(s1_inner_2)
            c_inner.field("Dir").write_int((t.chan_dir() as int64))
        }
        types::TFUNC => {
            for t1 in t.recv_params_results() {
                write_type(t1.type)
            }
            let in_count = t.num_recvs() + t.num_params()
            let mutable out_count = t.num_results()
            if t.is_variadic() {
                out_count |= 1 << 15
            }
            c_inner.field("InCount").write_uint16((in_count as uint16))
            c_inner.field("OutCount").write_uint16((out_count as uint16))
            let typs = t.recv_params_results()
            let array = rttype::new_array_cursor(lsym, c, types::types[types::TUNSAFEPTR], typs.length())
            for (i_inner, t1_inner) in typs {
                array.elem(i_inner).write_ptr(write_type(t1_inner.type))
            }
        }
        types::TINTER => {
            let m = imethods(t)
            let n = m.length()
            for a in m {
                write_type(a.type_)
            }
            let mutable tpkg: &types::Pkg = nil
            if (t.sym() != nil) and (t != types::types[t.kind()]) and (t != types::error_type) and (t != types::x_error_type) {
                tpkg = t.sym().pkg
            }
            dgopkgpath(c_inner.field("PkgPath"), tpkg)
            c_inner.field("Methods").write_slice(lsym, c, (n as int64), (n as int64))
            let array_inner = rttype::new_array_cursor(lsym, c, rttype::i_method, n)
            for (i_inner_2, a_inner) in m {
                let exported = a_inner.name.is_exported()
                let mutable pkg: &types::Pkg = nil
                if not exported and (a_inner.name.pkg != tpkg) {
                    pkg = a_inner.name.pkg
                }
                let nsym = dname(a_inner.name.name, "", pkg, exported, false)
                let e_inner = array_inner.elem(i_inner_2)
                e_inner.field("Name").write_sym_ptr_off(nsym, false)
                e_inner.field("Typ").write_sym_ptr_off(write_type(a_inner.type_), false)
            }
        }
        types::TMAP => {
            write_map_type(t, lsym, c_inner)
        }
        types::TPTR => {
            if t.elem().kind() == types::TANY {
                base::fatalf("bad pointer base type")
            }
            let s1_inner_3 = write_type(t.elem())
            c_inner.field("Elem").write_ptr(s1_inner_3)
        }
        types::TSTRUCT => {
            let fields = t.fields()
            for t1_inner_2 in fields {
                write_type(t1_inner_2.type)
            }
            let mutable spkg: &types::Pkg = nil
            for f in fields {
                if not f.sym.is_exported() {
                    spkg = f.sym.pkg
                    break
                }
            }
            dgopkgpath(c_inner.field("PkgPath"), spkg)
            c_inner.field("Fields").write_slice(lsym, c, (fields.length() as int64), (fields.length() as int64))
            let array_inner_2 = rttype::new_array_cursor(lsym, c, rttype::struct_field, fields.length())
            for (i_inner_3, f_inner) in fields {
                let e_inner_2 = array_inner_2.elem(i_inner_3)
                dname_field(e_inner_2.field("Name"), spkg, f_inner)
                e_inner_2.field("Typ").write_ptr(write_type(f_inner.type))
                e_inner_2.field("Offset").write_uintptr((f_inner.offset as uint64))
            }
        }
    }
    if extra {
        dextratype(lsym, b, t, data_add)
    }
    let mutable dupok = 0
    if (tbase.sym() == nil) or tbase.is_fully_instantiated() or tbase.has_shape() {
        dupok = obj::DUPOK
    }
    objw::global(lsym, (e as int32), ((dupok | obj::RODATA) as int16))
    let mutable keep = base::ctxt.flag_dynlink
    if not keep and (t.sym() == nil) {
        when t.kind() is {
            types::TPTR, types::TARRAY, types::TCHAN, types::TFUNC, types::TMAP, types::TSLICE, types::TSTRUCT => {
                keep = true
            }
        }
    }
    if types::type_has_no_alg(t) {
        keep = false
    }
    lsym.set(obj::ATTR_MAKE_TYPELINK, keep)
    lsym.align = (types::ptr_size as int16)
    return lsym
}

//x:linkname interface_method_offset cmd/compile/internal/reflectdata.InterfaceMethodOffset
// InterfaceMethodOffset returns the offset of the i-th method in the interface
// type descriptor, ityp.
export function interface_method_offset(ityp: &types::Type, i: int64) -> int64 {
    return ((common_size() + (4 * types::ptr_size) + uncommon_size(ityp)) as int64) + (i * 8)
}

//x:linkname need_runtime_type cmd/compile/internal/reflectdata.NeedRuntimeType
// NeedRuntimeType ensures that a runtime type descriptor is emitted for t.
export function need_runtime_type(t: &types::Type) {
    {
        let (_, ok) = signatset[t]
        if not ok {
            signatset[t] = struct {} {}
            signatslice = signatslice.appending(TypeAndStr { t: t, short: types::type_sym_name(t), regular: t.string() })
        }
    }
}

//x:linkname write_runtime_types cmd/compile/internal/reflectdata.WriteRuntimeTypes
export function write_runtime_types() {
    while signatslice.length() > 0 {
        let signats = signatslice
        slices::sort_func(signats, types_str_cmp)
        for ts in signats {
            let t = ts.t
            write_type(t)
            if t.sym() != nil {
                write_type(types::new_ptr(t))
            }
        }
        signatslice = signatslice[signats.length()..]
    }
}

//x:linkname write_gc_symbols cmd/compile/internal/reflectdata.WriteGCSymbols
export function write_gc_symbols() {
    let mutable gcsyms = ([TypeAndStr])::with_capacity(gcsymset.length())
    for t in gcsymset.keys() {
        gcsyms = gcsyms.appending(TypeAndStr { t: t, short: types::type_sym_name(t), regular: t.string() })
    }
    slices::sort_func(gcsyms, types_str_cmp)
    for ts in gcsyms {
        dgcsym(ts.t, true, false)
    }
}

//x:linkname write_i_tab cmd/compile/internal/reflectdata.writeITab
// writeITab writes the itab for concrete type typ implementing interface iface. If
// allowNonImplement is true, allow the case where typ does not implement iface, and just
// create a dummy itab with zeroed-out method entries.
function write_i_tab(lsym: &obj::LSym, typ: &types::Type, iface: &types::Type, allow_non_implement: boolean) {
    let (oldpos, oldfn) = (base::pos, ir::cur_func)
    defer function() {
        (base::pos, ir::cur_func) = (oldpos, oldfn)
    }()
    if (typ == nil) or (typ.is_ptr() and (typ.elem() == nil)) or typ.is_untyped() or (iface == nil) or not iface.is_interface() or iface.is_empty_interface() {
        base::fatalf("writeITab(%v, %v)", typ, iface)
    }
    let mutable sigs = iface.all_methods()
    let mutable entries = ([&obj::LSym])::with_capacity(sigs.length())
    for m in methods(typ) {
        if m.name == sigs[0].sym {
            entries = entries.appending(m.isym)
            if m.isym == nil {
                panic("NO ISYM")
            }
            sigs = sigs[1..]
            if sigs.length() == 0 {
                break
            }
        }
    }
    let complete_itab = sigs.length() == 0
    if not allow_non_implement and not complete_itab {
        base::fatalf("incomplete itab")
    }
    let mutable c = rttype::new_cursor(lsym, 0, rttype::i_tab)
    c.field("Inter").write_ptr(write_type(iface))
    c.field("Type").write_ptr(write_type(typ))
    c.field("Hash").write_uint32(types::type_hash(typ))
    let mutable delta: int64 = 0
    c = c.field("Fun")
    if not complete_itab {
        c.elem(0).write_uintptr(0)
    } else {
        let mutable a: rttype::ArrayCursor = rttype::ArrayCursor {}
        (a, delta) = c.modify_array(entries.length())
        for (i, fn) in entries {
            a.elem(i).write_ptr_weak(fn)
        }
    }
    objw::global(lsym, ((rttype::i_tab.size() + delta) as int32), ((obj::DUPOK | obj::RODATA) as int16))
    lsym.set(obj::ATTR_CONTENT_ADDRESSABLE, true)
    lsym.align = (types::ptr_size as int16)
}

//x:linkname write_plugin_table cmd/compile/internal/reflectdata.WritePluginTable
export function write_plugin_table() {
    let ptabs = typecheck::target.plugin_exports
    if ptabs.length() == 0 {
        return
    }
    let mutable lsym = base::ctxt.lookup("go:plugin.tabs")
    let mutable ot = 0
    for p in ptabs {
        let nsym = dname(p.sym().name, "", nil, true, false)
        let mutable t = p.type()
        if p.class != ir::PFUNC {
            t = types::new_ptr(t)
        }
        let tsym = write_type(t)
        ot = objw::sym_ptr_off(lsym, ot, nsym)
        ot = objw::sym_ptr_off(lsym, ot, tsym)
        tsym.set(obj::ATTR_USED_IN_IFACE, true)
    }
    objw::global(lsym, (ot as int32), (obj::RODATA as int16))
    lsym = base::ctxt.lookup("go:plugin.exports")
    ot = 0
    for p_inner in ptabs {
        ot = objw::sym_ptr(lsym, ot, p_inner.linksym(), 0)
    }
    objw::global(lsym, (ot as int32), (obj::RODATA as int16))
}

//x:linkname written_by_write_basic_types cmd/compile/internal/reflectdata.writtenByWriteBasicTypes
// writtenByWriteBasicTypes reports whether typ is written by WriteBasicTypes.
// WriteBasicTypes always writes pointer types; any pointer has been stripped off typ already.
function written_by_write_basic_types(mutable typ: &types::Type) -> boolean {
    if (typ.sym() == nil) and (typ.kind() == types::TFUNC) {
        if (typ.num_recvs() == 0) and (typ.num_params() == 1) and (typ.num_results() == 1) and ((typ.param(0).type == types::error_type) or (typ.param(0).type == types::x_error_type)) and (typ.result(0).type == types::types[types::TSTRING]) {
            return true
        }
    }
    if (typ.sym() == nil) and typ.is_slice() {
        typ = typ.elem()
    }
    let sym = typ.sym()
    if (sym != nil) and ((sym.pkg == types::builtin_pkg) or (sym.pkg == types::unsafe_pkg)) {
        return true
    }
    return ((sym == nil) and typ.is_empty_interface()) or (typ == types::error_type) or (typ == types::x_error_type)
}

//x:linkname write_basic_types cmd/compile/internal/reflectdata.WriteBasicTypes
export function write_basic_types() {
    if base::ctxt.pkgpath != "runtime" {
        return
    }
    let mutable list: [&types::Type] = nil
    {
        let mutable i = (1 as types::Kind)
        while i <= types::TBOOL {
            list = list.appending(types::types[i])
            i += 1
        }
    }
    list = list.appending_all([types::types[types::TSTRING], types::types[types::TUNSAFEPTR], types::any_type, types::error_type, types::x_error_type])
    for t in list {
        write_type(types::new_ptr(t))
        write_type(types::new_ptr(types::new_slice(t)))
    }
    write_type(types::new_ptr(types::new_signature(nil, ([&types::Field]) { types::new_field(base::pos, nil, types::error_type) }, ([&types::Field]) { types::new_field(base::pos, nil, types::types[types::TSTRING]) })))
    write_type(types::new_ptr(types::new_signature(nil, ([&types::Field]) { types::new_field(base::pos, nil, types::x_error_type) }, ([&types::Field]) { types::new_field(base::pos, nil, types::types[types::TSTRING]) })))
}

struct TypeAndStr {
    t: &types::Type,
    short: string,
    regular: string,
}

//x:linkname types_str_cmp cmd/compile/internal/reflectdata.typesStrCmp
function types_str_cmp(a: TypeAndStr, b: TypeAndStr) -> integer {
    if (a.t.sym() != nil) and (b.t.sym() == nil) {
        return -1
    }
    if (a.t.sym() == nil) and (b.t.sym() != nil) {
        return +1
    }
    {
        let r = strings::compare(a.short, b.short)
        if r != 0 {
            return r
        }
    }
    {
        let r_inner = strings::compare(a.regular, b.regular)
        if r_inner != 0 {
            return r_inner
        }
    }
    if (a.t.kind() == types::TINTER) and (a.t.all_methods().length() > 0) {
        if a.t.all_methods()[0].pos.before(b.t.all_methods()[0].pos) {
            return -1
        }
        return +1
    }
    return 0
}

//x:linkname gc_sym cmd/compile/internal/reflectdata.GCSym
// GCSym returns a data symbol containing GC information for type t.
// GC information is always a bitmask, never a gc program.
// GCSym may be called in concurrent backend, so it does not emit the symbol
// content.
export function gc_sym(t: &types::Type, on_demand_allowed: boolean) -> (&obj::LSym, int64) {
    let mutable lsym: &obj::LSym = nil
    let mutable ptrdata: int64 = 0
    gcsymmu.lock()
    {
        let (_, ok) = gcsymset[t]
        if not ok {
            gcsymset[t] = struct {} {}
        }
    }
    gcsymmu.unlock()
    (lsym, _, ptrdata) = dgcsym(t, false, on_demand_allowed)
    return (lsym, ptrdata)
}

// dgcsym returns a data symbol containing GC information for type t, along
// with a boolean reporting whether the gc mask should be computed on demand
// at runtime, and the ptrdata field to record in the reflect type information.
// When write is true, it writes the symbol data.
function dgcsym(t: &types::Type, write: boolean, on_demand_allowed: boolean) -> (&obj::LSym, boolean, int64) {
    let mutable lsym: &obj::LSym = nil
    let mutable on_demand: boolean = false
    let mutable ptrdata: int64 = 0
    ptrdata = types::ptr_data_size(t)
    if not on_demand_allowed or ((ptrdata / (types::ptr_size as int64)) <= (abi::MAX_PTRMASK_BYTES * 8)) {
        lsym = dgcptrmask(t, write)
        return (lsym, on_demand, ptrdata)
    }
    on_demand = true
    lsym = dgcptrmask_on_demand(t, write)
    return (lsym, on_demand, ptrdata)
}

// dgcptrmask emits and returns the symbol containing a pointer mask for type t.
function dgcptrmask(t: &types::Type, write: boolean) -> &obj::LSym {
    let mutable n = ((types::ptr_data_size(t) / (types::ptr_size as int64)) + 7) / 8
    n = ((n + (types::ptr_size as int64)) - 1) & ~(((types::ptr_size as int64) - 1) as int64)
    let ptrmask = ([byte])::with_length(n)
    fillptrmask(t, ptrmask)
    let p = fmt::sprintf("runtime.gcbits.%x", ptrmask)
    let lsym = base::ctxt.lookup(p)
    if write and not lsym.on_list() {
        for (i, x) in ptrmask {
            objw::uint8_val(lsym, i, x)
        }
        objw::global(lsym, (ptrmask.length() as int32), obj::DUPOK | obj::RODATA | obj::LOCAL)
        lsym.set(obj::ATTR_CONTENT_ADDRESSABLE, true)
        lsym.align = (types::ptr_size as int16)
    }
    return lsym
}

// fillptrmask fills in ptrmask with 1s corresponding to the
// word offsets in t that hold pointers.
// ptrmask is assumed to fit at least types.PtrDataSize(t)/PtrSize bits.
function fillptrmask(t: &types::Type, ptrmask: [byte]) {
    if not t.has_pointers() {
        return
    }
    let vec = bitvec::new(8 * (ptrmask.length() as int32))
    typebits::set(t, 0, vec)
    let nptr = types::ptr_data_size(t) / (types::ptr_size as int64)
    {
        let mutable i = (0 as int64)
        while i < nptr {
            if vec.get((i as int32)) {
                ptrmask[i / 8] |= 1 << ((i as uint) % 8)
            }
            i += 1
        }
    }
}

//x:linkname dgcptrmask_on_demand cmd/compile/internal/reflectdata.dgcptrmaskOnDemand
// dgcptrmaskOnDemand emits and returns the symbol that should be referenced by
// the GCData field of a type, for large types.
function dgcptrmask_on_demand(t: &types::Type, write: boolean) -> &obj::LSym {
    let lsym = type_linksym_prefix(".gcmask", t)
    if write and not lsym.on_list() {
        objw::global(lsym, (types::ptr_size as int32), obj::DUPOK | obj::NOPTR | obj::LOCAL)
    }
    return lsym
}

//x:linkname zero_addr cmd/compile/internal/reflectdata.ZeroAddr
// ZeroAddr returns the address of a symbol with at least
// size bytes of zeros.
export function zero_addr(size: int64) -> ir::Node {
    if size >= (1 << 31) {
        base::fatalf("map elem too big %d", size)
    }
    if zero_size < size {
        zero_size = size
    }
    let lsym = base::pkg_linksym("go:map", "zero", obj::ABI0)
    let x = ir::new_linksym_expr(base::pos, lsym, types::types[types::TUINT8])
    return typecheck::expr(typecheck::nod_addr(x))
}

//x:linkname need_emit cmd/compile/internal/reflectdata.NeedEmit
// NeedEmit reports whether typ is a type that we need to emit code
// for (e.g., runtime type descriptors, method wrappers).
export function need_emit(typ: &types::Type) -> boolean {
    {
        let sym = typ.sym()
        when {
            written_by_write_basic_types(typ) => {
                return base::ctxt.pkgpath == "runtime"
            }
            (sym == nil) => {
                return true
            }
            (sym.pkg == types::local_pkg) => {
                return true
            }
            typ.is_fully_instantiated() => {
                return true
            }
            typ.has_shape() => {
                return true
            }
            _ => {
                return false
            }
        }
    }
}

//x:linkname method_wrapper cmd/compile/internal/reflectdata.methodWrapper
// Generate a wrapper function to convert from
// a receiver of type T to a receiver of type U.
// That is,
//
//	func (t T) M() {
//		...
//	}
//
// already exists; this function generates
//
//	func (u U) M() {
//		u.M()
//	}
//
// where the types T and U are such that u.M() is valid
// and calls the T.M method.
// The resulting function is for use in method tables.
//
//	rcvr - U
//	method - M func (t T)(), a TFIELD type struct
//
// Also wraps methods on instantiated generic types for use in itab entries.
// For an instantiated generic type G[int], we generate wrappers like:
// G[int] pointer shaped:
//
//	func (x G[int]) f(arg) {
//		.inst.G[int].f(dictionary, x, arg)
//	}
//
// G[int] not pointer shaped:
//
//	func (x *G[int]) f(arg) {
//		.inst.G[int].f(dictionary, *x, arg)
//	}
//
// These wrappers are always fully stenciled.
function method_wrapper(mutable rcvr: &types::Type, method: &types::Field, for_itab: boolean) -> &obj::LSym {
    if for_itab and not types::is_direct_iface(rcvr) {
        rcvr = rcvr.ptr_to()
    }
    let newnam = ir::method_sym(rcvr, method.sym)
    let lsym = newnam.linksym()
    return lsym
}

//x:linkname zero_size cmd/compile/internal/reflectdata.ZeroSize
export let mutable zero_size: int64

//x:linkname mark_type_used_in_interface cmd/compile/internal/reflectdata.MarkTypeUsedInInterface
// MarkTypeUsedInInterface marks that type t is converted to an interface.
// This information is used in the linker in dead method elimination.
export function mark_type_used_in_interface(t: &types::Type, from: &obj::LSym) {
    if t.has_shape() {
        base::fatalf("shape types have no methods %+v", t)
    }
    mark_type_sym_used_in_interface(type_linksym(t), from)
}

//x:linkname mark_type_sym_used_in_interface cmd/compile/internal/reflectdata.MarkTypeSymUsedInInterface
export function mark_type_sym_used_in_interface(tsym: &obj::LSym, from: &obj::LSym) {
    from.add_rel(base::ctxt, obj::Reloc { type: objabi::R_USEIFACE, sym: tsym })
}

//x:linkname mark_used_iface_method cmd/compile/internal/reflectdata.MarkUsedIfaceMethod
// MarkUsedIfaceMethod marks that an interface method is used in the current
// function. n is OCALLINTER node.
export function mark_used_iface_method(n: &ir::CallExpr) {
    if ir::cur_func.l_sym == nil {
        return
    }
    let dot = assert_as<&ir::SelectorExpr>(n.fun)
    let ityp = dot.x.type()
    if ityp.has_shape() {
        ir::cur_func.l_sym.add_rel(base::ctxt, obj::Reloc { type: objabi::R_USENAMEDMETHOD, sym: staticdata::string_sym_no_common(dot.sel.name) })
        return
    }
    let midx = dot.offset() / (types::ptr_size as int64)
    ir::cur_func.l_sym.add_rel(base::ctxt, obj::Reloc { type: objabi::R_USEIFACEMETHOD, sym: type_linksym(ityp), add: interface_method_offset(ityp, midx) })
}
