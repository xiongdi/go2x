// Copyright 2013 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
// This file implements typechecking of call and selector expressions.

// X 0.0.3 — src/cmd/compile/internal/types2/call.x
module types2

import cmd.compile.internal.syntax
import internal.types.errors as .
import strings

// Checker.func_inst type-checks a function instantiation.
// The incoming x must be a generic function.
// If inst != nil, it provides some or all of the type arguments (inst.Index).
// If target != nil, it may be used to infer missing type arguments of x, if any.
// At least one of T or inst must be provided.
// There are two modes of operation:
// 1. If infer == true, funcInst infers missing type arguments as needed and
// instantiates the function x. The returned results are nil.
// 2. If infer == false and inst provides all type arguments, funcInst
// instantiates the function x. The returned results are nil.
// If inst doesn't provide enough type arguments, funcInst returns the
// available arguments; x remains unchanged.
// If an error (other than a version error) occurs in any case, it is reported
// and x.mode is set to invalid.
function (mutable check: &Checker).func_inst(t: &Target, pos: syntax::Pos, mutable x: &Operand, mutable inst: &syntax::IndexExpr, infer: boolean) -> [Type] {
    assert(t != nil or inst != nil)
    let mutable inst_err_pos: Poser = nil
    if inst != nil {
        inst_err_pos = inst.pos()
        x.expr = inst
    } else {
        inst_err_pos = pos
    }
    let version_err = not check.verify_versionf(inst_err_pos, go1_18, "function instantiation")
    let mutable targs: [Type] = nil
    let mutable xlist: [syntax::Expr] = nil
    if inst != nil {
        xlist = syntax::unpack_list_expr(inst.index)
        targs = check.type_list(xlist)
        if targs == nil {
            x.invalidate()
            return nil
        }
        assert(targs.length() == xlist.length())
    }
    let mutable sig = assert_as<&Signature>(x.typ())
    let mutable got = targs.length()
    let want = sig.type_params().len()
    if got > want {
        check.errorf(xlist[got - 1], WRONG_TYPE_ARG_COUNT, "got %d type arguments but want %d", got, want)
        x.invalidate()
        return nil
    }
    if got < want {
        if not infer {
            return targs
        }
        let mutable args: [&Operand] = nil
        let mutable params: [&Var] = nil
        let mutable reverse: boolean = false
        if t != nil and t.sig != nil and sig.tparams != nil {
            if not version_err and not check.allow_version(go1_21) {
                if inst != nil {
                    check.version_errorf(inst_err_pos, go1_21, "partially instantiated function in assignment")
                } else {
                    check.version_errorf(inst_err_pos, go1_21, "implicitly instantiated function in assignment")
                }
            }
            let gsig = new_signature_type(nil, nil, nil, sig.params_field, sig.results_field, sig.variadic_field)
            params = [new_param(x.pos(), check.pkg, "", gsig)]
            let expr = syntax::new_name(x.pos(), t.desc)
            args = [&Operand { mode_: VALUE, expr: expr, typ_: t.sig }]
            reverse = true
        }
        let (tparams, params2) = check.rename_t_params(pos, sig.type_params().list(), new_tuple(params...))
        let mutable err = check.new_error(CANNOT_INFER_TYPE_ARGS)
        targs = check.infer(pos, tparams, targs, assert_as<&Tuple>(params2), args, reverse, err)
        if targs == nil {
            if not err.empty() {
                err.report()
            }
            x.invalidate()
            return nil
        }
        got = targs.length()
    }
    assert(got == want)
    sig = check.instantiate_signature(x.pos(), x.expr, sig, targs, xlist)
    x.typ_ = sig
    x.mode_ = VALUE
    return nil
}

