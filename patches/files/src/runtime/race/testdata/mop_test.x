// Copyright 2011 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module race_test

import bytes
import errors
import fmt
import hash.crc32
import io
import os
import runtime
import sync
import testing
import time
import unsafe

export struct Point {
    x: integer,
    y: integer,
}

export struct NamedPoint {
    name: string,
    p: Point,
}

export struct DummyWriter {
    state: integer,
}

export interface Writer {
    function write(p: [byte]) -> integer
}

export function (mutable d: DummyWriter).write(mutable p: [byte]) -> integer {
    return 0
}

export let mutable globalx: integer = 0
export let mutable globaly: integer = 0

export let global_ch: Channel<integer> = Channel<integer>::new(2)

export function global_func1() {
    globaly = globalx
    global_ch.send(1)
}

export function global_func2() {
    globalx = 1
    global_ch.send(1)
}

export function test_race_int_rw_global_funcs(mutable t: &testing::T) {
    concurrently { global_func1() }
    concurrently { global_func2() }
    global_ch.receive()
    global_ch.receive()
}

export function test_race_int_rw_closures(mutable t: &testing::T) {
    let mutable x: integer = 0
    let mutable y: integer = 0
    _ = y
    let mutable ch = Channel<integer>::new(2)
    concurrently { function() {
            y = x
            ch.send(1)
        }() }
    concurrently { function() {
            x = 1
            ch.send(1)
        }() }
    ch.receive()
    ch.receive()
}

export function test_no_race_int_rw_closures(mutable t: &testing::T) {
    let mutable x: integer = 0
    let mutable y: integer = 0
    _ = y
    let mutable ch = Channel<integer>::new(1)
    concurrently { function() {
            y = x
            ch.send(1)
        }() }
    ch.receive()
    concurrently { function() {
            x = 1
            ch.send(1)
        }() }
    ch.receive()
}

export function test_race_int32_rw_closures(mutable t: &testing::T) {
    let mutable x: int32 = 0
    let mutable y: int32 = 0
    _ = y
    let mutable ch = Channel<boolean>::new(2)
    concurrently { function() {
            y = x
            ch.send(true)
        }() }
    concurrently { function() {
            x = 1
            ch.send(true)
        }() }
    ch.receive()
    ch.receive()
}

export function test_no_race_case(mutable t: &testing::T) {
    let mutable y: integer = 0
    {
        let mutable x = -1
        while x <= 1 {
            when {
                x < 0 => {
                    y = -1
                }
                x == 0 => {
                    y = 0
                }
                x > 0 => {
                    y = 1
                }
            }
            x += 1
        }
    }
    y += 1
}

export function test_race_case_condition(mutable t: &testing::T) {
    let mutable x: integer = 0
    let mutable ch = Channel<integer>::new(2)
    concurrently { function() {
            x = 2
            ch.send(1)
        }() }
    concurrently { function() {
            when x < 2 is {
                true => {
                    x = 1
                    //case false:
                    //	x = 5
                }
            }
            ch.send(1)
        }() }
    ch.receive()
    ch.receive()
}

export function test_race_case_condition2(mutable t: &testing::T) {
    // switch body is rearranged by the compiler so the tests
    // passes even if we don't instrument '<'
    let mutable x: integer = 0
    let mutable ch = Channel<integer>::new(2)
    concurrently { function() {
            x = 2
            ch.send(1)
        }() }
    concurrently { function() {
            when x < 2 is {
                true => {
                    x = 1
                }
                false => {
                    x = 5
                }
            }
            ch.send(1)
        }() }
    ch.receive()
    ch.receive()
}

export function test_race_case_body(mutable t: &testing::T) {
    let mutable x: integer = 0
    let mutable y: integer = 0
    _ = y
    let mutable ch = Channel<integer>::new(2)
    concurrently { function() {
            y = x
            ch.send(1)
        }() }
    concurrently { function() {
            when {
                _ => {
                    x = 1
                }
                x == 100 => {
                    x = -x
                }
            }
            ch.send(1)
        }() }
    ch.receive()
    ch.receive()
}

export function test_no_race_case_fallthrough(mutable t: &testing::T) {
    let mutable x: integer = 0
    let mutable y: integer = 0
    let mutable z: integer = 0
    _ = y
    let mutable ch = Channel<integer>::new(2)
    z = 1
    concurrently { function() {
            y = x
            ch.send(1)
        }() }
    concurrently { function() {
            when {
                z == 1 => {
                }
                z == 2 => {
                    x = 2
                }
            }
            ch.send(1)
        }() }
    ch.receive()
    ch.receive()
}

export function test_race_case_fallthrough(mutable t: &testing::T) {
    let mutable x: integer = 0
    let mutable y: integer = 0
    let mutable z: integer = 0
    _ = y
    let mutable ch = Channel<integer>::new(2)
    z = 1
    concurrently { function() {
            y = x
            ch.send(1)
        }() }
    concurrently { function() {
            when {
                z == 1 => {
                    {
                        x = 2
                    }
                }
                z == 2 => {
                    x = 2
                }
            }
            ch.send(1)
        }() }
    ch.receive()
    ch.receive()
}

export function test_race_case_issue6418(mutable t: &testing::T) {
    let mutable m = ({string: {string: string}}) { "a": ({string: string}) { "b": "c" } }
    let mutable ch = Channel<integer>::new()
    concurrently { function() {
            m["a"]["x"] = "y"
            ch.send(1)
        }() }
    when m["a"]["b"] is {
    }
    ch.receive()
}

export function test_race_case_type(mutable t: &testing::T) {
    let mutable x: integer = 0
    let mutable y: integer = 0
    let mutable i: any = x
    let mutable c = Channel<integer>::new(1)
    concurrently { function() {
            when i is type {
                nil => {
                }
                integer => {
                }
            }
            c.send(1)
        }() }
    i = y
    c.receive()
}

export function test_race_case_type_body(mutable t: &testing::T) {
    let mutable x: integer = 0
    let mutable y: integer = 0
    let mutable i: any = &x
    let mutable c = Channel<integer>::new(1)
    concurrently { function() {
            when i is type {
                nil => {
                }
                &integer as i_1 => {
                    *i_1 = y
                }
            }
            c.send(1)
        }() }
    x = y
    c.receive()
}

export function test_race_case_type_issue5890(mutable t: &testing::T) {
    // spurious extra instrumentation of the initial interface
    // value.
    let mutable x: integer = 0
    let mutable y: integer = 0
    let mutable m = ({integer: {integer: any}})::new()
    m[0] = ({integer: any})::new()
    let mutable c = Channel<integer>::new(1)
    concurrently { function() {
            when m[0][1] is type {
                nil => {
                }
                &integer as i => {
                    *i = x
                }
            }
            c.send(1)
        }() }
    m[0][1] = y
    c.receive()
}

