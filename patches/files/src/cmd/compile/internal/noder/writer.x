// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/noder/writer.x
module noder

import fmt
import x.constant
import x.token
import x.version
import internal.buildcfg
import internal.pkgbits
import log
import os
import slices
import strings
import cmd.compile.internal.base
import cmd.compile.internal.ir
import cmd.compile.internal.syntax
import cmd.compile.internal.types
import cmd.compile.internal.types2
import io
import unsafe as _

alias Index = pkgbits::Index

function assert(p: boolean) {
    base::assert(p)
}

// A pkgWriter constructs Unified IR export data from the results of
// running the types2 type checker on a Go compilation unit.
struct PkgWriter {
    export pkg_encoder: pkgbits::PkgEncoder,
    m: PosMap,
    curpkg: &types2::Package,
    info: &types2::Info,
    range_func_body_closures: {&syntax::FuncLit: boolean},
    pos_bases_idx: {&syntax::PosBase: Index},
    pkgs_idx: {&types2::Package: Index},
    typs_idx: {types2::Type: Index},
    objs_idx: {types2::Object: Index},
    fun_decls: {&types2::Func: &syntax::FuncDecl},
    typ_decls: {&types2::TypeName: TypeDeclGen},
    method_idx: {&types2::Func: integer},
    linknames: {types2::Object: struct { remote: string, std: boolean }},
    cx_pragmas: [[string]],
}

export function (self_recv: &PkgWriter).dump_to(out0: io::Writer) -> [byte; 8] {
    return self_recv.pkg_encoder.dump_to(out0)
}

export function (self_recv: &PkgWriter).new_encoder(k: pkgbits::SectionKind, marker: pkgbits::SyncMarker) -> &pkgbits::Encoder {
    return self_recv.pkg_encoder.new_encoder(k, marker)
}

export function (self_recv: &PkgWriter).new_encoder_raw(k: pkgbits::SectionKind) -> &pkgbits::Encoder {
    return self_recv.pkg_encoder.new_encoder_raw(k)
}

export function (self_recv: &PkgWriter).string_idx(s: string) -> pkgbits::RelElemIdx {
    return self_recv.pkg_encoder.string_idx(s)
}

export function (self_recv: &PkgWriter).sync_markers() -> boolean {
    return self_recv.pkg_encoder.sync_markers()
}

// new_pkg_writer returns an initialized pkgWriter for the specified
// package.
function new_pkg_writer(m: PosMap, pkg: &types2::Package, info: &types2::Info, other_info: {&syntax::FuncLit: boolean}) -> &PkgWriter {
    return &PkgWriter {
        pkg_encoder: pkgbits::new_pkg_encoder(UIR_VERSION, base::debug.sync_frames),
        m: m,
        curpkg: pkg,
        info: info,
        range_func_body_closures: other_info,
        pkgs_idx: ({&types2::Package: Index})::new(),
        objs_idx: ({types2::Object: Index})::new(),
        typs_idx: ({types2::Type: Index})::new(),
        pos_bases_idx: ({&syntax::PosBase: Index})::new(),
        fun_decls: ({&types2::Func: &syntax::FuncDecl})::new(),
        typ_decls: ({&types2::TypeName: TypeDeclGen})::new(),
        method_idx: ({&types2::Func: integer})::new(),
        linknames: ({types2::Object: struct { remote: string, std: boolean }})::new(),
    }
}

// PkgWriter.errorf reports a user error about thing p.
function (mutable pw: &PkgWriter).errorf(p: Poser, msg: string, args: [any]...) {
    base::errorf_at(pw.m.pos(p), 0, msg, args...)
}

// PkgWriter.fatalf reports an internal compiler error about thing p.
function (mutable pw: &PkgWriter).fatalf(p: Poser, msg: string, args: [any]...) {
    base::fatalf_at(pw.m.pos(p), msg, args...)
}

// PkgWriter.unexpected reports a fatal error about a thing of unexpected
// dynamic type.
function (mutable pw: &PkgWriter).unexpected(what: string, p: Poser) {
    pw.fatalf(p, "unexpected %s: %v (%T)", what, p, p)
}

function (mutable pw: &PkgWriter).type_and_value(x: syntax::Expr) -> syntax::TypeAndValue {
    let (tv, ok) = pw.maybe_type_and_value(x)
    if not ok {
        pw.fatalf(x, "missing Types entry: %v", syntax::string_val(x))
    }
    return tv
}

function (pw: &PkgWriter).maybe_type_and_value(x: syntax::Expr) -> (syntax::TypeAndValue, boolean) {
    let mutable tv = x.get_type_info()
    {
        let (name, ok) = try_as<&syntax::Name>(x)
        if ok {
            {
                let (inst, ok) = pw.info.instances[name]
                if ok {
                    tv.type = inst.type
                }
            }
        }
    }
    return (tv, tv.type != nil)
}

// PkgWriter.type_of returns the Type of the given value expression.
function (mutable pw: &PkgWriter).type_of(expr: syntax::Expr) -> types2::Type {
    let tv = pw.type_and_value(expr)
    if not tv.is_value() {
        pw.fatalf(expr, "expected value: %v", syntax::string_val(expr))
    }
    return tv.type
}

// A writer provides APIs for writing out an individual element.
struct Writer {
    p: &PkgWriter,
    export encoder: &pkgbits::Encoder,
    sig: &types2::Signature,
    locals_idx: {&types2::Var: integer},
    closure_vars: [PosVar],
    closure_vars_idx: {&types2::Var: integer},
    dict: &WriterDict,
    derived: boolean,
}

export function (self_recv: Writer).bool(b: boolean) -> boolean {
    return self_recv.encoder.bool(b)
}

export function (self_recv: Writer).code(c: pkgbits::Code) {
    self_recv.encoder.code(c)
}

export function (self_recv: Writer).flush() -> pkgbits::RelElemIdx {
    return self_recv.encoder.flush()
}

export function (self_recv: Writer).int(x: integer) {
    self_recv.encoder.int(x)
}

export function (self_recv: Writer).int64(x: int64) {
    self_recv.encoder.int64(x)
}

export function (self_recv: Writer).len(x: integer) {
    self_recv.encoder.len(x)
}

export function (self_recv: Writer).reloc(k: pkgbits::SectionKind, idx: pkgbits::RelElemIdx) {
    self_recv.encoder.reloc(k, idx)
}

export function (self_recv: Writer).string(s: string) {
    self_recv.encoder.string(s)
}

export function (self_recv: Writer).string_ref(idx: pkgbits::RelElemIdx) {
    self_recv.encoder.string_ref(idx)
}

export function (self_recv: Writer).strings(ss: [string]) {
    self_recv.encoder.strings(ss)
}

export function (self_recv: Writer).sync(m: pkgbits::SyncMarker) {
    self_recv.encoder.sync(m)
}

export function (self_recv: Writer).uint(x: uint) {
    self_recv.encoder.uint(x)
}

export function (self_recv: Writer).uint64(x: uint64) {
    self_recv.encoder.uint64(x)
}

export function (self_recv: Writer).value(val: constant::Value) {
    self_recv.encoder.value(val)
}

export function (self_recv: Writer).version() -> pkgbits::Version {
    return self_recv.encoder.version()
}

// A writerDict tracks types and objects that are used by a declaration.
struct WriterDict {
    implicits: [&types2::TypeParam],
    receivers: [&types2::TypeParam],
    derived: [DerivedInfo],
    derived_idx: {types2::Type: Index},
    type_param_method_exprs: [WriterMethodExprInfo],
    subdicts: [ObjInfo],
    rtypes: [TypeInfo],
    itabs: [ItabInfo],
}

struct ItabInfo {
    typ: TypeInfo,
    iface: TypeInfo,
}

// WriterDict.type_param_index returns the index of the given type parameter within
// the dictionary. This may differ from typ.Index() when there are
// implicit or receiver type parameters.
function (dict: &WriterDict).type_param_index(mutable typ: &types2::TypeParam) -> integer {
    for (idx, implicit) in dict.implicits {
        if implicit == typ {
            return idx
        }
    }
    for (idx, receiver) in dict.receivers {
        if receiver == typ {
            return dict.implicits.length() + idx
        }
    }
    return dict.implicits.length() + dict.receivers.length() + typ.index()
}

// A derivedInfo represents a reference to an encoded generic Go type.
struct DerivedInfo {
    idx: Index,
}

// A typeInfo represents a reference to an encoded Go type.
// If derived is true, then the typeInfo represents a generic Go type
// that contains type parameters. In this case, idx is an index into
// the readerDict.derived{,Types} arrays.
// Otherwise, the typeInfo represents a non-generic Go type, and idx
// is an index into the reader.typs array instead.
struct TypeInfo {
    idx: Index,
    derived: boolean,
}

// An objInfo represents a reference to an encoded, instantiated (if
// applicable) Go object.
struct ObjInfo {
    idx: Index,
    explicits: [TypeInfo],
}

// A selectorInfo represents a reference to an encoded field or method
// name (i.e., objects that can only be accessed using selector
// expressions).
struct SelectorInfo {
    pkg_idx: Index,
    name_idx: Index,
    exported: boolean,
}

// ObjInfo.any_derived reports whether any of info's explicit type arguments
// are derived types.
function (info: ObjInfo).any_derived() -> boolean {
    for explicit in info.explicits {
        if explicit.derived {
            return true
        }
    }
    return false
}

// ObjInfo.equals reports whether info and other represent the same Go object
// (i.e., same base object and identical type arguments, if any).
function (info: ObjInfo).equals(other: ObjInfo) -> boolean {
    if info.idx != other.idx {
        return false
    }
    assert(info.explicits.length() == other.explicits.length())
    for (i, targ) in info.explicits {
        if targ != other.explicits[i] {
            return false
        }
    }
    return true
}

struct WriterMethodExprInfo {
    type_param_idx: integer,
    method_info: SelectorInfo,
}

// WriterDict.type_param_method_expr_idx returns the index where the given encoded
// method expression function pointer appears within this dictionary's
// type parameters method expressions section, adding it if necessary.
function (mutable dict: &WriterDict).type_param_method_expr_idx(type_param_idx: integer, method_info: SelectorInfo) -> integer {
    let new_info = WriterMethodExprInfo { type_param_idx: type_param_idx, method_info: method_info }
    for (idx, old_info) in dict.type_param_method_exprs {
        if old_info == new_info {
            return idx
        }
    }
    let idx = dict.type_param_method_exprs.length()
    dict.type_param_method_exprs = dict.type_param_method_exprs.appending(new_info)
    return idx
}

// WriterDict.subdict_idx returns the index where the given encoded object's
// runtime dictionary appears within this dictionary's subdictionary
// section, adding it if necessary.
function (mutable dict: &WriterDict).subdict_idx(new_info: ObjInfo) -> integer {
    for (idx, old_info) in dict.subdicts {
        if old_info.equals(new_info) {
            return idx
        }
    }
    let idx = dict.subdicts.length()
    dict.subdicts = dict.subdicts.appending(new_info)
    return idx
}

// WriterDict.rtype_idx returns the index where the given encoded type's
// *runtime._type value appears within this dictionary's rtypes
// section, adding it if necessary.
function (mutable dict: &WriterDict).rtype_idx(new_info: TypeInfo) -> integer {
    for (idx, old_info) in dict.rtypes {
        if old_info == new_info {
            return idx
        }
    }
    let idx = dict.rtypes.length()
    dict.rtypes = dict.rtypes.appending(new_info)
    return idx
}

// WriterDict.itab_idx returns the index where the given encoded type pair's
// *runtime.itab value appears within this dictionary's itabs section,
// adding it if necessary.
function (mutable dict: &WriterDict).itab_idx(typ_info: TypeInfo, iface_info: TypeInfo) -> integer {
    let new_info = ItabInfo { typ: typ_info, iface: iface_info }
    for (idx, old_info) in dict.itabs {
        if old_info == new_info {
            return idx
        }
    }
    let idx = dict.itabs.length()
    dict.itabs = dict.itabs.appending(new_info)
    return idx
}

function (mutable pw: &PkgWriter).new_writer(k: pkgbits::SectionKind, marker: pkgbits::SyncMarker) -> &Writer {
    return &Writer { encoder: pw.pkg_encoder.new_encoder(k, marker), p: pw }
}

// Writer.pos writes the position of p into the element bitstream.
function (mutable w: &Writer).pos(p: Poser) {
    w.encoder.sync(pkgbits::SYNC_POS)
    let pos = p.pos()
    if not w.encoder.bool(pos.is_known()) {
        return
    }
    w.pos_base(pos.base())
    w.encoder.uint(pos.line())
    w.encoder.uint(pos.col())
}

// Writer.pos_base writes a reference to the given PosBase into the element
// bitstream.
function (mutable w: &Writer).pos_base(b: &syntax::PosBase) {
    w.encoder.reloc(pkgbits::SECTION_POS_BASE, w.p.pos_base_idx(b))
}

// PkgWriter.pos_base_idx returns the index for the given PosBase.
function (mutable pw: &PkgWriter).pos_base_idx(mutable b: &syntax::PosBase) -> Index {
    {
        let (idx, ok) = pw.pos_bases_idx[b]
        if ok {
            return idx
        }
    }
    let mutable w = pw.new_writer(pkgbits::SECTION_POS_BASE, pkgbits::SYNC_POS_BASE)
    w.p.pos_bases_idx[b] = w.encoder.idx
    w.encoder.string(trim_filename(b))
    if not w.encoder.bool(b.is_file_base()) {
        w.pos(b)
        w.encoder.uint(b.line())
        w.encoder.uint(b.col())
    }
    return w.encoder.flush()
}

// Writer.pkg writes a use of the given Package into the element bitstream.
function (mutable w: &Writer).pkg(pkg: &types2::Package) {
    w.pkg_ref(w.p.pkg_idx(pkg))
}

