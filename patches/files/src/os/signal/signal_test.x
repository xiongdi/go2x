// Copyright 2009 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
//x:build unix

// X 0.0.3 — src/os/signal/signal_test.x
module signal

import bytes
import context
import errors
import flag
import fmt
import internal.testenv
import os
import os.exec
import runtime
import runtime.trace
import strconv
import strings
import sync
import syscall
import testing
import time
import unsafe as _

//x:linkname settle_time os/signal.settleTime
// settle_time is an upper bound on how long we expect signals to take to be
// delivered. Lower values make the test faster, but also flakier — especially
// on heavily loaded systems.
// The current value is set based on flakes observed in the Go builders.
let mutable settle_time = 100 * time::MILLISECOND

//x:linkname fatal_waiting_time os/signal.fatalWaitingTime
// fatal_waiting_time is an absurdly long time to wait for signals to be
// delivered but, using it, we (hopefully) eliminate test flakes on the
// build servers. See #46736 for discussion.
let fatal_waiting_time = 30 * time::SECOND

function init() {
    if testenv::builder() == "solaris-amd64-oraclerel" {
        settle_time = 5 * time::SECOND
    } else if runtime::GOOS == "linux" and strings::has_prefix(runtime::GOARCH, "ppc64") {
        settle_time = 5 * time::SECOND
    } else {
        {
            let s = os::getenv("GO_TEST_TIMEOUT_SCALE")
            if s != "" {
                {
                    let (scale, err) = strconv::atoi(s)
                    if err == nil {
                        settle_time *= scale as time::Duration
                    }
                }
            }
        }
    }
}

//x:linkname wait_sig os/signal.waitSig
function wait_sig(mutable t: &testing::T, c: Channel<os::Signal>, sig: os::Signal) {
    t.helper()
    wait_sig1(t, c, sig, false)
}

//x:linkname wait_sig_all os/signal.waitSigAll
function wait_sig_all(mutable t: &testing::T, c: Channel<os::Signal>, sig: os::Signal) {
    t.helper()
    wait_sig1(t, c, sig, true)
}

//x:linkname wait_sig1 os/signal.waitSig1
function wait_sig1(mutable t: &testing::T, c: Channel<os::Signal>, sig: os::Signal, all: boolean) {
    t.helper()
    let start = time::now()
    let mutable timer = time::new_timer(settle_time / 10)
    defer timer.stop()
    while time::since(start) < fatal_waiting_time {
        wait race {
            let s = c.receive() => {
                if s == sig {
                    return
                }
                if not all or s != syscall::SIGURG {
                    t.fatalf("signal was %v, want %v", s, sig)
                }
            }
            timer.c.receive() => {
                timer.reset(settle_time / 10)
            }
        }
    }
    t.fatalf("timeout after %v waiting for %v", fatal_waiting_time, sig)
}

// quiesce waits until we can be reasonably confident that all pending signals
// have been delivered by the OS.
function quiesce() {
    let start = time::now()
    while time::since(start) < settle_time {
        time::sleep(settle_time / 10)
    }
}

//x:linkname test_signal os/signal.TestSignal
// Test that basic signal handling works.
export function test_signal(mutable t: &testing::T) {
    let c = Channel<os::Signal>::new(1)
    notify(c, syscall::SIGHUP)
    defer stop(c)
    t.logf("sighup...")
    syscall::kill(syscall::getpid(), syscall::SIGHUP)
    wait_sig(t, c, syscall::SIGHUP)
    let c1 = Channel<os::Signal>::new(10)
    notify(c1)
    reset(syscall::SIGURG)
    defer stop(c1)
    t.logf("sigwinch...")
    syscall::kill(syscall::getpid(), syscall::SIGWINCH)
    wait_sig_all(t, c1, syscall::SIGWINCH)
    t.logf("sighup...")
    syscall::kill(syscall::getpid(), syscall::SIGHUP)
    wait_sig_all(t, c1, syscall::SIGHUP)
    t.logf("sighup...")
    syscall::kill(syscall::getpid(), syscall::SIGHUP)
    wait_sig_all(t, c1, syscall::SIGHUP)
    wait_sig(t, c, syscall::SIGHUP)
}

