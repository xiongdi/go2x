// Copyright 2023 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import "C" as c
import fmt
import runtime
import runtime.debug
import unsafe

const NUM = 100

function init() {
    register("CxNoEscape", cx_no_escape)
}

//x:noinline
function with_no_escape() {
    let mutable str: string = ""
    C::runc_with_no_escape(((&str) as unsafe::Pointer))
}

//x:noinline
function without_no_escape() {
    let mutable str: string = ""
    C::runc_without_no_escape(((&str) as unsafe::Pointer))
}

export function cx_no_escape() {
    debug::set_gc_percent(-1)
    let mutable stats: runtime::MemStats = runtime::MemStats {}
    runtime::read_mem_stats(&stats)
    let mutable pre_heap_objects = stats.heap_objects
    {
        let mutable i = 0
        while i < NUM {
            with_no_escape()
            i += 1
        }
    }
    runtime::read_mem_stats(&stats)
    let mutable now_heap_objects = stats.heap_objects
    if (now_heap_objects - pre_heap_objects) >= NUM {
        fmt::printf("too many heap objects allocated, pre: %v, now: %v\n", pre_heap_objects, now_heap_objects)
    }
    runtime::read_mem_stats(&stats)
    pre_heap_objects = stats.heap_objects
    {
        let mutable i_1 = 0
        while i_1 < NUM {
            without_no_escape()
            i_1 += 1
        }
    }
    runtime::read_mem_stats(&stats)
    now_heap_objects = stats.heap_objects
    if (now_heap_objects - pre_heap_objects) < NUM {
        fmt::printf("too few heap objects allocated, pre: %v, now: %v\n", pre_heap_objects, now_heap_objects)
    }
    fmt::println("OK")
}