function (mutable w: &Writer).pkg_ref(idx: Index) {
    w.encoder.sync(pkgbits::SYNC_PKG)
    w.encoder.reloc(pkgbits::SECTION_PKG, idx)
}

// PkgWriter.pkg_idx returns the index for the given package, adding it to the
// package export data if needed.
function (mutable pw: &PkgWriter).pkg_idx(mutable pkg: &types2::Package) -> Index {
    {
        let (idx, ok) = pw.pkgs_idx[pkg]
        if ok {
            return idx
        }
    }
    let mutable w = pw.new_writer(pkgbits::SECTION_PKG, pkgbits::SYNC_PKG_DEF)
    pw.pkgs_idx[pkg] = w.encoder.idx
    when pkg is {
        nil => {
            w.encoder.string("builtin")
        }
        types2::unsafe => {
            w.encoder.string("unsafe")
        }
        _ => {
            let mutable path: string = ""
            if pkg != w.p.curpkg {
                path = pkg.path()
            }
            base::assertf(path != "builtin" and path != "unsafe", "unexpected path for user-defined package: %q", path)
            w.encoder.string(path)
            w.encoder.string(pkg.name())
            w.encoder.len(pkg.imports().length())
            for imp in pkg.imports() {
                w.pkg(imp)
            }
        }
    }
    return w.encoder.flush()
}

let mutable any_type_name = assert_as<&types2::TypeName>(types2::universe.lookup("any"))

let mutable comparable_type_name = assert_as<&types2::TypeName>(types2::universe.lookup("comparable"))

let rune_type_name = assert_as<&types2::TypeName>(types2::universe.lookup("rune"))

// Writer.typ writes a use of the given type into the bitstream.
function (mutable w: &Writer).typ(typ: types2::Type) {
    w.typ_info(w.p.typ_idx(typ, w.dict))
}

// Writer.typ_info writes a use of the given type (specified as a typeInfo
// instead) into the bitstream.
function (mutable w: &Writer).typ_info(info: TypeInfo) {
    w.encoder.sync(pkgbits::SYNC_TYPE)
    if w.encoder.bool(info.derived) {
        w.encoder.len(info.idx as integer)
        w.derived = true
    } else {
        w.encoder.reloc(pkgbits::SECTION_TYPE, info.idx)
    }
}

// PkgWriter.typ_idx returns the index where the export data description of type
// can be read back in. If no such index exists yet, it's created.
// typIdx also reports whether typ is a derived type; that is, whether
// its identity depends on type parameters.
function (mutable pw: &PkgWriter).typ_idx(mutable typ: types2::Type, mutable dict: &WriterDict) -> TypeInfo {
    loop {
        {
            let (mutable alias, ok) = try_as<&types2::Alias>(typ)
            if ok and not is_global(alias.obj()) {
                typ = alias.rhs()
            } else {
                break
            }
        }
    }
    {
        let (idx, ok) = pw.typs_idx[typ]
        if ok {
            return TypeInfo { idx: idx, derived: false }
        }
    }
    if dict != nil {
        {
            let (idx, ok) = dict.derived_idx[typ]
            if ok {
                return TypeInfo { idx: idx, derived: true }
            }
        }
    }
    let mutable w = pw.new_writer(pkgbits::SECTION_TYPE, pkgbits::SYNC_TYPE_IDX)
    w.dict = dict
    {
        let typ = typ
        when typ is type {
            _ => {
                base::fatalf("unexpected type: %v (%T)", typ, typ)
            }
            &types2::Basic as typ => {
                {
                    let kind = typ.kind()
                    when {
                        kind == types2::INVALID => {
                            base::fatalf("unexpected types2.Invalid")
                        }
                        types2::typ[kind] == typ => {
                            w.encoder.code(pkgbits::TYPE_BASIC)
                            w.encoder.len(kind as integer)
                        }
                        _ => {
                            let mutable obj = assert_as<&types2::TypeName>(types2::universe.lookup(typ.name()))
                            assert(obj.type() == typ)
                            w.encoder.code(pkgbits::TYPE_NAMED)
                            w.named_type(obj, nil)
                        }
                    }
                }
            }
            &types2::Named as typ => {
                w.encoder.code(pkgbits::TYPE_NAMED)
                w.named_type(split_named(typ))
            }
            &types2::Alias as typ => {
                w.encoder.code(pkgbits::TYPE_NAMED)
                w.named_type(split_alias(typ))
            }
            &types2::TypeParam as typ => {
                w.derived = true
                w.encoder.code(pkgbits::TYPE_TYPE_PARAM)
                w.encoder.len(w.dict.type_param_index(typ))
            }
            &types2::Array as typ => {
                w.encoder.code(pkgbits::TYPE_ARRAY)
                w.encoder.uint64(typ.len() as uint64)
                w.typ(typ.elem())
            }
            &types2::Chan as typ => {
                w.encoder.code(pkgbits::TYPE_CHAN)
                w.encoder.len(typ.dir() as integer)
                w.typ(typ.elem())
            }
            &types2::Map as typ => {
                w.encoder.code(pkgbits::TYPE_MAP)
                w.typ(typ.key())
                w.typ(typ.elem())
            }
            &types2::Pointer as typ => {
                w.encoder.code(pkgbits::TYPE_POINTER)
                w.typ(typ.elem())
            }
            &types2::Signature as typ => {
                base::assertf(typ.type_params() == nil, "unexpected type params: %v", typ)
                w.encoder.code(pkgbits::TYPE_SIGNATURE)
                w.signature(typ)
            }
            &types2::Slice as typ => {
                w.encoder.code(pkgbits::TYPE_SLICE)
                w.typ(typ.elem())
            }
            &types2::Struct as typ => {
                w.encoder.code(pkgbits::TYPE_STRUCT)
                w.struct_type(typ)
            }
            &types2::Interface as typ => {
                if types2::unalias(typ) == types2::unalias(any_type_name.type()) {
                    w.encoder.code(pkgbits::TYPE_NAMED)
                    w.obj(any_type_name, nil)
                    break
                }
                w.encoder.code(pkgbits::TYPE_INTERFACE)
                w.interface_type(typ)
            }
            &types2::Union as typ => {
                w.encoder.code(pkgbits::TYPE_UNION)
                w.union_type(typ)
            }
        }
    }
    if w.derived {
        let idx = dict.derived.length() as Index
        dict.derived = dict.derived.appending(DerivedInfo { idx: w.encoder.flush() })
        dict.derived_idx[typ] = idx
        return TypeInfo { idx: idx, derived: true }
    }
    pw.typs_idx[typ] = w.encoder.idx
    return TypeInfo { idx: w.encoder.flush(), derived: false }
}

// Writer.named_type writes a use of the given named type into the bitstream.
function (mutable w: &Writer).named_type(obj: &types2::TypeName, targs: [types2::Type]) {
    if w.p.has_implicit_type_params(obj) {
        w.derived = true
    }
    w.obj(obj, targs)
}

function (mutable w: &Writer).struct_type(mutable typ: &types2::Struct) {
    w.encoder.len(typ.num_fields())
    {
        let mutable i = 0
        while i < typ.num_fields() {
            let mutable f = typ.field(i)
            w.pos(f)
            w.selector(f)
            w.typ(f.type())
            w.encoder.string(typ.tag(i))
            w.encoder.bool(f.embedded())
            i += 1
        }
    }
}

function (mutable w: &Writer).union_type(mutable typ: &types2::Union) {
    w.encoder.len(typ.len())
    {
        let mutable i = 0
        while i < typ.len() {
            let mutable t = typ.term(i)
            w.encoder.bool(t.tilde())
            w.typ(t.type())
            i += 1
        }
    }
}

function (mutable w: &Writer).interface_type(mutable typ: &types2::Interface) {
    if typ.num_embeddeds() == 0 and not typ.is_method_set() {
        assert(typ == (assert_as<&types2::Named>(comparable_type_name.type())).underlying())
        w.encoder.len(0)
        w.encoder.len(1)
        w.encoder.bool(false)
        w.typ(comparable_type_name.type())
        return
    }
    w.encoder.len(typ.num_explicit_methods())
    w.encoder.len(typ.num_embeddeds())
    if typ.num_explicit_methods() == 0 and typ.num_embeddeds() == 1 {
        w.encoder.bool(typ.is_implicit())
    } else {
        assert(not typ.is_implicit())
    }
    {
        let mutable i = 0
        while i < typ.num_explicit_methods() {
            let mutable m = typ.explicit_method(i)
            let mutable sig = assert_as<&types2::Signature>(m.type())
            assert(sig.type_params() == nil)
            w.pos(m)
            w.selector(m)
            w.signature(sig)
            i += 1
        }
    }
    {
        let mutable i = 0
        while i < typ.num_embeddeds() {
            w.typ(typ.embedded_type(i))
            i += 1
        }
    }
}

function (mutable w: &Writer).signature(mutable sig: &types2::Signature) {
    w.encoder.sync(pkgbits::SYNC_SIGNATURE)
    w.params(sig.params())
    w.params(sig.results())
    w.encoder.bool(sig.variadic())
}

function (mutable w: &Writer).params(mutable typ: &types2::Tuple) {
    w.encoder.sync(pkgbits::SYNC_PARAMS)
    w.encoder.len(typ.len())
    {
        let mutable i = 0
        while i < typ.len() {
            w.param(typ.at(i))
            i += 1
        }
    }
}

function (mutable w: &Writer).param(mutable param: &types2::Var) {
    w.encoder.sync(pkgbits::SYNC_PARAM)
    w.pos(param)
    w.local_ident(param)
    w.typ(param.type())
}

// Writer.obj writes a use of the given object into the bitstream.
// If obj is a generic object, then explicits are the explicit type
// arguments used to instantiate it (i.e., used to substitute the
// object's own declared type parameters).
function (mutable w: &Writer).obj(obj: types2::Object, explicits: [types2::Type]) {
    w.obj_info(w.p.obj_inst_idx(obj, explicits, w.dict))
}

// Writer.obj_info writes a use of the given encoded object into the
// bitstream.
function (mutable w: &Writer).obj_info(info: ObjInfo) {
    w.encoder.sync(pkgbits::SYNC_OBJECT)
    if w.encoder.version().has(pkgbits::DERIVED_FUNC_INSTANCE) {
        w.encoder.bool(false)
    }
    w.encoder.reloc(pkgbits::SECTION_OBJ, info.idx)
    w.encoder.len(info.explicits.length())
    for info in info.explicits {
        w.typ_info(info)
    }
}

// PkgWriter.obj_inst_idx returns the indices for an object and a corresponding
// list of type arguments used to instantiate it, adding them to the
//export data as needed.
function (mutable pw: &PkgWriter).obj_inst_idx(obj: types2::Object, explicits: [types2::Type], dict: &WriterDict) -> ObjInfo {
    let mutable explicit_infos = ([TypeInfo])::with_length(explicits.length())
    for i in 0..<explicit_infos.length() {
        explicit_infos[i] = pw.typ_idx(explicits[i], dict)
    }
    return ObjInfo { idx: pw.obj_idx(obj), explicits: explicit_infos }
}

// PkgWriter.obj_idx returns the index for the given Object, adding it to the
//export data as needed.
function (mutable pw: &PkgWriter).obj_idx(obj: types2::Object) -> Index {
    {
        let (idx, ok) = pw.objs_idx[obj]
        if ok {
            return idx
        }
    }
    let mutable dict = &WriterDict { derived_idx: ({types2::Type: Index})::new() }
    if is_defined_type(obj) and obj.pkg() == pw.curpkg {
        let (decl, ok) = pw.typ_decls[assert_as<&types2::TypeName>(obj)]
        if not ok {
            base::fatalf("%v not in pw.typDecls", assert_as<&types2::TypeName>(obj))
        }
        dict.implicits = decl.implicits
    }
    if is_generic_method(obj.type()) {
        dict.receivers = as_type_param_slice((assert_as<&types2::Signature>(obj.type())).recv_type_params())
    }
    let mutable w = pw.new_writer(pkgbits::SECTION_OBJ, pkgbits::SYNC_OBJECT1)
    let mutable wext = pw.new_writer(pkgbits::SECTION_OBJ_EXT, pkgbits::SYNC_OBJECT1)
    let mutable wname = pw.new_writer(pkgbits::SECTION_NAME, pkgbits::SYNC_OBJECT1)
    let mutable wdict = pw.new_writer(pkgbits::SECTION_OBJ_DICT, pkgbits::SYNC_OBJECT1)
    pw.objs_idx[obj] = w.encoder.idx
    assert(wext.encoder.idx == w.encoder.idx)
    assert(wname.encoder.idx == w.encoder.idx)
    assert(wdict.encoder.idx == w.encoder.idx)
    w.dict = dict
    wext.dict = dict
    let code = w.do_obj(wext, obj)
    w.encoder.flush()
    wext.encoder.flush()
    wname.qualified_ident(obj)
    wname.encoder.code(code)
    if wname.encoder.version().has(pkgbits::EXPLICIT_EXPORT) {
        wname.encoder.bool(obj.exported())
    }
    wname.encoder.flush()
    wdict.obj_dict(obj, w.dict)
    wdict.encoder.flush()
    return w.encoder.idx
}

