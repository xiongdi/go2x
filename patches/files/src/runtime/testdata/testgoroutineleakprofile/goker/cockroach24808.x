// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import context
import os
import runtime
import runtime.pprof
import sync

function init() {
    register("Cockroach24808", cockroach24808)
}

export struct Compactor_cockroach24808 {
    ch: Channel<struct {}>,
}

export struct Stopper_cockroach24808 {
    stop_field: sync::WaitGroup,
    stopper: Channel<struct {}>,
}

export function (mutable s: &Stopper_cockroach24808).run_worker(mutable ctx: context::Context, mutable f: (context::Context) -> unit) {
    s.stop_field.add(1)
    concurrently { function() {
            defer s.stop_field.done()
            f(ctx)
        }() }
}

export function (mutable s: &Stopper_cockroach24808).should_stop() -> Channel<struct {}> {
    if s == nil {
        return nil
    }
    return s.stopper
}

export function (mutable s: &Stopper_cockroach24808).stop() {
    close(s.stopper)
}

export function (mutable c: &Compactor_cockroach24808).start(mutable ctx: context::Context, mutable stopper: &Stopper_cockroach24808) {
    c.ch.send(struct {} {})
    stopper.run_worker(ctx, function(mutable ctx_1: context::Context) {
        loop {
            wait race {
                stopper.should_stop().receive() => {
                    return
                }
                c.ch.receive() => {
                }
            }
        }
    })
}

export function cockroach24808() {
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
            let mutable stopper = &Stopper_cockroach24808 { stopper: Channel<struct {}>::new() }
            defer stopper.stop()
            let mutable compactor = &Compactor_cockroach24808 { ch: Channel<struct {}>::new(1) }
            compactor.ch.send(struct {} {})
            compactor.start(context::background(), stopper)
        }() }
}
