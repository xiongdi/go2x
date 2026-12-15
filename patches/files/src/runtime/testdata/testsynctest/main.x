// Copyright 2024 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import internal.synctest
import runtime
import runtime.metrics
import sync.atomic
import unsafe

function num_gc_cycles() -> uint64 {
    let mutable samples = ([metrics::Sample]) { metrics::Sample { name: "/gc/cycles/total:gc-cycles" } }
    metrics::read(samples)
    if samples[0].value.kind() == metrics::KIND_BAD {
        panic("metric not supported")
    }
    return samples[0].value.uint64()
}

export struct T {
    v: integer,
    p: unsafe::Pointer,
}

function main() {
    let mutable finalizer_ch: atomic::Pointer<Channel<struct {}>> = atomic::Pointer<Channel<struct {}>> {}
    let mutable cleanup_ch: atomic::Pointer<Channel<struct {}>> = atomic::Pointer<Channel<struct {}>> {}
    synctest::run(function() {
        {
            let mutable p = &T {}
            runtime::set_finalizer(p, function(_: &T) {
                let mutable ch = Channel<struct {}>::new()
                finalizer_ch.store(&ch)
            })
            runtime::add_cleanup(p, function(_: struct {}) {
                let mutable ch_1 = Channel<struct {}>::new()
                cleanup_ch.store(&ch_1)
            }, struct {} {})
        }
        let mutable starting_cycles = num_gc_cycles()
        let mutable ch1 = Channel<&T>::new()
        let mutable ch2 = Channel<&T>::new()
        defer close(ch1)
        concurrently { function() {
                for _ in ch1 {
                    ch2.send(&T {})
                }
            }() }
        const ITERATIONS = 1000
        for _ in ITERATIONS {
            for _ in 0..<1000 {
                let mutable v = &T {}
                runtime::set_finalizer(v, function(_: &T) {
                })
                ch1.send(v)
                ch2.receive()
            }
            synctest::wait()
            if (((num_gc_cycles() - starting_cycles) > 1) and (finalizer_ch.load() != nil)) and (cleanup_ch.load() != nil) {
                return
            }
        }
        println("finalizers/cleanups failed to run after", ITERATIONS, "cycles")
    })
    close(*finalizer_ch.load())
    close(*cleanup_ch.load())
    println("success")
}