export function test_no_race_range(mutable t: &testing::T) {
    let mutable ch = Channel<integer>::new(3)
    let mutable a = ([integer; 3]) { 1, 2, 3 }
    for v in a {
        ch.send(v)
    }
    close(ch)
}

export function test_no_race_range_issue5446(mutable t: &testing::T) {
    let mutable ch = Channel<integer>::new(3)
    let mutable a = ([integer]) { 1, 2, 3 }
    let mutable b = ([integer]) { 4 }
    // used to insert a spurious instrumentation of a[i]
    // and crash.
    let mutable i = 1
    for i_1 in 0..<b.length() {
        i = i_1
        a[i] = b[i_1]
        ch.send(i)
    }
    close(ch)
}

export function test_race_range(mutable t: &testing::T) {
    const N = 2
    let mutable a: [integer; N] = ([integer; N])::zero()
    let mutable x: integer = 0
    let mutable y: integer = 0
    _ = x + y
    let mutable done = Channel<boolean>::new(N)
    let mutable i: integer = 0 // declare here (not in for stmt) so that i and v are shared w/ or w/o loop variable sharing change
    let mutable v: integer = 0
    for (i_1, v_1) in a {
        i = i_1
        v = v_1
        concurrently { function(mutable i_2: integer) {
                // we don't want a write-vs-write race
                // so there is no array b here
                if i_2 == 0 {
                    x = v
                } else {
                    y = v
                }
                done.send(true)
            }(i) }
        // Ensure the goroutine runs before we continue the loop.
        runtime::gosched()
    }
    {
        let mutable i_3 = 0
        while i_3 < N {
            done.receive()
            i_3 += 1
        }
    }
}

export function test_race_for_init(mutable t: &testing::T) {
    let mutable c = Channel<integer>::new()
    let mutable x = 0
    concurrently { function() {
            c.send(x)
        }() }
    {
        x = 42
        while false {
        }
    }
    c.receive()
}

export function test_no_race_for_init(mutable t: &testing::T) {
    let mutable done = Channel<boolean>::new()
    let mutable c = Channel<boolean>::new()
    let mutable x = 0
    concurrently { function() {
            loop {
                let (_, mutable ok) = c.receive()
                if not ok {
                    done.send(true)
                    return
                }
                x += 1
            }
        }() }
    let mutable i = 0
    {
        x = 42
        while i < 10 {
            c.send(true)
            i += 1
        }
    }
    close(c)
    done.receive()
}

export function test_race_for_test(mutable t: &testing::T) {
    let mutable done = Channel<boolean>::new()
    let mutable c = Channel<boolean>::new()
    let mutable stop = false
    concurrently { function() {
            loop {
                let (_, mutable ok) = c.receive()
                if not ok {
                    done.send(true)
                    return
                }
                stop = true
            }
        }() }
    while not stop {
        c.send(true)
    }
    close(c)
    done.receive()
}

export function test_race_for_incr(mutable t: &testing::T) {
    let mutable done = Channel<boolean>::new()
    let mutable c = Channel<boolean>::new()
    let mutable x = 0
    concurrently { function() {
            loop {
                let (_, mutable ok) = c.receive()
                if not ok {
                    done.send(true)
                    return
                }
                x += 1
            }
        }() }
    {
        let mutable i = 0
        while i < 10 {
            i += 1
            c.send(true)
            x += 1
        }
    }
    close(c)
    done.receive()
}

export function test_no_race_for_incr(mutable t: &testing::T) {
    let mutable done = Channel<boolean>::new()
    let mutable x = 0
    concurrently { function() {
            x += 1
            done.send(true)
        }() }
    {
        let mutable i = 0
        while i < 0 {
            x += 1
        }
    }
    done.receive()
}

export function test_race_plus(mutable t: &testing::T) {
    let mutable x: integer = 0
    let mutable y: integer = 0
    let mutable z: integer = 0
    _ = y
    let mutable ch = Channel<integer>::new(2)
    concurrently { function() {
            y = x + z
            ch.send(1)
        }() }
    concurrently { function() {
            y = (x + z) + z
            ch.send(1)
        }() }
    ch.receive()
    ch.receive()
}

export function test_race_plus2(mutable t: &testing::T) {
    let mutable x: integer = 0
    let mutable y: integer = 0
    let mutable z: integer = 0
    _ = y
    let mutable ch = Channel<integer>::new(2)
    concurrently { function() {
            x = 1
            ch.send(1)
        }() }
    concurrently { function() {
            y = +x + z
            ch.send(1)
        }() }
    ch.receive()
    ch.receive()
}

export function test_no_race_plus(mutable t: &testing::T) {
    let mutable x: integer = 0
    let mutable y: integer = 0
    let mutable z: integer = 0
    let mutable f: integer = 0
    _ = (x + y) + f
    let mutable ch = Channel<integer>::new(2)
    concurrently { function() {
            y = x + z
            ch.send(1)
        }() }
    concurrently { function() {
            f = z + x
            ch.send(1)
        }() }
    ch.receive()
    ch.receive()
}

export function test_race_complement(mutable t: &testing::T) {
    let mutable x: integer = 0
    let mutable y: integer = 0
    let mutable z: integer = 0
    _ = x
    let mutable ch = Channel<integer>::new(2)
    concurrently { function() {
            x = ~y
            ch.send(1)
        }() }
    concurrently { function() {
            y = ~z
            ch.send(1)
        }() }
    ch.receive()
    ch.receive()
}

export function test_race_div(mutable t: &testing::T) {
    let mutable x: integer = 0
    let mutable y: integer = 0
    let mutable z: integer = 0
    _ = x
    let mutable ch = Channel<integer>::new(2)
    concurrently { function() {
            x = y / (z + 1)
            ch.send(1)
        }() }
    concurrently { function() {
            y = z
            ch.send(1)
        }() }
    ch.receive()
    ch.receive()
}

export function test_race_div_const(mutable t: &testing::T) {
    let mutable x: uint32 = 0
    let mutable y: uint32 = 0
    let mutable z: uint32 = 0
    _ = x
    let mutable ch = Channel<integer>::new(2)
    concurrently { function() {
            x = y / 3 // involves only a HMUL node
            ch.send(1)
        }() }
    concurrently { function() {
            y = z
            ch.send(1)
        }() }
    ch.receive()
    ch.receive()
}

