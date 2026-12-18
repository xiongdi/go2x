// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import context
import os
import runtime.pprof
import sync
import time

function init() {
    register("Istio17860", istio17860)
}

export interface Proxy_istio17860 {
    function is_live() -> boolean
}

export struct TestProxy_istio17860 {
    live: () -> boolean,
}

export function (mutable tp: TestProxy_istio17860).is_live() -> boolean {
    if tp.live == nil {
        return true
    }
    return tp.live()
}

export interface Agent_istio17860 {
    function run(ctx: context::Context)
    function restart()
}

newtype ExitStatus_istio17860 = integer

struct Agent_istio17860_1 {
    proxy: Proxy_istio17860,
    mu: &sync::Mutex,
    status_ch: Channel<ExitStatus_istio17860>,
    current_epoch: integer,
    active_epochs: {integer: struct {}},
}

export function (mutable a: &Agent_istio17860_1).run(mutable ctx: context::Context) {
    loop {
        wait race {
            let status = a.status_ch.receive() => {
                a.mu.lock()
                a.active_epochs.remove((status as integer))
                let mutable active = a.active_epochs.length()
                a.mu.unlock()
                if active == 0 {
                    return
                }
            }
            ctx.done().receive() => {
                return
            }
        }
    }
}

export function (mutable a: &Agent_istio17860_1).restart() {
    a.mu.lock()
    defer a.mu.unlock()
    a.wait_until_live()
    a.current_epoch += 1
    a.active_epochs[a.current_epoch] = struct {} {}
    concurrently { a.run_wait(a.current_epoch) }
}

function (mutable a: &Agent_istio17860_1).run_wait(mutable epoch: integer) {
    a.status_ch.send((epoch as ExitStatus_istio17860))
}

function (mutable a: &Agent_istio17860_1).wait_until_live() {
    if a.active_epochs.length() == 0 {
        return
    }
    let mutable interval = time::new_ticker(30 * time::NANOSECOND)
    let mutable timer = time::new_timer(100 * time::NANOSECOND)
    defer function() {
        interval.stop()
        timer.stop()
    }()
    if a.proxy.is_live() {
        return
    }
    loop {
        wait race {
            timer.c.receive() => {
                return
            }
            interval.c.receive() => {
                if a.proxy.is_live() {
                    return
                }
            }
        }
    }
}

export function new_agent_istio17860(mutable proxy: Proxy_istio17860) -> Agent_istio17860 {
    return &Agent_istio17860_1 { proxy: proxy, mu: &sync::Mutex {}, status_ch: Channel<ExitStatus_istio17860>::new(), active_epochs: ({integer: struct {}})::new() }
}

export function istio17860() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 100 {
            concurrently { function() {
                    let (mutable ctx, mutable cancel) = context::with_cancel(context::background())
                    defer cancel()
                    let mutable never_live = function() -> boolean {
                        return false
                    }
                    let mutable a = new_agent_istio17860(TestProxy_istio17860 { live: never_live })
                    concurrently { function() {
                            a.run(ctx)
                        }() }
                    a.restart()
                    concurrently { a.restart() }
                    time::sleep(200 * time::NANOSECOND)
                }() }
            i += 1
        }
    }
}
