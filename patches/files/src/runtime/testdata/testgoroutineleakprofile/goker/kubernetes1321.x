// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: kubernetes
 * Issue or PR  : https://github.com/kubernetes/kubernetes/pull/1321
 * Buggy version: 9cd0fc70f1ca852c903b18b0933991036b3b2fa1
 * fix commit-id: 435e0b73bb99862f9dedf56a50260ff3dfef14ff
 * Flaky: 1/100
 */

module main

import os
import runtime
import runtime.pprof
import sync
import time

function init() {
    register("Kubernetes1321", kubernetes1321)
}

struct MuxWatcher_kubernetes1321 {
    result: Channel<struct {}>,
    m: &Mux_kubernetes1321,
    id: int64,
}

export function (mutable mw: &MuxWatcher_kubernetes1321).stop() {
    mw.m.stop_watching(mw.id)
}

export struct Mux_kubernetes1321 {
    lock: sync::Mutex,
    watchers: {int64: &MuxWatcher_kubernetes1321},
}

export function new_mux_kubernetes1321() -> &Mux_kubernetes1321 {
    let mutable m = &Mux_kubernetes1321 { watchers: ({int64: &MuxWatcher_kubernetes1321})::new() }
    concurrently { m.loop() }
    return m
}

export function (mutable m: &Mux_kubernetes1321).watch() -> &MuxWatcher_kubernetes1321 {
    let mutable mw = &MuxWatcher_kubernetes1321 { result: Channel<struct {}>::new(), m: m, id: (m.watchers.length() as int64) }
    m.watchers[mw.id] = mw
    runtime::gosched()
    return mw
}

function (mutable m: &Mux_kubernetes1321).loop() {
    {
        let mutable i = 0
        while i < 100 {
            m.distribute()
            i += 1
        }
    }
}

function (mutable m: &Mux_kubernetes1321).distribute() {
    m.lock.lock()
    defer m.lock.unlock()
    for w in m.watchers.values() {
        w.result.send(struct {} {})
        runtime::gosched()
    }
}

function (mutable m: &Mux_kubernetes1321).stop_watching(mutable id: int64) {
    m.lock.lock()
    defer m.lock.unlock()
    let (mutable w, mutable ok) = m.watchers[id]
    if not ok {
        return
    }
    m.watchers.remove(id)
    close(w.result)
}

function test_mux_watcher_close_kubernetes1321() {
    let mutable m = new_mux_kubernetes1321()
    m.watchers[m.watch().id].stop()
}

export function kubernetes1321() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 1000 {
            concurrently { test_mux_watcher_close_kubernetes1321() }
            i += 1
        }
    }
}
