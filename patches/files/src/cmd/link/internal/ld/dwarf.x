// Copyright 2019 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// TODO/NICETOHAVE:
//   - eliminate DW_CLS_ if not used
//   - package info in compilation units
//   - assign types to their packages
//   - gdb uses c syntax, meaning clumsy quoting is needed for go identifiers. eg
//     ptype struct '[]uint8' and qualifiers need to be quoted away
//   - file:line info for variables
//   - make strings a typedef so prettyprinters can see the underlying string type

module ld

import cmd.internal.dwarf
import cmd.internal.obj
import cmd.internal.objabi
import cmd.internal.src
import cmd.internal.sys
import cmd.link.internal.loader
import cmd.link.internal.sym
import cmp
import fmt
import internal.abi
import internal.buildcfg
import log
import path
import runtime
import slices
import strings
import sync
import unsafe as _

// dwctxt is a wrapper intended to satisfy the method set of
// dwarf.Context, so that functions like dwarf.PutAttrs will work with
// DIEs that use loader.Sym as opposed to *sym.Symbol. It is also
// being used as a place to store tables/maps that are useful as part
// of type conversion (this is just a convenience; it would be easy to
// split these things out into another type if need be).
struct Dwctxt {
    linkctxt: &Link,
    ldr: &loader::Loader,
    arch: &sys::Arch,
    tmap: {string: loader::Sym},
    rtmap: {loader::Sym: loader::Sym},
    tdmap: {loader::Sym: loader::Sym},
    type_runtime_eface: loader::Sym,
    type_runtime_iface: loader::Sym,
    uintptr_info_sym: loader::Sym,
    dwmu: &sync::Mutex,
}

// dwSym wraps a loader.Sym; this type is meant to obey the interface
// rules for dwarf.Sym from the cmd/internal/dwarf package. DwDie and
// DwAttr objects contain references to symbols via this type.
newtype DwSym = loader::Sym

export function (c: Dwctxt).ptr_size() -> integer {
    return c.arch.ptr_size
}

export function (c: Dwctxt).size(s: dwarf::Sym) -> int64 {
    return (c.ldr.data((assert_as<DwSym>(s) as loader::Sym)).length() as int64)
}

export function (c: Dwctxt).add_int(s: dwarf::Sym, size: integer, i: int64) {
    let ds = (assert_as<DwSym>(s) as loader::Sym)
    let dsu = c.ldr.make_symbol_updater(ds)
    dsu.add_uint_xx(c.arch, (i as uint64), size)
}

export function (c: Dwctxt).add_bytes(s: dwarf::Sym, b: [byte]) {
    let ds = (assert_as<DwSym>(s) as loader::Sym)
    let dsu = c.ldr.make_symbol_updater(ds)
    dsu.add_bytes(b)
}

export function (c: Dwctxt).add_string(s: dwarf::Sym, v: string) {
    let ds = (assert_as<DwSym>(s) as loader::Sym)
    let dsu = c.ldr.make_symbol_updater(ds)
    dsu.addstring(v)
}

export function (c: Dwctxt).add_address(s: dwarf::Sym, data: any, mutable value: int64) {
    let ds = (assert_as<DwSym>(s) as loader::Sym)
    let dsu = c.ldr.make_symbol_updater(ds)
    if value != 0 {
        value -= dsu.value()
    }
    let tgtds = (assert_as<DwSym>(data) as loader::Sym)
    dsu.add_addr_plus(c.arch, tgtds, value)
}

export function (c: Dwctxt).add_cu_relative_address(s: dwarf::Sym, data: any, mutable value: int64) {
    let ds = (assert_as<DwSym>(s) as loader::Sym)
    let dsu = c.ldr.make_symbol_updater(ds)
    if value != 0 {
        value -= dsu.value()
    }
    let tgtds = (assert_as<DwSym>(data) as loader::Sym)
    dsu.add_cu_relative_addr_plus(c.arch, tgtds, value)
}

export function (c: Dwctxt).add_section_offset(s: dwarf::Sym, size: integer, t: any, ofs: int64) {
    let ds = (assert_as<DwSym>(s) as loader::Sym)
    let dsu = c.ldr.make_symbol_updater(ds)
    let tds = (assert_as<DwSym>(t) as loader::Sym)
    when size is {
        _ => {
            c.linkctxt.errorf(ds, "invalid size %d in adddwarfref\n", size)
        }
        c.arch.ptr_size, 4 => {
        }
    }
    dsu.add_sym_ref(c.arch, tds, ofs, objabi::R_ADDROFF, size)
}

export function (c: Dwctxt).add_dwarf_addr_section_offset(s: dwarf::Sym, t: any, ofs: int64) {
    let mutable size = 4
    if is_dwarf64(c.linkctxt) {
        size = 8
    }
    let ds = (assert_as<DwSym>(s) as loader::Sym)
    let dsu = c.ldr.make_symbol_updater(ds)
    let tds = (assert_as<DwSym>(t) as loader::Sym)
    when size is {
        _ => {
            c.linkctxt.errorf(ds, "invalid size %d in adddwarfref\n", size)
        }
        c.arch.ptr_size, 4 => {
        }
    }
    dsu.add_sym_ref(c.arch, tds, ofs, objabi::R_DWARFSECREF, size)
}

export function (c: Dwctxt).add_indirect_text_ref(s: dwarf::Sym, t: any) {
    let ds = (assert_as<DwSym>(s) as loader::Sym)
    let dsu = c.ldr.make_symbol_updater(ds)
    let tds = (assert_as<DwSym>(t) as loader::Sym)
    dsu.add_sym_ref(c.arch, tds, 0, objabi::R_DWTXTADDR_U4, 4)
}

export function (c: Dwctxt).logf(format: string, args: [any]...) {
    c.linkctxt.logf(format, args...)
}

export function (c: Dwctxt).current_offset(s: dwarf::Sym) -> int64 {
    panic("should be used only in the compiler")
}

export function (c: Dwctxt).record_dcl_reference(s: dwarf::Sym, t: dwarf::Sym, dcl_idx: integer, inl_index: integer) {
    panic("should be used only in the compiler")
}

export function (c: Dwctxt).record_child_die_offsets(s: dwarf::Sym, vars: [&dwarf::Var], offsets: [int32]) {
    panic("should be used only in the compiler")
}

//x:linkname is_dwarf64 cmd/link/internal/ld.isDwarf64
function is_dwarf64(ctxt: &Link) -> boolean {
    return ctxt.target.head_type == objabi::HAIX
}

// https://sourceware.org/gdb/onlinedocs/gdb/dotdebug_005fgdb_005fscripts-section.html
// Each entry inside .debug_gdb_scripts section begins with a non-null prefix
// byte that specifies the kind of entry. The following entries are supported:
export const GDB_SCRIPT_PYTHON_FILE_ID = 1
export const GDB_SCRIPT_SCHEME_FILE_ID = 3
export const GDB_SCRIPT_PYTHON_TEXT_ID = 4
export const GDB_SCRIPT_SCHEME_TEXT_ID = 6

let mutable gdbscript: string

// dwarfSecInfo holds information about a DWARF output section,
// specifically a section symbol and a list of symbols contained in
// that section. On the syms list, the first symbol will always be the
// section symbol, then any remaining symbols (if any) will be
// sub-symbols in that section. Note that for some sections (eg:
// .debug_abbrev), the section symbol is all there is (all content is
// contained in it). For other sections (eg: .debug_info), the section
// symbol is empty and all the content is in the sub-symbols. Finally
// there are some sections (eg: .debug_ranges) where it is a mix (both
// the section symbol and the sub-symbols have content)
struct DwarfSecInfo {
    syms: [loader::Sym],
}

// secSym returns the section symbol for the section.
function (dsi: &DwarfSecInfo).sec_sym() -> loader::Sym {
    if dsi.syms.length() == 0 {
        return 0
    }
    return dsi.syms[0]
}

// subSyms returns a list of sub-symbols for the section.
function (dsi: &DwarfSecInfo).sub_syms() -> [loader::Sym] {
    if dsi.syms.length() == 0 {
        return [loader::Sym]::with_length(0)
    }
    return dsi.syms[1..]
}

// dwarfp stores the collected DWARF symbols created during
// dwarf generation.
let mutable dwarfp: [DwarfSecInfo]

function (d: &Dwctxt).writeabbrev() -> DwarfSecInfo {
    let abrvs = d.ldr.create_sym_for_update(".debug_abbrev", 0)
    abrvs.set_type(sym::SDWARFSECT)
    abrvs.add_bytes(dwarf::get_abbrev())
    return DwarfSecInfo { syms: [loader::Sym] { abrvs.sym() } }
}

let mutable dwtypes: dwarf::DWDie

// newattr attaches a new attribute to the specified DIE.
//
// FIXME: at the moment attributes are stored in a linked list in a
// fairly space-inefficient way -- it might be better to instead look
// up all attrs in a single large table, then store indices into the
// table in the DIE. This would allow us to common up storage for
// attributes that are shared by many DIEs (ex: byte size of N).
function newattr(die: &dwarf::DWDie, attr: uint16, cls: integer, value: int64, data: any) {
    let a = &dwarf::DWAttr {}
    a.link = die.attr
    die.attr = a
    a.atr = attr
    a.cls = (cls as uint8)
    a.value = value
    a.data = data
}

// Each DIE (except the root ones) has at least 1 attribute: its
// name. getattr moves the desired one to the front so
// frequently searched ones are found faster.
function getattr(die: &dwarf::DWDie, attr: uint16) -> &dwarf::DWAttr {
    if die.attr.atr == attr {
        return die.attr
    }
    let mutable a = die.attr
    let mutable b = a.link
    while b != nil {
        if b.atr == attr {
            a.link = b.link
            b.link = die.attr
            die.attr = b
            return b
        }
        a = b
        b = b.link
    }
    return nil
}

// Every DIE manufactured by the linker has at least an AT_name
// attribute (but it will only be written out if it is listed in the abbrev).
// The compiler does create nameless DWARF DIEs (ex: concrete subprogram
// instance).
// FIXME: it would be more efficient to bulk-allocate DIEs.
function (d: &Dwctxt).newdie(parent: &dwarf::DWDie, abbrev: integer, mutable name: string) -> &dwarf::DWDie {
    let die = &dwarf::DWDie {}
    die.abbrev = abbrev
    die.link = parent.child
    parent.child = die
    newattr(die, dwarf::DW_AT_NAME, dwarf::DW_CLS_STRING, (name.length() as int64), name)
    if name == "" {
        panic("nameless DWARF DIE")
    }
    let mutable st: sym::SymKind = 0
    when abbrev is {
        dwarf::DW_ABRV_FUNCTYPEPARAM, dwarf::DW_ABRV_FUNCTYPEOUTPARAM, dwarf::DW_ABRV_DOTDOTDOT, dwarf::DW_ABRV_STRUCTFIELD, dwarf::DW_ABRV_ARRAYRANGE => {
            return die
        }
        dwarf::DW_ABRV_COMPUNIT, dwarf::DW_ABRV_COMPUNIT_TEXTLESS => {
            name = fmt::sprintf(".pkg.%s.%d", name, d.linkctxt.comp_units.length())
            st = sym::SDWARFCUINFO
        }
        dwarf::DW_ABRV_VARIABLE => {
            st = sym::SDWARFVAR
        }
        _ => {
            st = sym::SDWARFTYPE
        }
    }
    let ds = d.ldr.lookup_or_create_sym(dwarf::INFO_PREFIX + name, 0)
    let dsu = d.ldr.make_symbol_updater(ds)
    dsu.set_type(st)
    d.ldr.set_attr_not_in_symbol_table(ds, true)
    d.ldr.set_attr_reachable(ds, true)
    die.sym = (ds as DwSym)
    if (abbrev >= dwarf::DW_ABRV_NULLTYPE) and (abbrev <= dwarf::DW_ABRV_TYPEDECL) {
        d.tmap[name] = ds
    }
    return die
}

function walktypedef(die: &dwarf::DWDie) -> &dwarf::DWDie {
    if die == nil {
        return nil
    }
    if die.abbrev == dwarf::DW_ABRV_TYPEDECL {
        {
            let mutable attr = die.attr
            while attr != nil {
                if (attr.atr == dwarf::DW_AT_TYPE) and (attr.cls == dwarf::DW_CLS_REFERENCE) and (attr.data != nil) {
                    return assert_as<&dwarf::DWDie>(attr.data)
                }
                attr = attr.link
            }
        }
    }
    return die
}

function (d: &Dwctxt).walksymtypedef(sym_idx: loader::Sym) -> loader::Sym {
    {
        let (ts, ok) = d.rtmap[sym_idx]
        if ok {
            {
                let (def, ok_inner) = d.tdmap[ts]
                if ok_inner {
                    return def
                }
            }
            d.linkctxt.errorf(ts, "internal error: no entry for sym %d in tdmap\n", ts)
            return 0
        }
    }
    d.linkctxt.errorf(sym_idx, "internal error: no entry for sym %d in rtmap\n", sym_idx)
    return 0
}

