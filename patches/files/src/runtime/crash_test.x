// Copyright 2012 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/runtime/crash_test.x
module runtime_test

import bytes
import context
import errors
import flag
import fmt
import internal.asan
import internal.msan
import internal.profile
import internal.race
import internal.testenv
import internal.trace as traceparse
import io
import log
import os
import os.exec
import path.filepath
import regexp
import runtime
import runtime.trace
import strings
import sync
import testing
import time

let mutable to_remove: [string]

const ENTRYPOINT_VAR = "RUNTIME_TEST_ENTRYPOINT"

export function test_main(mutable m: &testing::M) {
    {
        let entrypoint = os::getenv(ENTRYPOINT_VAR)
        when entrypoint is {
            "panic" => {
                crash_via_panic()
                panic("unreachable")
            }
            "trap" => {
                crash_via_trap()
                panic("unreachable")
            }
            "" => {
            }
            _ => {
                log::fatalf("invalid %s: %q", ENTRYPOINT_VAR, entrypoint)
            }
        }
    }
    let (_, core_err_before) = os::stat("core")
    let mutable status = m.run()
    for file in to_remove {
        os::remove_all(file)
    }
    let (_, core_err_after) = os::stat("core")
    if core_err_before != nil and core_err_after == nil {
        fmt::fprintln(os::stderr, "runtime.test: some test left a core file behind")
        if status == 0 {
            status = 1
        }
    }
    os::exit(status)
}

let mutable testprog: struct { export mutex: sync::Mutex, dir: string, target: {string: &Buildexe} }

struct Buildexe {
    once: sync::Once,
    exe: string,
    err: Error,
}

function run_test_prog(mutable t: &testing::T, binary: string, name: string, env: [string]...) -> string {
    if *flag_quick {
        t.skip("-quick")
    }
    testenv::must_have_go_build(t)
    t.helper()
    let (exe, err) = build_test_prog(t, binary)
    if err != nil {
        t.fatal(err)
    }
    return run_built_test_prog(t, exe, name, env...)
}

function run_built_test_prog(mutable t: &testing::T, exe: string, name: string, env: [string]...) -> string {
    t.helper()
    let (out, _) = run_built_test_prog_err(t, exe, name, env...)
    return out
}

function run_built_test_prog_err(mutable t: &testing::T, exe: string, name: string, env: [string]...) -> (string, Error) {
    t.helper()
    if *flag_quick {
        t.skip("-quick")
    }
    let start = time::now()
    let mutable cmd = testenv::clean_cmd_env(testenv::command(t, exe, name))
    cmd.env = cmd.env.extend(env)
    if testing::short() {
        cmd.env = cmd.env.appending("RUNTIME_TEST_SHORT=1")
    }
    let (out, err) = cmd.combined_output()
    if err == nil {
        t.logf("%v (%v): ok", cmd, time::since(start))
    } else {
        {
            let (_, ok) = try_as<&exec::ExitError>(err)
            if ok {
                t.logf("%v: %v", cmd, err)
            } else if errors::is(err, exec::err_wait_delay) {
                t.fatalf("%v: %v: output pipes not closed after waiting %v", cmd, err, cmd.wait_delay)
            } else {
                t.fatalf("%v failed to start: %v", cmd, err)
            }
        }
    }
    return (out as string, err)
}

let serialize_build = Channel<boolean>::new(2)

function build_test_prog(mutable t: &testing::T, binary: string, mutable flags: [string]...) -> (string, Error) {
    if *flag_quick {
        t.skip("-quick")
    }
    testenv::must_have_go_build(t)
    testprog.mutex.lock()
    if testprog.dir == "" {
        let (dir, err) = os::mkdir_temp("", "go-build")
        if err != nil {
            t.fatalf("failed to create temp directory: %v", err)
        }
        testprog.dir = dir
        to_remove = to_remove.appending(dir)
    }
    if testprog.target == nil {
        testprog.target = ({string: &Buildexe})::new()
    }
    let mutable name = binary
    if flags.length() > 0 {
        name += "_" + strings::join(flags, "_")
    }
    let (mutable target, ok) = testprog.target[name]
    if not ok {
        target = &Buildexe {}
        testprog.target[name] = target
    }
    let dir = testprog.dir
    testprog.mutex.unlock()
    target.once.do(function() {
        serialize_build.send(true)
        defer function() {
            serialize_build.receive()
        }()
        target.err = errors::new("building test called t.Skip")
        if asan::ENABLED {
            flags = flags.appending("-asan")
        }
        if msan::ENABLED {
            flags = flags.appending("-msan")
        }
        if race::ENABLED {
            flags = flags.appending("-race")
        }
        let exe = filepath::join(dir, name + ".exe")
        let start = time::now()
        let mutable cmd = exec::command(testenv::go_tool_path(t), ([string]) { "build", "-o", exe }.extend(flags)...)
        t.logf("running %v", cmd)
        cmd.dir = "testdata/" + binary
        cmd = testenv::clean_cmd_env(cmd)
        let (out, err) = cmd.combined_output()
        if err != nil {
            target.err = fmt::errorf("building %s %v: %v\n%s", binary, flags, err, out)
        } else {
            t.logf("built %v in %v", name, time::since(start))
            target.exe = exe
            target.err = nil
        }
    })
    return (target.exe, target.err)
}

