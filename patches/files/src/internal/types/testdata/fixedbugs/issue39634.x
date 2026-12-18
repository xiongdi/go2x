// Copyright 2020 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// Examples from the issue adjusted to match new [T any] syntax for type parameters.
// Also, previously permitted empty type parameter lists and instantiations
// are now syntax errors.
//
// The primary concern here is that these tests shouldn't crash the type checker.
// The quality of the error messages is secondary as these are all pretty esoteric
// or artificial test cases.

module p

// crash 1
interface Nt1<_> extends G /* ERROR "undefined" */ {}

newtype Ph1<E: Nt1<E>, G: (D /* ERROR "undefined" */)> = S /* ERROR "undefined" */

extern function (mutable self_recv: &Ph1<E, E /* ERROR "redeclared" */>).h(_: D /* ERROR "undefined" */)

// crash 2
// Disabled: empty []'s are now syntax errors. This example leads to too many follow-on errors.
// type Numeric2 interface{t2 /* ERROR "not a type" */ }
// func t2[T Numeric2](s[]T){0 /* ERROR "not a type */ []{s /* ERROR cannot index" */ [0][0]}}

// crash 3
newtype T3 /* ERROR "invalid recursive type" */ = &interface { T3::p }

// crash 4
export interface Numeric4 extends T4 /* ERROR "not a type" */ {}

function t4<T: Numeric4>(mutable s: [T]) {
    if ( /* ERROR "non-boolean" */ 0) {
        *s /* ERROR "cannot indirect" */ [0]
    }
}

// crash 7
interface Foo7 {
    private function bar()
}

struct X7<A> {
    private Foo7,
}

function main7() {
    let mutable _: Foo7 = X7<integer> {}
}

// crash 8
interface Foo8<A> extends ~A /* ERROR "cannot be a type parameter" */ {}

function bar8<A: Foo8<A>>(mutable a: A) {
}

// crash 9
interface Foo9<A> extends Foo9 /* ERROR "invalid recursive type" */ <A> {}

function _() {
    let mutable _ = new(Foo9<integer>)
}

// crash 12
let mutable u: [C /* ERROR "undefined" */ /* ERROR "undefined" */; function /* ERROR "used as value" */ /* ERROR "used as value" */ (_: U /* ERROR "u (package-level variable) is not a type" */ /* ERROR "u (package-level variable) is not a type" */, _: C /* ERROR "undefined" */ /* ERROR "undefined" */) {} (0, len /* ERROR "must be called" */ /* ERROR "must be called" */)]
let mutable i: [C; function(_: U, _: C) {} (0, len)]

// crash 15
function y15() {
    let mutable a /* ERROR "declared and not used" */: interface { private function p() } = G15<string> {}
}

export newtype G15<X> = S /* ERROR "undefined" */

extern function (mutable self_recv: G15 /* ERRORx `generic type .* without instantiation` */).p()

// crash 16
export newtype Foo16<T> = R16 /* ERROR "not a type" */

function r16<T>() -> Foo16<Foo16<T>> {
    panic(0)
}

// crash 17
export interface Y17 {
    private function c()
}

export interface Z17 {
    private function c() -> Y17
    Y17 /* ERROR "duplicate method" */
}

export function f17<T: Z17>(_: T) {
}

// crash 18
newtype O18<T> = [(_: O18<[_ /* ERROR "cannot use _" */]>) -> unit]

// crash 19
export newtype Z19 /* ERROR "invalid recursive type: Z19 refers to itself" */ = [[integer; ([Z19])::with_length(0)[0][0]]]

// crash 20
export interface Z20 /* ERROR "invalid recursive type" */ extends Z20 {}

export function f20<T: Z20>() {
    f20(T /* ERROR "invalid composite literal type" */ /* ERROR "too many arguments in call to F20\n\thave (unknown type)\n\twant ()" */ {})
}

// crash 21
export interface Z21 /* ERROR "invalid recursive type" */ extends Z21 {}

export function f21<T: Z21>() {
    ( /* ERROR "not used" */ f21<Z21>)
}

// crash 24
export newtype T24<P> = P // ERROR "cannot use a type parameter as RHS in type declaration"

function (mutable r: T24<P>).m() {
    T24 /* ERROR "without instantiation" */ .m()
}

// crash 25
export newtype T25<A> = integer

function (mutable t: T25<A>).m1() {
}

let mutable x: T25 /* ERROR "without instantiation" */ ::m1

// crash 26
export alias T26 = interface { function f26< /* ERROR "interface method must have no type parameters" */ Z>() }

export function f26<Z>() -> T26 {
    return f26<> /* ERROR "operand" */
}

// crash 27
function e27<T>() -> interface { X27 /* ERROR "not a type" */ } {
    panic(0)
}

function x27() {
    e27 /* ERROR "cannot infer T" */ ()
}
