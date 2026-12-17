module json

import bytes
import encoding.json
import io
import math.bits
import reflect
import runtime
import sync
import unsafe

// Delim is documented at https://golang.org/pkg/encoding/json/#Delim
export alias Delim = json::Delim

// InvalidUTF8Error is documented at https://golang.org/pkg/encoding/json/#InvalidUTF8Error
export alias InvalidUTF8Error = json::InvalidUTF8Error

// InvalidUnmarshalError is documented at https://golang.org/pkg/encoding/json/#InvalidUnmarshalError
export alias InvalidUnmarshalError = json::InvalidUnmarshalError

// Marshaler is documented at https://golang.org/pkg/encoding/json/#Marshaler
export alias Marshaler = json::Marshaler

// MarshalerError is documented at https://golang.org/pkg/encoding/json/#MarshalerError
export alias MarshalerError = json::MarshalerError

// Number is documented at https://golang.org/pkg/encoding/json/#Number
export alias Number = json::Number

// RawMessage is documented at https://golang.org/pkg/encoding/json/#RawMessage
export alias RawMessage = json::RawMessage

// A SyntaxError is a description of a JSON syntax error.
export alias SyntaxError = json::SyntaxError

// Token is documented at https://golang.org/pkg/encoding/json/#Token
export alias Token = json::Token

// UnmarshalFieldError is documented at https://golang.org/pkg/encoding/json/#UnmarshalFieldError
export alias UnmarshalFieldError = json::UnmarshalFieldError

// UnmarshalTypeError is documented at https://golang.org/pkg/encoding/json/#UnmarshalTypeError
export alias UnmarshalTypeError = json::UnmarshalTypeError

// Unmarshaler is documented at https://golang.org/pkg/encoding/json/#Unmarshaler
export alias Unmarshaler = json::Unmarshaler

// UnsupportedTypeError is documented at https://golang.org/pkg/encoding/json/#UnsupportedTypeError
export alias UnsupportedTypeError = json::UnsupportedTypeError

// UnsupportedValueError is documented at https://golang.org/pkg/encoding/json/#UnsupportedValueError
export alias UnsupportedValueError = json::UnsupportedValueError

// AppendFlags is a type used to represent configuration options that can be
// applied when formatting json output.
export type AppendFlags = uint32

// EscapeHTML is a formatting flag used to to escape HTML in json strings.
export const ESCAPE_HTML: AppendFlags = 1 << 0
// SortMapKeys is formatting flag used to enable sorting of map keys when
// encoding JSON (this matches the behavior of the standard encoding/json
// package).
export const SORT_MAP_KEYS: AppendFlags = 1 << 1
// TrustRawMessage is a performance optimization flag to skip value
// checking of raw messages. It should only be used if the values are
// known to be valid json (e.g., they were created by json.Unmarshal).
export const TRUST_RAW_MESSAGE: AppendFlags = 1 << 2
// appendNewline is a formatting flag to enable the addition of a newline
// in Encode (this matches the behavior of the standard encoding/json
// package).
const APPEND_NEWLINE: AppendFlags = 1 << 3

// ParseFlags is a type used to represent configuration options that can be
// applied when parsing json input.
export type ParseFlags = uint32

function (flags: ParseFlags).has(f: ParseFlags) -> boolean {
    return (flags & f) != 0
}

function (f: ParseFlags).kind_1() -> Kind {
    return (((f >> KIND_OFFSET) & 0xFF) as Kind)
}

function (f: ParseFlags).with_kind(kind: Kind) -> ParseFlags {
    return (f & ~((0xFF as ParseFlags) << KIND_OFFSET)) | ((kind as ParseFlags) << KIND_OFFSET)
}

