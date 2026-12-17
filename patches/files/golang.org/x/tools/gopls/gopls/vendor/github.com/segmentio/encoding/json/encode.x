module json

import encoding
import fmt
import math
import reflect
import sort
import strconv
import sync
import time
import unicode.utf8
import unsafe
import "github.com/segmentio/asm/base64"

const HEX = "0123456789abcdef"

function (e: Encoder_1).encode_null(b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    return (b.extend("null"), nil)
}

function (e: Encoder_1).encode_bool(b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    if *(p as (&boolean)) {
        return (b.extend("true"), nil)
    }
    return (b.extend("false"), nil)
}

function (e: Encoder_1).encode_int(b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    return (append_int(b, ((*(p as (&integer))) as int64)), nil)
}

function (e: Encoder_1).encode_int8(b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    return (append_int(b, ((*(p as (&int8))) as int64)), nil)
}

function (e: Encoder_1).encode_int16(b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    return (append_int(b, ((*(p as (&int16))) as int64)), nil)
}

function (e: Encoder_1).encode_int32(b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    return (append_int(b, ((*(p as (&int32))) as int64)), nil)
}

function (e: Encoder_1).encode_int64(b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    return (append_int(b, *(p as (&int64))), nil)
}

function (e: Encoder_1).encode_uint(b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    return (append_uint(b, ((*(p as (&uint))) as uint64)), nil)
}

function (e: Encoder_1).encode_uintptr(b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    return (append_uint(b, ((*(p as (&uintptr))) as uint64)), nil)
}

function (e: Encoder_1).encode_uint8(b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    return (append_uint(b, ((*(p as (&uint8))) as uint64)), nil)
}

function (e: Encoder_1).encode_uint16(b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    return (append_uint(b, ((*(p as (&uint16))) as uint64)), nil)
}

function (e: Encoder_1).encode_uint32(b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    return (append_uint(b, ((*(p as (&uint32))) as uint64)), nil)
}

function (e: Encoder_1).encode_uint64(b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    return (append_uint(b, *(p as (&uint64))), nil)
}

function (e: Encoder_1).encode_float32(b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    return e.encode_float(b, ((*(p as (&float32))) as float), 32)
}

function (e: Encoder_1).encode_float64(b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    return e.encode_float(b, *(p as (&float)), 64)
}

function (e: Encoder_1).encode_float(mutable b: [byte], f: float, bits: integer) -> ([byte], Error) {
    when {
        math::is_nan(f) => {
            return (b, &UnsupportedValueError { value: reflect::value_of(f), str: "NaN" })
        }
        math::is_inf(f, 0) => {
            return (b, &UnsupportedValueError { value: reflect::value_of(f), str: "inf" })
        }
    }
    let abs = math::abs(f)
    let mutable fmt_1 = ('f' as byte)
    if abs != 0 {
        if ((bits == 64) and ((abs < 1e-6) or (abs >= 1e21))) or ((bits == 32) and (((abs as float32) < 1e-6) or ((abs as float32) >= 1e21))) {
            fmt_1 = 'e'
        }
    }
    b = strconv::append_float(b, f, fmt_1, -1, (bits as integer))
    if fmt_1 == 'e' {
        let n = b.length()
        if (n >= 4) and (b[n - 4] == 'e') and (b[n - 3] == '-') and (b[n - 2] == '0') {
            b[n - 2] = b[n - 1]
            b = b[..<n - 1]
        }
    }
    return (b, nil)
}

function (e: Encoder_1).encode_number(b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    let mutable n = *(p as (&Number))
    if n == "" {
        n = "0"
    }
    let d = Decoder_1 {}
    let (_, _, _, err) = d.parse_number(string_to_bytes((n as string)))
    if err != nil {
        return (b, err)
    }
    return (b.extend(n), nil)
}

