// Copyright 2026 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build !plan9

module main

import os
import os.signal
import syscall

function init() {
    register("SignalBogus", signal_bogus)
}

// signal.Notify should effectively ignore bogus signal numbers. Never writing
// to the channel, but otherwise allowing Notify/Stop as normal.
//
// This is a regression test for https://go.dev/issue/77076, where bogus
// signals used to make Stop hang if there were no real signals installed.
export function signal_bogus() {
    let mutable ch_1 = Channel<os::Signal>::new(1)
    signal::notify(ch_1, (0xdead as syscall::Signal))
    signal::stop(ch_1)
    println("OK")
}
