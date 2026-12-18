// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/types2/signature.x
module types2

import cmd.compile.internal.syntax
import fmt
import internal.types.errors as .
import path.filepath
import strings

// A Signature represents a (non-builtin) function or method type.
// The receiver is ignored when comparing signatures for identity.
export struct Signature {
    rparams: &TypeParamList,
    tparams: &TypeParamList,
    scope: &Scope,
    recv_field: &Var,
    recvold: &Var,
    params_field: &Tuple,
    results_field: &Tuple,
    variadic_field: boolean,
}

// sentinel value for detecting method expressions
let method_expr_sentinel = &Var {}

// new_signature_type creates a new function type for the given receiver,
// receiver type parameters, type parameters, parameters, and results.
// If variadic is set, params must hold at least one parameter and the
// last parameter must be an unnamed slice or a type parameter whose
// type set has an unnamed slice as common underlying type.
// As a special case, to support append([byte], str...), for variadic
// signatures the last parameter may also be a string type, or a type
// parameter containing a mix of byte slices and string types in its
// type set. It may even be a named [byte] slice type resulting from
// substitution of such a type parameter.
// If recvTypeParams is non-empty, recv must be non-nil.
export function new_signature_type(recv: &Var, recv_type_params: [&TypeParam], type_params: [&TypeParam], mutable params: &Tuple, results: &Tuple, variadic: boolean) -> &Signature {
    if variadic {
        let n = params.len()
        if n == 0 {
            panic("variadic function must have at least one parameter")
        }
        let last = params.at(n - 1).object.typ
        let mutable s_1: &Slice = nil
        for t in typeset(last) {
            if t == nil {
                break
            }
            let mutable s: &Slice = nil
            if is_string(t) {
                s = new_slice(universe_byte)
            } else {
                (s, _) = try_as<&Slice>(t.underlying())
            }
            if s_1 == nil {
                s_1 = s
            } else if s == nil or not identical(s_1, s) {
                s_1 = nil
                break
            }
        }
        if s_1 == nil {
            panic(fmt::sprintf("got %s, want variadic parameter of slice or string type", last))
        }
    }
    let mutable sig = &Signature { recv_field: recv, params_field: params, results_field: results, variadic_field: variadic }
    if recv_type_params.length() != 0 {
        if recv == nil {
            panic("function with receiver type parameters must have a receiver")
        }
        sig.rparams = bind_t_params(recv_type_params)
    }
    if type_params.length() != 0 {
        sig.tparams = bind_t_params(type_params)
    }
    return sig
}

// Signature.recv returns the receiver of signature s (if a method), or nil if a
// function. It is ignored when comparing signatures for identity.
// For an abstract method, Recv returns the enclosing interface either
// as a *`Named` or an *`Interface`. Due to embedding, an interface may
// contain methods whose receiver type is a different interface.
export function (s: &Signature).recv() -> &Var {
    return s.recv_field
}

// Signature.type_params returns the type parameters of signature s, or nil.
export function (s: &Signature).type_params() -> &TypeParamList {
    return s.tparams
}

// Signature.recv_type_params returns the receiver type parameters of signature s, or nil.
export function (s: &Signature).recv_type_params() -> &TypeParamList {
    return s.rparams
}

// Signature.params returns the parameters of signature s, or nil.
// See `new_signature_type` for details of variadic functions.
export function (s: &Signature).params() -> &Tuple {
    return s.params_field
}

// Signature.results returns the results of signature s, or nil.
export function (s: &Signature).results() -> &Tuple {
    return s.results_field
}

// Signature.variadic reports whether the signature s is variadic.
export function (s: &Signature).variadic() -> boolean {
    return s.variadic_field
}

export function (s: &Signature).underlying() -> Type {
    return s
}

export function (s: &Signature).string() -> string {
    return type_string(s, nil)
}

// Checker.func_type type-checks a function or method type.
function (mutable check: &Checker).func_type(mutable sig: &Signature, recv_par: &syntax::Field, tparams: [&syntax::Field], mutable ftyp: &syntax::FuncType) {
    check.open_scope(ftyp, "function")
    check.environment.scope.is_func = true
    check.record_scope(ftyp, check.environment.scope)
    sig.scope = check.environment.scope
    defer check.close_scope()
    let mutable recv: &Var = nil
    let mutable rparams: &TypeParamList = nil
    if recv_par != nil {
        let scope_pos = ftyp.pos()
        (recv, rparams) = check.collect_recv(recv_par, scope_pos)
    }
    if tparams != nil {
        check.collect_type_params(&sig.tparams, tparams)
    }
    let (pnames, params, variadic) = check.collect_params(PARAM_VAR, ftyp.param_list)
    let (rnames, results, _) = check.collect_params(RESULT_VAR, ftyp.result_list)
    let scope_pos = syntax::end_pos(ftyp)
    if recv != nil and recv.object.name_field != "" {
        check.declare(check.environment.scope, recv_par.name, recv, scope_pos)
    }
    check.declare_params(pnames, params, scope_pos)
    check.declare_params(rnames, results, scope_pos)
    sig.recv_field = recv
    sig.rparams = rparams
    sig.params_field = new_tuple(params...)
    sig.results_field = new_tuple(results...)
    sig.variadic_field = variadic
}