//x:linkname test_stress os/signal.TestStress
export function test_stress(t: &testing::T) {
    let mutable dur = 3 * time::SECOND
    if testing::short() {
        dur = 100 * time::MILLISECOND
    }
    defer runtime::gomaxprocs(runtime::gomaxprocs(4))
    let sig = Channel<os::Signal>::new(1)
    notify(sig, syscall::SIGUSR1)
    concurrently { function() {
        let stop_1 = time::after(dur)
        loop {
            wait race {
                stop_1.receive() => {
                    quiesce()
                    stop(sig)
                    sig.close()
                    return
                }
                _ => {
                    syscall::kill(syscall::getpid(), syscall::SIGUSR1)
                    runtime::gosched()
                }
            }
        }
    }() }
    for _ in sig {
    }
}

//x:linkname test_cancel os/signal.testCancel
function test_cancel(mutable t: &testing::T, ignore_1: boolean) {
    let c1 = Channel<os::Signal>::new(1)
    notify(c1, syscall::SIGWINCH)
    defer stop(c1)
    let c2 = Channel<os::Signal>::new(1)
    notify(c2, syscall::SIGHUP)
    defer stop(c2)
    syscall::kill(syscall::getpid(), syscall::SIGWINCH)
    wait_sig(t, c1, syscall::SIGWINCH)
    syscall::kill(syscall::getpid(), syscall::SIGHUP)
    wait_sig(t, c2, syscall::SIGHUP)
    if ignore_1 {
        ignore(syscall::SIGWINCH, syscall::SIGHUP)
    } else {
        reset(syscall::SIGWINCH, syscall::SIGHUP)
    }
    syscall::kill(syscall::getpid(), syscall::SIGWINCH)
    if ignore_1 {
        syscall::kill(syscall::getpid(), syscall::SIGHUP)
    }
    quiesce()
    wait race {
        let s = c1.receive() => {
            t.errorf("unexpected signal %v", s)
        }
        _ => {
        }
    }
    wait race {
        let s = c2.receive() => {
            t.errorf("unexpected signal %v", s)
        }
        _ => {
        }
    }
    notify(c1, syscall::SIGWINCH)
    notify(c2, syscall::SIGHUP)
    quiesce()
}

//x:linkname test_reset os/signal.TestReset
// Test that Reset cancels registration for listed signals on all channels.
export function test_reset(t: &testing::T) {
    test_cancel(t, false)
}

//x:linkname test_ignore os/signal.TestIgnore
// Test that Ignore cancels registration for listed signals on all channels.
export function test_ignore(t: &testing::T) {
    test_cancel(t, true)
}

//x:linkname test_ignored os/signal.TestIgnored
// Test that Ignored correctly detects changes to the ignored status of a signal.
export function test_ignored(mutable t: &testing::T) {
    let c = Channel<os::Signal>::new(1)
    notify(c, syscall::SIGWINCH)
    if ignored(syscall::SIGWINCH) {
        t.errorf("expected SIGWINCH to not be ignored.")
    }
    stop(c)
    ignore(syscall::SIGWINCH)
    if not ignored(syscall::SIGWINCH) {
        t.errorf("expected SIGWINCH to be ignored when explicitly ignoring it.")
    }
    reset()
}

//x:linkname check_sighup_ignored os/signal.checkSighupIgnored
let check_sighup_ignored = flag::bool_val("check_sighup_ignored", false, "if true, TestDetectNohup will fail if SIGHUP is not ignored.")

