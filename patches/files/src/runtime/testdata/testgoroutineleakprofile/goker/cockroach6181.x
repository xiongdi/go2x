// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: cockroach
 * Issue or PR  : https://github.com/cockroachdb/cockroach/pull/6181
 * Buggy version: c0a232b5521565904b851699853bdbd0c670cf1e
 * fix commit-id: d5814e4886a776bf7789b3c51b31f5206480d184
 * Flaky: 57/100
 */

module main

import io
import os
import runtime
import runtime.pprof
import sync
import time

function init() {
    register("Cockroach6181", cockroach6181)
}

struct TestDescriptorDB_cockroach6181 {
    cache: &RangeDescriptorCache_cockroach6181,
}

function init_test_descriptor_db_cockroach6181() -> &TestDescriptorDB_cockroach6181 {
    return &TestDescriptorDB_cockroach6181 { cache: &RangeDescriptorCache_cockroach6181 {} }
}

struct RangeDescriptorCache_cockroach6181 {
    range_cache_mu: sync::RWMutex,
}

export function (mutable rdc: &RangeDescriptorCache_cockroach6181).lookup_range_descriptor() {
    rdc.range_cache_mu.r_lock()
    runtime::gosched()
    io::discard.write((rdc.string() as [byte]))
    rdc.range_cache_mu.r_unlock()
    rdc.range_cache_mu.lock()
    rdc.range_cache_mu.unlock()
}

export function (mutable rdc: &RangeDescriptorCache_cockroach6181).string() -> string {
    rdc.range_cache_mu.r_lock()
    defer rdc.range_cache_mu.r_unlock()
    return rdc.string_locked()
}

function (mutable rdc: &RangeDescriptorCache_cockroach6181).string_locked() -> string {
    return "something here"
}

function do_lookup_with_token_cockroach6181(mutable rc: &RangeDescriptorCache_cockroach6181) {
    rc.lookup_range_descriptor()
}

function test_range_cache_coalesced_requests_cockroach6181() {
    let mutable db = init_test_descriptor_db_cockroach6181()
    let mutable pause_lookup_resume_and_assert = function() {
        let mutable wg: sync::WaitGroup = sync::WaitGroup {}
        {
            let mutable i = 0
            while i < 3 {
                wg.add(1)
                concurrently { function() {
                        do_lookup_with_token_cockroach6181(db.cache)
                        wg.done()
                    }() }
                i += 1
            }
        }
        wg.wait()
    }
    pause_lookup_resume_and_assert()
}

export function cockroach6181() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 100 {
            concurrently { test_range_cache_coalesced_requests_cockroach6181() }
            i += 1
        }
    }
}
