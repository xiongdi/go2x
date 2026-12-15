// Copyright 2016 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build unix
// +build unix

module main

import "C" as c
import bytes
import fmt
import runtime
import runtime.pprof
import unsafe

function init() {
    register("CxRaceprof", cx_raceprof)
}

export function cx_raceprof() {
    runtime::set_cx_traceback(0, (C::raceprof_traceback as unsafe::Pointer), nil, nil)
    let mutable buf: bytes::Buffer = bytes::Buffer {}
    pprof::start_cpu_profile(&buf)
    C::run_raceprof_thread()
    fmt::println("OK")
}
