// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module gcimporter

import cmp
import x.token
import x.types
import internal.pkgbits
import slices
import strings
import unsafe as _
import x.constant as constant

// A pkgReader holds the shared state for reading a unified IR package
// description.
struct PkgReader {
    export pkg_decoder: pkgbits::PkgDecoder,
    fake: FakeFileSet,
    ctxt: &types::Context,
    imports: {string: &types::Package},
    pos_bases: [string],
    pkgs: [&types::Package],
    typs: [types::Type],
    later_fns: [() -> unit],
    ifaces: [&types::Interface],
}
export function (self_recv_1: &PkgReader).abs_idx(k: pkgbits::SectionKind, idx: pkgbits::RelElemIdx) -> integer {
    return self_recv_1.pkg_decoder.abs_idx(k, idx)
}


export function (self_recv_1: &PkgReader).data_idx(k: pkgbits::SectionKind, idx: pkgbits::RelElemIdx) -> string {
    return self_recv_1.pkg_decoder.data_idx(k, idx)
}

export function (self_recv_1: &PkgReader).fingerprint() -> [byte; 8] {
    return self_recv_1.pkg_decoder.fingerprint()
}

export function (self_recv_1: &PkgReader).new_decoder(k: pkgbits::SectionKind, idx: pkgbits::RelElemIdx, marker: pkgbits::SyncMarker) -> pkgbits::Decoder {
    return self_recv_1.pkg_decoder.new_decoder(k, idx, marker)
}

export function (self_recv_1: &PkgReader).new_decoder_raw(k: pkgbits::SectionKind, idx: pkgbits::RelElemIdx) -> pkgbits::Decoder {
    return self_recv_1.pkg_decoder.new_decoder_raw(k, idx)
}

export function (self_recv_1: &PkgReader).num_elems(k: pkgbits::SectionKind) -> integer {
    return self_recv_1.pkg_decoder.num_elems(k)
}

export function (self_recv_1: &PkgReader).peek_obj(idx: pkgbits::RelElemIdx) -> (string, string, pkgbits::CodeObj) {
    return self_recv_1.pkg_decoder.peek_obj(idx)
}

export function (self_recv_1: &PkgReader).peek_obj_exported(idx: pkgbits::RelElemIdx) -> (string, string, pkgbits::CodeObj, boolean) {
    return self_recv_1.pkg_decoder.peek_obj_exported(idx)
}

export function (self_recv_1: &PkgReader).peek_pkg_path(idx: pkgbits::RelElemIdx) -> string {
    return self_recv_1.pkg_decoder.peek_pkg_path(idx)
}

export function (self_recv_1: &PkgReader).pkg_path() -> string {
    return self_recv_1.pkg_decoder.pkg_path()
}

export function (self_recv_1: &PkgReader).retire_decoder(d: &pkgbits::Decoder) {
    self_recv_1.pkg_decoder.retire_decoder(d)
}

export function (self_recv_1: &PkgReader).string_idx(idx: pkgbits::RelElemIdx) -> string {
    return self_recv_1.pkg_decoder.string_idx(idx)
}

export function (self_recv_1: &PkgReader).sync_markers() -> boolean {
    return self_recv_1.pkg_decoder.sync_markers()
}

export function (self_recv_1: &PkgReader).temp_decoder(k: pkgbits::SectionKind, idx: pkgbits::RelElemIdx, marker: pkgbits::SyncMarker) -> pkgbits::Decoder {
    return self_recv_1.pkg_decoder.temp_decoder(k, idx, marker)
}

export function (self_recv_1: &PkgReader).temp_decoder_raw(k: pkgbits::SectionKind, idx: pkgbits::RelElemIdx) -> pkgbits::Decoder {
    return self_recv_1.pkg_decoder.temp_decoder_raw(k, idx)
}

export function (self_recv_1: &PkgReader).total_elems() -> integer {
    return self_recv_1.pkg_decoder.total_elems()
}


// later adds a function to be invoked at the end of import reading.
function (pr: &PkgReader).later(fn: () -> unit) {
    pr.later_fns = pr.later_fns.appending(fn)
}

