// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module pkgbits

import encoding.binary
import errors
import fmt
import x.constant
import x.token
import io
import math.big
import os
import runtime
import strings
import unicode
import unicode.utf8
import unsafe as _

// A PkgDecoder provides methods for decoding a package's Unified IR
// export data.
export struct PkgDecoder {
    version: Version,
    sync: boolean,
    pkg_path_field: string,
    elem_data: string,
    elem_ends: [uint32],
    elem_ends_ends: [uint32; NUM_RELOCS],
    scratch_reloc_ent: [RefTableEntry],
}

// PkgPath returns the package path for the package
//
// TODO(mdempsky): Remove; unneeded since CL 391014.
export function (pr: &PkgDecoder).pkg_path() -> string {
    return pr.pkg_path_field
}

// SyncMarkers reports whether pr uses sync markers.
export function (pr: &PkgDecoder).sync_markers() -> boolean {
    return pr.sync
}

//x:linkname new_pkg_decoder internal/pkgbits.NewPkgDecoder
// NewPkgDecoder returns a PkgDecoder initialized to read the Unified
// IR export data from input. pkgPath is the package path for the
// compilation unit that produced the export data.
export function new_pkg_decoder(pkg_path: string, input: string) -> PkgDecoder {
    let pr = PkgDecoder { pkg_path_field: pkg_path }
    let r = strings::new_reader(input)
    let ver: uint32 = 0
    assert(binary::read(r, binary::little_endian, &ver) == nil)
    pr.version = (ver as Version)
    if pr.version >= NUM_VERSIONS {
        panic(fmt::errorf("cannot decode %q, export data version %d is greater than maximum supported version %d", pkg_path, pr.version, NUM_VERSIONS - 1))
    }
    if pr.version.has(FLAGS) {
        let flags: uint32 = 0
        assert(binary::read(r, binary::little_endian, &flags) == nil)
        pr.sync = (flags & FLAG_SYNC_MARKERS) != 0
    }
    assert(binary::read(r, binary::little_endian, pr.elem_ends_ends[..]) == nil)
    pr.elem_ends = ([uint32])::with_length(pr.elem_ends_ends[pr.elem_ends_ends.length() - 1])
    assert(binary::read(r, binary::little_endian, pr.elem_ends[..]) == nil)
    let (pos, err) = r.seek(0, io::SEEK_CURRENT)
    assert(err == nil)
    pr.elem_data = input[pos..]
    const FINGERPRINT_SIZE = 8
    assert((pr.elem_data.length() - FINGERPRINT_SIZE) == (pr.elem_ends[pr.elem_ends.length() - 1] as integer))
    return pr
}

// NumElems returns the number of elements in section k.
export function (pr: &PkgDecoder).num_elems(k: SectionKind) -> integer {
    let mutable count = (pr.elem_ends_ends[k] as integer)
    if k > 0 {
        count -= (pr.elem_ends_ends[k - 1] as integer)
    }
    return count
}

// TotalElems returns the total number of elements across all sections.
export function (pr: &PkgDecoder).total_elems() -> integer {
    return pr.elem_ends.length()
}

// Fingerprint returns the package fingerprint.
export function (pr: &PkgDecoder).fingerprint() -> [byte; 8] {
    let fp: [byte; 8] = ([byte; 8])::zero()
    fp[..].copy_from(pr.elem_data[pr.elem_data.length() - 8..])
    return fp
}

// AbsIdx returns the absolute index for the given (section, index)
// pair.
export function (pr: &PkgDecoder).abs_idx(k: SectionKind, idx: RelElemIdx) -> integer {
    let mutable abs_idx = (idx as integer)
    if k > 0 {
        abs_idx += (pr.elem_ends_ends[k - 1] as integer)
    }
    if abs_idx >= (pr.elem_ends_ends[k] as integer) {
        panicf("%v:%v is out of bounds; %v", k, idx, pr.elem_ends_ends)
    }
    return abs_idx
}

// DataIdx returns the raw element bitstream for the given (section,
// index) pair.
export function (pr: &PkgDecoder).data_idx(k: SectionKind, idx: RelElemIdx) -> string {
    let abs_idx = pr.abs_idx(k, idx)
    let mutable start: uint32 = 0
    if abs_idx > 0 {
        start = pr.elem_ends[abs_idx - 1]
    }
    let end = pr.elem_ends[abs_idx]
    return pr.elem_data[start..<end]
}

