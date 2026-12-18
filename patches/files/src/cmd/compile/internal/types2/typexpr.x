// Copyright 2013 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
// This file implements type-checking of identifiers and type expressions.

// X 0.0.3 — src/cmd/compile/internal/types2/typexpr.x
module types2

import cmd.compile.internal.syntax
import fmt
import x.constant
import internal.types.errors as .
import strings

// Checker.ident type-checks identifier e and initializes x with the value or type of e.
// If an error occurred, x.mode is set to invalid.
// If wantType is set, the identifier e is expected to denote a type.
function (mutable check: &Checker).ident(mutable x: &Operand, e: &syntax::Name, want_type: boolean) {
    x.invalidate()
    x.expr = e
    let (scope, obj) = check.environment.lookup_scope(e.value)
    when obj is {
        nil => {
            if e.value == "_" {
                check.error(e, INVALID_BLANK, "cannot use _ as value or type")
            } else if is_valid_name(e.value) {
                check.errorf(e, UNDECLARED_NAME, "undefined: %s", e.value)
            }
            return
        }
        universe_any, universe_comparable => {
            if not check.verify_versionf(e, go1_18, "predeclared %s", e.value) {
                return
            }
        }
    }
    check.record_use(e, obj)
    let (_, got_type) = try_as<&TypeName>(obj)
    if not got_type and want_type {
        check.errorf(e, NOT_A_TYPE, "%s (%s) is not a type", obj.name(), object_kind(obj))
        {
            let (v, _) = try_as<&Var>(obj)
            if v != nil and v.object.pkg_field == check.pkg {
                check.used_vars[v] = true
            }
        }
        return
    }
    let mutable typ = obj.type()
    if typ == nil or (got_type and want_type and obj.pkg() == check.pkg) {
        check.obj_decl(obj)
        typ = obj.type()
    }
    assert(typ != nil)
    {
        let pkg_name = check.dot_import_map[DotImportKey { scope: scope, name: obj.name() }]
        if pkg_name != nil {
            check.used_pkg_names[pkg_name] = true
        }
    }
    when obj is type {
        &PkgName as obj => {
            check.errorf(e, INVALID_PKG_USE, "use of package %s not in selector", obj.object.name_field)
            return
        }
        &Const as obj => {
            check.add_decl_dep(obj)
            if not is_valid(typ) {
                return
            }
            if obj == universe_iota {
                if check.is_x_file() {
                    check.error(e, INVALID_IOTA, "iota is not supported in X; write the constant value explicitly")
                    return
                }
                if check.environment.iota == nil {
                    check.error(e, INVALID_IOTA, "cannot use iota outside constant declaration")
                    return
                }
                x.val = check.environment.iota
            } else {
                x.val = obj.val_field
            }
            assert(x.val != nil)
            x.mode_ = CONSTANT_
        }
        &TypeName => {
            x.mode_ = TYPEXPR
        }
        &Var as obj => {
            if obj.object.pkg_field == check.pkg {
                check.used_vars[obj] = true
            }
            check.add_decl_dep(obj)
            if not is_valid(typ) {
                return
            }
            x.mode_ = VARIABLE
        }
        &Func as obj => {
            check.add_decl_dep(obj)
            x.mode_ = VALUE
        }
        &Builtin as obj => {
            x.id = obj.id_field
            x.mode_ = BUILTIN
        }
        &Nil => {
            x.mode_ = NILVALUE
        }
        _ => {
            panic("unreachable")
        }
    }
    x.typ_ = typ
}

// Checker.typ type-checks the type expression e and returns its type, or Typ`INVALID`.
// The type must not be an (uninstantiated) generic type.
function (mutable check: &Checker).typ(e: syntax::Expr) -> Type {
    return check.declared_type(e, nil)
}

// Checker.var_type type-checks the type expression e and returns its type, or Typ`INVALID`.
// The type must not be an (uninstantiated) generic type and it must not be a
// constraint interface.
function (mutable check: &Checker).var_type(e: syntax::Expr) -> Type {
    let typ = check.declared_type(e, nil)
    check.valid_var_type(e, typ)
    return typ
}