// DisallowUnknownFields is a parsing flag used to prevent decoding of
// objects to Go struct values when a field of the input does not match
// with any of the struct fields.
export const DISALLOW_UNKNOWN_FIELDS: ParseFlags = 1 << 0
// UseNumber is a parsing flag used to load numeric values as Number
// instead of float64.
export const USE_NUMBER: ParseFlags = 1 << 1
// DontCopyString is a parsing flag used to provide zero-copy support when
// loading string values from a json payload. It is not always possible to
// avoid dynamic memory allocations, for example when a string is escaped in
// the json data a new buffer has to be allocated, but when the `wire` value
// can be used as content of a Go value the decoder will simply point into
// the input buffer.
export const DONT_COPY_STRING: ParseFlags = 1 << 2
// DontCopyNumber is a parsing flag used to provide zero-copy support when
// loading Number values (see DontCopyString and DontCopyRawMessage).
export const DONT_COPY_NUMBER: ParseFlags = 1 << 3
// DontCopyRawMessage is a parsing flag used to provide zero-copy support
// when loading RawMessage values from a json payload. When used, the
// RawMessage values will not be allocated into new memory buffers and
// will instead point directly to the area of the input buffer where the
// value was found.
export const DONT_COPY_RAW_MESSAGE: ParseFlags = 1 << 4
// DontMatchCaseInsensitiveStructFields is a parsing flag used to prevent
// matching fields in a case-insensitive way. This can prevent degrading
// performance on case conversions, and can also act as a stricter decoding
// mode.
export const DONT_MATCH_CASE_INSENSITIVE_STRUCT_FIELDS: ParseFlags = 1 << 5
// Decode integers into *big.Int.
// Takes precedence over UseNumber for integers.
export const USE_BIG_INT: ParseFlags = 1 << 6
// Decode in-range integers to int64.
// Takes precedence over UseNumber and UseBigInt for in-range integers.
export const USE_INT64: ParseFlags = 1 << 7
// Decode in-range positive integers to uint64.
// Takes precedence over UseNumber, UseBigInt, and UseInt64
// for positive, in-range integers.
export const USE_UINT64: ParseFlags = 1 << 8
// ZeroCopy is a parsing flag that combines all the copy optimizations
// available in the package.
//
// The zero-copy optimizations are better used in request-handler style
// code where none of the values are retained after the handler returns.
export const ZERO_COPY = DONT_COPY_STRING | DONT_COPY_NUMBER | DONT_COPY_RAW_MESSAGE
// validAsciiPrint is an internal flag indicating that the input contains
// only valid ASCII print chars (0x20 <= c <= 0x7E). If the flag is unset,
// it's unknown whether the input is valid ASCII print.
const VALID_ASCII_PRINT: ParseFlags = 1 << 28
// noBackslach is an internal flag indicating that the input does not
// contain a backslash. If the flag is unset, it's unknown whether the
// input contains a backslash.
const NO_BACKSLASH: ParseFlags = 1 << 29
// Bit offset where the kind of the json value is stored.
//
// See Kind in token.go for the enum.
const KIND_OFFSET: ParseFlags = 16

// Kind represents the different kinds of value that exist in JSON.
export type Kind = uint

export const UNDEFINED: Kind = 0
export const NULL: Kind = 1
export const BOOL: Kind = 2
export const FALSE: Kind = 2
export const TRUE: Kind = 3
export const NUM: Kind = 4
export const UINT: Kind = 5
export const INT: Kind = 6
export const FLOAT: Kind = 7
export const STRING: Kind = 8
export const UNESCAPED: Kind = 9
export const ARRAY: Kind = 16
export const OBJECT: Kind = 32

// Class returns the class of k.
export function (k: Kind).class() -> Kind {
    return ((1 << ((bits::len((k as uint)) - 1) as uint)) as Kind)
}

// Append acts like Marshal but appends the json representation to b instead of
// always reallocating a new slice.
export function append_val(mutable b: [byte], x: any, flags: AppendFlags) -> ([byte], Error) {
    if x == nil {
        return (b.extend("null"), nil)
    }
    let t = reflect::type_of(x)
    let p = (((&x) as unsafe::Pointer) as (&Iface)).ptr
    let cache_1 = cache_load()
    let (mutable c, found) = cache_1[typeid(t)]
    if not found {
        c = construct_cached_codec(t, cache_1)
    }
    let (_tmp, err) = c.encode(Encoder_1 { flags: flags }, b, p)
    b = _tmp
    runtime::keep_alive(x)
    return (b, err)
}

// Escape is a convenience helper to construct an escaped JSON string from s.
// The function escales HTML characters, for more control over the escape
// behavior and to write to a pre-allocated buffer, use AppendEscape.
export function escape(s: string) -> [byte] {
    let b = ([byte])::with_capacity(s.length() + 10)
    return append_escape(b, s, ESCAPE_HTML)
}

// AppendEscape appends s to b with the string escaped as a JSON value.
// This will include the starting and ending quote characters, and the
// appropriate characters will be escaped correctly for JSON encoding.
export function append_escape(mutable b: [byte], s: string, flags: AppendFlags) -> [byte] {
    let e = Encoder_1 { flags: flags }
    (b, _) = e.encode_string(b, ((&s) as unsafe::Pointer))
    return b
}

