// Copyright 2017 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build darwin || dragonfly || freebsd || linux || netbsd || openbsd
// +build darwin dragonfly freebsd linux netbsd openbsd

// This is in testprognet instead of testprog because testprog
// must not import anything (like net, but also like os/signal)
// that kicks off background goroutines during init.

module main

import fmt
import io
import os
import os.exec
import os.signal
import runtime
import sync
import syscall
import time

function init() {
    register("SignalDuringExec", signal_during_exec)
    register("SignalDuringExecPgrp", signal_during_exec_pgrp)
    register("Nop", nop)
}

export function signal_during_exec() {
    let mutable cmd = exec::command(os::args[0], "SignalDuringExecPgrp")
    cmd.stdout = os::stdout
    cmd.stderr = os::stderr
    cmd.sys_proc_attr = &syscall::SysProcAttr { setpgid: true }
    let (mutable rp, mutable wp, mutable err) = os::pipe()
    if err != nil {
        fmt::printf("Failed to create pipe: %v", err)
        return
    }
    cmd.extra_files = ([&os::File]) { rp }
    {
        let mutable err_1 = cmd.run()
        if err_1 != nil {
            fmt::printf("Run failed: %v", err_1)
        }
    }
    runtime::keep_alive(wp)
}

export function signal_during_exec_pgrp() {
    let mutable f = os::new_file(3, "pipe")
    concurrently { function() {
            io::read_all(f)
            os::exit(1)
        }() }
    let mutable pgrp = syscall::getpgrp()
    const TRIES = 10
    let mutable wg: sync::WaitGroup = sync::WaitGroup {}
    let mutable c = Channel<os::Signal>::new(TRIES)
    signal::notify(c, syscall::SIGWINCH)
    wg.add(1)
    concurrently { function() {
            defer wg.done()
            for _ in c {
            }
        }() }
    {
        let mutable i = 0
        while i < TRIES {
            time::sleep(time::MICROSECOND)
            wg.add(2)
            concurrently { function() {
                    defer wg.done()
                    let mutable cmd = exec::command(os::args[0], "Nop")
                    cmd.stdout = os::stdout
                    cmd.stderr = os::stderr
                    {
                        let mutable err = cmd.run()
                        if err != nil {
                            fmt::printf("Start failed: %v", err)
                        }
                    }
                }() }
            concurrently { function() {
                    defer wg.done()
                    syscall::kill(-pgrp, syscall::SIGWINCH)
                }() }
            i += 1
        }
    }
    signal::stop(c)
    close(c)
    wg.wait()
    fmt::println("OK")
}

export function nop() {
}