// Checker.collect_recv extracts the method receiver and its type parameters (if any) from rparam.
// It declares the type parameters (but not the receiver) in the current scope, and
// returns the receiver variable and its type parameter list (if any).
function (mutable check: &Checker).collect_recv(mutable rparam: &syntax::Field, scope_pos: syntax::Pos) -> (&Var, &TypeParamList) {
    let (rptr, rbase, rtparams) = check.unpack_recv(rparam.type, true)
    let mutable recv_type: Type = typ[INVALID]
    let mutable recv_t_params_list: &TypeParamList = nil
    if rtparams == nil {
        recv_type = check.var_type(rparam.type)
        let (mutable a, _) = try_as<&Alias>(unpointer(recv_type))
        while a != nil {
            let base_type = unpointer(a.from_rhs)
            {
                let (g, _) = try_as<GenericType>(base_type)
                if g != nil and g.type_params() != nil {
                    check.errorf(rbase, INVALID_RECV, "cannot define new methods on instantiated type %s", g)
                    recv_type = typ[INVALID]
                    break
                }
            }
            (a, _) = try_as<&Alias>(base_type)
        }
    } else {
        let mutable base_type: &Named = nil
        let mutable cause: string = ""
        {
            let t = check.generic_type(rbase, &cause)
            if is_valid(t) {
                when t is type {
                    &Named as t => {
                        base_type = t
                    }
                    &Alias as t => {
                        if is_valid(t) {
                            check.errorf(rbase, INVALID_RECV, "cannot define new methods on generic alias type %s", t)
                        }
                    }
                    _ => {
                        panic("unreachable")
                    }
                }
            } else {
                if cause != "" {
                    check.errorf(rbase, INVALID_RECV, "%s", cause)
                }
            }
        }
        let mutable recv_t_params = ([&TypeParam])::with_length(rtparams.length())
        for (i, rparam) in rtparams {
            let tpar = check.declare_type_param(rparam, scope_pos)
            recv_t_params[i] = tpar
            check.record_use(rparam, tpar.obj_field)
            check.record_type_and_value(rparam, TYPEXPR, tpar, nil)
        }
        recv_t_params_list = bind_t_params(recv_t_params)
        if base_type != nil {
            let base_t_params = base_type.type_params().list()
            if recv_t_params.length() == base_t_params.length() {
                let smap = make_rename_map(base_t_params, recv_t_params)
                for (i, recv_t_par) in recv_t_params {
                    let base_t_par = base_t_params[i]
                    check.mono.record_canon(recv_t_par, base_t_par)
                    recv_t_par.bound = check.subst(recv_t_par.obj_field.object.pos_field, base_t_par.bound, smap, nil, check.context())
                }
            } else {
                let got = measure(recv_t_params.length(), "type parameter")
                check.errorf(rbase, BAD_RECV, "receiver declares %s, but receiver base type declares %d", got, base_t_params.length())
            }
            check.verify_versionf(rbase, go1_18, "type instantiation")
            let mutable targs = ([Type])::with_length(recv_t_params.length())
            for (i, targ) in recv_t_params {
                targs[i] = targ
            }
            recv_type = check.instance(rparam.type.pos(), base_type, targs, nil, check.context())
            check.record_instance(rbase, targs, recv_type)
            if rptr and is_valid(recv_type) {
                recv_type = new_pointer(recv_type)
            }
            check.record_parenthesized_recv_types(rparam.type, recv_type)
        }
    }
    let mutable recv: &Var = nil
    {
        let mutable rname = rparam.name
        if rname != nil and rname.value != "" {
            recv = new_var_inner(RECV_VAR, rname.pos(), check.pkg, rname.value, recv_type)
            if check.is_x_file() and not rname.mutable {
                recv.immutable = true
            }
        } else {
            recv = new_var_inner(RECV_VAR, rparam.pos(), check.pkg, "", recv_type)
            check.record_implicit(rparam, recv)
        }
    }
    check.later(function() {
        check.valid_recv(rbase, recv)
    }).describef(recv, "validRecv(%s)", recv)
    return (recv, recv_t_params_list)
}

function unpointer(mutable t: Type) -> Type {
    loop {
        let (p, _) = try_as<&Pointer>(t)
        if p == nil {
            return t
        }
        t = p.base
    }
}

