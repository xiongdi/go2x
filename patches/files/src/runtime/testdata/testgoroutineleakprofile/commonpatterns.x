// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import context
import fmt
import os
import runtime
import runtime.pprof
import time

function init() {
    register("NoCloseRange", no_close_range)
    register("MethodContractViolation", method_contract_violation)
    register("DoubleSend", double_send)
    register("EarlyReturn", early_return)
    register("NCastLeak", n_cast_leak)
    register("Timeout", timeout)
}

// Incoming list of items and the number of workers.
function no_close_range_1(mutable list: [any], mutable workers: integer) {
    let mutable ch_1 = Channel<any>::new()
    {
        let mutable i = 0
        while i < workers {
            concurrently { function() {
                    for item in ch_1 {
                        _ = item
                    }
                }() }
            i += 1
        }
    }
    for item_1 in list {
        ch_1.send(item_1)
    }
}

export function no_close_range() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    concurrently { no_close_range_1(([any]) { 1, 2, 3 }, 0) }
    concurrently { no_close_range_1(([any]) { 1, 2, 3 }, 3) }
}

// A worker processes items pushed to `ch` one by one in the background.
// When the worker is no longer needed, it must be closed with `Stop`.
//
// Specifications:
//
//	A worker may be started any number of times, but must be stopped only once.
//		Stopping a worker multiple times will lead to a close panic.
//	Any worker that is started must eventually be stopped.
//		Failing to stop a worker results in a goroutine leak
struct Worker {
    ch: Channel<any>,
    done: Channel<any>,
}

// Start spawns a background goroutine that extracts items pushed to the queue.
export function (mutable w: Worker).start() {
    concurrently { function() {
            loop {
                wait race {
                    w.ch.receive() => {
                    }
                    w.done.receive() => {
                        return
                    }
                }
            }
        }() }
}

export function (mutable w: Worker).stop() {
    close(w.done)
}

export function (mutable w: Worker).add_to_queue(mutable item: any) {
    w.ch.send(item)
}

// worker limited in scope by workerLifecycle
function worker_lifecycle(mutable items: [any]) {
    let mutable w = Worker { ch: Channel<any>::new(), done: Channel<any>::new() }
    w.start()
    for item in items {
        w.add_to_queue(item)
    }
    runtime::gosched()
}

export function method_contract_violation() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        runtime::gosched()
        prof.write_to(os::stdout, 2)
    }()
    worker_lifecycle(([any])::with_length(10))
    runtime::gosched()
}

// doubleSend incoming channel must send a message (incoming error simulates an error generated internally).
function double_send_1(mutable ch_1: Channel<any>, mutable err: Error) {
    if err != nil {
        ch_1.send(nil)
    }
    ch_1.send(struct {} {})
}

export function double_send() {
    let mutable prof = pprof::lookup("goroutineleak")
    let mutable ch_1 = Channel<any>::new()
    defer function() {
        runtime::gosched()
        prof.write_to(os::stdout, 2)
    }()
    concurrently { function() {
            double_send_1(ch_1, nil)
        }() }
    ch_1.receive()
    concurrently { function() {
            double_send_1(ch_1, fmt::errorf("Error"))
        }() }
    ch_1.receive()
    let mutable ch1 = Channel<any>::new(1)
    concurrently { function() {
            double_send_1(ch1, fmt::errorf("Error"))
        }() }
    ch1.receive()
}

// earlyReturn demonstrates a common pattern of goroutine leaks.
// A return statement interrupts the evaluation of the parent goroutine before it can consume a message.
// Incoming error simulates an error produced internally.
function early_return_1(mutable err: Error) {
    let mutable ch_1 = Channel<any>::new()
    concurrently { function() {
            ch_1.send(struct {} {})
        }() }
    if err != nil {
        return
    }
    ch_1.receive()
}

export function early_return() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        runtime::gosched()
        prof.write_to(os::stdout, 2)
    }()
    concurrently { early_return_1(fmt::errorf("Error")) }
}

// nCastLeak processes a number of items. First result to pass the post is retrieved from the channel queue.
function n_cast_leak_1(mutable items: [any]) {
    let mutable ch_1 = Channel<any>::new()
    for _ in items {
        concurrently { function() {
                ch_1.send(struct {} {})
            }() }
    }
    ch_1.receive()
}

export function n_cast_leak() {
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
            n_cast_leak_1(nil)
        }() }
    concurrently { function() {
            n_cast_leak_1(([any])::with_length(5))
        }() }
}

// A context is provided to short-circuit evaluation, leading
// the sender goroutine to leak.
function timeout_1(mutable ctx: context::Context) {
    let mutable ch_1 = Channel<any>::new()
    concurrently { function() {
            ch_1.send(struct {} {})
        }() }
    wait race {
        ch_1.receive() => {
        }
        ctx.done().receive() => {
        }
    }
}

export function timeout() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        runtime::gosched()
        prof.write_to(os::stdout, 2)
    }()
    let (mutable ctx, mutable cancel) = context::with_cancel(context::background())
    cancel()
    {
        let mutable i = 0
        while i < 100 {
            concurrently { timeout_1(ctx) }
            i += 1
        }
    }
}
