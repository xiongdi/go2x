// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import os
import runtime
import runtime.pprof
import sync

function init() {
    register("Kubernetes38669", kubernetes38669)
}

export newtype Event_kubernetes38669 = integer

newtype WatchCacheEvent_kubernetes38669 = integer

struct CacheWatcher_kubernetes38669 {
    export sync::Mutex,
    input: Channel<WatchCacheEvent_kubernetes38669>,
    result: Channel<Event_kubernetes38669>,
    stopped: boolean,
}

function (mutable c: &CacheWatcher_kubernetes38669).process(mutable init_events: [WatchCacheEvent_kubernetes38669]) {
    for event in init_events {
        c.send_watch_cache_event(&event)
    }
    defer close(c.result)
    defer c.stop()
    loop {
        let (_, mutable ok) = c.input.receive()
        if not ok {
            return
        }
    }
}

function (mutable c: &CacheWatcher_kubernetes38669).send_watch_cache_event(mutable event: &WatchCacheEvent_kubernetes38669) {
    c.result.send(((*event) as Event_kubernetes38669))
}

export function (mutable c: &CacheWatcher_kubernetes38669).stop() {
    c.stop_1()
}

function (mutable c: &CacheWatcher_kubernetes38669).stop_1() {
    c.lock()
    defer c.unlock()
    if not c.stopped {
        c.stopped = true
        close(c.input)
    }
}

function new_cache_watcher_kubernetes38669(mutable chan_size: integer, mutable init_events: [WatchCacheEvent_kubernetes38669]) -> &CacheWatcher_kubernetes38669 {
    let mutable watcher = &CacheWatcher_kubernetes38669 { input: Channel<WatchCacheEvent_kubernetes38669>::new(chan_size), result: Channel<Event_kubernetes38669>::new(chan_size), stopped: false }
    concurrently { watcher.process(init_events) }
    return watcher
}

export function kubernetes38669() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        {
            let mutable i = 0
            while i < YIELD_COUNT {
                runtime::gosched()
                i += 1
            }
        }
        prof.write_to(os::stdout, 2)
    }()
    concurrently { function() {
            let mutable init_events = ([WatchCacheEvent_kubernetes38669]) { 1, 2 }
            let mutable w = new_cache_watcher_kubernetes38669(0, init_events)
            w.stop()
        }() }
}
