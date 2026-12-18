// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: moby
 * Issue or PR  : https://github.com/moby/moby/pull/27782
 * Buggy version: 18768fdc2e76ec6c600c8ab57d2d487ee7877794
 * fix commit-id: a69a59ffc7e3d028a72d1195c2c1535f447eaa84
 * Flaky: 2/100
 */

module main

import errors
import os
import runtime
import runtime.pprof
import sync
import time

function init() {
    register("Moby27782", moby27782)
}

export struct Event_moby27782 {
    export op: Op_moby27782,
}

export newtype Op_moby27782 = uint32

export const CREATE_MOBY27782: Op_moby27782 = 1 << 0
export const WRITE_MOBY27782: Op_moby27782 = 1 << 1
export const REMOVE_MOBY27782: Op_moby27782 = 1 << 2
export const RENAME_MOBY27782: Op_moby27782 = 1 << 3
export const CHMOD_MOBY27782: Op_moby27782 = 1 << 4

function new_event(mutable op: Op_moby27782) -> Event_moby27782 {
    return Event_moby27782 { op: op }
}

function (mutable e: &Event_moby27782).ignore_linux(mutable w: &Watcher_moby27782) -> boolean {
    if e.op != WRITE_MOBY27782 {
        w.mu.lock()
        defer w.mu.unlock()
        w.cv.broadcast()
        return true
    }
    runtime::gosched()
    return false
}

export struct Watcher_moby27782 {
    export events: Channel<Event_moby27782>,
    mu: sync::Mutex,
    cv: &sync::Cond,
    done: Channel<struct {}>,
}

export function new_watcher_moby27782() -> &Watcher_moby27782 {
    let mutable w = &Watcher_moby27782 { events: Channel<Event_moby27782>::new(), done: Channel<struct {}>::new() }
    w.cv = sync::new_cond(&w.mu)
    concurrently { w.read_events() }
    return w
}

function (mutable w: &Watcher_moby27782).read_events() {
    defer close(w.events)
    loop {
        if w.is_closed() {
            return
        }
        let mutable event = new_event(WRITE_MOBY27782)
        if not event.ignore_linux(w) {
            runtime::gosched()
            wait race {
                w.events.send(event) => {
                }
                w.done.receive() => {
                    return
                }
            }
        }
    }
}

function (mutable w: &Watcher_moby27782).is_closed() -> boolean {
    wait race {
        w.done.receive() => {
            return true
        }
        _ => {
            return false
        }
    }
}

export function (mutable w: &Watcher_moby27782).close() {
    if w.is_closed() {
        return
    }
    close(w.done)
}

export function (mutable w: &Watcher_moby27782).remove() {
    w.mu.lock()
    defer w.mu.unlock()
    let mutable exists = true
    while exists {
        w.cv.wait()
        runtime::gosched()
    }
}

export interface FileWatcher_moby27782 {
    function events() -> Channel<Event_moby27782>
    function remove()
    function close()
}

export function new_moby27782() -> FileWatcher_moby27782 {
    return new_event_watcher_moby27782()
}

export function new_event_watcher_moby27782() -> FileWatcher_moby27782 {
    return &FsNotifyWatcher_moby27782 { Watcher_moby27782: new_watcher_moby27782() }
}

struct FsNotifyWatcher_moby27782 {
    export &Watcher_moby27782,
}

export function (mutable w: &FsNotifyWatcher_moby27782).events() -> Channel<Event_moby27782> {
    return w.Watcher_moby27782.events
}

function watch_file_moby27782() -> FileWatcher_moby27782 {
    let mutable file_watcher = new_moby27782()
    return file_watcher
}

export struct LogWatcher_moby27782 {
    close_once: sync::Once,
    close_notifier: Channel<struct {}>,
}

export function (mutable w: &LogWatcher_moby27782).close() {
    w.close_once.do(function() {
        close(w.close_notifier)
    })
}

export function (mutable w: &LogWatcher_moby27782).watch_close() -> Channel<struct {}> {
    return w.close_notifier
}

export function new_log_watcher_moby27782() -> &LogWatcher_moby27782 {
    return &LogWatcher_moby27782 { close_notifier: Channel<struct {}>::new() }
}

function follow_logs_moby27782(mutable log_watcher: &LogWatcher_moby27782) {
    let mutable file_watcher = watch_file_moby27782()
    defer function() {
        file_watcher.close()
    }()
    let mutable wait_read = function() {
        runtime::gosched()
        wait race {
            file_watcher.events().receive() => {
            }
            log_watcher.watch_close().receive() => {
                file_watcher.remove()
                return
            }
        }
    }
    let mutable handle_decode_err = function() {
        wait_read()
    }
    handle_decode_err()
}

export struct Container_moby27782 {
    export log_driver: &JSONFileLogger_moby27782,
}

export function (mutable container: &Container_moby27782).initialize_stdio() {
    {
        let mutable err = container.start_logging()
        if err != nil {
            container.reset()
        }
    }
}

function (mutable container: &Container_moby27782).start_logging() -> Error {
    let mutable l = &JSONFileLogger_moby27782 { readers: ({&LogWatcher_moby27782: struct {}})::new() }
    container.log_driver = l
    l.read_logs()
    return errors::new("Some Error")
}

export function (mutable container: &Container_moby27782).reset() {
    if container.log_driver != nil {
        container.log_driver.close()
    }
}

export struct JSONFileLogger_moby27782 {
    mu: sync::Mutex,
    readers: {&LogWatcher_moby27782: struct {}},
}

export function (mutable l: &JSONFileLogger_moby27782).read_logs() -> &LogWatcher_moby27782 {
    let mutable log_watcher = new_log_watcher_moby27782()
    concurrently { l.read_logs_1(log_watcher) }
    return log_watcher
}

function (mutable l: &JSONFileLogger_moby27782).read_logs_1(mutable log_watcher: &LogWatcher_moby27782) {
    l.mu.lock()
    defer l.mu.unlock()
    l.readers[log_watcher] = struct {} {}
    follow_logs_moby27782(log_watcher)
}

export function (mutable l: &JSONFileLogger_moby27782).close() {
    l.mu.lock()
    defer l.mu.unlock()
    for r in l.readers.keys() {
        r.close()
        l.readers.remove(r)
    }
}

export function moby27782() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 10000 {
            concurrently { (&Container_moby27782 {}).initialize_stdio() }
            i += 1
        }
    }
}
