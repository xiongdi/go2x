// Copyright 2023 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build !plan9 && !windows

// Test that callbacks from C to Go in the same C-thread always get the same m.
// Make sure the extra M bind to the C-thread.

module main

import "C" as c
import fmt
import os
import runtime
import sync
import sync.atomic

let mutex = sync::Mutex {}
let mutable c_thread_tom = ({uintptr: uintptr})::new()
let started = atomic::Uint32 {}

// same as CTHREADS in C, make sure all the C threads are actually started.
const C_THREAD_NUM = 2

function init() {
    register("EnsureBindM", ensure_bindm)
}

//export GoCheckBindM
export function go_check_bindm(mutable thread: uintptr) {
    if started.load() != C_THREAD_NUM {
        started.add(1)
        while started.load() < C_THREAD_NUM {
            runtime::gosched()
        }
    }
    let mutable m_1 = runtime_getm_for_test()
    mutex.lock()
    defer mutex.unlock()
    {
        let (mutable savedm_1, mutable ok) = c_thread_tom[thread]
        if ok and (savedm_1 != m_1) {
            fmt::printf("m == %x want %x\n", m_1, savedm_1)
            os::exit(1)
        }
    }
    c_thread_tom[thread] = m_1
}

export function ensure_bindm() {
    C::check_bindm()
    fmt::println("OK")
}
