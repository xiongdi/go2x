// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import os
import runtime
import runtime.pprof
import sync

function init() {
    register("NilRecv", nil_recv)
    register("NilSend", nil_send)
    register("SelectNoCases", select_no_cases)
    register("SelectNoCasesMain", select_no_cases_main)
    register("ChanRecv", chan_recv)
    register("ChanSend", chan_send)
    register("Select", select)
    register("WaitGroup", wait_group)
    register("MutexStack", mutex_stack)
    register("MutexHeap", mutex_heap)
    register("RWMutexRLock", rw_mutexr_lock)
    register("RWMutexLock", rw_mutex_lock)
    register("Cond", cond)
    register("Mixed", mixed)
    register("NoLeakGlobal", no_leak_global)
}

export function nil_recv() {
    let mutable prof = pprof::lookup("goroutineleak")
    concurrently { function() {
            let mutable c: Channel<integer> = nil
            c.receive()
            panic("should not be reached")
        }() }
    {
        let mutable i = 0
        while i < YIELD_COUNT {
            runtime::gosched()
            i += 1
        }
    }
    prof.write_to(os::stdout, 2)
}

export function nil_send() {
    let mutable prof = pprof::lookup("goroutineleak")
    concurrently { function() {
            let mutable c: Channel<integer> = nil
            c.send(0)
            panic("should not be reached")
        }() }
    {
        let mutable i = 0
        while i < YIELD_COUNT {
            runtime::gosched()
            i += 1
        }
    }
    prof.write_to(os::stdout, 2)
}

export function chan_recv() {
    let mutable prof = pprof::lookup("goroutineleak")
    concurrently { function() {
            Channel<integer>::new().receive()
            panic("should not be reached")
        }() }
    {
        let mutable i = 0
        while i < YIELD_COUNT {
            runtime::gosched()
            i += 1
        }
    }
    prof.write_to(os::stdout, 2)
}

export function select_no_cases() {
    let mutable prof = pprof::lookup("goroutineleak")
    concurrently { function() {
            wait race {
            }
            panic("should not be reached")
        }() }
    {
        let mutable i = 0
        while i < YIELD_COUNT {
            runtime::gosched()
            i += 1
        }
    }
    prof.write_to(os::stdout, 2)
}

export function select_no_cases_main() {
    let mutable prof = pprof::lookup("goroutineleak")
    let mutable ch_1 = Channel<integer>::new()
    concurrently { function() {
            ch_1.receive()
        }() }
    concurrently { function() {
            {
                let mutable i = 0
                while i < YIELD_COUNT {
                    runtime::gosched()
                    i += 1
                }
            }
            prof.write_to(os::stdout, 2)
            os::exit(0)
        }() }
    wait race {
    }
}

export function chan_send() {
    let mutable prof = pprof::lookup("goroutineleak")
    concurrently { function() {
            Channel<integer>::new().send(0)
            panic("should not be reached")
        }() }
    {
        let mutable i = 0
        while i < YIELD_COUNT {
            runtime::gosched()
            i += 1
        }
    }
    prof.write_to(os::stdout, 2)
}

export function select() {
    let mutable prof = pprof::lookup("goroutineleak")
    concurrently { function() {
            wait race {
                Channel<integer>::new().send(0) => {
                }
                Channel<integer>::new().receive() => {
                }
            }
            panic("should not be reached")
        }() }
    {
        let mutable i = 0
        while i < YIELD_COUNT {
            runtime::gosched()
            i += 1
        }
    }
    prof.write_to(os::stdout, 2)
}

export function wait_group() {
    let mutable prof = pprof::lookup("goroutineleak")
    concurrently { function() {
            let mutable wg: sync::WaitGroup = sync::WaitGroup {}
            wg.add(1)
            wg.wait()
            panic("should not be reached")
        }() }
    {
        let mutable i = 0
        while i < YIELD_COUNT {
            runtime::gosched()
            i += 1
        }
    }
    prof.write_to(os::stdout, 2)
}

export function mutex_stack() {
    let mutable prof = pprof::lookup("goroutineleak")
    {
        let mutable i = 0
        while i < 1000 {
            concurrently { function() {
                    let mutable mu: sync::Mutex = sync::Mutex {}
                    mu.lock()
                    mu.lock()
                    panic("should not be reached")
                }() }
            i += 1
        }
    }
    {
        let mutable i_1 = 0
        while i_1 < YIELD_COUNT {
            runtime::gosched()
            i_1 += 1
        }
    }
    prof.write_to(os::stdout, 2)
}

export function mutex_heap() {
    let mutable prof = pprof::lookup("goroutineleak")
    {
        let mutable i = 0
        while i < 1000 {
            concurrently { function() {
                    let mutable mu = &sync::Mutex {}
                    concurrently { function() {
                            mu.lock()
                            mu.lock()
                            panic("should not be reached")
                        }() }
                }() }
            i += 1
        }
    }
    {
        let mutable i_1 = 0
        while i_1 < YIELD_COUNT {
            runtime::gosched()
            i_1 += 1
        }
    }
    prof.write_to(os::stdout, 2)
}

export function rw_mutexr_lock() {
    let mutable prof = pprof::lookup("goroutineleak")
    concurrently { function() {
            let mutable mu = &sync::RWMutex {}
            mu.lock()
            mu.r_lock()
            panic("should not be reached")
        }() }
    {
        let mutable i = 0
        while i < YIELD_COUNT {
            runtime::gosched()
            i += 1
        }
    }
    prof.write_to(os::stdout, 2)
}

export function rw_mutex_lock() {
    let mutable prof = pprof::lookup("goroutineleak")
    concurrently { function() {
            let mutable mu = &sync::RWMutex {}
            mu.lock()
            mu.lock()
            panic("should not be reached")
        }() }
    {
        let mutable i = 0
        while i < YIELD_COUNT {
            runtime::gosched()
            i += 1
        }
    }
    prof.write_to(os::stdout, 2)
}

export function cond() {
    let mutable prof = pprof::lookup("goroutineleak")
    concurrently { function() {
            let mutable cond_1 = sync::new_cond(&sync::Mutex {})
            cond_1.l.lock()
            cond_1.wait()
            panic("should not be reached")
        }() }
    {
        let mutable i = 0
        while i < YIELD_COUNT {
            runtime::gosched()
            i += 1
        }
    }
    prof.write_to(os::stdout, 2)
}

export function mixed() {
    let mutable prof = pprof::lookup("goroutineleak")
    concurrently { function() {
            let mutable ch_1 = Channel<integer>::new()
            let mutable wg = sync::WaitGroup {}
            wg.add(1)
            concurrently { function() {
                    ch_1.send(0)
                    wg.done()
                    panic("should not be reached")
                }() }
            wg.wait()
            ch_1.receive()
            panic("should not be reached")
        }() }
    {
        let mutable i = 0
        while i < YIELD_COUNT {
            runtime::gosched()
            i += 1
        }
    }
    prof.write_to(os::stdout, 2)
}

let mutable ch = Channel<integer>::new()

// No leak should be reported by this test
export function no_leak_global() {
    let mutable prof = pprof::lookup("goroutineleak")
    concurrently { function() {
            ch.receive()
        }() }
    {
        let mutable i = 0
        while i < YIELD_COUNT {
            runtime::gosched()
            i += 1
        }
    }
    prof.write_to(os::stdout, 2)
}
