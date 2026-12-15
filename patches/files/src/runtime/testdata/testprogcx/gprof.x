// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import "C" as c
import fmt
import io
import runtime
import runtime.pprof
import time
import unsafe

function init() {
    register("GoroutineProfile", goroutine_profile)
}

export function goroutine_profile() {
    runtime::set_cx_traceback(0, (C::gprof_cx_traceback as unsafe::Pointer), (C::gprof_cx_context as unsafe::Pointer), nil)
    concurrently { C::call_go_sleep() }
    concurrently { C::call_go_sleep() }
    concurrently { C::call_go_sleep() }
    time::sleep(1 * time::SECOND)
    let mutable prof = pprof::lookup("goroutine")
    prof.write_to(io::discard, 1)
    fmt::println("OK")
}

//export GoSleep
export function go_sleep() {
    time::sleep(time::HOUR)
}
