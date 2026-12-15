// Copyright 2016 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import bytes
import fmt
import os
import runtime
import runtime.pprof

function init() {
    register("MemProf", mem_prof)
}

let mutable mem_prof_buf: bytes::Buffer

let mutable mem_prof_str: string

export function mem_prof() {
    runtime::mem_profile_rate = 1
    {
        let mutable i = 0
        while i < 10 {
            fmt::fprintf(&mem_prof_buf, "%*d\n", i, i)
            i += 1
        }
    }
    mem_prof_str = mem_prof_buf.string()
    runtime::gc()
    let (mutable f, mutable err) = os::create_temp("", "memprof")
    if err != nil {
        fmt::fprintln(os::stderr, err)
        os::exit(2)
    }
    {
        let mutable err_1 = pprof::write_heap_profile(f)
        if err_1 != nil {
            fmt::fprintln(os::stderr, err_1)
            os::exit(2)
        }
    }
    let mutable name = f.name()
    {
        let mutable err_2 = f.close()
        if err_2 != nil {
            fmt::fprintln(os::stderr, err_2)
            os::exit(2)
        }
    }
    fmt::println(name)
}
