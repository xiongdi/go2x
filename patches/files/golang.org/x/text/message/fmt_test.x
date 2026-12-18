// Copyright 2017 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module message

import bytes
import fmt
import io
import math
import reflect
import runtime
import strings
import testing
import time
import "golang.org/x/text/language"

newtype RenamedBool = boolean
newtype RenamedInt = integer
newtype RenamedInt8 = int8
newtype RenamedInt16 = int16
newtype RenamedInt32 = int32
newtype RenamedInt64 = int64
newtype RenamedUint = uint
newtype RenamedUint8 = uint8
newtype RenamedUint16 = uint16
newtype RenamedUint32 = uint32
newtype RenamedUint64 = uint64
newtype RenamedUintptr = uintptr
newtype RenamedString = string
newtype RenamedBytes = [byte]
newtype RenamedFloat32 = float32
newtype RenamedFloat64 = float
newtype RenamedComplex64 = complex64
newtype RenamedComplex128 = complex128

export function test_fmt_interface(t: &testing::T) {
    let p = new_printer(language::und)
    let mutable i1: any = nil
    i1 = "abc"
    let s = p.sprintf("%s", i1)
    if s != "abc" {
        t.errorf("Sprintf(\"%%s\", empty(\"abc\")) = %q want %q", s, "abc")
    }
}

export let nan = math::nan()
let pos_inf = math::inf(1)
let neg_inf = math::inf(-1)
let mutable int_var = 0
let mutable array = ([integer; 5]) { 1, 2, 3, 4, 5 }
let mutable iarray = ([any; 4]) { 1, "hello", 2.5, nil }
let mutable slice = array[..]
let mutable islice = iarray[..]

export struct A {
    i: integer,
    j: uint,
    s: string,
    x: [integer],
}

export newtype I = integer

export function (i: I).string() -> string {
    let p = new_printer(language::und)
    return p.sprintf("<%d>", (i as integer))
}

export struct B {
    export i: I `json:"I"`,
    j: integer,
}

export struct C {
    i: integer,
    export B,
}

export newtype F = integer

export function (f_1: F).format(s: fmt::State, c: character) {
    let p = new_printer(language::und)
    p.fprintf(s, "<%c=F(%d)>", c, (f_1 as integer))
}

export newtype G = integer

export function (g: G).go_string() -> string {
    let p = new_printer(language::und)
    return p.sprintf("GoString(%d)", (g as integer))
}

export struct S {
    export f: F `json:"F"`,
    export g: G `json:"G"`,
}

export struct SI {
    export i: any `json:"I"`,
}

// P is a type with a String method with pointer receiver for testing %p.
export newtype P = integer

let mutable p_value: P

export function (p: &P).string() -> string {
    return "String(p)"
}

let mutable barray = ([RenamedUint8; 5]) { 1, 2, 3, 4, 5 }

let mutable bslice = barray[..]

newtype ByteStringer = byte

export function (self_recv: ByteStringer).string() -> string {
    return "X"
}

let byte_stringer_slice = ([ByteStringer]) { 'h', 'e', 'l', 'l', 'o' }

newtype ByteFormatter = byte

export function (self_recv: ByteFormatter).format(f_1: fmt::State, _: character) {
    let p = new_printer(language::und)
    p.fprint(f_1, "X")
}

let byte_formatter_slice = ([ByteFormatter]) { 'h', 'e', 'l', 'l', 'o' }