// Find child by AT_name using hashtable if available or linear scan
// if not.
function findchild(mutable die: &dwarf::DWDie, name: string) -> &dwarf::DWDie {
    let mutable prev: &dwarf::DWDie = nil
    while die != prev {
        {
            let mutable a = die.child
            while a != nil {
                if name == getattr(a, dwarf::DW_AT_NAME).data {
                    return a
                }
                a = a.link
            }
        }
        (prev, die) = (die, walktypedef(die))
        continue
        (prev, die) = (die, walktypedef(die))
    }
    return nil
}

// find looks up the loader symbol for the DWARF DIE generated for the
// type with the specified name.
function (d: &Dwctxt).find(name: string) -> loader::Sym {
    return d.tmap[name]
}

function (d: &Dwctxt).must_find(name: string) -> loader::Sym {
    let r = d.find(name)
    if r == 0 {
        exitf("dwarf find: cannot find %s", name)
    }
    return r
}

function (d: &Dwctxt).adddwarfref(sb: &loader::SymbolBuilder, t: loader::Sym, size: integer) {
    when size is {
        _ => {
            d.linkctxt.errorf(sb.sym(), "invalid size %d in adddwarfref\n", size)
        }
        d.arch.ptr_size, 4 => {
        }
    }
    sb.add_sym_ref(d.arch, t, 0, objabi::R_DWARFSECREF, size)
}

function (d: &Dwctxt).newrefattr(die: &dwarf::DWDie, attr: uint16, ref: loader::Sym) {
    if ref == 0 {
        return
    }
    newattr(die, attr, dwarf::DW_CLS_REFERENCE, 0, (ref as DwSym))
}

function (d: &Dwctxt).dtolsym(s: dwarf::Sym) -> loader::Sym {
    if s == nil {
        return 0
    }
    let dws = (assert_as<DwSym>(s) as loader::Sym)
    return dws
}

function (d: &Dwctxt).putdie(mutable syms: [loader::Sym], mutable die: &dwarf::DWDie) -> [loader::Sym] {
    let mutable s = d.dtolsym(die.sym)
    if s == 0 {
        s = syms[syms.length() - 1]
    } else {
        syms = syms.appending(s)
    }
    let s_dwsym = (s as DwSym)
    dwarf::uleb128put(d, s_dwsym, (die.abbrev as int64))
    dwarf::put_attrs(d, s_dwsym, die.abbrev, die.attr)
    if dwarf::has_children(die) {
        {
            let mutable die_inner = die.child
            while die_inner != nil {
                syms = d.putdie(syms, die_inner)
                die_inner = die_inner.link
            }
        }
        let dsu = d.ldr.make_symbol_updater(syms[syms.length() - 1])
        dsu.add_uint8(0)
    }
    return syms
}

function reverselist(list: &&dwarf::DWDie) {
    let mutable curr = *list
    let mutable prev: &dwarf::DWDie = nil
    while curr != nil {
        let next = curr.link
        curr.link = prev
        prev = curr
        curr = next
    }
    *list = prev
}

function reversetree(list: &&dwarf::DWDie) {
    reverselist(list)
    {
        let mutable die = *list
        while die != nil {
            if dwarf::has_children(die) {
                reversetree(&die.child)
            }
            die = die.link
        }
    }
}

function newmemberoffsetattr(die: &dwarf::DWDie, offs: int32) {
    newattr(die, dwarf::DW_AT_DATA_MEMBER_LOCATION, dwarf::DW_CLS_CONSTANT, (offs as int64), nil)
}

function lookup_type_sym_compat(ldr: &loader::Loader, name: string) -> loader::Sym {
    let s = ldr.lookup(name, 0)
    if s != 0 {
        return s
    }
    if strings::has_prefix(name, "type:") {
        let dot = strings::last_index_byte(name, '.')
        if (dot >= 0) and (dot + 1 < name.length()) {
            let c = name[dot + 1]
            if (c >= 'a') and (c <= 'z') {
                let alt = name[..<dot + 1] + ((c - 'a' + 'A') as string) + name[dot + 2..]
                let s2 = ldr.lookup(alt, 0)
                if s2 != 0 {
                    return s2
                }
            }
        }
    }
    return 0
}

function type_sym_lower_key(name: string) -> string {
    if strings::has_prefix(name, "type:") {
        let dot = strings::last_index_byte(name, '.')
        if (dot >= 0) and (dot + 1 < name.length()) {
            let c = name[dot + 1]
            if (c >= 'A') and (c <= 'Z') {
                return name[..<dot + 1] + ((c - 'A' + 'a') as string) + name[dot + 2..]
            }
        }
    }
    return ""
}

function camel_to_snake_field(s: string) -> string {
    let b = strings::Builder {}
    let mutable i = 0
    while i < s.length() {
        let c = s[i]
        if (c >= 'A') and (c <= 'Z') {
            if i > 0 {
                b.write_byte('_')
            }
            b.write_byte(c - 'A' + 'a')
        } else {
            b.write_byte(c)
        }
        i += 1
    }
    return b.string()
}

function (d: &Dwctxt).lookup_or_diag(n: string) -> loader::Sym {
    let sym_idx = lookup_type_sym_compat(d.ldr, n)
    if sym_idx == 0 {
        exitf("dwarf: missing type: %s", n)
    }
    if d.ldr.data(sym_idx).length() == 0 {
        exitf("dwarf: missing type (no data): %s", n)
    }
    return sym_idx
}

function (d: &Dwctxt).dotypedef(parent: &dwarf::DWDie, name: string, def: &dwarf::DWDie) -> &dwarf::DWDie {
    if strings::has_prefix(name, "map[") {
        return nil
    }
    if strings::has_prefix(name, "struct {") {
        return nil
    }
    if strings::has_prefix(name, "noalg.struct {") {
        return nil
    }
    if strings::has_prefix(name, "chan ") {
        return nil
    }
    if (name[0] == '[') or (name[0] == '*') {
        return nil
    }
    if def == nil {
        errorf("dwarf: bad def in dotypedef")
    }
    let tds = d.ldr.create_ext_sym("", 0)
    let tdsu = d.ldr.make_symbol_updater(tds)
    tdsu.set_type(sym::SDWARFTYPE)
    def.sym = (tds as DwSym)
    d.ldr.set_attr_not_in_symbol_table(tds, true)
    d.ldr.set_attr_reachable(tds, true)
    let die = d.newdie(parent, dwarf::DW_ABRV_TYPEDECL, name)
    d.newrefattr(die, dwarf::DW_AT_TYPE, tds)
    return die
}

// Define gotype, for composite ones recurse into constituents.
function (d: &Dwctxt).defgotype(gotype: loader::Sym) -> loader::Sym {
    if gotype == 0 {
        return d.must_find("<unspecified>")
    }
    {
        let (ds, ok) = d.tdmap[gotype]
        if ok {
            return ds
        }
    }
    let sn = d.ldr.sym_name(gotype)
    if not strings::has_prefix(sn, "type:") {
        d.linkctxt.errorf(gotype, "dwarf: type name doesn't start with \"type:\"")
        return d.must_find("<unspecified>")
    }
    let name = sn["type:".length()..]
    let sdie = d.find(name)
    if sdie != 0 {
        return sdie
    }
    let gtdw_sym = d.newtype(gotype)
    d.tdmap[gotype] = (assert_as<DwSym>(gtdw_sym.sym) as loader::Sym)
    return (assert_as<DwSym>(gtdw_sym.sym) as loader::Sym)
}

