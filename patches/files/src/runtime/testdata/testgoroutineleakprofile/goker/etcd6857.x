// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: etcd
 * Issue or PR  : https://github.com/etcd-io/etcd/pull/6857
 * Buggy version: 7c8f13aed7fe251e7066ed6fc1a090699c2cae0e
 * fix commit-id: 7afc490c95789c408fbc256d8e790273d331c984
 * Flaky: 19/100
 */

module main

import os
import runtime.pprof
import time

function init() {
    register("Etcd6857", etcd6857)
}

export struct Status_etcd6857 {
}

struct Node_etcd6857 {
    status_field: Channel<Channel<Status_etcd6857>>,
    stop_field: Channel<struct {}>,
    done: Channel<struct {}>,
}

export function (mutable n: &Node_etcd6857).status() -> Status_etcd6857 {
    let mutable c = Channel<Status_etcd6857>::new()
    n.status_field.send(c)
    return c.receive()
}

function (mutable n: &Node_etcd6857).run() {
    loop {
        wait race {
            let c = n.status_field.receive() => {
                c.send(Status_etcd6857 {})
            }
            n.stop_field.receive() => {
                close(n.done)
                return
            }
        }
    }
}

export function (mutable n: &Node_etcd6857).stop() {
    wait race {
        n.stop_field.send(struct {} {}) => {
        }
        n.done.receive() => {
            return
        }
    }
    n.done.receive()
}

export function new_node_etcd6857() -> &Node_etcd6857 {
    return &Node_etcd6857 { status_field: Channel<Channel<Status_etcd6857>>::new(), stop_field: Channel<struct {}>::new(), done: Channel<struct {}>::new() }
}

export function etcd6857() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i <= 100 {
            concurrently { function() {
                    let mutable n = new_node_etcd6857()
                    concurrently { n.run() }
                    concurrently { n.status() }
                    concurrently { n.stop() }
                }() }
            i += 1
        }
    }
}