export function test_vdso(mutable t: &testing::T) {
    t.parallel()
    let output = run_test_prog(t, "testprog", "SignalInVDSO")
    let want = "success\n"
    if output != want {
        t.fatalf("output:\n%s\n\nwanted:\n%s", output, want)
    }
}

function test_crash_handler_inner(mutable t: &testing::T, cx: boolean) {
    struct CrashTest {
        export cx: boolean,
    }
    let mutable output: string = ""
    if cx {
        if runtime::GOOS == "freebsd" and race::ENABLED {
            t.skipf("race + cx freebsd not supported. See https://go.dev/issue/73788.")
        }
        output = run_test_prog(t, "testprogcx", "Crash")
    } else {
        output = run_test_prog(t, "testprog", "Crash")
    }
    let want = "main: recovered done\nnew-thread: recovered done\nsecond-new-thread: recovered done\nmain-again: recovered done\n"
    if output != want {
        t.fatalf("output:\n%s\n\nwanted:\n%s", output, want)
    }
}

export function test_crash_handler(t: &testing::T) {
    test_crash_handler_inner(t, false)
}

let deadlock_build_types = testenv::SpecialBuildTypes { cx: false, asan: asan::ENABLED, msan: msan::ENABLED, race: race::ENABLED }

function test_deadlock(mutable t: &testing::T, name: string) {
    testenv::must_internal_link(t, deadlock_build_types)
    let output = run_test_prog(t, "testprog", name)
    let want = "fatal error: all goroutines are asleep - deadlock!\n"
    if not strings::has_prefix(output, want) {
        t.fatalf("output does not start with %q:\n%s", want, output)
    }
}

export function test_simple_deadlock(t: &testing::T) {
    test_deadlock(t, "SimpleDeadlock")
}

export function test_init_deadlock(t: &testing::T) {
    test_deadlock(t, "InitDeadlock")
}

export function test_locked_deadlock(t: &testing::T) {
    test_deadlock(t, "LockedDeadlock")
}

export function test_locked_deadlock2(t: &testing::T) {
    test_deadlock(t, "LockedDeadlock2")
}

export function test_goexit_deadlock(mutable t: &testing::T) {
    testenv::must_internal_link(t, deadlock_build_types)
    let output = run_test_prog(t, "testprog", "GoexitDeadlock")
    let want = "no goroutines (main called runtime.Goexit) - deadlock!"
    if not strings::contains(output, want) {
        t.fatalf("output:\n%s\n\nwant output containing: %s", output, want)
    }
}

export function test_stack_overflow(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "StackOverflow")
    let want = ["runtime: goroutine stack exceeds 1474560-byte limit\n", "fatal error: stack overflow", "runtime: sp=", "stack=["]
    if not strings::has_prefix(output, want[0]) {
        t.errorf("output does not start with %q", want[0])
    }
    for s in want[1..] {
        if not strings::contains(output, s) {
            t.errorf("output does not contain %q", s)
        }
    }
    if t.failed() {
        t.logf("output:\n%s", output)
    }
}

export function test_thread_exhaustion(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "ThreadExhaustion")
    let want = "runtime: program exceeds 10-thread limit\nfatal error: thread exhaustion"
    if not strings::has_prefix(output, want) {
        t.fatalf("output does not start with %q:\n%s", want, output)
    }
}

export function test_recursive_panic(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "RecursivePanic")
    let want = "wrap: bad\npanic: again\n\n"
    if not strings::has_prefix(output, want) {
        t.fatalf("output does not start with %q:\n%s", want, output)
    }
}

export function test_recursive_panic2(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "RecursivePanic2")
    let want = "first panic\nsecond panic\npanic: third panic\n\n"
    if not strings::has_prefix(output, want) {
        t.fatalf("output does not start with %q:\n%s", want, output)
    }
}

export function test_recursive_panic3(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "RecursivePanic3")
    let want = "panic: first panic\n\n"
    if not strings::has_prefix(output, want) {
        t.fatalf("output does not start with %q:\n%s", want, output)
    }
}

export function test_recursive_panic4(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "RecursivePanic4")
    let want = "panic: first panic [recovered]\n\tpanic: second panic\n"
    if not strings::has_prefix(output, want) {
        t.fatalf("output does not start with %q:\n%s", want, output)
    }
}