let fmt_tests = ([struct { fmt: string, val: any, out: string }]) { struct { fmt: string, val: any, out: string } { fmt: "", val: nil, out: "" }, struct { fmt: string, val: any, out: string } { fmt: "", val: 2, out: "" }, struct { fmt: string, val: any, out: string } { fmt: "no args", val: "hello", out: "no args" }, struct { fmt: string, val: any, out: string } { fmt: "%017091901790959340919092959340919017929593813360", val: 0, out: "%!(NOVERB)" }, struct { fmt: string, val: any, out: string } { fmt: "%184467440737095516170v", val: 0, out: "%!(NOVERB)" }, struct { fmt: string, val: any, out: string } { fmt: "%010.2", val: "12345", out: "%!(NOVERB)" }, struct { fmt: string, val: any, out: string } { fmt: "%d", val: 12345, out: "12,345" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: 12345, out: "12,345" }, struct { fmt: string, val: any, out: string } { fmt: "%t", val: true, out: "true" }, struct { fmt: string, val: any, out: string } { fmt: "%s", val: "abc", out: "abc" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: "abc", out: "\"abc\"" }, struct { fmt: string, val: any, out: string } { fmt: "%x", val: "abc", out: "616263" }, struct { fmt: string, val: any, out: string } { fmt: "%x", val: "\xff\xf0\x0f\xff", out: "fff00fff" }, struct { fmt: string, val: any, out: string } { fmt: "%X", val: "\xff\xf0\x0f\xff", out: "FFF00FFF" }, struct { fmt: string, val: any, out: string } { fmt: "%x", val: "", out: "" }, struct { fmt: string, val: any, out: string } { fmt: "% x", val: "", out: "" }, struct { fmt: string, val: any, out: string } { fmt: "%#x", val: "", out: "" }, struct { fmt: string, val: any, out: string } { fmt: "%# x", val: "", out: "" }, struct { fmt: string, val: any, out: string } { fmt: "%x", val: "xyz", out: "78797a" }, struct { fmt: string, val: any, out: string } { fmt: "%X", val: "xyz", out: "78797A" }, struct { fmt: string, val: any, out: string } { fmt: "% x", val: "xyz", out: "78 79 7a" }, struct { fmt: string, val: any, out: string } { fmt: "% X", val: "xyz", out: "78 79 7A" }, struct { fmt: string, val: any, out: string } { fmt: "%#x", val: "xyz", out: "0x78797a" }, struct { fmt: string, val: any, out: string } { fmt: "%#X", val: "xyz", out: "0X78797A" }, struct { fmt: string, val: any, out: string } { fmt: "%# x", val: "xyz", out: "0x78 0x79 0x7a" }, struct { fmt: string, val: any, out: string } { fmt: "%# X", val: "xyz", out: "0X78 0X79 0X7A" }, struct { fmt: string, val: any, out: string } { fmt: "%s", val: ("abc" as [byte]), out: "abc" }, struct { fmt: string, val: any, out: string } { fmt: "%s", val: ([byte; 3]) { 'a', 'b', 'c' }, out: "abc" }, struct { fmt: string, val: any, out: string } { fmt: "%s", val: (function() -> &[byte; 3] { let mutable v = ([byte; 3]) { 'a', 'b', 'c' }; return &v })(), out: "&abc" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: ("abc" as [byte]), out: "\"abc\"" }, struct { fmt: string, val: any, out: string } { fmt: "%x", val: ("abc" as [byte]), out: "616263" }, struct { fmt: string, val: any, out: string } { fmt: "%x", val: ("\xff\xf0\x0f\xff" as [byte]), out: "fff00fff" }, struct { fmt: string, val: any, out: string } { fmt: "%X", val: ("\xff\xf0\x0f\xff" as [byte]), out: "FFF00FFF" }, struct { fmt: string, val: any, out: string } { fmt: "%x", val: ("" as [byte]), out: "" }, struct { fmt: string, val: any, out: string } { fmt: "% x", val: ("" as [byte]), out: "" }, struct { fmt: string, val: any, out: string } { fmt: "%#x", val: ("" as [byte]), out: "" }, struct { fmt: string, val: any, out: string } { fmt: "%# x", val: ("" as [byte]), out: "" }, struct { fmt: string, val: any, out: string } { fmt: "%x", val: ("xyz" as [byte]), out: "78797a" }, struct { fmt: string, val: any, out: string } { fmt: "%X", val: ("xyz" as [byte]), out: "78797A" }, struct { fmt: string, val: any, out: string } { fmt: "% x", val: ("xyz" as [byte]), out: "78 79 7a" }, struct { fmt: string, val: any, out: string } { fmt: "% X", val: ("xyz" as [byte]), out: "78 79 7A" }, struct { fmt: string, val: any, out: string } { fmt: "%#x", val: ("xyz" as [byte]), out: "0x78797a" }, struct { fmt: string, val: any, out: string } { fmt: "%#X", val: ("xyz" as [byte]), out: "0X78797A" }, struct { fmt: string, val: any, out: string } { fmt: "%# x", val: ("xyz" as [byte]), out: "0x78 0x79 0x7a" }, struct { fmt: string, val: any, out: string } { fmt: "%# X", val: ("xyz" as [byte]), out: "0X78 0X79 0X7A" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: "", out: "\"\"" }, struct { fmt: string, val: any, out: string } { fmt: "%#q", val: "", out: "``" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: "\"", out: "\"\\\"\"" }, struct { fmt: string, val: any, out: string } { fmt: "%#q", val: "\"", out: "`\"`" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: "`", out: "\"" + "`" + "\"" }, struct { fmt: string, val: any, out: string } { fmt: "%#q", val: "`", out: "\"" + "`" + "\"" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: "\n", out: "\"\\n\"" }, struct { fmt: string, val: any, out: string } { fmt: "%#q", val: "\n", out: "\"\\n\"" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: "\\n", out: "\"\\\\n\"" }, struct { fmt: string, val: any, out: string } { fmt: "%#q", val: "\\n", out: "`\\n`" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: "abc", out: "\"abc\"" }, struct { fmt: string, val: any, out: string } { fmt: "%#q", val: "abc", out: "`abc`" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: "日本語", out: "\"日本語\"" }, struct { fmt: string, val: any, out: string } { fmt: "%+q", val: "日本語", out: "\"\\u65e5\\u672c\\u8a9e\"" }, struct { fmt: string, val: any, out: string } { fmt: "%#q", val: "日本語", out: "`日本語`" }, struct { fmt: string, val: any, out: string } { fmt: "%#+q", val: "日本語", out: "`日本語`" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: "\a\b\f\n\r\t\v\"\\", out: "\"\\a\\b\\f\\n\\r\\t\\v\\\"\\\\\"" }, struct { fmt: string, val: any, out: string } { fmt: "%+q", val: "\a\b\f\n\r\t\v\"\\", out: "\"\\a\\b\\f\\n\\r\\t\\v\\\"\\\\\"" }, struct { fmt: string, val: any, out: string } { fmt: "%#q", val: "\a\b\f\n\r\t\v\"\\", out: "\"\\a\\b\\f\\n\\r\\t\\v\\\"\\\\\"" }, struct { fmt: string, val: any, out: string } { fmt: "%#+q", val: "\a\b\f\n\r\t\v\"\\", out: "\"\\a\\b\\f\\n\\r\\t\\v\\\"\\\\\"" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: "☺", out: "\"☺\"" }, struct { fmt: string, val: any, out: string } { fmt: "% q", val: "☺", out: "\"☺\"" }, struct { fmt: string, val: any, out: string } { fmt: "%+q", val: "☺", out: "\"\\u263a\"" }, struct { fmt: string, val: any, out: string } { fmt: "%#q", val: "☺", out: "`☺`" }, struct { fmt: string, val: any, out: string } { fmt: "%#+q", val: "☺", out: "`☺`" }, struct { fmt: string, val: any, out: string } { fmt: "%10q", val: "⌘", out: "       \"⌘\"" }, struct { fmt: string, val: any, out: string } { fmt: "%+10q", val: "⌘", out: "  \"\\u2318\"" }, struct { fmt: string, val: any, out: string } { fmt: "%-10q", val: "⌘", out: "\"⌘\"       " }, struct { fmt: string, val: any, out: string } { fmt: "%+-10q", val: "⌘", out: "\"\\u2318\"  " }, struct { fmt: string, val: any, out: string } { fmt: "%010q", val: "⌘", out: "0000000\"⌘\"" }, struct { fmt: string, val: any, out: string } { fmt: "%+010q", val: "⌘", out: "00\"\\u2318\"" }, struct { fmt: string, val: any, out: string } { fmt: "%-010q", val: "⌘", out: "\"⌘\"       " }, struct { fmt: string, val: any, out: string } { fmt: "%+-010q", val: "⌘", out: "\"\\u2318\"  " }, struct { fmt: string, val: any, out: string } { fmt: "%#8q", val: "\n", out: "    \"\\n\"" }, struct { fmt: string, val: any, out: string } { fmt: "%#+8q", val: "\r", out: "    \"\\r\"" }, struct { fmt: string, val: any, out: string } { fmt: "%#-8q", val: "\t", out: "`	`     " }, struct { fmt: string, val: any, out: string } { fmt: "%#+-8q", val: "\b", out: "\"\\b\"    " }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: "abc\xffdef", out: "\"abc\\xffdef\"" }, struct { fmt: string, val: any, out: string } { fmt: "%+q", val: "abc\xffdef", out: "\"abc\\xffdef\"" }, struct { fmt: string, val: any, out: string } { fmt: "%#q", val: "abc\xffdef", out: "\"abc\\xffdef\"" }, struct { fmt: string, val: any, out: string } { fmt: "%#+q", val: "abc\xffdef", out: "\"abc\\xffdef\"" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: "\U0010ffff", out: "\"\\U0010ffff\"" }, struct { fmt: string, val: any, out: string } { fmt: "%+q", val: "\U0010ffff", out: "\"\\U0010ffff\"" }, struct { fmt: string, val: any, out: string } { fmt: "%#q", val: "\U0010ffff", out: "`􏿿`" }, struct { fmt: string, val: any, out: string } { fmt: "%#+q", val: "\U0010ffff", out: "`􏿿`" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: ((0x110000 as character) as string), out: "\"�\"" }, struct { fmt: string, val: any, out: string } { fmt: "%+q", val: ((0x110000 as character) as string), out: "\"\\ufffd\"" }, struct { fmt: string, val: any, out: string } { fmt: "%#q", val: ((0x110000 as character) as string), out: "`�`" }, struct { fmt: string, val: any, out: string } { fmt: "%#+q", val: ((0x110000 as character) as string), out: "`�`" }, struct { fmt: string, val: any, out: string } { fmt: "%c", val: ('x' as uint), out: "x" }, struct { fmt: string, val: any, out: string } { fmt: "%c", val: 0xe4, out: "ä" }, struct { fmt: string, val: any, out: string } { fmt: "%c", val: 0x672c, out: "本" }, struct { fmt: string, val: any, out: string } { fmt: "%c", val: '日', out: "日" }, struct { fmt: string, val: any, out: string } { fmt: "%.0c", val: '⌘', out: "⌘" }, struct { fmt: string, val: any, out: string } { fmt: "%3c", val: '⌘', out: "  ⌘" }, struct { fmt: string, val: any, out: string } { fmt: "%-3c", val: '⌘', out: "⌘  " }, struct { fmt: string, val: any, out: string } { fmt: "%c", val: '\U00000e00', out: "\u0e00" }, struct { fmt: string, val: any, out: string } { fmt: "%c", val: '\U0010ffff', out: "\U0010ffff" }, struct { fmt: string, val: any, out: string } { fmt: "%c", val: -1, out: "�" }, struct { fmt: string, val: any, out: string } { fmt: "%c", val: 0xDC80, out: "�" }, struct { fmt: string, val: any, out: string } { fmt: "%c", val: (0x110000 as character), out: "�" }, struct { fmt: string, val: any, out: string } { fmt: "%c", val: (0xFFFFFFFFF as int64), out: "�" }, struct { fmt: string, val: any, out: string } { fmt: "%c", val: (0xFFFFFFFFF as uint64), out: "�" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: (0 as uint), out: "'\\x00'" }, struct { fmt: string, val: any, out: string } { fmt: "%+q", val: (0 as uint), out: "'\\x00'" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: '"', out: "'\"'" }, struct { fmt: string, val: any, out: string } { fmt: "%+q", val: '"', out: "'\"'" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: '\'', out: "'\\''" }, struct { fmt: string, val: any, out: string } { fmt: "%+q", val: '\'', out: "'\\''" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: '`', out: "'`'" }, struct { fmt: string, val: any, out: string } { fmt: "%+q", val: '`', out: "'`'" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: 'x', out: "'x'" }, struct { fmt: string, val: any, out: string } { fmt: "%+q", val: 'x', out: "'x'" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: 'ÿ', out: "'ÿ'" }, struct { fmt: string, val: any, out: string } { fmt: "%+q", val: 'ÿ', out: "'\\u00ff'" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: '\n', out: "'\\n'" }, struct { fmt: string, val: any, out: string } { fmt: "%+q", val: '\n', out: "'\\n'" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: '☺', out: "'☺'" }, struct { fmt: string, val: any, out: string } { fmt: "%+q", val: '☺', out: "'\\u263a'" }, struct { fmt: string, val: any, out: string } { fmt: "% q", val: '☺', out: "'☺'" }, struct { fmt: string, val: any, out: string } { fmt: "%.0q", val: '☺', out: "'☺'" }, struct { fmt: string, val: any, out: string } { fmt: "%10q", val: '⌘', out: "       '⌘'" }, struct { fmt: string, val: any, out: string } { fmt: "%+10q", val: '⌘', out: "  '\\u2318'" }, struct { fmt: string, val: any, out: string } { fmt: "%-10q", val: '⌘', out: "'⌘'       " }, struct { fmt: string, val: any, out: string } { fmt: "%+-10q", val: '⌘', out: "'\\u2318'  " }, struct { fmt: string, val: any, out: string } { fmt: "%010q", val: '⌘', out: "0000000'⌘'" }, struct { fmt: string, val: any, out: string } { fmt: "%+010q", val: '⌘', out: "00'\\u2318'" }, struct { fmt: string, val: any, out: string } { fmt: "%-010q", val: '⌘', out: "'⌘'       " }, struct { fmt: string, val: any, out: string } { fmt: "%+-010q", val: '⌘', out: "'\\u2318'  " }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: '\U00000e00', out: "'\\u0e00'" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: '\U0010ffff', out: "'\\U0010ffff'" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: ((-1) as int32), out: "%!q(int32=-1)" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: 0xDC80, out: "'�'" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: (0x110000 as character), out: "%!q(int32=1,114,112)" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: (0xFFFFFFFFF as int64), out: "%!q(int64=68,719,476,735)" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: (0xFFFFFFFFF as uint64), out: "%!q(uint64=68,719,476,735)" }, struct { fmt: string, val: any, out: string } { fmt: "%5s", val: "abc", out: "  abc" }, struct { fmt: string, val: any, out: string } { fmt: "%2s", val: "\u263a", out: " ☺" }, struct { fmt: string, val: any, out: string } { fmt: "%-5s", val: "abc", out: "abc  " }, struct { fmt: string, val: any, out: string } { fmt: "%-8q", val: "abc", out: "\"abc\"   " }, struct { fmt: string, val: any, out: string } { fmt: "%05s", val: "abc", out: "00abc" }, struct { fmt: string, val: any, out: string } { fmt: "%08q", val: "abc", out: "000\"abc\"" }, struct { fmt: string, val: any, out: string } { fmt: "%5s", val: "abcdefghijklmnopqrstuvwxyz", out: "abcdefghijklmnopqrstuvwxyz" }, struct { fmt: string, val: any, out: string } { fmt: "%.5s", val: "abcdefghijklmnopqrstuvwxyz", out: "abcde" }, struct { fmt: string, val: any, out: string } { fmt: "%.0s", val: "日本語日本語", out: "" }, struct { fmt: string, val: any, out: string } { fmt: "%.5s", val: "日本語日本語", out: "日本語日本" }, struct { fmt: string, val: any, out: string } { fmt: "%.10s", val: "日本語日本語", out: "日本語日本語" }, struct { fmt: string, val: any, out: string } { fmt: "%.5s", val: ("日本語日本語" as [byte]), out: "日本語日本" }, struct { fmt: string, val: any, out: string } { fmt: "%.5q", val: "abcdefghijklmnopqrstuvwxyz", out: "\"abcde\"" }, struct { fmt: string, val: any, out: string } { fmt: "%.5x", val: "abcdefghijklmnopqrstuvwxyz", out: "6162636465" }, struct { fmt: string, val: any, out: string } { fmt: "%.5q", val: ("abcdefghijklmnopqrstuvwxyz" as [byte]), out: "\"abcde\"" }, struct { fmt: string, val: any, out: string } { fmt: "%.5x", val: ("abcdefghijklmnopqrstuvwxyz" as [byte]), out: "6162636465" }, struct { fmt: string, val: any, out: string } { fmt: "%.3q", val: "日本語日本語", out: "\"日本語\"" }, struct { fmt: string, val: any, out: string } { fmt: "%.3q", val: ("日本語日本語" as [byte]), out: "\"日本語\"" }, struct { fmt: string, val: any, out: string } { fmt: "%.1q", val: "日本語", out: "\"日\"" }, struct { fmt: string, val: any, out: string } { fmt: "%.1q", val: ("日本語" as [byte]), out: "\"日\"" }, struct { fmt: string, val: any, out: string } { fmt: "%.1x", val: "日本語", out: "e6" }, struct { fmt: string, val: any, out: string } { fmt: "%.1X", val: ("日本語" as [byte]), out: "E6" }, struct { fmt: string, val: any, out: string } { fmt: "%10.1q", val: "日本語日本語", out: "       \"日\"" }, struct { fmt: string, val: any, out: string } { fmt: "%10v", val: nil, out: "     <nil>" }, struct { fmt: string, val: any, out: string } { fmt: "%-10v", val: nil, out: "<nil>     " }, struct { fmt: string, val: any, out: string } { fmt: "%d", val: (12345 as uint), out: "12,345" }, struct { fmt: string, val: any, out: string } { fmt: "%d", val: ((-12345) as integer), out: "-12,345" }, struct { fmt: string, val: any, out: string } { fmt: "%d", val: ~(0 as uint8), out: "255" }, struct { fmt: string, val: any, out: string } { fmt: "%d", val: ~(0 as uint16), out: "65,535" }, struct { fmt: string, val: any, out: string } { fmt: "%d", val: ~(0 as uint32), out: "4,294,967,295" }, struct { fmt: string, val: any, out: string } { fmt: "%d", val: ~(0 as uint64), out: "18,446,744,073,709,551,615" }, struct { fmt: string, val: any, out: string } { fmt: "%d", val: ((-1 << 7) as int8), out: "-128" }, struct { fmt: string, val: any, out: string } { fmt: "%d", val: ((-1 << 15) as int16), out: "-32,768" }, struct { fmt: string, val: any, out: string } { fmt: "%d", val: ((-1 << 31) as int32), out: "-2,147,483,648" }, struct { fmt: string, val: any, out: string } { fmt: "%d", val: ((-1 << 63) as int64), out: "-9,223,372,036,854,775,808" }, struct { fmt: string, val: any, out: string } { fmt: "%.d", val: 0, out: "" }, struct { fmt: string, val: any, out: string } { fmt: "%.0d", val: 0, out: "" }, struct { fmt: string, val: any, out: string } { fmt: "%6.0d", val: 0, out: "      " }, struct { fmt: string, val: any, out: string } { fmt: "%06.0d", val: 0, out: "      " }, struct { fmt: string, val: any, out: string } { fmt: "% d", val: 12345, out: " 12,345" }, struct { fmt: string, val: any, out: string } { fmt: "%+d", val: 12345, out: "+12,345" }, struct { fmt: string, val: any, out: string } { fmt: "%+d", val: -12345, out: "-12,345" }, struct { fmt: string, val: any, out: string } { fmt: "%b", val: 7, out: "111" }, struct { fmt: string, val: any, out: string } { fmt: "%b", val: -6, out: "-110" }, struct { fmt: string, val: any, out: string } { fmt: "%b", val: ~(0 as uint32), out: "11111111111111111111111111111111" }, struct { fmt: string, val: any, out: string } { fmt: "%b", val: ~(0 as uint64), out: "1111111111111111111111111111111111111111111111111111111111111111" }, struct { fmt: string, val: any, out: string } { fmt: "%b", val: ((-1 << 63) as int64), out: zero_fill("-1", 63, "") }, struct { fmt: string, val: any, out: string } { fmt: "%o", val: 01234, out: "1234" }, struct { fmt: string, val: any, out: string } { fmt: "%#o", val: 01234, out: "01234" }, struct { fmt: string, val: any, out: string } { fmt: "%o", val: ~(0 as uint32), out: "37777777777" }, struct { fmt: string, val: any, out: string } { fmt: "%o", val: ~(0 as uint64), out: "1777777777777777777777" }, struct { fmt: string, val: any, out: string } { fmt: "%#X", val: 0, out: "0X0" }, struct { fmt: string, val: any, out: string } { fmt: "%x", val: 0x12abcdef, out: "12abcdef" }, struct { fmt: string, val: any, out: string } { fmt: "%X", val: 0x12abcdef, out: "12ABCDEF" }, struct { fmt: string, val: any, out: string } { fmt: "%x", val: ~(0 as uint32), out: "ffffffff" }, struct { fmt: string, val: any, out: string } { fmt: "%X", val: ~(0 as uint64), out: "FFFFFFFFFFFFFFFF" }, struct { fmt: string, val: any, out: string } { fmt: "%.20b", val: 7, out: "00000000000000000111" }, struct { fmt: string, val: any, out: string } { fmt: "%10d", val: 12345, out: "    12,345" }, struct { fmt: string, val: any, out: string } { fmt: "%10d", val: -12345, out: "   -12,345" }, struct { fmt: string, val: any, out: string } { fmt: "%+10d", val: 12345, out: "   +12,345" }, struct { fmt: string, val: any, out: string } { fmt: "%010d", val: 12345, out: "0,000,012,345" }, struct { fmt: string, val: any, out: string } { fmt: "%010d", val: -12345, out: "-0,000,012,345" }, struct { fmt: string, val: any, out: string } { fmt: "%20.8d", val: 1234, out: "          00,001,234" }, struct { fmt: string, val: any, out: string } { fmt: "%20.8d", val: -1234, out: "         -00,001,234" }, struct { fmt: string, val: any, out: string } { fmt: "%020.8d", val: 1234, out: "          00,001,234" }, struct { fmt: string, val: any, out: string } { fmt: "%020.8d", val: -1234, out: "         -00,001,234" }, struct { fmt: string, val: any, out: string } { fmt: "%-20.8d", val: 1234, out: "00,001,234          " }, struct { fmt: string, val: any, out: string } { fmt: "%-20.8d", val: -1234, out: "-00,001,234         " }, struct { fmt: string, val: any, out: string } { fmt: "%-#20.8x", val: 0x1234abc, out: "0x01234abc          " }, struct { fmt: string, val: any, out: string } { fmt: "%-#20.8X", val: 0x1234abc, out: "0X01234ABC          " }, struct { fmt: string, val: any, out: string } { fmt: "%-#20.8o", val: 01234, out: "00001234            " }, struct { fmt: string, val: any, out: string } { fmt: "%068d", val: 1, out: "00," + strings::repeat("000,", 21) + "001" }, struct { fmt: string, val: any, out: string } { fmt: "%068d", val: -1, out: "-00," + strings::repeat("000,", 21) + "001" }, struct { fmt: string, val: any, out: string } { fmt: "%#.68x", val: 42, out: zero_fill("0x", 68, "2a") }, struct { fmt: string, val: any, out: string } { fmt: "%.68d", val: -42, out: "-00," + strings::repeat("000,", 21) + "042" }, struct { fmt: string, val: any, out: string } { fmt: "%+.68d", val: 42, out: "+00," + strings::repeat("000,", 21) + "042" }, struct { fmt: string, val: any, out: string } { fmt: "% .68d", val: 42, out: " 00," + strings::repeat("000,", 21) + "042" }, struct { fmt: string, val: any, out: string } { fmt: "% +.68d", val: 42, out: "+00," + strings::repeat("000,", 21) + "042" }, struct { fmt: string, val: any, out: string } { fmt: "%U", val: 0, out: "U+0000" }, struct { fmt: string, val: any, out: string } { fmt: "%U", val: -1, out: "U+FFFFFFFFFFFFFFFF" }, struct { fmt: string, val: any, out: string } { fmt: "%U", val: '\n', out: "U+000A" }, struct { fmt: string, val: any, out: string } { fmt: "%#U", val: '\n', out: "U+000A" }, struct { fmt: string, val: any, out: string } { fmt: "%+U", val: 'x', out: "U+0078" }, struct { fmt: string, val: any, out: string } { fmt: "%# U", val: 'x', out: "U+0078 'x'" }, struct { fmt: string, val: any, out: string } { fmt: "%#.2U", val: 'x', out: "U+0078 'x'" }, struct { fmt: string, val: any, out: string } { fmt: "%U", val: '\u263a', out: "U+263A" }, struct { fmt: string, val: any, out: string } { fmt: "%#U", val: '\u263a', out: "U+263A '☺'" }, struct { fmt: string, val: any, out: string } { fmt: "%U", val: '\U0001D6C2', out: "U+1D6C2" }, struct { fmt: string, val: any, out: string } { fmt: "%#U", val: '\U0001D6C2', out: "U+1D6C2 '𝛂'" }, struct { fmt: string, val: any, out: string } { fmt: "%#14.6U", val: '⌘', out: "  U+002318 '⌘'" }, struct { fmt: string, val: any, out: string } { fmt: "%#-14.6U", val: '⌘', out: "U+002318 '⌘'  " }, struct { fmt: string, val: any, out: string } { fmt: "%#014.6U", val: '⌘', out: "  U+002318 '⌘'" }, struct { fmt: string, val: any, out: string } { fmt: "%#-014.6U", val: '⌘', out: "U+002318 '⌘'  " }, struct { fmt: string, val: any, out: string } { fmt: "%.68U", val: (42 as uint), out: zero_fill("U+", 68, "2A") }, struct { fmt: string, val: any, out: string } { fmt: "%#.68U", val: '日', out: zero_fill("U+", 68, "65E5") + " '日'" }, struct { fmt: string, val: any, out: string } { fmt: "%+.3e", val: 0.0, out: "+0.000×10⁰⁰" }, struct { fmt: string, val: any, out: string } { fmt: "%+.3e", val: 1.0, out: "+1.000×10⁰⁰" }, struct { fmt: string, val: any, out: string } { fmt: "%+.3f", val: -1.0, out: "-1.000" }, struct { fmt: string, val: any, out: string } { fmt: "%+.3F", val: -1.0, out: "-1.000" }, struct { fmt: string, val: any, out: string } { fmt: "%+.3F", val: ((-1.0) as float32), out: "-1.000" }, struct { fmt: string, val: any, out: string } { fmt: "%+07.2f", val: 1.0, out: "+001.00" }, struct { fmt: string, val: any, out: string } { fmt: "%+07.2f", val: -1.0, out: "-001.00" }, struct { fmt: string, val: any, out: string } { fmt: "%-07.2f", val: 1.0, out: "1.00   " }, struct { fmt: string, val: any, out: string } { fmt: "%-07.2f", val: -1.0, out: "-1.00  " }, struct { fmt: string, val: any, out: string } { fmt: "%+-07.2f", val: 1.0, out: "+1.00  " }, struct { fmt: string, val: any, out: string } { fmt: "%+-07.2f", val: -1.0, out: "-1.00  " }, struct { fmt: string, val: any, out: string } { fmt: "%-+07.2f", val: 1.0, out: "+1.00  " }, struct { fmt: string, val: any, out: string } { fmt: "%-+07.2f", val: -1.0, out: "-1.00  " }, struct { fmt: string, val: any, out: string } { fmt: "%+10.2f", val: +1.0, out: "     +1.00" }, struct { fmt: string, val: any, out: string } { fmt: "%+10.2f", val: -1.0, out: "     -1.00" }, struct { fmt: string, val: any, out: string } { fmt: "% .3E", val: -1.0, out: "-1.000×10⁰⁰" }, struct { fmt: string, val: any, out: string } { fmt: "% .3e", val: 1.0, out: " 1.000×10⁰⁰" }, struct { fmt: string, val: any, out: string } { fmt: "%+.3g", val: 0.0, out: "+0" }, struct { fmt: string, val: any, out: string } { fmt: "%+.3g", val: 1.0, out: "+1" }, struct { fmt: string, val: any, out: string } { fmt: "%+.3g", val: -1.0, out: "-1" }, struct { fmt: string, val: any, out: string } { fmt: "% .3g", val: -1.0, out: "-1" }, struct { fmt: string, val: any, out: string } { fmt: "% .3g", val: 1.0, out: " 1" }, struct { fmt: string, val: any, out: string } { fmt: "%b", val: (1.0 as float32), out: "8388608p-23" }, struct { fmt: string, val: any, out: string } { fmt: "%b", val: 1.0, out: "4503599627370496p-52" }, struct { fmt: string, val: any, out: string } { fmt: "%#g", val: 1e-323, out: "1.00000e-323" }, struct { fmt: string, val: any, out: string } { fmt: "%#g", val: -1.0, out: "-1.00000" }, struct { fmt: string, val: any, out: string } { fmt: "%#g", val: 1.1, out: "1.10000" }, struct { fmt: string, val: any, out: string } { fmt: "%#g", val: 123456.0, out: "123456." }, struct { fmt: string, val: any, out: string } { fmt: "%#g", val: 1234567.0, out: "1.234567e+06" }, struct { fmt: string, val: any, out: string } { fmt: "%#g", val: 1230000.0, out: "1.23000e+06" }, struct { fmt: string, val: any, out: string } { fmt: "%#g", val: 1000000.0, out: "1.00000e+06" }, struct { fmt: string, val: any, out: string } { fmt: "%#.0f", val: 1.0, out: "1." }, struct { fmt: string, val: any, out: string } { fmt: "%#.0e", val: 1.0, out: "1.e+00" }, struct { fmt: string, val: any, out: string } { fmt: "%#.0g", val: 1.0, out: "1." }, struct { fmt: string, val: any, out: string } { fmt: "%#.0g", val: 1100000.0, out: "1.e+06" }, struct { fmt: string, val: any, out: string } { fmt: "%#.4f", val: 1.0, out: "1.0000" }, struct { fmt: string, val: any, out: string } { fmt: "%#.4e", val: 1.0, out: "1.0000e+00" }, struct { fmt: string, val: any, out: string } { fmt: "%#.4g", val: 1.0, out: "1.000" }, struct { fmt: string, val: any, out: string } { fmt: "%#.4g", val: 100000.0, out: "1.000e+05" }, struct { fmt: string, val: any, out: string } { fmt: "%#.0f", val: 123.0, out: "123." }, struct { fmt: string, val: any, out: string } { fmt: "%#.0e", val: 123.0, out: "1.e+02" }, struct { fmt: string, val: any, out: string } { fmt: "%#.0g", val: 123.0, out: "1.e+02" }, struct { fmt: string, val: any, out: string } { fmt: "%#.4f", val: 123.0, out: "123.0000" }, struct { fmt: string, val: any, out: string } { fmt: "%#.4e", val: 123.0, out: "1.2300e+02" }, struct { fmt: string, val: any, out: string } { fmt: "%#.4g", val: 123.0, out: "123.0" }, struct { fmt: string, val: any, out: string } { fmt: "%#.4g", val: 123000.0, out: "1.230e+05" }, struct { fmt: string, val: any, out: string } { fmt: "%#9.4g", val: 1.0, out: "    1.000" }, struct { fmt: string, val: any, out: string } { fmt: "%#b", val: 1.0, out: "4503599627370496p-52" }, struct { fmt: string, val: any, out: string } { fmt: "%.4b", val: (1.0 as float32), out: "8388608p-23" }, struct { fmt: string, val: any, out: string } { fmt: "%.4b", val: -1.0, out: "-4503599627370496p-52" }, struct { fmt: string, val: any, out: string } { fmt: "%.68f", val: 1.0, out: zero_fill("1.", 68, "") }, struct { fmt: string, val: any, out: string } { fmt: "%.68f", val: -1.0, out: zero_fill("-1.", 68, "") }, struct { fmt: string, val: any, out: string } { fmt: "%f", val: pos_inf, out: "∞" }, struct { fmt: string, val: any, out: string } { fmt: "%.1f", val: neg_inf, out: "-∞" }, struct { fmt: string, val: any, out: string } { fmt: "% f", val: nan, out: "NaN" }, struct { fmt: string, val: any, out: string } { fmt: "%20f", val: pos_inf, out: "                   ∞" }, struct { fmt: string, val: any, out: string } { fmt: "% 20F", val: pos_inf, out: "                   ∞" }, struct { fmt: string, val: any, out: string } { fmt: "% 20e", val: neg_inf, out: "                  -∞" }, struct { fmt: string, val: any, out: string } { fmt: "%+20E", val: neg_inf, out: "                  -∞" }, struct { fmt: string, val: any, out: string } { fmt: "% +20g", val: neg_inf, out: "                  -∞" }, struct { fmt: string, val: any, out: string } { fmt: "%+-20G", val: pos_inf, out: "+∞                  " }, struct { fmt: string, val: any, out: string } { fmt: "%20e", val: nan, out: "                 NaN" }, struct { fmt: string, val: any, out: string } { fmt: "% +20E", val: nan, out: "                 NaN" }, struct { fmt: string, val: any, out: string } { fmt: "% -20g", val: nan, out: "NaN                 " }, struct { fmt: string, val: any, out: string } { fmt: "%+-20G", val: nan, out: "NaN                 " }, struct { fmt: string, val: any, out: string } { fmt: "%+020e", val: pos_inf, out: "                  +∞" }, struct { fmt: string, val: any, out: string } { fmt: "%-020f", val: neg_inf, out: "-∞                  " }, struct { fmt: string, val: any, out: string } { fmt: "%-020E", val: nan, out: "NaN                 " }, struct { fmt: string, val: any, out: string } { fmt: "%.f", val: 0i, out: "(0+0i)" }, struct { fmt: string, val: any, out: string } { fmt: "% .f", val: 0i, out: "( 0+0i)" }, struct { fmt: string, val: any, out: string } { fmt: "%+.f", val: 0i, out: "(+0+0i)" }, struct { fmt: string, val: any, out: string } { fmt: "% +.f", val: 0i, out: "(+0+0i)" }, struct { fmt: string, val: any, out: string } { fmt: "%+.3e", val: 0i, out: "(+0.000×10⁰⁰+0.000×10⁰⁰i)" }, struct { fmt: string, val: any, out: string } { fmt: "%+.3f", val: 0i, out: "(+0.000+0.000i)" }, struct { fmt: string, val: any, out: string } { fmt: "%+.3g", val: 0i, out: "(+0+0i)" }, struct { fmt: string, val: any, out: string } { fmt: "%+.3e", val: 1 + 2i, out: "(+1.000×10⁰⁰+2.000×10⁰⁰i)" }, struct { fmt: string, val: any, out: string } { fmt: "%+.3f", val: 1 + 2i, out: "(+1.000+2.000i)" }, struct { fmt: string, val: any, out: string } { fmt: "%+.3g", val: 1 + 2i, out: "(+1+2i)" }, struct { fmt: string, val: any, out: string } { fmt: "%.3e", val: 0i, out: "(0.000×10⁰⁰+0.000×10⁰⁰i)" }, struct { fmt: string, val: any, out: string } { fmt: "%.3f", val: 0i, out: "(0.000+0.000i)" }, struct { fmt: string, val: any, out: string } { fmt: "%.3F", val: 0i, out: "(0.000+0.000i)" }, struct { fmt: string, val: any, out: string } { fmt: "%.3F", val: (0i as complex64), out: "(0.000+0.000i)" }, struct { fmt: string, val: any, out: string } { fmt: "%.3g", val: 0i, out: "(0+0i)" }, struct { fmt: string, val: any, out: string } { fmt: "%.3e", val: 1 + 2i, out: "(1.000×10⁰⁰+2.000×10⁰⁰i)" }, struct { fmt: string, val: any, out: string } { fmt: "%.3f", val: 1 + 2i, out: "(1.000+2.000i)" }, struct { fmt: string, val: any, out: string } { fmt: "%.3g", val: 1 + 2i, out: "(1+2i)" }, struct { fmt: string, val: any, out: string } { fmt: "%.3e", val: -1 - 2i, out: "(-1.000×10⁰⁰-2.000×10⁰⁰i)" }, struct { fmt: string, val: any, out: string } { fmt: "%.3f", val: -1 - 2i, out: "(-1.000-2.000i)" }, struct { fmt: string, val: any, out: string } { fmt: "%.3g", val: -1 - 2i, out: "(-1-2i)" }, struct { fmt: string, val: any, out: string } { fmt: "% .3E", val: -1 - 2i, out: "(-1.000×10⁰⁰-2.000×10⁰⁰i)" }, struct { fmt: string, val: any, out: string } { fmt: "%+.3g", val: 1 + 2i, out: "(+1+2i)" }, struct { fmt: string, val: any, out: string } { fmt: "%+.3g", val: ((1 + 2i) as complex64), out: "(+1+2i)" }, struct { fmt: string, val: any, out: string } { fmt: "%#g", val: 1 + 2i, out: "(1.00000+2.00000i)" }, struct { fmt: string, val: any, out: string } { fmt: "%#g", val: 123456 + 789012i, out: "(123456.+789012.i)" }, struct { fmt: string, val: any, out: string } { fmt: "%#g", val: 1e-10i, out: "(0.00000+1.00000e-10i)" }, struct { fmt: string, val: any, out: string } { fmt: "%#g", val: -1e10 - 1.11e100i, out: "(-1.00000e+10-1.11000e+100i)" }, struct { fmt: string, val: any, out: string } { fmt: "%#.0f", val: 1.23 + 1.0i, out: "(1.+1.i)" }, struct { fmt: string, val: any, out: string } { fmt: "%#.0e", val: 1.23 + 1.0i, out: "(1.e+00+1.e+00i)" }, struct { fmt: string, val: any, out: string } { fmt: "%#.0g", val: 1.23 + 1.0i, out: "(1.+1.i)" }, struct { fmt: string, val: any, out: string } { fmt: "%#.0g", val: 0 + 100000i, out: "(0.+1.e+05i)" }, struct { fmt: string, val: any, out: string } { fmt: "%#.0g", val: 1230000 + 0i, out: "(1.e+06+0.i)" }, struct { fmt: string, val: any, out: string } { fmt: "%#.4f", val: 1 + 1.23i, out: "(1.0000+1.2300i)" }, struct { fmt: string, val: any, out: string } { fmt: "%#.4e", val: 123 + 1i, out: "(1.2300e+02+1.0000e+00i)" }, struct { fmt: string, val: any, out: string } { fmt: "%#.4g", val: 123 + 1.23i, out: "(123.0+1.230i)" }, struct { fmt: string, val: any, out: string } { fmt: "%#12.5g", val: 0 + 100000i, out: "(      0.0000 +1.0000e+05i)" }, struct { fmt: string, val: any, out: string } { fmt: "%#12.5g", val: 1230000 - 0i, out: "(  1.2300e+06     +0.0000i)" }, struct { fmt: string, val: any, out: string } { fmt: "%b", val: 1 + 2i, out: "(4503599627370496p-52+4503599627370496p-51i)" }, struct { fmt: string, val: any, out: string } { fmt: "%b", val: ((1 + 2i) as complex64), out: "(8388608p-23+8388608p-22i)" }, struct { fmt: string, val: any, out: string } { fmt: "%#b", val: 1 + 2i, out: "(4503599627370496p-52+4503599627370496p-51i)" }, struct { fmt: string, val: any, out: string } { fmt: "%.4b", val: 1 + 2i, out: "(4503599627370496p-52+4503599627370496p-51i)" }, struct { fmt: string, val: any, out: string } { fmt: "%.4b", val: ((1 + 2i) as complex64), out: "(8388608p-23+8388608p-22i)" }, struct { fmt: string, val: any, out: string } { fmt: "%f", val: complex(pos_inf, pos_inf), out: "(∞+∞i)" }, struct { fmt: string, val: any, out: string } { fmt: "%f", val: complex(neg_inf, neg_inf), out: "(-∞-∞i)" }, struct { fmt: string, val: any, out: string } { fmt: "%f", val: complex(nan, nan), out: "(NaN+NaNi)" }, struct { fmt: string, val: any, out: string } { fmt: "%.1f", val: complex(pos_inf, pos_inf), out: "(∞+∞i)" }, struct { fmt: string, val: any, out: string } { fmt: "% f", val: complex(pos_inf, pos_inf), out: "( ∞+∞i)" }, struct { fmt: string, val: any, out: string } { fmt: "% f", val: complex(neg_inf, neg_inf), out: "(-∞-∞i)" }, struct { fmt: string, val: any, out: string } { fmt: "% f", val: complex(nan, nan), out: "(NaN+NaNi)" }, struct { fmt: string, val: any, out: string } { fmt: "%8e", val: complex(pos_inf, pos_inf), out: "(       ∞      +∞i)" }, struct { fmt: string, val: any, out: string } { fmt: "% 8E", val: complex(pos_inf, pos_inf), out: "(       ∞      +∞i)" }, struct { fmt: string, val: any, out: string } { fmt: "%+8f", val: complex(neg_inf, neg_inf), out: "(      -∞      -∞i)" }, struct { fmt: string, val: any, out: string } { fmt: "% +8g", val: complex(neg_inf, neg_inf), out: "(      -∞      -∞i)" }, struct { fmt: string, val: any, out: string } { fmt: "% -8G", val: complex(nan, nan), out: "(NaN     +NaN    i)" }, struct { fmt: string, val: any, out: string } { fmt: "%+-8b", val: complex(nan, nan), out: "(+NaN    +NaN    i)" }, struct { fmt: string, val: any, out: string } { fmt: "%08f", val: complex(pos_inf, pos_inf), out: "(       ∞      +∞i)" }, struct { fmt: string, val: any, out: string } { fmt: "%-08g", val: complex(neg_inf, neg_inf), out: "(-∞      -∞      i)" }, struct { fmt: string, val: any, out: string } { fmt: "%-08G", val: complex(nan, nan), out: "(NaN     +NaN    i)" }, struct { fmt: string, val: any, out: string } { fmt: "%e", val: 1.0, out: "1.000000×10⁰⁰" }, struct { fmt: string, val: any, out: string } { fmt: "%e", val: 1234.5678e3, out: "1.234568×10⁰⁶" }, struct { fmt: string, val: any, out: string } { fmt: "%e", val: 1234.5678e-8, out: "1.234568×10⁻⁰⁵" }, struct { fmt: string, val: any, out: string } { fmt: "%e", val: -7.0, out: "-7.000000×10⁰⁰" }, struct { fmt: string, val: any, out: string } { fmt: "%e", val: -1e-9, out: "-1.000000×10⁻⁰⁹" }, struct { fmt: string, val: any, out: string } { fmt: "%f", val: 1234.5678e3, out: "1,234,567.800000" }, struct { fmt: string, val: any, out: string } { fmt: "%f", val: 1234.5678e-8, out: "0.000012" }, struct { fmt: string, val: any, out: string } { fmt: "%f", val: -7.0, out: "-7.000000" }, struct { fmt: string, val: any, out: string } { fmt: "%f", val: -1e-9, out: "-0.000000" }, struct { fmt: string, val: any, out: string } { fmt: "%g", val: 1234.5678e3, out: "1.2345678×10⁰⁶" }, struct { fmt: string, val: any, out: string } { fmt: "%g", val: (1234.5678e3 as float32), out: "1.2345678×10⁰⁶" }, struct { fmt: string, val: any, out: string } { fmt: "%g", val: 1234.5678e-8, out: "1.2345678×10⁻⁰⁵" }, struct { fmt: string, val: any, out: string } { fmt: "%g", val: -7.0, out: "-7" }, struct { fmt: string, val: any, out: string } { fmt: "%g", val: -1e-9, out: "-1×10⁻⁰⁹" }, struct { fmt: string, val: any, out: string } { fmt: "%g", val: ((-1e-9) as float32), out: "-1×10⁻⁰⁹" }, struct { fmt: string, val: any, out: string } { fmt: "%E", val: 1.0, out: "1.000000×10⁰⁰" }, struct { fmt: string, val: any, out: string } { fmt: "%E", val: 1234.5678e3, out: "1.234568×10⁰⁶" }, struct { fmt: string, val: any, out: string } { fmt: "%E", val: 1234.5678e-8, out: "1.234568×10⁻⁰⁵" }, struct { fmt: string, val: any, out: string } { fmt: "%E", val: -7.0, out: "-7.000000×10⁰⁰" }, struct { fmt: string, val: any, out: string } { fmt: "%E", val: -1e-9, out: "-1.000000×10⁻⁰⁹" }, struct { fmt: string, val: any, out: string } { fmt: "%G", val: 1234.5678e3, out: "1.2345678×10⁰⁶" }, struct { fmt: string, val: any, out: string } { fmt: "%G", val: (1234.5678e3 as float32), out: "1.2345678×10⁰⁶" }, struct { fmt: string, val: any, out: string } { fmt: "%G", val: 1234.5678e-8, out: "1.2345678×10⁻⁰⁵" }, struct { fmt: string, val: any, out: string } { fmt: "%G", val: -7.0, out: "-7" }, struct { fmt: string, val: any, out: string } { fmt: "%G", val: -1e-9, out: "-1×10⁻⁰⁹" }, struct { fmt: string, val: any, out: string } { fmt: "%G", val: ((-1e-9) as float32), out: "-1×10⁻⁰⁹" }, struct { fmt: string, val: any, out: string } { fmt: "%20.5s", val: "qwertyuiop", out: "               qwert" }, struct { fmt: string, val: any, out: string } { fmt: "%.5s", val: "qwertyuiop", out: "qwert" }, struct { fmt: string, val: any, out: string } { fmt: "%-20.5s", val: "qwertyuiop", out: "qwert               " }, struct { fmt: string, val: any, out: string } { fmt: "%20c", val: 'x', out: "                   x" }, struct { fmt: string, val: any, out: string } { fmt: "%-20c", val: 'x', out: "x                   " }, struct { fmt: string, val: any, out: string } { fmt: "%20.6e", val: 1.2345e3, out: "       1.234500×10⁰³" }, struct { fmt: string, val: any, out: string } { fmt: "%20.6e", val: 1.2345e-3, out: "      1.234500×10⁻⁰³" }, struct { fmt: string, val: any, out: string } { fmt: "%20e", val: 1.2345e3, out: "       1.234500×10⁰³" }, struct { fmt: string, val: any, out: string } { fmt: "%20e", val: 1.2345e-3, out: "      1.234500×10⁻⁰³" }, struct { fmt: string, val: any, out: string } { fmt: "%20.8e", val: 1.2345e3, out: "     1.23450000×10⁰³" }, struct { fmt: string, val: any, out: string } { fmt: "%20f", val: 1.23456789e3, out: "        1,234.567890" }, struct { fmt: string, val: any, out: string } { fmt: "%20f", val: 1.23456789e-3, out: "            0.001235" }, struct { fmt: string, val: any, out: string } { fmt: "%20f", val: 12345678901.23456789, out: "12,345,678,901.234568" }, struct { fmt: string, val: any, out: string } { fmt: "%-20f", val: 1.23456789e3, out: "1,234.567890        " }, struct { fmt: string, val: any, out: string } { fmt: "%20.8f", val: 1.23456789e3, out: "      1,234.56789000" }, struct { fmt: string, val: any, out: string } { fmt: "%20.8f", val: 1.23456789e-3, out: "          0.00123457" }, struct { fmt: string, val: any, out: string } { fmt: "%g", val: 1.23456789e3, out: "1,234.56789" }, struct { fmt: string, val: any, out: string } { fmt: "%g", val: 1.23456789e-3, out: "0.00123456789" }, struct { fmt: string, val: any, out: string } { fmt: "%g", val: 1.23456789e20, out: "1.23456789×10²⁰" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: array, out: "[1 2 3 4 5]" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: iarray, out: "[1 hello 2.5 <nil>]" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: barray, out: "[1 2 3 4 5]" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: &array, out: "&[1 2 3 4 5]" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: &iarray, out: "&[1 hello 2.5 <nil>]" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: &barray, out: "&[1 2 3 4 5]" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: slice, out: "[1 2 3 4 5]" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: islice, out: "[1 hello 2.5 <nil>]" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: bslice, out: "[1 2 3 4 5]" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: &slice, out: "&[1 2 3 4 5]" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: &islice, out: "&[1 hello 2.5 <nil>]" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: &bslice, out: "&[1 2 3 4 5]" }, struct { fmt: string, val: any, out: string } { fmt: "%b", val: ([byte; 3]) { 65, 66, 67 }, out: "[1000001 1000010 1000011]" }, struct { fmt: string, val: any, out: string } { fmt: "%c", val: ([byte; 3]) { 65, 66, 67 }, out: "[A B C]" }, struct { fmt: string, val: any, out: string } { fmt: "%d", val: ([byte; 3]) { 65, 66, 67 }, out: "[65 66 67]" }, struct { fmt: string, val: any, out: string } { fmt: "%o", val: ([byte; 3]) { 65, 66, 67 }, out: "[101 102 103]" }, struct { fmt: string, val: any, out: string } { fmt: "%U", val: ([byte; 3]) { 65, 66, 67 }, out: "[U+0041 U+0042 U+0043]" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: ([byte; 3]) { 65, 66, 67 }, out: "[65 66 67]" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: ([byte; 1]) { 123 }, out: "[123]" }, struct { fmt: string, val: any, out: string } { fmt: "%012v", val: ([byte])::with_length(0), out: "[]" }, struct { fmt: string, val: any, out: string } { fmt: "%#012v", val: ([byte])::with_length(0), out: "[]byte{}" }, struct { fmt: string, val: any, out: string } { fmt: "%6v", val: ([byte]) { 1, 11, 111 }, out: "[     1     11    111]" }, struct { fmt: string, val: any, out: string } { fmt: "%06v", val: ([byte]) { 1, 11, 111 }, out: "[000001 000011 000111]" }, struct { fmt: string, val: any, out: string } { fmt: "%-6v", val: ([byte]) { 1, 11, 111 }, out: "[1      11     111   ]" }, struct { fmt: string, val: any, out: string } { fmt: "%-06v", val: ([byte]) { 1, 11, 111 }, out: "[1      11     111   ]" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: ([byte]) { 1, 11, 111 }, out: "[]byte{0x1, 0xb, 0x6f}" }, struct { fmt: string, val: any, out: string } { fmt: "%#6v", val: ([byte]) { 1, 11, 111 }, out: "[]byte{   0x1,    0xb,   0x6f}" }, struct { fmt: string, val: any, out: string } { fmt: "%#06v", val: ([byte]) { 1, 11, 111 }, out: "[]byte{0x000001, 0x00000b, 0x00006f}" }, struct { fmt: string, val: any, out: string } { fmt: "%#-6v", val: ([byte]) { 1, 11, 111 }, out: "[]byte{0x1   , 0xb   , 0x6f  }" }, struct { fmt: string, val: any, out: string } { fmt: "%#-06v", val: ([byte]) { 1, 11, 111 }, out: "[]byte{0x1   , 0xb   , 0x6f  }" }, struct { fmt: string, val: any, out: string } { fmt: "% v", val: ([byte]) { 1, 11, 111 }, out: "[ 1  11  111]" }, struct { fmt: string, val: any, out: string } { fmt: "%+v", val: ([byte; 3]) { 1, 11, 111 }, out: "[1 11 111]" }, struct { fmt: string, val: any, out: string } { fmt: "%# -6v", val: ([byte]) { 1, 11, 111 }, out: "[]byte{ 0x1  ,  0xb  ,  0x6f }" }, struct { fmt: string, val: any, out: string } { fmt: "%#+-6v", val: ([byte; 3]) { 1, 11, 111 }, out: "[3]uint8{0x1   , 0xb   , 0x6f  }" }, struct { fmt: string, val: any, out: string } { fmt: "% d", val: ([byte]) { 1, 11, 111 }, out: "[ 1  11  111]" }, struct { fmt: string, val: any, out: string } { fmt: "%+d", val: ([byte; 3]) { 1, 11, 111 }, out: "[+1 +11 +111]" }, struct { fmt: string, val: any, out: string } { fmt: "%# -6d", val: ([byte]) { 1, 11, 111 }, out: "[ 1      11     111  ]" }, struct { fmt: string, val: any, out: string } { fmt: "%#+-6d", val: ([byte; 3]) { 1, 11, 111 }, out: "[+1     +11    +111  ]" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: 1.2345678, out: "1.2345678" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: (1.2345678 as float32), out: "1.2345678" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: 1 + 2i, out: "(1+2i)" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: ((1 + 2i) as complex64), out: "(1+2i)" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: A { i: 1, j: 2, s: "a", x: ([integer]) { 1, 2 } }, out: "{1 2 a [1 2]}" }, struct { fmt: string, val: any, out: string } { fmt: "%+v", val: A { i: 1, j: 2, s: "a", x: ([integer]) { 1, 2 } }, out: "{i:1 j:2 s:a x:[1 2]}" }, struct { fmt: string, val: any, out: string } { fmt: "%+v", val: B { i: 1, j: 2 }, out: "{i:<1> j:2}" }, struct { fmt: string, val: any, out: string } { fmt: "%+v", val: C { i: 1, B: B { i: 2, j: 3 } }, out: "{i:1 B:{i:<2> j:3}}" }, struct { fmt: string, val: any, out: string } { fmt: "%s", val: (23 as I), out: "<23>" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: (23 as I), out: "\"<23>\"" }, struct { fmt: string, val: any, out: string } { fmt: "%x", val: (23 as I), out: "3c32333e" }, struct { fmt: string, val: any, out: string } { fmt: "%#x", val: (23 as I), out: "0x3c32333e" }, struct { fmt: string, val: any, out: string } { fmt: "%# x", val: (23 as I), out: "0x3c 0x32 0x33 0x3e" }, struct { fmt: string, val: any, out: string } { fmt: "%d", val: (23 as I), out: "23" }, struct { fmt: string, val: any, out: string } { fmt: "%s", val: reflect::value_of((23 as I)), out: "<23>" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: A { i: 1, j: 2, s: "a", x: ([integer]) { 1, 2 } }, out: "message.A{i:1, j:0x2, s:\"a\", x:[]int{1, 2}}" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: new(byte), out: "(*uint8)(0xPTR)" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: test_fmt_interface, out: "(func(*testing.T))(0xPTR)" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: Channel<integer>::new(), out: "(chan int)(0xPTR)" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: (((1 << 64) - 1) as uint64), out: "0xffffffffffffffff" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: 1000000000, out: "1000000000" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: ({string: integer}) { "a": 1 }, out: "map[string]int{\"a\":1}" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: ({string: B}) { "a": B { i: 1, j: 2 } }, out: "map[string]message.B{\"a\":message.B{i:1, j:2}}" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: ([string]) { "a", "b" }, out: "[]string{\"a\", \"b\"}" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: SI {}, out: "message.SI{i:interface {}(nil)}" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: (nil as [integer]), out: "[]int(nil)" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: ([integer])::with_length(0), out: "[]int{}" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: array, out: "[5]int{1, 2, 3, 4, 5}" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: &array, out: "&[5]int{1, 2, 3, 4, 5}" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: iarray, out: "[4]interface {}{1, \"hello\", 2.5, interface {}(nil)}" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: &iarray, out: "&[4]interface {}{1, \"hello\", 2.5, interface {}(nil)}" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: (nil as {integer: byte}), out: "map[int]uint8(nil)" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: ({integer: byte})::new(), out: "map[int]uint8{}" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: "foo", out: "\"foo\"" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: barray, out: "[5]message.RenamedUint8{0x1, 0x2, 0x3, 0x4, 0x5}" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: bslice, out: "[]message.RenamedUint8{0x1, 0x2, 0x3, 0x4, 0x5}" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: (nil as [int32]), out: "[]int32(nil)" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: 1.2345678, out: "1.2345678" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: (1.2345678 as float32), out: "1.2345678" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: (nil as [byte]), out: "[]byte(nil)" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: (nil as [uint8]), out: "[]byte(nil)" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: ([byte])::with_length(0), out: "[]byte{}" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: ([uint8])::with_length(0), out: "[]byte{}" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: reflect::value_of(([byte])::with_length(0)), out: "[]uint8{}" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: reflect::value_of(([uint8])::with_length(0)), out: "[]uint8{}" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: (function() -> &[byte] { let mutable v = ([byte])::with_length(0); return &v })(), out: "&[]uint8{}" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: (function() -> &[byte] { let mutable v = ([byte])::with_length(0); return &v })(), out: "&[]uint8{}" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: ([byte; 3])::zero(), out: "[3]uint8{0x0, 0x0, 0x0}" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: ([uint8; 3])::zero(), out: "[3]uint8{0x0, 0x0, 0x0}" }, struct { fmt: string, val: any, out: string } { fmt: "%#x", val: ([integer]) { 1, 2, 15 }, out: "[0x1 0x2 0xf]" }, struct { fmt: string, val: any, out: string } { fmt: "%x", val: ([integer]) { 1, 2, 15 }, out: "[1 2 f]" }, struct { fmt: string, val: any, out: string } { fmt: "%d", val: ([integer]) { 1, 2, 15 }, out: "[1 2 15]" }, struct { fmt: string, val: any, out: string } { fmt: "%d", val: ([byte]) { 1, 2, 15 }, out: "[1 2 15]" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: ([string]) { "a", "b" }, out: "[\"a\" \"b\"]" }, struct { fmt: string, val: any, out: string } { fmt: "% 02x", val: ([byte]) { 1 }, out: "01" }, struct { fmt: string, val: any, out: string } { fmt: "% 02x", val: ([byte]) { 1, 2, 3 }, out: "01 02 03" }, struct { fmt: string, val: any, out: string } { fmt: "%2x", val: ([byte])::with_length(0), out: "  " }, struct { fmt: string, val: any, out: string } { fmt: "%#2x", val: ([byte])::with_length(0), out: "  " }, struct { fmt: string, val: any, out: string } { fmt: "% 02x", val: ([byte])::with_length(0), out: "00" }, struct { fmt: string, val: any, out: string } { fmt: "%# 02x", val: ([byte])::with_length(0), out: "00" }, struct { fmt: string, val: any, out: string } { fmt: "%-2x", val: ([byte])::with_length(0), out: "  " }, struct { fmt: string, val: any, out: string } { fmt: "%-02x", val: ([byte])::with_length(0), out: "  " }, struct { fmt: string, val: any, out: string } { fmt: "%8x", val: ([byte]) { 0xab }, out: "      ab" }, struct { fmt: string, val: any, out: string } { fmt: "% 8x", val: ([byte]) { 0xab }, out: "      ab" }, struct { fmt: string, val: any, out: string } { fmt: "%#8x", val: ([byte]) { 0xab }, out: "    0xab" }, struct { fmt: string, val: any, out: string } { fmt: "%# 8x", val: ([byte]) { 0xab }, out: "    0xab" }, struct { fmt: string, val: any, out: string } { fmt: "%08x", val: ([byte]) { 0xab }, out: "000000ab" }, struct { fmt: string, val: any, out: string } { fmt: "% 08x", val: ([byte]) { 0xab }, out: "000000ab" }, struct { fmt: string, val: any, out: string } { fmt: "%#08x", val: ([byte]) { 0xab }, out: "00000xab" }, struct { fmt: string, val: any, out: string } { fmt: "%# 08x", val: ([byte]) { 0xab }, out: "00000xab" }, struct { fmt: string, val: any, out: string } { fmt: "%10x", val: ([byte]) { 0xab, 0xcd }, out: "      abcd" }, struct { fmt: string, val: any, out: string } { fmt: "% 10x", val: ([byte]) { 0xab, 0xcd }, out: "     ab cd" }, struct { fmt: string, val: any, out: string } { fmt: "%#10x", val: ([byte]) { 0xab, 0xcd }, out: "    0xabcd" }, struct { fmt: string, val: any, out: string } { fmt: "%# 10x", val: ([byte]) { 0xab, 0xcd }, out: " 0xab 0xcd" }, struct { fmt: string, val: any, out: string } { fmt: "%010x", val: ([byte]) { 0xab, 0xcd }, out: "000000abcd" }, struct { fmt: string, val: any, out: string } { fmt: "% 010x", val: ([byte]) { 0xab, 0xcd }, out: "00000ab cd" }, struct { fmt: string, val: any, out: string } { fmt: "%#010x", val: ([byte]) { 0xab, 0xcd }, out: "00000xabcd" }, struct { fmt: string, val: any, out: string } { fmt: "%# 010x", val: ([byte]) { 0xab, 0xcd }, out: "00xab 0xcd" }, struct { fmt: string, val: any, out: string } { fmt: "%-10X", val: ([byte]) { 0xab }, out: "AB        " }, struct { fmt: string, val: any, out: string } { fmt: "% -010X", val: ([byte]) { 0xab }, out: "AB        " }, struct { fmt: string, val: any, out: string } { fmt: "%#-10X", val: ([byte]) { 0xab, 0xcd }, out: "0XABCD    " }, struct { fmt: string, val: any, out: string } { fmt: "%# -010X", val: ([byte]) { 0xab, 0xcd }, out: "0XAB 0XCD " }, struct { fmt: string, val: any, out: string } { fmt: "%2x", val: "", out: "  " }, struct { fmt: string, val: any, out: string } { fmt: "%#2x", val: "", out: "  " }, struct { fmt: string, val: any, out: string } { fmt: "% 02x", val: "", out: "00" }, struct { fmt: string, val: any, out: string } { fmt: "%# 02x", val: "", out: "00" }, struct { fmt: string, val: any, out: string } { fmt: "%-2x", val: "", out: "  " }, struct { fmt: string, val: any, out: string } { fmt: "%-02x", val: "", out: "  " }, struct { fmt: string, val: any, out: string } { fmt: "%8x", val: "\xab", out: "      ab" }, struct { fmt: string, val: any, out: string } { fmt: "% 8x", val: "\xab", out: "      ab" }, struct { fmt: string, val: any, out: string } { fmt: "%#8x", val: "\xab", out: "    0xab" }, struct { fmt: string, val: any, out: string } { fmt: "%# 8x", val: "\xab", out: "    0xab" }, struct { fmt: string, val: any, out: string } { fmt: "%08x", val: "\xab", out: "000000ab" }, struct { fmt: string, val: any, out: string } { fmt: "% 08x", val: "\xab", out: "000000ab" }, struct { fmt: string, val: any, out: string } { fmt: "%#08x", val: "\xab", out: "00000xab" }, struct { fmt: string, val: any, out: string } { fmt: "%# 08x", val: "\xab", out: "00000xab" }, struct { fmt: string, val: any, out: string } { fmt: "%10x", val: "\xab\xcd", out: "      abcd" }, struct { fmt: string, val: any, out: string } { fmt: "% 10x", val: "\xab\xcd", out: "     ab cd" }, struct { fmt: string, val: any, out: string } { fmt: "%#10x", val: "\xab\xcd", out: "    0xabcd" }, struct { fmt: string, val: any, out: string } { fmt: "%# 10x", val: "\xab\xcd", out: " 0xab 0xcd" }, struct { fmt: string, val: any, out: string } { fmt: "%010x", val: "\xab\xcd", out: "000000abcd" }, struct { fmt: string, val: any, out: string } { fmt: "% 010x", val: "\xab\xcd", out: "00000ab cd" }, struct { fmt: string, val: any, out: string } { fmt: "%#010x", val: "\xab\xcd", out: "00000xabcd" }, struct { fmt: string, val: any, out: string } { fmt: "%# 010x", val: "\xab\xcd", out: "00xab 0xcd" }, struct { fmt: string, val: any, out: string } { fmt: "%-10X", val: "\xab", out: "AB        " }, struct { fmt: string, val: any, out: string } { fmt: "% -010X", val: "\xab", out: "AB        " }, struct { fmt: string, val: any, out: string } { fmt: "%#-10X", val: "\xab\xcd", out: "0XABCD    " }, struct { fmt: string, val: any, out: string } { fmt: "%# -010X", val: "\xab\xcd", out: "0XAB 0XCD " }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: (true as RenamedBool), out: "true" }, struct { fmt: string, val: any, out: string } { fmt: "%d", val: (true as RenamedBool), out: "%!d(message.RenamedBool=true)" }, struct { fmt: string, val: any, out: string } { fmt: "%o", val: (8 as RenamedInt), out: "10" }, struct { fmt: string, val: any, out: string } { fmt: "%d", val: ((-9) as RenamedInt8), out: "-9" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: (10 as RenamedInt16), out: "10" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: ((-11) as RenamedInt32), out: "-11" }, struct { fmt: string, val: any, out: string } { fmt: "%X", val: (255 as RenamedInt64), out: "FF" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: (13 as RenamedUint), out: "13" }, struct { fmt: string, val: any, out: string } { fmt: "%o", val: (14 as RenamedUint8), out: "16" }, struct { fmt: string, val: any, out: string } { fmt: "%X", val: (15 as RenamedUint16), out: "F" }, struct { fmt: string, val: any, out: string } { fmt: "%d", val: (16 as RenamedUint32), out: "16" }, struct { fmt: string, val: any, out: string } { fmt: "%X", val: (17 as RenamedUint64), out: "11" }, struct { fmt: string, val: any, out: string } { fmt: "%o", val: (18 as RenamedUintptr), out: "22" }, struct { fmt: string, val: any, out: string } { fmt: "%x", val: ("thing" as RenamedString), out: "7468696e67" }, struct { fmt: string, val: any, out: string } { fmt: "%d", val: (([byte]) { 1, 2, 15 } as RenamedBytes), out: "[1 2 15]" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: (("hello" as [byte]) as RenamedBytes), out: "\"hello\"" }, struct { fmt: string, val: any, out: string } { fmt: "%x", val: ([RenamedUint8]) { 'h', 'e', 'l', 'l', 'o' }, out: "68656c6c6f" }, struct { fmt: string, val: any, out: string } { fmt: "%X", val: ([RenamedUint8]) { 'h', 'e', 'l', 'l', 'o' }, out: "68656C6C6F" }, struct { fmt: string, val: any, out: string } { fmt: "%s", val: ([RenamedUint8]) { 'h', 'e', 'l', 'l', 'o' }, out: "hello" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: ([RenamedUint8]) { 'h', 'e', 'l', 'l', 'o' }, out: "\"hello\"" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: (22 as RenamedFloat32), out: "22" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: (33 as RenamedFloat64), out: "33" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: ((3 + 4i) as RenamedComplex64), out: "(3+4i)" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: ((4 - 3i) as RenamedComplex128), out: "(4-3i)" }, struct { fmt: string, val: any, out: string } { fmt: "%x", val: (1 as F), out: "<x=F(1)>" }, struct { fmt: string, val: any, out: string } { fmt: "%x", val: (2 as G), out: "2" }, struct { fmt: string, val: any, out: string } { fmt: "%+v", val: S { f: (4 as F), g: (5 as G) }, out: "{f:<v=F(4)> g:5}" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: (6 as G), out: "GoString(6)" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: S { f: (7 as F), g: (8 as G) }, out: "message.S{f:<v=F(7)>, g:GoString(8)}" }, struct { fmt: string, val: any, out: string } { fmt: "%T", val: (0 as byte), out: "uint8" }, struct { fmt: string, val: any, out: string } { fmt: "%T", val: reflect::value_of(nil), out: "reflect.Value" }, struct { fmt: string, val: any, out: string } { fmt: "%T", val: (4 - 3i), out: "complex128" }, struct { fmt: string, val: any, out: string } { fmt: "%T", val: ((4 - 3i) as RenamedComplex128), out: "message.RenamedComplex128" }, struct { fmt: string, val: any, out: string } { fmt: "%T", val: int_var, out: "int" }, struct { fmt: string, val: any, out: string } { fmt: "%6T", val: &int_var, out: "  *int" }, struct { fmt: string, val: any, out: string } { fmt: "%10T", val: nil, out: "     <nil>" }, struct { fmt: string, val: any, out: string } { fmt: "%-10T", val: nil, out: "<nil>     " }, struct { fmt: string, val: any, out: string } { fmt: "%p", val: (nil as (&integer)), out: "0x0" }, struct { fmt: string, val: any, out: string } { fmt: "%#p", val: (nil as (&integer)), out: "0" }, struct { fmt: string, val: any, out: string } { fmt: "%p", val: &int_var, out: "0xPTR" }, struct { fmt: string, val: any, out: string } { fmt: "%#p", val: &int_var, out: "PTR" }, struct { fmt: string, val: any, out: string } { fmt: "%p", val: &array, out: "0xPTR" }, struct { fmt: string, val: any, out: string } { fmt: "%p", val: &slice, out: "0xPTR" }, struct { fmt: string, val: any, out: string } { fmt: "%8.2p", val: (nil as (&integer)), out: "    0x00" }, struct { fmt: string, val: any, out: string } { fmt: "%-20.16p", val: &int_var, out: "0xPTR  " }, struct { fmt: string, val: any, out: string } { fmt: "%p", val: Channel<integer>::new(), out: "0xPTR" }, struct { fmt: string, val: any, out: string } { fmt: "%p", val: ({integer: integer})::new(), out: "0xPTR" }, struct { fmt: string, val: any, out: string } { fmt: "%p", val: function() {
}, out: "0xPTR" }, struct { fmt: string, val: any, out: string } { fmt: "%p", val: 27, out: "%!p(int=27)" }, struct { fmt: string, val: any, out: string } { fmt: "%p", val: nil, out: "%!p(<nil>)" }, struct { fmt: string, val: any, out: string } { fmt: "%#p", val: nil, out: "%!p(<nil>)" }, struct { fmt: string, val: any, out: string } { fmt: "%b", val: &int_var, out: "PTR_b" }, struct { fmt: string, val: any, out: string } { fmt: "%d", val: &int_var, out: "PTR_d" }, struct { fmt: string, val: any, out: string } { fmt: "%o", val: &int_var, out: "PTR_o" }, struct { fmt: string, val: any, out: string } { fmt: "%x", val: &int_var, out: "PTR_x" }, struct { fmt: string, val: any, out: string } { fmt: "%X", val: &int_var, out: "PTR_X" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: nil, out: "<nil>" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: nil, out: "<nil>" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: (nil as (&integer)), out: "<nil>" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: (nil as (&integer)), out: "(*int)(nil)" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: &int_var, out: "0xPTR" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: &int_var, out: "(*int)(0xPTR)" }, struct { fmt: string, val: any, out: string } { fmt: "%8.2v", val: (nil as (&integer)), out: "   <nil>" }, struct { fmt: string, val: any, out: string } { fmt: "%-20.16v", val: &int_var, out: "0xPTR  " }, struct { fmt: string, val: any, out: string } { fmt: "%s", val: &p_value, out: "String(p)" }, struct { fmt: string, val: any, out: string } { fmt: "%p", val: &p_value, out: "0xPTR" }, struct { fmt: string, val: any, out: string } { fmt: "%s", val: time::Time {}.month(), out: "January" }, struct { fmt: string, val: any, out: string } { fmt: "%d", val: time::Time {}.month(), out: "1" }, struct { fmt: string, val: any, out: string } { fmt: "%s %", val: "hello", out: "hello %!(NOVERB)" }, struct { fmt: string, val: any, out: string } { fmt: "%s %.2", val: "hello", out: "hello %!(NOVERB)" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: ({float: integer}) { nan: 1, nan: 2 }, out: "map[NaN:<nil> NaN:<nil>]" }, struct { fmt: string, val: any, out: string } { fmt: "%.2f", val: 1.0, out: "1.00" }, struct { fmt: string, val: any, out: string } { fmt: "%.2f", val: -1.0, out: "-1.00" }, struct { fmt: string, val: any, out: string } { fmt: "% .2f", val: 1.0, out: " 1.00" }, struct { fmt: string, val: any, out: string } { fmt: "% .2f", val: -1.0, out: "-1.00" }, struct { fmt: string, val: any, out: string } { fmt: "%+.2f", val: 1.0, out: "+1.00" }, struct { fmt: string, val: any, out: string } { fmt: "%+.2f", val: -1.0, out: "-1.00" }, struct { fmt: string, val: any, out: string } { fmt: "%7.2f", val: 1.0, out: "   1.00" }, struct { fmt: string, val: any, out: string } { fmt: "%7.2f", val: -1.0, out: "  -1.00" }, struct { fmt: string, val: any, out: string } { fmt: "% 7.2f", val: 1.0, out: "   1.00" }, struct { fmt: string, val: any, out: string } { fmt: "% 7.2f", val: -1.0, out: "  -1.00" }, struct { fmt: string, val: any, out: string } { fmt: "%+7.2f", val: 1.0, out: "  +1.00" }, struct { fmt: string, val: any, out: string } { fmt: "%+7.2f", val: -1.0, out: "  -1.00" }, struct { fmt: string, val: any, out: string } { fmt: "% +7.2f", val: 1.0, out: "  +1.00" }, struct { fmt: string, val: any, out: string } { fmt: "% +7.2f", val: -1.0, out: "  -1.00" }, struct { fmt: string, val: any, out: string } { fmt: "%07.2f", val: 1.0, out: "0,001.00" }, struct { fmt: string, val: any, out: string } { fmt: "%07.2f", val: -1.0, out: "-0,001.00" }, struct { fmt: string, val: any, out: string } { fmt: "% 07.2f", val: 1.0, out: " 001.00" }, struct { fmt: string, val: any, out: string } { fmt: "% 07.2f", val: -1.0, out: "-001.00" }, struct { fmt: string, val: any, out: string } { fmt: "%+07.2f", val: 1.0, out: "+001.00" }, struct { fmt: string, val: any, out: string } { fmt: "%+07.2f", val: -1.0, out: "-001.00" }, struct { fmt: string, val: any, out: string } { fmt: "% +07.2f", val: 1.0, out: "+001.00" }, struct { fmt: string, val: any, out: string } { fmt: "% +07.2f", val: -1.0, out: "-001.00" }, struct { fmt: string, val: any, out: string } { fmt: "%7.2f", val: 1 + 2i, out: "(   1.00  +2.00i)" }, struct { fmt: string, val: any, out: string } { fmt: "%+07.2f", val: -1 - 2i, out: "(-001.00-002.00i)" }, struct { fmt: string, val: any, out: string } { fmt: "%0-5s", val: "abc", out: "abc  " }, struct { fmt: string, val: any, out: string } { fmt: "%-05.1f", val: 1.0, out: "1.0  " }, struct { fmt: string, val: any, out: string } { fmt: "%06v", val: ([any]) { +10.0, 10 }, out: "[000,010 000,010]" }, struct { fmt: string, val: any, out: string } { fmt: "%06v", val: ([any]) { -10.0, 10 }, out: "[-000,010 000,010]" }, struct { fmt: string, val: any, out: string } { fmt: "%06v", val: ([any]) { +10.0 + 10i, 10 }, out: "[(000,010+00,010i) 000,010]" }, struct { fmt: string, val: any, out: string } { fmt: "%06v", val: ([any]) { -10.0 + 10i, 10 }, out: "[(-000,010+00,010i) 000,010]" }, struct { fmt: string, val: any, out: string } { fmt: "%03.6v", val: ([any]) { 1, 2.0, "x" }, out: "[000,001 002 00x]" }, struct { fmt: string, val: any, out: string } { fmt: "%03.0v", val: ([any]) { 0, 2.0, "x" }, out: "[    002 000]" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: ([complex64]) { 1, 2, 3 }, out: "[(1+0i) (2+0i) (3+0i)]" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: ([complex128]) { 1, 2, 3 }, out: "[(1+0i) (2+0i) (3+0i)]" }, struct { fmt: string, val: any, out: string } { fmt: "%.", val: 3, out: "%!.(int=3)" }, struct { fmt: string, val: any, out: string } { fmt: "%+10.2f", val: +104.66 + 440.51i, out: "(   +104.66   +440.51i)" }, struct { fmt: string, val: any, out: string } { fmt: "%+10.2f", val: -104.66 + 440.51i, out: "(   -104.66   +440.51i)" }, struct { fmt: string, val: any, out: string } { fmt: "%+10.2f", val: +104.66 - 440.51i, out: "(   +104.66   -440.51i)" }, struct { fmt: string, val: any, out: string } { fmt: "%+10.2f", val: -104.66 - 440.51i, out: "(   -104.66   -440.51i)" }, struct { fmt: string, val: any, out: string } { fmt: "%010.2f", val: +104.66 + 440.51i, out: "(0,000,104.66+000,440.51i)" }, struct { fmt: string, val: any, out: string } { fmt: "%+010.2f", val: +104.66 + 440.51i, out: "(+000,104.66+000,440.51i)" }, struct { fmt: string, val: any, out: string } { fmt: "%+010.2f", val: -104.66 + 440.51i, out: "(-000,104.66+000,440.51i)" }, struct { fmt: string, val: any, out: string } { fmt: "%+010.2f", val: +104.66 - 440.51i, out: "(+000,104.66-000,440.51i)" }, struct { fmt: string, val: any, out: string } { fmt: "%+010.2f", val: -104.66 - 440.51i, out: "(-000,104.66-000,440.51i)" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: byte_stringer_slice, out: "[X X X X X]" }, struct { fmt: string, val: any, out: string } { fmt: "%s", val: byte_stringer_slice, out: "hello" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: byte_stringer_slice, out: "\"hello\"" }, struct { fmt: string, val: any, out: string } { fmt: "%x", val: byte_stringer_slice, out: "68656c6c6f" }, struct { fmt: string, val: any, out: string } { fmt: "%X", val: byte_stringer_slice, out: "68656C6C6F" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: byte_stringer_slice, out: "[]message.ByteStringer{0x68, 0x65, 0x6c, 0x6c, 0x6f}" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: byte_formatter_slice, out: "[X X X X X]" }, struct { fmt: string, val: any, out: string } { fmt: "%s", val: byte_formatter_slice, out: "hello" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: byte_formatter_slice, out: "\"hello\"" }, struct { fmt: string, val: any, out: string } { fmt: "%x", val: byte_formatter_slice, out: "68656c6c6f" }, struct { fmt: string, val: any, out: string } { fmt: "%X", val: byte_formatter_slice, out: "68656C6C6F" }, struct { fmt: string, val: any, out: string } { fmt: "%#v", val: byte_formatter_slice, out: "[]message.ByteFormatter{X, X, X, X, X}" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: reflect::value_of(A {}).field(0).string(), out: "<int Value>" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: reflect::value_of(A {}).field(0), out: "0" }, struct { fmt: string, val: any, out: string } { fmt: "%s", val: reflect::value_of("hello"), out: "hello" }, struct { fmt: string, val: any, out: string } { fmt: "%q", val: reflect::value_of("hello"), out: "\"hello\"" }, struct { fmt: string, val: any, out: string } { fmt: "%#04x", val: reflect::value_of(256), out: "0x0100" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: reflect::Value {}, out: "<invalid reflect.Value>" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: (function() -> &reflect::Value { let mutable v = reflect::Value {}; return &v })(), out: "<invalid Value>" }, struct { fmt: string, val: any, out: string } { fmt: "%v", val: SI { i: reflect::Value {} }, out: "{<invalid Value>}" }, struct { fmt: string, val: any, out: string } { fmt: "%☠", val: nil, out: "%!☠(<nil>)" }, struct { fmt: string, val: any, out: string } { fmt: "%☠", val: (nil as any), out: "%!☠(<nil>)" }, struct { fmt: string, val: any, out: string } { fmt: "%☠", val: (0 as integer), out: "%!☠(int=0)" }, struct { fmt: string, val: any, out: string } { fmt: "%☠", val: (0 as uint), out: "%!☠(uint=0)" }, struct { fmt: string, val: any, out: string } { fmt: "%☠", val: ([byte]) { 0, 1 }, out: "[%!☠(uint8=0) %!☠(uint8=1)]" }, struct { fmt: string, val: any, out: string } { fmt: "%☠", val: ([uint8]) { 0, 1 }, out: "[%!☠(uint8=0) %!☠(uint8=1)]" }, struct { fmt: string, val: any, out: string } { fmt: "%☠", val: ([byte; 1]) { 0 }, out: "[%!☠(uint8=0)]" }, struct { fmt: string, val: any, out: string } { fmt: "%☠", val: ([uint8; 1]) { 0 }, out: "[%!☠(uint8=0)]" }, struct { fmt: string, val: any, out: string } { fmt: "%☠", val: "hello", out: "%!☠(string=hello)" }, struct { fmt: string, val: any, out: string } { fmt: "%☠", val: 1.2345678, out: "%!☠(float64=1.2345678)" }, struct { fmt: string, val: any, out: string } { fmt: "%☠", val: (1.2345678 as float32), out: "%!☠(float32=1.2345678)" }, struct { fmt: string, val: any, out: string } { fmt: "%☠", val: 1.2345678 + 1.2345678i, out: "%!☠(complex128=(1.2345678+1.2345678i))" }, struct { fmt: string, val: any, out: string } { fmt: "%☠", val: ((1.2345678 + 1.2345678i) as complex64), out: "%!☠(complex64=(1.2345678+1.2345678i))" }, struct { fmt: string, val: any, out: string } { fmt: "%☠", val: &int_var, out: "%!☠(*int=0xPTR)" }, struct { fmt: string, val: any, out: string } { fmt: "%☠", val: Channel<integer>::new(), out: "%!☠(chan int=0xPTR)" }, struct { fmt: string, val: any, out: string } { fmt: "%☠", val: function() {
}, out: "%!☠(func()=0xPTR)" }, struct { fmt: string, val: any, out: string } { fmt: "%☠", val: reflect::value_of((0 as RenamedInt)), out: "%!☠(message.RenamedInt=0)" }, struct { fmt: string, val: any, out: string } { fmt: "%☠", val: SI { i: (0 as RenamedInt) }, out: "{%!☠(message.RenamedInt=0)}" }, struct { fmt: string, val: any, out: string } { fmt: "%☠", val: (function() -> &[any] { let mutable v = ([any]) { (1 as I), (2 as G) }; return &v })(), out: "&[%!☠(message.I=1) %!☠(message.G=2)]" }, struct { fmt: string, val: any, out: string } { fmt: "%☠", val: SI { i: (function() -> &[any] { let mutable v = ([any]) { (1 as I), (2 as G) }; return &v })() }, out: "{%!☠(*[]interface {}=&[1 2])}" }, struct { fmt: string, val: any, out: string } { fmt: "%☠", val: reflect::Value {}, out: "<invalid reflect.Value>" }, struct { fmt: string, val: any, out: string } { fmt: "%☠", val: ({float: integer}) { nan: 1 }, out: "map[%!☠(float64=NaN):%!☠(<nil>)]" } }

