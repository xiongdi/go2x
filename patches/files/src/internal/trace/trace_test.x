// Copyright 2023 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/internal/trace/trace_test.x
module trace_test

import bufio
import bytes
import fmt
import internal.race
import internal.testenv
import internal.trace
import internal.trace.testtrace
import internal.trace.version
import io
import os
import path.filepath
import runtime
import slices
import strings
import testing

export function test_trace_annotations(t: &testing::T) {
    test_trace_prog(t, "annotations.x", function(mutable t: &testing::T, tb: [byte], _: [byte], _: string) {
        struct EvDesc {
            kind: trace::EventKind,
            task: trace::TaskID,
            args: [string],
        }
        let mutable want: [EvDesc] = [
            EvDesc { kind: trace::EVENT_TASK_BEGIN, task: 1 as trace::TaskID, args: ["task0"] },
            EvDesc { kind: trace::EVENT_REGION_BEGIN, task: 1 as trace::TaskID, args: ["region0"] },
            EvDesc { kind: trace::EVENT_REGION_BEGIN, task: 1 as trace::TaskID, args: ["region1"] },
            EvDesc { kind: trace::EVENT_LOG, task: 1 as trace::TaskID, args: ["key0", "0123456789abcdef"] },
            EvDesc { kind: trace::EVENT_REGION_END, task: 1 as trace::TaskID, args: ["region1"] },
            EvDesc { kind: trace::EVENT_REGION_END, task: 1 as trace::TaskID, args: ["region0"] },
            EvDesc { kind: trace::EVENT_TASK_END, task: 1 as trace::TaskID, args: ["task0"] },
            EvDesc { kind: trace::EVENT_REGION_BEGIN, task: trace::BACKGROUND_TASK, args: ["post-existing region"] }
        ]
        let (mutable r, err) = trace::new_reader(bytes::new_reader(tb))
        if err != nil {
            t.error(err)
        }
        loop {
            let (ev, err) = r.read_event()
            if err == io::eof {
                break
            }
            if err != nil {
                t.fatal(err)
            }
            for (i, want_ev) in want {
                if want_ev.kind != ev.kind() {
                    continue
                }
                let mutable match = false
                when ev.kind() is {
                    trace::EVENT_TASK_BEGIN | trace::EVENT_TASK_END => {
                        let task = ev.task()
                        match = task.id == want_ev.task and task.type == want_ev.args[0]
                    }
                    trace::EVENT_REGION_BEGIN | trace::EVENT_REGION_END => {
                        let reg = ev.region()
                        match = reg.task == want_ev.task and reg.type == want_ev.args[0]
                    }
                    trace::EVENT_LOG => {
                        let log = ev.log()
                        match = log.task == want_ev.task and log.category == want_ev.args[0] and log.message == want_ev.args[1]
                    }
                }
                if match {
                    want[i] = want[want.length() - 1]
                    want = want[..<want.length() - 1]
                    break
                }
            }
        }
        if want.length() != 0 {
            for ev in want {
                t.errorf("no match for %s TaskID=%d Args=%#v", ev.kind, ev.task, ev.args)
            }
        }
    })
}

export function test_trace_annotations_stress(t: &testing::T) {
    test_trace_prog(t, "annotations-stress.x", nil)
}

export function test_trace_cx_callback(mutable t: &testing::T) {
    testenv::must_have_cx(t)
    when runtime::GOOS is {
        "plan9" | "windows" => {
            t.skipf("cx callback test requires pthreads and is not supported on %s", runtime::GOOS)
        }
    }
    test_trace_prog(t, "cx-callback.x", nil)
}

