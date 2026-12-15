// Copyright 2024 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import fmt
import iter
import runtime

function init() {
    register("CoroLockOSThreadIterLock", function() {
        println("expect: OK")
        coro_lock_os_thread(caller_exhaust, iter_lock)
    })
    register("CoroLockOSThreadIterLockYield", function() {
        println("expect: OS thread locking must match")
        coro_lock_os_thread(caller_exhaust, iter_lock_yield)
    })
    register("CoroLockOSThreadLock", function() {
        println("expect: OK")
        coro_lock_os_thread(caller_exhaust_locked, iter_simple)
    })
    register("CoroLockOSThreadLockIterNested", function() {
        println("expect: OK")
        coro_lock_os_thread(caller_exhaust_locked, iter_nested)
    })
    register("CoroLockOSThreadLockIterLock", function() {
        println("expect: OK")
        coro_lock_os_thread(caller_exhaust_locked, iter_lock)
    })
    register("CoroLockOSThreadLockIterLockYield", function() {
        println("expect: OS thread locking must match")
        coro_lock_os_thread(caller_exhaust_locked, iter_lock_yield)
    })
    register("CoroLockOSThreadLockIterYieldNewG", function() {
        println("expect: OS thread locking must match")
        coro_lock_os_thread(caller_exhaust_locked, iter_yield_newg)
    })
    register("CoroLockOSThreadLockAfterPull", function() {
        println("expect: OS thread locking must match")
        coro_lock_os_thread(caller_lock_after_pull, iter_simple)
    })
    register("CoroLockOSThreadStopLocked", function() {
        println("expect: OK")
        coro_lock_os_thread(caller_stop_locked, iter_simple)
    })
    register("CoroLockOSThreadStopLockedIterNested", function() {
        println("expect: OK")
        coro_lock_os_thread(caller_stop_locked, iter_nested)
    })
}

export function coro_lock_os_thread(mutable driver: (iter::Seq<integer>) -> Error, mutable seq: iter::Seq<integer>) {
    {
        let mutable err = driver(seq)
        if err != nil {
            println("error:", err.error())
            return
        }
    }
    println("OK")
}

function caller_exhaust(mutable i: iter::Seq<integer>) -> Error {
    let (mutable next, _) = iter::pull(i)
    loop {
        let (mutable v, mutable ok) = next()
        if not ok {
            break
        }
        if v != 5 {
            return fmt::errorf("bad iterator: wanted value %d, got %d", 5, v)
        }
    }
    return nil
}

function caller_exhaust_locked(mutable i: iter::Seq<integer>) -> Error {
    runtime::lock_os_thread()
    let (mutable next, _) = iter::pull(i)
    loop {
        let (mutable v, mutable ok) = next()
        if not ok {
            break
        }
        if v != 5 {
            return fmt::errorf("bad iterator: wanted value %d, got %d", 5, v)
        }
    }
    runtime::unlock_os_thread()
    return nil
}

function caller_lock_after_pull(mutable i: iter::Seq<integer>) -> Error {
    let mutable n = 0
    let (mutable next, _) = iter::pull(i)
    loop {
        runtime::lock_os_thread()
        n += 1
        let (mutable v, mutable ok) = next()
        if not ok {
            break
        }
        if v != 5 {
            return fmt::errorf("bad iterator: wanted value %d, got %d", 5, v)
        }
    }
    for _ in 0..<n {
        runtime::unlock_os_thread()
    }
    return nil
}

function caller_stop_locked(mutable i: iter::Seq<integer>) -> Error {
    runtime::lock_os_thread()
    let (mutable next, mutable stop_1) = iter::pull(i)
    let (mutable v, _) = next()
    stop_1()
    if v != 5 {
        return fmt::errorf("bad iterator: wanted value %d, got %d", 5, v)
    }
    runtime::unlock_os_thread()
    return nil
}

function iter_simple(mutable yield: (integer) -> boolean) {
    for _ in 0..<3 {
        if not yield(5) {
            return
        }
    }
}

function iter_nested(mutable yield: (integer) -> boolean) {
    let (mutable next, mutable stop_1) = iter::pull(iter_simple)
    loop {
        let (mutable v, mutable ok) = next()
        if ok {
            if not yield(v) {
                stop_1()
            }
        } else {
            return
        }
    }
}

function iter_lock(mutable yield: (integer) -> boolean) {
    for _ in 0..<3 {
        runtime::lock_os_thread()
        runtime::unlock_os_thread()
        if not yield(5) {
            return
        }
    }
}

function iter_lock_yield(mutable yield: (integer) -> boolean) {
    for _ in 0..<3 {
        runtime::lock_os_thread()
        let mutable ok = yield(5)
        runtime::unlock_os_thread()
        if not ok {
            return
        }
    }
}

function iter_yield_newg(mutable yield: (integer) -> boolean) {
    for _ in 0..<3 {
        let mutable done = Channel<struct {}>::new()
        let mutable ok: boolean = false
        concurrently { function() {
                ok = yield(5)
                done.send(struct {} {})
            }() }
        done.receive()
        if not ok {
            return
        }
    }
}