export function test_race_mod(mutable t: &testing::T) {
    let mutable x: integer = 0
    let mutable y: integer = 0
    let mutable z: integer = 0
    _ = x
    let mutable ch = Channel<integer>::new(2)
    concurrently { function() {
            x = y % (z + 1)
            ch.send(1)
        }() }
    concurrently { function() {
            y = z
            ch.send(1)
        }() }
    ch.receive()
    ch.receive()
}

export function test_race_mod_const(mutable t: &testing::T) {
    let mutable x: integer = 0
    let mutable y: integer = 0
    let mutable z: integer = 0
    _ = x
    let mutable ch = Channel<integer>::new(2)
    concurrently { function() {
            x = y % 3
            ch.send(1)
        }() }
    concurrently { function() {
            y = z
            ch.send(1)
        }() }
    ch.receive()
    ch.receive()
}

export function test_race_rotate(mutable t: &testing::T) {
    let mutable x: uint32 = 0
    let mutable y: uint32 = 0
    let mutable z: uint32 = 0
    _ = x
    let mutable ch = Channel<integer>::new(2)
    concurrently { function() {
            x = (y << 12) | (y >> 20)
            ch.send(1)
        }() }
    concurrently { function() {
            y = z
            ch.send(1)
        }() }
    ch.receive()
    ch.receive()
}

// May crash if the instrumentation is reckless.
export function test_no_race_enough_registers(mutable t: &testing::T) {
    // from erf.go
    const SA1 = 1
    const SA2 = 2
    const SA3 = 3
    const SA4 = 4
    const SA5 = 5
    const SA6 = 6
    const SA7 = 7
    const SA8 = 8
    let mutable s: float = 0.0
    let mutable s_1: float = 0.0
    s = 3.1415
    s_1 = 1 + (s * (SA1 + (s * (SA2 + (s * (SA3 + (s * (SA4 + (s * (SA5 + (s * (SA6 + (s * (SA7 + (s * SA8)))))))))))))))
    s = s_1
}

// emptyFunc should not be inlined.
//
//x:noinline
function empty_func(mutable x: integer) {
    if false {
        fmt::println(x)
    }
}

export function test_race_func_argument(mutable t: &testing::T) {
    let mutable x: integer = 0
    let mutable ch = Channel<boolean>::new(1)
    concurrently { function() {
            empty_func(x)
            ch.send(true)
        }() }
    x = 1
    ch.receive()
}

export function test_race_func_argument2(mutable t: &testing::T) {
    let mutable x: integer = 0
    let mutable ch = Channel<boolean>::new(2)
    concurrently { function() {
            x = 42
            ch.send(true)
        }() }
    concurrently { function(mutable y: integer) {
            ch.send(true)
        }(x) }
    ch.receive()
    ch.receive()
}

export function test_race_sprint(mutable t: &testing::T) {
    let mutable x: integer = 0
    let mutable ch = Channel<boolean>::new(1)
    concurrently { function() {
            fmt::sprint(x)
            ch.send(true)
        }() }
    x = 1
    ch.receive()
}

export function test_race_array_copy(mutable t: &testing::T) {
    let mutable ch = Channel<boolean>::new(1)
    let mutable a: [integer; 5] = ([integer; 5])::zero()
    concurrently { function() {
            a[3] = 1
            ch.send(true)
        }() }
    a = ([integer; 5]) { 1, 2, 3, 4, 5 }
    ch.receive()
}

// Blows up a naive compiler.
export function test_race_nested_array_copy(mutable t: &testing::T) {
    let mutable ch = Channel<boolean>::new(1)
    newtype Point32 = [[[[[Point; 2]; 2]; 2]; 2]; 2]
    newtype Point1024 = [[[[[Point32; 2]; 2]; 2]; 2]; 2]
    newtype Point32k = [[[[[Point1024; 2]; 2]; 2]; 2]; 2]
    newtype Point1M = [[[[[Point32k; 2]; 2]; 2]; 2]; 2]
    let mutable a: Point1M = ([[[[[Point32k; 2]; 2]; 2]; 2]; 2])::zero()
    let mutable b: Point1M = ([[[[[Point32k; 2]; 2]; 2]; 2]; 2])::zero()
    concurrently { function() {
            a[0][1][0][1][0][1][0][1][0][1][0][1][0][1][0][1][0][1][0][1].y = 1
            ch.send(true)
        }() }
    a = b
    ch.receive()
}

export function test_race_struct_rw(mutable t: &testing::T) {
    let mutable p = Point { x: 0, y: 0 }
    let mutable ch = Channel<boolean>::new(1)
    concurrently { function() {
            p = Point { x: 1, y: 1 }
            ch.send(true)
        }() }
    let mutable q = p
    ch.receive()
    p = q
}

export function test_race_struct_field_rw1(mutable t: &testing::T) {
    let mutable p = Point { x: 0, y: 0 }
    let mutable ch = Channel<boolean>::new(1)
    concurrently { function() {
            p.x = 1
            ch.send(true)
        }() }
    _ = p.x
    ch.receive()
}

export function test_no_race_struct_field_rw1(mutable t: &testing::T) {
    // Same struct, different variables, no
    // pointers. The layout is known (at compile time?) ->
    // no read on p
    // writes on x and y
    let mutable p = Point { x: 0, y: 0 }
    let mutable ch = Channel<boolean>::new(1)
    concurrently { function() {
            p.x = 1
            ch.send(true)
        }() }
    p.y = 1
    ch.receive()
    _ = p
}

export function test_no_race_struct_field_rw2(mutable t: &testing::T) {
    // Same as NoRaceStructFieldRW1
    // but p is a pointer, so there is a read on p
    let mutable p = Point { x: 0, y: 0 }
    let mutable ch = Channel<boolean>::new(1)
    concurrently { function() {
            p.x = 1
            ch.send(true)
        }() }
    p.y = 1
    ch.receive()
    _ = p
}

export function test_race_struct_field_rw2(mutable t: &testing::T) {
    let mutable p = &Point { x: 0, y: 0 }
    let mutable ch = Channel<boolean>::new(1)
    concurrently { function() {
            p.x = 1
            ch.send(true)
        }() }
    _ = p.x
    ch.receive()
}

export function test_race_struct_field_rw3(mutable t: &testing::T) {
    let mutable p = NamedPoint { name: "a", p: Point { x: 0, y: 0 } }
    let mutable ch = Channel<boolean>::new(1)
    concurrently { function() {
            p.p.x = 1
            ch.send(true)
        }() }
    _ = p.p.x
    ch.receive()
}