// Checker.valid_var_type reports an error if typ is a constraint interface.
// The expression e is used for error reporting, if any.
function (mutable check: &Checker).valid_var_type(e: syntax::Expr, typ: Type) {
    if is_type_param(typ) {
        return
    }
    check.later(function() {
        {
            let (t, _) = try_as<&Interface>(typ.underlying())
            if t != nil {
                let pos = syntax::start_pos(e)
                let mutable tset = compute_interface_type_set(check, pos, t)
                if not tset.is_method_set() {
                    if tset.comparable {
                        check.soft_errorf(pos, MISPLACED_CONSTRAINT_IFACE, "cannot use type %s outside a type constraint: interface is (or embeds) comparable", typ)
                    } else {
                        check.soft_errorf(pos, MISPLACED_CONSTRAINT_IFACE, "cannot use type %s outside a type constraint: interface contains type constraints", typ)
                    }
                }
            }
        }
    }).describef(e, "check var type %s", typ)
}

// Checker.declared_type is like typ but also accepts a type name def.
// If def != nil, e is the type specification for the `Alias` or `Named` type
// named def, and def.typ.fromRHS will be set to the `Type` of e immediately
// after its creation.
function (mutable check: &Checker).declared_type(e: syntax::Expr, def: &TypeName) -> Type {
    let mutable typ_1 = check.typ_internal(e, def)
    assert(is_typed(typ_1))
    if is_generic(typ_1) {
        check.errorf(e, WRONG_TYPE_ARG_COUNT, "cannot use generic type %s without instantiation", typ_1)
        typ_1 = typ[INVALID]
    }
    check.record_type_and_value(e, TYPEXPR, typ_1, nil)
    return typ_1
}

// Checker.generic_type is like typ but the type must be an (uninstantiated) generic
// type. If cause is non-nil and the type expression was a valid type but not
// generic, cause will be populated with a message describing the error.
// Note: If the type expression was invalid and an error was reported before,
// cause will not be populated; thus cause alone cannot be used to determine
// if an error occurred.
function (mutable check: &Checker).generic_type(e: syntax::Expr, mutable cause: &string) -> Type {
    let mutable typ_1 = check.typ_internal(e, nil)
    assert(is_typed(typ_1))
    if is_valid(typ_1) and not is_generic(typ_1) {
        if cause != nil {
            *cause = check.sprintf("%s is not a generic type", typ_1)
        }
        typ_1 = typ[INVALID]
    }
    check.record_type_and_value(e, TYPEXPR, typ_1, nil)
    return typ_1
}

// go_type_name returns the Go type name for typ and
// removes any occurrences of "types2." from that name.
function go_type_name(typ: Type) -> string {
    return strings::replace_all(fmt::sprintf("%T", typ), "types2.", "")
}

