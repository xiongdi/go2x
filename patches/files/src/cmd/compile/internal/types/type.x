// Copyright 2017 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module types

import cmd.compile.internal.base
import cmd.internal.objabi
import cmd.internal.src
import fmt
import x.constant
import internal.types.errors
import strings
import sync
import unsafe as _

// Object represents an ir.Node, but without needing to import cmd/compile/internal/ir,
// which would cause an import cycle. The uses in other packages must type assert
// values of type Object to ir.Node or a more specific type.
export interface Object {
    function pos() -> src::XPos
    function sym() -> &Sym
    function type() -> &Type
}

// Kind describes a kind of type.
export newtype Kind = uint8

export const TXXX: Kind = 0
export const TINT8: Kind = 1
export const TUINT8: Kind = 2
export const TINT16: Kind = 3
export const TUINT16: Kind = 4
export const TINT32: Kind = 5
export const TUINT32: Kind = 6
export const TINT64: Kind = 7
export const TUINT64: Kind = 8
export const TINT: Kind = 9
export const TUINT: Kind = 10
export const TUINTPTR: Kind = 11
export const TCOMPLEX64: Kind = 12
export const TCOMPLEX128: Kind = 13
export const TFLOAT32: Kind = 14
export const TFLOAT64: Kind = 15
export const TBOOL: Kind = 16
export const TPTR: Kind = 17
export const TFUNC: Kind = 18
export const TSLICE: Kind = 19
export const TARRAY: Kind = 20
export const TSTRUCT: Kind = 21
export const TCHAN: Kind = 22
export const TMAP: Kind = 23
export const TINTER: Kind = 24
export const TFORW: Kind = 25
export const TANY: Kind = 26
export const TSTRING: Kind = 27
export const TUNSAFEPTR: Kind = 28
// pseudo-types for literals
export const TIDEAL: Kind = 29
export const TNIL: Kind = 30
export const TBLANK: Kind = 31
// pseudo-types used temporarily only during frame layout (CalcSize())
export const TFUNCARGS: Kind = 32
export const TCHANARGS: Kind = 33
// SSA backend types
export const TSSA: Kind = 34
export const TTUPLE: Kind = 35
export const TRESULTS: Kind = 36
export const NTYPE: Kind = 37

// ChanDir is whether a channel can send, receive, or both.
export newtype ChanDir = uint8

export function (c: ChanDir).can_recv() -> boolean {
    return (c & CRECV) != 0
}

export function (c: ChanDir).can_send() -> boolean {
    return (c & CSEND) != 0
}

// types of channel
// must match ../../../../reflect/type.go:/ChanDir
export const CRECV: ChanDir = 1 << 0
export const CSEND: ChanDir = 1 << 1
export const CBOTH: ChanDir = CRECV | CSEND

//x:linkname types cmd/compile/internal/types.Types
// Types stores pointers to predeclared named types.
//
// It also stores pointers to several special types:
//   - Types[TANY] is the placeholder "any" type recognized by SubstArgTypes.
//   - Types[TBLANK] represents the blank variable's type.
//   - Types[TINTER] is the canonical "interface{}" type.
//   - Types[TNIL] represents the predeclared "nil" value's type.
//   - Types[TUNSAFEPTR] is package unsafe's Pointer type.
export let mutable types: [&Type; NTYPE]

//x:linkname any_type cmd/compile/internal/types.AnyType
// Predeclared alias types. These are actually created as distinct
// defined types for better error messages, but are then specially
// treated as identical to their respective underlying types.
export let mutable any_type: &Type
//x:linkname byte_type cmd/compile/internal/types.ByteType
export let mutable byte_type: &Type
//x:linkname rune_type cmd/compile/internal/types.RuneType
export let mutable rune_type: &Type
//x:linkname error_type cmd/compile/internal/types.ErrorType
// Predeclared error interface type.
export let mutable error_type: &Type

// Predeclared X Error interface type.
export let mutable x_error_type: &Type
//x:linkname comparable_type cmd/compile/internal/types.ComparableType
// Predeclared comparable interface type.
export let mutable comparable_type: &Type
//x:linkname untyped_string cmd/compile/internal/types.UntypedString
// Types to represent untyped string and boolean constants.
export let untyped_string = new_type(TSTRING)
//x:linkname untyped_bool cmd/compile/internal/types.UntypedBool
export let untyped_bool = new_type(TBOOL)
//x:linkname untyped_int cmd/compile/internal/types.UntypedInt
// Types to represent untyped numeric constants.
export let untyped_int = new_type(TIDEAL)
//x:linkname untyped_rune cmd/compile/internal/types.UntypedRune
export let untyped_rune = new_type(TIDEAL)
//x:linkname untyped_float cmd/compile/internal/types.UntypedFloat
export let untyped_float = new_type(TIDEAL)
//x:linkname untyped_complex cmd/compile/internal/types.UntypedComplex
export let untyped_complex = new_type(TIDEAL)

//x:linkname untyped_types cmd/compile/internal/types.UntypedTypes
// UntypedTypes maps from a constant.Kind to its untyped Type
// representation.
export let untyped_types = ([&Type; 6]) { constant::BOOL: untyped_bool, constant::STRING: untyped_string, constant::INT: untyped_int, constant::FLOAT: untyped_float, constant::COMPLEX: untyped_complex }

//x:linkname default_kinds cmd/compile/internal/types.DefaultKinds
// DefaultKinds maps from a constant.Kind to its default Kind.
export let default_kinds = ([Kind; 6]) { constant::BOOL: TBOOL, constant::STRING: TSTRING, constant::INT: TINT, constant::FLOAT: TFLOAT64, constant::COMPLEX: TCOMPLEX128 }

// A Type represents a Go type.
//
// There may be multiple unnamed types with identical structure. However, there must
// be a unique Type object for each unique named (defined) type. After noding, a
// package-level type can be looked up by building its unique symbol sym (sym =
// package.Lookup(name)) and checking sym.Def. If sym.Def is non-nil, the type
// already exists at package scope and is available at sym.Def.(*ir.Name).Type().
// Local types (which may have the same name as a package-level type) are
// distinguished by their vargen, which is embedded in their symbol name.
export struct Type {
    extra: any,
    width: int64,
    methods_field: Fields,
    all_methods_field: Fields,
    obj_field: Object,
    underlying_field: &Type,
    cache: struct { ptr: &Type, slice: &Type },
    kind_field: Kind,
    align: uint8,
    int_regs: uint8,
    float_regs: uint8,
    flags: Bitset8,
    alg: AlgKind,
    is_simd_tag: boolean,
    is_simd_field: boolean,
    ptr_bytes: int64,
}

// Registers returns the number of integer and floating-point
// registers required to represent a parameter of this type under the
// ABIInternal calling conventions.
//
// If t must be passed by memory, Registers returns (math.MaxUint8,
// math.MaxUint8).
export function (t: &Type).registers() -> (uint8, uint8) {
    calc_size(t)
    return (t.int_regs, t.float_regs)
}

export function (self_recv: &Type).can_be_an_ssa_aux() {
}

const TYPE_NOT_IN_HEAP = 1 << 0
const TYPE_NOALG = 1 << 1
const TYPE_DEFERWIDTH = 1 << 2
const TYPE_RECUR = 1 << 3
const TYPE_IS_SHAPE = 1 << 4
const TYPE_HAS_SHAPE = 1 << 5
// typeIsFullyInstantiated reports whether a type is fully instantiated generic type; i.e.
// an instantiated generic type where all type arguments are non-generic or fully instantiated generic types.
const TYPE_IS_FULLY_INSTANTIATED = 1 << 6

export function (t: &Type).not_in_heap() -> boolean {
    return (t.flags & TYPE_NOT_IN_HEAP) != 0
}

export function (t: &Type).noalg() -> boolean {
    return (t.flags & TYPE_NOALG) != 0
}

export function (t: &Type).deferwidth() -> boolean {
    return (t.flags & TYPE_DEFERWIDTH) != 0
}

export function (t: &Type).recur() -> boolean {
    return (t.flags & TYPE_RECUR) != 0
}

export function (t: &Type).is_shape() -> boolean {
    return (t.flags & TYPE_IS_SHAPE) != 0
}

export function (t: &Type).has_shape() -> boolean {
    return (t.flags & TYPE_HAS_SHAPE) != 0
}

