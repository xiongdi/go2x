// Copyright 2012 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
//x:build unix

// X 0.0.3 — src/runtime/crash_unix_test.x
module runtime_test

import bytes
import internal.testenv
import io
import os
import os.exec
import runtime
import runtime.debug
import strings
import sync
import syscall
import testing
import time
import unsafe

function init() {
    if runtime::sigisblocked(syscall::SIGQUIT as integer) {
        testenv::sigquit = syscall::SIGKILL
    }
}

export function test_bad_open(mutable t: &testing::T) {
    let mutable nonfile = "/notreallyafile" as [byte]
    let fd = runtime::open(&nonfile[0], 0, 0)
    if fd != -1 {
        t.errorf("open(%q)=%d, want -1", nonfile, fd)
    }
    let mutable buf: [byte; 32] = ([byte; 32])::zero()
    let r = runtime::read(-1, (&buf[0]) as unsafe::Pointer, buf.length() as int32)
    {
        let got = r
        let want = -(syscall::EBADF as int32)
        if got != want {
            t.errorf("read()=%d, want %d", got, want)
        }
    }
    let w = runtime::write(~(0 as uintptr), (&buf[0]) as unsafe::Pointer, buf.length() as int32)
    {
        let got = w
        let want = -(syscall::EBADF as int32)
        if got != want {
            t.errorf("write()=%d, want %d", got, want)
        }
    }
    let c = runtime::close(-1)
    if c != -1 {
        t.errorf("close()=%d, want -1", c)
    }
}

export function test_crash_dumps_all_threads(mutable t: &testing::T) {
    if *flag_quick {
        t.skip("-quick")
    }
    when runtime::GOOS is {
        "darwin" | "dragonfly" | "freebsd" | "linux" | "netbsd" | "openbsd" | "illumos" | "solaris" => {
        }
        _ => {
            t.skipf("skipping; not supported on %v", runtime::GOOS)
        }
    }
    if runtime::GOOS == "openbsd" and (runtime::GOARCH == "arm" or runtime::GOARCH == "ppc64") {
        t.skipf("skipping; test fails on %s/%s - see issue #42464", runtime::GOOS, runtime::GOARCH)
    }
    if runtime::sigisblocked(syscall::SIGQUIT as integer) {
        t.skip("skipping; SIGQUIT is blocked, see golang.org/issue/19196")
    }
    testenv::must_have_go_build(t)
    if strings::contains(os::getenv("GOFLAGS"), "mayMoreStackPreempt") {
        testenv::skip_flaky(t, 55160)
    }
    let (exe, mutable err) = build_test_prog(t, "testprog")
    if err != nil {
        t.fatal(err)
    }
    let mutable cmd = testenv::command(t, exe, "CrashDumpsAllThreads")
    cmd = testenv::clean_cmd_env(cmd)
    cmd.dir = t.temp_dir()
    cmd.env = cmd.env.appending_all(["GOTRACEBACK=crash", "GOGC=off", "GODEBUG=asyncpreemptoff=1"])
    let mutable outbuf = bytes::Buffer {}
    cmd.stdout = &outbuf
    cmd.stderr = &outbuf
    let (mutable rp, mutable wp, _re_0_2) = os::pipe()
    err = _re_0_2
    if err != nil {
        t.fatal(err)
    }
    defer rp.close()
    cmd.extra_files = [wp]
    {
        let err = cmd.start()
        if err != nil {
            wp.close()
            t.fatalf("starting program: %v", err)
        }
    }
    {
        let err = wp.close()
        if err != nil {
            t.logf("closing write pipe: %v", err)
        }
    }
    {
        let (_, err) = rp.read(([byte])::with_length(1))
        if err != nil {
            t.fatalf("reading from pipe: %v", err)
        }
    }
    {
        let err = cmd.process.signal(syscall::SIGQUIT)
        if err != nil {
            t.fatalf("signal: %v", err)
        }
    }
    cmd.wait()
    let out = outbuf.bytes()
    let n = bytes::count(out, "main.crash_dumps_all_threads_loop(" as [byte])
    if n != 4 {
        t.errorf("found %d instances of main.crash_dumps_all_threads_loop; expected 4", n)
        t.logf("%s", out)
    }
}

