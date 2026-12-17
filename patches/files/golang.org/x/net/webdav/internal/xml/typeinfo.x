// Copyright 2011 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module xml

import fmt
import reflect
import strings
import sync

// typeInfo holds details for the xml representation of a type.
struct TypeInfo {
    xmlname: &FieldInfo,
    fields: [FieldInfo],
}

// fieldInfo holds details for the xml representation of a single field.
struct FieldInfo {
    idx: [integer],
    name: string,
    xmlns: string,
    flags: FieldFlags,
    parents: [string],
}

type FieldFlags = integer

const F_ELEMENT: FieldFlags = 1 << 0
const F_ATTR: FieldFlags = 1 << 1
const F_CHAR_DATA: FieldFlags = 1 << 2
const F_INNER_XML: FieldFlags = 1 << 3
const F_COMMENT: FieldFlags = 1 << 4
const F_ANY: FieldFlags = 1 << 5
const F_OMIT_EMPTY: FieldFlags = 1 << 6
const F_MODE = F_ELEMENT | F_ATTR | F_CHAR_DATA | F_INNER_XML | F_COMMENT | F_ANY

let mutable tinfo_map = ({reflect::Type: &TypeInfo})::new()

let mutable tinfo_lock: sync::RWMutex

let name_type = reflect::type_for<Name>()

// original_field_name recovers the Go field name for an X snake_case struct
// field. encoding/xml uses the original Go field name when no xml tag name is
// present (and in tag path error messages), while X reflect exposes the
// translated X field name.
function original_field_name(name: string, tag: reflect::StructTag) -> string {
    let jtag = tag.get("json")
    let comma = strings::index(jtag, ",")
    let mutable jname = jtag
    if comma >= 0 {
        jname = jtag[..<comma]
    }
    let parts = strings::split(name, "_")
    let mutable b = strings::Builder {}
    for p in parts {
        if p.length() == 0 {
            continue
        }
        b.write_string(strings::to_upper(p[..<1]))
        b.write_string(p[1..])
    }
    let reconstructed = b.string()
    if jname != "" and jname != "-" and jname != strings::to_lower(jname) {
        let mutable base = name
        let last_us = strings::last_index(name, "_")
        if last_us >= 0 {
            let suffix = name[last_us + 1..]
            let mutable digits = suffix != ""
            for ch in suffix as [byte] {
                if (ch < 48) or (ch > 57) {
                    digits = false
                }
            }
            if digits {
                base = name[..<last_us]
            } else if suffix == "field" and strings::has_suffix(name, "_field") {
                base = strings::trim_suffix(name, "_field")
            }
        }
        if (strings::to_lower(jname) == strings::to_lower(name)) or (strings::to_lower(jname) == strings::to_lower(base)) {
            return jname
        }
    }
    return reconstructed
}

function display_xml_tag(tag: reflect::StructTag) -> string {
    let raw = tag.get("xml")
    if strings::has_suffix(raw, ",xdefault") {
        return ""
    }
    return raw
}

// getTypeInfo returns the typeInfo structure with details necessary
// for marshalling and unmarshalling typ.
function get_type_info(typ: reflect::Type) -> (&TypeInfo, Error) {
    tinfo_lock.r_lock()
    let (mutable tinfo, ok) = tinfo_map[typ]
    tinfo_lock.r_unlock()
    if ok {
        return (tinfo, nil)
    }
    tinfo = &TypeInfo {}
    if (typ.kind() == reflect::STRUCT) and (typ != name_type) {
        let n = typ.num_field()
        {
            let mutable i = 0
            while i < n {
                let f = typ.field(i)
                if (f.pkg_path != "") or (f.tag.get("xml") == "-") {
                    i += 1
                    continue
                }
                if f.anonymous {
                    let mutable t = f.type
                    if t.kind() == reflect::PTR {
                        t = t.elem()
                    }
                    if t.kind() == reflect::STRUCT {
                        let (inner, err) = get_type_info(t)
                        if err != nil {
                            return (nil, err)
                        }
                        if tinfo.xmlname == nil {
                            tinfo.xmlname = inner.xmlname
                        }
                        for finfo in inner.fields {
                            finfo.idx = ([integer]) { i }.extend(finfo.idx)
                            {
                                let err_1 = add_field_info(typ, tinfo, &finfo)
                                if err_1 != nil {
                                    return (nil, err_1)
                                }
                            }
                        }
                        i += 1
                        continue
                    }
                }
                let (mutable finfo_1, err_2) = struct_field_info(typ, &f)
                if err_2 != nil {
                    return (nil, err_2)
                }
                if f.name == "xml_name" {
                    tinfo.xmlname = finfo_1
                    i += 1
                    continue
                }
                {
                    let err_3 = add_field_info(typ, tinfo, finfo_1)
                    if err_3 != nil {
                        return (nil, err_3)
                    }
                }
                i += 1
            }
        }
    }
    tinfo_lock.lock()
    tinfo_map[typ] = tinfo
    tinfo_lock.unlock()
    return (tinfo, nil)
}

