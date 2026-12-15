// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import os
import runtime
import runtime.pprof

function init() {
    register("Cockroach25456", cockroach25456)
}

export struct Stopper_cockroach25456 {
    quiescer: Channel<struct {}>,
}

export function (mutable s: &Stopper_cockroach25456).should_quiesce() -> Channel<struct {}> {
    if s == nil {
        return nil
    }
    return s.quiescer
}

export function new_stopper_cockroach25456() -> &Stopper_cockroach25456 {
    return &Stopper_cockroach25456 { quiescer: Channel<struct {}>::new() }
}

export struct Store_cockroach25456 {
    stopper_field: &Stopper_cockroach25456,
    consistency_queue: &ConsistencyQueue_cockroach25456,
}

export function (mutable s: &Store_cockroach25456).stopper() -> &Stopper_cockroach25456 {
    return s.stopper_field
}

export struct Replica_cockroach25456 {
    store: &Store_cockroach25456,
}

export function new_replica_cockroach25456(mutable store: &Store_cockroach25456) -> &Replica_cockroach25456 {
    return &Replica_cockroach25456 { store: store }
}

struct ConsistencyQueue_cockroach25456 {
}

function (mutable q: &ConsistencyQueue_cockroach25456).process(mutable repl: &Replica_cockroach25456) {
    repl.store.stopper().should_quiesce().receive()
}

function new_consistency_queue_cockroach25456() -> &ConsistencyQueue_cockroach25456 {
    return &ConsistencyQueue_cockroach25456 {}
}

struct TestContext_cockroach25456 {
    store: &Store_cockroach25456,
    repl: &Replica_cockroach25456,
}

export function (mutable tc: &TestContext_cockroach25456).start_with_store_config(mutable stopper: &Stopper_cockroach25456) {
    if tc.store == nil {
        tc.store = &Store_cockroach25456 { consistency_queue: new_consistency_queue_cockroach25456() }
    }
    tc.store.stopper_field = stopper
    tc.repl = new_replica_cockroach25456(tc.store)
}

export function cockroach25456() {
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
            let mutable stopper = new_stopper_cockroach25456()
            let mutable tc = TestContext_cockroach25456 {}
            tc.start_with_store_config(stopper)
            {
                let mutable i_1 = 0
                while i_1 < 2 {
                    tc.store.consistency_queue.process(tc.repl)
                    i_1 += 1
                }
            }
        }() }
}
