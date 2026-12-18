// -lang=go1.17

// Copyright 2014 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module p // don't permit non-interface elements in interfaces

import fmt
import regexp.syntax as syn
import text.template as t1
import html.template as t2

function issue7035() {
    struct T { export X: integer, }
    _ = function() {
        fmt::println() // must refer to imported fmt rather than the fmt below
    }
    let mutable fmt = new(T)
    _ = fmt.X
}

function issue8066() {
    const _ = (340282356779733661637539395458142568447 as float32)
    const _ = (340282356779733661637539395458142568448 /* ERROR "cannot convert" */ as float32)
}

// Check that a missing identifier doesn't lead to a spurious error cascade.
function issue8799a() {
    let (mutable x, mutable ok) = missing /* ERROR "undefined" */ ()
    _ = not ok
    _ = x
}

function issue8799b(mutable x: integer, mutable ok: boolean) {
    (x, ok) = missing /* ERROR "undefined" */ ()
    _ = not ok
    _ = x
}

function issue9182() {
    newtype Point = C /* ERROR "undefined" */ ::Point
    // no error for composite literal based on unknown type
    _ = Point { x: 1, y: 2 }
}

function f0() -> (mutable a: [integer]) { return }
function f1() -> (mutable a: [integer], mutable b: integer) { return }
function f2() -> (mutable a: [integer], mutable b: [integer]) { return }

function append_(_: [integer], _: [integer]...) {}

function issue9473(mutable a: [integer], mutable b: [integer]...) {
    // variadic builtin function
    _ = append(f0())
    _ = append(f0(), f0()...)
    _ = append(f1())
    _ = append(f2 /* ERRORx `cannot use .* in argument` */ ())
    _ = append(f2()... /* ERROR "cannot use ..." */ )
    _ = append(f0(), f1 /* ERROR "multiple-value f1" */ ())
    _ = append(f0(), f2 /* ERROR "multiple-value f2" */ ())
    _ = append(f0(), f1 /* ERROR "multiple-value f1" */ ()...)
    _ = append(f0(), f2 /* ERROR "multiple-value f2" */ ()...)

    // variadic user-defined function
    append_(f0())
    append_(f0(), f0()...)
    append_(f1())
    append_(f2 /* ERRORx `cannot use .* in argument` */ ())
    append_(f2()... /* ERROR "cannot use ..." */ )
    append_(f0(), f1 /* ERROR "multiple-value f1" */ ())
    append_(f0(), f2 /* ERROR "multiple-value f2" */ ())
    append_(f0(), f1 /* ERROR "multiple-value f1" */ ()...)
    append_(f0(), f2 /* ERROR "multiple-value f2" */ ()...)
}

// Check that embedding a non-interface type in an interface results in a good error message.
function issue10979() {
    interface _ {
        integer /* ERROR "non-interface type int" */
    }
    struct T {}
    interface _ {
        T /* ERROR "non-interface type T" */
    }
    interface _ {
        nosuchtype /* ERROR "undefined: nosuchtype" */
    }
    interface _ {
        fmt::Nosuchtype /* ERROR "undefined: fmt.Nosuchtype" */
    }
    interface _ {
        nosuchpkg /* ERROR "undefined: nosuchpkg" */ ::Nosuchtype
    }
    interface I /* ERROR "invalid recursive type" */ {
        I.m
        private function m()
    }
}

// issue11347
// These should not crash.
let (mutable a1, mutable b1, mutable c1 /* ERROR "cycle" */): b1 /* ERROR "b1 (package-level variable) is not a type" */ = 0 > 0<<""[""[c1]]>c1

let (mutable a2, mutable b2 /* ERROR "cycle" */) = 0 /* ERROR "assignment mismatch" */ /* ERROR "assignment mismatch" */ > 0<<""[b2]

let (mutable a3, mutable b3 /* ERROR "cycle" */) = ((1<<""[b3]) as integer /* ERROR "assignment mismatch" */ /* ERROR "assignment mismatch" */ )

// issue10260
// Check that error messages explain reason for interface assignment failures.
export interface I0 {}
export interface I1 { private function foo() }
export interface I2 { private function foo(x: integer) }
export struct T0 {}
export struct T1 {}
export struct T2 {}

function (&T1).foo() {}
function (&T2).foo(mutable x: integer) {}