function (e: Encoder_1).encode_string(mutable b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    let s = *(p as (&string))
    if s.length() == 0 {
        return (b.extend("\"\""), nil)
    }
    let mutable i = 0
    let mutable j = 0
    let escape_html = (e.flags & ESCAPE_HTML) != 0
    b = b.appending('"')
    if s.length() >= 8 {
        {
            j = escape_index(s, escape_html)
            if j < 0 {
                return (b.extend(s).appending('"'), nil)
            }
        }
    }
    while j < s.length() {
        let c = s[j]
        if (c >= 0x20) and (c <= 0x7f) and (c != '\\') and (c != '"') and (not escape_html or ((c != '<') and (c != '>') and (c != '&'))) {
            j += 1
            continue
        }
        when c is {
            '\\' | '"' | '\b' | '\f' | '\n' | '\r' | '\t' => {
                b = b.extend(s[i..<j])
                b = b.appending_all(['\\', escape_byte_repr(c)])
                i = j + 1
                j = j + 1
                continue
            }
            '<' | '>' | '&' => {
                b = b.extend(s[i..<j])
                b = b.extend("\\u00")
                b = b.appending_all([HEX[c >> 4], HEX[c & 0xF]])
                i = j + 1
                j = j + 1
                continue
            }
        }
        if c < 0x20 {
            b = b.extend(s[i..<j])
            b = b.extend("\\u00")
            b = b.appending_all([HEX[c >> 4], HEX[c & 0xF]])
            i = j + 1
            j = j + 1
            continue
        }
        let (r, size) = utf8::decode_rune_in_string(s[j..])
        if (r == utf8::RUNE_ERROR) and (size == 1) {
            b = b.extend(s[i..<j])
            b = b.extend("\\ufffd")
            i = j + size
            j = j + size
            continue
        }
        when r is {
            '\u2028' | '\u2029' => {
                b = b.extend(s[i..<j])
                b = b.extend("\\u202")
                b = b.appending(HEX[r & 0xF])
                i = j + size
                j = j + size
                continue
            }
        }
        j += size
    }
    b = b.extend(s[i..])
    b = b.appending('"')
    return (b, nil)
}

function (e: Encoder_1).encode_to_string(mutable b: [byte], p: unsafe::Pointer, encode: EncodeFunc) -> ([byte], Error) {
    let i = b.length()
    let (_tmp, mutable err) = encode(e, b, p)
    b = _tmp
    if err != nil {
        return (b, err)
    }
    let j = b.length()
    let s = b[i..]
    {
        (b, err) = e.encode_string(b, ((&s) as unsafe::Pointer))
        if err != nil {
            return (b, err)
        }
    }
    let n = b[i..].copy_from(b[j..])
    return (b[..<i + n], nil)
}

function (e: Encoder_1).encode_bytes(mutable b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    let v = *(p as (&[byte]))
    if v == nil {
        return (b.extend("null"), nil)
    }
    let n = base64::std_encoding.encoded_len(v.length()) + 2
    {
        let avail = b.capacity() - b.length()
        if avail < n {
            let new_b = ([byte])::with_length(b.capacity() + (n - avail))
            new_b.copy_from(b)
            b = new_b[..<b.length()]
        }
    }
    let i = b.length()
    let j = b.length() + n
    b = b[..<j]
    b[i] = '"'
    base64::std_encoding.encode(b[i + 1..<j - 1], v)
    b[j - 1] = '"'
    return (b, nil)
}

function (e: Encoder_1).encode_duration(mutable b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    b = b.appending('"')
    b = append_duration(b, *(p as (&time::Duration)))
    b = b.appending('"')
    return (b, nil)
}

function (e: Encoder_1).encode_time(mutable b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    let t = *(p as (&time::Time))
    b = b.appending('"')
    b = t.append_format(b, time::RFC3339_NANO)
    b = b.appending('"')
    return (b, nil)
}

function (e: Encoder_1).encode_array(mutable b: [byte], p: unsafe::Pointer, n: integer, size: uintptr, t: reflect::Type, encode: EncodeFunc) -> ([byte], Error) {
    let start = b.length()
    let mutable err: Error = nil
    b = b.appending('[')
    for i in 0..<n {
        if i != 0 {
            b = b.appending(',')
        }
        {
            (b, err) = encode(e, b, (((p as uintptr) + ((i as uintptr) * size)) as unsafe::Pointer))
            if err != nil {
                return (b[..<start], err)
            }
        }
    }
    b = b.appending(']')
    return (b, nil)
}

function (e: Encoder_1).encode_slice(b: [byte], p: unsafe::Pointer, size: uintptr, t: reflect::Type, encode: EncodeFunc) -> ([byte], Error) {
    let s = (p as (&Slice))
    if (s.data == nil) and (s.len == 0) and (s.cap == 0) {
        return (b.extend("null"), nil)
    }
    return e.encode_array(b, s.data, s.len, size, t, encode)
}

