// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: cockroach
 * Issue or PR  : https://github.com/cockroachdb/cockroach/pull/9935
 * Buggy version: 4df302cc3f03328395dc3fefbfba58b7718e4f2f
 * fix commit-id: ed6a100ba38dd51b0888b9a3d3ac6bdbb26c528c
 * Flaky: 100/100
 * Description: This leak is caused by acquiring l.mu.Lock() twice. The fix is
 * to release l.mu.Lock() before acquiring l.mu.Lock for the second time.
 */

module main

import errors
import math.rand
import os
import runtime.pprof
import sync
import time

function init() {
    register("Cockroach9935", cockroach9935)
}

struct LoggingT_cockroach9935 {
    mu: sync::Mutex,
}

function (mutable l: &LoggingT_cockroach9935).output_log_entry() {
    l.mu.lock()
    {
        let mutable err = l.create_file()
        if err != nil {
            l.exit(err)
        }
    }
    l.mu.unlock()
}

function (mutable l: &LoggingT_cockroach9935).create_file() -> Error {
    if (rand::intn(8) % 4) > 0 {
        return errors::new("")
    }
    return nil
}

function (mutable l: &LoggingT_cockroach9935).exit(mutable err: Error) {
    l.mu.lock()
    defer l.mu.unlock()
}

export function cockroach9935() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 100 {
            concurrently { function() {
                    let mutable l = &LoggingT_cockroach9935 {}
                    concurrently { l.output_log_entry() }
                }() }
            i += 1
        }
    }
}