export function (t: &Type).is_fully_instantiated() -> boolean {
    return (t.flags & TYPE_IS_FULLY_INSTANTIATED) != 0
}

export function (t: &Type).set_not_in_heap(b: boolean) {
    t.flags.set(TYPE_NOT_IN_HEAP, b)
}

export function (t: &Type).set_noalg(b: boolean) {
    t.flags.set(TYPE_NOALG, b)
}

export function (t: &Type).set_deferwidth(b: boolean) {
    t.flags.set(TYPE_DEFERWIDTH, b)
}

export function (t: &Type).set_recur(b: boolean) {
    t.flags.set(TYPE_RECUR, b)
}

export function (t: &Type).set_is_fully_instantiated(b: boolean) {
    t.flags.set(TYPE_IS_FULLY_INSTANTIATED, b)
}

// Should always do SetHasShape(true) when doing SetIsShape(true).
export function (t: &Type).set_is_shape(b: boolean) {
    t.flags.set(TYPE_IS_SHAPE, b)
}

export function (t: &Type).set_has_shape(b: boolean) {
    t.flags.set(TYPE_HAS_SHAPE, b)
}

// Kind returns the kind of type t.
export function (t: &Type).kind() -> Kind {
    return t.kind_field
}

// Sym returns the name of type t.
export function (t: &Type).sym() -> &Sym {
    if t.obj_field != nil {
        return t.obj_field.sym()
    }
    return nil
}

// Underlying returns the underlying type of type t.
export function (t: &Type).underlying() -> &Type {
    return t.underlying_field
}

// Pos returns a position associated with t, if any.
// This should only be used for diagnostics.
export function (t: &Type).pos() -> src::XPos {
    if t.obj_field != nil {
        return t.obj_field.pos()
    }
    return src::no_x_pos
}

// Map contains Type fields specific to maps.
export struct Map {
    export key: &Type `json:"Key"`,
    export elem: &Type `json:"Elem"`,
    export group: &Type `json:"Group"`,
}

// MapType returns t's extra map-specific fields.
export function (t: &Type).map_type() -> &Map {
    t.want_etype(TMAP)
    return assert_as<&Map>(t.extra)
}

// Forward contains Type fields specific to forward types.
export struct Forward {
    export copyto: [&Type] `json:"Copyto"`,
    export embedlineno: src::XPos `json:"Embedlineno"`,
}

// forwardType returns t's extra forward-type-specific fields.
function (t: &Type).forward_type() -> &Forward {
    t.want_etype(TFORW)
    return assert_as<&Forward>(t.extra)
}

// Func contains Type fields specific to func types.
export struct Func {
    all_params: [&Field],
    start_params: integer,
    start_results: integer,
    results_tuple: &Type,
    export argwid: int64 `json:"Argwid"`,
}

function (ft: &Func).recvs() -> [&Field] {
    return ft.all_params[..<ft.start_params]
}

function (ft: &Func).params() -> [&Field] {
    return ft.all_params[ft.start_params..<ft.start_results]
}

function (ft: &Func).results() -> [&Field] {
    return ft.all_params[ft.start_results..]
}

function (ft: &Func).recv_params() -> [&Field] {
    return ft.all_params[..<ft.start_results]
}

function (ft: &Func).params_results() -> [&Field] {
    return ft.all_params[ft.start_params..]
}

// funcType returns t's extra func-specific fields.
function (t: &Type).func_type() -> &Func {
    t.want_etype(TFUNC)
    return assert_as<&Func>(t.extra)
}

// Struct contains Type fields specific to struct types.
export struct Struct {
    fields: Fields,
    export map: &Type `json:"Map"`,
    export param_tuple: boolean `json:"ParamTuple"`,
}

// StructType returns t's extra struct-specific fields.
export function (t: &Type).struct_type() -> &Struct {
    t.want_etype(TSTRUCT)
    return assert_as<&Struct>(t.extra)
}

// Interface contains Type fields specific to interface types.
export struct Interface {
}

// Ptr contains Type fields specific to pointer types.
export struct Ptr {
    export elem: &Type `json:"Elem"`,
}

// ChanArgs contains Type fields specific to TCHANARGS types.
export struct ChanArgs {
    export t: &Type `json:"T"`,
}

// FuncArgs contains Type fields specific to TFUNCARGS types.
export struct FuncArgs {
    export t: &Type `json:"T"`,
}

// Chan contains Type fields specific to channel types.
export struct Chan {
    export elem: &Type `json:"Elem"`,
    export dir: ChanDir `json:"Dir"`,
}

// chanType returns t's extra channel-specific fields.
function (t: &Type).chan_type() -> &Chan {
    t.want_etype(TCHAN)
    return assert_as<&Chan>(t.extra)
}

export struct Tuple {
    first: &Type,
    second: &Type,
}

// Results are the output from calls that will be late-expanded.
export struct Results {
    export types: [&Type] `json:"Types"`,
}

// Array contains Type fields specific to array types.
export struct Array {
    export elem: &Type `json:"Elem"`,
    export bound: int64 `json:"Bound"`,
}

// Slice contains Type fields specific to slice types.
export struct Slice {
    export elem: &Type `json:"Elem"`,
}

// A Field is a (Sym, Type) pairing along with some other information, and,
// depending on the context, is used to represent:
//   - a field in a struct
//   - a method in an interface or associated with a named type
//   - a function parameter
export struct Field {
    flags: Bitset8,
    export embedded: uint8 `json:"Embedded"`,
    export pos: src::XPos `json:"Pos"`,
    export sym: &Sym `json:"Sym"`,
    export type: &Type `json:"Type"`,
    export note: string `json:"Note"`,
    export nname: Object `json:"Nname"`,
    export offset: int64 `json:"Offset"`,
}

const FIELD_IS_DDD = 1 << 0
const FIELD_NOINTERFACE = 1 << 1

export function (f: &Field).is_ddd() -> boolean {
    return (f.flags & FIELD_IS_DDD) != 0
}

export function (f: &Field).nointerface() -> boolean {
    return (f.flags & FIELD_NOINTERFACE) != 0
}

export function (f: &Field).set_is_ddd(b: boolean) {
    f.flags.set(FIELD_IS_DDD, b)
}

export function (f: &Field).set_nointerface(b: boolean) {
    f.flags.set(FIELD_NOINTERFACE, b)
}

// End returns the offset of the first byte immediately after this field.
export function (f: &Field).end() -> int64 {
    return f.offset + f.type.width
}

// IsMethod reports whether f represents a method rather than a struct field.
export function (f: &Field).is_method() -> boolean {
    return (f.type.kind_field == TFUNC) and (f.type.recv() != nil)
}

//x:linkname compare_fields cmd/compile/internal/types.CompareFields
// CompareFields compares two Field values by name.
export function compare_fields(a: &Field, b: &Field) -> integer {
    return compare_syms(a.sym, b.sym)
}

// fields is a pointer to a slice of *Field.
// This saves space in Types that do not have fields or methods
// compared to a simple slice of *Field.
struct Fields {
    s: &[&Field],
}

// Slice returns the entries in f as a slice.
// Changes to the slice entries will be reflected in f.
export function (f: &Fields).slice() -> [&Field] {
    if f.s == nil {
        return nil
    }
    return *f.s
}

// Set sets f to a slice.
// This takes ownership of the slice.
export function (f: &Fields).set(s: [&Field]) {
    if s.length() == 0 {
        f.s = nil
    } else {
        let t = s
        f.s = &t
    }
}

//x:linkname new_type cmd/compile/internal/types.newType
// newType returns a new Type of the specified kind.
function new_type(et: Kind) -> &Type {
    let t = &Type { kind_field: et, width: BADWIDTH }
    t.underlying_field = t
    when t.kind_field is {
        TMAP => {
            t.extra = &Map {}
        }
        TFORW => {
            t.extra = &Forward {}
        }
        TFUNC => {
            t.extra = &Func {}
        }
        TSTRUCT => {
            t.extra = &Struct {}
        }
        TINTER => {
            t.extra = &Interface {}
        }
        TPTR => {
            t.extra = Ptr {}
        }
        TCHANARGS => {
            t.extra = ChanArgs {}
        }
        TFUNCARGS => {
            t.extra = FuncArgs {}
        }
        TCHAN => {
            t.extra = &Chan {}
        }
        TTUPLE => {
            t.extra = &Tuple {}
        }
        TRESULTS => {
            t.extra = &Results {}
        }
    }
    return t
}

