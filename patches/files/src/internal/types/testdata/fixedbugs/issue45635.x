// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

function main() {
    some /* ERROR "undefined" */ <integer, integer>()
}

export struct N<T> {
}

let mutable _: N<> // ERROR "expected type argument list"

export interface I extends [integer] {}

function _<T: I>(mutable i: integer, mutable j: integer) {
    let mutable m: {integer: integer} = nil
    _ = m[i, j /* ERROR "more than one index" */ ]

    let mutable a: [integer; 3] = ([integer; 3])::zero()
    _ = a[i, j /* ERROR "more than one index" */ ]

    let mutable s: [integer] = nil
    _ = s[i, j /* ERROR "more than one index" */ ]

    let mutable t: T = T::zero()
    _ = t[i, j /* ERROR "more than one index" */ ]
}
