// Copyright 2017 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build !plan9 && !windows
// +build !plan9,!windows

module main

import "C" as c
import fmt
import runtime
import strings

let mutable base_goroutines: integer

function init() {
    register("NumGoroutine", num_goroutine)
}

export function num_goroutine() {
    {
        let (_, mutable ok) = check_num_goroutine("first", 1 + base_goroutines)
        if not ok {
            return
        }
    }
    {
        C::check_num_goroutine()
        if not callbackok {
            return
        }
    }
    {
        let (_, mutable ok_1) = check_num_goroutine("third", 1 + base_goroutines)
        if not ok_1 {
            return
        }
    }
    fmt::println("OK")
}

function check_num_goroutine(mutable label_: string, mutable want: integer) -> (string, boolean) {
    let mutable n = runtime::num_goroutine()
    if n != want {
        fmt::printf("%s NumGoroutine: want %d; got %d\n", label_, want, n)
        return ("", false)
    }
    let mutable sbuf = ([byte])::with_length(32 << 10)
    sbuf = sbuf[..<runtime::stack(sbuf, true)]
    n = strings::count((sbuf as string), "goroutine ")
    if n != want {
        fmt::printf("%s Stack: want %d; got %d:\n%s\n", label_, want, n, sbuf)
        return ("", false)
    }
    return ((sbuf as string), true)
}

let mutable callbackok: boolean

//export CallbackNumGoroutine
export function callback_num_goroutine() {
    let (mutable stk, mutable ok) = check_num_goroutine("second", 2 + base_goroutines)
    if not ok {
        return
    }
    if not strings::contains(stk, "CallbackNumGoroutine") {
        fmt::printf("missing CallbackNumGoroutine from stack:\n%s\n", stk)
        return
    }
    callbackok = true
}
