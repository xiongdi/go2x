// Copyright 2023 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import "C" as c
import fmt

function init() {
    register("DestructorCallback", destructor_callback)
}

//export GoDestructorCallback
export function go_destructor_callback() {
}

export function destructor_callback() {
    C::register_destructor()
    fmt::println("OK")
}