function (mutable check: &Checker).instantiate_signature(pos: syntax::Pos, expr: syntax::Expr, mutable typ: &Signature, targs: [Type], xlist: [syntax::Expr]) -> (mutable res: &Signature) {
    assert(check != nil)
    assert(targs.length() == typ.type_params().len())
    if check.conf.trace {
        check.trace(pos, "-- instantiating signature %s with %s", typ, targs)
        check.indent += 1
        defer function() {
            check.indent -= 1
            check.trace(pos, "=> %s (under = %s)", res, res.underlying())
        }()
    }
    let mutable inst = assert_as<&Signature>(check.instance(pos, typ, targs, nil, check.context()))
    assert(inst.type_params().len() == 0)
    check.record_instance(expr, targs, inst)
    assert(xlist.length() <= targs.length())
    check.later(function() {
        let tparams = typ.type_params().list()
        {
            let (i, err) = check.verify(pos, tparams, targs, check.context())
            if err != nil {
                let mutable pos = pos
                if i < xlist.length() {
                    pos = syntax::start_pos(xlist[i])
                }
                check.soft_errorf(pos, INVALID_TYPE_ARG, "%s", err)
            } else {
                check.mono.record_instance(check.pkg, pos, tparams, targs, xlist)
            }
        }
    }).describef(pos, "verify instantiation")
    return inst
}

function (mutable check: &Checker).call_expr(mutable x: &Operand, call: &syntax::CallExpr) -> ExprKind {
    if check.is_x_file() {
        {
            let (kind, ok) = check.try_x_builtin_method_call(x, call)
            if ok {
                return kind
            }
        }
    }
    let mutable inst: &syntax::IndexExpr = nil
    {
        let (iexpr, _) = try_as<&syntax::IndexExpr>(call.fun)
        if iexpr != nil {
            if check.index_expr(x, iexpr) {
                assert(x.mode() == VALUE)
                inst = iexpr
            }
            x.expr = iexpr
            check.record(x)
        } else {
            check.expr_or_type(x, call.fun, true)
        }
    }
    when x.mode() is {
        INVALID_inner => {
            check.use(call.arg_list...)
            x.expr = call
            return STATEMENT
        }
        TYPEXPR => {
            check.non_generic(nil, x)
            if not x.is_valid() {
                return CONVERSION
            }
            let t_1 = x.typ()
            x.invalidate()
            if not check.is_complete(t_1) {
                x.expr = call
                return CONVERSION
            }
            {
                let n = call.arg_list.length()
                when n is {
                    0 => {
                        check.errorf(call, WRONG_ARG_COUNT, "missing argument in conversion to %s", t_1)
                    }
                    1 => {
                        check.expr(new_target(t_1, "conversion"), x, call.arg_list[0])
                        if x.is_valid() {
                            {
                                let (mutable t, _) = try_as<&Interface>(t_1.underlying())
                                if t != nil and not is_type_param(t_1) {
                                    if not t.is_method_set() {
                                        check.errorf(call, MISPLACED_CONSTRAINT_IFACE, "cannot use interface %s in conversion (contains specific type constraints or is comparable)", t_1)
                                        break
                                    }
                                }
                            }
                            if has_dots(call) {
                                check.errorf(call.arg_list[0], BAD_DOT_DOT_DOT_SYNTAX, "invalid use of ... in conversion to %s", t_1)
                                break
                            }
                            check.conversion(x, t_1)
                        }
                    }
                    _ => {
                        check.use(call.arg_list...)
                        check.errorf(call.arg_list[n - 1], WRONG_ARG_COUNT, "too many arguments in conversion to %s", t_1)
                    }
                }
            }
            x.expr = call
            return CONVERSION
        }
        BUILTIN => {
            let id = x.id
            if not check.builtin(x, call, id) {
                x.invalidate()
            }
            x.expr = call
            if x.is_valid() and x.mode() != CONSTANT_ {
                check.environment.has_call_or_recv = true
            }
            return predeclared_funcs[id].kind
        }
    }
    let cxcall = x.mode() == CXFUNC
    let (u, mutable err) = common_under(x.typ(), function(t: Type, u: Type) -> &TypeError {
        {
            let (_, ok) = try_as<&Signature>(u)
            if u != nil and not ok {
                return type_errorf("%s is not a function", t)
            }
        }
        return nil
    })
    if err != nil {
        check.errorf(x, INVALID_CALL, INVALID_OP + "cannot call %s: %s", x, err.format(check))
        x.invalidate()
        x.expr = call
        return STATEMENT
    }
    let mutable sig = assert_as<&Signature>(u)
    let was_generic = sig.type_params().len() > 0
    let mutable xlist: [syntax::Expr] = nil
    let mutable targs: [Type] = nil
    if inst != nil {
        xlist = syntax::unpack_list_expr(inst.index)
        targs = check.type_list(xlist)
        if targs == nil {
            check.use(call.arg_list...)
            x.invalidate()
            x.expr = call
            return STATEMENT
        }
        assert(targs.length() == xlist.length())
        let got = targs.length()
        let want = sig.type_params().len()
        if got > want {
            check.errorf(xlist[want], WRONG_TYPE_ARG_COUNT, "got %d type arguments but want %d", got, want)
            check.use(call.arg_list...)
            x.invalidate()
            x.expr = call
            return STATEMENT
        }
        if got == want and want > 0 {
            check.verify_versionf(inst, go1_18, "function instantiation")
            sig = check.instantiate_signature(inst.pos(), inst, sig, targs, xlist)
            targs = nil
            xlist = nil
        }
    }
    let mutable args: [&Operand] = nil
    let mutable atargs: [[Type]] = nil
    if check.is_x_file() and sig.type_params().len() == 0 and not has_dots(call) and sig.params_field != nil {
        (args, atargs) = check.x_generic_expr_list(call.arg_list, sig)
    } else {
        (args, atargs) = check.generic_expr_list(call.arg_list)
    }
    sig = check.arguments(call, sig, targs, xlist, args, atargs)
    if was_generic and sig.type_params().len() == 0 {
        check.record_type_and_value(call.fun, VALUE, sig, nil)
    }
    when sig.results_field.len() is {
        0 => {
            x.mode_ = NOVALUE
        }
        1 => {
            if cxcall {
                x.mode_ = COMMAERR
            } else {
                x.mode_ = VALUE
            }
            let typ = sig.results_field.vars[0].object.typ
            if not check.is_complete(typ) {
                x.invalidate()
                x.expr = call
                return STATEMENT
            }
            x.typ_ = typ
        }
        _ => {
            x.mode_ = VALUE
            x.typ_ = sig.results_field
        }
    }
    x.expr = call
    check.environment.has_call_or_recv = true
    if x.mode() == VALUE and sig.type_params().len() > 0 and is_parameterized(sig.type_params().list(), x.typ()) {
        x.invalidate()
    }
    return STATEMENT
}

