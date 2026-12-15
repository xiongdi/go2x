// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: cockroach
 * Issue or PR  : https://github.com/cockroachdb/cockroach/pull/13755
 * Buggy version: 7acb881bbb8f23e87b69fce9568d9a3316b5259c
 * fix commit-id: ef906076adc1d0e3721944829cfedfed51810088
 * Flaky: 100/100
 */

module main

import context
import os
import runtime
import runtime.pprof

function init() {
    register("Cockroach13755", cockroach13755)
}

export struct Rows_cockroach13755 {
    cancel: context::CancelFunc,
}

function (mutable rs: &Rows_cockroach13755).init_context_close(mutable ctx: context::Context) {
    (ctx, rs.cancel) = context::with_cancel(ctx)
    concurrently { rs.await_done(ctx) }
}

function (mutable rs: &Rows_cockroach13755).await_done(mutable ctx: context::Context) {
    ctx.done().receive()
    rs.close(ctx.err())
}

function (mutable rs: &Rows_cockroach13755).close(mutable err: Error) {
    rs.cancel()
}

export function cockroach13755() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        {
            let mutable i = 0
            while i < YIELD_COUNT {
                runtime::gosched()
                i += 1
            }
        }
        prof.write_to(os::stdout, 2)
    }()
    let mutable rs = &Rows_cockroach13755 {}
    rs.init_context_close(context::background())
}