// StringIdx returns the string value for the given string index.
export function (pr: &PkgDecoder).string_idx(idx: RelElemIdx) -> string {
    return pr.data_idx(SECTION_STRING, idx)
}

// NewDecoder returns a Decoder for the given (section, index) pair,
// and decodes the given SyncMarker from the element bitstream.
export function (pr: &PkgDecoder).new_decoder(k: SectionKind, idx: RelElemIdx, marker: SyncMarker) -> Decoder {
    let r = pr.new_decoder_raw(k, idx)
    r.sync(marker)
    return r
}

// TempDecoder returns a Decoder for the given (section, index) pair,
// and decodes the given SyncMarker from the element bitstream.
// If possible the Decoder should be RetireDecoder'd when it is no longer
// needed, this will avoid heap allocations.
export function (pr: &PkgDecoder).temp_decoder(k: SectionKind, idx: RelElemIdx, marker: SyncMarker) -> Decoder {
    let r = pr.temp_decoder_raw(k, idx)
    r.sync(marker)
    return r
}

export function (pr: &PkgDecoder).retire_decoder(d: &Decoder) {
    pr.scratch_reloc_ent = d.relocs
    d.relocs = nil
}

// NewDecoderRaw returns a Decoder for the given (section, index) pair.
//
// Most callers should use NewDecoder instead.
export function (pr: &PkgDecoder).new_decoder_raw(k: SectionKind, idx: RelElemIdx) -> Decoder {
    let r = Decoder { common: pr, k: k, idx: idx }
    r.data.reset(pr.data_idx(k, idx))
    r.sync(SYNC_RELOCS)
    r.relocs = ([RefTableEntry])::with_length(r.len())
    for i in 0..<r.relocs.length() {
        r.sync(SYNC_RELOC)
        r.relocs[i] = RefTableEntry { kind: (r.len() as SectionKind), idx: (r.len() as RelElemIdx) }
    }
    return r
}

export function (pr: &PkgDecoder).temp_decoder_raw(k: SectionKind, idx: RelElemIdx) -> Decoder {
    let r = Decoder { common: pr, k: k, idx: idx }
    r.data.reset(pr.data_idx(k, idx))
    r.sync(SYNC_RELOCS)
    let l = r.len()
    if pr.scratch_reloc_ent.capacity() >= l {
        r.relocs = pr.scratch_reloc_ent[..<l]
        pr.scratch_reloc_ent = nil
    } else {
        r.relocs = ([RefTableEntry])::with_length(l)
    }
    for i in 0..<r.relocs.length() {
        r.sync(SYNC_RELOC)
        r.relocs[i] = RefTableEntry { kind: (r.len() as SectionKind), idx: (r.len() as RelElemIdx) }
    }
    return r
}

// A Decoder provides methods for decoding an individual element's
// bitstream data.
export struct Decoder {
    common: &PkgDecoder,
    export relocs: [RefTableEntry] `json:"Relocs"`,
    export data: strings::Reader `json:"Data"`,
    k: SectionKind,
    export idx: RelElemIdx `json:"Idx"`,
}

function (r: &Decoder).check_err(err: Error) {
    if err != nil {
        panicf("unexpected decoding error: %w", err)
    }
}

function (r: &Decoder).raw_uvarint() -> uint64 {
    let (x, err) = read_uvarint(&r.data)
    r.check_err(err)
    return x
}

//x:linkname read_uvarint internal/pkgbits.readUvarint
// readUvarint is a type-specialized copy of encoding/binary.ReadUvarint.
// This avoids the interface conversion and thus has better escape properties,
// which flows up the stack.
function read_uvarint(r: &strings::Reader) -> (uint64, Error) {
    let mutable x: uint64 = 0
    let mutable s: uint = 0
    {
        let mutable i = 0
        while i < binary::MAX_VARINT_LEN64 {
            let (b, mutable err) = r.read_byte()
            if err != nil {
                if (i > 0) and (err == io::eof) {
                    err = io::err_unexpected_eof
                }
                return (x, err)
            }
            if b < 0x80 {
                if (i == (binary::MAX_VARINT_LEN64 - 1)) and (b > 1) {
                    return (x, overflow)
                }
                return (x | ((b as uint64) << s), nil)
            }
            x |= ((b & 0x7f) as uint64) << s
            s += 7
            i += 1
        }
    }
    return (x, overflow)
}

