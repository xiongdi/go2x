// Copyright 2013 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/types2/api_test.x
module types2_test

import cmd.compile.internal.syntax
import errors
import fmt
import internal.goversion
import internal.testenv
import slices
import sort
import strings
import sync
import testing
import cmd.compile.internal.types2 as .
import cmd.compile.internal.types2 as types2_pkg

// nopos indicates an unknown position
let mutable nopos: syntax::Pos

function must_parse(src: string) -> &syntax::File {
    let (f, err) = syntax::parse(syntax::new_file_base(pkg_name(src)), strings::new_reader(src), nil, nil, 0)
    if err != nil {
        panic(err)
    }
    return f
}

function typecheck(src: string, mutable conf: &Config, info: &Info) -> (&Package, Error) {
    let f = must_parse(src)
    if conf == nil {
        conf = &Config { error: function(err: Error) {
        }, importer: default_importer() }
    }
    return conf.check(f.pkg_name.value, [f], info)
}

function must_typecheck(src: string, conf: &Config, info: &Info) -> &Package {
    let (pkg, err) = typecheck(src, conf, info)
    if err != nil {
        panic(err)
    }
    return pkg
}

// pkg_name extracts the package name from src, which must contain a package header.
function pkg_name(src: string) -> string {
    const KW = "package "
    {
        let i = strings::index(src, KW)
        if i >= 0 {
            let after = src[i + KW.length()..]
            let mutable n = after.length()
            {
                let i = strings::index_any(after, "\n\t ;/")
                if i >= 0 {
                    n = i
                }
            }
            return after[..<n]
        }
    }
    panic("missing package header: " + src)
}

