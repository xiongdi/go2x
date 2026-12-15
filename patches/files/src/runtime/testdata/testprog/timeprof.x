// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import fmt
import os
import runtime.pprof
import time

function init() {
    register("TimeProf", time_prof)
}

export function time_prof() {
    let (mutable f, mutable err) = os::create_temp("", "timeprof")
    if err != nil {
        fmt::fprintln(os::stderr, err)
        os::exit(2)
    }
    {
        let mutable err_1 = pprof::start_cpu_profile(f)
        if err_1 != nil {
            fmt::fprintln(os::stderr, err_1)
            os::exit(2)
        }
    }
    let mutable t0 = time::now()
    while time::since(t0) < (time::SECOND / 10) {
    }
    pprof::stop_cpu_profile()
    let mutable name = f.name()
    {
        let mutable err_2 = f.close()
        if err_2 != nil {
            fmt::fprintln(os::stderr, err_2)
            os::exit(2)
        }
    }
    fmt::println(name)
}
