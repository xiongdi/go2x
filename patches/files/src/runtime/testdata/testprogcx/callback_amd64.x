// Copyright 2026 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import "C" as c
import runtime.testdata.testprogcx.goasm

function init() {
    register("CxCallbackX15", cx_callbackx15)
}

//export go_callback_amd64
function go_callback_amd64() {
    let mutable v = goasm::readx15()
    if v != 0 {
        println("X15 =", v)
        panic("non-zero X15")
    }
}

export function cx_callbackx15() {
    C::call_go_callback_amd64()
    println("OK")
}