//x:linkname new_array cmd/compile/internal/types.NewArray
// NewArray returns a new fixed-length array Type.
export function new_array(elem: &Type, bound: int64) -> &Type {
    if bound < 0 {
        base::fatalf("NewArray: invalid bound %v", bound)
    }
    let t = new_type(TARRAY)
    t.extra = &Array { elem: elem, bound: bound }
    if elem.has_shape() {
        t.set_has_shape(true)
    }
    if elem.not_in_heap() {
        t.set_not_in_heap(true)
    }
    return t
}

//x:linkname new_slice cmd/compile/internal/types.NewSlice
// NewSlice returns the slice Type with element type elem.
export function new_slice(elem: &Type) -> &Type {
    {
        let t = elem.cache.slice
        if t != nil {
            if t.elem() != elem {
                base::fatalf("elem mismatch")
            }
            if elem.has_shape() != t.has_shape() {
                base::fatalf("Incorrect HasShape flag for cached slice type")
            }
            return t
        }
    }
    let t_inner = new_type(TSLICE)
    t_inner.extra = Slice { elem: elem }
    elem.cache.slice = t_inner
    if elem.has_shape() {
        t_inner.set_has_shape(true)
    }
    return t_inner
}

//x:linkname new_chan cmd/compile/internal/types.NewChan
// NewChan returns a new chan Type with direction dir.
export function new_chan(elem: &Type, dir: ChanDir) -> &Type {
    let t = new_type(TCHAN)
    let ct = t.chan_type()
    ct.elem = elem
    ct.dir = dir
    if elem.has_shape() {
        t.set_has_shape(true)
    }
    return t
}

//x:linkname new_tuple cmd/compile/internal/types.NewTuple
export function new_tuple(t1: &Type, t2: &Type) -> &Type {
    let t = new_type(TTUPLE)
    assert_as<&Tuple>(t.extra).first = t1
    assert_as<&Tuple>(t.extra).second = t2
    if t1.has_shape() or t2.has_shape() {
        t.set_has_shape(true)
    }
    return t
}

//x:linkname new_results_inner cmd/compile/internal/types.newResults
function new_results_inner(types_inner: [&Type]) -> &Type {
    let t = new_type(TRESULTS)
    assert_as<&Results>(t.extra).types = types_inner
    return t
}

//x:linkname new_results cmd/compile/internal/types.NewResults
export function new_results(types_inner: [&Type]) -> &Type {
    if (types_inner.length() == 1) and (types_inner[0] == type_mem) {
        return type_result_mem
    }
    return new_results_inner(types_inner)
}

//x:linkname new_ssa cmd/compile/internal/types.newSSA
function new_ssa(name: string) -> &Type {
    let t = new_type(TSSA)
    t.extra = name
    return t
}

//x:linkname new_simd cmd/compile/internal/types.newSIMD
function new_simd(name: string) -> &Type {
    let t = new_ssa(name)
    t.is_simd_field = true
    return t
}

//x:linkname new_map cmd/compile/internal/types.NewMap
// NewMap returns a new map Type with key type k and element (aka value) type v.
export function new_map(k: &Type, v: &Type) -> &Type {
    let t = new_type(TMAP)
    let mt = t.map_type()
    mt.key = k
    mt.elem = v
    if k.has_shape() or v.has_shape() {
        t.set_has_shape(true)
    }
    return t
}

//x:linkname new_ptr_cache_enabled cmd/compile/internal/types.NewPtrCacheEnabled
// NewPtrCacheEnabled controls whether *T Types are cached in T.
// Caching is disabled just before starting the backend.
// This allows the backend to run concurrently.
export let new_ptr_cache_enabled = true

//x:linkname new_ptr cmd/compile/internal/types.NewPtr
// NewPtr returns the pointer type pointing to t.
export function new_ptr(elem: &Type) -> &Type {
    if elem == nil {
        base::fatalf("NewPtr: pointer to elem Type is nil")
    }
    {
        let t = elem.cache.ptr
        if t != nil {
            if t.elem() != elem {
                base::fatalf("NewPtr: elem mismatch")
            }
            if elem.has_shape() != t.has_shape() {
                base::fatalf("Incorrect HasShape flag for cached pointer type")
            }
            return t
        }
    }
    let t_inner = new_type(TPTR)
    t_inner.extra = Ptr { elem: elem }
    t_inner.width = (ptr_size as int64)
    t_inner.align = (ptr_size as uint8)
    t_inner.int_regs = 1
    if new_ptr_cache_enabled {
        elem.cache.ptr = t_inner
    }
    if elem.has_shape() {
        t_inner.set_has_shape(true)
    }
    t_inner.alg = AMEM
    if elem.noalg() {
        t_inner.set_noalg(true)
        t_inner.alg = ANOALG
    }
    t_inner.ptr_bytes = (ptr_size as int64)
    return t_inner
}

//x:linkname new_chan_args cmd/compile/internal/types.NewChanArgs
// NewChanArgs returns a new TCHANARGS type for channel type c.
export function new_chan_args(c: &Type) -> &Type {
    let t = new_type(TCHANARGS)
    t.extra = ChanArgs { t: c }
    return t
}

//x:linkname new_func_args cmd/compile/internal/types.NewFuncArgs
// NewFuncArgs returns a new TFUNCARGS type for func type f.
export function new_func_args(f: &Type) -> &Type {
    let t = new_type(TFUNCARGS)
    t.extra = FuncArgs { t: f }
    return t
}

//x:linkname new_field cmd/compile/internal/types.NewField
export function new_field(pos: src::XPos, sym: &Sym, typ: &Type) -> &Field {
    let f = &Field { pos: pos, sym: sym, type: typ, offset: BADWIDTH }
    if typ == nil {
        base::fatalf("typ is nil")
    }
    return f
}

//x:linkname subst_any cmd/compile/internal/types.SubstAny
// SubstAny walks t, replacing instances of "any" with successive
// elements removed from types.  It returns the substituted type.
export function subst_any(mutable t: &Type, types_inner: &[&Type]) -> &Type {
    if t == nil {
        return nil
    }
    when t.kind_field is {
        _ => {
        }
        TANY => {
            if (*types_inner).length() == 0 {
                base::fatalf("SubstArgTypes: not enough argument types")
            }
            t = (*types_inner)[0]
            *types_inner = (*types_inner)[1..]
        }
        TPTR => {
            let elem = subst_any(t.elem(), types_inner)
            if elem != t.elem() {
                t = t.copy()
                t.extra = Ptr { elem: elem }
            }
        }
        TARRAY => {
            let elem_inner = subst_any(t.elem(), types_inner)
            if elem_inner != t.elem() {
                t = t.copy()
                assert_as<&Array>(t.extra).elem = elem_inner
            }
        }
        TSLICE => {
            let elem_inner_2 = subst_any(t.elem(), types_inner)
            if elem_inner_2 != t.elem() {
                t = t.copy()
                t.extra = Slice { elem: elem_inner_2 }
            }
        }
        TCHAN => {
            let elem_inner_3 = subst_any(t.elem(), types_inner)
            if elem_inner_3 != t.elem() {
                t = t.copy()
                assert_as<&Chan>(t.extra).elem = elem_inner_3
            }
        }
        TMAP => {
            let key = subst_any(t.key(), types_inner)
            let elem_inner_4 = subst_any(t.elem(), types_inner)
            if (key != t.key()) or (elem_inner_4 != t.elem()) {
                t = t.copy()
                assert_as<&Map>(t.extra).key = key
                assert_as<&Map>(t.extra).elem = elem_inner_4
            }
        }
        TFUNC => {
            let mutable ft = t.func_type()
            let all_params = subst_fields(ft.all_params, types_inner)
            t = t.copy()
            ft = t.func_type()
            ft.all_params = all_params
            let mutable rt = ft.results_tuple
            rt = rt.copy()
            ft.results_tuple = rt
            rt.set_fields(t.results())
        }
        TSTRUCT => {
            let nfs = subst_fields(t.fields(), types_inner)
            t = t.copy()
            t.set_fields(nfs)
        }
    }
    return t
}

