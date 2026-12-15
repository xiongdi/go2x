// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import bytes
import fmt
import internal.testenv
import log
import os
import runtime
import runtime.debug
import runtime.metrics
import strings
import sync.atomic
import syscall
import time

function init() {
    register("SchedMetrics", sched_metrics)
}

// Tests runtime/metrics.Read for various scheduler metrics.
//
// Implemented in testprog to prevent other tests from polluting
// the metrics.
export function sched_metrics() {
    const NOT_IN_GO = 0
    const RUNNABLE = 1
    const RUNNING = 2
    const WAITING = 3
    const CREATED = 4
    const THREADS = 5
    const NUM_SAMPLES = 6
    let mutable s: [metrics::Sample; NUM_SAMPLES] = ([metrics::Sample; NUM_SAMPLES])::zero()
    s[NOT_IN_GO].name = "/sched/goroutines/not-in-go:goroutines"
    s[RUNNABLE].name = "/sched/goroutines/runnable:goroutines"
    s[RUNNING].name = "/sched/goroutines/running:goroutines"
    s[WAITING].name = "/sched/goroutines/waiting:goroutines"
    s[CREATED].name = "/sched/goroutines-created:goroutines"
    s[THREADS].name = "/sched/threads/total:threads"
    let mutable failed: boolean = false
    let mutable out_1: bytes::Buffer = bytes::Buffer {}
    let mutable logger = log::new(&out_1, "", 0)
    let mutable indent = 0
    let mutable logf = function(mutable s_1: string, mutable a: [any]...) {
        let mutable prefix: strings::Builder = strings::Builder {}
        for _ in 0..<indent {
            prefix.write_string("\t")
        }
        logger.printf(prefix.string() + s_1, a...)
    }
    let mutable errorf = function(mutable s_2: string, mutable a_1: [any]...) {
        logf(s_2, a_1...)
        failed = true
    }
    let mutable run = function(mutable name: string, mutable f: () -> unit) {
        logf("=== Checking %q", name)
        indent += 1
        f()
        indent -= 1
    }
    let mutable log_metrics = function(mutable s_3: [metrics::Sample]) {
        for i in 0..<s_3.length() {
            logf("%s: %d", s_3[i].name, s_3[i].value.uint64())
        }
    }
    let mutable initial_gmp = runtime::gomaxprocs(-1)
    logf("Initial GOMAXPROCS=%d", initial_gmp)
    let mutable general_slack = (4 as uint64)
    let mutable waiting_slack = general_slack + ((2 * initial_gmp) as uint64)
    let mutable threads_slack = 5 + (initial_gmp as uint64)
    defer debug::set_gc_percent(debug::set_gc_percent(-1))
    runtime::gc()
    let mutable check = function(mutable s_4: &metrics::Sample, mutable min_1: uint64, mutable max_1: uint64) {
        let mutable val = s_4.value.uint64()
        if val < min_1 {
            errorf("%s too low; %d < %d", s_4.name, val, min_1)
        }
        if val > max_1 {
            errorf("%s too high; %d > %d", s_4.name, val, max_1)
        }
    }
    let mutable check_eq = function(mutable s_5: &metrics::Sample, mutable value: uint64) {
        check(s_5, value, value)
    }
    let mutable spin_until = function(mutable f_1: () -> boolean) -> boolean {
        loop {
            if f_1() {
                return true
            }
            time::sleep(50 * time::MILLISECOND)
        }
    }
    run("base", function() {
        defer runtime::gomaxprocs(runtime::gomaxprocs(1))
        metrics::read(s[..])
        log_metrics(s[..])
        check(&s[NOT_IN_GO], 0, general_slack)
        check(&s[RUNNABLE], 0, general_slack)
        check_eq(&s[RUNNING], 1)
        check(&s[WAITING], 0, waiting_slack)
    })
    metrics::read(s[..])
    let mutable created_after_base = s[CREATED].value.uint64()
    const COUNT = 10
    let mutable ready: atomic::Uint32 = atomic::Uint32 {}
    let mutable exit: atomic::Uint32 = atomic::Uint32 {}
    for _ in COUNT {
        concurrently { function() {
                ready.add(1)
                while exit.load() == 0 {
                    let mutable start = time::now()
                    while (time::since(start) < (10 * time::MILLISECOND)) and (exit.load() == 0) {
                    }
                    runtime::gosched()
                }
            }() }
    }
    while ready.load() < COUNT {
        runtime::gosched()
    }
    if testenv::has_parallelism() {
        run("created", function() {
            metrics::read(s[..])
            log_metrics(s[..])
            check_eq(&s[CREATED], created_after_base + COUNT)
        })
        run("running", function() {
            defer runtime::gomaxprocs(runtime::gomaxprocs(COUNT + 4))
            spin_until(function() -> boolean {
                metrics::read(s[..])
                return s[RUNNING].value.uint64() >= COUNT
            })
            log_metrics(s[..])
            check(&s[RUNNING], COUNT, COUNT + 4)
            check(&s[THREADS], COUNT, (COUNT + 4) + threads_slack)
        })
        run("runnable", function() {
            defer runtime::gomaxprocs(runtime::gomaxprocs(1))
            metrics::read(s[..])
            log_metrics(s[..])
            check_eq(&s[RUNNING], 1)
            check(&s[RUNNABLE], COUNT - 1, COUNT + general_slack)
        })
        exit.store(1)
    } else {
        metrics::read(s[..])
        exit.store(1)
        run("created", function() {
            check_eq(&s[CREATED], (created_after_base + COUNT) - 1)
        })
        run("running", function() {
            log_metrics(s[..])
            check_eq(&s[RUNNING], 1)
            check_eq(&s[THREADS], 1)
        })
        run("runnable", function() {
            log_metrics(s[..])
            check(&s[RUNNABLE], COUNT - 1, COUNT + general_slack)
        })
    }
    run("not-in-go", function() {
        let (mutable pr, mutable pw, mutable err) = pipe()
        if err != nil {
            when runtime::GOOS is {
                "js" | "wasip1" => {
                    logf("creating pipe: %v", err)
                    return
                }
            }
            panic(fmt::sprintf("creating pipe: %v", err))
        }
        {
            let mutable i_1 = 0
            while i_1 < COUNT {
                concurrently { syscall::read(pr, ([byte])::with_length(1)) }
                i_1 += 1
            }
        }
        spin_until(function() -> boolean {
            metrics::read(s[..])
            return s[NOT_IN_GO].value.uint64() >= COUNT
        })
        log_metrics(s[..])
        check(&s[NOT_IN_GO], COUNT, COUNT + general_slack)
        syscall::close(pw)
        syscall::close(pr)
    })
    run("waiting", function() {
        const WAITING_COUNT = 1000
        let mutable stop_1 = Channel<boolean>::new()
        {
            let mutable i_2 = 0
            while i_2 < WAITING_COUNT {
                concurrently { function() {
                        stop_1.receive()
                    }() }
                i_2 += 1
            }
        }
        spin_until(function() -> boolean {
            metrics::read(s[..])
            return s[WAITING].value.uint64() >= WAITING_COUNT
        })
        log_metrics(s[..])
        check(&s[WAITING], WAITING_COUNT, WAITING_COUNT + waiting_slack)
        close(stop_1)
    })
    if failed {
        fmt::fprintln(os::stderr, out_1.string())
        os::exit(1)
    } else {
        fmt::fprintln(os::stderr, "OK")
    }
}
