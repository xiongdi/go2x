// Copyright 2026 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build goexperiment.runtimesecret

module main

import "C" as c
import fmt
import runtime.secret

function init() {
    register("SecretCx", secret_cx)
}

export function secret_cx() {
    secret::do(function() {
        let mutable r = C::c_add(1, 2)
        if r != 3 {
            panic(fmt::sprintf("got %d, want 3", r))
        }
    })
    fmt::println("OK")
}