export function test_panic_systemstack(mutable t: &testing::T) {
    if testing::short() {
        t.skip("Skipping in short mode (GOTRACEBACK=crash is slow)")
    }
    if runtime::sigisblocked(syscall::SIGQUIT as integer) {
        t.skip("skipping; SIGQUIT is blocked, see golang.org/issue/19196")
    }
    t.parallel()
    let mutable cmd = exec::command(testenv::executable(t), "testPanicSystemstackInternal")
    cmd = testenv::clean_cmd_env(cmd)
    cmd.dir = t.temp_dir()
    cmd.env = cmd.env.appending("GOTRACEBACK=crash")
    let (mutable pr, mutable pw, mutable err) = os::pipe()
    if err != nil {
        t.fatal("creating pipe: ", err)
    }
    cmd.stderr = pw
    {
        let err = cmd.start()
        if err != nil {
            t.fatal("starting command: ", err)
        }
    }
    defer cmd.process.wait()
    defer cmd.process.kill()
    {
        let err = pw.close()
        if err != nil {
            t.log("closing write pipe: ", err)
        }
    }
    defer pr.close()
    let buf = ([byte])::with_length(4)
    (_, err) = io::read_full(pr, buf)
    if err != nil or buf as string != "x\nx\n" {
        t.fatal("subprocess failed; output:\n", buf as string)
    }
    time::sleep(100 * time::MILLISECOND)
    {
        let err = cmd.process.signal(syscall::SIGQUIT)
        if err != nil {
            t.fatal("signaling subprocess: ", err)
        }
    }
    let (tb, _re_1_1) = io::read_all(pr)
    err = _re_1_1
    if err != nil {
        t.fatal("reading traceback from pipe: ", err)
    }
    let user_func = "test_panic_systemstack_internal"
    let sys_func = "blockOnSystemStackInternal"
    let n_user = bytes::count(tb, user_func as [byte])
    let n_sys = bytes::count(tb, sys_func as [byte])
    if n_user != 2 or n_sys != 2 {
        t.fatalf("want %d user stack frames in %s and %d system stack frames in %s, got %d and %d:\n%s", 2, user_func, 2, sys_func, n_user, n_sys, tb as string)
    }
    if bytes::contains(tb, "unexpected SPWRITE" as [byte]) {
        t.errorf("unexpected \"unexpected SPWRITE\" in traceback:\n%s", tb)
    }
}

function init() {
    if os::args.length() >= 2 and os::args[1] == "testPanicSystemstackInternal" {
        runtime::gc()
        debug::set_gc_percent(-1)
        runtime::gomaxprocs(2)
        concurrently { test_panic_systemstack_internal() }
        test_panic_systemstack_internal()
    }
}

function test_panic_systemstack_internal() {
    runtime::block_on_system_stack()
    os::exit(1)
}

export function test_signal_exit_status(mutable t: &testing::T) {
    testenv::must_have_go_build(t)
    let (exe, mutable err) = build_test_prog(t, "testprog")
    if err != nil {
        t.fatal(err)
    }
    err = testenv::clean_cmd_env(exec::command(exe, "SignalExitStatus")).run()
    if err == nil {
        t.error("test program succeeded unexpectedly")
    } else {
        {
            let (mutable ee, ok) = try_as<&exec::ExitError>(err)
            if not ok {
                t.errorf("error (%v) has type %T; expected exec.ExitError", err, err)
            } else {
                {
                    let (ws, ok) = try_as<syscall::WaitStatus>(ee.process_state.sys())
                    if not ok {
                        t.errorf("error.Sys (%v) has type %T; expected syscall.WaitStatus", ee.process_state.sys(), ee.process_state.sys())
                    } else if not ws.signaled() or ws.signal() != syscall::SIGTERM {
                        t.errorf("got %v; expected SIGTERM", ee)
                    }
                }
            }
        }
    }
}

export function test_signal_ignore_sigtrap(mutable t: &testing::T) {
    if runtime::GOOS == "openbsd" {
        testenv::skip_flaky(t, 49725)
    }
    let output = run_test_prog(t, "testprognet", "SignalIgnoreSIGTRAP")
    let want = "OK\n"
    if output != want {
        t.fatalf("want %s, got %s\n", want, output)
    }
}

export function test_signal_during_exec(mutable t: &testing::T) {
    when runtime::GOOS is {
        "darwin" | "dragonfly" | "freebsd" | "linux" | "netbsd" | "openbsd" => {
        }
        _ => {
            t.skipf("skipping test on %s", runtime::GOOS)
        }
    }
    let output = run_test_prog(t, "testprognet", "SignalDuringExec")
    let want = "OK\n"
    if output != want {
        t.fatalf("want %s, got %s\n", want, output)
    }
}

export function test_signal_m(mutable t: &testing::T) {
    let (r, w, errno) = runtime::pipe()
    if errno != 0 {
        t.fatal(errno as syscall::Errno)
    }
    defer function() {
        runtime::close(r)
        runtime::close(w)
    }()
    runtime::closeonexec(r)
    runtime::closeonexec(w)
    let mutable want: int64 = 0
    let mutable got: int64 = 0
    let mutable wg = sync::WaitGroup {}
    let ready = Channel<&runtime::M>::new()
    wg.add(1)
    concurrently { function() {
        runtime::lock_os_thread()
        (want, got) = runtime::wait_for_sigusr1(r, w, function(mp: &runtime::M) {
            ready.send(mp)
        })
        runtime::unlock_os_thread()
        wg.done()
    }() }
    let waiting_m = ready.receive()
    runtime::send_sigusr1(waiting_m)
    let mutable timer = time::after_func(time::SECOND, function() {
        let mutable bw = 1 as byte
        {
            let n = runtime::write(w as uintptr, (&bw) as unsafe::Pointer, 1)
            if n != 1 {
                t.errorf("pipe write failed: %d", n)
            }
        }
    })
    defer timer.stop()
    wg.wait()
    if got == -1 {
        t.fatal("signalM signal not received")
    } else if want != got {
        t.fatalf("signal sent to M %d, but received on M %d", want, got)
    }
}
