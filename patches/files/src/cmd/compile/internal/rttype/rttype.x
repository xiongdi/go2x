// Copyright 2023 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
// Package rttype allows the compiler to share type information with
// the runtime. The shared type information is stored in
// internal/abi. This package translates those types from the host
// machine on which the compiler runs to the target machine on which
// the compiled program will run. In particular, this package handles
// layout differences between e.g. a 64 bit compiler and 32 bit
// target.

// X 0.0.3 — src/cmd/compile/internal/rttype/rttype.x
module rttype

import cmd.compile.internal.base
import cmd.compile.internal.objw
import cmd.compile.internal.types
import cmd.internal.obj
import internal.abi
import reflect
import strings

// The type structures shared with the runtime.
export let mutable type_: &types::Type

export let mutable array_type: &types::Type

export let mutable chan_type: &types::Type

export let mutable func_type: &types::Type

export let mutable interface_type: &types::Type

export let mutable map_type: &types::Type

export let mutable ptr_type: &types::Type

export let mutable slice_type: &types::Type

export let mutable struct_type: &types::Type

// Types that are parts of the types above.
export let mutable i_method: &types::Type

export let mutable method: &types::Type

export let mutable struct_field: &types::Type

export let mutable uncommon_type: &types::Type

// Type switches and asserts
export let mutable interface_switch: &types::Type

export let mutable type_assert: &types::Type

// Interface tables (itabs)
export let mutable i_tab: &types::Type

export function init() {
    type_ = from_reflect(reflect::type_for<abi::Type>())
    array_type = from_reflect(reflect::type_for<abi::ArrayType>())
    chan_type = from_reflect(reflect::type_for<abi::ChanType>())
    func_type = from_reflect(reflect::type_for<abi::FuncType>())
    interface_type = from_reflect(reflect::type_for<abi::InterfaceType>())
    map_type = from_reflect(reflect::type_for<abi::MapType>())
    ptr_type = from_reflect(reflect::type_for<abi::PtrType>())
    slice_type = from_reflect(reflect::type_for<abi::SliceType>())
    struct_type = from_reflect(reflect::type_for<abi::StructType>())
    i_method = from_reflect(reflect::type_for<abi::Imethod>())
    method = from_reflect(reflect::type_for<abi::Method>())
    struct_field = from_reflect(reflect::type_for<abi::StructField>())
    uncommon_type = from_reflect(reflect::type_for<abi::UncommonType>())
    interface_switch = from_reflect(reflect::type_for<abi::InterfaceSwitch>())
    type_assert = from_reflect(reflect::type_for<abi::TypeAssert>())
    i_tab = from_reflect(reflect::type_for<abi::ITab>())
    let ptr_size = types::ptr_size
    {
        let got = abi::common_size(ptr_size) as int64
        let want = type_.size()
        if got != want {
            base::fatalf("abi.CommonSize() == %d, want %d", got, want)
        }
    }
    {
        let got = abi::struct_field_size(ptr_size) as int64
        let want = struct_field.size()
        if got != want {
            base::fatalf("abi.StructFieldSize() == %d, want %d", got, want)
        }
    }
    {
        let got = abi::uncommon_size() as int64
        let want = uncommon_type.size()
        if got != want {
            base::fatalf("abi.UncommonSize() == %d, want %d", got, want)
        }
    }
    {
        let got = abi::t_flag_off(ptr_size) as int64
        let want = type_.offset_of("TFlag")
        if got != want {
            base::fatalf("abi.TFlagOff() == %d, want %d", got, want)
        }
    }
    {
        let got = abi::i_tab_type_off(ptr_size) as int64
        let want = i_tab.offset_of("Type")
        if got != want {
            base::fatalf("abi.ITabTypeOff() == %d, want %d", got, want)
        }
    }
    for test in (([struct { kind: abi::Kind, typ: &types::Type, name: string }]) { struct { kind: abi::Kind, typ: &types::Type, name: string } { kind: abi::STRUCT, typ: struct_type, name: "Struct" }, struct { kind: abi::Kind, typ: &types::Type, name: string } { kind: abi::POINTER, typ: ptr_type, name: "Pointer" }, struct { kind: abi::Kind, typ: &types::Type, name: string } { kind: abi::FUNC, typ: func_type, name: "Func" }, struct { kind: abi::Kind, typ: &types::Type, name: string } { kind: abi::SLICE, typ: slice_type, name: "Slice" }, struct { kind: abi::Kind, typ: &types::Type, name: string } { kind: abi::ARRAY, typ: array_type, name: "Array" }, struct { kind: abi::Kind, typ: &types::Type, name: string } { kind: abi::CHAN, typ: chan_type, name: "Chan" }, struct { kind: abi::Kind, typ: &types::Type, name: string } { kind: abi::MAP, typ: map_type, name: "Map" }, struct { kind: abi::Kind, typ: &types::Type, name: string } { kind: abi::INTERFACE, typ: interface_type, name: "Interface" } }) {
        {
            let got = abi::r_type_size(test.kind, ptr_size) as int64
            let want = test.typ.size()
            if got != want {
                base::fatalf("abi.RTypeSize(%s) == %d, want %d", test.name, got, want)
            }
        }
    }
}