function (e: Encoder_1).encode_map(mutable b: [byte], p: unsafe::Pointer, t: reflect::Type, encode_key: EncodeFunc, encode_value: EncodeFunc, sort_keys: SortFunc) -> ([byte], Error) {
    let m = reflect::new_at(t, p).elem()
    if m.is_nil() {
        return (b.extend("null"), nil)
    }
    let keys = m.map_keys()
    if (sort_keys != nil) and ((e.flags & SORT_MAP_KEYS) != 0) {
        sort_keys(keys)
    }
    let start = b.length()
    let mutable err: Error = nil
    b = b.appending('{')
    for (i, k) in keys {
        let v = m.map_index(k)
        if i != 0 {
            b = b.appending(',')
        }
        {
            (b, err) = encode_key(e, b, (((&k) as unsafe::Pointer) as (&Iface)).ptr)
            if err != nil {
                return (b[..<start], err)
            }
        }
        b = b.appending(':')
        {
            (b, err) = encode_value(e, b, (((&v) as unsafe::Pointer) as (&Iface)).ptr)
            if err != nil {
                return (b[..<start], err)
            }
        }
    }
    b = b.appending('}')
    return (b, nil)
}

struct Element {
    key: string,
    val: any,
    raw: RawMessage,
}

struct Mapslice {
    elements: [Element],
}

export function (m: &Mapslice).len() -> integer {
    return m.elements.length()
}

export function (m: &Mapslice).less(i: integer, j: integer) -> boolean {
    return m.elements[i].key < m.elements[j].key
}

export function (mutable m: &Mapslice).swap(i: integer, j: integer) {
    (m.elements[i], m.elements[j]) = (m.elements[j], m.elements[i])
}

let mapslice_pool = sync::Pool { new: function() -> any {
    return &Mapslice {}
} }

function (e: Encoder_1).encode_map_string_interface(mutable b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    let m = *(p as (&{string: any}))
    if m == nil {
        return (b.extend("null"), nil)
    }
    if (e.flags & SORT_MAP_KEYS) == 0 {
        b = b.appending('{')
        if m.length() != 0 {
            let mutable err: Error = nil
            let mutable i = 0
            for (k, v) in m {
                if i != 0 {
                    b = b.appending(',')
                }
                (b, _) = e.encode_string(b, ((&k) as unsafe::Pointer))
                b = b.appending(':')
                (b, err) = append_val(b, v, e.flags)
                if err != nil {
                    return (b, err)
                }
                i += 1
            }
        }
        b = b.appending('}')
        return (b, nil)
    }
    let mutable s = assert_as<&Mapslice>(mapslice_pool.get())
    if s.elements.capacity() < m.length() {
        s.elements = ([Element])::with_capacity(align(10, (m.length() as uintptr)))
    }
    for (key, val) in m {
        s.elements = s.elements.appending(Element { key: key, val: val })
    }
    sort::sort(s)
    let start = b.length()
    let mutable err_1: Error = nil
    b = b.appending('{')
    for (i_1, elem) in s.elements {
        if i_1 != 0 {
            b = b.appending(',')
        }
        (b, _) = e.encode_string(b, ((&elem.key) as unsafe::Pointer))
        b = b.appending(':')
        (b, err_1) = append_val(b, elem.val, e.flags)
        if err_1 != nil {
            break
        }
    }
    for i_2 in 0..<s.elements.length() {
        s.elements[i_2] = Element {}
    }
    s.elements = s.elements[..<0]
    mapslice_pool.put(s)
    if err_1 != nil {
        return (b[..<start], err_1)
    }
    b = b.appending('}')
    return (b, nil)
}

function (e: Encoder_1).encode_map_string_raw_message(mutable b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    let m = *(p as (&{string: RawMessage}))
    if m == nil {
        return (b.extend("null"), nil)
    }
    if (e.flags & SORT_MAP_KEYS) == 0 {
        b = b.appending('{')
        if m.length() != 0 {
            let mutable err: Error = nil
            let mutable i = 0
            for (k, v) in m {
                if i != 0 {
                    b = b.appending(',')
                }
                (b, _) = e.encode_string(b, ((&k) as unsafe::Pointer))
                b = b.appending(':')
                (b, err) = e.encode_raw_message(b, ((&v) as unsafe::Pointer))
                if err != nil {
                    break
                }
                i += 1
            }
        }
        b = b.appending('}')
        return (b, nil)
    }
    let mutable s = assert_as<&Mapslice>(mapslice_pool.get())
    if s.elements.capacity() < m.length() {
        s.elements = ([Element])::with_capacity(align(10, (m.length() as uintptr)))
    }
    for (key, raw) in m {
        s.elements = s.elements.appending(Element { key: key, raw: raw })
    }
    sort::sort(s)
    let start = b.length()
    let mutable err_1: Error = nil
    b = b.appending('{')
    for (i_1, elem) in s.elements {
        if i_1 != 0 {
            b = b.appending(',')
        }
        (b, _) = e.encode_string(b, ((&elem.key) as unsafe::Pointer))
        b = b.appending(':')
        (b, err_1) = e.encode_raw_message(b, ((&elem.raw) as unsafe::Pointer))
        if err_1 != nil {
            break
        }
    }
    for i_2 in 0..<s.elements.length() {
        s.elements[i_2] = Element {}
    }
    s.elements = s.elements[..<0]
    mapslice_pool.put(s)
    if err_1 != nil {
        return (b[..<start], err_1)
    }
    b = b.appending('}')
    return (b, nil)
}

