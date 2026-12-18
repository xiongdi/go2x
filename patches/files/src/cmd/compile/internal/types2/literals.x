// Copyright 2024 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
// This file implements typechecking of literals.

// X 0.0.3 — src/cmd/compile/internal/types2/literals.x
module types2

import cmd.compile.internal.syntax
import internal.types.errors as .
import strings

// Checker.lang_compat reports an error if the representation of a numeric
// literal is not compatible with the current language version.
function (mutable check: &Checker).lang_compat(lit: &syntax::BasicLit) {
    let s = lit.value
    if s.length() <= 2 or check.allow_version(go1_13) {
        return
    }
    if strings::contains(s, "_") {
        check.version_errorf(lit, go1_13, "underscore in numeric literal")
        return
    }
    if s[0] != '0' {
        return
    }
    let radix = s[1]
    if radix == 'b' or radix == 'B' {
        check.version_errorf(lit, go1_13, "binary literal")
        return
    }
    if radix == 'o' or radix == 'O' {
        check.version_errorf(lit, go1_13, "0o/0O-style octal literal")
        return
    }
    if lit.kind != syntax::INT_LIT and (radix == 'x' or radix == 'X') {
        check.version_errorf(lit, go1_13, "hexadecimal floating-point literal")
    }
}

function (mutable check: &Checker).basic_lit(mutable x: &Operand, e: &syntax::BasicLit) {
    when e.kind is {
        syntax::INT_LIT, syntax::FLOAT_LIT, syntax::IMAG_LIT => {
            check.lang_compat(e)
            // The max. mantissa precision for untyped numeric values
            // is 512 bits, or 4048 bits for each of the two integer
            // parts of a fraction for floating-point numbers that are
            // represented accurately in the go/constant package.
            // Constant literals that are longer than this many bits
            // are not meaningful; and excessively long constants may
            // consume a lot of space and time for a useless conversion.
            // Cap constant length with a generous upper limit that also
            // allows for separators between all digits.
            const LIMIT = 10000
            if e.value.length() > LIMIT {
                check.errorf(e, INVALID_CONST_VAL, "excessively long constant: %s... (%d chars)", e.value[..<10], e.value.length())
                x.invalidate()
                return
            }
        }
    }
    x.set_const(e.kind, e.value)
    if not x.is_valid() {
        check.errorf(e, INVALID_CONST_VAL, "malformed constant: %s", e.value)
        x.invalidate()
        return
    }
    x.expr = e
    check.overflow(x, op_pos(x.expr))
}

function (mutable check: &Checker).func_lit(mutable x: &Operand, mutable e: &syntax::FuncLit) {
    {
        let (mutable sig, ok) = try_as<&Signature>(check.typ(e.type))
        if ok {
            sig.scope.pos = e.pos()
            sig.scope.end = end_pos(e)
            if not check.conf.ignore_func_bodies and e.body != nil {
                let decl = check.environment.decl
                let iota = check.environment.iota
                check.later(function() {
                    check.func_body(decl, "<function literal>", sig, e.body, iota)
                }).describef(e, "func literal")
            }
            x.mode_ = VALUE
            x.typ_ = sig
        } else {
            check.errorf(e, INVALID_SYNTAX_TREE, "invalid function literal %v", e)
            x.invalidate()
        }
    }
}

