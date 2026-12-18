// Copyright 2012 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module expr3

import time

function indexes() {
    _ = 1 /* ERROR "cannot index" */ [0]
    _ = indexes /* ERROR "cannot index" */ [0]
    _ = ( /* ERROR "cannot slice" */ 12 + 3)[1..<2]

    let mutable a: [integer; 10]
    _ = a[true /* ERROR "cannot convert" */ ]
    _ = a["foo" /* ERROR "cannot convert" */ ]
    _ = a[1.1 /* ERROR "truncated" */ ]
    _ = a[1.0]
    _ = a[- /* ERROR "negative" */ 1]
    _ = a[- /* ERROR "negative" */ 1..]
    _ = a[..< - /* ERROR "negative" */ 1]
    _ = a[..< /* ERROR "middle index required" */ ].with_max_capacity( /* ERROR "final index required" */ )
    _ = a[0..< /* ERROR "middle index required" */ ].with_max_capacity( /* ERROR "final index required" */ )
    _ = a[0..< /* ERROR "middle index required" */ ].with_max_capacity(10)
    _ = a[..<10].with_max_capacity(10)

    let mutable a0: integer
    a0 = a[0]
    _ = a0
    let mutable a1: int32
    a1 = a /* ERRORx `cannot use .* in assignment` */ [1]
    _ = a1

    _ = a[9]
    _ = a[10 /* ERRORx `index .* out of bounds` */ ]
    _ = a[1 /* ERROR "overflows" */ <<100]
    _ = a[1<< /* ERROR "constant shift overflow" */ 1000] // no out-of-bounds follow-on error
    _ = a[10..]
    _ = a[..<10]
    _ = a[10..<10]
    _ = a[11 /* ERRORx `index .* out of bounds` */ ..]
    _ = a[..< 11 /* ERRORx `index .* out of bounds` */ ]
    _ = a[..< 1 /* ERROR "overflows" */ <<100]
    _ = a[..<10].with_max_capacity(10)
    _ = a[..<11 /* ERRORx `index .* out of bounds` */ ].with_max_capacity(10)
    _ = a[..<10].with_max_capacity(11 /* ERRORx `index .* out of bounds` */ )
    _ = a[10..<0 /* ERROR "invalid slice indices" */ ].with_max_capacity(10)
    _ = a[0..<10].with_max_capacity(0 /* ERROR "invalid slice indices" */ )
    _ = a[10..<0 /* ERROR "invalid slice indices" */ ].with_max_capacity(0)
    _ = &a /* ERROR "cannot take address" */ [..<10]

    let mutable pa = &a
    _ = pa[9]
    _ = pa[10 /* ERRORx `index .* out of bounds` */ ]
    _ = pa[1 /* ERROR "overflows" */ <<100]
    _ = pa[10..]
    _ = pa[..<10]
    _ = pa[10..<10]
    _ = pa[11 /* ERRORx `index .* out of bounds` */ ..]
    _ = pa[..< 11 /* ERRORx `index .* out of bounds` */ ]
    _ = pa[..< 1 /* ERROR "overflows" */ <<100]
    _ = pa[..<10].with_max_capacity(10)
    _ = pa[..<11 /* ERRORx `index .* out of bounds` */ ].with_max_capacity(10)
    _ = pa[..<10].with_max_capacity(11 /* ERRORx `index .* out of bounds` */ )
    _ = pa[10..<0 /* ERROR "invalid slice indices" */ ].with_max_capacity(10)
    _ = pa[0..<10].with_max_capacity(0 /* ERROR "invalid slice indices" */ )
    _ = pa[10..<0 /* ERROR "invalid slice indices" */ ].with_max_capacity(0)
    _ = &pa /* ERROR "cannot take address" */ [..<10]

    let mutable b: [integer; 0]
    _ = b[0 /* ERRORx `index .* out of bounds` */ ]
    _ = b[..]
    _ = b[0..]
    _ = b[..<0]
    _ = b[0..<0]
    _ = b[0..<0].with_max_capacity(0)
    _ = b[1 /* ERRORx `index .* out of bounds` */ ..<0].with_max_capacity(0)

    let mutable s: [integer]
    _ = s[- /* ERROR "negative" */ 1]
    _ = s[- /* ERROR "negative" */ 1..]
    _ = s[..< - /* ERROR "negative" */ 1]
    _ = s[0]
    _ = s[1..<2]
    _ = s[2..<1 /* ERROR "invalid slice indices" */ ]
    _ = s[2..]
    _ = s[..< 1 /* ERROR "overflows" */ <<100]
    _ = s[1 /* ERROR "overflows" */ <<100 ..]
    _ = s[1 /* ERROR "overflows" */ <<100 ..< 1 /* ERROR "overflows" */ <<100]
    _ = s[..< /* ERROR "middle index required" */ ].with_max_capacity(  /* ERROR "final index required" */ )
    _ = s[..<10].with_max_capacity(10)
    _ = s[10..<0 /* ERROR "invalid slice indices" */ ].with_max_capacity(10)
    _ = s[0..<10].with_max_capacity(0 /* ERROR "invalid slice indices" */ )
    _ = s[10..<0 /* ERROR "invalid slice indices" */ ].with_max_capacity(0)
    _ = &s /* ERROR "cannot take address" */ [..<10]

    let mutable m: {string: integer}
    _ = m[0 /* ERRORx `cannot use .* in map index` */ ]
    _ = m /* ERROR "cannot slice" */ ["foo"..<"bar"]
    _ = m["foo"]
    // ok is of type bool
    newtype mybool = boolean
    let mutable ok: mybool
    (_, ok) = m["bar"]
    _ = ok
    _ = m/* ERROR "mismatched types int and untyped string" */[0 /* ERROR "cannot use 0" */ ] + "foo"

    let mutable t: string
    _ = t[- /* ERROR "negative" */ 1]
    _ = t[- /* ERROR "negative" */ 1..]
    _ = t[..< - /* ERROR "negative" */ 1]
    _ = t[1..<2].with_max_capacity(3 /* ERROR "3-index slice of string" */ )
    _ = "foo"[1..<2].with_max_capacity(3 /* ERROR "3-index slice of string" */ )
    let mutable t0: byte
    t0 = t[0]
    _ = t0
    let mutable t1: character
    t1 = t /* ERRORx `cannot use .* in assignment` */ [2]
    _ = t1
    _ = ("foo" + "bar")[5]
    _ = ("foo" + "bar")[6 /* ERRORx `index .* out of bounds` */ ]

    const c = "foo"
    _ = c[- /* ERROR "negative" */ 1]
    _ = c[- /* ERROR "negative" */ 1..]
    _ = c[..< - /* ERROR "negative" */ 1]
    let mutable c0: byte
    c0 = c[0]
    _ = c0
    let mutable c2: float32
    c2 = c /* ERRORx `cannot use .* in assignment` */ [2]
    _ = c[3 /* ERRORx `index .* out of bounds` */ ]
    _ = ""[0 /* ERRORx `index .* out of bounds` */ ]
    _ = c2

    _ = s[1<<30] // no compile-time error here

    // issue 4913
    newtype mystring = string
    let mutable ss: string
    let mutable ms: mystring
    let mutable i: integer
    let mutable j: integer
    ss = "foo"[1..<2]
    ss = "foo"[i..<j]
    ms = "foo" /* ERRORx `cannot use .* in assignment` */ [1..<2]
    ms = "foo" /* ERRORx `cannot use .* in assignment` */ [i..<j]
    (_, _) = (ss, ms)
}

