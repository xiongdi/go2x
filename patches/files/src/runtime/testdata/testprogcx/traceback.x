// Copyright 2016 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import "C" as c
import runtime
import unsafe

function init() {
    register("CrashTraceback", crash_traceback)
    register("CrashTracebackGo", crash_traceback_go)
}

export function crash_traceback() {
    runtime::set_cx_traceback(0, (C::cx_traceback as unsafe::Pointer), nil, (C::cx_symbolizer as unsafe::Pointer))
    C::tracebackf1()
}

export function crash_traceback_go() {
    C::crash_in_go = 1
    crash_traceback()
}

//export h1
function h1() {
    h2()
}

function h2() {
    h3()
}

function h3() {
    let mutable x: &integer = nil
    *x = 0
}