// zeroFill generates zero-filled strings of the specified width. The length
// of the suffix (but not the prefix) is compensated for in the width calculation.
function zero_fill(prefix: string, width: integer, suffix: string) -> string {
    return prefix + strings::repeat("0", width - suffix.length()) + suffix
}

export function test_sprintf(t: &testing::T) {
    let mutable p = new_printer(language::und)
    for tt in fmt_tests {
        t.run(fmt::sprint(tt.fmt, "/", tt.val), function(t_1: &testing::T) {
            let mutable s = p.sprintf(tt.fmt, tt.val)
            let i = strings::index(tt.out, "PTR")
            if (i >= 0) and (i < s.length()) {
                let mutable pattern: string = ""
                let mutable chars: string = ""
                when {
                    strings::has_prefix(tt.out[i..], "PTR_b") => {
                        pattern = "PTR_b"
                        chars = "01"
                    }
                    strings::has_prefix(tt.out[i..], "PTR_o") => {
                        pattern = "PTR_o"
                        chars = "01234567"
                    }
                    strings::has_prefix(tt.out[i..], "PTR_d") => {
                        pattern = "PTR_d"
                        chars = "0123456789"
                    }
                    strings::has_prefix(tt.out[i..], "PTR_x") => {
                        pattern = "PTR_x"
                        chars = "0123456789abcdef"
                    }
                    strings::has_prefix(tt.out[i..], "PTR_X") => {
                        pattern = "PTR_X"
                        chars = "0123456789ABCDEF"
                    }
                    _ => {
                        pattern = "PTR"
                        chars = "0123456789abcdefABCDEF"
                    }
                }
                let mutable p_1 = s[..<i] + pattern
                {
                    let mutable j = i
                    while j < s.length() {
                        if not strings::contains_rune(chars, (s[j] as character)) {
                            p_1 += s[j..]
                            break
                        }
                        j += 1
                    }
                }
                s = p_1
            }
            if s != tt.out {
                {
                    let (_, ok) = try_as<string>(tt.val)
                    if ok {
                        t_1.errorf("Sprintf(%q, %q) = <%s> want <%s>", tt.fmt, tt.val, s, tt.out)
                    } else {
                        t_1.errorf("Sprintf(%q, %v) = %q want %q", tt.fmt, tt.val, s, tt.out)
                    }
                }
            }
        })
    }
}

