// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import fmt
import runtime

function init() {
    register("Crash", crash)
}

function test(mutable name: string) {
    defer function() {
        {
            let mutable x = recover()
            if x != nil {
                fmt::printf(" recovered")
            }
        }
        fmt::printf(" done\n")
    }()
    fmt::printf("%s:", name)
    let mutable s: &string = nil
    _ = *s
    fmt::print("SHOULD NOT BE HERE")
}

function test_in_new_thread(mutable name: string) {
    let mutable c = Channel<boolean>::new()
    concurrently { function() {
            runtime::lock_os_thread()
            test(name)
            c.send(true)
        }() }
    c.receive()
}

export function crash() {
    runtime::lock_os_thread()
    test("main")
    test_in_new_thread("new-thread")
    test_in_new_thread("second-new-thread")
    test("main-again")
}