//x:linkname read_unified_package go/internal/gcimporter.readUnifiedPackage
// readUnifiedPackage reads a package description from the given
// unified IR export data decoder.
function read_unified_package(fset: &token::FileSet, ctxt: &types::Context, imports: {string: &types::Package}, input: pkgbits::PkgDecoder) -> &types::Package {
    let pr = PkgReader { pkg_decoder: input, fake: FakeFileSet { fset: fset, files: ({string: &FileInfo})::new() }, ctxt: ctxt, imports: imports, pos_bases: ([string])::with_length(input.num_elems(pkgbits::SECTION_POS_BASE)), pkgs: ([&types::Package])::with_length(input.num_elems(pkgbits::SECTION_PKG)), typs: ([types::Type])::with_length(input.num_elems(pkgbits::SECTION_TYPE)) }
    defer pr.fake.set_lines()
    let r = pr.new_reader(pkgbits::SECTION_META, pkgbits::PUBLIC_ROOT_IDX, pkgbits::SYNC_PUBLIC)
    let pkg = r.pkg()
    if r.version().has(pkgbits::HAS_INIT) {
        r.bool()
    }
    {
        let (mutable i, n) = (0, r.len())
        while i < n {
            r.sync(pkgbits::SYNC_OBJECT)
            if r.version().has(pkgbits::DERIVED_FUNC_INSTANCE) {
                assert(not r.bool())
            }
            r.p.obj_idx(r.reloc(pkgbits::SECTION_OBJ))
            assert(r.len() == 0)
            i += 1
        }
    }
    r.sync(pkgbits::SYNC_EOF)
    for fn in pr.later_fns {
        fn()
    }
    for iface in pr.ifaces {
        iface.complete()
    }
    let mutable imps: [&types::Package] = nil
    for imp in pr.pkgs {
        if (imp != nil) and (imp != pkg) {
            imps = imps.appending(imp)
        }
    }
    slices::sort_func(imps, function(a: &types::Package, b: &types::Package) -> integer {
        return strings::compare(a.path(), b.path())
    })
    pkg.set_imports(imps)
    pkg.mark_complete()
    return pkg
}

// A reader holds the state for reading a single unified IR element
// within a package.
struct Reader {
    export decoder: pkgbits::Decoder,
    p: &PkgReader,
    dict: &ReaderDict,
}
export function (self_recv_1: &Reader).bool() -> boolean {
    return self_recv_1.decoder.bool()
}


export function (self_recv_1: &Reader).code(mark: pkgbits::SyncMarker) -> integer {
    return self_recv_1.decoder.code(mark)
}

export function (self_recv_1: &Reader).int() -> integer {
    return self_recv_1.decoder.int()
}

export function (self_recv_1: &Reader).int64() -> int64 {
    return self_recv_1.decoder.int64()
}

export function (self_recv_1: &Reader).len() -> integer {
    return self_recv_1.decoder.len()
}

export function (self_recv_1: &Reader).reloc(k: pkgbits::SectionKind) -> pkgbits::RelElemIdx {
    return self_recv_1.decoder.reloc(k)
}

export function (self_recv_1: &Reader).string() -> string {
    return self_recv_1.decoder.string()
}

export function (self_recv_1: &Reader).strings() -> [string] {
    return self_recv_1.decoder.strings()
}

export function (self_recv_1: &Reader).sync(m_want: pkgbits::SyncMarker) {
    self_recv_1.decoder.sync(m_want)
}

export function (self_recv_1: &Reader).uint() -> uint {
    return self_recv_1.decoder.uint()
}

export function (self_recv_1: &Reader).uint64() -> uint64 {
    return self_recv_1.decoder.uint64()
}

export function (self_recv_1: &Reader).value() -> constant::Value {
    return self_recv_1.decoder.value()
}

export function (self_recv_1: &Reader).version() -> pkgbits::Version {
    return self_recv_1.decoder.version()
}


// A readerDict holds the state for type parameters that parameterize
// the current unified IR element.
struct ReaderDict {
    rtbounds: [TypeInfo],
    rtparams: [&types::TypeParam],
    tbounds: [TypeInfo],
    tparams: [&types::TypeParam],
    derived: [DerivedInfo],
    derived_types: [types::Type],
}

function (pr: &PkgReader).new_reader(k: pkgbits::SectionKind, idx: pkgbits::Index, marker: pkgbits::SyncMarker) -> &Reader {
    return &Reader { decoder: pr.new_decoder(k, idx, marker), p: pr }
}