//x:linkname test_detect_nohup os/signal.TestDetectNohup
// Test that Ignored(SIGHUP) correctly detects whether it is being run under nohup.
export function test_detect_nohup(mutable t: &testing::T) {
    if *check_sighup_ignored {
        if not ignored(syscall::SIGHUP) {
            t.fatal("SIGHUP is not ignored.")
        } else {
            t.log("SIGHUP is ignored.")
        }
    } else {
        defer reset()
        let c = Channel<os::Signal>::new(1)
        notify(c, syscall::SIGHUP)
        {
            let (out, err) = testenv::command(t, testenv::executable(t), "-test.run=^test_detect_nohup$", "-check_sighup_ignored").combined_output()
            if err == nil {
                t.errorf("ran test with -check_sighup_ignored and it succeeded: expected failure.\nOutput:\n%s", out)
            }
        }
        stop(c)
        let (_, mutable err) = os::stat("/usr/bin/nohup")
        if err != nil {
            t.skip("cannot find nohup; skipping second half of test")
        }
        ignore(syscall::SIGHUP)
        os::remove("nohup.out")
        let (out, _re_0_1) = testenv::command(t, "/usr/bin/nohup", testenv::executable(t), "-test.run=^test_detect_nohup$", "-check_sighup_ignored").combined_output()
        err = _re_0_1
        let (data, _) = os::read_file("nohup.out")
        os::remove("nohup.out")
        if err != nil {
            if runtime::GOOS == "darwin" and strings::contains(out as string, "nohup: can't detach from console: Inappropriate ioctl for device") {
                t.skip("Skipping nohup test due to darwin builder limitation. See https://go.dev/issue/63875.")
            }
            t.errorf("ran test with -check_sighup_ignored under nohup and it failed: expected success.\nError: %v\nOutput:\n%s%s", err, out, data)
        }
    }
}

//x:linkname send_uncaught_sighup os/signal.sendUncaughtSighup
let send_uncaught_sighup = flag::int_val("send_uncaught_sighup", 0, "send uncaught SIGHUP during TestStop")

//x:linkname die_from_sighup os/signal.dieFromSighup
let die_from_sighup = flag::bool_val("die_from_sighup", false, "wait to die from uncaught SIGHUP")

//x:linkname test_stop os/signal.TestStop
// Test that Stop cancels the channel's registrations.
export function test_stop(mutable t: &testing::T) {
    let sigs: [syscall::Signal] = [syscall::SIGWINCH, syscall::SIGHUP, syscall::SIGUSR1]
    for sig in sigs {
        t.run(fmt::sprint(sig), function(mutable t: &testing::T) {
            t.parallel()
            let mutable may_have_blocked_signal = false
            if not ignored(sig) and (sig != syscall::SIGHUP or *send_uncaught_sighup == 1) {
                syscall::kill(syscall::getpid(), sig)
                quiesce()
                may_have_blocked_signal = true
            }
            let c = Channel<os::Signal>::new(1)
            notify(c, sig)
            syscall::kill(syscall::getpid(), sig)
            wait_sig(t, c, sig)
            if may_have_blocked_signal {
                quiesce()
                wait race {
                    c.receive() => {
                    }
                    _ => {
                    }
                }
            }
            stop(c)
            if sig != syscall::SIGHUP or *send_uncaught_sighup == 2 {
                syscall::kill(syscall::getpid(), sig)
                quiesce()
                wait race {
                    let s = c.receive() => {
                        t.errorf("unexpected signal %v", s)
                    }
                    _ => {
                    }
                }
                notify(c, sig)
                quiesce()
                stop(c)
            }
        })
    }
}