let mutable f: float

// TestComplexFormatting checks that a complex always formats to the same
// thing as if done by hand with two singleton prints.
export function test_complex_formatting(t: &testing::T) {
    let yes_no = ([boolean]) { true, false }
    let values = ([float]) { 1, 0, -1, pos_inf, neg_inf, nan }
    let p = new_printer(language::und)
    for plus in yes_no {
        for zero in yes_no {
            for space in yes_no {
                for char in "fFeEgG" {
                    let mutable real_fmt = "%"
                    if zero {
                        real_fmt += "0"
                    }
                    if space {
                        real_fmt += " "
                    }
                    if plus {
                        real_fmt += "+"
                    }
                    real_fmt += "10.2"
                    real_fmt += (char as string)
                    let mutable imag_fmt = "%"
                    if zero {
                        imag_fmt += "0"
                    }
                    imag_fmt += "+"
                    imag_fmt += "10.2"
                    imag_fmt += (char as string)
                    for real_value in values {
                        for imag_value in values {
                            let one = p.sprintf(real_fmt, complex(real_value, imag_value))
                            let mutable two = p.sprintf("(" + real_fmt + imag_fmt + "i)", real_value, imag_value)
                            if math::is_nan(imag_value) {
                                let p_1 = two.length() - "NaNi)".length() - 1
                                if two[p_1] == ' ' {
                                    two = two[..<p_1] + "+" + two[p_1 + 1..]
                                } else {
                                    two = two[..<p_1 + 1] + "+" + two[p_1 + 1..]
                                }
                            }
                            if one != two {
                                t.error(f, one, two)
                            }
                        }
                    }
                }
            }
        }
    }
}

