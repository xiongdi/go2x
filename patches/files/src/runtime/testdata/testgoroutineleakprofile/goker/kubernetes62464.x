// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: kubernetes
 * Issue or PR  : https://github.com/kubernetes/kubernetes/pull/62464
 * Buggy version: a048ca888ad27367b1a7b7377c67658920adbf5d
 * fix commit-id: c1b19fce903675b82e9fdd1befcc5f5d658bfe78
 * Flaky: 8/100
 */

module main

import math.rand
import os
import runtime
import runtime.pprof
import sync
import time

function init() {
    register("Kubernetes62464", kubernetes62464)
}

export interface State_kubernetes62464 {
    function get_cpu_set_or_default()
    function get_cpu_set() -> boolean
    function get_default_cpu_set()
    function set_default_cpu_set()
}

struct StateMemory_kubernetes62464 {
    export sync::RWMutex,
}

export function (mutable s: &StateMemory_kubernetes62464).get_cpu_set_or_default() {
    s.r_lock()
    defer s.r_unlock()
    {
        let mutable ok = s.get_cpu_set()
        if ok {
            return
        }
    }
    s.get_default_cpu_set()
}

export function (mutable s: &StateMemory_kubernetes62464).get_cpu_set() -> boolean {
    runtime::gosched()
    s.r_lock()
    defer s.r_unlock()
    if rand::intn(10) > 5 {
        return true
    }
    return false
}

export function (mutable s: &StateMemory_kubernetes62464).get_default_cpu_set() {
    s.r_lock()
    defer s.r_unlock()
}

export function (mutable s: &StateMemory_kubernetes62464).set_default_cpu_set() {
    s.lock()
    runtime::gosched()
    defer s.unlock()
}

struct StaticPolicy_kubernetes62464 {
}

export function (mutable p: &StaticPolicy_kubernetes62464).remove_container(mutable s: State_kubernetes62464) {
    s.get_default_cpu_set()
    s.set_default_cpu_set()
}

struct Manager_kubernetes62464 {
    state: &StateMemory_kubernetes62464,
}

function (mutable m: &Manager_kubernetes62464).reconcile_state() {
    m.state.get_cpu_set_or_default()
}

export function new_policy_and_manager_kubernetes62464() -> (&StaticPolicy_kubernetes62464, &Manager_kubernetes62464) {
    let mutable s = &StateMemory_kubernetes62464 {}
    let mutable m = &Manager_kubernetes62464 { state: s }
    let mutable p = &StaticPolicy_kubernetes62464 {}
    return (p, m)
}

export function kubernetes62464() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 1000 {
            concurrently { function() {
                    let (mutable p, mutable m) = new_policy_and_manager_kubernetes62464()
                    concurrently { m.reconcile_state() }
                    concurrently { p.remove_container(m.state) }
                }() }
            i += 1
        }
    }
}
