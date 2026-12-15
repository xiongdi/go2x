// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: moby
 * Issue or PR  : https://github.com/moby/moby/pull/36114
 * Buggy version: 6d4d3c52ae7c3f910bfc7552a2a673a8338e5b9f
 * fix commit-id: a44fcd3d27c06aaa60d8d1cbce169f0d982e74b1
 * Flaky: 100/100
 */

module main

import os
import runtime.pprof
import sync
import time

function init() {
    register("Moby36114", moby36114)
}

struct ServiceVM_moby36114 {
    export sync::Mutex,
}

function (mutable svm: &ServiceVM_moby36114).hot_add_vh_ds_at_start() {
    svm.lock()
    defer svm.unlock()
    svm.hot_remove_vh_ds_at_start()
}

function (mutable svm: &ServiceVM_moby36114).hot_remove_vh_ds_at_start() {
    svm.lock()
    defer svm.unlock()
}

export function moby36114() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 100 {
            concurrently { function() {
                    let mutable s = &ServiceVM_moby36114 {}
                    concurrently { s.hot_add_vh_ds_at_start() }
                }() }
            i += 1
        }
    }
}