function issue10260() {
    let mutable i0: I0
    let mutable i1: I1
    let mutable i2: I2
    let mutable t0: &T0
    let mutable t1: &T1
    let mutable t2: &T2

    let mutable x: I1
    x = T1 /* ERRORx `cannot use T1{} .* as I1 value in assignment: T1 does not implement I1 \(method foo has pointer receiver\)` */ {}
    _ = assert_as<T1>(x /* ERROR "impossible type assertion: x.(T1)\n\tT1 does not implement I1 (method foo has pointer receiver)" */ )

    T1 {}.foo /* ERROR "cannot call pointer method foo on T1" */ ()
    x.Foo /* ERROR "x.Foo undefined (type I1 has no field or method Foo, but does have method foo)" */ ()

    _ = assert_as<&T1>(i2 /* ERROR "impossible type assertion: i2.(*T1)\n\t*T1 does not implement I2 (wrong type for method foo)\n\t\thave foo()\n\t\twant foo(int)" */ )

    i1 = i0 /* ERRORx `cannot use i0 .* as I1 value in assignment: I0 does not implement I1 \(missing method foo\)` */
    i1 = t0 /* ERRORx `.* t0 .* as I1 .*: \*T0 does not implement I1 \(missing method foo\)` */
    i1 = i2 /* ERRORx `.* i2 .* as I1 .*: I2 does not implement I1 \(wrong type for method foo\)\n\t\thave foo\(int\)\n\t\twant foo\(\)` */
    i1 = t2 /* ERRORx `.* t2 .* as I1 .*: \*T2 does not implement I1 \(wrong type for method foo\)\n\t\thave foo\(int\)\n\t\twant foo\(\)` */
    i2 = i1 /* ERRORx `.* i1 .* as I2 .*: I1 does not implement I2 \(wrong type for method foo\)\n\t\thave foo\(\)\n\t\twant foo\(int\)` */
    i2 = t1 /* ERRORx `.* t1 .* as I2 .*: \*T1 does not implement I2 \(wrong type for method foo\)\n\t\thave foo\(\)\n\t\twant foo\(int\)` */

    _ = function() -> I1 { return i0 /* ERRORx `cannot use i0 .* as I1 value in return statement: I0 does not implement I1 \(missing method foo\)` */ }
    _ = function() -> I1 { return t0 /* ERRORx `.* t0 .* as I1 .*: \*T0 does not implement I1 \(missing method foo\)` */ }
    _ = function() -> I1 { return i2 /* ERRORx `.* i2 .* as I1 .*: I2 does not implement I1 \(wrong type for method foo\)\n\t\thave foo\(int\)\n\t\twant foo\(\)` */ }
    _ = function() -> I1 { return t2 /* ERRORx `.* t2 .* as I1 .*: \*T2 does not implement I1 \(wrong type for method foo\)\n\t\thave foo\(int\)\n\t\twant foo\(\)` */ }
    _ = function() -> I2 { return i1 /* ERRORx `.* i1 .* as I2 .*: I1 does not implement I2 \(wrong type for method foo\)\n\t\thave foo\(\)\n\t\twant foo\(int\)` */ }
    _ = function() -> I2 { return t1 /* ERRORx `.* t1 .* as I2 .*: \*T1 does not implement I2 \(wrong type for method foo\)\n\t\thave foo\(\)\n\t\twant foo\(int\)` */ }

    // a few more - less exhaustive now

    let mutable f = function(_: I1, _: I2) {}
    f(i0 /* ERROR "missing method foo" */ , i1 /* ERROR "wrong type for method foo" */ )

    _ = ([I1; 1]) { i0 /* ERRORx `cannot use i0 .* as I1 value in array or slice literal: I0 does not implement I1 \(missing method foo\)` */ }
    _ = ([I1; 1]) { i2 /* ERRORx `cannot use i2 .* as I1 value in array or slice literal: I2 does not implement I1 \(wrong type for method foo\)\n\t\thave foo\(int\)\n\t\twant foo\(\)` */ }
    _ = ([I1]) { i0 /* ERROR "missing method foo" */ }
    _ = ([I1]) { i2 /* ERROR "wrong type for method foo" */ }
    _ = ({integer: I1}) { 0: i0 /* ERROR "missing method foo" */ }
    _ = ({integer: I1}) { 0: i2 /* ERROR "wrong type for method foo" */ }

    Channel<I1>::new().send(i0 /* ERROR "missing method foo" */ )
    Channel<I1>::new().send(i2 /* ERROR "wrong type for method foo" */ )
}

// Check that constants representable as integers are in integer form
// before being used in operations that are only defined on integers.
function issue14229() {
    // from the issue
    const _ = ((-1 << 63) as int64) % 1e6

    // related
    const a: integer = 3
    const b = 4.0
    const _ = a / b
    const _ = a % b
    const _ = b / a
    const _ = b % a
}

// Check that in a n:1 variable declaration with type and initialization
// expression the type is distributed to all variables of the lhs before
// the initialization expression assignment is checked.
function issue15755() {
    // from issue
    let mutable i: any
    newtype b = boolean
    let (mutable x, mutable y): b = assert_as<b>(i)
    _ = x == y

    // related: we should see an error since the result of f1 is ([]int, int)
    let (mutable u, mutable v): [integer] = f1 /* ERROR "cannot use 2nd function result" */ ()
    _ = u
    _ = v
}

// Test that we don't get "declared and not used"
// errors in the context of invalid/C objects.
function issue20358() {
    let mutable F: C /* ERROR "undefined" */ ::F
    let mutable A: C /* ERROR "undefined" */ ::A
    let mutable S: C /* ERROR "undefined" */ ::S
    newtype T = C /* ERROR "undefined" */ ::T
    newtype P = C /* ERROR "undefined" */ ::P

    // these variables must be "used" even though
    // the LHS expressions/types below in which
    // context they are used are unknown/invalid
    let mutable f: integer
    let mutable a: integer
    let mutable s1: integer
    let mutable s2: integer
    let mutable s3: integer
    let mutable t: integer
    let mutable p: integer

    _ = F(f)
    _ = A[a]
    _ = S[s1..<s2].with_max_capacity(s3)
    _ = T { t }
    _ = P { f: p }
}

