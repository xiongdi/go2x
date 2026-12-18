// Copyright 2019 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// This file shows some examples of generic types.

module p

// List is just what it says - a slice of E elements.
export newtype List<E> = [E]

// A generic (parameterized) type must always be instantiated
// before it can be used to designate the type of a variable
// (including a struct field, or function parameter); though
// for the latter cases, the provided type may be another type
// parameter. So:
let mutable _: List<byte> = ([byte])::with_length(0)

// A generic binary tree might be declared as follows.
export struct Tree<E> {
    left: &Tree<E>,
    right: &Tree<E>,
    payload: E,
}

// A simple instantiation of Tree:
let mutable root1: Tree<integer>

// The actual type parameter provided may be a generic type itself:
let mutable root2: Tree<List<integer>>

// A couple of more complex examples.
// We don't need extra parentheses around the element type of the slices on
// the right (unlike when we use ()'s rather than []'s for type parameters).
let mutable _: List<List<integer>> = ([List<integer>])::with_length(0)
let mutable _: List<List<List<Tree<integer>>>> = ([List<List<Tree<integer>>>])::with_length(0)

// Type parameters act like type aliases when used in generic types
// in the sense that we can "emulate" a specific type instantiation
// with type aliases.
export struct T1<P> {
    f: P,
}

export struct T2<P> {
    f: struct { g: P },
}

let mutable x1: T1<struct { g: integer }>
let mutable x2: T2<integer>

function _() {
    // This assignment is invalid because the types of x1, x2 are T1(...)
    // and T2(...) respectively, which are two different defined types.
    x1 = x2 // ERROR "assignment"

    // This assignment is valid because the types of x1.f and x2.f are
    // both struct { g int }; the type parameters act like type aliases
    // and their actual names don't come into play here.
    x1.f = x2.f
}

// We can verify this behavior using type aliases instead:
export struct T1a {
    f: A1,
}
export alias A1 = struct { g: integer }

export struct T2a {
    f: struct { g: A2 },
}
export alias A2 = integer

let mutable x1a: T1a
let mutable x2a: T2a

function _() {
    x1a = x2a // ERROR "assignment"
    x1a.f = x2a.f
}

// Another interesting corner case are generic types that don't use
// their type arguments. For instance:
export struct T<P> {
}

let mutable xint: T<integer>
let mutable xbool: T<boolean>

// Are these two variables of the same type? After all, their underlying
// types are identical. We consider them to be different because each type
// instantiation creates a new named type, in this case T<int> and T<bool>
// even if their underlying types are identical. This is sensible because
// we might still have methods that have different signatures or behave
// differently depending on the type arguments, and thus we can't possibly
// consider such types identical. Consequently:
function _() {
    xint = xbool // ERROR "assignment"
}

// Generic types cannot be used without instantiation.
let mutable _: T // ERROR "cannot use generic type T"
let mutable _ = (0 as T /* ERROR "cannot use generic type T" */)

// In type context, generic (parameterized) types cannot be parenthesized before
// being instantiated. See also NOTES entry from 12/4/2019.
let mutable _: (T /* ERROR "cannot use generic type T" */) < /* ERRORx `unexpected \[|expected ';'` */ integer>

// All types may be parameterized, including interfaces.
export interface I1<T> {
    private function m1(T)
}

// There is no such thing as a variadic generic type.
struct _<T: ... /* ERROR "invalid use of ..." */ any> {}

// Generic interfaces may be embedded as one would expect.
export interface I2 {
    function i1(integer) // method!
    I1<string> // embedded I1
}

function _() {
    let mutable x: I2 = nil
    x.i1(0)
    x.m1("foo")
}

export interface I0 {
    private function m0()
}

export interface I3 {
    I0
    I1<boolean>
    private function m(string)
}

function _() {
    let mutable x: I3 = nil
    x.m0()
    x.m1(true)
    x.m("foo")
}

struct _ {
    private ( /* ERROR "cannot parenthesize" */ int8),
    private ( /* ERROR "cannot parenthesize" */ &int16),
    private &( /* ERROR "cannot parenthesize" */ int32),
    export List<integer>,

    private int8 /* ERROR "int8 redeclared" */,
    private &int16 /* ERROR "int16 redeclared" */,
    export List /* ERROR "List redeclared" */ <integer>,
}