export function test_race_eface_ww(mutable t: &testing::T) {
    let mutable a: any = nil
    let mutable b: any = nil
    let mutable ch = Channel<boolean>::new(1)
    concurrently { function() {
            a = 1
            ch.send(true)
        }() }
    a = 2
    ch.receive()
    (_, _) = (a, b)
}

export function test_race_iface_ww(mutable t: &testing::T) {
    let mutable a: Writer = nil
    let mutable b: Writer = nil
    let mutable ch = Channel<boolean>::new(1)
    concurrently { function() {
            a = DummyWriter { state: 1 }
            ch.send(true)
        }() }
    a = DummyWriter { state: 2 }
    ch.receive()
    b = a
    a = b
}

export function test_race_iface_cmp(mutable t: &testing::T) {
    let mutable a: Writer = nil
    let mutable b: Writer = nil
    a = DummyWriter { state: 1 }
    let mutable ch = Channel<boolean>::new(1)
    concurrently { function() {
            a = DummyWriter { state: 1 }
            ch.send(true)
        }() }
    _ = a == b
    ch.receive()
}

export function test_race_iface_cmp_nil(mutable t: &testing::T) {
    let mutable a: Writer = nil
    a = DummyWriter { state: 1 }
    let mutable ch = Channel<boolean>::new(1)
    concurrently { function() {
            a = DummyWriter { state: 1 }
            ch.send(true)
        }() }
    _ = a == nil
    ch.receive()
}

export function test_race_eface_conv(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new()
    let mutable v = 0
    concurrently { function() {
            concurrently { function(mutable x: any) {
                }(v) }
            c.send(true)
        }() }
    v = 42
    c.receive()
}

export struct OsFile {
}

export function (mutable self_recv: &OsFile).read() {
}

export interface IoReader {
    function read()
}

export function test_race_iface_conv(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new()
    let mutable f = &OsFile {}
    concurrently { function() {
            concurrently { function(mutable x: IoReader) {
                }(f) }
            c.send(true)
        }() }
    f = &OsFile {}
    c.receive()
}

export function test_race_error(mutable t: &testing::T) {
    let mutable ch = Channel<boolean>::new(1)
    let mutable err: Error = nil
    concurrently { function() {
            err = nil
            ch.send(true)
        }() }
    _ = err
    ch.receive()
}

export function test_race_intptr_rw(mutable t: &testing::T) {
    let mutable x: integer = 0
    let mutable y: integer = 0
    let mutable p: &integer = &x
    let mutable ch = Channel<boolean>::new(1)
    concurrently { function() {
            *p = 5
            ch.send(true)
        }() }
    y = *p
    x = y
    ch.receive()
}

export function test_race_string_rw(mutable t: &testing::T) {
    let mutable ch = Channel<boolean>::new(1)
    let mutable s = ""
    concurrently { function() {
            s = "abacaba"
            ch.send(true)
        }() }
    _ = s
    ch.receive()
}

export function test_race_string_ptr_rw(mutable t: &testing::T) {
    let mutable ch = Channel<boolean>::new(1)
    let mutable x: string = ""
    let mutable p = &x
    concurrently { function() {
            *p = "a"
            ch.send(true)
        }() }
    _ = *p
    ch.receive()
}

export function test_race_float64_ww(mutable t: &testing::T) {
    let mutable x: float = 0.0
    let mutable y: float = 0.0
    let mutable ch = Channel<boolean>::new(1)
    concurrently { function() {
            x = 1.0
            ch.send(true)
        }() }
    x = 2.0
    ch.receive()
    y = x
    x = y
}

export function test_race_complex128_ww(mutable t: &testing::T) {
    let mutable x: complex128 = nil
    let mutable y: complex128 = nil
    let mutable ch = Channel<boolean>::new(1)
    concurrently { function() {
            x = 2 + 2i
            ch.send(true)
        }() }
    x = 4 + 4i
    ch.receive()
    y = x
    x = y
}

export function test_race_unsafe_ptr_rw(mutable t: &testing::T) {
    let mutable x: integer = 0
    let mutable y: integer = 0
    let mutable z: integer = 0
    (x, y, z) = (1, 2, 3)
    let mutable p: unsafe::Pointer = ((&x) as unsafe::Pointer)
    let mutable ch = Channel<boolean>::new(1)
    concurrently { function() {
            p = ((&z) as (unsafe::Pointer))
            ch.send(true)
        }() }
    y = *(p as (&integer))
    x = y
    ch.receive()
}

export function test_race_func_variable_rw(mutable t: &testing::T) {
    let mutable f: (x: integer) -> integer = nil
    f = function(mutable x: integer) -> integer {
        return x * x
    }
    let mutable ch = Channel<boolean>::new(1)
    concurrently { function() {
            f = function(mutable x_1: integer) -> integer {
                return x_1
            }
            ch.send(true)
        }() }
    let mutable y = f(1)
    ch.receive()
    let mutable x_2 = y
    y = x_2
}

export function test_race_func_variable_ww(mutable t: &testing::T) {
    let mutable f: (x: integer) -> integer = nil
    _ = f
    let mutable ch = Channel<boolean>::new(1)
    concurrently { function() {
            f = function(mutable x: integer) -> integer {
                return x
            }
            ch.send(true)
        }() }
    f = function(mutable x_1: integer) -> integer {
        return x_1 * x_1
    }
    ch.receive()
}

// This one should not belong to mop_test
export function test_race_panic(mutable t: &testing::T) {
    let mutable x: integer = 0
    _ = x
    let mutable zero: integer = 0
    let mutable ch = Channel<boolean>::new(2)
    concurrently { function() {
            defer function() {
                let mutable err = recover()
                if err == nil {
                    panic("should be panicking")
                }
                x = 1
                ch.send(true)
            }()
            let mutable y: integer = 1 / zero
            zero = y
        }() }
    concurrently { function() {
            defer function() {
                let mutable err_1 = recover()
                if err_1 == nil {
                    panic("should be panicking")
                }
                x = 2
                ch.send(true)
            }()
            let mutable y_1: integer = 1 / zero
            zero = y_1
        }() }
    ch.receive()
    ch.receive()
    if zero != 0 {
        panic("zero has changed")
    }
}

export function test_no_race_blank(mutable t: &testing::T) {
    let mutable a: [integer; 5] = ([integer; 5])::zero()
    let mutable ch = Channel<boolean>::new(1)
    concurrently { function() {
            (_, _) = (a[0], a[1])
            ch.send(true)
        }() }
    (_, _) = (a[2], a[3])
    ch.receive()
    a[1] = a[0]
}

