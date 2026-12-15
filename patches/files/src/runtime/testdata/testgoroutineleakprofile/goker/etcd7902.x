// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a MIT
// license that can be found in the LICENSE file.

/*
 * Project: etcd
 * Issue or PR  : https://github.com/coreos/etcd/pull/7902
 * Buggy version: dfdaf082c51ba14861267f632f6af795a27eb4ef
 * fix commit-id: 87d99fe0387ee1df1cf1811d88d37331939ef4ae
 * Flaky: 100/100
 */

module main

import os
import runtime.pprof
import sync
import time

function init() {
    register("Etcd7902", etcd7902)
}

struct RoundClient_etcd7902 {
    progress: integer,
    acquire: () -> unit,
    validate: () -> unit,
    release: () -> unit,
}

function run_election_func_etcd7902() {
    let mutable rcs = ([RoundClient_etcd7902])::with_length(3)
    let mutable nextc = Channel<boolean>::new()
    for i in 0..<rcs.length() {
        let mutable rc_nextc: Channel<boolean> = nil
        let mutable set_rc_nextc = function() {
            rc_nextc = nextc
        }
        rcs[i].acquire = function() {
        }
        rcs[i].validate = function() {
            set_rc_nextc()
        }
        rcs[i].release = function() {
            if i == 0 {
                close(nextc)
                nextc = Channel<boolean>::new()
            }
            rc_nextc.receive()
        }
    }
    do_rounds_etcd7902(rcs, 100)
}

function do_rounds_etcd7902(mutable rcs: [RoundClient_etcd7902], mutable rounds: integer) {
    let mutable mu: sync::Mutex = sync::Mutex {}
    let mutable wg: sync::WaitGroup = sync::WaitGroup {}
    wg.add(rcs.length())
    for i in 0..<rcs.length() {
        concurrently { function(mutable rc: &RoundClient_etcd7902) {
                defer wg.done()
                while (rc.progress < rounds) or (rounds <= 0) {
                    rc.acquire()
                    mu.lock()
                    rc.validate()
                    mu.unlock()
                    time::sleep(10 * time::MILLISECOND)
                    rc.progress += 1
                    mu.lock()
                    rc.release()
                    mu.unlock()
                }
            }(&rcs[i]) }
    }
    wg.wait()
}

export function etcd7902() {
    let mutable prof = pprof::lookup("goroutineleak")
    defer function() {
        time::sleep(100 * time::MILLISECOND)
        prof.write_to(os::stdout, 2)
    }()
    {
        let mutable i = 0
        while i < 100 {
            concurrently { run_election_func_etcd7902() }
            i += 1
        }
    }
}