// Writer.do_obj writes the RelocObj definition for obj to w, and the
// RelocObjExt definition to wext.
function (mutable w: &Writer).do_obj(mutable wext: &Writer, obj: types2::Object) -> pkgbits::CodeObj {
    if obj.pkg() != w.p.curpkg {
        return pkgbits::OBJ_STUB
    }
    {
        let obj = obj
        when obj is type {
            _ => {
                w.p.unexpected("object", obj)
                panic("unreachable")
            }
            &types2::Const as obj => {
                w.pos(obj)
                w.typ(obj.type())
                w.encoder.value(obj.val())
                return pkgbits::OBJ_CONST
            }
            &types2::Func as obj => {
                if base::flag.lower_h > 0 {
                    defer function() {
                        {
                            let p = recover()
                            if p != nil {
                                log::printf("Intercepted unified IR writer panic for function %s, repanicking", obj.full_name())
                                panic(p)
                            }
                        }
                    }()
                }
                let (decl, ok) = w.p.fun_decls[obj]
                assert(ok)
                let mutable sig = assert_as<&types2::Signature>(obj.type())
                w.pos(obj)
                if is_generic_method(sig) {
                    w.encoder.bool(true)
                    w.selector(obj)
                    w.type_param_names(sig.recv_type_params())
                    w.param(sig.recv())
                    if w.encoder.version().has(pkgbits::PRESERVE_METHOD_ORDER) {
                        w.encoder.len(w.p.method_idx[obj.origin()])
                    }
                } else {
                    if w.encoder.version().has(pkgbits::GENERIC_METHODS) {
                        w.encoder.bool(false)
                    }
                }
                w.type_param_names(sig.type_params())
                w.signature(sig)
                w.pos(decl)
                wext.func_ext(obj)
                return pkgbits::OBJ_FUNC
            }
            &types2::TypeName as obj => {
                if obj.is_alias() {
                    w.pos(obj)
                    let mutable rhs = obj.type()
                    let mutable tparams: &types2::TypeParamList = nil
                    {
                        let (mutable alias, ok) = try_as<&types2::Alias>(rhs)
                        if ok {
                            assert(alias.type_args() == nil)
                            tparams = alias.type_params()
                            rhs = alias.rhs()
                        }
                    }
                    if w.encoder.version().has(pkgbits::ALIAS_TYPE_PARAM_NAMES) {
                        w.type_param_names(tparams)
                    }
                    assert(w.encoder.version().has(pkgbits::ALIAS_TYPE_PARAM_NAMES) or tparams.len() == 0)
                    w.typ(rhs)
                    return pkgbits::OBJ_ALIAS
                }
                let mutable named = assert_as<&types2::Named>(obj.type())
                assert(named.type_args() == nil)
                for i in 0..<named.num_methods() {
                    w.p.method_idx[named.method(i)] = i
                }
                w.pos(obj)
                w.type_param_names(named.type_params())
                wext.type_ext(obj)
                w.typ(named.underlying())
                let mutable methods: [&types2::Func] = nil
                let mutable gmethods: [&types2::Func] = nil
                for i in 0..<named.num_methods() {
                    let mutable m = named.method(i)
                    if is_generic_method(m.type()) {
                        gmethods = gmethods.appending(m)
                    } else {
                        methods = methods.appending(m)
                    }
                }
                w.encoder.len(methods.length())
                for m in methods {
                    w.method(wext, m)
                }
                if gmethods.length() > 0 {
                    assert(w.encoder.version().has(pkgbits::GENERIC_METHODS))
                }
                if w.encoder.version().has(pkgbits::GENERIC_METHODS) {
                    w.encoder.len(gmethods.length())
                    for m in gmethods {
                        w.encoder.reloc(pkgbits::SECTION_OBJ, w.p.obj_idx(m))
                    }
                }
                return pkgbits::OBJ_TYPE
            }
            &types2::Var as obj => {
                w.pos(obj)
                w.typ(obj.type())
                wext.var_ext(obj)
                return pkgbits::OBJ_VAR
            }
        }
    }
}

// Writer.obj_dict writes the dictionary needed for reading the given object.
function (mutable w: &Writer).obj_dict(obj: types2::Object, dict: &WriterDict) {
    w.dict = dict
    w.encoder.len(dict.implicits.length())
    let rtparams = obj_recv_type_params(obj)
    let tparams = obj_type_params(obj)
    if w.encoder.version().has(pkgbits::GENERIC_METHODS) {
        w.encoder.len(rtparams.length())
    } else {
        assert(rtparams.length() == 0)
    }
    w.encoder.len(tparams.length())
    for rtparam in rtparams {
        w.typ(rtparam.constraint())
    }
    for tparam in tparams {
        w.typ(tparam.constraint())
    }
    let nderived = dict.derived.length()
    w.encoder.len(nderived)
    for typ in dict.derived {
        w.encoder.reloc(pkgbits::SECTION_TYPE, typ.idx)
        if w.encoder.version().has(pkgbits::DERIVED_INFO_NEEDED) {
            w.encoder.bool(false)
        }
    }
    for implicit in dict.implicits {
        w.encoder.bool((assert_as<&types2::Interface>(implicit.underlying())).is_method_set())
    }
    for rtparam in rtparams {
        w.encoder.bool((assert_as<&types2::Interface>(rtparam.underlying())).is_method_set())
    }
    for tparam in tparams {
        w.encoder.bool((assert_as<&types2::Interface>(tparam.underlying())).is_method_set())
    }
    w.encoder.len(dict.type_param_method_exprs.length())
    for info in dict.type_param_method_exprs {
        w.encoder.len(info.type_param_idx)
        w.selector_info(info.method_info)
    }
    w.encoder.len(dict.subdicts.length())
    for info in dict.subdicts {
        w.obj_info(info)
    }
    w.encoder.len(dict.rtypes.length())
    for info in dict.rtypes {
        w.typ_info(info)
    }
    w.encoder.len(dict.itabs.length())
    for info in dict.itabs {
        w.typ_info(info.typ)
        w.typ_info(info.iface)
    }
    assert(dict.derived.length() == nderived)
}

function (mutable w: &Writer).type_param_names(mutable tparams: &types2::TypeParamList) {
    w.encoder.sync(pkgbits::SYNC_TYPE_PARAM_NAMES)
    let ntparams = tparams.len()
    {
        let mutable i = 0
        while i < ntparams {
            let tparam = tparams.at(i).obj()
            w.pos(tparam)
            w.local_ident(tparam)
            i += 1
        }
    }
}

function (mutable w: &Writer).method(mutable wext: &Writer, mutable meth: &types2::Func) {
    let (decl, ok) = w.p.fun_decls[meth]
    assert(ok)
    let mutable sig = assert_as<&types2::Signature>(meth.type())
    w.encoder.sync(pkgbits::SYNC_METHOD)
    if w.encoder.version().has(pkgbits::PRESERVE_METHOD_ORDER) {
        w.encoder.len(w.p.method_idx[meth.origin()])
    }
    w.pos(meth)
    w.selector(meth)
    w.type_param_names(sig.recv_type_params())
    w.param(sig.recv())
    w.signature(sig)
    w.pos(decl)
    wext.func_ext(meth)
}

// Writer.qualified_ident writes out the name of an object typically declared at package
// scope. It's also used to refer to generic methods and locally defined types.
function (mutable w: &Writer).qualified_ident(obj: types2::Object) {
    w.encoder.sync(pkgbits::SYNC_SYM)
    let mutable name = obj.name()
    if is_defined_type(obj) and obj.pkg() == w.p.curpkg {
        let (decl, ok) = w.p.typ_decls[assert_as<&types2::TypeName>(obj)]
        assert(ok)
        if decl.gen != 0 {
            name = fmt::sprintf("%s·%v", name, decl.gen)
        }
    }
    if is_generic_method(obj.type()) {
        let recv = (assert_as<&types2::Signature>(obj.type())).recv().type()
        let mutable fstr = "%s.%s"
        {
            let (_, ok) = try_as<&types2::Pointer>(types2::unalias(recv))
            if ok {
                fstr = "(*%s).%s"
            }
        }
        name = fmt::sprintf(fstr, (assert_as<&types2::Named>(types2::unalias(deref2(recv)))).obj().name(), name)
    }
    w.pkg(obj.pkg())
    w.encoder.string(name)
}

// Writer.local_ident writes the name of a locally declared object (i.e.,
// objects that can only be accessed by non-qualified name, within the
// context of a particular function).
function (mutable w: &Writer).local_ident(obj: types2::Object) {
    assert(not is_global(obj))
    w.encoder.sync(pkgbits::SYNC_LOCAL_IDENT)
    w.pkg(obj.pkg())
    w.encoder.string(obj.name())
}

// Writer.selector writes the name of a field or method (i.e., objects that
// can only be accessed using selector expressions).
function (mutable w: &Writer).selector(obj: types2::Object) {
    w.selector_info(w.p.selector_idx(obj))
}

function (mutable w: &Writer).selector_info(info: SelectorInfo) {
    w.encoder.sync(pkgbits::SYNC_SELECTOR)
    w.pkg_ref(info.pkg_idx)
    w.encoder.string_ref(info.name_idx)
    if w.encoder.version().has(pkgbits::EXPLICIT_EXPORT) {
        w.encoder.bool(info.exported)
    }
}

function (mutable pw: &PkgWriter).selector_idx(obj: types2::Object) -> SelectorInfo {
    let pkg_idx = pw.pkg_idx(obj.pkg())
    let name_idx = pw.pkg_encoder.string_idx(obj.name())
    return SelectorInfo { pkg_idx: pkg_idx, name_idx: name_idx, exported: obj.exported() }
}

function (mutable w: &Writer).func_ext(mutable obj: &types2::Func) {
    let (decl, ok) = w.p.fun_decls[obj]
    assert(ok)
    let pragma = as_pragma_flag(decl.pragma)
    if pragma & ir::SYSTEMSTACK != 0 and pragma & ir::NOSPLIT != 0 {
        w.p.errorf(decl, "go:nosplit and go:systemstack cannot be combined")
    }
    let wi = as_wasm_import(decl.pragma)
    let we = as_wasm_export(decl.pragma)
    if decl.body != nil {
        if pragma & ir::NOESCAPE != 0 {
            w.p.errorf(decl, "can only use //go:noescape with external func implementations")
        }
        if wi != nil {
            w.p.errorf(decl, "can only use //go:wasmimport with external func implementations")
        }
        if pragma & ir::UINTPTR_KEEP_ALIVE != 0 and pragma & ir::UINTPTR_ESCAPES == 0 and pragma & ir::NOSPLIT == 0 {
            w.p.errorf(decl, "go:uintptrkeepalive requires go:nosplit")
        }
    } else {
        if base::flag.complete or (decl.name.value == "init" and decl.name.export_flag != syntax::EXPORT_PUBLIC) {
            {
                let (_, ok) = w.p.linknames[obj]
                if not ok and wi == nil {
                    w.p.errorf(decl, "missing function body")
                }
            }
        }
    }
    let sig = assert_as<&types2::Signature>(obj.type())
    let block = decl.body
    let (body, closure_vars) = w.p.body_idx(sig, block, w.dict)
    if closure_vars.length() > 0 {
        fmt::fprintln(os::stderr, "CLOSURE", closure_vars)
    }
    assert(closure_vars.length() == 0)
    w.encoder.sync(pkgbits::SYNC_FUNC_EXT)
    w.pragma_flag(pragma)
    w.linkname(obj)
    if buildcfg::goarch == "wasm" {
        if wi != nil {
            w.encoder.string(wi.module)
            w.encoder.string(wi.name)
        } else {
            w.encoder.string("")
            w.encoder.string("")
        }
        if we != nil {
            w.encoder.string(we.name)
        } else {
            w.encoder.string("")
        }
    }
    w.encoder.bool(false)
    w.encoder.reloc(pkgbits::SECTION_BODY, body)
    w.encoder.sync(pkgbits::SYNC_EOF)
}

function (mutable w: &Writer).type_ext(obj: &types2::TypeName) {
    let (decl, ok) = w.p.typ_decls[obj]
    assert(ok)
    w.encoder.sync(pkgbits::SYNC_TYPE_EXT)
    w.pragma_flag(as_pragma_flag(decl.type_decl.pragma))
    w.encoder.int64(-1)
    w.encoder.int64(-1)
}

function (mutable w: &Writer).var_ext(obj: &types2::Var) {
    w.encoder.sync(pkgbits::SYNC_VAR_EXT)
    w.linkname(obj)
}

function (mutable w: &Writer).linkname(obj: types2::Object) {
    w.encoder.sync(pkgbits::SYNC_LINKNAME)
    w.encoder.int64(-1)
    let info = w.p.linknames[obj]
    w.encoder.string(info.remote)
    w.encoder.bool(info.std)
}

function (mutable w: &Writer).pragma_flag(p: ir::PragmaFlag) {
    w.encoder.sync(pkgbits::SYNC_PRAGMA)
    w.encoder.int(p as integer)
}

// PkgWriter.body_idx returns the index for the given function body (specified by
// block), adding it to the export data
function (mutable pw: &PkgWriter).body_idx(sig: &types2::Signature, block: &syntax::BlockStmt, dict: &WriterDict) -> (Index, [PosVar]) {
    let mutable w = pw.new_writer(pkgbits::SECTION_BODY, pkgbits::SYNC_FUNC_BODY)
    w.sig = sig
    w.dict = dict
    w.declare_params(sig)
    if w.encoder.bool(block != nil) {
        w.stmts(block.list)
        w.pos(block.rbrace)
    }
    return (w.encoder.flush(), w.closure_vars)
}

function (mutable w: &Writer).declare_params(mutable sig: &types2::Signature) {
    let add_locals = function(mutable params: &types2::Tuple) {
        {
            let mutable i = 0
            while i < params.len() {
                w.add_local(params.at(i))
                i += 1
            }
        }
    }
    {
        let recv = sig.recv()
        if recv != nil {
            w.add_local(recv)
        }
    }
    add_locals(sig.params())
    add_locals(sig.results())
}

// Writer.add_local records the declaration of a new local variable.
function (mutable w: &Writer).add_local(obj: &types2::Var) {
    let idx = w.locals_idx.length()
    w.encoder.sync(pkgbits::SYNC_ADD_LOCAL)
    if w.p.pkg_encoder.sync_markers() {
        w.encoder.int(idx)
    }
    w.var_dict_index(obj)
    if w.locals_idx == nil {
        w.locals_idx = ({&types2::Var: integer})::new()
    }
    w.locals_idx[obj] = idx
}

