// Copyright 2015 Google Inc. All rights reserved.
// Use of this source code is governed by the Apache 2.0
// license that can be found in the LICENSE file.

module search

import fmt
import reflect
import strings
import sync

// ErrFieldMismatch is returned when a field is to be loaded into a different
// than the one it was stored from, or when a field is missing or unexported in
// the destination struct.
export struct ErrFieldMismatch {
    export field_name: string `json:"FieldName" xml:"FieldName,xdefault"`,
    export reason: string `json:"Reason" xml:"Reason,xdefault"`,
}

export function (e: &ErrFieldMismatch).error() -> string {
    return fmt::sprintf("search: cannot load field %q: %s", e.field_name, e.reason)
}

// ErrFacetMismatch is returned when a facet is to be loaded into a different
// type than the one it was stored from, or when a field is missing or
// unexported in the destination struct. StructType is the type of the struct
// pointed to by the destination argument passed to Iterator.Next.
export struct ErrFacetMismatch {
    export struct_type: reflect::Type `json:"StructType" xml:"StructType,xdefault"`,
    export facet_name: string `json:"FacetName" xml:"FacetName,xdefault"`,
    export reason: string `json:"Reason" xml:"Reason,xdefault"`,
}

export function (e: &ErrFacetMismatch).error() -> string {
    return fmt::sprintf("search: cannot load facet %q into a %q: %s", e.facet_name, e.struct_type, e.reason)
}

// structCodec defines how to convert a given struct to/from a search document.
struct StructCodec {
    by_index: [StructTag],
    field_by_name: {string: integer},
    facet_by_name: {string: integer},
}

// structTag holds a structured version of each struct field's parsed tag.
struct StructTag {
    name: string,
    facet: boolean,
    ignore: boolean,
}

let mutable codecs_mu: sync::RWMutex
let mutable codecs = ({reflect::Type: &StructCodec})::new()

function field_go_name(f: reflect::StructField) -> string {
    let parts = strings::split(f.tag.get("xml"), ",")
    if (parts.length() > 1) and (parts[parts.length() - 1] == "xdefault") {
        return parts[0]
    }
    return f.name
}

function load_codec(t: reflect::Type) -> (&StructCodec, Error) {
    codecs_mu.r_lock()
    let (mutable codec, ok) = codecs[t]
    codecs_mu.r_unlock()
    if ok {
        return (codec, nil)
    }
    codecs_mu.lock()
    defer codecs_mu.unlock()
    {
        let (mutable codec_1, ok_1) = codecs[t]
        if ok_1 {
            return (codec_1, nil)
        }
    }
    codec = &StructCodec { field_by_name: ({string: integer})::new(), facet_by_name: ({string: integer})::new() }
    {
        let (mutable i, i_1) = (0, t.num_field())
        while i < i_1 {
            let f = t.field(i)
            let (mutable name, mutable opts) = (f.tag.get("search"), "")
            {
                let mutable i_2 = strings::index(name, ",")
                if i_2 != -1 {
                    (name, opts) = (name[..<i_2], name[i_2 + 1..])
                }
            }
            let mutable ignore = false
            if name == "-" {
                ignore = true
            } else if name == "" {
                name = field_go_name(f)
            } else if not valid_field_name(name) {
                return (nil, fmt::errorf("search: struct tag has invalid field name: %q", name))
            }
            let facet = opts == "facet"
            codec.by_index = codec.by_index.appending(StructTag { name: name, facet: facet, ignore: ignore })
            if facet {
                codec.facet_by_name[name] = i
            } else {
                codec.field_by_name[name] = i
            }
            i += 1
        }
    }
    codecs[t] = codec
    return (codec, nil)
}

// structFLS adapts a struct to be a FieldLoadSaver.
struct StructFLS {
    v: reflect::Value,
    codec: &StructCodec,
}

