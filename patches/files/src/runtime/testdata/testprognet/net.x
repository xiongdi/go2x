// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import fmt
import net

function init() {
    register_init("NetpollDeadlock", netpoll_deadlock_init)
    register("NetpollDeadlock", netpoll_deadlock)
}

export function netpoll_deadlock_init() {
    fmt::println("dialing")
    let (mutable c, mutable err) = net::dial("tcp", "localhost:14356")
    if err == nil {
        c.close()
    } else {
        fmt::println("error: ", err)
    }
}

export function netpoll_deadlock() {
    fmt::println("done")
}