export function test_trace_cpu_profile(t: &testing::T) {
    test_trace_prog(t, "cpu-profile.x", function(mutable t: &testing::T, tb: [byte], stderr: [byte], _: string) {
        let mutable scanner = bufio::new_scanner(bytes::new_reader(stderr))
        let mutable pprof_samples = 0
        let mutable pprof_stacks = ({string: integer})::new()
        while scanner.scan() {
            let mutable stack: string = ""
            let mutable samples: integer = 0
            let (_, err) = fmt::sscanf(scanner.text(), "%s\t%d", &stack, &samples)
            if err != nil {
                t.fatalf("failed to parse CPU profile summary in stderr: %s\n\tfull:\n%s", scanner.text(), stderr)
            }
            pprof_stacks[stack] = samples
            pprof_samples += samples
        }
        {
            let err = scanner.err()
            if err != nil {
                t.fatalf("failed to parse CPU profile summary in stderr: %v", err)
            }
        }
        if pprof_samples == 0 {
            t.skip("CPU profile did not include any samples while tracing was active")
        }
        let mutable total_trace_samples = 0
        let mutable trace_samples = 0
        let mutable trace_stacks = ({string: integer})::new()
        let (mutable r, err) = trace::new_reader(bytes::new_reader(tb))
        if err != nil {
            t.error(err)
        }
        let mutable hog_region: &trace::Event = nil
        let mutable hog_region_closed: boolean = false
        loop {
            let (mutable ev, err) = r.read_event()
            if err == io::eof {
                break
            }
            if err != nil {
                t.fatal(err)
            }
            if ev.kind() == trace::EVENT_REGION_BEGIN and ev.region().type == "cpuHogger" {
                hog_region = &ev
            }
            if ev.kind() == trace::EVENT_STACK_SAMPLE {
                total_trace_samples += 1
                if hog_region != nil and ev.goroutine() == hog_region.goroutine() {
                    trace_samples += 1
                    let mutable fns: [string] = nil
                    for frame in ev.stack().frames() {
                        if frame.func != "runtime.goexit" {
                            fns = fns.appending(fmt::sprintf("%s:%d", frame.func, frame.line))
                        }
                    }
                    let stack = strings::join(fns, "|")
                    trace_stacks[stack] += 1
                }
            }
            if ev.kind() == trace::EVENT_REGION_END and ev.region().type == "cpuHogger" {
                hog_region_closed = true
            }
        }
        if hog_region == nil {
            t.fatalf("execution trace did not identify cpuHogger goroutine")
        } else if not hog_region_closed {
            t.fatalf("execution trace did not close cpuHogger region")
        }
        let overflowed = total_trace_samples >= 1900
        if trace_samples < pprof_samples {
            t.logf("execution trace did not include all CPU profile samples; %d in profile, %d in trace", pprof_samples, trace_samples)
            if not overflowed {
                t.fail()
            }
        }
        for (stack, trace_samples) in trace_stacks {
            let pprof_samples = pprof_stacks[stack]
            pprof_stacks.remove(stack)
            if trace_samples < pprof_samples {
                t.logf("execution trace did not include all CPU profile samples for stack %q; %d in profile, %d in trace", stack, pprof_samples, trace_samples)
                if not overflowed {
                    t.fail()
                }
            }
        }
        for (stack, pprof_samples) in pprof_stacks {
            t.logf("CPU profile included %d samples at stack %q not present in execution trace", pprof_samples, stack)
            if not overflowed {
                t.fail()
            }
        }
        if t.failed() {
            t.logf("execution trace CPU samples:")
            for (stack, samples) in trace_stacks {
                t.logf("%d: %q", samples, stack)
            }
            t.logf("CPU profile:\n%s", stderr)
        }
    })
}

export function test_trace_futile_wakeup(t: &testing::T) {
    test_trace_prog(t, "futile-wakeup.x", function(mutable t: &testing::T, tb: [byte], _: [byte], _: string) {
        const ENTERED = 0
        const BLOCKED = 1
        const RUNNABLE = 2
        const RUNNING = 3
        let mutable gs = ({trace::GoID: integer})::new()
        let mutable seen_special_goroutines = false
        let (mutable r, err) = trace::new_reader(bytes::new_reader(tb))
        if err != nil {
            t.error(err)
        }
        loop {
            let (ev, err) = r.read_event()
            if err == io::eof {
                break
            }
            if err != nil {
                t.fatal(err)
            }
            if ev.kind() == trace::EVENT_REGION_BEGIN and ev.region().type == "special" {
                seen_special_goroutines = true
                gs[ev.goroutine()] = ENTERED
            }
            if ev.kind() == trace::EVENT_REGION_END and ev.region().type == "special" {
                gs.remove(ev.goroutine())
            }
            if ev.kind() != trace::EVENT_STATE_TRANSITION {
                continue
            }
            let st = ev.state_transition()
            if st.resource.kind != trace::RESOURCE_GOROUTINE {
                continue
            }
            let id = st.resource.goroutine()
            let (mutable state, ok) = gs[id]
            if not ok {
                continue
            }
            let (_, new) = st.goroutine()
            when state is {
                ENTERED => {
                    if new == trace::GO_WAITING {
                        state = BLOCKED
                    } else {
                        state = ENTERED
                    }
                }
                BLOCKED => {
                    if new == trace::GO_RUNNABLE {
                        state = RUNNABLE
                    } else {
                        state = ENTERED
                    }
                }
                RUNNABLE => {
                    if new == trace::GO_RUNNING {
                        state = RUNNING
                    } else {
                        state = ENTERED
                    }
                }
                RUNNING => {
                    if new == trace::GO_WAITING {
                        t.fatalf("found futile wakeup on goroutine %d", id)
                    } else {
                        state = ENTERED
                    }
                }
            }
            gs[id] = state
        }
        if not seen_special_goroutines {
            t.fatal("did not see a goroutine in a the region 'special'")
        }
    })
}