export struct T {
    x: integer,
    y: () -> unit,
}

function (&T).m() {}

function method_expressions() {
    _ = T.a /* ERROR "no field or method" */
    _ = T /* ERROR "operand for field selector x must be value of type T" */ .x
    _ = T.m /* ERROR "invalid method expression T.m (needs pointer receiver (*T).m)" */
    _ = (&T).m

    let mutable f: (&T) -> unit = T.m /* ERROR "invalid method expression T.m (needs pointer receiver (*T).m)" */
    let mutable g: (&T) -> unit = (&T).m
    (_, _) = (f, g)

    _ = T /* ERROR "operand for field selector y must be value of type T" */ .y
    _ = ( /* ERROR "operand for field selector y must be value of type *T" */ &T).y
}

function struct_literals() {
    struct T0 {
        a: integer, b: integer, c: integer,
    }

    struct T1 {
        export T0,
        a: integer, b: integer,
        u: float,
        s: string,
    }

    // keyed elements
    _ = T1 {}
    _ = T1 { a: 0, 1 /* ERRORx `mixture of .* elements` */ }
    _ = T1 { aa /* ERROR "unknown field" */ : 0 }
    _ = T1 { 1 /* ERROR "invalid field name" */ : 0 }
    _ = T1 { a: 0, s: "foo", u: 0, a /* ERROR "duplicate field" */: 10 }
    _ = T1 { a: "foo" /* ERRORx `cannot use .* in struct literal` */ }
    _ = T1 { c: 0 } // not an error anymore since Go 1.27
    _ = T1 { T0: { /* ERROR "missing type" */ } } // struct literal element type may not be elided
    _ = T1 { T0: T0 {} }
    _ = T1 { T0 /* ERROR "invalid field name" */ .a: 0 }

    // unkeyed elements
    _ = T0 { 1, 2, 3 }
    _ = T0 { 1, b /* ERROR "mixture" */ : 2, 3 }
    _ = T0 { 1, 2 } /* ERROR "too few values" */
    _ = T0 { 1, 2, 3, 4  /* ERROR "too many values" */ }
    _ = T0 { 1, "foo" /* ERRORx `cannot use .* in struct literal` */, 3.4  /* ERRORx `cannot use .*\(truncated\)` */}

    // invalid type
    newtype P = &struct {
        x: integer,
    }
    _ = P /* ERROR "invalid composite literal type" */ {}

    // unexported fields
    _ = time::Time {}
    _ = time::Time { sec /* ERROR "unknown field" */ : 0 }
    _ = time::Time {
        0 /* ERROR "implicit assignment to unexported field wall in struct literal" */,
        0 /* ERROR "implicit assignment" */ ,
        nil /* ERROR "implicit assignment" */ ,
    }
}

