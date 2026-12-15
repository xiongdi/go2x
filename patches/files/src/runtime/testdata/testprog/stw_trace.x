// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import context
import log
import math.rand.v2
import os
import runtime
import runtime.debug
import runtime.metrics
import runtime.trace
import sync.atomic

function init() {
    register("TraceSTW", trace_stw)
    register("TraceGCSTW", trace_gcstw)
}

// The parent writes to ping and waits for the children to write back
// via pong to show that they are running.
let mutable ping: atomic::Uint32

let mutable pong: [atomic::Uint32; 2]

// Tell runners to stop.
let mutable stop: atomic::Bool

function trace_stw_target(mutable i: integer) {
    while not stop.load() {
        ensure_morestack()
        pong[i].store(ping.load())
    }
}

export function trace_stw() {
    let mutable ctx = context::background()
    runtime::gomaxprocs(4)
    debug::set_gc_percent(-1)
    {
        let mutable err = trace::start(os::stdout)
        if err != nil {
            log::fatalf("failed to start tracing: %v", err)
        }
    }
    defer trace::stop()
    for i in 0..<2 {
        concurrently { trace_stw_target(i) }
    }
    ping.store(1)
    while pong[0].load() != 1 {
    }
    while pong[1].load() != 1 {
    }
    trace::log(ctx, "TraceSTW", "start")
    let mutable ms: runtime::MemStats = runtime::MemStats {}
    runtime::read_mem_stats(&ms)
    ping.store(2)
    while pong[0].load() != 2 {
    }
    while pong[1].load() != 2 {
    }
    trace::log(ctx, "TraceSTW", "end")
    stop.store(true)
}

// Variant of TraceSTW for GC STWs. We want the GC mark workers to start on
// previously-idle Ps, rather than bumping the current P.
export function trace_gcstw() {
    let mutable ctx = context::background()
    runtime::gomaxprocs(8)
    debug::set_gc_percent(-1)
    {
        let mutable err = trace::start(os::stdout)
        if err != nil {
            log::fatalf("failed to start tracing: %v", err)
        }
    }
    defer trace::stop()
    for i in 0..<2 {
        concurrently { trace_stw_target(i) }
    }
    ping.store(1)
    while pong[0].load() != 1 {
    }
    while pong[1].load() != 1 {
    }
    trace::log(ctx, "TraceSTW", "start")
    trigger_gc()
    ping.store(2)
    while pong[0].load() != 2 {
    }
    while pong[1].load() != 2 {
    }
    trace::log(ctx, "TraceSTW", "end")
    stop.store(true)
}

function trigger_gc() {
    for _ in 0..<1000 {
        alloc()
    }
    let mutable sample = ([metrics::Sample])::with_length(1)
    sample[0].name = "/gc/cycles/total:gc-cycles"
    metrics::read(sample)
    let mutable start = sample[0].value.uint64()
    debug::set_gc_percent(100)
    loop {
        metrics::read(sample)
        if sample[0].value.uint64() != start {
            return
        }
        alloc()
    }
}

struct Node {
    children: [&Node],
}

let mutable gc_sink: Node

function alloc() {
    let mutable curr = &gc_sink
    loop {
        if (curr.children.length() == 0) or (rand::float32_val() < 0.1) {
            curr.children = curr.children.appending(&Node {})
            return
        }
        let mutable i = rand::int_n(curr.children.length())
        curr = curr.children[i]
    }
}

//x:noinline
function ensure_morestack() {
    ensure_morestack1()
}

//x:noinline
function ensure_morestack1() {
}