// Checker.expr_list evaluates a list of expressions and returns the corresponding operands.
// A single-element expression list may evaluate to multiple operands.
function (mutable check: &Checker).expr_list(elist: [syntax::Expr]) -> [&Operand] {
    let mutable xlist: [&Operand] = nil
    {
        let n = elist.length()
        if n == 1 {
            (xlist, _) = check.multi_expr(elist[0], false)
        } else if n > 1 {
            xlist = ([&Operand])::with_length(n)
            for (i, e) in elist {
                let mutable x = Operand {}
                check.expr(nil, &x, e)
                xlist[i] = &x
            }
        }
    }
    return xlist
}

// Checker.generic_expr_list is like exprList but result operands may be uninstantiated or partially
// instantiated generic functions (where constraint information is insufficient to infer
// the missing type arguments) for Go 1.21 and later.
// For each non-generic or uninstantiated generic operand, the corresponding targsList and
// elements do not exist (targsList is nil) or the elements are nil.
// For each partially instantiated generic function operand, the corresponding
// targsList elements are the operand's partial type arguments.
function (mutable check: &Checker).generic_expr_list(elist: [syntax::Expr]) -> (mutable res_list: [&Operand], mutable targs_list: [[Type]]) {
    if DEBUG {
        defer function() {
            for (i, x) in res_list {
                if i < targs_list.length() {
                    {
                        let n = targs_list[i].length()
                        if n > 0 {
                            assert(n < (assert_as<&Signature>(x.typ())).type_params().len())
                        }
                    }
                }
            }
        }()
    }
    let mutable infer = true
    let n = elist.length()
    if n > 0 and check.allow_version(go1_21) {
        infer = false
    }
    if n == 1 {
        let e = elist[0]
        let mutable x = Operand {}
        {
            let (inst, _) = try_as<&syntax::IndexExpr>(e)
            if inst != nil and check.index_expr(&x, inst) {
                let targs = check.func_inst(nil, x.pos(), &x, inst, infer)
                if targs != nil {
                    targs_list = [targs]
                    x.expr = inst
                } else {
                    check.record(&x)
                }
                res_list = [&x]
            } else {
                check.raw_expr(nil, &x, e, nil, true)
                check.exclude(&x, (1 << NOVALUE) | (1 << BUILTIN) | (1 << TYPEXPR))
                {
                    let (mutable t, ok) = try_as<&Tuple>(x.typ())
                    if ok and x.is_valid() {
                        res_list = ([&Operand])::with_length(t.len())
                        for (i, v) in t.vars {
                            res_list[i] = &Operand { mode_: VALUE, expr: e, typ_: v.object.typ }
                        }
                    } else {
                        res_list = [&x]
                    }
                }
            }
        }
    } else if n > 1 {
        res_list = ([&Operand])::with_length(n)
        targs_list = ([[Type]])::with_length(n)
        for (i, e) in elist {
            let mutable x = Operand {}
            {
                let (inst, _) = try_as<&syntax::IndexExpr>(e)
                if inst != nil and check.index_expr(&x, inst) {
                    let targs = check.func_inst(nil, x.pos(), &x, inst, infer)
                    if targs != nil {
                        targs_list[i] = targs
                        x.expr = inst
                    } else {
                        check.record(&x)
                    }
                } else {
                    check.generic_expr(&x, e, nil)
                }
            }
            res_list[i] = &x
        }
    }
    return
}

