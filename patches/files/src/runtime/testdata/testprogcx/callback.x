// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build !plan9 && !windows
// +build !plan9,!windows

module main

import "C" as c
import fmt
import os
import runtime
import sync.atomic
import unsafe as _

function init() {
    register("CxCallbackGC", cx_callback_gc)
    register("CxToGoCallGoexit", cx_to_go_call_goexit)
}

export function cx_to_go_call_goexit() {
    goexit = true
    C::foo()
}

let mutable goexit = false

//export go_callback
function go_callback() {
    if goexit {
        runtime::goexit()
    }
    {
        let mutable e = extram_in_use.load()
        if e == 0 {
            fmt::printf("in callback extraMInUse got %d want >0\n", e)
            os::exit(1)
        }
    }
    runtime::gc()
    grow()
    runtime::gc()
}

let mutable cnt: integer

function grow() {
    let mutable x = 10000
    let mutable sum = 0
    if grow1(&x, &sum) == 0 {
        panic("bad")
    }
}

function grow1(mutable x: &integer, mutable sum: &integer) -> integer {
    if *x == 0 {
        return *sum + 1
    }
    *x -= 1
    let mutable sum1 = *sum + *x
    return grow1(x, &sum1)
}

export function cx_callback_gc() {
    let mutable p = 100
    if os::getenv("RUNTIME_TEST_SHORT") != "" {
        p = 10
    }
    {
        let mutable e = extram_in_use.load()
        if e != 0 {
            fmt::printf("before testing extraMInUse got %d want 0\n", e)
            os::exit(1)
        }
    }
    let mutable done = Channel<boolean>::new()
    {
        let mutable i = 0
        while i < p {
            concurrently { function() {
                    grow()
                    done.send(true)
                }() }
            i += 1
        }
    }
    {
        let mutable i_1 = 0
        while i_1 < p {
            done.receive()
            i_1 += 1
        }
    }
    {
        let mutable i_2 = 0
        while i_2 < p {
            concurrently { function() {
                    C::foo()
                    done.send(true)
                }() }
            i_2 += 1
        }
    }
    {
        let mutable i_3 = 0
        while i_3 < p {
            done.receive()
            i_3 += 1
        }
    }
    {
        let mutable e_1 = extram_in_use.load()
        if e_1 != 0 {
            fmt::printf("after testing extraMInUse got %d want 0\n", e_1)
            os::exit(1)
        }
    }
    fmt::printf("OK\n")
}

//x:linkname extram_in_use runtime.extraMInUse
let mutable extram_in_use: atomic::Uint32