// Unescape is a convenience helper to unescape a JSON value.
// For more control over the unescape behavior and
// to write to a pre-allocated buffer, use AppendUnescape.
export function unescape(s: [byte]) -> [byte] {
    let b = ([byte])::with_capacity(s.length())
    return append_unescape(b, s, (0 as ParseFlags))
}

// AppendUnescape appends s to b with the string unescaped as a JSON value.
// This will remove starting and ending quote characters, and the
// appropriate characters will be escaped correctly as if JSON decoded.
// New space will be reallocated if more space is needed.
export function append_unescape(b: [byte], s: [byte], flags: ParseFlags) -> [byte] {
    let d = Decoder_1 { flags: flags }
    let buf = new(string)
    d.decode_string(s, (buf as unsafe::Pointer))
    return b.extend(*buf)
}

// Compact is documented at https://golang.org/pkg/encoding/json/#Compact
export function compact(dst: &bytes::Buffer, src: [byte]) -> Error {
    return json::compact(dst, src)
}

// HTMLEscape is documented at https://golang.org/pkg/encoding/json/#HTMLEscape
export function html_escape(dst: &bytes::Buffer, src: [byte]) {
    json::html_escape(dst, src)
}

// Indent is documented at https://golang.org/pkg/encoding/json/#Indent
export function indent(dst: &bytes::Buffer, src: [byte], prefix_1: string, indent_1: string) -> Error {
    return json::indent(dst, src, prefix_1, indent_1)
}

// Marshal is documented at https://golang.org/pkg/encoding/json/#Marshal
export function marshal(x: any) -> ([byte], Error) {
    let mutable err: Error = nil
    let mutable buf = assert_as<&EncoderBuffer>(encoder_buffer_pool.get())
    {
        (buf.data, err) = append_val(buf.data[..<0], x, ESCAPE_HTML | SORT_MAP_KEYS)
        if err != nil {
            return (nil, err)
        }
    }
    let b = ([byte])::with_length(buf.data.length())
    b.copy_from(buf.data)
    encoder_buffer_pool.put(buf)
    return (b, nil)
}

// MarshalIndent is documented at https://golang.org/pkg/encoding/json/#MarshalIndent
export function marshal_indent(x: any, prefix_1: string, indent_1: string) -> ([byte], Error) {
    let (mutable b, err) = marshal(x)
    if err == nil {
        let tmp = &bytes::Buffer {}
        tmp.grow(2 * b.length())
        indent(tmp, b, prefix_1, indent_1)
        b = tmp.bytes()
    }
    return (b, err)
}

// Unmarshal is documented at https://golang.org/pkg/encoding/json/#Unmarshal
export function unmarshal(b: [byte], x: any) -> Error {
    let (r, mutable err) = parse(b, x, 0)
    if r.length() != 0 {
        {
            let (_, ok) = try_as<&SyntaxError>(err)
            if not ok {
                err = syntax_error(r, "invalid character '%c' after top-level value", r[0])
            }
        }
    }
    return err
}

// Parse behaves like Unmarshal but the caller can pass a set of flags to
// configure the parsing behavior.
export function parse(mutable b: [byte], x: any, flags: ParseFlags) -> ([byte], Error) {
    let mutable t = reflect::type_of(x)
    let p = (((&x) as unsafe::Pointer) as (&Iface)).ptr
    let d = Decoder_1 { flags: flags | internal_parse_flags(b) }
    b = skip_spaces(b)
    if (t == nil) or (p == nil) or (t.kind() != reflect::PTR) {
        let (_, mutable r, _, err) = d.parse_value(b)
        r = skip_spaces(r)
        if err != nil {
            return (r, err)
        }
        return (r, &InvalidUnmarshalError { type: t })
    }
    t = t.elem()
    let cache_1 = cache_load()
    let (mutable c, found) = cache_1[typeid(t)]
    if not found {
        c = construct_cached_codec(t, cache_1)
    }
    let (mutable r_1, err_1) = c.decode(d, b, p)
    return (skip_spaces(r_1), err_1)
}

// Valid is documented at https://golang.org/pkg/encoding/json/#Valid
export function valid(mutable data: [byte]) -> boolean {
    data = skip_spaces(data)
    let d = Decoder_1 { flags: internal_parse_flags(data) }
    let (_, _tmp, _, err) = d.parse_value(data)
    data = _tmp
    if err != nil {
        return false
    }
    return skip_spaces(data).length() == 0
}

