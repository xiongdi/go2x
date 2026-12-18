// Copyright 2011 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// This file sets up the universe scope and the unsafe package.

module types2

import x.constant
import strings
import unsafe as _

//x:linkname universe cmd/compile/internal/types2.Universe
// The Universe scope contains all predeclared objects of Go.
// It is the outermost scope of any chain of nested scopes.
export let mutable universe: &Scope

//x:linkname unsafe cmd/compile/internal/types2.Unsafe
// The Unsafe package is the package returned by an importer
// for the import path "unsafe".
export let mutable unsafe: &Package

//x:linkname universe_iota cmd/compile/internal/types2.universeIota
let mutable universe_iota: Object
//x:linkname universe_bool cmd/compile/internal/types2.universeBool
let mutable universe_bool: Type
//x:linkname universe_byte cmd/compile/internal/types2.universeByte
let mutable universe_byte: Type
//x:linkname universe_rune cmd/compile/internal/types2.universeRune
let mutable universe_rune: Type
//x:linkname universe_error cmd/compile/internal/types2.universeError
let mutable universe_error: Type
//x:linkname universe_any cmd/compile/internal/types2.universeAny
let mutable universe_any: Object
//x:linkname universe_comparable cmd/compile/internal/types2.universeComparable
let mutable universe_comparable: Object

//x:linkname typ cmd/compile/internal/types2.Typ
// Typ contains the predeclared *Basic types indexed by their
// corresponding BasicKind.
//
// The *Basic type for Typ[Byte] will have the name "uint8".
// Use Universe.Lookup("byte").Type() to obtain the specific
// alias basic type named "byte" (and analogous for "rune").
export let typ = ([&Basic; 26]) { INVALID: &Basic { kind_field: INVALID, info_field: 0, name_field: "invalid type" }, BOOL: &Basic { kind_field: BOOL, info_field: IS_BOOLEAN, name_field: "bool" }, INT: &Basic { kind_field: INT, info_field: IS_INTEGER, name_field: "int" }, INT8: &Basic { kind_field: INT8, info_field: IS_INTEGER, name_field: "int8" }, INT16: &Basic { kind_field: INT16, info_field: IS_INTEGER, name_field: "int16" }, INT32: &Basic { kind_field: INT32, info_field: IS_INTEGER, name_field: "int32" }, INT64: &Basic { kind_field: INT64, info_field: IS_INTEGER, name_field: "int64" }, UINT: &Basic { kind_field: UINT, info_field: IS_INTEGER | IS_UNSIGNED, name_field: "uint" }, UINT8: &Basic { kind_field: UINT8, info_field: IS_INTEGER | IS_UNSIGNED, name_field: "uint8" }, UINT16: &Basic { kind_field: UINT16, info_field: IS_INTEGER | IS_UNSIGNED, name_field: "uint16" }, UINT32: &Basic { kind_field: UINT32, info_field: IS_INTEGER | IS_UNSIGNED, name_field: "uint32" }, UINT64: &Basic { kind_field: UINT64, info_field: IS_INTEGER | IS_UNSIGNED, name_field: "uint64" }, UINTPTR: &Basic { kind_field: UINTPTR, info_field: IS_INTEGER | IS_UNSIGNED, name_field: "uintptr" }, FLOAT32: &Basic { kind_field: FLOAT32, info_field: IS_FLOAT, name_field: "float32" }, FLOAT64: &Basic { kind_field: FLOAT64, info_field: IS_FLOAT, name_field: "float64" }, COMPLEX64: &Basic { kind_field: COMPLEX64, info_field: IS_COMPLEX, name_field: "complex64" }, COMPLEX128: &Basic { kind_field: COMPLEX128, info_field: IS_COMPLEX, name_field: "complex128" }, STRING: &Basic { kind_field: STRING, info_field: IS_STRING, name_field: "string" }, UNSAFE_POINTER: &Basic { kind_field: UNSAFE_POINTER, info_field: 0, name_field: "Pointer" }, UNTYPED_BOOL: &Basic { kind_field: UNTYPED_BOOL, info_field: IS_BOOLEAN | IS_UNTYPED, name_field: "untyped bool" }, UNTYPED_INT: &Basic { kind_field: UNTYPED_INT, info_field: IS_INTEGER | IS_UNTYPED, name_field: "untyped int" }, UNTYPED_RUNE: &Basic { kind_field: UNTYPED_RUNE, info_field: IS_INTEGER | IS_UNTYPED, name_field: "untyped rune" }, UNTYPED_FLOAT: &Basic { kind_field: UNTYPED_FLOAT, info_field: IS_FLOAT | IS_UNTYPED, name_field: "untyped float" }, UNTYPED_COMPLEX: &Basic { kind_field: UNTYPED_COMPLEX, info_field: IS_COMPLEX | IS_UNTYPED, name_field: "untyped complex" }, UNTYPED_STRING: &Basic { kind_field: UNTYPED_STRING, info_field: IS_STRING | IS_UNTYPED, name_field: "untyped string" }, UNTYPED_NIL: &Basic { kind_field: UNTYPED_NIL, info_field: IS_UNTYPED, name_field: "untyped nil" } }

