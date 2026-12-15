// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: grpc
 * Issue or PR  : https://github.com/grpc/grpc-go/pull/1460
 * Buggy version: 7db1564ba1229bc42919bb1f6d9c4186f3aa8678
 * fix commit-id: e605a1ecf24b634f94f4eefdab10a9ada98b70dd
 * Flaky: 100/100
 */

module main

import os
import runtime
import runtime.pprof
import sync
import time

function init() {
    register("Grpc1460", grpc1460)
}

export struct Stream_grpc1460 {
}

struct Http2Client_grpc1460 {
    mu: sync::Mutex,
    awaken_keepalive: Channel<struct {}>,
    active_stream: [&Stream_grpc1460],
}

function (mutable t: &Http2Client_grpc1460).keepalive() {
    t.mu.lock()
    if t.active_stream.length() < 1 {
        t.awaken_keepalive.receive()
        runtime::gosched()
        t.mu.unlock()
    } else {
        t.mu.unlock()
    }
}

export function (mutable t: &Http2Client_grpc1460).new_stream() {
    t.mu.lock()
    runtime::gosched()
    t.active_stream = t.active_stream.appending(&Stream_grpc1460 {})
    if t.active_stream.length() == 1 {
        wait race {
            t.awaken_keepalive.send(struct {} {}) => {
            }
            _ => {
            }
        }
    }
    t.mu.unlock()
}

export function grpc1460() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 1000 {
            concurrently { function() {
                    let mutable client = &Http2Client_grpc1460 { awaken_keepalive: Channel<struct {}>::new() }
                    concurrently { client.keepalive() }
                    concurrently { client.new_stream() }
                }() }
            i += 1
        }
    }
}
