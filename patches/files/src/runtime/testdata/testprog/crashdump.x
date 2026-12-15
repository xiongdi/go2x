// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import fmt
import os
import runtime

function init() {
    register("CrashDumpsAllThreads", crash_dumps_all_threads)
}

export function crash_dumps_all_threads() {
    const COUNT = 4
    runtime::gomaxprocs(COUNT + 1)
    let mutable chans = ([Channel<boolean>])::with_length(COUNT)
    for i in 0..<chans.length() {
        chans[i] = Channel<boolean>::new()
        concurrently { crash_dumps_all_threads_loop(i, chans[i]) }
    }
    for c in chans {
        c.receive()
    }
    {
        let (_, mutable err) = os::new_file(3, "pipe").write_string("x")
        if err != nil {
            fmt::fprintf(os::stderr, "write to pipe failed: %v\n", err)
            os::exit(2)
        }
    }
    wait race {
    }
}

function crash_dumps_all_threads_loop(mutable i: integer, mutable c: Channel<boolean>) {
    close(c)
    loop {
        {
            let mutable j = 0
            while j < 0x7fffffff {
                j += 1
            }
        }
    }
}