function (pr: &PkgReader).temp_reader(k: pkgbits::SectionKind, idx: pkgbits::Index, marker: pkgbits::SyncMarker) -> &Reader {
    return &Reader { decoder: pr.temp_decoder(k, idx, marker), p: pr }
}

function (pr: &PkgReader).retire_reader(r: &Reader) {
    pr.retire_decoder(&r.decoder)
}

function (r: &Reader).pos() -> token::Pos {
    r.sync(pkgbits::SYNC_POS)
    if not r.bool() {
        return token::NO_POS
    }
    let pos_base = r.pos_base()
    let line = r.uint()
    let col = r.uint()
    return r.p.fake.pos(pos_base, (line as integer), (col as integer))
}

function (r: &Reader).pos_base() -> string {
    return r.p.pos_base_idx(r.reloc(pkgbits::SECTION_POS_BASE))
}

function (pr: &PkgReader).pos_base_idx(idx: pkgbits::Index) -> string {
    {
        let b = pr.pos_bases[idx]
        if b != "" {
            return b
        }
    }
    let mutable filename: string = ""
    {
        let r = pr.temp_reader(pkgbits::SECTION_POS_BASE, idx, pkgbits::SYNC_POS_BASE)
        filename = r.string()
        if r.bool() {
        } else {
            let pos = r.pos()
            let line = r.uint()
            let col = r.uint()
            (_, _, _) = (pos, line, col)
        }
        pr.retire_reader(r)
    }
    let b_inner = filename
    pr.pos_bases[idx] = b_inner
    return b_inner
}

function (r: &Reader).pkg() -> &types::Package {
    r.sync(pkgbits::SYNC_PKG)
    return r.p.pkg_idx(r.reloc(pkgbits::SECTION_PKG))
}

function (pr: &PkgReader).pkg_idx(idx: pkgbits::Index) -> &types::Package {
    {
        let pkg = pr.pkgs[idx]
        if pkg != nil {
            return pkg
        }
    }
    let pkg_inner = pr.new_reader(pkgbits::SECTION_PKG, idx, pkgbits::SYNC_PKG_DEF).do_pkg()
    pr.pkgs[idx] = pkg_inner
    return pkg_inner
}

function (r: &Reader).do_pkg() -> &types::Package {
    let mutable path = r.string()
    when path is {
        "" => {
            path = r.p.pkg_path()
        }
        "builtin" => {
            return nil
        }
        "unsafe" => {
            return types::unsafe
        }
    }
    {
        let pkg = r.p.imports[path]
        if pkg != nil {
            return pkg
        }
    }
    let name = r.string()
    let pkg_inner = types::new_package(path, name)
    r.p.imports[path] = pkg_inner
    return pkg_inner
}

function (r: &Reader).typ() -> types::Type {
    return r.p.typ_idx(r.typ_info(), r.dict)
}

function (r: &Reader).typ_info() -> TypeInfo {
    r.sync(pkgbits::SYNC_TYPE)
    if r.bool() {
        return TypeInfo { idx: (r.len() as pkgbits::Index), derived: true }
    }
    return TypeInfo { idx: r.reloc(pkgbits::SECTION_TYPE), derived: false }
}

function (pr: &PkgReader).typ_idx(info: TypeInfo, dict: &ReaderDict) -> types::Type {
    let mutable idx = info.idx
    let mutable where: &types::Type = nil
    if info.derived {
        where = &dict.derived_types[idx]
        idx = dict.derived[idx].idx
    } else {
        where = &pr.typs[idx]
    }
    {
        let mutable typ = *where
        if typ != nil {
            return typ
        }
    }
    let mutable typ_inner: types::Type = nil
    {
        let r = pr.temp_reader(pkgbits::SECTION_TYPE, idx, pkgbits::SYNC_TYPE_IDX)
        r.dict = dict
        typ_inner = r.do_typ()
        assert(typ_inner != nil)
        pr.retire_reader(r)
    }
    {
        let prev = *where
        if prev != nil {
            return prev
        }
    }
    *where = typ_inner
    return typ_inner
}

