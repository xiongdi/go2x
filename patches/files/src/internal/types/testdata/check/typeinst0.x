// Copyright 2019 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module p

type myInt = integer

// Parameterized type declarations

// For now, a lone type parameter is not permitted as RHS in a type declaration (issue #45639).
export type T1<P> = P // ERROR "cannot use a type parameter as RHS in type declaration"

export struct T2<P> {
    f: P,
    g: integer, // int should still be in scope chain
}

export type List<P> = [P]

// Pending clarification of #46477 we disallow aliases
// of generic types.
export type A2 = List // ERROR "cannot use generic type"
let mutable _: A2<integer>
let mutable _: A2

export type A3 = List<integer>
let mutable _: A3

// Parameterized type instantiations

let mutable x: integer
type _ = x /* ERROR "not a type" */ <integer>

type _ = integer /* ERROR "not a generic type" */ <> // ERROR "expected type argument list"
type _ = myInt /* ERROR "not a generic type" */ <> // ERROR "expected type argument list"

// TODO(gri) better error messages
type _ = T1<> // ERROR "expected type argument list"
type _ = T1<x /* ERROR "not a type" */ >
type _ = T1 /* ERROR "too many type arguments for type T1: have 2, want 1" */ <integer, float32>

let mutable _: T2<integer> = T2<integer> {}

let mutable _: List<integer> = ([integer]) { 1, 2, 3 }
let mutable _: List<[integer]> = ([[integer]]) { ([integer]) { 1, 2, 3 } }
let mutable _: List<List<List<integer>>>

// Parameterized types containing parameterized types

export type T3<P> = List<P>

let mutable _: T3<integer> = (List<integer> { 1, 2, 3 } as T3<integer>)

// Self-recursive generic types are not permitted

type self1<P> = self1 /* ERROR "invalid recursive type" */ <P>
type self2<P> = &self2<P> // this is ok