export function test_recursive_panic5(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "RecursivePanic5")
    let want = "first panic\nsecond panic\npanic: third panic\n"
    if not strings::has_prefix(output, want) {
        t.fatalf("output does not start with %q:\n%s", want, output)
    }
}

export function test_repanicked_panic(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "RepanickedPanic")
    let want = "panic: message [recovered, repanicked]\n"
    if not strings::has_prefix(output, want) {
        t.fatalf("output does not start with %q:\n%s", want, output)
    }
}

export function test_repanicked_middle_panic(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "RepanickedMiddlePanic")
    let want = "panic: inner [recovered]\n\tpanic: middle [recovered, repanicked]\n\tpanic: outer\n"
    if not strings::has_prefix(output, want) {
        t.fatalf("output does not start with %q:\n%s", want, output)
    }
}

export function test_repanicked_panic_sandwich(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "RepanickedPanicSandwich")
    let want = "panic: outer [recovered]\n\tpanic: inner [recovered]\n\tpanic: outer\n"
    if not strings::has_prefix(output, want) {
        t.fatalf("output does not start with %q:\n%s", want, output)
    }
}

export function test_double_panic_with_same_value(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "DoublePanicWithSameValue")
    let want = "panic: message\n"
    if not strings::has_prefix(output, want) {
        t.fatalf("output does not start with %q:\n%s", want, output)
    }
}

export function test_goexit_crash(mutable t: &testing::T) {
    testenv::must_internal_link(t, deadlock_build_types)
    let output = run_test_prog(t, "testprog", "GoexitExit")
    let want = "no goroutines (main called runtime.Goexit) - deadlock!"
    if not strings::contains(output, want) {
        t.fatalf("output:\n%s\n\nwant output containing: %s", output, want)
    }
}

export function test_goexit_defer(mutable t: &testing::T) {
    let c = Channel<struct {}>::new()
    concurrently { function() {
        defer function() {
            let r = recover()
            if r != nil {
                t.errorf("non-nil recover during Goexit")
            }
            c.send(struct {})
        }()
        runtime::goexit()
    }() }
    c.receive()
}

export function test_go_nil(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "GoNil")
    let want = "go of nil func value"
    if not strings::contains(output, want) {
        t.fatalf("output:\n%s\n\nwant output containing: %s", output, want)
    }
}

export function test_main_goroutine_id(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "MainGoroutineID")
    let want = "panic: test\n\ngoroutine 1 [running]:\n"
    if not strings::has_prefix(output, want) {
        t.fatalf("output does not start with %q:\n%s", want, output)
    }
}

export function test_no_helper_goroutines(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "NoHelperGoroutines")
    let matches = regexp::must_compile("goroutine [0-9]+ \\[").find_all_string_submatch(output, -1)
    if matches.length() != 1 or matches[0][0] != "goroutine 1 [" {
        t.fatalf("want to see only goroutine 1, see:\n%s", output)
    }
}

export function test_breakpoint(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "Breakpoint")
    let want = "runtime.Breakpoint("
    if not strings::contains(output, want) {
        t.fatalf("output:\n%s\n\nwant output containing: %s", output, want)
    }
}

export function test_goexit_in_panic(mutable t: &testing::T) {
    testenv::must_internal_link(t, deadlock_build_types)
    let output = run_test_prog(t, "testprog", "GoexitInPanic")
    let want = "fatal error: no goroutines (main called runtime.Goexit) - deadlock!"
    if not strings::has_prefix(output, want) {
        t.fatalf("output does not start with %q:\n%s", want, output)
    }
}

// Issue 14965: Runtime panics should be of type runtime.Error
export function test_runtime_panic_with_runtime_error(mutable t: &testing::T) {
    let test_cases = ([() -> unit; 6]) { function() {
        let mutable m: {uint64: boolean} = nil
        m[1234] = true
    }, function() {
        let ch = Channel<struct {}>::new()
        ch.close()
        ch.close()
    }, function() {
        let ch = Channel<struct {}>::new()
        ch.close()
        ch.send(struct {})
    }, function() {
        let s = ([integer])::with_length(2)
        _ = s[2]
    }, function() {
        let n = -1
        _ = Channel<boolean>::new(n)
    }, function() {
        (nil as Channel<boolean>).close()
    } }
    for (i, fn) in test_cases {
        let got = panic_value(fn)
        {
            let (_, ok) = try_as<runtime::ErrorValue>(got)
            if not ok {
                t.errorf("test #%d: recovered value %v(type %T) does not implement runtime.Error", i, got, got)
            }
        }
    }
}

function panic_value(fn: () -> unit) -> (mutable recovered: any) {
    defer function() {
        recovered = recover()
    }()
    fn()
    return
}