function (r: &Reader).do_typ() -> types::Type {
    {
        let tag = (r.code(pkgbits::SYNC_TYPE) as pkgbits::CodeType)
        when tag is {
            _ => {
                errorf("unhandled type tag: %v", tag)
                panic("unreachable")
            }
            pkgbits::TYPE_BASIC => {
                return types::typ[r.len()]
            }
            pkgbits::TYPE_NAMED => {
                let (obj, targs) = r.obj()
                let name = assert_as<&types::TypeName>(obj)
                if targs.length() != 0 {
                    let (t, _) = types::instantiate(r.p.ctxt, name.type(), targs, false)
                    return t
                }
                return name.type()
            }
            pkgbits::TYPE_TYPE_PARAM => {
                let n = r.len()
                if n < r.dict.rtbounds.length() {
                    return r.dict.rtparams[n]
                }
                return r.dict.tparams[n - r.dict.rtbounds.length()]
            }
            pkgbits::TYPE_ARRAY => {
                let len_inner = (r.uint64() as int64)
                return types::new_array(r.typ(), len_inner)
            }
            pkgbits::TYPE_CHAN => {
                let dir = (r.len() as types::ChanDir)
                return types::new_chan(dir, r.typ())
            }
            pkgbits::TYPE_MAP => {
                return types::new_map(r.typ(), r.typ())
            }
            pkgbits::TYPE_POINTER => {
                return types::new_pointer(r.typ())
            }
            pkgbits::TYPE_SIGNATURE => {
                return r.signature(nil, nil, nil)
            }
            pkgbits::TYPE_SLICE => {
                return types::new_slice(r.typ())
            }
            pkgbits::TYPE_STRUCT => {
                return r.struct_type()
            }
            pkgbits::TYPE_INTERFACE => {
                return r.interface_type()
            }
            pkgbits::TYPE_UNION => {
                return r.union_type()
            }
        }
    }
}

function (r: &Reader).struct_type() -> &types::Struct {
    let fields = ([&types::Var])::with_length(r.len())
    let mutable tags: [string] = nil
    for i in 0..<fields.length() {
        let pos = r.pos()
        let (pkg, name, exported) = r.selector()
        let ftyp = r.typ()
        let tag = r.string()
        let embedded = r.bool()
        let fld = types::new_field(pos, pkg, name, ftyp, embedded)
        types::set_object_exported(fld, exported)
        fields[i] = fld
        if tag != "" {
            while tags.length() < i {
                tags = tags.appending("")
            }
            tags = tags.appending(tag)
        }
    }
    return types::new_struct(fields, tags)
}

function (r: &Reader).union_type() -> &types::Union {
    let terms = ([&types::Term])::with_length(r.len())
    for i in 0..<terms.length() {
        terms[i] = types::new_term(r.bool(), r.typ())
    }
    return types::new_union(terms)
}

function (r: &Reader).interface_type() -> &types::Interface {
    let methods = ([&types::Func])::with_length(r.len())
    let embeddeds = ([types::Type])::with_length(r.len())
    let implicit = (methods.length() == 0) and (embeddeds.length() == 1) and r.bool()
    for i in 0..<methods.length() {
        let pos = r.pos()
        let (pkg, name, exported) = r.selector()
        let mtyp = r.signature(nil, nil, nil)
        let fn = types::new_func(pos, pkg, name, mtyp)
        types::set_object_exported(fn, exported)
        methods[i] = fn
    }
    for i_inner in 0..<embeddeds.length() {
        embeddeds[i_inner] = r.typ()
    }
    let iface = types::new_interface_type(methods, embeddeds)
    if implicit {
        iface.mark_implicit()
    }
    r.p.ifaces = r.p.ifaces.appending(iface)
    return iface
}

function (r: &Reader).signature(recv: &types::Var, rtparams: [&types::TypeParam], tparams: [&types::TypeParam]) -> &types::Signature {
    r.sync(pkgbits::SYNC_SIGNATURE)
    let params = r.params(types::PARAM_VAR)
    let results = r.params(types::RESULT_VAR)
    let variadic = r.bool()
    return types::new_signature_type(recv, rtparams, tparams, params, results, variadic)
}

function (r: &Reader).params(kind: types::VarKind) -> &types::Tuple {
    r.sync(pkgbits::SYNC_PARAMS)
    let params = ([&types::Var])::with_length(r.len())
    for i in 0..<params.length() {
        params[i] = r.param(kind)
    }
    return types::new_tuple(params...)
}