function (d: &Dwctxt).newtype(gotype: loader::Sym) -> &dwarf::DWDie {
    let sn = d.ldr.sym_name(gotype)
    let name = sn["type:".length()..]
    let tdata = d.ldr.data(gotype)
    if tdata.length() == 0 {
        d.linkctxt.errorf(gotype, "missing type")
    }
    let kind = decodetype_kind(d.arch, tdata)
    let bytesize = decodetype_size(d.arch, tdata)
    let mutable die: &dwarf::DWDie = nil
    let mutable typedefdie: &dwarf::DWDie = nil
    when kind is {
        abi::BOOL => {
            die = d.newdie(&dwtypes, dwarf::DW_ABRV_BASETYPE, name)
            newattr(die, dwarf::DW_AT_ENCODING, dwarf::DW_CLS_CONSTANT, dwarf::DW_ATE_BOOLEAN, 0)
            newattr(die, dwarf::DW_AT_BYTE_SIZE, dwarf::DW_CLS_CONSTANT, bytesize, 0)
        }
        abi::INT, abi::INT8, abi::INT16, abi::INT32, abi::INT64 => {
            die = d.newdie(&dwtypes, dwarf::DW_ABRV_BASETYPE, name)
            newattr(die, dwarf::DW_AT_ENCODING, dwarf::DW_CLS_CONSTANT, dwarf::DW_ATE_SIGNED, 0)
            newattr(die, dwarf::DW_AT_BYTE_SIZE, dwarf::DW_CLS_CONSTANT, bytesize, 0)
        }
        abi::UINT, abi::UINT8, abi::UINT16, abi::UINT32, abi::UINT64, abi::UINTPTR => {
            die = d.newdie(&dwtypes, dwarf::DW_ABRV_BASETYPE, name)
            newattr(die, dwarf::DW_AT_ENCODING, dwarf::DW_CLS_CONSTANT, dwarf::DW_ATE_UNSIGNED, 0)
            newattr(die, dwarf::DW_AT_BYTE_SIZE, dwarf::DW_CLS_CONSTANT, bytesize, 0)
        }
        abi::FLOAT32, abi::FLOAT64 => {
            die = d.newdie(&dwtypes, dwarf::DW_ABRV_BASETYPE, name)
            newattr(die, dwarf::DW_AT_ENCODING, dwarf::DW_CLS_CONSTANT, dwarf::DW_ATE_FLOAT, 0)
            newattr(die, dwarf::DW_AT_BYTE_SIZE, dwarf::DW_CLS_CONSTANT, bytesize, 0)
        }
        abi::COMPLEX64, abi::COMPLEX128 => {
            die = d.newdie(&dwtypes, dwarf::DW_ABRV_BASETYPE, name)
            newattr(die, dwarf::DW_AT_ENCODING, dwarf::DW_CLS_CONSTANT, dwarf::DW_ATE_COMPLEX_FLOAT, 0)
            newattr(die, dwarf::DW_AT_BYTE_SIZE, dwarf::DW_CLS_CONSTANT, bytesize, 0)
        }
        abi::ARRAY => {
            die = d.newdie(&dwtypes, dwarf::DW_ABRV_ARRAYTYPE, name)
            typedefdie = d.dotypedef(&dwtypes, name, die)
            newattr(die, dwarf::DW_AT_BYTE_SIZE, dwarf::DW_CLS_CONSTANT, bytesize, 0)
            let mutable s = decodetype_array_elem(d.linkctxt, d.arch, gotype)
            d.newrefattr(die, dwarf::DW_AT_TYPE, d.defgotype(s))
            let fld = d.newdie(die, dwarf::DW_ABRV_ARRAYRANGE, "range")
            newattr(fld, dwarf::DW_AT_COUNT, dwarf::DW_CLS_CONSTANT, decodetype_array_len(d.ldr, d.arch, gotype), 0)
            d.newrefattr(fld, dwarf::DW_AT_TYPE, d.uintptr_info_sym)
        }
        abi::CHAN => {
            die = d.newdie(&dwtypes, dwarf::DW_ABRV_CHANTYPE, name)
            let mutable s_inner = decodetype_chan_elem(d.ldr, d.arch, gotype)
            d.newrefattr(die, dwarf::DW_AT_GO_ELEM, d.defgotype(s_inner))
            d.newrefattr(die, dwarf::DW_AT_TYPE, s_inner)
        }
        abi::FUNC => {
            die = d.newdie(&dwtypes, dwarf::DW_ABRV_FUNCTYPE, name)
            newattr(die, dwarf::DW_AT_BYTE_SIZE, dwarf::DW_CLS_CONSTANT, bytesize, 0)
            typedefdie = d.dotypedef(&dwtypes, name, die)
            let data = d.ldr.data(gotype)
            let relocs = d.ldr.relocs(gotype)
            let mutable nfields = decodetype_func_in_count(d.arch, data)
            {
                let mutable i = 0
                while i < nfields {
                    let mutable s_inner_2 = decodetype_func_in_type(d.ldr, d.arch, gotype, &relocs, i)
                    let sn_inner = d.ldr.sym_name(s_inner_2)
                    let fld_inner = d.newdie(die, dwarf::DW_ABRV_FUNCTYPEPARAM, sn_inner[5..])
                    d.newrefattr(fld_inner, dwarf::DW_AT_TYPE, d.defgotype(s_inner_2))
                    i += 1
                }
            }
            if decodetype_func_dotdotdot(d.arch, data) {
                d.newdie(die, dwarf::DW_ABRV_DOTDOTDOT, "...")
            }
            nfields = decodetype_func_out_count(d.arch, data)
            {
                let mutable i_inner = 0
                while i_inner < nfields {
                    let mutable s_inner_3 = decodetype_func_out_type(d.ldr, d.arch, gotype, &relocs, i_inner)
                    let sn_inner_2 = d.ldr.sym_name(s_inner_3)
                    let fld_inner_2 = d.newdie(die, dwarf::DW_ABRV_FUNCTYPEOUTPARAM, sn_inner_2[5..])
                    newattr(fld_inner_2, dwarf::DW_AT_VARIABLE_PARAMETER, dwarf::DW_CLS_FLAG, 1, 0)
                    d.newrefattr(fld_inner_2, dwarf::DW_AT_TYPE, d.defgotype(s_inner_3))
                    i_inner += 1
                }
            }
        }
        abi::INTERFACE => {
            die = d.newdie(&dwtypes, dwarf::DW_ABRV_IFACETYPE, name)
            typedefdie = d.dotypedef(&dwtypes, name, die)
            let data_inner = d.ldr.data(gotype)
            let mutable nfields_inner = (decodetype_iface_method_count(d.arch, data_inner) as integer)
            let mutable s_inner_4: loader::Sym = 0
            if nfields_inner == 0 {
                s_inner_4 = d.type_runtime_eface
            } else {
                s_inner_4 = d.type_runtime_iface
            }
            d.newrefattr(die, dwarf::DW_AT_TYPE, d.defgotype(s_inner_4))
        }
        abi::MAP => {
            die = d.newdie(&dwtypes, dwarf::DW_ABRV_MAPTYPE, name)
            let mutable s_inner_5 = decodetype_map_key(d.ldr, d.arch, gotype)
            d.newrefattr(die, dwarf::DW_AT_GO_KEY, d.defgotype(s_inner_5))
            s_inner_5 = decodetype_map_value(d.ldr, d.arch, gotype)
            d.newrefattr(die, dwarf::DW_AT_GO_ELEM, d.defgotype(s_inner_5))
            d.newrefattr(die, dwarf::DW_AT_TYPE, gotype)
        }
        abi::POINTER => {
            die = d.newdie(&dwtypes, dwarf::DW_ABRV_PTRTYPE, name)
            typedefdie = d.dotypedef(&dwtypes, name, die)
            let mutable s_inner_6 = decodetype_ptr_elem(d.ldr, d.arch, gotype)
            d.newrefattr(die, dwarf::DW_AT_TYPE, d.defgotype(s_inner_6))
        }
        abi::SLICE => {
            die = d.newdie(&dwtypes, dwarf::DW_ABRV_SLICETYPE, name)
            typedefdie = d.dotypedef(&dwtypes, name, die)
            newattr(die, dwarf::DW_AT_BYTE_SIZE, dwarf::DW_CLS_CONSTANT, bytesize, 0)
            let mutable s_inner_7 = decodetype_array_elem(d.linkctxt, d.arch, gotype)
            let elem = d.defgotype(s_inner_7)
            d.newrefattr(die, dwarf::DW_AT_GO_ELEM, elem)
        }
        abi::STRING => {
            die = d.newdie(&dwtypes, dwarf::DW_ABRV_STRINGTYPE, name)
            newattr(die, dwarf::DW_AT_BYTE_SIZE, dwarf::DW_CLS_CONSTANT, bytesize, 0)
        }
        abi::STRUCT => {
            die = d.newdie(&dwtypes, dwarf::DW_ABRV_STRUCTTYPE, name)
            typedefdie = d.dotypedef(&dwtypes, name, die)
            newattr(die, dwarf::DW_AT_BYTE_SIZE, dwarf::DW_CLS_CONSTANT, bytesize, 0)
            let mutable nfields_inner_2 = decodetype_struct_field_count(d.ldr, d.arch, gotype)
            {
                let mutable i_inner_2 = 0
                while i_inner_2 < nfields_inner_2 {
                    let mutable f = decodetype_struct_field_name(d.ldr, d.arch, gotype, i_inner_2)
                    let mutable s_inner_8 = decodetype_struct_field_type(d.linkctxt, d.arch, gotype, i_inner_2)
                    if f == "" {
                        let sn_inner_3 = d.ldr.sym_name(s_inner_8)
                        f = sn_inner_3[5..]
                    }
                    let fld_inner_3 = d.newdie(die, dwarf::DW_ABRV_STRUCTFIELD, f)
                    d.newrefattr(fld_inner_3, dwarf::DW_AT_TYPE, d.defgotype(s_inner_8))
                    let offset = decodetype_struct_field_offset(d.ldr, d.arch, gotype, i_inner_2)
                    newmemberoffsetattr(fld_inner_3, (offset as int32))
                    if decodetype_struct_field_embedded(d.ldr, d.arch, gotype, i_inner_2) {
                        newattr(fld_inner_3, dwarf::DW_AT_GO_EMBEDDED_FIELD, dwarf::DW_CLS_FLAG, 1, 0)
                    }
                    i_inner_2 += 1
                }
            }
        }
        abi::UNSAFE_POINTER => {
            die = d.newdie(&dwtypes, dwarf::DW_ABRV_BARE_PTRTYPE, name)
        }
        _ => {
            d.linkctxt.errorf(gotype, "dwarf: definition of unknown kind %d", kind)
            die = d.newdie(&dwtypes, dwarf::DW_ABRV_TYPEDECL, name)
            d.newrefattr(die, dwarf::DW_AT_TYPE, d.must_find("<unspecified>"))
        }
    }
    newattr(die, dwarf::DW_AT_GO_KIND, dwarf::DW_CLS_CONSTANT, (kind as int64), 0)
    if d.ldr.attr_reachable(gotype) {
        newattr(die, dwarf::DW_AT_GO_RUNTIME_TYPE, dwarf::DW_CLS_GO_TYPEREF, 0, (gotype as DwSym))
    }
    {
        let (_, ok) = d.rtmap[gotype]
        if ok {
            log::fatalf("internal error: rtmap entry already installed\n")
        }
    }
    let mutable ds = (assert_as<DwSym>(die.sym) as loader::Sym)
    if typedefdie != nil {
        ds = (assert_as<DwSym>(typedefdie.sym) as loader::Sym)
    }
    d.rtmap[ds] = gotype
    {
        let (_, ok) = prototypedies[sn]
        if ok {
            prototypedies[sn] = die
        } else {
            let lsn = type_sym_lower_key(sn)
            if lsn != "" {
                let (_, ok2) = prototypedies[lsn]
                if ok2 {
                    prototypedies[lsn] = die
                }
            }
        }
    }
    if typedefdie != nil {
        return typedefdie
    }
    return die
}

function (d: &Dwctxt).name_from_die_sym(dwtype_die_sym: loader::Sym) -> string {
    let sn = d.ldr.sym_name(dwtype_die_sym)
    return sn[dwarf::INFO_PREFIX.length()..]
}

function (d: &Dwctxt).defptrto(dwtype: loader::Sym) -> loader::Sym {
    let ptrname = "*" + d.name_from_die_sym(dwtype)
    {
        let die = d.find(ptrname)
        if die != 0 {
            return die
        }
    }
    let pdie = d.newdie(&dwtypes, dwarf::DW_ABRV_PTRTYPE, ptrname)
    d.newrefattr(pdie, dwarf::DW_AT_TYPE, dwtype)
    let gts = d.ldr.lookup("type:" + ptrname, 0)
    if (gts != 0) and d.ldr.attr_reachable(gts) {
        newattr(pdie, dwarf::DW_AT_GO_KIND, dwarf::DW_CLS_CONSTANT, (abi::POINTER as int64), 0)
        newattr(pdie, dwarf::DW_AT_GO_RUNTIME_TYPE, dwarf::DW_CLS_GO_TYPEREF, 0, (gts as DwSym))
    }
    if gts != 0 {
        let ds = (assert_as<DwSym>(pdie.sym) as loader::Sym)
        d.rtmap[ds] = gts
        d.tdmap[gts] = ds
    }
    return d.dtolsym(pdie.sym)
}

// Copies src's children into dst. Copies attributes by value.
// DWAttr.data is copied as pointer only. If except is one of
// the top-level children, it will not be copied.
function (d: &Dwctxt).copychildrenexcept(ctxt: &Link, dst: &dwarf::DWDie, mutable src_inner: &dwarf::DWDie, except: &dwarf::DWDie) {
    {
        src_inner = src_inner.child
        while src_inner != nil {
            if src_inner == except {
                src_inner = src_inner.link
                continue
            }
            let c = d.newdie(dst, src_inner.abbrev, assert_as<string>(getattr(src_inner, dwarf::DW_AT_NAME).data))
            {
                let mutable a = src_inner.attr
                while a != nil {
                    newattr(c, a.atr, (a.cls as integer), a.value, a.data)
                    a = a.link
                }
            }
            d.copychildrenexcept(ctxt, c, src_inner, nil)
            src_inner = src_inner.link
        }
    }
    reverselist(&dst.child)
}

function (d: &Dwctxt).copychildren(ctxt: &Link, dst: &dwarf::DWDie, src_inner: &dwarf::DWDie) {
    d.copychildrenexcept(ctxt, dst, src_inner, nil)
}

// Search children (assumed to have TAG_member) for the one named
// field and set its AT_type to dwtype
function (d: &Dwctxt).substitutetype(structdie: &dwarf::DWDie, field: string, dwtype: loader::Sym) {
    let mutable child = findchild(structdie, field)
    if child == nil {
        child = findchild(structdie, camel_to_snake_field(field))
    }
    if child == nil {
        exitf("dwarf substitutetype: %s does not have member %s", getattr(structdie, dwarf::DW_AT_NAME).data, field)
        return
    }
    let a = getattr(child, dwarf::DW_AT_TYPE)
    if a != nil {
        a.data = (dwtype as DwSym)
    } else {
        d.newrefattr(child, dwarf::DW_AT_TYPE, dwtype)
    }
}

function (d: &Dwctxt).findprotodie(ctxt: &Link, name: string) -> &dwarf::DWDie {
    let (mutable die, ok) = prototypedies[name]
    if ok and (die == nil) {
        d.defgotype(d.lookup_or_diag(name))
        die = prototypedies[name]
    }
    if die == nil {
        log::fatalf("internal error: DIE generation failed for %s\n", name)
    }
    return die
}

function (d: &Dwctxt).synthesizestringtypes(ctxt: &Link, mutable die: &dwarf::DWDie) {
    let prototype = walktypedef(d.findprotodie(ctxt, "type:runtime.stringStructDWARF"))
    if prototype == nil {
        return
    }
    while die != nil {
        if die.abbrev != dwarf::DW_ABRV_STRINGTYPE {
            die = die.link
            continue
        }
        d.copychildren(ctxt, die, prototype)
        die = die.link
    }
}

function (d: &Dwctxt).synthesizeslicetypes(ctxt: &Link, mutable die: &dwarf::DWDie) {
    let prototype = walktypedef(d.findprotodie(ctxt, "type:runtime.slice"))
    if prototype == nil {
        return
    }
    while die != nil {
        if die.abbrev != dwarf::DW_ABRV_SLICETYPE {
            die = die.link
            continue
        }
        d.copychildren(ctxt, die, prototype)
        let elem = (assert_as<DwSym>(getattr(die, dwarf::DW_AT_GO_ELEM).data) as loader::Sym)
        d.substitutetype(die, "array", d.defptrto(elem))
        die = die.link
    }
}

function mkinternaltypename(base: string, arg1: string, arg2: string) -> string {
    if arg2 == "" {
        return fmt::sprintf("%s<%s>", base, arg1)
    }
    return fmt::sprintf("%s<%s,%s>", base, arg1, arg2)
}

function (d: &Dwctxt).mkinternaltype(ctxt: &Link, abbrev: integer, typename: string, keyname: string, valname: string, f: (&dwarf::DWDie) -> unit) -> loader::Sym {
    let name = mkinternaltypename(typename, keyname, valname)
    let symname = dwarf::INFO_PREFIX + name
    let s = d.ldr.lookup(symname, 0)
    if (s != 0) and (d.ldr.sym_type(s) == sym::SDWARFTYPE) {
        return s
    }
    let die = d.newdie(&dwtypes, abbrev, name)
    f(die)
    return d.dtolsym(die.sym)
}