export function test_panic_after_goexit(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "PanicAfterGoexit")
    let want = "panic: hello"
    if not strings::has_prefix(output, want) {
        t.fatalf("output does not start with %q:\n%s", want, output)
    }
}

export function test_recovered_panic_after_goexit(mutable t: &testing::T) {
    testenv::must_internal_link(t, deadlock_build_types)
    let output = run_test_prog(t, "testprog", "RecoveredPanicAfterGoexit")
    let want = "fatal error: no goroutines (main called runtime.Goexit) - deadlock!"
    if not strings::has_prefix(output, want) {
        t.fatalf("output does not start with %q:\n%s", want, output)
    }
}

export function test_recover_before_panic_after_goexit(mutable t: &testing::T) {
    testenv::must_internal_link(t, deadlock_build_types)
    t.parallel()
    let output = run_test_prog(t, "testprog", "RecoverBeforePanicAfterGoexit")
    let want = "fatal error: no goroutines (main called runtime.Goexit) - deadlock!"
    if not strings::has_prefix(output, want) {
        t.fatalf("output does not start with %q:\n%s", want, output)
    }
}

export function test_recover_before_panic_after_goexit2(mutable t: &testing::T) {
    testenv::must_internal_link(t, deadlock_build_types)
    t.parallel()
    let output = run_test_prog(t, "testprog", "RecoverBeforePanicAfterGoexit2")
    let want = "fatal error: no goroutines (main called runtime.Goexit) - deadlock!"
    if not strings::has_prefix(output, want) {
        t.fatalf("output does not start with %q:\n%s", want, output)
    }
}

export function test_netpoll_deadlock(mutable t: &testing::T) {
    t.parallel()
    let output = run_test_prog(t, "testprognet", "NetpollDeadlock")
    let want = "done\n"
    if not strings::has_suffix(output, want) {
        t.fatalf("output does not start with %q:\n%s", want, output)
    }
}

export function test_panic_traceback(mutable t: &testing::T) {
    t.parallel()
    let mutable output = run_test_prog(t, "testprog", "PanicTraceback")
    let want = "panic: hello\n\tpanic: panic pt2\n\tpanic: panic pt1\n"
    if not strings::has_prefix(output, want) {
        t.fatalf("output does not start with %q:\n%s", want, output)
    }
    let fns = ["main.pt1.func1", "panic", "main.pt2.func1", "panic", "main.pt2", "main.pt1"]
    for fn in fns {
        let mutable re = regexp::must_compile("(?m)^" + regexp::quote_meta(fn) + "\\(.*\\n")
        let idx = re.find_string_index(output)
        if idx == nil {
            t.fatalf("expected %q function in traceback:\n%s", fn, output)
        }
        output = output[idx[1]..]
    }
}

function test_panic_deadlock(mutable t: &testing::T, name: string, want: string) {
    let output = run_test_prog(t, "testprog", name)
    if not strings::has_prefix(output, want) {
        t.fatalf("output does not start with %q:\n%s", want, output)
    }
}

export function test_panic_deadlock_gosched(t: &testing::T) {
    test_panic_deadlock(t, "GoschedInPanic", "panic: errorThatGosched\n\n")
}

export function test_panic_deadlock_syscall(t: &testing::T) {
    test_panic_deadlock(t, "SyscallInPanic", "1\n2\npanic: 3\n\n")
}

export function test_panic_loop(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "PanicLoop")
    {
        let want = "panic while printing panic value"
        if not strings::contains(output, want) {
            t.errorf("output does not contain %q:\n%s", want, output)
        }
    }
}

export function test_mem_pprof(mutable t: &testing::T) {
    testenv::must_have_go_run(t)
    let (exe, mutable err) = build_test_prog(t, "testprog")
    if err != nil {
        t.fatal(err)
    }
    let (got, _re_0_1) = testenv::clean_cmd_env(exec::command(exe, "MemProf")).combined_output()
    err = _re_0_1
    if err != nil {
        t.fatalf("testprog failed: %s, output:\n%s", err, got)
    }
    let fn = strings::trim_space(got as string)
    defer os::remove(fn)
    {
        let mutable try = 0
        while try < 2 {
            let mutable cmd = testenv::clean_cmd_env(exec::command(testenv::go_tool_path(t), "tool", "pprof", "-alloc_space", "-top"))
            if try == 0 {
                cmd.args = cmd.args.appending_all([exe, fn])
            } else {
                cmd.args = cmd.args.appending(fn)
            }
            let mutable found = false
            for (i, e) in cmd.env {
                if strings::has_prefix(e, "PPROF_TMPDIR=") {
                    cmd.env[i] = "PPROF_TMPDIR=" + os::temp_dir()
                    found = true
                    break
                }
            }
            if not found {
                cmd.env = cmd.env.appending("PPROF_TMPDIR=" + os::temp_dir())
            }
            let (top, err) = cmd.combined_output()
            t.logf("%s:\n%s", cmd.args, top)
            if err != nil {
                t.error(err)
            } else if not bytes::contains(top, "mem_prof" as [byte]) {
                t.error("missing mem_prof in pprof output")
            }
            try += 1
        }
    }
}