function (r: &Reader).param(kind: types::VarKind) -> &types::Var {
    r.sync(pkgbits::SYNC_PARAM)
    let pos = r.pos()
    let (pkg, name) = r.local_ident()
    let typ = r.typ()
    let param = types::new_param(pos, pkg, name, typ)
    param.set_kind(kind)
    return param
}

function (r: &Reader).obj() -> (types::Object, [types::Type]) {
    r.sync(pkgbits::SYNC_OBJECT)
    if r.version().has(pkgbits::DERIVED_FUNC_INSTANCE) {
        assert(not r.bool())
    }
    let (pkg, name) = r.p.obj_idx(r.reloc(pkgbits::SECTION_OBJ))
    let obj = pkg_scope(pkg).lookup(name)
    let targs = ([types::Type])::with_length(r.len())
    for i in 0..<targs.length() {
        targs[i] = r.typ()
    }
    return (obj, targs)
}

function (pr: &PkgReader).obj_idx(idx: pkgbits::Index) -> (&types::Package, string) {
    let mutable obj_pkg: &types::Package = nil
    let mutable obj_name: string = ""
    let mutable tag: pkgbits::CodeObj = 0
    let mutable obj_exported = false
    let mutable has_obj_exported = false
    {
        let rname = pr.temp_reader(pkgbits::SECTION_NAME, idx, pkgbits::SYNC_OBJECT1)
        (obj_pkg, obj_name) = rname.qualified_ident()
        assert(obj_name != "")
        tag = (rname.code(pkgbits::SYNC_CODE_OBJ) as pkgbits::CodeObj)
        if rname.version().has(pkgbits::EXPLICIT_EXPORT) {
            obj_exported = rname.bool()
            has_obj_exported = true
        }
        pr.retire_reader(rname)
    }
    if tag == pkgbits::OBJ_STUB {
        assert((obj_pkg == nil) or (obj_pkg == types::unsafe))
        return (obj_pkg, obj_name)
    }
    {
        let (_, suffix) = split_vargen_suffix(obj_name)
        if suffix != "" {
            return (obj_pkg, obj_name)
        }
    }
    if strings::contains(obj_name, ".") {
        return (obj_pkg, obj_name)
    }
    if obj_pkg.scope().lookup(obj_name) == nil {
        let dict = pr.obj_dict_idx(idx)
        let r = pr.new_reader(pkgbits::SECTION_OBJ, idx, pkgbits::SYNC_OBJECT1)
        r.dict = dict
        let declare = function(obj: types::Object) {
            if has_obj_exported {
                types::set_object_exported(obj, obj_exported)
            }
            obj_pkg.scope().insert(obj)
        }
        when tag is {
            _ => {
                panic("weird")
            }
            pkgbits::OBJ_ALIAS => {
                let pos = r.pos()
                let mutable tparams: [&types::TypeParam] = nil
                if r.version().has(pkgbits::ALIAS_TYPE_PARAM_NAMES) {
                    tparams = r.type_param_names(false)
                }
                let typ = r.typ()
                declare(new_alias_type_name(pos, obj_pkg, obj_name, typ, tparams))
            }
            pkgbits::OBJ_CONST => {
                let pos_inner = r.pos()
                let typ_inner = r.typ()
                let val = r.value()
                declare(types::new_const(pos_inner, obj_pkg, obj_name, typ_inner, val))
            }
            pkgbits::OBJ_FUNC => {
                let pos_inner_2 = r.pos()
                if r.version().has(pkgbits::GENERIC_METHODS) {
                    assert(not r.bool())
                }
                let mutable tparams_inner = r.type_param_names(false)
                let sig = r.signature(nil, nil, tparams_inner)
                declare(types::new_func(pos_inner_2, obj_pkg, obj_name, sig))
            }
            pkgbits::OBJ_TYPE => {
                let pos_inner_3 = r.pos()
                let obj_inner = types::new_type_name(pos_inner_3, obj_pkg, obj_name, nil)
                let named = types::new_named(obj_inner, nil, nil)
                declare(obj_inner)
                named.set_type_params(r.type_param_names(false))
                let mutable underlying = r.typ().underlying()
                {
                    let (iface, ok) = try_as<&types::Interface>(underlying)
                    if ok and (iface.num_explicit_methods() != 0) {
                        let mutable methods = ([&types::Func])::with_length(iface.num_explicit_methods())
                        for i in 0..<methods.length() {
                            let fn = iface.explicit_method(i)
                            let sig_inner = fn.signature()
                            let recv = types::new_var(fn.pos(), fn.pkg(), "", named)
                            recv.set_kind(types::RECV_VAR)
                            let m = types::new_func(fn.pos(), fn.pkg(), fn.name(), types::new_signature(recv, sig_inner.params(), sig_inner.results(), sig_inner.variadic()))
                            types::set_object_exported(m, fn.exported())
                            methods[i] = m
                        }
                        let embeds = ([types::Type])::with_length(iface.num_embeddeds())
                        for i_inner in 0..<embeds.length() {
                            embeds[i_inner] = iface.embedded_type(i_inner)
                        }
                        let new_iface = types::new_interface_type(methods, embeds)
                        r.p.ifaces = r.p.ifaces.appending(new_iface)
                        underlying = new_iface
                    }
                }
                named.set_underlying(underlying)
                if r.version().has(pkgbits::GENERIC_METHODS) {
                    struct IndexedMethod {
                        index: integer,
                        fn: &types::Func,
                    }
                    let mutable methods_inner: [IndexedMethod] = nil
                    for _ in 0..<r.len() {
                        let (idx_inner, m) = r.method()
                        methods_inner = methods_inner.appending(IndexedMethod { index: idx_inner, fn: m })
                    }
                    for _ in 0..<r.len() {
                        let idx_inner_2 = r.reloc(pkgbits::SECTION_OBJ)
                        let r_inner = pr.temp_reader(pkgbits::SECTION_OBJ, idx_inner_2, pkgbits::SYNC_OBJECT1)
                        r_inner.dict = pr.obj_dict_idx(idx_inner_2)
                        let pos_inner_4 = r_inner.pos()
                        assert(r_inner.bool())
                        let (pkg, name, exported) = r_inner.selector()
                        let rtparams = r_inner.type_param_names(true)
                        let recv_inner = r_inner.param(types::RECV_VAR)
                        let mutable method_idx = -1
                        if r_inner.version().has(pkgbits::PRESERVE_METHOD_ORDER) {
                            method_idx = r_inner.len()
                        }
                        let mutable tparams_inner_2 = r_inner.type_param_names(false)
                        let sig_inner_2 = r_inner.signature(recv_inner, rtparams, tparams_inner_2)
                        pr.retire_reader(r_inner)
                        let fn = types::new_func(pos_inner_4, pkg, name, sig_inner_2)
                        types::set_object_exported(fn, exported)
                        methods_inner = methods_inner.appending(IndexedMethod { index: method_idx, fn: fn })
                    }
                    if r.version().has(pkgbits::PRESERVE_METHOD_ORDER) {
                        slices::sort_func(methods_inner, function(a: IndexedMethod, b: IndexedMethod) -> integer {
                            return cmp::compare(a.index, b.index)
                        })
                    }
                    for m_inner in methods_inner {
                        named.add_method(m_inner.fn)
                    }
                } else {
                    for _ in 0..<r.len() {
                        let (_, m_inner_2) = r.method()
                        named.add_method(m_inner_2)
                    }
                }
            }
            pkgbits::OBJ_VAR => {
                let pos_inner_5 = r.pos()
                let typ_inner_2 = r.typ()
                declare(types::new_var(pos_inner_5, obj_pkg, obj_name, typ_inner_2))
            }
        }
    }
    return (obj_pkg, obj_name)
}

