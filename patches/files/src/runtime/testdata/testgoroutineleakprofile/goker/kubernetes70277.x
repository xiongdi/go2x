// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import os
import runtime.pprof
import time

function init() {
    register("Kubernetes70277", kubernetes70277)
}

export newtype WaitFunc_kubernetes70277 = (done: Channel<struct {}>) -> Channel<struct {}>

export newtype ConditionFunc_kubernetes70277 = () -> (boolean, Error)

export function wait_for_kubernetes70277(mutable wait_: WaitFunc_kubernetes70277, mutable fn: ConditionFunc_kubernetes70277, mutable done: Channel<struct {}>) -> Error {
    let mutable c = wait_(done)
    loop {
        let (_, mutable open) = c.receive()
        let (mutable ok, mutable err) = fn()
        if err != nil {
            return err
        }
        if ok {
            return nil
        }
        if not open {
            break
        }
    }
    return nil
}

function poller_kubernetes70277(mutable interval: time::Duration, mutable timeout: time::Duration) -> WaitFunc_kubernetes70277 {
    return (function(mutable done: Channel<struct {}>) -> Channel<struct {}> {
        let mutable ch = Channel<struct {}>::new()
        concurrently { function() {
                defer close(ch)
                let mutable tick = time::new_ticker(interval)
                defer tick.stop()
                let mutable after: Channel<time::Time> = nil
                if timeout != 0 {
                    let mutable timer = time::new_timer(timeout)
                    after = timer.c
                    defer timer.stop()
                }
                loop {
                    wait race {
                        tick.c.receive() => {
                            wait race {
                                ch.send(struct {} {}) => {
                                }
                                _ => {
                                }
                            }
                        }
                        after.receive() => {
                            return
                        }
                        done.receive() => {
                            return
                        }
                    }
                }
            }() }
        return ch
    } as WaitFunc_kubernetes70277)
}

export function kubernetes70277() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 1000 {
            concurrently { function() {
                    let mutable stop_ch = Channel<struct {}>::new()
                    defer close(stop_ch)
                    let mutable wait_func = poller_kubernetes70277(time::MILLISECOND, 80 * time::MILLISECOND)
                    let mutable done_ch: Channel<struct {}> = nil
                    wait_for_kubernetes70277(function(mutable done: Channel<struct {}>) -> Channel<struct {}> {
                        done_ch = done
                        return wait_func(done)
                    }, function() -> (boolean, Error) {
                        time::sleep(10 * time::MILLISECOND)
                        return (true, nil)
                    }, stop_ch)
                    done_ch.receive()
                }() }
            i += 1
        }
    }
}