//x:linkname basic_aliases cmd/compile/internal/types2.basicAliases
let basic_aliases = ([&Basic; 2]) { &Basic { kind_field: BYTE, info_field: IS_INTEGER | IS_UNSIGNED, name_field: "byte" }, &Basic { kind_field: RUNE, info_field: IS_INTEGER, name_field: "rune" } }

//x:linkname def_predeclared_types cmd/compile/internal/types2.defPredeclaredTypes
function def_predeclared_types() {
    for t in typ {
        def(new_type_name(nopos, nil, t.name_field, t))
    }
    for t_inner in basic_aliases {
        def(new_type_name(nopos, nil, t_inner.name_field, t_inner))
    }
    {
        let obj = new_type_name(nopos, nil, "error", nil)
        let typ_inner = new_named(obj, nil, nil)
        let recv = new_var_inner(RECV_VAR, nopos, nil, "", typ_inner)
        let res = new_var_inner(RESULT_VAR, nopos, nil, "", typ[STRING])
        let sig = new_signature_type(recv, nil, nil, nil, new_tuple(res), false)
        let err = new_func(nopos, nil, "Error", sig)
        let ityp = &Interface { methods: ([&Func]) { err }, complete: true }
        compute_interface_type_set(nil, nopos, ityp)
        typ_inner.from_rhs = ityp
        typ_inner.underlying()
        def(obj)
    }
    {
        let obj = new_type_name(nopos, nil, "Error", nil)
        let typ_1 = new_named(obj, nil, nil)
        let recv = new_var_inner(RECV_VAR, nopos, nil, "", typ_1)
        let res = new_var_inner(RESULT_VAR, nopos, nil, "", typ[STRING])
        let sig = new_signature_type(recv, nil, nil, nil, new_tuple(res), false)
        let err = new_func(nopos, nil, "error", sig)
        err.object.set_exported(true)
        let ityp = &Interface { methods: [err], complete: true }
        compute_interface_type_set(nil, nopos, ityp)
        typ_1.from_rhs = ityp
        typ_1.underlying()
        universe.insert(obj)
    }
    {
        let obj_inner = new_type_name(nopos, nil, "any", nil)
        new_alias(obj_inner, &empty_interface)
        def(obj_inner)
    }
    {
        let obj_inner_2 = new_type_name(nopos, nil, "comparable", nil)
        new_named(obj_inner_2, &Interface { complete: true, tset: &TypeSet { methods: nil, terms: all_termlist, comparable: true } }, nil)
        def(obj_inner_2)
    }
}

//x:linkname predeclared_consts cmd/compile/internal/types2.predeclaredConsts
let predeclared_consts = ([struct { name: string, kind: BasicKind, val: constant::Value }; 3]) { struct { name: string, kind: BasicKind, val: constant::Value } { name: "true", kind: UNTYPED_BOOL, val: constant::make_bool(true) }, struct { name: string, kind: BasicKind, val: constant::Value } { name: "false", kind: UNTYPED_BOOL, val: constant::make_bool(false) }, struct { name: string, kind: BasicKind, val: constant::Value } { name: "iota", kind: UNTYPED_INT, val: constant::make_int64(0) } }

//x:linkname def_predeclared_consts cmd/compile/internal/types2.defPredeclaredConsts
function def_predeclared_consts() {
    for c in predeclared_consts {
        def(new_const(nopos, nil, c.name, typ[c.kind], c.val))
    }
}

//x:linkname def_predeclared_nil cmd/compile/internal/types2.defPredeclaredNil
function def_predeclared_nil() {
    def(&Nil { object: Object_inner { name_field: "nil", typ: typ[UNTYPED_NIL] } })
}

// A builtinId is the id of a builtin function.
newtype BuiltinId = integer

// universe scope
const APPEND: BuiltinId = 0
const CAP: BuiltinId = 1
const CLEAR: BuiltinId = 2
const CLOSE: BuiltinId = 3
const COMPLEX: BuiltinId = 4
const COPY: BuiltinId = 5
const DELETE: BuiltinId = 6
const IMAG: BuiltinId = 7
const LEN: BuiltinId = 8
const MAKE: BuiltinId = 9
const MAX: BuiltinId = 10
const MIN: BuiltinId = 11
const NEW: BuiltinId = 12
const PANIC: BuiltinId = 13
const PRINT: BuiltinId = 14
const PRINTLN: BuiltinId = 15
const REAL: BuiltinId = 16
const RECOVER: BuiltinId = 17
// package unsafe
const ADD: BuiltinId = 18
const ALIGNOF: BuiltinId = 19
const OFFSETOF: BuiltinId = 20
const SIZEOF: BuiltinId = 21
const SLICE: BuiltinId = 22
const SLICE_DATA: BuiltinId = 23
const STRING_inner: BuiltinId = 24
const STRING_DATA: BuiltinId = 25
// testing support
const ASSERT: BuiltinId = 26
const TRACE: BuiltinId = 27