function (d: &Dwctxt).synthesizemaptypes(ctxt: &Link, mutable die: &dwarf::DWDie) {
    let map_type = walktypedef(d.findprotodie(ctxt, "type:internal/runtime/maps.Map"))
    let table_type = walktypedef(d.findprotodie(ctxt, "type:internal/runtime/maps.table"))
    let groups_reference_type = walktypedef(d.findprotodie(ctxt, "type:internal/runtime/maps.groupsReference"))
    while die != nil {
        if die.abbrev != dwarf::DW_ABRV_MAPTYPE {
            die = die.link
            continue
        }
        let gotype = (assert_as<DwSym>(getattr(die, dwarf::DW_AT_TYPE).data) as loader::Sym)
        let mutable key_type = decodetype_map_key(d.ldr, d.arch, gotype)
        let mutable val_type = decodetype_map_value(d.ldr, d.arch, gotype)
        let mutable group_type = decodetype_map_group(d.ldr, d.arch, gotype)
        key_type = d.walksymtypedef(d.defgotype(key_type))
        val_type = d.walksymtypedef(d.defgotype(val_type))
        group_type = d.walksymtypedef(d.defgotype(group_type))
        let key_name = d.name_from_die_sym(key_type)
        let val_name = d.name_from_die_sym(val_type)
        let dw_groups_reference = d.mkinternaltype(ctxt, dwarf::DW_ABRV_STRUCTTYPE, "groupReference", key_name, val_name, function(dwh: &dwarf::DWDie) {
            d.copychildren(ctxt, dwh, groups_reference_type)
            d.substitutetype(dwh, "data", d.defptrto(group_type))
            newattr(dwh, dwarf::DW_AT_BYTE_SIZE, dwarf::DW_CLS_CONSTANT, getattr(groups_reference_type, dwarf::DW_AT_BYTE_SIZE).value, nil)
            newattr(dwh, dwarf::DW_AT_GO_KIND, dwarf::DW_CLS_CONSTANT, (abi::STRUCT as int64), 0)
        })
        let dw_table = d.mkinternaltype(ctxt, dwarf::DW_ABRV_STRUCTTYPE, "table", key_name, val_name, function(dwh_inner: &dwarf::DWDie) {
            d.copychildren(ctxt, dwh_inner, table_type)
            d.substitutetype(dwh_inner, "groups", dw_groups_reference)
            newattr(dwh_inner, dwarf::DW_AT_BYTE_SIZE, dwarf::DW_CLS_CONSTANT, getattr(table_type, dwarf::DW_AT_BYTE_SIZE).value, nil)
            newattr(dwh_inner, dwarf::DW_AT_GO_KIND, dwarf::DW_CLS_CONSTANT, (abi::STRUCT as int64), 0)
        })
        let dw_map = d.mkinternaltype(ctxt, dwarf::DW_ABRV_STRUCTTYPE, "map", key_name, val_name, function(dwh_inner_2: &dwarf::DWDie) {
            d.copychildren(ctxt, dwh_inner_2, map_type)
            d.substitutetype(dwh_inner_2, "dirPtr", d.defptrto(d.defptrto(dw_table)))
            newattr(dwh_inner_2, dwarf::DW_AT_BYTE_SIZE, dwarf::DW_CLS_CONSTANT, getattr(map_type, dwarf::DW_AT_BYTE_SIZE).value, nil)
            newattr(dwh_inner_2, dwarf::DW_AT_GO_KIND, dwarf::DW_CLS_CONSTANT, (abi::STRUCT as int64), 0)
        })
        d.newrefattr(die, dwarf::DW_AT_TYPE, d.defptrto(dw_map))
        die = die.link
    }
}

function (d: &Dwctxt).synthesizechantypes(ctxt: &Link, mutable die: &dwarf::DWDie) {
    let sudog = walktypedef(d.findprotodie(ctxt, "type:runtime.sudog"))
    let waitq = walktypedef(d.findprotodie(ctxt, "type:runtime.waitq"))
    let hchan = walktypedef(d.findprotodie(ctxt, "type:runtime.hchan"))
    if (sudog == nil) or (waitq == nil) or (hchan == nil) {
        return
    }
    let sudogsize = (getattr(sudog, dwarf::DW_AT_BYTE_SIZE).value as integer)
    while die != nil {
        if die.abbrev != dwarf::DW_ABRV_CHANTYPE {
            die = die.link
            continue
        }
        let elemgotype = (assert_as<DwSym>(getattr(die, dwarf::DW_AT_TYPE).data) as loader::Sym)
        let tname = d.ldr.sym_name(elemgotype)
        let elemname = tname[5..]
        let elemtype = d.walksymtypedef(d.defgotype(d.lookup_or_diag(tname)))
        let dwss = d.mkinternaltype(ctxt, dwarf::DW_ABRV_STRUCTTYPE, "sudog", elemname, "", function(dws: &dwarf::DWDie) {
            d.copychildren(ctxt, dws, sudog)
            d.substitutetype(dws, "elem", d.defptrto(elemtype))
            newattr(dws, dwarf::DW_AT_BYTE_SIZE, dwarf::DW_CLS_CONSTANT, (sudogsize as int64), nil)
        })
        let dwws = d.mkinternaltype(ctxt, dwarf::DW_ABRV_STRUCTTYPE, "waitq", elemname, "", function(dww: &dwarf::DWDie) {
            d.copychildren(ctxt, dww, waitq)
            d.substitutetype(dww, "first", d.defptrto(dwss))
            d.substitutetype(dww, "last", d.defptrto(dwss))
            newattr(dww, dwarf::DW_AT_BYTE_SIZE, dwarf::DW_CLS_CONSTANT, getattr(waitq, dwarf::DW_AT_BYTE_SIZE).value, nil)
        })
        let dwhs = d.mkinternaltype(ctxt, dwarf::DW_ABRV_STRUCTTYPE, "hchan", elemname, "", function(dwh: &dwarf::DWDie) {
            d.copychildren(ctxt, dwh, hchan)
            d.substitutetype(dwh, "recvq", dwws)
            d.substitutetype(dwh, "sendq", dwws)
            newattr(dwh, dwarf::DW_AT_BYTE_SIZE, dwarf::DW_CLS_CONSTANT, getattr(hchan, dwarf::DW_AT_BYTE_SIZE).value, nil)
        })
        d.newrefattr(die, dwarf::DW_AT_TYPE, d.defptrto(dwhs))
        die = die.link
    }
}

// createUnitLength creates the initial length field with value v and update
// offset of unit_length if needed.
function (d: &Dwctxt).create_unit_length(su: &loader::SymbolBuilder, v: uint64) {
    if is_dwarf64(d.linkctxt) {
        su.add_uint32(d.arch, 0xFFFFFFFF)
    }
    d.add_dwarf_addr_field(su, v)
}

// addDwarfAddrField adds a DWARF field in DWARF 64bits or 32bits.
function (d: &Dwctxt).add_dwarf_addr_field(sb: &loader::SymbolBuilder, v: uint64) {
    if is_dwarf64(d.linkctxt) {
        sb.add_uint(d.arch, v)
    } else {
        sb.add_uint32(d.arch, (v as uint32))
    }
}

// addDwarfAddrRef adds a DWARF pointer in DWARF 64bits or 32bits.
function (d: &Dwctxt).add_dwarf_addr_ref(sb: &loader::SymbolBuilder, t: loader::Sym) {
    if is_dwarf64(d.linkctxt) {
        d.adddwarfref(sb, t, 8)
    } else {
        d.adddwarfref(sb, t, 4)
    }
}

// calcCompUnitRanges calculates the PC ranges of the compilation units.
function (d: &Dwctxt).calc_comp_unit_ranges() {
    let mutable prev_unit: &sym::CompilationUnit = nil
    for s in d.linkctxt.textp {
        let sym_inner = s
        let fi = d.ldr.func_info(sym_inner)
        if not fi.valid() {
            continue
        }
        let unit = d.ldr.sym_unit(sym_inner)
        if unit == nil {
            continue
        }
        let sval = d.ldr.sym_value(sym_inner)
        let u0val = d.ldr.sym_value(unit.textp[0])
        if prev_unit != unit {
            unit.p_cs = unit.p_cs.appending(dwarf::Range { start: sval - u0val })
            prev_unit = unit
        }
        unit.p_cs[unit.p_cs.length() - 1].end = (sval - u0val) + (d.ldr.data(sym_inner).length() as int64)
    }
}

function movetomodule(ctxt: &Link, parent: &dwarf::DWDie) {
    let mutable die = ctxt.runtime_cu.dw_info.child
    if die == nil {
        ctxt.runtime_cu.dw_info.child = parent.child
        return
    }
    while die.link != nil {
        die = die.link
    }
    die.link = parent.child
}

/*
 * Generate a sequence of opcodes that is as short as possible.
 * See section 6.2.5
 */
export const LINE_BASE = -4
export const LINE_RANGE = 10
export const PC_RANGE = (255 - OPCODE_BASE) / LINE_RANGE
export const OPCODE_BASE = 11

//x:linkname get_compilation_dir cmd/link/internal/ld.getCompilationDir
function get_compilation_dir() -> string {
    return "."
}

function (d: &Dwctxt).import_info_symbol(dsym: loader::Sym) {
    d.ldr.set_attr_reachable(dsym, true)
    d.ldr.set_attr_not_in_symbol_table(dsym, true)
    let dst = d.ldr.sym_type(dsym)
    if (dst != sym::SDWARFCONST) and (dst != sym::SDWARFABSFCN) {
        log::fatalf("error: DWARF info sym %d/%s with incorrect type %s", dsym, d.ldr.sym_name(dsym), d.ldr.sym_type(dsym).string())
    }
    let relocs = d.ldr.relocs(dsym)
    {
        let mutable i = 0
        while i < relocs.count() {
            let r = relocs.at(i)
            if r.type() != objabi::R_DWARFSECREF {
                i += 1
                continue
            }
            let rsym = r.sym()
            {
                let (_, ok) = d.rtmap[rsym]
                if ok {
                    i += 1
                    continue
                }
            }
            let sn = d.ldr.sym_name(rsym)
            let tn = sn[dwarf::INFO_PREFIX.length()..]
            let ts = d.ldr.lookup("type:" + tn, 0)
            d.defgotype(ts)
            i += 1
        }
    }
}

//x:linkname expand_file cmd/link/internal/ld.expandFile
function expand_file(mutable fname: string) -> string {
    fname = strings::trim_prefix(fname, src::FILE_SYM_PREFIX)
    return expand_goroot(fname)
}

// writeDirFileTables emits the portion of the DWARF line table
// prologue containing the include directories and file names,
// described in section 6.2.4 of the DWARF standard. It walks the
// filepaths for the unit to discover any common directories, which
// are emitted to the directory table first, then the file table is
// emitted after that.
//
// Note that there are some differences between DWARF versions 4 and 5
// regarding how files and directories are handled; the chief item is
// that in version 4 we have an implicit directory index 0 that holds
// the compilation dir, and an implicit file index 0 that holds the
// "primary" source file being compiled (with the assumption that
// we'll get these two pieces of info from attributes on the
// compilation unit DIE). DWARF version 5 does away with these
// implicit entries; if you want to refer to a file or dir, you have
// to mention it explicitly.
//
// So, let's say we have a Go package with import path
// "github.com/fruit/bowl" with two source files, "apple.go" and
// "orange.go". The directory and file table in version 4 might look
// like:
//
//	Dir Table:
//	1		github.com/fruit/bowl
//
//	File Table:
//	Entry	Dir	Time	Size	Name
//	1		0	0		0		<autogenerated>
//	2		1	0		0		apple.go
//	3		1	0		0		orange.go
//
// With DWARF version 5, the file and directory tables might look like
//
//	Dir Table:
//	0		.
//	1		github.com/fruit/bowl
//
//	File Table:
//	Entry	Dir	  Name
//	0		0	  ?                /* see remark below about this entry */
//	1		0	  <autogenerated>
//	2		1	  apple.go
//	3		1	  orange.go
//
// Also worth noting that the line table prolog allows you to control
// what items or fields appear in file and die entries (as opposed
// to the fixed dir/time/size/name format for files in DWARF 4).
function (d: &Dwctxt).write_dir_file_tables(unit: &sym::CompilationUnit, lsu: &loader::SymbolBuilder) {
    struct FileDir {
        base: string,
        dir: integer,
    }
    let dir_nums = {string: integer}::new()
    let mutable dirs = [string] { "." }
    dir_nums["."] = 0
    let mutable files = [FileDir]::with_length(0)
    if buildcfg::experiment.flags.dwarf5 {
        files = files.appending(FileDir { base: "?", dir: 0 })
    }
    for (i, name) in unit.file_table {
        let mutable name_inner = expand_file(name)
        if name_inner.length() == 0 {
            name_inner = fmt::sprintf("<missing>_%d", i)
        }
        let file = path::base(name_inner)
        let dir = path::dir(name_inner)
        let (mutable dir_idx, ok) = dir_nums[dir]
        if not ok and (dir != ".") {
            dir_idx = dir_nums.length()
            dir_nums[dir] = dir_idx
            dirs = dirs.appending(dir)
        }
        files = files.appending(FileDir { base: file, dir: dir_idx })
        {
            let i_inner = strings::index(name_inner, "runtime/proc.go")
            if (i_inner >= 0) and (unit.lib.pkg == "runtime") {
                d.dwmu.lock()
                if gdbscript == "" {
                    let mutable k = strings::index(name_inner, "runtime/proc.go")
                    gdbscript = name_inner[..<k] + "runtime/runtime-gdb.py"
                }
                d.dwmu.unlock()
            }
        }
    }
    let ls_dwsym = (lsu.sym() as DwSym)
    if buildcfg::experiment.flags.dwarf5 {
        lsu.add_uint8(1)
        dwarf::uleb128put(d, ls_dwsym, dwarf::DW_LNCT_PATH)
        dwarf::uleb128put(d, ls_dwsym, dwarf::DW_FORM_STRING)
        dwarf::uleb128put(d, ls_dwsym, (dirs.length() as int64))
        {
            let mutable k_inner = 0
            while k_inner < dirs.length() {
                d.add_string(ls_dwsym, dirs[k_inner])
                k_inner += 1
            }
        }
        lsu.add_uint8(2)
        dwarf::uleb128put(d, ls_dwsym, dwarf::DW_LNCT_PATH)
        dwarf::uleb128put(d, ls_dwsym, dwarf::DW_FORM_STRING)
        dwarf::uleb128put(d, ls_dwsym, dwarf::DW_LNCT_DIRECTORY_INDEX)
        dwarf::uleb128put(d, ls_dwsym, dwarf::DW_FORM_UDATA)
        dwarf::uleb128put(d, ls_dwsym, (files.length() as int64))
        {
            let mutable k_inner_2 = 0
            while k_inner_2 < files.length() {
                d.add_string(ls_dwsym, files[k_inner_2].base)
                dwarf::uleb128put(d, ls_dwsym, (files[k_inner_2].dir as int64))
                k_inner_2 += 1
            }
        }
    } else {
        {
            let mutable k_inner_3 = 1
            while k_inner_3 < dirs.length() {
                d.add_string(ls_dwsym, dirs[k_inner_3])
                k_inner_3 += 1
            }
        }
        lsu.add_uint8(0)
        {
            let mutable k_inner_4 = 0
            while k_inner_4 < files.length() {
                d.add_string(ls_dwsym, files[k_inner_4].base)
                dwarf::uleb128put(d, ls_dwsym, (files[k_inner_4].dir as int64))
                lsu.add_uint8(0)
                lsu.add_uint8(0)
                k_inner_4 += 1
            }
        }
        lsu.add_uint8(0)
    }
}