export function test_race_append_rw(mutable t: &testing::T) {
    let mutable a = ([integer])::with_length(10)
    let mutable ch = Channel<boolean>::new()
    concurrently { function() {
            _ = a.appending(1)
            ch.send(true)
        }() }
    a[0] = 1
    ch.receive()
}

export function test_race_append_len_rw(mutable t: &testing::T) {
    let mutable a = ([integer])::with_length(0)
    let mutable ch = Channel<boolean>::new()
    concurrently { function() {
            a = a.appending(1)
            ch.send(true)
        }() }
    _ = a.length()
    ch.receive()
}

export function test_race_append_cap_rw(mutable t: &testing::T) {
    let mutable a = ([integer])::with_length(0)
    let mutable ch = Channel<string>::new()
    concurrently { function() {
            a = a.appending(1)
            ch.send("")
        }() }
    _ = a.capacity()
    ch.receive()
}

export function test_no_race_func_args_rw(mutable t: &testing::T) {
    let mutable ch = Channel<byte>::new(1)
    let mutable x: byte = 0
    concurrently { function(mutable y: byte) {
            _ = y
            ch.send(0)
        }(x) }
    x = 1
    ch.receive()
}

export function test_race_func_args_rw(mutable t: &testing::T) {
    let mutable ch = Channel<byte>::new(1)
    let mutable x: byte = 0
    concurrently { function(mutable y: &byte) {
            _ = *y
            ch.send(0)
        }(&x) }
    x = 1
    ch.receive()
}

// from the mailing list, slightly modified
// unprotected concurrent access to seen[]
export function test_race_crawl(mutable t: &testing::T) {
    let mutable url = "dummyurl"
    let mutable depth = 3
    let mutable seen = ({string: boolean})::new()
    let mutable ch = Channel<integer>::new(100)
    let mutable wg: sync::WaitGroup = sync::WaitGroup {}
    let mutable crawl: (string, integer) -> unit = nil
    crawl = function(mutable u: string, mutable d: integer) {
        let mutable nurl = 0
        defer function() {
            ch.send(nurl)
        }()
        seen[u] = true
        if d <= 0 {
            wg.done()
            return
        }
        let mutable urls = ([string; 3]) { "a", "b", "c" }
        for uu in urls {
            {
                let (_, mutable ok) = seen[uu]
                if not ok {
                    wg.add(1)
                    concurrently { crawl(uu, d - 1) }
                    nurl += 1
                }
            }
        }
        wg.done()
    }
    wg.add(1)
    concurrently { crawl(url, depth) }
    wg.wait()
}

export function test_race_indirection(mutable t: &testing::T) {
    let mutable ch = Channel<struct {}>::new(1)
    let mutable y: integer = 0
    let mutable x: &integer = &y
    concurrently { function() {
            *x = 1
            ch.send(struct {} {})
        }() }
    *x = 2
    ch.receive()
    _ = *x
}

export function test_race_rune(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new()
    let mutable x: character = 0
    concurrently { function() {
            x = 1
            c.send(true)
        }() }
    _ = x
    c.receive()
}

export function test_race_empty_interface1(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new()
    let mutable x: any = nil
    concurrently { function() {
            x = nil
            c.send(true)
        }() }
    _ = x
    c.receive()
}

export function test_race_empty_interface2(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new()
    let mutable x: any = nil
    concurrently { function() {
            x = &Point {}
            c.send(true)
        }() }
    _ = x
    c.receive()
}

export function test_race_tls(mutable t: &testing::T) {
    let mutable comm = Channel<&integer>::new()
    let mutable done = Channel<boolean>::new(2)
    concurrently { function() {
            let mutable x: integer = 0
            comm.send(&x)
            x = 1
            x = *(comm.receive())
            done.send(true)
        }() }
    concurrently { function() {
            let mutable p = comm.receive()
            *p = 2
            comm.send(p)
            done.send(true)
        }() }
    done.receive()
    done.receive()
}

export function test_no_race_heap_reallocation(mutable t: &testing::T) {
    // It is possible that a future implementation
    // of memory allocation will ruin this test.
    // Increasing n might help in this case, so
    // this test is a bit more generic than most of the
    // others.
    const N = 2
    let mutable done = Channel<boolean>::new(N)
    let mutable empty = function(mutable p: &integer) {
        _ = p
    }
    {
        let mutable i = 0
        while i < N {
            let mutable ms = i
            concurrently { function() {
                    time::after((ms as time::Duration) * time::MILLISECOND).receive()
                    runtime::gc()
                    let mutable x: integer = 0
                    empty(&x) // x goes to the heap
                    done.send(true)
                }() }
            i += 1
        }
    }
    {
        let mutable i_1 = 0
        while i_1 < N {
            done.receive()
            i_1 += 1
        }
    }
}

export function test_race_and(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new()
    let (mutable x, mutable y) = (0, 0)
    concurrently { function() {
            x = 1
            c.send(true)
        }() }
    if (x == 1) and (y == 1) {
    }
    c.receive()
}

export function test_race_and2(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new()
    let (mutable x, mutable y) = (0, 0)
    concurrently { function() {
            x = 1
            c.send(true)
        }() }
    if (y == 0) and (x == 1) {
    }
    c.receive()
}

export function test_no_race_and(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new()
    let (mutable x, mutable y) = (0, 0)
    concurrently { function() {
            x = 1
            c.send(true)
        }() }
    if (y == 1) and (x == 1) {
    }
    c.receive()
}

export function test_race_or(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new()
    let (mutable x, mutable y) = (0, 0)
    concurrently { function() {
            x = 1
            c.send(true)
        }() }
    if (x == 1) or (y == 1) {
    }
    c.receive()
}

export function test_race_or2(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new()
    let (mutable x, mutable y) = (0, 0)
    concurrently { function() {
            x = 1
            c.send(true)
        }() }
    if (y == 1) or (x == 1) {
    }
    c.receive()
}

export function test_no_race_or(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new()
    let (mutable x, mutable y) = (0, 0)
    concurrently { function() {
            x = 1
            c.send(true)
        }() }
    if (y == 0) or (x == 1) {
    }
    c.receive()
}

export function test_no_race_short_calc(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new()
    let (mutable x, mutable y) = (0, 0)
    concurrently { function() {
            y = 1
            c.send(true)
        }() }
    if (x == 0) or (y == 0) {
    }
    c.receive()
}

export function test_no_race_short_calc2(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new()
    let (mutable x, mutable y) = (0, 0)
    concurrently { function() {
            y = 1
            c.send(true)
        }() }
    if (x == 1) and (y == 0) {
    }
    c.receive()
}

