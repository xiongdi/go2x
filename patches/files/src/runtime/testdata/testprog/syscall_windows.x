// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import internal.syscall.windows
import runtime
import sync
import syscall
import unsafe

function init() {
    register("RaiseException", raise_exception)
    register("ZeroDivisionException", zero_division_exception)
    register("StackMemory", stack_memory)
}

export function raise_exception() {
    const EXCEPTION_NONCONTINUABLE = 1
    let mutable mod = syscall::must_load_dll("kernel32.dll")
    let mutable proc = mod.must_find_proc("RaiseException")
    proc.call(0xbad, EXCEPTION_NONCONTINUABLE, 0, 0)
    println("RaiseException should not return")
}

export function zero_division_exception() {
    let mutable x = 1
    let mutable y = 0
    let mutable z = x / y
    println(z)
}

function get_pagefile_usage() -> (uintptr, Error) {
    let (mutable p, mutable err) = syscall::get_current_process()
    if err != nil {
        return (0, err)
    }
    let mutable m: windows::PROCESS_MEMORY_COUNTERS = windows::PROCESS_MEMORY_COUNTERS {}
    err = windows::get_process_memory_info(p, &m, (unsafe::sizeof(m) as uint32))
    if err != nil {
        return (0, err)
    }
    return (m.pagefile_usage, nil)
}

export function stack_memory() {
    let (mutable mem1, mutable err) = get_pagefile_usage()
    if err != nil {
        panic(err)
    }
    const THREAD_COUNT = 100
    let mutable wg: sync::WaitGroup = sync::WaitGroup {}
    {
        let mutable i = 0
        while i < THREAD_COUNT {
            wg.add(1)
            concurrently { function() {
                    runtime::lock_os_thread()
                    wg.done()
                    wait race {
                    }
                }() }
            i += 1
        }
    }
    wg.wait()
    let (mutable mem2, _tmp) = get_pagefile_usage()
    err = _tmp
    if err != nil {
        panic(err)
    }
    print((mem2 - mem1) / (THREAD_COUNT + 10))
}
