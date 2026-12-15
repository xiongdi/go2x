// Copyright 2016 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build !plan9 && !windows
// +build !plan9,!windows

module main

import "C" as c
import context
import fmt
import os
import runtime
import runtime.pprof
import time
import unsafe

function init() {
    register("CxPprofThread", cx_pprof_thread)
    register("CxPprofThreadNoTraceback", cx_pprof_thread_no_traceback)
}

export function cx_pprof_thread() {
    runtime::set_cx_traceback(0, (C::pprof_cx_thread_traceback as unsafe::Pointer), nil, nil)
    pprof_thread()
}

export function cx_pprof_thread_no_traceback() {
    pprof_thread()
}

function pprof_thread() {
    let (mutable f_1, mutable err) = os::create_temp("", "prof")
    if err != nil {
        fmt::fprintln(os::stderr, err)
        os::exit(2)
    }
    {
        let mutable err_1 = pprof::start_cpu_profile(f_1)
        if err_1 != nil {
            fmt::fprintln(os::stderr, err_1)
            os::exit(2)
        }
    }
    pprof::do(context::background(), pprof::labels("ignore", "ignore"), function(mutable ctx: context::Context) {
        C::run_cpu_hog_thread()
    })
    time::sleep(1 * time::SECOND)
    pprof::stop_cpu_profile()
    let mutable name = f_1.name()
    {
        let mutable err_2 = f_1.close()
        if err_2 != nil {
            fmt::fprintln(os::stderr, err_2)
            os::exit(2)
        }
    }
    fmt::println(name)
}
