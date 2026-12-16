// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
// Test broken pipes on Unix systems.
//
//x:build !plan9 && !js && !wasip1

// X 0.0.3 — src/os/pipe_test.x
module os_test

import bufio
import bytes
import fmt
import internal.testenv
import io
import io.fs
import os
import os.exec
import os.signal
import runtime
import strconv
import strings
import sync
import syscall
import testing
import time

export function test_epipe(mutable t: &testing::T) {
    let (mutable r, mutable w, mutable err) = os::pipe()
    if err != nil {
        t.fatal(err)
    }
    {
        let err = r.close()
        if err != nil {
            t.fatal(err)
        }
    }
    let mutable expect = syscall::EPIPE
    if runtime::GOOS == "windows" {
        expect = 232 as syscall::Errno
    }
    {
        let mutable i = 0
        while i < 20 {
            (_, err) = w.write("hi" as [byte])
            if err == nil {
                t.fatal("unexpected success of Write to broken pipe")
            }
            {
                let (pe, ok) = try_as<&fs::PathError>(err)
                if ok {
                    err = pe.err
                }
            }
            {
                let (se, ok) = try_as<&os::SyscallError>(err)
                if ok {
                    err = se.err
                }
            }
            if err != expect {
                t.errorf("iteration %d: got %v, expected %v", i, err, expect)
            }
            i += 1
        }
    }
}

export function test_std_pipe(mutable t: &testing::T) {
    when runtime::GOOS is {
        "windows" => {
            t.skip("Windows doesn't support SIGPIPE")
        }
    }
    if os::getenv("GO_TEST_STD_PIPE_HELPER") != "" {
        if os::getenv("GO_TEST_STD_PIPE_HELPER_SIGNAL") != "" {
            signal::notify(Channel<os::Signal>::new(1), syscall::SIGPIPE)
        }
        when os::getenv("GO_TEST_STD_PIPE_HELPER") is {
            "1" => {
                os::stdout.write("stdout" as [byte])
            }
            "2" => {
                os::stderr.write("stderr" as [byte])
            }
            "3" => {
                {
                    let (_, err) = os::new_file(3, "3").write("3" as [byte])
                    if err == nil {
                        os::exit(3)
                    }
                }
            }
            _ => {
                panic("unrecognized value for GO_TEST_STD_PIPE_HELPER")
            }
        }
        os::exit(0)
    }
    testenv::must_have_exec(t)
    let (mutable r, w, err) = os::pipe()
    if err != nil {
        t.fatal(err)
    }
    {
        let err = r.close()
        if err != nil {
            t.fatal(err)
        }
    }
    for sig in (([boolean]) { false, true }) {
        {
            let mutable dest = 1
            while dest < 4 {
                let mutable cmd = testenv::command(t, testenv::executable(t), "-test.run", "test_std_pipe")
                cmd.stdout = w
                cmd.stderr = w
                cmd.extra_files = ([&os::File]) { w }
                cmd.env = os::environ().appending(fmt::sprintf("GO_TEST_STD_PIPE_HELPER=%d", dest))
                if sig {
                    cmd.env = cmd.env.appending("GO_TEST_STD_PIPE_HELPER_SIGNAL=1")
                }
                {
                    let err = cmd.run()
                    if err == nil {
                        if not sig and dest < 3 {
                            t.errorf("unexpected success of write to closed pipe %d sig %t in child", dest, sig)
                        }
                    } else {
                        {
                            let (mutable ee, ok) = try_as<&exec::ExitError>(err)
                            if not ok {
                                t.errorf("unexpected exec error type %T: %v", err, err)
                            } else {
                                {
                                    let (ws, ok) = try_as<syscall::WaitStatus>(ee.process_state.sys())
                                    if not ok {
                                        t.errorf("unexpected wait status type %T: %v", ee.process_state.sys(), ee.process_state.sys())
                                    } else if ws.signaled() and ws.signal() == syscall::SIGPIPE {
                                        if sig or dest > 2 {
                                            t.errorf("unexpected SIGPIPE signal for descriptor %d sig %t", dest, sig)
                                        }
                                    } else {
                                        t.errorf("unexpected exit status %v for descriptor %d sig %t", err, dest, sig)
                                    }
                                }
                            }
                        }
                    }
                }
                dest += 1
            }
        }
    }
    let mutable cmd = testenv::command(t, testenv::executable(t), "-test.run", "test_std_pipe")
    cmd.stdout = w
    let mutable stderr = bytes::Buffer {}
    cmd.stderr = &stderr
    cmd.env = cmd.environ().appending("GO_TEST_STD_PIPE_HELPER=1")
    {
        let err = cmd.run()
        if err == nil {
            t.errorf("unexpected success of write to closed stdout")
        } else {
            {
                let (mutable ee, ok) = try_as<&exec::ExitError>(err)
                if not ok {
                    t.errorf("unexpected exec error type %T: %v", err, err)
                } else {
                    {
                        let (ws, ok) = try_as<syscall::WaitStatus>(ee.process_state.sys())
                        if not ok {
                            t.errorf("unexpected wait status type %T: %v", ee.process_state.sys(), ee.process_state.sys())
                        } else if not ws.signaled() or ws.signal() != syscall::SIGPIPE {
                            t.errorf("unexpected exit status %v for write to closed stdout", err)
                        }
                    }
                }
            }
        }
    }
    {
        let output = stderr.bytes()
        if output.length() > 0 {
            t.errorf("unexpected output on stderr: %s", output)
        }
    }
}

