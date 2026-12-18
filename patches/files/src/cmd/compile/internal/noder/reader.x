// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module noder

import encoding.hex
import fmt
import x.constant
import internal.buildcfg
import internal.pkgbits
import path.filepath
import strings
import cmd.compile.internal.base
import cmd.compile.internal.dwarfgen
import cmd.compile.internal.inline
import cmd.compile.internal.inline.interleaved
import cmd.compile.internal.ir
import cmd.compile.internal.objw
import cmd.compile.internal.pgoir
import cmd.compile.internal.reflectdata
import cmd.compile.internal.staticinit
import cmd.compile.internal.typecheck
import cmd.compile.internal.types
import cmd.internal.hash
import cmd.internal.obj
import cmd.internal.objabi
import cmd.internal.src
import unsafe as _

// A pkgReader reads Unified IR export data.
struct PkgReader {
    export pkg_decoder: pkgbits::PkgDecoder,
    pos_bases: [&src::PosBase],
    pkgs: [&types::Pkg],
    typs: [&types::Type],
    newindex: [Index],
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


//x:linkname new_pkg_reader cmd/compile/internal/noder.newPkgReader
function new_pkg_reader(pr: pkgbits::PkgDecoder) -> &PkgReader {
    return &PkgReader { pkg_decoder: pr, pos_bases: ([&src::PosBase])::with_length(pr.num_elems(pkgbits::SECTION_POS_BASE)), pkgs: ([&types::Pkg])::with_length(pr.num_elems(pkgbits::SECTION_PKG)), typs: ([&types::Type])::with_length(pr.num_elems(pkgbits::SECTION_TYPE)), newindex: ([Index])::with_length(pr.total_elems()) }
}

// A pkgReaderIndex compactly identifies an index (and its
// corresponding dictionary) within a package's export data.
struct PkgReaderIndex {
    pr: &PkgReader,
    idx: Index,
    dict: &ReaderDict,
    method_sym: &types::Sym,
    synthetic: (pos: src::XPos, r: &Reader) -> unit,
}

function (pri: PkgReaderIndex).as_reader(k: pkgbits::SectionKind, marker: pkgbits::SyncMarker) -> &Reader {
    if pri.synthetic != nil {
        return &Reader { synthetic: pri.synthetic }
    }
    let r = pri.pr.new_reader(k, pri.idx, marker)
    r.dict = pri.dict
    r.method_sym = pri.method_sym
    return r
}

function (pr: &PkgReader).new_reader(k: pkgbits::SectionKind, idx: Index, marker: pkgbits::SyncMarker) -> &Reader {
    return &Reader { decoder: pr.new_decoder(k, idx, marker), p: pr }
}

// A reader provides APIs for reading an individual element.
struct Reader {
    export decoder: pkgbits::Decoder,
    p: &PkgReader,
    dict: &ReaderDict,
    func_lit_gen: integer,
    range_lit_gen: integer,
    curfn: &ir::Func,
    locals: [&ir::Name],
    closure_vars: [&ir::Name],
    funarghack: boolean,
    method_sym: &types::Sym,
    dict_param: &ir::Name,
    synthetic: (pos: src::XPos, r: &Reader) -> unit,
    scope_vars: [integer],
    marker: dwarfgen::ScopeMarker,
    last_close_scope_pos: src::XPos,
    inl_caller: &ir::Func,
    inl_call: &ir::CallExpr,
    inl_func: &ir::Func,
    inl_tree_index: integer,
    inl_pos_bases: {&src::PosBase: &src::PosBase},
    suppress_inl_pos: integer,
    delay_results: boolean,
    retlabel: &types::Sym,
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


// A readerDict represents an instantiated "compile-time dictionary,"
// used for resolving any derived types needed for instantiating a
// generic object.
//
// A compile-time dictionary can either be "shaped" or "non-shaped."
// Shaped compile-time dictionaries are only used for instantiating
// shaped type definitions and function bodies, while non-shaped
// compile-time dictionaries are used for instantiating runtime
// dictionaries.
struct ReaderDict {
    shaped: boolean,
    base_sym: &types::Sym,
    shaped_obj: &ir::Name,
    targs: [&types::Type],
    implicits: integer,
    receivers: integer,
    derived: [DerivedInfo],
    derived_types: [&types::Type],
    type_param_method_exprs: [ReaderMethodExprInfo],
    subdicts: [ObjInfo],
    rtypes: [TypeInfo],
    itabs: [ItabInfo],
}

struct ReaderMethodExprInfo {
    type_param_idx: integer,
    method: &types::Sym,
}

//x:linkname set_type cmd/compile/internal/noder.setType
function set_type(n: ir::Node, typ: &types::Type) {
    n.set_type(typ)
    n.set_typecheck(1)
}

//x:linkname set_value cmd/compile/internal/noder.setValue
function set_value(name: &ir::Name, val: constant::Value) {
    name.set_val(val)
    name.defn = nil
}

// pos reads a position from the bitstream.
function (r: &Reader).pos() -> src::XPos {
    return base::ctxt.pos_table.x_pos(r.pos0())
}

// origPos reads a position from the bitstream, and returns both the
// original raw position and an inlining-adjusted position.
function (r: &Reader).orig_pos() -> (src::XPos, src::XPos) {
    let mutable orig_pos: src::XPos = src::XPos {}
    let mutable inl_pos: src::XPos = src::XPos {}
    r.suppress_inl_pos += 1
    orig_pos = r.pos()
    r.suppress_inl_pos -= 1
    inl_pos = r.inl_pos(orig_pos)
    return (orig_pos, inl_pos)
}

function (r: &Reader).pos0() -> src::Pos {
    r.sync(pkgbits::SYNC_POS)
    if not r.bool() {
        return src::no_pos
    }
    let pos_base = r.pos_base()
    let line = r.uint()
    let col = r.uint()
    return src::make_pos(pos_base, line, col)
}

// posBase reads a position base from the bitstream.
function (r: &Reader).pos_base() -> &src::PosBase {
    return r.inl_pos_base(r.p.pos_base_idx(r.reloc(pkgbits::SECTION_POS_BASE)))
}

// posBaseIdx returns the specified position base, reading it first if
// needed.
function (pr: &PkgReader).pos_base_idx(idx: Index) -> &src::PosBase {
    {
        let mutable b = pr.pos_bases[idx]
        if b != nil {
            return b
        }
    }
    let r = pr.new_reader(pkgbits::SECTION_POS_BASE, idx, pkgbits::SYNC_POS_BASE)
    let mutable b_inner: &src::PosBase = nil
    let abs_filename = r.string()
    let mutable filename = abs_filename
    const DOLLAR_GOROOT = "$GOROOT"
    if (buildcfg::goroot != "") and strings::has_prefix(filename, DOLLAR_GOROOT) {
        filename = filepath::from_slash(buildcfg::goroot + filename[DOLLAR_GOROOT.length()..])
    }
    if r.bool() {
        b_inner = src::new_file_base(filename, abs_filename)
    } else {
        let pos = r.pos0()
        let line = r.uint()
        let col = r.uint()
        b_inner = src::new_line_pragma_base(pos, filename, abs_filename, line, col)
    }
    pr.pos_bases[idx] = b_inner
    return b_inner
}

// inlPosBase returns the inlining-adjusted src.PosBase corresponding
// to oldBase, which must be a non-inlined position. When not
// inlining, this is just oldBase.
function (r: &Reader).inl_pos_base(old_base: &src::PosBase) -> &src::PosBase {
    {
        let index = old_base.inlining_index()
        if index >= 0 {
            base::fatalf("oldBase %v already has inlining index %v", old_base, index)
        }
    }
    if (r.inl_call == nil) or (r.suppress_inl_pos != 0) {
        return old_base
    }
    {
        let (new_base, ok) = r.inl_pos_bases[old_base]
        if ok {
            return new_base
        }
    }
    let new_base_inner = src::new_inlining_base(old_base, r.inl_tree_index)
    r.inl_pos_bases[old_base] = new_base_inner
    return new_base_inner
}

// inlPos returns the inlining-adjusted src.XPos corresponding to
// xpos, which must be a non-inlined position. When not inlining, this
// is just xpos.
function (r: &Reader).inl_pos(xpos: src::XPos) -> src::XPos {
    let pos = base::ctxt.pos_table.pos(xpos)
    pos.set_base(r.inl_pos_base(pos.base()))
    return base::ctxt.pos_table.x_pos(pos)
}

// pkg reads a package reference from the bitstream.
function (r: &Reader).pkg() -> &types::Pkg {
    r.sync(pkgbits::SYNC_PKG)
    return r.p.pkg_idx(r.reloc(pkgbits::SECTION_PKG))
}

// pkgIdx returns the specified package from the export data, reading
// it first if needed.
function (pr: &PkgReader).pkg_idx(idx: Index) -> &types::Pkg {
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

// doPkg reads a package definition from the bitstream.
function (r: &Reader).do_pkg() -> &types::Pkg {
    let mutable path = r.string()
    when path is {
        "" => {
            path = r.p.pkg_path()
        }
        "builtin" => {
            return types::builtin_pkg
        }
        "unsafe" => {
            return types::unsafe_pkg
        }
    }
    let name = r.string()
    let pkg = types::new_pkg(path, "")
    if pkg.name == "" {
        pkg.name = name
    } else {
        base::assertf(pkg.name == name, "package %q has name %q, but want %q", pkg.path, pkg.name, name)
    }
    return pkg
}

function (r: &Reader).typ() -> &types::Type {
    return r.typ_wrapped(true)
}

// typWrapped is like typ, but allows suppressing generation of
// unnecessary wrappers as a compile-time optimization.
function (r: &Reader).typ_wrapped(wrapped: boolean) -> &types::Type {
    return r.p.typ_idx(r.typ_info(), r.dict, wrapped)
}

function (r: &Reader).typ_info() -> TypeInfo {
    r.sync(pkgbits::SYNC_TYPE)
    if r.bool() {
        return TypeInfo { idx: (r.len() as Index), derived: true }
    }
    return TypeInfo { idx: r.reloc(pkgbits::SECTION_TYPE), derived: false }
}

// typListIdx returns a list of the specified types, resolving derived
// types within the given dictionary.
function (pr: &PkgReader).typ_list_idx(infos: [TypeInfo], dict: &ReaderDict) -> [&types::Type] {
    let typs = ([&types::Type])::with_length(infos.length())
    for (i, info) in infos {
        typs[i] = pr.typ_idx(info, dict, true)
    }
    return typs
}

// typIdx returns the specified type. If info specifies a derived
// type, it's resolved within the given dictionary. If wrapped is
// true, then method wrappers will be generated, if appropriate.
function (pr: &PkgReader).typ_idx(info: TypeInfo, dict: &ReaderDict, wrapped: boolean) -> &types::Type {
    let mutable idx = info.idx
    let mutable where: &&types::Type = nil
    if info.derived {
        where = &dict.derived_types[idx]
        idx = dict.derived[idx].idx
    } else {
        where = &pr.typs[idx]
    }
    {
        let typ = *where
        if typ != nil {
            return typ
        }
    }
    let r = pr.new_reader(pkgbits::SECTION_TYPE, idx, pkgbits::SYNC_TYPE_IDX)
    r.dict = dict
    let typ_inner = r.do_typ()
    if typ_inner == nil {
        base::fatalf("doTyp returned nil for info=%v", info)
    }
    {
        let prev = *where
        if prev != nil {
            return prev
        }
    }
    if wrapped {
        *where = typ_inner
        r.need_wrapper(typ_inner)
    }
    if not typ_inner.is_untyped() {
        types::check_size(typ_inner)
    }
    return typ_inner
}

function (r: &Reader).do_typ() -> &types::Type {
    {
        let tag = (r.code(pkgbits::SYNC_TYPE) as pkgbits::CodeType)
        when tag is {
            _ => {
                panic(fmt::sprintf("unexpected type: %v", tag))
            }
            pkgbits::TYPE_BASIC => {
                return *basics[r.len()]
            }
            pkgbits::TYPE_NAMED => {
                let obj_inner = r.obj()
                assert(obj_inner.op() == ir::OTYPE)
                return obj_inner.type()
            }
            pkgbits::TYPE_TYPE_PARAM => {
                return r.dict.targs[r.len()]
            }
            pkgbits::TYPE_ARRAY => {
                let len_inner = (r.uint64() as int64)
                return types::new_array(r.typ(), len_inner)
            }
            pkgbits::TYPE_CHAN => {
                let dir = dirs[r.len()]
                return types::new_chan(r.typ(), dir)
            }
            pkgbits::TYPE_MAP => {
                return types::new_map(r.typ(), r.typ())
            }
            pkgbits::TYPE_POINTER => {
                return types::new_ptr(r.typ())
            }
            pkgbits::TYPE_SIGNATURE => {
                return r.signature(nil)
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

function (r: &Reader).union_type() -> &types::Type {
    if false {
        let mutable pure = false
        {
            let (mutable i, n) = (0, r.len())
            while i < n {
                _ = r.bool()
                let term = r.typ()
                if term.is_empty_interface() {
                    pure = true
                }
                i += 1
            }
        }
        if not pure {
            base::fatalf("impure type set used in value type")
        }
    }
    return types::types[types::TINTER]
}

function (r: &Reader).interface_type() -> &types::Type {
    let (nmethods, nembeddeds) = (r.len(), r.len())
    let implicit_inner = (nmethods == 0) and (nembeddeds == 1) and r.bool()
    assert(not implicit_inner)
    let fields = ([&types::Field])::with_length(nmethods + nembeddeds)
    let (methods, embeddeds) = (fields[..<nmethods], fields[nmethods..])
    for i in 0..<methods.length() {
        methods[i] = types::new_field(r.pos(), r.selector(), r.signature(types::fake_recv()))
    }
    for i_inner in 0..<embeddeds.length() {
        embeddeds[i_inner] = types::new_field(src::no_x_pos, nil, r.typ())
    }
    if fields.length() == 0 {
        return types::types[types::TINTER]
    }
    return types::new_interface(fields)
}

function (r: &Reader).struct_type() -> &types::Type {
    let fields = ([&types::Field])::with_length(r.len())
    for i in 0..<fields.length() {
        let field = types::new_field(r.pos(), r.selector(), r.typ())
        field.note = r.string()
        if r.bool() {
            field.embedded = 1
        }
        fields[i] = field
    }
    return types::new_struct(fields)
}

function (r: &Reader).signature(recv: &types::Field) -> &types::Type {
    r.sync(pkgbits::SYNC_SIGNATURE)
    let params = r.params()
    let results = r.params()
    if r.bool() {
        params[params.length() - 1].set_is_ddd(true)
    }
    return types::new_signature(recv, params, results)
}

function (r: &Reader).params() -> [&types::Field] {
    r.sync(pkgbits::SYNC_PARAMS)
    let params = ([&types::Field])::with_length(r.len())
    for i in 0..<params.length() {
        params[i] = r.param()
    }
    return params
}

function (r: &Reader).param() -> &types::Field {
    r.sync(pkgbits::SYNC_PARAM)
    return types::new_field(r.pos(), r.local_ident(), r.typ())
}

//x:linkname obj_reader cmd/compile/internal/noder.objReader
// objReader maps qualified identifiers (represented as *types.Sym) to
// a pkgReader and corresponding index that can be used for reading
// that object's definition.
let mutable obj_reader = ({&types::Sym: PkgReaderIndex})::new()

// obj reads an instantiated object reference from the bitstream.
function (r: &Reader).obj() -> ir::Node {
    return r.p.obj_inst_idx(r.obj_info(), r.dict, false)
}

// objInfo reads an instantiated object reference from the bitstream
// and returns the encoded reference to it, without instantiating it.
function (r: &Reader).obj_info() -> ObjInfo {
    r.sync(pkgbits::SYNC_OBJECT)
    if r.version().has(pkgbits::DERIVED_FUNC_INSTANCE) {
        assert(not r.bool())
    }
    let idx = r.reloc(pkgbits::SECTION_OBJ)
    let explicits = ([TypeInfo])::with_length(r.len())
    for i in 0..<explicits.length() {
        explicits[i] = r.typ_info()
    }
    return ObjInfo { idx: idx, explicits: explicits }
}

// objInstIdx returns the encoded, instantiated object. If shaped is
// true, then the shaped variant of the object is returned instead.
function (pr: &PkgReader).obj_inst_idx(info: ObjInfo, dict: &ReaderDict, shaped: boolean) -> ir::Node {
    let explicits = pr.typ_list_idx(info.explicits, dict)
    let mutable implicits: [&types::Type] = nil
    if dict != nil {
        implicits = dict.targs
    }
    return pr.obj_idx(info.idx, implicits, explicits, shaped)
}

// objIdx returns the specified object, instantiated with the given
// type arguments, if any.
// If shaped is true, then the shaped variant of the object is returned
// instead.
function (pr: &PkgReader).obj_idx(idx: Index, implicits: [&types::Type], explicits: [&types::Type], shaped: boolean) -> ir::Node {
    let (n, err) = pr.obj_idx_may_fail(idx, implicits, explicits, shaped)
    if err != nil {
        base::fatalf("%v", err)
    }
    return n
}

// objIdxMayFail is equivalent to objIdx, but returns an error rather than
// failing the build if this object requires type arguments and the incorrect
// number of type arguments were passed.
//
// Other sources of internal failure (such as duplicate definitions) still fail
// the build.
function (pr: &PkgReader).obj_idx_may_fail(idx: Index, implicits: [&types::Type], explicits: [&types::Type], shaped: boolean) -> (ir::Node, Error) {
    let rname = pr.new_reader(pkgbits::SECTION_NAME, idx, pkgbits::SYNC_OBJECT1)
    let (_, mutable sym) = rname.qualified_ident()
    let tag = (rname.code(pkgbits::SYNC_CODE_OBJ) as pkgbits::CodeObj)
    let mutable obj_exported = false
    let mutable has_obj_exported = false
    if rname.version().has(pkgbits::EXPLICIT_EXPORT) {
        obj_exported = rname.bool()
        has_obj_exported = true
        if obj_exported or (sym.pkg != types::local_pkg) {
            sym.set_exported(obj_exported)
        }
    }
    if tag == pkgbits::OBJ_STUB {
        assert(not sym.is_blank())
        when sym.pkg is {
            types::builtin_pkg, types::unsafe_pkg => {
                return (assert_as<ir::Node>(sym.def), nil)
            }
        }
        {
            let (pri, ok) = obj_reader[sym]
            if ok {
                return pri.pr.obj_idx_may_fail(pri.idx, nil, explicits, shaped)
            }
        }
        if sym.pkg.path == "runtime" {
            return (typecheck::lookup_runtime(sym.name), nil)
        }
        base::fatalf("unresolved stub: %v", sym)
    }
    let (dict, err) = pr.obj_dict_idx(sym, idx, implicits, explicits, shaped)
    if err != nil {
        return (nil, err)
    }
    sym = dict.base_sym
    let mutable is_exported_init = sym.is_exported()
    if has_obj_exported {
        is_exported_init = obj_exported
    }
    let is_unexported_init = (tag == pkgbits::OBJ_FUNC) and (sym.name == "init") and not is_exported_init
    if not sym.is_blank() and not is_unexported_init and (sym.def != nil) {
        return (assert_as<&ir::Name>(sym.def), nil)
    }
    let r = pr.new_reader(pkgbits::SECTION_OBJ, idx, pkgbits::SYNC_OBJECT1)
    let rext = pr.new_reader(pkgbits::SECTION_OBJ_EXT, idx, pkgbits::SYNC_OBJECT1)
    r.dict = dict
    rext.dict = dict
    let do = function(op: ir::Op, has_t_params: boolean) -> &ir::Name {
        let pos = r.pos()
        set_base_pos(pos)
        if has_t_params {
            r.type_param_names()
        }
        let name = ir::new_decl_name_at(pos, op, sym)
        name.class = ir::PEXTERN
        if not sym.is_blank() {
            if sym.def != nil {
                base::fatalf_at(name.pos(), "already have a definition for %v", name)
            }
            assert(sym.def == nil)
            sym.def = name
        }
        return name
    }
    when tag is {
        _ => {
            panic("unexpected object")
        }
        pkgbits::OBJ_ALIAS => {
            let mutable name_inner = do(ir::OTYPE, false)
            if r.version().has(pkgbits::ALIAS_TYPE_PARAM_NAMES) {
                r.type_param_names()
            }
            let hack = sym.def == name_inner
            if hack {
                sym.def = nil
            }
            let typ = r.typ()
            if hack {
                if sym.def != nil {
                    name_inner = assert_as<&ir::Name>(sym.def)
                    assert(types::identical_strict(name_inner.type(), typ))
                    return (name_inner, nil)
                }
                sym.def = name_inner
            }
            set_type(name_inner, typ)
            name_inner.set_alias(true)
            return (name_inner, nil)
        }
        pkgbits::OBJ_CONST => {
            let mutable name_inner_2 = do(ir::OLITERAL, false)
            let typ_inner = r.typ()
            let val = fix_value(typ_inner, r.value())
            set_type(name_inner_2, typ_inner)
            set_value(name_inner_2, val)
            return (name_inner_2, nil)
        }
        pkgbits::OBJ_FUNC => {
            let npos = r.pos()
            set_base_pos(npos)
            let mutable sel: &types::Sym = nil
            let mutable recv: &types::Field = nil
            if r.version().has(pkgbits::GENERIC_METHODS) and r.bool() {
                sel = r.selector()
                r.recv_type_param_names()
                recv = r.param()
                if r.version().has(pkgbits::PRESERVE_METHOD_ORDER) {
                    _ = r.len()
                }
            } else {
                let mutable is_exported_init = sym.is_exported()
                if has_obj_exported {
                    is_exported_init = obj_exported
                }
                if (sym.name == "init") and not is_exported_init {
                    sym = renameinit()
                }
            }
            r.type_param_names()
            let typ_inner_2 = r.signature(recv)
            let fpos = r.pos()
            let fn = ir::new_func(fpos, npos, sym, typ_inner_2)
            if r.has_type_params() and r.dict.shaped {
                typ_inner_2.set_has_shape(true)
            }
            let mutable name_inner_3 = fn.nname
            if not sym.is_blank() {
                if sym.def != nil {
                    base::fatalf_at(name_inner_3.pos(), "already have a definition for %v", name_inner_3)
                }
                assert(sym.def == nil)
                sym.def = name_inner_3
            }
            if r.has_type_params() {
                name_inner_3.func.set_dupok(true)
                if r.dict.shaped {
                    set_type(name_inner_3, shape_sig(name_inner_3.func, r.dict))
                } else {
                    todo_dicts = todo_dicts.appending(function() {
                        r.dict.shaped_obj = assert_as<&ir::Name>(pr.obj_idx(idx, implicits, explicits, true))
                    })
                }
            }
            rext.func_ext(name_inner_3, sel)
            return (name_inner_3, nil)
        }
        pkgbits::OBJ_TYPE => {
            let mutable name_inner_4 = do(ir::OTYPE, true)
            let typ_inner_3 = types::new_named(name_inner_4)
            set_type(name_inner_4, typ_inner_3)
            if r.has_type_params() and r.dict.shaped {
                typ_inner_3.set_has_shape(true)
            }
            rext.type_ext(name_inner_4)
            types::defer_check_size()
            typ_inner_3.set_underlying(r.typ_wrapped(false))
            types::resume_check_size()
            if r.has_type_params() and not r.dict.shaped {
                todo_dicts = todo_dicts.appending(function() {
                    r.dict.shaped_obj = assert_as<&ir::Name>(pr.obj_idx(idx, implicits, explicits, true))
                })
            }
            let methods = ([&types::Field])::with_length(r.len())
            for i in 0..<methods.length() {
                methods[i] = r.method(rext)
            }
            if methods.length() != 0 {
                typ_inner_3.set_methods(methods)
            }
            if not r.dict.shaped {
                r.need_wrapper(typ_inner_3)
            }
            return (name_inner_4, nil)
        }
        pkgbits::OBJ_VAR => {
            let mutable name_inner_5 = do(ir::ONAME, false)
            set_type(name_inner_5, r.typ())
            rext.var_ext(name_inner_5)
            return (name_inner_5, nil)
        }
    }
}

// mangle shapes the non-shaped symbol sym under the current dictionary.
function (dict: &ReaderDict).mangle(sym: &types::Sym) -> &types::Sym {
    if not dict.has_type_params() {
        return sym
    }
    let buf: strings::Builder = strings::Builder {}
    let (n0, vsuff) = types::split_vargen_suffix(sym.name)
    let (n1, msuff) = types::split_meth_suffix(sym.name)
    let mutable n: string = ""
    assert((vsuff == "") or (msuff == ""))
    if vsuff != "" {
        n = n0
    } else {
        n = n1
    }
    let mutable j: integer = 0
    assert((dict.implicits == 0) or (dict.receivers == 0))
    if msuff != "" {
        j = dict.receivers
    } else {
        j = dict.targs.length()
    }
    let (_tmp, ok) = strings::cut_suffix(n, ")")
    n = _tmp
    buf.write_string(n)
    if j > 0 {
        buf.write_byte('[')
        {
            let mutable i = 0
            while i < j {
                if i > 0 {
                    if i == dict.implicits {
                        buf.write_byte(';')
                    } else {
                        buf.write_byte(',')
                    }
                }
                buf.write_string(dict.targs[i].link_string())
                i += 1
            }
        }
        buf.write_byte(']')
    }
    if ok {
        buf.write_string(")")
    }
    buf.write_string(vsuff)
    buf.write_string(msuff)
    if msuff != "" {
        buf.write_byte('[')
        {
            let mutable i_inner = j
            while i_inner < dict.targs.length() {
                if i_inner > j {
                    buf.write_byte(',')
                }
                buf.write_string(dict.targs[i_inner].link_string())
                i_inner += 1
            }
        }
        buf.write_byte(']')
    }
    return sym.pkg.lookup(buf.string())
}

//x:linkname shapify cmd/compile/internal/noder.Shapify
// Shapify returns the shape type for targ.
//
// If basic is true, then the type argument is used to instantiate a
// type parameter whose constraint is a basic interface.
export function shapify(targ: &types::Type, basic: boolean) -> &types::Type {
    if targ.kind() == types::TFORW {
        if targ.is_fully_instantiated() {
            if base::debug.shapify != 0 {
                base::warn("skipping shaping of recursive type %v", targ)
            }
            if targ.has_shape() {
                return targ
            }
        } else {
            base::fatalf("%v is missing its underlying type", targ)
        }
    }
    if (targ.kind() == types::TINTER) and targ.is_fully_instantiated() and targ.has_shape() {
        return targ
    }
    let mutable under = targ.underlying()
    if basic and targ.is_ptr() and not targ.elem().not_in_heap() {
        under = types::new_ptr(types::types[types::TUINT8])
    }
    let mutable uls = under.link_string()
    if (base::debug.max_shape_len != 0) and (uls.length() > base::debug.max_shape_len) {
        let h = hash::sum32((uls as [byte]))
        uls = hex::encode_to_string(h[..])
    }
    let sym = types::shape_pkg.lookup(uls)
    if sym.def == nil {
        let name = ir::new_decl_name_at(under.pos(), ir::OTYPE, sym)
        let typ = types::new_named(name)
        typ.set_underlying(under)
        sym.def = typed(typ, name)
    }
    let res = sym.def.type()
    assert(res.is_shape())
    assert(res.has_shape())
    return res
}

// objDictIdx reads and returns the specified object dictionary.
function (pr: &PkgReader).obj_dict_idx(sym: &types::Sym, idx: Index, implicits: [&types::Type], explicits: [&types::Type], shaped: boolean) -> (&ReaderDict, Error) {
    let r = pr.new_reader(pkgbits::SECTION_OBJ_DICT, idx, pkgbits::SYNC_OBJECT1)
    let dict = ReaderDict { shaped: shaped }
    let nimplicits = r.len()
    let mutable nreceivers = 0
    if r.version().has(pkgbits::GENERIC_METHODS) {
        nreceivers = r.len()
    }
    let nexplicits = r.len() + nreceivers
    if (nimplicits > implicits.length()) or (nexplicits != explicits.length()) {
        return (nil, fmt::errorf("%v has %v+%v params, but instantiated with %v+%v args", sym, nimplicits, nexplicits, implicits.length(), explicits.length()))
    }
    dict.targs = implicits[..<nimplicits].with_max_capacity(nimplicits).extend(explicits)
    dict.implicits = nimplicits
    dict.receivers = nreceivers
    for _ in dict.targs[dict.implicits..] {
        r.typ_info()
    }
    dict.derived = ([DerivedInfo])::with_length(r.len())
    dict.derived_types = ([&types::Type])::with_length(dict.derived.length())
    for i in 0..<dict.derived.length() {
        dict.derived[i] = DerivedInfo { idx: r.reloc(pkgbits::SECTION_TYPE) }
        if r.version().has(pkgbits::DERIVED_INFO_NEEDED) {
            assert(not r.bool())
        }
    }
    for targ in dict.targs {
        if targ.has_shape() {
            dict.shaped = true
            break
        }
    }
    for (i_inner, targ_inner) in dict.targs {
        let basic = r.bool()
        if dict.shaped {
            dict.targs[i_inner] = shapify(targ_inner, basic)
        }
    }
    dict.base_sym = dict.mangle(sym)
    dict.type_param_method_exprs = ([ReaderMethodExprInfo])::with_length(r.len())
    for i_inner_2 in 0..<dict.type_param_method_exprs.length() {
        let type_param_idx = r.len()
        let method = r.selector()
        dict.type_param_method_exprs[i_inner_2] = ReaderMethodExprInfo { type_param_idx: type_param_idx, method: method }
    }
    dict.subdicts = ([ObjInfo])::with_length(r.len())
    for i_inner_3 in 0..<dict.subdicts.length() {
        dict.subdicts[i_inner_3] = r.obj_info()
    }
    dict.rtypes = ([TypeInfo])::with_length(r.len())
    for i_inner_4 in 0..<dict.rtypes.length() {
        dict.rtypes[i_inner_4] = r.typ_info()
    }
    dict.itabs = ([ItabInfo])::with_length(r.len())
    for i_inner_5 in 0..<dict.itabs.length() {
        dict.itabs[i_inner_5] = ItabInfo { typ: r.typ_info(), iface: r.typ_info() }
    }
    return (&dict, nil)
}

function (r: &Reader).recv_type_param_names() {
    r.sync(pkgbits::SYNC_TYPE_PARAM_NAMES)
    for _ in r.dict.targs[r.dict.implicits..<r.dict.implicits + r.dict.receivers] {
        r.pos()
        r.local_ident()
    }
}

function (r: &Reader).type_param_names() {
    r.sync(pkgbits::SYNC_TYPE_PARAM_NAMES)
    for _ in r.dict.targs[r.dict.implicits + r.dict.receivers..] {
        r.pos()
        r.local_ident()
    }
}

function (r: &Reader).method(rext: &Reader) -> &types::Field {
    r.sync(pkgbits::SYNC_METHOD)
    if r.version().has(pkgbits::PRESERVE_METHOD_ORDER) {
        _ = r.len()
    }
    let npos = r.pos()
    let sym = r.selector()
    r.type_param_names()
    let recv = r.param()
    let mutable typ = r.signature(recv)
    let fpos = r.pos()
    let fn = ir::new_func(fpos, npos, ir::method_sym(recv.type, sym), typ)
    let name = fn.nname
    if r.has_type_params() {
        name.func.set_dupok(true)
        if r.dict.shaped {
            typ = shape_sig(name.func, r.dict)
            set_type(name, typ)
        }
    }
    rext.func_ext(name, sym)
    let meth = types::new_field(name.func.pos(), sym, typ)
    meth.nname = name
    meth.set_nointerface((name.func.pragma & ir::NOINTERFACE) != 0)
    return meth
}

function (r: &Reader).qualified_ident() -> (&types::Pkg, &types::Sym) {
    let mutable pkg: &types::Pkg = nil
    let mutable sym: &types::Sym = nil
    r.sync(pkgbits::SYNC_SYM)
    pkg = r.pkg()
    {
        let name = r.string()
        if name != "" {
            sym = pkg.lookup(name)
        }
    }
    return (pkg, sym)
}

function (r: &Reader).local_ident() -> &types::Sym {
    r.sync(pkgbits::SYNC_LOCAL_IDENT)
    let pkg = r.pkg()
    {
        let name = r.string()
        if name != "" {
            return pkg.lookup(name)
        }
    }
    return nil
}

function (r: &Reader).selector() -> &types::Sym {
    r.sync(pkgbits::SYNC_SELECTOR)
    let mutable pkg = r.pkg()
    let name = r.string()
    if r.version().has(pkgbits::EXPLICIT_EXPORT) {
        let exported = r.bool()
        if exported {
            let sym = types::local_pkg.lookup(name)
            sym.set_exported(true)
            return sym
        }
        return pkg.lookup_unexported(name)
    }
    if types::is_exported(name) {
        pkg = types::local_pkg
    }
    return pkg.lookup(name)
}

function (r: &Reader).has_type_params() -> boolean {
    return r.dict.has_type_params()
}

function (dict: &ReaderDict).has_type_params() -> boolean {
    return (dict != nil) and (dict.targs.length() != 0)
}

function (r: &Reader).func_ext(name: &ir::Name, method: &types::Sym) {
    r.sync(pkgbits::SYNC_FUNC_EXT)
    let fn = name.func
    if not fn.pos().is_known() {
        fn.set_pos(name.pos())
    }
    if (name.sym().pkg == types::local_pkg) or r.has_type_params() {
        name.defn = fn
    }
    fn.pragma = r.pragma_flag()
    r.linkname(name)
    if buildcfg::goarch == "wasm" {
        let importmod = r.string()
        let importname = r.string()
        let exportname = r.string()
        if (importmod != "") and (importname != "") {
            fn.wasm_import = &ir::WasmImport { module: importmod, name: importname }
        }
        if exportname != "" {
            if method != nil {
                base::errorf_at(fn.pos(), 0, "cannot use //go:wasmexport on a method")
            }
            fn.wasm_export = &ir::WasmExport { name: exportname }
        }
    }
    if r.bool() {
        assert(name.defn == nil)
        fn.abi = (r.uint64() as obj::ABI)
        for f in name.type().recv_params() {
            f.note = r.string()
        }
        if r.bool() {
            fn.inl = &ir::Inline { cost: (r.len() as int32), can_delay_results: r.bool() }
            if buildcfg::experiment.flags.new_inliner {
                fn.inl.properties = r.string()
            }
        }
    } else {
        r.add_body(name.func, method)
    }
    r.sync(pkgbits::SYNC_EOF)
}

function (r: &Reader).type_ext(name: &ir::Name) {
    r.sync(pkgbits::SYNC_TYPE_EXT)
    let typ = name.type()
    if r.has_type_params() {
        typ.set_is_fully_instantiated(true)
        for targ in r.dict.targs {
            if targ.has_shape() {
                typ.set_has_shape(true)
                break
            }
        }
    }
    name.set_pragma(r.pragma_flag())
    typecheck::set_base_type_index(typ, r.int64(), r.int64())
}

function (r: &Reader).var_ext(name: &ir::Name) {
    r.sync(pkgbits::SYNC_VAR_EXT)
    r.linkname(name)
}

function (r: &Reader).linkname(name: &ir::Name) {
    assert(name.op() == ir::ONAME)
    r.sync(pkgbits::SYNC_LINKNAME)
    {
        let idx = r.int64()
        if idx >= 0 {
            let lsym = name.linksym()
            lsym.sym_idx = (idx as int32)
            lsym.set(obj::ATTR_INDEXED, true)
        } else {
            let linkname = r.string()
            let std = r.bool()
            let sym = name.sym()
            sym.linkname = linkname
            if (sym.pkg == types::local_pkg) and (linkname != "") {
                if std {
                    sym.linksym().set(obj::ATTR_LINKNAME_STD, true)
                } else {
                    sym.linksym().set(obj::ATTR_LINKNAME, true)
                }
            }
        }
    }
}

function (r: &Reader).pragma_flag() -> ir::PragmaFlag {
    r.sync(pkgbits::SYNC_PRAGMA)
    return (r.int() as ir::PragmaFlag)
}

//x:linkname body_reader cmd/compile/internal/noder.bodyReader
// bodyReader tracks where the serialized IR for a local or imported,
// generic function's body can be found.
let mutable body_reader = ({&ir::Func: PkgReaderIndex})::new()

//x:linkname import_body_reader cmd/compile/internal/noder.importBodyReader
// importBodyReader tracks where the serialized IR for an imported,
// static (i.e., non-generic) function body can be read.
let mutable import_body_reader = ({&types::Sym: PkgReaderIndex})::new()

//x:linkname body_reader_for cmd/compile/internal/noder.bodyReaderFor
// bodyReaderFor returns the pkgReaderIndex for reading fn's
// serialized IR, and whether one was found.
function body_reader_for(fn: &ir::Func) -> (PkgReaderIndex, boolean) {
    let mutable pri: PkgReaderIndex = PkgReaderIndex {}
    let mutable ok: boolean = false
    if fn.nname.defn != nil {
        (pri, ok) = body_reader[fn]
        base::assertf_at(ok, base::pos, "must have bodyReader for %v", fn)
    } else {
        (pri, ok) = import_body_reader[fn.sym()]
    }
    return (pri, ok)
}

//x:linkname todo_dicts cmd/compile/internal/noder.todoDicts
// todoDicts holds the list of dictionaries that still need their
// runtime dictionary objects constructed.
let mutable todo_dicts: [() -> unit]

//x:linkname todo_bodies cmd/compile/internal/noder.todoBodies
// todoBodies holds the list of function bodies that still need to be
// constructed.
let mutable todo_bodies: [&ir::Func]

// addBody reads a function body reference from the element bitstream,
// and associates it with fn.
function (r: &Reader).add_body(fn: &ir::Func, method: &types::Sym) {
    assert(fn.nname.defn != nil)
    let idx = r.reloc(pkgbits::SECTION_BODY)
    let pri = PkgReaderIndex { pr: r.p, idx: idx, dict: r.dict, method_sym: method, synthetic: nil }
    body_reader[fn] = pri
    if r.curfn == nil {
        todo_bodies = todo_bodies.appending(fn)
        return
    }
    pri.func_body(fn)
}

function (pri: PkgReaderIndex).func_body(fn: &ir::Func) {
    let r = pri.as_reader(pkgbits::SECTION_BODY, pkgbits::SYNC_FUNC_BODY)
    let mutable panicking = true
    defer function() {
        if panicking {
            fmt::printf("****** panic traversed funcBody of %v\n", fn)
        }
    }()
    r.func_body(fn)
    panicking = false
}

// funcBody reads a function body definition from the element
// bitstream, and populates fn with it.
function (r: &Reader).func_body(fn: &ir::Func) {
    r.curfn = fn
    r.closure_vars = fn.closure_vars
    if (r.closure_vars.length() != 0) and r.has_type_params() {
        r.dict_param = r.closure_vars[r.closure_vars.length() - 1]
    }
    ir::with_func(fn, function() {
        r.declare_params()
        if r.synthetic_body(fn.pos()) {
            return
        }
        if not r.bool() {
            return
        }
        let mutable body = r.stmts()
        if body == nil {
            body = ([ir::Node]) { typecheck::stmt(ir::new_block_stmt(src::no_x_pos, nil)) }
        }
        fn.body = body
        fn.endlineno = r.pos()
    })
    r.marker.write_to(fn)
}

// syntheticBody adds a synthetic body to r.curfn if appropriate, and
// reports whether it did.
function (r: &Reader).synthetic_body(pos: src::XPos) -> boolean {
    if r.synthetic != nil {
        r.synthetic(pos, r)
        return true
    }
    if r.has_type_params() and not r.dict.shaped {
        r.call_shaped(pos)
        return true
    }
    return false
}

// callShaped emits a tail call to r.shapedFn, passing along the
// arguments to the current function.
function (r: &Reader).call_shaped(pos: src::XPos) {
    let shaped_obj = r.dict.shaped_obj
    assert(shaped_obj != nil)
    let mutable shaped_fn: ir::Node = nil
    if r.method_sym == nil {
        assert((shaped_obj.op() == ir::ONAME) and (shaped_obj.class == ir::PFUNC))
        shaped_fn = shaped_obj
    } else {
        shaped_fn = shaped_method_expr(pos, shaped_obj, r.method_sym)
    }
    let mutable params = r.synthetic_args()
    let args: ir::Nodes = nil
    if r.method_sym != nil {
        args.append(params[0])
        params = params[1..]
    }
    args.append(typecheck::expr(ir::new_addr_expr(pos, r.p.dict_name_of(r.dict))))
    args.append(params...)
    r.synthetic_tail_call(pos, shaped_fn, args)
}

// syntheticArgs returns the recvs and params arguments passed to the
// current function.
function (r: &Reader).synthetic_args() -> ir::Nodes {
    let sig = r.curfn.nname.type()
    return ir::to_nodes(r.curfn.dcl[..<sig.num_recvs() + sig.num_params()])
}

// syntheticTailCall emits a tail call to fn, passing the given
// arguments list.
function (r: &Reader).synthetic_tail_call(pos: src::XPos, fn: ir::Node, args: ir::Nodes) {
    r.curfn.set_wrapper(true)
    let call = assert_as<&ir::CallExpr>(typecheck::call(pos, fn, args, fn.type().is_variadic()))
    let mutable stmt: ir::Node = nil
    if fn.type().num_results() != 0 {
        stmt = typecheck::stmt(ir::new_return_stmt(pos, ([ir::Node]) { call }))
    } else {
        stmt = call
    }
    r.curfn.body.append(stmt)
}

// dictNameOf returns the runtime dictionary corresponding to dict.
function (pr: &PkgReader).dict_name_of(dict: &ReaderDict) -> &ir::Name {
    let pos = base::autogenerated_pos
    base::assertf_at(not dict.shaped, pos, "runtime dictionary of shaped object %v", dict.base_sym)
    let sym = dict.base_sym.pkg.lookup(objabi::GLOBAL_DICT_PREFIX + "." + dict.base_sym.name)
    if sym.def != nil {
        return assert_as<&ir::Name>(sym.def)
    }
    let name = ir::new_name_at(pos, sym, dict.var_type())
    name.class = ir::PEXTERN
    sym.def = name
    let lsym = name.linksym()
    let mutable ot = 0
    let assert_offset = function(section: string, offset: integer) {
        base::assertf_at(ot == (offset * types::ptr_size), pos, "writing section %v at offset %v, but it should be at %v*%v", section, ot, offset, types::ptr_size)
    }
    assert_offset("type param method exprs", dict.type_param_method_exprs_offset())
    for info in dict.type_param_method_exprs {
        let type_param = dict.targs[info.type_param_idx]
        let method = typecheck::new_method_expr(pos, type_param, info.method)
        let rsym = method.func_name().linksym()
        assert(rsym.abi() == obj::ABI_INTERNAL)
        ot = objw::sym_ptr(lsym, ot, rsym, 0)
    }
    assert_offset("subdictionaries", dict.subdicts_offset())
    for info_inner in dict.subdicts {
        let explicits = pr.typ_list_idx(info_inner.explicits, dict)
        let name_inner = pr.obj_dict_name(info_inner.idx, dict.targs, explicits)
        ot = objw::sym_ptr(lsym, ot, name_inner.linksym(), 0)
    }
    assert_offset("rtypes", dict.rtypes_offset())
    for info_inner_2 in dict.rtypes {
        let typ = pr.typ_idx(info_inner_2, dict, true)
        ot = objw::sym_ptr(lsym, ot, reflectdata::type_linksym(typ), 0)
        reflectdata::mark_type_used_in_interface(typ, lsym)
    }
    assert_offset("itabs", dict.itabs_offset())
    for info_inner_3 in dict.itabs {
        let typ_inner = pr.typ_idx(info_inner_3.typ, dict, true)
        let iface = pr.typ_idx(info_inner_3.iface, dict, true)
        if not typ_inner.is_interface() and iface.is_interface() and not iface.is_empty_interface() {
            ot = objw::sym_ptr(lsym, ot, reflectdata::i_tab_lsym(typ_inner, iface), 0)
        } else {
            ot += types::ptr_size
        }
        reflectdata::mark_type_used_in_interface(typ_inner, lsym)
        reflectdata::mark_type_used_in_interface(iface, lsym)
    }
    objw::global(lsym, (ot as int32), obj::DUPOK | obj::RODATA)
    return name
}

// typeParamMethodExprsOffset returns the offset of the runtime
// dictionary's type parameter method expressions section, in words.
function (dict: &ReaderDict).type_param_method_exprs_offset() -> integer {
    return 0
}

// subdictsOffset returns the offset of the runtime dictionary's
// subdictionary section, in words.
function (dict: &ReaderDict).subdicts_offset() -> integer {
    return dict.type_param_method_exprs_offset() + dict.type_param_method_exprs.length()
}

// rtypesOffset returns the offset of the runtime dictionary's rtypes
// section, in words.
function (dict: &ReaderDict).rtypes_offset() -> integer {
    return dict.subdicts_offset() + dict.subdicts.length()
}

// itabsOffset returns the offset of the runtime dictionary's itabs
// section, in words.
function (dict: &ReaderDict).itabs_offset() -> integer {
    return dict.rtypes_offset() + dict.rtypes.length()
}

// numWords returns the total number of words that comprise dict's
// runtime dictionary variable.
function (dict: &ReaderDict).num_words() -> int64 {
    return ((dict.itabs_offset() + dict.itabs.length()) as int64)
}

// varType returns the type of dict's runtime dictionary variable.
function (dict: &ReaderDict).var_type() -> &types::Type {
    return types::new_array(types::types[types::TUINTPTR], dict.num_words())
}

function (r: &Reader).declare_params() {
    r.curfn.declare_params(not r.funarghack)
    for name in r.curfn.dcl {
        if name.sym().name == DICT_PARAM_NAME {
            r.dict_param = name
            continue
        }
        r.add_local(name)
    }
}

function (r: &Reader).add_local(name: &ir::Name) {
    if r.synthetic == nil {
        r.sync(pkgbits::SYNC_ADD_LOCAL)
        if r.p.sync_markers() {
            let want = r.int()
            {
                let have = r.locals.length()
                if have != want {
                    base::fatalf_at(name.pos(), "locals table has desynced")
                }
            }
        }
        r.var_dict_index(name)
    }
    r.locals = r.locals.appending(name)
}

function (r: &Reader).use_local() -> &ir::Name {
    r.sync(pkgbits::SYNC_USE_OBJ_LOCAL)
    if r.bool() {
        return r.locals[r.len()]
    }
    return r.closure_vars[r.len()]
}

function (r: &Reader).open_scope() {
    r.sync(pkgbits::SYNC_OPEN_SCOPE)
    let pos = r.pos()
    if base::flag.dwarf {
        r.scope_vars = r.scope_vars.appending(r.curfn.dcl.length())
        r.marker.push(pos)
    }
}

function (r: &Reader).close_scope() {
    r.sync(pkgbits::SYNC_CLOSE_SCOPE)
    r.last_close_scope_pos = r.pos()
    r.close_another_scope()
}

// closeAnotherScope is like closeScope, but it reuses the same mark
// position as the last closeScope call. This is useful for "for" and
// "if" statements, as their implicit blocks always end at the same
// position as an explicit block.
function (r: &Reader).close_another_scope() {
    r.sync(pkgbits::SYNC_CLOSE_ANOTHER_SCOPE)
    if base::flag.dwarf {
        let scope_vars = r.scope_vars[r.scope_vars.length() - 1]
        r.scope_vars = r.scope_vars[..<r.scope_vars.length() - 1]
        let mutable retract = true
        for n in r.curfn.dcl[scope_vars..] {
            if not n.auto_temp() {
                retract = false
                break
            }
        }
        if retract {
            r.marker.unpush()
        } else {
            r.marker.pop(r.last_close_scope_pos)
        }
    }
}

function (r: &Reader).stmt() -> ir::Node {
    return block(r.stmts())
}

function block(stmts: [ir::Node]) -> ir::Node {
    when stmts.length() is {
        0 => {
            return nil
        }
        1 => {
            return stmts[0]
        }
        _ => {
            return ir::new_block_stmt(stmts[0].pos(), stmts)
        }
    }
}

function (r: &Reader).stmts() -> ir::Nodes {
    assert(ir::cur_func == r.curfn)
    let res: ir::Nodes = nil
    r.sync(pkgbits::SYNC_STMTS)
    loop {
        let tag = (r.code(pkgbits::SYNC_STMT1) as CodeStmt)
        if tag == STMT_END {
            r.sync(pkgbits::SYNC_STMTS_END)
            return res
        }
        {
            let n = r.stmt1(tag, &res)
            if n != nil {
                res.append(typecheck::stmt(n))
            }
        }
    }
}

function (r: &Reader).stmt1(tag: CodeStmt, out: &ir::Nodes) -> ir::Node {
    let mutable label_: &types::Sym = nil
    {
        let n = (*out).length()
        if n > 0 {
            {
                let (ls, ok) = try_as<&ir::LabelStmt>((*out)[n - 1])
                if ok {
                    label_ = ls.label
                }
            }
        }
    }
    when tag is {
        _ => {
            panic("unexpected statement")
        }
        STMT_ASSIGN => {
            let pos = r.pos()
            let (names, lhs) = r.assign_list()
            let rhs = r.multi_expr()
            if rhs.length() == 0 {
                for name in names {
                    let as_ = ir::new_assign_stmt(pos, name, nil)
                    as_.ptr_init().append(ir::new_decl(pos, ir::ODCL, name))
                    out.append(typecheck::stmt(as_))
                }
                return nil
            }
            if (lhs.length() == 1) and (rhs.length() == 1) {
                let n_inner = ir::new_assign_stmt(pos, lhs[0], rhs[0])
                n_inner.def = r.init_defn(n_inner, names)
                return n_inner
            }
            let n_inner_2 = ir::new_assign_list_stmt(pos, ir::OAS2, lhs, rhs)
            n_inner_2.def = r.init_defn(n_inner_2, names)
            return n_inner_2
        }
        STMT_ASSIGN_OP => {
            let op = r.op()
            let lhs_inner = r.expr()
            let pos_inner = r.pos()
            let rhs_inner = r.expr()
            return ir::new_assign_op_stmt(pos_inner, op, lhs_inner, rhs_inner)
        }
        STMT_INC_DEC => {
            let op_inner = r.op()
            let lhs_inner_2 = r.expr()
            let pos_inner_2 = r.pos()
            let n_inner_3 = ir::new_assign_op_stmt(pos_inner_2, op_inner, lhs_inner_2, ir::new_one(pos_inner_2, lhs_inner_2.type()))
            n_inner_3.inc_dec = true
            return n_inner_3
        }
        STMT_BLOCK => {
            out.append(r.block_stmt()...)
            return nil
        }
        STMT_BRANCH => {
            let pos_inner_3 = r.pos()
            let op_inner_2 = r.op()
            let sym = r.opt_label()
            return ir::new_branch_stmt(pos_inner_3, op_inner_2, sym)
        }
        STMT_CALL => {
            let pos_inner_4 = r.pos()
            let op_inner_3 = r.op()
            let call = r.expr()
            let stmt = ir::new_go_defer_stmt(pos_inner_4, op_inner_3, call)
            if op_inner_3 == ir::ODEFER {
                let x = r.opt_expr()
                if x != nil {
                    stmt.defer_at = assert_as<ir::Expr>(x)
                }
            }
            return stmt
        }
        STMT_EXPR => {
            return r.expr()
        }
        STMT_FOR => {
            return r.for_stmt(label_)
        }
        STMT_IF => {
            return r.if_stmt()
        }
        STMT_LABEL => {
            let pos_inner_5 = r.pos()
            let sym_inner = r.label()
            return ir::new_label_stmt(pos_inner_5, sym_inner)
        }
        STMT_RETURN => {
            let pos_inner_6 = r.pos()
            let results = r.multi_expr()
            return ir::new_return_stmt(pos_inner_6, results)
        }
        STMT_SELECT => {
            return r.select_stmt(label_)
        }
        STMT_SEND => {
            let pos_inner_7 = r.pos()
            let ch = r.expr()
            let value = r.expr()
            return ir::new_send_stmt(pos_inner_7, ch, value)
        }
        STMT_SWITCH => {
            return r.switch_stmt(label_)
        }
    }
}

function (r: &Reader).assign_list() -> ([&ir::Name], [ir::Node]) {
    let lhs = ([ir::Node])::with_length(r.len())
    let mutable names: [&ir::Name] = nil
    for i in 0..<lhs.length() {
        let (expr, def) = r.assign()
        lhs[i] = expr
        if def {
            names = names.appending(assert_as<&ir::Name>(expr))
        }
    }
    return (names, lhs)
}

// assign returns an assignee expression. It also reports whether the
// returned expression is a newly declared variable.
function (r: &Reader).assign() -> (ir::Node, boolean) {
    {
        let tag = (r.code(pkgbits::SYNC_ASSIGN) as CodeAssign)
        when tag is {
            _ => {
                panic("unhandled assignee expression")
            }
            ASSIGN_BLANK => {
                return (typecheck::assign_expr(ir::blank_node), false)
            }
            ASSIGN_DEF => {
                let pos = r.pos()
                set_base_pos(pos)
                let name = r.curfn.new_local(pos, r.local_ident(), r.typ())
                r.add_local(name)
                return (name, true)
            }
            ASSIGN_EXPR => {
                return (r.expr(), false)
            }
        }
    }
}

function (r: &Reader).block_stmt() -> [ir::Node] {
    r.sync(pkgbits::SYNC_BLOCK_STMT)
    r.open_scope()
    let stmts = r.stmts()
    r.close_scope()
    return stmts
}

function (r: &Reader).for_stmt(label_: &types::Sym) -> ir::Node {
    r.sync(pkgbits::SYNC_FOR_STMT)
    r.open_scope()
    if r.bool() {
        let pos = r.pos()
        let rang = ir::new_range_stmt(pos, nil, nil, nil, nil, false)
        rang.label = label_
        let (names, lhs) = r.assign_list()
        if lhs.length() >= 1 {
            rang.key = lhs[0]
            if lhs.length() >= 2 {
                rang.value = lhs[1]
            }
        }
        rang.def = r.init_defn(rang, names)
        rang.x = r.expr()
        if rang.x.type().is_map() {
            rang.r_type = r.rtype(pos)
        }
        if (rang.key != nil) and not ir::is_blank(rang.key) {
            (rang.key_type_word, rang.key_src_r_type) = r.conv_rtti(pos)
        }
        if (rang.value != nil) and not ir::is_blank(rang.value) {
            (rang.value_type_word, rang.value_src_r_type) = r.conv_rtti(pos)
        }
        rang.body = r.block_stmt()
        rang.distinct_vars = r.bool()
        r.close_another_scope()
        return rang
    }
    let pos_inner = r.pos()
    let init = r.stmt()
    let cond = r.opt_expr()
    let post = r.stmt()
    let body = r.block_stmt()
    let per_loop_vars = r.bool()
    r.close_another_scope()
    if ir::is_const(cond, constant::BOOL) and not ir::bool_val(cond) {
        return init
    }
    let stmt = ir::new_for_stmt(pos_inner, init, cond, post, body, per_loop_vars)
    stmt.label = label_
    return stmt
}

function (r: &Reader).if_stmt() -> ir::Node {
    r.sync(pkgbits::SYNC_IF_STMT)
    r.open_scope()
    let pos = r.pos()
    let init = r.stmts()
    let cond = r.expr()
    let static_cond = r.int()
    let mutable then: [ir::Node] = nil
    let mutable els: [ir::Node] = nil
    if static_cond >= 0 {
        then = r.block_stmt()
    } else {
        r.last_close_scope_pos = r.pos()
    }
    if static_cond <= 0 {
        els = r.stmts()
    }
    r.close_another_scope()
    if static_cond != 0 {
        if cond.op() != ir::OLITERAL {
            init.append(typecheck::stmt(ir::new_assign_stmt(pos, ir::blank_node, cond)))
        }
        init.append(then...)
        init.append(els...)
        return block(init)
    }
    let n = ir::new_if_stmt(pos, cond, then, els)
    n.set_init(init)
    return n
}

function (r: &Reader).select_stmt(label_: &types::Sym) -> ir::Node {
    r.sync(pkgbits::SYNC_SELECT_STMT)
    let pos = r.pos()
    let clauses = ([&ir::CommClause])::with_length(r.len())
    for i in 0..<clauses.length() {
        if i > 0 {
            r.close_scope()
        }
        r.open_scope()
        let pos_inner = r.pos()
        let mutable comm = r.stmt()
        let mutable body = r.stmts()
        {
            let (as_, ok) = try_as<&ir::AssignStmt>(comm)
            if ok and (as_.op() == ir::OAS) and not as_.def {
                {
                    let (conv, ok_inner) = try_as<&ir::ConvExpr>(as_.y)
                    if ok_inner and (conv.op() == ir::OCONVIFACE) {
                        base::assertf_at(conv.implicit(), conv.pos(), "expected implicit conversion: %v", conv)
                        let recv = conv.x
                        base::assertf_at(recv.op() == ir::ORECV, recv.pos(), "expected receive expression: %v", recv)
                        let tmp = r.temp(pos_inner, recv.type())
                        let tmp_as = ir::new_assign_stmt(pos_inner, tmp, recv)
                        tmp_as.def = true
                        tmp_as.ptr_init().append(ir::new_decl(pos_inner, ir::ODCL, tmp))
                        comm = tmp_as
                        conv.x = tmp
                        body = ([ir::Node]) { as_ }.extend(body)
                    }
                }
            }
        }
        {
            let (as2, ok_inner_2) = try_as<&ir::AssignListStmt>(comm)
            if ok_inner_2 and (as2.op() == ir::OAS2) {
                let init = ir::take_init(as2.rhs[0])
                base::assertf_at((init.length() == 1) and (init[0].op() == ir::OAS2_RECV), as2.pos(), "unexpected assignment: %+v", as2)
                comm = init[0]
                body = ([ir::Node]) { as2 }.extend(body)
            }
        }
        clauses[i] = ir::new_comm_stmt(pos_inner, comm, body)
    }
    if clauses.length() > 0 {
        r.close_scope()
    }
    let n = ir::new_select_stmt(pos, clauses)
    n.label = label_
    return n
}

function (r: &Reader).switch_stmt(label_: &types::Sym) -> ir::Node {
    r.sync(pkgbits::SYNC_SWITCH_STMT)
    r.open_scope()
    let pos = r.pos()
    let init = r.stmt()
    let mutable tag: ir::Node = nil
    let mutable ident: &ir::Ident = nil
    let mutable iface: &types::Type = nil
    if r.bool() {
        let pos_inner = r.pos()
        if r.bool() {
            ident = ir::new_ident(r.pos(), r.local_ident())
        }
        let x = r.expr()
        iface = x.type()
        tag = ir::new_type_switch_guard(pos_inner, ident, x)
    } else {
        tag = r.opt_expr()
    }
    let clauses = ([&ir::CaseClause])::with_length(r.len())
    for i in 0..<clauses.length() {
        if i > 0 {
            r.close_scope()
        }
        r.open_scope()
        let pos_inner_2 = r.pos()
        let mutable cases: [ir::Node] = nil
        let mutable rtypes: [ir::Node] = nil
        if iface != nil {
            cases = ([ir::Node])::with_length(r.len())
            if cases.length() == 0 {
                cases = nil
            }
            for i_inner in 0..<cases.length() {
                if r.bool() {
                    cases[i_inner] = typecheck::expr(assert_as<&ir::NilExpr>(types::builtin_pkg.lookup("nil").def))
                } else {
                    cases[i_inner] = r.expr_type()
                }
            }
        } else {
            cases = r.expr_list()
            if tag == nil {
                for (i_inner_2, cas) in cases {
                    if cas.type().is_empty_interface() {
                        while rtypes.length() < i_inner_2 {
                            rtypes = rtypes.appending(nil)
                        }
                        rtypes = rtypes.appending(reflectdata::type_ptr_at(cas.pos(), types::types[types::TBOOL]))
                    }
                }
            }
        }
        let clause = ir::new_case_stmt(pos_inner_2, cases, nil)
        clause.r_types = rtypes
        if ident != nil {
            let name = r.curfn.new_local(r.pos(), ident.sym(), r.typ())
            r.add_local(name)
            clause.var = name
            name.defn = tag
        }
        clause.body = r.stmts()
        clauses[i] = clause
    }
    if clauses.length() > 0 {
        r.close_scope()
    }
    r.close_scope()
    let n = ir::new_switch_stmt(pos, tag, clauses)
    n.label = label_
    if init != nil {
        n.set_init(([ir::Node]) { init })
    }
    return n
}

function (r: &Reader).label() -> &types::Sym {
    r.sync(pkgbits::SYNC_LABEL)
    let mutable name = r.string()
    if (r.inl_call != nil) and (name != "_") {
        name = fmt::sprintf("~%s·%d", name, inlgen)
    }
    return typecheck::lookup(name)
}

function (r: &Reader).opt_label() -> &types::Sym {
    r.sync(pkgbits::SYNC_OPT_LABEL)
    if r.bool() {
        return r.label()
    }
    return nil
}

// initDefn marks the given names as declared by defn and populates
// its Init field with ODCL nodes. It then reports whether any names
// were so declared, which can be used to initialize defn.Def.
function (r: &Reader).init_defn(defn: ir::InitNode, names: [&ir::Name]) -> boolean {
    if names.length() == 0 {
        return false
    }
    let init = ([ir::Node])::with_length(names.length())
    for (i, name) in names {
        name.defn = defn
        init[i] = ir::new_decl(name.pos(), ir::ODCL, name)
    }
    defn.set_init(init)
    return true
}

// expr reads and returns a typechecked expression.
function (r: &Reader).expr() -> ir::Node {
    let mutable res: ir::Node = nil
    _ = res
    function() {
        defer function() {
            if (res != nil) and (res.typecheck() == 0) {
                base::fatalf_at(res.pos(), "%v missed typecheck", res)
            }
        }()
        {
            let tag = (r.code(pkgbits::SYNC_EXPR) as CodeExpr)
            when tag is {
                _ => {
                    panic("unhandled expression")
                }
                EXPR_LOCAL => {
                    res = typecheck::expr(r.use_local())
                    return
                }
                EXPR_GLOBAL => {
                    res = typecheck::callee(r.obj())
                    return
                }
                EXPR_FUNC_INST => {
                    let (orig_pos, pos) = r.orig_pos()
                    let (wrapper_fn, base_fn, dict_ptr) = r.func_inst(pos)
                    if wrapper_fn != nil {
                        res = wrapper_fn
                        return
                    }
                    res = r.curry(orig_pos, false, base_fn, dict_ptr, nil)
                    return
                }
                EXPR_CONST => {
                    let pos_inner = r.pos()
                    let mutable typ = r.typ()
                    let val = fix_value(typ, r.value())
                    res = ir::new_basic_lit(pos_inner, typ, val)
                    return
                }
                EXPR_ZERO => {
                    let pos_inner_2 = r.pos()
                    let mutable typ_inner = r.typ()
                    res = ir::new_zero(pos_inner_2, typ_inner)
                    return
                }
                EXPR_COMP_LIT => {
                    res = r.comp_lit()
                    return
                }
                EXPR_FUNC_LIT => {
                    res = r.func_lit()
                    return
                }
                EXPR_FIELD_VAL => {
                    let mutable x = r.expr()
                    let pos_inner_3 = r.pos()
                    let sym = r.selector()
                    res = typecheck::x_dot_field(pos_inner_3, x, sym)
                    return
                }
                EXPR_METHOD_VAL => {
                    let mutable recv = r.expr()
                    let (orig_pos_inner, pos_inner_4) = r.orig_pos()
                    let (wrapper_fn_inner, base_fn_inner, dict_ptr_inner) = r.method_expr()
                    {
                        let (wrapper_fn_inner_2, ok) = try_as<&ir::SelectorExpr>(wrapper_fn_inner)
                        if ok and (wrapper_fn_inner_2.op() == ir::OMETHEXPR) {
                            if recv.type().has_shape() {
                                let mutable typ_inner_2 = wrapper_fn_inner_2.type().param(0).type
                                if not types::identical(typ_inner_2, recv.type()) {
                                    base::fatalf_at(wrapper_fn_inner_2.pos(), "receiver %L does not match %L", recv, wrapper_fn_inner_2)
                                }
                                recv = typecheck::expr(ir::new_conv_expr(recv.pos(), ir::OCONVNOP, typ_inner_2, recv))
                            }
                            let n = typecheck::x_dot_method(pos_inner_4, recv, wrapper_fn_inner_2.sel, false)
                            if n.selection != wrapper_fn_inner_2.selection {
                                assert(n.selection.sym == wrapper_fn_inner_2.selection.sym)
                                assert(types::identical(n.selection.type, wrapper_fn_inner_2.selection.type))
                                assert(types::identical(n.selection.type.recv().type, wrapper_fn_inner_2.selection.type.recv().type))
                            }
                            let wrapper = MethodValueWrapper { rcvr: n.x.type(), method: n.selection }
                            if r.imported_def() {
                                have_method_value_wrappers = have_method_value_wrappers.appending(wrapper)
                            } else {
                                need_method_value_wrappers = need_method_value_wrappers.appending(wrapper)
                            }
                            res = n
                            return
                        }
                    }
                    res = r.curry(orig_pos_inner, true, base_fn_inner, recv, dict_ptr_inner)
                    return
                }
                EXPR_METHOD_EXPR => {
                    let mutable recv_inner = r.typ()
                    let implicits = ([integer])::with_length(r.len())
                    for i in 0..<implicits.length() {
                        implicits[i] = r.len()
                    }
                    let mutable deref_inner: boolean = false
                    let mutable addr_inner: boolean = false
                    if r.bool() {
                        deref_inner = true
                    } else if r.bool() {
                        addr_inner = true
                    }
                    let (orig_pos_inner_2, pos_inner_5) = r.orig_pos()
                    let (wrapper_fn_inner_3, base_fn_inner_2, dict_ptr_inner_2) = r.method_expr()
                    if (wrapper_fn_inner_3 != nil) and (implicits.length() == 0) and not deref_inner and not addr_inner {
                        if not types::identical(recv_inner, wrapper_fn_inner_3.type().param(0).type) {
                            base::fatalf_at(pos_inner_5, "want receiver type %v, but have method %L", recv_inner, wrapper_fn_inner_3)
                        }
                        res = wrapper_fn_inner_3
                        return
                    }
                    {
                        let (method, ok_inner) = try_as<&ir::SelectorExpr>(wrapper_fn_inner_3)
                        if ok_inner and (method.op() == ir::OMETHEXPR) and not recv_inner.has_shape() {
                            res = typecheck::new_method_expr(pos_inner_5, recv_inner, method.sel)
                            return
                        }
                    }
                    res = r.method_expr_wrap(orig_pos_inner_2, recv_inner, implicits, deref_inner, addr_inner, base_fn_inner_2, dict_ptr_inner_2)
                    return
                }
                EXPR_INDEX => {
                    let mutable x_inner = r.expr()
                    let pos_inner_6 = r.pos()
                    let index = r.expr()
                    let n_inner = typecheck::expr(ir::new_index_expr(pos_inner_6, x_inner, index))
                    when n_inner.op() is {
                        ir::OINDEXMAP => {
                            let n_inner_2 = assert_as<&ir::IndexExpr>(n_inner)
                            n_inner_2.r_type = r.rtype(pos_inner_6)
                        }
                    }
                    res = n_inner
                    return
                }
                EXPR_SLICE => {
                    let mutable x_inner_2 = r.expr()
                    let pos_inner_7 = r.pos()
                    let index_inner: [ir::Node; 3] = ([ir::Node; 3])::zero()
                    for i_inner in 0..<index_inner.length() {
                        index_inner[i_inner] = r.opt_expr()
                    }
                    let mutable op = ir::OSLICE
                    if index_inner[2] != nil {
                        op = ir::OSLICE3
                    }
                    res = typecheck::expr(ir::new_slice_expr(pos_inner_7, op, x_inner_2, index_inner[0], index_inner[1], index_inner[2]))
                    return
                }
                EXPR_ASSERT => {
                    let mutable x_inner_3 = r.expr()
                    let pos_inner_8 = r.pos()
                    let mutable typ_inner_3 = r.expr_type()
                    let src_r_type = r.rtype(pos_inner_8)
                    {
                        let (mutable typ_inner_4, ok_inner_2) = try_as<&ir::DynamicType>(typ_inner_3)
                        if ok_inner_2 and (typ_inner_4.op() == ir::ODYNAMICTYPE) {
                            let assert_inner = ir::new_dynamic_type_assert_expr(pos_inner_8, ir::ODYNAMICDOTTYPE, x_inner_3, typ_inner_4.r_type)
                            assert_inner.src_r_type = src_r_type
                            assert_inner.i_tab = typ_inner_4.i_tab
                            res = typed(typ_inner_4.type(), assert_inner)
                            return
                        }
                    }
                    res = typecheck::expr(ir::new_type_assert_expr(pos_inner_8, x_inner_3, typ_inner_3.type()))
                    return
                }
                EXPR_UNARY_OP => {
                    let mutable op_inner = r.op()
                    let pos_inner_9 = r.pos()
                    let mutable x_inner_4 = r.expr()
                    when op_inner is {
                        ir::OADDR => {
                            res = typecheck::expr(typecheck::nod_addr_at(pos_inner_9, x_inner_4))
                            return
                        }
                        ir::ODEREF => {
                            res = typecheck::expr(ir::new_star_expr(pos_inner_9, x_inner_4))
                            return
                        }
                    }
                    res = typecheck::expr(ir::new_unary_expr(pos_inner_9, op_inner, x_inner_4))
                    return
                }
                EXPR_BINARY_OP => {
                    let mutable op_inner_2 = r.op()
                    let mutable x_inner_5 = r.expr()
                    let pos_inner_10 = r.pos()
                    let y = r.expr()
                    when op_inner_2 is {
                        ir::OANDAND, ir::OOROR => {
                            res = typecheck::expr(ir::new_logical_expr(pos_inner_10, op_inner_2, x_inner_5, y))
                            return
                        }
                        ir::OLSH, ir::ORSH => {
                            if ir::is_const_node(y) {
                                let val_inner = constant::to_int(y.val())
                                assert((val_inner.kind() == constant::INT) and (constant::sign(val_inner) >= 0))
                            }
                        }
                    }
                    res = typecheck::expr(ir::new_binary_expr(pos_inner_10, op_inner_2, x_inner_5, y))
                    return
                }
                EXPR_RECV => {
                    let mutable x_inner_6 = r.expr()
                    let pos_inner_11 = r.pos()
                    {
                        let (mutable i_inner_2, n_inner_3) = (0, r.len())
                        while i_inner_2 < n_inner_3 {
                            x_inner_6 = implicit(typecheck::dot_field(pos_inner_11, x_inner_6, r.len()))
                            i_inner_2 += 1
                        }
                    }
                    if r.bool() {
                        x_inner_6 = implicit(deref(pos_inner_11, x_inner_6.type().elem(), x_inner_6))
                    } else if r.bool() {
                        x_inner_6 = implicit(addr(pos_inner_11, x_inner_6))
                    }
                    res = x_inner_6
                    return
                }
                EXPR_CALL => {
                    let mutable fun: ir::Node = nil
                    let args: ir::Nodes = nil
                    if r.bool() {
                        let mutable recv_inner_2 = r.expr()
                        let (_, method_inner, dict_ptr_inner_3) = r.method_expr()
                        if recv_inner_2.type().is_interface() and (method_inner.op() == ir::OMETHEXPR) {
                            let method_inner_2 = assert_as<&ir::SelectorExpr>(method_inner)
                            fun = typecheck::x_dot_method(method_inner_2.pos(), recv_inner_2, method_inner_2.sel, true)
                        } else {
                            if recv_inner_2.type().is_interface() {
                                if base::flag.lower_m != 0 {
                                    base::warnf_at(method_inner.pos(), "imprecise interface call")
                                }
                            }
                            fun = method_inner
                            args.append(recv_inner_2)
                        }
                        if dict_ptr_inner_3 != nil {
                            args.append(dict_ptr_inner_3)
                        }
                    } else if r.bool() {
                        let pos_inner_12 = r.pos()
                        let (_, shaped_fn, dict_ptr_inner_4) = r.func_inst(pos_inner_12)
                        fun = shaped_fn
                        args.append(dict_ptr_inner_4)
                    } else {
                        fun = r.expr()
                    }
                    let pos_inner_13 = r.pos()
                    args.append(r.multi_expr()...)
                    let dots = r.bool()
                    let n_inner_4 = typecheck::call(pos_inner_13, fun, args, dots)
                    when n_inner_4.op() is {
                        ir::OAPPEND => {
                            let n_inner_5 = assert_as<&ir::CallExpr>(n_inner_4)
                            n_inner_5.r_type = r.rtype(pos_inner_13)
                            if n_inner_5.is_ddd {
                                {
                                    let (conv, ok_inner_3) = try_as<&ir::ConvExpr>(n_inner_5.args[1])
                                    if ok_inner_3 and (conv.op() == ir::OCONVNOP) and conv.implicit() {
                                        n_inner_5.args[1] = conv.x
                                    }
                                }
                            }
                        }
                        ir::OCOPY => {
                            let n_inner_6 = assert_as<&ir::BinaryExpr>(n_inner_4)
                            n_inner_6.r_type = r.rtype(pos_inner_13)
                        }
                        ir::ODELETE => {
                            let n_inner_7 = assert_as<&ir::CallExpr>(n_inner_4)
                            n_inner_7.r_type = r.rtype(pos_inner_13)
                        }
                        ir::OUNSAFESLICE => {
                            let n_inner_8 = assert_as<&ir::BinaryExpr>(n_inner_4)
                            n_inner_8.r_type = r.rtype(pos_inner_13)
                        }
                    }
                    res = n_inner_4
                    return
                }
                EXPR_MAKE => {
                    let pos_inner_14 = r.pos()
                    let mutable typ_inner_5 = r.expr_type()
                    let extra = r.exprs()
                    let n_inner_9 = assert_as<&ir::MakeExpr>(typecheck::expr(ir::new_call_expr(pos_inner_14, ir::OMAKE, nil, ([ir::Node]) { typ_inner_5 }.extend(extra))))
                    n_inner_9.r_type = r.rtype(pos_inner_14)
                    res = n_inner_9
                    return
                }
                EXPR_NEW => {
                    let pos_inner_15 = r.pos()
                    if r.bool() {
                        let mutable x_inner_7 = r.expr()
                        x_inner_7 = typecheck::default_lit(x_inner_7, nil)
                        let init: ir::Nodes = nil
                        let mutable addr_inner_2 = ir::new_addr_expr(pos_inner_15, r.temp_copy(pos_inner_15, x_inner_7, &init))
                        addr_inner_2.set_init(init)
                        res = typecheck::expr(addr_inner_2)
                        return
                    }
                    res = typecheck::expr(ir::new_unary_expr(pos_inner_15, ir::ONEW, r.expr_type()))
                    return
                }
                EXPR_SIZEOF => {
                    res = ir::new_uintptr(r.pos(), r.typ().size())
                    return
                }
                EXPR_ALIGNOF => {
                    res = ir::new_uintptr(r.pos(), r.typ().alignment())
                    return
                }
                EXPR_OFFSETOF => {
                    let pos_inner_16 = r.pos()
                    let mutable typ_inner_6 = r.typ()
                    types::calc_size(typ_inner_6)
                    let mutable offset: int64 = 0
                    {
                        let mutable i_inner_3 = r.len()
                        while i_inner_3 >= 0 {
                            let field = typ_inner_6.field(r.len())
                            offset += field.offset
                            typ_inner_6 = field.type
                            i_inner_3 -= 1
                        }
                    }
                    res = ir::new_uintptr(pos_inner_16, offset)
                    return
                }
                EXPR_RESHAPE => {
                    let mutable typ_inner_7 = r.typ()
                    let mutable x_inner_8 = r.expr()
                    if types::identical_strict(x_inner_8.type(), typ_inner_7) {
                        res = x_inner_8
                        return
                    }
                    if (x_inner_8.type() == types::untyped_bool) and typ_inner_7.is_boolean() {
                        res = x_inner_8
                        return
                    }
                    base::assertf_at(x_inner_8.type().has_shape() or typ_inner_7.has_shape(), x_inner_8.pos(), "%L and %v are not shape types", x_inner_8, typ_inner_7)
                    base::assertf_at(types::identical(x_inner_8.type(), typ_inner_7), x_inner_8.pos(), "%L is not shape-identical to %v", x_inner_8, typ_inner_7)
                    base::assertf_at(ir::has_unique_pos(x_inner_8), x_inner_8.pos(), "cannot call SetType(%v) on %L", typ_inner_7, x_inner_8)
                    if base::debug.reshape != 0 {
                        base::warnf_at(x_inner_8.pos(), "reshaping %L to %v", x_inner_8, typ_inner_7)
                    }
                    x_inner_8.set_type(typ_inner_7)
                    {
                        let (call, ok_inner_4) = try_as<&ir::CallExpr>(x_inner_8)
                        if ok_inner_4 {
                            call.reshape = true
                        }
                    }
                    res = x_inner_8
                    return
                }
                EXPR_CONVERT => {
                    let implicit_inner = r.bool()
                    let mutable typ_inner_8 = r.typ()
                    let pos_inner_17 = r.pos()
                    let (type_word, src_r_type_inner) = r.conv_rtti(pos_inner_17)
                    let dst_type_param = r.bool()
                    let identical = r.bool()
                    let mutable x_inner_9 = r.expr()
                    if dst_type_param and ir::is_const_node(x_inner_9) {
                        {
                            let v = typecheck::convert_val(x_inner_9.val(), typ_inner_8, false)
                            if v.kind() != constant::UNKNOWN {
                                x_inner_9 = ir::new_basic_lit(x_inner_9.pos(), typ_inner_8, v)
                                let n_inner_10 = implicit(ir::new_conv_expr(pos_inner_17, ir::OCONVNOP, typ_inner_8, x_inner_9))
                                n_inner_10.set_typecheck(1)
                                res = n_inner_10
                                return
                            }
                        }
                    }
                    x_inner_9 = typecheck::default_lit(x_inner_9, typ_inner_8)
                    let ce = ir::new_conv_expr(pos_inner_17, ir::OCONV, typ_inner_8, x_inner_9)
                    (ce.type_word, ce.src_r_type) = (type_word, src_r_type_inner)
                    if implicit_inner {
                        ce.set_implicit(true)
                    }
                    let n_inner_11 = typecheck::expr(ce)
                    if not identical {
                        {
                            let (n_inner_12, ok_inner_5) = try_as<&ir::ConvExpr>(n_inner_11)
                            if ok_inner_5 and (n_inner_12.op() == ir::OCONVNOP) and n_inner_12.type().is_interface() and not n_inner_12.type().is_empty_interface() and (n_inner_12.type().has_shape() or n_inner_12.x.type().has_shape()) {
                                n_inner_12.set_op(ir::OCONVIFACE)
                            }
                        }
                    }
                    res = n_inner_11
                    return
                }
                EXPR_RUNTIME_BUILTIN => {
                    let builtin = typecheck::lookup_runtime(r.string())
                    res = builtin
                    return
                }
            }
        }
    }()
    return res
}

// funcInst reads an instantiated function reference, and returns
// three (possibly nil) expressions related to it:
//
// baseFn is always non-nil: it's either a function of the appropriate
// type already, or it has an extra dictionary parameter as the first
// parameter.
//
// If dictPtr is non-nil, then it's a dictionary argument that must be
// passed as the first argument to baseFn.
//
// If wrapperFn is non-nil, then it's either the same as baseFn (if
// dictPtr is nil), or it's semantically equivalent to currying baseFn
// to pass dictPtr. (wrapperFn is nil when dictPtr is an expression
// that needs to be computed dynamically.)
//
// For callers that are creating a call to the returned function, it's
// best to emit a call to baseFn, and include dictPtr in the arguments
// list as appropriate.
//
// For callers that want to return the function without invoking it,
// they may return wrapperFn if it's non-nil; but otherwise, they need
// to create their own wrapper.
function (r: &Reader).func_inst(pos: src::XPos) -> (ir::Node, ir::Node, ir::Node) {
    let mutable wrapper_fn: ir::Node = nil
    let mutable base_fn: ir::Node = nil
    let mutable dict_ptr: ir::Node = nil
    let mutable implicits: [&types::Type] = nil
    if r.dict != nil {
        implicits = r.dict.targs
    }
    if r.bool() {
        let idx = r.len()
        let info = r.dict.subdicts[idx]
        let explicits = r.p.typ_list_idx(info.explicits, r.dict)
        base_fn = assert_as<&ir::Name>(r.p.obj_idx(info.idx, implicits, explicits, true))
        let dict_ptr_type = base_fn.type().param(0).type
        dict_ptr = typecheck::expr(ir::new_conv_expr(pos, ir::OCONVNOP, dict_ptr_type, r.dict_word(pos, r.dict.subdicts_offset() + idx)))
        return (wrapper_fn, base_fn, dict_ptr)
    }
    let info_inner = r.obj_info()
    let explicits_inner = r.p.typ_list_idx(info_inner.explicits, r.dict)
    wrapper_fn = assert_as<&ir::Name>(r.p.obj_idx(info_inner.idx, implicits, explicits_inner, false))
    base_fn = assert_as<&ir::Name>(r.p.obj_idx(info_inner.idx, implicits, explicits_inner, true))
    let dict_name = r.p.obj_dict_name(info_inner.idx, implicits, explicits_inner)
    dict_ptr = typecheck::expr(ir::new_addr_expr(pos, dict_name))
    return (wrapper_fn, base_fn, dict_ptr)
}

function (pr: &PkgReader).obj_dict_name(idx: Index, implicits: [&types::Type], explicits: [&types::Type]) -> &ir::Name {
    let rname = pr.new_reader(pkgbits::SECTION_NAME, idx, pkgbits::SYNC_OBJECT1)
    let (_, sym) = rname.qualified_ident()
    let tag = (rname.code(pkgbits::SYNC_CODE_OBJ) as pkgbits::CodeObj)
    if rname.version().has(pkgbits::EXPLICIT_EXPORT) {
        let exp = rname.bool()
        if exp or (sym.pkg != types::local_pkg) {
            sym.set_exported(exp)
        }
    }
    if tag == pkgbits::OBJ_STUB {
        assert(not sym.is_blank())
        {
            let (pri, ok) = obj_reader[sym]
            if ok {
                return pri.pr.obj_dict_name(pri.idx, nil, explicits)
            }
        }
        base::fatalf("unresolved stub: %v", sym)
    }
    let (dict, err) = pr.obj_dict_idx(sym, idx, implicits, explicits, false)
    if err != nil {
        base::fatalf("%v", err)
    }
    return pr.dict_name_of(dict)
}

// curry returns a function literal that calls fun with arg0 and
// (optionally) arg1, accepting additional arguments to the function
// literal as necessary to satisfy fun's signature.
//
// If nilCheck is true and arg0 is an interface value, then it's
// checked to be non-nil as an initial step at the point of evaluating
// the function literal itself.
function (r: &Reader).curry(orig_pos: src::XPos, iface_hack: boolean, fun: ir::Node, arg0: ir::Node, arg1: ir::Node) -> ir::Node {
    let captured: ir::Nodes = nil
    captured.append(fun, arg0)
    if arg1 != nil {
        captured.append(arg1)
    }
    let (mutable params, results) = synthetic_sig(fun.type())
    params = params[captured.length() - 1..]
    let typ = types::new_signature(nil, params, results)
    let add_body = function(pos: src::XPos, r_inner: &Reader, captured_inner: [ir::Node]) {
        let fun_inner = captured_inner[0]
        let args: ir::Nodes = nil
        args.append(captured_inner[1..]...)
        args.append(r_inner.synthetic_args()...)
        r_inner.synthetic_tail_call(pos, fun_inner, args)
    }
    return r.synthetic_closure(orig_pos, typ, iface_hack, captured, add_body)
}

// methodExprWrap returns a function literal that changes method's
// first parameter's type to recv, and uses implicits/deref/addr to
// select the appropriate receiver parameter to pass to method.
function (r: &Reader).method_expr_wrap(orig_pos: src::XPos, recv: &types::Type, implicits: [integer], deref_inner: boolean, addr_inner: boolean, method: ir::Node, dict_ptr: ir::Node) -> ir::Node {
    let captured: ir::Nodes = nil
    captured.append(method)
    let (mutable params, results) = synthetic_sig(method.type())
    params[0].type = recv
    if dict_ptr != nil {
        captured.append(dict_ptr)
        params = params[..<1].extend(params[2..])
    }
    let typ = types::new_signature(nil, params, results)
    let add_body = function(pos: src::XPos, r_inner: &Reader, captured_inner: [ir::Node]) {
        let fn = captured_inner[0]
        let mutable args = r_inner.synthetic_args()
        {
            let mutable arg = args[0]
            for ix in implicits {
                arg = implicit(typecheck::dot_field(pos, arg, ix))
            }
            if deref_inner {
                arg = implicit(deref(pos, arg.type().elem(), arg))
            } else if addr_inner {
                arg = implicit(addr(pos, arg))
            }
            args[0] = arg
        }
        if dict_ptr != nil {
            let new_args = ([ir::Node])::with_length(args.length() + 1)
            new_args[0] = args[0]
            new_args[1] = captured_inner[1]
            new_args[2..].copy_from(args[1..])
            args = new_args
        }
        r_inner.synthetic_tail_call(pos, fn, args)
    }
    return r.synthetic_closure(orig_pos, typ, false, captured, add_body)
}

// syntheticClosure constructs a synthetic function literal for
// currying dictionary arguments. origPos is the position used for the
// closure, which must be a non-inlined position. typ is the function
// literal's signature type.
//
// captures is a list of expressions that need to be evaluated at the
// point of function literal evaluation and captured by the function
// literal. If ifaceHack is true and captures[1] is an interface type,
// it's checked to be non-nil after evaluation.
//
// addBody is a callback function to populate the function body. The
// list of captured values passed back has the captured variables for
// use within the function literal, corresponding to the expressions
// in captures.
function (r: &Reader).synthetic_closure(orig_pos: src::XPos, typ: &types::Type, iface_hack: boolean, captures: ir::Nodes, add_body: (pos: src::XPos, r: &Reader, captured: [ir::Node]) -> unit) -> ir::Node {
    let is_safe = function(n: ir::Node) -> boolean {
        if (n.op() == ir::ONAME) and (assert_as<&ir::Name>(n).class == ir::PFUNC) {
            return true
        }
        if n.op() == ir::OMETHEXPR {
            return true
        }
        return false
    }
    let fn = r.inl_closure_func(orig_pos, typ, ir::OCLOSURE)
    fn.set_wrapper(true)
    let clo = fn.o_closure
    let inl_pos = clo.pos()
    let init: ir::Nodes = nil
    for (i, n_inner) in captures {
        if is_safe(n_inner) {
            continue
        }
        let tmp = r.temp_copy(inl_pos, n_inner, &init)
        ir::new_closure_var(orig_pos, fn, tmp)
        if iface_hack and (i == 1) and n_inner.type().is_interface() {
            let check = ir::new_unary_expr(inl_pos, ir::OCHECKNIL, ir::new_unary_expr(inl_pos, ir::OITAB, tmp))
            init.append(typecheck::stmt(check))
        }
    }
    let pri = PkgReaderIndex { synthetic: function(pos: src::XPos, r_inner: &Reader) {
        let captured = ([ir::Node])::with_length(captures.length())
        let mutable next = 0
        for (i_inner, n_inner_2) in captures {
            if is_safe(n_inner_2) {
                captured[i_inner] = n_inner_2
            } else {
                captured[i_inner] = r_inner.closure_vars[next]
                next += 1
            }
        }
        assert(next == r_inner.closure_vars.length())
        add_body(orig_pos, r_inner, captured)
    } }
    body_reader[fn] = pri
    pri.func_body(fn)
    return ir::init_expr(init, clo)
}

//x:linkname synthetic_sig cmd/compile/internal/noder.syntheticSig
// syntheticSig duplicates and returns the params and results lists
// for sig, but renaming anonymous parameters so they can be assigned
// ir.Names.
function synthetic_sig(sig: &types::Type) -> ([&types::Field], [&types::Field]) {
    let clone = function(params_inner: [&types::Field]) -> [&types::Field] {
        let res = ([&types::Field])::with_length(params_inner.length())
        for (i, param) in params_inner {
            res[i] = types::new_field(base::autogenerated_pos, param.sym, param.type)
            res[i].set_is_ddd(param.is_ddd())
        }
        return res
    }
    return (clone(sig.params()), clone(sig.results()))
}

function (r: &Reader).opt_expr() -> ir::Node {
    if r.bool() {
        return r.expr()
    }
    return nil
}

// methodExpr reads a method expression reference, and returns three
// (possibly nil) expressions related to it:
//
// baseFn is always non-nil: it's either a function of the appropriate
// type already, or it has an extra dictionary parameter as the second
// parameter (i.e., immediately after the promoted receiver
// parameter).
//
// If dictPtr is non-nil, then it's a dictionary argument that must be
// passed as the second argument to baseFn.
//
// If wrapperFn is non-nil, then it's either the same as baseFn (if
// dictPtr is nil), or it's semantically equivalent to currying baseFn
// to pass dictPtr. (wrapperFn is nil when dictPtr is an expression
// that needs to be computed dynamically.)
//
// For callers that are creating a call to the returned method, it's
// best to emit a call to baseFn, and include dictPtr in the arguments
// list as appropriate.
//
// For callers that want to return a method expression without
// invoking it, they may return wrapperFn if it's non-nil; but
// otherwise, they need to create their own wrapper.
function (r: &Reader).method_expr() -> (ir::Node, ir::Node, ir::Node) {
    let recv = r.typ()
    let mutable sig: &types::Type = nil
    let generic = r.version().has(pkgbits::GENERIC_METHODS) and r.bool()
    if not generic {
        sig = typecheck::new_method_type(r.typ(), recv)
    }
    let pos = r.pos()
    let sym = r.selector()
    if r.bool() {
        let idx = r.len()
        let word = r.dict_word(pos, r.dict.type_param_method_exprs_offset() + idx)
        let fn = typecheck::expr(ir::new_conv_expr(pos, ir::OCONVNOP, sig, ir::new_addr_expr(pos, word)))
        return (fn, fn, nil)
    }
    if r.bool() {
        let idx_inner = r.len()
        let info = r.dict.subdicts[idx_inner]
        let explicits = r.p.typ_list_idx(info.explicits, r.dict)
        let shaped_obj = assert_as<&ir::Name>(r.p.obj_idx(info.idx, nil, explicits, true))
        let shaped_fn = shaped_method_expr(pos, shaped_obj, sym)
        let dict_ptr_type = shaped_fn.type().param(1).type
        let dict_ptr_inner = typecheck::expr(ir::new_conv_expr(pos, ir::OCONVNOP, dict_ptr_type, r.dict_word(pos, r.dict.subdicts_offset() + idx_inner)))
        return (nil, shaped_fn, dict_ptr_inner)
    }
    if r.bool() {
        let info_inner = r.obj_info()
        let explicits_inner = r.p.typ_list_idx(info_inner.explicits, r.dict)
        let shaped_obj_inner = assert_as<&ir::Name>(r.p.obj_idx(info_inner.idx, nil, explicits_inner, true))
        let shaped_fn_inner = shaped_method_expr(pos, shaped_obj_inner, sym)
        let dict = r.p.obj_dict_name(info_inner.idx, nil, explicits_inner)
        let dict_ptr_inner_2 = typecheck::expr(ir::new_addr_expr(pos, dict))
        if not types::identical(dict_ptr_inner_2.type(), shaped_fn_inner.type().param(1).type) {
            base::fatalf_at(pos, "dict %L, but shaped method %L", dict, shaped_fn_inner)
        }
        if not generic {
            base::assertf_at(not recv.has_shape(), pos, "shaped receiver %v", recv)
            let wrapper_fn_inner = typecheck::new_method_expr(pos, recv, sym)
            base::assertf_at(types::identical(sig, wrapper_fn_inner.type()), pos, "wrapper %L does not have type %v", wrapper_fn_inner, sig)
            return (wrapper_fn_inner, shaped_fn_inner, dict_ptr_inner_2)
        } else {
            return (nil, shaped_fn_inner, dict_ptr_inner_2)
        }
    }
    base::assertf_at(not recv.has_shape() or recv.is_interface(), pos, "shaped receiver %v", recv)
    let fn_inner = typecheck::new_method_expr(pos, recv, sym)
    return (fn_inner, fn_inner, nil)
}

//x:linkname shaped_method_expr cmd/compile/internal/noder.shapedMethodExpr
// shapedMethodExpr creates an OMETHEXPR for obj using sym.
//
// If obj is an OTYPE, it must refer to a generic type. If obj is an ONAME,
// it must refer to a generic method. In either case, sym.Name must be the
// unqualified name of the method.
//
// For example, given:
//
//	package p
//
//	type T[P any] struct {}
//
//	func (T[P]) m() {}
//	func (T[P]) n[Q any]() {}
//
// then, using S as go.shape.int:
//   - in T[int].m,      obj is T[S]      and sym.Name is "m".
//   - in T[int].n[int], obj is T[S].n[S] and sym.Name is "n".
//
// Note that we could have pushed dictionaries down to methods in every case,
// but since non-generic methods will always share the same "type environment"
// as their defining type, we can optimize by reusing the type's dictionary.
function shaped_method_expr(pos: src::XPos, obj_inner: &ir::Name, sym: &types::Sym) -> ir::Node {
    if obj_inner.op() == ir::OTYPE {
        let typ = obj_inner.type()
        assert(typ.has_shape())
        let method = function() -> &types::Field {
            for m in typ.methods() {
                if m.sym == sym {
                    return m
                }
            }
            base::fatalf_at(pos, "failed to find method %v in shaped type %v", sym, typ)
            panic("unreachable")
        }()
        return typecheck::new_method_expr(pos, method.type.recv().type, sym)
    } else {
        assert((obj_inner.op() == ir::ONAME) and (obj_inner.class == ir::PFUNC))
        let typ_inner = obj_inner.type()
        assert(typ_inner.has_shape())
        let lsym = obj_inner.linksym().name
        let idx = function() -> integer {
            let (mutable depth, mutable i) = (0, lsym.length() - 1)
            loop {
                when lsym[i] is {
                    ']' => {
                        depth += 1
                    }
                    '[' => {
                        depth -= 1
                    }
                }
                if depth == 0 {
                    return i
                }
                i -= 1
            }
        }()
        let msym = sym.pkg.lookup(lsym[idx - sym.name.length()..])
        let m_inner = types::new_field(obj_inner.pos(), msym, typ_inner)
        m_inner.nname = obj_inner
        let n = ir::new_selector_expr(pos, ir::OMETHEXPR, ir::type_node(typ_inner.recv().type), msym)
        n.selection = m_inner
        n.set_type(typecheck::new_method_type(typ_inner, typ_inner.recv().type))
        n.set_typecheck(1)
        return n
    }
}

function (r: &Reader).multi_expr() -> [ir::Node] {
    r.sync(pkgbits::SYNC_MULTI_EXPR)
    if r.bool() {
        let pos = r.pos()
        let expr = r.expr()
        let results = ([ir::Node])::with_length(r.len())
        let as_ = ir::new_assign_list_stmt(pos, ir::OAS2, nil, ([ir::Node]) { expr })
        as_.def = true
        for i in 0..<results.length() {
            let tmp = r.temp(pos, r.typ())
            tmp.defn = as_
            as_.ptr_init().append(ir::new_decl(pos, ir::ODCL, tmp))
            as_.lhs.append(tmp)
            let mutable res = (tmp as ir::Node)
            if r.bool() {
                let n = ir::new_conv_expr(pos, ir::OCONV, r.typ(), res)
                (n.type_word, n.src_r_type) = r.conv_rtti(pos)
                n.set_implicit(true)
                res = typecheck::expr(n)
            }
            results[i] = res
        }
        results[0] = ir::init_expr(([ir::Node]) { typecheck::stmt(as_) }, results[0])
        return results
    }
    let exprs = ([ir::Node])::with_length(r.len())
    if exprs.length() == 0 {
        return nil
    }
    for i_inner in 0..<exprs.length() {
        exprs[i_inner] = r.expr()
    }
    return exprs
}

// temp returns a new autotemp of the specified type.
function (r: &Reader).temp(pos: src::XPos, typ: &types::Type) -> &ir::Name {
    return typecheck::temp_at(pos, r.curfn, typ)
}

// tempCopy declares and returns a new autotemp initialized to the
// value of expr.
function (r: &Reader).temp_copy(pos: src::XPos, expr: ir::Node, init: &ir::Nodes) -> &ir::Name {
    let tmp = r.temp(pos, expr.type())
    init.append(typecheck::stmt(ir::new_decl(pos, ir::ODCL, tmp)))
    let assign = ir::new_assign_stmt(pos, tmp, expr)
    assign.def = true
    init.append(typecheck::stmt(assign))
    tmp.defn = assign
    return tmp
}

function (r: &Reader).comp_lit() -> ir::Node {
    r.sync(pkgbits::SYNC_COMP_LIT)
    let pos = r.pos()
    let typ0 = r.typ()
    let mutable typ = typ0
    if typ.is_ptr() {
        typ = typ.elem()
    }
    if typ.kind() == types::TFORW {
        base::fatalf_at(pos, "unresolved composite literal type: %v", typ)
    }
    let mutable rtype: ir::Node = nil
    if typ.is_map() {
        rtype = r.rtype(pos)
    }
    let mutable elems: [ir::Node] = nil
    if r.version().has(pkgbits::COMPACT_COMP_LITERALS) {
        let n = r.int()
        elems = ([ir::Node])::with_length(__x_max__(n, -n))
        when typ.kind() is {
            _ => {
                base::fatalf_at(pos, "unexpected composite literal type: %v", typ)
            }
            types::TARRAY => {
                r.array_elems(n >= 0, elems)
            }
            types::TMAP => {
                r.map_elems(elems)
            }
            types::TSLICE => {
                r.array_elems(n >= 0, elems)
            }
            types::TSTRUCT => {
                r.struct_elems(typ, n >= 0, elems)
            }
        }
    } else {
        elems = ([ir::Node])::with_length(r.len())
        let is_struct = typ.kind() == types::TSTRUCT
        for i in 0..<elems.length() {
            let mutable elemp = &elems[i]
            if is_struct {
                let sk = ir::new_struct_key_expr(r.pos(), typ.field(r.len()), nil)
                (*elemp, elemp) = (sk, &sk.value)
            } else if r.bool() {
                let kv = ir::new_key_expr(r.pos(), r.expr(), nil)
                (*elemp, elemp) = (kv, &kv.value)
            }
            *elemp = r.expr()
        }
    }
    let mutable lit = typecheck::expr(ir::new_comp_lit_expr(pos, ir::OCOMPLIT, typ, elems))
    if rtype != nil {
        let mutable lit_inner = assert_as<&ir::CompLitExpr>(lit)
        lit_inner.r_type = rtype
    }
    if typ0.is_ptr() {
        lit = typecheck::expr(typecheck::nod_addr_at(pos, lit))
        lit.set_type(typ0)
    }
    return lit
}

function (r: &Reader).array_elems(values_only: boolean, elems: [ir::Node]) {
    if values_only {
        for i in 0..<elems.length() {
            elems[i] = r.expr()
        }
        return
    }
    for i_inner in 0..<elems.length() {
        if r.bool() {
            let kv = ir::new_key_expr(r.pos(), r.expr(), nil)
            kv.value = r.expr()
            elems[i_inner] = kv
        } else {
            elems[i_inner] = r.expr()
        }
    }
}

function (r: &Reader).map_elems(elems: [ir::Node]) {
    for i in 0..<elems.length() {
        let kv = ir::new_key_expr(r.pos(), r.expr(), nil)
        kv.value = r.expr()
        elems[i] = kv
    }
}

function (r: &Reader).struct_elems(mutable typ: &types::Type, values_only: boolean, elems: [ir::Node]) {
    if values_only {
        for i in 0..<elems.length() {
            let sk = ir::new_struct_key_expr(r.pos(), typ.field(i), nil)
            sk.value = r.expr()
            elems[i] = sk
        }
        return
    }
    for i_inner in 0..<elems.length() {
        let pos = r.pos()
        let mutable fld: &types::Field = nil
        {
            let n = r.int()
            if n < 0 {
                let mutable typ_inner = typ
                for _ in 0..<-n {
                    fld = typ_inner.field(r.int())
                    typ_inner = fld.type
                }
            } else {
                fld = typ.field(n)
            }
        }
        let sk_inner = ir::new_struct_key_expr(pos, fld, nil)
        sk_inner.value = r.expr()
        elems[i_inner] = sk_inner
    }
}

function (r: &Reader).func_lit() -> ir::Node {
    r.sync(pkgbits::SYNC_FUNC_LIT)
    r.suppress_inl_pos += 1
    let orig_pos = r.pos()
    let sig = r.signature(nil)
    r.suppress_inl_pos -= 1
    let mutable why = ir::OCLOSURE
    if r.bool() {
        why = ir::ORANGE
    }
    let fn = r.inl_closure_func(orig_pos, sig, why)
    fn.closure_vars = ([&ir::Name])::with_capacity(r.len())
    while fn.closure_vars.length() < fn.closure_vars.capacity() {
        ir::new_closure_var(r.pos(), fn, r.use_local())
    }
    {
        let param = r.dict_param
        if param != nil {
            ir::new_closure_var(param.pos(), fn, param)
        }
    }
    r.add_body(fn, nil)
    return fn.o_closure
}

// inlClosureFunc constructs a new closure function, but correctly
// handles inlining.
function (r: &Reader).inl_closure_func(orig_pos: src::XPos, sig: &types::Type, why: ir::Op) -> &ir::Func {
    let mutable curfn = r.inl_caller
    if curfn == nil {
        curfn = r.curfn
    }
    let mutable gen: integer = 0
    if why == ir::ORANGE {
        r.range_lit_gen += 1
        gen = r.range_lit_gen
    } else {
        r.func_lit_gen += 1
        gen = r.func_lit_gen
    }
    return ir::new_closure_func(orig_pos, r.inl_pos(orig_pos), why, sig, curfn, typecheck::target, gen)
}

function (r: &Reader).expr_list() -> [ir::Node] {
    r.sync(pkgbits::SYNC_EXPR_LIST)
    return r.exprs()
}

function (r: &Reader).exprs() -> [ir::Node] {
    r.sync(pkgbits::SYNC_EXPRS)
    let nodes = ([ir::Node])::with_length(r.len())
    if nodes.length() == 0 {
        return nil
    }
    for i in 0..<nodes.length() {
        nodes[i] = r.expr()
    }
    return nodes
}

// dictWord returns an expression to return the specified
// uintptr-typed word from the dictionary parameter.
function (r: &Reader).dict_word(pos: src::XPos, idx: integer) -> ir::Node {
    base::assertf_at(r.dict_param != nil, pos, "expected dictParam in %v", r.curfn)
    return typecheck::expr(ir::new_index_expr(pos, r.dict_param, ir::new_int(pos, (idx as int64))))
}

// rttiWord is like dictWord, but converts it to *byte (the type used
// internally to represent *runtime._type and *runtime.itab).
function (r: &Reader).rtti_word(pos: src::XPos, idx: integer) -> ir::Node {
    return typecheck::expr(ir::new_conv_expr(pos, ir::OCONVNOP, types::new_ptr(types::types[types::TUINT8]), r.dict_word(pos, idx)))
}

// rtype reads a type reference from the element bitstream, and
// returns an expression of type *runtime._type representing that
// type.
function (r: &Reader).rtype(pos: src::XPos) -> ir::Node {
    let (_, rtype) = r.rtype0(pos)
    return rtype
}

function (r: &Reader).rtype0(pos: src::XPos) -> (&types::Type, ir::Node) {
    let mutable typ: &types::Type = nil
    let mutable rtype: ir::Node = nil
    r.sync(pkgbits::SYNC_R_TYPE)
    if r.bool() {
        let idx = r.len()
        let info = r.dict.rtypes[idx]
        typ = r.p.typ_idx(info, r.dict, true)
        rtype = r.rtti_word(pos, r.dict.rtypes_offset() + idx)
        return (typ, rtype)
    }
    typ = r.typ()
    rtype = reflectdata::type_ptr_at(pos, typ)
    return (typ, rtype)
}

// varDictIndex populates name.DictIndex if name is a derived type.
function (r: &Reader).var_dict_index(name: &ir::Name) {
    if r.bool() {
        let idx = 1 + r.dict.rtypes_offset() + r.len()
        if ((idx as uint16) as integer) != idx {
            base::fatalf_at(name.pos(), "DictIndex overflow for %v: %v", name, idx)
        }
        name.dict_index = (idx as uint16)
    }
}

// itab returns a (typ, iface) pair of types.
//
// typRType and ifaceRType are expressions that evaluate to the
// *runtime._type for typ and iface, respectively.
//
// If typ is a concrete type and iface is a non-empty interface type,
// then itab is an expression that evaluates to the *runtime.itab for
// the pair. Otherwise, itab is nil.
function (r: &Reader).itab(pos: src::XPos) -> (&types::Type, ir::Node, &types::Type, ir::Node, ir::Node) {
    let mutable typ: &types::Type = nil
    let mutable typ_r_type: ir::Node = nil
    let mutable iface: &types::Type = nil
    let mutable iface_r_type: ir::Node = nil
    let mutable itab: ir::Node = nil
    (typ, typ_r_type) = r.rtype0(pos)
    (iface, iface_r_type) = r.rtype0(pos)
    let mutable idx = -1
    if r.bool() {
        idx = r.len()
    }
    if not typ.is_interface() and iface.is_interface() and not iface.is_empty_interface() {
        if idx >= 0 {
            itab = r.rtti_word(pos, r.dict.itabs_offset() + idx)
        } else {
            base::assertf_at(not typ.has_shape(), pos, "%v is a shape type", typ)
            base::assertf_at(not iface.has_shape(), pos, "%v is a shape type", iface)
            let lsym = reflectdata::i_tab_lsym(typ, iface)
            itab = typecheck::linksym_addr(pos, lsym, types::types[types::TUINT8])
        }
    }
    return (typ, typ_r_type, iface, iface_r_type, itab)
}

// convRTTI returns expressions appropriate for populating an
// ir.ConvExpr's TypeWord and SrcRType fields, respectively.
function (r: &Reader).conv_rtti(pos: src::XPos) -> (ir::Node, ir::Node) {
    let mutable type_word: ir::Node = nil
    let mutable src_r_type: ir::Node = nil
    r.sync(pkgbits::SYNC_CONV_RTTI)
    let (src_inner, src_r_type0, dst, dst_r_type, itab) = r.itab(pos)
    if not dst.is_interface() {
        return (type_word, src_r_type)
    }
    when {
        dst.is_empty_interface() => {
            if not src_inner.is_interface() {
                type_word = src_r_type0
            }
        }
        not src_inner.is_interface() => {
            type_word = itab
        }
        _ => {
            type_word = dst_r_type
        }
    }
    if not src_inner.is_interface() {
        src_r_type = src_r_type0
    }
    return (type_word, src_r_type)
}

function (r: &Reader).expr_type() -> ir::Node {
    r.sync(pkgbits::SYNC_EXPR_TYPE)
    let pos = r.pos()
    let mutable typ: &types::Type = nil
    let mutable rtype: ir::Node = nil
    let mutable itab: ir::Node = nil
    if r.bool() {
        (typ, rtype, _, _, itab) = r.itab(pos)
        if not typ.is_interface() {
            rtype = nil
        }
    } else {
        (typ, rtype) = r.rtype0(pos)
        if not r.bool() {
            return ir::type_node(typ)
        }
    }
    let mutable dt = ir::new_dynamic_type(pos, rtype)
    dt.i_tab = itab
    dt = assert_as<&ir::DynamicType>(typed(typ, dt))
    {
        let st = dt.to_static()
        if st != nil {
            return st
        }
    }
    return dt
}

function (r: &Reader).op() -> ir::Op {
    r.sync(pkgbits::SYNC_OP)
    return (r.len() as ir::Op)
}

function (r: &Reader).pkg_init(self: &types::Pkg, target: &ir::Package) {
    let cx_pragmas = ([[string]])::with_length(r.len())
    for i in 0..<cx_pragmas.length() {
        cx_pragmas[i] = r.strings()
    }
    target.cx_pragmas = cx_pragmas
    r.pkg_init_order(target)
    r.pkg_decls(target)
    r.sync(pkgbits::SYNC_EOF)
}

// pkgInitOrder creates a synthetic init function to handle any
// package-scope initialization statements.
function (r: &Reader).pkg_init_order(target: &ir::Package) {
    let init_order = ([ir::Node])::with_length(r.len())
    if init_order.length() == 0 {
        return
    }
    let pos = base::autogenerated_pos
    base::pos = pos
    let fn = ir::new_func(pos, pos, typecheck::lookup(".pkginit"), types::new_signature(nil, nil, nil))
    fn.set_is_package_init(true)
    fn.set_inlinability_checked(true)
    typecheck::decl_func(fn)
    r.curfn = fn
    for i in 0..<init_order.length() {
        let lhs = ([ir::Node])::with_length(r.len())
        for j in 0..<lhs.length() {
            lhs[j] = r.obj()
        }
        let rhs = r.expr()
        let pos_inner = lhs[0].pos()
        let mutable as_: ir::Node = nil
        if lhs.length() == 1 {
            as_ = typecheck::stmt(ir::new_assign_stmt(pos_inner, lhs[0], rhs))
        } else {
            as_ = typecheck::stmt(ir::new_assign_list_stmt(pos_inner, ir::OAS2, lhs, ([ir::Node]) { rhs }))
        }
        for v in lhs {
            assert_as<&ir::Name>(v).defn = as_
        }
        init_order[i] = as_
    }
    fn.body = init_order
    typecheck::finish_func_body()
    r.curfn = nil
    r.locals = nil
    staticinit::outline_map_inits(fn)
    target.inits = target.inits.appending(fn)
}

function (r: &Reader).pkg_decls(target: &ir::Package) {
    r.sync(pkgbits::SYNC_DECLS)
    loop {
        {
            let code = (r.code(pkgbits::SYNC_DECL) as CodeDecl)
            when code is {
                _ => {
                    panic(fmt::sprintf("unhandled decl: %v", code))
                }
                DECL_END => {
                    return
                }
                DECL_FUNC => {
                    let names = r.pkg_objs(target)
                    assert(names.length() == 1)
                    target.funcs = target.funcs.appending(names[0].func)
                }
                DECL_METHOD => {
                    let typ = r.typ()
                    let sym = r.selector()
                    let method = typecheck::lookdot1(nil, sym, typ, typ.methods(), 0)
                    target.funcs = target.funcs.appending(assert_as<&ir::Name>(method.nname).func)
                }
                DECL_VAR => {
                    let names_inner = r.pkg_objs(target)
                    {
                        let n = r.len()
                        if n > 0 {
                            assert(names_inner.length() == 1)
                            let embeds = ([ir::Embed])::with_length(n)
                            for i in 0..<embeds.length() {
                                embeds[i] = ir::Embed { pos: r.pos(), patterns: r.strings() }
                            }
                            names_inner[0].embed = &embeds
                            target.embeds = target.embeds.appending(names_inner[0])
                        }
                    }
                }
                DECL_OTHER => {
                    r.pkg_objs(target)
                }
            }
        }
    }
}

function (r: &Reader).pkg_objs(target: &ir::Package) -> [&ir::Name] {
    r.sync(pkgbits::SYNC_DECL_NAMES)
    let nodes = ([&ir::Name])::with_length(r.len())
    for i in 0..<nodes.length() {
        r.sync(pkgbits::SYNC_DECL_NAME)
        let name = assert_as<&ir::Name>(r.obj())
        nodes[i] = name
        let sym = name.sym()
        if sym.is_blank() {
            continue
        }
        when name.class is {
            _ => {
                base::fatalf_at(name.pos(), "unexpected class: %v", name.class)
            }
            ir::PEXTERN => {
                target.externs = target.externs.appending(name)
            }
            ir::PFUNC => {
                assert(name.type().recv() == nil)
                if strings::has_prefix(sym.name, "init.") {
                    target.inits = target.inits.appending(name.func)
                }
            }
        }
        if base::ctxt.flag_dynlink and (types::local_pkg.name == "main") and sym.is_exported() and (name.op() == ir::ONAME) {
            assert(not sym.on_export_list())
            target.plugin_exports = target.plugin_exports.appending(name)
            sym.set_on_export_list(true)
        }
        if (base::flag.asm_hdr != "") and ((name.op() == ir::OLITERAL) or (name.op() == ir::OTYPE)) {
            assert(not sym.asm())
            target.asm_hdr_decls = target.asm_hdr_decls.appending(name)
            sym.set_asm(true)
        }
    }
    return nodes
}

//x:linkname unified_have_inline_body cmd/compile/internal/noder.unifiedHaveInlineBody
// unifiedHaveInlineBody reports whether we have the function body for
// fn, so we can inline it.
function unified_have_inline_body(fn: &ir::Func) -> boolean {
    if fn.inl == nil {
        return false
    }
    let (_, ok) = body_reader_for(fn)
    return ok
}

let mutable inlgen = 0

//x:linkname unified_inline_call cmd/compile/internal/noder.unifiedInlineCall
// unifiedInlineCall implements inline.NewInline by re-reading the function
// body from its Unified IR export data.
function unified_inline_call(callerfn: &ir::Func, call: &ir::CallExpr, fn: &ir::Func, inl_index: integer, profile: &pgoir::Profile) -> &ir::InlinedCallExpr {
    let (pri, ok) = body_reader_for(fn)
    if not ok {
        base::fatalf_at(call.pos(), "cannot inline call to %v: missing inline body", fn)
    }
    if not fn.inl.have_dcl {
        expand_inline(fn, pri)
    }
    let r = pri.as_reader(pkgbits::SECTION_BODY, pkgbits::SYNC_FUNC_BODY)
    let tmpfn = ir::new_func(fn.pos(), fn.nname.pos(), callerfn.sym(), fn.type())
    r.curfn = tmpfn
    r.inl_caller = callerfn
    r.inl_call = call
    r.inl_func = fn
    r.inl_tree_index = inl_index
    r.inl_pos_bases = ({&src::PosBase: &src::PosBase})::new()
    r.funarghack = true
    r.closure_vars = ([&ir::Name])::with_length(r.inl_func.closure_vars.length())
    for (i, cv) in r.inl_func.closure_vars {
        if cv.outer.curfn != callerfn {
            base::fatalf_at(call.pos(), "inlining closure call across frames")
        }
        r.closure_vars[i] = cv.outer
    }
    if (r.closure_vars.length() != 0) and r.has_type_params() {
        r.dict_param = r.closure_vars[r.closure_vars.length() - 1]
    }
    r.declare_params()
    let mutable inlvars: [&ir::Name] = nil
    let mutable retvars: [&ir::Name] = nil
    {
        let sig = r.curfn.type()
        let end_params = sig.num_recvs() + sig.num_params()
        let end_results = end_params + sig.num_results()
        inlvars = r.curfn.dcl[..<end_params]
        retvars = r.curfn.dcl[end_params..<end_results]
    }
    r.delay_results = fn.inl.can_delay_results
    r.retlabel = typecheck::auto_label(".i")
    inlgen += 1
    let init = ir::take_init(call)
    if call.op() == ir::OCALLFUNC {
        inline::callee_effects(&init, call.fun)
    }
    let args: ir::Nodes = nil
    if call.op() == ir::OCALLMETH {
        base::fatalf_at(call.pos(), "OCALLMETH missed by typecheck")
    }
    args.append(call.args...)
    let as2 = ir::new_assign_list_stmt(call.pos(), ir::OAS2, ir::to_nodes(inlvars), args)
    as2.def = true
    let as2init: ir::Nodes = nil
    for name in inlvars {
        if ir::is_blank(name) {
            continue
        }
        as2init.append(ir::new_decl(call.pos(), ir::ODCL, name))
        name.defn = as2
    }
    as2.set_init(as2init)
    init.append(typecheck::stmt(as2))
    if not r.delay_results {
        for name_inner in retvars {
            init.append(ir::new_decl(call.pos(), ir::ODCL, name_inner))
            let ras = ir::new_assign_stmt(call.pos(), name_inner, nil)
            init.append(typecheck::stmt(ras))
        }
    }
    init.append(ir::new_inline_mark_stmt(call.pos().with_is_stmt(), (r.inl_tree_index as int64)))
    ir::with_func(r.curfn, function() {
        if not r.synthetic_body(call.pos()) {
            assert(r.bool())
            r.curfn.body = r.stmts()
            r.curfn.endlineno = r.pos()
        }
        read_bodies(typecheck::target, true, profile)
        let mutable edit: (ir::Node) -> ir::Node = nil
        edit = function(mutable n: ir::Node) -> ir::Node {
            {
                let (ret, ok_inner) = try_as<&ir::ReturnStmt>(n)
                if ok_inner {
                    n = typecheck::stmt(r.inl_return(ret, retvars))
                }
            }
            ir::edit_children(n, edit)
            return n
        }
        edit(r.curfn)
    })
    let body = r.curfn.body
    for name_inner_2 in r.curfn.dcl {
        name_inner_2.curfn = callerfn
        if name_inner_2.class != ir::PAUTO {
            name_inner_2.set_pos(r.inl_pos(name_inner_2.pos()))
            name_inner_2.set_inl_formal(true)
            name_inner_2.class = ir::PAUTO
        } else {
            name_inner_2.set_inl_local(true)
        }
    }
    callerfn.dcl = callerfn.dcl.extend(r.curfn.dcl)
    body.append(ir::new_label_stmt(call.pos(), r.retlabel))
    let res = ir::new_inlined_call_expr(call.pos(), body, ir::to_nodes(retvars))
    res.set_init(init)
    res.set_type(call.type())
    res.set_typecheck(1)
    res.reshape = call.reshape
    assert(todo_bodies.length() == 0)
    return res
}

// inlReturn returns a statement that can substitute for the given
// return statement when inlining.
function (r: &Reader).inl_return(ret: &ir::ReturnStmt, retvars: [&ir::Name]) -> &ir::BlockStmt {
    let pos = r.inl_call.pos()
    let block_inner = ir::take_init(ret)
    {
        let results = ret.results
        if results.length() != 0 {
            assert(retvars.length() == results.length())
            let as2 = ir::new_assign_list_stmt(pos, ir::OAS2, ir::to_nodes(retvars), ret.results)
            if r.delay_results {
                for name in retvars {
                    block_inner.append(ir::new_decl(pos, ir::ODCL, name))
                    name.defn = as2
                }
            }
            block_inner.append(as2)
        }
    }
    block_inner.append(ir::new_branch_stmt(pos, ir::OGOTO, r.retlabel))
    return ir::new_block_stmt(pos, block_inner)
}

//x:linkname expand_inline cmd/compile/internal/noder.expandInline
// expandInline reads in an extra copy of IR to populate
// fn.Inl.Dcl.
function expand_inline(fn: &ir::Func, pri: PkgReaderIndex) {
    let fndcls = fn.dcl.length()
    let topdcls = typecheck::target.funcs.length()
    let tmpfn = ir::new_func(fn.pos(), fn.nname.pos(), fn.sym(), fn.type())
    tmpfn.closure_vars = fn.closure_vars
    {
        let r = pri.as_reader(pkgbits::SECTION_BODY, pkgbits::SYNC_FUNC_BODY)
        r.funarghack = true
        r.func_body(tmpfn)
    }
    for name in tmpfn.dcl {
        name.curfn = fn
    }
    fn.inl.dcl = tmpfn.dcl
    fn.inl.have_dcl = true
    assert(fndcls == fn.dcl.length())
    typecheck::target.funcs = typecheck::target.funcs[..<topdcls]
}

//x:linkname need_wrapper_types cmd/compile/internal/noder.needWrapperTypes
// needWrapperTypes lists types for which we may need to generate
// method wrappers.
let mutable need_wrapper_types: [&types::Type]

//x:linkname have_wrapper_types cmd/compile/internal/noder.haveWrapperTypes
// haveWrapperTypes lists types for which we know we already have
// method wrappers, because we found the type in an imported package.
let mutable have_wrapper_types: [&types::Type]

//x:linkname need_method_value_wrappers cmd/compile/internal/noder.needMethodValueWrappers
// needMethodValueWrappers lists methods for which we may need to
// generate method value wrappers.
let mutable need_method_value_wrappers: [MethodValueWrapper]

//x:linkname have_method_value_wrappers cmd/compile/internal/noder.haveMethodValueWrappers
// haveMethodValueWrappers lists methods for which we know we already
// have method value wrappers, because we found it in an imported
// package.
let mutable have_method_value_wrappers: [MethodValueWrapper]

struct MethodValueWrapper {
    rcvr: &types::Type,
    method: &types::Field,
}

// needWrapper records that wrapper methods may be needed at link
// time.
function (r: &Reader).need_wrapper(typ: &types::Type) {
    if typ.is_ptr() or typ.is_kind(types::TFORW) {
        return
    }
    let force_need = ((typ == types::error_type) or (typ == types::x_error_type)) and (base::ctxt.pkgpath == "runtime")
    if r.imported_def() and not force_need {
        have_wrapper_types = have_wrapper_types.appending(typ)
    } else {
        need_wrapper_types = need_wrapper_types.appending(typ)
    }
}

// importedDef reports whether r is reading from an imported and
// non-generic element.
//
// If a type was found in an imported package, then we can assume that
// package (or one of its transitive dependencies) already generated
// method wrappers for it.
//
// Exception: If we're instantiating an imported generic type or
// function, we might be instantiating it with type arguments not
// previously seen before.
//
// TODO(mdempsky): Distinguish when a generic function or type was
// instantiated in an imported package so that we can add types to
// haveWrapperTypes instead.
function (r: &Reader).imported_def() -> boolean {
    return (r.p != local_pkg_reader) and not r.has_type_params()
}

//x:linkname make_wrappers cmd/compile/internal/noder.MakeWrappers
// MakeWrappers constructs all wrapper methods needed for the target
// compilation unit.
export function make_wrappers(target: &ir::Package) {
    need_wrapper_types = need_wrapper_types.appending_all(([&types::Type]) { types::error_type, types::x_error_type })
    let seen = ({string: &types::Type})::new()
    for typ in have_wrapper_types {
        wrap_type(typ, target, seen, false)
    }
    have_wrapper_types = nil
    for typ_inner in need_wrapper_types {
        wrap_type(typ_inner, target, seen, true)
    }
    need_wrapper_types = nil
    for wrapper in have_method_value_wrappers {
        wrap_method_value(wrapper.rcvr, wrapper.method, target, false)
    }
    have_method_value_wrappers = nil
    for wrapper_inner in need_method_value_wrappers {
        wrap_method_value(wrapper_inner.rcvr, wrapper_inner.method, target, true)
    }
    need_method_value_wrappers = nil
}

//x:linkname wrap_type cmd/compile/internal/noder.wrapType
function wrap_type(typ: &types::Type, target: &ir::Package, seen: {string: &types::Type}, needed: boolean) {
    let key = typ.link_string()
    {
        let prev = seen[key]
        if prev != nil {
            if not types::identical(typ, prev) {
                base::fatalf("collision: types %v and %v have link string %q", typ, prev, key)
            }
            return
        }
    }
    seen[key] = typ
    if not needed {
        return
    }
    if not typ.is_interface() {
        typecheck::calc_methods(typ)
    }
    for meth in typ.all_methods() {
        if meth.sym.is_blank() or not meth.is_method() {
            base::fatalf_at(meth.pos, "invalid method: %v", meth)
        }
        method_wrapper(0, typ, meth, target)
        if not typ.is_interface() {
            method_wrapper(1, typ, meth, target)
            if typ.not_in_heap() {
                method_wrapper(2, typ, meth, target)
            }
        }
    }
}

//x:linkname method_wrapper cmd/compile/internal/noder.methodWrapper
function method_wrapper(derefs: integer, tbase: &types::Type, method: &types::Field, target: &ir::Package) {
    let mutable wrapper = tbase
    {
        let mutable i = 0
        while i < derefs {
            wrapper = types::new_ptr(wrapper)
            i += 1
        }
    }
    let sym = ir::method_sym(wrapper, method.sym)
    base::assertf(not sym.siggen(), "already generated wrapper %v", sym)
    sym.set_siggen(true)
    let wrappee = method.type.recv().type
    if types::identical(wrapper, wrappee) or not types::is_method_applicable(wrapper, method) or not reflectdata::need_emit(tbase) {
        return
    }
    let pos = base::autogenerated_pos
    let fn = new_wrapper_func(pos, sym, wrapper, method)
    let mutable recv: ir::Node = assert_as<&ir::Name>(fn.nname.type().recv().nname)
    if wrapper.is_ptr() and types::identical(wrapper.elem(), wrappee) {
        let cond = ir::new_binary_expr(pos, ir::OEQ, recv, assert_as<ir::Node>(types::builtin_pkg.lookup("nil").def))
        let then = ([ir::Node]) { ir::new_call_expr(pos, ir::OCALL, typecheck::lookup_runtime("panicwrap"), nil) }
        fn.body.append(ir::new_if_stmt(pos, cond, then, nil))
    }
    {
        let mutable i_inner = 1
        while i_inner < derefs {
            recv = implicit(ir::new_star_expr(pos, recv))
            i_inner += 1
        }
    }
    add_tail_call(pos, fn, recv, method)
    finish_wrapper_func(fn, target)
}

//x:linkname wrap_method_value cmd/compile/internal/noder.wrapMethodValue
function wrap_method_value(recv_type: &types::Type, method: &types::Field, target: &ir::Package, needed: boolean) {
    let sym = ir::method_sym_suffix(recv_type, method.sym, "-fm")
    if sym.uniq() {
        return
    }
    sym.set_uniq(true)
    let pos = base::autogenerated_pos
    let fn = new_wrapper_func(pos, sym, nil, method)
    sym.def = fn.nname
    let recv = ir::new_hidden_param(pos, fn, typecheck::lookup(".this"), recv_type)
    if not needed {
        return
    }
    add_tail_call(pos, fn, recv, method)
    finish_wrapper_func(fn, target)
}

//x:linkname new_wrapper_func cmd/compile/internal/noder.newWrapperFunc
function new_wrapper_func(pos: src::XPos, sym: &types::Sym, wrapper: &types::Type, method: &types::Field) -> &ir::Func {
    let sig = new_wrapper_type(wrapper, method)
    let fn = ir::new_func(pos, pos, sym, sig)
    fn.declare_params(true)
    fn.set_dupok(true)
    return fn
}

//x:linkname finish_wrapper_func cmd/compile/internal/noder.finishWrapperFunc
function finish_wrapper_func(fn: &ir::Func, target: &ir::Package) {
    ir::with_func(fn, function() {
        typecheck::stmts(fn.body)
    })
    interleaved::devirtualize_and_inline_func(fn, nil)
    ir::visit_func_and_closures(fn, function(n: ir::Node) {
        {
            let (n_inner, ok) = try_as<&ir::SelectorExpr>(n)
            if ok and (n_inner.op() == ir::OMETHVALUE) {
                wrap_method_value(n_inner.x.type(), n_inner.selection, target, true)
            }
        }
    })
    fn.nname.defn = fn
    target.funcs = target.funcs.appending(fn)
}

//x:linkname new_wrapper_type cmd/compile/internal/noder.newWrapperType
// newWrapperType returns a copy of the given signature type, but with
// the receiver parameter type substituted with recvType.
// If recvType is nil, newWrapperType returns a signature
// without a receiver parameter.
function new_wrapper_type(recv_type: &types::Type, method: &types::Field) -> &types::Type {
    let clone = function(params: [&types::Field]) -> [&types::Field] {
        let res = ([&types::Field])::with_length(params.length())
        for (i, param) in params {
            res[i] = types::new_field(param.pos, param.sym, param.type)
            res[i].set_is_ddd(param.is_ddd())
        }
        return res
    }
    let sig = method.type
    let mutable recv: &types::Field = nil
    if recv_type != nil {
        recv = types::new_field(sig.recv().pos, sig.recv().sym, recv_type)
    }
    let params_inner = clone(sig.params())
    let results = clone(sig.results())
    return types::new_signature(recv, params_inner, results)
}

//x:linkname add_tail_call cmd/compile/internal/noder.addTailCall
function add_tail_call(pos: src::XPos, fn: &ir::Func, recv: ir::Node, method: &types::Field) {
    let sig = fn.nname.type()
    let args = ([ir::Node])::with_length(sig.num_params())
    for (i, param) in sig.params() {
        args[i] = assert_as<&ir::Name>(param.nname)
    }
    let dot = typecheck::x_dot_method(pos, recv, method.sym, true)
    let call = assert_as<&ir::CallExpr>(typecheck::call(pos, dot, args, method.type.is_variadic()))
    if (recv.type() != nil) and recv.type().is_ptr() and method.type.recv().type.is_ptr() and (method.embedded != 0) and ((types::is_interface_method(method.type) and (base::ctxt.arch.arch.name != "wasm")) or (not types::is_interface_method(method.type) and not unified_have_inline_body(ir::method_expr_name(dot).func))) and not (((base::ctxt.arch.arch.name == "ppc64le") or (base::ctxt.arch.arch.name == "ppc64")) and base::ctxt.flag_dynlink) {
        if base::debug.tail_call != 0 {
            base::warnf_at(fn.nname.type().recv().type.elem().pos(), "tail call emitted for the method %v wrapper", method.nname)
        }
        fn.body.append(ir::new_tail_call_stmt(pos, call))
        return
    }
    fn.set_wrapper(true)
    if method.type.num_results() == 0 {
        fn.body.append(call)
        return
    }
    let ret = ir::new_return_stmt(pos, nil)
    ret.results = ([ir::Node]) { call }
    fn.body.append(ret)
}

//x:linkname set_base_pos cmd/compile/internal/noder.setBasePos
function set_base_pos(pos: src::XPos) {
    base::pos = pos
}

// dictParamName is the name of the synthetic dictionary parameter
// added to shaped functions.
//
// N.B., this variable name is known to Delve:
// https://github.com/go-delve/delve/blob/cb91509630529e6055be845688fd21eb89ae8714/pkg/proc/eval.go#L28
const DICT_PARAM_NAME = typecheck::LOCAL_DICT_NAME

//x:linkname shape_sig cmd/compile/internal/noder.shapeSig
// shapeSig returns a copy of fn's signature, except adding a
// dictionary parameter and promoting the receiver parameter (if any)
// to a normal parameter.
//
// The parameter types.Fields are all copied too, so their Nname
// fields can be initialized for use by the shape function.
//
// All signatures returned by shapeSig are marked as shaped.
function shape_sig(fn: &ir::Func, dict: &ReaderDict) -> &types::Type {
    let sig = fn.nname.type()
    let old_recv = sig.recv()
    let mutable recv: &types::Field = nil
    if old_recv != nil {
        recv = types::new_field(old_recv.pos, old_recv.sym, old_recv.type)
    }
    let params = ([&types::Field])::with_length(1 + sig.num_params())
    params[0] = types::new_field(fn.pos(), fn.sym().pkg.lookup(DICT_PARAM_NAME), types::new_ptr(dict.var_type()))
    for (i, param) in sig.params() {
        let d = types::new_field(param.pos, param.sym, param.type)
        d.set_is_ddd(param.is_ddd())
        params[1 + i] = d
    }
    let results = ([&types::Field])::with_length(sig.num_results())
    for (i_inner, result) in sig.results() {
        results[i_inner] = types::new_field(result.pos, result.sym, result.type)
    }
    let typ = types::new_signature(recv, params, results)
    typ.set_has_shape(true)
    return typ
}
