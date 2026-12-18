// Copyright 2020 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build !plan9 && !windows
// +build !plan9,!windows

module main

import "C" as c
import bytes
import errors
import fmt
import io
import log
import net
import os
import os.exec
import sync
import syscall
import time

function init() {
    register("EINTR", eintr)
    register("Block", block)
}

// Test various operations when a signal handler is installed without
// the SA_RESTART flag. This tests that the os and net APIs handle EINTR.
export function eintr() {
    {
        let mutable errno = C::clear_restart(C::int(syscall::SIGURG))
        if errno != 0 {
            log::fatal((errno as syscall::Errno))
        }
    }
    {
        let mutable errno_1 = C::clear_restart(C::int(syscall::SIGWINCH))
        if errno_1 != 0 {
            log::fatal((errno_1 as syscall::Errno))
        }
    }
    {
        let mutable errno_2 = C::clear_restart(C::int(syscall::SIGCHLD))
        if errno_2 != 0 {
            log::fatal((errno_2 as syscall::Errno))
        }
    }
    let mutable wg: sync::WaitGroup = sync::WaitGroup {}
    test_pipe(&wg)
    test_net(&wg)
    test_exec(&wg)
    wg.wait()
    fmt::println("OK")
}

// spin does CPU bound spinning and allocating for a millisecond,
// to get a SIGURG.
//
//x:noinline
function spin() -> (float, [byte]) {
    let mutable stop = time::now().add(time::MILLISECOND)
    let mutable r1 = 0.0
    let mutable r2 = ([byte])::with_length(200)
    while time::now().before(stop) {
        {
            let mutable i = 1
            while i < 1e6 {
                r1 += r1 / (i as float)
                r2 = r2.extend(bytes::repeat(([byte]) { (i as byte) }, 100))
                r2 = r2[100..]
                i += 1
            }
        }
    }
    return (r1, r2)
}

// winch sends a few SIGWINCH signals to the process.
function winch() {
    let mutable ticker = time::new_ticker(100 * time::MICROSECOND)
    defer ticker.stop()
    let mutable pid = syscall::getpid()
    {
        let mutable n = 10
        while n > 0 {
            syscall::kill(pid, syscall::SIGWINCH)
            ticker.c.receive()
            n -= 1
        }
    }
}

// sendSomeSignals triggers a few SIGURG and SIGWINCH signals.
function send_some_signals() {
    let mutable done = Channel<struct {}>::new()
    concurrently { function() {
            spin()
            close(done)
        }() }
    winch()
    done.receive()
}

// testPipe tests pipe operations.
function test_pipe(mutable wg: &sync::WaitGroup) {
    let (mutable r, mutable w, mutable err) = os::pipe()
    if err != nil {
        log::fatal(err)
    }
    {
        let mutable err_1 = syscall::set_nonblock((r.fd() as integer), false)
        if err_1 != nil {
            log::fatal(err_1)
        }
    }
    {
        let mutable err_2 = syscall::set_nonblock((w.fd() as integer), false)
        if err_2 != nil {
            log::fatal(err_2)
        }
    }
    wg.add(2)
    concurrently { function() {
            defer wg.done()
            defer w.close()
            send_some_signals()
            {
                let (_, mutable err_3) = w.write(bytes::repeat(([byte]) { 0 }, 2 << 20))
                if err_3 != nil {
                    log::fatal(err_3)
                }
            }
        }() }
    concurrently { function() {
            defer wg.done()
            defer r.close()
            let mutable b = ([byte])::with_length(1 << 20)
            {
                let (_, mutable err_4) = io::read_full(r, b)
                if err_4 != nil {
                    log::fatal(err_4)
                }
            }
            send_some_signals()
            {
                let (_, mutable err_5) = io::read_full(r, b)
                if err_5 != nil {
                    log::fatal(err_5)
                }
            }
        }() }
}

// testNet tests network operations.
function test_net(mutable wg: &sync::WaitGroup) {
    let (mutable ln, mutable err) = net::listen("tcp4", "127.0.0.1:0")
    if err != nil {
        if errors::is_(err, syscall::eafnosupport) or errors::is_(err, syscall::EPROTONOSUPPORT) {
            return
        }
        log::fatal(err)
    }
    wg.add(2)
    concurrently { function() {
            defer wg.done()
            defer ln.close()
            let (mutable c, mutable err_1) = ln.accept()
            if err_1 != nil {
                log::fatal(err_1)
            }
            defer c.close()
            let (mutable cf, _tmp) = assert_as<&net::TCPConn>(c).file()
            err_1 = _tmp
            if err_1 != nil {
                log::fatal(err_1)
            }
            defer cf.close()
            {
                let mutable err_2 = syscall::set_nonblock((cf.fd() as integer), false)
                if err_2 != nil {
                    log::fatal(err_2)
                }
            }
            send_some_signals()
            {
                let (_, mutable err_3) = cf.write(bytes::repeat(([byte]) { 0 }, 2 << 20))
                if err_3 != nil {
                    log::fatal(err_3)
                }
            }
        }() }
    concurrently { function() {
            defer wg.done()
            send_some_signals()
            let (mutable c_1, mutable err_4) = net::dial("tcp", ln.addr().string())
            if err_4 != nil {
                log::fatal(err_4)
            }
            defer c_1.close()
            let (mutable cf_1, _tmp_1) = assert_as<&net::TCPConn>(c_1).file()
            err_4 = _tmp_1
            if err_4 != nil {
                log::fatal(err_4)
            }
            defer cf_1.close()
            {
                let mutable err_5 = syscall::set_nonblock((cf_1.fd() as integer), false)
                if err_5 != nil {
                    log::fatal(err_5)
                }
            }
            let mutable b = ([byte])::with_length(1 << 20)
            {
                let (_, mutable err_6) = io::read_full(cf_1, b)
                if err_6 != nil {
                    log::fatal(err_6)
                }
            }
            send_some_signals()
            {
                let (_, mutable err_7) = io::read_full(cf_1, b)
                if err_7 != nil {
                    log::fatal(err_7)
                }
            }
        }() }
}

function test_exec(mutable wg: &sync::WaitGroup) {
    wg.add(1)
    concurrently { function() {
            defer wg.done()
            let mutable cmd = exec::command(os::args[0], "Block")
            let (mutable stdin, mutable err) = cmd.stdin_pipe()
            if err != nil {
                log::fatal(err)
            }
            cmd.stderr = &bytes::Buffer {}
            cmd.stdout = cmd.stderr
            {
                let mutable err_1 = cmd.start()
                if err_1 != nil {
                    log::fatal(err_1)
                }
            }
            concurrently { function() {
                    send_some_signals()
                    stdin.close()
                }() }
            {
                let mutable err_2 = cmd.wait()
                if err_2 != nil {
                    log::fatalf("%v:\n%s", err_2, cmd.stdout)
                }
            }
        }() }
}

// Block blocks until stdin is closed.
export function block() {
    io::copy(io::discard, os::stdin)
}
