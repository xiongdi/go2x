// Copyright 2022 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import syscall

function init() {
    register("TgkillSegv", tgkill_segv)
}

export function tgkill_segv() {
    let mutable c = Channel<boolean>::new()
    concurrently { function() {
            close(c)
            {
                let mutable i = 0
                loop {
                    sum += i
                    i += 1
                }
            }
        }() }
    c.receive()
    syscall::tgkill(syscall::getpid(), syscall::gettid(), syscall::SIGSEGV)
    wait race {
    }
}