function (pr: &PkgReader).obj_dict_idx(idx: pkgbits::Index) -> &ReaderDict {
    let dict: ReaderDict = ReaderDict {}
    {
        let r = pr.temp_reader(pkgbits::SECTION_OBJ_DICT, idx, pkgbits::SYNC_OBJECT1)
        {
            let implicits = r.len()
            if implicits != 0 {
                errorf("unexpected object with %v implicit type parameter(s)", implicits)
            }
        }
        let mutable nreceivers = 0
        if r.version().has(pkgbits::GENERIC_METHODS) {
            nreceivers = r.len()
        }
        let nexplicits = r.len()
        dict.rtbounds = ([TypeInfo])::with_length(nreceivers)
        for i in 0..<dict.rtbounds.length() {
            dict.rtbounds[i] = r.typ_info()
        }
        dict.tbounds = ([TypeInfo])::with_length(nexplicits)
        for i_inner in 0..<dict.tbounds.length() {
            dict.tbounds[i_inner] = r.typ_info()
        }
        dict.derived = ([DerivedInfo])::with_length(r.len())
        dict.derived_types = ([types::Type])::with_length(dict.derived.length())
        for i_inner_2 in 0..<dict.derived.length() {
            dict.derived[i_inner_2] = DerivedInfo { idx: r.reloc(pkgbits::SECTION_TYPE) }
            if r.version().has(pkgbits::DERIVED_INFO_NEEDED) {
                assert(not r.bool())
            }
        }
        pr.retire_reader(r)
    }
    return &dict
}