// Checker.record_parenthesized_recv_types records parenthesized intermediate receiver type
// expressions that all map to the same type, by recursively unpacking expr and
// recording the corresponding type for it. Example:
// expression  -->  type
// ----------------------
// (*(T[P]))        *T[P]
// *(T[P])         *T[P]
// (T[P])          T[P]
// T[P]           T[P]
function (mutable check: &Checker).record_parenthesized_recv_types(mutable expr: syntax::Expr, mutable typ: Type) {
    loop {
        check.record_type_and_value(expr, TYPEXPR, typ, nil)
        when expr is type {
            &syntax::ParenExpr as e => {
                expr = e.x
            }
            &syntax::Operation as e => {
                if e.op == syntax::MUL and e.y == nil {
                    expr = e.x
                    let (ptr, _) = try_as<&Pointer>(typ)
                    if ptr == nil {
                        return
                    }
                    typ = ptr.base
                    break
                }
                return
            }
            _ => {
                return
            }
        }
    }
}

// Checker.collect_params collects (but does not declare) all parameter/result
// variables of list and returns the list of names and corresponding
// variables, and whether the (parameter) list is variadic.
// Anonymous parameters are recorded with nil names.
function (mutable check: &Checker).collect_params(kind: VarKind, list: [&syntax::Field]) -> ([&syntax::Name], [&Var], boolean) {
    let mutable names: [&syntax::Name] = nil
    let mutable params: [&Var] = nil
    let mutable variadic: boolean = false
    if list == nil {
        return (names, params, variadic)
    }
    let mutable named: boolean = false
    let mutable anonymous: boolean = false
    let mutable typ: Type = nil
    let mutable prev: syntax::Expr = nil
    for (i, field) in list {
        let mutable ftype = field.type
        if ftype != prev {
            prev = ftype
            {
                let (t, _) = try_as<&syntax::DotsType>(ftype)
                if t != nil {
                    ftype = t.elem
                    if kind == PARAM_VAR and i == list.length() - 1 {
                        variadic = true
                    } else {
                        check.error(t, INVALID_SYNTAX_TREE, "invalid use of ...")
                    }
                }
            }
            typ = check.var_type(ftype)
        }
        if field.name != nil {
            let name = field.name.value
            if name == "" {
                check.error(field.name, INVALID_SYNTAX_TREE, "anonymous parameter")
            }
            let par = new_var_inner(kind, field.name.pos(), check.pkg, name, typ)
            if check.is_x_file() and kind == PARAM_VAR and not field.name.mutable {
                par.immutable = true
            }
            names = names.appending(field.name)
            params = params.appending(par)
            named = true
        } else {
            let par = new_var_inner(kind, field.pos(), check.pkg, "", typ)
            check.record_implicit(field, par)
            names = names.appending(nil)
            params = params.appending(par)
            anonymous = true
        }
    }
    if named and anonymous {
        check.error(list[0], INVALID_SYNTAX_TREE, "list contains both named and anonymous parameters")
    }
    if variadic {
        let mutable last = params[params.length() - 1]
        last.object.typ = &Slice { elem_field: last.object.typ }
        check.record_type_and_value(list[list.length() - 1].type, TYPEXPR, last.object.typ, nil)
    }
    return (names, params, variadic)
}

// Checker.declare_params declares each named parameter in the current scope.
function (mutable check: &Checker).declare_params(names: [&syntax::Name], params: [&Var], scope_pos: syntax::Pos) {
    for (i, name) in names {
        if name != nil and name.value != "" {
            check.declare(check.environment.scope, name, params[i], scope_pos)
        }
    }
}

// Checker.valid_recv verifies that the receiver satisfies its respective spec requirements
// and reports an error otherwise.
function (mutable check: &Checker).valid_recv(pos: Poser, recv: &Var) {
    let (rtyp, _) = deref(recv.object.typ)
    let atyp = unalias(rtyp)
    if not is_valid(atyp) {
        return
    }
    when atyp is type {
        &Named as t => {
            if t.obj_field.object.pkg_field != check.pkg or is_c_go_type_obj(t.obj_field) {
                check.errorf(pos, INVALID_RECV, "cannot define new methods on non-local type %s", rtyp)
                break
            }
            let mutable cause: string = ""
            when t.underlying() is type {
                &Basic as u => {
                    if u.kind_field == UNSAFE_POINTER {
                        cause = "unsafe.Pointer"
                    }
                }
                &Pointer, &Interface => {
                    cause = "pointer or interface type"
                }
                &TypeParam => {
                    panic("unreachable")
                }
            }
            if cause != "" {
                check.errorf(pos, INVALID_RECV, "invalid receiver type %s (%s)", rtyp, cause)
            }
        }
        &Basic => {
            check.errorf(pos, INVALID_RECV, "cannot define new methods on non-local type %s", rtyp)
        }
        _ => {
            check.errorf(pos, INVALID_RECV, "invalid receiver type %s", recv.object.typ)
        }
    }
}

// is_c_go_type_obj reports whether the given type name was created by cx.
function is_c_go_type_obj(obj: &TypeName) -> boolean {
    return strings::has_prefix(obj.object.name_field, "_Ctype_") or strings::has_prefix(filepath::base(obj.object.pos_field.file_base().filename()), "_cx_")
}