// writelines collects up and chains together the symbols needed to
// form the DWARF line table for the specified compilation unit,
// returning a list of symbols. The returned list will include an
// initial symbol containing the line table header and prologue (with
// file table), then a series of compiler-emitted line table symbols
// (one per live function), and finally an epilog symbol containing an
// end-of-sequence operator. The prologue and epilog symbols are passed
// in (having been created earlier); here we add content to them.
function (d: &Dwctxt).writelines(unit: &sym::CompilationUnit, line_prolog: loader::Sym) -> [loader::Sym] {
    let is_stmt = (1 as uint8)
    let mutable unitstart = ((-1) as int64)
    let mutable headerstart = ((-1) as int64)
    let mutable headerend = ((-1) as int64)
    let mutable syms = [loader::Sym]::with_capacity(unit.textp.length() + 2)
    syms = syms.appending(line_prolog)
    let lsu = d.ldr.make_symbol_updater(line_prolog)
    let ls_dwsym = (line_prolog as DwSym)
    newattr(unit.dw_info, dwarf::DW_AT_STMT_LIST, dwarf::DW_CLS_PTR, 0, ls_dwsym)
    let unit_length_offset = lsu.size()
    d.create_unit_length(lsu, 0)
    unitstart = lsu.size()
    if buildcfg::experiment.flags.dwarf5 {
        lsu.add_uint16(d.arch, 5)
        lsu.add_uint8((d.arch.ptr_size as uint8))
        lsu.add_uint8(0)
    } else {
        lsu.add_uint16(d.arch, 2)
    }
    let header_length_offset = lsu.size()
    d.add_dwarf_addr_field(lsu, 0)
    headerstart = lsu.size()
    lsu.add_uint8(1)
    if buildcfg::experiment.flags.dwarf5 {
        lsu.add_uint8(1)
    }
    lsu.add_uint8(is_stmt)
    lsu.add_uint8(LINE_BASE & 0xFF)
    lsu.add_uint8(LINE_RANGE)
    lsu.add_uint8(OPCODE_BASE)
    lsu.add_uint8(0)
    lsu.add_uint8(1)
    lsu.add_uint8(1)
    lsu.add_uint8(1)
    lsu.add_uint8(1)
    lsu.add_uint8(0)
    lsu.add_uint8(0)
    lsu.add_uint8(0)
    lsu.add_uint8(1)
    lsu.add_uint8(0)
    d.write_dir_file_tables(unit, lsu)
    headerend = lsu.size()
    let mutable unitlen = lsu.size() - unitstart
    for s in unit.textp {
        let fn_sym = s
        let (_, _, _, lines) = d.ldr.get_func_dwarf_aux_syms(fn_sym)
        if lines != 0 {
            syms = syms.appending(lines)
            unitlen += (d.ldr.data(lines).length() as int64)
        }
    }
    if d.linkctxt.target.head_type == objabi::HAIX {
        add_dwsect_cu_size(".debug_line", unit.lib.pkg, (unitlen as uint64))
    }
    if is_dwarf64(d.linkctxt) {
        lsu.set_uint(d.arch, unit_length_offset + 4, (unitlen as uint64))
        lsu.set_uint(d.arch, header_length_offset, ((headerend - headerstart) as uint64))
    } else {
        lsu.set_uint32(d.arch, unit_length_offset, (unitlen as uint32))
        lsu.set_uint32(d.arch, header_length_offset, ((headerend - headerstart) as uint32))
    }
    return syms
}

// writepcranges generates the DW_AT_ranges table for compilation unit
// "unit", and returns a collection of ranges symbols (one for the
// compilation unit DIE itself and the remainder from functions in the unit).
function (d: &Dwctxt).writepcranges(unit: &sym::CompilationUnit, base: loader::Sym, pcs: [dwarf::Range], range_prolog: loader::Sym, debugaddrsym: loader::Sym) -> [loader::Sym] {
    let mutable syms = [loader::Sym]::with_capacity(unit.range_syms.length() + 1)
    syms = syms.appending(range_prolog)
    let rsu = d.ldr.make_symbol_updater(range_prolog)
    let r_dw_sym = (range_prolog as DwSym)
    newattr(unit.dw_info, dwarf::DW_AT_RANGES, dwarf::DW_CLS_PTR, rsu.size(), r_dw_sym)
    newattr(unit.dw_info, dwarf::DW_AT_LOW_PC, dwarf::DW_CLS_ADDRESS, 0, (base as DwSym))
    if buildcfg::experiment.flags.dwarf5 and (debugaddrsym != 0) {
        let debugaddr = d.ldr.make_symbol_updater(debugaddrsym)
        dwarf::put_rng_list_ranges(d, r_dw_sym, (base as DwSym), pcs)
        let drelocs = d.ldr.relocs(range_prolog)
        {
            let mutable ri = 0
            while ri < drelocs.count() {
                let r = drelocs.at(ri)
                if not r.type().is_dw_txt_addr() {
                    ri += 1
                    continue
                }
                let cusym = d.dtolsym(unit.dw_info.sym)
                d.assign_debug_addr_slot(unit, cusym, r, debugaddr)
                ri += 1
            }
        }
    } else {
        dwarf::put_based_ranges(d, r_dw_sym, pcs)
    }
    let mutable rsize = (rsu.size() as uint64)
    for ls in unit.range_syms {
        let s = ls
        syms = syms.appending(s)
        rsize += (d.ldr.sym_size(s) as uint64)
    }
    if d.linkctxt.target.head_type == objabi::HAIX {
        add_dwsect_cu_size(".debug_ranges", unit.lib.pkg, rsize)
    }
    return syms
}

/*
 *  Emit .debug_frame
 */
const DATA_ALIGNMENT_FACTOR = -4

//x:linkname append_pc_delta_cfa cmd/link/internal/ld.appendPCDeltaCFA
// appendPCDeltaCFA appends per-PC CFA deltas to b and returns the final slice.
function append_pc_delta_cfa(arch: &sys::Arch, mutable b: [byte], deltapc: int64, cfa: int64) -> [byte] {
    b = b.appending(dwarf::DW_CFA_DEF_CFA_OFFSET_SF)
    b = dwarf::append_sleb128(b, cfa / DATA_ALIGNMENT_FACTOR)
    when {
        (deltapc < 0x40) => {
            b = b.appending(((dwarf::DW_CFA_ADVANCE_LOC + deltapc) as uint8))
        }
        (deltapc < 0x100) => {
            b = b.appending(dwarf::DW_CFA_ADVANCE_LOC1)
            b = b.appending((deltapc as uint8))
        }
        (deltapc < 0x10000) => {
            b = b.appending_all([dwarf::DW_CFA_ADVANCE_LOC2, 0, 0])
            arch.byte_order.put_uint16(b[b.length() - 2..], (deltapc as uint16))
        }
        _ => {
            b = b.appending_all([dwarf::DW_CFA_ADVANCE_LOC4, 0, 0, 0, 0])
            arch.byte_order.put_uint32(b[b.length() - 4..], (deltapc as uint32))
        }
    }
    return b
}

function (d: &Dwctxt).writeframes(fs: loader::Sym) -> DwarfSecInfo {
    let fsd = (fs as DwSym)
    let fsu = d.ldr.make_symbol_updater(fs)
    fsu.set_type(sym::SDWARFSECT)
    let isdw64 = is_dwarf64(d.linkctxt)
    let haslr = d.linkctxt.target.arch.has_lr
    let mutable length_field_size = (4 as int64)
    if isdw64 {
        length_field_size += 8
    }
    let mutable cie_reserve = (16 as uint32)
    if haslr {
        cie_reserve = 32
    }
    if isdw64 {
        cie_reserve += 4
    }
    d.create_unit_length(fsu, (cie_reserve as uint64))
    d.add_dwarf_addr_field(fsu, ~(0 as uint64))
    fsu.add_uint8(3)
    fsu.add_uint8(0)
    dwarf::uleb128put(d, fsd, 1)
    dwarf::sleb128put(d, fsd, DATA_ALIGNMENT_FACTOR)
    dwarf::uleb128put(d, fsd, (thearch.dwarfreglr as int64))
    fsu.add_uint8(dwarf::DW_CFA_DEF_CFA)
    dwarf::uleb128put(d, fsd, (thearch.dwarfregsp as int64))
    if haslr {
        dwarf::uleb128put(d, fsd, (0 as int64))
        fsu.add_uint8(dwarf::DW_CFA_SAME_VALUE)
        dwarf::uleb128put(d, fsd, (thearch.dwarfreglr as int64))
        fsu.add_uint8(dwarf::DW_CFA_VAL_OFFSET)
        dwarf::uleb128put(d, fsd, (thearch.dwarfregsp as int64))
        dwarf::uleb128put(d, fsd, (0 as int64))
    } else {
        dwarf::uleb128put(d, fsd, (d.arch.ptr_size as int64))
        fsu.add_uint8(dwarf::DW_CFA_OFFSET_EXTENDED)
        dwarf::uleb128put(d, fsd, (thearch.dwarfreglr as int64))
        dwarf::uleb128put(d, fsd, ((-d.arch.ptr_size) as int64) / DATA_ALIGNMENT_FACTOR)
    }
    let pad = ((cie_reserve as int64) + length_field_size) - (d.ldr.data(fs).length() as int64)
    if pad < 0 {
        exitf("dwarf: cieReserve too small by %d bytes.", -pad)
    }
    let internal_exec = (d.linkctxt.target.build_mode == BUILD_MODE_EXE) and d.linkctxt.is_internal()
    let add_addr_plus = loader::gen_add_addr_plus_func(internal_exec)
    fsu.add_bytes(zeros[..<pad])
    let mutable delta_buf: [byte] = nil
    let pcsp = obj::new_pc_iter((d.arch.min_lc as uint32))
    for s in d.linkctxt.textp {
        let fn = s
        let fi = d.ldr.func_info(fn)
        if not fi.valid() {
            continue
        }
        let fpcsp = d.ldr.pcsp(s)
        delta_buf = delta_buf[..<0]
        if haslr and fi.top_frame() {
            delta_buf = delta_buf.appending(dwarf::DW_CFA_UNDEFINED)
            delta_buf = dwarf::append_uleb128(delta_buf, (thearch.dwarfreglr as uint64))
        }
        {
            pcsp.init(d.linkctxt.loader.data(fpcsp))
            while not pcsp.done {
                let mutable nextpc = pcsp.next_pc
                if (nextpc as int64) == (d.ldr.data(fn).length() as int64) {
                    nextpc -= 1
                    if nextpc < pcsp.pc {
                        pcsp.next()
                        continue
                    }
                }
                let mutable spdelta = (pcsp.value as int64)
                if not haslr {
                    spdelta += (d.arch.ptr_size as int64)
                }
                if haslr and not fi.top_frame() {
                    if pcsp.value > 0 {
                        delta_buf = delta_buf.appending(dwarf::DW_CFA_OFFSET_EXTENDED_SF)
                        delta_buf = dwarf::append_uleb128(delta_buf, (thearch.dwarfreglr as uint64))
                        delta_buf = dwarf::append_sleb128(delta_buf, -spdelta / DATA_ALIGNMENT_FACTOR)
                    } else {
                        delta_buf = delta_buf.appending(dwarf::DW_CFA_SAME_VALUE)
                        delta_buf = dwarf::append_uleb128(delta_buf, (thearch.dwarfreglr as uint64))
                    }
                }
                delta_buf = append_pc_delta_cfa(d.arch, delta_buf, (nextpc as int64) - (pcsp.pc as int64), spdelta)
                pcsp.next()
            }
        }
        let pad_inner = (rnd((delta_buf.length() as int64), (d.arch.ptr_size as int64)) as integer) - delta_buf.length()
        delta_buf = delta_buf.extend(zeros[..<pad_inner])
        let mutable fde_length = ((4 + (2 * d.arch.ptr_size) + delta_buf.length()) as uint64)
        if isdw64 {
            fde_length += 4
        }
        d.create_unit_length(fsu, fde_length)
        if d.linkctxt.target.link_mode == LINK_EXTERNAL {
            d.add_dwarf_addr_ref(fsu, fs)
        } else {
            d.add_dwarf_addr_field(fsu, 0)
        }
        add_addr_plus(fsu, d.arch, s, 0)
        fsu.add_uint_xx(d.arch, (d.ldr.data(fn).length() as uint64), d.arch.ptr_size)
        fsu.add_bytes(delta_buf)
        if d.linkctxt.target.head_type == objabi::HAIX {
            add_dwsect_cu_size(".debug_frame", d.ldr.sym_pkg(fn), fde_length + (length_field_size as uint64))
        }
    }
    return DwarfSecInfo { syms: [loader::Sym] { fs } }
}