function (mutable check: &Checker).composite_lit(mutable x: &Operand, e: &syntax::CompositeLit, hint: Type) {
    let mutable typ_1: Type = nil
    let mutable base: Type = nil
    let mutable is_elem: boolean = false
    when {
        e.type != nil => {
            {
                let (atyp, _) = try_as<&syntax::ArrayType>(e.type)
                if atyp != nil and isddd_array(atyp) {
                    typ_1 = &Array { len_field: -1, elem_field: check.var_type(atyp.elem) }
                    base = typ_1
                    break
                }
            }
            typ_1 = check.typ(e.type)
            base = typ_1
        }
        hint != nil => {
            typ_1 = hint
            base = typ_1
            let (u, _) = common_under(base, nil)
            {
                let (b, ok) = deref(u)
                if ok {
                    base = b
                }
            }
            is_elem = true
        }
        _ => {
            if check.is_x_file() and e.elem_list.length() > 0 {
                {
                    let inferred = check.infer_x_composite_lit_type(e)
                    if inferred != nil {
                        typ_1 = inferred
                        base = typ_1
                        break
                    }
                }
            }
            check.error(e, UNTYPED_LIT, "missing type in composite literal")
            typ_1 = typ[INVALID]
            base = typ_1
        }
    }
    if not check.is_complete(base) {
        x.invalidate()
        return
    }
    {
        let (u, _) = common_under(base, nil)
        let utyp = u
        when utyp is type {
            &Struct as utyp => {
                if e.elem_list.length() == 0 {
                    break
                }
                let fields = utyp.fields
                {
                    let (_, ok) = try_as<&syntax::KeyValueExpr>(e.elem_list[0])
                    if ok {
                        let visited = Trie<&Var>::new()
                        for e in e.elem_list {
                            let (kv, _) = try_as<&syntax::KeyValueExpr>(e)
                            if kv == nil {
                                check.error(e, MIXED_STRUCT_LIT, "mixture of field:value and value elements in struct literal")
                                continue
                            }
                            let (key, _) = try_as<&syntax::Name>(kv.key)
                            let mutable fld_hint: Type = nil
                            if check.is_x_file() and key != nil {
                                {
                                    let (lit, ok) = try_as<&syntax::CompositeLit>(syntax::unparen(kv.value))
                                    if ok and lit.type == nil {
                                        {
                                            let (obj, _, _) = lookup_field_or_method_inner(utyp, false, check.pkg, key.value, false)
                                            if obj != nil {
                                                {
                                                    let (fv, _) = try_as<&Var>(obj)
                                                    if fv != nil {
                                                        fld_hint = fv.object.typ
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            if fld_hint != nil {
                                check.raw_expr(check.new_x_target(fld_hint, key.value), x, kv.value, fld_hint, true)
                                check.exclude(x, (1 << NOVALUE) | (1 << BUILTIN) | (1 << TYPEXPR))
                                check.single_value(x)
                            } else {
                                check.generic_expr(x, kv.value, nil)
                            }
                            if key == nil {
                                check.errorf(kv, INVALID_LIT_FIELD, "invalid field name %s in struct literal", kv.key)
                                continue
                            }
                            let (obj, index, indirect) = lookup_field_or_method_inner(utyp, false, check.pkg, key.value, false)
                            if obj == nil {
                                let (alt, _, _) = lookup_field_or_method_inner(utyp, false, check.pkg, key.value, true)
                                let msg = check.lookup_error(base, key.value, alt, true)
                                check.error(kv.key, MISSING_LIT_FIELD, msg)
                                continue
                            }
                            let (fld, _) = try_as<&Var>(obj)
                            if fld == nil {
                                check.errorf(kv.key, MISSING_LIT_FIELD, "%s is not a field", kv.key)
                                continue
                            }
                            if index.length() > 1 and not check.verify_versionf(kv.key, go1_27, "use of promoted field %s in struct literal of type %s", field_path(utyp, index), base) {
                                continue
                            }
                            if indirect {
                                check.errorf(kv.key, INVALID_LIT_FIELD, "invalid implicit pointer indirection to reach %s", kv.key)
                                continue
                            }
                            check.record_use(key, fld)
                            let etyp = fld.object.typ
                            check.assignment(x, etyp, "struct literal")
                            {
                                let (alt, n) = visited.insert(index, fld)
                                if n != 0 {
                                    if fld == alt {
                                        check.errorf(kv, DUPLICATE_LIT_FIELD, "duplicate field name %s in struct literal", fld.object.name_field)
                                    } else if n < index.length() {
                                        check.errorf(kv, DUPLICATE_LIT_FIELD, "cannot specify promoted field %s and enclosing embedded field %s", fld.object.name_field, alt.object.name_field)
                                    } else {
                                        check.errorf(kv, DUPLICATE_LIT_FIELD, "cannot specify embedded field %s and enclosed promoted field %s", fld.object.name_field, alt.object.name_field)
                                    }
                                }
                            }
                        }
                    } else {
                        for (i, e) in e.elem_list {
                            {
                                let (kv, _) = try_as<&syntax::KeyValueExpr>(e)
                                if kv != nil {
                                    check.error(kv, MIXED_STRUCT_LIT, "mixture of field:value and value elements in struct literal")
                                    continue
                                }
                            }
                            let mutable pos_hint: Type = nil
                            if check.is_x_file() and i < fields.length() {
                                {
                                    let (lit, ok) = try_as<&syntax::CompositeLit>(syntax::unparen(e))
                                    if ok and lit.type == nil {
                                        pos_hint = fields[i].object.typ
                                    }
                                }
                            }
                            if pos_hint != nil {
                                check.raw_expr(check.new_x_target(pos_hint, fields[i].object.name_field), x, e, pos_hint, true)
                                check.exclude(x, (1 << NOVALUE) | (1 << BUILTIN) | (1 << TYPEXPR))
                                check.single_value(x)
                            } else {
                                check.generic_expr(x, e, nil)
                            }
                            if i >= fields.length() {
                                check.errorf(x, INVALID_STRUCT_LIT, "too many values in struct literal of type %s", base)
                                break
                            }
                            let mutable fld = fields[i]
                            if not fld.object.exported() and fld.object.pkg_field != check.pkg {
                                check.errorf(x, UNEXPORTED_LIT_FIELD, "implicit assignment to unexported field %s in struct literal of type %s", fld.object.name_field, base)
                                continue
                            }
                            let etyp = fld.object.typ
                            check.assignment(x, etyp, "struct literal")
                        }
                        if e.elem_list.length() < fields.length() {
                            let mutable hint: string = ""
                            for fld in fields {
                                if not fld.object.exported() and fld.object.pkg_field != check.pkg {
                                    hint = " (type has unexported fields - use key:value pairs)"
                                    break
                                }
                            }
                            check.errorf(in_node(e, e.rbrace), INVALID_STRUCT_LIT, "too few values in struct literal of type %s%s", base, hint)
                        }
                    }
                }
            }
            &Array as utyp => {
                let n = check.indexed_elts(e.elem_list, utyp.elem_field, utyp.len_field)
                if utyp.len_field < 0 {
                    utyp.len_field = n
                    if e.type != nil {
                        check.record_type_and_value(e.type, TYPEXPR, utyp, nil)
                    }
                }
            }
            &Slice as utyp => {
                check.indexed_elts(e.elem_list, utyp.elem_field, -1)
            }
            &Map as utyp => {
                let key_is_interface = is_non_type_param_interface(utyp.key_field)
                let mutable visited = ({any: [Type]})::with_capacity(e.elem_list.length())
                for e in e.elem_list {
                    let (kv, _) = try_as<&syntax::KeyValueExpr>(e)
                    if kv == nil {
                        check.error(e, MISSING_LIT_KEY, "missing key in map literal")
                        continue
                    }
                    check.generic_expr(x, kv.key, utyp.key_field)
                    check.assignment(x, utyp.key_field, "map literal")
                    if not x.is_valid() {
                        continue
                    }
                    if x.mode() == CONSTANT_ {
                        let mutable duplicate = false
                        let xkey = key_val(x.val)
                        if key_is_interface {
                            for vtyp in visited[xkey] {
                                if identical(vtyp, x.typ()) {
                                    duplicate = true
                                    break
                                }
                            }
                            visited[xkey] = visited[xkey].appending(x.typ())
                        } else {
                            (_, duplicate) = visited[xkey]
                            visited[xkey] = nil
                        }
                        if duplicate {
                            check.errorf(x, DUPLICATE_LIT_KEY, "duplicate key %s in map literal", x.val)
                            continue
                        }
                    }
                    check.generic_expr(x, kv.value, utyp.elem_field)
                    check.assignment(x, utyp.elem_field, "map literal")
                }
            }
            _ => {
                for e in e.elem_list {
                    {
                        let (kv, _) = try_as<&syntax::KeyValueExpr>(e)
                        if kv != nil {
                            e = kv.value
                        }
                    }
                    check.use(e)
                }
                if is_valid(utyp) {
                    let mutable qualifier: string = ""
                    if is_elem {
                        qualifier = " element"
                    }
                    let mutable cause: string = ""
                    if utyp == nil {
                        cause = " (no common underlying type)"
                    }
                    check.errorf(e, INVALID_LIT, "invalid composite literal%s type %s%s", qualifier, typ_1, cause)
                    x.invalidate()
                    return
                }
            }
        }
    }
    x.mode_ = VALUE
    x.typ_ = typ_1
}

// Checker.indexed_elts checks the elements (elts) of an array or slice composite literal
// against the literal's element type (typ), and the element indices against
// the literal length if known (length >= 0). It returns the length of the
// literal (maximum index value + 1).
function (mutable check: &Checker).indexed_elts(elts: [syntax::Expr], typ: Type, length: int64) -> int64 {
    let mutable visited = ({int64: boolean})::with_capacity(elts.length())
    let mutable index: int64 = 0
    let mutable max: int64 = 0
    for e in elts {
        let mutable valid_index = false
        let mutable eval = e
        {
            let (kv, _) = try_as<&syntax::KeyValueExpr>(e)
            if kv != nil {
                {
                    let (typ, i) = check.index(kv.key, length)
                    if is_valid(typ) {
                        if i >= 0 {
                            index = i
                            valid_index = true
                        } else {
                            check.errorf(e, INVALID_LIT_INDEX, "index %s must be integer constant", kv.key)
                        }
                    }
                }
                eval = kv.value
            } else if length >= 0 and index >= length {
                check.errorf(e, OVERSIZE_ARRAY_LIT, "index %d is out of bounds (>= %d)", index, length)
            } else {
                valid_index = true
            }
        }
        if valid_index {
            if visited[index] {
                check.errorf(e, DUPLICATE_LIT_KEY, "duplicate index %d in array or slice literal", index)
            }
            visited[index] = true
        }
        index += 1
        if index > max {
            max = index
        }
        let mutable x = Operand {}
        check.generic_expr(&x, eval, typ)
        check.assignment(&x, typ, "array or slice literal")
    }
    return max
}