//x:linkname test_nohup os/signal.TestNohup
// Test that when run under nohup, an uncaught SIGHUP does not kill the program.
export function test_nohup(mutable t: &testing::T) {
    t.run("uncaught", function(mutable t: &testing::T) {
        let c = Channel<os::Signal>::new(1)
        notify(c, syscall::SIGHUP)
        t.cleanup(function() {
            stop(c)
        })
        let mutable sub_timeout: time::Duration = 0
        {
            let (deadline, ok) = t.deadline()
            if ok {
                sub_timeout = time::until(deadline)
                sub_timeout -= sub_timeout / 10
            }
        }
        {
            let mutable i_iter_1 = 1
            while i_iter_1 <= 2 {
                let mutable i = i_iter_1
                t.run(fmt::sprintf("%d", i), function(mutable t: &testing::T) {
                    t.parallel()
                    let mutable args = ["-test.v", "-test.run=^test_stop$", "-send_uncaught_sighup=" + strconv::itoa(i), "-die_from_sighup"]
                    if sub_timeout != 0 {
                        args = args.appending(fmt::sprintf("-test.timeout=%v", sub_timeout))
                    }
                    let (out, err) = testenv::command(t, testenv::executable(t), args...).combined_output()
                    if err == nil {
                        t.errorf("ran test with -send_uncaught_sighup=%d and it succeeded: expected failure.\nOutput:\n%s", i, out)
                    } else {
                        t.logf("test with -send_uncaught_sighup=%d failed as expected.\nError: %v\nOutput:\n%s", i, err, out)
                    }
                })
                i_iter_1 += 1
            }
        }
    })
    t.run("nohup", function(mutable t: &testing::T) {
        if runtime::GOOS == "darwin" and os::getenv("TMUX") != "" {
            t.skip("Skipping nohup test due to running in tmux on darwin")
        }
        let (_, err) = exec::look_path("nohup")
        if err != nil {
            t.skip("cannot find nohup; skipping second half of test")
        }
        let mutable sub_timeout: time::Duration = 0
        {
            let (deadline, ok) = t.deadline()
            if ok {
                sub_timeout = time::until(deadline)
                sub_timeout -= sub_timeout / 10
            }
        }
        {
            let mutable i_iter_2 = 1
            while i_iter_2 <= 2 {
                let mutable i = i_iter_2
                t.run(fmt::sprintf("%d", i), function(mutable t: &testing::T) {
                    t.parallel()
                    let mutable args = [os::args[0], "-test.v", "-test.run=^test_stop$", "-send_uncaught_sighup=" + strconv::itoa(i)]
                    if sub_timeout != 0 {
                        args = args.appending(fmt::sprintf("-test.timeout=%v", sub_timeout))
                    }
                    let (out, err) = testenv::command(t, "nohup", args...).combined_output()
                    if err != nil {
                        if runtime::GOOS == "darwin" and strings::contains(out as string, "nohup: can't detach from console: Inappropriate ioctl for device") {
                            t.logf("Skipping nohup test due to darwin builder limitation. See https://go.dev/issue/63875.")
                            return
                        }
                        t.errorf("ran test with -send_uncaught_sighup=%d under nohup and it failed: expected success.\nError: %v\nOutput:\n%s", i, err, out)
                    } else {
                        t.logf("ran test with -send_uncaught_sighup=%d under nohup.\nOutput:\n%s", i, out)
                    }
                })
                i_iter_2 += 1
            }
        }
    })
}

//x:linkname test_sigcont os/signal.TestSIGCONT
// Test that SIGCONT works (issue 8953).
export function test_sigcont(t: &testing::T) {
    let c = Channel<os::Signal>::new(1)
    notify(c, syscall::SIGCONT)
    defer stop(c)
    syscall::kill(syscall::getpid(), syscall::SIGCONT)
    wait_sig(t, c, syscall::SIGCONT)
}

//x:linkname test_atomic_stop os/signal.TestAtomicStop
// Test race between stopping and receiving a signal (issue 14571).
export function test_atomic_stop(mutable t: &testing::T) {
    if os::getenv("GO_TEST_ATOMIC_STOP") != "" {
        atomic_stop_test_program(t)
        t.fatal("atomicStopTestProgram returned")
    }
    testenv::must_have_exec(t)
    let cs = Channel<os::Signal>::new(1)
    notify(cs, syscall::SIGINT)
    defer stop(cs)
    const EXECS = 10
    {
        let mutable i = 0
        while i < EXECS {
            let mutable timeout = "0"
            {
                let (deadline, ok) = t.deadline()
                if ok {
                    timeout = time::until(deadline).string()
                }
            }
            let mutable cmd = testenv::command(t, testenv::executable(t), "-test.run=^test_atomic_stop$", "-test.timeout=" + timeout)
            cmd.env = os::environ().appending("GO_TEST_ATOMIC_STOP=1")
            let (out, err) = cmd.combined_output()
            if err == nil {
                if out.length() > 0 {
                    t.logf("iteration %d: output %s", i, out)
                }
            } else {
                t.logf("iteration %d: exit status %q: output: %s", i, err, out)
            }
            let lost = bytes::contains(out, "lost signal" as [byte])
            if lost {
                t.errorf("iteration %d: lost signal", i)
            }
            if err == nil {
                if out.length() > 0 and not lost {
                    t.errorf("iteration %d: unexpected output", i)
                }
            } else {
                {
                    let (mutable ee, ok) = try_as<&exec::ExitError>(err)
                    if not ok {
                        t.errorf("iteration %d: error (%v) has type %T; expected exec.ExitError", i, err, err)
                    } else {
                        {
                            let (ws, ok) = try_as<syscall::WaitStatus>(ee.process_state.sys())
                            if not ok {
                                t.errorf("iteration %d: error.Sys (%v) has type %T; expected syscall.WaitStatus", i, ee.process_state.sys(), ee.process_state.sys())
                            } else if not ws.signaled() or ws.signal() != syscall::SIGINT {
                                t.errorf("iteration %d: got exit status %v; expected SIGINT", i, ee)
                            }
                        }
                    }
                }
            }
            i += 1
        }
    }
}

