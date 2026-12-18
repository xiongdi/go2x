// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: moby
 * Issue or PR  : https://github.com/moby/moby/pull/21233
 * Buggy version: cc12d2bfaae135e63b1f962ad80e6943dd995337
 * fix commit-id: 2f4aa9658408ac72a598363c6e22eadf93dbb8a7
 * Flaky:100/100
 */

module main

import math.rand
import os
import runtime.pprof
import sync
import time

function init() {
    register("Moby21233", moby21233)
}

export struct Progress_moby21233 {
}

export interface Output_moby21233 {
    function write_progress(Progress_moby21233) -> Error
}

newtype ChanOutput_moby21233 = Channel<Progress_moby21233>

export struct TransferManager_moby21233 {
    mu: sync::Mutex,
}

export struct Transfer_moby21233 {
    mu: sync::Mutex,
}

export struct Watcher_moby21233 {
    signal_chan: Channel<struct {}>,
    release_chan: Channel<struct {}>,
    running: Channel<struct {}>,
}

export function chan_output_moby21233(mutable progress_chan: Channel<Progress_moby21233>) -> Output_moby21233 {
    return (progress_chan as ChanOutput_moby21233)
}

export function (mutable out: ChanOutput_moby21233).write_progress(mutable p: Progress_moby21233) -> Error {
    out.send(p)
    return nil
}

export function new_transfer_manager_moby21233() -> &TransferManager_moby21233 {
    return &TransferManager_moby21233 {}
}

export function new_transfer_moby21233() -> &Transfer_moby21233 {
    return &Transfer_moby21233 {}
}

export function (mutable t: &Transfer_moby21233).release(mutable watcher: &Watcher_moby21233) {
    t.mu.lock()
    t.mu.unlock()
    close(watcher.release_chan)
    watcher.running.receive()
}

export function (mutable t: &Transfer_moby21233).watch(mutable progress_output: Output_moby21233) -> &Watcher_moby21233 {
    t.mu.lock()
    defer t.mu.unlock()
    let mutable last_progress = Progress_moby21233 {}
    let mutable w = &Watcher_moby21233 { release_chan: Channel<struct {}>::new(), signal_chan: Channel<struct {}>::new(), running: Channel<struct {}>::new() }
    concurrently { function() {
            defer function() {
                close(w.running)
            }()
            let mutable done = false
            loop {
                t.mu.lock()
                t.mu.unlock()
                if rand::int31n(2) >= 1 {
                    progress_output.write_progress(last_progress)
                }
                if done {
                    return
                }
                wait race {
                    w.signal_chan.receive() => {
                    }
                    w.release_chan.receive() => {
                        done = true
                    }
                }
            }
        }() }
    return w
}

export function (mutable tm: &TransferManager_moby21233).transfer(mutable progress_output: Output_moby21233) -> (&Transfer_moby21233, &Watcher_moby21233) {
    tm.mu.lock()
    defer tm.mu.unlock()
    let mutable t = new_transfer_moby21233()
    return (t, t.watch(progress_output))
}

function test_transfer_moby21233() {
    let mutable tm = new_transfer_manager_moby21233()
    let mutable progress_chan = Channel<Progress_moby21233>::new()
    let mutable progress_done = Channel<struct {}>::new()
    concurrently { function() {
            time::sleep(1 * time::MILLISECOND)
            for p in progress_chan {
                if rand::int31n(2) >= 1 {
                    return
                }
                _ = p
            }
            close(progress_done)
        }() }
    time::sleep(1 * time::MILLISECOND)
    let mutable ids = ([string]) { "id1", "id2", "id3" }
    let mutable xrefs = ([&Transfer_moby21233])::with_length(ids.length())
    let mutable watchers = ([&Watcher_moby21233])::with_length(ids.length())
    for i in 0..<ids.length() {
        (xrefs[i], watchers[i]) = tm.transfer(chan_output_moby21233(progress_chan))
        time::sleep(2 * time::MILLISECOND)
    }
    for i_1 in 0..<xrefs.length() {
        xrefs[i_1].release(watchers[i_1])
    }
    close(progress_chan)
    progress_done.receive()
}

export function moby21233() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 100 {
            concurrently { test_transfer_moby21233() }
            i += 1
        }
    }
}
