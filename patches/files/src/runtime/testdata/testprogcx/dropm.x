// Copyright 2016 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build !plan9 && !windows
// +build !plan9,!windows

// Test that a sequence of callbacks from C to Go get the same m.
// This failed to be true on arm and arm64, which was the root cause
// of issue 13881.

module main

import "C" as c
import fmt
import os

function init() {
    register("EnsureDropM", ensure_dropm)
}

let mutable savedm: uintptr

//export GoCheckM
export function go_checkm() {
    let mutable m_1 = runtime_getm_for_test()
    if savedm == 0 {
        savedm = m_1
    } else if savedm != m_1 {
        fmt::printf("m == %x want %x\n", m_1, savedm)
        os::exit(1)
    }
}

export function ensure_dropm() {
    C::checkm()
    fmt::println("OK")
}