// structFieldInfo builds and returns a fieldInfo for f.
function struct_field_info(typ: reflect::Type, f: &reflect::StructField) -> (&FieldInfo, Error) {
    let mutable finfo = &FieldInfo { idx: f.index }
    let raw_xml_tag = f.tag.get("xml")
    let is_default = strings::has_suffix(raw_xml_tag, ",xdefault")
    let mutable tag = raw_xml_tag
    {
        let i = strings::index(tag, " ")
        if i >= 0 {
            (finfo.xmlns, tag) = (tag[..<i], tag[i + 1..])
        }
    }
    let tokens = strings::split(tag, ",")
    if tokens.length() == 1 {
        finfo.flags = F_ELEMENT
    } else {
        tag = tokens[0]
        for flag in tokens[1..] {
            when flag is {
                "attr" => {
                    finfo.flags |= F_ATTR
                }
                "chardata" => {
                    finfo.flags |= F_CHAR_DATA
                }
                "innerxml" => {
                    finfo.flags |= F_INNER_XML
                }
                "comment" => {
                    finfo.flags |= F_COMMENT
                }
                "any" => {
                    finfo.flags |= F_ANY
                }
                "omitempty" => {
                    finfo.flags |= F_OMIT_EMPTY
                }
            }
        }
        let mutable valid = true
        {
            let mode = finfo.flags & F_MODE
            when mode is {
                0 => {
                    finfo.flags |= F_ELEMENT
                }
                F_ATTR | F_CHAR_DATA | F_INNER_XML | F_COMMENT | F_ANY => {
                    if (f.name == "xml_name") or ((tag != "") and (mode != F_ATTR)) {
                        valid = false
                    }
                }
                _ => {
                    valid = false
                }
            }
        }
        if (finfo.flags & F_MODE) == F_ANY {
            finfo.flags |= F_ELEMENT
        }
        if ((finfo.flags & F_OMIT_EMPTY) != 0) and ((finfo.flags & (F_ELEMENT | F_ATTR)) == 0) {
            valid = false
        }
        if not valid {
            return (nil, fmt::errorf("xml: invalid tag in field %s of type %s: %q", original_field_name(f.name, f.tag), typ, f.tag.get("xml")))
        }
    }
    if (finfo.xmlns != "") and (tag == "") {
        return (nil, fmt::errorf("xml: namespace without name in field %s of type %s: %q", original_field_name(f.name, f.tag), typ, f.tag.get("xml")))
    }
    if f.name == "xml_name" {
        finfo.name = tag
        return (finfo, nil)
    }
    if is_default {
        let xmlname = lookup_xml_name(f.type)
        if xmlname != nil {
            (finfo.xmlns, finfo.name) = (xmlname.xmlns, xmlname.name)
        } else {
            finfo.name = tag
        }
        return (finfo, nil)
    }
    if tag == "" {
        {
            let xmlname = lookup_xml_name(f.type)
            if xmlname != nil {
                (finfo.xmlns, finfo.name) = (xmlname.xmlns, xmlname.name)
            } else {
                finfo.name = original_field_name(f.name, f.tag)
            }
        }
        return (finfo, nil)
    }
    if (finfo.xmlns == "") and ((finfo.flags & F_ATTR) == 0) {
        {
            let xmlname_1 = lookup_xml_name(typ)
            if xmlname_1 != nil {
                finfo.xmlns = xmlname_1.xmlns
            }
        }
    }
    let mutable parents = strings::split(tag, ">")
    if parents[0] == "" {
        parents[0] = original_field_name(f.name, f.tag)
    }
    if parents[parents.length() - 1] == "" {
        return (nil, fmt::errorf("xml: trailing '>' in field %s of type %s", original_field_name(f.name, f.tag), typ))
    }
    finfo.name = parents[parents.length() - 1]
    if parents.length() > 1 {
        if (finfo.flags & F_ELEMENT) == 0 {
            return (nil, fmt::errorf("xml: %s chain not valid with %s flag", tag, strings::join(tokens[1..], ",")))
        }
        finfo.parents = parents[..<parents.length() - 1]
    }
    if (finfo.flags & F_ELEMENT) != 0 {
        let ftyp = f.type
        let xmlname_2 = lookup_xml_name(ftyp)
        if (xmlname_2 != nil) and (xmlname_2.name != finfo.name) {
            return (nil, fmt::errorf("xml: name %q in tag of %s.%s conflicts with name %q in %s.XMLName", finfo.name, typ, original_field_name(f.name, f.tag), xmlname_2.name, ftyp))
        }
    }
    return (finfo, nil)
}