export function test_values_info(mutable t: &testing::T) {
    let tests: [struct { src: string, expr: string, typ: string, val: string }] = [struct { src: string, expr: string, typ: string, val: string } {
        src: "package a0; const _ = false",
        expr: "false",
        typ: "untyped bool",
        val: "false",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package a1; const _ = 0",
        expr: "0",
        typ: "untyped int",
        val: "0",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package a2; const _ = 'A'",
        expr: "'A'",
        typ: "untyped rune",
        val: "65",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package a3; const _ = 0.",
        expr: "0.",
        typ: "untyped float",
        val: "0",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package a4; const _ = 0i",
        expr: "0i",
        typ: "untyped complex",
        val: "(0 + 0i)",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package a5; const _ = \"foo\"",
        expr: "\"foo\"",
        typ: "untyped string",
        val: "\"foo\"",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package b0; var _ = false",
        expr: "false",
        typ: "bool",
        val: "false",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package b1; var _ = 0",
        expr: "0",
        typ: "int",
        val: "0",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package b2; var _ = 'A'",
        expr: "'A'",
        typ: "rune",
        val: "65",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package b3; var _ = 0.",
        expr: "0.",
        typ: "float64",
        val: "0",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package b4; var _ = 0i",
        expr: "0i",
        typ: "complex128",
        val: "(0 + 0i)",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package b5; var _ = \"foo\"",
        expr: "\"foo\"",
        typ: "string",
        val: "\"foo\"",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package c0a; var _ = bool(false)",
        expr: "false",
        typ: "bool",
        val: "false",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package c0b; var _ = bool(false)",
        expr: "bool(false)",
        typ: "bool",
        val: "false",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package c0c; type T bool; var _ = T(false)",
        expr: "T(false)",
        typ: "c0c.T",
        val: "false",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package c1a; var _ = int(0)",
        expr: "0",
        typ: "int",
        val: "0",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package c1b; var _ = int(0)",
        expr: "int(0)",
        typ: "int",
        val: "0",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package c1c; type T int; var _ = T(0)",
        expr: "T(0)",
        typ: "c1c.T",
        val: "0",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package c2a; var _ = rune('A')",
        expr: "'A'",
        typ: "rune",
        val: "65",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package c2b; var _ = rune('A')",
        expr: "rune('A')",
        typ: "rune",
        val: "65",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package c2c; type T rune; var _ = T('A')",
        expr: "T('A')",
        typ: "c2c.T",
        val: "65",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package c3a; var _ = float32(0.)",
        expr: "0.",
        typ: "float32",
        val: "0",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package c3b; var _ = float32(0.)",
        expr: "float32(0.)",
        typ: "float32",
        val: "0",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package c3c; type T float32; var _ = T(0.)",
        expr: "T(0.)",
        typ: "c3c.T",
        val: "0",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package c4a; var _ = complex64(0i)",
        expr: "0i",
        typ: "complex64",
        val: "(0 + 0i)",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package c4b; var _ = complex64(0i)",
        expr: "complex64(0i)",
        typ: "complex64",
        val: "(0 + 0i)",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package c4c; type T complex64; var _ = T(0i)",
        expr: "T(0i)",
        typ: "c4c.T",
        val: "(0 + 0i)",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package c5a; var _ = string(\"foo\")",
        expr: "\"foo\"",
        typ: "string",
        val: "\"foo\"",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package c5b; var _ = string(\"foo\")",
        expr: "string(\"foo\")",
        typ: "string",
        val: "\"foo\"",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package c5c; type T string; var _ = T(\"foo\")",
        expr: "T(\"foo\")",
        typ: "c5c.T",
        val: "\"foo\"",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package c5d; var _ = string(65)",
        expr: "65",
        typ: "untyped int",
        val: "65",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package c5e; var _ = string('A')",
        expr: "'A'",
        typ: "untyped rune",
        val: "65",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package c5f; type T string; var _ = T('A')",
        expr: "'A'",
        typ: "untyped rune",
        val: "65",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package d0; var _ = []byte(\"foo\")",
        expr: "\"foo\"",
        typ: "string",
        val: "\"foo\"",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package d1; var _ = []byte(string(\"foo\"))",
        expr: "\"foo\"",
        typ: "string",
        val: "\"foo\"",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package d2; var _ = []byte(string(\"foo\"))",
        expr: "string(\"foo\")",
        typ: "string",
        val: "\"foo\"",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package d3; type T []byte; var _ = T(\"foo\")",
        expr: "\"foo\"",
        typ: "string",
        val: "\"foo\"",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package e0; const _ = float32( 1e-200)",
        expr: "float32(1e-200)",
        typ: "float32",
        val: "0",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package e1; const _ = float32(-1e-200)",
        expr: "float32(-1e-200)",
        typ: "float32",
        val: "0",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package e2; const _ = float64( 1e-2000)",
        expr: "float64(1e-2000)",
        typ: "float64",
        val: "0",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package e3; const _ = float64(-1e-2000)",
        expr: "float64(-1e-2000)",
        typ: "float64",
        val: "0",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package e4; const _ = complex64( 1e-200)",
        expr: "complex64(1e-200)",
        typ: "complex64",
        val: "(0 + 0i)",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package e5; const _ = complex64(-1e-200)",
        expr: "complex64(-1e-200)",
        typ: "complex64",
        val: "(0 + 0i)",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package e6; const _ = complex128( 1e-2000)",
        expr: "complex128(1e-2000)",
        typ: "complex128",
        val: "(0 + 0i)",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package e7; const _ = complex128(-1e-2000)",
        expr: "complex128(-1e-2000)",
        typ: "complex128",
        val: "(0 + 0i)",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package f0 ; var _ float32 =  1e-200",
        expr: "1e-200",
        typ: "float32",
        val: "0",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package f1 ; var _ float32 = -1e-200",
        expr: "-1e-200",
        typ: "float32",
        val: "0",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package f2a; var _ float64 =  1e-2000",
        expr: "1e-2000",
        typ: "float64",
        val: "0",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package f3a; var _ float64 = -1e-2000",
        expr: "-1e-2000",
        typ: "float64",
        val: "0",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package f2b; var _         =  1e-2000",
        expr: "1e-2000",
        typ: "float64",
        val: "0",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package f3b; var _         = -1e-2000",
        expr: "-1e-2000",
        typ: "float64",
        val: "0",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package f4 ; var _ complex64  =  1e-200 ",
        expr: "1e-200",
        typ: "complex64",
        val: "(0 + 0i)",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package f5 ; var _ complex64  = -1e-200 ",
        expr: "-1e-200",
        typ: "complex64",
        val: "(0 + 0i)",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package f6a; var _ complex128 =  1e-2000i",
        expr: "1e-2000i",
        typ: "complex128",
        val: "(0 + 0i)",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package f7a; var _ complex128 = -1e-2000i",
        expr: "-1e-2000i",
        typ: "complex128",
        val: "(0 + 0i)",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package f6b; var _            =  1e-2000i",
        expr: "1e-2000i",
        typ: "complex128",
        val: "(0 + 0i)",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package f7b; var _            = -1e-2000i",
        expr: "-1e-2000i",
        typ: "complex128",
        val: "(0 + 0i)",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package g0; const (a = len([iota]int{}); b; c); const _ = c",
        expr: "c",
        typ: "int",
        val: "2",
    }, struct { src: string, expr: string, typ: string, val: string } {
        src: "package g1; var(j int32; s int; n = 1.0<<s == j)",
        expr: "1.0",
        typ: "int32",
        val: "1",
    }]
    for test in tests {
        let mutable info = Info { types: ({syntax::Expr: TypeAndValue})::new() }
        let name = must_typecheck(test.src, nil, &info).name()
        let mutable expr: syntax::Expr = nil
        for e in info.types.keys() {
            if expr_string(e) == test.expr {
                expr = e
                break
            }
        }
        if expr == nil {
            t.errorf("package %s: no expression found for %s", name, test.expr)
            continue
        }
        let tv = info.types[expr]
        {
            let got = tv.type.string()
            if got != test.typ {
                t.errorf("package %s: got type %s; want %s", name, got, test.typ)
                continue
            }
        }
        if tv.value != nil {
            {
                let got = tv.value.exact_string()
                if got != test.val {
                    t.errorf("package %s: got value %s; want %s", name, got, test.val)
                }
            }
        } else {
            if test.val != "" {
                t.errorf("package %s: no constant found; want %s", name, test.val)
            }
        }
    }
}

export function test_types_info(mutable t: &testing::T) {
    // Test sources that are not expected to typecheck must start with the broken prefix.
    const BROKEN_PKG = "package broken_"
    let tests: [struct { src: string, expr: string, typ: string }] = [
        struct { src: string, expr: string, typ: string } { src: "package b0; var x interface{} = false", expr: "false", typ: "bool" },
        struct { src: string, expr: string, typ: string } { src: "package b1; var x interface{} = 0", expr: "0", typ: "int" },
        struct { src: string, expr: string, typ: string } { src: "package b2; var x interface{} = 0.", expr: "0.", typ: "float64" },
        struct { src: string, expr: string, typ: string } { src: "package b3; var x interface{} = 0i", expr: "0i", typ: "complex128" },
        struct { src: string, expr: string, typ: string } { src: "package b4; var x interface{} = \"foo\"", expr: "\"foo\"", typ: "string" },
        struct { src: string, expr: string, typ: string } { src: "package n0; var _ *int = nil", expr: "nil", typ: "*int" },
        struct { src: string, expr: string, typ: string } { src: "package n1; var _ func() = nil", expr: "nil", typ: "func()" },
        struct { src: string, expr: string, typ: string } { src: "package n2; var _ []byte = nil", expr: "nil", typ: "[]byte" },
        struct { src: string, expr: string, typ: string } { src: "package n3; var _ map[int]int = nil", expr: "nil", typ: "map[int]int" },
        struct { src: string, expr: string, typ: string } { src: "package n4; var _ chan int = nil", expr: "nil", typ: "chan int" },
        struct { src: string, expr: string, typ: string } { src: "package n5a; var _ interface{} = (*int)(nil)", expr: "nil", typ: "*int" },
        struct { src: string, expr: string, typ: string } { src: "package n5b; var _ interface{m()} = nil", expr: "nil", typ: "interface{m()}" },
        struct { src: string, expr: string, typ: string } { src: "package n6; import \"unsafe\"; var _ unsafe.Pointer = nil", expr: "nil", typ: "unsafe.Pointer" },
        struct { src: string, expr: string, typ: string } { src: "package n10; var (x *int; _ = x == nil)", expr: "nil", typ: "*int" },
        struct { src: string, expr: string, typ: string } { src: "package n11; var (x func(); _ = x == nil)", expr: "nil", typ: "func()" },
        struct { src: string, expr: string, typ: string } { src: "package n12; var (x []byte; _ = x == nil)", expr: "nil", typ: "[]byte" },
        struct { src: string, expr: string, typ: string } { src: "package n13; var (x map[int]int; _ = x == nil)", expr: "nil", typ: "map[int]int" },
        struct { src: string, expr: string, typ: string } { src: "package n14; var (x chan int; _ = x == nil)", expr: "nil", typ: "chan int" },
        struct { src: string, expr: string, typ: string } { src: "package n15a; var (x interface{}; _ = x == (*int)(nil))", expr: "nil", typ: "*int" },
        struct { src: string, expr: string, typ: string } { src: "package n15b; var (x interface{m()}; _ = x == nil)", expr: "nil", typ: "interface{m()}" },
        struct { src: string, expr: string, typ: string } { src: "package n15; import \"unsafe\"; var (x unsafe.Pointer; _ = x == nil)", expr: "nil", typ: "unsafe.Pointer" },
        struct { src: string, expr: string, typ: string } { src: "package n20; var _ = (*int)(nil)", expr: "nil", typ: "*int" },
        struct { src: string, expr: string, typ: string } { src: "package n21; var _ = (func())(nil)", expr: "nil", typ: "func()" },
        struct { src: string, expr: string, typ: string } { src: "package n22; var _ = ([]byte)(nil)", expr: "nil", typ: "[]byte" },
        struct { src: string, expr: string, typ: string } { src: "package n23; var _ = (map[int]int)(nil)", expr: "nil", typ: "map[int]int" },
        struct { src: string, expr: string, typ: string } { src: "package n24; var _ = (chan int)(nil)", expr: "nil", typ: "chan int" },
        struct { src: string, expr: string, typ: string } { src: "package n25a; var _ = (interface{})((*int)(nil))", expr: "nil", typ: "*int" },
        struct { src: string, expr: string, typ: string } { src: "package n25b; var _ = (interface{m()})(nil)", expr: "nil", typ: "interface{m()}" },
        struct { src: string, expr: string, typ: string } { src: "package n26; import \"unsafe\"; var _ = unsafe.Pointer(nil)", expr: "nil", typ: "unsafe.Pointer" },
        struct { src: string, expr: string, typ: string } { src: "package n30; func f(*int) { f(nil) }", expr: "nil", typ: "*int" },
        struct { src: string, expr: string, typ: string } { src: "package n31; func f(func()) { f(nil) }", expr: "nil", typ: "func()" },
        struct { src: string, expr: string, typ: string } { src: "package n32; func f([]byte) { f(nil) }", expr: "nil", typ: "[]byte" },
        struct { src: string, expr: string, typ: string } { src: "package n33; func f(map[int]int) { f(nil) }", expr: "nil", typ: "map[int]int" },
        struct { src: string, expr: string, typ: string } { src: "package n34; func f(chan int) { f(nil) }", expr: "nil", typ: "chan int" },
        struct { src: string, expr: string, typ: string } { src: "package n35a; func f(interface{}) { f((*int)(nil)) }", expr: "nil", typ: "*int" },
        struct { src: string, expr: string, typ: string } { src: "package n35b; func f(interface{m()}) { f(nil) }", expr: "nil", typ: "interface{m()}" },
        struct { src: string, expr: string, typ: string } { src: "package n35; import \"unsafe\"; func f(unsafe.Pointer) { f(nil) }", expr: "nil", typ: "unsafe.Pointer" },
        struct { src: string, expr: string, typ: string } { src: "package p0; var x interface{}; var _, _ = x.(int)", expr: "x.(int)", typ: "(int, bool)" },
        struct { src: string, expr: string, typ: string } { src: "package p1; var x interface{}; func _() { _, _ = x.(int) }", expr: "x.(int)", typ: "(int, bool)" },
        struct { src: string, expr: string, typ: string } { src: "package p2a; type mybool bool; var m map[string]complex128; var b mybool; func _() { _, b = m[\"foo\"] }", expr: "m[\"foo\"]", typ: "(complex128, p2a.mybool)" },
        struct { src: string, expr: string, typ: string } { src: "package p2b; var m map[string]complex128; var b bool; func _() { _, b = m[\"foo\"] }", expr: "m[\"foo\"]", typ: "(complex128, bool)" },
        struct { src: string, expr: string, typ: string } { src: "package p3; var c chan string; var _, _ = <-c", expr: "<-c", typ: "(string, bool)" },
        struct { src: string, expr: string, typ: string } { src: "package issue6796_a; var x interface{}; var _, _ = (x.(int))", expr: "x.(int)", typ: "(int, bool)" },
        struct { src: string, expr: string, typ: string } { src: "package issue6796_b; var c chan string; var _, _ = (<-c)", expr: "(<-c)", typ: "(string, bool)" },
        struct { src: string, expr: string, typ: string } { src: "package issue6796_c; var c chan string; var _, _ = (<-c)", expr: "<-c", typ: "(string, bool)" },
        struct { src: string, expr: string, typ: string } { src: "package issue6796_d; var c chan string; var _, _ = ((<-c))", expr: "(<-c)", typ: "(string, bool)" },
        struct { src: string, expr: string, typ: string } { src: "package issue6796_e; func f(c chan string) { _, _ = ((<-c)) }", expr: "(<-c)", typ: "(string, bool)" },
        struct { src: string, expr: string, typ: string } { src: "package issue7060_a; var ( m map[int]string; x, ok = m[0] )", expr: "m[0]", typ: "(string, bool)" },
        struct { src: string, expr: string, typ: string } { src: "package issue7060_b; var ( m map[int]string; x, ok interface{} = m[0] )", expr: "m[0]", typ: "(string, bool)" },
        struct { src: string, expr: string, typ: string } { src: "package issue7060_c; func f(x interface{}, ok bool, m map[int]string) { x, ok = m[0] }", expr: "m[0]", typ: "(string, bool)" },
        struct { src: string, expr: string, typ: string } { src: "package issue7060_d; var ( ch chan string; x, ok = <-ch )", expr: "<-ch", typ: "(string, bool)" },
        struct { src: string, expr: string, typ: string } { src: "package issue7060_e; var ( ch chan string; x, ok interface{} = <-ch )", expr: "<-ch", typ: "(string, bool)" },
        struct { src: string, expr: string, typ: string } { src: "package issue7060_f; func f(x interface{}, ok bool, ch chan string) { x, ok = <-ch }", expr: "<-ch", typ: "(string, bool)" },
        struct { src: string, expr: string, typ: string } { src: "package issue28277_a; func f(...int)", expr: "...int", typ: "[]int" },
        struct { src: string, expr: string, typ: string } { src: "package issue28277_b; func f(a, b int, c ...[]struct{})", expr: "...[]struct{}", typ: "[][]struct{}" },
        struct { src: string, expr: string, typ: string } { src: "package issue47243_a; var x int32; var _ = x << 3", expr: "3", typ: "untyped int" },
        struct { src: string, expr: string, typ: string } { src: "package issue47243_b; var x int32; var _ = x << 3.", expr: "3.", typ: "untyped float" },
        struct { src: string, expr: string, typ: string } { src: "package issue47243_c; var x int32; var _ = 1 << x", expr: "1 << x", typ: "int" },
        struct { src: string, expr: string, typ: string } { src: "package issue47243_d; var x int32; var _ = 1 << x", expr: "1", typ: "int" },
        struct { src: string, expr: string, typ: string } { src: "package issue47243_e; var x int32; var _ = 1 << 2", expr: "1", typ: "untyped int" },
        struct { src: string, expr: string, typ: string } { src: "package issue47243_f; var x int32; var _ = 1 << 2", expr: "2", typ: "untyped int" },
        struct { src: string, expr: string, typ: string } { src: "package issue47243_g; var x int32; var _ = int(1) << 2", expr: "2", typ: "untyped int" },
        struct { src: string, expr: string, typ: string } { src: "package issue47243_h; var x int32; var _ = 1 << (2 << x)", expr: "1", typ: "int" },
        struct { src: string, expr: string, typ: string } { src: "package issue47243_i; var x int32; var _ = 1 << (2 << x)", expr: "(2 << x)", typ: "untyped int" },
        struct { src: string, expr: string, typ: string } { src: "package issue47243_j; var x int32; var _ = 1 << (2 << x)", expr: "2", typ: "untyped int" },
        struct { src: string, expr: string, typ: string } { src: BROKEN_PKG + "x0; func _() { var x struct {f string}; x.f := 0 }", expr: "x.f", typ: "string" },
        struct { src: string, expr: string, typ: string } { src: BROKEN_PKG + "x1; func _() { var z string; type x struct {f string}; y := &x{q: z}}", expr: "z", typ: "string" },
        struct { src: string, expr: string, typ: string } { src: BROKEN_PKG + "x2; func _() { var a, b string; type x struct {f string}; z := &x{f: a, f: b,}}", expr: "b", typ: "string" },
        struct { src: string, expr: string, typ: string } { src: BROKEN_PKG + "x3; var x = panic(\"\");", expr: "panic", typ: "func(interface{})" },
        struct { src: string, expr: string, typ: string } { src: "package x4; func _() { panic(\"\") }", expr: "panic", typ: "func(interface{})" },
        struct { src: string, expr: string, typ: string } { src: BROKEN_PKG + "x5; func _() { var x map[string][...]int; x = map[string][...]int{\"\": {1,2,3}} }", expr: "x", typ: "map[string]invalid type" },
        struct { src: string, expr: string, typ: string } { src: "package p0; func f[T any](T) {}; var _ = f[int]", expr: "f", typ: "func[T any](T)" },
        struct { src: string, expr: string, typ: string } { src: "package p1; func f[T any](T) {}; var _ = f[int]", expr: "f[int]", typ: "func(int)" },
        struct { src: string, expr: string, typ: string } { src: "package p2; func f[T any](T) {}; func _() { f(42) }", expr: "f", typ: "func(int)" },
        struct { src: string, expr: string, typ: string } { src: "package p3; func f[T any](T) {}; func _() { f[int](42) }", expr: "f[int]", typ: "func(int)" },
        struct { src: string, expr: string, typ: string } { src: "package p4; func f[T any](T) {}; func _() { f[int](42) }", expr: "f", typ: "func[T any](T)" },
        struct { src: string, expr: string, typ: string } { src: "package p5; func f[T any](T) {}; func _() { f(42) }", expr: "f(42)", typ: "()" },
        struct { src: string, expr: string, typ: string } { src: "package t0; type t[] int; var _ t", expr: "t", typ: "t0.t" },
        struct { src: string, expr: string, typ: string } { src: "package t1; type t[P any] int; var _ t[int]", expr: "t", typ: "t1.t[P any]" },
        struct { src: string, expr: string, typ: string } { src: "package t2; type t[P interface{}] int; var _ t[int]", expr: "t", typ: "t2.t[P interface{}]" },
        struct { src: string, expr: string, typ: string } { src: "package t3; type t[P, Q interface{}] int; var _ t[int, int]", expr: "t", typ: "t3.t[P, Q interface{}]" },
        struct { src: string, expr: string, typ: string } { src: BROKEN_PKG + "t4; type t[P, Q interface{ m() }] int; var _ t[int, int]", expr: "t", typ: "broken_t4.t[P, Q interface{m()}]" },
        struct { src: string, expr: string, typ: string } { src: "package g0; type t[P any] int; var x struct{ f t[int] }; var _ = x.f", expr: "x.f", typ: "g0.t[int]" },
        struct { src: string, expr: string, typ: string } { src: "package issue45096; func _[T interface{ ~int8 | ~int16 | ~int32 }](x T) { _ = x < 0 }", expr: "0", typ: "T" },
        struct { src: string, expr: string, typ: string } { src: "package p; import \"unsafe\"; type S struct { f int }; var s S; var _ = unsafe.Offsetof(s.f)", expr: "s.f", typ: "int" },
        struct { src: string, expr: string, typ: string } { src: "package p; type T interface { M(int) }", expr: "func(int)", typ: "func(int)" },
        struct { src: string, expr: string, typ: string } { src: "package u0a; func _[_ interface{int}]() {}", expr: "int", typ: "int" },
        struct { src: string, expr: string, typ: string } { src: "package u1a; func _[_ interface{~int}]() {}", expr: "~int", typ: "~int" },
        struct { src: string, expr: string, typ: string } { src: "package u2a; func _[_ interface{int | string}]() {}", expr: "int | string", typ: "int | string" },
        struct { src: string, expr: string, typ: string } { src: "package u3a; func _[_ interface{int | string | ~bool}]() {}", expr: "int | string | ~bool", typ: "int | string | ~bool" },
        struct { src: string, expr: string, typ: string } { src: "package u3a; func _[_ interface{int | string | ~bool}]() {}", expr: "int | string", typ: "int | string" },
        struct { src: string, expr: string, typ: string } { src: "package u3a; func _[_ interface{int | string | ~bool}]() {}", expr: "~bool", typ: "~bool" },
        struct { src: string, expr: string, typ: string } { src: "package u3a; func _[_ interface{int | string | ~float64|~bool}]() {}", expr: "int | string | ~float64", typ: "int | string | ~float64" },
        struct { src: string, expr: string, typ: string } { src: "package u0b; func _[_ int]() {}", expr: "int", typ: "int" },
        struct { src: string, expr: string, typ: string } { src: "package u1b; func _[_ ~int]() {}", expr: "~int", typ: "~int" },
        struct { src: string, expr: string, typ: string } { src: "package u2b; func _[_ int | string]() {}", expr: "int | string", typ: "int | string" },
        struct { src: string, expr: string, typ: string } { src: "package u3b; func _[_ int | string | ~bool]() {}", expr: "int | string | ~bool", typ: "int | string | ~bool" },
        struct { src: string, expr: string, typ: string } { src: "package u3b; func _[_ int | string | ~bool]() {}", expr: "int | string", typ: "int | string" },
        struct { src: string, expr: string, typ: string } { src: "package u3b; func _[_ int | string | ~bool]() {}", expr: "~bool", typ: "~bool" },
        struct { src: string, expr: string, typ: string } { src: "package u3b; func _[_ int | string | ~float64|~bool]() {}", expr: "int | string | ~float64", typ: "int | string | ~float64" },
        struct { src: string, expr: string, typ: string } { src: "package u0c; type _ interface{int}", expr: "int", typ: "int" },
        struct { src: string, expr: string, typ: string } { src: "package u1c; type _ interface{~int}", expr: "~int", typ: "~int" },
        struct { src: string, expr: string, typ: string } { src: "package u2c; type _ interface{int | string}", expr: "int | string", typ: "int | string" },
        struct { src: string, expr: string, typ: string } { src: "package u3c; type _ interface{int | string | ~bool}", expr: "int | string | ~bool", typ: "int | string | ~bool" },
        struct { src: string, expr: string, typ: string } { src: "package u3c; type _ interface{int | string | ~bool}", expr: "int | string", typ: "int | string" },
        struct { src: string, expr: string, typ: string } { src: "package u3c; type _ interface{int | string | ~bool}", expr: "~bool", typ: "~bool" },
        struct { src: string, expr: string, typ: string } { src: "package u3c; type _ interface{int | string | ~float64|~bool}", expr: "int | string | ~float64", typ: "int | string | ~float64" },
        struct { src: string, expr: string, typ: string } { src: "package r1; var _ func(int) = g; func g[P any](P) {}", expr: "g", typ: "func(int)" },
        struct { src: string, expr: string, typ: string } { src: "package r2; var _ func(int) = g[int]; func g[P any](P) {}", expr: "g", typ: "func[P any](P)" },
        struct { src: string, expr: string, typ: string } { src: "package r3; var _ func(int) = g[int]; func g[P any](P) {}", expr: "g[int]", typ: "func(int)" },
        struct { src: string, expr: string, typ: string } { src: "package r4; var _ func(int, string) = g; func g[P, Q any](P, Q) {}", expr: "g", typ: "func(int, string)" },
        struct { src: string, expr: string, typ: string } { src: "package r5; var _ func(int, string) = g[int]; func g[P, Q any](P, Q) {}", expr: "g", typ: "func[P, Q any](P, Q)" },
        struct { src: string, expr: string, typ: string } { src: "package r6; var _ func(int, string) = g[int]; func g[P, Q any](P, Q) {}", expr: "g[int]", typ: "func(int, string)" },
        struct { src: string, expr: string, typ: string } { src: "package s1; func _() { f(g) }; func f(func(int)) {}; func g[P any](P) {}", expr: "g", typ: "func(int)" },
        struct { src: string, expr: string, typ: string } { src: "package s2; func _() { f(g[int]) }; func f(func(int)) {}; func g[P any](P) {}", expr: "g", typ: "func[P any](P)" },
        struct { src: string, expr: string, typ: string } { src: "package s3; func _() { f(g[int]) }; func f(func(int)) {}; func g[P any](P) {}", expr: "g[int]", typ: "func(int)" },
        struct { src: string, expr: string, typ: string } { src: "package s4; func _() { f(g) }; func f(func(int, string)) {}; func g[P, Q any](P, Q) {}", expr: "g", typ: "func(int, string)" },
        struct { src: string, expr: string, typ: string } { src: "package s5; func _() { f(g[int]) }; func f(func(int, string)) {}; func g[P, Q any](P, Q) {}", expr: "g", typ: "func[P, Q any](P, Q)" },
        struct { src: string, expr: string, typ: string } { src: "package s6; func _() { f(g[int]) }; func f(func(int, string)) {}; func g[P, Q any](P, Q) {}", expr: "g[int]", typ: "func(int, string)" },
        struct { src: string, expr: string, typ: string } { src: "package s7; func _() { f(g, h) }; func f[P any](func(int, P), func(P, string)) {}; func g[P any](P, P) {}; func h[P, Q any](P, Q) {}", expr: "g", typ: "func(int, int)" },
        struct { src: string, expr: string, typ: string } { src: "package s8; func _() { f(g, h) }; func f[P any](func(int, P), func(P, string)) {}; func g[P any](P, P) {}; func h[P, Q any](P, Q) {}", expr: "h", typ: "func(int, string)" },
        struct { src: string, expr: string, typ: string } { src: "package s9; func _() { f(g, h[int]) }; func f[P any](func(int, P), func(P, string)) {}; func g[P any](P, P) {}; func h[P, Q any](P, Q) {}", expr: "h", typ: "func[P, Q any](P, Q)" },
        struct { src: string, expr: string, typ: string } { src: "package s10; func _() { f(g, h[int]) }; func f[P any](func(int, P), func(P, string)) {}; func g[P any](P, P) {}; func h[P, Q any](P, Q) {}", expr: "h[int]", typ: "func(int, string)" },
        struct { src: string, expr: string, typ: string } { src: "package qa1; type T int; var x T", expr: "T", typ: "qa1.T" },
        struct { src: string, expr: string, typ: string } { src: "package qa2; type T int; var x (T)", expr: "T", typ: "qa2.T" },
        struct { src: string, expr: string, typ: string } { src: "package qa4; type T int; var x ((T))", expr: "T", typ: "qa4.T" },
        struct { src: string, expr: string, typ: string } { src: "package qa7; type T int; var x *T", expr: "T", typ: "qa7.T" },
        struct { src: string, expr: string, typ: string } { src: "package qa8; type T int; var x *T", expr: "*T", typ: "*qa8.T" },
        struct { src: string, expr: string, typ: string } { src: "package qa9; type T int; var x (*T)", expr: "T", typ: "qa9.T" },
        struct { src: string, expr: string, typ: string } { src: "package qa10; type T int; var x (*T)", expr: "*T", typ: "*qa10.T" },
        struct { src: string, expr: string, typ: string } { src: "package qa11; type T int; var x *(T)", expr: "T", typ: "qa11.T" },
        struct { src: string, expr: string, typ: string } { src: "package qb1; type T int; func _(T)", expr: "T", typ: "qb1.T" },
        struct { src: string, expr: string, typ: string } { src: "package qb2; type T int; func _((T))", expr: "T", typ: "qb2.T" },
        struct { src: string, expr: string, typ: string } { src: "package qb4; type T int; func _(((T)))", expr: "T", typ: "qb4.T" },
        struct { src: string, expr: string, typ: string } { src: "package qb7; type T int; func _(*T)", expr: "T", typ: "qb7.T" },
        struct { src: string, expr: string, typ: string } { src: "package qb8; type T int; func _(*T)", expr: "*T", typ: "*qb8.T" },
        struct { src: string, expr: string, typ: string } { src: "package qb9; type T int; func _((*T))", expr: "T", typ: "qb9.T" },
        struct { src: string, expr: string, typ: string } { src: "package qb10; type T int; func _((*T))", expr: "*T", typ: "*qb10.T" },
        struct { src: string, expr: string, typ: string } { src: "package qb11; type T int; func _(*(T))", expr: "T", typ: "qb11.T" },
        struct { src: string, expr: string, typ: string } { src: "package qc1; type T int; func (T) _() {}", expr: "T", typ: "qc1.T" },
        struct { src: string, expr: string, typ: string } { src: "package qc2; type T int; func ((T)) _() {}", expr: "T", typ: "qc2.T" },
        struct { src: string, expr: string, typ: string } { src: "package qc4; type T int; func (((T))) _() {}", expr: "T", typ: "qc4.T" },
        struct { src: string, expr: string, typ: string } { src: "package qc7; type T int; func (*T) _() {}", expr: "T", typ: "qc7.T" },
        struct { src: string, expr: string, typ: string } { src: "package qc8; type T int; func (*T) _() {}", expr: "*T", typ: "*qc8.T" },
        struct { src: string, expr: string, typ: string } { src: "package qc9; type T int; func ((*T)) _() {}", expr: "T", typ: "qc9.T" },
        struct { src: string, expr: string, typ: string } { src: "package qc10; type T int; func ((*T)) _() {}", expr: "*T", typ: "*qc10.T" },
        struct { src: string, expr: string, typ: string } { src: "package qc11; type T int; func (*(T)) _() {}", expr: "T", typ: "qc11.T" },
        struct { src: string, expr: string, typ: string } { src: "package qd1; type T[_ any] int; var x T[int]", expr: "T", typ: "qd1.T[_ any]" },
        struct { src: string, expr: string, typ: string } { src: "package qd2; type T[_ any] int; var x (T[int])", expr: "T[int]", typ: "qd2.T[int]" },
        struct { src: string, expr: string, typ: string } { src: "package qd4; type T[_ any] int; var x ((T[int]))", expr: "T", typ: "qd4.T[_ any]" },
        struct { src: string, expr: string, typ: string } { src: "package qd7; type T[_ any] int; var x *T[int]", expr: "T", typ: "qd7.T[_ any]" },
        struct { src: string, expr: string, typ: string } { src: "package qd8; type T[_ any] int; var x *T[int]", expr: "*T[int]", typ: "*qd8.T[int]" },
        struct { src: string, expr: string, typ: string } { src: "package qd9; type T[_ any] int; var x (*T[int])", expr: "T", typ: "qd9.T[_ any]" },
        struct { src: string, expr: string, typ: string } { src: "package qd10; type T[_ any] int; var x (*T[int])", expr: "*T[int]", typ: "*qd10.T[int]" },
        struct { src: string, expr: string, typ: string } { src: "package qd11; type T[_ any] int; var x *(T[int])", expr: "T[int]", typ: "qd11.T[int]" },
        struct { src: string, expr: string, typ: string } { src: "package qe1; type T[_ any] int; func _(T[int])", expr: "T", typ: "qe1.T[_ any]" },
        struct { src: string, expr: string, typ: string } { src: "package qe2; type T[_ any] int; func _((T[int]))", expr: "T[int]", typ: "qe2.T[int]" },
        struct { src: string, expr: string, typ: string } { src: "package qe4; type T[_ any] int; func _(((T[int])))", expr: "T", typ: "qe4.T[_ any]" },
        struct { src: string, expr: string, typ: string } { src: "package qe7; type T[_ any] int; func _(*T[int])", expr: "T", typ: "qe7.T[_ any]" },
        struct { src: string, expr: string, typ: string } { src: "package qe8; type T[_ any] int; func _(*T[int])", expr: "*T[int]", typ: "*qe8.T[int]" },
        struct { src: string, expr: string, typ: string } { src: "package qe9; type T[_ any] int; func _((*T[int]))", expr: "T", typ: "qe9.T[_ any]" },
        struct { src: string, expr: string, typ: string } { src: "package qe10; type T[_ any] int; func _((*T[int]))", expr: "*T[int]", typ: "*qe10.T[int]" },
        struct { src: string, expr: string, typ: string } { src: "package qe11; type T[_ any] int; func _(*(T[int]))", expr: "T[int]", typ: "qe11.T[int]" },
        struct { src: string, expr: string, typ: string } { src: "package qf1; type T[_ any] int; func (T[_]) _() {}", expr: "T", typ: "qf1.T[_ any]" },
        struct { src: string, expr: string, typ: string } { src: "package qf2; type T[_ any] int; func ((T[_])) _() {}", expr: "T[_]", typ: "qf2.T[_]" },
        struct { src: string, expr: string, typ: string } { src: "package qf4; type T[_ any] int; func (((T[_]))) _() {}", expr: "T", typ: "qf4.T[_ any]" },
        struct { src: string, expr: string, typ: string } { src: "package qf7; type T[_ any] int; func (*T[_]) _() {}", expr: "T", typ: "qf7.T[_ any]" },
        struct { src: string, expr: string, typ: string } { src: "package qf8; type T[_ any] int; func (*T[_]) _() {}", expr: "*T[_]", typ: "*qf8.T[_]" },
        struct { src: string, expr: string, typ: string } { src: "package qf9; type T[_ any] int; func ((*T[_])) _() {}", expr: "T", typ: "qf9.T[_ any]" },
        struct { src: string, expr: string, typ: string } { src: "package qf10; type T[_ any] int; func ((*T[_])) _() {}", expr: "*T[_]", typ: "*qf10.T[_]" },
        struct { src: string, expr: string, typ: string } { src: "package qf11; type T[_ any] int; func (*(T[_])) _() {}", expr: "T[_]", typ: "qf11.T[_]" },
        struct { src: string, expr: string, typ: string } { src: "package t1; type T[_ any] int; func (T[P]) _() {}", expr: "P", typ: "P" },
        struct { src: string, expr: string, typ: string } { src: "package t2; type T[_, _ any] int; func (T[P, Q]) _() {}", expr: "P", typ: "P" },
        struct { src: string, expr: string, typ: string } { src: "package t3; type T[_, _ any] int; func (T[P, Q]) _() {}", expr: "Q", typ: "Q" }
    ]
    for test in tests {
        let mutable info = Info { types: ({syntax::Expr: TypeAndValue})::new() }
        let mutable name: string = ""
        if strings::has_prefix(test.src, BROKEN_PKG) {
            let (mutable pkg, err) = typecheck(test.src, nil, &info)
            if err == nil {
                t.errorf("package %s: expected to fail but passed", pkg.name())
                continue
            }
            if pkg != nil {
                name = pkg.name()
            }
        } else {
            name = must_typecheck(test.src, nil, &info).name()
        }
        let mutable typ: Type = nil
        for (e, tv) in info.types {
            if expr_string(e) == test.expr {
                typ = tv.type
                break
            }
        }
        if typ == nil {
            t.errorf("package %s: no type found for %s", name, test.expr)
            continue
        }
        {
            let got = typ.string()
            if got != test.typ {
                t.errorf("package %s: expr = %s: got %s; want %s", name, test.expr, got, test.typ)
            }
        }
    }
}

export function test_instance_info(mutable t: &testing::T) {
    const LIB = "package lib\n\nfunc F[P any](P) {}\n\ntype T[P any] []P\n"
    struct TestInst {
        name: string,
        targs: [string],
        typ: string,
    }
    let tests: [struct { src: string, instances: [TestInst] }] = [
        struct { src: string, instances: [TestInst] } { src: "package p0; func f[T any](T) {}; func _() { f(42) }", instances: [TestInst { name: "f", targs: ["int"], typ: "func(int)" }] },
        struct { src: string, instances: [TestInst] } { src: "package p1; func f[T any](T) T { panic(0) }; func _() { f('@') }", instances: [TestInst { name: "f", targs: ["rune"], typ: "func(rune) rune" }] },
        struct { src: string, instances: [TestInst] } { src: "package p2; func f[T any](...T) T { panic(0) }; func _() { f(0i) }", instances: [TestInst { name: "f", targs: ["complex128"], typ: "func(...complex128) complex128" }] },
        struct { src: string, instances: [TestInst] } { src: "package p3; func f[A, B, C any](A, *B, []C) {}; func _() { f(1.2, new(string), []byte{}) }", instances: [TestInst { name: "f", targs: ["float64", "string", "byte"], typ: "func(float64, *string, []byte)" }] },
        struct { src: string, instances: [TestInst] } { src: "package p4; func f[A, B any](A, *B, ...[]B) {}; func _() { f(1.2, new(byte)) }", instances: [TestInst { name: "f", targs: ["float64", "byte"], typ: "func(float64, *byte, ...[]byte)" }] },
        struct { src: string, instances: [TestInst] } { src: "package s1; func f[T any, P interface{*T}](x T) {}; func _(x string) { f(x) }", instances: [TestInst { name: "f", targs: ["string", "*string"], typ: "func(x string)" }] },
        struct { src: string, instances: [TestInst] } { src: "package s2; func f[T any, P interface{*T}](x []T) {}; func _(x []int) { f(x) }", instances: [TestInst { name: "f", targs: ["int", "*int"], typ: "func(x []int)" }] },
        struct { src: string, instances: [TestInst] } { src: "package s3; type C[T any] interface{chan<- T}; func f[T any, P C[T]](x []T) {}; func _(x []int) { f(x) }", instances: [TestInst { name: "C", targs: ["T"], typ: "interface{chan<- T}" }, TestInst { name: "f", targs: ["int", "chan<- int"], typ: "func(x []int)" }] },
        struct { src: string, instances: [TestInst] } { src: "package s4; type C[T any] interface{chan<- T}; func f[T any, P C[T], Q C[[]*P]](x []T) {}; func _(x []int) { f(x) }", instances: [TestInst { name: "C", targs: ["T"], typ: "interface{chan<- T}" }, TestInst { name: "C", targs: ["[]*P"], typ: "interface{chan<- []*P}" }, TestInst { name: "f", targs: ["int", "chan<- int", "chan<- []*chan<- int"], typ: "func(x []int)" }] },
        struct { src: string, instances: [TestInst] } { src: "package t1; func f[T any, P interface{*T}]() T { panic(0) }; func _() { _ = f[string] }", instances: [TestInst { name: "f", targs: ["string", "*string"], typ: "func() string" }] },
        struct { src: string, instances: [TestInst] } { src: "package t2; func f[T any, P interface{*T}]() T { panic(0) }; func _() { _ = (f[string]) }", instances: [TestInst { name: "f", targs: ["string", "*string"], typ: "func() string" }] },
        struct { src: string, instances: [TestInst] } { src: "package t3; type C[T any] interface{chan<- T}; func f[T any, P C[T], Q C[[]*P]]() []T { return nil }; func _() { _ = f[int] }", instances: [TestInst { name: "C", targs: ["T"], typ: "interface{chan<- T}" }, TestInst { name: "C", targs: ["[]*P"], typ: "interface{chan<- []*P}" }, TestInst { name: "f", targs: ["int", "chan<- int", "chan<- []*chan<- int"], typ: "func() []int" }] },
        struct { src: string, instances: [TestInst] } { src: "package t4; type C[T any] interface{chan<- T}; func f[T any, P C[T], Q C[[]*P]]() []T { return nil }; func _() { _ = (f[int]) }", instances: [TestInst { name: "C", targs: ["T"], typ: "interface{chan<- T}" }, TestInst { name: "C", targs: ["[]*P"], typ: "interface{chan<- []*P}" }, TestInst { name: "f", targs: ["int", "chan<- int", "chan<- []*chan<- int"], typ: "func() []int" }] },
        struct { src: string, instances: [TestInst] } { src: "package i0; import \"lib\"; func _() { lib.F(42) }", instances: [TestInst { name: "F", targs: ["int"], typ: "func(int)" }] },
        struct { src: string, instances: [TestInst] } { src: "package duplfunc0; func f[T any](T) {}; func _() { f(42); f(\"foo\"); f[int](3) }", instances: [TestInst { name: "f", targs: ["int"], typ: "func(int)" }, TestInst { name: "f", targs: ["string"], typ: "func(string)" }, TestInst { name: "f", targs: ["int"], typ: "func(int)" }] },
        struct { src: string, instances: [TestInst] } { src: "package duplfunc1; import \"lib\"; func _() { lib.F(42); lib.F(\"foo\"); lib.F(3) }", instances: [TestInst { name: "F", targs: ["int"], typ: "func(int)" }, TestInst { name: "F", targs: ["string"], typ: "func(string)" }, TestInst { name: "F", targs: ["int"], typ: "func(int)" }] },
        struct { src: string, instances: [TestInst] } { src: "package type0; type T[P interface{~int}] struct{ x P }; var _ T[int]", instances: [TestInst { name: "T", targs: ["int"], typ: "struct{x int}" }] },
        struct { src: string, instances: [TestInst] } { src: "package type1; type T[P interface{~int}] struct{ x P }; var _ (T[int])", instances: [TestInst { name: "T", targs: ["int"], typ: "struct{x int}" }] },
        struct { src: string, instances: [TestInst] } { src: "package type2; type T[P interface{~int}] struct{ x P }; var _ T[(int)]", instances: [TestInst { name: "T", targs: ["int"], typ: "struct{x int}" }] },
        struct { src: string, instances: [TestInst] } { src: "package type3; type T[P1 interface{~[]P2}, P2 any] struct{ x P1; y P2 }; var _ T[[]int, int]", instances: [TestInst { name: "T", targs: ["[]int", "int"], typ: "struct{x []int; y int}" }] },
        struct { src: string, instances: [TestInst] } { src: "package type4; import \"lib\"; var _ lib.T[int]", instances: [TestInst { name: "T", targs: ["int"], typ: "[]int" }] },
        struct { src: string, instances: [TestInst] } { src: "package dupltype0; type T[P interface{~int}] struct{ x P }; var x T[int]; var y T[int]", instances: [TestInst { name: "T", targs: ["int"], typ: "struct{x int}" }, TestInst { name: "T", targs: ["int"], typ: "struct{x int}" }] },
        struct { src: string, instances: [TestInst] } { src: "package dupltype1; type T[P ~int] struct{ x P }; func (r *T[Q]) add(z T[Q]) { r.x += z.x }", instances: [TestInst { name: "T", targs: ["Q"], typ: "struct{x Q}" }, TestInst { name: "T", targs: ["Q"], typ: "struct{x Q}" }] },
        struct { src: string, instances: [TestInst] } { src: "package dupltype1; import \"lib\"; var x lib.T[int]; var y lib.T[int]; var z lib.T[string]", instances: [TestInst { name: "T", targs: ["int"], typ: "[]int" }, TestInst { name: "T", targs: ["int"], typ: "[]int" }, TestInst { name: "T", targs: ["string"], typ: "[]string" }] },
        struct { src: string, instances: [TestInst] } { src: "package issue51803; func foo[T any](T) {}; func _() { foo[int]( /* leave arg away on purpose */ ) }", instances: [TestInst { name: "foo", targs: ["int"], typ: "func(int)" }] },
        struct { src: string, instances: [TestInst] } { src: "package reverse1a; var f func(int) = g; func g[P any](P) {}", instances: [TestInst { name: "g", targs: ["int"], typ: "func(int)" }] },
        struct { src: string, instances: [TestInst] } { src: "package reverse1b; func f(func(int)) {}; func g[P any](P) {}; func _() { f(g) }", instances: [TestInst { name: "g", targs: ["int"], typ: "func(int)" }] },
        struct { src: string, instances: [TestInst] } { src: "package reverse2a; var f func(int, string) = g; func g[P, Q any](P, Q) {}", instances: [TestInst { name: "g", targs: ["int", "string"], typ: "func(int, string)" }] },
        struct { src: string, instances: [TestInst] } { src: "package reverse2b; func f(func(int, string)) {}; func g[P, Q any](P, Q) {}; func _() { f(g) }", instances: [TestInst { name: "g", targs: ["int", "string"], typ: "func(int, string)" }] },
        struct { src: string, instances: [TestInst] } { src: "package reverse2c; func f(func(int, string)) {}; func g[P, Q any](P, Q) {}; func _() { f(g[int]) }", instances: [TestInst { name: "g", targs: ["int", "string"], typ: "func(int, string)" }] },
        struct { src: string, instances: [TestInst] } { src: "package reverse3b; func f[R any](func(int) R) {}; func g[P any](P) string { return \"\" }; func _() { f(g) }", instances: [TestInst { name: "f", targs: ["string"], typ: "func(func(int) string)" }, TestInst { name: "g", targs: ["int"], typ: "func(int) string" }] },
        struct { src: string, instances: [TestInst] } { src: "package reverse4a; var _, _ func([]int, *float32) = g, h; func g[P, Q any]([]P, *Q) {}; func h[R any]([]R, *float32) {}", instances: [TestInst { name: "g", targs: ["int", "float32"], typ: "func([]int, *float32)" }, TestInst { name: "h", targs: ["int"], typ: "func([]int, *float32)" }] },
        struct { src: string, instances: [TestInst] } { src: "package reverse4b; func f(_, _ func([]int, *float32)) {}; func g[P, Q any]([]P, *Q) {}; func h[R any]([]R, *float32) {}; func _() { f(g, h) }", instances: [TestInst { name: "g", targs: ["int", "float32"], typ: "func([]int, *float32)" }, TestInst { name: "h", targs: ["int"], typ: "func([]int, *float32)" }] },
        struct { src: string, instances: [TestInst] } { src: "package issue59956; func f(func(int), func(string), func(bool)) {}; func g[P any](P) {}; func _() { f(g, g, g) }", instances: [TestInst { name: "g", targs: ["int"], typ: "func(int)" }, TestInst { name: "g", targs: ["string"], typ: "func(string)" }, TestInst { name: "g", targs: ["bool"], typ: "func(bool)" }] }
    ]
    for test in tests {
        let mutable imports = TestImporter::new()
        let mutable conf = Config { importer: imports }
        let inst_map = ({&syntax::Name: Instance})::new()
        let use_map = ({&syntax::Name: Object})::new()
        let make_pkg = function(src: string) -> &Package {
            let (mutable pkg, err) = typecheck(src, &conf, &Info { instances: inst_map, uses: use_map })
            if err != nil and (pkg == nil or pkg.name() != "issue51803") {
                t.fatal(err)
            }
            imports[pkg.name()] = pkg
            return pkg
        }
        make_pkg(LIB)
        let mutable pkg = make_pkg(test.src)
        t.run(pkg.name(), function(mutable t: &testing::T) {
            let instances = sorted_instances(inst_map)
            {
                let got = instances.length()
                let want = test.instances.length()
                if got != want {
                    t.fatalf("got %d instances, want %d", got, want)
                }
            }
            for (ii, inst) in instances {
                let mutable targs: [Type] = nil
                {
                    let mutable i = 0
                    while i < inst.inst.type_args.len() {
                        targs = targs.appending(inst.inst.type_args.at(i))
                        i += 1
                    }
                }
                let typ = inst.inst.type
                let test_inst = test.instances[ii]
                {
                    let got = inst.name.value
                    if got != test_inst.name {
                        t.fatalf("got name %s, want %s", got, test_inst.name)
                    }
                }
                if targs.length() != test_inst.targs.length() {
                    t.fatalf("got %d type arguments; want %d", targs.length(), test_inst.targs.length())
                }
                for (i, targ) in targs {
                    {
                        let got = targ.string()
                        if got != test_inst.targs[i] {
                            t.errorf("type argument %d: got %s; want %s", i, got, test_inst.targs[i])
                        }
                    }
                }
                {
                    let got = typ.underlying().string()
                    if got != test_inst.typ {
                        t.errorf("package %s: got %s; want %s", pkg.name(), got, test_inst.typ)
                    }
                }
                let ptype = use_map[inst.name].type()
                let (lister, _) = try_as<interface { function type_params() -> &TypeParamList }>(ptype)
                if lister == nil or lister.type_params().len() == 0 {
                    t.fatalf("info.Types[%v] = %v, want parameterized type", inst.name, ptype)
                }
                let (inst2, err) = instantiate(nil, ptype, targs, true)
                if err != nil {
                    t.errorf("Instantiate(%v, %v) failed: %v", ptype, targs, err)
                }
                if not identical(inst.inst.type, inst2) {
                    t.errorf("%v and %v are not identical", inst.inst.type, inst2)
                }
            }
        })
    }
}

struct RecordedInstance {
    export name: &syntax::Name,
    export inst: Instance,
}

function sorted_instances(m: {&syntax::Name: Instance}) -> [RecordedInstance] {
    let mutable instances: [RecordedInstance] = nil
    for (id, inst) in m {
        instances = instances.appending(RecordedInstance { name: id, inst: inst })
    }
    slices::sort_func(instances, function(mutable a: RecordedInstance, mutable b: RecordedInstance) -> integer {
        return cmp_pos(a.name.pos(), b.name.pos())
    })
    return instances
}

export function test_defs_info(mutable t: &testing::T) {
    let tests: [struct { src: string, obj: string, want: string }] = [
        struct { src: string, obj: string, want: string } { src: "package p0; const x = 42", obj: "x", want: "const p0.x untyped int" },
        struct { src: string, obj: string, want: string } { src: "package p1; const x int = 42", obj: "x", want: "const p1.x int" },
        struct { src: string, obj: string, want: string } { src: "package p2; var x int", obj: "x", want: "var p2.x int" },
        struct { src: string, obj: string, want: string } { src: "package p3; type x int", obj: "x", want: "type p3.x int" },
        struct { src: string, obj: string, want: string } { src: "package p4; func f()", obj: "f", want: "func p4.f()" },
        struct { src: string, obj: string, want: string } { src: "package p5; func f() int { x, _ := 1, 2; return x }", obj: "_", want: "var _ int" },
        struct { src: string, obj: string, want: string } { src: "package g0; type x[T any] int", obj: "x", want: "type g0.x[T any] int" },
        struct { src: string, obj: string, want: string } { src: "package g1; func f[T any]() {}", obj: "f", want: "func g1.f[T any]()" },
        struct { src: string, obj: string, want: string } { src: "package g2; type x[T any] int; func (*x[_]) m() {}", obj: "m", want: "func (*g2.x[_]).m()" },
        struct { src: string, obj: string, want: string } { src: "package r0; type T[_ any] int; func (T[P]) _() {}", obj: "P", want: "type parameter P any" },
        struct { src: string, obj: string, want: string } { src: "package r1; type T[_, _ any] int; func (T[P, Q]) _() {}", obj: "P", want: "type parameter P any" },
        struct { src: string, obj: string, want: string } { src: "package r2; type T[_, _ any] int; func (T[P, Q]) _() {}", obj: "Q", want: "type parameter Q any" }
    ]
    for test in tests {
        let mutable info = Info { defs: ({&syntax::Name: Object})::new() }
        let name = must_typecheck(test.src, nil, &info).name()
        let mutable def: Object = nil
        for (id, obj) in info.defs {
            if id.value == test.obj {
                def = obj
                break
            }
        }
        if def == nil {
            t.errorf("package %s: %s not found", name, test.obj)
            continue
        }
        {
            let got = def.string()
            if got != test.want {
                t.errorf("package %s: got %s; want %s", name, got, test.want)
            }
        }
    }
}

export function test_uses_info(mutable t: &testing::T) {
    let tests: [struct { src: string, obj: string, want: string }] = [
        struct { src: string, obj: string, want: string } { src: "package p0; func _() { _ = x }; const x = 42", obj: "x", want: "const p0.x untyped int" },
        struct { src: string, obj: string, want: string } { src: "package p1; func _() { _ = x }; const x int = 42", obj: "x", want: "const p1.x int" },
        struct { src: string, obj: string, want: string } { src: "package p2; func _() { _ = x }; var x int", obj: "x", want: "var p2.x int" },
        struct { src: string, obj: string, want: string } { src: "package p3; func _() { type _ x }; type x int", obj: "x", want: "type p3.x int" },
        struct { src: string, obj: string, want: string } { src: "package p4; func _() { _ = f }; func f()", obj: "f", want: "func p4.f()" },
        struct { src: string, obj: string, want: string } { src: "package g0; func _[T any]() { _ = x }; const x = 42", obj: "x", want: "const g0.x untyped int" },
        struct { src: string, obj: string, want: string } { src: "package g1; func _[T any](x T) { }", obj: "T", want: "type parameter T any" },
        struct { src: string, obj: string, want: string } { src: "package g2; type N[A any] int; var _ N[int]", obj: "N", want: "type g2.N[A any] int" },
        struct { src: string, obj: string, want: string } { src: "package g3; type N[A any] int; func (N[_]) m() {}", obj: "N", want: "type g3.N[A any] int" },
        struct { src: string, obj: string, want: string } { src: "package s1; type N[A any] struct{ a A }; var f = N[int]{}.a", obj: "a", want: "field a int" },
        struct { src: string, obj: string, want: string } { src: "package s2; type N[A any] struct{ a A }; func (r N[B]) m(b B) { r.a = b }", obj: "a", want: "field a B" },
        struct { src: string, obj: string, want: string } { src: "package m0; type N[A any] int; func (r N[B]) m() { r.n() }; func (N[C]) n() {}", obj: "n", want: "func (m0.N[B]).n()" },
        struct { src: string, obj: string, want: string } { src: "package m1; type N[A any] int; func (r N[B]) m() { }; var f = N[int].m", obj: "m", want: "func (m1.N[int]).m()" },
        struct { src: string, obj: string, want: string } { src: "package m2; func _[A any](v interface{ m() A }) { v.m() }", obj: "m", want: "func (interface).m() A" },
        struct { src: string, obj: string, want: string } { src: "package m3; func f[A any]() interface{ m() A } { return nil }; var _ = f[int]().m()", obj: "m", want: "func (interface).m() int" },
        struct { src: string, obj: string, want: string } { src: "package m4; type T[A any] func() interface{ m() A }; var x T[int]; var y = x().m", obj: "m", want: "func (interface).m() int" },
        struct { src: string, obj: string, want: string } { src: "package m5; type T[A any] interface{ m() A }; func _[B any](t T[B]) { t.m() }", obj: "m", want: "func (m5.T[B]).m() B" },
        struct { src: string, obj: string, want: string } { src: "package m6; type T[A any] interface{ m() }; func _[B any](t T[B]) { t.m() }", obj: "m", want: "func (m6.T[B]).m()" },
        struct { src: string, obj: string, want: string } { src: "package m7; type T[A any] interface{ m() A }; func _(t T[int]) { t.m() }", obj: "m", want: "func (m7.T[int]).m() int" },
        struct { src: string, obj: string, want: string } { src: "package m8; type T[A any] interface{ m() }; func _(t T[int]) { t.m() }", obj: "m", want: "func (m8.T[int]).m()" },
        struct { src: string, obj: string, want: string } { src: "package m9; type T[A any] interface{ m() }; func _(t T[int]) { _ = t.m }", obj: "m", want: "func (m9.T[int]).m()" },
        struct { src: string, obj: string, want: string } { src: "package m10; type E[A any] interface{ m() }; type T[B any] interface{ E[B]; n() }; func _(t T[int]) { t.m() }", obj: "m", want: "func (m10.E[int]).m()" },
        struct { src: string, obj: string, want: string } { src: "package r0; type T[_ any] int; func (T[P]) _() {}", obj: "P", want: "type parameter P any" },
        struct { src: string, obj: string, want: string } { src: "package r1; type T[_, _ any] int; func (T[P, Q]) _() {}", obj: "P", want: "type parameter P any" },
        struct { src: string, obj: string, want: string } { src: "package r2; type T[_, _ any] int; func (T[P, Q]) _() {}", obj: "Q", want: "type parameter Q any" }
    ]
    for test in tests {
        let mutable info = Info { uses: ({&syntax::Name: Object})::new() }
        let name = must_typecheck(test.src, nil, &info).name()
        let mutable use: Object = nil
        for (id, obj) in info.uses {
            if id.value == test.obj {
                if use != nil {
                    panic(fmt::sprintf("multiple uses of %q", id.value))
                }
                use = obj
            }
        }
        if use == nil {
            t.errorf("package %s: %s not found", name, test.obj)
            continue
        }
        {
            let got = use.string()
            if got != test.want {
                t.errorf("package %s: got %s; want %s", name, got, test.want)
            }
        }
    }
}

export function test_generic_method_info(mutable t: &testing::T) {
    let src = "package p\n\ntype N[A any] int\n\nfunc (r N[B]) m() { r.m(); r.n() }\n\nfunc (r *N[C]) n() {  }\n"
    let f = must_parse(src)
    let mutable info = Info { defs: ({&syntax::Name: Object})::new(), uses: ({&syntax::Name: Object})::new(), selections: ({&syntax::SelectorExpr: &Selection})::new() }
    let mutable conf: Config = types2_pkg::Config {}
    let (mutable pkg, err) = conf.check("p", [f], &info)
    if err != nil {
        t.fatal(err)
    }
    let mutable n_1 = assert_as<&Named>(pkg.scope().lookup("N").type())
    let mutable gm = n_1.method(0)
    let mutable gn = n_1.method(1)
    if gm.name() == "n" {
        (gm, gn) = (gn, gm)
    }
    let mutable dm: &Func = nil
    let mutable dn: &Func = nil
    let mutable dmm: &Func = nil
    let mutable dmn: &Func = nil
    for decl in f.decl_list {
        let (fdecl, ok) = try_as<&syntax::FuncDecl>(decl)
        if not ok {
            continue
        }
        let def = assert_as<&Func>(info.defs[fdecl.name])
        when fdecl.name.value is {
            "m" => {
                dm = def
                syntax::inspect(fdecl.body, function(n: syntax::Node) -> boolean {
                    {
                        let (call, ok) = try_as<&syntax::CallExpr>(n)
                        if ok {
                            let sel = assert_as<&syntax::SelectorExpr>(call.fun)
                            let use = assert_as<&Func>(info.uses[sel.sel])
                            let mutable selection = info.selections[sel]
                            if selection.kind() != METHOD_VAL {
                                t.errorf("Selection kind = %v, want %v", selection.kind(), METHOD_VAL)
                            }
                            if selection.obj() != use {
                                t.errorf("info.Selections contains %v, want %v", selection.obj(), use)
                            }
                            when sel.sel.value is {
                                "m" => {
                                    dmm = use
                                }
                                "n" => {
                                    dmn = use
                                }
                            }
                        }
                    }
                    return true
                })
            }
            "n" => {
                dn = def
            }
        }
    }
    if gm != dm {
        t.errorf("N.Method(...) returns %v for \"m\", but Info.Defs has %v", gm, dm)
    }
    if gn != dn {
        t.errorf("N.Method(...) returns %v for \"n\", but Info.Defs has %v", gn, dn)
    }
    if dmm == dm {
        t.errorf("Inside \"m\", r.m uses %v, want a func distinct from %v", dmm, dm)
    }
    if dmn == dn {
        t.errorf("Inside \"m\", r.n uses %v, want a func distinct from %v", dmn, dn)
    }
}

export function test_implicits_info(mutable t: &testing::T) {
    testenv::must_have_go_build(t)
    let tests: [struct { src: string, want: string }] = [
        struct { src: string, want: string } { src: "package p2; import . \"fmt\"; var _ = println", want: "" },
        struct { src: string, want: string } { src: "package p0; import local \"fmt\"; var _ = local.println", want: "" },
        struct { src: string, want: string } { src: "package p1; import \"fmt\"; var _ = fmt.println", want: "importSpec: package fmt" },
        struct { src: string, want: string } { src: "package p3; func f(x interface{}) { switch x.(type) { case int: } }", want: "" },
        struct { src: string, want: string } { src: "package p4; func f(x interface{}) { switch t := x.(type) { case int: _ = t } }", want: "caseClause: var t int" },
        struct { src: string, want: string } { src: "package p5; func f(x interface{}) { switch t := x.(type) { case int, uint: _ = t } }", want: "caseClause: var t interface{}" },
        struct { src: string, want: string } { src: "package p6; func f(x interface{}) { switch t := x.(type) { default: _ = t } }", want: "caseClause: var t interface{}" },
        struct { src: string, want: string } { src: "package p7; func f(x int) {}", want: "" },
        struct { src: string, want: string } { src: "package p8; func f(int) {}", want: "field: var  int" },
        struct { src: string, want: string } { src: "package p9; func f() (complex64) { return 0 }", want: "field: var  complex64" },
        struct { src: string, want: string } { src: "package p10; type T struct{}; func (*T) f() {}", want: "field: var  *p10.T" },
        struct { src: string, want: string } { src: "package f0; func f[T any](x int) {}", want: "" },
        struct { src: string, want: string } { src: "package f1; func f[T any](int) {}", want: "field: var  int" },
        struct { src: string, want: string } { src: "package f2; func f[T any](T) {}", want: "field: var  T" },
        struct { src: string, want: string } { src: "package f3; func f[T any]() (complex64) { return 0 }", want: "field: var  complex64" },
        struct { src: string, want: string } { src: "package f4; func f[T any](t T) (T) { return t }", want: "field: var  T" },
        struct { src: string, want: string } { src: "package t0; type T[A any] struct{}; func (*T[_]) f() {}", want: "field: var  *t0.T[_]" },
        struct { src: string, want: string } { src: "package t1; type T[A any] struct{}; func _(x interface{}) { switch t := x.(type) { case T[int]: _ = t } }", want: "caseClause: var t t1.T[int]" },
        struct { src: string, want: string } { src: "package t2; type T[A any] struct{}; func _[P any](x interface{}) { switch t := x.(type) { case T[P]: _ = t } }", want: "caseClause: var t t2.T[P]" },
        struct { src: string, want: string } { src: "package t3; func _[P any](x interface{}) { switch t := x.(type) { case P: _ = t } }", want: "caseClause: var t P" }
    ]
    for test in tests {
        let mutable info = Info { implicits: ({syntax::Node: Object})::new() }
        let name = must_typecheck(test.src, nil, &info).name()
        if info.implicits.length() > 1 {
            t.errorf("package %s: %d Implicits entries found", name, info.implicits.length())
            continue
        }
        let mutable got: string = ""
        for (n, obj) in info.implicits {
            {
                let x = n
                when x is type {
                    &syntax::ImportDecl => {
                        got = "importSpec"
                    }
                    &syntax::CaseClause => {
                        got = "caseClause"
                    }
                    &syntax::Field => {
                        got = "field"
                    }
                    _ => {
                        t.fatalf("package %s: unexpected %T", name, x)
                    }
                }
            }
            got += ": " + obj.string()
        }
        if got != test.want {
            t.errorf("package %s: got %q; want %q", name, got, test.want)
        }
    }
}

export function test_pkg_name_of(mutable t: &testing::T) {
    testenv::must_have_go_build(t)
    const SRC = "\npackage p\n\nimport (\n\t. \"os\"\n\t_ \"io\"\n\t\"math\"\n\t\"path/filepath\"\n\tsnort \"sort\"\n)\n\n// avoid imported and not used errors\nvar (\n\t_ = open // os.open\n\t_ = math.sin\n\t_ = filepath.abs\n\t_ = snort.ints\n)\n"
    let tests: [struct { path: string, want: string }] = [
        struct { path: string, want: string } { path: "\"os\"", want: "." },
        struct { path: string, want: string } { path: "\"io\"", want: "_" },
        struct { path: string, want: string } { path: "\"math\"", want: "math" },
        struct { path: string, want: string } { path: "\"path/filepath\"", want: "filepath" },
        struct { path: string, want: string } { path: "\"sort\"", want: "snort" }
    ]
    let f = must_parse(SRC)
    let mutable info = Info { defs: ({&syntax::Name: Object})::new(), implicits: ({syntax::Node: Object})::new() }
    let mutable conf: Config = types2_pkg::Config {}
    conf.importer = default_importer()
    let (_, err) = conf.check("p", [f], &info)
    if err != nil {
        t.fatal(err)
    }
    let mutable imports = ({string: &syntax::ImportDecl})::new()
    for d in f.decl_list {
        {
            let (imp, _) = try_as<&syntax::ImportDecl>(d)
            if imp != nil {
                imports[imp.path.value] = imp
            }
        }
    }
    for test in tests {
        let imp = imports[test.path]
        if imp == nil {
            t.fatalf("invalid test case: import path %s not found", test.path)
        }
        let mutable got = info.pkg_name_of(imp)
        if got == nil {
            t.fatalf("import %s: package name not found", test.path)
        }
        if got.name() != test.want {
            t.errorf("import %s: got %s; want %s", test.path, got.name(), test.want)
        }
    }
    {
        let mutable got = info.pkg_name_of(&syntax::ImportDecl {})
        if got != nil {
            t.errorf("got %s for non-existing import declaration", got.name())
        }
    }
}

function pred_string(tv: TypeAndValue) -> string {
    let mutable buf = strings::Builder {}
    let pred = function(b: boolean, s: string) {
        if b {
            if buf.len() > 0 {
                buf.write_string(", ")
            }
            buf.write_string(s)
        }
    }
    pred(tv.is_void(), "void")
    pred(tv.is_type(), "type")
    pred(tv.is_builtin(), "builtin")
    pred(tv.is_value() and tv.value != nil, "const")
    pred(tv.is_value() and tv.value == nil, "value")
    pred(tv.is_nil(), "nil")
    pred(tv.addressable(), "addressable")
    pred(tv.assignable(), "assignable")
    pred(tv.has_ok(), "hasOk")
    if buf.len() == 0 {
        return "invalid"
    }
    return buf.string()
}

export function test_predicates_info(mutable t: &testing::T) {
    testenv::must_have_go_build(t)
    let tests: [struct { src: string, expr: string, pred: string }] = [
        struct { src: string, expr: string, pred: string } { src: "package n0; func f() { f() }", expr: "f()", pred: "void" },
        struct { src: string, expr: string, pred: string } { src: "package t0; type _ int", expr: "int", pred: "type" },
        struct { src: string, expr: string, pred: string } { src: "package t1; type _ []int", expr: "[]int", pred: "type" },
        struct { src: string, expr: string, pred: string } { src: "package t2; type _ func()", expr: "func()", pred: "type" },
        struct { src: string, expr: string, pred: string } { src: "package t3; type _ func(int)", expr: "int", pred: "type" },
        struct { src: string, expr: string, pred: string } { src: "package t3; type _ func(...int)", expr: "...int", pred: "type" },
        struct { src: string, expr: string, pred: string } { src: "package b0; var _ = len(\"\")", expr: "len", pred: "builtin" },
        struct { src: string, expr: string, pred: string } { src: "package b1; var _ = (len)(\"\")", expr: "(len)", pred: "builtin" },
        struct { src: string, expr: string, pred: string } { src: "package c0; var _ = 42", expr: "42", pred: "const" },
        struct { src: string, expr: string, pred: string } { src: "package c1; var _ = \"foo\" + \"bar\"", expr: "\"foo\" + \"bar\"", pred: "const" },
        struct { src: string, expr: string, pred: string } { src: "package c2; const (i = 1i; _ = i)", expr: "i", pred: "const" },
        struct { src: string, expr: string, pred: string } { src: "package v0; var (a, b int; _ = a + b)", expr: "a + b", pred: "value" },
        struct { src: string, expr: string, pred: string } { src: "package v1; var _ = &[]int{1}", expr: "[]int{…}", pred: "value" },
        struct { src: string, expr: string, pred: string } { src: "package v2; var _ = func(){}", expr: "func() {}", pred: "value" },
        struct { src: string, expr: string, pred: string } { src: "package v3; func f() { _ = f }", expr: "f", pred: "value" },
        struct { src: string, expr: string, pred: string } { src: "package v4; var _ *int = nil", expr: "nil", pred: "value, nil" },
        struct { src: string, expr: string, pred: string } { src: "package v5; var _ *int = (nil)", expr: "(nil)", pred: "value, nil" },
        struct { src: string, expr: string, pred: string } { src: "package a0; var (x int; _ = x)", expr: "x", pred: "value, addressable, assignable" },
        struct { src: string, expr: string, pred: string } { src: "package a1; var (p *int; _ = *p)", expr: "*p", pred: "value, addressable, assignable" },
        struct { src: string, expr: string, pred: string } { src: "package a2; var (s []int; _ = s[0])", expr: "s[0]", pred: "value, addressable, assignable" },
        struct { src: string, expr: string, pred: string } { src: "package a3; var (s struct{f int}; _ = s.f)", expr: "s.f", pred: "value, addressable, assignable" },
        struct { src: string, expr: string, pred: string } { src: "package a4; var (a [10]int; _ = a[0])", expr: "a[0]", pred: "value, addressable, assignable" },
        struct { src: string, expr: string, pred: string } { src: "package a5; func _(x int) { _ = x }", expr: "x", pred: "value, addressable, assignable" },
        struct { src: string, expr: string, pred: string } { src: "package a6; func _()(x int) { _ = x; return }", expr: "x", pred: "value, addressable, assignable" },
        struct { src: string, expr: string, pred: string } { src: "package a7; type T int; func (x T) _() { _ = x }", expr: "x", pred: "value, addressable, assignable" },
        struct { src: string, expr: string, pred: string } { src: "package s0; var (m map[int]int; _ = m[0])", expr: "m[0]", pred: "value, assignable, hasOk" },
        struct { src: string, expr: string, pred: string } { src: "package s1; var (m map[int]int; _, _ = m[0])", expr: "m[0]", pred: "value, assignable, hasOk" },
        struct { src: string, expr: string, pred: string } { src: "package k0; var (ch chan int; _ = <-ch)", expr: "<-ch", pred: "value, hasOk" },
        struct { src: string, expr: string, pred: string } { src: "package k1; var (ch chan int; _, _ = <-ch)", expr: "<-ch", pred: "value, hasOk" },
        struct { src: string, expr: string, pred: string } { src: "package m0; import \"os\"; func _() { _ = os.stdout }", expr: "os", pred: "<missing>" },
        struct { src: string, expr: string, pred: string } { src: "package m1; import p \"os\"; func _() { _ = p.stdout }", expr: "p", pred: "<missing>" },
        struct { src: string, expr: string, pred: string } { src: "package m2; const c = 0", expr: "c", pred: "<missing>" },
        struct { src: string, expr: string, pred: string } { src: "package m3; type T int", expr: "T", pred: "<missing>" },
        struct { src: string, expr: string, pred: string } { src: "package m4; var v int", expr: "v", pred: "<missing>" },
        struct { src: string, expr: string, pred: string } { src: "package m5; func f() {}", expr: "f", pred: "<missing>" },
        struct { src: string, expr: string, pred: string } { src: "package m6; func _(x int) {}", expr: "x", pred: "<missing>" },
        struct { src: string, expr: string, pred: string } { src: "package m7; func _()(x int) { return }", expr: "x", pred: "<missing>" },
        struct { src: string, expr: string, pred: string } { src: "package m8; type T int; func (x T) _() {}", expr: "x", pred: "<missing>" }
    ]
    for test in tests {
        let mutable info = Info { types: ({syntax::Expr: TypeAndValue})::new() }
        let name = must_typecheck(test.src, nil, &info).name()
        let mutable got = "<missing>"
        for (e, tv) in info.types {
            if expr_string(e) == test.expr {
                got = pred_string(tv)
                break
            }
        }
        if got != test.pred {
            t.errorf("package %s: got %s; want %s", name, got, test.pred)
        }
    }
}

export function test_scopes_info(mutable t: &testing::T) {
    testenv::must_have_go_build(t)
    let tests: [struct { src: string, scopes: [string] }] = [
        struct { src: string, scopes: [string] } { src: "package p0", scopes: ["file:"] },
        struct { src: string, scopes: [string] } { src: "package p1; import ( \"fmt\"; m \"math\"; _ \"os\" ); var ( _ = fmt.println; _ = m.PI )", scopes: ["file:fmt m"] },
        struct { src: string, scopes: [string] } { src: "package p2; func _() {}", scopes: ["file:", "func:"] },
        struct { src: string, scopes: [string] } { src: "package p3; func _(x, y int) {}", scopes: ["file:", "func:x y"] },
        struct { src: string, scopes: [string] } { src: "package p4; func _(x, y int) { x, z := 1, 2; _ = z }", scopes: ["file:", "func:x y z"] },
        struct { src: string, scopes: [string] } { src: "package p5; func _(x, y int) (u, _ int) { return }", scopes: ["file:", "func:u x y"] },
        struct { src: string, scopes: [string] } { src: "package p6; func _() { { var x int; _ = x } }", scopes: ["file:", "func:", "block:x"] },
        struct { src: string, scopes: [string] } { src: "package p7; func _() { if true {} }", scopes: ["file:", "func:", "if:", "block:"] },
        struct { src: string, scopes: [string] } { src: "package p8; func _() { if x := 0; x < 0 { y := x; _ = y } }", scopes: ["file:", "func:", "if:x", "block:y"] },
        struct { src: string, scopes: [string] } { src: "package p9; func _() { switch x := 0; x {} }", scopes: ["file:", "func:", "switch:x"] },
        struct { src: string, scopes: [string] } { src: "package p10; func _() { switch x := 0; x { case 1: y := x; _ = y; default: }}", scopes: ["file:", "func:", "switch:x", "case:y", "case:"] },
        struct { src: string, scopes: [string] } { src: "package p11; func _(t interface{}) { switch t.(type) {} }", scopes: ["file:", "func:t", "switch:"] },
        struct { src: string, scopes: [string] } { src: "package p12; func _(t interface{}) { switch t := t; t.(type) {} }", scopes: ["file:", "func:t", "switch:t"] },
        struct { src: string, scopes: [string] } { src: "package p13; func _(t interface{}) { switch x := t.(type) { case int: _ = x } }", scopes: ["file:", "func:t", "switch:", "case:x"] },
        struct { src: string, scopes: [string] } { src: "package p14; func _() { select{} }", scopes: ["file:", "func:"] },
        struct { src: string, scopes: [string] } { src: "package p15; func _(c chan int) { select{ case <-c: } }", scopes: ["file:", "func:c", "comm:"] },
        struct { src: string, scopes: [string] } { src: "package p16; func _(c chan int) { select{ case i := <-c: x := i; _ = x} }", scopes: ["file:", "func:c", "comm:i x"] },
        struct { src: string, scopes: [string] } { src: "package p17; func _() { for{} }", scopes: ["file:", "func:", "for:", "block:"] },
        struct { src: string, scopes: [string] } { src: "package p18; func _(n int) { for i := 0; i < n; i++ { _ = i } }", scopes: ["file:", "func:n", "for:i", "block:"] },
        struct { src: string, scopes: [string] } { src: "package p19; func _(a []int) { for i := range a { _ = i} }", scopes: ["file:", "func:a", "for:i", "block:"] },
        struct { src: string, scopes: [string] } { src: "package p20; var s int; func _(a []int) { for i, x := range a { s += x; _ = i } }", scopes: ["file:", "func:a", "for:i x", "block:"] }
    ]
    for test in tests {
        let mutable info = Info { scopes: ({syntax::Node: &Scope})::new() }
        let name = must_typecheck(test.src, nil, &info).name()
        if info.scopes.length() != test.scopes.length() {
            t.errorf("package %s: got %d scopes; want %d", name, info.scopes.length(), test.scopes.length())
        }
        for (node, scope) in info.scopes {
            let mutable kind: string = ""
            when node is type {
                &syntax::File => {
                    kind = "file"
                }
                &syntax::FuncType => {
                    kind = "func"
                }
                &syntax::BlockStmt => {
                    kind = "block"
                }
                &syntax::IfStmt => {
                    kind = "if"
                }
                &syntax::SwitchStmt => {
                    kind = "switch"
                }
                &syntax::SelectStmt => {
                    kind = "select"
                }
                &syntax::CaseClause => {
                    kind = "case"
                }
                &syntax::CommClause => {
                    kind = "comm"
                }
                &syntax::ForStmt => {
                    kind = "for"
                }
                _ => {
                    kind = fmt::sprintf("%T", node)
                }
            }
            let desc = kind + ":" + strings::join(scope.names(), " ")
            if not slices::contains(test.scopes, desc) {
                t.errorf("package %s: no matching scope found for %s", name, desc)
            }
        }
    }
}

export function test_init_order_info(mutable t: &testing::T) {
    let tests: [struct { src: string, inits: [string] }] = [struct { src: string, inits: [string] } { src: "package p0; var (x = 1; y = x)", inits: ["x = 1", "y = x"] }, struct { src: string, inits: [string] } { src: "package p1; var (a = 1; b = 2; c = 3)", inits: ["a = 1", "b = 2", "c = 3"] }, struct { src: string, inits: [string] } { src: "package p2; var (a, b, c = 1, 2, 3)", inits: ["a = 1", "b = 2", "c = 3"] }, struct { src: string, inits: [string] } { src: "package p3; var _ = f(); func f() int { return 1 }", inits: ["_ = f()"] }, struct { src: string, inits: [string] } { src: "package p4; var (a = 0; x = y; y = z; z = 0)", inits: ["a = 0", "z = 0", "y = z", "x = y"] }, struct { src: string, inits: [string] } { src: "package p5; var (a, _ = m[0]; m map[int]string)", inits: ["a, _ = m[0]"] }, struct { src: string, inits: [string] } { src: "package p6; var a, b = f(); func f() (_, _ int) { return z, z }; var z = 0", inits: ["z = 0", "a, b = f()"] }, struct { src: string, inits: [string] } { src: "package p7; var (a = func() int { return b }(); b = 1)", inits: ["b = 1", "a = func() int {…}()"] }, struct { src: string, inits: [string] } { src: "package p8; var (a, b = func() (_, _ int) { return c, c }(); c = 1)", inits: ["c = 1", "a, b = func() (_, _ int) {…}()"] }, struct { src: string, inits: [string] } { src: "package p9; type T struct{}; func (T) m() int { _ = y; return 0 }; var x, y = T.m, 1", inits: ["y = 1", "x = T.m"] }, struct { src: string, inits: [string] } { src: "package p10; var (d = c + b; a = 0; b = 0; c = 0)", inits: ["a = 0", "b = 0", "c = 0", "d = c + b"] }, struct { src: string, inits: [string] } { src: "package p11; var (a = e + c; b = d + c; c = 0; d = 0; e = 0)", inits: ["c = 0", "d = 0", "b = d + c", "e = 0", "a = e + c"] }, struct { src: string, inits: [string] } { src: "package p12; var (a = x; b = 0; x, y = m[0]; m map[int]int)", inits: ["b = 0", "x, y = m[0]", "a = x"] }, struct { src: string, inits: [string] } { src: "package p12\n\n\t\tvar (\n\t\t\ta = c + b\n\t\t\tb = f()\n\t\t\tc = f()\n\t\t\td = 3\n\t\t)\n\n\t\tfunc f() int {\n\t\t\td++\n\t\t\treturn d\n\t\t}", inits: ["d = 3", "b = f()", "c = f()", "a = c + b"] }, struct { src: string, inits: [string] } { src: "package main\n\n\t\tvar counter int\n\t\tfunc next() int { counter++; return counter }\n\n\t\tvar _ = makeOrder()\n\t\tfunc makeOrder() []int { return []int{f, b, d, e, c, a} }\n\n\t\tvar a       = next()\n\t\tvar b, c    = next(), next()\n\t\tvar d, e, f = next(), next(), next()\n\t\t", inits: [
        "a = next()", "b = next()", "c = next()", "d = next()", "e = next()", "f = next()",
        "_ = makeOrder()"
    ] }, struct { src: string, inits: [string] } { src: "package p13\n\n\t\tvar (\n\t\t    v = t.m()\n\t\t    t = makeT(0)\n\t\t)\n\n\t\ttype T struct{}\n\n\t\tfunc (T) m() int { return 0 }\n\n\t\tfunc makeT(n int) T {\n\t\t    if n > 0 {\n\t\t        return makeT(n-1)\n\t\t    }\n\t\t    return T{}\n\t\t}", inits: ["t = makeT(0)", "v = t.m()"] }, struct { src: string, inits: [string] } { src: "package p14\n\n\t\tvar (\n\t\t    t = makeT(0)\n\t\t    v = t.m()\n\t\t)\n\n\t\ttype T struct{}\n\n\t\tfunc (T) m() int { return 0 }\n\n\t\tfunc makeT(n int) T {\n\t\t    if n > 0 {\n\t\t        return makeT(n-1)\n\t\t    }\n\t\t    return T{}\n\t\t}", inits: ["t = makeT(0)", "v = t.m()"] }, struct { src: string, inits: [string] } { src: "package p15\n\n\t\tvar y1 = f1()\n\n\t\tfunc f1() int { return g1() }\n\t\tfunc g1() int { f1(); return x1 }\n\n\t\tvar x1 = 0\n\n\t\tvar y2 = f2()\n\n\t\tfunc f2() int { return g2() }\n\t\tfunc g2() int { return x2 }\n\n\t\tvar x2 = 0", inits: ["x1 = 0", "y1 = f1()", "x2 = 0", "y2 = f2()"] }]
    for test in tests {
        let mutable info = Info {}
        let name = must_typecheck(test.src, nil, &info).name()
        if info.init_order.length() != test.inits.length() {
            t.errorf("package %s: got %d initializers; want %d", name, info.init_order.length(), test.inits.length())
            continue
        }
        for (i, want) in test.inits {
            let got = info.init_order[i].string()
            if got != want {
                t.errorf("package %s, init %d: got %s; want %s", name, i, got, want)
                continue
            }
        }
    }
}

export function test_multi_file_init_order(mutable t: &testing::T) {
    let file_a = must_parse("package main; var a = 1")
    let file_b = must_parse("package main; var b = 2")
    for test in (([struct { files: [&syntax::File], want: string }]) { struct { files: [&syntax::File], want: string } { files: [file_a, file_b], want: "[a = 1 b = 2]" }, struct { files: [&syntax::File], want: string } { files: [file_b, file_a], want: "[b = 2 a = 1]" } }) {
        let mutable info: Info = types2_pkg::Info {}
        {
            let (_, err) = (&Config {}).check("main", test.files, &info)
            if err != nil {
                t.fatal(err)
            }
        }
        {
            let got = fmt::sprint(info.init_order)
            if got != test.want {
                t.fatalf("got %s; want %s", got, test.want)
            }
        }
    }
}

export function test_files(mutable t: &testing::T) {
    let sources = ["package p; type T struct{}; func (T) m1() {}", "package p; func (T) m2() {}; var x interface{ m1(); m2() } = T{}", "package p; func (T) m3() {}; var y interface{ m1(); m2(); m3() } = T{}", "package p"]
    let mutable conf: Config = types2_pkg::Config {}
    let pkg = new_package("p", "p")
    let mutable info: Info = types2_pkg::Info {}
    let mutable check = new_checker(&conf, pkg, &info)
    for src in sources {
        {
            let err = check.files([must_parse(src)])
            if err != nil {
                t.error(err)
            }
        }
    }
    let mutable vars: [string] = nil
    for init in info.init_order {
        for v in init.lhs {
            vars = vars.appending(v.name())
        }
    }
    {
        let got = fmt::sprint(vars)
        let want = "[x y]"
        if got != want {
            t.errorf("InitOrder == %s, want %s", got, want)
        }
    }
}

newtype TestImporter = {string: &Package}

export function (m: TestImporter).import(path: string) -> (&Package, Error) {
    {
        let pkg = m[path]
        if pkg != nil {
            return (pkg, nil)
        }
    }
    return (nil, fmt::errorf("package %q not found", path))
}

export function test_selection(mutable t: &testing::T) {
    let selections = ({&syntax::SelectorExpr: &Selection})::new()
    let mutable imports = TestImporter::new()
    let mutable conf = Config { importer: imports }
    let make_pkg = function(path: string, src: string) {
        let pkg = must_typecheck(src, &conf, &Info { selections: selections })
        imports[path] = pkg
    }
    const LIB_SRC = "\npackage lib\ntype T float64\nconst C T = 3\nvar V T\nfunc F() {}\nfunc (T) M() {}\n"
    const MAIN_SRC = "\npackage main\nimport \"lib\"\n\ntype A struct {\n\t*B\n\tC\n}\n\ntype B struct {\n\tb int\n}\n\nfunc (B) f(int)\n\ntype C struct {\n\tc int\n}\n\ntype G[P any] struct {\n\tp P\n}\n\nfunc (G[P]) m(P) {}\n\nvar Inst G[int]\n\nfunc (C) g()\nfunc (*C) h()\n\nfunc main() {\n\t// qualified identifiers\n\tvar _ lib.T\n\t_ = lib.C\n\t_ = lib.F\n\t_ = lib.V\n\t_ = lib.T.M\n\n\t// fields\n\t_ = A{}.B\n\t_ = new(A).B\n\n\t_ = A{}.C\n\t_ = new(A).C\n\n\t_ = A{}.b\n\t_ = new(A).b\n\n\t_ = A{}.c\n\t_ = new(A).c\n\n\t_ = Inst.p\n\t_ = G[string]{}.p\n\n\t// methods\n\t_ = A{}.f\n\t_ = new(A).f\n\t_ = A{}.g\n\t_ = new(A).g\n\t_ = new(A).h\n\n\t_ = B{}.f\n\t_ = new(B).f\n\n\t_ = C{}.g\n\t_ = new(C).g\n\t_ = new(C).h\n\t_ = Inst.m\n\n\t// method expressions\n\t_ = A.f\n\t_ = (*A).f\n\t_ = B.f\n\t_ = (*B).f\n\t_ = G[string].m\n}"
    let want_out: {string: [string; 2]} = {
        "lib.T.M": ([string; 2]) { "method expr (lib.T) M(lib.T)", ".[0]" },
        "A{}.B": ([string; 2]) { "field (main.A) B *main.B", ".[0]" },
        "new(A).B": ([string; 2]) { "field (*main.A) B *main.B", "->[0]" },
        "A{}.C": ([string; 2]) { "field (main.A) C main.C", ".[1]" },
        "new(A).C": ([string; 2]) { "field (*main.A) C main.C", "->[1]" },
        "A{}.b": ([string; 2]) { "field (main.A) b int", "->[0 0]" },
        "new(A).b": ([string; 2]) { "field (*main.A) b int", "->[0 0]" },
        "A{}.c": ([string; 2]) { "field (main.A) c int", ".[1 0]" },
        "new(A).c": ([string; 2]) { "field (*main.A) c int", "->[1 0]" },
        "Inst.p": ([string; 2]) { "field (main.G[int]) p int", ".[0]" },
        "A{}.f": ([string; 2]) { "method (main.A) f(int)", "->[0 0]" },
        "new(A).f": ([string; 2]) { "method (*main.A) f(int)", "->[0 0]" },
        "A{}.g": ([string; 2]) { "method (main.A) g()", ".[1 0]" },
        "new(A).g": ([string; 2]) { "method (*main.A) g()", "->[1 0]" },
        "new(A).h": ([string; 2]) { "method (*main.A) h()", "->[1 1]" },
        "B{}.f": ([string; 2]) { "method (main.B) f(int)", ".[0]" },
        "new(B).f": ([string; 2]) { "method (*main.B) f(int)", "->[0]" },
        "C{}.g": ([string; 2]) { "method (main.C) g()", ".[0]" },
        "new(C).g": ([string; 2]) { "method (*main.C) g()", "->[0]" },
        "new(C).h": ([string; 2]) { "method (*main.C) h()", "->[1]" },
        "Inst.m": ([string; 2]) { "method (main.G[int]) m(int)", ".[0]" },
        "A.f": ([string; 2]) { "method expr (main.A) f(main.A, int)", "->[0 0]" },
        "(*A).f": ([string; 2]) { "method expr (*main.A) f(*main.A, int)", "->[0 0]" },
        "B.f": ([string; 2]) { "method expr (main.B) f(main.B, int)", ".[0]" },
        "(*B).f": ([string; 2]) { "method expr (*main.B) f(*main.B, int)", "->[0]" },
        "G[string].m": ([string; 2]) { "method expr (main.G[string]) m(main.G[string], string)", ".[0]" },
        "G[string]{}.p": ([string; 2]) { "field (main.G[string]) p string", ".[0]" },
    }
    make_pkg("lib", LIB_SRC)
    make_pkg("main", MAIN_SRC)
    for (e, sel) in selections {
        _ = sel.string()
        let start = index_for(MAIN_SRC, syntax::start_pos(e))
        let end = index_for(MAIN_SRC, syntax::end_pos(e))
        let segment = MAIN_SRC[start..<end]
        let mutable direct = "."
        if sel.indirect() {
            direct = "->"
        }
        let got = ([string; 2]) { sel.string(), fmt::sprintf("%s%v", direct, sel.index()) }
        let want = want_out[segment]
        if want != got {
            t.errorf("%s: got %q; want %q", segment, got, want)
        }
        want_out.remove(segment)
        let (mutable sig, _) = try_as<&Signature>(sel.type())
        if sel.kind() == METHOD_VAL {
            let got = sig.recv().type()
            let want = sel.recv()
            if not identical(got, want) {
                t.errorf("%s: Recv() = %s, want %s", segment, got, want)
            }
        } else if sig != nil and sig.recv() != nil {
            t.errorf("%s: signature has receiver %s", sig, sig.recv().type())
        }
    }
    for segment in want_out.keys() {
        t.errorf("no syntax.Selection found with syntax %q", segment)
    }
}

// index_for returns the index into s corresponding to the position pos.
function index_for(s: string, pos: syntax::Pos) -> integer {
    let mutable i = 0
    let mutable line = 1
    let target = pos.line() as integer
    while line < target and i < s.length() {
        if s[i] == '\n' {
            line += 1
        }
        i += 1
    }
    return i + ((pos.col() - 1) as integer)
}

export function test_issue8518(mutable t: &testing::T) {
    let mutable imports = TestImporter::new()
    let mutable conf = Config { error: function(err: Error) {
        t.log(err)
    }, importer: imports }
    let make_pkg = function(path: string, src: string) {
        (imports[path], _) = conf.check(path, [must_parse(src)], nil)
    }
    const LIB_SRC = "\npackage a\nimport \"missing\"\nconst C1 = foo\nconst C2 = missing.C\n"
    const MAIN_SRC = "\npackage main\nimport \"a\"\nvar _ = a.C1\nvar _ = a.C2\n"
    make_pkg("a", LIB_SRC)
    make_pkg("main", MAIN_SRC)
}

export function test_issue59603(mutable t: &testing::T) {
    let mutable imports = TestImporter::new()
    let mutable conf = Config { error: function(err: Error) {
        t.log(err)
    }, importer: imports }
    let make_pkg = function(path: string, src: string) {
        (imports[path], _) = conf.check(path, [must_parse(src)], nil)
    }
    const LIB_SRC = "\npackage a\nconst C = foo\n"
    const MAIN_SRC = "\npackage main\nimport \"a\"\nconst _ = a.C\n"
    make_pkg("a", LIB_SRC)
    make_pkg("main", MAIN_SRC)
}

export function test_lookup_field_or_method_on_nil(mutable t: &testing::T) {
    defer function() {
        const WANT = "LookupFieldOrMethod on nil type"
        let p = recover()
        {
            let (s, ok) = try_as<string>(p)
            if not ok or s != WANT {
                t.fatalf("got %v, want %s", p, WANT)
            }
        }
    }()
    lookup_field_or_method(nil, false, nil, "")
}

export function test_lookup_field_or_method(mutable t: &testing::T) {
    let tests: [struct { src: string, found: boolean, index: [integer], indirect: boolean }] = [struct { src: string, found: boolean, index: [integer], indirect: boolean } {
        src: "var x T; type T struct{}",
        found: false,
        index: nil,
        indirect: false,
    }, struct { src: string, found: boolean, index: [integer], indirect: boolean } {
        src: "var x T; type T struct{ f int }",
        found: true,
        index: [0],
        indirect: false,
    }, struct { src: string, found: boolean, index: [integer], indirect: boolean } {
        src: "var x T; type T struct{ a, b, f, c int }",
        found: true,
        index: [2],
        indirect: false,
    }, struct { src: string, found: boolean, index: [integer], indirect: boolean } {
        src: "var x T[int]; type T[P any] struct{}",
        found: false,
        index: nil,
        indirect: false,
    }, struct { src: string, found: boolean, index: [integer], indirect: boolean } {
        src: "var x T[int]; type T[P any] struct{ f P }",
        found: true,
        index: [0],
        indirect: false,
    }, struct { src: string, found: boolean, index: [integer], indirect: boolean } {
        src: "var x T[int]; type T[P any] struct{ a, b, f, c P }",
        found: true,
        index: [2],
        indirect: false,
    }, struct { src: string, found: boolean, index: [integer], indirect: boolean } {
        src: "var a T; type T struct{}; func (T) f() {}",
        found: true,
        index: [0],
        indirect: false,
    }, struct { src: string, found: boolean, index: [integer], indirect: boolean } {
        src: "var a *T; type T struct{}; func (T) f() {}",
        found: true,
        index: [0],
        indirect: true,
    }, struct { src: string, found: boolean, index: [integer], indirect: boolean } {
        src: "var a T; type T struct{}; func (*T) f() {}",
        found: true,
        index: [0],
        indirect: false,
    }, struct { src: string, found: boolean, index: [integer], indirect: boolean } {
        src: "var a *T; type T struct{}; func (*T) f() {}",
        found: true,
        index: [0],
        indirect: true,
    }, struct { src: string, found: boolean, index: [integer], indirect: boolean } {
        src: "var a T[int]; type T[P any] struct{}; func (T[P]) f() {}",
        found: true,
        index: [0],
        indirect: false,
    }, struct { src: string, found: boolean, index: [integer], indirect: boolean } {
        src: "var a *T[int]; type T[P any] struct{}; func (T[P]) f() {}",
        found: true,
        index: [0],
        indirect: true,
    }, struct { src: string, found: boolean, index: [integer], indirect: boolean } {
        src: "var a T[int]; type T[P any] struct{}; func (*T[P]) f() {}",
        found: true,
        index: [0],
        indirect: false,
    }, struct { src: string, found: boolean, index: [integer], indirect: boolean } {
        src: "var a *T[int]; type T[P any] struct{}; func (*T[P]) f() {}",
        found: true,
        index: [0],
        indirect: true,
    }, struct { src: string, found: boolean, index: [integer], indirect: boolean } {
        src: "type ( E1 struct{ f int }; E2 struct{ f int }; x struct{ E1; *E2 })",
        found: false,
        index: [1, 0],
        indirect: false,
    }, struct { src: string, found: boolean, index: [integer], indirect: boolean } {
        src: "type ( E1 struct{ f int }; E2 struct{}; x struct{ E1; *E2 }); func (E2) f() {}",
        found: false,
        index: [1, 0],
        indirect: false,
    }, struct { src: string, found: boolean, index: [integer], indirect: boolean } {
        src: "type ( E1[P any] struct{ f P }; E2[P any] struct{ f P }; x struct{ E1[int]; *E2[int] })",
        found: false,
        index: [1, 0],
        indirect: false,
    }, struct { src: string, found: boolean, index: [integer], indirect: boolean } {
        src: "type ( E1[P any] struct{ f P }; E2[P any] struct{}; x struct{ E1[int]; *E2[int] }); func (E2[P]) f() {}",
        found: false,
        index: [1, 0],
        indirect: false,
    }, struct { src: string, found: boolean, index: [integer], indirect: boolean } {
        src: "var x T; type T struct{}; func (*T) f() {}",
        found: false,
        index: nil,
        indirect: true,
    }, struct { src: string, found: boolean, index: [integer], indirect: boolean } {
        src: "var x T[int]; type T[P any] struct{}; func (*T[P]) f() {}",
        found: false,
        index: nil,
        indirect: true,
    }, struct { src: string, found: boolean, index: [integer], indirect: boolean } {
        src: "var a T[int]; type ( T[P any] struct { *N[P] }; N[P any] struct { *T[P] } ); func (N[P]) f() {}",
        found: true,
        index: [0, 0],
        indirect: true,
    }, struct { src: string, found: boolean, index: [integer], indirect: boolean } {
        src: "var a T[int]; type ( T[P any] struct { *N[P] }; N[P any] struct { *T[P] } ); func (T[P]) f() {}",
        found: true,
        index: [0],
        indirect: false,
    }]
    for test in tests {
        let mutable pkg = must_typecheck("package p;" + test.src, nil, nil)
        let mutable obj = pkg.scope().lookup("a")
        if obj == nil {
            {
                obj = pkg.scope().lookup("x")
                if obj == nil {
                    t.errorf("%s: incorrect test case - no object a or x", test.src)
                    continue
                }
            }
        }
        let (f, index, indirect) = lookup_field_or_method(obj.type(), obj.name() == "a", pkg, "f")
        if (f != nil) != test.found {
            if f == nil {
                t.errorf("%s: got no object; want one", test.src)
            } else {
                t.errorf("%s: got object = %v; want none", test.src, f)
            }
        }
        if not slices::equal(index, test.index) {
            t.errorf("%s: got index = %v; want %v", test.src, index, test.index)
        }
        if indirect != test.indirect {
            t.errorf("%s: got indirect = %v; want %v", test.src, indirect, test.indirect)
        }
    }
}

// Test for go.dev/issue/52715
export function test_lookup_field_or_method_recursive_generic(t: &testing::T) {
    const SRC = "\npackage pkg\n\ntype Tree[T any] struct {\n\t*Node[T]\n}\n\nfunc (*Tree[R]) N(r R) R { return r }\n\ntype Node[T any] struct {\n\t*Tree[T]\n}\n\ntype Instance = *Tree[int]\n"
    let f = must_parse(SRC)
    let mutable pkg = new_package("pkg", f.pkg_name.value)
    {
        let err = new_checker(nil, pkg, nil).files([f])
        if err != nil {
            panic(err)
        }
    }
    let t_1 = pkg.scope().lookup("Instance").type()
    (_, _, _) = lookup_field_or_method(t_1, false, pkg, "M")
}

// new_defined creates a new defined type named T with the given underlying type.
function new_defined(underlying: Type) -> &Named {
    let tname = new_type_name(nopos, nil, "T", nil)
    return new_named(tname, underlying, nil)
}

export function test_convertible_to(mutable t: &testing::T) {
    for test in (([struct { v: Type, t: Type, want: boolean }]) { struct { v: types2_pkg::Type, t: types2_pkg::Type, want: boolean } { v: typ[INT], t: typ[INT], want: true }, struct { v: types2_pkg::Type, t: types2_pkg::Type, want: boolean } { v: typ[INT], t: typ[FLOAT32], want: true }, struct { v: types2_pkg::Type, t: types2_pkg::Type, want: boolean } { v: typ[INT], t: typ[STRING], want: true }, struct { v: types2_pkg::Type, t: types2_pkg::Type, want: boolean } { v: new_defined(typ[INT]), t: typ[INT], want: true }, struct { v: types2_pkg::Type, t: types2_pkg::Type, want: boolean } { v: new_defined(&Struct {}), t: &Struct {}, want: true }, struct { v: types2_pkg::Type, t: types2_pkg::Type, want: boolean } { v: new_defined(typ[INT]), t: &Struct {}, want: false }, struct { v: types2_pkg::Type, t: types2_pkg::Type, want: boolean } { v: typ[UNTYPED_INT], t: typ[INT], want: true }, struct { v: types2_pkg::Type, t: types2_pkg::Type, want: boolean } { v: new_slice(typ[INT]), t: new_array(typ[INT], 10), want: true }, struct { v: types2_pkg::Type, t: types2_pkg::Type, want: boolean } { v: new_slice(typ[INT]), t: new_array(typ[UINT], 10), want: false }, struct { v: types2_pkg::Type, t: types2_pkg::Type, want: boolean } { v: new_slice(typ[INT]), t: new_pointer(new_array(typ[INT], 10)), want: true }, struct { v: types2_pkg::Type, t: types2_pkg::Type, want: boolean } { v: new_slice(typ[INT]), t: new_pointer(new_array(typ[UINT], 10)), want: false }, struct { v: types2_pkg::Type, t: types2_pkg::Type, want: boolean } { v: typ[UNTYPED_STRING], t: typ[STRING], want: true } }) {
        {
            let got = convertible_to(test.v, test.t)
            if got != test.want {
                t.errorf("ConvertibleTo(%v, %v) = %t, want %t", test.v, test.t, got, test.want)
            }
        }
    }
}

export function test_assignable_to(mutable t: &testing::T) {
    for test in (([struct { v: Type, t: Type, want: boolean }]) { struct { v: types2_pkg::Type, t: types2_pkg::Type, want: boolean } { v: typ[INT], t: typ[INT], want: true }, struct { v: types2_pkg::Type, t: types2_pkg::Type, want: boolean } { v: typ[INT], t: typ[FLOAT32], want: false }, struct { v: types2_pkg::Type, t: types2_pkg::Type, want: boolean } { v: new_defined(typ[INT]), t: typ[INT], want: false }, struct { v: types2_pkg::Type, t: types2_pkg::Type, want: boolean } { v: new_defined(&Struct {}), t: &Struct {}, want: true }, struct { v: types2_pkg::Type, t: types2_pkg::Type, want: boolean } { v: typ[UNTYPED_BOOL], t: typ[BOOL], want: true }, struct { v: types2_pkg::Type, t: types2_pkg::Type, want: boolean } { v: typ[UNTYPED_STRING], t: typ[BOOL], want: false }, struct { v: types2_pkg::Type, t: types2_pkg::Type, want: boolean } { v: typ[UNTYPED_STRING], t: typ[STRING], want: true }, struct { v: types2_pkg::Type, t: types2_pkg::Type, want: boolean } { v: typ[UNTYPED_INT], t: typ[INT], want: true } }) {
        {
            let got = assignable_to(test.v, test.t)
            if got != test.want {
                t.errorf("AssignableTo(%v, %v) = %t, want %t", test.v, test.t, got, test.want)
            }
        }
    }
}

export function test_identical(mutable t: &testing::T) {
    let tests: [struct { src: string, want: boolean }] = [
        struct { src: string, want: boolean } { src: "var X int; var Y int", want: true },
        struct { src: string, want: boolean } { src: "var X int; var Y string", want: false },
        struct { src: string, want: boolean } { src: "type X int; type Y int", want: false },
        struct { src: string, want: boolean } { src: "type X = int; type Y = int", want: true },
        struct { src: string, want: boolean } { src: "func X(int) string { return \"\" }; func Y(int) string { return \"\" }", want: true },
        struct { src: string, want: boolean } { src: "func X() string { return \"\" }; func Y(int) string { return \"\" }", want: false },
        struct { src: string, want: boolean } { src: "func X(int) string { return \"\" }; func Y(int) {}", want: false },
        struct { src: string, want: boolean } { src: "func X[P ~int](){}; func Y[Q ~int]() {}", want: true },
        struct { src: string, want: boolean } { src: "func X[P1 any, P2 ~*P1](){}; func Y[Q1 any, Q2 ~*Q1]() {}", want: true },
        struct { src: string, want: boolean } { src: "func X[P1 any, P2 ~[]P1](){}; func Y[Q1 any, Q2 ~*Q1]() {}", want: false },
        struct { src: string, want: boolean } { src: "func X[P ~int](P){}; func Y[Q ~int](Q) {}", want: true },
        struct { src: string, want: boolean } { src: "func X[P ~string](P){}; func Y[Q ~int](Q) {}", want: false },
        struct { src: string, want: boolean } { src: "func X[P ~int]([]P){}; func Y[Q ~int]([]Q) {}", want: true }
    ]
    for test in tests {
        let mutable pkg = must_typecheck("package p;" + test.src, nil, nil)
        let x = pkg.scope().lookup("X")
        let y = pkg.scope().lookup("Y")
        if x == nil or y == nil {
            t.fatal("test must declare both X and Y")
        }
        {
            let got = identical(x.type(), y.type())
            if got != test.want {
                t.errorf("Identical(%s, %s) = %t, want %t", x.type(), y.type(), got, test.want)
            }
        }
    }
}

export function test_identical_issue15173(mutable t: &testing::T) {
    for test in (([struct { x: Type, y: Type, want: boolean }]) { struct { x: types2_pkg::Type, y: types2_pkg::Type, want: boolean } { x: typ[INT], y: typ[INT], want: true }, struct { x: types2_pkg::Type, y: types2_pkg::Type, want: boolean } { x: typ[INT], y: nil, want: false }, struct { x: types2_pkg::Type, y: types2_pkg::Type, want: boolean } { x: nil, y: typ[INT], want: false }, struct { x: types2_pkg::Type, y: types2_pkg::Type, want: boolean } { x: nil, y: nil, want: true } }) {
        {
            let got = identical(test.x, test.y)
            if got != test.want {
                t.errorf("Identical(%v, %v) = %t", test.x, test.y, got)
            }
        }
    }
}

export function test_identical_unions(mutable t: &testing::T) {
    let tname = new_type_name(nopos, nil, "myInt", nil)
    let my_int = new_named(tname, typ[INT], nil)
    let tmap: {string: &Term} = {
        "int": new_term(false, typ[INT]),
        "~int": new_term(true, typ[INT]),
        "string": new_term(false, typ[STRING]),
        "~string": new_term(true, typ[STRING]),
        "myInt": new_term(false, my_int),
    }
    let make_union = function(s: string) -> &Union {
        let parts = strings::split(s, "|")
        let mutable terms: [&Term] = nil
        for p in parts {
            let term = tmap[p]
            if term == nil {
                t.fatalf("missing term %q", p)
            }
            terms = terms.appending(term)
        }
        return new_union(terms)
    }
    for test in (([struct { x: string, y: string, want: boolean }]) { struct { x: string, y: string, want: boolean } { x: "int|~int", y: "~int", want: true }, struct { x: string, y: string, want: boolean } { x: "myInt|~int", y: "~int", want: true }, struct { x: string, y: string, want: boolean } { x: "int|string", y: "string|int", want: true }, struct { x: string, y: string, want: boolean } { x: "int|int|string", y: "string|int", want: true }, struct { x: string, y: string, want: boolean } { x: "myInt|string", y: "int|string", want: false } }) {
        let x = make_union(test.x)
        let y = make_union(test.y)
        {
            let got = identical(x, y)
            if got != test.want {
                t.errorf("Identical(%v, %v) = %t", test.x, test.y, got)
            }
        }
    }
}

export function test_issue61737(t: &testing::T) {
    let sig1 = new_signature_type(nil, nil, nil, new_tuple(new_param(nopos, nil, "", typ[INT])), nil, false)
    let sig2 = new_signature_type(nil, nil, nil, new_tuple(new_param(nopos, nil, "", typ[STRING])), nil, false)
    let methods: [&Func] = [new_func(nopos, nil, "M", sig1), new_func(nopos, nil, "M", sig2)]
    let embedded_methods: [&Func] = [new_func(nopos, nil, "M", sig2)]
    let embedded = new_interface_type(embedded_methods, nil)
    let mutable iface = new_interface_type(methods, [embedded])
    iface.num_methods()
}

export function test_new_alias_issue65455(t: &testing::T) {
    let obj = new_type_name(nopos, nil, "A", nil)
    let mutable alias = new_alias(obj, typ[INT])
    alias.underlying()
}

export function test_issue15305(mutable t: &testing::T) {
    const SRC = "package p; func f() int16; var _ = f(undef)"
    let f = must_parse(SRC)
    let mutable conf = Config { error: function(err: Error) {
    } }
    let info = &Info { types: ({syntax::Expr: TypeAndValue})::new() }
    conf.check("p", [f], info)
    for (e, tv) in info.types {
        {
            let (_, ok) = try_as<&syntax::CallExpr>(e)
            if ok {
                if tv.type != typ[INT16] {
                    t.errorf("CallExpr has type %v, want int16", tv.type)
                }
                return
            }
        }
    }
    t.errorf("CallExpr has no type")
}

// test_composite_lit_types verifies that Info.Types registers the correct
// types for composite literal expressions and composite literal type
// expressions.
export function test_composite_lit_types(mutable t: &testing::T) {
    for (i, test) in (([struct { lit: string, typ: string }]) { struct { lit: string, typ: string } { lit: "[16]byte{}", typ: "[16]byte" }, struct { lit: string, typ: string } { lit: "[...]byte{}", typ: "[0]byte" }, struct { lit: string, typ: string } { lit: "[...]int{1, 2, 3}", typ: "[3]int" }, struct { lit: string, typ: string } { lit: "[...]int{90: 0, 98: 1, 2}", typ: "[100]int" }, struct { lit: string, typ: string } { lit: "[]int{}", typ: "[]int" }, struct { lit: string, typ: string } { lit: "map[string]bool{\"foo\": true}", typ: "map[string]bool" }, struct { lit: string, typ: string } { lit: "struct{}{}", typ: "struct{}" }, struct { lit: string, typ: string } { lit: "struct{x, y int; z complex128}{}", typ: "struct{x int; y int; z complex128}" } }) {
        let f = must_parse(fmt::sprintf("package p%d; var _ = %s", i, test.lit))
        let types = ({syntax::Expr: TypeAndValue})::new()
        {
            let (_, err) = (&Config {}).check("p", [f], &Info { types: types })
            if err != nil {
                t.fatalf("%s: %v", test.lit, err)
            }
        }
        let cmptype = function(x: syntax::Expr, want: string) {
            let (tv, ok) = types[x]
            if not ok {
                t.errorf("%s: no Types entry found", test.lit)
                return
            }
            if tv.type == nil {
                t.errorf("%s: type is nil", test.lit)
                return
            }
            {
                let got = tv.type.string()
                if got != want {
                    t.errorf("%s: got %v, want %s", test.lit, got, want)
                }
            }
        }
        let rhs = (assert_as<&syntax::VarDecl>(f.decl_list[0])).values
        cmptype(rhs, test.typ)
        cmptype((assert_as<&syntax::CompositeLit>(rhs)).type, test.typ)
    }
}

// test_object_parents verifies that objects have parent scopes or not
// as specified by the Object interface.
export function test_object_parents(mutable t: &testing::T) {
    const SRC = "\npackage p\n\nconst C = 0\n\ntype T1 struct {\n\ta, b int\n\tT2\n}\n\ntype T2 interface {\n\tim1()\n\tim2()\n}\n\nfunc (T1) m1() {}\nfunc (*T1) m2() {}\n\nfunc f(x int) { y := x; print(y) }\n"
    let f = must_parse(SRC)
    let info = &Info { defs: ({&syntax::Name: Object})::new() }
    {
        let (_, err) = (&Config {}).check("p", [f], info)
        if err != nil {
            t.fatal(err)
        }
    }
    for (ident, obj) in info.defs {
        if obj == nil {
            if ident.value != "p" {
                t.errorf("%v has nil object", ident)
            }
            continue
        }
        let mutable want_parent = true
        when obj is type {
            &Var as obj => {
                if obj.is_field() {
                    want_parent = false
                }
            }
            &Func as obj => {
                if (assert_as<&Signature>(obj.type())).recv() != nil {
                    want_parent = false
                }
            }
        }
        let got_parent = obj.parent() != nil
        when {
            got_parent and not want_parent => {
                t.errorf("%v: want no parent, got %s", ident, obj.parent())
            }
            not got_parent and want_parent => {
                t.errorf("%v: no parent found", ident)
            }
        }
    }
}

// test_failed_import tests that we don't get follow-on errors
// elsewhere in a package due to failing to import a package.
export function test_failed_import(mutable t: &testing::T) {
    testenv::must_have_go_build(t)
    const SRC = "\npackage p\n\nimport foo \"go/types/thisdirectorymustnotexistotherwisethistestmayfail/foo\" // should only see an error here\n\nconst c = foo.C\ntype T = foo.T\nvar v T = c\nfunc f(x T) T { return foo.F(x) }\n"
    let f = must_parse(SRC)
    let files: [&syntax::File] = [f]
    for compiler in (([string]) { "gc", "gccgo", "source" }) {
        let mutable errcount = 0
        let mutable conf = Config { error: function(err: Error) {
            if errcount > 0 or not strings::contains(err.error(), "could not import") {
                t.errorf("for %s importer, got unexpected error: %v", compiler, err)
            }
            errcount += 1
        } }
        let info = &Info { uses: ({&syntax::Name: Object})::new() }
        let (mutable pkg, _) = conf.check("p", files, info)
        if pkg == nil {
            t.errorf("for %s importer, type-checking failed to return a package", compiler)
            continue
        }
        let imports = pkg.imports()
        if imports.length() != 1 {
            t.errorf("for %s importer, got %d imports, want 1", compiler, imports.length())
            continue
        }
        let mutable imp = imports[0]
        if imp.name() != "foo" {
            t.errorf("for %s importer, got %q, want \"foo\"", compiler, imp.name())
            continue
        }
        for (ident, obj) in info.uses {
            if ident.value == "foo" {
                {
                    let (mutable obj, ok) = try_as<&PkgName>(obj)
                    if ok {
                        if obj.imported() != imp {
                            t.errorf("%s resolved to %v; want %v", ident.value, obj.imported(), imp)
                        }
                    } else {
                        t.errorf("%s resolved to %v; want package name", ident.value, obj)
                    }
                }
            }
        }
    }
}

export function test_instantiate(mutable t: &testing::T) {
    // eventually we like more tests but this is a start
    const SRC = "package p; type T[P any] *T[P]"
    let mutable pkg = must_typecheck(SRC, nil, nil)
    let mutable t_1 = assert_as<&Named>(pkg.scope().lookup("T").type())
    {
        let n = t_1.type_params().len()
        if n != 1 {
            t.fatalf("expected 1 type parameter; found %d", n)
        }
    }
    let (res, err) = instantiate(nil, t_1, [typ[INT]], false)
    if err != nil {
        t.fatal(err)
    }
    {
        let p = (assert_as<&Pointer>(res.underlying())).elem()
        if p != res {
            t.fatalf("unexpected result type: %s points to %s", res, p)
        }
    }
}

export function test_instantiate_concurrent(mutable t: &testing::T) {
    const SRC = "package p\n\ntype I[P any] interface {\n\tm(P)\n\tn() P\n}\n\ntype J = I[int]\n\ntype Nested[P any] *interface{b(P)}\n\ntype K = Nested[string]\n\ntype G[T any] struct{}\n\nfunc (G[T]) M[P interface{ ~*T }](P) {}\n\ntype GI = G[int]\n"
    let mutable pkg = must_typecheck(SRC, nil, nil)
    let insts: [&Interface] = [assert_as<&Interface>(pkg.scope().lookup("J").type().underlying()), assert_as<&Interface>((assert_as<&Pointer>(pkg.scope().lookup("K").type().underlying())).elem())]
    for inst in insts {
        let mutable counts: [integer; 2] = ([integer; 2])::zero()
        let mutable methods: [[string]; 2] = ([[string]; 2])::zero()
        let mutable wg = sync::WaitGroup {}
        for i in 0..<counts.length() {
            wg.add(1)
            concurrently { function() {
                defer wg.done()
                counts[i] = inst.num_methods()
                {
                    let mutable mi = 0
                    while mi < counts[i] {
                        methods[i] = methods[i].appending(inst.method(mi).string())
                        mi += 1
                    }
                }
            }() }
        }
        wg.wait()
        if counts[0] != counts[1] {
            t.errorf("mismatching method counts for %s: %d vs %d", inst, counts[0], counts[1])
            continue
        }
        {
            let mutable i = 0
            while i < counts[0] {
                {
                    let m0 = methods[0][i]
                    let m1 = methods[1][i]
                    if m0 != m1 {
                        t.errorf("mismatching methods for %s: %s vs %s", inst, m0, m1)
                    }
                }
                i += 1
            }
        }
    }
    let mutable named = assert_as<&Named>(unalias(pkg.scope().lookup("GI").type()))
    let mutable bounds: [string; 2] = ([string; 2])::zero()
    let mutable wg = sync::WaitGroup {}
    for i in 0..<bounds.length() {
        wg.add(1)
        concurrently { function() {
            defer wg.done()
            let mutable sig = assert_as<&Signature>(named.method(0).type())
            bounds[i] = sig.type_params().at(0).underlying().string()
        }() }
    }
    wg.wait()
    if bounds[0] != bounds[1] or bounds[0] != "interface{~*int}" {
        t.errorf("mismatching bounds for GI.M: %s vs %s", bounds[0], bounds[1])
    }
}

export function test_instantiate_errors(mutable t: &testing::T) {
    let tests: [struct { src: string, targs: [Type], want_at: integer }] = [struct { src: string, targs: [types2_pkg::Type], want_at: integer } { src: "type T[P interface{~string}] int", targs: [typ[INT]], want_at: 0 }, struct { src: string, targs: [types2_pkg::Type], want_at: integer } { src: "type T[P1 interface{int}, P2 interface{~string}] int", targs: [typ[INT], typ[INT]], want_at: 1 }, struct { src: string, targs: [types2_pkg::Type], want_at: integer } { src: "type T[P1 any, P2 interface{~[]P1}] int", targs: [typ[INT], new_slice(typ[STRING])], want_at: 1 }, struct { src: string, targs: [types2_pkg::Type], want_at: integer } { src: "type T[P1 interface{~[]P2}, P2 any] int", targs: [new_slice(typ[STRING]), typ[INT]], want_at: 0 }]
    for test in tests {
        let src = "package p; " + test.src
        let mutable pkg = must_typecheck(src, nil, nil)
        let t_1 = assert_as<&Named>(pkg.scope().lookup("T").type())
        let (_, err) = instantiate(nil, t_1, test.targs, true)
        if err == nil {
            t.fatalf("Instantiate(%v, %v) returned nil error, want non-nil", t_1, test.targs)
        }
        let (arg_err, ok) = errors::as_type<&ArgumentError>(err)
        if not ok {
            t.fatalf("Instantiate(%v, %v): error is not an *ArgumentError", t_1, test.targs)
        }
        if arg_err.index != test.want_at {
            t.errorf("Instantiate(%v, %v): error at index %d, want index %d", t_1, test.targs, arg_err.index, test.want_at)
        }
    }
}

export function test_argument_error_unwrapping(mutable t: &testing::T) {
    let err: Error = &ArgumentError { index: 1, err: ErrorValue { msg: "test" } }
    let (e, ok) = errors::as_type<ErrorValue>(err)
    if not ok {
        t.fatalf("error %v does not wrap types.Error", err)
    }
    if e.msg != "test" {
        t.errorf("e.Msg = %q, want %q", e.msg, "test")
    }
}

export function test_instance_identity(mutable t: &testing::T) {
    let mutable imports = TestImporter::new()
    let mutable conf = Config { importer: imports }
    let make_pkg = function(src: string) {
        let f = must_parse(src)
        let name = f.pkg_name.value
        let (pkg, err) = conf.check(name, [f], nil)
        if err != nil {
            t.fatal(err)
        }
        imports[name] = pkg
    }
    make_pkg("package lib; type T[P any] struct{}")
    make_pkg("package a; import \"lib\"; var A lib.T[int]")
    make_pkg("package b; import \"lib\"; var B lib.T[int]")
    let a = imports["a"].scope().lookup("A")
    let b = imports["b"].scope().lookup("B")
    if not identical(a.type(), b.type()) {
        t.errorf("mismatching types: a.A: %s, b.B: %s", a.type(), b.type())
    }
}

// test_instantiated_objects verifies properties of instantiated objects.
export function test_instantiated_objects(mutable t: &testing::T) {
    const SRC = "\npackage p\n\ntype T[P any] struct {\n\tfield P\n}\n\nfunc (recv *T[Q]) concreteMethod(mParam Q) (mResult Q) { return }\n\ntype FT[P any] func(ftParam P) (ftResult P)\n\nfunc F[P any](fParam P) (fResult P){ return }\n\ntype I[P any] interface {\n\tinterfaceMethod(P)\n}\n\ntype R[P any] T[P]\n\nfunc (R[P]) m() {} // having a method triggers expansion of R\n\nvar (\n\tt T[int]\n\tft FT[int]\n\tf = F[int]\n\ti I[int]\n)\n\nfunc fn() {\n\tvar r R[int]\n\t_ = r\n}\n"
    let info = &Info { defs: ({&syntax::Name: Object})::new() }
    let f = must_parse(SRC)
    let mutable conf = Config {}
    let (mutable pkg, err) = conf.check(f.pkg_name.value, [f], info)
    if err != nil {
        t.fatal(err)
    }
    let lookup = function(name: string) -> Type {
        return pkg.scope().lookup(name).type()
    }
    let mutable fn_scope = (assert_as<&Func>(pkg.scope().lookup("fn"))).scope()
    let tests: [struct { name: string, obj: Object }] = [
        struct { name: string, obj: types2_pkg::Object } { name: "field", obj: (assert_as<&Struct>(lookup("t").underlying())).field(0) },
        struct { name: string, obj: types2_pkg::Object } { name: "field", obj: (assert_as<&Struct>(fn_scope.lookup("r").type().underlying())).field(0) },
        struct { name: string, obj: types2_pkg::Object } { name: "concreteMethod", obj: (assert_as<&Named>(lookup("t"))).method(0) },
        struct { name: string, obj: types2_pkg::Object } { name: "recv", obj: (assert_as<&Signature>((assert_as<&Named>(lookup("t"))).method(0).type())).recv() },
        struct { name: string, obj: types2_pkg::Object } { name: "mParam", obj: (assert_as<&Signature>((assert_as<&Named>(lookup("t"))).method(0).type())).params().at(0) },
        struct { name: string, obj: types2_pkg::Object } { name: "mResult", obj: (assert_as<&Signature>((assert_as<&Named>(lookup("t"))).method(0).type())).results().at(0) },
        struct { name: string, obj: types2_pkg::Object } { name: "interfaceMethod", obj: (assert_as<&Interface>(lookup("i").underlying())).method(0) },
        struct { name: string, obj: types2_pkg::Object } { name: "ftParam", obj: (assert_as<&Signature>(lookup("ft").underlying())).params().at(0) },
        struct { name: string, obj: types2_pkg::Object } { name: "ftResult", obj: (assert_as<&Signature>(lookup("ft").underlying())).results().at(0) },
        struct { name: string, obj: types2_pkg::Object } { name: "fParam", obj: (assert_as<&Signature>(lookup("f"))).params().at(0) },
        struct { name: string, obj: types2_pkg::Object } { name: "fResult", obj: (assert_as<&Signature>(lookup("f"))).results().at(0) }
    ]
    let mutable idents = ({string: [&syntax::Name]})::new()
    syntax::inspect(f, function(n: syntax::Node) -> boolean {
        {
            let (id, ok) = try_as<&syntax::Name>(n)
            if ok {
                idents[id.value] = idents[id.value].appending(id)
            }
        }
        return true
    })
    for test in tests {
        t.run(test.name, function(mutable t: &testing::T) {
            {
                let got = idents[test.name].length()
                if got != 1 {
                    t.fatalf("found %d identifiers named %s, want 1", got, test.name)
                }
            }
            let ident = idents[test.name][0]
            let def = info.defs[ident]
            if def == test.obj {
                t.fatalf("info.Defs[%s] contains the test object", test.name)
            }
            {
                let orig = origin_object(test.obj)
                if def != orig {
                    t.errorf("info.Defs[%s] does not match obj.Origin()", test.name)
                }
            }
            if def.pkg() != test.obj.pkg() {
                t.errorf("Pkg() = %v, want %v", def.pkg(), test.obj.pkg())
            }
            if def.name() != test.obj.name() {
                t.errorf("Name() = %v, want %v", def.name(), test.obj.name())
            }
            if def.pos() != test.obj.pos() {
                t.errorf("Pos() = %v, want %v", def.pos(), test.obj.pos())
            }
            if def.parent() != test.obj.parent() {
                t.fatalf("Parent() = %v, want %v", def.parent(), test.obj.parent())
            }
            if def.exported() != test.obj.exported() {
                t.fatalf("Exported() = %v, want %v", def.exported(), test.obj.exported())
            }
            if def.id() != test.obj.id() {
                t.fatalf("Id() = %v, want %v", def.id(), test.obj.id())
            }
        })
    }
}

function origin_object(obj: Object) -> Object {
    when obj is type {
        &Var as obj => {
            return obj.origin()
        }
        &Func as obj => {
            return obj.origin()
        }
    }
    return obj
}

export function test_implements(mutable t: &testing::T) {
    const SRC = "\npackage p\n\ntype EmptyIface interface{}\n\ntype I interface {\n\tm()\n}\n\ntype C interface {\n\tm()\n\t~int\n}\n\ntype Integer interface{\n\tint8 | int16 | int32 | int64\n}\n\ntype EmptyTypeSet interface{\n\tInteger\n\t~string\n}\n\ntype N1 int\nfunc (N1) m() {}\n\ntype N2 int\nfunc (*N2) m() {}\n\ntype N3 int\nfunc (N3) m(int) {}\n\ntype N4 string\nfunc (N4) m()\n\ntype Bad Bad // invalid type\n"
    let f = must_parse(SRC)
    let mutable conf = Config { error: function(_: Error) {
    } }
    let (mutable pkg, _) = conf.check(f.pkg_name.value, [f], nil)
    let lookup = function(tname: string) -> Type {
        return pkg.scope().lookup(tname).type()
    }
    let empty_iface = assert_as<&Interface>(lookup("EmptyIface").underlying())
    let mutable i = assert_as<&Named>(lookup("I"))
    let ii = assert_as<&Interface>(i.underlying())
    let mutable c = assert_as<&Named>(lookup("C"))
    let ci = assert_as<&Interface>(c.underlying())
    let integer_val = assert_as<&Interface>(lookup("Integer").underlying())
    let empty_type_set = assert_as<&Interface>(lookup("EmptyTypeSet").underlying())
    let n1 = lookup("N1")
    let n1p = new_pointer(n1)
    let n2 = lookup("N2")
    let n2p = new_pointer(n2)
    let n3 = lookup("N3")
    let n4 = lookup("N4")
    let bad = lookup("Bad")
    let tests: [struct { export v: Type, export t: &Interface, want: boolean }] = [
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: i, t: ii, want: true },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: i, t: ci, want: false },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: c, t: ii, want: true },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: c, t: ci, want: true },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: typ[INT8], t: integer_val, want: true },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: typ[INT64], t: integer_val, want: true },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: typ[STRING], t: integer_val, want: false },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: empty_type_set, t: ii, want: true },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: empty_type_set, t: empty_type_set, want: true },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: typ[INT], t: empty_type_set, want: false },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: n1, t: ii, want: true },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: n1, t: ci, want: true },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: n1p, t: ii, want: true },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: n1p, t: ci, want: false },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: n2, t: ii, want: false },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: n2, t: ci, want: false },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: n2p, t: ii, want: true },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: n2p, t: ci, want: false },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: n3, t: ii, want: false },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: n3, t: ci, want: false },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: n4, t: ii, want: true },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: n4, t: ci, want: false },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: bad, t: ii, want: false },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: bad, t: ci, want: false },
        struct { export v: types2_pkg::Type, export t: &types2_pkg::Interface, want: boolean } { v: bad, t: empty_iface, want: true }
    ]
    for test in tests {
        {
            let got = implements(test.v, test.t)
            if got != test.want {
                t.errorf("Implements(%s, %s) = %t, want %t", test.v, test.t, got, test.want)
            }
        }
        let v = test.t
        let t_1 = test.v
        let mutable want = false
        {
            let (_, ok) = try_as<&Interface>(t_1.underlying())
            if (ok or implements(t_1, v)) and t_1 != bad {
                want = true
            }
        }
        {
            let got = assertable_to(v, t_1)
            if got != want {
                t.errorf("AssertableTo(%s, %s) = %t, want %t", v, t_1, got, want)
            }
        }
    }
}