// Checker.arguments type-checks arguments passed to a function call with the given signature.
// The function and its arguments may be generic, and possibly partially instantiated.
// targs and xlist are the function's type arguments (and corresponding expressions).
// args are the function arguments. If an argument args[i] is a partially instantiated
// generic function, atargs[i] are the corresponding type arguments.
// If the callee is variadic, arguments adjusts its signature to match the provided
// arguments. The type parameters and arguments of the callee and all its arguments
// are used together to infer any missing type arguments, and the callee and argument
// functions are instantiated as necessary.
// The result signature is the (possibly adjusted and instantiated) function signature.
// If an error occurred, the result signature is the incoming sig.
function (mutable check: &Checker).arguments(mutable call: &syntax::CallExpr, mutable sig: &Signature, mutable targs: [Type], xlist: [syntax::Expr], args: [&Operand], atargs: [[Type]]) -> &Signature {
    let mutable rsig: &Signature = nil
    rsig = sig
    let nargs = args.length()
    let mutable npars = sig.params_field.len()
    let ddd = has_dots(call)
    let mutable sig_params = sig.params_field
    let mutable adjusted = false
    if sig.variadic_field {
        if ddd {
            if call.arg_list.length() == 1 and nargs > 1 {
                check.errorf(call, INVALID_DOT_DOT_DOT, "cannot use ... with %d-valued %s", nargs, call.arg_list[0])
                return rsig
            }
        } else {
            if nargs >= npars - 1 {
                let mutable vars = ([&Var])::with_length(npars - 1)
                vars.copy_from(sig.params_field.vars)
                let last = sig.params_field.vars[npars - 1]
                let typ = (assert_as<&Slice>(last.object.typ)).elem_field
                while vars.length() < nargs {
                    vars = vars.appending(new_param(last.object.pos_field, last.object.pkg_field, last.object.name_field, typ))
                }
                sig_params = new_tuple(vars...)
                adjusted = true
                npars = nargs
            } else {
                npars -= 1
            }
        }
    } else {
        if ddd {
            check.errorf(call, NON_VARIADIC_DOT_DOT_DOT, "cannot use ... in call to non-variadic %s", call.fun)
            return rsig
        }
    }
    if nargs != npars {
        let mutable at: Poser = call
        let mutable qualifier = "not enough"
        if nargs > npars {
            at = args[npars].expr
            qualifier = "too many"
        } else if nargs > 0 {
            at = args[nargs - 1].expr
        }
        let mutable params: [&Var] = nil
        if sig.params_field != nil {
            params = sig.params_field.vars
        }
        let mutable err = check.new_error(WRONG_ARG_COUNT)
        err.addf(at, "%s arguments in call to %s", qualifier, call.fun)
        err.addf(nopos, "have %s", check.types_summary(operand_types(args), false, ddd))
        err.addf(nopos, "want %s", check.types_summary(var_types(params), sig.variadic_field, false))
        err.report()
        return rsig
    }
    let mutable tparams: [&TypeParam] = nil
    let n = sig.type_params().len()
    if n > 0 {
        if not check.allow_version(go1_18) {
            {
                let (iexpr, _) = try_as<&syntax::IndexExpr>(call.fun)
                if iexpr != nil {
                    check.version_errorf(iexpr, go1_18, "function instantiation")
                } else {
                    check.version_errorf(call, go1_18, "implicit function instantiation")
                }
            }
        }
        let mutable tmp: Type = nil
        (tparams, tmp) = check.rename_t_params(call.pos(), sig.type_params().list(), sig_params)
        sig_params = assert_as<&Tuple>(tmp)
        while targs.length() < tparams.length() {
            targs = targs.appending(nil)
        }
    }
    assert(tparams.length() == targs.length())
    let mutable generic_args: [integer] = nil
    if ENABLE_REVERSE_TYPE_INFERENCE {
        for (i, arg) in args {
            {
                let (mutable asig, _) = try_as<&Signature>(arg.typ())
                if asig != nil and asig.type_params().len() > 0 {
                    asig = clone(asig)
                    let (atparams, tmp) = check.rename_t_params(call.pos(), asig.type_params().list(), asig)
                    asig = assert_as<&Signature>(tmp)
                    asig.tparams = &TypeParamList { tparams: atparams }
                    arg.typ_ = asig
                    tparams = tparams.extend(atparams)
                    if i < atargs.length() {
                        targs = targs.extend(atargs[i])
                    }
                    while targs.length() < tparams.length() {
                        targs = targs.appending(nil)
                    }
                    generic_args = generic_args.appending(i)
                }
            }
        }
    }
    assert(tparams.length() == targs.length())
    _ = generic_args.length() > 0 and check.verify_versionf(args[generic_args[0]], go1_21, "implicitly instantiated function as argument")
    if tparams.length() > 0 {
        let mutable err = check.new_error(CANNOT_INFER_TYPE_ARGS)
        targs = check.infer(call.pos(), tparams, targs, sig_params, args, false, err)
        if targs == nil {
            if not err.empty() {
                check.errorf(err.pos(), CANNOT_INFER_TYPE_ARGS, "in call to %s, %s", call.fun, err.msg())
            }
            return rsig
        }
        if n > 0 {
            rsig = check.instantiate_signature(call.pos(), call.fun, sig, targs[..<n], xlist)
            if adjusted {
                sig_params = assert_as<&Tuple>(check.subst(call.pos(), sig_params, make_subst_map(tparams[..<n], targs[..<n]), nil, check.context()))
            } else {
                sig_params = rsig.params_field
            }
        }
        let mutable j = n
        for i in generic_args {
            let mutable arg = args[i]
            let mutable asig = assert_as<&Signature>(arg.typ())
            let k = j + asig.type_params().len()
            arg.typ_ = check.instantiate_signature(call.pos(), arg.expr, asig, targs[j..<k], nil)
            check.record(arg)
            j = k
        }
    }
    if args.length() > 0 {
        let context = check.sprintf("argument to %s", call.fun)
        for (i, a) in args {
            check.assignment(a, sig_params.vars[i].object.typ, context)
        }
    }
    return rsig
}

