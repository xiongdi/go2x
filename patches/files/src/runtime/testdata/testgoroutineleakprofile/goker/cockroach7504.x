// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: cockroach
 * Issue or PR  : https://github.com/cockroachdb/cockroach/pull/7504
 * Buggy version: bc963b438cdc3e0ad058a5282358e5aee0595e17
 * fix commit-id: cab761b9f5ee5dee1448bc5d6b1d9f5a0ff0bad5
 * Flaky: 1/100
 */

module main

import os
import runtime
import runtime.pprof
import sync
import time

function init() {
    register("Cockroach7504", cockroach7504)
}

export function make_cache_key_cockroach7504(mutable lease: &LeaseState_cockroach7504) -> integer {
    return lease.id
}

export struct LeaseState_cockroach7504 {
    mu: sync::Mutex,
    id: integer,
}

export struct LeaseSet_cockroach7504 {
    data: [&LeaseState_cockroach7504],
}

function (mutable l: &LeaseSet_cockroach7504).find(mutable id: integer) -> &LeaseState_cockroach7504 {
    return l.data[id]
}

function (mutable l: &LeaseSet_cockroach7504).remove(mutable s: &LeaseState_cockroach7504) {
    {
        let mutable i = 0
        while i < l.data.length() {
            if s == l.data[i] {
                l.data = l.data[..<i].extend(l.data[i + 1..])
                break
            }
            i += 1
        }
    }
}

struct TableState_cockroach7504 {
    table_name_cache: &TableNameCache_cockroach7504,
    mu: sync::Mutex,
    active: &LeaseSet_cockroach7504,
}

function (mutable t: &TableState_cockroach7504).release(mutable lease: &LeaseState_cockroach7504) {
    t.mu.lock()
    defer t.mu.unlock()
    let mutable s = t.active.find(make_cache_key_cockroach7504(lease))
    s.mu.lock()
    runtime::gosched()
    defer s.mu.unlock()
    t.remove_lease(s)
}

function (mutable t: &TableState_cockroach7504).remove_lease(mutable lease: &LeaseState_cockroach7504) {
    t.active.remove(lease)
    t.table_name_cache.remove(lease)
}

struct TableNameCache_cockroach7504 {
    mu: sync::Mutex,
    tables: {integer: &LeaseState_cockroach7504},
}

function (mutable c: &TableNameCache_cockroach7504).get(mutable id: integer) {
    c.mu.lock()
    defer c.mu.unlock()
    let (mutable lease, mutable ok) = c.tables[id]
    if not ok {
        return
    }
    if lease == nil {
        panic("nil lease in name cache")
    }
    lease.mu.lock()
    defer lease.mu.unlock()
}

function (mutable c: &TableNameCache_cockroach7504).remove(mutable lease: &LeaseState_cockroach7504) {
    c.mu.lock()
    runtime::gosched()
    defer c.mu.unlock()
    let mutable key = make_cache_key_cockroach7504(lease)
    let (mutable existing, mutable ok) = c.tables[key]
    if not ok {
        return
    }
    if existing == lease {
        c.tables.remove(key)
    }
}

export struct LeaseManager_cockroach7504 {
    _: [byte; 64],
    table_names: &TableNameCache_cockroach7504,
    tables: {integer: &TableState_cockroach7504},
}

export function (mutable m: &LeaseManager_cockroach7504).acquire_by_name(mutable id: integer) {
    m.table_names.get(id)
}

function (mutable m: &LeaseManager_cockroach7504).find_table_state(mutable lease: &LeaseState_cockroach7504) -> &TableState_cockroach7504 {
    let (mutable existing, mutable ok) = m.tables[lease.id]
    if not ok {
        return nil
    }
    return existing
}

export function (mutable m: &LeaseManager_cockroach7504).release(mutable lease: &LeaseState_cockroach7504) {
    let mutable t = m.find_table_state(lease)
    t.release(lease)
}

export function new_lease_manager_cockroach7504(mutable tname: &TableNameCache_cockroach7504, mutable ts: &TableState_cockroach7504) -> &LeaseManager_cockroach7504 {
    let mutable mgr = &LeaseManager_cockroach7504 { table_names: tname, tables: ({integer: &TableState_cockroach7504})::new() }
    mgr.tables[0] = ts
    return mgr
}

export function new_lease_set_cockroach7504(mutable n: integer) -> &LeaseSet_cockroach7504 {
    let mutable lset = &LeaseSet_cockroach7504 {}
    {
        let mutable i = 0
        while i < n {
            let mutable lease = &LeaseState_cockroach7504 {}
            lset.data = lset.data.appending(lease)
            i += 1
        }
    }
    return lset
}

export function cockroach7504() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 100 {
            concurrently { function() {
                    let mutable lease_num = 2
                    let mutable lset = new_lease_set_cockroach7504(lease_num)
                    let mutable nc = &TableNameCache_cockroach7504 { tables: ({integer: &LeaseState_cockroach7504})::new() }
                    {
                        let mutable i_1 = 0
                        while i_1 < lease_num {
                            nc.tables[i_1] = lset.find(i_1)
                            i_1 += 1
                        }
                    }
                    let mutable ts = &TableState_cockroach7504 { table_name_cache: nc, active: lset }
                    let mutable mgr = new_lease_manager_cockroach7504(nc, ts)
                    concurrently { function() {
                            mgr.acquire_by_name(0)
                        }() }
                    concurrently { function() {
                            mgr.release(lset.find(0))
                        }() }
                }() }
            i += 1
        }
    }
}
