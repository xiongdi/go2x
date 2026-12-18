// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module types2

import cmd.compile.internal.syntax
import internal.types.errors as .
import strconv
import unsafe as _

// A Struct represents a struct type.
export struct Struct {
    fields: [&Var],
    tags: [string],
}

//x:linkname new_struct cmd/compile/internal/types2.NewStruct
// NewStruct returns a new struct with the given fields and corresponding field tags.
// If a field with index i has a tag, tags[i] must be that tag, but len(tags) may be
// only as long as required to hold the tag with the largest index i. Consequently,
// if no field has a tag, tags may be nil.
export function new_struct(fields: [&Var], tags: [string]) -> &Struct {
    let fset: Objset = nil
    for f in fields {
        if (f.object.name_field != "_") and (fset.insert(f) != nil) {
            panic("multiple fields with the same name")
        }
    }
    if tags.length() > fields.length() {
        panic("more tags than fields")
    }
    let s = &Struct { fields: fields, tags: tags }
    s.mark_complete()
    return s
}

// NumFields returns the number of fields in the struct (including blank and embedded fields).
export function (s: &Struct).num_fields() -> integer {
    return s.fields.length()
}

// Field returns the i'th field for 0 <= i < NumFields().
export function (s: &Struct).field(i: integer) -> &Var {
    return s.fields[i]
}

// Tag returns the i'th field tag for 0 <= i < NumFields().
export function (s: &Struct).tag(i: integer) -> string {
    if i < s.tags.length() {
        return s.tags[i]
    }
    return ""
}

export function (s: &Struct).underlying() -> Type {
    return s
}

export function (s: &Struct).string() -> string {
    return type_string(s, nil)
}

function (s: &Struct).mark_complete() {
    if s.fields == nil {
        s.fields = ([&Var])::with_length(0)
    }
}

function (check: &Checker).struct_type(styp: &Struct, e: &syntax::StructType) {
    if e.field_list == nil {
        styp.mark_complete()
        return
    }
    let mutable fields: [&Var] = nil
    let mutable tags: [string] = nil
    let fset: Objset = nil
    let mutable typ_inner: Type = nil
    let mutable tag: string = ""
    let add = function(ident: &syntax::Name, embedded: boolean) {
        if (tag != "") and (tags == nil) {
            tags = ([string])::with_length(fields.length())
        }
        if tags != nil {
            tags = tags.appending(tag)
        }
        let pos = ident.pos()
        let name = ident.value
        let fld = new_field(pos, check.pkg, name, typ_inner, embedded)
        fld.object.set_export_flag(ident.export_flag)
        if (name == "_") or check.declare_in_set(&fset, pos, fld) {
            fields = fields.appending(fld)
            check.record_def(ident, fld)
        }
    }
    let add_invalid = function(ident_inner: &syntax::Name) {
        typ_inner = typ[INVALID]
        tag = ""
        add(ident_inner, true)
    }
    let mutable prev: syntax::Expr = nil
    for (i, f) in e.field_list {
        if (i == 0) or (f.type != prev) {
            typ_inner = check.var_type(f.type)
            prev = f.type
        }
        tag = ""
        if i < e.tag_list.length() {
            tag = check.tag(e.tag_list[i])
        }
        if f.name != nil {
            add(f.name, false)
        } else {
            let pos_inner = syntax::start_pos(f.type)
            let mutable name_inner = embedded_field_ident(f.type)
            if name_inner == nil {
                check.errorf(pos_inner, INVALID_SYNTAX_TREE, "invalid embedded field type %s", f.type)
                name_inner = syntax::new_name(pos_inner, "_")
                add_invalid(name_inner)
                continue
            }
            add(name_inner, true)
            let embedded_typ = typ_inner
            let embedded_pos = pos_inner
            check.later(function() {
                let (t, is_ptr) = deref(embedded_typ)
                when t.underlying() is type {
                    &Basic as u => {
                        if not is_valid(t) {
                            return
                        }
                        if u.kind_field == UNSAFE_POINTER {
                            check.error(embedded_pos, INVALID_PTR_EMBED, "embedded field type cannot be unsafe.Pointer")
                        }
                    }
                    &Pointer => {
                        check.error(embedded_pos, INVALID_PTR_EMBED, "embedded field type cannot be a pointer")
                    }
                    &Interface => {
                        if is_type_param(t) {
                            check.error(embedded_pos, MISPLACED_TYPE_PARAM, "embedded field type cannot be a (pointer to a) type parameter")
                            break
                        }
                        if is_ptr {
                            check.error(embedded_pos, INVALID_PTR_EMBED, "embedded field type cannot be a pointer to an interface")
                        }
                    }
                }
            }).describef(embedded_pos, "check embedded type %s", embedded_typ)
        }
    }
    styp.fields = fields
    styp.tags = tags
    styp.mark_complete()
}

//x:linkname embedded_field_ident cmd/compile/internal/types2.embeddedFieldIdent
function embedded_field_ident(e: syntax::Expr) -> &syntax::Name {
    when e is type {
        &syntax::Name as e_inner => {
            return e_inner
        }
        &syntax::Operation as e_inner => {
            {
                let base = ptr_base(e_inner)
                if base != nil {
                    {
                        let (op, _) = try_as<&syntax::Operation>(base)
                        if (op == nil) or (ptr_base(op) == nil) {
                            return embedded_field_ident(e_inner.x)
                        }
                    }
                }
            }
        }
        &syntax::SelectorExpr as e_inner => {
            return e_inner.sel
        }
        &syntax::IndexExpr as e_inner => {
            return embedded_field_ident(e_inner.x)
        }
    }
    return nil
}

function (check: &Checker).declare_in_set(oset: &Objset, pos: syntax::Pos, obj: Object) -> boolean {
    {
        let alt = oset.insert(obj)
        if alt != nil {
            let err = check.new_error(DUPLICATE_DECL)
            err.addf(pos, "%s redeclared", obj.name())
            err.add_alt_decl(alt)
            err.report()
            return false
        }
    }
    return true
}

function (check: &Checker).tag(t: &syntax::BasicLit) -> string {
    if (t != nil) and not t.bad {
        if t.kind == syntax::STRING_LIT {
            {
                let (val, err) = strconv::unquote(t.value)
                if err == nil {
                    return val
                }
            }
        }
        check.errorf(t, INVALID_SYNTAX_TREE, "incorrect tag syntax: %q", t.value)
    }
    return ""
}

//x:linkname ptr_base cmd/compile/internal/types2.ptrBase
function ptr_base(x: &syntax::Operation) -> syntax::Expr {
    if (x.op == syntax::MUL) and (x.y == nil) {
        return x.x
    }
    return nil
}
