// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import errors
import os
import runtime
import runtime.pprof
import sync

function init() {
    register("Moby30408", moby30408)
}

export struct Manifest_moby30408 {
    export implements: [string],
}

export struct Plugin_moby30408 {
    activate_wait: &sync::Cond,
    activate_err: Error,
    export manifest: &Manifest_moby30408,
}

function (mutable p: &Plugin_moby30408).wait_active() -> Error {
    p.activate_wait.l.lock()
    while not p.activated() {
        p.activate_wait.wait()
    }
    p.activate_wait.l.unlock()
    return p.activate_err
}

function (mutable p: &Plugin_moby30408).activated() -> boolean {
    return p.manifest != nil
}

function test_active_moby30408(mutable p: &Plugin_moby30408) {
    let mutable done = Channel<struct {}>::new()
    concurrently { function() {
            p.wait_active()
            close(done)
        }() }
    done.receive()
}

export function moby30408() {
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
            let mutable p = &Plugin_moby30408 { activate_wait: sync::new_cond(&sync::Mutex {}) }
            p.activate_err = errors::new("some junk happened")
            test_active_moby30408(p)
        }() }
}
