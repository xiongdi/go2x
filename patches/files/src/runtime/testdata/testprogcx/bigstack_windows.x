// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import "C" as c

function init() {
    register("BigStack", big_stack)
}

export function big_stack() {
    C::big_stack((C::call_go_big_stack1 as (&C::Callback)))
}

//export goBigStack1
function go_big_stack1(mutable x: &C::Char) {
    println("OK")
}
