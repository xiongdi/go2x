// Copyright 2016 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import "C" as c
import fmt
import io
import runtime
import runtime.pprof
import sync
import sync.atomic
import unsafe

function init() {
    register("TracebackContext", traceback_context)
    register("TracebackContextPreemption", traceback_context_preemption)
    register("TracebackContextProfile", traceback_context_profile)
}

let mutable traceback_ok: boolean

export function traceback_context() {
    runtime::set_cx_traceback(0, (C::tc_traceback as unsafe::Pointer), (C::tc_context as unsafe::Pointer), (C::tc_symbolizer as unsafe::Pointer))
    C::c1()
    {
        let mutable got = C::get_context_count()
        if got != 0 {
            fmt::printf("at end contextCount == %d, expected 0\n", got)
            traceback_ok = false
        }
    }
    if traceback_ok {
        fmt::println("OK")
    }
}

//export G1
export function g1() {
    C::c2()
}

//export G2
export function g2() {
    let mutable pc = ([uintptr])::with_length(32)
    let mutable n = runtime::callers(0, pc)
    let mutable cf = runtime::callers_frames(pc[..<n])
    let mutable frames: [runtime::Frame] = nil
    loop {
        let (mutable frame, mutable more) = cf.next()
        frames = frames.appending(frame)
        if not more {
            break
        }
    }
    let mutable want = ([struct { function_: string, line: integer }]) { struct { function_: string, line: integer } { function_: "main.G2", line: 0 }, struct { function_: string, line: integer } { function_: "cFunction", line: 0x10200 }, struct { function_: string, line: integer } { function_: "cFunction", line: 0x200 }, struct { function_: string, line: integer } { function_: "cFunction", line: 0x10201 }, struct { function_: string, line: integer } { function_: "cFunction", line: 0x201 }, struct { function_: string, line: integer } { function_: "main.G1", line: 0 }, struct { function_: string, line: integer } { function_: "cFunction", line: 0x10100 }, struct { function_: string, line: integer } { function_: "cFunction", line: 0x100 }, struct { function_: string, line: integer } { function_: "main.TracebackContext", line: 0 } }
    let mutable ok = true
    let mutable i = 0
    label 'want_loop:
    for w in want {
        while i < frames.length() {
            if w.function == frames[i].function {
                if (w.line != 0) and (w.line != frames[i].line) {
                    fmt::printf("found function %s at wrong line %#x (expected %#x)\n", w.function, frames[i].line, w.line)
                    ok = false
                }
                i += 1
                continue 'want_loop
            }
            i += 1
        }
        fmt::printf("did not find function %s in\n", w.function)
        for f_1 in frames {
            fmt::println(f_1)
        }
        ok = false
        break
    }
    traceback_ok = ok
    {
        let mutable got = C::get_context_count()
        if got != 2 {
            fmt::printf("at bottom contextCount == %d, expected 2\n", got)
            traceback_ok = false
        }
    }
}

// Issue 47441.
export function traceback_context_preemption() {
    runtime::set_cx_traceback(0, (C::tc_traceback as unsafe::Pointer), (C::tc_context_simple as unsafe::Pointer), (C::tc_symbolizer as unsafe::Pointer))
    const FUNCS = 10
    const CALLS = 1e5
    let mutable wg: sync::WaitGroup = sync::WaitGroup {}
    {
        let mutable i = 0
        while i < FUNCS {
            wg.add(1)
            concurrently { function(mutable i_1: integer) {
                    defer wg.done()
                    {
                        let mutable j = 0
                        while j < CALLS {
                            C::traceback_context_preemption_call_go(C::int((i_1 * CALLS) + j))
                            j += 1
                        }
                    }
                }(i) }
            i += 1
        }
    }
    wg.wait()
    fmt::println("OK")
}

//export TracebackContextPreemptionGoFunction
export function traceback_context_preemption_go_function(mutable i: C::Int) {
    fmt::sprintf("%d\n", i)
}

// Regression test for issue 71395.
//
// The SIGPROF handler can call the SetCxTraceback traceback function if the
// context function is also provided. Ensure that call is safe.
export function traceback_context_profile() {
    runtime::set_cx_traceback(0, (C::tc_traceback as unsafe::Pointer), (C::tc_context_simple as unsafe::Pointer), (C::tc_symbolizer as unsafe::Pointer))
    {
        let mutable err = pprof::start_cpu_profile(io::discard)
        if err != nil {
            panic(fmt::sprintf("error starting CPU profile: %v", err))
        }
    }
    defer pprof::stop_cpu_profile()
    const CALLS = 1e5
    let mutable wg: sync::WaitGroup = sync::WaitGroup {}
    {
        let mutable i = 0
        while i < runtime::gomaxprocs(0) {
            wg.add(1)
            concurrently { function() {
                    defer wg.done()
                    {
                        let mutable j = 0
                        while j < CALLS {
                            C::traceback_context_profile_call_go()
                            j += 1
                        }
                    }
                }() }
            i += 1
        }
    }
    wg.wait()
    fmt::println("OK")
}

let mutable sink: atomic::Pointer<byte>

//export TracebackContextProfileGoFunction
export function traceback_context_profile_go_function() {
    let mutable b = ([byte])::with_length(128)
    sink.store(&b[0])
}
