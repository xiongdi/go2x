// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: cockroach
 * Issue or PR  : https://github.com/cockroachdb/cockroach/pull/10790
 * Buggy version: 96b5452557ebe26bd9d85fe7905155009204d893
 * fix commit-id: f1a5c19125c65129b966fbdc0e6408e8df214aba
 * Flaky: 28/100
 * Description:
 *   It is possible that a message from ctxDone will make the function beginCmds
 * returns without draining the channel ch, so that goroutines created by anonymous
 * function will leak.
 */

module main

import context
import os
import runtime.pprof
import time

function init() {
    register("Cockroach10790", cockroach10790)
}

export struct Replica_cockroach10790 {
    chans: [Channel<boolean>],
}

function (mutable r: &Replica_cockroach10790).begin_cmds(mutable ctx: context::Context) {
    let mutable ctx_done = ctx.done()
    for ch in r.chans {
        wait race {
            ch.receive() => {
            }
            ctx_done.receive() => {
                concurrently { function() {
                        for ch_1 in r.chans {
                            ch_1.receive()
                        }
                    }() }
            }
        }
    }
}

function (mutable r: &Replica_cockroach10790).send_chans(mutable ctx: context::Context) {
    for ch in r.chans {
        wait race {
            ch.send(true) => {
            }
            ctx.done().receive() => {
                return
            }
        }
    }
}

export function new_replica_cockroach10790() -> &Replica_cockroach10790 {
    let mutable r = &Replica_cockroach10790 {}
    r.chans = r.chans.appending(Channel<boolean>::new()).appending(Channel<boolean>::new())
    return r
}

export function cockroach10790() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 100 {
            concurrently { function() {
                    let mutable r = new_replica_cockroach10790()
                    let (mutable ctx, mutable cancel) = context::with_cancel(context::background())
                    concurrently { r.send_chans(ctx) }
                    concurrently { r.begin_cmds(ctx) }
                    concurrently { cancel() }
                }() }
            i += 1
        }
    }
}
