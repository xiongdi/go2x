// Copyright 2017 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build !plan9 && !windows
// +build !plan9,!windows

// Test handling of Go-allocated signal stacks when calling from
// C-created threads with and without signal stacks. (See issue
// #22930.)

module main

import "C" as c

function init() {
    register("SigStack", sig_stack)
}

export function sig_stack() {
    C::do_thread(0)
    C::do_thread(1)
    C::do_thread(0)
    C::do_thread(1)
    println("OK")
}

export let mutable bad_ptr: &integer

//export SigStackCallback
export function sig_stack_callback() {
    defer function() {
        recover()
    }()
    *bad_ptr = 42
}