export function test_missing_method_alternative(mutable t: &testing::T) {
    const SRC = "\npackage p\ntype T interface {\n\tm()\n}\n\ntype V0 struct{}\nfunc (V0) m() {}\n\ntype V1 struct{}\n\ntype V2 struct{}\nfunc (V2) m() int\n\ntype V3 struct{}\nfunc (*V3) m()\n\ntype V4 struct{}\nfunc (V4) M()\n"
    let mutable pkg = must_typecheck(SRC, nil, nil)
    let t_1 = assert_as<&Interface>(pkg.scope().lookup("T").type().underlying())
    let lookup = function(name: string) -> (&Func, boolean) {
        return missing_method(pkg.scope().lookup(name).type(), t_1, true)
    }
    let (method, wrong_type) = lookup("V0")
    if method != nil or wrong_type {
        t.fatalf("V0: got method = %v, wrongType = %v", method, wrong_type)
    }
    let check_missing_method = function(tname: string, report_wrong_type: boolean) {
        let (mutable method, wrong_type) = lookup(tname)
        if method == nil or method.name() != "m" or wrong_type != report_wrong_type {
            t.fatalf("%s: got method = %v, wrongType = %v", tname, method, wrong_type)
        }
    }
    check_missing_method("V1", false)
    check_missing_method("V2", true)
    check_missing_method("V3", true)
    check_missing_method("V4", false)
}

