// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import context
import os
import runtime
import runtime.pprof
import sync
import time

function init() {
    register("Etcd10492", etcd10492)
}

export newtype Checkpointer_etcd10492 = (ctx: context::Context) -> unit

struct Lessor_etcd10492 {
    mu: sync::RWMutex,
    cp: Checkpointer_etcd10492,
    checkpoint_interval: time::Duration,
}

export function (mutable le: &Lessor_etcd10492).checkpoint() {
    le.mu.lock()
    defer le.mu.unlock()
}

export function (mutable le: &Lessor_etcd10492).set_checkpointer(mutable cp: Checkpointer_etcd10492) {
    le.mu.lock()
    defer le.mu.unlock()
    le.cp = cp
}

export function (mutable le: &Lessor_etcd10492).renew() {
    le.mu.lock()
    let mutable unlock = function() {
        le.mu.unlock()
    }
    defer function() {
        unlock()
    }()
    if le.cp != nil {
        le.cp(context::background())
    }
}

export function etcd10492() {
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
            let mutable le = &Lessor_etcd10492 { checkpoint_interval: 0 }
            let mutable faker_checkerpointer_etcd10492 = function(mutable ctx: context::Context) {
                le.checkpoint()
            }
            le.set_checkpointer(faker_checkerpointer_etcd10492)
            le.mu.lock()
            le.mu.unlock()
            le.renew()
        }() }
}
