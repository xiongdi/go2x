// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import os
import runtime
import runtime.pprof
import sync
import time

function init() {
    register("Kubernetes26980", kubernetes26980)
}

struct ProcessorListener_kubernetes26980 {
    lock: sync::RWMutex,
    cond: sync::Cond,
    pending_notifications: [any],
}

function (mutable p: &ProcessorListener_kubernetes26980).add(mutable notification: any) {
    p.lock.lock()
    defer p.lock.unlock()
    p.pending_notifications = p.pending_notifications.appending(notification)
    p.cond.broadcast()
}

function (mutable p: &ProcessorListener_kubernetes26980).pop(mutable stop_ch: Channel<struct {}>) {
    p.lock.lock()
    runtime::gosched()
    defer p.lock.unlock()
    loop {
        while p.pending_notifications.length() == 0 {
            wait race {
                stop_ch.receive() => {
                    return
                }
                _ => {
                }
            }
            p.cond.wait()
        }
        wait race {
            stop_ch.receive() => {
                return
            }
        }
    }
}

function new_process_listener_kubernetes26980() -> &ProcessorListener_kubernetes26980 {
    let mutable ret = &ProcessorListener_kubernetes26980 { pending_notifications: ([any])::with_length(0) }
    ret.cond.l = &ret.lock
    return ret
}

export function kubernetes26980() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 3000 {
            concurrently { function() {
                    let mutable pl = new_process_listener_kubernetes26980()
                    let mutable stop_ch = Channel<struct {}>::new()
                    defer close(stop_ch)
                    pl.add(1)
                    runtime::gosched()
                    concurrently { pl.pop(stop_ch) }
                    let mutable result_ch = Channel<struct {}>::new()
                    concurrently { function() {
                            pl.lock.lock()
                            close(result_ch)
                        }() }
                    runtime::gosched()
                    result_ch.receive()
                    pl.lock.unlock()
                }() }
            i += 1
        }
    }
}