export function test_error_url(mutable t: &testing::T) {
    let mutable conf = Config { error_url: " [go.dev/e/%s]" }
    // test case for a one-line error
    const SRC1 = "\npackage p\nvar _ T\n"
    let (_, mutable err) = typecheck(SRC1, &conf, nil)
    if err == nil or not strings::has_suffix(err.error(), " [go.dev/e/UndeclaredName]") {
        t.errorf("src1: unexpected error: got %v", err)
    }
    // test case for a multi-line error
    const SRC2 = "\npackage p\nfunc f() int { return 0 }\nvar _ = f(1, 2)\n"
    (_, err) = typecheck(SRC2, &conf, nil)
    if err == nil or not strings::contains(err.error(), " [go.dev/e/WrongArgCount]\n") {
        t.errorf("src1: unexpected error: got %v", err)
    }
}

export function test_module_version(mutable t: &testing::T) {
    let goversion = fmt::sprintf("go1.%d", goversion::VERSION)
    for v in (([string]) { goversion, goversion + ".0", goversion + ".1", goversion + ".rc" }) {
        let mutable conf = Config { go_version: v }
        let mutable pkg = must_typecheck("package p", &conf, nil)
        if pkg.go_version() != conf.go_version {
            t.errorf("got %s; want %s", pkg.go_version(), conf.go_version)
        }
    }
}