function array_literals() {
    newtype A0 = [integer; 0]
    _ = A0 {}
    _ = A0 { 0 /* ERRORx `index .* out of bounds` */}
    _ = A0 { 0 /* ERRORx `index .* out of bounds` */ : 0 }

    newtype A1 = [integer; 10]
    _ = A1 {}
    _ = A1 { 0, 1, 2 }
    _ = A1 { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9 }
    _ = A1 { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 /* ERRORx `index .* out of bounds` */ }
    _ = A1 { - /* ERROR "negative" */ 1: 0 }
    _ = A1 { 8: 8, 9 }
    _ = A1 { 8: 8, 9, 10 /* ERRORx `index .* out of bounds` */ }
    _ = A1 { 0, 1, 2, 0 /* ERROR "duplicate index" */ : 0, 3: 3, 4 }
    _ = A1 { 5: 5, 6, 7, 3: 3, 4 }
    _ = A1 { 5: 5, 6, 7, 3: 3, 4, 5 /* ERROR "duplicate index" */ }
    _ = A1 { 10 /* ERRORx `index .* out of bounds` */ : 10, 10 /* ERRORx `index .* out of bounds` */ : 10 }
    _ = A1 { 5: 5, 6, 7, 3: 3, 1 /* ERROR "overflows" */ <<100: 4, 5 /* ERROR "duplicate index" */ }
    _ = A1 { 5: 5, 6, 7, 4: 4, 1 /* ERROR "overflows" */ <<100: 4 }
    _ = A1 { 2.0 }
    _ = A1 { 2.1 /* ERROR "truncated" */ }
    _ = A1 { "foo" /* ERRORx `cannot use .* in array or slice literal` */ }

    // indices must be integer constants
    let mutable i = 1
    const f = 2.1
    const s = "foo"
    _ = A1 { i /* ERROR "index i must be integer constant" */ : 0 }
    _ = A1 { f /* ERROR "truncated" */ : 0 }
    _ = A1 { s /* ERROR "cannot convert" */ : 0 }

    let mutable a0 = ([integer; 0])::zero()
    assert(a0.length() == 0)

    let mutable a1 = ([integer; 3]) { 0, 1, 2 }
    assert(a1.length() == 3)
    let mutable a13: [integer; 3]
    let mutable a14: [integer; 4]
    a13 = a1
    a14 = a1 /* ERRORx `cannot use .* in assignment` */
    (_, _) = (a13, a14)

    let mutable a2 = ([integer; 1]) { - /* ERROR "negative" */ 1: 0 }
    _ = a2

    let mutable a3 = ([integer; 5]) { 0, 1, 2, 0 /* ERROR "duplicate index" */ : 0, 3: 3, 4 }
    assert(a3.length() == 5) // somewhat arbitrary

    let mutable a4 = ([complex128; 1024]) { 0, 1, 2, 1<<10-2: -1i, 1i, 400: 10, 12, 14 }
    assert(a4.length() == 1024)

    // composite literal element types may be elided
    newtype T = [integer]
    _ = ([T; 10]) { T::with_length(0), T::with_length(0), 5: T { 1, 2, 3 }, 7: T { 1, 2, 3 } }
    let mutable a6 = ([T; 8]) { T::with_length(0), T::with_length(0), 5: T { 1, 2, 3 }, 7: T { 1, 2, 3 } }
    assert(a6.length() == 8)

    // recursively so
    _ = ([[T; 10]; 10]) { ([T; 10])::zero(), ([T; 10]) { T::with_length(0) }, ([T; 10]) { T { 1, 2, 3 } } }

    // from the spec
    struct Point { x: float32, y: float32, }
    _ = ([Point; 2]) { Point { 1.5, -3.5 }, Point { 0, 0 } }
    _ = ([Point; 2]) { Point { 1.5, -3.5 }, Point { 0, 0 } }
    _ = ([[integer]]) { ([integer]) { 1, 2, 3 }, ([integer]) { 4, 5 } }
    _ = ([[integer]]) { ([integer]) { 1, 2, 3 }, ([integer]) { 4, 5 } }
    _ = ([&Point; 2]) { &Point { 1.5, -3.5 }, &Point { 0, 0 } }
    _ = ([&Point; 2]) { &Point { 1.5, -3.5 }, &Point { 0, 0 } }
}