// Checker.typ_internal drives type checking of types.
// Must only be called by declaredType or genericType.
function (mutable check: &Checker).typ_internal(e0: syntax::Expr, def: &TypeName) -> (mutable t: Type) {
    if check.conf.trace {
        check.trace(e0.pos(), "-- type %s", e0)
        check.indent += 1
        defer function() {
            check.indent -= 1
            let mutable under: Type = nil
            if t != nil {
                under = safe_underlying(t)
            }
            if t == under {
                check.trace(e0.pos(), "=> %s // %s", t, go_type_name(t))
            } else {
                check.trace(e0.pos(), "=> %s (under = %s) // %s", t, under, go_type_name(t))
            }
        }()
    }
    when e0 is type {
        &syntax::BadExpr => {
        }
        &syntax::Name as e => {
            let mutable x = Operand {}
            check.ident(&x, e, true)
            when x.mode() is {
                TYPEXPR => {
                    return x.typ()
                }
                INVALID_inner => {
                }
                NOVALUE => {
                    check.errorf(&x, NOT_A_TYPE, "%s used as type", &x)
                }
                _ => {
                    check.errorf(&x, NOT_A_TYPE, "%s is not a type", &x)
                }
            }
        }
        &syntax::SelectorExpr as e => {
            let mutable x = Operand {}
            check.selector(&x, e, true)
            when x.mode() is {
                TYPEXPR => {
                    return x.typ()
                }
                INVALID_inner => {
                }
                NOVALUE => {
                    check.errorf(&x, NOT_A_TYPE, "%s used as type", &x)
                }
                _ => {
                    check.errorf(&x, NOT_A_TYPE, "%s is not a type", &x)
                }
            }
        }
        &syntax::IndexExpr as e => {
            check.verify_versionf(e, go1_18, "type instantiation")
            return check.instantiated_type(e.x, syntax::unpack_list_expr(e.index))
        }
        &syntax::ParenExpr as e => {
            return check.declared_type(e.x, def)
        }
        &syntax::ArrayType as e => {
            let mutable typ_1 = &Array {}
            if e.len != nil {
                typ_1.len_field = check.array_length(e.len)
            } else {
                check.error(e, BAD_DOT_DOT_DOT_SYNTAX, "invalid use of [...] array (outside a composite literal)")
                typ_1.len_field = -1
            }
            typ_1.elem_field = check.var_type(e.elem)
            if typ_1.len_field >= 0 {
                return typ_1
            }
        }
        &syntax::SliceType as e => {
            let mutable typ_1 = &Slice {}
            typ_1.elem_field = check.var_type(e.elem)
            return typ_1
        }
        &syntax::DotsType as e => {
            check.error(e, INVALID_SYNTAX_TREE, "invalid use of ...")
        }
        &syntax::StructType as e => {
            let typ_1 = &Struct {}
            check.struct_type(typ_1, e)
            return typ_1
        }
        &syntax::Operation as e => {
            if e.op == syntax::MUL and e.y == nil {
                let mutable typ_1 = &Pointer {}
                typ_1.base = typ[INVALID]
                typ_1.base = check.var_type(e.x)
                if not is_valid(typ_1.base) {
                    return typ[INVALID]
                }
                return typ_1
            }
            check.errorf(e0, NOT_A_TYPE, "%s is not a type", e0)
            check.use(e0)
        }
        &syntax::FuncType as e => {
            let typ_1 = &Signature {}
            check.func_type(typ_1, nil, nil, e)
            return typ_1
        }
        &syntax::InterfaceType as e => {
            let typ_1 = check.new_interface()
            check.interface_type(typ_1, e, def)
            return typ_1
        }
        &syntax::MapType as e => {
            let mutable typ_1 = &Map {}
            typ_1.key_field = check.var_type(e.key)
            typ_1.elem_field = check.var_type(e.value)
            check.later(function() {
                if not comparable_val(typ_1.key_field) {
                    let mutable why: string = ""
                    if is_type_param(typ_1.key_field) {
                        why = " (missing comparable constraint)"
                    }
                    check.errorf(e.key, INCOMPARABLE_MAP_KEY, "invalid map key type %s%s", typ_1.key_field, why)
                }
            }).describef(e.key, "check map key %s", typ_1.key_field)
            return typ_1
        }
        &syntax::ChanType as e => {
            let mutable typ_1 = &Chan {}
            let mutable dir = SEND_RECV
            when e.dir is {
                0 => {
                }
                syntax::SEND_ONLY => {
                    dir = SEND_ONLY
                }
                syntax::RECV_ONLY => {
                    dir = RECV_ONLY
                }
                _ => {
                    check.errorf(e, INVALID_SYNTAX_TREE, "unknown channel direction %d", e.dir)
                }
            }
            typ_1.dir_field = dir
            typ_1.elem_field = check.var_type(e.elem)
            return typ_1
        }
        _ => {
            check.errorf(e0, NOT_A_TYPE, "%s is not a type", e0)
            check.use(e0)
        }
    }
    let typ_1 = typ[INVALID]
    return typ_1
}

