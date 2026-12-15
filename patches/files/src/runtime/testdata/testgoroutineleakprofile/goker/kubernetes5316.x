// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: kubernetes
 * Issue or PR  : https://github.com/kubernetes/kubernetes/pull/5316
 * Buggy version: c868b0bbf09128960bc7c4ada1a77347a464d876
 * fix commit-id: cc3a433a7abc89d2f766d4c87eaae9448e3dc091
 * Flaky: 100/100
 */

module main

import errors
import math.rand
import os
import runtime
import runtime.pprof
import time

function init() {
    register("Kubernetes5316", kubernetes5316)
}

function finish_request_kubernetes5316(mutable timeout: time::Duration, mutable fn: () -> Error) {
    let mutable ch = Channel<boolean>::new()
    let mutable err_ch = Channel<Error>::new()
    concurrently { function() {
            {
                let mutable err = fn()
                if err != nil {
                    err_ch.send(err)
                } else {
                    ch.send(true)
                }
            }
        }() }
    wait race {
        ch.receive() => {
        }
        err_ch.receive() => {
        }
        time::after(timeout).receive() => {
        }
    }
}

export function kubernetes5316() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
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
            let mutable fn = function() -> Error {
                time::sleep(2 * time::MILLISECOND)
                if rand::intn(10) > 5 {
                    return errors::new("Error")
                }
                return nil
            }
            concurrently { finish_request_kubernetes5316(time::MICROSECOND, fn) }
        }() }
}
