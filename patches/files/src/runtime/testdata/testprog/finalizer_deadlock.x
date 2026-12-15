// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import flag
import fmt
import os
import runtime
import runtime.pprof

let finalizer_deadlock_mode = flag::string_val("finalizer-deadlock-mode", "panic", "Trigger mode of FinalizerDeadlock")

function init() {
    register("FinalizerDeadlock", function() {
        finalizer_or_cleanup_deadlock(false)
    })
    register("CleanupDeadlock", function() {
        finalizer_or_cleanup_deadlock(true)
    })
}

alias FinalizerBytes16 = [byte; 16]

export function finalizer_or_cleanup_deadlock(mutable use_cleanup: boolean) {
    flag::parse()
    let mutable started = Channel<struct {}>::new()
    let mutable fn = function() {
        started.send(struct {} {})
        wait race {
        }
    }
    let mutable b = new(FinalizerBytes16)
    if use_cleanup {
        runtime::add_cleanup(b, function(_: struct {}) {
            fn()
        }, struct {} {})
    } else {
        runtime::set_finalizer(b, function(_: &[byte; 16]) {
            fn()
        })
    }
    b = nil
    runtime::gc()
    started.receive()
    let mutable mode = os::getenv("GO_TEST_FINALIZER_DEADLOCK")
    when mode is {
        "panic" => {
            panic("panic")
        }
        "stack" => {
            let mutable buf = ([byte])::with_length(4096)
            loop {
                let mutable n = runtime::stack(buf, true)
                if n >= buf.length() {
                    buf = ([byte])::with_length(2 * buf.length())
                    continue
                }
                buf = buf[..<n]
                break
            }
            fmt::printf("%s\n", (buf as string))
        }
        "pprof_proto" => {
            {
                let mutable err = pprof::lookup("goroutine").write_to(os::stdout, 0)
                if err != nil {
                    fmt::fprintf(os::stderr, "Error writing profile: %v\n", err)
                    os::exit(1)
                }
            }
        }
        "pprof_debug1" => {
            {
                let mutable err_1 = pprof::lookup("goroutine").write_to(os::stdout, 1)
                if err_1 != nil {
                    fmt::fprintf(os::stderr, "Error writing profile: %v\n", err_1)
                    os::exit(1)
                }
            }
        }
        "pprof_debug2" => {
            {
                let mutable err_2 = pprof::lookup("goroutine").write_to(os::stdout, 2)
                if err_2 != nil {
                    fmt::fprintf(os::stderr, "Error writing profile: %v\n", err_2)
                    os::exit(1)
                }
            }
        }
        _ => {
            fmt::fprintf(os::stderr, "Unknown mode %q. GO_TEST_FINALIZER_DEADLOCK must be one of panic, stack, pprof_proto, pprof_debug1, pprof_debug2\n", mode)
            os::exit(1)
        }
    }
}