let concurrent_map_test = flag::bool_val("run_concurrent_map_tests", false, "also run flaky concurrent map tests")

export function test_concurrent_map_writes(mutable t: &testing::T) {
    if not (*concurrent_map_test) {
        t.skip("skipping without -run_concurrent_map_tests")
    }
    if race::ENABLED {
        t.skip("skipping test: -race will catch the race, this test is for the built-in race detection")
    }
    testenv::must_have_go_run(t)
    let output = run_test_prog(t, "testprog", "concurrentMapWrites")
    let want = "fatal error: concurrent map writes\n"
    if not strings::has_prefix(output, want) {
        t.fatalf("output does not start with %q:\n%s", want, output)
    }
}

export function test_concurrent_map_read_write(mutable t: &testing::T) {
    if not (*concurrent_map_test) {
        t.skip("skipping without -run_concurrent_map_tests")
    }
    if race::ENABLED {
        t.skip("skipping test: -race will catch the race, this test is for the built-in race detection")
    }
    testenv::must_have_go_run(t)
    let output = run_test_prog(t, "testprog", "concurrentMapReadWrite")
    let want = "fatal error: concurrent map read and map write\n"
    if not strings::has_prefix(output, want) {
        t.fatalf("output does not start with %q:\n%s", want, output)
    }
}

export function test_concurrent_map_iterate_write(mutable t: &testing::T) {
    if not (*concurrent_map_test) {
        t.skip("skipping without -run_concurrent_map_tests")
    }
    if race::ENABLED {
        t.skip("skipping test: -race will catch the race, this test is for the built-in race detection")
    }
    testenv::must_have_go_run(t)
    let output = run_test_prog(t, "testprog", "concurrentMapIterateWrite")
    let want = "fatal error: concurrent map iteration and map write\n"
    if not strings::has_prefix(output, want) {
        t.fatalf("output does not start with %q:\n%s", want, output)
    }
}

export function test_concurrent_map_writes_issue69447(mutable t: &testing::T) {
    testenv::must_have_go_run(t)
    if race::ENABLED {
        t.skip("skipping test: -race will catch the race, this test is for the built-in race detection")
    }
    let (exe, err) = build_test_prog(t, "testprog")
    if err != nil {
        t.fatal(err)
    }
    {
        let mutable i = 0
        while i < 200 {
            let output = run_built_test_prog(t, exe, "concurrentMapWrites")
            if output == "" {
                i += 1
                continue
            }
            let want = "fatal error: concurrent map writes\n"
            if not strings::has_prefix(output, want) {
                t.fatalf("output does not start with %q:\n%s", want, output)
            }
            i += 1
        }
    }
}

struct Point {
    x: &integer,
    y: &integer,
}

function (mutable p: &Point).negate() {
    *p.x = *p.x * -1
    *p.y = *p.y * -1
}

// Test for issue #10152.
export function test_panic_inlined(mutable t: &testing::T) {
    defer function() {
        let r = recover()
        if r == nil {
            t.fatalf("recover failed")
        }
        let mutable buf = ([byte])::with_length(2048)
        let n = runtime::stack(buf, false)
        buf = buf[..<n]
        if not bytes::contains(buf, "(*Point).negate(" as [byte]) {
            t.fatalf("expecting stack trace to contain call to (*point).negate()")
        }
    }()
    let mutable pt = &Point {}
    pt.negate()
}

// Test for issues #3934 and #20018.
// We want to delay exiting until a panic print is complete.
export function test_panic_race(mutable t: &testing::T) {
    testenv::must_have_go_run(t)
    let (exe, err) = build_test_prog(t, "testprog")
    if err != nil {
        t.fatal(err)
    }
    // The test is intentionally racy, and in my testing does not
    // produce the expected output about 0.05% of the time.
    // So run the program in a loop and only fail the test if we
    // get the wrong output ten times in a row.
    const TRIES = 10
    label 'retry:
    let mutable i = 0
    while i < TRIES {
        let (got, err) = testenv::clean_cmd_env(exec::command(exe, "PanicRace")).combined_output()
        if err == nil {
            t.logf("try %d: program exited successfully, should have failed", i + 1)
            i += 1
            continue
        }
        if i > 0 {
            t.logf("try %d:\n", i + 1)
        }
        t.logf("%s\n", got)
        let wants = ["panic: crash", "panic_race", "created by "]
        for want in wants {
            if not bytes::contains(got, want as [byte]) {
                t.logf("did not find expected string %q", want)
                i += 1
                continue 'retry
            }
        }
        return
        i += 1
    }
    t.errorf("test ran %d times without producing expected output", TRIES)
}