//x:linkname atomic_stop_test_program os/signal.atomicStopTestProgram
// atomic_stop_test_program is run in a subprocess by TestAtomicStop.
// It tries to trigger a signal delivery race. This function should
// either catch a signal or die from it.
function atomic_stop_test_program(mutable t: &testing::T) {
    if ignored(syscall::SIGINT) {
        fmt::println("SIGINT is ignored")
        os::exit(1)
    }
    const TRIES = 10
    let mutable timeout = 2 * time::SECOND
    {
        let (deadline, ok) = t.deadline()
        if ok {
            timeout = time::until(deadline) / (TRIES + 1)
        }
    }
    let pid = syscall::getpid()
    let mutable printed = false
    {
        let mutable i = 0
        while i < TRIES {
            let cs = Channel<os::Signal>::new(1)
            notify(cs, syscall::SIGINT)
            let mutable wg = sync::WaitGroup {}
            wg.add(1)
            concurrently { function() {
                defer wg.done()
                stop(cs)
            }() }
            syscall::kill(pid, syscall::SIGINT)
            wait race {
                cs.receive() => {
                }
                time::after(timeout).receive() => {
                    if not printed {
                        fmt::print("lost signal on tries:")
                        printed = true
                    }
                    fmt::printf(" %d", i)
                }
            }
            wg.wait()
            i += 1
        }
    }
    if printed {
        fmt::print("\n")
    }
    os::exit(0)
}

//x:linkname test_time os/signal.TestTime
export function test_time(t: &testing::T) {
    let mutable dur = 3 * time::SECOND
    if testing::short() {
        dur = 100 * time::MILLISECOND
    }
    defer runtime::gomaxprocs(runtime::gomaxprocs(4))
    let sig = Channel<os::Signal>::new(1)
    notify(sig, syscall::SIGUSR1)
    let stop_1 = Channel<struct {}>::new()
    concurrently { function() {
        loop {
            wait race {
                stop_1.receive() => {
                    quiesce()
                    stop(sig)
                    sig.close()
                    return
                }
                _ => {
                    syscall::kill(syscall::getpid(), syscall::SIGUSR1)
                    runtime::gosched()
                }
            }
        }
    }() }
    let done = Channel<struct {}>::new()
    concurrently { function() {
        for _ in sig {
        }
        done.close()
    }() }
    let t0 = time::now()
    {
        let mutable t1 = t0
        while t1.sub(t0) < dur {
            t1 = time::now()
        }
    }
    stop_1.close()
    done.receive()
}

//x:linkname check_notify_context os/signal.checkNotifyContext
let check_notify_context = flag::bool_val("check_notify_ctx", false, "if true, TestNotifyContext will fail if SIGINT is not received.")

//x:linkname ctx_notify_times os/signal.ctxNotifyTimes
let ctx_notify_times = flag::int_val("ctx_notify_times", 1, "number of times a SIGINT signal should be received")