export function test_file_versions(mutable t: &testing::T) {
    for test in (([struct { go_version: string, file_version: string, want_version: string }]) { struct { go_version: string, file_version: string, want_version: string } { go_version: "", file_version: "", want_version: "" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.19", file_version: "", want_version: "go1.19" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "", file_version: "go1.20", want_version: "go1.21" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1", file_version: "", want_version: "go1" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1", file_version: "goo1.22", want_version: "go1" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1", file_version: "go1.19", want_version: "go1.21" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1", file_version: "go1.20", want_version: "go1.21" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1", file_version: "go1.21", want_version: "go1.21" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1", file_version: "go1.22", want_version: "go1.22" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.19", file_version: "", want_version: "go1.19" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.19", file_version: "goo1.22", want_version: "go1.19" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.19", file_version: "go1.20", want_version: "go1.21" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.19", file_version: "go1.21", want_version: "go1.21" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.19", file_version: "go1.22", want_version: "go1.22" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.20", file_version: "", want_version: "go1.20" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.20", file_version: "goo1.22", want_version: "go1.20" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.20", file_version: "go1.19", want_version: "go1.21" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.20", file_version: "go1.20", want_version: "go1.21" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.20", file_version: "go1.21", want_version: "go1.21" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.20", file_version: "go1.22", want_version: "go1.22" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.21", file_version: "", want_version: "go1.21" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.21", file_version: "goo1.22", want_version: "go1.21" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.21", file_version: "go1.19", want_version: "go1.21" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.21", file_version: "go1.20", want_version: "go1.21" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.21", file_version: "go1.21", want_version: "go1.21" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.21", file_version: "go1.22", want_version: "go1.22" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.22", file_version: "", want_version: "go1.22" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.22", file_version: "goo1.22", want_version: "go1.22" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.22", file_version: "go1.19", want_version: "go1.21" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.22", file_version: "go1.20", want_version: "go1.21" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.22", file_version: "go1.21", want_version: "go1.21" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.22", file_version: "go1.22", want_version: "go1.22" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.19.0", file_version: "", want_version: "go1.19.0" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.20.1", file_version: "go1.19.1", want_version: "go1.20.1" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.20.1", file_version: "go1.21.1", want_version: "go1.20.1" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.21.1", file_version: "go1.19.1", want_version: "go1.21.1" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.21.1", file_version: "go1.21.1", want_version: "go1.21.1" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.22.1", file_version: "go1.19.1", want_version: "go1.22.1" }, struct { go_version: string, file_version: string, want_version: string } { go_version: "go1.22.1", file_version: "go1.21.1", want_version: "go1.22.1" } }) {
        let mutable src: string = ""
        if test.file_version != "" {
            src = "//go:build " + test.file_version + "\n"
        }
        src += "package p"
        let mutable conf = Config { go_version: test.go_version }
        let versions = ({&syntax::PosBase: string})::new()
        let mutable info: Info = types2_pkg::Info {}
        info.file_versions = versions
        must_typecheck(src, &conf, &info)
        let mutable n = 0
        for v in info.file_versions.values() {
            let want = test.want_version
            if v != want {
                t.errorf("%q: unexpected file version: got %v, want %v", src, v, want)
            }
            n += 1
        }
        if n != 1 {
            t.errorf("%q: incorrect number of map entries: got %d", src, n)
        }
    }
}

