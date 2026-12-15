// Copyright 2026 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import fmt
import os
import time

function init() {
    register("SignalPid1", signal_pid1)
}

// SignalPid1 is a helper for TestSignalPid1.
export function signal_pid1() {
    if os::getpid() != 1 {
        fmt::fprintln(os::stderr, "I am not PID 1")
        return
    }
    fmt::println("ready")
    time::sleep(time::HOUR)
}
