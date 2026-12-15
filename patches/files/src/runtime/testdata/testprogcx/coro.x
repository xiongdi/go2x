// Copyright 2024 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build !windows

module main

import "C" as c
import fmt
import iter
import runtime.cx

function init() {
    register("CoroCxIterCallback", function() {
        println("expect: OK")
        coro_cx(caller_exhaust, iter_callback)
    })
    register("CoroCxIterCallbackYield", function() {
        println("expect: OS thread locking must match")
        coro_cx(caller_exhaust, iter_callback_yield)
    })
    register("CoroCxCallback", function() {
        println("expect: OK")
        coro_cx(caller_exhaust_callback, iter_simple)
    })
    register("CoroCxCallbackIterNested", function() {
        println("expect: OK")
        coro_cx(caller_exhaust_callback, iter_nested)
    })
    register("CoroCxCallbackIterCallback", function() {
        println("expect: OK")
        coro_cx(caller_exhaust_callback, iter_callback)
    })
    register("CoroCxCallbackIterCallbackYield", function() {
        println("expect: OS thread locking must match")
        coro_cx(caller_exhaust_callback, iter_callback_yield)
    })
    register("CoroCxCallbackAfterPull", function() {
        println("expect: OS thread locking must match")
        coro_cx(caller_callback_after_pull, iter_simple)
    })
    register("CoroCxStopCallback", function() {
        println("expect: OK")
        coro_cx(caller_stop_callback, iter_simple)
    })
    register("CoroCxStopCallbackIterNested", function() {
        println("expect: OK")
        coro_cx(caller_stop_callback, iter_nested)
    })
}

let mutable to_call: () -> unit

//export go_callback_coro
function go_callback_coro(mutable handle: C::Uintptr_t) {
    let mutable h = (handle as cx::Handle)
    assert_as<() -> unit>(h.value())()
    h.delete()
}

function call_fromc(mutable f_1: () -> unit) {
    C::call_go(C::uintptr_t(cx::new_handle(f_1)))
}

export function coro_cx(mutable driver: (iter::Seq<integer>) -> Error, mutable seq: iter::Seq<integer>) {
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

function caller_exhaust_callback(mutable i: iter::Seq<integer>) -> Error {
    let mutable err: Error = nil
    call_fromc(function() {
        let (mutable next, _) = iter::pull(i)
        loop {
            let (mutable v, mutable ok) = next()
            if not ok {
                break
            }
            if v != 5 {
                err = fmt::errorf("bad iterator: wanted value %d, got %d", 5, v)
            }
        }
    })
    return err
}

function caller_stop_callback(mutable i: iter::Seq<integer>) -> Error {
    let mutable err: Error = nil
    call_fromc(function() {
        let (mutable next, mutable stop) = iter::pull(i)
        let (mutable v, _) = next()
        stop()
        if v != 5 {
            err = fmt::errorf("bad iterator: wanted value %d, got %d", 5, v)
        }
    })
    return err
}

function caller_callback_after_pull(mutable i: iter::Seq<integer>) -> Error {
    let mutable err: Error = nil
    let (mutable next, _) = iter::pull(i)
    call_fromc(function() {
        loop {
            let (mutable v, mutable ok) = next()
            if not ok {
                break
            }
            if v != 5 {
                err = fmt::errorf("bad iterator: wanted value %d, got %d", 5, v)
            }
        }
    })
    return err
}

function iter_simple(mutable yield: (integer) -> boolean) {
    for _ in 0..<3 {
        if not yield(5) {
            return
        }
    }
}

function iter_nested(mutable yield: (integer) -> boolean) {
    let (mutable next, mutable stop) = iter::pull(iter_simple)
    loop {
        let (mutable v, mutable ok) = next()
        if ok {
            if not yield(v) {
                stop()
            }
        } else {
            return
        }
    }
}

function iter_callback(mutable yield: (integer) -> boolean) {
    for _ in 0..<3 {
        call_fromc(function() {
        })
        if not yield(5) {
            return
        }
    }
}

function iter_callback_yield(mutable yield: (integer) -> boolean) {
    for _ in 0..<3 {
        let mutable ok: boolean = false
        call_fromc(function() {
            ok = yield(5)
        })
        if not ok {
            return
        }
    }
}