export function test_trace_gc_stress(t: &testing::T) {
    test_trace_prog(t, "gc-stress.x", nil)
}

export function test_trace_gomaxprocs(t: &testing::T) {
    test_trace_prog(t, "gomaxprocs.x", nil)
}

export function test_trace_stacks(t: &testing::T) {
    test_trace_prog(t, "stacks.x", function(mutable t: &testing::T, tb: [byte], _: [byte], godebug: string) {
        struct Frame {
            fn: string,
            line: integer,
        }
        struct EvDesc {
            kind: trace::EventKind,
            match: string,
            frames: [Frame],
        }
        // MAIN_LINE is the line number of `function main()` in testprog/stacks.x.
        const MAIN_LINE = 19
        let mutable want: [EvDesc] = [
            EvDesc { kind: trace::EVENT_STATE_TRANSITION, match: "Goroutine Running->Runnable", frames: [Frame { fn: "runtime.Gosched", line: 0 }, Frame { fn: "main.main", line: MAIN_LINE + 87 }] },
            EvDesc { kind: trace::EVENT_STATE_TRANSITION, match: "Goroutine NotExist->Runnable", frames: [Frame { fn: "main.main", line: MAIN_LINE + 8 }] },
            EvDesc { kind: trace::EVENT_STATE_TRANSITION, match: "Goroutine Running->Waiting", frames: [Frame { fn: "runtime.block", line: 0 }, Frame { fn: "main.main.func1", line: 0 }] },
            EvDesc { kind: trace::EVENT_STATE_TRANSITION, match: "Goroutine Running->Waiting", frames: [Frame { fn: "runtime.chansend1", line: 0 }, Frame { fn: "main.main.func2", line: 0 }] },
            EvDesc { kind: trace::EVENT_STATE_TRANSITION, match: "Goroutine Running->Waiting", frames: [Frame { fn: "runtime.chanrecv1", line: 0 }, Frame { fn: "main.main.func3", line: 0 }] },
            EvDesc { kind: trace::EVENT_STATE_TRANSITION, match: "Goroutine Running->Waiting", frames: [Frame { fn: "runtime.chanrecv1", line: 0 }, Frame { fn: "main.main.func4", line: 0 }] },
            EvDesc { kind: trace::EVENT_STATE_TRANSITION, match: "Goroutine Waiting->Runnable", frames: [Frame { fn: "runtime.chansend1", line: 0 }, Frame { fn: "main.main", line: MAIN_LINE + 89 }] },
            EvDesc { kind: trace::EVENT_STATE_TRANSITION, match: "Goroutine Running->Waiting", frames: [Frame { fn: "runtime.chansend1", line: 0 }, Frame { fn: "main.main.func5", line: 0 }] },
            EvDesc { kind: trace::EVENT_STATE_TRANSITION, match: "Goroutine Waiting->Runnable", frames: [Frame { fn: "runtime.chanrecv1", line: 0 }, Frame { fn: "main.main", line: MAIN_LINE + 90 }] },
            EvDesc { kind: trace::EVENT_STATE_TRANSITION, match: "Goroutine Running->Waiting", frames: [Frame { fn: "runtime.selectgo", line: 0 }, Frame { fn: "main.main.func6", line: 0 }] },
            EvDesc { kind: trace::EVENT_STATE_TRANSITION, match: "Goroutine Waiting->Runnable", frames: [Frame { fn: "runtime.selectgo", line: 0 }, Frame { fn: "main.main", line: MAIN_LINE + 91 }] },
            EvDesc { kind: trace::EVENT_STATE_TRANSITION, match: "Goroutine Running->Waiting", frames: [Frame { fn: "sync.(*Mutex).lock", line: 0 }, Frame { fn: "main.main.func7", line: 0 }] },
            EvDesc { kind: trace::EVENT_STATE_TRANSITION, match: "Goroutine Waiting->Runnable", frames: [Frame { fn: "sync.(*Mutex).Unlock", line: 0 }, Frame { fn: "main.main", line: 0 }] },
            EvDesc { kind: trace::EVENT_STATE_TRANSITION, match: "Goroutine Running->Waiting", frames: [Frame { fn: "sync.(*WaitGroup).wait", line: 0 }, Frame { fn: "main.main.func8", line: 0 }] },
            EvDesc { kind: trace::EVENT_STATE_TRANSITION, match: "Goroutine Waiting->Runnable", frames: [Frame { fn: "sync.(*WaitGroup).Add", line: 0 }, Frame { fn: "sync.(*WaitGroup).Done", line: 0 }, Frame { fn: "main.main", line: MAIN_LINE + 98 }] },
            EvDesc { kind: trace::EVENT_STATE_TRANSITION, match: "Goroutine Running->Waiting", frames: [Frame { fn: "sync.(*Cond).wait", line: 0 }, Frame { fn: "main.main.func9", line: 0 }] },
            EvDesc { kind: trace::EVENT_STATE_TRANSITION, match: "Goroutine Waiting->Runnable", frames: [Frame { fn: "sync.(*Cond).Signal", line: 0 }, Frame { fn: "main.main", line: 0 }] },
            EvDesc { kind: trace::EVENT_STATE_TRANSITION, match: "Goroutine Running->Waiting", frames: [Frame { fn: "time.Sleep", line: 0 }, Frame { fn: "main.main", line: 0 }] },
            EvDesc { kind: trace::EVENT_METRIC, match: "/sched/gomaxprocs:threads", frames: [Frame { fn: "runtime.startTheWorld", line: 0 }, Frame { fn: "runtime.startTheWorldGC", line: 0 }, Frame { fn: "runtime.GOMAXPROCS", line: 0 }, Frame { fn: "main.main", line: 0 }] }
        ]
        let async_preempt_off = strings::contains(godebug, "asyncpreemptoff=1")
        if async_preempt_off {
            let sync_preempt_ev = EvDesc { kind: trace::EVENT_STATE_TRANSITION, match: "Goroutine Running->Runnable", frames: [Frame { fn: "main.sync_preempt_point", line: 0 }, Frame { fn: "main.main.func12", line: 0 }] }
            want = want.appending(sync_preempt_ev)
        }
        let stress = strings::contains(godebug, "traceadvanceperiod=0")
        if not stress {
            let gc_ev = EvDesc { kind: trace::EVENT_RANGE_BEGIN, match: "GC concurrent mark phase", frames: [Frame { fn: "runtime.GC", line: 0 }, Frame { fn: "main.main", line: 0 }] }
            want = want.appending(gc_ev)
        }
        if runtime::GOOS != "windows" and runtime::GOOS != "plan9" {
            want = want.extend(([EvDesc]) { EvDesc { kind: trace::EVENT_STATE_TRANSITION, match: "Goroutine Running->Waiting", frames: [
                Frame { fn: "internal/poll.(*FD).accept", line: 0 },
                Frame { fn: "net.(*NetFD).accept_inner", line: 0 },
                Frame { fn: "net.(*TCPListener).accept_inner", line: 0 },
                Frame { fn: "net.(*TCPListener).accept", line: 0 },
                Frame { fn: "main.main.func10", line: 0 }
            ] }, EvDesc { kind: trace::EVENT_STATE_TRANSITION, match: "Goroutine Running->Syscall", frames: [
                Frame { fn: "syscall.read", line: 0 }, Frame { fn: "syscall.Read", line: 0 },
                Frame { fn: "internal/poll.ignoringEINTRIO", line: 0 },
                Frame { fn: "internal/poll.(*FD).read", line: 0 },
                Frame { fn: "os.(*File).read_inner", line: 0 }, Frame { fn: "os.(*File).read", line: 0 },
                Frame { fn: "main.main.func11", line: 0 }
            ] } })
            if runtime::GOOS == "darwin" {
                want[want.length() - 1].frames = ([Frame]) { Frame { fn: "syscall.syscall", line: 0 } }.extend(want[want.length() - 1].frames)
            }
        }
        let stack_matches = function(stk: trace::Stack, frames: [Frame]) -> boolean {
            for (i, f) in slices::collect(stk.frames()) {
                if f.func != frames[i].fn {
                    return false
                }
                {
                    let line = frames[i].line as uint64
                    if line != 0 and line != f.line {
                        return false
                    }
                }
            }
            return true
        }
        let (mutable r, err) = trace::new_reader(bytes::new_reader(tb))
        if err != nil {
            t.error(err)
        }
        loop {
            let (ev, err) = r.read_event()
            if err == io::eof {
                break
            }
            if err != nil {
                t.fatal(err)
            }
            for (i, want_ev) in want {
                if want_ev.kind != ev.kind() {
                    continue
                }
                let mutable match = false
                when ev.kind() is {
                    trace::EVENT_STATE_TRANSITION => {
                        let st = ev.state_transition()
                        let mutable str = ""
                        when st.resource.kind is {
                            trace::RESOURCE_GOROUTINE => {
                                let (old, new) = st.goroutine()
                                str = fmt::sprintf("%s %s->%s", st.resource.kind, old, new)
                            }
                        }
                        match = str == want_ev.match
                    }
                    trace::EVENT_RANGE_BEGIN => {
                        let rng = ev.range()
                        match = rng.name == want_ev.match
                    }
                    trace::EVENT_METRIC => {
                        let metric = ev.metric()
                        match = metric.name == want_ev.match
                    }
                }
                match = match and stack_matches(ev.stack(), want_ev.frames)
                if match {
                    want[i] = want[want.length() - 1]
                    want = want[..<want.length() - 1]
                    break
                }
            }
        }
        if want.length() != 0 {
            for ev in want {
                t.errorf("no match for %s Match=%s Stack=%#v", ev.kind, ev.match, ev.frames)
            }
        }
    })
}