export newtype SE = [any]

let reorder_tests = ([struct { format: string, args: SE, out: string }]) { struct { format: string, args: SE, out: string } { format: "%[1]d", args: SE { 1 }, out: "1" }, struct { format: string, args: SE, out: string } { format: "%[2]d", args: SE { 2, 1 }, out: "1" }, struct { format: string, args: SE, out: string } { format: "%[2]d %[1]d", args: SE { 1, 2 }, out: "2 1" }, struct { format: string, args: SE, out: string } { format: "%[2]*[1]d", args: SE { 2, 5 }, out: "    2" }, struct { format: string, args: SE, out: string } { format: "%6.2f", args: SE { 12.0 }, out: " 12.00" }, struct { format: string, args: SE, out: string } { format: "%[3]*.[2]*[1]f", args: SE { 12.0, 2, 6 }, out: " 12.00" }, struct { format: string, args: SE, out: string } { format: "%[1]*.[2]*[3]f", args: SE { 6, 2, 12.0 }, out: " 12.00" }, struct { format: string, args: SE, out: string } { format: "%10f", args: SE { 12.0 }, out: " 12.000000" }, struct { format: string, args: SE, out: string } { format: "%[1]*[3]f", args: SE { 10, 99, 12.0 }, out: " 12.000000" }, struct { format: string, args: SE, out: string } { format: "%.6f", args: SE { 12.0 }, out: "12.000000" }, struct { format: string, args: SE, out: string } { format: "%.[1]*[3]f", args: SE { 6, 99, 12.0 }, out: "12.000000" }, struct { format: string, args: SE, out: string } { format: "%6.f", args: SE { 12.0 }, out: "    12" }, struct { format: string, args: SE, out: string } { format: "%[1]*.[3]f", args: SE { 6, 3, 12.0 }, out: "    12" }, struct { format: string, args: SE, out: string } { format: "%d %d %d %#[1]o %#o %#o", args: SE { 11, 12, 13 }, out: "11 12 13 013 014 015" }, struct { format: string, args: SE, out: string } { format: "%[d", args: SE { 2, 1 }, out: "%!d(BADINDEX)" }, struct { format: string, args: SE, out: string } { format: "%]d", args: SE { 2, 1 }, out: "%!](int=2)d%!(EXTRA int=1)" }, struct { format: string, args: SE, out: string } { format: "%[]d", args: SE { 2, 1 }, out: "%!d(BADINDEX)" }, struct { format: string, args: SE, out: string } { format: "%[-3]d", args: SE { 2, 1 }, out: "%!d(BADINDEX)" }, struct { format: string, args: SE, out: string } { format: "%[99]d", args: SE { 2, 1 }, out: "%!d(BADINDEX)" }, struct { format: string, args: SE, out: string } { format: "%[3]", args: SE { 2, 1 }, out: "%!(NOVERB)" }, struct { format: string, args: SE, out: string } { format: "%[1].2d", args: SE { 5, 6 }, out: "%!d(BADINDEX)" }, struct { format: string, args: SE, out: string } { format: "%[1]2d", args: SE { 2, 1 }, out: "%!d(BADINDEX)" }, struct { format: string, args: SE, out: string } { format: "%3.[2]d", args: SE { 7 }, out: "%!d(BADINDEX)" }, struct { format: string, args: SE, out: string } { format: "%.[2]d", args: SE { 7 }, out: "%!d(BADINDEX)" }, struct { format: string, args: SE, out: string } { format: "%d %d %d %#[1]o %#o %#o %#o", args: SE { 11, 12, 13 }, out: "11 12 13 013 014 015 %!o(MISSING)" }, struct { format: string, args: SE, out: string } { format: "%[5]d %[2]d %d", args: SE { 1, 2, 3 }, out: "%!d(BADINDEX) 2 3" }, struct { format: string, args: SE, out: string } { format: "%d %[3]d %d", args: SE { 1, 2 }, out: "1 %!d(BADINDEX) 2" }, struct { format: string, args: SE, out: string } { format: "%.[]", args: SE::with_length(0), out: "%!](BADINDEX)" }, struct { format: string, args: SE, out: string } { format: "%.-3d", args: SE { 42 }, out: "%!-(int=42)3d" }, struct { format: string, args: SE, out: string } { format: "%2147483648d", args: SE { 42 }, out: "%!(NOVERB)" }, struct { format: string, args: SE, out: string } { format: "%-2147483648d", args: SE { 42 }, out: "%!(NOVERB)" }, struct { format: string, args: SE, out: string } { format: "%.2147483648d", args: SE { 42 }, out: "%!(NOVERB)" } }

