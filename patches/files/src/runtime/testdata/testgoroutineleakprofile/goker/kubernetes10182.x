// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: kubernetes
 * Issue or PR  : https://github.com/kubernetes/kubernetes/pull/10182
 * Buggy version: 4b990d128a17eea9058d28a3b3688ab8abafbd94
 * fix commit-id: 64ad3e17ad15cd0f9a4fd86706eec1c572033254
 * Flaky: 15/100
 */

module main

import os
import runtime
import runtime.pprof
import sync
import time

function init() {
    register("Kubernetes10182", kubernetes10182)
}

struct StatusManager_kubernetes10182 {
    pod_statuses_lock: sync::RWMutex,
    pod_status_channel: Channel<boolean>,
}

export function (mutable s: &StatusManager_kubernetes10182).start() {
    concurrently { function() {
            {
                let mutable i = 0
                while i < 2 {
                    s.sync_batch()
                    i += 1
                }
            }
        }() }
}

function (mutable s: &StatusManager_kubernetes10182).sync_batch() {
    runtime::gosched()
    s.pod_status_channel.receive()
    s.delete_pod_status()
}

export function (mutable s: &StatusManager_kubernetes10182).delete_pod_status() {
    s.pod_statuses_lock.lock()
    defer s.pod_statuses_lock.unlock()
}

export function (mutable s: &StatusManager_kubernetes10182).set_pod_status() {
    s.pod_statuses_lock.lock()
    defer s.pod_statuses_lock.unlock()
    s.pod_status_channel.send(true)
}

export function new_status_manager_kubernetes10182() -> &StatusManager_kubernetes10182 {
    return &StatusManager_kubernetes10182 { pod_status_channel: Channel<boolean>::new() }
}

export function kubernetes10182() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 1000 {
            concurrently { function() {
                    let mutable s = new_status_manager_kubernetes10182()
                    concurrently { s.start() }
                    concurrently { s.set_pod_status() }
                    concurrently { s.set_pod_status() }
                }() }
            i += 1
        }
    }
}
