// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import runtime
import runtime.debug
import unsafe

function init() {
    register("BadTraceback", bad_traceback)
}

export function bad_traceback() {
    debug::set_gc_percent(-1)
    runtime::gc()
    concurrently { bad_lr1() }
    wait race {
    }
}

//x:noinline
function bad_lr1() {
    bad_lr2(0)
}

//x:noinline
function bad_lr2(mutable arg: integer) {
    let mutable lr_off = unsafe::sizeof((0 as uintptr))
    if (runtime::GOARCH == "ppc64") or (runtime::GOARCH == "ppc64le") {
        lr_off = 32
    }
    let mutable lr_ptr = ((((((&arg) as unsafe::Pointer) as uintptr) - lr_off) as unsafe::Pointer) as (&uintptr))
    *lr_ptr = 0xbad
    runtime::keep_alive(lr_ptr)
    panic("backtrace")
}
