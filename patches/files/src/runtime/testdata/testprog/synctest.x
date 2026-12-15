// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import internal.synctest
import sync

function init() {
    register("SynctestCond/signal/no_bubble", function() {
        synctest_cond(function(mutable cond: &sync::Cond) {
            cond.signal()
        })
    })
    register("SynctestCond/broadcast/no_bubble", function() {
        synctest_cond(function(mutable cond_1: &sync::Cond) {
            cond_1.broadcast()
        })
    })
    register("SynctestCond/signal/other_bubble", function() {
        synctest_cond(function(mutable cond_2: &sync::Cond) {
            synctest::run(cond_2.signal)
        })
    })
    register("SynctestCond/broadcast/other_bubble", function() {
        synctest_cond(function(mutable cond_3: &sync::Cond) {
            synctest::run(cond_3.broadcast)
        })
    })
}

function synctest_cond(mutable f: (&sync::Cond) -> unit) {
    let mutable mu: sync::Mutex = sync::Mutex {}
    let mutable cond = sync::new_cond(&mu)
    let mutable readyc = Channel<struct {}>::new()
    let mutable wg: sync::WaitGroup = sync::WaitGroup {}
    defer wg.wait()
    wg.add(1)
    concurrently { function() {
            defer wg.done()
            synctest::run(function() {
                concurrently { function() {
                        mu.lock()
                        defer mu.unlock()
                        cond.wait()
                    }() }
                synctest::wait()
                readyc.receive()
                readyc.receive()
                cond.signal()
            })
        }() }
    readyc.send(struct {} {})
    f(cond)
}
