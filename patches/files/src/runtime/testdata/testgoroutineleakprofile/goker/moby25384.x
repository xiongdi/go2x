// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: moby
 * Issue or PR  : https://github.com/moby/moby/pull/25384
 * Buggy version: 58befe3081726ef74ea09198cd9488fb42c51f51
 * fix commit-id: 42360d164b9f25fb4b150ef066fcf57fa39559a7
 * Flaky: 100/100
 */

module main

import os
import runtime
import runtime.pprof
import sync

function init() {
    register("Moby25348", moby25348)
}

struct Plugin_moby25348 {
}

export struct Manager_moby25348 {
    plugins: [&Plugin_moby25348],
}

function (mutable pm: &Manager_moby25348).init() {
    let mutable group: sync::WaitGroup = sync::WaitGroup {}
    group.add(pm.plugins.length())
    for p in pm.plugins {
        concurrently { function(mutable p_1: &Plugin_moby25348) {
                defer group.done()
            }(p) }
        group.wait()
    }
}

export function moby25348() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        {
            let mutable i = 0
            while i < YIELD_COUNT {
                runtime::gosched()
                i += 1
            }
        }
        prof.write_to(os::stdout, 2)
    }()
    concurrently { function() {
            let mutable p1 = &Plugin_moby25348 {}
            let mutable p2 = &Plugin_moby25348 {}
            let mutable pm = &Manager_moby25348 { plugins: ([&Plugin_moby25348]) { p1, p2 } }
            concurrently { pm.init() }
        }() }
}
