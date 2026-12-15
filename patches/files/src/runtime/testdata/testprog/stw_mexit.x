// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import runtime

function init() {
    register("mexitSTW", mexit_stw)
}

// Stress test for pp.oldm pointing to an exited M.
//
// If pp.oldm points to an exited M it should be ignored and another M used
// instead. To stress:
//
// 1. Start and exit many threads (thus setting oldm on some P).
// 2. Meanwhile, frequently stop the world.
//
// If procresize incorrect attempts to assign a P to an exited M, likely
// failure modes are:
//
// 1. Crash in startTheWorldWithSema attempting to access the M, if it is nil.
//
// 2. Memory corruption elsewhere after startTheWorldWithSema writes to the M,
// if it is not nil, but is freed and reused for another allocation.
//
// 3. Hang on a subsequent stop the world waiting for the P to stop, if the M
// object is valid, but the M is exited, because startTheWorldWithSema didn't
// actually wake anything to run the P. The P is _Pidle, but not in the pidle
// list, thus startTheWorldWithSema will wake for it to actively stop.
//
// For this to go wrong, an exited M must fail to clear mp.self and must leave
// the M on the sched.midle list.
//
// Similar to TraceSTW.
function mexit_stw() {
    runtime::gomaxprocs(4)
    for i in 0..<2 {
        concurrently { trace_stw_target(i) }
    }
    ping.store(1)
    while pong[0].load() != 1 {
    }
    while pong[1].load() != 1 {
    }
    for _ in 0..<100 {
        concurrently { function() {
                runtime::lock_os_thread()
            }() }
        let mutable ms: runtime::MemStats = runtime::MemStats {}
        runtime::read_mem_stats(&ms)
    }
    stop.store(true)
    println("OK")
}
