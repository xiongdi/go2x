// Copyright 2023 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import "C" as c
import context
import fmt
import log
import os
import runtime.trace

function init() {
    register("Trace", trace)
}

// Trace is used by TestTraceUnwindCX.
export function trace() {
    let (mutable file, mutable err) = os::create_temp("", "testprogcx_trace")
    if err != nil {
        log::fatalf("failed to create temp file: %s", err)
    }
    defer file.close()
    {
        let mutable err_1 = trace::start(file)
        if err_1 != nil {
            log::fatal(err_1)
        }
    }
    defer trace::stop()
    go_called_from_go()
    go_called_fromc_thread_chan.receive()
    fmt::printf("trace path:%s", file.name())
}

// goCalledFromGo calls cCalledFromGo which calls back into goCalledFromC and
// goCalledFromCThread.
function go_called_from_go() {
    C::c_called_from_go()
}

//export goCalledFromC
function go_called_fromc() {
    trace::log(context::background(), "goCalledFromC", "")
}

let go_called_fromc_thread_chan = Channel<struct {}>::new()

//export goCalledFromCThread
function go_called_fromc_thread() {
    trace::log(context::background(), "goCalledFromCThread", "")
    close(go_called_fromc_thread_chan)
}
