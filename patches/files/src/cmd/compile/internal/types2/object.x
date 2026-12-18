// Copyright 2013 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/types2/object.x
module types2

import bytes
import cmd.compile.internal.syntax
import fmt
import x.constant
import strings
import unicode
import unicode.utf8

// An Object is a named language entity.
// An Object may be a constant (`Const`), type name (`TypeName`),
// variable or struct field (`Var`), function or method (`Func`),
// imported package (`PkgName`), label (`Label`),
// built-in function (`Builtin`),
// or the predeclared identifier 'nil' (`Nil`).
// The environment, which is structured as a tree of Scopes,
// maps each name to the unique Object that it denotes.
export interface Object {
    function parent() -> &Scope
    function pos() -> syntax::Pos
    function pkg() -> &Package
    function name() -> string
    function type() -> Type
    function exported() -> boolean
    function set_exported(_: boolean)
    function set_export_flag(_: uint8)
    function id() -> string
    function string() -> string
    private function order() -> uint32
    private function set_type(_: Type)
    private function set_order(_: uint32)
    private function set_parent(_: &Scope)
    private function same_id(pkg: &Package, name: string, fold_case: boolean) -> boolean
    private function scope_pos() -> syntax::Pos
    private function set_scope_pos(pos: syntax::Pos)
}

function is_exported(name: string) -> boolean {
    let (ch, _) = utf8::decode_rune_in_string(name)
    return unicode::is_upper(ch)
}

// id returns name if it is exported, otherwise it
// returns the name qualified with the package path.
export function id(pkg: &Package, name: string) -> string {
    if is_exported(name) {
        return name
    }
    let mutable path = "_"
    if pkg != nil and pkg.path_field != "" {
        path = pkg.path_field
    }
    return path + "." + name
}

// An object implements the common parts of an Object.
struct Object_inner {
    parent_field: &Scope,
    pos_field: syntax::Pos,
    pkg_field: &Package,
    name_field: string,
    typ: Type,
    order_: uint32,
    export_state: uint8,
    scope_pos_: syntax::Pos,
}

// Object.parent returns the scope in which the object is declared.
// The result is nil for methods and struct fields.
export function (obj: &Object_inner).parent() -> &Scope {
    return obj.parent_field
}

// Object.pos returns the declaration position of the object's identifier.
export function (obj: &Object_inner).pos() -> syntax::Pos {
    return obj.pos_field
}

// Object.pkg returns the package to which the object belongs.
// The result is nil for labels and objects in the Universe scope.
export function (obj: &Object_inner).pkg() -> &Package {
    return obj.pkg_field
}

// Object.name returns the object's (package-local, unqualified) name.
export function (obj: &Object_inner).name() -> string {
    return obj.name_field
}

// Object.type returns the object's type.
export function (obj: &Object_inner).type() -> Type {
    return obj.typ
}

// Object.exported reports whether the object is exported (explicitly via X `export`
// override or by starting with a capital letter in Go).
export function (obj: &Object_inner).exported() -> boolean {
    when obj.export_state is {
        syntax::EXPORT_PUBLIC => {
            return true
        }
        syntax::EXPORT_PRIVATE => {
            return false
        }
        _ => {
            return is_exported(obj.name_field)
        }
    }
}

export function (mutable obj: &Object_inner).set_exported(b: boolean) {
    if b {
        obj.export_state = syntax::EXPORT_PUBLIC
    } else {
        obj.export_state = syntax::EXPORT_PRIVATE
    }
}

export function (mutable obj: &Object_inner).set_export_flag(flag: uint8) {
    if flag != syntax::EXPORT_DEFAULT {
        obj.export_state = flag
    }
}

// Object.id is a wrapper for Id(obj.Pkg(), obj.Name()), respecting explicit export overrides.
export function (mutable obj: &Object_inner).id() -> string {
    if obj.exported() {
        return obj.name_field
    }
    let mutable path = "_"
    if obj.pkg_field != nil and obj.pkg_field.path_field != "" {
        path = obj.pkg_field.path_field
    }
    return path + "." + obj.name_field
}

export function (obj: &Object_inner).string() -> string {
    panic("abstract")
}

function (obj: &Object_inner).order() -> uint32 {
    return obj.order_
}

function (obj: &Object_inner).scope_pos() -> syntax::Pos {
    return obj.scope_pos_
}

function (mutable obj: &Object_inner).set_parent(parent: &Scope) {
    obj.parent_field = parent
}

function (mutable obj: &Object_inner).set_type(typ: Type) {
    obj.typ = typ
}

function (mutable obj: &Object_inner).set_order(order: uint32) {
    assert(order > 0)
    obj.order_ = order
}

function (mutable obj: &Object_inner).set_scope_pos(pos: syntax::Pos) {
    obj.scope_pos_ = pos
}

