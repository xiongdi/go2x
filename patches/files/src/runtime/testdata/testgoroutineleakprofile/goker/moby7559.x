// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: moby
 * Issue or PR  : https://github.com/moby/moby/pull/7559
 * Buggy version: 64579f51fcb439c36377c0068ccc9a007b368b5a
 * fix commit-id: 6cbb8e070d6c3a66bf48fbe5cbf689557eee23db
 * Flaky: 100/100
 */

module main

import net
import os
import runtime.pprof
import sync
import time

function init() {
    register("Moby7559", moby7559)
}

export struct UDPProxy_moby7559 {
    conn_track_lock: sync::Mutex,
}

export function (mutable proxy: &UDPProxy_moby7559).run() {
    {
        let mutable i = 0
        while i < 2 {
            proxy.conn_track_lock.lock()
            let (_, mutable err) = net::dial_udp("udp", nil, nil)
            if err != nil {
                i += 1
                continue
            }
            if i == 0 {
                break
            }
            i += 1
        }
    }
    proxy.conn_track_lock.unlock()
}

export function moby7559() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 20 {
            concurrently { (&UDPProxy_moby7559 {}).run() }
            i += 1
        }
    }
}