//x:linkname subst_fields cmd/compile/internal/types.substFields
function subst_fields(fields: [&Field], types_inner: &[&Type]) -> [&Field] {
    let nfs = ([&Field])::with_length(fields.length())
    for (i, f) in fields {
        let nft = subst_any(f.type, types_inner)
        nfs[i] = f.copy()
        nfs[i].type = nft
    }
    return nfs
}

// copy returns a shallow copy of the Type.
function (t: &Type).copy() -> &Type {
    if t == nil {
        return nil
    }
    let nt = *t
    when t.kind_field is {
        TMAP => {
            let x = *assert_as<&Map>(t.extra)
            nt.extra = &x
        }
        TFORW => {
            let x_inner = *assert_as<&Forward>(t.extra)
            nt.extra = &x_inner
        }
        TFUNC => {
            let x_inner_2 = *assert_as<&Func>(t.extra)
            nt.extra = &x_inner_2
        }
        TSTRUCT => {
            let x_inner_3 = *assert_as<&Struct>(t.extra)
            nt.extra = &x_inner_3
        }
        TINTER => {
            let x_inner_4 = *assert_as<&Interface>(t.extra)
            nt.extra = &x_inner_4
        }
        TCHAN => {
            let x_inner_5 = *assert_as<&Chan>(t.extra)
            nt.extra = &x_inner_5
        }
        TARRAY => {
            let x_inner_6 = *assert_as<&Array>(t.extra)
            nt.extra = &x_inner_6
        }
        TTUPLE, TSSA, TRESULTS => {
            base::fatalf("ssa types cannot be copied")
        }
    }
    if t.underlying_field == t {
        nt.underlying_field = &nt
    }
    return &nt
}

export function (f: &Field).copy() -> &Field {
    let nf = *f
    return &nf
}

function (t: &Type).want_etype(et: Kind) {
    if t.kind_field != et {
        base::fatalf("want %v, but have %v", et, t)
    }
}

// ResultsTuple returns the result type of signature type t as a tuple.
// This can be used as the type of multi-valued call expressions.
export function (t: &Type).results_tuple() -> &Type {
    return t.func_type().results_tuple
}

// Recvs returns a slice of receiver parameters of signature type t.
// The returned slice always has length 0 or 1.
export function (t: &Type).recvs() -> [&Field] {
    return t.func_type().recvs()
}

// Params returns a slice of regular parameters of signature type t.
export function (t: &Type).params() -> [&Field] {
    return t.func_type().params()
}

// Results returns a slice of result parameters of signature type t.
export function (t: &Type).results() -> [&Field] {
    return t.func_type().results()
}

// RecvParamsResults returns a slice containing all of the
// signature's parameters in receiver (if any), (normal) parameters,
// and then results.
export function (t: &Type).recv_params_results() -> [&Field] {
    return t.func_type().all_params
}

// RecvParams returns a slice containing the signature's receiver (if
// any) followed by its (normal) parameters.
export function (t: &Type).recv_params() -> [&Field] {
    return t.func_type().recv_params()
}

// ParamsResults returns a slice containing the signature's (normal)
// parameters followed by its results.
export function (t: &Type).params_results() -> [&Field] {
    return t.func_type().params_results()
}

export function (t: &Type).num_recvs() -> integer {
    return t.recvs().length()
}

export function (t: &Type).num_params() -> integer {
    return t.params().length()
}

export function (t: &Type).num_results() -> integer {
    return t.results().length()
}

// IsVariadic reports whether function type t is variadic.
export function (t: &Type).is_variadic() -> boolean {
    let n = t.num_params()
    return (n > 0) and t.param(n - 1).is_ddd()
}

// Recv returns the receiver of function type t, if any.
export function (t: &Type).recv() -> &Field {
    {
        let s = t.recvs()
        if s.length() == 1 {
            return s[0]
        }
    }
    return nil
}

// Param returns the i'th parameter of signature type t.
export function (t: &Type).param(i: integer) -> &Field {
    return t.params()[i]
}

// Result returns the i'th result of signature type t.
export function (t: &Type).result(i: integer) -> &Field {
    return t.results()[i]
}

// Key returns the key type of map type t.
export function (t: &Type).key() -> &Type {
    t.want_etype(TMAP)
    return assert_as<&Map>(t.extra).key
}

// Elem returns the type of elements of t.
// Usable with pointers, channels, arrays, slices, and maps.
export function (t: &Type).elem() -> &Type {
    when t.kind_field is {
        TPTR => {
            return assert_as<Ptr>(t.extra).elem
        }
        TARRAY => {
            return assert_as<&Array>(t.extra).elem
        }
        TSLICE => {
            return assert_as<Slice>(t.extra).elem
        }
        TCHAN => {
            return assert_as<&Chan>(t.extra).elem
        }
        TMAP => {
            return assert_as<&Map>(t.extra).elem
        }
    }
    base::fatalf("Type.Elem %s", t.kind_field)
    return nil
}

// ChanArgs returns the channel type for TCHANARGS type t.
export function (t: &Type).chan_args() -> &Type {
    t.want_etype(TCHANARGS)
    return assert_as<ChanArgs>(t.extra).t
}

// FuncArgs returns the func type for TFUNCARGS type t.
export function (t: &Type).func_args() -> &Type {
    t.want_etype(TFUNCARGS)
    return assert_as<FuncArgs>(t.extra).t
}

// IsFuncArgStruct reports whether t is a struct representing function parameters or results.
export function (t: &Type).is_func_arg_struct() -> boolean {
    return (t.kind_field == TSTRUCT) and assert_as<&Struct>(t.extra).param_tuple
}

// Methods returns a pointer to the base methods (excluding embedding) for type t.
// These can either be concrete methods (for non-interface types) or interface
// methods (for interface types).
export function (t: &Type).methods() -> [&Field] {
    return t.methods_field.slice()
}

// AllMethods returns a pointer to all the methods (including embedding) for type t.
// For an interface type, this is the set of methods that are typically iterated
// over. For non-interface types, AllMethods() only returns a valid result after
// CalcMethods() has been called at least once.
export function (t: &Type).all_methods() -> [&Field] {
    if t.kind_field == TINTER {
        calc_size(t)
    }
    return t.all_methods_field.slice()
}

// SetMethods sets the direct method set for type t (i.e., *not*
// including promoted methods from embedded types).
export function (t: &Type).set_methods(fs: [&Field]) {
    t.methods_field.set(fs)
}

// SetAllMethods sets the set of all methods for type t (i.e.,
// including promoted methods from embedded types).
export function (t: &Type).set_all_methods(fs: [&Field]) {
    t.all_methods_field.set(fs)
}

// fields returns the fields of struct type t.
function (t: &Type).fields_inner() -> &Fields {
    t.want_etype(TSTRUCT)
    return &assert_as<&Struct>(t.extra).fields
}

// Field returns the i'th field of struct type t.
export function (t: &Type).field(i: integer) -> &Field {
    return t.fields()[i]
}

// Fields returns a slice of containing all fields of
// a struct type t.
export function (t: &Type).fields() -> [&Field] {
    return t.fields_inner().slice()
}

// setFields sets struct type t's fields to fields.
function (t: &Type).set_fields(fields: [&Field]) {
    if t.width_calculated() {
        base::fatalf("SetFields of %v: width previously calculated", t)
    }
    t.want_etype(TSTRUCT)
    t.fields_inner().set(fields)
}

// SetInterface sets the base methods of an interface type t.
export function (t: &Type).set_interface(methods: [&Field]) {
    t.want_etype(TINTER)
    t.methods_field.set(methods)
}

// ArgWidth returns the total aligned argument size for a function.
// It includes the receiver, parameters, and results.
export function (t: &Type).arg_width() -> int64 {
    t.want_etype(TFUNC)
    return assert_as<&Func>(t.extra).argwid
}

// Size returns the width of t in bytes.
export function (t: &Type).size() -> int64 {
    if t.kind_field == TSSA {
        return t.width
    }
    calc_size(t)
    return t.width
}

// Alignment returns the alignment of t in bytes.
export function (t: &Type).alignment() -> int64 {
    calc_size(t)
    return (t.align as int64)
}

export function (t: &Type).simple_string() -> string {
    return t.kind_field.string()
}

// Cmp is a comparison between values a and b.
//
//	-1 if a < b
//	 0 if a == b
//	 1 if a > b
export newtype Cmp = int8