// from_reflect translates from a host type to the equivalent target type.
export function from_reflect(rt: reflect::Type) -> &types::Type {
    let t = reflect_to_type(rt)
    types::calc_size(t)
    return t
}

// reflect_to_type converts from a reflect.Type (which is a compiler
// host type) to a *types.Type, which is a target type.  The result
// must be CalcSize'd before using.
function reflect_to_type(rt: reflect::Type) -> &types::Type {
    when rt.kind() is {
        reflect::BOOL => {
            return types::types[types::TBOOL]
        }
        reflect::INT => {
            return types::types[types::TINT]
        }
        reflect::INT8 => {
            return types::types[types::TINT8]
        }
        reflect::INT16 => {
            return types::types[types::TINT16]
        }
        reflect::INT32 => {
            return types::types[types::TINT32]
        }
        reflect::UINT8 => {
            return types::types[types::TUINT8]
        }
        reflect::UINT16 => {
            return types::types[types::TUINT16]
        }
        reflect::UINT32 => {
            return types::types[types::TUINT32]
        }
        reflect::FLOAT32 => {
            return types::types[types::TFLOAT32]
        }
        reflect::FLOAT64 => {
            return types::types[types::TFLOAT64]
        }
        reflect::UINTPTR => {
            return types::types[types::TUINTPTR]
        }
        reflect::PTR => {
            return types::new_ptr(reflect_to_type(rt.elem()))
        }
        reflect::FUNC, reflect::UNSAFE_POINTER => {
            return types::types[types::TUNSAFEPTR]
        }
        reflect::SLICE => {
            return types::new_slice(reflect_to_type(rt.elem()))
        }
        reflect::ARRAY => {
            return types::new_array(reflect_to_type(rt.elem()), rt.len() as int64)
        }
        reflect::STRUCT => {
            let mutable fields = ([&types::Field])::with_length(rt.num_field())
            {
                let mutable i = 0
                while i < rt.num_field() {
                    let f = rt.field(i)
                    let ft = reflect_to_type(f.type)
                    fields[i] = &types::Field { sym: &types::Sym { name: f.name }, type: ft }
                    i += 1
                }
            }
            return types::new_struct(fields)
        }
        reflect::CHAN => {
            return types::new_chan(reflect_to_type(rt.elem()), rt.chan_dir() as types::ChanDir)
        }
        reflect::STRING => {
            return types::types[types::TSTRING]
        }
        reflect::COMPLEX128 => {
            return types::types[types::TCOMPLEX128]
        }
        _ => {
            base::fatalf("unhandled kind %s", rt.kind())
            return nil
        }
    }
}

// A Cursor represents a typed location inside a static variable where we
// are going to write.
export struct Cursor {
    lsym: &obj::LSym,
    offset: int64,
    typ: &types::Type,
}