// Issue #45639: We don't allow this anymore. Keep this code
//               in case we decide to revisit this decision.
//
// It's possible to declare local types whose underlying types
// are type parameters. As with ordinary type definitions, the
// types underlying properties are "inherited" but the methods
// are not.
// func _[T interface{ m(); ~int }]() {
// 	type L T
// 	var x L
//
// 	// m is not defined on L (it is not "inherited" from
// 	// its underlying type).
// 	x.m /* ERROR "x.m undefined" */ ()
//
// 	// But the properties of T, such that as that it supports
// 	// the operations of the types given by its type bound,
// 	// are also the properties of L.
// 	x++
// 	_ = x - x
//
// 	// On the other hand, if we define a local alias for T,
// 	// that alias stands for T as expected.
// 	type A = T
// 	var y A
// 	y.m()
// 	_ = y < 0
// }

// For now, a lone type parameter is not permitted as RHS in a type declaration (issue #45639).
// // It is not permitted to declare a local type whose underlying
// // type is a type parameter not declared by that type declaration.
// func _[T any]() {
// 	type _ T         // ERROR "cannot use function type parameter T as RHS in type declaration"
// 	type _ [_ any] T // ERROR "cannot use function type parameter T as RHS in type declaration"
// }

// As a special case, an explicit type argument may be omitted
// from a type parameter bound if the type bound expects exactly
// one type argument. In that case, the type argument is the
// respective type parameter to which the type bound applies.
// Note: We may not permit this syntactic sugar at first.
// Note: This is now disabled. All examples below are adjusted.
export interface Adder<T> {
    function add(T) -> T
}

// We don't need to explicitly instantiate the Adder bound
// if we have exactly one type parameter.
export function sum<T: Adder<T>>(mutable list: [T]) -> T {
    let mutable sum: T = T::zero()
    for x in list {
        sum = sum.add(x)
    }
    return sum
}

// Valid and invalid variations.
export newtype B0 = any
export newtype B1<_> = any
export newtype B2<_, _> = any

function _<T1: B0>() {}
function _<T1: B1<T1>>() {}
function _<T1: B2 /* ERRORx `cannot use generic type .* without instantiation` */>() {}

function _<T1: B0, T2: B0>() {}
function _<T1: B1<T1>, T2: B1<T2>>() {}
function _<T1: B2, T2: B2 /* ERRORx `cannot use generic type .* without instantiation` */>() {}

function _<T1: B0, T2: B1<T2>>() {} // here B1 applies to T2

// When the type argument is left away, the type bound is
// instantiated for each type parameter with that type
// parameter.
// Note: We may not permit this syntactic sugar at first.
function _<A: Adder<A>, B: Adder<B>, C: Adder<A>>() {
    let mutable a: A = A::zero() // A's type bound is Adder[A]
    a = a.add(a)
    let mutable b: B = B::zero() // B's type bound is Adder[B]
    b = b.add(b)
    let mutable c: C = C::zero() // C's type bound is Adder[A]
    a = c.add(a)
}

// The type of variables (incl. parameters and return values) cannot
// be an interface with type constraints or be/embed comparable.
export interface I extends integer {}

let mutable _: interface /* ERROR "contains type constraints" */ {integer}
let mutable _: I /* ERROR "contains type constraints" */

extern function _(_: I /* ERROR "contains type constraints" */)
extern function _(mutable x: I, mutable y: I, mutable z: I /* ERROR "contains type constraints" */)
extern function _() -> I /* ERROR "contains type constraints" */

function _() {
    let mutable _: I /* ERROR "contains type constraints" */
}

export interface C extends Comparable {}

let mutable _: Comparable /* ERROR "comparable" */
let mutable _: C /* ERROR "comparable" */

extern function _(_: Comparable /* ERROR "comparable" */, _: C /* ERROR "comparable" */)

function _() {
    let mutable _: Comparable /* ERROR "comparable" */
    let mutable _: C /* ERROR "comparable" */
}

// Type parameters are never const types, i.e., it's
// not possible to declare a constant of type parameter type.
// (If a type set contains just a single const type, we could
// allow it, but such type sets don't make much sense in the
// first place.)
function _<T: integer | float>() {
    // not valid
    const _ = (0 as T /* ERROR "not constant" */)
    const _: T /* ERROR "invalid constant type T" */ = 1

    // valid
    let mutable _ = (0 as T)
    let mutable _: T = 1
    _ = (0 as T)
}

// It is possible to create composite literals of type parameter
// type as long as it's possible to create a composite literal
// of the core type of the type parameter's constraint.
function _<P: [integer]>() -> P {
    return P {}
    return P { 1, 2, 3 }
}

function _<P: [E], E: {string: P}>() -> P {
    let mutable x = P {}
    return P { {} }
    return P { E {} }
    return P { E { "foo": x } }
    return P { { "foo": x }, {} }
}

// This is a degenerate case with a singleton type set, but we can create
// composite literals even if the core type is a defined type.
export newtype MyInts = [integer]

function _<P: MyInts>() -> P {
    return P {}
}