function test_closed_pipe_race(mutable t: &testing::T, read: boolean) {
    let mutable limit = 1
    if not read {
        limit = 131073
        {
            let (b, err) = os::read_file("/proc/sys/fs/pipe-max-size")
            if err == nil {
                {
                    let (i, err) = strconv::atoi(strings::trim_space(b as string))
                    if err == nil {
                        limit = i + 1
                    }
                }
            }
        }
        t.logf("using pipe write limit of %d", limit)
    }
    let (mutable r, mutable w, mutable err) = os::pipe()
    if err != nil {
        t.fatal(err)
    }
    defer r.close()
    defer w.close()
    concurrently { function() {
        time::sleep(20 * time::MILLISECOND)
        let mutable err: Error = nil
        if read {
            err = r.close()
        } else {
            err = w.close()
        }
        if err != nil {
            t.error(err)
        }
    }() }
    let b = ([byte])::with_length(limit)
    if read {
        (_, err) = r.read(b[..])
    } else {
        (_, err) = w.write(b[..])
    }
    if err == nil {
        t.error("I/O on closed pipe unexpectedly succeeded")
    } else {
        {
            let (pe, ok) = try_as<&fs::PathError>(err)
            if not ok {
                t.errorf("I/O on closed pipe returned unexpected error type %T; expected fs.PathError", pe)
            } else if pe.err != fs::err_closed {
                t.errorf("got error %q but expected %q", pe.err, fs::err_closed)
            } else {
                t.logf("I/O returned expected error %q", err)
            }
        }
    }
}

export function test_closed_pipe_race_read(t: &testing::T) {
    test_closed_pipe_race(t, true)
}

export function test_closed_pipe_race_write(t: &testing::T) {
    test_closed_pipe_race(t, false)
}

// Issue 20915: Reading on nonblocking fd should not return "waiting
// for unsupported file type." Currently it returns EAGAIN; it is
// possible that in the future it will simply wait for data.
export function test_read_nonblocking_fd(mutable t: &testing::T) {
    when runtime::GOOS is {
        "windows" => {
            t.skip("Windows doesn't support SetNonblock")
        }
    }
    if os::getenv("GO_WANT_READ_NONBLOCKING_FD") == "1" {
        let fd = os::stdin.fd() as SyscallDescriptor
        syscall::set_nonblock(fd, true)
        defer syscall::set_nonblock(fd, false)
        let (_, err) = os::stdin.read(([byte])::with_length(1))
        if err != nil {
            {
                let (perr, ok) = try_as<&fs::PathError>(err)
                if not ok or perr.err != syscall::EAGAIN {
                    t.fatalf("read on nonblocking stdin got %q, should have gotten EAGAIN", err)
                }
            }
        }
        os::exit(0)
    }
    testenv::must_have_exec(t)
    t.parallel()
    let (mutable r, mutable w, mutable err) = os::pipe()
    if err != nil {
        t.fatal(err)
    }
    defer r.close()
    defer w.close()
    let mutable cmd = testenv::command(t, testenv::executable(t), "-test.run=^" + t.name() + "$")
    cmd.env = cmd.environ().appending("GO_WANT_READ_NONBLOCKING_FD=1")
    cmd.stdin = r
    let (output, _re_0_1) = cmd.combined_output()
    err = _re_0_1
    t.logf("%s", output)
    if err != nil {
        t.errorf("child process failed: %v", err)
    }
}

export function test_close_with_blocking_read_by_new_file(mutable t: &testing::T) {
    t.parallel()
    let p: [SyscallDescriptor; 2] = ([SyscallDescriptor; 2])::zero()
    let err = syscall::pipe(p[..])
    if err != nil {
        t.fatal(err)
    }
    test_close_with_blocking_read(t, os::new_file(p[0] as uintptr, "reader"), os::new_file(p[1] as uintptr, "writer"))
}