// lookupXMLName returns the fieldInfo for typ's XMLName field
// in case it exists and has a valid xml field tag, otherwise
// it returns nil.
function lookup_xml_name(mutable typ: reflect::Type) -> &FieldInfo {
    while typ.kind() == reflect::PTR {
        typ = typ.elem()
    }
    if typ.kind() != reflect::STRUCT {
        return nil
    }
    {
        let (mutable i, n) = (0, typ.num_field())
        while i < n {
            let f = typ.field(i)
            if f.name != "xml_name" {
                i += 1
                continue
            }
            let (finfo, err) = struct_field_info(typ, &f)
            if (finfo.name != "") and (err == nil) {
                return finfo
            }
            break
            i += 1
        }
    }
    return nil
}

// addFieldInfo adds finfo to tinfo.fields if there are no
// conflicts, or if conflicts arise from previous fields that were
// obtained from deeper embedded structures than finfo. In the latter
// case, the conflicting entries are dropped.
// A conflict occurs when the path (parent + name) to a field is
// itself a prefix of another path, or when two paths match exactly.
// It is okay for field paths to share a common, shorter prefix.
function add_field_info(typ: reflect::Type, mutable tinfo: &TypeInfo, newf: &FieldInfo) -> Error {
    let mutable conflicts: [integer] = nil
    label 'loop_:
    for i in 0..<tinfo.fields.length() {
        let oldf = &tinfo.fields[i]
        if (oldf.flags & F_MODE) != (newf.flags & F_MODE) {
            continue
        }
        if (oldf.xmlns != "") and (newf.xmlns != "") and (oldf.xmlns != newf.xmlns) {
            continue
        }
        let minl = min(newf.parents.length(), oldf.parents.length())
        {
            let mutable p = 0
            while p < minl {
                if oldf.parents[p] != newf.parents[p] {
                    continue 'loop_
                }
                p += 1
            }
        }
        if oldf.parents.length() > newf.parents.length() {
            if oldf.parents[newf.parents.length()] == newf.name {
                conflicts = conflicts.appending(i)
            }
        } else if oldf.parents.length() < newf.parents.length() {
            if newf.parents[oldf.parents.length()] == oldf.name {
                conflicts = conflicts.appending(i)
            }
        } else {
            if newf.name == oldf.name {
                conflicts = conflicts.appending(i)
            }
        }
    }
    if conflicts == nil {
        tinfo.fields = tinfo.fields.appending(*newf)
        return nil
    }
    for i_1 in conflicts {
        if tinfo.fields[i_1].idx.length() < newf.idx.length() {
            return nil
        }
    }
    for i_2 in conflicts {
        let oldf_1 = &tinfo.fields[i_2]
        if oldf_1.idx.length() == newf.idx.length() {
            let f1 = typ.field_by_index(oldf_1.idx)
            let f2 = typ.field_by_index(newf.idx)
            return &TagPathError { struct: typ, field1: original_field_name(f1.name, f1.tag), tag1: display_xml_tag(f1.tag), field2: original_field_name(f2.name, f2.tag), tag2: display_xml_tag(f2.tag) }
        }
    }
    {
        let mutable c = conflicts.length() - 1
        while c >= 0 {
            let i_3 = conflicts[c]
            tinfo.fields[i_3..].copy_from(tinfo.fields[i_3 + 1..])
            tinfo.fields = tinfo.fields[..<tinfo.fields.length() - 1]
            c -= 1
        }
    }
    tinfo.fields = tinfo.fields.appending(*newf)
    return nil
}

// A TagPathError represents an error in the unmarshalling process
// caused by the use of field tags with conflicting paths.
export struct TagPathError {
    export struct: reflect::Type `json:"Struct"`,
    export field1: string `json:"Field1"`,
    export tag1: string `json:"Tag1"`,
    export field2: string `json:"Field2"`,
    export tag2: string `json:"Tag2"`,
}

export function (e: &TagPathError).error() -> string {
    return fmt::sprintf("%s field %q with tag %q conflicts with field %q with tag %q", e.struct, e.field1, e.tag1, e.field2, e.tag2)
}

// value returns v's field value corresponding to finfo.
// It's equivalent to v.FieldByIndex(finfo.idx), but initializes
// and dereferences pointers as necessary.
function (finfo: &FieldInfo).value(mutable v: reflect::Value) -> reflect::Value {
    for (i, x) in finfo.idx {
        if i > 0 {
            let t = v.type()
            if (t.kind() == reflect::PTR) and (t.elem().kind() == reflect::STRUCT) {
                if v.is_nil() {
                    v.set(reflect::new(v.type().elem()))
                }
                v = v.elem()
            }
        }
        v = v.field(x)
    }
    return v
}