export const CM_PLT = ((-1) as Cmp)
export const CM_PEQ = (0 as Cmp)
export const CM_PGT = (1 as Cmp)

// Compare compares types for purposes of the SSA back
// end, returning a Cmp (one of CMPlt, CMPeq, CMPgt).
// The answers are correct for an optimizer
// or code generator, but not necessarily typechecking.
// The order chosen is arbitrary, only consistency and division
// into equivalence classes (Types that compare CMPeq) matters.
export function (t: &Type).compare(x: &Type) -> Cmp {
    if x == t {
        return CM_PEQ
    }
    return t.cmp(x)
}

//x:linkname cmp_for_ne cmd/compile/internal/types.cmpForNe
function cmp_for_ne(x: boolean) -> Cmp {
    if x {
        return CM_PLT
    }
    return CM_PGT
}

function (r: &Sym).cmpsym(s: &Sym) -> Cmp {
    if r == s {
        return CM_PEQ
    }
    if r == nil {
        return CM_PLT
    }
    if s == nil {
        return CM_PGT
    }
    if r.name.length() != s.name.length() {
        return cmp_for_ne(r.name.length() < s.name.length())
    }
    if r.pkg != s.pkg {
        if r.pkg.prefix.length() != s.pkg.prefix.length() {
            return cmp_for_ne(r.pkg.prefix.length() < s.pkg.prefix.length())
        }
        if r.pkg.prefix != s.pkg.prefix {
            return cmp_for_ne(r.pkg.prefix < s.pkg.prefix)
        }
    }
    if r.name != s.name {
        return cmp_for_ne(r.name < s.name)
    }
    return CM_PEQ
}

// cmp compares two *Types t and x, returning CMPlt,
// CMPeq, CMPgt as t<x, t==x, t>x, for an arbitrary
// and optimizer-centric notion of comparison.
// TODO(josharian): make this safe for recursive interface types
// and use in signatlist sorting. See issue 19869.
function (t: &Type).cmp(x: &Type) -> Cmp {
    if t == x {
        return CM_PEQ
    }
    if t == nil {
        return CM_PLT
    }
    if x == nil {
        return CM_PGT
    }
    if t.kind_field != x.kind_field {
        return cmp_for_ne(t.kind_field < x.kind_field)
    }
    if (t.obj_field != nil) or (x.obj_field != nil) {
        when t.kind_field is {
            TUINT8 => {
                if ((t == types[TUINT8]) or (t == byte_type)) and ((x == types[TUINT8]) or (x == byte_type)) {
                    return CM_PEQ
                }
            }
            TINT32 => {
                if ((t == types[rune_type.kind_field]) or (t == rune_type)) and ((x == types[rune_type.kind_field]) or (x == rune_type)) {
                    return CM_PEQ
                }
            }
            TINTER => {
                if ((t == any_type) and x.is_empty_interface()) or ((x == any_type) and t.is_empty_interface()) {
                    return CM_PEQ
                }
            }
        }
    }
    {
        let c = t.sym().cmpsym(x.sym())
        if c != CM_PEQ {
            return c
        }
    }
    if x.obj_field != nil {
        return CM_PEQ
    }
    when t.kind_field is {
        TBOOL, TFLOAT32, TFLOAT64, TCOMPLEX64, TCOMPLEX128, TUNSAFEPTR, TUINTPTR, TINT8, TINT16, TINT32, TINT64, TINT, TUINT8, TUINT16, TUINT32, TUINT64, TUINT => {
            return CM_PEQ
        }
        TSSA => {
            let tname = assert_as<string>(t.extra)
            let xname = assert_as<string>(x.extra)
            if tname.length() == xname.length() {
                if tname == xname {
                    return CM_PEQ
                }
                if tname < xname {
                    return CM_PLT
                }
                return CM_PGT
            }
            if tname.length() > xname.length() {
                return CM_PGT
            }
            return CM_PLT
        }
        TTUPLE => {
            let xtup = assert_as<&Tuple>(x.extra)
            let ttup = assert_as<&Tuple>(t.extra)
            {
                let c_inner = ttup.first.compare(xtup.first)
                if c_inner != CM_PEQ {
                    return c_inner
                }
            }
            return ttup.second.compare(xtup.second)
        }
        TRESULTS => {
            let x_results = assert_as<&Results>(x.extra)
            let t_results = assert_as<&Results>(t.extra)
            let (xl, tl) = (x_results.types.length(), t_results.types.length())
            if tl != xl {
                if tl < xl {
                    return CM_PLT
                }
                return CM_PGT
            }
            {
                let mutable i = 0
                while i < tl {
                    {
                        let c_inner_2 = t_results.types[i].compare(x_results.types[i])
                        if c_inner_2 != CM_PEQ {
                            return c_inner_2
                        }
                    }
                    i += 1
                }
            }
            return CM_PEQ
        }
        TMAP => {
            {
                let c_inner_3 = t.key().cmp(x.key())
                if c_inner_3 != CM_PEQ {
                    return c_inner_3
                }
            }
            return t.elem().cmp(x.elem())
        }
        TPTR, TSLICE => {
        }
        TSTRUCT => {
            if t.struct_type().map == nil {
                if x.struct_type().map != nil {
                    return CM_PLT
                }
            } else if x.struct_type().map == nil {
                return CM_PGT
            }
            let tfs = t.fields()
            let xfs = x.fields()
            {
                let mutable i_inner = 0
                while (i_inner < tfs.length()) and (i_inner < xfs.length()) {
                    let (t1, x1) = (tfs[i_inner], xfs[i_inner])
                    if t1.embedded != x1.embedded {
                        return cmp_for_ne(t1.embedded < x1.embedded)
                    }
                    if t1.note != x1.note {
                        return cmp_for_ne(t1.note < x1.note)
                    }
                    {
                        let c_inner_4 = t1.sym.cmpsym(x1.sym)
                        if c_inner_4 != CM_PEQ {
                            return c_inner_4
                        }
                    }
                    {
                        let c_inner_5 = t1.type.cmp(x1.type)
                        if c_inner_5 != CM_PEQ {
                            return c_inner_5
                        }
                    }
                    i_inner += 1
                }
            }
            if tfs.length() != xfs.length() {
                return cmp_for_ne(tfs.length() < xfs.length())
            }
            return CM_PEQ
        }
        TINTER => {
            let tfs_inner = t.all_methods()
            let xfs_inner = x.all_methods()
            {
                let mutable i_inner_2 = 0
                while (i_inner_2 < tfs_inner.length()) and (i_inner_2 < xfs_inner.length()) {
                    let (t1_inner, x1_inner) = (tfs_inner[i_inner_2], xfs_inner[i_inner_2])
                    {
                        let c_inner_6 = t1_inner.sym.cmpsym(x1_inner.sym)
                        if c_inner_6 != CM_PEQ {
                            return c_inner_6
                        }
                    }
                    {
                        let c_inner_7 = t1_inner.type.cmp(x1_inner.type)
                        if c_inner_7 != CM_PEQ {
                            return c_inner_7
                        }
                    }
                    i_inner_2 += 1
                }
            }
            if tfs_inner.length() != xfs_inner.length() {
                return cmp_for_ne(tfs_inner.length() < xfs_inner.length())
            }
            return CM_PEQ
        }
        TFUNC => {
            {
                let (tn, xn) = (t.num_recvs(), x.num_recvs())
                if tn != xn {
                    return cmp_for_ne(tn < xn)
                }
            }
            {
                let (tn_inner, xn_inner) = (t.num_params(), x.num_params())
                if tn_inner != xn_inner {
                    return cmp_for_ne(tn_inner < xn_inner)
                }
            }
            {
                let (tn_inner_2, xn_inner_2) = (t.num_results(), x.num_results())
                if tn_inner_2 != xn_inner_2 {
                    return cmp_for_ne(tn_inner_2 < xn_inner_2)
                }
            }
            {
                let (tv, xv) = (t.is_variadic(), x.is_variadic())
                if tv != xv {
                    return cmp_for_ne(not tv)
                }
            }
            let tfs_inner_2 = t.recv_params_results()
            let xfs_inner_2 = x.recv_params_results()
            for (i_inner_3, tf) in tfs_inner_2 {
                {
                    let c_inner_8 = tf.type.cmp(xfs_inner_2[i_inner_3].type)
                    if c_inner_8 != CM_PEQ {
                        return c_inner_8
                    }
                }
            }
            return CM_PEQ
        }
        TARRAY => {
            if t.num_elem() != x.num_elem() {
                return cmp_for_ne(t.num_elem() < x.num_elem())
            }
        }
        TCHAN => {
            if t.chan_dir() != x.chan_dir() {
                return cmp_for_ne(t.chan_dir() < x.chan_dir())
            }
        }
        _ => {
            let e = fmt::sprintf("Do not know how to compare %v with %v", t, x)
            panic(e)
        }
    }
    return t.elem().cmp(x.elem())
}