// test_too_new ensures that "too new" errors are emitted when the file
// or module is tagged with a newer version of Go than this go/types.
export function test_too_new(mutable t: &testing::T) {
    for test in (([struct { go_version: string, file_version: string, want_err: string }]) { struct { go_version: string, file_version: string, want_err: string } { go_version: "go1.98", file_version: "", want_err: "package requires newer Go version go1.98" }, struct { go_version: string, file_version: string, want_err: string } { go_version: "", file_version: "go1.99", want_err: "p:2:9: file requires newer Go version go1.99" }, struct { go_version: string, file_version: string, want_err: string } { go_version: "go1.98", file_version: "go1.99", want_err: "package requires newer Go version go1.98" }, struct { go_version: string, file_version: string, want_err: string } { go_version: "go1.98", file_version: "go1.99", want_err: "file requires newer Go version go1.99" } }) {
        let mutable src: string = ""
        if test.file_version != "" {
            src = "//go:build " + test.file_version + "\n"
        }
        src += "package p; func f()"
        let mutable errs: [Error] = nil
        let mutable conf = Config { go_version: test.go_version, error: function(err: Error) {
            errs = errs.appending(err)
        } }
        let info = &Info { defs: ({&syntax::Name: Object})::new() }
        typecheck(src, &conf, info)
        let got = fmt::sprint(errs)
        if not strings::contains(got, test.want_err) {
            t.errorf("%q: unexpected error: got %q, want substring %q", src, got, test.want_err)
        }
        let mutable got_objs: [string] = nil
        for (id, obj) in info.defs {
            if obj != nil {
                let obj_str = strings::replace_all(fmt::sprintf("%s:%T", id.value, obj), "types2", "types")
                got_objs = got_objs.appending(obj_str)
            }
        }
        let want_objs = "f:*types.Func"
        if not strings::contains(fmt::sprint(got_objs), want_objs) {
            t.errorf("%q: got %s, want substring %q", src, got_objs, want_objs)
        }
    }
}

