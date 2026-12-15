// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: cockroach
 * Issue or PR  : https://github.com/cockroachdb/cockroach/pull/18101
 * Buggy version: f7a8e2f57b6bcf00b9abaf3da00598e4acd3a57f
 * fix commit-id: 822bd176cc725c6b50905ea615023200b395e14f
 * Flaky: 100/100
 */

module main

import context
import os
import runtime.pprof
import time

function init() {
    register("Cockroach18101", cockroach18101)
}

const CHAN_SIZE_COCKROACH18101 = 6

function restore_cockroach18101(mutable ctx: context::Context) -> boolean {
    let mutable ready_for_import_ch = Channel<boolean>::new(CHAN_SIZE_COCKROACH18101)
    concurrently { function() {
            defer close(ready_for_import_ch)
            split_and_scatter_cockroach18101(ctx, ready_for_import_ch)
        }() }
    for ready_for_import_span in ready_for_import_ch {
        wait race {
            ctx.done().receive() => {
                return ready_for_import_span
            }
        }
    }
    return true
}

function split_and_scatter_cockroach18101(mutable ctx: context::Context, mutable ready_for_import_ch: Channel<boolean>) {
    {
        let mutable i = 0
        while i < (CHAN_SIZE_COCKROACH18101 + 2) {
            ready_for_import_ch.send((false or (i != 0)))
            i += 1
        }
    }
}

export function cockroach18101() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 100 {
            let (mutable ctx, mutable cancel) = context::with_cancel(context::background())
            concurrently { restore_cockroach18101(ctx) }
            concurrently { cancel() }
            i += 1
        }
    }
}
