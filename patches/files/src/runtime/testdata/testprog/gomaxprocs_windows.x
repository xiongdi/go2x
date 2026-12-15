// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import os
import runtime
import syscall
import unsafe

function init() {
    register("WindowsUpdateGOMAXPROCS", windows_update_gomaxprocs)
    register("WindowsDontUpdateGOMAXPROCS", windows_dont_update_gomaxprocs)
}

// Set CPU affinity mask to only two CPUs.
//
// Skips the test if CPUs 0 and 1 are not available.
function set_affinity2() {
    let mutable kernel32 = syscall::must_load_dll("kernel32.dll")
    let mutable get_process_affinity_mask = kernel32.must_find_proc("GetProcessAffinityMask")
    let mutable set_process_affinity_mask = kernel32.must_find_proc("SetProcessAffinityMask")
    let (mutable h, mutable err) = syscall::get_current_process()
    if err != nil {
        panic(err)
    }
    let mutable mask: uintptr = 0
    let mutable sysmask: uintptr = 0
    let (mutable ret, _, _tmp) = get_process_affinity_mask.call((h as uintptr), (((&mask) as unsafe::Pointer) as uintptr), (((&sysmask) as unsafe::Pointer) as uintptr))
    err = _tmp
    if ret == 0 {
        panic(err)
    }
    if (mask & 0b11) != 0b11 {
        println("SKIP: CPUs 0 and 1 not available")
        os::exit(0)
    }
    mask = 0b11
    (ret, _, err) = set_process_affinity_mask.call((h as uintptr), mask)
    if ret == 0 {
        panic(err)
    }
}

export function windows_update_gomaxprocs() {
    let mutable ncpu = runtime::num_cpu()
    set_affinity2()
    wait_for_max_procs_change(ncpu, 2)
    println("OK")
}

export function windows_dont_update_gomaxprocs() {
    let mutable procs = runtime::gomaxprocs(0)
    set_affinity2()
    must_not_change_max_procs(procs)
    println("OK")
}
