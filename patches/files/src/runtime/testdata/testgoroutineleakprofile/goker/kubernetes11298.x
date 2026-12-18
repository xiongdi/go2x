// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import os
import runtime.pprof
import sync
import time

function init() {
    register("Kubernetes11298", kubernetes11298)
}

export newtype Signal_kubernetes11298 = Channel<struct {}>

export function after_kubernetes11298(mutable f: () -> unit) -> Signal_kubernetes11298 {
    let mutable ch = Channel<struct {}>::new()
    concurrently { function() {
            defer close(ch)
            if f != nil {
                f()
            }
        }() }
    return (ch as Signal_kubernetes11298)
}

export function until_kubernetes11298(mutable f: () -> unit, mutable period: time::Duration, mutable stop_ch: Channel<struct {}>) {
    if f == nil {
        return
    }
    loop {
        wait race {
            stop_ch.receive() => {
                return
            }
            _ => {
            }
        }
        f()
        wait race {
            stop_ch.receive() => {
            }
            time::after(period).receive() => {
            }
        }
    }
}

struct Notifier_kubernetes11298 {
    lock: sync::Mutex,
    cond: &sync::Cond,
}

// abort will be closed no matter what
function (mutable n: &Notifier_kubernetes11298).service_loop(mutable abort: Channel<struct {}>) {
    n.lock.lock()
    defer n.lock.unlock()
    loop {
        wait race {
            abort.receive() => {
                return
            }
            _ => {
                let mutable ch = after_kubernetes11298(function() {
                    n.cond.wait()
                })
                wait race {
                    abort.receive() => {
                        n.cond.signal()
                        ch.receive()
                        return
                    }
                    ch.receive() => {
                    }
                }
            }
        }
    }
}

// abort will be closed no matter what
export function notify_kubernetes11298(mutable abort: Channel<struct {}>) {
    let mutable n = &Notifier_kubernetes11298 {}
    n.cond = sync::new_cond(&n.lock)
    let mutable finished = after_kubernetes11298(function() {
        until_kubernetes11298(function() {
            loop {
                wait race {
                    abort.receive() => {
                        return
                    }
                    _ => {
                        function() {
                            n.lock.lock()
                            defer n.lock.unlock()
                            n.cond.signal()
                        }()
                    }
                }
            }
        }, 0, abort)
    })
    until_kubernetes11298(function() {
        n.service_loop(finished)
    }, 0, abort)
}

export function kubernetes11298() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 1000 {
            concurrently { function() {
                    let mutable done = Channel<struct {}>::new()
                    let mutable notify_done = after_kubernetes11298(function() {
                        notify_kubernetes11298(done)
                    })
                    concurrently { function() {
                            defer close(done)
                            time::sleep(300 * time::NANOSECOND)
                        }() }
                    notify_done.receive()
                }() }
            i += 1
        }
    }
}