// This is a regression test for #66704.
export function test_unalias_too_soon_in_cycle(mutable t: &testing::T) {
    const SRC = "package a\n\nvar x T[B] // this appears to cause Unalias to be called on B while still Invalid\n\ntype T[_ any] struct{}\ntype A T[B]\ntype B = T[A]\n"
    let mutable pkg = must_typecheck(SRC, nil, nil)
    let b = pkg.scope().lookup("B")
    let got = unalias(b.type()).string()
    let want = "a.T[a.A]"
    if got != want {
        t.errorf("Unalias(type B = T[A]) = %q, want %q", got, want)
    }
}

export function test_alias_rhs(mutable t: &testing::T) {
    const SRC = "package p\n\ntype A = B\ntype B = C\ntype C = int\n"
    let mutable pkg = must_typecheck(SRC, nil, nil)
    let a = pkg.scope().lookup("A")
    let got = (assert_as<&Alias>(a.type())).rhs().string()
    let want = "p.B"
    if got != want {
        t.errorf("A.Rhs = %s, want %s", got, want)
    }
}

// test_version_without_pos is a regression test for issue #69477,
// in which the type checker would use position information
// to compute which file it is "in" based on syntax position.
// As a rule the type checker should not depend on position
// information for correctness, only for error messages and
// Object.Pos. (Scope.LookupParent was a mistake.)
// The Checker now holds the effective version in a state variable.
export function test_version_without_pos(mutable t: &testing::T) {
    let mutable f = must_parse("//go:build go1.22\n\npackage p; var _ int")
    f.decl_list[0] = must_parse("package q; func _(s func(func() bool)) { for range s {} }").decl_list[0]
    let pkg = new_package("p", "p")
    let mutable check = new_checker(&Config {}, pkg, nil)
    let err = check.files([f])
    let got = fmt::sprint(err)
    let want = "range over s (variable of type func(func() bool)): requires go1.23"
    if not strings::contains(got, want) {
        t.errorf("check error was %q, want substring %q", got, want)
    }
}

