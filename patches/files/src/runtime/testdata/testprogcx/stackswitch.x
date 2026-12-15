// Copyright 2023 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build unix && !android && !openbsd

module main

import "C" as c
import fmt
import runtime.debug

function init() {
    register("StackSwitchCallback", stack_switch_callback)
}

//export stackSwitchCallback
function stack_switch_callback_1() {
    let mutable gogc = debug::set_gc_percent(100)
    debug::set_gc_percent(gogc)
}

// Regression test for https://go.dev/issue/62440. It should be possible for C
// threads to call into Go from different stacks without crashing due to g0
// stack bounds checks.
//
// N.B. This is only OK for threads created in C. Threads with Go frames up the
// stack must not change the stack out from under us.
export function stack_switch_callback() {
    C::call_stack_switch_callback_from_thread()
    fmt::printf("OK\n")
}