export function test_bad_traceback(mutable t: &testing::T) {
    if asan::ENABLED or msan::ENABLED or race::ENABLED {
        t.skip("skipped test: checkptr mode catches the corruption")
    }
    let output = run_test_prog(t, "testprog", "BadTraceback")
    for want in (([string]) { "unexpected return pc", "called from 0xbad", "00000bad", "<main.bad_lr" }) {
        if not strings::contains(output, want) {
            t.errorf("output does not contain %q:\n%s", want, output)
        }
    }
}

export function test_time_pprof(mutable t: &testing::T) {
    when runtime::GOOS is {
        "aix" | "darwin" | "illumos" | "openbsd" | "solaris" => {
            t.skipf("skipping on %s because nanotime calls libc", runtime::GOOS)
        }
    }
    if race::ENABLED or asan::ENABLED or msan::ENABLED {
        t.skip("skipping on sanitizers because the sanitizer runtime is external code")
    }
    let mutable fn = run_test_prog(t, "testprog", "TimeProf", "GOTRACEBACK=crash")
    fn = strings::trim_space(fn)
    defer os::remove(fn)
    let mutable cmd = testenv::clean_cmd_env(exec::command(testenv::go_tool_path(t), "tool", "pprof", "-top", "-nodecount=1", fn))
    cmd.env = cmd.env.appending("PPROF_TMPDIR=" + os::temp_dir())
    let (top, err) = cmd.combined_output()
    t.logf("%s", top)
    if err != nil {
        t.error(err)
    } else if bytes::contains(top, "ExternalCode" as [byte]) {
        t.error("profiler refers to ExternalCode")
    }
}

// Test that runtime.abort does so.
export function test_abort(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "Abort", "GOTRACEBACK=system")
    {
        let want = "runtime.abort"
        if not strings::contains(output, want) {
            t.errorf("output does not contain %q:\n%s", want, output)
        }
    }
    if strings::contains(output, "BAD") {
        t.errorf("output contains BAD:\n%s", output)
    }
    let mutable want = "PC="
    when runtime::GOARCH is {
        "386" | "amd64" => {
            when runtime::GOOS is {
                "plan9" => {
                    want = "sys: breakpoint"
                }
                "windows" => {
                    want = "Exception 0x80000003"
                }
                _ => {
                    want = "SIGTRAP"
                }
            }
        }
    }
    if not strings::contains(output, want) {
        t.errorf("output does not contain %q:\n%s", want, output)
    }
}

// For TestRuntimePanic: test a panic in the runtime package without
// involving the testing harness.
function init() {
    if os::getenv("GO_TEST_RUNTIME_PANIC") == "1" {
        defer function() {
            {
                let r = recover()
                if r != nil {
                    os::exit(0)
                }
            }
        }()
        runtime::panic_for_testing(nil, 1)
        os::exit(0)
    }
    if os::getenv("GO_TEST_RUNTIME_NPE_READMEMSTATS") == "1" {
        runtime::read_mem_stats(nil)
        os::exit(0)
    }
    if os::getenv("GO_TEST_RUNTIME_NPE_FUNCMETHOD") == "1" {
        let mutable f: &runtime::Func = nil
        _ = f.entry()
        os::exit(0)
    }
}

export function test_runtime_panic(mutable t: &testing::T) {
    let mutable cmd = testenv::clean_cmd_env(exec::command(testenv::executable(t), "-test.run=^test_runtime_panic$"))
    cmd.env = cmd.env.appending("GO_TEST_RUNTIME_PANIC=1")
    let (out, err) = cmd.combined_output()
    t.logf("%s", out)
    if err == nil {
        t.error("child process did not fail")
    } else {
        {
            let want = "runtime.unexportedPanicForTesting"
            if not bytes::contains(out, want as [byte]) {
                t.errorf("output did not contain expected string %q", want)
            }
        }
    }
}

export function test_traceback_runtime_function(mutable t: &testing::T) {
    let mutable cmd = testenv::clean_cmd_env(exec::command(testenv::executable(t), "-test.run=^test_traceback_runtime_function$"))
    cmd.env = cmd.env.appending("GO_TEST_RUNTIME_NPE_READMEMSTATS=1")
    let (out, err) = cmd.combined_output()
    t.logf("%s", out)
    if err == nil {
        t.error("child process did not fail")
    } else {
        {
            let want = "runtime.ReadMemStats"
            if not bytes::contains(out, want as [byte]) {
                t.errorf("output did not contain expected string %q", want)
            }
        }
    }
}