let cx_prefixes = ([string; 8]) { "_Ciconst_", "_Cfconst_", "_Csconst_", "_Ctype_", "_Cvar_", "_Cfpvar_fp_", "_Cfunc_", "_Cmacro_" }

function (mutable check: &Checker).selector(mutable x: &Operand, mutable e: &syntax::SelectorExpr, want_type: boolean) {
    let mutable obj: Object = nil
    let mutable index: [integer] = nil
    let mutable indirect: boolean = false
    let mutable sel = e.sel.value
    {
        let (ident, ok) = try_as<&syntax::Name>(e.x)
        if ok {
            let obj = check.environment.lookup(ident.value)
            {
                let (pname, _) = try_as<&PkgName>(obj)
                if pname != nil {
                    assert(pname.object.pkg_field == check.pkg)
                    check.record_use(ident, pname)
                    check.used_pkg_names[pname] = true
                    let mutable pkg = pname.imported_field
                    let mutable exp: Object = nil
                    let mutable func_mode = VALUE
                    if pkg.cx {
                        if sel == "malloc" {
                            sel = "_CMalloc"
                        } else {
                            func_mode = CXFUNC
                        }
                        for prefix in cx_prefixes {
                            exp = check.environment.lookup(prefix + sel)
                            if exp != nil {
                                break
                            }
                        }
                        if exp == nil {
                            if is_valid_name(sel) {
                                check.errorf(e.sel, UNDECLARED_IMPORTED_NAME, "undefined: %s", e as syntax::Expr)
                            }
                            jump error
                        }
                        check.obj_decl(exp)
                    } else {
                        exp = pkg.scope_field.lookup(sel)
                        if exp == nil {
                            if not pkg.fake and is_valid_name(sel) {
                                let exps = pkg.scope_field.lookup_ignoring_case(sel, true)
                                if exps.length() >= 1 {
                                    check.errorf(e.sel, UNDECLARED_IMPORTED_NAME, "undefined: %s (but have %s)", e as syntax::Expr, exps[0].name())
                                } else {
                                    check.errorf(e.sel, UNDECLARED_IMPORTED_NAME, "undefined: %s", e as syntax::Expr)
                                }
                            }
                            jump error
                        }
                        if not exp.exported() {
                            check.errorf(e.sel, UNEXPORTED_NAME, "name %s not exported by package %s", sel, pkg.name_field)
                        }
                    }
                    check.record_use(e.sel, exp)
                    {
                        let exp = exp
                        when exp is type {
                            &Const as exp => {
                                assert(exp.val() != nil)
                                x.mode_ = CONSTANT_
                                x.typ_ = exp.object.typ
                                x.val = exp.val_field
                            }
                            &TypeName as exp => {
                                x.mode_ = TYPEXPR
                                x.typ_ = exp.object.typ
                            }
                            &Var as exp => {
                                x.mode_ = VARIABLE
                                x.typ_ = exp.object.typ
                                if pkg.cx and strings::has_prefix(exp.object.name_field, "_Cvar_") {
                                    x.typ_ = (assert_as<&Pointer>(x.typ())).base
                                }
                            }
                            &Func as exp => {
                                x.mode_ = func_mode
                                x.typ_ = exp.object.typ
                                if pkg.cx and strings::has_prefix(exp.object.name_field, "_Cmacro_") {
                                    x.mode_ = VALUE
                                    x.typ_ = (assert_as<&Signature>(x.typ())).results_field.vars[0].object.typ
                                }
                            }
                            &Builtin as exp => {
                                x.mode_ = BUILTIN
                                x.typ_ = exp.object.typ
                                x.id = exp.id_field
                            }
                            _ => {
                                check.dump("%v: unexpected object %v", at_pos(e.sel), exp)
                                panic("unreachable")
                            }
                        }
                    }
                    x.expr = e
                    return
                }
            }
        }
    }
    check.expr_or_type(x, e.x, false)
    when x.mode() is {
        BUILTIN => {
            check.errorf(e.pos(), UNCALLED_BUILTIN, "invalid use of %s in selector expression", x)
            jump error
        }
        INVALID_inner => {
            jump error
        }
    }
    if not check.is_complete(x.typ()) {
        jump error
    }
    if want_type {
        check.errorf(e.sel, NOT_A_TYPE, "%s is not a type", e as syntax::Expr)
        jump error
    }
    {
        let (p, ok) = try_as<&Pointer>(x.typ().underlying())
        if ok and not check.is_complete(p.base) {
            jump error
        }
    }
    (obj, index, indirect) = lookup_field_or_method_inner(x.typ(), x.mode() == VARIABLE, check.pkg, sel, false)
    if obj == nil {
        if not is_valid(x.typ().underlying()) {
            jump error
        }
        if index != nil {
            check.errorf(e.sel, AMBIGUOUS_SELECTOR, "ambiguous selector %s.%s", x.expr, sel)
            jump error
        }
        if indirect {
            if x.mode() == TYPEXPR {
                check.errorf(e.sel, INVALID_METHOD_EXPR, "invalid method expression %s.%s (needs pointer receiver (*%s).%s)", x.typ(), sel, x.typ(), sel)
            } else {
                check.errorf(e.sel, INVALID_METHOD_EXPR, "cannot call pointer method %s on %s", sel, x.typ())
            }
            jump error
        }
        let mutable why: string = ""
        if is_interface_ptr(x.typ()) {
            why = check.interface_ptr_error(x.typ())
        } else {
            let (alt, _, _) = lookup_field_or_method_inner(x.typ(), x.mode() == VARIABLE, check.pkg, sel, true)
            why = check.lookup_error(x.typ(), sel, alt, false)
        }
        check.errorf(e.sel, MISSING_FIELD_OR_METHOD, "%s.%s undefined (%s)", x.expr, sel, why)
        jump error
    }
    when obj is type {
        &Var as obj => {
            if x.mode() == TYPEXPR {
                check.errorf(e.x, MISSING_FIELD_OR_METHOD, "operand for field selector %s must be value of type %s", sel, x.typ())
                jump error
            }
            check.record_selection(e, FIELD_VAL, x.typ(), obj, index, indirect)
            if x.mode() == VARIABLE or indirect {
                x.mode_ = VARIABLE
            } else {
                x.mode_ = VALUE
            }
            x.typ_ = obj.object.typ
        }
        &Func as obj => {
            check.obj_decl(obj)
            check.add_decl_dep(obj)
            if x.mode() == TYPEXPR {
                check.record_selection(e, METHOD_EXPR, x.typ(), obj, index, indirect)
                let sig = assert_as<&Signature>(obj.object.typ)
                if sig.recv_field == nil {
                    check.error(e, INVALID_DECL_CYCLE, "illegal cycle in method declaration")
                    jump error
                }
                let mutable params: [&Var] = nil
                if sig.params_field != nil {
                    params = sig.params_field.vars
                }
                let mutable name = ""
                if params.length() > 0 and params[0].object.name_field != "" {
                    name = sig.recv_field.object.name_field
                    if name == "" {
                        name = "_"
                    }
                }
                params = ([&Var]) { new_param(sig.recv_field.object.pos_field, sig.recv_field.object.pkg_field, name, x.typ()) }.extend(params)
                x.mode_ = VALUE
                x.typ_ = &Signature {
                    tparams: sig.tparams,
                    recvold: method_expr_sentinel,
                    params_field: new_tuple(params...),
                    results_field: sig.results_field,
                    variadic_field: sig.variadic_field,
                }
            } else {
                check.record_selection(e, METHOD_VAL, x.typ(), obj, index, indirect)
                x.mode_ = VALUE
                let mutable sig = *assert_as<&Signature>(obj.object.typ)
                sig.recvold = sig.recv_field
                sig.recv_field = nil
                x.typ_ = &sig
            }
        }
        _ => {
            panic("unreachable")
        }
    }
    x.expr = e
    return
    label error:
    x.invalidate()
    x.typ_ = typ[INVALID]
    x.expr = e
}

