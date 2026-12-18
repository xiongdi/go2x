// Copyright 2009 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module types

import cmd.compile.internal.base
import cmd.internal.src
import unsafe as _

//x:linkname basic_types cmd/compile/internal/types.basicTypes
let mutable basic_types = ([struct { name: string, etype: Kind }; 14]) { struct { name: string, etype: Kind } { name: "int8", etype: TINT8 }, struct { name: string, etype: Kind } { name: "int16", etype: TINT16 }, struct { name: string, etype: Kind } { name: "int32", etype: TINT32 }, struct { name: string, etype: Kind } { name: "int64", etype: TINT64 }, struct { name: string, etype: Kind } { name: "uint8", etype: TUINT8 }, struct { name: string, etype: Kind } { name: "uint16", etype: TUINT16 }, struct { name: string, etype: Kind } { name: "uint32", etype: TUINT32 }, struct { name: string, etype: Kind } { name: "uint64", etype: TUINT64 }, struct { name: string, etype: Kind } { name: "float32", etype: TFLOAT32 }, struct { name: string, etype: Kind } { name: "float64", etype: TFLOAT64 }, struct { name: string, etype: Kind } { name: "complex64", etype: TCOMPLEX64 }, struct { name: string, etype: Kind } { name: "complex128", etype: TCOMPLEX128 }, struct { name: string, etype: Kind } { name: "bool", etype: TBOOL }, struct { name: string, etype: Kind } { name: "string", etype: TSTRING } }

let mutable typedefs = ([struct { name: string, etype: Kind, sameas32: Kind, sameas64: Kind }; 3]) { struct { name: string, etype: Kind, sameas32: Kind, sameas64: Kind } { name: "int", etype: TINT, sameas32: TINT32, sameas64: TINT64 }, struct { name: string, etype: Kind, sameas32: Kind, sameas64: Kind } { name: "uint", etype: TUINT, sameas32: TUINT32, sameas64: TUINT64 }, struct { name: string, etype: Kind, sameas32: Kind, sameas64: Kind } { name: "uintptr", etype: TUINTPTR, sameas32: TUINT32, sameas64: TUINT64 } }

//x:linkname init_types cmd/compile/internal/types.InitTypes
export function init_types(def_type_name: (sym: &Sym, typ: &Type) -> Object) {
    if ptr_size == 0 {
        base::fatalf("InitTypes called before PtrSize was set")
    }
    slice_ptr_offset = 0
    slice_len_offset = round_up(slice_ptr_offset + (ptr_size as int64), (ptr_size as int64))
    slice_cap_offset = round_up(slice_len_offset + (ptr_size as int64), (ptr_size as int64))
    slice_size = round_up(slice_cap_offset + (ptr_size as int64), (ptr_size as int64))
    string_size = round_up(slice_len_offset + (ptr_size as int64), (ptr_size as int64))
    {
        let mutable et = (0 as Kind)
        while et < NTYPE {
            sim_type[et] = et
            et += 1
        }
    }
    types[TANY] = new_type(TANY)
    types[TINTER] = new_interface(nil)
    check_size(types[TINTER])
    let def_basic = function(kind: Kind, pkg: &Pkg, name: string) -> &Type {
        let typ = new_type(kind)
        let obj = def_type_name(pkg.lookup(name), typ)
        typ.obj_field = obj
        if kind != TANY {
            check_size(typ)
        }
        return typ
    }
    for s in &basic_types {
        types[s.etype] = def_basic(s.etype, builtin_pkg, s.name)
    }
    for s_inner in &typedefs {
        let mutable sameas = s_inner.sameas32
        if ptr_size == 8 {
            sameas = s_inner.sameas64
        }
        sim_type[s_inner.etype] = sameas
        types[s_inner.etype] = def_basic(s_inner.etype, builtin_pkg, s_inner.name)
    }
    byte_type = def_basic(TUINT8, builtin_pkg, "byte")
    rune_type = def_basic(TINT32, builtin_pkg, "rune")
    defer_check_size()
    error_type = def_basic(TFORW, builtin_pkg, "error")
    error_type.set_underlying(make_error_interface())
    resume_check_size()
    defer_check_size()
    x_error_type = def_basic(TFORW, builtin_pkg, "Error")
    x_error_type.set_underlying(make_x_error_interface())
    resume_check_size()
    defer_check_size()
    comparable_type = def_basic(TFORW, builtin_pkg, "comparable")
    comparable_type.set_underlying(make_comparable_interface())
    resume_check_size()
    defer_check_size()
    any_type = def_basic(TFORW, builtin_pkg, "any")
    any_type.set_underlying(new_interface(nil))
    resume_check_size()
    types[TUNSAFEPTR] = def_basic(TUNSAFEPTR, unsafe_pkg, "Pointer")
    types[TBLANK] = new_type(TBLANK)
    types[TNIL] = new_type(TNIL)
    sim_type[TMAP] = TPTR
    sim_type[TCHAN] = TPTR
    sim_type[TFUNC] = TPTR
    sim_type[TUNSAFEPTR] = TPTR
    {
        let mutable et_inner = TINT8
        while et_inner <= TUINT64 {
            is_int[et_inner] = true
            et_inner += 1
        }
    }
    is_int[TINT] = true
    is_int[TUINT] = true
    is_int[TUINTPTR] = true
    is_float[TFLOAT32] = true
    is_float[TFLOAT64] = true
    is_complex[TCOMPLEX64] = true
    is_complex[TCOMPLEX128] = true
}

//x:linkname make_error_interface cmd/compile/internal/types.makeErrorInterface
function make_error_interface() -> &Type {
    let sig = new_signature(fake_recv(), nil, ([&Field]) { new_field(src::no_x_pos, nil, types[TSTRING]) })
    let method = new_field(src::no_x_pos, local_pkg.lookup("Error"), sig)
    return new_interface(([&Field]) { method })
}

function make_x_error_interface() -> &Type {
    let sig = new_signature(fake_recv(), nil, ([&Field]) { new_field(src::no_x_pos, nil, types[TSTRING]) })
    let sym = local_pkg.lookup("error")
    sym.set_exported(true)
    let method = new_field(src::no_x_pos, sym, sig)
    return new_interface(([&Field]) { method })
}

//x:linkname make_comparable_interface cmd/compile/internal/types.makeComparableInterface
// makeComparableInterface makes the predefined "comparable" interface in the
// built-in package. It has a unique name, but no methods.
function make_comparable_interface() -> &Type {
    return new_interface(nil)
}