function (e: Encoder_1).encode_map_string_string(mutable b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    let m = *(p as (&{string: string}))
    if m == nil {
        return (b.extend("null"), nil)
    }
    if (e.flags & SORT_MAP_KEYS) == 0 {
        b = b.appending('{')
        if m.length() != 0 {
            let mutable i = 0
            for (k, v) in m {
                if i != 0 {
                    b = b.appending(',')
                }
                (b, _) = e.encode_string(b, ((&k) as unsafe::Pointer))
                b = b.appending(':')
                (b, _) = e.encode_string(b, ((&v) as unsafe::Pointer))
                i += 1
            }
        }
        b = b.appending('}')
        return (b, nil)
    }
    let mutable s = assert_as<&Mapslice>(mapslice_pool.get())
    if s.elements.capacity() < m.length() {
        s.elements = ([Element])::with_capacity(align(10, (m.length() as uintptr)))
    }
    for (key, val) in m {
        let v_1 = val
        s.elements = s.elements.appending(Element { key: key, val: &v_1 })
    }
    sort::sort(s)
    b = b.appending('{')
    for (i_1, elem) in s.elements {
        if i_1 != 0 {
            b = b.appending(',')
        }
        (b, _) = e.encode_string(b, ((&elem.key) as unsafe::Pointer))
        b = b.appending(':')
        (b, _) = e.encode_string(b, (assert_as<&string>(elem.val) as unsafe::Pointer))
    }
    for i_2 in 0..<s.elements.length() {
        s.elements[i_2] = Element {}
    }
    s.elements = s.elements[..<0]
    mapslice_pool.put(s)
    b = b.appending('}')
    return (b, nil)
}

function (e: Encoder_1).encode_map_string_string_slice(mutable b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    let m = *(p as (&{string: [string]}))
    if m == nil {
        return (b.extend("null"), nil)
    }
    let string_size = unsafe::sizeof("")
    if (e.flags & SORT_MAP_KEYS) == 0 {
        b = b.appending('{')
        if m.length() != 0 {
            let mutable err: Error = nil
            let mutable i = 0
            for (k, v) in m {
                if i != 0 {
                    b = b.appending(',')
                }
                (b, _) = e.encode_string(b, ((&k) as unsafe::Pointer))
                b = b.appending(':')
                (b, err) = e.encode_slice(b, ((&v) as unsafe::Pointer), string_size, slice_string_type, Encoder_1.encode_string)
                if err != nil {
                    return (b, err)
                }
                i += 1
            }
        }
        b = b.appending('}')
        return (b, nil)
    }
    let mutable s = assert_as<&Mapslice>(mapslice_pool.get())
    if s.elements.capacity() < m.length() {
        s.elements = ([Element])::with_capacity(align(10, (m.length() as uintptr)))
    }
    for (key, val) in m {
        let v_1 = val
        s.elements = s.elements.appending(Element { key: key, val: &v_1 })
    }
    sort::sort(s)
    let start = b.length()
    let mutable err_1: Error = nil
    b = b.appending('{')
    for (i_1, elem) in s.elements {
        if i_1 != 0 {
            b = b.appending(',')
        }
        (b, _) = e.encode_string(b, ((&elem.key) as unsafe::Pointer))
        b = b.appending(':')
        (b, err_1) = e.encode_slice(b, (assert_as<&[string]>(elem.val) as unsafe::Pointer), string_size, slice_string_type, Encoder_1.encode_string)
        if err_1 != nil {
            break
        }
    }
    for i_2 in 0..<s.elements.length() {
        s.elements[i_2] = Element {}
    }
    s.elements = s.elements[..<0]
    mapslice_pool.put(s)
    if err_1 != nil {
        return (b[..<start], err_1)
    }
    b = b.appending('}')
    return (b, nil)
}