// Writer.use_local writes a reference to the given local or free variable
// into the bitstream.
function (mutable w: &Writer).use_local(pos: syntax::Pos, obj: &types2::Var) {
    w.encoder.sync(pkgbits::SYNC_USE_OBJ_LOCAL)
    {
        let (idx, ok) = w.locals_idx[obj]
        if w.encoder.bool(ok) {
            w.encoder.len(idx)
            return
        }
    }
    let (mutable idx, ok) = w.closure_vars_idx[obj]
    if not ok {
        if w.closure_vars_idx == nil {
            w.closure_vars_idx = ({&types2::Var: integer})::new()
        }
        idx = w.closure_vars.length()
        w.closure_vars = w.closure_vars.appending(PosVar { pos: pos, var_: obj })
        w.closure_vars_idx[obj] = idx
    }
    w.encoder.len(idx)
}

function (mutable w: &Writer).open_scope(pos: syntax::Pos) {
    w.encoder.sync(pkgbits::SYNC_OPEN_SCOPE)
    w.pos(pos)
}

function (mutable w: &Writer).close_scope(pos: syntax::Pos) {
    w.encoder.sync(pkgbits::SYNC_CLOSE_SCOPE)
    w.pos(pos)
    w.close_another_scope()
}

function (mutable w: &Writer).close_another_scope() {
    w.encoder.sync(pkgbits::SYNC_CLOSE_ANOTHER_SCOPE)
}

// Writer.stmt writes the given statement into the function body bitstream.
function (mutable w: &Writer).stmt(stmt: syntax::Stmt) {
    let mutable stmts: [syntax::Stmt] = nil
    if stmt != nil {
        stmts = [stmt]
    }
    w.stmts(stmts)
}

function (mutable w: &Writer).stmts(stmts: [syntax::Stmt]) {
    let mutable dead = false
    w.encoder.sync(pkgbits::SYNC_STMTS)
    let mutable last_label = -1
    for (i, stmt) in stmts {
        {
            let (_, ok) = try_as<&syntax::LabeledStmt>(stmt)
            if ok {
                last_label = i
            }
        }
    }
    for (i, stmt) in stmts {
        if dead and i > last_label {
            {
                let (_, ok) = try_as<&syntax::LabeledStmt>(stmt)
                if not ok {
                    continue
                }
            }
        }
        w.stmt1(stmt)
        dead = w.p.terminates(stmt)
    }
    w.encoder.code(STMT_END)
    w.encoder.sync(pkgbits::SYNC_STMTS_END)
}