export function test_traceback_runtime_method(mutable t: &testing::T) {
    let mutable cmd = testenv::clean_cmd_env(exec::command(testenv::executable(t), "-test.run=^test_traceback_runtime_method$"))
    cmd.env = cmd.env.appending("GO_TEST_RUNTIME_NPE_FUNCMETHOD=1")
    let (out, err) = cmd.combined_output()
    t.logf("%s", out)
    if err == nil {
        t.error("child process did not fail")
    } else {
        {
            let want = "runtime.(*Func).entry"
            if not bytes::contains(out, want as [byte]) {
                t.errorf("output did not contain expected string %q", want)
            }
        }
    }
}

// Test that g0 stack overflows are handled gracefully.
export function test_g0_stack_overflow(mutable t: &testing::T) {
    if runtime::GOOS == "ios" {
        testenv::skip_flaky(t, 62671)
    }
    if os::getenv("TEST_G0_STACK_OVERFLOW") != "1" {
        let mutable cmd = testenv::clean_cmd_env(testenv::command(t, testenv::executable(t), "-test.run=^test_g0_stack_overflow$", "-test.v"))
        cmd.env = cmd.env.appending("TEST_G0_STACK_OVERFLOW=1")
        let (out, err) = cmd.combined_output()
        t.logf("output:\n%s", out)
        {
            let n = strings::count(out as string, "morestack on g0\n")
            if n != 1 {
                t.fatalf("%s\n(exit status %v)", out, err)
            }
        }
        if runtime::CRASH_STACK_IMPLEMENTED {
            let want = "runtime.stackOverflow"
            {
                let n = strings::count(out as string, want)
                if n < 5 {
                    t.errorf("output does not contain %q at least 5 times:\n%s", want, out)
                }
            }
            return
        }
        if runtime::GOOS != "windows" {
            {
                let want = "PC="
                if not strings::contains(out as string, want) {
                    t.errorf("output does not contain %q:\n%s", want, out)
                }
            }
        }
        return
    }
    runtime::g0_stack_overflow()
}

// For TestCrashWhileTracing: test a panic without involving the testing
// harness, as we rely on stdout only containing trace output.
function init() {
    if os::getenv("TEST_CRASH_WHILE_TRACING") == "1" {
        trace::start(os::stdout)
        trace::log(context::background(), "xyzzy-cat", "xyzzy-msg")
        panic("yzzyx")
    }
}

export function test_crash_while_tracing(mutable t: &testing::T) {
    testenv::must_have_exec(t)
    let mutable cmd = testenv::clean_cmd_env(testenv::command(t, testenv::executable(t)))
    cmd.env = cmd.env.appending("TEST_CRASH_WHILE_TRACING=1")
    let (std_out, mutable err) = cmd.stdout_pipe()
    let mutable err_out = bytes::Buffer {}
    cmd.stderr = &err_out
    {
        let err = cmd.start()
        if err != nil {
            t.fatalf("could not start subprocess: %v", err)
        }
    }
    let (mutable r, _re_1_1) = traceparse::new_reader(std_out)
    err = _re_1_1
    if err != nil {
        t.fatalf("could not create trace.NewReader: %v", err)
    }
    let mutable seen: boolean = false
    let mutable n_sync = 0
    let mutable i = 1
    label 'loop:
    loop {
        let (ev, err) = r.read_event()
        if err != nil {
            if err != io::eof {
                t.logf("error at event %d: %v", i, err)
            }
            break 'loop
        }
        when ev.kind() is {
            traceparse::EVENT_SYNC => {
                n_sync = ev.sync().n
            }
            traceparse::EVENT_LOG => {
                let v = ev.log()
                if v.category == "xyzzy-cat" and v.message == "xyzzy-msg" {
                    seen = true
                }
            }
        }
        i += 1
    }
    {
        let err = cmd.wait()
        if err == nil {
            t.error("the process should have panicked")
        }
    }
    if n_sync <= 1 {
        t.errorf("expected at least one full generation to have been emitted before the trace was considered broken")
    }
    if not seen {
        t.errorf("expected one matching log event matching, but none of the %d received trace events match", i)
    }
    t.logf("stderr output:\n%s", err_out.string())
    let needle = "yzzyx\n"
    {
        let n = strings::count(err_out.string(), needle)
        if n != 1 {
            t.fatalf("did not find expected panic message %q\n(exit status %v)", needle, err)
        }
    }
}

// Test that panic message is not clobbered.
// See issue 30150.
export function test_double_panic(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "DoublePanic", "GODEBUG=clobberfree=1")
    let wants = ["panic: XXX", "panic: YYY"]
    for want in wants {
        if not strings::contains(output, want) {
            t.errorf("output:\n%s\n\nwant output containing: %s", output, want)
        }
    }
}