export function test_race_func_itself(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new()
    let mutable f = function() {
    }
    concurrently { function() {
            f()
            c.send(true)
        }() }
    f = function() {
    }
    c.receive()
}

export function test_no_race_func_unlock(mutable t: &testing::T) {
    let mutable ch = Channel<boolean>::new(1)
    let mutable mu: sync::Mutex = sync::Mutex {}
    let mutable x = 0
    _ = x
    concurrently { function() {
            mu.lock()
            x = 42
            mu.unlock()
            ch.send(true)
        }() }
    x = function(mutable mu_1: &sync::Mutex) -> integer {
        mu_1.lock()
        return 43
    }(&mu)
    mu.unlock()
    ch.receive()
}

export function test_race_struct_init(mutable t: &testing::T) {
    struct X {
        x: integer,
        y: integer,
    }
    let mutable c = Channel<boolean>::new(1)
    let mutable y = 0
    concurrently { function() {
            y = 42
            c.send(true)
        }() }
    let mutable x = X { x: y }
    _ = x
    c.receive()
}

export function test_race_array_init(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable y = 0
    concurrently { function() {
            y = 42
            c.send(true)
        }() }
    let mutable x = ([integer]) { 0, y, 42 }
    _ = x
    c.receive()
}

export function test_race_map_init(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable y = 0
    concurrently { function() {
            y = 42
            c.send(true)
        }() }
    let mutable x = ({integer: integer}) { 0: 42, y: 42 }
    _ = x
    c.receive()
}

export function test_race_map_init2(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable y = 0
    concurrently { function() {
            y = 42
            c.send(true)
        }() }
    let mutable x = ({integer: integer}) { 0: 42, 42: y }
    _ = x
    c.receive()
}

export interface Inter {
    function foo(x: integer)
}

export struct InterImpl {
    x: integer,
    y: integer,
}

//x:noinline
export function (mutable p: InterImpl).foo(mutable x: integer) {
}

export newtype InterImpl2 = InterImpl

export function (mutable p: &InterImpl2).foo(mutable x: integer) {
    if p == nil {
        InterImpl {}.foo(x)
    }
    ((*p) as InterImpl).foo(x)
}

export function test_race_inter_call(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable p = InterImpl {}
    let mutable x: Inter = p
    concurrently { function() {
            let mutable p2 = InterImpl {}
            x = p2
            c.send(true)
        }() }
    x.foo(0)
    c.receive()
}

export function test_race_inter_call2(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable p = InterImpl {}
    let mutable x: Inter = p
    let mutable z = 0
    concurrently { function() {
            z = 42
            c.send(true)
        }() }
    x.foo(z)
    c.receive()
}

export function test_race_func_call(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable f = function(mutable x: integer, mutable y: integer) {
        _ = y
    }
    let (mutable x_1, mutable y_1) = (0, 0)
    concurrently { function() {
            y_1 = 42
            c.send(true)
        }() }
    f(x_1, y_1)
    c.receive()
}

export function test_race_method_call(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable i = InterImpl {}
    let mutable x = 0
    concurrently { function() {
            x = 42
            c.send(true)
        }() }
    i.foo(x)
    c.receive()
}

export function test_race_method_call2(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable i = &InterImpl {}
    concurrently { function() {
            i = &InterImpl {}
            c.send(true)
        }() }
    i.foo(0)
    c.receive()
}

// Method value with concrete value receiver.
export function test_race_method_value(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable i = InterImpl {}
    concurrently { function() {
            i = InterImpl {}
            c.send(true)
        }() }
    _ = i.foo
    c.receive()
}

// Method value with interface receiver.
export function test_race_method_value2(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable i: Inter = InterImpl {}
    concurrently { function() {
            i = InterImpl {}
            c.send(true)
        }() }
    _ = i.foo
    c.receive()
}

// Method value with implicit dereference.
export function test_race_method_value3(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable i = &InterImpl {}
    concurrently { function() {
            *i = InterImpl {}
            c.send(true)
        }() }
    _ = i.foo // dereferences i.
    c.receive()
}

// Method value implicitly taking receiver address.
export function test_no_race_method_value(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable i = InterImpl2 {}
    concurrently { function() {
            i = InterImpl2 {}
            c.send(true)
        }() }
    _ = i.foo // takes the address of i only.
    c.receive()
}

export function test_race_panic_arg(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable err = errors::new("err")
    concurrently { function() {
            err = errors::new("err2")
            c.send(true)
        }() }
    defer function() {
        recover()
        c.receive()
    }()
    panic(err)
}

export function test_race_defer_arg(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable x = 0
    concurrently { function() {
            x = 42
            c.send(true)
        }() }
    function() {
        defer function(mutable x_1: integer) {
        }(x)
    }()
    c.receive()
}

export newtype DeferT = integer

export function (mutable d: DeferT).foo() {
}

export function test_race_defer_arg2(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable x: DeferT = 0
    concurrently { function() {
            let mutable y: DeferT = 0
            x = y
            c.send(true)
        }() }
    function() {
        defer x.foo()
    }()
    c.receive()
}

export function test_no_race_addr_expr(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable x = 0
    concurrently { function() {
            x = 42
            c.send(true)
        }() }
    _ = &x
    c.receive()
}

export struct AddrT {
    _: [byte; 256],
    x: integer,
}

export struct AddrT2 {
    _: [byte; 512],
    p: &AddrT,
}

export function test_race_addr_expr(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable a = AddrT2 { p: &AddrT { x: 42 } }
    concurrently { function() {
            a.p = &AddrT { x: 43 }
            c.send(true)
        }() }
    _ = &a.p.x
    c.receive()
}

export function test_race_type_assert(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable x = 0
    let mutable i: any = x
    concurrently { function() {
            let mutable y = 0
            i = y
            c.send(true)
        }() }
    _ = assert_as<integer>(i)
    c.receive()
}

export function test_race_block_as(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable x: integer = 0
    let mutable y: integer = 0
    concurrently { function() {
            x = 42
            c.send(true)
        }() }
    (x, y) = (y, x)
    c.receive()
}

export function test_race_block_call1(mutable t: &testing::T) {
    let mutable done = Channel<boolean>::new()
    let (mutable x, mutable y) = (0, 0)
    concurrently { function() {
            let mutable f = function() -> (integer, integer) {
                return (42, 43)
            }
            (x, y) = f()
            done.send(true)
        }() }
    _ = x
    done.receive()
    if (x != 42) or (y != 43) {
        panic("corrupted data")
    }
}

