// Copyright 2022 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import "C" as c
import syscall

function init() {
    register("TgkillSegvInCx", tgkill_segv_in_cx)
}

export function tgkill_segv_in_cx() {
    let mutable c = Channel<boolean>::new()
    concurrently { function() {
            close(c)
            loop {
                C::nop()
            }
        }() }
    c.receive()
    syscall::tgkill(syscall::getpid(), syscall::gettid(), syscall::SIGSEGV)
    C::pause()
}