//x:linkname test_notify_context_notifications os/signal.TestNotifyContextNotifications
export function test_notify_context_notifications(mutable t: &testing::T) {
    if *check_notify_context {
        let (ctx, _) = notify_context(context::background(), syscall::SIGINT)
        let mutable wg = sync::WaitGroup {}
        let n = *ctx_notify_times
        wg.add(n)
        {
            let mutable i = 0
            while i < n {
                concurrently { function() {
                    syscall::kill(syscall::getpid(), syscall::SIGINT)
                    wg.done()
                }() }
                i += 1
            }
        }
        wg.wait()
        ctx.done().receive()
        {
            let got = context::cause(ctx).error()
            let want = "interrupt signal received"
            if got != want {
                t.errorf("context.Cause(ctx) = %q, want %q", got, want)
            }
        }
        fmt::println("received SIGINT")
        time::sleep(settle_time)
        return
    }
    t.parallel()
    let test_cases: [struct { name: string, n: integer }] = [struct { name: string, n: integer } { name: "once", n: 1 }, struct { name: string, n: integer } { name: "multiple", n: 10 }]
    for tc in test_cases {
        t.run(tc.name, function(mutable t: &testing::T) {
            t.parallel()
            let mutable sub_timeout: time::Duration = 0
            {
                let (deadline, ok) = t.deadline()
                if ok {
                    let timeout = time::until(deadline)
                    if timeout < 2 * settle_time {
                        t.fatalf("starting test with less than %v remaining", 2 * settle_time)
                    }
                    sub_timeout = timeout - timeout / 10
                }
            }
            let mutable args = ["-test.v", "-test.run=^test_notify_context_notifications$", "-check_notify_ctx", fmt::sprintf("-ctx_notify_times=%d", tc.n)]
            if sub_timeout != 0 {
                args = args.appending(fmt::sprintf("-test.timeout=%v", sub_timeout))
            }
            let (out, err) = testenv::command(t, testenv::executable(t), args...).combined_output()
            if err != nil {
                t.errorf("ran test with -check_notify_ctx_notification and it failed with %v.\nOutput:\n%s", err, out)
            }
            {
                let want = "received SIGINT\n" as [byte]
                if not bytes::contains(out, want) {
                    t.errorf("got %q, wanted %q", out, want)
                }
            }
        })
    }
}

//x:linkname test_notify_context_stop os/signal.TestNotifyContextStop
export function test_notify_context_stop(mutable t: &testing::T) {
    ignore(syscall::SIGHUP)
    if not ignored(syscall::SIGHUP) {
        t.errorf("expected SIGHUP to be ignored when explicitly ignoring it.")
    }
    let (parent, cancel_parent) = context::with_cancel(context::background())
    defer cancel_parent()
    let (c, stop) = notify_context(parent, syscall::SIGHUP)
    defer stop()
    if ignored(syscall::SIGHUP) {
        t.errorf("expected SIGHUP to not be ignored.")
    }
    {
        let want = "signal.NotifyContext(context.Background.WithCancel, [hangup])"
        let got = fmt::sprint(c)
        if want != got {
            t.errorf("c.String() = %q, wanted %q", got, want)
        }
    }
    stop()
    c.done().receive()
    {
        let got = c.err()
        if got != context::canceled {
            t.errorf("c.Err() = %q, want %q", got, context::canceled)
        }
    }
    {
        let got = context::cause(c)
        if got != context::canceled {
            t.errorf("context.Cause(c.Err()) = %q, want %q", got, context::canceled)
        }
    }
}

//x:linkname test_notify_context_cancel_parent os/signal.TestNotifyContextCancelParent
export function test_notify_context_cancel_parent(mutable t: &testing::T) {
    let (parent, cancel_parent) = context::with_cancel_cause(context::background())
    let parent_cause = errors::new("parent canceled")
    defer cancel_parent(parent_cause)
    let (c, stop) = notify_context(parent, syscall::SIGINT)
    defer stop()
    {
        let want = "signal.NotifyContext(context.Background.WithCancel, [interrupt])"
        let got = fmt::sprint(c)
        if want != got {
            t.errorf("c.String() = %q, want %q", got, want)
        }
    }
    cancel_parent(parent_cause)
    c.done().receive()
    {
        let got = c.err()
        if got != context::canceled {
            t.errorf("c.Err() = %q, want %q", got, context::canceled)
        }
    }
    {
        let got = context::cause(c)
        if got != parent_cause {
            t.errorf("context.Cause(c) = %q, want %q", got, parent_cause)
        }
    }
}