export function test_reorder(t: &testing::T) {
    let p = new_printer(language::und)
    for tc in reorder_tests {
        t.run(fmt::sprint(tc.format, "/", tc.args), function(t_1: &testing::T) {
            let s = p.sprintf(tc.format, tc.args...)
            if s != tc.out {
                t_1.errorf("Sprintf(%q, %v) = %q want %q", tc.format, tc.args, s, tc.out)
            }
        })
    }
}

export function benchmark_sprintf_padding(b: &testing::B) {
    b.run_parallel(function(pb: &testing::PB) {
        let p = new_printer(language::english)
        while pb.next() {
            p.sprintf("%16f", 1.0)
        }
    })
}

export function benchmark_sprintf_empty(b: &testing::B) {
    b.run_parallel(function(pb: &testing::PB) {
        let p = new_printer(language::english)
        while pb.next() {
            p.sprintf("")
        }
    })
}

export function benchmark_sprintf_string(b: &testing::B) {
    b.run_parallel(function(pb: &testing::PB) {
        let p = new_printer(language::english)
        while pb.next() {
            p.sprintf("%s", "hello")
        }
    })
}

export function benchmark_sprintf_truncate_string(b: &testing::B) {
    b.run_parallel(function(pb: &testing::PB) {
        let p = new_printer(language::english)
        while pb.next() {
            p.sprintf("%.3s", "日本語日本語日本語")
        }
    })
}

