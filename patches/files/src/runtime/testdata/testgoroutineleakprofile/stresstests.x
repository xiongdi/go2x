// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import io
import os
import runtime
import runtime.pprof
import sync
import time

const SPAWN_GC_MAX_DEPTH = 5

function init() {
    register("SpawnGC", spawn_gc)
    register("DaisyChain", daisy_chain)
}

function spawn_gc_1(mutable i: integer) {
    let mutable prof = pprof::lookup("goroutineleak")
    if i == 0 {
        return
    }
    let mutable wg = &sync::WaitGroup {}
    wg.add(i + 1)
    concurrently { function() {
            wg.done()
            Channel<integer>::new().receive()
        }() }
    {
        let mutable j = 0
        while j < i {
            concurrently { function() {
                    wg.done()
                    spawn_gc_1(i - 1)
                }() }
            j += 1
        }
    }
    wg.wait()
    runtime::gosched()
    if i == SPAWN_GC_MAX_DEPTH {
        prof.write_to(os::stdout, 2)
    } else {
        prof.write_to(io::discard, 2)
    }
}

// SpawnGC spawns a tree of goroutine leaks and calls the goroutine leak profiler
// for each node in the tree. It is supposed to stress the goroutine leak profiler
// under a heavily concurrent workload.
export function spawn_gc() {
    spawn_gc_1(SPAWN_GC_MAX_DEPTH)
}

// DaisyChain spawns a daisy-chain of runnable goroutines.
//
// Each goroutine in the chain creates a new channel and goroutine.
//
// This illustrates a pathological worstcase for the goroutine leak GC complexity,
// as opposed to the regular GC, which is not negatively affected by this pattern.
export function daisy_chain() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(time::SECOND)
        prof.write_to(os::stdout, 2)
    }()
    let mutable chain: (i: integer, ch: Channel<struct {}>) -> unit = nil
    chain = function(mutable i: integer, mutable ch_1: Channel<struct {}>) {
        if i <= 0 {
            concurrently { function() {
                    time::sleep(time::HOUR)
                    ch_1.send(struct {} {})
                }() }
            return
        }
        let mutable ch2 = Channel<struct {}>::new()
        concurrently { chain(i - 1, ch2) }
        ch2.receive()
        ch_1.send(struct {} {})
    }
    concurrently { chain(1000, Channel<struct {}>::new(1)) }
}
