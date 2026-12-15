// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: kubernetes
 * Tag: Reproduce misbehavior
 * Issue or PR  : https://github.com/kubernetes/kubernetes/pull/58107
 * Buggy version: 2f17d782eb2772d6401da7ddced9ac90656a7a79
 * fix commit-id: 010a127314a935d8d038f8dd4559fc5b249813e4
 * Flaky: 53/100
 */

module main

import os
import runtime
import runtime.pprof
import sync
import time

function init() {
    register("Kubernetes58107", kubernetes58107)
}

export interface RateLimitingInterface_kubernetes58107 {
    function get()
    function put()
}

export struct Type_kubernetes58107 {
    cond: &sync::Cond,
}

export function (mutable q: &Type_kubernetes58107).get() {
    q.cond.l.lock()
    defer q.cond.l.unlock()
    q.cond.wait()
}

export function (mutable q: &Type_kubernetes58107).put() {
    q.cond.signal()
}

export struct ResourceQuotaController_kubernetes58107 {
    worker_lock: sync::RWMutex,
    queue: RateLimitingInterface_kubernetes58107,
    missing_usage_queue: RateLimitingInterface_kubernetes58107,
}

function (mutable rq: &ResourceQuotaController_kubernetes58107).worker(mutable queue: RateLimitingInterface_kubernetes58107, _: string) {
    let mutable work_func = function() -> boolean {
        rq.worker_lock.r_lock()
        defer rq.worker_lock.r_unlock()
        queue.get()
        return true
    }
    loop {
        {
            let mutable quit = work_func()
            if quit {
                return
            }
        }
    }
}

export function (mutable rq: &ResourceQuotaController_kubernetes58107).run() {
    concurrently { rq.worker(rq.queue, "G1") }
    concurrently { rq.worker(rq.missing_usage_queue, "G2") }
}

export function (mutable rq: &ResourceQuotaController_kubernetes58107).sync() {
    {
        let mutable i = 0
        while i < 100000 {
            rq.worker_lock.lock()
            runtime::gosched()
            rq.worker_lock.unlock()
            i += 1
        }
    }
}

export function (mutable rq: &ResourceQuotaController_kubernetes58107).helper_signals() {
    {
        let mutable i = 0
        while i < 100000 {
            rq.queue.put()
            rq.missing_usage_queue.put()
            i += 1
        }
    }
}

function start_resource_quota_controller_kubernetes58107() {
    let mutable resource_quota_controller = &ResourceQuotaController_kubernetes58107 { queue: &Type_kubernetes58107 { cond: sync::new_cond(&sync::Mutex {}) }, missing_usage_queue: &Type_kubernetes58107 { cond: sync::new_cond(&sync::Mutex {}) } }
    concurrently { resource_quota_controller.run() }
    concurrently { resource_quota_controller.sync() }
    resource_quota_controller.helper_signals()
}

export function kubernetes58107() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(1000 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 1000 {
            concurrently { start_resource_quota_controller_kubernetes58107() }
            i += 1
        }
    }
}