export function benchmark_sprintf_quote_string(b: &testing::B) {
    b.run_parallel(function(pb: &testing::PB) {
        let p = new_printer(language::english)
        while pb.next() {
            p.sprintf("%q", "日本語日本語日本語")
        }
    })
}

export function benchmark_sprintf_int(b: &testing::B) {
    b.run_parallel(function(pb: &testing::PB) {
        let p = new_printer(language::english)
        while pb.next() {
            p.sprintf("%d", 5)
        }
    })
}

export function benchmark_sprintf_int_int(b: &testing::B) {
    b.run_parallel(function(pb: &testing::PB) {
        let p = new_printer(language::english)
        while pb.next() {
            p.sprintf("%d %d", 5, 6)
        }
    })
}

export function benchmark_sprintf_prefixed_int(b: &testing::B) {
    b.run_parallel(function(pb: &testing::PB) {
        let p = new_printer(language::english)
        while pb.next() {
            p.sprintf("This is some meaningless prefix text that needs to be scanned %d", 6)
        }
    })
}

export function benchmark_sprintf_float(b: &testing::B) {
    b.run_parallel(function(pb: &testing::PB) {
        let p = new_printer(language::english)
        while pb.next() {
            p.sprintf("%g", 5.23184)
        }
    })
}

export function benchmark_sprintf_complex(b: &testing::B) {
    b.run_parallel(function(pb: &testing::PB) {
        let p = new_printer(language::english)
        while pb.next() {
            p.sprintf("%f", 5.23184 + 5.23184i)
        }
    })
}

export function benchmark_sprintf_boolean(b: &testing::B) {
    b.run_parallel(function(pb: &testing::PB) {
        let p = new_printer(language::english)
        while pb.next() {
            p.sprintf("%t", true)
        }
    })
}

export function benchmark_sprintf_hex_string(b: &testing::B) {
    b.run_parallel(function(pb: &testing::PB) {
        let p = new_printer(language::english)
        while pb.next() {
            p.sprintf("% #x", "0123456789abcdef")
        }
    })
}

export function benchmark_sprintf_hex_bytes(b: &testing::B) {
    let data = ("0123456789abcdef" as [byte])
    b.run_parallel(function(pb: &testing::PB) {
        let p = new_printer(language::english)
        while pb.next() {
            p.sprintf("% #x", data)
        }
    })
}

export function benchmark_sprintf_bytes(b: &testing::B) {
    let data = ("0123456789abcdef" as [byte])
    b.run_parallel(function(pb: &testing::PB) {
        let p = new_printer(language::english)
        while pb.next() {
            p.sprintf("%v", data)
        }
    })
}

export function benchmark_sprintf_stringer(b: &testing::B) {
    let stringer = (12345 as I)
    b.run_parallel(function(pb: &testing::PB) {
        let p = new_printer(language::english)
        while pb.next() {
            p.sprintf("%v", stringer)
        }
    })
}

export function benchmark_sprintf_structure(b: &testing::B) {
    let s = (function() -> &[any] { let mutable v = ([any]) { SI { i: 12345 }, ({integer: string}) { 0: "hello" } }; return &v })()
    b.run_parallel(function(pb: &testing::PB) {
        let p = new_printer(language::english)
        while pb.next() {
            p.sprintf("%#v", s)
        }
    })
}

export function benchmark_many_args(b: &testing::B) {
    b.run_parallel(function(pb: &testing::PB) {
        let buf: bytes::Buffer = bytes::Buffer {}
        let p = new_printer(language::english)
        while pb.next() {
            buf.reset()
            p.fprintf(&buf, "%2d/%2d/%2d %d:%d:%d %s %s\n", 3, 4, 5, 11, 12, 13, "hello", "world")
        }
    })
}

export function benchmark_fprint_int(b: &testing::B) {
    let buf: bytes::Buffer = bytes::Buffer {}
    let p = new_printer(language::english)
    {
        let mutable i = 0
        while i < b.n {
            buf.reset()
            p.fprint(&buf, 123456)
            i += 1
        }
    }
}

export function benchmark_fprintf_bytes(b: &testing::B) {
    let data = (("0123456789" as string) as [byte])
    let buf: bytes::Buffer = bytes::Buffer {}
    let p = new_printer(language::english)
    {
        let mutable i = 0
        while i < b.n {
            buf.reset()
            p.fprintf(&buf, "%s", data)
            i += 1
        }
    }
}

export function benchmark_fprint_int_no_alloc(b: &testing::B) {
    let x: any = 123456
    let buf: bytes::Buffer = bytes::Buffer {}
    let p = new_printer(language::english)
    {
        let mutable i = 0
        while i < b.n {
            buf.reset()
            p.fprint(&buf, x)
            i += 1
        }
    }
}

let mutable malloc_buf: bytes::Buffer

let mutable malloc_pointer: &integer

let malloc_test = ([struct { count: integer, desc: string, fn: (p: &Printer) -> unit }]) { struct { count: integer, desc: string, fn: (p: &Printer) -> unit } { count: 0, desc: "Sprintf(\"\")", fn: function(p_1: &Printer) {
    p_1.sprintf("")
} }, struct { count: integer, desc: string, fn: (p: &Printer) -> unit } { count: 1, desc: "Sprintf(\"xxx\")", fn: function(p_2: &Printer) {
    p_2.sprintf("xxx")
} }, struct { count: integer, desc: string, fn: (p: &Printer) -> unit } { count: 2, desc: "Sprintf(\"%x\")", fn: function(p_3: &Printer) {
    p_3.sprintf("%x", 7)
} }, struct { count: integer, desc: string, fn: (p: &Printer) -> unit } { count: 2, desc: "Sprintf(\"%s\")", fn: function(p_4: &Printer) {
    p_4.sprintf("%s", "hello")
} }, struct { count: integer, desc: string, fn: (p: &Printer) -> unit } { count: 3, desc: "Sprintf(\"%x %x\")", fn: function(p_5: &Printer) {
    p_5.sprintf("%x %x", 7, 112)
} }, struct { count: integer, desc: string, fn: (p: &Printer) -> unit } { count: 2, desc: "Sprintf(\"%g\")", fn: function(p_6: &Printer) {
    p_6.sprintf("%g", (3.14159 as float32))
} }, struct { count: integer, desc: string, fn: (p: &Printer) -> unit } { count: 1, desc: "Fprintf(buf, \"%s\")", fn: function(p_7: &Printer) {
    malloc_buf.reset()
    p_7.fprintf(&malloc_buf, "%s", "hello")
} }, struct { count: integer, desc: string, fn: (p: &Printer) -> unit } { count: 0, desc: "Fprintf(buf, \"%x %x %x\")", fn: function(p_8: &Printer) {
    malloc_buf.reset()
    p_8.fprintf(&malloc_buf, "%x %x %x", malloc_pointer, malloc_pointer, malloc_pointer)
} } }

let mutable _: bytes::Buffer

export function test_count_mallocs(t: &testing::T) {
    when {
        testing::short() => {
            t.skip("skipping malloc count in short mode")
        }
        (runtime::gomaxprocs(0) > 1) => {
            t.skip("skipping; GOMAXPROCS>1")
        }
    }
    let p = new_printer(language::english)
    for mt in malloc_test {
        let mallocs = testing::allocs_per_run(100, function() {
            mt.fn(p)
        })
        {
            let (got, max_1) = (mallocs, (mt.count as float))
            if got > max_1 {
                t.errorf("%s: got %v allocs, want <=%v", mt.desc, got, max_1)
            }
        }
    }
}

struct FlagPrinter {
}

export function (self_recv: FlagPrinter).format(f_1: fmt::State, c: character) {
    let mutable s = "%"
    {
        let mutable i = 0
        while i < 128 {
            if f_1.flag(i) {
                s += ((i as character) as string)
            }
            i += 1
        }
    }
    {
        let (w, ok) = f_1.width()
        if ok {
            s += fmt::sprintf("%d", w)
        }
    }
    {
        let (p, ok_1) = f_1.precision()
        if ok_1 {
            s += fmt::sprintf(".%d", p)
        }
    }
    s += (c as string)
    io::write_string(f_1, "[" + s + "]")
}

let flagtests = ([struct { in: string, out: string }]) { struct { in: string, out: string } { in: "%a", out: "[%a]" }, struct { in: string, out: string } { in: "%-a", out: "[%-a]" }, struct { in: string, out: string } { in: "%+a", out: "[%+a]" }, struct { in: string, out: string } { in: "%#a", out: "[%#a]" }, struct { in: string, out: string } { in: "% a", out: "[% a]" }, struct { in: string, out: string } { in: "%0a", out: "[%0a]" }, struct { in: string, out: string } { in: "%1.2a", out: "[%1.2a]" }, struct { in: string, out: string } { in: "%-1.2a", out: "[%-1.2a]" }, struct { in: string, out: string } { in: "%+1.2a", out: "[%+1.2a]" }, struct { in: string, out: string } { in: "%-+1.2a", out: "[%+-1.2a]" }, struct { in: string, out: string } { in: "%-+1.2abc", out: "[%+-1.2a]bc" }, struct { in: string, out: string } { in: "%-1.2abc", out: "[%-1.2a]bc" } }

export function test_flag_parser(t: &testing::T) {
    let flagprinter: FlagPrinter = FlagPrinter {}
    for tt in flagtests {
        let s = new_printer(language::und).sprintf(tt.in, &flagprinter)
        if s != tt.out {
            t.errorf("Sprintf(%q, &flagprinter) => %q, want %q", tt.in, s, tt.out)
        }
    }
}

export function test_struct_printer(t: &testing::T) {
    struct T {
        a: string,
        b: string,
        c: integer,
    }
    let mutable s: T = T {}
    s.a = "abc"
    s.b = "def"
    s.c = 123
    let tests = ([struct { fmt: string, out: string }]) { struct { fmt: string, out: string } { fmt: "%v", out: "{abc def 123}" }, struct { fmt: string, out: string } { fmt: "%+v", out: "{a:abc b:def c:123}" }, struct { fmt: string, out: string } { fmt: "%#v", out: "message.T{a:\"abc\", b:\"def\", c:123}" } }
    let p = new_printer(language::und)
    for tt in tests {
        let mutable out = p.sprintf(tt.fmt, s)
        if out != tt.out {
            t.errorf("Sprintf(%q, s) = %#q, want %#q", tt.fmt, out, tt.out)
        }
        out = p.sprintf(tt.fmt, &s)
        if out != ("&" + tt.out) {
            t.errorf("Sprintf(%q, &s) = %#q, want %#q", tt.fmt, out, "&" + tt.out)
        }
    }
}

export function test_slice_printer(t: &testing::T) {
    let p = new_printer(language::und)
    let mutable slice_1 = ([integer])::with_length(0)
    let mutable s = p.sprint(slice_1)
    if s != "[]" {
        t.errorf("empty slice printed as %q not %q", s, "[]")
    }
    slice_1 = ([integer]) { 1, 2, 3 }
    s = p.sprint(slice_1)
    if s != "[1 2 3]" {
        t.errorf("slice: got %q expected %q", s, "[1 2 3]")
    }
    s = p.sprint(&slice_1)
    if s != "&[1 2 3]" {
        t.errorf("&slice: got %q expected %q", s, "&[1 2 3]")
    }
}

// presentInMap checks map printing using substrings so we don't depend on the
// print order.
function present_in_map(s: string, a: [string], t: &testing::T) {
    {
        let mutable i = 0
        while i < a.length() {
            let mutable loc = strings::index(s, a[i])
            if loc < 0 {
                t.errorf("map print: expected to find %q in %q", a[i], s)
            }
            loc += a[i].length()
            if (loc >= s.length()) or ((s[loc] != ' ') and (s[loc] != ']')) {
                t.errorf("map print: %q not properly terminated in %q", a[i], s)
            }
            i += 1
        }
    }
}

export function test_map_printer(t: &testing::T) {
    let p = new_printer(language::und)
    let m0 = ({integer: string})::new()
    let s = p.sprint(m0)
    if s != "map[]" {
        t.errorf("empty map printed as %q not %q", s, "map[]")
    }
    let m1 = ({integer: string}) { 1: "one", 2: "two", 3: "three" }
    let a = ([string]) { "1:one", "2:two", "3:three" }
    present_in_map(p.sprintf("%v", m1), a, t)
    present_in_map(p.sprint(m1), a, t)
    if not strings::has_prefix(p.sprint(&m1), "&") {
        t.errorf("no initial & for address of map")
    }
    present_in_map(p.sprintf("%v", &m1), a, t)
    present_in_map(p.sprint(&m1), a, t)
}

export function test_empty_map(t: &testing::T) {
    const EMPTY_MAP_STR = "map[]"
    let mutable m: {string: integer} = nil
    let p = new_printer(language::und)
    let mutable s = p.sprint(m)
    if s != EMPTY_MAP_STR {
        t.errorf("nil map printed as %q not %q", s, EMPTY_MAP_STR)
    }
    m = ({string: integer})::new()
    s = p.sprint(m)
    if s != EMPTY_MAP_STR {
        t.errorf("empty map printed as %q not %q", s, EMPTY_MAP_STR)
    }
}

// TestBlank checks that Sprint (and hence Print, Fprint) puts spaces in the
// right places, that is, between arg pairs in which neither is a string.
export function test_blank(t: &testing::T) {
    let p = new_printer(language::und)
    let got = p.sprint("<", 1, ">:", 1, 2, 3, "!")
    let expect = "<1>:1 2 3!"
    if got != expect {
        t.errorf("got %q expected %q", got, expect)
    }
}

// TestBlankln checks that Sprintln (and hence Println, Fprintln) puts spaces in
// the right places, that is, between all arg pairs.
export function test_blankln(t: &testing::T) {
    let p = new_printer(language::und)
    let got = p.sprintln("<", 1, ">:", 1, 2, 3, "!")
    let expect = "< 1 >: 1 2 3 !\n"
    if got != expect {
        t.errorf("got %q expected %q", got, expect)
    }
}