// Test that we don't declare lhs variables in short variable
// declarations before we type-check function literals on the
// rhs.
function issue24026() {
    let mutable f = function() -> integer { f(0) /* must refer to outer f */; return 0 }
    _ = f

    _ = function() {
        let mutable f = function() { _ = f() /* must refer to outer f */ }
        _ = f
    }

    // b and c must not be visible inside function literal
    let mutable a = 0
    let (mutable a, mutable b, mutable c) = function() -> (integer, integer, integer) {
        return (a, b /* ERROR "undefined" */ , c /* ERROR "undefined" */ )
    }()
    (_, _) = (b, c)
}

function f(_: integer) {} // for issue24026

// Test that we don't report a "missing return statement" error
// (due to incorrect context when type-checking interfaces).
function issue24140(mutable x: any) -> integer {
    when x is type {
        any => {
            return 0
        }
        _ => {
            panic(0)
        }
    }
}

// Test that we don't crash when the 'if' condition is missing.
function issue25438() {
    if { /* ERROR "missing condition" */ }
    { let mutable x = 0; if /* ERROR "missing condition" */ { _ = x } }
    if
    { /* ERROR "missing condition" */ }
}

// Test that we can embed alias type names in interfaces.
interface issue25301 {
    E
}

export interface E {
    private function m()
}

// Test case from issue.
// cmd/compile reports a cycle as well.
interface issue25301b /* ERROR "invalid recursive type" */ {
    private function m() -> interface { issue25301b }
}

interface issue25301c {
    notE // ERRORx "non-interface type (struct{}|notE)"
}

struct notE {}

// Test that method declarations don't introduce artificial cycles
// (issue #26124).
export const CC: TT = 1
export newtype TT = integer
export extern function (TT).MM() -> [TT; CC]

// Reduced test case from issue #26124.
const preloadLimit: LNumber = 128
export newtype LNumber = float
extern function (LNumber).assertFunction() -> &LFunction
export struct LFunction {
    export GFunction: LGFunction,
}
export newtype LGFunction = (&LState) -> unit
export struct LState {
    reg: &registry,
}
struct registry {
    alloc: &allocator,
}
struct allocator {
    _: [integer; (preloadLimit as integer)],
}

// Test that we don't crash when type-checking composite literals
// containing errors in the type.
let mutable issue27346 = ([[integer; n /* ERROR "undefined" */ ]]) {
    0: {},
}

let mutable issue22467 = ({integer: [... /* ERROR "invalid use of [...] array" */ ]integer}) { 0: {} }

// Test that invalid use of ... in parameter lists is recognized
// (issue #28281).
extern function issue28281a(_: integer, _: integer, _: [integer]...)
extern function issue28281b(mutable a: integer, mutable b: integer, mutable c: [integer]...)
extern function issue28281c(mutable a: integer, mutable b: integer, mutable c: [integer]... /* ERROR "can only use ... with final parameter" */)
extern function issue28281d([integer]... /* ERROR "can only use ... with final parameter" */, integer)
extern function issue28281e(mutable a: integer, mutable b: integer, mutable c: [integer]... /* ERROR "can only use ... with final parameter" */, mutable d: integer)
extern function issue28281f([integer]... /* ERROR "can only use ... with final parameter" */, [integer]..., integer)
extern function ([TT]... /* ERROR "invalid use of ..." */).f()
extern function issue28281g() -> [TT]... /* ERROR "invalid use of ..." */

// Issue #26234: Make various field/method lookup errors easier to read by matching cmd/compile's output
function issue26234a(mutable f: &syn::Prog) {
    // The error message below should refer to the actual package name (syntax)
    // not the local package name (syn).
    f.foo /* ERROR "f.foo undefined (type *syntax.Prog has no field or method foo)" */
}

export struct T {
    x: integer,
    export E1,
    export E2,
}

export struct E1 { f: integer, }
export struct E2 { f: integer, }

function issue26234b(mutable x: T) {
    _ = x.f /* ERROR "ambiguous selector x.f" */
}

function issue26234c() {
    T /* ERROR "operand for field selector x must be value of type T" */ .x()
}

function issue35895() {
    // T is defined in this package, don't qualify its name with the package name.
    let mutable _: T = 0 // ERROR "cannot use 0 (untyped int constant) as T"

    // There is only one package with name syntax imported, only use the (global) package name in error messages.
    let mutable _: &syn::Prog = 0 // ERROR "cannot use 0 (untyped int constant) as *syntax.Prog"

    // Because both t1 and t2 have the same global package name (template),
    // qualify packages with full path name in this case.
    let mutable _: t1::Template = t2 /* ERRORx `cannot use .* \(value of struct type .html/template.\.Template\) as .text/template.\.Template` */ ::Template {}
}

function issue42989(mutable s: uint) {
    let mutable m: {integer: string}
    m.remove(1 << s)
    m.remove(1. << s)
}
