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
    register("Cockroach1462", cockroach1462)
}

export struct Stopper_cockroach1462 {
    stopper: Channel<struct {}>,
    stopped: Channel<struct {}>,
    stop_field: sync::WaitGroup,
    mu: sync::Mutex,
    drain: &sync::Cond,
    draining: boolean,
    num_tasks: integer,
}

export function new_stopper_cockroach1462() -> &Stopper_cockroach1462 {
    let mutable s = &Stopper_cockroach1462 { stopper: Channel<struct {}>::new(), stopped: Channel<struct {}>::new() }
    s.drain = sync::new_cond(&s.mu)
    return s
}

export function (mutable s: &Stopper_cockroach1462).run_worker(mutable f: () -> unit) {
    s.add_worker()
    concurrently { function() {
            defer s.set_stopped()
            f()
        }() }
}

export function (mutable s: &Stopper_cockroach1462).add_worker() {
    s.stop_field.add(1)
}

export function (mutable s: &Stopper_cockroach1462).start_task() -> boolean {
    s.mu.lock()
    runtime::gosched()
    defer s.mu.unlock()
    if s.draining {
        return false
    }
    s.num_tasks += 1
    return true
}

export function (mutable s: &Stopper_cockroach1462).finish_task() {
    s.mu.lock()
    runtime::gosched()
    defer s.mu.unlock()
    s.num_tasks -= 1
    s.drain.broadcast()
}

export function (mutable s: &Stopper_cockroach1462).set_stopped() {
    if s != nil {
        s.stop_field.done()
    }
}

export function (mutable s: &Stopper_cockroach1462).should_stop() -> Channel<struct {}> {
    if s == nil {
        return nil
    }
    return s.stopper
}

export function (mutable s: &Stopper_cockroach1462).quiesce() {
    s.mu.lock()
    runtime::gosched()
    defer s.mu.unlock()
    s.draining = true
    while s.num_tasks > 0 {
        s.drain.wait()
    }
}

export function (mutable s: &Stopper_cockroach1462).stop() {
    s.quiesce()
    close(s.stopper)
    s.stop_field.wait()
    s.mu.lock()
    runtime::gosched()
    defer s.mu.unlock()
    close(s.stopped)
}

newtype InterceptMessage_cockroach1462 = integer

struct LocalInterceptableTransport_cockroach1462 {
    mu: sync::Mutex,
    export events: Channel<InterceptMessage_cockroach1462>,
    stopper: &Stopper_cockroach1462,
}

export function (mutable lt: &LocalInterceptableTransport_cockroach1462).close() {
}

export interface Transport_cockroach1462 {
    function close()
}

export function new_local_interceptable_transport_cockroach1462(mutable stopper: &Stopper_cockroach1462) -> Transport_cockroach1462 {
    let mutable lt = &LocalInterceptableTransport_cockroach1462 { events: Channel<InterceptMessage_cockroach1462>::new(), stopper: stopper }
    lt.start()
    return lt
}

function (mutable lt: &LocalInterceptableTransport_cockroach1462).start() {
    lt.stopper.run_worker(function() {
        loop {
            wait race {
                lt.stopper.should_stop().receive() => {
                    return
                }
                _ => {
                    lt.events.send((0 as InterceptMessage_cockroach1462))
                }
            }
        }
    })
}

function process_events_until_cockroach1462(mutable ch: Channel<InterceptMessage_cockroach1462>, mutable stopper: &Stopper_cockroach1462) {
    loop {
        wait race {
            let (_, ok) = ch.receive() => {
                runtime::gosched()
                if not ok {
                    return
                }
            }
            stopper.should_stop().receive() => {
                return
            }
        }
    }
}

export function cockroach1462() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(2000 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i <= 1000 {
            concurrently { function() {
                    let mutable stopper = new_stopper_cockroach1462()
                    let mutable transport = assert_as<&LocalInterceptableTransport_cockroach1462>(new_local_interceptable_transport_cockroach1462(stopper))
                    stopper.run_worker(function() {
                        process_events_until_cockroach1462(transport.events, stopper)
                    })
                    stopper.stop()
                }() }
            i += 1
        }
    }
}