// TestFormatterPrintln checks Formatter with Sprint, Sprintln, Sprintf.
export function test_formatter_println(t: &testing::T) {
    let p = new_printer(language::und)
    let f_1 = (1 as F)
    let expect = "<v=F(1)>\n"
    let mutable s = p.sprint(f_1, "\n")
    if s != expect {
        t.errorf("Sprint wrong with Formatter: expected %q got %q", expect, s)
    }
    s = p.sprintln(f_1)
    if s != expect {
        t.errorf("Sprintln wrong with Formatter: expected %q got %q", expect, s)
    }
    s = p.sprintf("%v\n", f_1)
    if s != expect {
        t.errorf("Sprintf wrong with Formatter: expected %q got %q", expect, s)
    }
}

function args(a: [any]...) -> [any] {
    return a
}

let startests = ([struct { fmt: string, in: [any], out: string }]) { struct { fmt: string, in: [any], out: string } { fmt: "%*d", in: args(4, 42), out: "  42" }, struct { fmt: string, in: [any], out: string } { fmt: "%-*d", in: args(4, 42), out: "42  " }, struct { fmt: string, in: [any], out: string } { fmt: "%*d", in: args(-4, 42), out: "42  " }, struct { fmt: string, in: [any], out: string } { fmt: "%-*d", in: args(-4, 42), out: "42  " }, struct { fmt: string, in: [any], out: string } { fmt: "%.*d", in: args(4, 42), out: "0,042" }, struct { fmt: string, in: [any], out: string } { fmt: "%*.*d", in: args(8, 4, 42), out: "   0,042" }, struct { fmt: string, in: [any], out: string } { fmt: "%0*d", in: args(4, 42), out: "0,042" }, struct { fmt: string, in: [any], out: string } { fmt: "%0*d", in: args((4 as uint), 42), out: "0,042" }, struct { fmt: string, in: [any], out: string } { fmt: "%0*d", in: args((4 as uint64), 42), out: "0,042" }, struct { fmt: string, in: [any], out: string } { fmt: "%0*d", in: args('\x04', 42), out: "0,042" }, struct { fmt: string, in: [any], out: string } { fmt: "%0*d", in: args((4 as uintptr), 42), out: "0,042" }, struct { fmt: string, in: [any], out: string } { fmt: "%*d", in: args(nil, 42), out: "%!(BADWIDTH)42" }, struct { fmt: string, in: [any], out: string } { fmt: "%*d", in: args((1e7 as integer), 42), out: "%!(BADWIDTH)42" }, struct { fmt: string, in: [any], out: string } { fmt: "%*d", in: args(((-1e7) as integer), 42), out: "%!(BADWIDTH)42" }, struct { fmt: string, in: [any], out: string } { fmt: "%.*d", in: args(nil, 42), out: "%!(BADPREC)42" }, struct { fmt: string, in: [any], out: string } { fmt: "%.*d", in: args(-1, 42), out: "%!(BADPREC)42" }, struct { fmt: string, in: [any], out: string } { fmt: "%.*d", in: args((1e7 as integer), 42), out: "%!(BADPREC)42" }, struct { fmt: string, in: [any], out: string } { fmt: "%.*d", in: args((1e7 as uint), 42), out: "%!(BADPREC)42" }, struct { fmt: string, in: [any], out: string } { fmt: "%.*d", in: args(((1 << 63) as uint64), 42), out: "%!(BADPREC)42" }, struct { fmt: string, in: [any], out: string } { fmt: "%.*d", in: args((((1 << 64) - 1) as uint64), 42), out: "%!(BADPREC)42" }, struct { fmt: string, in: [any], out: string } { fmt: "%*d", in: args(5, "foo"), out: "%!d(string=  foo)" }, struct { fmt: string, in: [any], out: string } { fmt: "%*% %d", in: args(20, 5), out: "% 5" }, struct { fmt: string, in: [any], out: string } { fmt: "%*", in: args(4), out: "%!(NOVERB)" } }

export function test_width_and_precision(t: &testing::T) {
    let p = new_printer(language::und)
    for (i, tt) in startests {
        t.run(fmt::sprint(tt.fmt, tt.in), function(t_1: &testing::T) {
            let s = p.sprintf(tt.fmt, tt.in...)
            if s != tt.out {
                t_1.errorf("#%d: %q: got %q expected %q", i, tt.fmt, s, tt.out)
            }
        })
    }
}

// PanicS is a type that panics in String.
export struct PanicS {
    message: any,
}

// Value receiver.
export function (p: PanicS).string() -> string {
    panic(p.message)
}

// PanicGo is a type that panics in GoString.
export struct PanicGo {
    message: any,
}

// Value receiver.
export function (p: PanicGo).go_string() -> string {
    panic(p.message)
}

// PanicF is a type that panics in Format.
export struct PanicF {
    message: any,
}

// Value receiver.
export function (p: PanicF).format(f_1: fmt::State, c: character) {
    panic(p.message)
}

let panictests = ([struct { desc: string, fmt: string, in: any, out: string }]) { struct { desc: string, fmt: string, in: any, out: string } { desc: "String", fmt: "%s", in: (nil as (&PanicS)), out: "<nil>" }, struct { desc: string, fmt: string, in: any, out: string } { desc: "String", fmt: "%s", in: PanicS { message: io::err_unexpected_eof }, out: "%!s(PANIC=unexpected EOF)" }, struct { desc: string, fmt: string, in: any, out: string } { desc: "String", fmt: "%s", in: PanicS { message: 3 }, out: "%!s(PANIC=3)" }, struct { desc: string, fmt: string, in: any, out: string } { desc: "GoString", fmt: "%#v", in: (nil as (&PanicGo)), out: "<nil>" }, struct { desc: string, fmt: string, in: any, out: string } { desc: "GoString", fmt: "%#v", in: PanicGo { message: io::err_unexpected_eof }, out: "%!v(PANIC=unexpected EOF)" }, struct { desc: string, fmt: string, in: any, out: string } { desc: "GoString", fmt: "%#v", in: PanicGo { message: 3 }, out: "%!v(PANIC=3)" }, struct { desc: string, fmt: string, in: any, out: string } { desc: "Issue 18282", fmt: "%#v", in: ([any]) { PanicGo { message: 3 }, PanicGo { message: 3 } }, out: "[]interface {}{%!v(PANIC=3), %!v(PANIC=3)}" }, struct { desc: string, fmt: string, in: any, out: string } { desc: "Format", fmt: "%s", in: (nil as (&PanicF)), out: "<nil>" }, struct { desc: string, fmt: string, in: any, out: string } { desc: "Format", fmt: "%s", in: PanicF { message: io::err_unexpected_eof }, out: "%!s(PANIC=unexpected EOF)" }, struct { desc: string, fmt: string, in: any, out: string } { desc: "Format", fmt: "%s", in: PanicF { message: 3 }, out: "%!s(PANIC=3)" } }

export function test_panics(t: &testing::T) {
    let p = new_printer(language::und)
    for (i, tt) in panictests {
        t.run(fmt::sprint(tt.desc, "/", tt.fmt, "/", tt.in), function(t_1: &testing::T) {
            let s = p.sprintf(tt.fmt, tt.in)
            if s != tt.out {
                t_1.errorf("%d: %q: got %q expected %q", i, tt.fmt, s, tt.out)
            }
        })
    }
}

// recurCount tests that erroneous String routine doesn't cause fatal recursion.
let mutable recur_count = 0

export struct Recur {
    i: integer,
    failed: &boolean,
}

export function (r: &Recur).string() -> string {
    let p = new_printer(language::und)
    {
        recur_count += 1
        if recur_count > 10 {
            *r.failed = true
            return "FAIL"
        }
    }
    return p.sprintf("recur@%p value: %d", r, r.i)
}

export function test_bad_verb_recursion(t: &testing::T) {
    let p = new_printer(language::und)
    let mutable failed = false
    let mutable r = &Recur { i: 3, failed: &failed }
    p.sprintf("recur@%p value: %d\n", &r, r.i)
    if failed {
        t.error("fail with pointer")
    }
    failed = false
    r = &Recur { i: 4, failed: &failed }
    p.sprintf("recur@%p, value: %d\n", r, r.i)
    if failed {
        t.error("fail with value")
    }
}

export function test_nil_does_not_become_typed(t: &testing::T) {
    let p = new_printer(language::und)
    struct A_1 {
    }
    struct B_1 {
    }
    let a: &A_1 = nil
    let b: B_1 = B_1 {}
    let no_vet_warn = p.sprintf
    let got = no_vet_warn("%s %s %s %s %s", nil, a, nil, b, nil)
    const EXPECT = "%!s(<nil>) %!s(*message.A_1=<nil>) %!s(<nil>) {} %!s(<nil>)"
    if got != EXPECT {
        t.errorf("expected:\n\t%q\ngot:\n\t%q", EXPECT, got)
    }
}

let formatter_flag_tests = ([struct { in: string, val: any, out: string }]) { struct { in: string, val: any, out: string } { in: "%a", val: FlagPrinter {}, out: "[%a]" }, struct { in: string, val: any, out: string } { in: "%-a", val: FlagPrinter {}, out: "[%-a]" }, struct { in: string, val: any, out: string } { in: "%+a", val: FlagPrinter {}, out: "[%+a]" }, struct { in: string, val: any, out: string } { in: "%#a", val: FlagPrinter {}, out: "[%#a]" }, struct { in: string, val: any, out: string } { in: "% a", val: FlagPrinter {}, out: "[% a]" }, struct { in: string, val: any, out: string } { in: "%0a", val: FlagPrinter {}, out: "[%0a]" }, struct { in: string, val: any, out: string } { in: "%1.2a", val: FlagPrinter {}, out: "[%1.2a]" }, struct { in: string, val: any, out: string } { in: "%-1.2a", val: FlagPrinter {}, out: "[%-1.2a]" }, struct { in: string, val: any, out: string } { in: "%+1.2a", val: FlagPrinter {}, out: "[%+1.2a]" }, struct { in: string, val: any, out: string } { in: "%-+1.2a", val: FlagPrinter {}, out: "[%+-1.2a]" }, struct { in: string, val: any, out: string } { in: "%-+1.2abc", val: FlagPrinter {}, out: "[%+-1.2a]bc" }, struct { in: string, val: any, out: string } { in: "%-1.2abc", val: FlagPrinter {}, out: "[%-1.2a]bc" }, struct { in: string, val: any, out: string } { in: "%a", val: ([FlagPrinter; 1])::zero(), out: "[[%a]]" }, struct { in: string, val: any, out: string } { in: "%-a", val: ([FlagPrinter; 1])::zero(), out: "[[%-a]]" }, struct { in: string, val: any, out: string } { in: "%+a", val: ([FlagPrinter; 1])::zero(), out: "[[%+a]]" }, struct { in: string, val: any, out: string } { in: "%#a", val: ([FlagPrinter; 1])::zero(), out: "[[%#a]]" }, struct { in: string, val: any, out: string } { in: "% a", val: ([FlagPrinter; 1])::zero(), out: "[[% a]]" }, struct { in: string, val: any, out: string } { in: "%0a", val: ([FlagPrinter; 1])::zero(), out: "[[%0a]]" }, struct { in: string, val: any, out: string } { in: "%1.2a", val: ([FlagPrinter; 1])::zero(), out: "[[%1.2a]]" }, struct { in: string, val: any, out: string } { in: "%-1.2a", val: ([FlagPrinter; 1])::zero(), out: "[[%-1.2a]]" }, struct { in: string, val: any, out: string } { in: "%+1.2a", val: ([FlagPrinter; 1])::zero(), out: "[[%+1.2a]]" }, struct { in: string, val: any, out: string } { in: "%-+1.2a", val: ([FlagPrinter; 1])::zero(), out: "[[%+-1.2a]]" }, struct { in: string, val: any, out: string } { in: "%-+1.2abc", val: ([FlagPrinter; 1])::zero(), out: "[[%+-1.2a]]bc" }, struct { in: string, val: any, out: string } { in: "%-1.2abc", val: ([FlagPrinter; 1])::zero(), out: "[[%-1.2a]]bc" }, struct { in: string, val: any, out: string } { in: "%v", val: FlagPrinter {}, out: "[%v]" }, struct { in: string, val: any, out: string } { in: "%-v", val: FlagPrinter {}, out: "[%-v]" }, struct { in: string, val: any, out: string } { in: "%+v", val: FlagPrinter {}, out: "[%+v]" }, struct { in: string, val: any, out: string } { in: "%#v", val: FlagPrinter {}, out: "[%#v]" }, struct { in: string, val: any, out: string } { in: "% v", val: FlagPrinter {}, out: "[% v]" }, struct { in: string, val: any, out: string } { in: "%0v", val: FlagPrinter {}, out: "[%0v]" }, struct { in: string, val: any, out: string } { in: "%1.2v", val: FlagPrinter {}, out: "[%1.2v]" }, struct { in: string, val: any, out: string } { in: "%-1.2v", val: FlagPrinter {}, out: "[%-1.2v]" }, struct { in: string, val: any, out: string } { in: "%+1.2v", val: FlagPrinter {}, out: "[%+1.2v]" }, struct { in: string, val: any, out: string } { in: "%-+1.2v", val: FlagPrinter {}, out: "[%+-1.2v]" }, struct { in: string, val: any, out: string } { in: "%-+1.2vbc", val: FlagPrinter {}, out: "[%+-1.2v]bc" }, struct { in: string, val: any, out: string } { in: "%-1.2vbc", val: FlagPrinter {}, out: "[%-1.2v]bc" }, struct { in: string, val: any, out: string } { in: "%v", val: ([FlagPrinter; 1])::zero(), out: "[[%v]]" }, struct { in: string, val: any, out: string } { in: "%-v", val: ([FlagPrinter; 1])::zero(), out: "[[%-v]]" }, struct { in: string, val: any, out: string } { in: "%+v", val: ([FlagPrinter; 1])::zero(), out: "[[%+v]]" }, struct { in: string, val: any, out: string } { in: "%#v", val: ([FlagPrinter; 1])::zero(), out: "[1]message.FlagPrinter{[%#v]}" }, struct { in: string, val: any, out: string } { in: "% v", val: ([FlagPrinter; 1])::zero(), out: "[[% v]]" }, struct { in: string, val: any, out: string } { in: "%0v", val: ([FlagPrinter; 1])::zero(), out: "[[%0v]]" }, struct { in: string, val: any, out: string } { in: "%1.2v", val: ([FlagPrinter; 1])::zero(), out: "[[%1.2v]]" }, struct { in: string, val: any, out: string } { in: "%-1.2v", val: ([FlagPrinter; 1])::zero(), out: "[[%-1.2v]]" }, struct { in: string, val: any, out: string } { in: "%+1.2v", val: ([FlagPrinter; 1])::zero(), out: "[[%+1.2v]]" }, struct { in: string, val: any, out: string } { in: "%-+1.2v", val: ([FlagPrinter; 1])::zero(), out: "[[%+-1.2v]]" }, struct { in: string, val: any, out: string } { in: "%-+1.2vbc", val: ([FlagPrinter; 1])::zero(), out: "[[%+-1.2v]]bc" }, struct { in: string, val: any, out: string } { in: "%-1.2vbc", val: ([FlagPrinter; 1])::zero(), out: "[[%-1.2v]]bc" } }

export function test_formatter_flags(t: &testing::T) {
    let p = new_printer(language::und)
    for tt in formatter_flag_tests {
        let s = p.sprintf(tt.in, tt.val)
        if s != tt.out {
            t.errorf("Sprintf(%q, %T) = %q, want %q", tt.in, tt.val, s, tt.out)
        }
    }
}