//x:linkname predeclared_funcs cmd/compile/internal/types2.predeclaredFuncs
let predeclared_funcs = ([struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind }; 28]) { APPEND: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "append", nargs: 1, variadic: true, kind: EXPRESSION }, CAP: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "cap", nargs: 1, variadic: false, kind: EXPRESSION }, CLEAR: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "clear", nargs: 1, variadic: false, kind: STATEMENT }, CLOSE: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "close", nargs: 1, variadic: false, kind: STATEMENT }, COMPLEX: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "complex", nargs: 2, variadic: false, kind: EXPRESSION }, COPY: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "copy", nargs: 2, variadic: false, kind: STATEMENT }, DELETE: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "delete", nargs: 2, variadic: false, kind: STATEMENT }, IMAG: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "imag", nargs: 1, variadic: false, kind: EXPRESSION }, LEN: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "len", nargs: 1, variadic: false, kind: EXPRESSION }, MAKE: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "make", nargs: 1, variadic: true, kind: EXPRESSION }, MAX: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "max", nargs: 1, variadic: true, kind: EXPRESSION }, MIN: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "min", nargs: 1, variadic: true, kind: EXPRESSION }, NEW: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "new", nargs: 1, variadic: false, kind: EXPRESSION }, PANIC: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "panic", nargs: 1, variadic: false, kind: STATEMENT }, PRINT: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "print", nargs: 0, variadic: true, kind: STATEMENT }, PRINTLN: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "println", nargs: 0, variadic: true, kind: STATEMENT }, REAL: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "real", nargs: 1, variadic: false, kind: EXPRESSION }, RECOVER: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "recover", nargs: 0, variadic: false, kind: STATEMENT }, ADD: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "Add", nargs: 2, variadic: false, kind: EXPRESSION }, ALIGNOF: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "Alignof", nargs: 1, variadic: false, kind: EXPRESSION }, OFFSETOF: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "Offsetof", nargs: 1, variadic: false, kind: EXPRESSION }, SIZEOF: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "Sizeof", nargs: 1, variadic: false, kind: EXPRESSION }, SLICE: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "Slice", nargs: 2, variadic: false, kind: EXPRESSION }, SLICE_DATA: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "SliceData", nargs: 1, variadic: false, kind: EXPRESSION }, STRING_inner: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "String", nargs: 2, variadic: false, kind: EXPRESSION }, STRING_DATA: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "StringData", nargs: 1, variadic: false, kind: EXPRESSION }, ASSERT: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "assert", nargs: 1, variadic: false, kind: STATEMENT }, TRACE: struct { name: string, nargs: integer, variadic: boolean, kind: ExprKind } { name: "trace", nargs: 0, variadic: true, kind: STATEMENT } }

//x:linkname def_predeclared_funcs cmd/compile/internal/types2.defPredeclaredFuncs
function def_predeclared_funcs() {
    for i in 0..<predeclared_funcs.length() {
        let id_inner = (i as BuiltinId)
        if (id_inner == ASSERT) or (id_inner == TRACE) {
            continue
        }
        def(new_builtin(id_inner))
    }
}

//x:linkname def_predeclared_test_funcs cmd/compile/internal/types2.DefPredeclaredTestFuncs
// DefPredeclaredTestFuncs defines the assert and trace built-ins.
// These built-ins are intended for debugging and testing of this
// package only.
export function def_predeclared_test_funcs() {
    if universe.lookup("assert") != nil {
        return
    }
    def(new_builtin(ASSERT))
    def(new_builtin(TRACE))
}

function init() {
    universe = new_scope(nil, nopos, nopos, "universe")
    unsafe = new_package("unsafe", "unsafe")
    unsafe.complete_field = true
    def_predeclared_types()
    def_predeclared_consts()
    def_predeclared_nil()
    def_predeclared_funcs()
    universe_iota = universe.lookup("iota")
    universe_bool = universe.lookup("bool").type()
    universe_byte = universe.lookup("byte").type()
    universe_rune = universe.lookup("rune").type()
    universe_error = universe.lookup("error").type()
    universe_any = universe.lookup("any")
    universe_comparable = universe.lookup("comparable")
}

// Objects with names containing blanks are internal and not entered into
// a scope. Objects with exported names are inserted in the unsafe package
// scope; other objects are inserted in the universe scope.
function def(obj: Object) {
    assert(obj.type() != nil)
    let name = obj.name()
    if strings::contains(name, " ") {
        return
    }
    {
        let typ_inner = as_named(obj.type())
        if typ_inner != nil {
            typ_inner.obj_field = assert_as<&TypeName>(obj)
        }
    }
    let mutable scope = universe
    if obj.exported() {
        scope = unsafe.scope_field
        when obj is type {
            &TypeName as obj_inner => {
                obj_inner.object.pkg_field = unsafe
            }
            &Builtin as obj_inner => {
                obj_inner.object.pkg_field = unsafe
            }
            _ => {
                panic("unreachable")
            }
        }
    }
    if scope.insert(obj) != nil {
        panic("double declaration of predeclared identifier")
    }
}