function (mutable obj: &Object_inner).same_id(pkg: &Package, name: string, fold_case: boolean) -> boolean {
    if fold_case and strings::equal_fold(obj.name_field, name) {
        return true
    }
    if obj.name_field != name {
        return false
    }
    if obj.exported() {
        return true
    }
    return same_pkg(obj.pkg_field, pkg)
}

// Object.cmp reports whether object a is ordered before object b.
// cmp returns:
// -1 if a is before b
// 0 if a is equivalent to b
// +1 if a is behind b
// Objects are ordered nil before non-nil, exported before
// non-exported, then by name, and finally (for non-exported
// functions) by package path.
function (mutable a: &Object_inner).cmp(mutable b: &Object_inner) -> integer {
    if a == b {
        return 0
    }
    if a == nil {
        return -1
    }
    if b == nil {
        return +1
    }
    let ea = a.exported()
    let eb = b.exported()
    if ea != eb {
        if ea {
            return -1
        }
        return +1
    }
    if a.name_field != b.name_field {
        return strings::compare(a.name_field, b.name_field)
    }
    if not ea {
        return strings::compare(a.pkg_field.path_field, b.pkg_field.path_field)
    }
    return 0
}

// A PkgName represents an imported Go package.
// PkgNames don't have a type.
export struct PkgName {
    object: Object_inner,
    imported_field: &Package,
}

export function (self_recv: &PkgName).exported() -> boolean {
    return self_recv.object.exported()
}

export function (self_recv: &PkgName).id() -> string {
    return self_recv.object.id()
}

export function (self_recv: &PkgName).name() -> string {
    return self_recv.object.name()
}

export function (self_recv: &PkgName).parent() -> &Scope {
    return self_recv.object.parent()
}

export function (self_recv: &PkgName).pkg() -> &Package {
    return self_recv.object.pkg()
}

export function (self_recv: &PkgName).pos() -> syntax::Pos {
    return self_recv.object.pos()
}

export function (self_recv: &PkgName).set_export_flag(flag: byte) {
    self_recv.object.set_export_flag(flag)
}

export function (self_recv: &PkgName).set_exported(b: boolean) {
    self_recv.object.set_exported(b)
}

export function (self_recv: &PkgName).type() -> Type {
    return self_recv.object.type()
}

function (self_recv: &PkgName).cmp(b: &Object_inner) -> integer {
    return self_recv.object.cmp(b)
}

function (self_recv: &PkgName).order() -> uint32 {
    return self_recv.object.order()
}

function (self_recv: &PkgName).same_id(pkg: &Package, name: string, fold_case: boolean) -> boolean {
    return self_recv.object.same_id(pkg, name, fold_case)
}

function (self_recv: &PkgName).scope_pos() -> syntax::Pos {
    return self_recv.object.scope_pos()
}

function (self_recv: &PkgName).set_order(order: uint32) {
    self_recv.object.set_order(order)
}

function (self_recv: &PkgName).set_parent(parent: &Scope) {
    self_recv.object.set_parent(parent)
}

function (self_recv: &PkgName).set_scope_pos(pos: syntax::Pos) {
    self_recv.object.set_scope_pos(pos)
}

function (self_recv: &PkgName).set_type(typ: Type) {
    self_recv.object.set_type(typ)
}

// new_pkg_name returns a new PkgName object representing an imported package.
// The remaining arguments set the attributes found with all Objects.
export function new_pkg_name(pos: syntax::Pos, pkg: &Package, name: string, imported: &Package) -> &PkgName {
    return &PkgName { object: Object_inner {
        parent_field: nil,
        pos_field: pos,
        pkg_field: pkg,
        name_field: name,
        typ: typ[INVALID],
        order_: 0,
        export_state: 0,
        scope_pos_: nopos,
    }, imported_field: imported }
}

// PkgName.imported returns the package that was imported.
// It is distinct from Pkg(), which is the package containing the import statement.
export function (obj: &PkgName).imported() -> &Package {
    return obj.imported_field
}

// A Const represents a declared constant.
export struct Const {
    object: Object_inner,
    val_field: constant::Value,
}

export function (self_recv: &Const).exported() -> boolean {
    return self_recv.object.exported()
}

export function (self_recv: &Const).id() -> string {
    return self_recv.object.id()
}

export function (self_recv: &Const).name() -> string {
    return self_recv.object.name()
}

export function (self_recv: &Const).parent() -> &Scope {
    return self_recv.object.parent()
}

export function (self_recv: &Const).pkg() -> &Package {
    return self_recv.object.pkg()
}

export function (self_recv: &Const).pos() -> syntax::Pos {
    return self_recv.object.pos()
}

