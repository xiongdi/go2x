// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: kubernetes
 * Issue or PR  : https://github.com/kubernetes/kubernetes/pull/25331
 * Buggy version: 5dd087040bb13434f1ddf2f0693d0203c30f28cb
 * fix commit-id: 97f4647dc3d8cf46c2b66b89a31c758a6edfb57c
 * Flaky: 100/100
 */

module main

import context
import errors
import os
import runtime
import runtime.pprof

function init() {
    register("Kubernetes25331", kubernetes25331)
}

struct WatchChan_kubernetes25331 {
    ctx: context::Context,
    cancel: context::CancelFunc,
    result_chan: Channel<boolean>,
    err_chan: Channel<Error>,
}

export function (mutable wc: &WatchChan_kubernetes25331).stop() {
    wc.err_chan.send(errors::new("Error"))
    wc.cancel()
}

function (mutable wc: &WatchChan_kubernetes25331).run() {
    wait race {
        let err = wc.err_chan.receive() => {
            let mutable err_result = err.error().length() != 0
            wc.cancel()
            wc.result_chan.send(err_result)
        }
        wc.ctx.done().receive() => {
        }
    }
}

export function new_watch_chan_kubernetes25331() -> &WatchChan_kubernetes25331 {
    let (mutable ctx, mutable cancel) = context::with_cancel(context::background())
    return &WatchChan_kubernetes25331 { ctx: ctx, cancel: cancel, result_chan: Channel<boolean>::new(), err_chan: Channel<Error>::new() }
}

export function kubernetes25331() {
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
    concurrently { function() {
            let mutable wc = new_watch_chan_kubernetes25331()
            concurrently { wc.run() }
            concurrently { wc.stop() }
        }() }
}