function (d: &Dwctxt).write_unit_info(u: &sym::CompilationUnit, abbrevsym: loader::Sym, addrsym: loader::Sym, info_epilog: loader::Sym) -> [loader::Sym] {
    let syms = [loader::Sym]::with_length(0)
    if (u.textp.length() == 0) and (u.dw_info.child == nil) and (u.var_di_es.length() == 0) {
        return syms
    }
    let compunit = u.dw_info
    let s = d.dtolsym(compunit.sym)
    let su = d.ldr.make_symbol_updater(s)
    d.create_unit_length(su, 0)
    let mutable dwver = 4
    if buildcfg::experiment.flags.dwarf5 {
        dwver = 5
    }
    su.add_uint16(d.arch, (dwver as uint16))
    if buildcfg::experiment.flags.dwarf5 {
        su.add_uint8((dwarf::DW_UT_COMPILE as uint8))
        su.add_uint8((d.arch.ptr_size as uint8))
        d.add_dwarf_addr_ref(su, abbrevsym)
    } else {
        d.add_dwarf_addr_ref(su, abbrevsym)
        su.add_uint8((d.arch.ptr_size as uint8))
    }
    let ds = (s as DwSym)
    dwarf::uleb128put(d, ds, (compunit.abbrev as int64))
    if buildcfg::experiment.flags.dwarf5 {
        let abattr = getattr(compunit, dwarf::DW_AT_ADDR_BASE)
        if abattr != nil {
            abattr.data = (addrsym as DwSym)
        }
    }
    dwarf::put_attrs(d, ds, compunit.abbrev, compunit.attr)
    let mutable cu = [loader::Sym]::with_capacity(u.abs_fn_di_es.length() + u.func_di_es.length())
    cu = cu.appending(s)
    cu = cu.extend(u.abs_fn_di_es)
    cu = cu.extend(u.func_di_es)
    if u.consts != 0 {
        cu = cu.appending(u.consts)
    }
    cu = cu.extend(u.var_di_es)
    let mutable cusize: int64 = 0
    for child in cu {
        cusize += (d.ldr.data(child).length() as int64)
    }
    {
        let mutable die = compunit.child
        while die != nil {
            let l = cu.length()
            let last_sym_sz = (d.ldr.data(cu[l - 1]).length() as int64)
            cu = d.putdie(cu, die)
            if last_sym_sz != (d.ldr.data(cu[l - 1]).length() as int64) {
                cusize = (cusize - last_sym_sz) + (d.ldr.data(cu[l - 1]).length() as int64)
            }
            for child_inner in cu[l..] {
                cusize += (d.ldr.data(child_inner).length() as int64)
            }
            die = die.link
        }
    }
    let culu = d.ldr.make_symbol_updater(info_epilog)
    culu.add_uint8(0)
    cu = cu.appending(info_epilog)
    cusize += 1
    if d.linkctxt.target.head_type == objabi::HAIX {
        add_dwsect_cu_size(".debug_info", d.get_pkg_from_cu_sym(s), (cusize as uint64))
    }
    if is_dwarf64(d.linkctxt) {
        cusize -= 12
        su.set_uint(d.arch, 4, (cusize as uint64))
    } else {
        cusize -= 4
        su.set_uint32(d.arch, 0, (cusize as uint32))
    }
    return syms.extend(cu)
}

function (d: &Dwctxt).writegdbscript() -> DwarfSecInfo {
    if d.linkctxt.target.head_type == objabi::HAIX {
        return DwarfSecInfo {}
    }
    if (d.linkctxt.target.link_mode == LINK_EXTERNAL) and (d.linkctxt.target.head_type == objabi::HWINDOWS) and (d.linkctxt.target.build_mode == BUILD_MODE_C_ARCHIVE) {
        return DwarfSecInfo {}
    }
    if gdbscript == "" {
        return DwarfSecInfo {}
    }
    let gs = d.ldr.create_sym_for_update(".debug_gdb_scripts", 0)
    gs.set_type(sym::SDWARFSECT)
    gs.add_uint8(GDB_SCRIPT_PYTHON_FILE_ID)
    gs.addstring(gdbscript)
    return DwarfSecInfo { syms: [loader::Sym] { gs.sym() } }
}

let mutable prototypedies: {string: &dwarf::DWDie}

//x:linkname dwarf_enabled cmd/link/internal/ld.dwarfEnabled
function dwarf_enabled(ctxt: &Link) -> boolean {
    if *flag_w {
        return false
    }
    if (ctxt.target.head_type == objabi::HPLAN9) or (ctxt.target.head_type == objabi::HJS) or (ctxt.target.head_type == objabi::HWASIP1) {
        return false
    }
    if ctxt.target.link_mode == LINK_EXTERNAL {
        when {
            ctxt.target.is_elf_field => {
            }
            (ctxt.target.head_type == objabi::HDARWIN) => {
            }
            (ctxt.target.head_type == objabi::HWINDOWS) => {
            }
            (ctxt.target.head_type == objabi::HAIX) => {
                let (res, err) = dwarf::is_dwarf_enabled_on_aix_ld(ctxt.extld())
                if err != nil {
                    exitf("%v", err)
                }
                return res
            }
            _ => {
                return false
            }
        }
    }
    return true
}

// mkBuiltinType populates the dwctxt2 sym lookup maps for the
// newly created builtin type DIE 'typeDie'.
function (d: &Dwctxt).mk_builtin_type(ctxt: &Link, abrv: integer, tname: string) -> &dwarf::DWDie {
    let die = d.newdie(&dwtypes, abrv, tname)
    let gotype = d.lookup_or_diag("type:" + tname)
    let ds = (assert_as<DwSym>(die.sym) as loader::Sym)
    d.rtmap[ds] = gotype
    d.tdmap[gotype] = ds
    return die
}

// assignDebugAddrSlot assigns a slot (if needed) in the .debug_addr
// section fragment of the specified unit for the function pointed to
// by R_DWTXTADDR_* relocation r.  The slot index selected will be
// filled in when the relocation is actually applied/resolved.
function (d: &Dwctxt).assign_debug_addr_slot(unit: &sym::CompilationUnit, fnsym: loader::Sym, r: loader::Reloc, sb: &loader::SymbolBuilder) {
    let rsym = r.sym()
    if unit.addrs == nil {
        unit.addrs = {sym::LoaderSym: uint32}::new()
    }
    {
        let (_, ok) = unit.addrs[rsym]
        if ok {
        } else {
            let sl = unit.addrs.length()
            let rt = r.type()
            let (lim, _) = rt.dw_txt_addr_reloc_params()
            if sl > lim {
                log::fatalf("internal error: %s relocation overflow on infosym for %s", rt.string(), d.ldr.sym_name(fnsym))
            }
            unit.addrs[rsym] = (sl as uint32)
            sb.add_addr_plus(d.arch, rsym, 0)
            let data = sb.data()
            if d.arch.ptr_size == 4 {
                d.arch.byte_order.put_uint32(data[data.length() - 4..], (d.ldr.sym_value(rsym) as uint32))
            } else {
                d.arch.byte_order.put_uint64(data[data.length() - 8..], (d.ldr.sym_value(rsym) as uint64))
            }
        }
    }
}

// dwarfVisitFunction takes a function (text) symbol and processes the
// subprogram DIE for the function and picks up any other DIEs
// (absfns, types) that it references.
function (d: &Dwctxt).dwarf_visit_function(fn_sym: loader::Sym, unit: &sym::CompilationUnit) {
    let (infosym, _, rangesym, _) = d.ldr.get_func_dwarf_aux_syms(fn_sym)
    if infosym == 0 {
        return
    }
    d.ldr.set_attr_not_in_symbol_table(infosym, true)
    d.ldr.set_attr_reachable(infosym, true)
    unit.func_di_es = unit.func_di_es.appending(infosym)
    if rangesym != 0 {
        d.ldr.set_attr_not_in_symbol_table(rangesym, true)
        d.ldr.set_attr_reachable(rangesym, true)
        unit.range_syms = unit.range_syms.appending(rangesym)
    }
    let drelocs = d.ldr.relocs(infosym)
    {
        let mutable ri = 0
        while ri < drelocs.count() {
            let r = drelocs.at(ri)
            if r.type() == objabi::R_USETYPE {
                d.defgotype(r.sym())
                ri += 1
                continue
            }
            if r.type() != objabi::R_DWARFSECREF {
                ri += 1
                continue
            }
            let rsym = r.sym()
            let rst = d.ldr.sym_type(rsym)
            if rst == sym::SDWARFABSFCN {
                if not d.ldr.attr_on_list(rsym) {
                    d.ldr.set_attr_on_list(rsym, true)
                    unit.abs_fn_di_es = unit.abs_fn_di_es.appending(rsym)
                    d.import_info_symbol(rsym)
                }
                ri += 1
                continue
            }
            if (rst != sym::SDWARFTYPE) and (rst != sym::SXXX) {
                ri += 1
                continue
            }
            {
                let (_, ok) = d.rtmap[rsym]
                if ok {
                    ri += 1
                    continue
                }
            }
            let rsn = d.ldr.sym_name(rsym)
            let tn = rsn[dwarf::INFO_PREFIX.length()..]
            let ts = d.ldr.lookup("type:" + tn, 0)
            d.defgotype(ts)
            ri += 1
        }
    }
}

