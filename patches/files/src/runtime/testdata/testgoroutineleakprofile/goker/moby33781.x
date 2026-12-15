// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: moby
 * Issue or PR  : https://github.com/moby/moby/pull/33781
 * Buggy version: 33fd3817b0f5ca4b87f0a75c2bd583b4425d392b
 * fix commit-id: 67297ba0051d39be544009ba76abea14bc0be8a4
 * Flaky: 25/100
 */

module main

import context
import os
import runtime.pprof
import time

function init() {
    register("Moby33781", moby33781)
}

function monitor_moby33781(mutable stop: Channel<boolean>) {
    let mutable probe_interval = time::MILLISECOND
    let mutable probe_timeout = time::MILLISECOND
    loop {
        wait race {
            stop.receive() => {
                return
            }
            time::after(probe_interval).receive() => {
                let mutable results = Channel<boolean>::new()
                let (mutable ctx, mutable cancel_probe) = context::with_timeout(context::background(), probe_timeout)
                concurrently { function() {
                        results.send(true)
                        close(results)
                    }() }
                wait race {
                    stop.receive() => {
                        cancel_probe()
                        return
                    }
                    results.receive() => {
                        cancel_probe()
                    }
                    ctx.done().receive() => {
                        cancel_probe()
                        results.receive()
                    }
                }
            }
        }
    }
}

export function moby33781() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 100 {
            concurrently { function(mutable i_1: integer) {
                    let mutable stop = Channel<boolean>::new()
                    concurrently { monitor_moby33781(stop) }
                    concurrently { function() {
                            time::sleep((i_1 as time::Duration) * time::MILLISECOND)
                            stop.send(true)
                        }() }
                }(i) }
            i += 1
        }
    }
}