export function test_race_block_call2(mutable t: &testing::T) {
    let mutable done = Channel<boolean>::new()
    let (mutable x, mutable y) = (0, 0)
    concurrently { function() {
            let mutable f = function() -> (integer, integer) {
                return (42, 43)
            }
            (x, y) = f()
            done.send(true)
        }() }
    _ = y
    done.receive()
    if (x != 42) or (y != 43) {
        panic("corrupted data")
    }
}

export function test_race_block_call3(mutable t: &testing::T) {
    let mutable done = Channel<boolean>::new()
    let mutable x: &integer = nil
    let mutable y = 0
    concurrently { function() {
            let mutable f = function() -> (&integer, integer) {
                let mutable i = 42
                return (&i, 43)
            }
            (x, y) = f()
            done.send(true)
        }() }
    _ = x
    done.receive()
    if (*x != 42) or (y != 43) {
        panic("corrupted data")
    }
}

export function test_race_block_call4(mutable t: &testing::T) {
    let mutable done = Channel<boolean>::new()
    let mutable x = 0
    let mutable y: &integer = nil
    concurrently { function() {
            let mutable f = function() -> (integer, &integer) {
                let mutable i = 43
                return (42, &i)
            }
            (x, y) = f()
            done.send(true)
        }() }
    _ = y
    done.receive()
    if (x != 42) or (*y != 43) {
        panic("corrupted data")
    }
}

export function test_race_block_call5(mutable t: &testing::T) {
    let mutable done = Channel<boolean>::new()
    let mutable x: &integer = nil
    let mutable y = 0
    concurrently { function() {
            let mutable f = function() -> (&integer, integer) {
                let mutable i = 42
                return (&i, 43)
            }
            (x, y) = f()
            done.send(true)
        }() }
    _ = y
    done.receive()
    if (*x != 42) or (y != 43) {
        panic("corrupted data")
    }
}

export function test_race_block_call6(mutable t: &testing::T) {
    let mutable done = Channel<boolean>::new()
    let mutable x = 0
    let mutable y: &integer = nil
    concurrently { function() {
            let mutable f = function() -> (integer, &integer) {
                let mutable i = 43
                return (42, &i)
            }
            (x, y) = f()
            done.send(true)
        }() }
    _ = x
    done.receive()
    if (x != 42) or (*y != 43) {
        panic("corrupted data")
    }
}

export function test_race_slice_slice(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable x = ([integer])::with_length(10)
    concurrently { function() {
            x = ([integer])::with_length(20)
            c.send(true)
        }() }
    _ = x[2..<3]
    c.receive()
}

export function test_race_slice_slice2(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable x = ([integer])::with_length(10)
    let mutable i = 2
    concurrently { function() {
            i = 3
            c.send(true)
        }() }
    _ = x[i..<4]
    c.receive()
}

export function test_race_slice_string(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable x = "hello"
    concurrently { function() {
            x = "world"
            c.send(true)
        }() }
    _ = x[2..<3]
    c.receive()
}

export function test_race_slice_struct(mutable t: &testing::T) {
    struct X {
        x: integer,
        y: integer,
    }
    let mutable c = Channel<boolean>::new(1)
    let mutable x = ([X])::with_length(10)
    concurrently { function() {
            let mutable y = ([X])::with_length(10)
            y.copy_from(x)
            c.send(true)
        }() }
    x[1].y = 42
    c.receive()
}

export function test_race_append_slice_struct(mutable t: &testing::T) {
    struct X {
        x: integer,
        y: integer,
    }
    let mutable c = Channel<boolean>::new(1)
    let mutable x = ([X])::with_length(10)
    concurrently { function() {
            let mutable y = ([X])::with_capacity(10)
            y = y.extend(x)
            c.send(true)
        }() }
    x[1].y = 42
    c.receive()
}

export function test_race_struct_ind(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    struct Item {
        x: integer,
        y: integer,
    }
    let mutable i = Item {}
    concurrently { function(mutable p: &Item) {
            *p = Item {}
            c.send(true)
        }(&i) }
    i.y = 42
    c.receive()
}

export function test_race_as_func1(mutable t: &testing::T) {
    let mutable s: [byte] = nil
    let mutable c = Channel<boolean>::new(1)
    concurrently { function() {
            let mutable err: Error = nil
            (s, err) = function() -> ([byte], Error) {
                let mutable t_1 = ("hello world" as [byte])
                return (t_1, nil)
            }()
            c.send(true)
            _ = err
        }() }
    _ = (s as string)
    c.receive()
}

export function test_race_as_func2(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable x = 0
    concurrently { function() {
            function(mutable x_1: integer) {
                _ = x_1
            }(x)
            c.send(true)
        }() }
    x = 42
    c.receive()
}

export function test_race_as_func3(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable mu: sync::Mutex = sync::Mutex {}
    let mutable x = 0
    concurrently { function() {
            function(mutable x_1: integer) {
                _ = x_1
                mu.lock()
            }(x) // Read of x must be outside of the mutex.
            mu.unlock()
            c.send(true)
        }() }
    mu.lock()
    x = 42
    mu.unlock()
    c.receive()
}

export function test_no_race_as_func4(mutable t: &testing::T) {
    let mutable c = Channel<boolean>::new(1)
    let mutable mu: sync::Mutex = sync::Mutex {}
    let mutable x = 0
    _ = x
    concurrently { function() {
            x = function() -> integer { // Write of x must be under the mutex.
                mu.lock()
                return 42
            }()
            mu.unlock()
            c.send(true)
        }() }
    mu.lock()
    x = 42
    mu.unlock()
    c.receive()
}

export function test_race_heap_param(mutable t: &testing::T) {
    let mutable done = Channel<boolean>::new()
    let mutable x_1 = function() -> integer {
        let mutable x: integer = 0
        concurrently { function() {
                x = 42
                done.send(true)
            }() }
        return x
    }()
    _ = x_1
    done.receive()
}

export function test_no_race_empty_struct(mutable t: &testing::T) {
    struct Empty {
    }
    struct X {
        y: int64,
        export Empty,
    }
    struct Y {
        x: X,
        y: int64,
    }
    let mutable c = Channel<X>::new()
    let mutable y: Y = Y {}
    concurrently { function() {
            let mutable x = y.x
            c.send(x)
        }() }
    y.y = 42
    c.receive()
}

export function test_race_nested_struct(mutable t: &testing::T) {
    struct X {
        x: integer,
        y: integer,
    }
    struct Y {
        x: X,
    }
    let mutable c = Channel<Y>::new()
    let mutable y: Y = Y {}
    concurrently { function() {
            c.send(y)
        }() }
    y.x.y = 42
    c.receive()
}

