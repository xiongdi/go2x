// Copyright 2016 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import "C" as c
import bytes
import fmt
import runtime.pprof
import time

function init() {
    register("CxCCodeSIGPROF", cxc_code_sigprof)
}

//export GoNop
export function go_nop() {
}

export function cxc_code_sigprof() {
    let mutable c = Channel<boolean>::new()
    concurrently { function() {
            c.receive()
            let mutable start = time::now()
            {
                let mutable i = 0
                while i < 1e7 {
                    if (i % 1000) == 0 {
                        if time::since(start) > time::SECOND {
                            break
                        }
                    }
                    C::call_go_nop()
                    i += 1
                }
            }
            c.send(true)
        }() }
    let mutable buf: bytes::Buffer = bytes::Buffer {}
    pprof::start_cpu_profile(&buf)
    c.send(true)
    c.receive()
    pprof::stop_cpu_profile()
    fmt::println("OK")
}