function (mutable check: &Checker).instantiated_type(x: syntax::Expr, xlist: [syntax::Expr]) -> (mutable res: Type) {
    if check.conf.trace {
        check.trace(x.pos(), "-- instantiating type %s with %s", x, xlist)
        check.indent += 1
        defer function() {
            check.indent -= 1
            check.trace(x.pos(), "=> %s", res)
        }()
    }
    let mutable cause: string = ""
    let typ_1 = check.generic_type(x, &cause)
    if cause != "" {
        check.errorf(x, NOT_A_GENERIC_TYPE, INVALID_OP + "%s%s (%s)", x, xlist, cause)
    }
    if not is_valid(typ_1) {
        return typ_1
    }
    {
        let (_, ok) = try_as<&Signature>(typ_1)
        if ok {
            panic("unexpected generic signature")
        }
    }
    let gtyp = assert_as<GenericType>(typ_1)
    let targs = check.type_list(xlist)
    if targs == nil {
        return typ[INVALID]
    }
    let ityp = check.instance(x.pos(), gtyp, targs, nil, check.context())
    let (inst, _) = try_as<GenericType>(ityp)
    if inst == nil {
        return typ[INVALID]
    }
    check.later(function() {
        check.record_instance(x, targs, inst)
        let name = (assert_as<interface { function obj() -> &TypeName }>(inst)).obj().object.name_field
        let tparams = inst.type_params().list()
        if check.validate_t_arg_len(x.pos(), name, tparams.length(), targs.length()) {
            {
                let (i, err) = check.verify(x.pos(), inst.type_params().list(), targs, check.context())
                if err != nil {
                    let mutable pos = x.pos()
                    if i < xlist.length() {
                        pos = syntax::start_pos(xlist[i])
                    }
                    check.soft_errorf(pos, INVALID_TYPE_ARG, "%s", err)
                } else {
                    check.mono.record_instance(check.pkg, x.pos(), tparams, targs, xlist)
                }
            }
        }
    }).describef(x, "verify instantiation %s", inst)
    return inst
}

// Checker.array_length type-checks the array length expression e
// and returns the constant length >= 0, or a value < 0
// to indicate an error (and thus an unknown length).
function (mutable check: &Checker).array_length(e: syntax::Expr) -> int64 {
    {
        let (name, _) = try_as<&syntax::Name>(e)
        if name != nil {
            let obj = check.environment.lookup(name.value)
            if obj == nil {
                check.errorf(name, INVALID_ARRAY_LEN, "undefined array length %s or missing type constraint", name.value)
                return -1
            }
            {
                let (_, ok) = try_as<&Const>(obj)
                if not ok {
                    check.errorf(name, INVALID_ARRAY_LEN, "invalid array length %s", name.value)
                    return -1
                }
            }
        }
    }
    let mutable x = Operand {}
    check.expr(nil, &x, e)
    if x.mode() != CONSTANT_ {
        if x.is_valid() {
            check.errorf(&x, INVALID_ARRAY_LEN, "array length %s must be constant", &x)
        }
        return -1
    }
    if is_untyped(x.typ()) or is_integer(x.typ()) {
        {
            let val = constant::to_int(x.val)
            if val.kind() == constant::INT {
                if representable_const(val, check, typ[INT], nil) {
                    {
                        let (n, ok) = constant::int64_val(val)
                        if ok and n >= 0 {
                            return n
                        }
                    }
                }
            }
        }
    }
    let mutable msg: string = ""
    if is_integer(x.typ()) {
        msg = "invalid array length %s"
    } else {
        msg = "array length %s must be integer"
    }
    check.errorf(&x, INVALID_ARRAY_LEN, msg, &x)
    return -1
}

// Checker.type_list provides the list of types corresponding to the incoming expression list.
// If an error occurred, the result is nil, but all list elements were type-checked.
function (mutable check: &Checker).type_list(list: [syntax::Expr]) -> [Type] {
    let mutable res = ([Type])::with_length(list.length())
    for (i, x) in list {
        let t = check.var_type(x)
        if not is_valid(t) {
            res = nil
        }
        if res != nil {
            res[i] = t
        }
    }
    return res
}
