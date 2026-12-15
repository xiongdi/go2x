// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build !plan9 && !windows

module main

import "C" as c
import os
import runtime
import runtime.metrics
import sync.atomic

function init() {
    register("NotInGoMetricCxCall", not_in_go_metric_cx_call)
    register("NotInGoMetricCxCallback", not_in_go_metric_cx_callback)
    register("NotInGoMetricCxCallAndCallback", not_in_go_metric_cx_call_and_callback)
}

// NotInGoMetric just double-checks that N goroutines in cx count as the metric reading N.
export function not_in_go_metric_cx_call() {
    const N = 10
    for _ in N {
        concurrently { function() {
                C::spin_forever()
            }() }
    }
    while C::spinning() < N {
    }
    let mutable s = ([metrics::Sample]) { metrics::Sample { name: "/sched/goroutines/not-in-go:goroutines" } }
    let mutable failed = false
    metrics::read(s)
    {
        let mutable n = s[0].value.uint64()
        if n != N {
            println("pre-STW: expected", N, "not-in-go goroutines, found", n)
        }
    }
    runtime::read_mem_stats(&m)
    metrics::read(s)
    {
        let mutable n_1 = s[0].value.uint64()
        if n_1 != N {
            println("post-STW: expected", N, "not-in-go goroutines, found", n_1)
        }
    }
    if failed {
        os::exit(2)
    }
    println("OK")
}

// NotInGoMetricCxCallback tests that threads that called into Go, then returned
// to C with *no* Go on the stack, are *not* counted as not-in-go in the
// runtime/metrics package.
export function not_in_go_metric_cx_callback() {
    const N = 10
    for _ in N {
        C::spin_twice_in_newc_thread()
    }
    for i in 0..<2 {
        for j in 0..<N.length() {
            ready_ch.receive()
            if j == 2 {
                runtime::read_mem_stats(&m)
            }
        }
        while C::spinning() < N {
        }
        runtime::read_mem_stats(&m)
        if i == 0 {
            C::release()
        }
    }
    let mutable s = ([metrics::Sample]) { metrics::Sample { name: "/sched/goroutines/not-in-go:goroutines" } }
    metrics::read(s)
    {
        let mutable n = s[0].value.uint64()
        if n != 0 {
            println("expected 0 not-in-go goroutines, found", n)
            os::exit(2)
        }
    }
    println("OK")
}

let mutable m: runtime::MemStats

let ready_ch = Channel<boolean>::new()

//export Ready
export function ready() {
    ready_ch.send(true)
}

// NotInGoMetricCxCallAndCallback tests that threads that called into Go are not
// keeping the count of not-in-go threads negative. Specifically, needm sets
// isExtraInC to false, breaking some of the invariants behind the not-in-go
// runtime/metrics metric, causing the underlying count to break if we don't
// account for this. In go.dev/cl/726964 this amounts to nGsyscallNoP being negative.
// Unfortunately the runtime/metrics package masks a negative nGsyscallNoP because
// it can transiently go negative due to a race. Therefore, this test checks
// the condition by making sure not-in-go is positive when we expect it to be.
// That is, threads in a cx callback are *not* cancelling out threads in a
// regular cx call.
export function not_in_go_metric_cx_call_and_callback() {
    const N = 10
    for _ in N {
        C::wait_in_go_in_newc_thread()
    }
    for _ in N {
        concurrently { function() {
                C::spin_forever()
            }() }
    }
    while (C::spinning() < N) or (blocked_forever.load() < N) {
    }
    let mutable s = ([metrics::Sample]) { metrics::Sample { name: "/sched/goroutines/not-in-go:goroutines" } }
    let mutable failed = false
    metrics::read(s)
    {
        let mutable n = s[0].value.uint64()
        if n != N {
            println("pre-STW: expected", N, "not-in-go goroutines, found", n)
        }
    }
    runtime::read_mem_stats(&m)
    metrics::read(s)
    {
        let mutable n_1 = s[0].value.uint64()
        if n_1 != N {
            println("post-STW: expected", N, "not-in-go goroutines, found", n_1)
        }
    }
    if failed {
        os::exit(2)
    }
    println("OK")
}

let mutable blocked_forever: atomic::Uint32

//export BlockForeverInGo
export function block_forever_in_go() {
    blocked_forever.add(1)
    wait race {
    }
}
