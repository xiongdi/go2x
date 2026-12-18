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
    register("Istio18454", istio18454)
}

const EVENT_CH_CAP_ISTIO18454 = 1024

export struct Worker_istio18454 {
    ctx: context::Context,
    ctx_cancel: context::CancelFunc,
}

export function (mutable w: &Worker_istio18454).start(mutable setup_fn: () -> unit, mutable run_fn: (c: context::Context) -> unit) {
    if setup_fn != nil {
        setup_fn()
    }
    concurrently { function() {
            run_fn(w.ctx)
        }() }
}

export function (mutable w: &Worker_istio18454).stop() {
    w.ctx_cancel()
}

export struct Strategy_istio18454 {
    timer: &time::Timer,
    timer_frequency: time::Duration,
    state_lock: sync::Mutex,
    reset_chan: Channel<struct {}>,
    worker: &Worker_istio18454,
    start_timer_fn: () -> unit,
}

export function (mutable s: &Strategy_istio18454).on_change() {
    s.state_lock.lock()
    if s.timer != nil {
        s.state_lock.unlock()
        s.reset_chan.send(struct {} {})
        return
    }
    s.start_timer_fn()
    s.state_lock.unlock()
}

function (mutable s: &Strategy_istio18454).start_timer() {
    s.timer = time::new_timer(s.timer_frequency)
    let mutable event_loop = function(mutable ctx: context::Context) {
        loop {
            wait race {
                s.timer.c.receive() => {
                }
                s.reset_chan.receive() => {
                    if not s.timer.stop() {
                        s.timer.c.receive()
                    }
                    s.timer.reset(s.timer_frequency)
                }
                ctx.done().receive() => {
                    s.timer.stop()
                    return
                }
            }
        }
    }
    s.worker.start(nil, event_loop)
}

export function (mutable s: &Strategy_istio18454).close() {
    s.worker.stop()
}

export newtype Event_istio18454 = integer

export struct Processor_istio18454 {
    state_strategy: &Strategy_istio18454,
    worker: &Worker_istio18454,
    event_ch: Channel<Event_istio18454>,
}

function (mutable p: &Processor_istio18454).process_event() {
    p.state_strategy.on_change()
}

export function (mutable p: &Processor_istio18454).start() {
    let mutable setup_fn = function() {
        {
            let mutable i = 0
            while i < EVENT_CH_CAP_ISTIO18454 {
                p.event_ch.send((0 as Event_istio18454))
                i += 1
            }
        }
    }
    let mutable run_fn = function(mutable ctx: context::Context) {
        defer function() {
            p.state_strategy.close()
        }()
        loop {
            wait race {
                ctx.done().receive() => {
                    return
                }
                p.event_ch.receive() => {
                    p.process_event()
                }
            }
        }
    }
    p.worker.start(setup_fn, run_fn)
}

export function (mutable p: &Processor_istio18454).stop() {
    p.worker.stop()
}

export function new_worker_istio18454() -> &Worker_istio18454 {
    let mutable worker = &Worker_istio18454 {}
    (worker.ctx, worker.ctx_cancel) = context::with_cancel(context::background())
    return worker
}

export function istio18454() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 100 {
            concurrently { function() {
                    let mutable state_strategy = &Strategy_istio18454 { timer_frequency: time::NANOSECOND, reset_chan: Channel<struct {}>::new(1), worker: new_worker_istio18454() }
                    state_strategy.start_timer_fn = state_strategy.start_timer
                    let mutable p = &Processor_istio18454 { state_strategy: state_strategy, worker: new_worker_istio18454(), event_ch: Channel<Event_istio18454>::new(EVENT_CH_CAP_ISTIO18454) }
                    p.start()
                    defer p.stop()
                }() }
            i += 1
        }
    }
}