// new_cursor returns a cursor starting at lsym+off and having type t.
export function new_cursor(lsym: &obj::LSym, off: int64, t: &types::Type) -> Cursor {
    return Cursor { lsym: lsym, offset: off, typ: t }
}

// Cursor.write_ptr writes a pointer "target" to the component at the location specified by c.
export function (mutable c: Cursor).write_ptr(target: &obj::LSym) {
    if c.typ.kind() != types::TUNSAFEPTR and c.typ.kind() != types::TPTR {
        base::fatalf("can't write ptr, it has kind %s", c.typ.kind())
    }
    if target == nil {
        objw::uintptr_val(c.lsym, c.offset as integer, 0)
    } else {
        objw::sym_ptr(c.lsym, c.offset as integer, target, 0)
    }
}

export function (mutable c: Cursor).write_ptr_weak(target: &obj::LSym) {
    if c.typ.kind() != types::TUINTPTR {
        base::fatalf("can't write ptr, it has kind %s", c.typ.kind())
    }
    objw::sym_ptr_weak(c.lsym, c.offset as integer, target, 0)
}

export function (mutable c: Cursor).write_uintptr(val: uint64) {
    if c.typ.kind() != types::TUINTPTR {
        base::fatalf("can't write uintptr, it has kind %s", c.typ.kind())
    }
    objw::uintptr_val(c.lsym, c.offset as integer, val)
}

export function (mutable c: Cursor).write_uint32(val: uint32) {
    if c.typ.kind() != types::TUINT32 {
        base::fatalf("can't write uint32, it has kind %s", c.typ.kind())
    }
    objw::uint32_val(c.lsym, c.offset as integer, val)
}

export function (mutable c: Cursor).write_uint16(val: uint16) {
    if c.typ.kind() != types::TUINT16 {
        base::fatalf("can't write uint16, it has kind %s", c.typ.kind())
    }
    objw::uint16_val(c.lsym, c.offset as integer, val)
}

export function (mutable c: Cursor).write_uint8(val: uint8) {
    if c.typ.kind() != types::TUINT8 {
        base::fatalf("can't write uint8, it has kind %s", c.typ.kind())
    }
    objw::uint8_val(c.lsym, c.offset as integer, val)
}

export function (mutable c: Cursor).write_int(val: int64) {
    if c.typ.kind() != types::TINT {
        base::fatalf("can't write int, it has kind %s", c.typ.kind())
    }
    objw::uintptr_val(c.lsym, c.offset as integer, val as uint64)
}

export function (mutable c: Cursor).write_int32(val: int32) {
    if c.typ.kind() != types::TINT32 {
        base::fatalf("can't write int32, it has kind %s", c.typ.kind())
    }
    objw::uint32_val(c.lsym, c.offset as integer, val as uint32)
}

export function (mutable c: Cursor).write_bool(val: boolean) {
    if c.typ.kind() != types::TBOOL {
        base::fatalf("can't write bool, it has kind %s", c.typ.kind())
    }
    objw::bool_val(c.lsym, c.offset as integer, val)
}

// Cursor.write_sym_ptr_off writes a "pointer" to the given symbol. The symbol
// is encoded as a uint32 offset from the start of the section.
export function (mutable c: Cursor).write_sym_ptr_off(target: &obj::LSym, weak: boolean) {
    if c.typ.kind() != types::TINT32 and c.typ.kind() != types::TUINT32 {
        base::fatalf("can't write SymPtr, it has kind %s", c.typ.kind())
    }
    if target == nil {
        objw::uint32_val(c.lsym, c.offset as integer, 0)
    } else if weak {
        objw::sym_ptr_weak_off(c.lsym, c.offset as integer, target)
    } else {
        objw::sym_ptr_off(c.lsym, c.offset as integer, target)
    }
}