//x:linkname test_notify_context_premature_cancel_parent os/signal.TestNotifyContextPrematureCancelParent
export function test_notify_context_premature_cancel_parent(mutable t: &testing::T) {
    let (parent, cancel_parent) = context::with_cancel_cause(context::background())
    let parent_cause = errors::new("parent canceled")
    defer cancel_parent(parent_cause)
    cancel_parent(parent_cause)
    let (c, stop) = notify_context(parent, syscall::SIGINT)
    defer stop()
    {
        let want = "signal.NotifyContext(context.Background.WithCancel, [interrupt])"
        let got = fmt::sprint(c)
        if want != got {
            t.errorf("c.String() = %q, want %q", got, want)
        }
    }
    c.done().receive()
    {
        let got = c.err()
        if got != context::canceled {
            t.errorf("c.Err() = %q, want %q", got, context::canceled)
        }
    }
    {
        let got = context::cause(c)
        if got != parent_cause {
            t.errorf("context.Cause(c) = %q, want %q", got, parent_cause)
        }
    }
}

//x:linkname test_notify_context_simultaneous_stop os/signal.TestNotifyContextSimultaneousStop
export function test_notify_context_simultaneous_stop(mutable t: &testing::T) {
    let (c, stop) = notify_context(context::background(), syscall::SIGINT)
    defer stop()
    {
        let want = "signal.NotifyContext(context.Background, [interrupt])"
        let got = fmt::sprint(c)
        if want != got {
            t.errorf("c.String() = %q, want %q", got, want)
        }
    }
    let mutable wg = sync::WaitGroup {}
    let n = 10
    wg.add(n)
    {
        let mutable i = 0
        while i < n {
            concurrently { function() {
                stop()
                wg.done()
            }() }
            i += 1
        }
    }
    wg.wait()
    c.done().receive()
    {
        let got = c.err()
        if got != context::canceled {
            t.errorf("c.Err() = %q, want %q", got, context::canceled)
        }
    }
}

//x:linkname test_notify_context_stringer os/signal.TestNotifyContextStringer
export function test_notify_context_stringer(mutable t: &testing::T) {
    let (parent, cancel_parent) = context::with_cancel(context::background())
    defer cancel_parent()
    let (c, stop) = notify_context(parent, syscall::SIGHUP, syscall::SIGINT, syscall::SIGTERM)
    defer stop()
    let want = "signal.NotifyContext(context.Background.WithCancel, [hangup interrupt terminated])"
    {
        let got = fmt::sprint(c)
        if got != want {
            t.errorf("c.String() = %q, want %q", got, want)
        }
    }
}

//x:linkname test_signal_trace os/signal.TestSignalTrace
// #44193 test signal handling while stopping and starting the world.
export function test_signal_trace(mutable t: &testing::T) {
    let done = Channel<struct {}>::new()
    let quit = Channel<struct {}>::new()
    let c = Channel<os::Signal>::new(1)
    notify(c, syscall::SIGHUP)
    concurrently { function() {
        defer done.close()
        defer stop(c)
        let pid = syscall::getpid()
        loop {
            wait race {
                quit.receive() => {
                    return
                }
                _ => {
                    syscall::kill(pid, syscall::SIGHUP)
                }
            }
            wait_sig(t, c, syscall::SIGHUP)
        }
    }() }
    {
        let mutable i = 0
        while i < 100 {
            let mutable buf = &bytes::Buffer {}
            {
                let err = trace::start(buf)
                if err != nil {
                    t.fatalf("[%d] failed to start tracing: %v", i, err)
                }
            }
            trace::stop()
            let size = buf.len()
            if size == 0 {
                t.fatalf("[%d] trace is empty", i)
            }
            i += 1
        }
    }
    quit.close()
    done.receive()
}

//x:linkname test_notify_context_cause os/signal.TestNotifyContextCause
// #77639.
export function test_notify_context_cause(mutable t: &testing::T) {
    let (ctx, stop) = notify_context(t.context(), syscall::SIGINT)
    defer stop()
    syscall::kill(syscall::getpid(), syscall::SIGINT)
    ctx.done().receive()
    let mutable err = ctx.err()
    if err == nil {
        t.error("ctx.Err returned nil")
    } else if not errors::is_(err, context::canceled) {
        t.errorf("error %v is not context.Canceled", err)
    }
    err = context::cause(ctx)
    if err == nil {
        t.error("context.Cause returned nil")
    } else if not errors::is_(err, context::canceled) {
        t.errorf("cause %v is not context.Canceled", err)
    }
}