export function (self_recv: &Const).set_export_flag(flag: byte) {
    self_recv.object.set_export_flag(flag)
}

export function (self_recv: &Const).set_exported(b: boolean) {
    self_recv.object.set_exported(b)
}

export function (self_recv: &Const).type() -> Type {
    return self_recv.object.type()
}

function (self_recv: &Const).cmp(b: &Object_inner) -> integer {
    return self_recv.object.cmp(b)
}

function (self_recv: &Const).order() -> uint32 {
    return self_recv.object.order()
}

function (self_recv: &Const).same_id(pkg: &Package, name: string, fold_case: boolean) -> boolean {
    return self_recv.object.same_id(pkg, name, fold_case)
}

function (self_recv: &Const).scope_pos() -> syntax::Pos {
    return self_recv.object.scope_pos()
}

function (self_recv: &Const).set_order(order: uint32) {
    self_recv.object.set_order(order)
}

function (self_recv: &Const).set_parent(parent: &Scope) {
    self_recv.object.set_parent(parent)
}

function (self_recv: &Const).set_scope_pos(pos: syntax::Pos) {
    self_recv.object.set_scope_pos(pos)
}

function (self_recv: &Const).set_type(typ: Type) {
    self_recv.object.set_type(typ)
}

// new_const returns a new constant with value val.
// The remaining arguments set the attributes found with all Objects.
export function new_const(pos: syntax::Pos, pkg: &Package, name: string, typ: Type, val: constant::Value) -> &Const {
    return &Const { object: Object_inner {
        parent_field: nil,
        pos_field: pos,
        pkg_field: pkg,
        name_field: name,
        typ: typ,
        order_: 0,
        export_state: 0,
        scope_pos_: nopos,
    }, val_field: val }
}

// Const.val returns the constant's value.
export function (obj: &Const).val() -> constant::Value {
    return obj.val_field
}

function (&Const).is_dependency() {
}

// A TypeName is an `Object` that represents a type with a name:
// a defined type (`Named`),
// an alias type (`Alias`),
// a type parameter (`TypeParam`),
// or a predeclared type such as int or error.
export struct TypeName {
    object: Object_inner,
}

export function (self_recv: &TypeName).exported() -> boolean {
    return self_recv.object.exported()
}

export function (self_recv: &TypeName).id() -> string {
    return self_recv.object.id()
}

export function (self_recv: &TypeName).name() -> string {
    return self_recv.object.name()
}

export function (self_recv: &TypeName).parent() -> &Scope {
    return self_recv.object.parent()
}

export function (self_recv: &TypeName).pkg() -> &Package {
    return self_recv.object.pkg()
}

export function (self_recv: &TypeName).pos() -> syntax::Pos {
    return self_recv.object.pos()
}

export function (self_recv: &TypeName).set_export_flag(flag: byte) {
    self_recv.object.set_export_flag(flag)
}

export function (self_recv: &TypeName).set_exported(b: boolean) {
    self_recv.object.set_exported(b)
}

export function (self_recv: &TypeName).type() -> Type {
    return self_recv.object.type()
}

function (self_recv: &TypeName).cmp(b: &Object_inner) -> integer {
    return self_recv.object.cmp(b)
}

function (self_recv: &TypeName).order() -> uint32 {
    return self_recv.object.order()
}

function (self_recv: &TypeName).same_id(pkg: &Package, name: string, fold_case: boolean) -> boolean {
    return self_recv.object.same_id(pkg, name, fold_case)
}

function (self_recv: &TypeName).scope_pos() -> syntax::Pos {
    return self_recv.object.scope_pos()
}

function (self_recv: &TypeName).set_order(order: uint32) {
    self_recv.object.set_order(order)
}

function (self_recv: &TypeName).set_parent(parent: &Scope) {
    self_recv.object.set_parent(parent)
}

function (self_recv: &TypeName).set_scope_pos(pos: syntax::Pos) {
    self_recv.object.set_scope_pos(pos)
}

function (self_recv: &TypeName).set_type(typ: Type) {
    self_recv.object.set_type(typ)
}

// new_type_name returns a new type name denoting the given typ.
// The remaining arguments set the attributes found with all Objects.
// The typ argument may be a defined (Named) type or an alias type.
// It may also be nil such that the returned TypeName can be used as
// argument for NewNamed, which will set the TypeName's type as a side-
// effect.
export function new_type_name(pos: syntax::Pos, pkg: &Package, name: string, typ: Type) -> &TypeName {
    return &TypeName { object: Object_inner {
        parent_field: nil,
        pos_field: pos,
        pkg_field: pkg,
        name_field: name,
        typ: typ,
        order_: 0,
        export_state: 0,
        scope_pos_: nopos,
    } }
}

