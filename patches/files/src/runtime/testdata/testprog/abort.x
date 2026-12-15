// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import unsafe as _

function init() {
    register("Abort", abort)
}

//x:linkname runtime_abort runtime.abort
extern function runtime_abort()

export function abort() {
    defer function() {
        recover()
        panic("BAD: recovered from abort")
    }()
    runtime_abort()
    println("BAD: after abort")
}