function (e: Encoder_1).encode_map_string_bool(mutable b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    let m = *(p as (&{string: boolean}))
    if m == nil {
        return (b.extend("null"), nil)
    }
    if (e.flags & SORT_MAP_KEYS) == 0 {
        b = b.appending('{')
        if m.length() != 0 {
            let mutable i = 0
            for (k, v) in m {
                if i != 0 {
                    b = b.appending(',')
                }
                (b, _) = e.encode_string(b, ((&k) as unsafe::Pointer))
                if v {
                    b = b.extend(":true")
                } else {
                    b = b.extend(":false")
                }
                i += 1
            }
        }
        b = b.appending('}')
        return (b, nil)
    }
    let mutable s = assert_as<&Mapslice>(mapslice_pool.get())
    if s.elements.capacity() < m.length() {
        s.elements = ([Element])::with_capacity(align(10, (m.length() as uintptr)))
    }
    for (key, val) in m {
        s.elements = s.elements.appending(Element { key: key, val: val })
    }
    sort::sort(s)
    b = b.appending('{')
    for (i_1, elem) in s.elements {
        if i_1 != 0 {
            b = b.appending(',')
        }
        (b, _) = e.encode_string(b, ((&elem.key) as unsafe::Pointer))
        if assert_as<boolean>(elem.val) {
            b = b.extend(":true")
        } else {
            b = b.extend(":false")
        }
    }
    for i_2 in 0..<s.elements.length() {
        s.elements[i_2] = Element {}
    }
    s.elements = s.elements[..<0]
    mapslice_pool.put(s)
    b = b.appending('}')
    return (b, nil)
}

function (e: Encoder_1).encode_struct(mutable b: [byte], p: unsafe::Pointer, st: &StructType) -> ([byte], Error) {
    let start = b.length()
    let mutable err: Error = nil
    let mutable k: string = ""
    let mutable n: integer = 0
    b = b.appending('{')
    let escape_html = (e.flags & ESCAPE_HTML) != 0
    for i in 0..<st.fields.length() {
        let f = &st.fields[i]
        let v = (((p as uintptr) + f.offset) as unsafe::Pointer)
        if f.omitempty and f.empty(v) {
            continue
        }
        if escape_html {
            k = f.html
        } else {
            k = f.json
        }
        let length_before_key = b.length()
        if n != 0 {
            b = b.extend(k)
        } else {
            b = b.extend(k[1..])
        }
        {
            (b, err) = f.codec.encode(e, b, v)
            if err != nil {
                if err == (Rollback {}) {
                    b = b[..<length_before_key]
                    continue
                }
                return (b[..<start], err)
            }
        }
        n += 1
    }
    b = b.appending('}')
    return (b, nil)
}

struct Rollback {
}

export function (self_recv: Rollback).error() -> string {
    return "rollback"
}

function (e: Encoder_1).encode_embedded_struct_pointer(b: [byte], mutable p: unsafe::Pointer, t: reflect::Type, unexported: boolean, offset: uintptr, encode: EncodeFunc) -> ([byte], Error) {
    p = *(p as (&unsafe::Pointer))
    if p == nil {
        return (b, Rollback {})
    }
    return encode(e, b, (((p as uintptr) + offset) as unsafe::Pointer))
}

function (mutable e: Encoder_1).encode_pointer(b: [byte], mutable p: unsafe::Pointer, t: reflect::Type, encode: EncodeFunc) -> ([byte], Error) {
    {
        p = *(p as (&unsafe::Pointer))
        if p != nil {
            {
                e.ptr_depth += 1
                if e.ptr_depth >= START_DETECTING_CYCLES_AFTER {
                    {
                        let (_, seen) = e.ptr_seen[p]
                        if seen {
                            return (b, &UnsupportedValueError { str: fmt::sprintf("encountered a cycle via %s", t) })
                        }
                    }
                    if e.ptr_seen == nil {
                        e.ptr_seen = ({unsafe::Pointer: struct {}})::new()
                    }
                    e.ptr_seen[p] = struct {} {}
                    defer e.ptr_seen.remove(p)
                }
            }
            return encode(e, b, p)
        }
    }
    return e.encode_null(b, nil)
}

