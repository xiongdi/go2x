// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module bitfield

import bytes
import fmt
import os
import testing

newtype MyUint8 = uint8

struct Test1 {
    foo: uint16 `bitfield:",fob"`,
    export bar: int8 `bitfield:"5,baz" json:"Bar"`,
    export foo_1: uint64 `json:"Foo"`,
    bar_1: MyUint8 `bitfield:"3"`,
    export bool: boolean `bitfield:"" json:"Bool"`,
    export baz: int8 `bitfield:"3" json:"Baz"`,
}

struct Test2 {
    larger1: uint16 `bitfield:"32"`,
    larger2: uint16 `bitfield:"32"`,
}

struct TooManyBits {
    u1: uint16 `bitfield:"12"`,
    u2: uint16 `bitfield:"12"`,
    u3: uint16 `bitfield:"12"`,
    u4: uint16 `bitfield:"12"`,
    u5: uint16 `bitfield:"12"`,
    u6: uint16 `bitfield:"12"`,
}

struct Just64 {
    foo: uint64 `bitfield:""`,
}

struct ToUint8 {
    foo: boolean `bitfield:""`,
}

struct ToUint16 {
    foo: integer `bitfield:"9"`,
}

struct FaultySize {
    foo: uint64 `bitfield:"a"`,
}

struct FaultyType {
    foo: &integer `bitfield:"5"`,
}

let maxed = Test1 { foo: 0xffff, bar: 0x1f, foo_1: 0xffff, bar_1: 0x7, bool: true, baz: 0x7 }
let alternate1 = Test1 { foo: 0xffff, bar_1: 0x7, baz: 0x7 }
let alternate2 = Test1 { bar: 0x1f, bool: true }
let overflow = Test1 { bar: 0x3f }
let negative = Test1 { bar: -1 }

export function test_pack(t: &testing::T) {
    let test_cases = ([struct { desc: string, x: any, n_bits: uint, out: uint64, ok: boolean }]) { struct { desc: string, x: any, n_bits: uint, out: uint64, ok: boolean } { desc: "maxed out fields", x: maxed, n_bits: 0, out: 0xfffffff0, ok: true }, struct { desc: string, x: any, n_bits: uint, out: uint64, ok: boolean } { desc: "maxed using less bits", x: maxed, n_bits: 28, out: 0x0fffffff, ok: true }, struct { desc: string, x: any, n_bits: uint, out: uint64, ok: boolean } { desc: "alternate1", x: alternate1, n_bits: 0, out: 0xffff0770, ok: true }, struct { desc: string, x: any, n_bits: uint, out: uint64, ok: boolean } { desc: "alternate2", x: alternate2, n_bits: 0, out: 0x0000f880, ok: true }, struct { desc: string, x: any, n_bits: uint, out: uint64, ok: boolean } { desc: "just64", x: &Just64 { foo: 0x0f0f0f0f }, n_bits: 00, out: 0xf0f0f0f, ok: true }, struct { desc: string, x: any, n_bits: uint, out: uint64, ok: boolean } { desc: "just64", x: &Just64 { foo: 0x0f0f0f0f }, n_bits: 64, out: 0xf0f0f0f, ok: true }, struct { desc: string, x: any, n_bits: uint, out: uint64, ok: boolean } { desc: "just64", x: &Just64 { foo: 0xffffFFFF }, n_bits: 64, out: 0xffffffff, ok: true }, struct { desc: string, x: any, n_bits: uint, out: uint64, ok: boolean } { desc: "to uint8", x: &ToUint8 { foo: true }, n_bits: 0, out: 0x80, ok: true }, struct { desc: string, x: any, n_bits: uint, out: uint64, ok: boolean } { desc: "to uint16", x: &ToUint16 { foo: 1 }, n_bits: 0, out: 0x0080, ok: true }, struct { desc: string, x: any, n_bits: uint, out: uint64, ok: boolean } { desc: "overflow", x: overflow, n_bits: 0, out: 0, ok: false }, struct { desc: string, x: any, n_bits: uint, out: uint64, ok: boolean } { desc: "too many bits", x: &TooManyBits {}, n_bits: 0, out: 0, ok: false }, struct { desc: string, x: any, n_bits: uint, out: uint64, ok: boolean } { desc: "fault size", x: &FaultySize {}, n_bits: 0, out: 0, ok: false }, struct { desc: string, x: any, n_bits: uint, out: uint64, ok: boolean } { desc: "fault type", x: &FaultyType {}, n_bits: 0, out: 0, ok: false }, struct { desc: string, x: any, n_bits: uint, out: uint64, ok: boolean } { desc: "negative", x: negative, n_bits: 0, out: 0, ok: false }, struct { desc: string, x: any, n_bits: uint, out: uint64, ok: boolean } { desc: "not enough bits", x: maxed, n_bits: 27, out: 0, ok: false } }
    for tc in test_cases {
        t.run(fmt::sprintf("%T/%s", tc.x, tc.desc), function(t_1: &testing::T) {
            let (v, err) = pack(tc.x, &Config { num_bits: tc.n_bits })
            {
                let ok = err == nil
                if (v != tc.out) or (ok != tc.ok) {
                    t_1.errorf("got %#x, %v; want %#x, %v (%v)", v, ok, tc.out, tc.ok, err)
                }
            }
        })
    }
}