function slice_literals() {
    newtype S0 = [integer]
    _ = S0::with_length(0)
    _ = S0 { 0, 1, 2 }
    _ = S0 { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9 }
    _ = S0 { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 }
    _ = S0 { - /* ERROR "negative" */ 1: 0 }
    _ = S0 { 8: 8, 9 }
    _ = S0 { 8: 8, 9, 10 }
    _ = S0 { 0, 1, 2, 0 /* ERROR "duplicate index" */ : 0, 3: 3, 4 }
    _ = S0 { 5: 5, 6, 7, 3: 3, 4 }
    _ = S0 { 5: 5, 6, 7, 3: 3, 4, 5 /* ERROR "duplicate index" */ }
    _ = S0 { 10: 10, 10 /* ERROR "duplicate index" */ : 10 }
    _ = S0 { 5: 5, 6, 7, 3: 3, 1 /* ERROR "overflows" */ <<100: 4, 5 /* ERROR "duplicate index" */ }
    _ = S0 { 5: 5, 6, 7, 4: 4, 1 /* ERROR "overflows" */ <<100: 4 }
    _ = S0 { 2.0 }
    _ = S0 { 2.1 /* ERROR "truncated" */ }
    _ = S0 { "foo" /* ERRORx `cannot use .* in array or slice literal` */ }

    // indices must be resolved correctly
    const index1 = 1
    _ = S0 { index1: 1 }
    _ = S0 { index2: 2 }
    _ = S0 { index3 /* ERROR "undefined" */ : 3 }

    // indices must be integer constants
    let mutable i = 1
    const f = 2.1
    const s = "foo"
    _ = S0 { i /* ERROR "index i must be integer constant" */ : 0 }
    _ = S0 { f /* ERROR "truncated" */ : 0 }
    _ = S0 { s /* ERROR "cannot convert" */ : 0 }

    // composite literal element types may be elided
    newtype T = [integer]
    _ = ([T]) { T::with_length(0), T::with_length(0), 5: T { 1, 2, 3 }, 7: T { 1, 2, 3 } }
    _ = ([[integer]]) { ([integer]) { 1, 2, 3 }, ([integer]) { 4, 5 } }

    // recursively so
    _ = ([[T]]) { ([T])::with_length(0), ([T]) { T::with_length(0) }, ([T]) { T { 1, 2, 3 } } }

    // issue 17954
    newtype T0 = &struct { s: string }
    _ = ([T0]) { T0 {} }
    _ = ([T0]) { T0 { "foo" } }

    newtype T1 = &struct { private integer }
    _ = ([T1])::with_length(0)
    _ = ([T1]) { T1 { 0 }, T1 { 1 }, T1 { 2 } }

    newtype T2 = T1
    _ = ([T2])::with_length(0)
    _ = ([T2]) { T2 { 0 }, T2 { 1 }, T2 { 2 } }

    _ = ({T0: T2})::new()
    _ = ({T0: T2}) { T0 {}: T2 {} }
}