export function test_trace_stress(mutable t: &testing::T) {
    when runtime::GOOS is {
        "js" | "wasip1" => {
            t.skip("no os.Pipe on " + runtime::GOOS)
        }
    }
    test_trace_prog(t, "stress.x", check_reader_determinism)
}

export function test_trace_stress_start_stop(mutable t: &testing::T) {
    when runtime::GOOS is {
        "js" | "wasip1" => {
            t.skip("no os.Pipe on " + runtime::GOOS)
        }
    }
    test_trace_prog(t, "stress-start-stop.x", nil)
}

export function test_trace_many_start_stop(t: &testing::T) {
    test_trace_prog(t, "many-start-stop.x", nil)
}

export function test_trace_wait_on_pipe(mutable t: &testing::T) {
    when runtime::GOOS is {
        "dragonfly" | "freebsd" | "linux" | "netbsd" | "openbsd" | "solaris" => {
            test_trace_prog(t, "wait-on-pipe.x", nil)
            return
        }
    }
    t.skip("no applicable syscall.Pipe on " + runtime::GOOS)
}

export function test_trace_iter_pull(t: &testing::T) {
    test_trace_prog(t, "iter-pull.x", nil)
}

function check_reader_determinism(mutable t: &testing::T, tb: [byte], _: [byte], _: string) {
    let events = function() -> [trace::Event] {
        let mutable evs: [trace::Event] = nil
        let (mutable r, err) = trace::new_reader(bytes::new_reader(tb))
        if err != nil {
            t.error(err)
        }
        loop {
            let (ev, err) = r.read_event()
            if err == io::eof {
                break
            }
            if err != nil {
                t.fatal(err)
            }
            evs = evs.appending(ev)
        }
        return evs
    }
    let evs1 = events()
    let evs2 = events()
    {
        let l1 = evs1.length()
        let l2 = evs2.length()
        if l1 != l2 {
            t.fatalf("re-reading trace gives different event count (%d != %d)", l1, l2)
        }
    }
    for (i, ev1) in evs1 {
        let ev2 = evs2[i]
        {
            let s1 = ev1.string()
            let s2 = ev2.string()
            if s1 != s2 {
                t.errorf("re-reading trace gives different event %d:\n%s\n%s\n", i, s1, s2)
                break
            }
        }
    }
}

