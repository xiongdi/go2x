// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import fmt
import runtime

function init() {
    register("Crash", crash)
    register("DoublePanic", double_panic)
    register("ErrorPanic", error_panic)
    register("StringerPanic", stringer_panic)
    register("DoubleErrorPanic", double_error_panic)
    register("DoubleStringerPanic", double_stringer_panic)
    register("StringPanic", string_panic)
    register("NilPanic", nil_panic)
    register("CircularPanic", circular_panic)
    register("RepanickedPanic", repanicked_panic)
    register("RepanickedMiddlePanic", repanicked_middle_panic)
    register("RepanickedPanicSandwich", repanicked_panic_sandwich)
    register("DoublePanicWithSameValue", double_panic_with_same_value)
}

function test(mutable name: string) {
    defer function() {
        {
            let mutable x = recover()
            if x != nil {
                fmt::printf(" recovered")
            }
        }
        fmt::printf(" done\n")
    }()
    fmt::printf("%s:", name)
    let mutable s: &string = nil
    _ = *s
    fmt::print("SHOULD NOT BE HERE")
}

function test_in_new_thread(mutable name: string) {
    let mutable c = Channel<boolean>::new()
    concurrently { function() {
            runtime::lock_os_thread()
            test(name)
            c.send(true)
        }() }
    c.receive()
}

export function crash() {
    runtime::lock_os_thread()
    test("main")
    test_in_new_thread("new-thread")
    test_in_new_thread("second-new-thread")
    test("main-again")
}

export newtype P = string

export function (mutable p: P).string() -> string {
    runtime::gc()
    runtime::gc()
    runtime::gc()
    return (p as string)
}

// Test that panic message is not clobbered.
// See issue 30150.
export function double_panic() {
    defer function() {
        panic(("YYY" as P))
    }()
    panic(("XXX" as P))
}

// Test that panic while panicking discards error message
// See issue 52257
struct ExampleError {
}

export function (mutable e: ExampleError).error() -> string {
    panic("important multi-line\nerror message")
}

export function error_panic() {
    panic(ExampleError {})
}

struct ExamplePanicError {
}

export function (mutable e: ExamplePanicError).error() -> string {
    panic(ExampleError {})
}

export function double_error_panic() {
    panic(ExamplePanicError {})
}

struct ExampleStringer {
}

export function (mutable s: ExampleStringer).string() -> string {
    panic("important multi-line\nstringer message")
}

export function stringer_panic() {
    panic(ExampleStringer {})
}

struct ExamplePanicStringer {
}

export function (mutable s: ExamplePanicStringer).string() -> string {
    panic(ExampleStringer {})
}

export function double_stringer_panic() {
    panic(ExamplePanicStringer {})
}

export function string_panic() {
    panic("important multi-line\nstring message")
}

export function nil_panic() {
    panic(nil)
}

struct ExampleCircleStartError {
}

export function (mutable e: ExampleCircleStartError).error() -> string {
    panic(ExampleCircleEndError {})
}

struct ExampleCircleEndError {
}

export function (mutable e: ExampleCircleEndError).error() -> string {
    panic(ExampleCircleStartError {})
}

export function circular_panic() {
    panic(ExampleCircleStartError {})
}

export function repanicked_panic() {
    defer function() {
        panic(recover())
    }()
    panic("message")
}

export function repanicked_middle_panic() {
    defer function() {
        recover()
        panic("outer")
    }()
    function() {
        defer function() {
            panic(recover())
        }()
        function() {
            defer function() {
                recover()
                panic("middle")
            }()
            panic("inner")
        }()
    }()
}

// Panic sandwich:
//
//	panic("outer") =>
//	recovered, panic("inner") =>
//	panic(recovered outer panic value)
//
// Exercises the edge case where we repanic a panic value,
// but with another panic in the middle.
export function repanicked_panic_sandwich() {
    let mutable outer: any = nil
    defer function() {
        recover()
        panic(outer)
    }()
    function() {
        defer function() {
            outer = recover()
            panic("inner")
        }()
        panic("outer")
    }()
}

// Double panic with same value and not recovered.
// See issue 76099.
export function double_panic_with_same_value() {
    let mutable e: any = "message"
    defer function() {
        panic(e)
    }()
    panic(e)
}
