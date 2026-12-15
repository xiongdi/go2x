// Copyright 2023 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import "C" as c
import fmt

function init() {
    register("CxNoCallback", cx_no_callback)
}

//export CallbackToGo
export function callback_to_go() {
}

export function cx_no_callback() {
    C::runc_should_not_callback()
    fmt::println("OK")
}
