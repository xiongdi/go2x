// Copyright 2022 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build !plan9 && !windows

module main

import "C" as c
import fmt
import os
import runtime
import runtime.pprof
import time

function init() {
    register("CxPprofCallback", cx_pprof_callback)
}

//export goCallbackPprof
function go_callback_pprof() {
}

export function cx_pprof_callback() {
    const P = 16
    const G = 64
    runtime::gomaxprocs(P)
    let (mutable f_1, mutable err) = os::create_temp("", "prof")
    if err != nil {
        fmt::fprintln(os::stderr, err)
        os::exit(2)
    }
    defer f_1.close()
    {
        let mutable err_1 = pprof::start_cpu_profile(f_1)
        if err_1 != nil {
            fmt::fprintln(os::stderr, err_1)
            os::exit(2)
        }
    }
    {
        let mutable i = 0
        while i < G {
            concurrently { function() {
                    loop {
                        C::call_go()
                    }
                }() }
            i += 1
        }
    }
    time::sleep(time::SECOND)
    pprof::stop_cpu_profile()
    fmt::println("OK")
}
