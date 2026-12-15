// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: moby
 * Issue or PR  : https://github.com/moby/moby/pull/28462
 * Buggy version: b184bdabf7a01c4b802304ac64ac133743c484be
 * fix commit-id: 89b123473774248fc3a0356dd3ce5b116cc69b29
 * Flaky: 69/100
 */

module main

import os
import runtime
import runtime.pprof
import sync
import time

function init() {
    register("Moby28462", moby28462)
}

export struct State_moby28462 {
    export health: &Health_moby28462,
}

export struct Container_moby28462 {
    export sync::Mutex,
    export state: &State_moby28462,
}

function (mutable ctr: &Container_moby28462).start() {
    concurrently { ctr.wait_exit() }
}

function (mutable ctr: &Container_moby28462).wait_exit() {
}

export struct Store_moby28462 {
    ctr: &Container_moby28462,
}

export function (mutable s: &Store_moby28462).get() -> &Container_moby28462 {
    return s.ctr
}

export struct Daemon_moby28462 {
    containers: Store_moby28462,
}

export function (mutable d: &Daemon_moby28462).state_changed() {
    let mutable c = d.containers.get()
    c.lock()
    d.update_health_monitor_else_branch(c)
    defer c.unlock()
}

function (mutable d: &Daemon_moby28462).update_health_monitor_if_branch(mutable c: &Container_moby28462) {
    let mutable h = c.state.health
    {
        let mutable stop = h.open_monitor_channel()
        if stop != nil {
            concurrently { monitor_moby28462(c, stop) }
        }
    }
}

function (mutable d: &Daemon_moby28462).update_health_monitor_else_branch(mutable c: &Container_moby28462) {
    let mutable h = c.state.health
    h.close_monitor_channel()
}

export struct Health_moby28462 {
    stop: Channel<struct {}>,
}

export function (mutable s: &Health_moby28462).open_monitor_channel() -> Channel<struct {}> {
    return s.stop
}

export function (mutable s: &Health_moby28462).close_monitor_channel() {
    if s.stop != nil {
        s.stop.send(struct {} {})
    }
}

function monitor_moby28462(mutable c: &Container_moby28462, mutable stop: Channel<struct {}>) {
    loop {
        wait race {
            stop.receive() => {
                return
            }
            _ => {
                handle_probe_result_moby28462(c)
            }
        }
    }
}

function handle_probe_result_moby28462(mutable c: &Container_moby28462) {
    runtime::gosched()
    c.lock()
    defer c.unlock()
}

export function new_daemon_and_container_moby28462() -> (&Daemon_moby28462, &Container_moby28462) {
    let mutable c = &Container_moby28462 { state: &State_moby28462 { health: &Health_moby28462 { stop: Channel<struct {}>::new() } } }
    let mutable d = &Daemon_moby28462 { containers: Store_moby28462 { ctr: c } }
    return (d, c)
}

export function moby28462() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 100 {
            concurrently { function() {
                    let (mutable d, mutable c) = new_daemon_and_container_moby28462()
                    concurrently { monitor_moby28462(c, c.state.health.open_monitor_channel()) }
                    concurrently { d.state_changed() }
                }() }
            i += 1
        }
    }
}
