// Copyright 2020 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build unix

module main

import "C" as c
import syscall

function init() {
    register("SegvInCx", segv_in_cx)
}

export function segv_in_cx() {
    let mutable c = Channel<boolean>::new()
    concurrently { function() {
            close(c)
            loop {
                C::nop()
            }
        }() }
    c.receive()
    syscall::kill(syscall::getpid(), syscall::SIGSEGV)
    C::pause()
}
