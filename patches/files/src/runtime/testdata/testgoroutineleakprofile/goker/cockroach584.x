// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import os
import runtime
import runtime.pprof
import sync

function init() {
    register("Cockroach584", cockroach584)
}

struct Gossip_cockroach584 {
    mu: sync::Mutex,
    closed: boolean,
}

function (mutable g: &Gossip_cockroach584).bootstrap() {
    loop {
        g.mu.lock()
        if g.closed {
            break
        }
        g.mu.unlock()
    }
}

function (mutable g: &Gossip_cockroach584).manage() {
    loop {
        g.mu.lock()
        if g.closed {
            break
        }
        g.mu.unlock()
    }
}

export function cockroach584() {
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
    let mutable g = &Gossip_cockroach584 { closed: true }
    concurrently { function() {
            g.bootstrap()
            g.manage()
        }() }
}
