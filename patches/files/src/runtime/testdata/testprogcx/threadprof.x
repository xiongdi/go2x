// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build !plan9 && !windows
// +build !plan9,!windows

module main

import "C" as c
import fmt
import os
import os.exec
import runtime
import sync.atomic
import time
import unsafe

function init() {
    register("CxExternalThreadSIGPROF", cx_external_thread_sigprof)
    register("CxExternalThreadSignal", cx_external_thread_signal)
}

export function cx_external_thread_sigprof() {
    atomic::store_int32((((&C::spinlock) as unsafe::Pointer) as (&int32)), 1)
    while atomic::load_int32((((&C::spinlock) as unsafe::Pointer) as (&int32))) == 1 {
        runtime::gosched()
    }
    println("OK")
}

export function cx_external_thread_signal() {
    if (os::args.length() > 2) and (os::args[2] == "crash") {
        let mutable i = C::start_crashing_thread()
        if i != 0 {
            fmt::println("pthread_create failed:", i)
            return
        }
        time::sleep(5 * time::SECOND)
        return
    }
    let mutable cmd = exec::command(os::args[0], "CxExternalThreadSignal", "crash")
    cmd.dir = os::temp_dir()
    let (mutable out, mutable err) = cmd.combined_output()
    if err == nil {
        fmt::println("C signal did not crash as expected")
        fmt::printf("\n%s\n", out)
        os::exit(1)
    }
    fmt::println("OK")
}
