// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import "C" as c
import fmt
import os
import runtime
import strconv
import time
import unsafe

function init() {
    register("CxSignalDeadlock", cx_signal_deadlock)
    register("CxTraceback", cx_traceback)
    register("CxCheckBytes", cx_check_bytes)
}

export function cx_signal_deadlock() {
    runtime::gomaxprocs(100)
    let mutable ping = Channel<boolean>::new()
    concurrently { function() {
            {
                let mutable i = 0
                loop {
                    runtime::gosched()
                    wait race {
                        let done = ping.receive() => {
                            if done {
                                ping.send(true)
                                return
                            }
                            ping.send(true)
                        }
                        _ => {
                        }
                    }
                    function() {
                        defer function() {
                            recover()
                        }()
                        let mutable s: &string = nil
                        *s = ""
                        fmt::printf("continued after expected panic\n")
                    }()
                    i += 1
                }
            }
        }() }
    time::sleep(time::MILLISECOND)
    let mutable start = time::now()
    let mutable times: [time::Duration] = nil
    let mutable n = 64
    if os::getenv("RUNTIME_TEST_SHORT") != "" {
        n = 16
    }
    {
        let mutable i_1 = 0
        while i_1 < n {
            concurrently { function() {
                    runtime::lock_os_thread()
                    wait race {
                    }
                }() }
            concurrently { function() {
                    runtime::lock_os_thread()
                    wait race {
                    }
                }() }
            time::sleep(time::MILLISECOND)
            ping.send(false)
            wait race {
                ping.receive() => {
                    times = times.appending(time::since(start))
                }
                time::after(time::SECOND).receive() => {
                    fmt::printf("HANG 1 %v\n", times)
                    return
                }
            }
            i_1 += 1
        }
    }
    ping.send(true)
    wait race {
        ping.receive() => {
        }
        time::after(time::SECOND).receive() => {
            fmt::printf("HANG 2 %v\n", times)
            return
        }
    }
    fmt::printf("OK\n")
}

export function cx_traceback() {
    C::foo1()
    let mutable buf = ([byte])::with_length(1)
    runtime::stack(buf, true)
    fmt::printf("OK\n")
}

export function cx_check_bytes() {
    let (mutable try, _) = strconv::atoi(os::getenv("GO_CXCHECKBYTES_TRY"))
    if try <= 0 {
        try = 1
    }
    let mutable b = ([byte])::with_length(1e6 * try)
    let mutable start = time::now()
    {
        let mutable i = 0
        while i < (1e3 * try) {
            C::foo2(((&b[0]) as unsafe::Pointer))
            if time::since(start) > time::SECOND {
                break
            }
            i += 1
        }
    }
}