// IsKind reports whether t is a Type of the specified kind.
export function (t: &Type).is_kind(et: Kind) -> boolean {
    return (t != nil) and (t.kind_field == et)
}

export function (t: &Type).is_boolean() -> boolean {
    return t.kind_field == TBOOL
}

//x:linkname unsigned_e_type cmd/compile/internal/types.unsignedEType
let unsigned_e_type = ([Kind; 12]) { TINT8: TUINT8, TUINT8: TUINT8, TINT16: TUINT16, TUINT16: TUINT16, TINT32: TUINT32, TUINT32: TUINT32, TINT64: TUINT64, TUINT64: TUINT64, TINT: TUINT, TUINT: TUINT, TUINTPTR: TUINTPTR }

// ToUnsigned returns the unsigned equivalent of integer type t.
export function (t: &Type).to_unsigned() -> &Type {
    if not t.is_integer() {
        base::fatalf("unsignedType(%v)", t)
    }
    return types[unsigned_e_type[t.kind_field]]
}

export function (t: &Type).is_integer() -> boolean {
    when t.kind_field is {
        TINT8, TUINT8, TINT16, TUINT16, TINT32, TUINT32, TINT64, TUINT64, TINT, TUINT, TUINTPTR => {
            return true
        }
    }
    return (t == untyped_int) or (t == untyped_rune)
}

export function (t: &Type).is_signed() -> boolean {
    when t.kind_field is {
        TINT8, TINT16, TINT32, TINT64, TINT => {
            return true
        }
    }
    return false
}

export function (t: &Type).is_unsigned() -> boolean {
    when t.kind_field is {
        TUINT8, TUINT16, TUINT32, TUINT64, TUINT, TUINTPTR => {
            return true
        }
    }
    return false
}

export function (t: &Type).is_float() -> boolean {
    return (t.kind_field == TFLOAT32) or (t.kind_field == TFLOAT64) or (t == untyped_float)
}

export function (t: &Type).is_complex() -> boolean {
    return (t.kind_field == TCOMPLEX64) or (t.kind_field == TCOMPLEX128) or (t == untyped_complex)
}

// IsPtr reports whether t is a regular Go pointer type.
// This does not include unsafe.Pointer.
export function (t: &Type).is_ptr() -> boolean {
    return t.kind_field == TPTR
}

// IsPtrElem reports whether t is the element of a pointer (to t).
export function (t: &Type).is_ptr_elem() -> boolean {
    return t.cache.ptr != nil
}

// IsUnsafePtr reports whether t is an unsafe pointer.
export function (t: &Type).is_unsafe_ptr() -> boolean {
    return t.kind_field == TUNSAFEPTR
}

// IsUintptr reports whether t is a uintptr.
export function (t: &Type).is_uintptr() -> boolean {
    return t.kind_field == TUINTPTR
}

// IsPtrShaped reports whether t is represented by a single machine pointer.
// In addition to regular Go pointer types, this includes map, channel, and
// function types and unsafe.Pointer. It does not include array or struct types
// that consist of a single pointer shaped type.
// TODO(mdempsky): Should it? See golang.org/issue/15028.
export function (t: &Type).is_ptr_shaped() -> boolean {
    return (t.kind_field == TPTR) or (t.kind_field == TUNSAFEPTR) or (t.kind_field == TMAP) or (t.kind_field == TCHAN) or (t.kind_field == TFUNC)
}

// HasNil reports whether the set of values determined by t includes nil.
export function (t: &Type).has_nil() -> boolean {
    when t.kind_field is {
        TCHAN, TFUNC, TINTER, TMAP, TNIL, TPTR, TSLICE, TUNSAFEPTR => {
            return true
        }
    }
    return false
}

export function (t: &Type).is_string() -> boolean {
    return t.kind_field == TSTRING
}

export function (t: &Type).is_map() -> boolean {
    return t.kind_field == TMAP
}

export function (t: &Type).is_chan() -> boolean {
    return t.kind_field == TCHAN
}

export function (t: &Type).is_slice() -> boolean {
    return t.kind_field == TSLICE
}

export function (t: &Type).is_array() -> boolean {
    return t.kind_field == TARRAY
}

export function (t: &Type).is_struct() -> boolean {
    return t.kind_field == TSTRUCT
}

export function (t: &Type).is_interface() -> boolean {
    return t.kind_field == TINTER
}

// IsEmptyInterface reports whether t is an empty interface type.
export function (t: &Type).is_empty_interface() -> boolean {
    return t.is_interface() and (t.all_methods().length() == 0)
}

// IsScalar reports whether 't' is a scalar Go type, e.g.
// bool/int/float/complex. Note that struct and array types consisting
// of a single scalar element are not considered scalar, likewise
// pointer types are also not considered scalar.
export function (t: &Type).is_scalar() -> boolean {
    when t.kind_field is {
        TBOOL, TINT8, TUINT8, TINT16, TUINT16, TINT32, TUINT32, TINT64, TUINT64, TINT, TUINT, TUINTPTR, TCOMPLEX64, TCOMPLEX128, TFLOAT32, TFLOAT64 => {
            return true
        }
    }
    return false
}

export function (t: &Type).ptr_to() -> &Type {
    return new_ptr(t)
}

export function (t: &Type).num_fields() -> integer {
    if t.kind_field == TRESULTS {
        return assert_as<&Results>(t.extra).types.length()
    }
    return t.fields().length()
}

export function (t: &Type).field_type(i: integer) -> &Type {
    if t.kind_field == TTUPLE {
        when i is {
            0 => {
                return assert_as<&Tuple>(t.extra).first
            }
            1 => {
                return assert_as<&Tuple>(t.extra).second
            }
            _ => {
                panic("bad tuple index")
            }
        }
    }
    if t.kind_field == TRESULTS {
        return assert_as<&Results>(t.extra).types[i]
    }
    return t.field(i).type
}

export function (t: &Type).field_off(i: integer) -> int64 {
    return t.field(i).offset
}

export function (t: &Type).field_name(i: integer) -> string {
    return t.field(i).sym.name
}

// normalize_field_name maps Go-style and X-style field names to the same
// key so debugger layout lookups (for example "TFlag" vs "t_flag") succeed.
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

// OffsetOf reports the offset of the field of a struct.
// The field is looked up by name.
export function (t: &Type).offset_of(name: string) -> int64 {
    if t.kind_field != TSTRUCT {
        base::fatalf("can't call OffsetOf on non-struct %v", t)
    }
    for f in t.fields() {
        if f.sym.name == name or normalize_field_name(f.sym.name) == normalize_field_name(name) {
            return f.offset
        }
    }
    base::fatalf("couldn't find field %s in %v", name, t)
    return -1
}

export function (t: &Type).num_elem() -> int64 {
    t.want_etype(TARRAY)
    return assert_as<&Array>(t.extra).bound
}

newtype ComponentsIncludeBlankFields = boolean

export const IGNORE_BLANK_FIELDS: ComponentsIncludeBlankFields = false
export const COUNT_BLANK_FIELDS: ComponentsIncludeBlankFields = true

// NumComponents returns the number of primitive elements that compose t.
// Struct and array types are flattened for the purpose of counting.
// All other types (including string, slice, and interface types) count as one element.
// If countBlank is IgnoreBlankFields, then blank struct fields
// (and their comprised elements) are excluded from the count.
// struct { x, y [3]int } has six components; [10]struct{ x, y string } has twenty.
export function (t: &Type).num_components(count_blank: ComponentsIncludeBlankFields) -> int64 {
    when t.kind_field is {
        TSTRUCT => {
            if t.is_func_arg_struct() {
                base::fatalf("NumComponents func arg struct")
            }
            let mutable n: int64 = 0
            for f in t.fields() {
                if (count_blank == IGNORE_BLANK_FIELDS) and f.sym.is_blank() {
                    continue
                }
                n += f.type.num_components(count_blank)
            }
            return n
        }
        TARRAY => {
            return t.num_elem() * t.elem().num_components(count_blank)
        }
    }
    return 1
}