export function (s: StructFLS).load(fields: [Field], meta: &DocumentMetadata) -> Error {
    let mutable err: Error = nil
    for field in fields {
        let (i, ok) = s.codec.field_by_name[field.name]
        if not ok {
            err = &ErrFieldMismatch { field_name: field.name, reason: "no such struct field" }
            continue
        }
        let f = s.v.field(i)
        if not f.can_set() {
            err = &ErrFieldMismatch { field_name: field.name, reason: "cannot set struct field" }
            continue
        }
        let v = reflect::value_of(field.value)
        {
            let (ft, vt) = (f.type(), v.type())
            if ft != vt {
                err = &ErrFieldMismatch { field_name: field.name, reason: fmt::sprintf("type mismatch: %v for %v data", ft, vt) }
                continue
            }
        }
        f.set(v)
    }
    if meta == nil {
        return err
    }
    for facet in meta.facets {
        let (i_1, ok_1) = s.codec.facet_by_name[facet.name]
        if not ok_1 {
            if err == nil {
                err = &ErrFacetMismatch { struct_type: s.v.type(), facet_name: facet.name, reason: "no matching field found" }
            }
            continue
        }
        let f_1 = s.v.field(i_1)
        if not f_1.can_set() {
            if err == nil {
                err = &ErrFacetMismatch { struct_type: s.v.type(), facet_name: facet.name, reason: "unable to set unexported field of struct" }
            }
            continue
        }
        let v_1 = reflect::value_of(facet.value)
        {
            let (ft_1, vt_1) = (f_1.type(), v_1.type())
            if ft_1 != vt_1 {
                if err == nil {
                    err = &ErrFacetMismatch { struct_type: s.v.type(), facet_name: facet.name, reason: fmt::sprintf("type mismatch: %v for %d data", ft_1, vt_1) }
                    continue
                }
            }
        }
        f_1.set(v_1)
    }
    return err
}

export function (s: StructFLS).save() -> ([Field], &DocumentMetadata, Error) {
    let mutable fields = ([Field])::with_capacity(s.codec.field_by_name.length())
    let mutable facets: [Facet] = nil
    for (i, tag) in s.codec.by_index {
        if tag.ignore {
            continue
        }
        let f = s.v.field(i)
        if not f.can_set() {
            continue
        }
        if tag.facet {
            facets = facets.appending(Facet { name: tag.name, value: f.interface() })
        } else {
            fields = fields.appending(Field { name: tag.name, value: f.interface() })
        }
    }
    return (fields, &DocumentMetadata { facets: facets }, nil)
}

// newStructFLS returns a FieldLoadSaver for the struct pointer p.
function new_struct_fls(p: any) -> (FieldLoadSaver, Error) {
    let v = reflect::value_of(p)
    if (v.kind() != reflect::PTR) or v.is_nil() or (v.elem().kind() != reflect::STRUCT) {
        return (nil, err_invalid_document_type)
    }
    let (codec, err) = load_codec(v.elem().type())
    if err != nil {
        return (nil, err)
    }
    return (StructFLS { v: v.elem(), codec: codec }, nil)
}

function load_struct_with_meta(dst: any, f: [Field], meta: &DocumentMetadata) -> Error {
    let (x, err) = new_struct_fls(dst)
    if err != nil {
        return err
    }
    return x.load(f, meta)
}

function save_struct_with_meta(src: any) -> ([Field], &DocumentMetadata, Error) {
    let (x, err) = new_struct_fls(src)
    if err != nil {
        return (nil, nil, err)
    }
    return x.save()
}

// LoadStruct loads the fields from f to dst. dst must be a struct pointer.
export function load_struct(dst: any, f: [Field]) -> Error {
    return load_struct_with_meta(dst, f, nil)
}

// SaveStruct returns the fields from src as a slice of Field.
// src must be a struct pointer.
export function save_struct(src: any) -> ([Field], Error) {
    let (f, _, err) = save_struct_with_meta(src)
    return (f, err)
}