// Checker.use type-checks each argument.
// Useful to make sure expressions are evaluated
// (and variables are "used") in the presence of
// other errors. Arguments may be nil.
// Reports if all arguments evaluated without error.
function (mutable check: &Checker).use(args: [syntax::Expr]...) -> boolean {
    return check.use_n(args, false)
}

// Checker.use_lhs is like use, but doesn't "use" top-level identifiers.
// It should be called instead of use if the arguments are
// expressions on the lhs of an assignment.
function (mutable check: &Checker).use_lhs(args: [syntax::Expr]...) -> boolean {
    return check.use_n(args, true)
}

function (mutable check: &Checker).use_n(args: [syntax::Expr], lhs: boolean) -> boolean {
    let mutable ok = true
    for e in args {
        if not check.use1(e, lhs) {
            ok = false
        }
    }
    return ok
}

function (mutable check: &Checker).use1(e: syntax::Expr, lhs: boolean) -> boolean {
    let mutable x = Operand {}
    x.mode_ = VALUE
    when syntax::unparen(e) is type {
        nil => {
        }
        &syntax::Name as n => {
            if n.value == "_" {
                break
            }
            let mutable v: &Var = nil
            let mutable v_used: boolean = false
            if lhs {
                {
                    let obj = check.environment.lookup(n.value)
                    if obj != nil {
                        {
                            let (w, _) = try_as<&Var>(obj)
                            if w != nil and w.object.pkg_field == check.pkg {
                                v = w
                                v_used = check.used_vars[v]
                            }
                        }
                    }
                }
            }
            check.expr_or_type(&x, n, true)
            if v != nil {
                check.used_vars[v] = v_used
            }
        }
        &syntax::ListExpr as n => {
            return check.use_n(n.elem_list, lhs)
        }
        _ => {
            check.raw_expr(nil, &x, e, nil, true)
        }
    }
    return x.is_valid()
}
