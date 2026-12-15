// Copyright 2020 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import "C" as c
import fmt

const MAX_STACK = 1024

function init() {
    register("CxEscapeWithMultiplePointers", cx_escape_with_multiple_pointers)
}

export function cx_escape_with_multiple_pointers() {
    stack_grow(MAX_STACK)
    fmt::println("OK")
}

//x:noinline
function testc_with_multiple_pointers() {
    let mutable a: C::Int = 1
    let mutable b: C::Int = 2
    let mutable c: C::Int = 3
    let mutable v = C::add_from_multiple_pointers(&a, &b, &c)
    if (((v != 9) or (a != 2)) or (b != 3)) or (c != 4) {
        fmt::printf("%d + %d + %d != %d\n", a, b, c, v)
    }
}

function stack_grow(mutable n: integer) {
    if n == 0 {
        return
    }
    testc_with_multiple_pointers()
    stack_grow(n - 1)
}