// Decoder is documented at https://golang.org/pkg/encoding/json/#Decoder
export struct Decoder {
    reader: io::Reader,
    buffer: [byte],
    remain: [byte],
    input_offset_field: int64,
    err: Error,
    flags: ParseFlags,
}

// NewDecoder is documented at https://golang.org/pkg/encoding/json/#NewDecoder
export function new_decoder(r: io::Reader) -> &Decoder {
    return &Decoder { reader: r }
}

// Buffered is documented at https://golang.org/pkg/encoding/json/#Decoder.Buffered
export function (dec: &Decoder).buffered() -> io::Reader {
    return bytes::new_reader(dec.remain)
}

// Decode is documented at https://golang.org/pkg/encoding/json/#Decoder.Decode
export function (dec: &Decoder).decode(v: any) -> Error {
    let (raw, mutable err) = dec.read_value()
    if err != nil {
        return err
    }
    (_, err) = parse(raw, v, dec.flags)
    return err
}

const MIN_BUFFER_SIZE = 32768
const MIN_READ_SIZE = 4096

// readValue reads one JSON value from the buffer and returns its raw bytes. It
// is optimized for the "one JSON value per line" case.
function (mutable dec: &Decoder).read_value() -> ([byte], Error) {
    let mutable v: [byte] = nil
    _ = v
    let mutable err: Error = nil
    _ = err
    let mutable n: integer = 0
    let mutable r: [byte] = nil
    let mutable d = Decoder_1 { flags: dec.flags }
    loop {
        if dec.remain.length() != 0 {
            (v, r, _, err) = d.parse_value(dec.remain)
            if err == nil {
                (dec.remain, n) = skip_spaces_n(r)
                dec.input_offset_field += ((v.length() + n) as int64)
                return (v, err)
            }
            if r.length() != 0 {
                return (v, err)
            }
        }
        {
            err = dec.err
            if err != nil {
                if (dec.remain.length() != 0) and (err == io::eof) {
                    err = io::err_unexpected_eof
                }
                return (v, err)
            }
        }
        if dec.buffer == nil {
            dec.buffer = ([byte])::with_capacity(MIN_BUFFER_SIZE)
        } else {
            dec.buffer = dec.buffer[..<dec.buffer[..<dec.buffer.capacity()].copy_from(dec.remain)]
            dec.remain = nil
        }
        if (dec.buffer.capacity() - dec.buffer.length()) < MIN_READ_SIZE {
            let buf = ([byte])::with_length_and_capacity(dec.buffer.length(), 2 * dec.buffer.capacity())
            buf.copy_from(dec.buffer)
            dec.buffer = buf
        }
        (n, err) = io::read_full(dec.reader, dec.buffer[dec.buffer.length()..<dec.buffer.capacity()])
        if n > 0 {
            dec.buffer = dec.buffer[..<dec.buffer.length() + n]
            if err != nil {
                err = nil
            }
        } else if err == io::err_unexpected_eof {
            err = io::eof
        }
        (dec.remain, n) = skip_spaces_n(dec.buffer)
        d.flags = dec.flags | internal_parse_flags(dec.remain)
        dec.input_offset_field += (n as int64)
        dec.err = err
    }
}

// DisallowUnknownFields is documented at https://golang.org/pkg/encoding/json/#Decoder.DisallowUnknownFields
export function (mutable dec: &Decoder).disallow_unknown_fields() {
    dec.flags |= DISALLOW_UNKNOWN_FIELDS
}

// UseNumber is documented at https://golang.org/pkg/encoding/json/#Decoder.UseNumber
export function (mutable dec: &Decoder).use_number() {
    dec.flags |= USE_NUMBER
}

// DontCopyString is an extension to the standard encoding/json package
// which instructs the decoder to not copy strings loaded from the json
// payloads when possible.
export function (mutable dec: &Decoder).dont_copy_string() {
    dec.flags |= DONT_COPY_STRING
}

// DontCopyNumber is an extension to the standard encoding/json package
// which instructs the decoder to not copy numbers loaded from the json
// payloads.
export function (mutable dec: &Decoder).dont_copy_number() {
    dec.flags |= DONT_COPY_NUMBER
}

// DontCopyRawMessage is an extension to the standard encoding/json package
// which instructs the decoder to not allocate RawMessage values in separate
// memory buffers (see the documentation of the DontcopyRawMessage flag for
// more detais).
export function (mutable dec: &Decoder).dont_copy_raw_message() {
    dec.flags |= DONT_COPY_RAW_MESSAGE
}

