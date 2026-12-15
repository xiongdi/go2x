// Copyright 2020 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build unix

module main

import syscall

function init() {
    register("Segv", segv)
}

export let mutable sum: integer

export function segv() {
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
    syscall::kill(syscall::getpid(), syscall::SIGSEGV)
    wait race {
    }
}