const index2: integer = 2

export newtype N = integer
function (N).f() {}

function map_literals() {
    newtype M0 = {string: integer}
    newtype M1 = {boolean: integer}
    newtype M2 = {&integer: integer}

    _ = M0::new()
    _ = M0 { 1 /* ERROR "missing key" */ }
    _ = M0 { 1 /* ERRORx `cannot use .* in map literal` */ : 2 }
    _ = M0 { "foo": "bar" /* ERRORx `cannot use .* in map literal` */ }
    _ = M0 { "foo": 1, "bar": 2, "foo" /* ERROR "duplicate key" */ : 3 }

    _ = ({any: integer}) { 2: 1, 2 /* ERROR "duplicate key" */ : 1 }
    _ = ({any: integer}) { (2 as integer): 1, (2 as int16): 1 }
    _ = ({any: integer}) { (2 as int16): 1, (2 as int16 /* ERROR "duplicate key" */ ): 1 }

    newtype S = string

    _ = ({any: integer}) { "a": 1, "a" /* ERROR "duplicate key" */ : 1 }
    _ = ({any: integer}) { "a": 1, ("a" as S): 1 }
    _ = ({any: integer}) { ("a" as S): 1, ("a" as S /* ERROR "duplicate key" */ ): 1 }
    _ = ({any: integer}) { 1.0: 1, 1.0 /* ERROR "duplicate key" */: 1 }
    _ = ({any: integer}) { ((-1) as int64): 1, ((-1) as int64 /* ERROR "duplicate key" */ ): 1 }
    _ = ({any: integer}) { ~(0 as uint64): 1, ~ /* ERROR "duplicate key" */ (0 as uint64): 1 }
    _ = ({any: integer}) { complex(1, 2): 1, complex /* ERROR "duplicate key" */ (1, 2): 1 }

    interface I {
        private function f()
    }

    _ = ({I: integer}) { (0 as N): 1, (2 as N): 1 }
    _ = ({I: integer}) { (2 as N): 1, (2 as N /* ERROR "duplicate key" */ ): 1 }

    // map keys must be resolved correctly
    let mutable key1 = "foo"
    _ = M0 { key1: 1 }
    _ = M0 { key2: 2 }
    _ = M0 { key3 /* ERROR "undefined" */ : 2 }

    let mutable value: integer
    _ = M1 { true: 1, false: 0 }
    _ = M2 { nil: 0, &value: 1 }

    // composite literal element types may be elided
    newtype T = [integer; 2]
    _ = ({integer: T}) { 0: T { 3, 4 }, 1: T { 5, 6 } }

    // recursively so
    _ = ({integer: [T]}) { 0: ([T])::with_length(0), 1: ([T]) { T::with_length(0), T { 1, 2 } } }

    // composite literal key types may be elided
    _ = ({T: integer}) { T { 3, 4 }: 0, T { 5, 6 }: 1 }

    // recursively so
    _ = ({[T; 2]: integer}) { ([T; 2])::zero(): 0, ([T; 2]) { T::with_length(0) }: 1, ([T; 2]) { T::with_length(0) }: 2, ([T; 2]) { T { 1, 2 } }: 3 }

    // composite literal element and key types may be elided
    _ = ({T: T}) { T::with_length(0): T::with_length(0), T { 1, 2 }: T { 3, 4 }, T { 4, 5 }: T::with_length(0) }
    _ = ({T: M0}) { T::with_length(0): M0::new(), T { 1, 2 }: M0 { "foo": 0 }, T { 1, 3 }: M0 { "foo": 1 } }

    // recursively so
    _ = ({[T; 2]: [T]}) { ([T; 2])::zero(): ([T])::with_length(0), ([T; 2]) { T::with_length(0) }: ([T]) { T::with_length(0), T { 1, 2 } }, ([T; 2]) { T::with_length(0) }: nil, ([T; 2]) { T { 1, 2 } }: ([T]) { T::with_length(0), T::with_length(0) } }

    // from the spec
    struct Point { x: float32, y: float32, }
    _ = ({string: Point}) { "orig": Point { 0, 0 } }
    _ = ({&Point: string}) { &Point { 0, 0 }: "orig" }

    // issue 17954
    newtype T0 = &struct { s: string }
    newtype T1 = &struct { private integer }
    newtype T2 = T1

    _ = ({T0: T2})::new()
    _ = ({T0: T2}) { T0 {}: T2 {} }
}

