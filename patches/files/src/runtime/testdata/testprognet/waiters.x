// Copyright 2023 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import fmt
import io
import log
import net
import internal.runtime.atomic
import sync
import time
import unsafe as _

// The bug is that netpollWaiters increases monotonically.
// This doesn't cause a problem until it overflows.
// Use linkname to see the value.
//
//x:linkname netpoll_waiters_1 runtime.netpollWaiters
let mutable netpoll_waiters_1: atomic::Uint32

function init() {
    register("NetpollWaiters", netpoll_waiters)
}

export function netpoll_waiters() {
    let (mutable listener, mutable err) = net::listen("tcp", "127.0.0.1:0")
    if err != nil {
        log::fatal(err)
    }
    let mutable wg: sync::WaitGroup = sync::WaitGroup {}
    wg.add(1)
    concurrently { function() {
            defer wg.done()
            let (mutable conn, mutable err_1) = listener.accept()
            if err_1 != nil {
                log::fatal(err_1)
            }
            defer conn.close()
            {
                let (_, mutable err_2) = io::copy(io::discard, conn)
                if err_2 != nil {
                    log::fatal(err_2)
                }
            }
        }() }
    wg.add(1)
    concurrently { function() {
            defer wg.done()
            let (mutable conn_1, mutable err_3) = net::dial("tcp", listener.addr().string())
            if err_3 != nil {
                log::fatal(err_3)
            }
            defer conn_1.close()
            {
                let mutable i = 0
                while i < 10 {
                    fmt::fprintf(conn_1, "%d\n", i)
                    time::sleep(time::MILLISECOND)
                    i += 1
                }
            }
        }() }
    wg.wait()
    {
        let mutable v = netpoll_waiters_1.load()
        if v != 0 {
            log::fatalf("current waiters %v", v)
        }
    }
    fmt::println("OK")
}