// new_type_name_lazy returns a new defined type like NewTypeName, but it
// lazily calls unpack to finish constructing the Named object.
export function new_type_name_lazy(pos: syntax::Pos, pkg: &Package, name: string, load: (&Named) -> ([&TypeParam], Type, [&Func], [() -> unit])) -> &TypeName {
    let obj = new_type_name(pos, pkg, name, nil)
    let mutable n = (nil as &Checker).new_named(obj, nil, nil)
    n.loader = load
    return obj
}

// TypeName.is_alias reports whether obj is an alias name for a type.
export function (obj: &TypeName).is_alias() -> boolean {
    when obj.object.typ is type {
        nil => {
            return false
        }
        &Basic as t => {
            if obj.object.pkg_field == unsafe {
                return false
            }
            return obj.object.pkg_field != nil or t.name_field != obj.object.name_field or t == universe_byte or t == universe_rune
        }
        &Named as t => {
            return obj != t.obj_field
        }
        &TypeParam as t => {
            return obj != t.obj_field
        }
        _ => {
            return true
        }
    }
}

// A Var represents a declared variable (including function parameters and results, and struct fields).
export struct Var {
    object: Object_inner,
    origin_field: &Var,
    kind_field: VarKind,
    embedded_field: boolean,
    immutable: boolean,
}

export function (self_recv: &Var).exported() -> boolean {
    return self_recv.object.exported()
}

export function (self_recv: &Var).id() -> string {
    return self_recv.object.id()
}

export function (self_recv: &Var).name() -> string {
    return self_recv.object.name()
}

export function (self_recv: &Var).parent() -> &Scope {
    return self_recv.object.parent()
}

export function (self_recv: &Var).pkg() -> &Package {
    return self_recv.object.pkg()
}

export function (self_recv: &Var).pos() -> syntax::Pos {
    return self_recv.object.pos()
}

export function (self_recv: &Var).set_export_flag(flag: byte) {
    self_recv.object.set_export_flag(flag)
}

export function (self_recv: &Var).set_exported(b: boolean) {
    self_recv.object.set_exported(b)
}

export function (self_recv: &Var).type() -> Type {
    return self_recv.object.type()
}

function (self_recv: &Var).cmp(b: &Object_inner) -> integer {
    return self_recv.object.cmp(b)
}

function (self_recv: &Var).order() -> uint32 {
    return self_recv.object.order()
}

function (self_recv: &Var).same_id(pkg: &Package, name: string, fold_case: boolean) -> boolean {
    return self_recv.object.same_id(pkg, name, fold_case)
}

function (self_recv: &Var).scope_pos() -> syntax::Pos {
    return self_recv.object.scope_pos()
}

function (self_recv: &Var).set_order(order: uint32) {
    self_recv.object.set_order(order)
}

function (self_recv: &Var).set_parent(parent: &Scope) {
    self_recv.object.set_parent(parent)
}

function (self_recv: &Var).set_scope_pos(pos: syntax::Pos) {
    self_recv.object.set_scope_pos(pos)
}

function (self_recv: &Var).set_type(typ: Type) {
    self_recv.object.set_type(typ)
}

// A VarKind discriminates the various kinds of variables.
export newtype VarKind = uint8

export const PACKAGE_VAR: VarKind = 1

export const LOCAL_VAR: VarKind = 2

export const RECV_VAR: VarKind = 3

export const PARAM_VAR: VarKind = 4

export const RESULT_VAR: VarKind = 5

export const FIELD_VAR: VarKind = 6

let var_kind_names = ([string; 7]) { "VarKind(0)", "PackageVar", "LocalVar", "RecvVar", "ParamVar", "ResultVar", "FieldVar" }

export function (kind: VarKind).string() -> string {
    if 0 <= kind and kind as integer < var_kind_names.length() {
        return var_kind_names[kind]
    }
    return fmt::sprintf("VarKind(%d)", kind)
}

// Var.kind reports what kind of variable v is.
export function (v: &Var).kind() -> VarKind {
    return v.kind_field
}

// Var.set_kind sets the kind of the variable.
// It should be used only immediately after `new_var` or `new_param`.
export function (mutable v: &Var).set_kind(kind: VarKind) {
    v.kind_field = kind
}

// new_var returns a new variable.
// The arguments set the attributes found with all Objects.
// The caller must subsequently call `Var.set_kind`
// if the desired Var is not of kind `PACKAGE_VAR`.
export function new_var(pos: syntax::Pos, pkg: &Package, name: string, typ: Type) -> &Var {
    return new_var_inner(PACKAGE_VAR, pos, pkg, name, typ)
}