let mutable key2: string = "bar"

export interface I {
    private function m()
}

export interface I2 {
    private function m(integer)
}

export struct T1 {}
export struct T2 {}

function (T2).m(_: integer) {}

newtype mybool = boolean

function type_asserts() {
    let mutable x: integer
    _ = assert_as<integer>(x /* ERROR "not an interface" */ )

    let mutable e: any
    let mutable ok: boolean
    (x, ok) = assert_as<integer>(e)
    _ = ok

    // ok value is of type bool
    let mutable myok: mybool
    (_, myok) = assert_as<integer>(e)
    _ = myok

    let mutable t: I
    _ = assert_as<type>(t /* ERRORx `use of .* outside type switch` */ )
    _ = assert_as<T>(t /* ERROR "m has pointer receiver" */ )
    _ = assert_as<&T>(t)
    _ = assert_as<T1>(t /* ERROR "missing method m" */ )
    _ = assert_as<T2>(t /* ERROR "wrong type for method m" */ )
    _ = assert_as<I2>(t /* STRICT "wrong type for method m" */ ) // only an error in strict mode (issue 8561)

    // e doesn't statically have an m, but may have one dynamically.
    _ = assert_as<I2>(e)
}

function f0() {}
function f1(mutable x: integer) {}
function f2(mutable u: float32, mutable s: string) {}
function fs(mutable s: [byte]) {}
function fv(mutable x: [integer]...) {}
function fi(mutable x: [any]...) {}
extern function (T).fm(mutable x: [integer]...)

