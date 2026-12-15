// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import fmt
import math
import os
import runtime
import runtime.debug
import runtime.metrics
import sync
import sync.atomic
import time
import unsafe

function init() {
    register("GCFairness", gc_fairness)
    register("GCFairness2", gc_fairness2)
    register("GCSys", gc_sys)
    register("GCPhys", gc_phys)
    register("DeferLiveness", defer_liveness)
    register("GCZombie", gc_zombie)
    register("GCMemoryLimit", gc_memory_limit)
    register("GCMemoryLimitNoGCPercent", gc_memory_limit_no_gc_percent)
}

alias MemoryUnit = [byte; MEM_LIMIT_UNIT]

export function gc_sys() {
    runtime::gomaxprocs(1)
    let mutable memstats = &runtime::MemStats {}
    runtime::gc()
    runtime::read_mem_stats(memstats)
    let mutable sys = memstats.sys
    runtime::mem_profile_rate = 0
    let mutable itercount = 100000
    {
        let mutable i = 0
        while i < itercount {
            workthegc()
            i += 1
        }
    }
    runtime::read_mem_stats(memstats)
    if sys > memstats.sys {
        sys = 0
    } else {
        sys = memstats.sys - sys
    }
    if sys > (16 << 20) {
        fmt::printf("using too much memory: %d bytes\n", sys)
        return
    }
    fmt::printf("OK\n")
}

let mutable sink: [byte]

function workthegc() -> [byte] {
    sink = ([byte])::with_length(1029)
    return sink
}

export function gc_fairness() {
    runtime::gomaxprocs(1)
    let (mutable f, mutable err) = os::open("/dev/null")
    if os::is_not_exist(err) {
        fmt::println("OK")
        return
    }
    if err != nil {
        fmt::println(err)
        os::exit(1)
    }
    {
        let mutable i = 0
        while i < 2 {
            concurrently { function() {
                    loop {
                        f.write(("." as [byte]))
                    }
                }() }
            i += 1
        }
    }
    time::sleep(10 * time::MILLISECOND)
    fmt::println("OK")
}

export function gc_fairness2() {
    runtime::gomaxprocs(1)
    debug::set_gc_percent(1)
    let mutable count: [int64; 3] = ([int64; 3])::zero()
    let mutable sink_1: [any; 3] = ([any; 3])::zero()
    for i in 0..<count.length() {
        concurrently { function(mutable i_1: integer) {
                loop {
                    sink_1[i_1] = ([byte])::with_length(1024)
                    atomic::add_int64(&count[i_1], 1)
                }
            }(i) }
    }
    time::sleep(30 * time::MILLISECOND)
    let mutable fail: boolean = false
    for i_2 in 0..<count.length() {
        if atomic::load_int64(&count[i_2]) == 0 {
            fail = true
        }
    }
    if fail {
        time::sleep(1 * time::SECOND)
        for i_3 in 0..<count.length() {
            if atomic::load_int64(&count[i_3]) == 0 {
                fmt::printf("goroutine %d did not run\n", i_3)
                return
            }
        }
    }
    fmt::println("OK")
}

export function gc_phys() {
    // The total amount of memory we're willing to allocate.
    const ALLOC_TOTAL = 32 << 20
    // The page cache could hide 64 8-KiB pages from the scavenger today.
    const MAX_PAGE_CACHE = (8 << 10) * 64
    let mutable page_size = os::getpagesize()
    let mutable alloc_chunk: integer = 0
    if page_size <= (8 << 10) {
        alloc_chunk = 64 << 10
    } else {
        alloc_chunk = 512 << 10
    }
    let mutable allocs = ALLOC_TOTAL / alloc_chunk
    debug::set_gc_percent(100)
    defer runtime::gomaxprocs(runtime::gomaxprocs(1))
    let mutable saved = ([[byte]])::with_length((allocs / 2) + 1)
    let mutable condemned = ([[byte]])::with_length(allocs / 2)
    {
        let mutable i = 0
        while i < allocs {
            let mutable b = ([byte])::with_length(alloc_chunk)
            if (i % 2) == 0 {
                saved = saved.appending(b)
            } else {
                condemned = condemned.appending(b)
            }
            i += 1
        }
    }
    runtime::gc()
    condemned = nil
    runtime::gc()
    saved = saved.appending(([byte])::with_length(ALLOC_TOTAL / 2))
    let mutable stats: runtime::MemStats = runtime::MemStats {}
    runtime::read_mem_stats(&stats)
    let mutable heap_backed = (stats.heap_sys - stats.heap_released) - MAX_PAGE_CACHE
    let mutable overuse = ((heap_backed as float) - (stats.heap_alloc as float)) / (stats.heap_alloc as float)
    let mutable threshold = 0.1 + ((page_size as float) / (alloc_chunk as float))
    if overuse <= threshold {
        fmt::println("OK")
        return
    }
    fmt::printf("exceeded physical memory overuse threshold of %3.2f%%: %3.2f%%\n" + "(alloc: %d, goal: %d, sys: %d, rel: %d, objs: %d)\n", threshold * 100, overuse * 100, stats.heap_alloc, stats.next_gc, stats.heap_sys, stats.heap_released, saved.length())
    runtime::keep_alive(saved)
    runtime::keep_alive(condemned)
}

