// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: grpc-go
 * Issue or PR  : https://github.com/grpc/grpc-go/pull/660
 * Buggy version: db85417dd0de6cc6f583672c6175a7237e5b5dd2
 * fix commit-id: ceacfbcbc1514e4e677932fd55938ac455d182fb
 * Flaky: 100/100
 */

module main

import math.rand
import os
import runtime
import runtime.pprof

function init() {
    register("Grpc660", grpc660)
}

struct BenchmarkClient_grpc660 {
    stop: Channel<boolean>,
}

function (mutable bc: &BenchmarkClient_grpc660).do_close_loop_unary() {
    loop {
        let mutable done = Channel<boolean>::new()
        concurrently { function() {
                if rand::intn(10) > 7 {
                    done.send(false)
                    return
                }
                done.send(true)
            }() }
        wait race {
            bc.stop.receive() => {
                return
            }
            done.receive() => {
            }
        }
    }
}

export function grpc660() {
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
            let mutable bc = &BenchmarkClient_grpc660 { stop: Channel<boolean>::new() }
            concurrently { bc.do_close_loop_unary() }
            concurrently { function() {
                    bc.stop.send(true)
                }() }
        }() }
}
