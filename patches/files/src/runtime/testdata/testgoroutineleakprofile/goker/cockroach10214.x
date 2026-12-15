// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: cockroach
 * Issue or PR  : https://github.com/cockroachdb/cockroach/pull/10214
 * Buggy version: 7207111aa3a43df0552509365fdec741a53f873f
 * fix commit-id: 27e863d90ab0660494778f1c35966cc5ddc38e32
 * Flaky: 3/100
 * Description: This goroutine leak is caused by different order when acquiring
 * coalescedMu.Lock() and raftMu.Lock(). The fix is to refactor sendQueuedHeartbeats()
 * so that cockroachdb can unlock coalescedMu before locking raftMu.
 */

module main

import os
import runtime.pprof
import sync
import time
import unsafe

function init() {
    register("Cockroach10214", cockroach10214)
}

export struct Store_cockroach10214 {
    coalesced_mu: struct { export sync::Mutex, heartbeat_responses: [integer] },
    mu: struct { replicas: {integer: &Replica_cockroach10214} },
}

function (mutable s: &Store_cockroach10214).send_queued_heartbeats() {
    s.coalesced_mu.lock()
    defer s.coalesced_mu.unlock()
    {
        let mutable i = 0
        while i < s.coalesced_mu.heartbeat_responses.length() {
            s.send_queued_heartbeats_to_node()
            i += 1
        }
    }
}

function (mutable s: &Store_cockroach10214).send_queued_heartbeats_to_node() {
    {
        let mutable i = 0
        while i < s.mu.replicas.length() {
            let mutable r = s.mu.replicas[i]
            r.report_unreachable()
            i += 1
        }
    }
}

export struct Replica_cockroach10214 {
    raft_mu: sync::Mutex,
    mu: sync::Mutex,
    store: &Store_cockroach10214,
}

function (mutable r: &Replica_cockroach10214).report_unreachable() {
    r.raft_mu.lock()
    time::sleep(time::MILLISECOND)
    defer r.raft_mu.unlock()
}

function (mutable r: &Replica_cockroach10214).tick() {
    r.raft_mu.lock()
    defer r.raft_mu.unlock()
    r.tick_raft_mu_locked()
}

function (mutable r: &Replica_cockroach10214).tick_raft_mu_locked() {
    r.mu.lock()
    defer r.mu.unlock()
    if r.maybe_quiesce_locked() {
        return
    }
}

function (mutable r: &Replica_cockroach10214).maybe_quiesce_locked() -> boolean {
    {
        let mutable i = 0
        while i < 2 {
            if not r.maybe_coalesce_heartbeat() {
                return true
            }
            i += 1
        }
    }
    return false
}

function (mutable r: &Replica_cockroach10214).maybe_coalesce_heartbeat() -> boolean {
    let mutable msgtype = ((r as unsafe::Pointer) as uintptr) % 3
    when msgtype is {
        0 | 1 | 2 => {
            r.store.coalesced_mu.lock()
        }
        _ => {
            return false
        }
    }
    r.store.coalesced_mu.unlock()
    return true
}

export function cockroach10214() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 1000 {
            concurrently { function() {
                    let mutable store = &Store_cockroach10214 {}
                    let mutable responses = &store.coalesced_mu.heartbeat_responses
                    *responses = (*responses).appending(1).appending(2)
                    store.mu.replicas = ({integer: &Replica_cockroach10214})::new()
                    let mutable rp1 = &Replica_cockroach10214 { store: store }
                    let mutable rp2 = &Replica_cockroach10214 { store: store }
                    store.mu.replicas[0] = rp1
                    store.mu.replicas[1] = rp2
                    concurrently { store.send_queued_heartbeats() }
                    concurrently { rp1.tick() }
                }() }
            i += 1
        }
    }
}