// DontMatchCaseInsensitiveStructFields is an extension to the standard
// encoding/json package which instructs the decoder to not match object fields
// against struct fields in a case-insensitive way, the field names have to
// match exactly to be decoded into the struct field values.
export function (mutable dec: &Decoder).dont_match_case_insensitive_struct_fields() {
    dec.flags |= DONT_MATCH_CASE_INSENSITIVE_STRUCT_FIELDS
}

// ZeroCopy is an extension to the standard encoding/json package which enables
// all the copy optimizations of the decoder.
export function (mutable dec: &Decoder).zero_copy() {
    dec.flags |= ZERO_COPY
}

// InputOffset returns the input stream byte offset of the current decoder position.
// The offset gives the location of the end of the most recently returned token
// and the beginning of the next token.
export function (dec: &Decoder).input_offset() -> int64 {
    return dec.input_offset_field
}

// Encoder is documented at https://golang.org/pkg/encoding/json/#Encoder
export struct Encoder {
    writer: io::Writer,
    prefix: string,
    indent: string,
    buffer: &bytes::Buffer,
    err: Error,
    flags: AppendFlags,
}

// NewEncoder is documented at https://golang.org/pkg/encoding/json/#NewEncoder
export function new_encoder(w: io::Writer) -> &Encoder {
    return &Encoder { writer: w, flags: ESCAPE_HTML | SORT_MAP_KEYS | APPEND_NEWLINE }
}

// Encode is documented at https://golang.org/pkg/encoding/json/#Encoder.Encode
export function (mutable enc: &Encoder).encode(v: any) -> Error {
    if enc.err != nil {
        return enc.err
    }
    let mutable err: Error = nil
    let mutable buf = assert_as<&EncoderBuffer>(encoder_buffer_pool.get())
    (buf.data, err) = append_val(buf.data[..<0], v, enc.flags)
    if err != nil {
        encoder_buffer_pool.put(buf)
        return err
    }
    if (enc.flags & APPEND_NEWLINE) != 0 {
        buf.data = buf.data.appending('\n')
    }
    let mutable b = buf.data
    if (enc.prefix != "") or (enc.indent != "") {
        if enc.buffer == nil {
            enc.buffer = &bytes::Buffer {}
            enc.buffer.grow(2 * buf.data.length())
        } else {
            enc.buffer.reset()
        }
        indent(enc.buffer, buf.data, enc.prefix, enc.indent)
        b = enc.buffer.bytes()
    }
    {
        let (_, mutable err_1) = enc.writer.write(b)
        if err_1 != nil {
            enc.err = err_1
        }
    }
    encoder_buffer_pool.put(buf)
    return err
}

// SetEscapeHTML is documented at https://golang.org/pkg/encoding/json/#Encoder.SetEscapeHTML
export function (mutable enc: &Encoder).set_escape_html(on: boolean) {
    if on {
        enc.flags |= ESCAPE_HTML
    } else {
        enc.flags &= ~ESCAPE_HTML
    }
}

// SetIndent is documented at https://golang.org/pkg/encoding/json/#Encoder.SetIndent
export function (mutable enc: &Encoder).set_indent(prefix_1: string, indent_1: string) {
    enc.prefix = prefix_1
    enc.indent = indent_1
}

// SetSortMapKeys is an extension to the standard encoding/json package which
// allows the program to toggle sorting of map keys on and off.
export function (mutable enc: &Encoder).set_sort_map_keys(on: boolean) {
    if on {
        enc.flags |= SORT_MAP_KEYS
    } else {
        enc.flags &= ~SORT_MAP_KEYS
    }
}

// SetTrustRawMessage skips value checking when encoding a raw json message. It should only
// be used if the values are known to be valid json, e.g. because they were originally created
// by json.Unmarshal.
export function (mutable enc: &Encoder).set_trust_raw_message(on: boolean) {
    if on {
        enc.flags |= TRUST_RAW_MESSAGE
    } else {
        enc.flags &= ~TRUST_RAW_MESSAGE
    }
}

// SetAppendNewline is an extension to the standard encoding/json package which
// allows the program to toggle the addition of a newline in Encode on or off.
export function (mutable enc: &Encoder).set_append_newline(on: boolean) {
    if on {
        enc.flags |= APPEND_NEWLINE
    } else {
        enc.flags &= ~APPEND_NEWLINE
    }
}

let encoder_buffer_pool = sync::Pool { new: function() -> any {
    return &EncoderBuffer { data: ([byte])::with_capacity(4096) }
} }

struct EncoderBuffer {
    data: [byte],
}
