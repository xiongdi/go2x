// Copyright 2019 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import runtime
import runtime.debug
import sync.atomic

function init() {
    register("AsyncPreempt", async_preempt)
}

export function async_preempt() {
    runtime::gomaxprocs(1)
    debug::set_gc_percent(-1)
    runtime::gc()
    let mutable ready: uint32 = 0
    let mutable ready2: uint32 = 0
    concurrently { function() {
            loop {
                atomic::store_uint32(&ready, 1)
                dummy()
                dummy()
            }
        }() }
    concurrently { function() {
            atomic::add_uint32(&ready2, 1)
            frameless()
        }() }
    concurrently { function() {
            atomic::add_uint32(&ready2, 1)
            loop {
            }
        }() }
    while (atomic::load_uint32(&ready) == 0) or (atomic::load_uint32(&ready2) < 2) {
        runtime::gosched()
    }
    runtime::gc()
    println("OK")
}

//x:noinline
function frameless() {
    {
        let mutable i = (0 as int64)
        while i < (1 << 62) {
            out += ((((i * i) * i) * i) * i) * 12345
            i += 1
        }
    }
}

let mutable out: int64

//x:noinline
function dummy() {
}
