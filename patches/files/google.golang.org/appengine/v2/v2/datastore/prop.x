// Copyright 2011 Google Inc. All rights reserved.
// Use of this source code is governed by the Apache 2.0
// license that can be found in the LICENSE file.

module datastore

import fmt
import reflect
import strings
import sync
import unicode

// Entities with more than this many indexed properties will not be saved.
const MAX_INDEXED_PROPERTIES = 20000

// []byte fields more than 1 megabyte long will not be loaded or saved.
const MAX_BLOB_LEN = 1 << 20

// Property is a name/value pair plus some metadata. A datastore entity's
// contents are loaded and saved as a sequence of Properties. An entity can
// have multiple Properties with the same name, provided that p.Multiple is
// true on all of that entity's Properties with that name.
export struct Property {
    export name: string `json:"Name" xml:"Name,xdefault"`,
    export value: any `json:"Value" xml:"Value,xdefault"`,
    export no_index: boolean `json:"NoIndex" xml:"NoIndex,xdefault"`,
    export multiple: boolean `json:"Multiple" xml:"Multiple,xdefault"`,
}

// An Entity is the value type for a nested struct.
// This type is only used for a Property's Value.
export struct Entity {
    export key: &Key `json:"Key" xml:"Key,xdefault"`,
    export properties: [Property] `json:"Properties" xml:"Properties,xdefault"`,
}

// ByteString is a short byte slice (up to 1500 bytes) that can be indexed.
export type ByteString = [byte]

// PropertyLoadSaver can be converted from and to a slice of Properties.
export interface PropertyLoadSaver {
    function load([Property]) -> Error
    function save() -> ([Property], Error)
}

// PropertyList converts a []Property to implement PropertyLoadSaver.
export type PropertyList = [Property]

let type_of_property_load_saver = reflect::type_of((nil as (&PropertyLoadSaver))).elem()
let type_of_property_list = reflect::type_of((nil as PropertyList))

// Load loads all of the provided properties into l.
// It does not first reset *l to an empty slice.
export function (l: &PropertyList).load(p: [Property]) -> Error {
    *l = (*l).extend(p)
    return nil
}

// Save saves all of l's properties as a slice or Properties.
export function (l: &PropertyList).save() -> ([Property], Error) {
    return (*l, nil)
}

// validPropertyName returns whether name consists of one or more valid Go
// identifiers joined by ".".
function valid_property_name(name: string) -> boolean {
    if name == "" {
        return false
    }
    for s in strings::split(name, ".") {
        if s == "" {
            return false
        }
        let mutable first = true
        for c in s {
            if first {
                first = false
                if (c != '_') and not unicode::is_letter(c) {
                    return false
                }
            } else {
                if (c != '_') and not unicode::is_letter(c) and not unicode::is_digit(c) {
                    return false
                }
            }
        }
    }
    return true
}

// field_go_name recovers the original Go field name. The translator emits a
// synthetic xml tag carrying the Go name for untagged fields, because X
// reflect reports snake_case field names.
function field_go_name(f: reflect::StructField) -> string {
    let parts = strings::split(f.tag.get("xml"), ",")
    if (parts.length() > 1) and (parts[parts.length() - 1] == "xdefault") {
        return parts[0]
    }
    return f.name
}

// structCodec describes how to convert a struct to and from a sequence of
// properties.
struct StructCodec {
    fields: {string: FieldCodec},
    has_slice: boolean,
    key_field: integer,
    complete: boolean,
}

// fieldCodec is a struct field's index and, if that struct field's type is
// itself a struct, that substruct's structCodec.
struct FieldCodec {
    path: [integer],
    no_index: boolean,
    omit_empty: boolean,
    struct_codec: &StructCodec,
}

// structCodecs collects the structCodecs that have already been calculated.
let mutable struct_codecs_mutex: sync::Mutex
let mutable struct_codecs = ({reflect::Type: &StructCodec})::new()

// getStructCodec returns the structCodec for the given struct type.
function get_struct_codec(t: reflect::Type) -> (&StructCodec, Error) {
    struct_codecs_mutex.lock()
    defer struct_codecs_mutex.unlock()
    return get_struct_codec_locked(t)
}