export function test_roundtrip(t: &testing::T) {
    let test_cases = ([struct { x: Test1 }]) { struct { x: Test1 } { x: maxed }, struct { x: Test1 } { x: alternate1 }, struct { x: Test1 } { x: alternate2 } }
    for tc in test_cases {
        t.run("", function(t_1: &testing::T) {
            let (v, err) = pack(tc.x, nil)
            if err != nil {
                t_1.fatal(err)
            }
            let mutable want = tc.x
            want.foo_1 = 0
            let x = (v as MyInt)
            let got = Test1 { foo: x.fob(), bar: x.baz_1(), bar_1: x.bar(), bool: x.bool(), baz: x.baz() }
            if got != want {
                t_1.errorf("\ngot  %#v\nwant %#v (%#x)", got, want, v)
            }
        })
    }
}

export function test_gen(t: &testing::T) {
    t.skip("golden output files are translated to X while the generator emits Go source")
    let test_cases = ([struct { desc: string, x: any, config: &Config, ok: boolean, out: string }]) { struct { desc: string, x: any, config: &Config, ok: boolean, out: string } { desc: "test1", x: &Test1 {}, ok: true, out: TEST1_GEN }, struct { desc: string, x: any, config: &Config, ok: boolean, out: string } { desc: "test1 with options", x: &Test1 {}, config: &Config { package: "bitfield", type_name: "myInt" }, ok: true, out: must_read("gen1_test.x") }, struct { desc: string, x: any, config: &Config, ok: boolean, out: string } { desc: "test1 with alternative bits", x: &Test1 {}, config: &Config { num_bits: 28, package: "bitfield", type_name: "myInt2" }, ok: true, out: must_read("gen2_test.x") }, struct { desc: string, x: any, config: &Config, ok: boolean, out: string } { desc: "failure", x: &Test1 {}, config: &Config { num_bits: 27 }, ok: false, out: "" } }
    for tc in test_cases {
        t.run(tc.desc, function(t_1: &testing::T) {
            let w = (function() -> &bytes::Buffer { let mutable v = bytes::Buffer {}; return &v })()
            let err = gen(w, tc.x, tc.config)
            {
                let ok = err == nil
                if ok != tc.ok {
                    t_1.fatalf("got %v; want %v (%v)", ok, tc.ok, err)
                }
            }
            let got = w.string()
            if got != tc.out {
                t_1.errorf("got:\n%s\nwant:\n%s", got, tc.out)
            }
        })
    }
}

const TEST1_GEN = "type test1 uint32\n\nfunc (t test1) fob() uint16 {\n\treturn uint16((t >> 16) & 0xffff)\n}\n\nfunc (t test1) baz() int8 {\n\treturn int8((t >> 11) & 0x1f)\n}\n\nfunc (t test1) bar() myUint8 {\n\treturn myUint8((t >> 8) & 0x7)\n}\n\nfunc (t test1) Bool() bool {\n\tconst bit = 1 << 7\n\treturn t&bit == bit\n}\n\nfunc (t test1) Baz() int8 {\n\treturn int8((t >> 4) & 0x7)\n}\n"

function must_read(filename: string) -> string {
    let (b, err) = os::read_file(filename)
    if err != nil {
        panic(err)
    }
    return (b as string)
}
