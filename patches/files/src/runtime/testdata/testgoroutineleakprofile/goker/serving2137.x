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
    register("Serving2137", serving2137)
}

struct Token_serving2137 {
}

struct Request_serving2137 {
    lock: &sync::Mutex,
    accepted: Channel<boolean>,
}

export struct Breaker_serving2137 {
    pending_requests: Channel<Token_serving2137>,
    active_requests: Channel<Token_serving2137>,
}

export function (mutable b: &Breaker_serving2137).maybe(mutable thunk: () -> unit) -> boolean {
    let mutable t: Token_serving2137 = Token_serving2137 {}
    wait race {
        _ => {
            return false
        }
        b.pending_requests.send(t) => {
            b.active_requests.send(t)
            defer function() {
                b.active_requests.receive()
                runtime::gosched()
                b.pending_requests.receive()
            }()
            thunk()
            return true
        }
    }
}

function (mutable b: &Breaker_serving2137).concurrent_request() -> Request_serving2137 {
    let mutable r = Request_serving2137 { lock: &sync::Mutex {}, accepted: Channel<boolean>::new(1) }
    r.lock.lock()
    let mutable start: sync::WaitGroup = sync::WaitGroup {}
    start.add(1)
    concurrently { function() {
            start.done()
            runtime::gosched()
            let mutable ok = b.maybe(function() {
                r.lock.lock()
                runtime::gosched()
                r.lock.unlock()
            })
            r.accepted.send(ok)
        }() }
    start.wait()
    return r
}

// Perform n requests against the breaker, returning mutexes for each
// request which succeeded, and a slice of bools for all requests.
function (mutable b: &Breaker_serving2137).concurrent_requests(mutable n: integer) -> [Request_serving2137] {
    let mutable requests = ([Request_serving2137])::with_length(n)
    for i in 0..<requests.length() {
        requests[i] = b.concurrent_request()
    }
    return requests
}

export function new_breaker_serving2137(mutable queue_depth: int32, mutable max_concurrency: int32) -> &Breaker_serving2137 {
    return &Breaker_serving2137 { pending_requests: Channel<Token_serving2137>::new(queue_depth + max_concurrency), active_requests: Channel<Token_serving2137>::new(max_concurrency) }
}

function unlock_serving2137(mutable req: Request_serving2137) {
    req.lock.unlock()
    runtime::gosched()
    let mutable ok = req.accepted.receive()
    runtime::gosched()
    req.accepted.send(ok)
}

function unlock_all_serving2137(mutable requests: [Request_serving2137]) {
    for lc in requests {
        unlock_serving2137(lc)
    }
}

export function serving2137() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 1000 {
            concurrently { function() {
                    let mutable b = new_breaker_serving2137(1, 1)
                    let mutable locks = b.concurrent_requests(2)
                    unlock_all_serving2137(locks)
                }() }
            i += 1
        }
    }
}