function (r: &Reader).type_param_names(is_gen_meth: boolean) -> [&types::TypeParam] {
    r.sync(pkgbits::SYNC_TYPE_PARAM_NAMES)
    let mutable in: [TypeInfo] = nil
    let mutable out: &[&types::TypeParam] = nil
    if is_gen_meth {
        in = r.dict.rtbounds
        out = &r.dict.rtparams
    } else {
        in = r.dict.tbounds
        out = &r.dict.tparams
    }
    if in.length() == 0 {
        return nil
    }
    let tparams = ([&types::TypeParam])::with_length(in.length())
    *out = tparams
    for i in 0..<in.length() {
        let pos = r.pos()
        let (pkg, name) = r.local_ident()
        let tname = types::new_type_name(pos, pkg, name, nil)
        tparams[i] = types::new_type_param(tname, nil)
    }
    let types_inner = ([types::Type])::with_length(in.length())
    for (i_inner, info) in in {
        types_inner[i_inner] = r.p.typ_idx(info, r.dict)
    }
    r.p.later(function() {
        for (i_inner_2, typ) in types_inner {
            tparams[i_inner_2].set_constraint(typ)
        }
    })
    return tparams
}

function (r: &Reader).method() -> (integer, &types::Func) {
    r.sync(pkgbits::SYNC_METHOD)
    let mutable idx = -1
    if r.version().has(pkgbits::PRESERVE_METHOD_ORDER) {
        idx = r.len()
    }
    let pos = r.pos()
    let (pkg, name, exported) = r.selector()
    let rparams = r.type_param_names(false)
    let sig = r.signature(r.param(types::RECV_VAR), rparams, nil)
    _ = r.pos()
    let fn = types::new_func(pos, pkg, name, sig)
    types::set_object_exported(fn, exported)
    return (idx, fn)
}

function (r: &Reader).qualified_ident() -> (&types::Package, string) {
    return r.ident(pkgbits::SYNC_SYM)
}

function (r: &Reader).local_ident() -> (&types::Package, string) {
    return r.ident(pkgbits::SYNC_LOCAL_IDENT)
}

function (r: &Reader).selector() -> (&types::Package, string, boolean) {
    let (pkg, name) = r.ident(pkgbits::SYNC_SELECTOR)
    if r.version().has(pkgbits::EXPLICIT_EXPORT) {
        let exported = r.bool()
        return (pkg, name, exported)
    }
    return (pkg, name, token::is_exported(name))
}

function (r: &Reader).ident(marker: pkgbits::SyncMarker) -> (&types::Package, string) {
    r.sync(marker)
    return (r.pkg(), r.string())
}

//x:linkname pkg_scope go/internal/gcimporter.pkgScope
// pkgScope returns pkg.Scope().
// If pkg is nil, it returns types.Universe instead.
//
// TODO(mdempsky): Remove after x/tools can depend on Go 1.19.
function pkg_scope(pkg: &types::Package) -> &types::Scope {
    if pkg != nil {
        return pkg.scope()
    }
    return types::universe
}

//x:linkname new_alias_type_name go/internal/gcimporter.newAliasTypeName
// newAliasTypeName returns a new TypeName, with a materialized *types.Alias if supported.
function new_alias_type_name(pos: token::Pos, pkg: &types::Package, name: string, rhs: types::Type, tparams: [&types::TypeParam]) -> &types::TypeName {
    let tname = types::new_type_name(pos, pkg, name, nil)
    let a = types::new_alias(tname, rhs)
    a.set_type_params(tparams)
    return tname
}