export function test_close_with_blocking_read_by_fd(mutable t: &testing::T) {
    t.parallel()
    let (mutable r, w, err) = os::pipe()
    if err != nil {
        t.fatal(err)
    }
    _ = r.fd()
    test_close_with_blocking_read(t, r, w)
}

// Test that we don't let a blocking read prevent a close.
function test_close_with_blocking_read(mutable t: &testing::T, mutable r: &os::File, mutable w: &os::File) {
    let entering_read = Channel<struct {}>::new()
    let done = Channel<struct {}>::new()
    concurrently { function() {
        let b: [byte; 1] = ([byte; 1])::zero()
        entering_read.close()
        let (_, mutable err) = r.read(b[..])
        if err == nil {
            t.error("I/O on closed pipe unexpectedly succeeded")
        }
        {
            let (pe, ok) = try_as<&fs::PathError>(err)
            if ok {
                err = pe.err
            }
        }
        if err != io::eof and err != fs::err_closed {
            t.errorf("got %v, expected EOF or closed", err)
        }
        done.close()
    }() }
    entering_read.receive()
    time::sleep(20 * time::MILLISECOND)
    {
        let err = r.close()
        if err != nil {
            t.error(err)
        }
    }
    w.close()
    done.receive()
}

export function test_pipe_eof(mutable t: &testing::T) {
    t.parallel()
    let (r, w, err) = os::pipe()
    if err != nil {
        t.fatal(err)
    }
    test_pipe_eof_inner(t, r, w)
}

// test_pipe_eof_inner tests that when the write side of a pipe or FIFO is closed,
// a blocked Read call on the reader side returns io.EOF.
// This scenario previously failed to unblock the Read call on darwin.
// (See https://go.dev/issue/24164.)
function test_pipe_eof_inner(mutable t: &testing::T, r: io::ReadCloser, w: io::WriteCloser) {
    let mutable park_delay = 10 * time::MILLISECOND
    if testing::short() {
        park_delay = 100 * time::MICROSECOND
    }
    let writer_done = Channel<struct {}>::new()
    defer function() {
        {
            let err = r.close()
            if err != nil {
                t.errorf("error closing reader: %v", err)
            }
        }
        writer_done.receive()
    }()
    let write = Channel<integer>::new(1)
    concurrently { function() {
        defer writer_done.close()
        for i in write {
            time::sleep(park_delay)
            let (_, err) = fmt::fprintf(w, "line %d\n", i)
            if err != nil {
                t.errorf("error writing to fifo: %v", err)
                return
            }
        }
        time::sleep(park_delay)
        {
            let err = w.close()
            if err != nil {
                t.errorf("error closing writer: %v", err)
            }
        }
    }() }
    let mutable rbuf = bufio::new_reader(r)
    {
        let mutable i = 0
        while i < 3 {
            write.send(i)
            let (b, err) = rbuf.read_bytes('\n')
            if err != nil {
                t.fatal(err)
            }
            t.logf("%s\n", bytes::trim_space(b))
            i += 1
        }
    }
    write.close()
    let (b, err) = rbuf.read_bytes('\n')
    if err != io::eof or b.length() != 0 {
        t.errorf("ReadBytes: %q, %v; want \"\", io.EOF", b, err)
    }
}

// Issue 24481.
export function test_fd_race(mutable t: &testing::T) {
    let (mutable r, mutable w, err) = os::pipe()
    if err != nil {
        t.fatal(err)
    }
    defer r.close()
    defer w.close()
    let mutable wg = sync::WaitGroup {}
    let call = function() {
        defer wg.done()
        w.fd()
    }
    const TRIES = 100
    {
        let mutable i = 0
        while i < TRIES {
            wg.add(1)
            concurrently { call() }
            i += 1
        }
    }
    wg.wait()
}

export function test_fd_read_race(mutable t: &testing::T) {
    t.parallel()
    let (mutable r, mutable w, err) = os::pipe()
    if err != nil {
        t.fatal(err)
    }
    defer r.close()
    defer w.close()
    const COUNT = 10
    let c = Channel<boolean>::new(1)
    let mutable wg = sync::WaitGroup {}
    wg.add(1)
    concurrently { function() {
        defer wg.done()
        let buf: [byte; COUNT] = ([byte; 10])::zero()
        r.set_read_deadline(time::now().add(time::MINUTE))
        c.send(true)
        {
            let (_, err) = r.read(buf[..])
            if os::is_timeout(err) {
                t.error("read timed out")
            }
        }
    }() }
    wg.add(1)
    concurrently { function() {
        defer wg.done()
        c.receive()
        time::sleep(10 * time::MILLISECOND)
        r.fd()
        w.write(([byte])::with_length(COUNT))
        r.close()
    }() }
    wg.wait()
}