function (mutable w: &Writer).stmt1(stmt: syntax::Stmt) {
    {
        let stmt = stmt
        when stmt is type {
            _ => {
                w.p.unexpected("statement", stmt)
            }
            nil, &syntax::EmptyStmt => {
                return
            }
            &syntax::AssignStmt as stmt => {
                when {
                    stmt.rhs == nil => {
                        w.encoder.code(STMT_INC_DEC)
                        w.op(bin_ops[stmt.op])
                        w.expr(stmt.lhs)
                        w.pos(stmt)
                    }
                    stmt.op != 0 and stmt.op != syntax::DEF => {
                        w.encoder.code(STMT_ASSIGN_OP)
                        w.op(bin_ops[stmt.op])
                        w.expr(stmt.lhs)
                        w.pos(stmt)
                        let mutable typ: types2::Type = nil
                        if stmt.op != syntax::SHL and stmt.op != syntax::SHR {
                            typ = w.p.type_of(stmt.lhs)
                        }
                        w.implicit_conv_expr(typ, stmt.rhs)
                    }
                    _ => {
                        w.assign_stmt(stmt, stmt.lhs, stmt.rhs)
                    }
                }
            }
            &syntax::BlockStmt as stmt => {
                w.encoder.code(STMT_BLOCK)
                w.block_stmt(stmt)
            }
            &syntax::BranchStmt as stmt => {
                w.encoder.code(STMT_BRANCH)
                w.pos(stmt)
                let mutable op: ir::Op = 0
                when stmt.tok is {
                    syntax::BREAK => {
                        op = ir::OBREAK
                    }
                    syntax::CONTINUE => {
                        op = ir::OCONTINUE
                    }
                    syntax::FALLTHROUGH => {
                        op = ir::OFALL
                    }
                    syntax::GOTO => {
                        op = ir::OGOTO
                    }
                }
                w.op(op)
                w.opt_label(stmt.label)
            }
            &syntax::CallStmt as stmt => {
                w.encoder.code(STMT_CALL)
                w.pos(stmt)
                let mutable op: ir::Op = 0
                when stmt.tok is {
                    syntax::DEFER => {
                        op = ir::ODEFER
                    }
                    syntax::GO => {
                        op = ir::OGO
                    }
                }
                w.op(op)
                w.expr(stmt.call)
                if stmt.tok == syntax::DEFER {
                    w.opt_expr(stmt.defer_at)
                }
            }
            &syntax::DeclStmt as stmt => {
                for decl in stmt.decl_list {
                    w.decl_stmt(decl)
                }
            }
            &syntax::ExprStmt as stmt => {
                {
                    let (call, ok) = try_as<&syntax::CallExpr>(syntax::unparen(stmt.x))
                    if ok and call.arg_list.length() == 1 and not call.has_dots {
                        {
                            let (sel, ok) = try_as<&syntax::SelectorExpr>(syntax::unparen(call.fun))
                            if ok and sel.sel.value == "send" {
                                {
                                    let (_, is_sel) = w.p.info.selections[sel]
                                    if not is_sel {
                                        {
                                            let (mutable chan_type, ok) = try_as<&types2::Chan>(types2::core_type(w.p.type_of(sel.x)))
                                            if ok {
                                                w.encoder.code(STMT_SEND)
                                                w.pos(stmt)
                                                w.expr(sel.x)
                                                w.implicit_conv_expr(chan_type.elem(), call.arg_list[0])
                                                return
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                w.encoder.code(STMT_EXPR)
                w.expr(stmt.x)
            }
            &syntax::ForStmt as stmt => {
                w.encoder.code(STMT_FOR)
                w.for_stmt(stmt)
            }
            &syntax::IfStmt as stmt => {
                w.encoder.code(STMT_IF)
                w.if_stmt(stmt)
            }
            &syntax::LabeledStmt as stmt => {
                w.encoder.code(STMT_LABEL)
                w.pos(stmt)
                w.label(stmt.label)
                w.stmt1(stmt.stmt)
            }
            &syntax::ReturnStmt as stmt => {
                w.encoder.code(STMT_RETURN)
                w.pos(stmt)
                let mutable result_types = w.sig.results()
                let dst_type = function(i: integer) -> types2::Type {
                    return result_types.at(i).type()
                }
                w.multi_expr(stmt, dst_type, syntax::unpack_list_expr(stmt.results))
            }
            &syntax::SelectStmt as stmt => {
                w.encoder.code(STMT_SELECT)
                w.select_stmt(stmt)
            }
            &syntax::SendStmt as stmt => {
                let mutable chan_type = assert_as<&types2::Chan>(types2::core_type(w.p.type_of(stmt.chan)))
                w.encoder.code(STMT_SEND)
                w.pos(stmt)
                w.expr(stmt.chan)
                w.implicit_conv_expr(chan_type.elem(), stmt.value)
            }
            &syntax::SwitchStmt as stmt => {
                w.encoder.code(STMT_SWITCH)
                w.switch_stmt(stmt)
            }
        }
    }
}

function (mutable w: &Writer).assign_list(expr: syntax::Expr) {
    let exprs = syntax::unpack_list_expr(expr)
    w.encoder.len(exprs.length())
    for expr in exprs {
        w.assign(expr)
    }
}

function (mutable w: &Writer).assign(mutable expr: syntax::Expr) {
    expr = syntax::unparen(expr)
    {
        let (name, ok) = try_as<&syntax::Name>(expr)
        if ok {
            if name.value == "_" {
                w.encoder.code(ASSIGN_BLANK)
                return
            }
            {
                let (obj, ok) = w.p.info.defs[name]
                if ok {
                    let mutable obj = assert_as<&types2::Var>(obj)
                    w.encoder.code(ASSIGN_DEF)
                    w.pos(obj)
                    w.local_ident(obj)
                    w.typ(obj.type())
                    w.add_local(obj)
                    return
                }
            }
        }
    }
    w.encoder.code(ASSIGN_EXPR)
    w.expr(expr)
}

function (mutable w: &Writer).decl_stmt(decl: syntax::Decl) {
    {
        let decl = decl
        when decl is type {
            _ => {
                w.p.unexpected("declaration", decl)
            }
            &syntax::ConstDecl, &syntax::TypeDecl => {
            }
            &syntax::VarDecl as decl => {
                w.assign_stmt(decl, names_as_expr(decl.name_list), decl.values)
            }
        }
    }
}

// Writer.assign_stmt writes out an assignment for "lhs = rhs".
function (mutable w: &Writer).assign_stmt(pos: Poser, lhs0: syntax::Expr, rhs0: syntax::Expr) {
    let lhs = syntax::unpack_list_expr(lhs0)
    let rhs = syntax::unpack_list_expr(rhs0)
    w.encoder.code(STMT_ASSIGN)
    w.pos(pos)
    w.encoder.len(lhs.length())
    for expr in lhs {
        w.assign(expr)
    }
    let dst_type = function(i: integer) -> types2::Type {
        let dst = lhs[i]
        {
            let (name, ok) = try_as<&syntax::Name>(syntax::unparen(dst))
            if ok {
                if name.value == "_" {
                    return nil
                } else {
                    {
                        let (mutable def, ok) = try_as<&types2::Var>(w.p.info.defs[name])
                        if ok {
                            return def.type()
                        } else {
                            {
                                let (mutable use, ok) = try_as<&types2::Var>(w.p.info.uses[name])
                                if ok {
                                    return use.type()
                                } else {
                                    w.p.fatalf(dst, "cannot find type of destination object: %v", dst)
                                }
                            }
                        }
                    }
                }
            }
        }
        return w.p.type_of(dst)
    }
    w.multi_expr(pos, dst_type, rhs)
}

function (mutable w: &Writer).block_stmt(mutable stmt: &syntax::BlockStmt) {
    w.encoder.sync(pkgbits::SYNC_BLOCK_STMT)
    w.open_scope(stmt.pos())
    w.stmts(stmt.list)
    w.close_scope(stmt.rbrace)
}

function (mutable w: &Writer).for_stmt(mutable stmt: &syntax::ForStmt) {
    w.encoder.sync(pkgbits::SYNC_FOR_STMT)
    w.open_scope(stmt.pos())
    {
        let (rang, ok) = try_as<&syntax::RangeClause>(stmt.init)
        if w.encoder.bool(ok) {
            w.pos(rang)
            w.assign_list(rang.lhs)
            w.expr(rang.x)
            let xtyp = w.p.type_of(rang.x)
            {
                let (_, is_map) = try_as<&types2::Map>(types2::core_type(xtyp))
                if is_map {
                    w.rtype(xtyp)
                }
            }
            {
                let lhs = syntax::unpack_list_expr(rang.lhs)
                let assign = function(i: integer, src: types2::Type) {
                    if i >= lhs.length() {
                        return
                    }
                    let dst = syntax::unparen(lhs[i])
                    {
                        let (name, ok) = try_as<&syntax::Name>(dst)
                        if ok and name.value == "_" {
                            return
                        }
                    }
                    let mutable dst_type: types2::Type = nil
                    if rang.def {
                        dst_type = (assert_as<&types2::Var>(w.p.info.defs[assert_as<&syntax::Name>(dst)])).type()
                    } else {
                        dst_type = w.p.type_of(dst)
                    }
                    w.conv_rtti(src, dst_type)
                }
                let (key_type, value_type) = types2::range_key_val(w.p.type_of(rang.x))
                assign(0, key_type)
                assign(1, value_type)
            }
        } else {
            if stmt.cond != nil and w.p.static_bool(&stmt.cond) < 0 {
                stmt.post = nil
                stmt.body.list = nil
            }
            w.pos(stmt)
            w.stmt(stmt.init)
            w.opt_expr(stmt.cond)
            w.stmt(stmt.post)
        }
    }
    w.block_stmt(stmt.body)
    w.encoder.bool(w.distinct_vars(stmt))
    w.close_another_scope()
}

function (w: &Writer).distinct_vars(mutable stmt: &syntax::ForStmt) -> boolean {
    let lv = base::debug.loop_var
    let file_version = w.p.info.file_versions[stmt.pos().file_base()]
    let is122 = file_version == "" or version::compare(file_version, "go1.22") >= 0
    return is122 or (lv > 0 and lv != 3)
}

function (mutable w: &Writer).if_stmt(mutable stmt: &syntax::IfStmt) {
    let cond = w.p.static_bool(&stmt.cond)
    w.encoder.sync(pkgbits::SYNC_IF_STMT)
    w.open_scope(stmt.pos())
    w.pos(stmt)
    w.stmt(stmt.init)
    w.expr(stmt.cond)
    w.encoder.int(cond)
    if cond >= 0 {
        w.block_stmt(stmt.then)
    } else {
        w.pos(stmt.then.rbrace)
    }
    if cond <= 0 {
        w.stmt(stmt.else)
    }
    w.close_another_scope()
}

function (mutable w: &Writer).select_stmt(stmt: &syntax::SelectStmt) {
    w.encoder.sync(pkgbits::SYNC_SELECT_STMT)
    w.pos(stmt)
    w.encoder.len(stmt.body.length())
    for (i, clause) in stmt.body {
        if i > 0 {
            w.close_scope(clause.pos())
        }
        w.open_scope(clause.pos())
        w.pos(clause)
        w.stmt(clause.comm)
        w.stmts(clause.body)
    }
    if stmt.body.length() > 0 {
        w.close_scope(stmt.rbrace)
    }
}

function (mutable w: &Writer).switch_stmt(mutable stmt: &syntax::SwitchStmt) {
    w.encoder.sync(pkgbits::SYNC_SWITCH_STMT)
    w.open_scope(stmt.pos())
    w.pos(stmt)
    w.stmt(stmt.init)
    let mutable iface: types2::Type = nil
    let mutable tag_type: types2::Type = nil
    let mutable tag_type_is_chan: boolean = false
    {
        let (guard, ok) = try_as<&syntax::TypeSwitchGuard>(stmt.tag)
        if w.encoder.bool(ok) {
            iface = w.p.type_of(guard.x)
            w.pos(guard)
            {
                let tag = guard.lhs
                if w.encoder.bool(tag != nil) {
                    w.pos(tag)
                    w.encoder.sync(pkgbits::SYNC_LOCAL_IDENT)
                    w.pkg(w.p.curpkg)
                    w.encoder.string(tag.value)
                }
            }
            w.expr(guard.x)
        } else {
            let mutable tag = stmt.tag
            let mutable tag_value: constant::Value = nil
            if tag != nil {
                let tv = w.p.type_and_value(tag)
                tag_type = tv.type
                tag_value = tv.value
                (_, tag_type_is_chan) = try_as<&types2::Chan>(tag_type.underlying())
            } else {
                tag_type = types2::typ[types2::BOOL]
                tag_value = constant::make_bool(true)
            }
            if tag_value != nil {
                function() {
                    let mutable target: &syntax::CaseClause = nil
                    label outer:
                    for clause in stmt.body {
                        if clause.cases == nil {
                            target = clause
                        }
                        for cas in syntax::unpack_list_expr(clause.cases) {
                            let tv = w.p.type_and_value(cas)
                            if tv.value == nil {
                                return
                            }
                            if constant::compare(tag_value, token::EQL, tv.value) {
                                target = clause
                                break outer
                            }
                        }
                    }
                    if target != nil {
                        if has_fallthrough(target.body) {
                            return
                        }
                        target.cases = nil
                        stmt.body = [target]
                    } else {
                        stmt.body = nil
                    }
                    tag = nil
                    stmt.tag = nil
                    tag_type = types2::typ[types2::BOOL]
                }()
            }
            if not tag_type_is_chan {
                label outer:
                for clause in stmt.body {
                    for cas in syntax::unpack_list_expr(clause.cases) {
                        {
                            let cas_type = w.p.type_of(cas)
                            if not types2::assignable_to(cas_type, tag_type) and (types2::is_interface(cas_type) or types2::is_interface(tag_type)) {
                                tag_type = types2::new_interface_type(nil, nil)
                                break outer
                            }
                        }
                    }
                }
            }
            if w.encoder.bool(tag != nil) {
                w.implicit_conv_expr(tag_type, tag)
            }
        }
    }
    w.encoder.len(stmt.body.length())
    for (i, clause) in stmt.body {
        if i > 0 {
            w.close_scope(clause.pos())
        }
        w.open_scope(clause.pos())
        w.pos(clause)
        let cases = syntax::unpack_list_expr(clause.cases)
        if iface != nil {
            w.encoder.len(cases.length())
            for cas in cases {
                if w.encoder.bool(is_nil(w.p, cas)) {
                    continue
                }
                w.expr_type(iface, cas)
            }
        } else {
            w.encoder.sync(pkgbits::SYNC_EXPR_LIST)
            w.encoder.sync(pkgbits::SYNC_EXPRS)
            w.encoder.len(cases.length())
            for cas in cases {
                let mutable typ = tag_type
                if tag_type_is_chan {
                    typ = nil
                }
                w.implicit_conv_expr(typ, cas)
            }
        }
        {
            let (obj, ok) = w.p.info.implicits[clause]
            if ok {
                let mutable pos = clause.pos()
                {
                    let typs = syntax::unpack_list_expr(clause.cases)
                    if typs.length() != 0 {
                        pos = type_expr_end_pos(typs[typs.length() - 1])
                    }
                }
                w.pos(pos)
                let mutable obj = assert_as<&types2::Var>(obj)
                w.typ(obj.type())
                w.add_local(obj)
            }
        }
        w.stmts(clause.body)
    }
    if stmt.body.length() > 0 {
        w.close_scope(stmt.rbrace)
    }
    w.close_scope(stmt.rbrace)
}

function (mutable w: &Writer).label(label: &syntax::Name) {
    w.encoder.sync(pkgbits::SYNC_LABEL)
    w.encoder.string(label.value)
}

function (mutable w: &Writer).opt_label(label: &syntax::Name) {
    w.encoder.sync(pkgbits::SYNC_OPT_LABEL)
    if w.encoder.bool(label != nil) {
        w.label(label)
    }
}

// Writer.expr writes the given expression into the function body bitstream.
function (mutable w: &Writer).expr(mutable expr: syntax::Expr) {
    base::assertf(expr != nil, "missing expression")
    expr = syntax::unparen(expr)
    let (obj, inst) = lookup_obj(w.p, expr)
    let targs = as_type_slice(inst.type_args)
    {
        let (tv, ok) = w.p.maybe_type_and_value(expr)
        if ok {
            if tv.is_runtime_helper() {
                {
                    let mutable pkg = obj.pkg()
                    if pkg != nil and pkg.name() == "runtime" {
                        let obj_name = obj.name()
                        w.encoder.code(EXPR_RUNTIME_BUILTIN)
                        w.encoder.string(obj_name)
                        return
                    }
                }
            }
            if tv.is_type() {
                w.p.fatalf(expr, "unexpected type expression %v", syntax::string_val(expr))
            }
            if tv.value != nil {
                w.encoder.code(EXPR_CONST)
                w.pos(expr)
                let typ = ideal_type(tv)
                assert(typ != nil)
                w.typ(typ)
                w.encoder.value(tv.value)
                return
            }
            {
                let (_, is_nil) = try_as<&types2::Nil>(obj)
                if is_nil {
                    w.encoder.code(EXPR_ZERO)
                    w.pos(expr)
                    w.typ(tv.type)
                    return
                }
            }
            {
                let typ = tv.type
                if not tv.is_builtin() and not is_tuple(typ) and not is_untyped(typ) {
                    w.encoder.code(EXPR_RESHAPE)
                    w.typ(typ)
                }
            }
        }
    }
    if obj != nil {
        if targs.length() != 0 {
            let obj = assert_as<&types2::Func>(obj)
            w.encoder.code(EXPR_FUNC_INST)
            w.pos(expr)
            w.func_inst(obj, targs)
            return
        }
        if is_global(obj) {
            w.encoder.code(EXPR_GLOBAL)
            w.obj(obj, nil)
            return
        }
        let mutable obj = assert_as<&types2::Var>(obj)
        assert(not obj.is_field())
        w.encoder.code(EXPR_LOCAL)
        w.use_local(expr.pos(), obj)
        return
    }
    {
        let expr = expr
        when expr is type {
            _ => {
                w.p.unexpected("expression", expr)
            }
            &syntax::CompositeLit as expr => {
                w.encoder.code(EXPR_COMP_LIT)
                w.comp_lit(expr)
            }
            &syntax::FuncLit as expr => {
                w.encoder.code(EXPR_FUNC_LIT)
                w.func_lit(expr)
            }
            &syntax::SelectorExpr as expr => {
                let (mutable sel, ok) = w.p.info.selections[expr]
                assert(ok)
                when sel.kind() is {
                    types2::FIELD_VAL => {
                        w.encoder.code(EXPR_FIELD_VAL)
                        w.expr(expr.x)
                        w.pos(expr)
                        w.selector(sel.obj())
                    }
                    types2::METHOD_VAL => {
                        w.meth_val(expr, sel)
                    }
                    types2::METHOD_EXPR => {
                        w.meth_expr(expr, sel)
                    }
                    _ => {
                        w.p.fatalf(expr, "unexpected selection kind: %v", sel.kind())
                    }
                }
            }
            &syntax::IndexExpr as expr => {
                {
                    let (selector, ok) = try_as<&syntax::SelectorExpr>(expr.x)
                    if ok {
                        {
                            let (mutable sel, ok) = w.p.info.selections[selector]
                            if ok {
                                when sel.kind() is {
                                    types2::FIELD_VAL => {
                                    }
                                    types2::METHOD_VAL => {
                                        w.meth_val(selector, sel)
                                        return
                                    }
                                    types2::METHOD_EXPR => {
                                        w.meth_expr(selector, sel)
                                        return
                                    }
                                    _ => {
                                        w.p.fatalf(selector, "unexpected selection kind: %v", sel.kind())
                                    }
                                }
                            }
                        }
                    }
                }
                _ = w.p.type_of(expr.index)
                let xtyp = w.p.type_of(expr.x)
                let mutable key_type: types2::Type = nil
                {
                    let (mutable map_type, ok) = try_as<&types2::Map>(types2::core_type(xtyp))
                    if ok {
                        key_type = map_type.key()
                    }
                }
                w.encoder.code(EXPR_INDEX)
                w.expr(expr.x)
                w.pos(expr)
                w.implicit_conv_expr(key_type, expr.index)
                if key_type != nil {
                    w.rtype(xtyp)
                }
            }
            &syntax::SliceExpr as expr => {
                w.encoder.code(EXPR_SLICE)
                w.expr(expr.x)
                w.pos(expr)
                for n in &expr.index {
                    w.opt_expr(n)
                }
            }
            &syntax::AssertExpr as expr => {
                let iface = w.p.type_of(expr.x)
                w.encoder.code(EXPR_ASSERT)
                w.expr(expr.x)
                w.pos(expr)
                w.expr_type(iface, expr.type)
                w.rtype(iface)
            }
            &syntax::Operation as expr => {
                if expr.y == nil {
                    w.encoder.code(EXPR_UNARY_OP)
                    w.op(un_ops[expr.op])
                    w.pos(expr)
                    w.expr(expr.x)
                    break
                }
                let mutable common_type: types2::Type = nil
                when expr.op is {
                    syntax::SHL, syntax::SHR => {
                    }
                    _ => {
                        let xtyp = w.p.type_of(expr.x)
                        let ytyp = w.p.type_of(expr.y)
                        when {
                            types2::assignable_to(xtyp, ytyp) => {
                                common_type = ytyp
                            }
                            types2::assignable_to(ytyp, xtyp) => {
                                common_type = xtyp
                            }
                            _ => {
                                w.p.fatalf(expr, "failed to find common type between %v and %v", xtyp, ytyp)
                            }
                        }
                    }
                }
                w.encoder.code(EXPR_BINARY_OP)
                w.op(bin_ops[expr.op])
                w.implicit_conv_expr(common_type, expr.x)
                w.pos(expr)
                w.implicit_conv_expr(common_type, expr.y)
            }
            &syntax::CallExpr as expr => {
                {
                    let (sel, ok) = try_as<&syntax::SelectorExpr>(syntax::unparen(expr.fun))
                    if ok and sel.sel.value == "receive" and expr.arg_list.length() == 0 and not expr.has_dots {
                        {
                            let (_, is_sel) = w.p.info.selections[sel]
                            if not is_sel {
                                {
                                    let (_, is_chan) = try_as<&types2::Chan>(types2::core_type(w.p.type_of(sel.x)))
                                    if is_chan {
                                        w.encoder.code(EXPR_UNARY_OP)
                                        w.op(ir::ORECV)
                                        w.pos(expr)
                                        w.expr(sel.x)
                                        return
                                    }
                                }
                            }
                        }
                    }
                }
                let tv = w.p.type_and_value(expr.fun)
                if tv.is_type() {
                    assert(expr.arg_list.length() == 1)
                    assert(not expr.has_dots)
                    w.convert_expr(tv.type, expr.arg_list[0], false)
                    break
                }
                let mutable rtype: types2::Type = nil
                if tv.is_builtin() {
                    {
                        let (obj, _) = lookup_obj(w.p, syntax::unparen(expr.fun))
                        when obj.name() is {
                            "make" => {
                                assert(expr.arg_list.length() >= 1)
                                assert(not expr.has_dots)
                                w.encoder.code(EXPR_MAKE)
                                w.pos(expr)
                                w.expr_type(nil, expr.arg_list[0])
                                w.exprs(expr.arg_list[1..])
                                let typ = w.p.type_of(expr)
                                {
                                    let core_type = types2::core_type(typ)
                                    when core_type is type {
                                        _ => {
                                            w.p.fatalf(expr, "unexpected core type: %v", core_type)
                                        }
                                        &types2::Chan => {
                                            w.rtype(typ)
                                        }
                                        &types2::Map => {
                                            w.rtype(typ)
                                        }
                                        &types2::Slice => {
                                            w.rtype(slice_elem(typ))
                                        }
                                    }
                                }
                                return
                            }
                            "new" => {
                                assert(expr.arg_list.length() == 1)
                                assert(not expr.has_dots)
                                let arg = expr.arg_list[0]
                                w.encoder.code(EXPR_NEW)
                                w.pos(expr)
                                let tv = w.p.type_and_value(arg)
                                if w.encoder.bool(not tv.is_type()) {
                                    w.expr(arg)
                                } else {
                                    w.expr_type(nil, arg)
                                }
                                return
                            }
                            "Sizeof" => {
                                assert(expr.arg_list.length() == 1)
                                assert(not expr.has_dots)
                                w.encoder.code(EXPR_SIZEOF)
                                w.pos(expr)
                                w.typ(w.p.type_of(expr.arg_list[0]))
                                return
                            }
                            "Alignof" => {
                                assert(expr.arg_list.length() == 1)
                                assert(not expr.has_dots)
                                w.encoder.code(EXPR_ALIGNOF)
                                w.pos(expr)
                                w.typ(w.p.type_of(expr.arg_list[0]))
                                return
                            }
                            "Offsetof" => {
                                assert(expr.arg_list.length() == 1)
                                assert(not expr.has_dots)
                                let selector = assert_as<&syntax::SelectorExpr>(syntax::unparen(expr.arg_list[0]))
                                let index = w.p.info.selections[selector].index()
                                w.encoder.code(EXPR_OFFSETOF)
                                w.pos(expr)
                                w.typ(deref2(w.p.type_of(selector.x)))
                                w.encoder.len(index.length() - 1)
                                for idx in index {
                                    w.encoder.len(idx)
                                }
                                return
                            }
                            "append" => {
                                rtype = slice_elem(w.p.type_of(expr))
                            }
                            "copy" => {
                                let mutable typ = w.p.type_of(expr.arg_list[0])
                                {
                                    let (mutable tuple, ok) = try_as<&types2::Tuple>(typ)
                                    if ok {
                                        typ = tuple.at(0).type()
                                    }
                                }
                                rtype = slice_elem(typ)
                            }
                            "delete" => {
                                let mutable typ = w.p.type_of(expr.arg_list[0])
                                {
                                    let (mutable tuple, ok) = try_as<&types2::Tuple>(typ)
                                    if ok {
                                        typ = tuple.at(0).type()
                                    }
                                }
                                rtype = typ
                            }
                            "Slice" => {
                                rtype = slice_elem(w.p.type_of(expr))
                            }
                        }
                    }
                }
                let write_fun_expr = function() {
                    let fun = syntax::unparen(expr.fun)
                    let mutable expr = fun
                    {
                        let (idx, ok) = try_as<&syntax::IndexExpr>(expr)
                        if ok {
                            expr = idx.x
                        }
                    }
                    {
                        let (selector, ok) = try_as<&syntax::SelectorExpr>(expr)
                        if ok {
                            {
                                let (mutable sel, ok) = w.p.info.selections[selector]
                                if ok and sel.kind() == types2::METHOD_VAL {
                                    w.encoder.bool(true)
                                    let typ = w.recv_expr(selector, sel)
                                    w.method_expr(selector, typ, sel)
                                    return
                                }
                            }
                        }
                    }
                    w.encoder.bool(false)
                    {
                        let (obj, mutable inst) = lookup_obj(w.p, fun)
                        if w.encoder.bool(obj != nil and inst.type_args.len() != 0) {
                            let obj = assert_as<&types2::Func>(obj)
                            w.pos(fun)
                            w.func_inst(obj, as_type_slice(inst.type_args))
                            return
                        }
                    }
                    w.expr(fun)
                }
                let mutable sig_type = assert_as<&types2::Signature>(types2::core_type(tv.type))
                let mutable param_types = sig_type.params()
                w.encoder.code(EXPR_CALL)
                write_fun_expr()
                w.pos(expr)
                let param_type = function(i: integer) -> types2::Type {
                    if sig_type.variadic() and not expr.has_dots and i >= param_types.len() - 1 {
                        return (assert_as<&types2::Slice>(param_types.at(param_types.len() - 1).type())).elem()
                    }
                    return param_types.at(i).type()
                }
                w.multi_expr(expr, param_type, expr.arg_list)
                w.encoder.bool(expr.has_dots)
                if rtype != nil {
                    w.rtype(rtype)
                }
            }
        }
    }
}

function slice_elem(typ: types2::Type) -> types2::Type {
    return (assert_as<&types2::Slice>(types2::core_type(typ))).elem()
}

function (mutable w: &Writer).opt_expr(expr: syntax::Expr) {
    if w.encoder.bool(expr != nil) {
        w.expr(expr)
    }
}

function (mutable w: &Writer).meth_val(expr: &syntax::SelectorExpr, sel: &types2::Selection) {
    w.encoder.code(EXPR_METHOD_VAL)
    let typ = w.recv_expr(expr, sel)
    w.pos(expr)
    w.method_expr(expr, typ, sel)
}

function (mutable w: &Writer).meth_expr(expr: &syntax::SelectorExpr, mutable sel: &types2::Selection) {
    w.encoder.code(EXPR_METHOD_EXPR)
    let tv = w.p.type_and_value(expr.x)
    assert(tv.is_type())
    let index = sel.index()
    let implicits = index[..<index.length() - 1]
    let mutable typ = tv.type
    w.typ(typ)
    w.encoder.len(implicits.length())
    for ix in implicits {
        w.encoder.len(ix)
        typ = (assert_as<&types2::Struct>(deref2(typ).underlying())).field(ix).type()
    }
    let recv = (assert_as<&types2::Signature>((assert_as<&types2::Func>(sel.obj())).type())).recv().type()
    if w.encoder.bool(is_ptr_to(typ, recv)) {
        typ = recv
    } else if w.encoder.bool(is_ptr_to(recv, typ)) {
        typ = recv
    }
    w.pos(expr)
    w.method_expr(expr, typ, sel)
}

// Writer.recv_expr writes out expr.X, but handles any implicit addressing,
// dereferencing, and field selections appropriate for the method
// selection.
function (mutable w: &Writer).recv_expr(expr: &syntax::SelectorExpr, mutable sel: &types2::Selection) -> types2::Type {
    let index = sel.index()
    let implicits = index[..<index.length() - 1]
    w.encoder.code(EXPR_RECV)
    w.expr(expr.x)
    w.pos(expr)
    w.encoder.len(implicits.length())
    let mutable typ = w.p.type_of(expr.x)
    for ix in implicits {
        typ = (assert_as<&types2::Struct>(deref2(typ).underlying())).field(ix).type()
        w.encoder.len(ix)
    }
    let recv = (assert_as<&types2::Signature>((assert_as<&types2::Func>(sel.obj())).type())).recv().type()
    if w.encoder.bool(is_ptr_to(typ, recv)) {
        typ = recv
    } else if w.encoder.bool(is_ptr_to(recv, typ)) {
        typ = recv
    }
    return typ
}

// Writer.func_inst writes a reference to an instantiated function.
function (mutable w: &Writer).func_inst(obj: &types2::Func, targs: [types2::Type]) {
    let info = w.p.obj_inst_idx(obj, targs, w.dict)
    if w.encoder.bool(info.any_derived()) {
        w.encoder.len(w.dict.subdict_idx(info))
        return
    }
    w.obj_info(info)
}

// Writer.method_expr writes out a reference to the method selected by
// expr. sel should be the corresponding types2.Selection, and recv
// the type produced after any implicit addressing, dereferencing, and
// field selection. (Note: recv might differ from sel.Obj()'s receiver
// parameter in the case of interface types, and is needed for
// handling type parameter methods.)
function (mutable w: &Writer).method_expr(expr: &syntax::SelectorExpr, recv: types2::Type, mutable sel: &types2::Selection) {
    let mutable fun = assert_as<&types2::Func>(sel.obj())
    let mutable sig = assert_as<&types2::Signature>(fun.type())
    w.typ(recv)
    if is_generic_method(sig) {
        assert(w.encoder.version().has(pkgbits::GENERIC_METHODS))
        w.encoder.bool(true)
    } else {
        if w.encoder.version().has(pkgbits::GENERIC_METHODS) {
            w.encoder.bool(false)
        }
        w.typ(sig)
    }
    w.pos(expr)
    w.selector(fun)
    {
        let (type_param, ok) = try_as<&types2::TypeParam>(types2::unalias(recv))
        if w.encoder.bool(ok) {
            let type_param_idx = w.dict.type_param_index(type_param)
            let method_info = w.p.selector_idx(fun)
            w.encoder.len(w.dict.type_param_method_expr_idx(type_param_idx, method_info))
            return
        }
    }
    if is_interface(recv) != is_interface(sig.recv().type()) {
        w.p.fatalf(expr, "isInterface inconsistency: %v and %v", recv, sig.recv().type())
    }
    if is_concrete_method(sig) {
        let (tname, t_explicits) = split_named(assert_as<&types2::Named>(types2::unalias(deref2(recv))))
        let mutable info = ObjInfo {}
        if is_generic_method(sig) {
            let m_explicits = as_type_slice(w.p.info.instances[expr.sel].type_args)
            info = w.p.obj_inst_idx(fun.origin(), slices::concat(t_explicits, m_explicits), w.dict)
        } else {
            info = w.p.obj_inst_idx(tname, t_explicits, w.dict)
        }
        if info.any_derived() {
            w.encoder.bool(true)
            w.encoder.len(w.dict.subdict_idx(info))
            return
        }
        if info.explicits.length() > 0 {
            w.encoder.bool(false)
            w.encoder.bool(true)
            w.obj_info(info)
            return
        }
    }
    w.encoder.bool(false)
    w.encoder.bool(false)
}

// Writer.multi_expr writes a sequence of expressions, where the i'th value is
// implicitly converted to dstType(i). It also handles when exprs is a
// single, multi-valued expression (e.g., the multi-valued argument in
// an f(g()) call, or the RHS operand in a comma-ok assignment).
function (mutable w: &Writer).multi_expr(pos: Poser, dst_type: (integer) -> types2::Type, exprs: [syntax::Expr]) {
    w.encoder.sync(pkgbits::SYNC_MULTI_EXPR)
    if exprs.length() == 1 {
        let expr = exprs[0]
        {
            let (mutable tuple, ok) = try_as<&types2::Tuple>(w.p.type_of(expr))
            if ok {
                assert(tuple.len() > 1)
                w.encoder.bool(true)
                w.pos(pos)
                w.expr(expr)
                w.encoder.len(tuple.len())
                {
                    let mutable i = 0
                    while i < tuple.len() {
                        let src = tuple.at(i).type()
                        w.typ(src)
                        {
                            let dst = dst_type(i)
                            if w.encoder.bool(dst != nil and not types2::identical(src, dst)) {
                                if src == nil or dst == nil {
                                    w.p.fatalf(pos, "src is %v, dst is %v", src, dst)
                                }
                                if not types2::assignable_to(src, dst) {
                                    w.p.fatalf(pos, "%v is not assignable to %v", src, dst)
                                }
                                w.typ(dst)
                                w.conv_rtti(src, dst)
                            }
                        }
                        i += 1
                    }
                }
                return
            }
        }
    }
    w.encoder.bool(false)
    w.encoder.len(exprs.length())
    for (i, expr) in exprs {
        w.implicit_conv_expr(dst_type(i), expr)
    }
}

// Writer.implicit_conv_expr is like expr, but if dst is non-nil and different
// from expr's type, then an implicit conversion operation is inserted
// at expr's position.
function (mutable w: &Writer).implicit_conv_expr(dst: types2::Type, expr: syntax::Expr) {
    w.convert_expr(dst, expr, true)
}

function (mutable w: &Writer).convert_expr(dst: types2::Type, expr: syntax::Expr, implicit: boolean) {
    let src = w.p.type_of(expr)
    let identical = dst == nil or types2::identical(src, dst)
    if implicit and identical {
        w.expr(expr)
        return
    }
    if implicit and not types2::assignable_to(src, dst) {
        w.p.fatalf(expr, "%v is not assignable to %v", src, dst)
    }
    w.encoder.code(EXPR_CONVERT)
    w.encoder.bool(implicit)
    w.typ(dst)
    w.pos(expr)
    w.conv_rtti(src, dst)
    w.encoder.bool(is_type_param(dst))
    w.encoder.bool(identical)
    w.expr(expr)
}

function (mutable w: &Writer).comp_lit(lit: &syntax::CompositeLit) {
    let mutable typ = w.p.type_of(lit)
    w.encoder.sync(pkgbits::SYNC_COMP_LIT)
    w.pos(lit)
    w.typ(typ)
    {
        let (mutable ptr, ok) = try_as<&types2::Pointer>(types2::core_type(typ))
        if ok {
            typ = ptr.elem()
        }
    }
    if w.encoder.version().has(pkgbits::COMPACT_COMP_LITERALS) {
        {
            let typ0 = typ
            let typ = types2::core_type(typ)
            when typ is type {
                _ => {
                    w.p.fatalf(lit, "unexpected composite literal type: %v", typ)
                }
                &types2::Array as typ => {
                    w.array_elems(typ.elem(), lit.elem_list)
                }
                &types2::Map as typ => {
                    w.rtype(typ0)
                    w.map_elems(typ.key(), typ.elem(), lit.elem_list)
                }
                &types2::Slice as typ => {
                    w.array_elems(typ.elem(), lit.elem_list)
                }
                &types2::Struct as typ => {
                    w.struct_elems(typ, lit.n_keys == 0, lit.elem_list)
                }
            }
        }
        return
    }
    let mutable key_type: types2::Type = nil
    let mutable elem_type: types2::Type = nil
    let mutable struct_type: &types2::Struct = nil
    {
        let typ0 = typ
        let typ = types2::core_type(typ)
        when typ is type {
            _ => {
                w.p.fatalf(lit, "unexpected composite literal type: %v", typ)
            }
            &types2::Array as typ => {
                elem_type = typ.elem()
            }
            &types2::Map as typ => {
                w.rtype(typ0)
                (key_type, elem_type) = (typ.key(), typ.elem())
            }
            &types2::Slice as typ => {
                elem_type = typ.elem()
            }
            &types2::Struct as typ => {
                struct_type = typ
            }
        }
    }
    w.encoder.len(lit.elem_list.length())
    for (i, elem) in lit.elem_list {
        let mutable elem_type = elem_type
        if struct_type != nil {
            {
                let (kv, ok) = try_as<&syntax::KeyValueExpr>(elem)
                if ok {
                    w.pos(kv.key)
                    i = field_index(w.p.info, struct_type, assert_as<&syntax::Name>(kv.key))
                    elem = kv.value
                } else {
                    w.pos(elem)
                }
            }
            elem_type = struct_type.field(i).type()
            w.encoder.len(i)
        } else {
            {
                let (kv, ok) = try_as<&syntax::KeyValueExpr>(elem)
                if w.encoder.bool(ok) {
                    w.pos(kv.key)
                    w.implicit_conv_expr(key_type, kv.key)
                    elem = kv.value
                }
            }
        }
        w.implicit_conv_expr(elem_type, elem)
    }
}

function (mutable w: &Writer).array_elems(elem_type: types2::Type, elems: [syntax::Expr]) {
    let mutable values_only = true
    for elem in elems {
        {
            let (_, ok) = try_as<&syntax::KeyValueExpr>(elem)
            if ok {
                values_only = false
                break
            }
        }
    }
    if values_only {
        w.encoder.int(elems.length())
        for elem in elems {
            w.implicit_conv_expr(elem_type, elem)
        }
        return
    }
    w.encoder.int(-elems.length())
    for elem in elems {
        {
            let (kv, ok) = try_as<&syntax::KeyValueExpr>(elem)
            if w.encoder.bool(ok) {
                w.pos(kv.key)
                w.implicit_conv_expr(nil, kv.key)
                elem = kv.value
            }
        }
        w.implicit_conv_expr(elem_type, elem)
    }
}

function (mutable w: &Writer).map_elems(key_type: types2::Type, value_type: types2::Type, elems: [syntax::Expr]) {
    w.encoder.int(-elems.length())
    for elem in elems {
        let kv = assert_as<&syntax::KeyValueExpr>(elem)
        w.pos(kv.key)
        w.implicit_conv_expr(key_type, kv.key)
        w.implicit_conv_expr(value_type, kv.value)
    }
}

function (mutable w: &Writer).struct_elems(mutable typ: &types2::Struct, values_only: boolean, elems: [syntax::Expr]) {
    let n = elems.length()
    if values_only {
        w.encoder.int(n)
        for (i, elem) in elems {
            w.pos(elem)
            w.implicit_conv_expr(typ.field(i).type(), elem)
        }
        return
    }
    w.encoder.int(-n)
    for elem in elems {
        let kv = assert_as<&syntax::KeyValueExpr>(elem)
        w.pos(kv.key)
        let (fld, index, _) = types2::lookup_field_or_method(typ, false, w.p.curpkg, (assert_as<&syntax::Name>(kv.key)).value)
        {
            let n = index.length()
            if n > 1 {
                w.encoder.int(-n)
                for i in index {
                    w.encoder.int(i)
                }
            } else {
                w.encoder.int(index[0])
            }
        }
        w.implicit_conv_expr(fld.type(), kv.value)
    }
}

function (mutable w: &Writer).func_lit(expr: &syntax::FuncLit) {
    let sig = assert_as<&types2::Signature>(w.p.type_of(expr))
    let (body, closure_vars) = w.p.body_idx(sig, expr.body, w.dict)
    w.encoder.sync(pkgbits::SYNC_FUNC_LIT)
    w.pos(expr)
    w.signature(sig)
    w.encoder.bool(w.p.range_func_body_closures[expr])
    w.encoder.len(closure_vars.length())
    for cv in closure_vars {
        w.pos(cv.pos)
        w.use_local(cv.pos, cv.var_)
    }
    w.encoder.reloc(pkgbits::SECTION_BODY, body)
}

struct PosVar {
    pos: syntax::Pos,
    var_: &types2::Var,
}

export function (mutable p: PosVar).string() -> string {
    return p.pos.string() + ":" + p.var_.string()
}

function (mutable w: &Writer).exprs(exprs: [syntax::Expr]) {
    w.encoder.sync(pkgbits::SYNC_EXPRS)
    w.encoder.len(exprs.length())
    for expr in exprs {
        w.expr(expr)
    }
}

// Writer.rtype writes information so that the reader can construct an
// expression of type *runtime._type representing typ.
function (mutable w: &Writer).rtype(mutable typ: types2::Type) {
    typ = types2::default(typ)
    let info = w.p.typ_idx(typ, w.dict)
    w.rtype_info(info)
}

function (mutable w: &Writer).rtype_info(info: TypeInfo) {
    w.encoder.sync(pkgbits::SYNC_R_TYPE)
    if w.encoder.bool(info.derived) {
        w.encoder.len(w.dict.rtype_idx(info))
    } else {
        w.typ_info(info)
    }
}

// Writer.var_dict_index writes out information for populating DictIndex for
// the ir.Name that will represent obj.
function (mutable w: &Writer).var_dict_index(mutable obj: &types2::Var) {
    let info = w.p.typ_idx(obj.type(), w.dict)
    if w.encoder.bool(info.derived) {
        w.encoder.len(w.dict.rtype_idx(info))
    }
}

// is_untyped reports whether typ is an untyped type.
function is_untyped(typ: types2::Type) -> boolean {
    let (mutable basic, ok) = try_as<&types2::Basic>(typ)
    return ok and basic.info() & types2::IS_UNTYPED != 0
}

// is_tuple reports whether typ is a tuple type.
function is_tuple(typ: types2::Type) -> boolean {
    let (_, ok) = try_as<&types2::Tuple>(typ)
    return ok
}

function (mutable w: &Writer).itab(mutable typ: types2::Type, mutable iface: types2::Type) {
    typ = types2::default(typ)
    iface = types2::default(iface)
    let typ_info = w.p.typ_idx(typ, w.dict)
    let iface_info = w.p.typ_idx(iface, w.dict)
    w.rtype_info(typ_info)
    w.rtype_info(iface_info)
    if w.encoder.bool(typ_info.derived or iface_info.derived) {
        w.encoder.len(w.dict.itab_idx(typ_info, iface_info))
    }
}

// Writer.conv_rtti writes information so that the reader can construct
// expressions for converting from src to dst.
function (mutable w: &Writer).conv_rtti(src: types2::Type, dst: types2::Type) {
    w.encoder.sync(pkgbits::SYNC_CONV_RTTI)
    w.itab(src, dst)
}

function (mutable w: &Writer).expr_type(iface: types2::Type, typ: syntax::Expr) {
    base::assertf(iface == nil or is_interface(iface), "%v must be nil or an interface type", iface)
    let tv = w.p.type_and_value(typ)
    assert(tv.is_type())
    w.encoder.sync(pkgbits::SYNC_EXPR_TYPE)
    w.pos(typ)
    if w.encoder.bool(iface != nil and not (assert_as<&types2::Interface>(iface.underlying())).empty()) {
        w.itab(tv.type, iface)
    } else {
        w.rtype(tv.type)
        let info = w.p.typ_idx(tv.type, w.dict)
        w.encoder.bool(info.derived)
    }
}

// is_interface reports whether typ is known to be an interface type.
// If typ is a type parameter, then isInterface reports an internal
// compiler error instead.
function is_interface(typ: types2::Type) -> boolean {
    {
        let (_, ok) = try_as<&types2::TypeParam>(types2::unalias(typ))
        if ok {
            base::fatalf("%v is a type parameter", typ)
        }
    }
    let (_, ok) = try_as<&types2::Interface>(typ.underlying())
    return ok
}

// is_concrete_method reports whether typ is a concrete method. That is,
// it's a method with a receiver that isn't an interface type.
function is_concrete_method(typ: types2::Type) -> boolean {
    let (mutable sig, ok) = try_as<&types2::Signature>(typ)
    return ok and sig.recv() != nil and not is_interface(sig.recv().type())
}

// is_generic_method reports whether typ is a generic method. That is,
// it's a method with type parameters apart from those which may or
// may not appear on the receiver type.
// Note that generic methods are always concrete methods.
function is_generic_method(typ: types2::Type) -> boolean {
    let (mutable sig, ok) = try_as<&types2::Signature>(typ)
    return ok and sig.recv() != nil and sig.type_params().len() > 0
}

// Writer.op writes an Op into the bitstream.
function (mutable w: &Writer).op(op: ir::Op) {
    assert(op != 0)
    w.encoder.sync(pkgbits::SYNC_OP)
    w.encoder.len(op as integer)
}

struct TypeDeclGen {
    export type_decl: &syntax::TypeDecl,
    gen: integer,
    implicits: [&types2::TypeParam],
}

export function (self_recv: TypeDeclGen).pos() -> syntax::Pos {
    return self_recv.type_decl.pos()
}

export function (self_recv: TypeDeclGen).set_pos(pos: syntax::Pos) {
    self_recv.type_decl.set_pos(pos)
}

export function (self_recv: TypeDeclGen).string() -> string {
    return self_recv.type_decl.string()
}

struct FileImports {
    imported_embed: boolean,
    imported_unsafe: boolean,
}

// DeclCollector is a visitor type that collects compiler-needed
// information about declarations that types2 doesn't track.
// Notably, it maps declared types and functions back to their
// declaration statement, keeps track of implicit type parameters, and
// assigns unique type "generation" numbers to local defined types.
struct DeclCollector {
    pw: &PkgWriter,
    typegen: &integer,
    file: &FileImports,
    within_func: boolean,
    implicits: [&types2::TypeParam],
}

function (c: &DeclCollector).with_t_params(obj: types2::Object) -> &DeclCollector {
    let tparams = slices::concat(obj_recv_type_params(obj), obj_type_params(obj))
    if tparams.length() == 0 {
        return c
    }
    let mutable copy = *c
    copy.implicits = copy.implicits[..<copy.implicits.length()].clip()
    for tparam in tparams {
        copy.implicits = copy.implicits.appending(tparam)
    }
    return &copy
}

export function (mutable c: &DeclCollector).visit(n: syntax::Node) -> syntax::Visitor {
    let mutable pw = c.pw
    when n is type {
        &syntax::File as n => {
            pw.check_pragmas(n.pragma, ir::GO_BUILD_PRAGMA, false)
        }
        &syntax::ImportDecl as n => {
            pw.check_pragmas(n.pragma, 0, false)
            when pw.info.pkg_name_of(n).imported().path() is {
                "embed" => {
                    c.file.imported_embed = true
                }
                "unsafe" => {
                    c.file.imported_unsafe = true
                }
            }
        }
        &syntax::ConstDecl as n => {
            pw.check_pragmas(n.pragma, 0, false)
        }
        &syntax::FuncDecl as n => {
            pw.check_pragmas(n.pragma, FUNC_PRAGMAS, false)
            let obj = assert_as<&types2::Func>(pw.info.defs[n.name])
            pw.fun_decls[obj] = n
            return c.with_t_params(obj)
        }
        &syntax::TypeDecl as n => {
            let obj = assert_as<&types2::TypeName>(pw.info.defs[n.name])
            let mutable d = TypeDeclGen { type_decl: n, implicits: c.implicits }
            if n.alias {
                pw.check_pragmas(n.pragma, 0, false)
            } else {
                pw.check_pragmas(n.pragma, 0, false)
                if c.within_func {
                    *c.typegen += 1
                    d.gen = *c.typegen
                }
            }
            pw.typ_decls[obj] = d
            return c.with_t_params(obj)
        }
        &syntax::VarDecl as n => {
            pw.check_pragmas(n.pragma, 0, true)
            {
                let (p, ok) = try_as<&Pragmas>(n.pragma)
                if ok and p.embeds.length() > 0 {
                    {
                        let err = check_embed(n, c.file.imported_embed, c.within_func)
                        if err != nil {
                            pw.errorf(p.embeds[0].pos, "%s", err)
                        }
                    }
                }
            }
        }
        &syntax::BlockStmt => {
            if not c.within_func {
                let mutable copy = *c
                copy.within_func = true
                return &copy
            }
        }
    }
    return c
}

function (mutable pw: &PkgWriter).collect_decls(noders: [&Noder]) {
    let mutable typegen: integer = 0
    for p in noders {
        let mutable file = FileImports {}
        syntax::walk(p.file, &DeclCollector { pw: pw, typegen: &typegen, file: &file })
        pw.cx_pragmas = pw.cx_pragmas.extend(p.pragcxbuf)
        for l in p.linknames {
            let mutable directive = "go:linkname"
            if l.std {
                directive = "go:linknamestd"
            }
            if not file.imported_unsafe {
                pw.errorf(l.pos, "//%s only allowed in Go files that import \"unsafe\"", directive)
                continue
            }
            if strings::contains(l.remote, "[") and strings::contains(l.remote, "]") {
                pw.errorf(l.pos, "//%s reference of an instantiation is not allowed", directive)
                continue
            }
            when pw.curpkg.scope().lookup(l.local) is type {
                &types2::Func, &types2::Var as obj => {
                    {
                        let (_, ok) = pw.linknames[obj]
                        if not ok {
                            pw.linknames[obj] = struct { remote: string, std: boolean } { remote: l.remote, std: l.std }
                        } else {
                            pw.errorf(l.pos, "duplicate //%s for %s", directive, l.local)
                        }
                    }
                }
                _ => {
                    if types::allows_go_version(1, 18) {
                        pw.errorf(l.pos, "//%s must refer to declared function or variable", directive)
                    }
                }
            }
        }
    }
}

function (mutable pw: &PkgWriter).check_pragmas(p: syntax::Pragma, allowed: ir::PragmaFlag, embed_ok: boolean) {
    if p == nil {
        return
    }
    let pragma = assert_as<&Pragmas>(p)
    for pos in pragma.pos {
        if pos.flag & ~allowed != 0 {
            pw.errorf(pos.pos, "misplaced compiler directive")
        }
    }
    if not embed_ok {
        for e in pragma.embeds {
            pw.errorf(e.pos, "misplaced go:embed directive")
        }
    }
}

function (mutable w: &Writer).pkg_init(noders: [&Noder]) {
    w.encoder.len(w.p.cx_pragmas.length())
    for cx_pragma in w.p.cx_pragmas {
        w.encoder.strings(cx_pragma)
    }
    w.pkg_init_order()
    w.encoder.sync(pkgbits::SYNC_DECLS)
    for p in noders {
        for decl in p.file.decl_list {
            w.pkg_decl(decl)
        }
    }
    w.encoder.code(DECL_END)
    w.encoder.sync(pkgbits::SYNC_EOF)
}

function (mutable w: &Writer).pkg_init_order() {
    w.encoder.len(w.p.info.init_order.length())
    for init in w.p.info.init_order {
        w.encoder.len(init.lhs.length())
        for v in init.lhs {
            w.obj(v, nil)
        }
        w.expr(init.rhs)
    }
}

function (mutable w: &Writer).pkg_decl(decl: syntax::Decl) {
    {
        let decl = decl
        when decl is type {
            _ => {
                w.p.unexpected("declaration", decl)
            }
            &syntax::ImportDecl => {
            }
            &syntax::ConstDecl as decl => {
                w.encoder.code(DECL_OTHER)
                w.pkg_objs(decl.name_list...)
            }
            &syntax::FuncDecl as decl => {
                if decl.name.value == "_" {
                    break
                }
                let mutable obj = assert_as<&types2::Func>(w.p.info.defs[decl.name])
                let mutable sig = assert_as<&types2::Signature>(obj.type())
                if sig.recv_type_params() != nil or sig.type_params() != nil {
                    break
                }
                {
                    let recv = sig.recv()
                    if recv != nil {
                        w.encoder.code(DECL_METHOD)
                        w.typ(recv_base(recv))
                        w.selector(obj)
                        break
                    }
                }
                w.encoder.code(DECL_FUNC)
                w.pkg_objs(decl.name)
            }
            &syntax::TypeDecl as decl => {
                if decl.t_param_list.length() != 0 {
                    break
                }
                if decl.name.value == "_" {
                    break
                }
                let mutable name = assert_as<&types2::TypeName>(w.p.info.defs[decl.name])
                {
                    let (mutable iface, ok) = try_as<&types2::Interface>(name.type().underlying())
                    if ok and not iface.is_method_set() {
                        break
                    }
                }
                w.encoder.code(DECL_OTHER)
                w.pkg_objs(decl.name)
            }
            &syntax::VarDecl as decl => {
                w.encoder.code(DECL_VAR)
                w.pkg_objs(decl.name_list...)
                let mutable embeds: [PragmaEmbed] = nil
                {
                    let (p, ok) = try_as<&Pragmas>(decl.pragma)
                    if ok {
                        embeds = p.embeds
                    }
                }
                w.encoder.len(embeds.length())
                for embed in embeds {
                    w.pos(embed.pos)
                    w.encoder.strings(embed.patterns)
                }
            }
        }
    }
}

function (mutable w: &Writer).pkg_objs(names: [&syntax::Name]...) {
    w.encoder.sync(pkgbits::SYNC_DECL_NAMES)
    w.encoder.len(names.length())
    for name in names {
        let (obj, ok) = w.p.info.defs[name]
        assert(ok)
        w.encoder.sync(pkgbits::SYNC_DECL_NAME)
        w.obj(obj, nil)
    }
}

// PkgWriter.static_bool analyzes a boolean expression and reports whether it's
// always true (positive result), always false (negative result), or
// unknown (zero).
// It also simplifies the expression while preserving semantics, if
// possible.
function (mutable pw: &PkgWriter).static_bool(mutable ep: &syntax::Expr) -> integer {
    {
        let val = pw.type_and_value(*ep).value
        if val != nil {
            if constant::bool_val(val) {
                return +1
            } else {
                return -1
            }
        }
    }
    {
        let (mutable e, ok) = try_as<&syntax::Operation>(*ep)
        if ok {
            when e.op is {
                syntax::NOT => {
                    return pw.static_bool(&e.x)
                }
                syntax::AND_AND => {
                    let x = pw.static_bool(&e.x)
                    if x < 0 {
                        *ep = e.x
                        return x
                    }
                    let y = pw.static_bool(&e.y)
                    if x > 0 or y < 0 {
                        if pw.type_and_value(e.x).value != nil {
                            *ep = e.y
                        }
                        return y
                    }
                }
                syntax::OR_OR => {
                    let x = pw.static_bool(&e.x)
                    if x > 0 {
                        *ep = e.x
                        return x
                    }
                    let y = pw.static_bool(&e.y)
                    if x < 0 or y > 0 {
                        if pw.type_and_value(e.x).value != nil {
                            *ep = e.y
                        }
                        return y
                    }
                }
            }
        }
    }
    return 0
}

// PkgWriter.has_implicit_type_params reports whether obj is a defined type with
// implicit type parameters (e.g., declared within a generic function
// or method).
function (pw: &PkgWriter).has_implicit_type_params(mutable obj: &types2::TypeName) -> boolean {
    if obj.pkg() == pw.curpkg {
        let (decl, ok) = pw.typ_decls[obj]
        assert(ok)
        if decl.implicits.length() != 0 {
            return true
        }
    }
    return false
}

// is_defined_type reports whether obj is a defined type.
function is_defined_type(obj: types2::Object) -> boolean {
    {
        let (mutable obj, ok) = try_as<&types2::TypeName>(obj)
        if ok {
            return not obj.is_alias()
        }
    }
    return false
}

// is_global reports whether obj was declared at package scope.
// Caveat: blank objects are not declared.
function is_global(obj: types2::Object) -> boolean {
    return obj.parent() == obj.pkg().scope()
}

// lookup_obj returns the object that expr refers to, if any. If expr
// is an explicit instantiation of a generic object, then the instance
// object is returned as well.
function lookup_obj(mutable p: &PkgWriter, mutable expr: syntax::Expr) -> (types2::Object, types2::Instance) {
    let mutable obj: types2::Object = nil
    let mutable inst = types2::Instance {}
    {
        let (index, ok) = try_as<&syntax::IndexExpr>(expr)
        if ok {
            let args = syntax::unpack_list_expr(index.index)
            if args.length() == 1 {
                let tv = p.type_and_value(args[0])
                if tv.is_value() {
                    return (obj, inst)
                }
            }
            expr = index.x
        }
    }
    {
        let (sel, ok) = try_as<&syntax::SelectorExpr>(expr)
        if ok {
            if not is_pkg_qual(p.info, sel) {
                return (obj, inst)
            }
            expr = sel.sel
        }
    }
    {
        let (name, ok) = try_as<&syntax::Name>(expr)
        if ok {
            obj = p.info.uses[name]
            inst = p.info.instances[name]
        }
    }
    return (obj, inst)
}

// is_pkg_qual reports whether the given selector expression is a
// package-qualified identifier.
function is_pkg_qual(info: &types2::Info, sel: &syntax::SelectorExpr) -> boolean {
    {
        let (name, ok) = try_as<&syntax::Name>(sel.x)
        if ok {
            let (_, is_pkg_name) = try_as<&types2::PkgName>(info.uses[name])
            return is_pkg_name
        }
    }
    return false
}

// is_nil reports whether expr is a (possibly parenthesized) reference
// to the predeclared nil value.
function is_nil(mutable p: &PkgWriter, expr: syntax::Expr) -> boolean {
    let tv = p.type_and_value(expr)
    return tv.is_nil()
}

// PkgWriter.is_builtin reports whether expr is a (possibly parenthesized)
// referenced to the specified built-in function.
function (mutable pw: &PkgWriter).is_builtin(expr: syntax::Expr, builtin: string) -> boolean {
    {
        let (name, ok) = try_as<&syntax::Name>(syntax::unparen(expr))
        if ok and name.value == builtin {
            return pw.type_and_value(name).is_builtin()
        }
    }
    return false
}

// recv_base returns the base type for the given receiver parameter.
function recv_base(mutable recv: &types2::Var) -> &types2::Named {
    let mutable typ = types2::unalias(recv.type())
    {
        let (mutable ptr, ok) = try_as<&types2::Pointer>(typ)
        if ok {
            typ = types2::unalias(ptr.elem())
        }
    }
    return assert_as<&types2::Named>(typ)
}

// names_as_expr returns a list of names as a syntax.Expr.
function names_as_expr(names: [&syntax::Name]) -> syntax::Expr {
    if names.length() == 1 {
        return names[0]
    }
    let mutable exprs = ([syntax::Expr])::with_length(names.length())
    for (i, name) in names {
        exprs[i] = name
    }
    return &syntax::ListExpr { elem_list: exprs }
}

// field_index returns the index of the struct field named by key.
function field_index(info: &types2::Info, mutable str: &types2::Struct, mutable key: &syntax::Name) -> integer {
    let field = assert_as<&types2::Var>(info.uses[key])
    {
        let mutable i = 0
        while i < str.num_fields() {
            if str.field(i) == field {
                return i
            }
            i += 1
        }
    }
    panic(fmt::sprintf("%s: %v is not a field of %v", key.pos(), field, str))
}

// obj_recv_type_params returns the receiver type parameters on the given object.
function obj_recv_type_params(obj: types2::Object) -> [&types2::TypeParam] {
    {
        let (mutable f, ok) = try_as<&types2::Func>(obj)
        if ok {
            return as_type_param_slice(f.signature().recv_type_params())
        }
    }
    return nil
}

// obj_type_params returns the type parameters on the given object.
function obj_type_params(obj: types2::Object) -> [&types2::TypeParam] {
    when obj is type {
        &types2::Func as t => {
            return as_type_param_slice(t.signature().type_params())
        }
        &types2::TypeName => {
            when obj.type() is type {
                &types2::Named as t => {
                    return as_type_param_slice(t.type_params())
                }
                &types2::Alias as t => {
                    return as_type_param_slice(t.type_params())
                }
            }
        }
    }
    return nil
}

// as_type_param_slice unpacks a types2.TypeParamList to a []types2.TypeParam
function as_type_param_slice(mutable l: &types2::TypeParamList) -> [&types2::TypeParam] {
    if l.len() == 0 {
        return nil
    }
    let mutable s = ([&types2::TypeParam])::with_length(l.len())
    for i in 0..<l.len() {
        s[i] = l.at(i)
    }
    return s
}

// split_named decomposes a use of a defined type into its original
// type definition and the type arguments used to instantiate it.
function split_named(mutable typ: &types2::Named) -> (&types2::TypeName, [types2::Type]) {
    base::assertf(typ.type_params().len() == typ.type_args().len(), "use of uninstantiated type: %v", typ)
    let mutable orig = typ.origin()
    base::assertf(orig.type_args() == nil, "origin %v of %v has type arguments", orig, typ)
    base::assertf(typ.obj() == orig.obj(), "%v has object %v, but %v has object %v", typ, typ.obj(), orig, orig.obj())
    return (typ.obj(), as_type_slice(typ.type_args()))
}

// split_alias is like splitNamed, but for an alias type.
function split_alias(mutable typ: &types2::Alias) -> (&types2::TypeName, [types2::Type]) {
    let mutable orig = typ.origin()
    base::assertf(typ.obj() == orig.obj(), "alias type %v has object %v, but %v has object %v", typ, typ.obj(), orig, orig.obj())
    return (typ.obj(), as_type_slice(typ.type_args()))
}

// as_type_slice unpacks a types2.TypeList to a []types2.Type
function as_type_slice(mutable l: &types2::TypeList) -> [types2::Type] {
    if l.len() == 0 {
        return nil
    }
    let mutable s = ([types2::Type])::with_length(l.len())
    for i in 0..<l.len() {
        s[i] = l.at(i)
    }
    return s
}

function as_pragma_flag(p: syntax::Pragma) -> ir::PragmaFlag {
    if p == nil {
        return 0
    }
    return (assert_as<&Pragmas>(p)).flag
}

function as_wasm_import(p: syntax::Pragma) -> &WasmImport {
    if p == nil {
        return nil
    }
    return (assert_as<&Pragmas>(p)).wasm_import
}

function as_wasm_export(p: syntax::Pragma) -> &WasmExport {
    if p == nil {
        return nil
    }
    return (assert_as<&Pragmas>(p)).wasm_export
}

// is_ptr_to reports whether from is the type *to.
function is_ptr_to(from: types2::Type, to: types2::Type) -> boolean {
    let (mutable ptr, ok) = try_as<&types2::Pointer>(types2::unalias(from))
    return ok and types2::identical(ptr.elem(), to)
}

// has_fallthrough reports whether stmts ends in a fallthrough
// statement.
function has_fallthrough(stmts: [syntax::Stmt]) -> boolean {
    let mutable stmt = last_non_empty_stmt(stmts)
    loop {
        let (ls, ok) = try_as<&syntax::LabeledStmt>(stmt)
        if not ok {
            break
        }
        stmt = ls.stmt
    }
    let (last, ok) = try_as<&syntax::BranchStmt>(stmt)
    return ok and last.tok == syntax::FALLTHROUGH
}

// last_non_empty_stmt returns the last non-empty statement in list, if
// any.
function last_non_empty_stmt(stmts: [syntax::Stmt]) -> syntax::Stmt {
    {
        let mutable i = stmts.length() - 1
        while i >= 0 {
            let stmt = stmts[i]
            {
                let (_, ok) = try_as<&syntax::EmptyStmt>(stmt)
                if not ok {
                    return stmt
                }
            }
            i -= 1
        }
    }
    return nil
}

// PkgWriter.terminates reports whether stmt terminates normal control flow
// (i.e., does not merely advance to the following statement).
function (mutable pw: &PkgWriter).terminates(stmt: syntax::Stmt) -> boolean {
    when stmt is type {
        &syntax::BranchStmt as stmt => {
            if stmt.tok == syntax::GOTO {
                return true
            }
        }
        &syntax::ReturnStmt => {
            return true
        }
        &syntax::ExprStmt as stmt => {
            {
                let (call, ok) = try_as<&syntax::CallExpr>(syntax::unparen(stmt.x))
                if ok {
                    if pw.is_builtin(call.fun, "panic") {
                        return true
                    }
                }
            }
        }
        &syntax::IfStmt as stmt => {
            let cond = pw.static_bool(&stmt.cond)
            return (cond < 0 or pw.terminates(stmt.then)) and (cond > 0 or pw.terminates(stmt.else))
        }
        &syntax::BlockStmt as stmt => {
            return pw.terminates(last_non_empty_stmt(stmt.list))
        }
    }
    return false
}