// Test that panic while panicking discards error message
// See issue 52257
export function test_panic_while_panicking(mutable t: &testing::T) {
    let tests: [struct { export want: string, export func: string }] = [
        struct { export want: string, export func: string } { want: "panic while printing panic value: important multi-line\n\terror message", func: "ErrorPanic" },
        struct { export want: string, export func: string } { want: "panic while printing panic value: important multi-line\n\tstringer message", func: "StringerPanic" },
        struct { export want: string, export func: string } { want: "panic while printing panic value: type", func: "DoubleErrorPanic" },
        struct { export want: string, export func: string } { want: "panic while printing panic value: type", func: "DoubleStringerPanic" },
        struct { export want: string, export func: string } { want: "panic while printing panic value: type", func: "CircularPanic" },
        struct { export want: string, export func: string } { want: "important multi-line\n\tstring message", func: "StringPanic" },
        struct { export want: string, export func: string } { want: "nil", func: "NilPanic" }
    ]
    for x in tests {
        let output = run_test_prog(t, "testprog", x.func)
        if not strings::contains(output, x.want) {
            t.errorf("output does not contain %q:\n%s", x.want, output)
        }
    }
}

export function test_panic_on_unsafe_slice(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "panicOnNilAndEleSizeIsZero")
    let want = "unsafe.Slice: ptr is nil and len is not zero"
    if not strings::contains(output, want) {
        t.errorf("output does not contain %q:\n%s", want, output)
    }
}

export function test_netpoll_waiters(mutable t: &testing::T) {
    t.parallel()
    let output = run_test_prog(t, "testprognet", "NetpollWaiters")
    let want = "OK\n"
    if output != want {
        t.fatalf("output is not %q\n%s", want, output)
    }
}

export function test_finalizer_or_cleanup_deadlock(mutable t: &testing::T) {
    t.parallel()
    for use_cleanup in (([boolean]) { false, true }) {
        let mutable prog_name = "Finalizer"
        let mutable want = "runtime.runFinalizers"
        if use_cleanup {
            prog_name = "Cleanup"
            want = "runtime.runCleanups"
        }
        t.run(prog_name, function(mutable t: &testing::T) {
            t.run("Panic", function(mutable t: &testing::T) {
                t.parallel()
                let output = run_test_prog(t, "testprog", prog_name + "Deadlock", "GOTRACEBACK=all", "GO_TEST_FINALIZER_DEADLOCK=panic")
                let want = want + "()"
                if not strings::contains(output, want) {
                    t.errorf("output does not contain %q:\n%s", want, output)
                }
            })
            t.run("Stack", function(mutable t: &testing::T) {
                t.parallel()
                let output = run_test_prog(t, "testprog", prog_name + "Deadlock", "GO_TEST_FINALIZER_DEADLOCK=stack")
                let want = want + "()"
                if not strings::contains(output, want) {
                    t.errorf("output does not contain %q:\n%s", want, output)
                }
            })
            t.run("PprofProto", function(mutable t: &testing::T) {
                t.parallel()
                let output = run_test_prog(t, "testprog", prog_name + "Deadlock", "GO_TEST_FINALIZER_DEADLOCK=pprof_proto")
                let (p, err) = profile::parse(strings::new_reader(output))
                if err != nil {
                    t.logf("Output: %s", output)
                    t.fatalf("Error parsing proto output: %v", err)
                }
                for s in p.sample {
                    for loc in s.location {
                        for line in loc.line {
                            if line.function.name == want {
                                return
                            }
                        }
                    }
                }
                t.errorf("Profile does not contain %q:\n%s", want, p)
            })
            t.run("PprofDebug1", function(mutable t: &testing::T) {
                t.parallel()
                let output = run_test_prog(t, "testprog", prog_name + "Deadlock", "GO_TEST_FINALIZER_DEADLOCK=pprof_debug1")
                let want = want + "+"
                if not strings::contains(output, want) {
                    t.errorf("output does not contain %q:\n%s", want, output)
                }
            })
            t.run("PprofDebug2", function(mutable t: &testing::T) {
                t.parallel()
                let output = run_test_prog(t, "testprog", prog_name + "Deadlock", "GO_TEST_FINALIZER_DEADLOCK=pprof_debug2")
                let want = want + "()"
                if not strings::contains(output, want) {
                    t.errorf("output does not contain %q:\n%s", want, output)
                }
            })
        })
    }
}

export function test_synctest_cond_signal_from_no_bubble(mutable t: &testing::T) {
    for test in (([string]) { "SynctestCond/signal/no_bubble", "SynctestCond/broadcast/no_bubble", "SynctestCond/signal/other_bubble", "SynctestCond/broadcast/other_bubble" }) {
        t.run(test, function(mutable t: &testing::T) {
            let output = run_test_prog(t, "testprog", test)
            let want = "fatal error: semaphore wake of synctest goroutine from outside bubble"
            if not strings::contains(output, want) {
                t.fatalf("output:\n%s\n\nwant output containing: %s", output, want)
            }
        })
    }
}