// new_param returns a new variable representing a function parameter.
// The caller must subsequently call `Var.set_kind` if the desired Var
// is not of kind [ParamVar]: for example, `RECV_VAR` or `RESULT_VAR`.
export function new_param(pos: syntax::Pos, pkg: &Package, name: string, typ: Type) -> &Var {
    return new_var_inner(PARAM_VAR, pos, pkg, name, typ)
}

// new_field returns a new variable representing a struct field.
// For embedded fields, the name is the unqualified type name
// under which the field is accessible.
export function new_field(pos: syntax::Pos, pkg: &Package, name: string, typ: Type, embedded: boolean) -> &Var {
    let mutable v = new_var_inner(FIELD_VAR, pos, pkg, name, typ)
    v.embedded_field = embedded
    return v
}

// new_var_inner returns a new variable.
// The arguments set the attributes found with all Objects.
function new_var_inner(kind: VarKind, pos: syntax::Pos, pkg: &Package, name: string, typ: Type) -> &Var {
    return &Var { object: Object_inner {
        parent_field: nil,
        pos_field: pos,
        pkg_field: pkg,
        name_field: name,
        typ: typ,
        order_: 0,
        export_state: 0,
        scope_pos_: nopos,
    }, kind_field: kind }
}

// Var.anonymous reports whether the variable is an embedded field.
// Same as Embedded; only present for backward-compatibility.
export function (obj: &Var).anonymous() -> boolean {
    return obj.embedded_field
}

// Var.embedded reports whether the variable is an embedded field.
export function (obj: &Var).embedded() -> boolean {
    return obj.embedded_field
}

// Var.is_field reports whether the variable is a struct field.
export function (obj: &Var).is_field() -> boolean {
    return obj.kind_field == FIELD_VAR
}

// Var.origin returns the canonical Var for its receiver, i.e. the Var object
// recorded in Info.Defs.
// For synthetic Vars created during instantiation (such as struct fields or
// function parameters that depend on type arguments), this will be the
// corresponding Var on the generic (uninstantiated) type. For all other Vars
// Origin returns the receiver.
export function (obj: &Var).origin() -> &Var {
    if obj.origin_field != nil {
        return obj.origin_field
    }
    return obj
}

function (&Var).is_dependency() {
}

// A Func represents a declared function, concrete method, or abstract
// (interface) method. Its Type() is always a *Signature.
// An abstract method may belong to many interfaces due to embedding.
export struct Func {
    object: Object_inner,
    origin_field: &Func,
    has_ptr_recv_: boolean,
    nointerface: boolean,
}

export function (self_recv: &Func).exported() -> boolean {
    return self_recv.object.exported()
}

export function (self_recv: &Func).id() -> string {
    return self_recv.object.id()
}

export function (self_recv: &Func).name() -> string {
    return self_recv.object.name()
}

export function (self_recv: &Func).parent() -> &Scope {
    return self_recv.object.parent()
}

export function (self_recv: &Func).pos() -> syntax::Pos {
    return self_recv.object.pos()
}

export function (self_recv: &Func).set_export_flag(flag: byte) {
    self_recv.object.set_export_flag(flag)
}

export function (self_recv: &Func).set_exported(b: boolean) {
    self_recv.object.set_exported(b)
}

export function (self_recv: &Func).type() -> Type {
    return self_recv.object.type()
}

function (self_recv: &Func).cmp(b: &Object_inner) -> integer {
    return self_recv.object.cmp(b)
}

function (self_recv: &Func).order() -> uint32 {
    return self_recv.object.order()
}

function (self_recv: &Func).same_id(pkg: &Package, name: string, fold_case: boolean) -> boolean {
    return self_recv.object.same_id(pkg, name, fold_case)
}

function (self_recv: &Func).scope_pos() -> syntax::Pos {
    return self_recv.object.scope_pos()
}

function (self_recv: &Func).set_order(order: uint32) {
    self_recv.object.set_order(order)
}

function (self_recv: &Func).set_parent(parent: &Scope) {
    self_recv.object.set_parent(parent)
}

function (self_recv: &Func).set_scope_pos(pos: syntax::Pos) {
    self_recv.object.set_scope_pos(pos)
}

function (self_recv: &Func).set_type(typ: Type) {
    self_recv.object.set_type(typ)
}

// new_func returns a new function with the given signature, representing
// the function's type.
export function new_func(pos: syntax::Pos, pkg: &Package, name: string, sig: &Signature) -> &Func {
    let mutable typ: Type = nil
    if sig != nil {
        typ = sig
    }
    return &Func {
        object: Object_inner {
            parent_field: nil,
            pos_field: pos,
            pkg_field: pkg,
            name_field: name,
            typ: typ,
            order_: 0,
            export_state: 0,
            scope_pos_: nopos,
        },
        origin_field: nil,
        has_ptr_recv_: false,
        nointerface: false,
    }
}