let overflow = errors::new("pkgbits: readUvarint overflows a 64-bit integer")

function (r: &Decoder).raw_varint() -> int64 {
    let ux = r.raw_uvarint()
    let mutable x = ((ux >> 1) as int64)
    if (ux & 1) != 0 {
        x = ~x
    }
    return x
}

function (r: &Decoder).raw_reloc(k: SectionKind, idx: integer) -> RelElemIdx {
    let e = r.relocs[idx]
    assert(e.kind == k)
    return e.idx
}

// Sync decodes a sync marker from the element bitstream and asserts
// that it matches the expected marker.
//
// If EnableSync is false, then Sync is a no-op.
export function (r: &Decoder).sync(m_want: SyncMarker) {
    if not r.common.sync {
        return
    }
    let (pos, _) = r.data.seek(0, io::SEEK_CURRENT)
    let m_have = (r.raw_uvarint() as SyncMarker)
    let writer_p_cs = ([integer])::with_length(r.raw_uvarint())
    for i in 0..<writer_p_cs.length() {
        writer_p_cs[i] = (r.raw_uvarint() as integer)
    }
    if m_have == m_want {
        return
    }
    fmt::printf("export data desync: package %q, section %v, index %v, offset %v\n", r.common.pkg_path_field, r.k, r.idx, pos)
    fmt::printf("\nfound %v, written at:\n", m_have)
    if writer_p_cs.length() == 0 {
        fmt::printf("\t[stack trace unavailable; recompile package %q with -d=syncframes]\n", r.common.pkg_path_field)
    }
    for pc in writer_p_cs {
        fmt::printf("\t%s\n", r.common.string_idx(r.raw_reloc(SECTION_STRING, pc)))
    }
    fmt::printf("\nexpected %v, reading at:\n", m_want)
    let reader_p_cs: [uintptr; 32] = ([uintptr; 32])::zero()
    let n = runtime::callers(2, reader_p_cs[..])
    for pc_inner in fmt_frames(reader_p_cs[..<n]...) {
        fmt::printf("\t%s\n", pc_inner)
    }
    os::exit(1)
}

// Bool decodes and returns a bool value from the element bitstream.
export function (r: &Decoder).bool() -> boolean {
    r.sync(SYNC_BOOL)
    let (x, err) = r.data.read_byte()
    r.check_err(err)
    assert(x < 2)
    return x != 0
}

// Int64 decodes and returns an int64 value from the element bitstream.
export function (r: &Decoder).int64() -> int64 {
    r.sync(SYNC_INT64)
    return r.raw_varint()
}

// Uint64 decodes and returns a uint64 value from the element bitstream.
export function (r: &Decoder).uint64() -> uint64 {
    r.sync(SYNC_UINT64)
    return r.raw_uvarint()
}

// Len decodes and returns a non-negative int value from the element bitstream.
export function (r: &Decoder).len() -> integer {
    let x = r.uint64()
    let v = (x as integer)
    assert((v as uint64) == x)
    return v
}

// Int decodes and returns an int value from the element bitstream.
export function (r: &Decoder).int() -> integer {
    let x = r.int64()
    let v = (x as integer)
    assert((v as int64) == x)
    return v
}

// Uint decodes and returns a uint value from the element bitstream.
export function (r: &Decoder).uint() -> uint {
    let x = r.uint64()
    let v = (x as uint)
    assert((v as uint64) == x)
    return v
}

// Code decodes a Code value from the element bitstream and returns
// its ordinal value. It's the caller's responsibility to convert the
// result to an appropriate Code type.
//
// TODO(mdempsky): Ideally this method would have signature "Code[T
// Code] T" instead, but we don't allow generic methods and the
// compiler can't depend on generics yet anyway.
export function (r: &Decoder).code(mark: SyncMarker) -> integer {
    r.sync(mark)
    return r.len()
}

