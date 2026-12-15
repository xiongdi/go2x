// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build !plan9 && !windows
// +build !plan9,!windows

module main

import "C" as c
import fmt
import io.fs
import os
import os.exec
import os.signal
import sync
import syscall

function init() {
    register("CxExecSignalMask", cx_exec_signal_mask)
}

export function cx_exec_signal_mask() {
    if (os::args.length() > 2) and (os::args[2] == "testsigint") {
        if C::sigint_blocked() != 0 {
            os::exit(1)
        }
        os::exit(0)
    }
    let mutable c = Channel<os::Signal>::new(1)
    signal::notify(c, syscall::SIGTERM)
    concurrently { function() {
            for _ in c {
            }
        }() }
    const GO_COUNT = 10
    const EXEC_COUNT = 10
    let mutable wg: sync::WaitGroup = sync::WaitGroup {}
    wg.add((GO_COUNT * EXEC_COUNT) + GO_COUNT)
    {
        let mutable i = 0
        while i < GO_COUNT {
            concurrently { function() {
                    defer wg.done()
                    {
                        let mutable j = 0
                        while j < EXEC_COUNT {
                            let mutable c2 = Channel<os::Signal>::new(1)
                            signal::notify(c2, syscall::SIGUSR1)
                            syscall::kill(os::getpid(), syscall::SIGTERM)
                            concurrently { function(mutable j_1: integer) {
                                    defer wg.done()
                                    let mutable cmd = exec::command(os::args[0], "CxExecSignalMask", "testsigint")
                                    cmd.stdin = os::stdin
                                    cmd.stdout = os::stdout
                                    cmd.stderr = os::stderr
                                    {
                                        let mutable err = cmd.run()
                                        if err != nil {
                                            if is_eagain(err) {
                                                return
                                            }
                                            fmt::printf("iteration %d: %v\n", j_1, err)
                                            os::exit(1)
                                        }
                                    }
                                }(j) }
                            signal::stop(c2)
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

// isEAGAIN reports whether err is an EAGAIN error from a process execution.
function is_eagain(mutable err: Error) -> boolean {
    {
        let (mutable p, mutable ok) = try_as<&fs::PathError>(err)
        if ok {
            err = p.err
        }
    }
    return err == syscall::EAGAIN
}