export function test_race_issue5567(mutable t: &testing::T) {
    test_race_read(t, false)
}

export function test_race_issue51618(mutable t: &testing::T) {
    test_race_read(t, true)
}

function test_race_read(mutable t: &testing::T, mutable pread: boolean) {
    defer runtime::gomaxprocs(runtime::gomaxprocs(4))
    let mutable in = Channel<[byte]>::new()
    let mutable res = Channel<Error>::new()
    concurrently { function() {
            let mutable err: Error = nil
            defer function() {
                close(in)
                res.send(err)
            }()
            let mutable path = "mop_test.go"
            let (mutable f, _tmp) = os::open(path)
            err = _tmp
            if err != nil {
                return
            }
            defer f.close()
            let mutable n: integer = 0
            let mutable total: integer = 0
            let mutable b = ([byte])::with_length(17) // the race is on b buffer
            while err == nil {
                if pread {
                    (n, err) = f.read_at(b, (total as int64))
                } else {
                    (n, err) = f.read(b)
                }
                total += n
                if n > 0 {
                    in.send(b[..<n])
                }
            }
            if err == io::eof {
                err = nil
            }
        }() }
    let mutable h = crc32::new(crc32::make_table(0x12345678))
    for b_1 in in {
        h.write(b_1)
    }
    _ = h.sum(nil)
    let mutable err_1 = res.receive()
    if err_1 != nil {
        t.fatal(err_1)
    }
}

export function test_race_issue5654(mutable t: &testing::T) {
    let mutable text = "Friends, Romans, countrymen, lend me your ears;\nI come to bury Caesar, not to praise him.\nThe evil that men do lives after them;\nThe good is oft interred with their bones;\nSo let it be with Caesar. The noble Brutus\nHath told you Caesar was ambitious:\nIf it were so, it was a grievous fault,\nAnd grievously hath Caesar answer'd it.\nHere, under leave of Brutus and the rest -\nFor Brutus is an honourable man;\nSo are they all, all honourable men -\nCome I to speak in Caesar's funeral.\nHe was my friend, faithful and just to me:\nBut Brutus says he was ambitious;\nAnd Brutus is an honourable man."
    let mutable data = bytes::new_buffer_string(text)
    let mutable in = Channel<[byte]>::new()
    concurrently { function() {
            let mutable buf = ([byte])::with_length(16)
            let mutable n: integer = 0
            let mutable err: Error = nil
            while err == nil {
                in.send(buf[..<n])
                (n, err) = data.read(buf)
            }
            close(in)
        }() }
    let mutable res = ""
    for s in in {
        res += (s as string)
    }
    _ = res
}

export newtype Base = integer

export function (mutable b: &Base).foo() -> integer {
    return 42
}

export function (mutable b: Base).bar() -> integer {
    return (b as integer)
}

export function test_no_race_method_thunk(mutable t: &testing::T) {
    struct Derived {
        pad: integer,
        export Base,
    }
    let mutable d: Derived = Derived {}
    let mutable done = Channel<boolean>::new()
    concurrently { function() {
            _ = d.foo()
            done.send(true)
        }() }
    d = Derived {}
    done.receive()
}

export function test_race_method_thunk(mutable t: &testing::T) {
    struct Derived {
        pad: integer,
        export &Base,
    }
    let mutable d: Derived = Derived {}
    let mutable done = Channel<boolean>::new()
    concurrently { function() {
            _ = d.foo()
            done.send(true)
        }() }
    d = Derived {}
    done.receive()
}

export function test_race_method_thunk2(mutable t: &testing::T) {
    struct Derived {
        pad: integer,
        export Base,
    }
    let mutable d: Derived = Derived {}
    let mutable done = Channel<boolean>::new()
    concurrently { function() {
            _ = d.bar()
            done.send(true)
        }() }
    d = Derived {}
    done.receive()
}

export function test_race_method_thunk3(mutable t: &testing::T) {
    struct Derived {
        pad: integer,
        export &Base,
    }
    let mutable d: Derived = Derived {}
    d.Base = new(Base)
    let mutable done = Channel<boolean>::new()
    concurrently { function() {
            _ = d.bar()
            done.send(true)
        }() }
    d.Base = new(Base)
    done.receive()
}

export function test_race_method_thunk4(mutable t: &testing::T) {
    struct Derived {
        pad: integer,
        export &Base,
    }
    let mutable d: Derived = Derived {}
    d.Base = new(Base)
    let mutable done = Channel<boolean>::new()
    concurrently { function() {
            _ = d.bar()
            done.send(true)
        }() }
    *(d.Base as (&integer)) = 42
    done.receive()
}

export function test_no_race_tiny_alloc(mutable t: &testing::T) {
    const P = 4
    const N = 1e6
    let mutable tiny_sink: &byte = nil
    _ = tiny_sink
    let mutable done = Channel<boolean>::new()
    {
        let mutable p = 0
        while p < P {
            concurrently { function() {
                    {
                        let mutable i = 0
                        while i < N {
                            let mutable b: byte = 0
                            if b != 0 {
                                tiny_sink = &b // make it heap allocated
                            }
                            b = 42
                            i += 1
                        }
                    }
                    done.send(true)
                }() }
            p += 1
        }
    }
    {
        let mutable p_1 = 0
        while p_1 < P {
            done.receive()
            p_1 += 1
        }
    }
}

export function test_no_race_issue60934(mutable t: &testing::T) {
    // Test that runtime.RaceDisable state doesn't accidentally get applied to
    // new goroutines.

    // Create several goroutines that end after calling runtime.RaceDisable.
    let mutable wg: sync::WaitGroup = sync::WaitGroup {}
    let mutable ready = Channel<struct {}>::new()
    wg.add(32)
    {
        let mutable i = 0
        while i < 32 {
            concurrently { function() {
                    ready.receive() // ensure we have multiple goroutines running at the same time
                    runtime::race_disable()
                    wg.done()
                }() }
            i += 1
        }
    }
    close(ready)
    wg.wait()

    // Make sure race detector still works. If the runtime.RaceDisable state
    // leaks, the happens-before edges here will be ignored and a race on x will
    // be reported.
    let mutable x: integer = 0
    let mutable ch = Channel<struct {}>::new(0)
    wg.add(2)
    concurrently { function() {
            x = 1
            ch.send(struct {} {})
            wg.done()
        }() }
    concurrently { function() {
            ch.receive()
            _ = x
            wg.done()
        }() }
    wg.wait()
}
