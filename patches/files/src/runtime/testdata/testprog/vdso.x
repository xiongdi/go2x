// Copyright 2019 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// Invoke signal handler in the VDSO context (see issue 32912).

module main

import fmt
import os
import runtime.pprof
import time

function init() {
    register("SignalInVDSO", signal_in_vdso)
}

function signal_in_vdso() {
    let (mutable f, mutable err) = os::create_temp("", "timeprofnow")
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
    let mutable t1 = t0
    while t1.sub(t0) < time::SECOND {
        t1 = time::now()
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
    {
        let mutable err_3 = os::remove(name)
        if err_3 != nil {
            fmt::fprintln(os::stderr, err_3)
            os::exit(2)
        }
    }
    fmt::println("success")
}
