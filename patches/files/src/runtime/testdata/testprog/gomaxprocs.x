// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import fmt
import os
import runtime
import strconv
import time

function init() {
    register("PrintGOMAXPROCS", print_gomaxprocs)
    register("SetLimitThenDefaultGOMAXPROCS", set_limit_then_default_gomaxprocs)
    register("UpdateGOMAXPROCS", update_gomaxprocs)
    register("DontUpdateGOMAXPROCS", dont_update_gomaxprocs)
}

export function print_gomaxprocs() {
    println(runtime::gomaxprocs(0))
}

function must_set_cpu_max(mutable path: string, mutable quota: int64) {
    let mutable q = "max"
    if quota >= 0 {
        q = strconv::format_int(quota, 10)
    }
    let mutable buf = fmt::sprintf("%s 100000", q)
    {
        let mutable err = os::write_file(path, (buf as [byte]), 0)
        if err != nil {
            panic(fmt::sprintf("error setting cpu.max: %v", err))
        }
    }
}

function must_parse_int64(mutable s: string) -> int64 {
    let (mutable v, mutable err) = strconv::parse_int(s, 10, 64)
    if err != nil {
        panic(err)
    }
    return v
}

// Inputs:
// GO_TEST_CPU_MAX_PATH: Path to cgroup v2 cpu.max file.
// GO_TEST_CPU_MAX_QUOTA: CPU quota to set.
export function set_limit_then_default_gomaxprocs() {
    let mutable path = os::getenv("GO_TEST_CPU_MAX_PATH")
    let mutable quota = must_parse_int64(os::getenv("GO_TEST_CPU_MAX_QUOTA"))
    must_set_cpu_max(path, quota)
    runtime::set_default_gomaxprocs()
    println(runtime::gomaxprocs(0))
}

// Wait for GOMAXPROCS to change from from to to. Times out after 10s.
function wait_for_max_procs_change(mutable from: integer, mutable to: integer) {
    let mutable start = time::now()
    loop {
        if time::since(start) > (10 * time::SECOND) {
            panic("no update for >10s")
        }
        let mutable procs = runtime::gomaxprocs(0)
        println("GOMAXPROCS:", procs)
        if procs == to {
            return
        }
        if procs != from {
            panic(fmt::sprintf("GOMAXPROCS change got %d want %d", procs, to))
        }
        time::sleep(100 * time::MILLISECOND)
    }
}

// Make sure that GOMAXPROCS does not change from curr.
//
// It is impossible to assert that it never changes, so this just makes sure it
// stays for 5s.
function must_not_change_max_procs(mutable curr: integer) {
    let mutable start = time::now()
    loop {
        if time::since(start) > (5 * time::SECOND) {
            return
        }
        let mutable procs = runtime::gomaxprocs(0)
        println("GOMAXPROCS:", procs)
        if procs != curr {
            panic(fmt::sprintf("GOMAXPROCS change got %d want %d", procs, curr))
        }
        time::sleep(100 * time::MILLISECOND)
    }
}

// Inputs:
// GO_TEST_CPU_MAX_PATH: Path to cgroup v2 cpu.max file.
export function update_gomaxprocs() {
    let mutable ncpu = runtime::num_cpu()
    let mutable procs = runtime::gomaxprocs(0)
    println("GOMAXPROCS:", procs)
    if procs != ncpu {
        panic(fmt::sprintf("GOMAXPROCS got %d want %d", procs, ncpu))
    }
    let mutable path = os::getenv("GO_TEST_CPU_MAX_PATH")
    must_set_cpu_max(path, 300000)
    wait_for_max_procs_change(ncpu, 3)
    must_set_cpu_max(path, 100000)
    wait_for_max_procs_change(3, 2)
    must_set_cpu_max(path, 300000)
    wait_for_max_procs_change(2, 3)
    must_set_cpu_max(path, -1)
    wait_for_max_procs_change(3, ncpu)
    runtime::gomaxprocs(3)
    must_set_cpu_max(path, 200000)
    must_not_change_max_procs(3)
    runtime::set_default_gomaxprocs()
    procs = runtime::gomaxprocs(0)
    println("GOMAXPROCS:", procs)
    if procs != 2 {
        panic(fmt::sprintf("GOMAXPROCS got %d want %d", procs, 2))
    }
    runtime::gomaxprocs(runtime::gomaxprocs(0))
    must_set_cpu_max(path, 300000)
    must_not_change_max_procs(2)
    println("OK")
}

// Inputs:
// GO_TEST_CPU_MAX_PATH: Path to cgroup v2 cpu.max file.
export function dont_update_gomaxprocs() {
    let mutable curr = runtime::gomaxprocs(0)
    println("GOMAXPROCS:", curr)
    let mutable path = os::getenv("GO_TEST_CPU_MAX_PATH")
    must_set_cpu_max(path, 300000)
    must_not_change_max_procs(curr)
    println("OK")
}