// Func.signature returns the signature (type) of the function or method.
export function (obj: &Func).signature() -> &Signature {
    if obj.object.typ != nil {
        return assert_as<&Signature>(obj.object.typ)
    }
    return &Signature {}
}

// Func.full_name returns the package- or receiver-type-qualified name of
// function or method obj.
export function (obj: &Func).full_name() -> string {
    let mutable buf = bytes::Buffer {}
    write_func_name(&buf, obj, nil)
    return buf.string()
}

// Func.scope returns the scope of the function's body block.
// The result is nil for imported or instantiated functions and methods
// (but there is also no mechanism to get to an instantiated function).
export function (obj: &Func).scope() -> &Scope {
    return (assert_as<&Signature>(obj.object.typ)).scope
}

// Func.origin returns the canonical Func for its receiver, i.e. the Func object
// recorded in Info.Defs.
// For synthetic functions created during instantiation (such as methods on an
// instantiated Named type or interface methods that depend on type arguments),
// this will be the corresponding Func on the generic (uninstantiated) type.
// For all other Funcs Origin returns the receiver.
export function (obj: &Func).origin() -> &Func {
    if obj.origin_field != nil {
        return obj.origin_field
    }
    return obj
}

// Func.pkg returns the package to which the function belongs.
// The result is nil for methods of types in the Universe scope,
// like method Error of the error built-in interface type.
export function (mutable obj: &Func).pkg() -> &Package {
    return obj.object.pkg()
}

// Func.has_ptr_recv reports whether the receiver is of the form *T for the given method obj.
function (obj: &Func).has_ptr_recv() -> boolean {
    {
        let (sig, _) = try_as<&Signature>(obj.object.typ)
        if sig != nil and sig.recv_field != nil {
            let (_, is_ptr) = deref(sig.recv_field.object.typ)
            return is_ptr
        }
    }
    return obj.has_ptr_recv_
}

function (&Func).is_dependency() {
}

// A Label represents a declared label.
// Labels don't have a type.
export struct Label {
    object: Object_inner,
    used: boolean,
}

export function (self_recv: &Label).exported() -> boolean {
    return self_recv.object.exported()
}

export function (self_recv: &Label).id() -> string {
    return self_recv.object.id()
}

export function (self_recv: &Label).name() -> string {
    return self_recv.object.name()
}

export function (self_recv: &Label).parent() -> &Scope {
    return self_recv.object.parent()
}

export function (self_recv: &Label).pkg() -> &Package {
    return self_recv.object.pkg()
}

export function (self_recv: &Label).pos() -> syntax::Pos {
    return self_recv.object.pos()
}

export function (self_recv: &Label).set_export_flag(flag: byte) {
    self_recv.object.set_export_flag(flag)
}

export function (self_recv: &Label).set_exported(b: boolean) {
    self_recv.object.set_exported(b)
}

export function (self_recv: &Label).type() -> Type {
    return self_recv.object.type()
}

function (self_recv: &Label).cmp(b: &Object_inner) -> integer {
    return self_recv.object.cmp(b)
}

function (self_recv: &Label).order() -> uint32 {
    return self_recv.object.order()
}

function (self_recv: &Label).same_id(pkg: &Package, name: string, fold_case: boolean) -> boolean {
    return self_recv.object.same_id(pkg, name, fold_case)
}

function (self_recv: &Label).scope_pos() -> syntax::Pos {
    return self_recv.object.scope_pos()
}

function (self_recv: &Label).set_order(order: uint32) {
    self_recv.object.set_order(order)
}

function (self_recv: &Label).set_parent(parent: &Scope) {
    self_recv.object.set_parent(parent)
}

function (self_recv: &Label).set_scope_pos(pos: syntax::Pos) {
    self_recv.object.set_scope_pos(pos)
}

function (self_recv: &Label).set_type(typ: Type) {
    self_recv.object.set_type(typ)
}

// new_label returns a new label.
export function new_label(pos: syntax::Pos, pkg: &Package, name: string) -> &Label {
    return &Label { object: Object_inner { pos_field: pos, pkg_field: pkg, name_field: name, typ: typ[INVALID] }, used: false }
}

// A Builtin represents a built-in function.
// Builtins don't have a valid type.
export struct Builtin {
    object: Object_inner,
    id_field: BuiltinId,
}

export function (self_recv: &Builtin).exported() -> boolean {
    return self_recv.object.exported()
}

export function (self_recv: &Builtin).id() -> string {
    return self_recv.object.id()
}

export function (self_recv: &Builtin).name() -> string {
    return self_recv.object.name()
}

export function (self_recv: &Builtin).parent() -> &Scope {
    return self_recv.object.parent()
}

export function (self_recv: &Builtin).pkg() -> &Package {
    return self_recv.object.pkg()
}