//x:linkname dwarf_generate_debug_info cmd/link/internal/ld.dwarfGenerateDebugInfo
// dwarfGenerateDebugInfo generated debug info entries for all types,
// variables and functions in the program.
// Along with dwarfGenerateDebugSyms they are the two main entry points into
// dwarf generation: dwarfGenerateDebugInfo does all the work that should be
// done before symbol names are mangled while dwarfGenerateDebugSyms does
// all the work that can only be done after addresses have been assigned to
// text symbols.
function dwarf_generate_debug_info(ctxt: &Link) {
    if not dwarf_enabled(ctxt) {
        return
    }
    let d = &Dwctxt { linkctxt: ctxt, ldr: ctxt.loader, arch: ctxt.target.arch, tmap: {string: loader::Sym}::new(), tdmap: {loader::Sym: loader::Sym}::new(), rtmap: {loader::Sym: loader::Sym}::new() }
    d.type_runtime_eface = d.lookup_or_diag("type:runtime.eface")
    d.type_runtime_iface = d.lookup_or_diag("type:runtime.iface")
    if ctxt.target.head_type == objabi::HAIX {
        dwsect_cu_size = {string: uint64}::new()
    }
    newattr(&dwtypes, dwarf::DW_AT_NAME, dwarf::DW_CLS_STRING, ("dwtypes".length() as int64), "dwtypes")
    d.newdie(&dwtypes, dwarf::DW_ABRV_NULLTYPE, "<unspecified>")
    let unsafeptr_die = d.mk_builtin_type(ctxt, dwarf::DW_ABRV_BARE_PTRTYPE, "unsafe.Pointer")
    newattr(unsafeptr_die, dwarf::DW_AT_GO_RUNTIME_TYPE, dwarf::DW_CLS_GO_TYPEREF, 0, (d.lookup_or_diag("type:unsafe.Pointer") as DwSym))
    let uintptr_die = d.mk_builtin_type(ctxt, dwarf::DW_ABRV_BASETYPE, "uintptr")
    newattr(uintptr_die, dwarf::DW_AT_ENCODING, dwarf::DW_CLS_CONSTANT, dwarf::DW_ATE_UNSIGNED, 0)
    newattr(uintptr_die, dwarf::DW_AT_BYTE_SIZE, dwarf::DW_CLS_CONSTANT, (d.arch.ptr_size as int64), 0)
    newattr(uintptr_die, dwarf::DW_AT_GO_KIND, dwarf::DW_CLS_CONSTANT, (abi::UINTPTR as int64), 0)
    newattr(uintptr_die, dwarf::DW_AT_GO_RUNTIME_TYPE, dwarf::DW_CLS_GO_TYPEREF, 0, (d.lookup_or_diag("type:uintptr") as DwSym))
    d.uintptr_info_sym = d.must_find("uintptr")
    prototypedies = {string: &dwarf::DWDie} { "type:runtime.stringStructDWARF": nil, "type:runtime.slice": nil, "type:runtime.sudog": nil, "type:runtime.waitq": nil, "type:runtime.hchan": nil, "type:internal/runtime/maps.Map": nil, "type:internal/runtime/maps.table": nil, "type:internal/runtime/maps.groupsReference": nil }
    for typ in [string] { "type:internal/abi.Type", "type:internal/abi.ArrayType", "type:internal/abi.ChanType", "type:internal/abi.FuncType", "type:internal/abi.MapType", "type:internal/abi.PtrType", "type:internal/abi.SliceType", "type:internal/abi.StructType", "type:internal/abi.InterfaceType", "type:internal/abi.ITab", "type:internal/abi.Imethod" } {
        d.defgotype(d.lookup_or_diag(typ))
    }
    let dwroot: dwarf::DWDie = dwarf::DWDie {}
    let flag_variants = {string: boolean}::new()
    for lib in ctxt.library {
        let mutable consts = d.ldr.lookup(dwarf::CONST_INFO_PREFIX + lib.pkg, 0)
        for unit in lib.units {
            if consts != 0 {
                unit.consts = consts
                d.import_info_symbol(consts)
                consts = 0
            }
            ctxt.comp_units = ctxt.comp_units.appending(unit)
            if unit.lib.pkg == "runtime" {
                ctxt.runtime_cu = unit
            }
            let mutable cuabrv = dwarf::DW_ABRV_COMPUNIT
            if unit.textp.length() == 0 {
                cuabrv = dwarf::DW_ABRV_COMPUNIT_TEXTLESS
            }
            unit.dw_info = d.newdie(&dwroot, cuabrv, unit.lib.pkg)
            newattr(unit.dw_info, dwarf::DW_AT_LANGUAGE, dwarf::DW_CLS_CONSTANT, (dwarf::DW_LANG_GO as int64), 0)
            let comp_dir = get_compilation_dir()
            newattr(unit.dw_info, dwarf::DW_AT_COMP_DIR, dwarf::DW_CLS_STRING, (comp_dir.length() as int64), comp_dir)
            let mutable pe_data: [byte] = nil
            {
                let producer_extra = d.ldr.lookup(dwarf::CU_INFO_PREFIX + "producer." + unit.lib.pkg, 0)
                if producer_extra != 0 {
                    pe_data = d.ldr.data(producer_extra)
                }
            }
            let mutable producer = "Go cmd/compile " + buildcfg::version
            if pe_data.length() > 0 {
                producer += "; " + (pe_data as string)
                flag_variants[(pe_data as string)] = true
            } else {
                flag_variants[""] = true
            }
            newattr(unit.dw_info, dwarf::DW_AT_PRODUCER, dwarf::DW_CLS_STRING, (producer.length() as int64), producer)
            let mutable pkgname_inner: string = ""
            {
                let pn_sym_idx = d.ldr.lookup(dwarf::CU_INFO_PREFIX + "packagename." + unit.lib.pkg, 0)
                if pn_sym_idx != 0 {
                    let pns_data = d.ldr.data(pn_sym_idx)
                    pkgname_inner = (pns_data as string)
                }
            }
            newattr(unit.dw_info, dwarf::DW_AT_GO_PACKAGE_NAME, dwarf::DW_CLS_STRING, (pkgname_inner.length() as int64), pkgname_inner)
            if buildcfg::experiment.flags.dwarf5 and (cuabrv == dwarf::DW_ABRV_COMPUNIT) {
                newattr(unit.dw_info, dwarf::DW_AT_ADDR_BASE, dwarf::DW_CLS_REFERENCE, 0, 0)
            }
            for s in unit.textp {
                d.dwarf_visit_function(s, unit)
            }
        }
    }
    if (check_strict_dups > 1) and (flag_variants.length() > 1) {
        check_strict_dups = 1
    }
    {
        let mutable idx = (1 as loader::Sym)
        while idx < (d.ldr.n_def() as loader::Sym) {
            if not d.ldr.attr_reachable(idx) or d.ldr.attr_not_in_symbol_table(idx) or (d.ldr.sym_version(idx) >= sym::SYM_VER_STATIC) {
                idx += 1
                continue
            }
            let t = d.ldr.sym_type(idx)
            when {
                t.is_rodata(), t.is_data(), t.is_noptrdata(), (t == sym::STYPE), (t == sym::SBSS), (t == sym::SNOPTRBSS), (t == sym::STLSBSS), (t == sym::SMODULEDATA) => {
                }
                _ => {
                    idx += 1
                    continue
                }
            }
            let gt = d.ldr.sym_go_type(idx)
            if gt == 0 {
                if t == sym::SRODATA {
                    if d.ldr.is_dict(idx) {
                        let relocs = d.ldr.relocs(idx)
                        {
                            let mutable i = 0
                            while i < relocs.count() {
                                let reloc = relocs.at(i)
                                if reloc.type() == objabi::R_USEIFACE {
                                    d.defgotype(reloc.sym())
                                }
                                i += 1
                            }
                        }
                    }
                }
                idx += 1
                continue
            }
            if d.ldr.is_file_local(idx) {
                idx += 1
                continue
            }
            let var_die = d.ldr.get_var_dwarf_aux_sym(idx)
            if var_die != 0 {
                let unit_inner = d.ldr.sym_unit(idx)
                d.defgotype(gt)
                unit_inner.var_di_es = unit_inner.var_di_es.appending(var_die)
            }
            idx += 1
        }
    }
    d.synthesizestringtypes(ctxt, dwtypes.child)
    d.synthesizeslicetypes(ctxt, dwtypes.child)
    d.synthesizemaptypes(ctxt, dwtypes.child)
    d.synthesizechantypes(ctxt, dwtypes.child)
}

//x:linkname dwarf_generate_debug_syms cmd/link/internal/ld.dwarfGenerateDebugSyms
// dwarfGenerateDebugSyms constructs debug_line, debug_frame, and
// debug_loc. It also writes out the debug_info section using symbols
// generated in dwarfGenerateDebugInfo.
function dwarf_generate_debug_syms(ctxt: &Link) {
    if not dwarf_enabled(ctxt) {
        return
    }
    let d = &Dwctxt { linkctxt: ctxt, ldr: ctxt.loader, arch: ctxt.target.arch, dwmu: &sync::Mutex {} }
    d.dwarf_generate_debug_syms()
}

// dwUnitSyms stores input and output symbols for DWARF generation
// for a given compilation unit.
struct DwUnitSyms {
    line_prolog: loader::Sym,
    range_prolog: loader::Sym,
    info_epilog: loader::Sym,
    linesyms: [loader::Sym],
    infosyms: [loader::Sym],
    locsyms: [loader::Sym],
    rangessyms: [loader::Sym],
    addrsym: loader::Sym,
}

// dwUnitPortion assembles the DWARF content for a given comp unit:
// debug_info, debug_lines, debug_ranges(V4) or debug_rnglists (V5),
// debug_loc (V4) or debug_loclists (V5) and debug_addr (V5);
// debug_frame is handled elsewhere. Order is important; the calls to
// writelines and writepcranges below make updates to the compilation
// unit DIE, hence they have to happen before the call to
// writeUnitInfo.
function (d: &Dwctxt).dw_unit_portion(u: &sym::CompilationUnit, abbrevsym: loader::Sym, us: &DwUnitSyms) {
    if u.dw_info.abbrev != dwarf::DW_ABRV_COMPUNIT_TEXTLESS {
        us.linesyms = d.writelines(u, us.line_prolog)
        let base = u.textp[0]
        if buildcfg::experiment.flags.dwarf5 {
            d.writedebugaddr(u, us.addrsym)
        }
        us.rangessyms = d.writepcranges(u, base, u.p_cs, us.range_prolog, us.addrsym)
        us.locsyms = d.collect_unit_locs(u)
    }
    us.infosyms = d.write_unit_info(u, abbrevsym, us.addrsym, us.info_epilog)
}

// writedebugaddr scans the symbols of interest in unit for
// R_DWTXTADDR_R* relocations and converts these into the material
// we'll need to generate the .debug_addr section for the unit. This
// will create a map within the unit (as a side effect), mapping func
// symbol to debug_addr slot.
function (d: &Dwctxt).writedebugaddr(unit: &sym::CompilationUnit, debugaddr: loader::Sym) {
    let dasu = d.ldr.make_symbol_updater(debugaddr)
    let mutable dsyms: [loader::Sym] = nil
    for s in unit.textp {
        let fn_sym = s
        let (infosym, locsym, rangessym, _) = d.ldr.get_func_dwarf_aux_syms(fn_sym)
        dsyms = dsyms[..<0]
        dsyms = dsyms.appending(infosym)
        if rangessym != 0 {
            dsyms = dsyms.appending(rangessym)
        }
        if locsym != 0 {
            dsyms = dsyms.appending(locsym)
        }
        for dsym in dsyms {
            let drelocs = d.ldr.relocs(dsym)
            {
                let mutable ri = 0
                while ri < drelocs.count() {
                    let r = drelocs.at(ri)
                    if not r.type().is_dw_txt_addr() {
                        ri += 1
                        continue
                    }
                    let rsym = r.sym()
                    let rst = d.ldr.sym_type(rsym)
                    if not rst.is_text() {
                        log::fatalf("internal error: R_DWTXTADDR_* relocation on dwinfosym for %s against non-function %s type:%s", d.ldr.sym_name(fn_sym), d.ldr.sym_name(rsym), rst.string())
                    }
                    {
                        let runit = d.ldr.sym_unit(rsym)
                        if runit != unit {
                            log::fatalf("internal error: R_DWTXTADDR_* relocation target text sym unit mismatch (want %q got %q)", unit.lib.pkg, runit.lib.pkg)
                        }
                    }
                    d.assign_debug_addr_slot(unit, fn_sym, r, dasu)
                    ri += 1
                }
            }
        }
    }
}