// SoleComponent returns the only primitive component in t,
// if there is exactly one. Otherwise, it returns nil.
// Components are counted as in NumComponents, including blank fields.
// Keep in sync with cmd/compile/internal/walk/convert.go:soleComponent.
export function (t: &Type).sole_component() -> &Type {
    when t.kind_field is {
        TSTRUCT => {
            if t.is_func_arg_struct() {
                base::fatalf("SoleComponent func arg struct")
            }
            if t.num_fields() != 1 {
                return nil
            }
            return t.field(0).type.sole_component()
        }
        TARRAY => {
            if t.num_elem() != 1 {
                return nil
            }
            return t.elem().sole_component()
        }
    }
    return t
}

// ChanDir returns the direction of a channel type t.
// The direction will be one of Crecv, Csend, or Cboth.
export function (t: &Type).chan_dir() -> ChanDir {
    t.want_etype(TCHAN)
    return assert_as<&Chan>(t.extra).dir
}

export function (t: &Type).is_memory() -> boolean {
    if (t == type_mem) or ((t.kind_field == TTUPLE) and (assert_as<&Tuple>(t.extra).second == type_mem)) {
        return true
    }
    if t.kind_field == TRESULTS {
        {
            let types_inner = assert_as<&Results>(t.extra).types
            if (types_inner.length() > 0) and (types_inner[types_inner.length() - 1] == type_mem) {
                return true
            }
        }
    }
    return false
}

export function (t: &Type).is_flags() -> boolean {
    return t == type_flags
}

export function (t: &Type).is_void() -> boolean {
    return t == type_void
}

export function (t: &Type).is_tuple() -> boolean {
    return t.kind_field == TTUPLE
}

export function (t: &Type).is_results() -> boolean {
    return t.kind_field == TRESULTS
}

// IsUntyped reports whether t is an untyped type.
export function (t: &Type).is_untyped() -> boolean {
    if t == nil {
        return false
    }
    if (t == untyped_string) or (t == untyped_bool) {
        return true
    }
    when t.kind_field is {
        TNIL, TIDEAL => {
            return true
        }
    }
    return false
}

// HasPointers reports whether t contains a heap pointer.
// Note that this function ignores pointers to not-in-heap types.
export function (t: &Type).has_pointers() -> boolean {
    return ptr_data_size(t) > 0
}

//x:linkname recv_type cmd/compile/internal/types.recvType
let mutable recv_type: &Type

//x:linkname fake_recv_type cmd/compile/internal/types.FakeRecvType
// FakeRecvType returns the singleton type used for interface method receivers.
export function fake_recv_type() -> &Type {
    if recv_type == nil {
        recv_type = new_ptr(new_type(TSTRUCT))
    }
    return recv_type
}

//x:linkname fake_recv cmd/compile/internal/types.FakeRecv
export function fake_recv() -> &Field {
    return new_field(base::autogenerated_pos, nil, fake_recv_type())
}

//x:linkname type_invalid cmd/compile/internal/types.TypeInvalid
// TSSA types. HasPointers assumes these are pointer-free.
export let type_invalid = new_ssa("invalid")
//x:linkname type_mem cmd/compile/internal/types.TypeMem
export let type_mem = new_ssa("mem")
//x:linkname type_flags cmd/compile/internal/types.TypeFlags
export let type_flags = new_ssa("flags")
//x:linkname type_void cmd/compile/internal/types.TypeVoid
export let type_void = new_ssa("void")
//x:linkname type_int128 cmd/compile/internal/types.TypeInt128
export let mutable type_int128 = new_ssa("int128")
//x:linkname type_vec128 cmd/compile/internal/types.TypeVec128
export let mutable type_vec128 = new_simd("vec128")
//x:linkname type_vec256 cmd/compile/internal/types.TypeVec256
export let mutable type_vec256 = new_simd("vec256")
//x:linkname type_vec512 cmd/compile/internal/types.TypeVec512
export let mutable type_vec512 = new_simd("vec512")
//x:linkname type_mask cmd/compile/internal/types.TypeMask
export let mutable type_mask = new_simd("mask")
//x:linkname type_result_mem cmd/compile/internal/types.TypeResultMem
export let type_result_mem = new_results_inner(([&Type]) { type_mem })

function init() {
    type_int128.width = 16
    type_int128.align = 8
    type_vec128.width = 16
    type_vec128.align = 8
    type_vec256.width = 32
    type_vec256.align = 8
    type_vec512.width = 64
    type_vec512.align = 8
    type_mask.width = 8
    type_mask.align = 8
}

//x:linkname new_named cmd/compile/internal/types.NewNamed
// NewNamed returns a new named type for the given type name. obj should be an
// ir.Name. The new type is incomplete (marked as TFORW kind), and the underlying
// type should be set later via SetUnderlying(). References to the type are
// maintained until the type is filled in, so those references can be updated when
// the type is complete.
export function new_named(obj: Object) -> &Type {
    let t = new_type(TFORW)
    t.obj_field = obj
    let sym = obj.sym()
    if sym.pkg == shape_pkg {
        t.set_is_shape(true)
        t.set_has_shape(true)
    }
    if (sym.pkg.path == "internal/runtime/sys") and (sym.name == "nih" or sym.name == "Nih") {
        t.set_not_in_heap(true)
    }
    return t
}

// Obj returns the canonical type name node for a named type t, nil for an unnamed type.
export function (t: &Type).obj() -> Object {
    return t.obj_field
}

// SetUnderlying sets the underlying type of an incomplete type (i.e. type whose kind
// is currently TFORW). SetUnderlying automatically updates any types that were waiting
// for this type to be completed.
export function (t: &Type).set_underlying(underlying: &Type) {
    if underlying.kind_field == TFORW {
        underlying.forward_type().copyto = underlying.forward_type().copyto.appending(t)
        return
    }
    let ft = t.forward_type()
    t.kind_field = underlying.kind_field
    t.extra = underlying.extra
    t.width = underlying.width
    t.align = underlying.align
    t.alg = underlying.alg
    t.ptr_bytes = underlying.ptr_bytes
    t.int_regs = underlying.int_regs
    t.float_regs = underlying.float_regs
    t.underlying_field = underlying.underlying_field
    if underlying.not_in_heap() {
        t.set_not_in_heap(true)
    }
    if underlying.has_shape() {
        t.set_has_shape(true)
    }
    if underlying.is_simd_field {
        simdify(t, underlying.is_simd_tag)
    }
    if t.is_interface() {
        t.methods_field = underlying.methods_field
        t.all_methods_field = underlying.all_methods_field
    }
    for w in ft.copyto {
        w.set_underlying(t)
    }
    if ft.embedlineno.is_known() {
        if t.is_ptr() or t.is_unsafe_ptr() {
            base::errorf_at(ft.embedlineno, errors::INVALID_PTR_EMBED, "embedded type cannot be a pointer")
        }
    }
}

//x:linkname fields_has_shape cmd/compile/internal/types.fieldsHasShape
function fields_has_shape(fields: [&Field]) -> boolean {
    for f in fields {
        if (f.type != nil) and f.type.has_shape() {
            return true
        }
    }
    return false
}

//x:linkname new_interface cmd/compile/internal/types.NewInterface
// NewInterface returns a new interface for the given methods and
// embedded types. Embedded types are specified as fields with no Sym.
export function new_interface(methods: [&Field]) -> &Type {
    let t = new_type(TINTER)
    t.set_interface(methods)
    for f in methods {
        if (f.type != nil) and f.type.has_shape() {
            t.set_has_shape(true)
            break
        }
    }
    return t
}