export function (self_recv: &Builtin).pos() -> syntax::Pos {
    return self_recv.object.pos()
}

export function (self_recv: &Builtin).set_export_flag(flag: byte) {
    self_recv.object.set_export_flag(flag)
}

export function (self_recv: &Builtin).set_exported(b: boolean) {
    self_recv.object.set_exported(b)
}

export function (self_recv: &Builtin).type() -> Type {
    return self_recv.object.type()
}

function (self_recv: &Builtin).cmp(b: &Object_inner) -> integer {
    return self_recv.object.cmp(b)
}

function (self_recv: &Builtin).order() -> uint32 {
    return self_recv.object.order()
}

function (self_recv: &Builtin).same_id(pkg: &Package, name: string, fold_case: boolean) -> boolean {
    return self_recv.object.same_id(pkg, name, fold_case)
}

function (self_recv: &Builtin).scope_pos() -> syntax::Pos {
    return self_recv.object.scope_pos()
}

function (self_recv: &Builtin).set_order(order: uint32) {
    self_recv.object.set_order(order)
}

function (self_recv: &Builtin).set_parent(parent: &Scope) {
    self_recv.object.set_parent(parent)
}

function (self_recv: &Builtin).set_scope_pos(pos: syntax::Pos) {
    self_recv.object.set_scope_pos(pos)
}

function (self_recv: &Builtin).set_type(typ: Type) {
    self_recv.object.set_type(typ)
}

function new_builtin(id: BuiltinId) -> &Builtin {
    return &Builtin { object: Object_inner { name_field: predeclared_funcs[id].name, typ: typ[INVALID] }, id_field: id }
}

// Nil represents the predeclared value nil.
export struct Nil {
    object: Object_inner,
}

export function (self_recv: &Nil).exported() -> boolean {
    return self_recv.object.exported()
}

export function (self_recv: &Nil).id() -> string {
    return self_recv.object.id()
}

export function (self_recv: &Nil).name() -> string {
    return self_recv.object.name()
}

export function (self_recv: &Nil).parent() -> &Scope {
    return self_recv.object.parent()
}

export function (self_recv: &Nil).pkg() -> &Package {
    return self_recv.object.pkg()
}

export function (self_recv: &Nil).pos() -> syntax::Pos {
    return self_recv.object.pos()
}

export function (self_recv: &Nil).set_export_flag(flag: byte) {
    self_recv.object.set_export_flag(flag)
}

export function (self_recv: &Nil).set_exported(b: boolean) {
    self_recv.object.set_exported(b)
}

export function (self_recv: &Nil).type() -> Type {
    return self_recv.object.type()
}

function (self_recv: &Nil).cmp(b: &Object_inner) -> integer {
    return self_recv.object.cmp(b)
}

function (self_recv: &Nil).order() -> uint32 {
    return self_recv.object.order()
}

function (self_recv: &Nil).same_id(pkg: &Package, name: string, fold_case: boolean) -> boolean {
    return self_recv.object.same_id(pkg, name, fold_case)
}

function (self_recv: &Nil).scope_pos() -> syntax::Pos {
    return self_recv.object.scope_pos()
}

function (self_recv: &Nil).set_order(order: uint32) {
    self_recv.object.set_order(order)
}

function (self_recv: &Nil).set_parent(parent: &Scope) {
    self_recv.object.set_parent(parent)
}

function (self_recv: &Nil).set_scope_pos(pos: syntax::Pos) {
    self_recv.object.set_scope_pos(pos)
}

function (self_recv: &Nil).set_type(typ: Type) {
    self_recv.object.set_type(typ)
}

