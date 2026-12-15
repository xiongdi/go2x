// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: etcd
 * Issue or PR  : https://github.com/etcd-io/etcd/commit/7618fdd1d642e47cac70c03f637b0fd798a53a6e
 * Buggy version: 377f19b0031f9c0aafe2aec28b6f9019311f52f9
 * fix commit-id: 7618fdd1d642e47cac70c03f637b0fd798a53a6e
 * Flaky: 9/100
 */

module main

import os
import runtime.pprof
import sync
import time

function init() {
    register("Etcd6873", etcd6873)
}

struct WatchBroadcast_etcd6873 {
}

struct WatchBroadcasts_etcd6873 {
    mu: sync::Mutex,
    updatec: Channel<&WatchBroadcast_etcd6873>,
    donec: Channel<struct {}>,
}

function new_watch_broadcasts_etcd6873() -> &WatchBroadcasts_etcd6873 {
    let mutable wbs = &WatchBroadcasts_etcd6873 { updatec: Channel<&WatchBroadcast_etcd6873>::new(1), donec: Channel<struct {}>::new() }
    concurrently { function() {
            defer close(wbs.donec)
            for wb in wbs.updatec {
                wbs.coalesce(wb)
            }
        }() }
    return wbs
}

function (mutable wbs: &WatchBroadcasts_etcd6873).coalesce(mutable wb: &WatchBroadcast_etcd6873) {
    wbs.mu.lock()
    wbs.mu.unlock()
}

function (mutable wbs: &WatchBroadcasts_etcd6873).stop() {
    wbs.mu.lock()
    defer wbs.mu.unlock()
    close(wbs.updatec)
    wbs.donec.receive()
}

function (mutable wbs: &WatchBroadcasts_etcd6873).update(mutable wb: &WatchBroadcast_etcd6873) {
    wait race {
        wbs.updatec.send(wb) => {
        }
        _ => {
        }
    }
}

export function etcd6873() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 100 {
            concurrently { function() {
                    let mutable wbs = new_watch_broadcasts_etcd6873()
                    wbs.update(&WatchBroadcast_etcd6873 {})
                    concurrently { wbs.stop() }
                }() }
            i += 1
        }
    }
}
