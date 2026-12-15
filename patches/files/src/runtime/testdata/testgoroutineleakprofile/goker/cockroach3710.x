// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: cockroach
 * Issue or PR  : https://github.com/cockroachdb/cockroach/pull/3710
 * Buggy version: 4afdd4860fd7c3bd9e92489f84a95e5cc7d11a0d
 * fix commit-id: cb65190f9caaf464723e7d072b1f1b69a044ef7b
 * Flaky: 2/100
 */

module main

import os
import runtime
import runtime.pprof
import sync
import time
import unsafe

function init() {
    register("Cockroach3710", cockroach3710)
}

export struct Store_cockroach3710 {
    raft_log_queue: &BaseQueue,
    replicas: {integer: &Replica_cockroach3710},
    mu: struct { export sync::RWMutex },
}

export function (mutable s: &Store_cockroach3710).force_raft_log_scan_and_process() {
    s.mu.r_lock()
    runtime::gosched()
    for r in s.replicas.values() {
        s.raft_log_queue.maybe_add(r)
    }
    s.mu.r_unlock()
}

export function (mutable s: &Store_cockroach3710).raft_status() {
    s.mu.r_lock()
    defer s.mu.r_unlock()
}

function (mutable s: &Store_cockroach3710).process_raft() {
    concurrently { function() {
            loop {
                let mutable replicas: [&Replica_cockroach3710] = nil
                s.mu.lock()
                for r in s.replicas.values() {
                    replicas = replicas.appending(r)
                }
                s.mu.unlock()
                break
            }
        }() }
}

export struct Replica_cockroach3710 {
    store: &Store_cockroach3710,
}

struct BaseQueue {
    export sync::Mutex,
    impl: &RaftLogQueue,
}

export function (mutable bq: &BaseQueue).maybe_add(mutable repl: &Replica_cockroach3710) {
    bq.lock()
    defer bq.unlock()
    bq.impl.should_queue(repl)
}

struct RaftLogQueue {
}

function (mutable self_recv: &RaftLogQueue).should_queue(mutable r: &Replica_cockroach3710) {
    get_truncatable_indexes(r)
}

function get_truncatable_indexes(mutable r: &Replica_cockroach3710) {
    r.store.raft_status()
}

export function new_store_cockroach3710() -> &Store_cockroach3710 {
    let mutable rlq = &RaftLogQueue {}
    let mutable bq = &BaseQueue { impl: rlq }
    let mutable store = &Store_cockroach3710 { raft_log_queue: bq, replicas: ({integer: &Replica_cockroach3710})::new() }
    let mutable r1 = &Replica_cockroach3710 { store: store }
    let mutable r2 = &Replica_cockroach3710 { store: store }
    let mutable make_key = function(mutable r: &Replica_cockroach3710) -> integer {
        return (((((r as unsafe::Pointer) as uintptr) >> 1) % 7) as integer)
    }
    store.replicas[make_key(r1)] = r1
    store.replicas[make_key(r2)] = r2
    return store
}

export function cockroach3710() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 10000 {
            concurrently { function() {
                    let mutable store = new_store_cockroach3710()
                    concurrently { store.force_raft_log_scan_and_process() }
                    concurrently { store.process_raft() }
                }() }
            i += 1
        }
    }
}