export function test_var_kind(mutable t: &testing::T) {
    let f = must_parse("package p\n\nvar global int\n\ntype T struct { field int }\n\nfunc (recv T) f(param int) (result int) {\n\tvar local int\n\tlocal2 := 0\n\tswitch local3 := any(local).(type) {\n\tdefault:\n\t\t_ = local3\n\t}\n\treturn local2\n}\n")
    let pkg = new_package("p", "p")
    let info = &Info { defs: ({&syntax::Name: Object})::new() }
    let mutable check = new_checker(&Config {}, pkg, info)
    {
        let err = check.files([f])
        if err != nil {
            t.fatal(err)
        }
    }
    let mutable got: [string] = nil
    for obj in info.defs.values() {
        {
            let (mutable v, ok) = try_as<&Var>(obj)
            if ok {
                got = got.appending(fmt::sprintf("%s: %v", v.name(), v.kind()))
            }
        }
    }
    sort::strings(got)
    let want = [
        "field: FieldVar", "global: PackageVar", "local2: LocalVar", "local: LocalVar",
        "param: ParamVar", "recv: RecvVar", "result: ResultVar"
    ]
    if not slices::equal(got, want) {
        t.errorf("got:\n%s\nwant:\n%s", got, want)
    }
}

export function test_issue79657(mutable t: &testing::T) {
    let src = "package p\n\ntype T[P any] struct{}\nfunc (T[P])  M() {}\nfunc (T[P])  N[Q any]() {}\nfunc (*T[P]) L[Q any]() {}\n\nvar (\n\tx = T[int]{}\n\t_ = x.M\n\t_ = T[int].M\n\t_ = x.N[bool]\n\t_ = T[int].N[bool]\n\t_ = x.L[bool]\n\t_ = (*T[int]).L[bool]\n)\n"
    let info = &Info { instances: ({&syntax::Name: Instance})::new() }
    must_typecheck(src, nil, info)
    let test = function(inst: Instance, want: string) {
        {
            let mutable recv = (assert_as<&Signature>(inst.type)).recv()
            if recv != nil {
                {
                    let got = recv.type().string()
                    if got != want {
                        t.errorf("instance %v has receiver type %s, want %s", inst, got, want)
                    }
                }
            } else {
                t.errorf("instance %v has no receiver", inst)
            }
        }
    }
    let mutable n = 0
    let mutable l = 0
    for (id, inst) in info.instances {
        when id.value is {
            "M" => {
                t.errorf("unexpected instance %v", inst)
            }
            "N" => {
                n += 1
                test(inst, "p.T[int]")
            }
            "L" => {
                l += 1
                test(inst, "*p.T[int]")
            }
        }
    }
    if n != 2 {
        t.errorf("found %d instances of N, want 2", n)
    }
    if l != 2 {
        t.errorf("found %d instances of L, want 2", l)
    }
}