// Cursor.write_slice writes a slice header to c. The pointer is target+off, the len and cap fields are given.
export function (mutable c: Cursor).write_slice(target: &obj::LSym, off: int64, len: int64, cap: int64) {
    if c.typ.kind() != types::TSLICE {
        base::fatalf("can't write slice, it has kind %s", c.typ.kind())
    }
    objw::sym_ptr(c.lsym, c.offset as integer, target, off as integer)
    objw::uintptr_val(c.lsym, (c.offset as integer) + types::ptr_size, len as uint64)
    objw::uintptr_val(c.lsym, (c.offset as integer) + 2 * types::ptr_size, cap as uint64)
    if len != cap {
        base::fatalf("len != cap (%d != %d)", len, cap)
    }
}

// Cursor.reloc adds a relocation from the current cursor position.
// Reloc fills in Off and Siz fields. Caller should fill in the rest (Type, others).
export function (mutable c: Cursor).reloc(mutable rel: obj::Reloc) {
    rel.off = c.offset as int32
    rel.siz = c.typ.size() as uint8
    c.lsym.add_rel(base::ctxt, rel)
}

// Cursor.field selects the field with the given name from the struct pointed to by c.
function normalize_field_name(name: string) -> string {
    let mutable n = name
    if strings::has_suffix(n, "_field") {
        n = n[0..<n.length() - 6]
    }
    let mutable b = strings::Builder {}
    for i in 0..<n.length() {
        let c = n[i]
        if c == '_' {
            continue
        }
        if 'A' <= c and c <= 'Z' {
            b.write_byte(c - 'A' + 'a')
        } else {
            b.write_byte(c)
        }
    }
    return b.string()
}

export function (mutable c: Cursor).field(name: string) -> Cursor {
    if c.typ.kind() != types::TSTRUCT {
        base::fatalf("can't call Field on non-struct %v", c.typ)
    }
    for f in c.typ.fields() {
        if f.sym.name == name or normalize_field_name(f.sym.name) == normalize_field_name(name) {
            return Cursor { lsym: c.lsym, offset: c.offset + f.offset, typ: f.type }
        }
    }
    base::fatalf("couldn't find field %s in %v", name, c.typ)
    return Cursor {}
}

export function (mutable c: Cursor).elem(i: int64) -> Cursor {
    if c.typ.kind() != types::TARRAY {
        base::fatalf("can't call Elem on non-array %v", c.typ)
    }
    if i < 0 or i >= c.typ.num_elem() {
        base::fatalf("element access out of bounds [%d] in [0:%d]", i, c.typ.num_elem())
    }
    let mutable elem = c.typ.elem()
    return Cursor { lsym: c.lsym, offset: c.offset + i * elem.size(), typ: elem }
}

export struct ArrayCursor {
    c: Cursor,
    n: integer,
}

// new_array_cursor returns a cursor starting at lsym+off and having n copies of type t.
export function new_array_cursor(lsym: &obj::LSym, off: int64, t: &types::Type, n: integer) -> ArrayCursor {
    return ArrayCursor { c: new_cursor(lsym, off, t), n: n }
}

// ArrayCursor.elem selects element i of the array pointed to by c.
export function (mutable a: ArrayCursor).elem(i: integer) -> Cursor {
    if i < 0 or i >= a.n {
        base::fatalf("element index %d out of range [0:%d]", i, a.n)
    }
    return Cursor { lsym: a.c.lsym, offset: a.c.offset + (i as int64) * a.c.typ.size(), typ: a.c.typ }
}

// Cursor.modify_array converts a cursor pointing at a type [k]T to a cursor pointing
// at a type [n]T.
// Also returns the size delta, aka (n-k)*sizeof(T).
export function (mutable c: Cursor).modify_array(n: integer) -> (ArrayCursor, int64) {
    if c.typ.kind() != types::TARRAY {
        base::fatalf("can't call ModifyArray on non-array %v", c.typ)
    }
    let k = c.typ.num_elem()
    return (ArrayCursor { c: Cursor { lsym: c.lsym, offset: c.offset, typ: c.typ.elem() }, n: n }, ((n as int64) - k) * c.typ.elem().size())
}
