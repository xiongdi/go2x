// Copyright 2024 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import internal.asan
import internal.race
import runtime
import runtime.debug
import unsafe

function init() {
    register("DetectFinalizerAndCleanupLeaks", detect_finalizer_and_cleanup_leaks)
}

newtype Tiny = uint8

let mutable tiny_sink: &Tiny

// Intended to be run only with `GODEBUG=checkfinalizers=1`.
export function detect_finalizer_and_cleanup_leaks() {
    newtype T_1 = &integer
    defer debug::set_gc_percent(debug::set_gc_percent(-1))
    let mutable c_leak = new(T_1)
    let mutable close_overc_leak: (integer) -> unit = nil
    close_overc_leak = function(mutable x: integer) {
        if x <= 0 {
            **c_leak = x
        } else {
            close_overc_leak(x - 1)
        }
    }
    runtime::add_cleanup(c_leak, function(mutable x_1: integer) {
        close_overc_leak(x_1)
    }, (0 as integer))
    let mutable c_no_leak = new(T_1)
    runtime::add_cleanup(c_no_leak, function(_: integer) {
    }, (0 as integer))
    let mutable close_overc_no_leak: (integer) -> unit = nil
    close_overc_no_leak = function(mutable x_2: integer) {
        if x_2 <= 0 {
            **c_no_leak = x_2
        } else {
            close_overc_no_leak(x_2 - 1)
        }
    }
    runtime::add_cleanup(c_no_leak, function(mutable x_3: integer) {
        close_overc_no_leak(x_3)
    }, (0 as integer)).stop()
    if not asan::ENABLED and not race::ENABLED {
        let mutable ct_leak: &Tiny = nil
        loop {
            tiny_sink = ct_leak
            ct_leak = new(Tiny)
            *ct_leak = (55 as Tiny)
            if (((ct_leak as unsafe::Pointer) as uintptr) % 2) != 0 {
                break
            }
        }
        runtime::add_cleanup(ct_leak, function(_: struct {}) {
        }, struct {} {})
    }
    let mutable f_leak = new(T_1)
    runtime::set_finalizer(f_leak, function(_: &T_1) {
        **f_leak = 12
    })
    let mutable f_no_leak = new(T_1)
    runtime::set_finalizer(f_no_leak, function(mutable x_4: &T_1) {
        **x_4 = 51
    })
    runtime::gc()
    println("OK")
}
