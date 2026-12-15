// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: kubernetes
 * Issue or PR  : https://github.com/kubernetes/kubernetes/pull/6632
 * Buggy version: e597b41d939573502c8dda1dde7bf3439325fb5d
 * fix commit-id: 82afb7ab1fe12cf2efceede2322d082eaf5d5adc
 * Flaky: 4/100
 */

module main

import os
import runtime.pprof
import sync
import time

function init() {
    register("Kubernetes6632", kubernetes6632)
}

export struct Connection_kubernetes6632 {
    close_chan: Channel<boolean>,
}

struct IdleAwareFramer_kubernetes6632 {
    reset_chan: Channel<boolean>,
    write_lock: sync::Mutex,
    conn: &Connection_kubernetes6632,
}

function (mutable i: &IdleAwareFramer_kubernetes6632).monitor() {
    let mutable reset_chan = i.reset_chan
    label 'loop_:
    loop {
        wait race {
            i.conn.close_chan.receive() => {
                i.write_lock.lock()
                close(reset_chan)
                i.reset_chan = nil
                i.write_lock.unlock()
                break 'loop_
            }
        }
    }
}

export function (mutable i: &IdleAwareFramer_kubernetes6632).write_frame() {
    i.write_lock.lock()
    defer i.write_lock.unlock()
    if i.reset_chan == nil {
        return
    }
    i.reset_chan.send(true)
}

export function new_idle_aware_framer_kubernetes6632() -> &IdleAwareFramer_kubernetes6632 {
    return &IdleAwareFramer_kubernetes6632 { reset_chan: Channel<boolean>::new(), conn: &Connection_kubernetes6632 { close_chan: Channel<boolean>::new() } }
}

export function kubernetes6632() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 100 {
            concurrently { function() {
                    let mutable i_1 = new_idle_aware_framer_kubernetes6632()
                    concurrently { function() {
                            i_1.conn.close_chan.send(true)
                        }() }
                    concurrently { i_1.monitor() }
                    concurrently { i_1.write_frame() }
                }() }
            i += 1
        }
    }
}