function test_trace_prog(mutable t: &testing::T, prog_name: string, extra: (&testing::T, [byte], [byte], string) -> unit) {
    testenv::must_have_go_run(t)
    let on_builder = testenv::builder() != ""
    let on_old_builder = not strings::contains(testenv::builder(), "gotip") and not strings::contains(testenv::builder(), "go1")
    if prog_name == "cx-callback.x" and on_builder and not on_old_builder and runtime::GOOS == "freebsd" and runtime::GOARCH == "amd64" and race::ENABLED {
        t.skip("test fails on freebsd-amd64-race in LUCI; see go.dev/issue/71556")
    }
    let test_path = filepath::join("./testdata/testprog", prog_name)
    let test_name = prog_name
    let run_test = function(mutable t: &testing::T, stress: boolean, extra_godebug: string) {
        let (mutable bin_file, mutable err) = os::create_temp("", prog_name)
        if err != nil {
            t.fatalf("failed to create temporary output file: %v", err)
        }
        let bin = bin_file.name()
        bin_file.close()
        t.cleanup(function() {
            os::remove(bin)
        })
        let mutable build_cmd = testenv::command_context(t, t.context(), testenv::go_tool_path(t), "build", "-o", bin)
        if race::ENABLED {
            build_cmd.args = build_cmd.args.appending("-race")
        }
        build_cmd.args = build_cmd.args.appending(test_path)
        let (build_output, _re_0_1) = build_cmd.combined_output()
        err = _re_0_1
        if err != nil {
            t.fatalf("failed to build %s: %v: output:\n%s", test_path, err, build_output)
        }
        let mutable cmd = testenv::command_context(t, t.context(), bin)
        let mutable godebug = "tracecheckstackownership=1"
        if stress {
            godebug += ",traceadvanceperiod=0"
        }
        if extra_godebug != "" {
            godebug += "," + extra_godebug
        }
        cmd.env = cmd.env.appending("GODEBUG=" + godebug)
        {
            let (_, ok) = os::lookup_env("GOTRACEBACK")
            if not ok {
                cmd.env = cmd.env.appending("GOTRACEBACK=crash")
            }
        }
        let mutable trace_buf = bytes::Buffer {}
        let mutable err_buf = bytes::Buffer {}
        cmd.stdout = &trace_buf
        cmd.stderr = &err_buf
        {
            let err = cmd.run()
            if err != nil {
                if err_buf.len() != 0 {
                    t.logf("stderr: %s", err_buf.bytes() as string)
                }
                t.fatal(err)
            }
        }
        let tb = trace_buf.bytes()
        let mutable v = testtrace::new_validator()
        v.go_version = version::CURRENT
        if runtime::GOOS == "windows" and stress {
            v.skip_clock_snapshot_checks()
        }
        test_reader(t, bytes::new_reader(tb), v, testtrace::expect_success())
        if not t.failed() and extra != nil {
            extra(t, tb, err_buf.bytes(), godebug)
        }
        if t.failed() or *dump_traces {
            let suffix = function(stress: boolean) -> string {
                if stress {
                    return "stress"
                }
                return "default"
            }
            testtrace::dump(t, fmt::sprintf("%s.%s", test_name, suffix(stress)), tb, *dump_traces)
        }
    }
    t.run("Default", function(t: &testing::T) {
        run_test(t, false, "")
    })
    t.run("AsyncPreemptOff", function(mutable t: &testing::T) {
        if testing::short() and runtime::num_cpu() < 2 {
            t.skip("skipping trace async preempt off tests in short mode")
        }
        run_test(t, false, "asyncpreemptoff=1")
    })
    t.run("Stress", function(mutable t: &testing::T) {
        if testing::short() {
            t.skip("skipping trace stress tests in short mode")
        }
        run_test(t, true, "")
    })
    t.run("AllocFree", function(mutable t: &testing::T) {
        if not (*alloc_free) {
            t.skip("skipping trace alloc/free tests by default; too flaky (see go.dev/issue/70838)")
        }
        if testing::short() {
            t.skip("skipping trace alloc/free tests in short mode")
        }
        run_test(t, false, "traceallocfree=1")
    })
}
