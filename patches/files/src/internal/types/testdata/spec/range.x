// Copyright 2023 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module p

export newtype MyInt = int32
export alias MyBool = boolean // TODO(gri) remove alias declaration - see go.dev/issues/71131, go.dev/issues/71164
export newtype MyString = string
export newtype MyFunc1 = ((integer) -> boolean) -> unit
export newtype MyFunc2 = (integer) -> boolean
export newtype MyFunc3 = (MyFunc2) -> unit

export struct T {
}

export function (mutable self_recv: &T).pm() {
}

export function (mutable self_recv: T).m() {
}

function f1() {
}

function f2(_: () -> unit) {
}

function f4(_: (integer) -> boolean) {
}

function f5(_: (integer, string) -> boolean) {
}

function f7(_: (integer) -> MyBool) {
}

function f8(_: (MyInt, MyString) -> MyBool) {
}

function test() {
    // TODO: Would be nice to test 'for range T.M' and 'for range (*T).PM' directly,
    // but there is no gofmt-friendly way to write the error pattern in the right place.
    let mutable m1 = T.m
    for _ in m1 /* ERROR "cannot range over m1 (variable of type func(T)): func must be func(yield func(...) bool): argument is not func" */ {
    }
    let mutable m2 = (*T).pm
    for _ in m2 /* ERROR "cannot range over m2 (variable of type func(*T)): func must be func(yield func(...) bool): argument is not func" */ {
    }
    for _ in f1 /* ERROR "cannot range over f1 (value of type func()): func must be func(yield func(...) bool): wrong argument count" */ {
    }
    for _ in f2 /* ERROR "cannot range over f2 (value of type func(func())): func must be func(yield func(...) bool): yield func does not return bool" */ {
    }
    for _ in f4 {
    }
    for _ in f4 {
    }
    for (_, _) in f5 {
    }
    for _ in f7 {
    }
    for (_, _) in f8 {
    }
    for _ in 0..<1 {
    }
    for _ in 0..<(1 as uint8) {
    }
    for _ in 0..<(1 as int64) {
    }
    for _ in 0..<(1 as MyInt) {
    }
    for _ in 0..<'x' {
    }
    for _ in 0..<1.0 /* ERROR "cannot range over 1.0 (untyped float constant 1)" */ {
    }
    for _ in (nil as MyFunc1) {
    }
    for _ in (nil as MyFunc3) {
    }
    for _ in (nil as ((MyFunc2) -> unit)) {
    }

    let mutable i: integer = 0
    let mutable s: string = ""
    let mutable mi: MyInt = 0
    let mutable ms: MyString = ""
    for i in f4 {
        _ = i
    }
    for i in f4 {
        _ = i
    }
    for (i, s) in f5 {
        (_, _) = (i, s)
    }
    for (i, s) in f5 {
        (_, _) = (i, s)
    }
    for (i, _) in f5 {
        _ = i
    }
    for (i, _) in f5 {
        _ = i
    }
    for i in f7 {
        _ = i
    }
    for i in f7 {
        _ = i
    }
    for (mi, _) in f8 {
        _ = mi
    }
    for (mi, _) in f8 {
        _ = mi
    }
    for (mi, ms) in f8 {
        (_, _) = (mi, ms)
    }
    for (i /* ERROR "cannot use i (value of int32 type MyInt) as int value in assignment" */, s /* ERROR "cannot use s (value of string type MyString) as string value in assignment" */) in f8 {
        (_, _) = (mi, ms)
    }
    for (mi, ms) in f8 {
        (i, s) = (mi /* ERROR "cannot use mi (variable of int32 type MyInt) as int value in multiple assignment" */, ms /* ERROR "cannot use ms (variable of string type MyString) as string value in multiple assignment" */)
    }
    for (mi, ms) in f8 {
        (_, _) = (mi, ms)
    }

    for i in 0..<10 {
        _ = i
    }
    for i in 0..<10 {
        _ = i
    }
    for (i, j /* ERROR "range over 10 (untyped int constant) permits only one iteration variable" */) in 0..<10 {
        (_, _) = (i, j)
    }
    for mi in 0..<(10 as MyInt) {
        _ = mi
    }
    for mi in 0..<(10 as MyInt) {
        _ = mi
    }
}

function _<T>(mutable x: T) {
    for _ in x /* ERROR "cannot range over x (variable of type T constrained by any): no specific type" */ {
    }
}

function _<T: interface { integer; string }>(mutable x: T) {
    for _ in x /* ERROR "cannot range over x (variable of type T constrained by interface{int; string} with empty type set): no specific type" */ {
    }
}

function _<T: integer | string>(mutable x: T) {
    for _ in x /* ERROR "cannot range over x (variable of type T constrained by int | string): int and string have different underlying types" */ {
    }
}

function _<T: integer | int64>(mutable x: T) {
    for _ in x /* ERROR "cannot range over x (variable of type T constrained by int | int64): int and int64 have different underlying types" */ {
    }
}

function _<T: integer>(mutable x: T) {
    for _ in x { // ok
    }
}

function _<T>(mutable x: ((T) -> boolean) -> unit) {
    for _ in x { // ok
    }
}

function _<T: ((integer) -> boolean) -> unit>(mutable x: T) {
    for _ in x { // ok
    }
}

function _<T: () -> boolean | (integer) -> boolean>() {
    for _ in function /* ERROR "func must be func(yield func(...) bool): in yield type, func() bool and func(int) bool have different underlying types" */ (_: T) {} {
    }
}

// go.dev/issue/65236

function seq0(_: () -> boolean) {
}

function seq1(_: (integer) -> boolean) {
}

function seq2(_: (integer, integer) -> boolean) {
}

function _() {
    for _ in seq0 {
    }
    for _ /* ERROR "range over seq0 (value of type func(func() bool)) permits no iteration variables" */ in seq0 {
    }

    for _ in seq1 {
    }
    for _ in seq1 {
    }
    for (_, _ /* ERROR "range over seq1 (value of type func(func(int) bool)) permits only one iteration variable" */) in seq1 {
    }

    for _ in seq2 {
    }
    for _ in seq2 {
    }
    for (_, _) in seq2 {
    }
    // Note: go/types reports a parser error in this case, hence the different error messages.
    for (_, _, _ /* ERRORx "(range clause permits at most two iteration variables|expected at most 2 expressions)" */) in seq2 {
    }
}