function write_object(mutable buf: &bytes::Buffer, obj: Object, qf: Qualifier) {
    let mutable tname: &TypeName = nil
    let mutable typ = obj.type()
    {
        let obj = obj
        when obj is type {
            &PkgName as obj => {
                fmt::fprintf(buf, "package %s", obj.object.name())
                {
                    let path = obj.imported_field.path_field
                    if path != "" and path != obj.object.name_field {
                        fmt::fprintf(buf, " (%q)", path)
                    }
                }
                return
            }
            &Const => {
                buf.write_string("const")
            }
            &TypeName as obj => {
                tname = obj
                buf.write_string("type")
                if is_type_param(typ) {
                    buf.write_string(" parameter")
                }
            }
            &Var as obj => {
                if obj.is_field() {
                    buf.write_string("field")
                } else {
                    buf.write_string("var")
                }
            }
            &Func as obj => {
                buf.write_string("func ")
                write_func_name(buf, obj, qf)
                if typ != nil {
                    write_signature(buf, assert_as<&Signature>(typ), qf)
                }
                return
            }
            &Label => {
                buf.write_string("label")
                typ = nil
            }
            &Builtin => {
                buf.write_string("builtin")
                typ = nil
            }
            &Nil => {
                buf.write_string("nil")
                return
            }
            _ => {
                panic(fmt::sprintf("writeObject(%T)", obj))
            }
        }
    }
    buf.write_byte(' ')
    if obj.pkg() != nil and obj.pkg().scope_field.lookup(obj.name()) == obj {
        buf.write_string(package_prefix(obj.pkg(), qf))
    }
    buf.write_string(obj.name())
    if typ == nil {
        return
    }
    if tname != nil {
        when typ is type {
            &Basic => {
                return
            }
            GenericType as t => {
                if t.type_params().len() > 0 {
                    new_type_writer(buf, qf).t_param_list(t.type_params().list())
                }
            }
        }
        if tname.is_alias() {
            buf.write_string(" =")
            {
                let (alias, ok) = try_as<&Alias>(typ)
                if ok {
                    typ = alias.from_rhs
                }
            }
        } else {
            {
                let (t, _) = try_as<&TypeParam>(typ)
                if t != nil {
                    typ = t.bound
                } else {
                    typ = typ.underlying()
                }
            }
        }
    }
    if obj.name() == "any" and obj.parent() == universe {
        assert(identical(typ, &empty_interface))
        typ = &empty_interface
    }
    buf.write_byte(' ')
    write_type(buf, typ, qf)
}

function package_prefix(mutable pkg: &Package, qf: Qualifier) -> string {
    if pkg == nil {
        return ""
    }
    let mutable s: string = ""
    if qf != nil {
        s = qf(pkg)
    } else {
        s = pkg.path()
    }
    if s != "" {
        s += "."
    }
    return s
}

// object_string returns the string form of obj.
// The Qualifier controls the printing of
// package-level objects, and may be nil.
export function object_string(obj: Object, qf: Qualifier) -> string {
    let mutable buf = bytes::Buffer {}
    write_object(&buf, obj, qf)
    return buf.string()
}

export function (obj: &PkgName).string() -> string {
    return object_string(obj, nil)
}

export function (obj: &Const).string() -> string {
    return object_string(obj, nil)
}

export function (obj: &TypeName).string() -> string {
    return object_string(obj, nil)
}

export function (obj: &Var).string() -> string {
    return object_string(obj, nil)
}

export function (obj: &Func).string() -> string {
    return object_string(obj, nil)
}

export function (obj: &Label).string() -> string {
    return object_string(obj, nil)
}

export function (obj: &Builtin).string() -> string {
    return object_string(obj, nil)
}

export function (obj: &Nil).string() -> string {
    return object_string(obj, nil)
}

function write_func_name(mutable buf: &bytes::Buffer, f: &Func, qf: Qualifier) {
    if f.object.typ != nil {
        let mutable sig = assert_as<&Signature>(f.object.typ)
        {
            let mutable recv = sig.recv()
            if recv != nil {
                buf.write_byte('(')
                {
                    let (_, ok) = try_as<&Interface>(recv.object.type())
                    if ok {
                        buf.write_string("interface")
                    } else {
                        write_type(buf, recv.object.type(), qf)
                    }
                }
                buf.write_byte(')')
                buf.write_byte('.')
            } else if f.object.pkg_field != nil {
                buf.write_string(package_prefix(f.object.pkg_field, qf))
            }
        }
    }
    buf.write_string(f.object.name_field)
}

// object_kind returns a description of the object's kind.
function object_kind(obj: Object) -> string {
    when obj is type {
        &PkgName => {
            return "package name"
        }
        &Const => {
            return "constant"
        }
        &TypeName as obj => {
            if obj.is_alias() {
                return "type alias"
            } else {
                {
                    let (_, ok) = try_as<&TypeParam>(obj.object.type())
                    if ok {
                        return "type parameter"
                    } else {
                        return "defined type"
                    }
                }
            }
        }
        &Var as obj => {
            when obj.kind() is {
                PACKAGE_VAR => {
                    return "package-level variable"
                }
                LOCAL_VAR => {
                    return "local variable"
                }
                RECV_VAR => {
                    return "receiver"
                }
                PARAM_VAR => {
                    return "parameter"
                }
                RESULT_VAR => {
                    return "result variable"
                }
                FIELD_VAR => {
                    return "struct field"
                }
            }
        }
        &Func as obj => {
            if obj.signature().recv() != nil {
                return "method"
            } else {
                return "function"
            }
        }
        &Label => {
            return "label"
        }
        &Builtin => {
            return "built-in function"
        }
        &Nil => {
            return "untyped nil"
        }
    }
    if DEBUG {
        panic(fmt::sprintf("unknown symbol (%T)", obj))
    }
    return "unknown symbol"
}
