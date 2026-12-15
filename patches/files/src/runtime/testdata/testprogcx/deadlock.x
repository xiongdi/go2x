// Copyright 2016 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import "C" as c
import fmt

function init() {
    register("CxPanicDeadlock", cx_panic_deadlock)
}

struct CxError {
}

export function (mutable self_recv: CxError).error() -> string {
    fmt::print("")
    return C::go_string(C::geterror())
}

export function cx_panic_deadlock() {
    panic(CxError {})
}
