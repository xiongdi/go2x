// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

module main

import os
import runtime.pprof
import sync
import time

function init() {
    register("Istio16224", istio16224)
}

export interface ConfigStoreCache_istio16224 {
    function register_event_handler(handler: () -> unit)
    function run()
}

export newtype Event_istio16224 = integer

export newtype Handler_istio16224 = (Event_istio16224) -> unit

struct ConfigstoreMonitor_istio16224 {
    handlers: [Handler_istio16224],
    event_ch: Channel<Event_istio16224>,
}

export function (mutable m: &ConfigstoreMonitor_istio16224).run(mutable stop: Channel<struct {}>) {
    loop {
        wait race {
            stop.receive() => {
                {
                    let (_, mutable ok) = m.event_ch.receive()
                    if ok {
                        close(m.event_ch)
                    }
                }
                return
            }
            let (ce, ok_1) = m.event_ch.receive() => {
                if ok_1 {
                    m.process_config_event(ce)
                }
            }
        }
    }
}

function (mutable m: &ConfigstoreMonitor_istio16224).process_config_event(mutable ce: Event_istio16224) {
    m.apply_handlers(ce)
}

export function (mutable m: &ConfigstoreMonitor_istio16224).append_event_handler(mutable h: Handler_istio16224) {
    m.handlers = m.handlers.appending(h)
}

function (mutable m: &ConfigstoreMonitor_istio16224).apply_handlers(mutable e: Event_istio16224) {
    for f in m.handlers {
        f(e)
    }
}

export function (mutable m: &ConfigstoreMonitor_istio16224).schedule_process_event(mutable config_event: Event_istio16224) {
    m.event_ch.send(config_event)
}

export interface Monitor_istio16224 {
    function run(Channel<struct {}>)
    function append_event_handler(Handler_istio16224)
    function schedule_process_event(Event_istio16224)
}

struct Controller_istio16224 {
    monitor: Monitor_istio16224,
}

export function (mutable c: &Controller_istio16224).register_event_handler(mutable f: (Event_istio16224) -> unit) {
    c.monitor.append_event_handler(f)
}

export function (mutable c: &Controller_istio16224).run(mutable stop: Channel<struct {}>) {
    c.monitor.run(stop)
}

export function (mutable c: &Controller_istio16224).create() {
    c.monitor.schedule_process_event((0 as Event_istio16224))
}

export function new_monitor_istio16224() -> Monitor_istio16224 {
    return new_buffered_monitor_istio16224()
}

export function new_buffered_monitor_istio16224() -> Monitor_istio16224 {
    return &ConfigstoreMonitor_istio16224 { event_ch: Channel<Event_istio16224>::new() }
}

export function istio16224() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 100 {
            concurrently { function() {
                    let mutable controller = &Controller_istio16224 { monitor: new_monitor_istio16224() }
                    let mutable done = Channel<boolean>::new()
                    let mutable lock = sync::Mutex {}
                    controller.register_event_handler(function(mutable event: Event_istio16224) {
                        lock.lock()
                        defer lock.unlock()
                        done.send(true)
                    })
                    let mutable stop = Channel<struct {}>::new()
                    concurrently { controller.run(stop) }
                    controller.create()
                    lock.lock()
                    lock.unlock()
                    done.receive()
                    close(stop)
                }() }
            i += 1
        }
    }
}