function (d: &Dwctxt).dwarf_generate_debug_syms() {
    let abbrev_sec = d.writeabbrev()
    dwarfp = dwarfp.appending(abbrev_sec)
    d.calc_comp_unit_ranges()
    slices::sort_func(d.linkctxt.comp_units, compilation_unit_by_start_pc_cmp)
    for u in d.linkctxt.comp_units {
        reversetree(&u.dw_info.child)
    }
    reversetree(&dwtypes.child)
    movetomodule(d.linkctxt, &dwtypes)
    let mk_sec_sym = function(name: string) -> loader::Sym {
        let s = d.ldr.create_sym_for_update(name, 0)
        s.set_type(sym::SDWARFSECT)
        s.set_reachable(true)
        return s.sym()
    }
    let mk_anon_sym = function(kind: sym::SymKind) -> loader::Sym {
        let s_inner = d.ldr.make_symbol_updater(d.ldr.create_ext_sym("", 0))
        s_inner.set_type(kind)
        s_inner.set_reachable(true)
        return s_inner.sym()
    }
    let frame_sym = mk_sec_sym(".debug_frame")
    let line_sym = mk_sec_sym(".debug_line")
    let mutable ranges_sym: loader::Sym = 0
    let mutable loc_sym: loader::Sym = 0
    if buildcfg::experiment.flags.dwarf5 {
        ranges_sym = mk_sec_sym(".debug_rnglists")
        loc_sym = mk_sec_sym(".debug_loclists")
    } else {
        ranges_sym = mk_sec_sym(".debug_ranges")
        loc_sym = mk_sec_sym(".debug_loc")
    }
    let info_sym = mk_sec_sym(".debug_info")
    let mutable addr_sym: loader::Sym = 0
    if buildcfg::experiment.flags.dwarf5 {
        addr_sym = mk_sec_sym(".debug_addr")
    }
    let line_sec = DwarfSecInfo { syms: [loader::Sym] { line_sym } }
    let mutable frame_sec = DwarfSecInfo { syms: [loader::Sym] { frame_sym } }
    let info_sec = DwarfSecInfo { syms: [loader::Sym] { info_sym } }
    let addr_sec: DwarfSecInfo = DwarfSecInfo {}
    let mutable ranges_sec: DwarfSecInfo = DwarfSecInfo {}
    let mutable loc_sec: DwarfSecInfo = DwarfSecInfo {}
    if buildcfg::experiment.flags.dwarf5 {
        let addr_hdr = d.write_debug_addr_hdr()
        addr_sec.syms = [loader::Sym] { addr_sym, addr_hdr }
        let rnglists_hdr = d.write_debug_rng_lists_hdr()
        ranges_sec.syms = [loader::Sym] { ranges_sym, rnglists_hdr }
        let loclists_hdr = d.write_debug_loc_lists_hdr()
        loc_sec.syms = [loader::Sym] { loc_sym, loclists_hdr }
    } else {
        ranges_sec = DwarfSecInfo { syms: [loader::Sym] { ranges_sym } }
        loc_sec = DwarfSecInfo { syms: [loader::Sym] { loc_sym } }
    }
    let ncu = d.linkctxt.comp_units.length()
    let unit_syms = [DwUnitSyms]::with_length(ncu)
    {
        let mutable i = 0
        while i < ncu {
            let us = &unit_syms[i]
            us.line_prolog = mk_anon_sym(sym::SDWARFLINES)
            us.range_prolog = mk_anon_sym(sym::SDWARFRANGE)
            us.info_epilog = mk_anon_sym(sym::SDWARFFCN)
            us.addrsym = mk_anon_sym(sym::SDWARFADDR)
            i += 1
        }
    }
    let wg: sync::WaitGroup = sync::WaitGroup {}
    let mutable sema = Channel<struct {}>::new(runtime::gomaxprocs(0))
    wg.add(1)
    concurrently {
        sema.send(struct {} {})
        defer function() {
            sema.receive()
            wg.done()
        }()
        frame_sec = d.writeframes(frame_sym)
    }
    wg.add(d.linkctxt.comp_units.length())
    {
        let mutable i_inner = 0
        while i_inner < ncu {
            concurrently { function(u_inner: &sym::CompilationUnit, us_inner: &DwUnitSyms) {
                    sema.send(struct {} {})
                    defer function() {
                        sema.receive()
                        wg.done()
                    }()
                    d.dw_unit_portion(u_inner, abbrev_sec.sec_sym(), us_inner)
                }(d.linkctxt.comp_units[i_inner], &unit_syms[i_inner]) }
            i_inner += 1
        }
    }
    wg.wait()
    let mark_reachable = function(syms: [loader::Sym]) -> [loader::Sym] {
        for s_inner_2 in syms {
            d.ldr.set_attr_not_in_symbol_table(s_inner_2, true)
            d.ldr.set_attr_reachable(s_inner_2, true)
        }
        return syms
    }
    let patch_hdr = function(sec: &DwarfSecInfo, mutable len_inner: uint64) {
        let hdrsym = sec.syms[1]
        len_inner += (d.ldr.sym_size(hdrsym) as uint64)
        let su = d.ldr.make_symbol_updater(hdrsym)
        if is_dwarf64(d.linkctxt) {
            len_inner -= 12
            su.set_uint(d.arch, 4, len_inner)
        } else {
            len_inner -= 4
            su.set_uint32(d.arch, 0, (len_inner as uint32))
        }
    }
    if buildcfg::experiment.flags.dwarf5 {
        let mutable rltot: uint64 = 0
        let mutable addrtot: uint64 = 0
        let mutable loctot: uint64 = 0
        {
            let mutable i_inner_2 = 0
            while i_inner_2 < ncu {
                addrtot += (d.ldr.sym_size(unit_syms[i_inner_2].addrsym) as uint64)
                let rs = unit_syms[i_inner_2].rangessyms
                for s_inner_3 in rs {
                    rltot += (d.ldr.sym_size(s_inner_3) as uint64)
                }
                let loc = unit_syms[i_inner_2].locsyms
                for s_inner_4 in loc {
                    loctot += (d.ldr.sym_size(s_inner_4) as uint64)
                }
                i_inner_2 += 1
            }
        }
        patch_hdr(&addr_sec, addrtot)
        patch_hdr(&ranges_sec, rltot)
        patch_hdr(&loc_sec, loctot)
    }
    {
        let mutable i_inner_3 = 0
        while i_inner_3 < ncu {
            let r = &unit_syms[i_inner_3]
            line_sec.syms = line_sec.syms.extend(mark_reachable(r.linesyms))
            info_sec.syms = info_sec.syms.extend(mark_reachable(r.infosyms))
            loc_sec.syms = loc_sec.syms.extend(mark_reachable(r.locsyms))
            ranges_sec.syms = ranges_sec.syms.extend(mark_reachable(r.rangessyms))
            if buildcfg::experiment.flags.dwarf5 and (r.addrsym != 0) {
                addr_sec.syms = addr_sec.syms.appending(r.addrsym)
            }
            i_inner_3 += 1
        }
    }
    dwarfp = dwarfp.appending(line_sec)
    dwarfp = dwarfp.appending(frame_sec)
    let gdb_script_sec = d.writegdbscript()
    if gdb_script_sec.sec_sym() != 0 {
        dwarfp = dwarfp.appending(gdb_script_sec)
    }
    dwarfp = dwarfp.appending(info_sec)
    if loc_sec.syms.length() > 1 {
        dwarfp = dwarfp.appending(loc_sec)
    }
    dwarfp = dwarfp.appending(ranges_sec)
    if buildcfg::experiment.flags.dwarf5 {
        dwarfp = dwarfp.appending(addr_sec)
    }
    let seen = loader::make_bitmap(d.ldr.n_sym())
    for s_inner_5 in info_sec.syms {
        if seen.has(s_inner_5) {
            log::fatalf("dwarf symbol %s listed multiple times", d.ldr.sym_name(s_inner_5))
        }
        seen.set(s_inner_5)
    }
}

function (d: &Dwctxt).collect_unit_locs(u: &sym::CompilationUnit) -> [loader::Sym] {
    let mutable syms = [loader::Sym]::with_length(0)
    for fn in u.func_di_es {
        let relocs = d.ldr.relocs(fn)
        {
            let mutable i = 0
            while i < relocs.count() {
                let reloc = relocs.at(i)
                if reloc.type() != objabi::R_DWARFSECREF {
                    i += 1
                    continue
                }
                let rsym = reloc.sym()
                if d.ldr.sym_type(rsym) == sym::SDWARFLOC {
                    syms = syms.appending(rsym)
                    break
                }
                i += 1
            }
        }
    }
    return syms
}

function dwarfaddelfsectionsyms(ctxt: &Link) {
    if *flag_w {
        return
    }
    if ctxt.target.link_mode != LINK_EXTERNAL {
        return
    }
    let ldr = ctxt.loader
    for si in dwarfp {
        let s = si.sec_sym()
        let sect = ldr.sym_sect(si.sec_sym())
        putelfsectionsym(ctxt, ctxt.out, s, elf_shdr_shnum(assert_as<&ElfShdr>(sect.elfsect)))
    }
}

// dwarfcompress compresses the DWARF sections. Relocations are applied
// on the fly. After this, dwarfp will contain a different (new) set of
// symbols, and sections may have been replaced.
function dwarfcompress(ctxt: &Link) {
    struct CompressedSect {
        index: integer,
        compressed: [byte],
        syms: [loader::Sym],
    }
    let supported = ctxt.target.is_elf_field or ctxt.is_windows() or ctxt.is_darwin()
    if not ctxt.compress_dwarf or not supported or ctxt.is_external() {
        return
    }
    let mutable compressed_count: integer = 0
    let mutable res_channel = Channel<CompressedSect>::new()
    for i in 0..<dwarfp.length() {
        concurrently { function(res_index: integer, syms: [loader::Sym]) {
                res_channel.send(CompressedSect { index: res_index, compressed: compress_syms(ctxt, syms), syms: syms })
            }(compressed_count, dwarfp[i].syms) }
        compressed_count += 1
    }
    let res = [CompressedSect]::with_length(compressed_count)
    while compressed_count > 0 {
        let r = res_channel.receive()
        res[r.index] = r
        compressed_count -= 1
    }
    let ldr = ctxt.loader
    let mutable new_dwarfp: [DwarfSecInfo] = nil
    segdwarf.sections = segdwarf.sections[..<0]
    for z in res {
        let s = z.syms[0]
        if z.compressed == nil {
            let ds = DwarfSecInfo { syms: z.syms }
            new_dwarfp = new_dwarfp.appending(ds)
            segdwarf.sections = segdwarf.sections.appending(ldr.sym_sect(s))
        } else {
            let mutable compressed_seg_name: string = ""
            if ctxt.target.is_elf_field {
                compressed_seg_name = ldr.sym_sect(s).name
            } else {
                compressed_seg_name = ".zdebug_" + ldr.sym_sect(s).name[".debug_".length()..]
            }
            let sect = addsection(ctxt.loader, ctxt.target.arch, &segdwarf, compressed_seg_name, 04)
            sect.align = (ctxt.target.arch.alignment as int32)
            sect.length = (z.compressed.length() as uint64)
            sect.compressed = true
            let new_sym = ldr.make_symbol_builder(compressed_seg_name)
            ldr.set_attr_reachable(s, true)
            new_sym.set_data(z.compressed)
            new_sym.set_size((z.compressed.length() as int64))
            ldr.set_sym_sect(new_sym.sym(), sect)
            let ds_inner = DwarfSecInfo { syms: [loader::Sym] { new_sym.sym() } }
            new_dwarfp = new_dwarfp.appending(ds_inner)
            for s_inner in z.syms {
                ldr.set_attr_reachable(s_inner, false)
                ldr.free_sym(s_inner)
            }
        }
    }
    dwarfp = new_dwarfp
    let mutable pos = segdwarf.vaddr
    let mutable prev_sect: &sym::Section = nil
    for si in dwarfp {
        for s_inner_2 in si.syms {
            let sect_inner = ldr.sym_sect(s_inner_2)
            if sect_inner != prev_sect {
                if ctxt.is_windows() {
                    pos = (rnd((pos as int64), pefilealign) as uint64)
                }
                sect_inner.vaddr = pos
                prev_sect = sect_inner
            }
            ldr.set_sym_value(s_inner_2, (pos as int64))
            if ldr.sub_sym(s_inner_2) != 0 {
                log::fatalf("%s: unexpected sub-symbols", ldr.sym_name(s_inner_2))
            }
            pos += (ldr.sym_size(s_inner_2) as uint64)
        }
    }
    segdwarf.length = pos - segdwarf.vaddr
}

//x:linkname compilation_unit_by_start_pc_cmp cmd/link/internal/ld.compilationUnitByStartPCCmp
function compilation_unit_by_start_pc_cmp(a: &sym::CompilationUnit, b: &sym::CompilationUnit) -> integer {
    when {
        ((a.textp.length() == 0) and (b.textp.length() == 0)) => {
            return strings::compare(a.lib.pkg, b.lib.pkg)
        }
        ((a.textp.length() != 0) and (b.textp.length() == 0)) => {
            return -1
        }
        ((a.textp.length() == 0) and (b.textp.length() != 0)) => {
            return +1
        }
        _ => {
            return cmp::compare(a.p_cs[0].start, b.p_cs[0].start)
        }
    }
}

// getPkgFromCUSym returns the package name for the compilation unit
// represented by s.
// The prefix dwarf.InfoPrefix+".pkg." needs to be removed in order to get
// the package name.
function (d: &Dwctxt).get_pkg_from_cu_sym(s: loader::Sym) -> string {
    return strings::trim_prefix(d.ldr.sym_name(s), dwarf::INFO_PREFIX + ".pkg.")
}

//x:linkname dwsect_cu_size_mu cmd/link/internal/ld.dwsectCUSizeMu
// On AIX, the symbol table needs to know where are the compilation units parts
// for a specific package in each .dw section.
// dwsectCUSize map will save the size of a compilation unit for
// the corresponding .dw section.
// This size can later be retrieved with the index "sectionName.pkgName".
let mutable dwsect_cu_size_mu: sync::Mutex

//x:linkname dwsect_cu_size cmd/link/internal/ld.dwsectCUSize
let mutable dwsect_cu_size: {string: uint64}

//x:linkname get_dwsect_cu_size cmd/link/internal/ld.getDwsectCUSize
// getDwsectCUSize retrieves the corresponding package size inside the current section.
function get_dwsect_cu_size(sname: string, pkgname_inner: string) -> uint64 {
    return dwsect_cu_size[sname + "." + pkgname_inner]
}

//x:linkname add_dwsect_cu_size cmd/link/internal/ld.addDwsectCUSize
function add_dwsect_cu_size(sname: string, pkgname_inner: string, size: uint64) {
    dwsect_cu_size_mu.lock()
    defer dwsect_cu_size_mu.unlock()
    dwsect_cu_size[sname + "." + pkgname_inner] += size
}

// writeDebugMiscSecHdr writes a header section for the new new DWARF5
// sections ".debug_addr", ".debug_loclists", and ".debug_rnglists".
// A description of the format/layout of these headers can be found in
// the DWARF5 spec in sections 7.27 (.debug_addr), 7.28
// (.debug_rnglists) and 7.29 (.debug_loclists).
function (d: &Dwctxt).write_debug_misc_sec_hdr(st: sym::SymKind, add_offset_entry_count: boolean) -> loader::Sym {
    let su = d.ldr.make_symbol_updater(d.ldr.create_ext_sym("", 0))
    su.set_type(st)
    su.set_reachable(true)
    d.create_unit_length(su, 0)
    su.add_uint16(d.arch, 5)
    su.add_uint8((d.arch.ptr_size as uint8))
    su.add_uint8(0)
    if add_offset_entry_count {
        su.add_uint32(d.arch, 0)
    }
    return su.sym()
}

function (d: &Dwctxt).write_debug_rng_lists_hdr() -> loader::Sym {
    return d.write_debug_misc_sec_hdr(sym::SDWARFRANGE, true)
}

function (d: &Dwctxt).write_debug_loc_lists_hdr() -> loader::Sym {
    return d.write_debug_misc_sec_hdr(sym::SDWARFLOC, true)
}

function (d: &Dwctxt).write_debug_addr_hdr() -> loader::Sym {
    return d.write_debug_misc_sec_hdr(sym::SDWARFADDR, false)
}
