// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import os
import runtime.pprof
import sync
import sync.atomic
import time

function init() {
    register("Cockroach1055", cockroach1055)
}

export struct Stopper_cockroach1055 {
    stopper: Channel<struct {}>,
    stop_field: sync::WaitGroup,
    mu: sync::Mutex,
    draining: int32,
    drain: sync::WaitGroup,
}

export function (mutable s: &Stopper_cockroach1055).add_worker() {
    s.stop_field.add(1)
}

export function (mutable s: &Stopper_cockroach1055).should_stop() -> Channel<struct {}> {
    if s == nil {
        return nil
    }
    return s.stopper
}

export function (mutable s: &Stopper_cockroach1055).set_stopped() {
    if s != nil {
        s.stop_field.done()
    }
}

export function (mutable s: &Stopper_cockroach1055).quiesce() {
    s.mu.lock()
    defer s.mu.unlock()
    atomic::store_int32(&s.draining, 1)
    s.drain.wait()
    atomic::store_int32(&s.draining, 0)
}

export function (mutable s: &Stopper_cockroach1055).stop() {
    s.mu.lock()
    defer s.mu.unlock()
    atomic::store_int32(&s.draining, 1)
    s.drain.wait()
    close(s.stopper)
    s.stop_field.wait()
}

export function (mutable s: &Stopper_cockroach1055).start_task() -> boolean {
    if atomic::load_int32(&s.draining) == 0 {
        s.mu.lock()
        defer s.mu.unlock()
        s.drain.add(1)
        return true
    }
    return false
}

export function new_stopper_cockroach1055() -> &Stopper_cockroach1055 {
    return &Stopper_cockroach1055 { stopper: Channel<struct {}>::new() }
}

export function cockroach1055() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i <= 1000 {
            concurrently { function() {
                    let mutable stoppers: [&Stopper_cockroach1055] = nil
                    {
                        let mutable i_1 = 0
                        while i_1 < 2 {
                            stoppers = stoppers.appending(new_stopper_cockroach1055())
                            i_1 += 1
                        }
                    }
                    for i_2 in 0..<stoppers.length() {
                        let mutable s = stoppers[i_2]
                        s.add_worker()
                        concurrently { function() {
                                s.start_task()
                                s.should_stop().receive()
                                s.set_stopped()
                            }() }
                    }
                    let mutable done = Channel<struct {}>::new()
                    concurrently { function() {
                            for s_1 in stoppers {
                                s_1.quiesce()
                            }
                            for s_2 in stoppers {
                                s_2.stop()
                            }
                            close(done)
                        }() }
                    done.receive()
                }() }
            i += 1
        }
    }
}