// getStructCodecLocked implements getStructCodec. The structCodecsMutex must
// be held when calling this function.
function get_struct_codec_locked(t: reflect::Type) -> (&StructCodec, Error) {
    let mutable ret: &StructCodec = nil
    let mutable ret_err: Error = nil
    function() {
        let (mutable c, ok) = struct_codecs[t]
        if ok {
            (ret, ret_err) = (c, nil)
            return
        }
        c = &StructCodec { fields: ({string: FieldCodec})::new(), key_field: -1 }
        struct_codecs[t] = c
        defer function() {
            if ret_err != nil {
                struct_codecs.remove(t)
            }
        }()
        {
            let mutable i = 0
            while i < t.num_field() {
                let f = t.field(i)
                if (f.pkg_path != "") and not f.anonymous {
                    i += 1
                    continue
                }
                let tags = strings::split(f.tag.get("datastore"), ",")
                let mutable name = tags[0]
                let mutable opts = ({string: boolean})::new()
                for t_1 in tags[1..] {
                    opts[t_1] = true
                }
                when {
                    (name == "") => {
                        if not f.anonymous {
                            name = field_go_name(f)
                        }
                    }
                    (name == "-") => {
                        i += 1
                        continue
                    }
                    (name == "__key__") => {
                        if f.type != type_of_key_ptr {
                            (ret, ret_err) = (nil, fmt::errorf("datastore: __key__ field on struct %v is not a *datastore.Key", t))
                            return
                        }
                        c.key_field = i
                    }
                    not valid_property_name(name) => {
                        (ret, ret_err) = (nil, fmt::errorf("datastore: struct tag has invalid property name: %q", name))
                        return
                    }
                }
                let (mutable substruct_type, mutable f_is_slice) = ((nil as reflect::Type), false)
                when f.type.kind() is {
                    reflect::STRUCT => {
                        substruct_type = f.type
                    }
                    reflect::SLICE => {
                        if f.type.elem().kind() == reflect::STRUCT {
                            substruct_type = f.type.elem()
                        }
                        f_is_slice = f.type != type_of_byte_slice
                        c.has_slice = c.has_slice or f_is_slice
                    }
                }
                let mutable sub: &StructCodec = nil
                if (substruct_type != nil) and (substruct_type != type_of_time) and (substruct_type != type_of_geo_point) {
                    let mutable err: Error = nil
                    (sub, err) = get_struct_codec_locked(substruct_type)
                    if err != nil {
                        (ret, ret_err) = (nil, err)
                        return
                    }
                    if not sub.complete {
                        (ret, ret_err) = (nil, fmt::errorf("datastore: recursive struct: field %q", field_go_name(f)))
                        return
                    }
                    if f_is_slice and sub.has_slice {
                        (ret, ret_err) = (nil, fmt::errorf("datastore: flattening nested structs leads to a slice of slices: field %q", field_go_name(f)))
                        return
                    }
                    c.has_slice = c.has_slice or sub.has_slice
                    if f.anonymous {
                        for (subname, subfield) in sub.fields {
                            if name != "" {
                                subname = name + "." + subname
                            }
                            {
                                let (_, ok_1) = c.fields[subname]
                                if ok_1 {
                                    (ret, ret_err) = (nil, fmt::errorf("datastore: struct tag has repeated property name: %q", subname))
                                    return
                                }
                            }
                            c.fields[subname] = FieldCodec { path: ([integer]) { i }.extend(subfield.path), no_index: subfield.no_index or opts["noindex"], omit_empty: subfield.omit_empty, struct_codec: subfield.struct_codec }
                        }
                        i += 1
                        continue
                    }
                }
                {
                    let (_, ok_2) = c.fields[name]
                    if ok_2 {
                        (ret, ret_err) = (nil, fmt::errorf("datastore: struct tag has repeated property name: %q", name))
                        return
                    }
                }
                c.fields[name] = FieldCodec { path: ([integer]) { i }, no_index: opts["noindex"], omit_empty: opts["omitempty"], struct_codec: sub }
                i += 1
            }
        }
        c.complete = true
        (ret, ret_err) = (c, nil)
        return
    }()
    return (ret, ret_err)
}

// structPLS adapts a struct to be a PropertyLoadSaver.
struct StructPLS {
    v: reflect::Value,
    codec: &StructCodec,
}

// newStructPLS returns a structPLS, which implements the
// PropertyLoadSaver interface, for the struct pointer p.
function new_struct_pls(p: any) -> (&StructPLS, Error) {
    let mutable v = reflect::value_of(p)
    if (v.kind() != reflect::PTR) or (v.elem().kind() != reflect::STRUCT) {
        return (nil, err_invalid_entity_type)
    }
    v = v.elem()
    let (codec, err) = get_struct_codec(v.type())
    if err != nil {
        return (nil, err)
    }
    return (&StructPLS { v: v, codec: codec }, nil)
}

// LoadStruct loads the properties from p to dst.
// dst must be a struct pointer.
export function load_struct(dst: any, p: [Property]) -> Error {
    let (x, err) = new_struct_pls(dst)
    if err != nil {
        return err
    }
    return x.load(p)
}

// SaveStruct returns the properties from src as a slice of Properties.
// src must be a struct pointer.
export function save_struct(src: any) -> ([Property], Error) {
    let (x, err) = new_struct_pls(src)
    if err != nil {
        return (nil, err)
    }
    return x.save()
}