// Reloc decodes a relocation of expected section k from the element
// bitstream and returns an index to the referenced element.
export function (r: &Decoder).reloc(k: SectionKind) -> RelElemIdx {
    r.sync(SYNC_USE_RELOC)
    return r.raw_reloc(k, r.len())
}

// String decodes and returns a string value from the element
// bitstream.
export function (r: &Decoder).string() -> string {
    r.sync(SYNC_STRING)
    return r.common.string_idx(r.reloc(SECTION_STRING))
}

// Strings decodes and returns a variable-length slice of strings from
// the element bitstream.
export function (r: &Decoder).strings() -> [string] {
    let res = ([string])::with_length(r.len())
    for i in 0..<res.length() {
        res[i] = r.string()
    }
    return res
}

// Value decodes and returns a constant.Value from the element
// bitstream.
export function (r: &Decoder).value() -> constant::Value {
    r.sync(SYNC_VALUE)
    let is_complex = r.bool()
    let mutable val = r.scalar()
    if is_complex {
        val = constant::binary_op(val, token::ADD, constant::make_imag(r.scalar()))
    }
    return val
}

function (r: &Decoder).scalar() -> constant::Value {
    {
        let tag = (r.code(SYNC_VAL) as CodeVal)
        when tag is {
            _ => {
                panic(fmt::errorf("unexpected scalar tag: %v", tag))
            }
            VAL_BOOL => {
                return constant::make_bool(r.bool())
            }
            VAL_STRING => {
                return constant::make_string(r.string())
            }
            VAL_INT64 => {
                return constant::make_int64(r.int64())
            }
            VAL_BIG_INT => {
                return constant::make(r.big_int())
            }
            VAL_BIG_RAT => {
                let num = r.big_int()
                let denom = r.big_int()
                return constant::make((&big::Rat {}).set_frac(num, denom))
            }
            VAL_BIG_FLOAT => {
                return constant::make(r.big_float())
            }
        }
    }
}

function (r: &Decoder).big_int() -> &big::Int {
    let v = (&big::Int {}).set_bytes((r.string() as [byte]))
    if r.bool() {
        v.neg(v)
    }
    return v
}

function (r: &Decoder).big_float() -> &big::FloatValue {
    let v = (&big::FloatValue {}).set_prec(512)
    assert(v.unmarshal_text((r.string() as [byte])) == nil)
    return v
}

// PeekPkgPath returns the package path for the specified package
// index.
export function (pr: &PkgDecoder).peek_pkg_path(idx: RelElemIdx) -> string {
    let mutable path: string = ""
    {
        let r = pr.temp_decoder(SECTION_PKG, idx, SYNC_PKG_DEF)
        path = r.string()
        pr.retire_decoder(&r)
    }
    if path == "" {
        path = pr.pkg_path_field
    }
    return path
}

// peek_obj returns the package path, object name, and CodeObj for the
// specified object index.
export function (pr: &PkgDecoder).peek_obj(idx: RelElemIdx) -> (string, string, CodeObj) {
    let (path, name, tag, _) = pr.peek_obj_exported(idx)
    return (path, name, tag)
}

// peek_obj_exported returns the package path, object name, CodeObj, and explicit export bit.
export function (pr: &PkgDecoder).peek_obj_exported(idx: RelElemIdx) -> (string, string, CodeObj, boolean) {
    let mutable ridx: RelElemIdx = 0
    let mutable name: string = ""
    let mutable rcode: integer = 0
    let mutable exported: boolean = false
    let has_exp = pr.version.has(EXPLICIT_EXPORT)
    {
        let r = pr.temp_decoder(SECTION_NAME, idx, SYNC_OBJECT1)
        r.sync(SYNC_SYM)
        r.sync(SYNC_PKG)
        ridx = r.reloc(SECTION_PKG)
        name = r.string()
        rcode = r.code(SYNC_CODE_OBJ)
        if has_exp {
            exported = r.bool()
        }
        pr.retire_decoder(&r)
    }
    let path = pr.peek_pkg_path(ridx)
    assert(name != "")
    if not has_exp {
        let (r, _) = utf8::decode_rune_in_string(name)
        exported = unicode::is_upper(r)
    }
    let tag = (rcode as CodeObj)
    return (path, name, tag, exported)
}

// Version reports the version of the bitstream.
export function (w: &Decoder).version() -> Version {
    return w.common.version
}