function g0() {}
function g1() -> integer { return 0 }
function g2() -> (mutable u: float32, mutable s: string) { return }
function gs() -> [byte] { return nil }

function _calls() {
    let mutable x: integer
    let mutable y: float32
    let mutable s: [integer]

    f0()
    _ = f0 /* ERROR "used as value" */ ()
    f0(g0 /* ERROR "too many arguments" */ )

    f1(0)
    f1(x)
    f1(10.0)
    f1() /* ERROR "not enough arguments in call to f1\n\thave ()\n\twant (int)" */
    f1(x, y /* ERROR "too many arguments in call to f1\n\thave (int, float32)\n\twant (int)" */ )
    f1(s /* ERRORx `cannot use .* in argument` */ )
    f1(x ... /* ERROR "cannot use ..." */ )
    f1(g0 /* ERROR "used as value" */ ())
    f1(g1())
    f1(g2 /* ERROR "too many arguments in call to f1\n\thave (float32, string)\n\twant (int)" */ ())

    f2() /* ERROR "not enough arguments in call to f2\n\thave ()\n\twant (float32, string)" */
    f2(3.14) /* ERROR "not enough arguments in call to f2\n\thave (number)\n\twant (float32, string)" */
    f2(3.14, "foo")
    f2(x /* ERRORx `cannot use .* in argument` */ , "foo")
    f2(g0 /* ERROR "used as value" */ ()) /* ERROR "not enough arguments in call to f2\n\thave (func())\n\twant (float32, string)" */
    f2(g1()) /* ERROR "not enough arguments in call to f2\n\thave (int)\n\twant (float32, string)" */
    f2(g2())

    fs() /* ERROR "not enough arguments" */
    fs(g0 /* ERROR "used as value" */ ())
    fs(g1 /* ERRORx `cannot use .* in argument` */ ())
    fs(g2 /* ERROR "too many arguments" */ ())
    fs(gs())

    fv()
    fv(1, 2.0, x)
    fv(s /* ERRORx `cannot use .* in argument` */ )
    fv(s...)
    fv(x /* ERROR "cannot use" */ ...)
    fv(1, s /* ERROR "too many arguments" */ ...)
    fv(gs /* ERRORx `cannot use .* in argument` */ ())
    fv(gs /* ERRORx `cannot use .* in argument` */ ()...)

    let mutable t: T
    t.fm()
    t.fm(1, 2.0, x)
    t.fm(s /* ERRORx `cannot use .* in argument` */ )
    t.fm(g1())
    t.fm(1, s /* ERROR "too many arguments" */ ...)
    t.fm(gs /* ERRORx `cannot use .* in argument` */ ())
    t.fm(gs /* ERRORx `cannot use .* in argument` */ ()...)

    T.fm(t, )
    T.fm(t, 1, 2.0, x)
    T.fm(t, s /* ERRORx `cannot use .* in argument` */ )
    T.fm(t, g1())
    T.fm(t, 1, s /* ERROR "too many arguments" */ ...)
    T.fm(t, gs /* ERRORx `cannot use .* in argument` */ ())
    T.fm(t, gs /* ERRORx `cannot use .* in argument` */ ()...)

    let mutable i: interface { private function fm(x: [integer]...) } = t
    i.fm()
    i.fm(1, 2.0, x)
    i.fm(s /* ERRORx `cannot use .* in argument` */ )
    i.fm(g1())
    i.fm(1, s /* ERROR "too many arguments" */ ...)
    i.fm(gs /* ERRORx `cannot use .* in argument` */ ())
    i.fm(gs /* ERRORx `cannot use .* in argument` */ ()...)

    fi()
    fi(1, 2.0, x, 3.14, "foo")
    fi(g2())
    fi(0, g2)
    fi(0, g2 /* ERROR "multiple-value g2" */ ())
}

function issue6344() {
    newtype T = [any]
    let mutable x: T
    fi(x...) // ... applies also to named slices
}
