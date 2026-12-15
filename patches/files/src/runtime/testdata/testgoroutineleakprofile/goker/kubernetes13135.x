// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: kubernetes
 * Issue or PR  : https://github.com/kubernetes/kubernetes/pull/13135
 * Buggy version: 6ced66249d4fd2a81e86b4a71d8df0139fe5ceae
 * fix commit-id: a12b7edc42c5c06a2e7d9f381975658692951d5a
 * Flaky: 93/100
 */

module main

import os
import runtime.pprof
import sync
import time

function init() {
    register("Kubernetes13135", kubernetes13135)
}

export let mutable stop_channel_kubernetes13135: Channel<struct {}>

export function util_kubernetes13135(mutable f: () -> unit, mutable period: time::Duration, mutable stop_ch: Channel<struct {}>) {
    loop {
        wait race {
            stop_ch.receive() => {
                return
            }
            _ => {
            }
        }
        function() {
            f()
        }()
        time::sleep(period)
    }
}

export interface Store_kubernetes13135 {
    function add(obj: any)
    function replace(obj: any)
}

export struct Reflector_kubernetes13135 {
    store: Store_kubernetes13135,
}

export function (mutable r: &Reflector_kubernetes13135).list_and_watch(mutable stop_ch: Channel<struct {}>) -> Error {
    r.sync_with()
    return nil
}

export function new_reflector_kubernetes13135(mutable store: Store_kubernetes13135) -> &Reflector_kubernetes13135 {
    return &Reflector_kubernetes13135 { store: store }
}

function (mutable r: &Reflector_kubernetes13135).sync_with() {
    r.store.replace(nil)
}

export struct Cacher_kubernetes13135 {
    export sync::Mutex,
    initialized: sync::WaitGroup,
    init_once: sync::Once,
    watch_cache: &WatchCache_kubernetes13135,
    reflector: &Reflector_kubernetes13135,
}

function (mutable c: &Cacher_kubernetes13135).process_event() {
    c.lock()
    defer c.unlock()
}

function (mutable c: &Cacher_kubernetes13135).start_caching(mutable stop_channel: Channel<struct {}>) {
    c.lock()
    loop {
        let mutable err = c.reflector.list_and_watch(stop_channel)
        if err == nil {
            break
        }
    }
}

export struct WatchCache_kubernetes13135 {
    export sync::RWMutex,
    on_replace: () -> unit,
    on_event: () -> unit,
}

export function (mutable w: &WatchCache_kubernetes13135).set_on_event(mutable on_event: () -> unit) {
    w.lock()
    defer w.unlock()
    w.on_event = on_event
}

export function (mutable w: &WatchCache_kubernetes13135).set_on_replace(mutable on_replace: () -> unit) {
    w.lock()
    defer w.unlock()
    w.on_replace = on_replace
}

function (mutable w: &WatchCache_kubernetes13135).process_event() {
    w.lock()
    defer w.unlock()
    if w.on_event != nil {
        w.on_event()
    }
}

export function (mutable w: &WatchCache_kubernetes13135).add(mutable obj: any) {
    w.process_event()
}

export function (mutable w: &WatchCache_kubernetes13135).replace(mutable obj: any) {
    w.lock()
    defer w.unlock()
    if w.on_replace != nil {
        w.on_replace()
    }
}

export function new_cacher_kubernetes13135(mutable stop_ch: Channel<struct {}>) -> &Cacher_kubernetes13135 {
    let mutable watch_cache = &WatchCache_kubernetes13135 {}
    let mutable cacher = &Cacher_kubernetes13135 { initialized: sync::WaitGroup {}, watch_cache: watch_cache, reflector: new_reflector_kubernetes13135(watch_cache) }
    cacher.initialized.add(1)
    watch_cache.set_on_replace(function() {
        cacher.init_once.do(function() {
            cacher.initialized.done()
        })
        cacher.unlock()
    })
    watch_cache.set_on_event(cacher.process_event)
    concurrently { util_kubernetes13135(function() {
            cacher.start_caching(stop_ch)
        }, 0, stop_ch) }
    cacher.initialized.wait()
    return cacher
}

export function kubernetes13135() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    stop_channel_kubernetes13135 = Channel<struct {}>::new()
    {
        let mutable i = 0
        while i < 50 {
            concurrently { function() {
                    let mutable stop_channel_kubernetes13135_1 = Channel<struct {}>::new()
                    let mutable c = new_cacher_kubernetes13135(stop_channel_kubernetes13135_1)
                    concurrently { c.watch_cache.add(nil) }
                    concurrently { close(stop_channel_kubernetes13135_1) }
                }() }
            i += 1
        }
    }
}