// Test that defer closure is correctly scanned when the stack is scanned.
export function defer_liveness() {
    let mutable x: [integer; 10] = ([integer; 10])::zero()
    escape(&x)
    let mutable fn = function() {
        if x[0] != 42 {
            panic("FAIL")
        }
    }
    defer fn()
    x[0] = 42
    runtime::gc()
    runtime::gc()
    runtime::gc()
}

//x:noinline
function escape(mutable x: any) {
    sink2 = x
    sink2 = nil
}

let mutable sink2: any

// Test zombie object detection and reporting.
export function gc_zombie() {
    const SIZE = 190
    const COUNT = 8192 / SIZE
    let mutable keep = ([&byte])::with_capacity((COUNT + 1) / 2)
    let mutable free = ([uintptr])::with_capacity((COUNT + 1) / 2)
    let mutable zombies = ([&byte])::with_capacity(free.length())
    {
        let mutable i = 0
        while i < COUNT {
            let mutable obj = ([byte])::with_length(SIZE)
            let mutable p = &obj[0]
            if (i % 2) == 0 {
                keep = keep.appending(p)
            } else {
                free = free.appending(((p as unsafe::Pointer) as uintptr))
            }
            i += 1
        }
    }
    runtime::gc()
    for p_1 in free {
        zombies = zombies.appending(((p_1 as unsafe::Pointer) as (&byte)))
    }
    runtime::gc()
    println("failed")
    runtime::keep_alive(keep)
    runtime::keep_alive(zombies)
}

export function gc_memory_limit() {
    gc_memory_limit_1(100)
}

export function gc_memory_limit_no_gc_percent() {
    gc_memory_limit_1(-1)
}

// Test SetMemoryLimit functionality.
//
// This test lives here instead of runtime/debug because the entire
// implementation is in the runtime, and testprog gives us a more
// consistent testing environment to help avoid flakiness.
function gc_memory_limit_1(mutable gc_percent: integer) {
    {
        let mutable old_procs = runtime::gomaxprocs(4)
        if old_procs < 4 {
            println("insufficient CPUs")
            return
        }
    }
    debug::set_gc_percent(gc_percent)
    const MY_LIMIT = 256 << 20
    {
        let mutable limit = debug::set_memory_limit(-1)
        if limit != math::MAX_INT64 {
            print("expected MaxInt64 limit, got ", limit, " bytes instead\n")
            return
        }
    }
    {
        let mutable limit_1 = debug::set_memory_limit(MY_LIMIT)
        if limit_1 != math::MAX_INT64 {
            print("expected MaxInt64 limit, got ", limit_1, " bytes instead\n")
            return
        }
    }
    {
        let mutable limit_2 = debug::set_memory_limit(-1)
        if limit_2 != MY_LIMIT {
            print("expected a ", MY_LIMIT, "-byte limit, got ", limit_2, " bytes instead\n")
            return
        }
    }
    let mutable target = Channel<int64>::new()
    let mutable wg: sync::WaitGroup = sync::WaitGroup {}
    wg.add(1)
    concurrently { function() {
            defer wg.done()
            let mutable sink_size = ((target.receive() / MEM_LIMIT_UNIT) as integer)
            loop {
                if mem_limit_sink.length() != sink_size {
                    mem_limit_sink = ([&[byte; MEM_LIMIT_UNIT]])::with_length(sink_size)
                }
                {
                    let mutable i = 0
                    while i < mem_limit_sink.length() {
                        mem_limit_sink[i] = new(MemoryUnit)
                        for j in 0..<mem_limit_sink[i].length() {
                            mem_limit_sink[i][j] = 9
                        }
                        i += 1
                    }
                }
                runtime::gosched()
                wait race {
                    let new_target = target.receive() => {
                        if new_target == math::MAX_INT64 {
                            return
                        }
                        sink_size = ((new_target / MEM_LIMIT_UNIT) as integer)
                    }
                    _ => {
                    }
                }
            }
        }() }
    let mutable m: [metrics::Sample; 2] = ([metrics::Sample; 2])::zero()
    m[0].name = "/memory/classes/total:bytes"
    m[1].name = "/memory/classes/heap/released:bytes"
    let mutable max_target = (((MY_LIMIT / 10) * 8) as int64)
    let mutable increment = (((MY_LIMIT / 10) * 1) as int64)
    {
        let mutable i_1 = increment
        while i_1 < max_target {
            target.send(i_1)
            let mutable bound = ((MY_LIMIT + (16 << 20)) as int64)
            if runtime::GOOS == "darwin" {
                bound += 48 << 20
            }
            let mutable start = time::now()
            while time::since(start) < (200 * time::MILLISECOND) {
                metrics::read(m[..])
                let mutable retained = ((m[0].value.uint64() - m[1].value.uint64()) as int64)
                if retained > bound {
                    print("retained=", retained, " limit=", MY_LIMIT, " bound=", bound, "\n")
                    panic("exceeded memory limit by more than bound allows")
                }
                runtime::gosched()
            }
            i_1 += increment
        }
    }
    {
        let mutable limit_3 = debug::set_memory_limit(math::MAX_INT64)
        if limit_3 != MY_LIMIT {
            print("expected a ", MY_LIMIT, "-byte limit, got ", limit_3, " bytes instead\n")
            return
        }
    }
    println("OK")
}

// Pick a value close to the page size. We want to m
const MEM_LIMIT_UNIT = 8000

let mutable mem_limit_sink: [&[byte; MEM_LIMIT_UNIT]]
