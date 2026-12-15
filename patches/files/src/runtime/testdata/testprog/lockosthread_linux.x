// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import internal.syscall.unix
import runtime

function init() {
    register("LockOSThreadVgetrandom", lock_os_thread_vgetrandom)
}

let sink_int = 1

export function lock_os_thread_vgetrandom() {
    const PARALLELISM = 100
    let mutable ch_1 = Channel<struct {}>::new(PARALLELISM)
    for _ in 0..<100 {
        ch_1.send(struct {} {})
    }
    const ITERATIONS = 1000
    for _ in ITERATIONS {
        ch_1.receive()
        concurrently { function() {
                defer function() {
                    ch_1.send(struct {} {})
                }()
                runtime::lock_os_thread()
                let mutable b = ([byte])::with_length(1)
                let (_, mutable err) = unix::get_random(b, 0)
                if err != nil {
                    panic(err)
                }
                let mutable i = 0
                for _ in 0..<(10 * 1000) * 1000 {
                    i += sink_int
                }
            }() }
    }
    for _ in PARALLELISM {
        ch_1.receive()
    }
    println("OK")
}
