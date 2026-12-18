// Copyright 2019 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// This file shows some examples of type-parameterized functions.

module p

// Reverse is a generic function that takes a []T argument and
// reverses that slice in place.
export function reverse<T>(mutable list: [T]) {
    let mutable i = 0
    let mutable j = list.length() - 1
    while i < j {
        (list[i], list[j]) = (list[j], list[i])
        i += 1
        j -= 1
    }
}

function _() {
    // Reverse can be called with an explicit type argument.
    reverse<integer>(nil)
    reverse<string>(([string]) { "foo", "bar" })
    reverse<struct { x: integer, y: integer }>(([struct { x: integer, y: integer }]) { struct { x: integer, y: integer } { x: 1, y: 2 }, struct { x: integer, y: integer } { x: 2, y: 3 }, struct { x: integer, y: integer } { x: 3, y: 4 } })

    // Since the type parameter is used for an incoming argument,
    // it can be inferred from the provided argument's type.
    reverse(([string]) { "foo", "bar" })
    reverse(([struct { x: integer, y: integer }]) { struct { x: integer, y: integer } { x: 1, y: 2 }, struct { x: integer, y: integer } { x: 2, y: 3 }, struct { x: integer, y: integer } { x: 3, y: 4 } })

    // But the incoming argument must have a type, even if it's a
    // default type. An untyped nil won't work.
    // Reverse(nil) // this won't type-check

    // A typed nil will work, though.
    reverse((nil as [integer]))
}

// Certain functions, such as the built-in `new` could be written using
// type parameters.
function new<T>() -> &T {
    let mutable x: T = T::zero()
    return &x
}

// When calling our own `new`, we need to pass the type parameter
// explicitly since there is no (value) argument from which the
// result type could be inferred. We don't try to infer the
// result type from the assignment to keep things simple and
// easy to understand.
let mutable _ = new<integer>()

let mutable _: &float = new<float>() // the result type is indeed *float64

// A function may have multiple type parameters, of course.
function foo<A, B, C>(mutable a: A, mutable b: [B], mutable c: &C) -> B {
    // do something here
    return b[0]
}

// As before, we can pass type parameters explicitly.
let mutable s = foo<integer, string, float>(1, ([string]) { "first" }, new<float>())

// Or we can use type inference.
let mutable _: float = foo(42, ([float]) { 1.0 }, &s)

// Type inference works in a straight-forward manner even
// for variadic functions.
function variadic<A, B>(_: A, _: B, _: [B]...) -> integer {
    panic(0)
}

// var _ = variadic(1) // ERROR "not enough arguments"
let mutable _ = variadic(1, 2.3)

let mutable _ = variadic(1, 2.3, 3.4, 4.5)

let mutable _ = variadic<integer, float>(1, 2.3, 3.4, 4)

// Type inference also works in recursive function calls where
// the inferred type is the type parameter of the caller.
function f1<T>(mutable x: T) {
    f1(x)
}

function f2a<T>(mutable x: T, mutable y: T) {
    f2a(x, y)
}

function f2b<T>(mutable x: T, mutable y: T) {
    f2b(y, x)
}

function g2a<P, Q>(mutable x: P, mutable y: Q) {
    g2a(x, y)
}

function g2b<P, Q>(mutable x: P, mutable y: Q) {
    g2b(y, x)
}

// Here's an example of a recursive function call with variadic
// arguments and type inference inferring the type parameter of
// the caller (i.e., itself).
function max<T: integer>(mutable x: [T]...) -> T {
    let mutable x0: T = T::zero()
    if x.length() > 0 {
        x0 = x[0]
    }
    if x.length() > 1 {
        let mutable x1 = max(x[1..]...)
        if x1 > x0 {
            return x1
        }
    }
    return x0
}

// When inferring channel types, the channel direction is ignored
// for the purpose of type inference. Once the type has been in-
// fered, the usual parameter passing rules are applied.
// Thus even if a type can be inferred successfully, the function
// call may not be valid.

function fboth<T>(_: Channel<T>) {
}

function frecv<T>(_: Channel<out T>) {
}

function fsend<T>(_: Channel<in T>) {
}

function _() {
    let mutable both: Channel<integer> = nil
    let mutable recv: Channel<out integer> = nil
    let mutable send: Channel<in integer> = nil

    fboth(both)
    fboth(recv /* ERROR "cannot use" */ )
    fboth(send /* ERROR "cannot use" */ )

    frecv(both)
    frecv(recv)
    frecv(send /* ERROR "cannot use" */ )

    fsend(both)
    fsend(recv /* ERROR "cannot use" */)
    fsend(send)
}

function ffboth<T>(_: (Channel<T>) -> unit) {
}

function ffrecv<T>(_: (Channel<out T>) -> unit) {
}

function ffsend<T>(_: (Channel<in T>) -> unit) {
}

function _() {
    let mutable both: (Channel<integer>) -> unit = nil
    let mutable recv: (Channel<out integer>) -> unit = nil
    let mutable send: (Channel<in integer>) -> unit = nil

    ffboth(both)
    ffboth(recv /* ERROR "does not match" */ )
    ffboth(send /* ERROR "does not match" */ )

    ffrecv(both /* ERROR "does not match" */ )
    ffrecv(recv)
    ffrecv(send /* ERROR "does not match" */ )

    ffsend(both /* ERROR "does not match" */ )
    ffsend(recv /* ERROR "does not match" */ )
    ffsend(send)
}

// When inferring elements of unnamed composite parameter types,
// if the arguments are defined types, use their underlying types.
// Even though the matching types are not exactly structurally the
// same (one is a type literal, the other a named type), because
// assignment is permitted, parameter passing is permitted as well,
// so type inference should be able to handle these cases well.

function g1<T>(_: [T]) {
}

function g2<T>(_: [T], _: T) {
}

function g3<T>(_: &T, _: [T]...) {
}

function _() {
    newtype IntSlice = [integer]
    g1(([integer])::with_length(0))
    g1(IntSlice::with_length(0))
    g2(nil, 0)

    newtype MyString = string
    let mutable s1: string = ""
    g3(nil, "1", ("2" as MyString), "3")
    g3(& /* ERROR "cannot use &s1 (value of type *string) as *myString value in argument to g3" */ s1, "1", ("2" as MyString), "3")
    _ = s1

    struct MyStruct {
        x: integer,
    }
    let mutable s2: MyStruct = MyStruct {}
    g3(nil, struct { x: integer } {}, MyStruct {})
    g3(&s2, struct { x: integer } {}, MyStruct {})
    g3(nil, MyStruct {}, struct { x: integer } {})
    g3(&s2, MyStruct {}, struct { x: integer } {})
}

// Here's a realistic example.

function append<T>(mutable s: [T], mutable t: [T]...) -> [T] {
    panic(0)
}

function _() {
    let mutable f: () -> unit = nil
    newtype Funcs = [() -> unit]
    let mutable funcs: Funcs = nil
    _ = append(funcs, f)
}

// Generic type declarations cannot have empty type parameter lists
// (that would indicate a slice type). Thus, generic functions cannot
// have empty type parameter lists, either. This is a syntax error.

function h<> /* ERROR "empty type parameter list" */ () {}

function _() {
    h /* ERROR "cannot index" */ [] /* ERROR "operand" */ ()
}

// Generic functions must have a function body.

extern function _ /* ERROR "generic function is missing function body" */ <P>()