//x:linkname new_signature cmd/compile/internal/types.NewSignature
// NewSignature returns a new function type for the given receiver,
// parameters, and results, any of which may be nil.
export function new_signature(recv: &Field, params: [&Field], results: [&Field]) -> &Type {
    let mutable start_params = 0
    if recv != nil {
        start_params = 1
    }
    let start_results = start_params + params.length()
    let all_params = ([&Field])::with_length(start_results + results.length())
    if recv != nil {
        all_params[0] = recv
    }
    all_params[start_params..].copy_from(params)
    all_params[start_results..].copy_from(results)
    let t = new_type(TFUNC)
    let ft = t.func_type()
    let funargs = function(fields: [&Field]) -> &Type {
        let s = new_struct(fields)
        s.struct_type().param_tuple = true
        return s
    }
    ft.all_params = all_params
    ft.start_params = start_params
    ft.start_results = start_results
    ft.results_tuple = funargs(all_params[start_results..])
    if fields_has_shape(all_params) {
        t.set_has_shape(true)
    }
    return t
}

//x:linkname new_struct cmd/compile/internal/types.NewStruct
// NewStruct returns a new struct with the given fields.
export function new_struct(fields: [&Field]) -> &Type {
    let t = new_type(TSTRUCT)
    t.set_fields(fields)
    if fields_has_shape(fields) {
        t.set_has_shape(true)
    }
    for f in fields {
        if f.type.not_in_heap() {
            t.set_not_in_heap(true)
            break
        }
    }
    return t
}

//x:linkname is_int cmd/compile/internal/types.IsInt
export let mutable is_int: [boolean; NTYPE]
//x:linkname is_float cmd/compile/internal/types.IsFloat
export let mutable is_float: [boolean; NTYPE]
//x:linkname is_complex cmd/compile/internal/types.IsComplex
export let mutable is_complex: [boolean; NTYPE]
//x:linkname is_simple cmd/compile/internal/types.IsSimple
export let mutable is_simple: [boolean; NTYPE]

//x:linkname is_ordered cmd/compile/internal/types.IsOrdered
export let mutable is_ordered: [boolean; NTYPE]

//x:linkname is_reflexive cmd/compile/internal/types.IsReflexive
// IsReflexive reports whether t has a reflexive equality operator.
// That is, if x==x for all x of type t.
export function is_reflexive(t: &Type) -> boolean {
    when t.kind() is {
        TBOOL, TINT, TUINT, TINT8, TUINT8, TINT16, TUINT16, TINT32, TUINT32, TINT64, TUINT64, TUINTPTR, TPTR, TUNSAFEPTR, TSTRING, TCHAN => {
            return true
        }
        TFLOAT32, TFLOAT64, TCOMPLEX64, TCOMPLEX128, TINTER => {
            return false
        }
        TARRAY => {
            return is_reflexive(t.elem())
        }
        TSTRUCT => {
            for t1 in t.fields() {
                if not is_reflexive(t1.type) {
                    return false
                }
            }
            return true
        }
        _ => {
            base::fatalf("bad type for map key: %v", t)
            return false
        }
    }
}

//x:linkname is_direct_iface cmd/compile/internal/types.IsDirectIface
// Can this type be stored directly in an interface word?
// Yes, if the representation is a single pointer.
export function is_direct_iface(t: &Type) -> boolean {
    return (t.size() == (ptr_size as int64)) and (ptr_data_size(t) == (ptr_size as int64))
}

//x:linkname is_interface_method cmd/compile/internal/types.IsInterfaceMethod
// IsInterfaceMethod reports whether (field) m is
// an interface method. Such methods have the
// special receiver type types.FakeRecvType().
export function is_interface_method(f: &Type) -> boolean {
    return f.recv().type == fake_recv_type()
}

//x:linkname is_method_applicable cmd/compile/internal/types.IsMethodApplicable
// IsMethodApplicable reports whether method m can be called on a
// value of type t. This is necessary because we compute a single
// method set for both T and *T, but some *T methods are not
// applicable to T receivers.
export function is_method_applicable(t: &Type, m: &Field) -> boolean {
    return t.is_ptr() or not m.type.recv().type.is_ptr() or is_interface_method(m.type) or (m.embedded == 2)
}

//x:linkname runtime_sym_name cmd/compile/internal/types.RuntimeSymName
// RuntimeSymName returns the name of s if it's in package "runtime"; otherwise
// it returns "".
export function runtime_sym_name(s: &Sym) -> string {
    if s.pkg.path == "runtime" {
        return s.name
    }
    return ""
}

//x:linkname reflect_sym_name cmd/compile/internal/types.ReflectSymName
// ReflectSymName returns the name of s if it's in package "reflect"; otherwise
// it returns "".
export function reflect_sym_name(s: &Sym) -> string {
    if s.pkg.path == "reflect" {
        return s.name
    }
    return ""
}

//x:linkname is_no_instrument_pkg cmd/compile/internal/types.IsNoInstrumentPkg
// IsNoInstrumentPkg reports whether p is a package that
// should not be instrumented.
export function is_no_instrument_pkg(p: &Pkg) -> boolean {
    return objabi::lookup_pkg_special(p.path).no_instrument
}

//x:linkname is_no_race_pkg cmd/compile/internal/types.IsNoRacePkg
// IsNoRacePkg reports whether p is a package that
// should not be race instrumented.
export function is_no_race_pkg(p: &Pkg) -> boolean {
    return objabi::lookup_pkg_special(p.path).no_race_func
}

//x:linkname is_runtime_pkg cmd/compile/internal/types.IsRuntimePkg
// IsRuntimePkg reports whether p is a runtime package.
export function is_runtime_pkg(p: &Pkg) -> boolean {
    return objabi::lookup_pkg_special(p.path).runtime
}

//x:linkname receiver_base_type cmd/compile/internal/types.ReceiverBaseType
// ReceiverBaseType returns the underlying type, if any,
// that owns methods with receiver parameter t.
// The result is either a named type or an anonymous struct.
export function receiver_base_type(mutable t: &Type) -> &Type {
    if t == nil {
        return nil
    }
    if t.is_ptr() {
        if t.sym() != nil {
            return nil
        }
        t = t.elem()
        if t == nil {
            return nil
        }
    }
    if (t.sym() == nil) and not t.is_struct() {
        return nil
    }
    if is_simple[t.kind()] {
        return t
    }
    when t.kind() is {
        TARRAY, TCHAN, TFUNC, TMAP, TSLICE, TSTRING, TSTRUCT => {
            return t
        }
    }
    return nil
}

//x:linkname float_for_complex cmd/compile/internal/types.FloatForComplex
export function float_for_complex(t: &Type) -> &Type {
    when t.kind() is {
        TCOMPLEX64 => {
            return types[TFLOAT32]
        }
        TCOMPLEX128 => {
            return types[TFLOAT64]
        }
    }
    base::fatalf("unexpected type: %v", t)
    return nil
}

//x:linkname complex_for_float cmd/compile/internal/types.ComplexForFloat
export function complex_for_float(t: &Type) -> &Type {
    when t.kind() is {
        TFLOAT32 => {
            return types[TCOMPLEX64]
        }
        TFLOAT64 => {
            return types[TCOMPLEX128]
        }
    }
    base::fatalf("unexpected type: %v", t)
    return nil
}

//x:linkname type_sym cmd/compile/internal/types.TypeSym
export function type_sym(t: &Type) -> &Sym {
    return type_sym_lookup(type_sym_name(t))
}

//x:linkname type_sym_lookup cmd/compile/internal/types.TypeSymLookup
export function type_sym_lookup(name: string) -> &Sym {
    typepkgmu.lock()
    let s = typepkg.lookup(name)
    typepkgmu.unlock()
    return s
}

//x:linkname type_sym_name cmd/compile/internal/types.TypeSymName
export function type_sym_name(t: &Type) -> string {
    let mutable name = t.link_string()
    if type_has_no_alg(t) {
        name = "noalg." + name
    }
    return name
}

// Fake package for runtime type info (headers)
// Don't access directly, use typeLookup below.
let mutable typepkgmu: sync::Mutex
let typepkg = new_pkg("type", "type")

//x:linkname sim_type cmd/compile/internal/types.SimType
export let mutable sim_type: [Kind; NTYPE]

//x:linkname shape_pkg cmd/compile/internal/types.ShapePkg
// Fake package for shape types (see typecheck.Shapify()).
export let shape_pkg = new_pkg("go.shape", "go.shape")

export function (t: &Type).is_simd() -> boolean {
    return t.is_simd_field
}

//x:generate stringer -type Kind -trimprefix T type.go