function (e: Encoder_1).encode_interface(b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    return append_val(b, *(p as (&any)), e.flags)
}

function (e: Encoder_1).encode_maybe_empty_interface(b: [byte], p: unsafe::Pointer, t: reflect::Type) -> ([byte], Error) {
    return append_val(b, reflect::new_at(t, p).elem().interface(), e.flags)
}

function (e: Encoder_1).encode_unsupported_type_error(b: [byte], p: unsafe::Pointer, t: reflect::Type) -> ([byte], Error) {
    return (b, &UnsupportedTypeError { type: t })
}

function (e: Encoder_1).encode_raw_message(b: [byte], p: unsafe::Pointer) -> ([byte], Error) {
    let mutable v = *(p as (&RawMessage))
    if v == nil {
        return (b.extend("null"), nil)
    }
    let mutable s: [byte] = nil
    if (e.flags & TRUST_RAW_MESSAGE) != 0 {
        s = v
    } else {
        let mutable err: Error = nil
        v = skip_spaces(v)
        let d = Decoder_1 {}
        (s, _, _, err) = d.parse_value(v)
        if err != nil {
            return (b, &UnsupportedValueError { value: reflect::value_of(v), str: err.error() })
        }
    }
    if (e.flags & ESCAPE_HTML) != 0 {
        return (append_compact_escape_html(b, s), nil)
    }
    return (b.extend(s), nil)
}

function (e: Encoder_1).encode_json_marshaler(b: [byte], p: unsafe::Pointer, t: reflect::Type, pointer: boolean) -> ([byte], Error) {
    let mutable v = reflect::new_at(t, p)
    if not pointer {
        v = v.elem()
    }
    when v.kind() is {
        reflect::PTR | reflect::INTERFACE => {
            if v.is_nil() {
                return (b.extend("null"), nil)
            }
        }
    }
    let (j, mutable err) = assert_as<Marshaler>(v.interface()).marshal_json()
    if err != nil {
        return (b, err)
    }
    let d = Decoder_1 {}
    let (s, _, _, _tmp) = d.parse_value(j)
    err = _tmp
    if err != nil {
        return (b, &MarshalerError { type: t, err: err })
    }
    if (e.flags & ESCAPE_HTML) != 0 {
        return (append_compact_escape_html(b, s), nil)
    }
    return (b.extend(s), nil)
}

function (e: Encoder_1).encode_text_marshaler(b: [byte], p: unsafe::Pointer, t: reflect::Type, pointer: boolean) -> ([byte], Error) {
    let mutable v = reflect::new_at(t, p)
    if not pointer {
        v = v.elem()
    }
    when v.kind() is {
        reflect::PTR | reflect::INTERFACE => {
            if v.is_nil() {
                return (b.extend("null"), nil)
            }
        }
    }
    let (s, err) = assert_as<encoding::TextMarshaler>(v.interface()).marshal_text()
    if err != nil {
        return (b, err)
    }
    return e.encode_string(b, ((&s) as unsafe::Pointer))
}

function append_compact_escape_html(mutable dst: [byte], src: [byte]) -> [byte] {
    let mutable start = 0
    let mutable escape_1 = false
    let mutable in_string = false
    for (i, c) in src {
        if not in_string {
            when c is {
                '"' => {
                    in_string = true
                }
                ' ' | '\n' | '\r' | '\t' => {
                    if start < i {
                        dst = dst.extend(src[start..<i])
                    }
                    start = i + 1
                }
            }
            continue
        }
        if escape_1 {
            escape_1 = false
            continue
        }
        if c == '\\' {
            escape_1 = true
            continue
        }
        if c == '"' {
            in_string = false
            continue
        }
        if (c == '<') or (c == '>') or (c == '&') {
            if start < i {
                dst = dst.extend(src[start..<i])
            }
            dst = dst.extend("\\u00")
            dst = dst.appending_all([HEX[c >> 4], HEX[c & 0xF]])
            start = i + 1
            continue
        }
        if (c == 0xE2) and ((i + 2) < src.length()) and (src[i + 1] == 0x80) and ((src[i + 2] & ~(1 as byte)) == 0xA8) {
            if start < i {
                dst = dst.extend(src[start..<i])
            }
            dst = dst.extend("\\u202")
            dst = dst.appending(HEX[src[i + 2] & 0xF])
            start = i + 3
            continue
        }
    }
    if start < src.length() {
        dst = dst.extend(src[start..])
    }
    return dst
}
