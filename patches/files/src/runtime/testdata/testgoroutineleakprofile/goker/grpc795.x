// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import os
import runtime.pprof
import sync
import time

function init() {
    register("Grpc795", grpc795)
}

export struct Server_grpc795 {
    mu: sync::Mutex,
    drain: boolean,
}

export function (mutable s: &Server_grpc795).graceful_stop() {
    s.mu.lock()
    if s.drain {
        s.mu.lock()
        return
    }
    s.drain = true
    s.mu.unlock()
}

export function (mutable s: &Server_grpc795).serve() {
    s.mu.lock()
    s.mu.unlock()
}

export function new_server_grpc795() -> &Server_grpc795 {
    return &Server_grpc795 {}
}

struct Test_grpc795 {
    srv: &Server_grpc795,
}

function (mutable te: &Test_grpc795).start_server() {
    let mutable s = new_server_grpc795()
    te.srv = s
    concurrently { s.serve() }
}

function new_test_grpc795() -> &Test_grpc795 {
    return &Test_grpc795 {}
}

function test_server_graceful_stop_idempotent_grpc795() {
    let mutable te = new_test_grpc795()
    te.start_server()
    {
        let mutable i = 0
        while i < 3 {
            te.srv.graceful_stop()
            i += 1
        }
    }
}

export function grpc795() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 100 {
            concurrently { test_server_graceful_stop_idempotent_grpc795() }
            i += 1
        }
    }
}
