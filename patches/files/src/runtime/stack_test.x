// Copyright 2012 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/runtime/stack_test.x
module runtime_test

import fmt
import internal.asan
import internal.testenv
import reflect
import regexp
import runtime as .
import strings
import sync
import sync.atomic
import testing
import time
import unsafe as _

// test_stack_mem measures per-thread stack segment cache behavior.
// The test consumed up to 500MB in the past.
export function test_stack_mem(mutable t: &testing::T) {
    const BATCH_SIZE = 32
    const BATCH_COUNT = 256
    const ARRAY_SIZE = 1024
    const RECURSION_DEPTH = 128
    if testing::short() {
        return
    }
    defer gomaxprocs(gomaxprocs(BATCH_SIZE))
    let s0 = &MemStats {}
    read_mem_stats(s0)
    {
        let mutable b = 0
        while b < BATCH_COUNT {
            let c = Channel<boolean>::new(BATCH_SIZE)
            {
                let mutable i = 0
                while i < BATCH_SIZE {
                    concurrently { function() {
                        let mutable f: (integer, [byte; ARRAY_SIZE]) -> unit = nil
                        f = function(k: integer, a: [byte; ARRAY_SIZE]) {
                            if k == 0 {
                                time::sleep(time::MILLISECOND)
                                return
                            }
                            f(k - 1, a)
                        }
                        f(RECURSION_DEPTH, ([byte; ARRAY_SIZE])::zero())
                        c.send(true)
                    }() }
                    i += 1
                }
            }
            {
                let mutable i = 0
                while i < BATCH_SIZE {
                    c.receive()
                    i += 1
                }
            }
            time::sleep(10 * time::MILLISECOND)
            b += 1
        }
    }
    let s1 = &MemStats {}
    read_mem_stats(s1)
    let consumed = (s1.stack_sys - s0.stack_sys) as int64
    t.logf("Consumed %vMB for stack mem", consumed >> 20)
    let estimate = (8 * BATCH_SIZE * ARRAY_SIZE * RECURSION_DEPTH) as int64
    if consumed > estimate {
        t.fatalf("Stack mem: want %v, got %v", estimate, consumed)
    }
    let inuse = (s1.stack_inuse as int64) - (s0.stack_inuse as int64)
    t.logf("Inuse %vMB for stack mem", inuse >> 20)
    if inuse > 4 << 20 {
        t.fatalf("Stack inuse: want %v, got %v", 4 << 20, inuse)
    }
}

// Test stack growing in different contexts.
export function test_stack_growth(mutable t: &testing::T) {
    if *flag_quick {
        t.skip("-quick")
    }
    let mutable wg = sync::WaitGroup {}
    let mutable grow_duration: time::Duration = 0
    wg.add(1)
    concurrently { function() {
        defer wg.done()
        let start = time::now()
        grow_stack(nil)
        grow_duration = time::since(start)
    }() }
    wg.wait()
    t.log("first growStack took", grow_duration)
    wg.add(1)
    concurrently { function() {
        defer wg.done()
        lock_os_thread()
        grow_stack(nil)
        unlock_os_thread()
    }() }
    wg.wait()
    let mutable finalizer_start = time::Time {}
    let mutable started = atomic::Bool {}
    let mutable progress = atomic::Uint32 {}
    wg.add(1)
    let mutable s = &string::zero()
    set_finalizer(s, function(ss: &string) {
        defer wg.done()
        finalizer_start = time::now()
        started.store(true)
        grow_stack(&progress)
    })
    let set_finalizer_time = time::now()
    s = nil
    {
        let (d, ok) = t.deadline()
        if ok {
            let timeout = time::until(d) * 19 / 20
            let mutable timer = time::after_func(timeout, function() {
                if not started.load() {
                    panic("finalizer did not start")
                } else {
                    panic(fmt::sprintf("finalizer started %s ago (%s after registration) and ran %d iterations, but did not return", time::since(finalizer_start), finalizer_start.sub(set_finalizer_time), progress.load()))
                }
            })
            defer timer.stop()
        }
    }
    gc()
    wg.wait()
    t.logf("finalizer started after %s and ran %d iterations in %v", finalizer_start.sub(set_finalizer_time), progress.load(), time::since(finalizer_start))
}

function grow_stack(mutable progress: &atomic::Uint32) {
    let mutable n = 1 << 10
    if testing::short() {
        n = 1 << 8
    }
    {
        let mutable i = 0
        while i < n {
            let mutable x = 0
            grow_stack_iter(&x, i)
            if x != i + 1 {
                panic("stack is corrupted")
            }
            if progress != nil {
                progress.store(i as uint32)
            }
            i += 1
        }
    }
    gc()
}

// This function is not an anonymous func, so that the compiler can do escape
// analysis and place x on stack (and subsequently stack growth update the pointer).
function grow_stack_iter(mutable p: &integer, n: integer) {
    if n == 0 {
        *p = n + 1
        gc()
        return
    }
    *p = n + 1
    let mutable x = 0
    grow_stack_iter(&x, n - 1)
    if x != n {
        panic("stack is corrupted")
    }
}

export function test_stack_growth_callback(mutable t: &testing::T) {
    t.parallel()
    let mutable wg = sync::WaitGroup {}
    wg.add(1)
    concurrently { function() {
        defer wg.done()
        let c = Channel<integer>::new(1)
        grow_stack_with_callback(function() {
            c.send(1)
            c.receive()
        })
    }() }
    wg.add(1)
    concurrently { function() {
        defer wg.done()
        let mutable m = ({integer: integer})::new()
        grow_stack_with_callback(function() {
            (_, _) = m[1]
            m[1] = 1
        })
    }() }
    wg.add(1)
    concurrently { function() {
        defer wg.done()
        grow_stack_with_callback(function() {
            let done = Channel<boolean>::new()
            concurrently { function() {
                done.send(true)
            }() }
            done.receive()
        })
    }() }
    wg.wait()
}

function grow_stack_with_callback(cb: () -> unit) {
    let mutable f: (integer) -> unit = nil
    f = function(n: integer) {
        if n == 0 {
            cb()
            return
        }
        f(n - 1)
    }
    {
        let mutable i = 0
        while i < 1 << 10 {
            f(i)
            i += 1
        }
    }
}

// TestDeferPtrs tests the adjustment of Defer's argument pointers (p aka &y)
// during a stack copy.
function set(mutable p: &integer, x: integer) {
    *p = x
}

export function test_defer_ptrs(mutable t: &testing::T) {
    let mutable y: integer = 0
    defer function() {
        if y != 42 {
            t.errorf("defer's stack references were not adjusted appropriately")
        }
    }()
    defer set(&y, 42)
    grow_stack(nil)
}

newtype BigBuf = [byte; 4 * 1024]

// test_defer_ptrs_goexit is like TestDeferPtrs but exercises the possibility that the
// stack grows as part of starting the deferred function. It calls Goexit at various
// stack depths, forcing the deferred function (with >4kB of args) to be run at
// the bottom of the stack. The goal is to find a stack depth less than 4kB from
// the end of the stack. Each trial runs in a different task so that an earlier
// stack growth does not invalidate a later attempt.
export function test_defer_ptrs_goexit(mutable t: &testing::T) {
    {
        let mutable i = 0
        while i < 100 {
            let c = Channel<integer>::new(1)
            concurrently { test_defer_ptrs_goexit_inner(c, i) }
            {
                let n = c.receive()
                if n != 42 {
                    t.fatalf("defer's stack references were not adjusted appropriately (i=%d n=%d)", i, n)
                }
            }
            i += 1
        }
    }
}

function test_defer_ptrs_goexit_inner(c: Channel<integer>, i: integer) {
    let mutable y: integer = 0
    defer function() {
        c.send(y)
    }()
    defer set_big(&y, 42, BigBuf::zero())
    use_stack_and_call(i, goexit)
}

function set_big(mutable p: &integer, x: integer, b: BigBuf) {
    *p = x
}

// test_defer_ptrs_panic is like TestDeferPtrsGoexit, but it's using panic instead
// of Goexit to run the Defers. Those two are different execution paths
// in the runtime.
export function test_defer_ptrs_panic(mutable t: &testing::T) {
    {
        let mutable i = 0
        while i < 100 {
            let c = Channel<integer>::new(1)
            concurrently { test_defer_ptrs_panic_inner(c, i) }
            {
                let n = c.receive()
                if n != 42 {
                    t.fatalf("defer's stack references were not adjusted appropriately (i=%d n=%d)", i, n)
                }
            }
            i += 1
        }
    }
}

function test_defer_ptrs_panic_inner(c: Channel<integer>, i: integer) {
    let mutable y: integer = 0
    defer function() {
        if recover() == nil {
            c.send(-1)
            return
        }
        c.send(y)
    }()
    defer set_big(&y, 42, BigBuf::zero())
    use_stack_and_call(i, function() {
        panic(1)
    })
}

//x:noinline
function test_defer_leaf_sigpanic1() {
    *(nil as &integer) = 0
}

// test_defer_leaf_sigpanic tests defer matching around leaf functions
// that sigpanic. This is tricky because on LR machines the outer
// function and the inner function have the same SP, but it's critical
// that we match up the defer correctly to get the right liveness map.
// See issue #25499.
export function test_defer_leaf_sigpanic(mutable t: &testing::T) {
    defer function() {
        {
            let err = recover()
            if err == nil {
                t.fatal("expected panic from nil pointer")
            }
        }
        gc()
    }()
    test_defer_leaf_sigpanic1()
}

// test_panic_use_stack checks that a chain of Panic structs on the stack are
// updated correctly if the stack grows during the deferred execution that
// happens as a result of the panic.
export function test_panic_use_stack(t: &testing::T) {
    let pc = ([uintptr])::with_length(10000)
    defer function() {
        recover()
        callers(0, pc)
        use_stack_and_call(100, function() {
            defer function() {
                recover()
                callers(0, pc)
                use_stack_and_call(200, function() {
                    defer function() {
                        recover()
                        callers(0, pc)
                    }()
                    panic(3)
                })
            }()
            panic(2)
        })
    }()
    panic(1)
}

export function test_panic_far(t: &testing::T) {
    let mutable xtree: &XtreeNode = nil
    let pc = ([uintptr])::with_length(10000)
    defer function() {
        callers(0, pc)
    }()
    defer function() {
        recover()
    }()
    use_stack_and_call(100, function() {
        xtree = make_tree(18)
        time::sleep(time::MILLISECOND)
        panic(1)
    })
    _ = xtree
}

struct XtreeNode {
    l: &XtreeNode,
    r: &XtreeNode,
}

function make_tree(d: integer) -> &XtreeNode {
    if d == 0 {
        return &XtreeNode {}
    }
    return &XtreeNode { l: make_tree(d - 1), r: make_tree(d - 1) }
}

// use about n KB of stack and call f
function use_stack_and_call(n: integer, f: () -> unit) {
    if n == 0 {
        f()
        return
    }
    let b: [byte; 1024] = ([byte; 1024])::zero()
    use_stack_and_call(n - 1 + (b[99] as integer), f)
}

function use_stack(n: integer) {
    use_stack_and_call(n, function() {
    })
}

function growing(c: Channel<integer>, done: Channel<struct {}>) {
    for n in c {
        use_stack(n)
        done.send(struct {})
    }
    done.send(struct {})
}

export function test_stack_cache(t: &testing::T) {
    const R = 4
    const G = 200
    const S = 5
    {
        let mutable i = 0
        while i < R {
            let mutable reqchans: [Channel<integer>; G] = ([Channel<integer>; 200])::zero()
            let done = Channel<struct {}>::new()
            {
                let mutable j = 0
                while j < G {
                    reqchans[j] = Channel<integer>::new()
                    concurrently { growing(reqchans[j], done) }
                    j += 1
                }
            }
            {
                let mutable s = 0
                while s < S {
                    {
                        let mutable j = 0
                        while j < G {
                            reqchans[j].send(1 << (s as uint))
                            j += 1
                        }
                    }
                    {
                        let mutable j = 0
                        while j < G {
                            done.receive()
                            j += 1
                        }
                    }
                    s += 1
                }
            }
            {
                let mutable j = 0
                while j < G {
                    reqchans[j].close()
                    j += 1
                }
            }
            {
                let mutable j = 0
                while j < G {
                    done.receive()
                    j += 1
                }
            }
            i += 1
        }
    }
}

export function test_stack_output(mutable t: &testing::T) {
    let b = ([byte])::with_length(1024)
    let stk = b[..<stack(b, false)] as string
    if not strings::has_prefix(stk, "goroutine ") {
        t.errorf("Stack (len %d):\n%s", stk.length(), stk)
        t.errorf("Stack output should begin with \"goroutine \"")
    }
}

export function test_stack_all_output(mutable t: &testing::T) {
    let b = ([byte])::with_length(1024)
    let stk = b[..<stack(b, true)] as string
    if not strings::has_prefix(stk, "goroutine ") {
        t.errorf("Stack (len %d):\n%s", stk.length(), stk)
        t.errorf("Stack output should begin with \"goroutine \"")
    }
}

export function test_stack_panic(mutable t: &testing::T) {
    defer function() {
        {
            let x = recover()
            if x == nil {
                t.errorf("recover failed")
            }
        }
    }()
    use_stack(32)
    panic("test panic")
}

export function benchmark_stack_copy_ptr(b: &testing::B) {
    let c = Channel<boolean>::new()
    {
        let mutable i = 0
        while i < b.n {
            concurrently { function() {
                let mutable i = 1000000
                countp(&i)
                c.send(true)
            }() }
            c.receive()
            i += 1
        }
    }
}

function countp(mutable n: &integer) {
    if *n == 0 {
        return
    }
    *n -= 1
    countp(n)
}

export function benchmark_stack_copy(b: &testing::B) {
    let c = Channel<boolean>::new()
    {
        let mutable i = 0
        while i < b.n {
            concurrently { function() {
                count(1000000)
                c.send(true)
            }() }
            c.receive()
            i += 1
        }
    }
}

function count(n: integer) -> integer {
    if n == 0 {
        return 0
    }
    return 1 + count(n - 1)
}

export function benchmark_stack_copy_no_cache(b: &testing::B) {
    let c = Channel<boolean>::new()
    {
        let mutable i = 0
        while i < b.n {
            concurrently { function() {
                count1(1000000)
                c.send(true)
            }() }
            c.receive()
            i += 1
        }
    }
}

function count1(n: integer) -> integer {
    if n <= 0 {
        return 0
    }
    return 1 + count2(n - 1)
}

function count2(n: integer) -> integer {
    return 1 + count3(n - 1)
}

function count3(n: integer) -> integer {
    return 1 + count4(n - 1)
}

function count4(n: integer) -> integer {
    return 1 + count5(n - 1)
}

function count5(n: integer) -> integer {
    return 1 + count6(n - 1)
}

function count6(n: integer) -> integer {
    return 1 + count7(n - 1)
}

function count7(n: integer) -> integer {
    return 1 + count8(n - 1)
}

function count8(n: integer) -> integer {
    return 1 + count9(n - 1)
}

function count9(n: integer) -> integer {
    return 1 + count10(n - 1)
}

function count10(n: integer) -> integer {
    return 1 + count11(n - 1)
}

function count11(n: integer) -> integer {
    return 1 + count12(n - 1)
}

function count12(n: integer) -> integer {
    return 1 + count13(n - 1)
}

function count13(n: integer) -> integer {
    return 1 + count14(n - 1)
}

function count14(n: integer) -> integer {
    return 1 + count15(n - 1)
}

function count15(n: integer) -> integer {
    return 1 + count16(n - 1)
}

function count16(n: integer) -> integer {
    return 1 + count17(n - 1)
}

function count17(n: integer) -> integer {
    return 1 + count18(n - 1)
}

function count18(n: integer) -> integer {
    return 1 + count19(n - 1)
}

function count19(n: integer) -> integer {
    return 1 + count20(n - 1)
}

function count20(n: integer) -> integer {
    return 1 + count21(n - 1)
}

function count21(n: integer) -> integer {
    return 1 + count22(n - 1)
}

function count22(n: integer) -> integer {
    return 1 + count23(n - 1)
}

function count23(n: integer) -> integer {
    return 1 + count1(n - 1)
}

struct StkobjT {
    p: &StkobjT,
    x: int64,
    y: [integer; 20],
}

// sum creates a linked list of stkobjTs.
export function sum(n: int64, mutable p: &StkobjT) {
    if n == 0 {
        return
    }
    let mutable s = StkobjT { p: p, x: n }
    sum(n - 1, &s)
    p.x += s.x
}

export function benchmark_stack_copy_with_stkobj(b: &testing::B) {
    let c = Channel<boolean>::new()
    {
        let mutable i = 0
        while i < b.n {
            concurrently { function() {
                let mutable s = StkobjT {}
                sum(100000, &s)
                c.send(true)
            }() }
            c.receive()
            i += 1
        }
    }
}

export function benchmark_issue18138(b: &testing::B) {
    // Channel with N "can run a task" tokens
    const N = 10
    let c = Channel<[byte]>::new(N)
    {
        let mutable i = 0
        while i < N {
            c.send(([byte])::with_length(1))
            i += 1
        }
    }
    {
        let mutable i = 0
        while i < b.n {
            c.receive()
            concurrently { function() {
                use_stack_ptrs(1000, false)
                let m = ([byte])::with_length(8192)
                c.send(m)
            }() }
            i += 1
        }
    }
}

function use_stack_ptrs(mutable n: integer, b: boolean) {
    if b {
        let mutable a: [&integer; 128] = ([&integer; 128])::zero()
        a[n] = &n
        n = *a[0]
    }
    if n == 0 {
        return
    }
    use_stack_ptrs(n - 1, b)
}

struct StructWithMethod {}

function (s: StructWithMethod).caller() -> string {
    let (_, file, line, ok) = caller(1)
    if not ok {
        panic("Caller failed")
    }
    return fmt::sprintf("%s:%d", file, line)
}

function (s: StructWithMethod).callers() -> [uintptr] {
    let pc = ([uintptr])::with_length(16)
    return pc[..<callers(0, pc)]
}

function (s: StructWithMethod).stack() -> string {
    let buf = ([byte])::with_length(4 << 10)
    return buf[..<stack(buf, false)] as string
}

function (s: StructWithMethod).nop() {
}

function (s: StructWithMethod).inlinable_panic() {
    panic("panic")
}

export function test_stack_wrapper_caller(mutable t: &testing::T) {
    let mutable d = StructWithMethod {}
    let wrapper = (&StructWithMethod)::caller
    {
        if d.caller() != wrapper(&d) {
            let dc = d.caller()
            let ic = wrapper(&d)
            t.fatalf("direct caller %q != indirect caller %q", dc, ic)
        }
    }
}

export function test_stack_wrapper_callers(mutable t: &testing::T) {
    let mutable d = StructWithMethod {}
    let wrapper = (&StructWithMethod)::callers
    let pcs = wrapper(&d)
    let mutable frames = callers_frames(pcs)
    loop {
        let (fr, more) = frames.next()
        if fr.file == "<autogenerated>" {
            t.fatalf("<autogenerated> appears in stack trace: %+v", fr)
        }
        if not more {
            break
        }
    }
}

export function test_stack_wrapper_stack(mutable t: &testing::T) {
    let mutable d = StructWithMethod {}
    let wrapper = (&StructWithMethod)::stack
    let stk = wrapper(&d)
    if strings::contains(stk, "<autogenerated>") {
        t.fatalf("<autogenerated> appears in stack trace:\n%s", stk)
    }
}

export function test_stack_wrapper_stack_inline_panic(mutable t: &testing::T) {
    let mutable d = StructWithMethod {}
    let wrapper = (&StructWithMethod)::inlinable_panic
    defer function() {
        let err = recover()
        if err == nil {
            t.fatalf("expected panic")
        }
        let buf = ([byte])::with_length(4 << 10)
        let stk = buf[..<stack(buf, false)] as string
        if strings::contains(stk, "<autogenerated>") {
            t.fatalf("<autogenerated> appears in stack trace:\n%s", stk)
        }
        if not testenv::optimization_off() {
            if not strings::contains(stk, "inlinable_panic(...)") {
                t.fatalf("inlinablePanic not inlined")
            }
        }
    }()
    wrapper(&d)
}

export interface I {
    function m()
}

export function test_stack_wrapper_stack_panic(mutable t: &testing::T) {
    t.run("sigpanic", function(t: &testing::T) {
        test_stack_wrapper_panic(t, function() {
            I::m(nil)
        }, "runtime_test.I.m")
    })
    t.run("panicwrap", function(t: &testing::T) {
        let wrapper = (&StructWithMethod)::nop
        test_stack_wrapper_panic(t, function() {
            wrapper(nil)
        }, "runtime_test.(*StructWithMethod).nop")
    })
}

function test_stack_wrapper_panic(mutable t: &testing::T, cb: () -> unit, expect: string) {
    t.run("CallersFrames", function(mutable t: &testing::T) {
        defer function() {
            let err = recover()
            if err == nil {
                t.fatalf("expected panic")
            }
            let pcs = ([uintptr])::with_length(10)
            let n = callers(0, pcs)
            let mutable frames = callers_frames(pcs[..<n])
            loop {
                let (frame, more) = frames.next()
                t.log(frame.function)
                if frame.function == expect {
                    return
                }
                if not more {
                    break
                }
            }
            t.fatalf("panicking wrapper %s missing from stack trace", expect)
        }()
        cb()
    })
    t.run("Stack", function(mutable t: &testing::T) {
        defer function() {
            let err = recover()
            if err == nil {
                t.fatalf("expected panic")
            }
            let buf = ([byte])::with_length(4 << 10)
            let stk = buf[..<stack(buf, false)] as string
            if not strings::contains(stk, "\n" + expect) {
                t.fatalf("panicking wrapper %s missing from stack trace:\n%s", expect, stk)
            }
        }()
        cb()
    })
}

export function test_callers_from_wrapper(mutable t: &testing::T) {
    let pc = reflect::value_of(I::m).pointer()
    let mutable frames = callers_frames([pc])
    let (frame, more) = frames.next()
    if frame.function != "runtime_test.I.m" {
        t.fatalf("want function %s, got %s", "runtime_test.I.m", frame.function)
    }
    if more {
        t.fatalf("want 1 frame, got > 1")
    }
}

export function test_traceback_systemstack(mutable t: &testing::T) {
    if GOARCH == "ppc64" or GOARCH == "ppc64le" {
        t.skip("systemstack tail call not implemented on ppc64x")
    }
    let mutable pcs = ([uintptr])::with_length(20)
    pcs = pcs[..<traceback_systemstack(pcs, 5)]
    let mutable count_in = 0
    let mutable count_out = 0
    let mutable frames = callers_frames(pcs)
    let mutable tb = strings::Builder {}
    loop {
        let (frame, more) = frames.next()
        fmt::fprintf(&tb, "\n%s+0x%x %s:%d", frame.function, frame.pc - frame.entry, frame.file, frame.line)
        when frame.function is {
            "runtime.TracebackSystemstack" => {
                count_in += 1
            }
            "runtime_test.test_traceback_systemstack" => {
                count_out += 1
            }
        }
        if not more {
            break
        }
    }
    if count_in != 5 or count_out != 1 {
        t.fatalf("expected 5 calls to TracebackSystemstack and 1 call to TestTracebackSystemstack, got:%s", tb.string())
    }
}

export function test_traceback_ancestors(mutable t: &testing::T) {
    let mutable goroutine_regex = regexp::must_compile("goroutine [0-9]+ \\[")
    for traceback_depth in (([integer]) { 0, 1, 5, 50 }) {
        let output = run_test_prog(t, "testprog", "TracebackAncestors", fmt::sprintf("GODEBUG=tracebackancestors=%d", traceback_depth))
        let num_goroutines = 3
        let num_frames = 2
        let mutable ancestors_expected = num_goroutines
        if num_goroutines > traceback_depth {
            ancestors_expected = traceback_depth
        }
        let matches = goroutine_regex.find_all_string_submatch(output, -1)
        if matches.length() != 2 {
            t.fatalf("want 2 goroutines, got:\n%s", output)
        }
        let fns = ["main.recurse_then_call_go", "main.main", "main.print_stack", "main.traceback_ancestors"]
        for fn in fns {
            if not strings::contains(output, "\n" + fn + "(") {
                t.fatalf("expected %q function in traceback:\n%s", fn, output)
            }
        }
        {
            let want = "originating from goroutine"
            let count = ancestors_expected
            if strings::count(output, want) != count {
                t.errorf("output does not contain %d instances of %q:\n%s", count, want, output)
            }
        }
        {
            let want = "main.recurse_then_call_go(...)"
            let count = ancestors_expected * (num_frames + 1)
            if strings::count(output, want) != count {
                t.errorf("output does not contain %d instances of %q:\n%s", count, want, output)
            }
        }
        {
            let want = "main.recurse_then_call_go(0x"
            let count = 1
            if strings::count(output, want) != count {
                t.errorf("output does not contain %d instances of %q:\n%s", count, want, output)
            }
        }
    }
}

// Test that defer closure is correctly scanned when the stack is scanned.
export function test_defer_liveness(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "DeferLiveness", "GODEBUG=clobberfree=1")
    if output != "" {
        t.errorf("output:\n%s\n\nwant no output", output)
    }
}

export function test_defer_heap_and_stack(t: &testing::T) {
    let mutable p_1 = 4
    let mutable n = 10000
    let mutable d = 200
    if testing::short() {
        p_1 /= 2
        n /= 10
        d /= 10
    }
    let c = Channel<boolean>::new()
    {
        let mutable p = 0
        while p < p_1 {
            concurrently { function() {
                {
                    let mutable i = 0
                    while i < n {
                        if defer_heap_and_stack(d) != 2 * d {
                            panic("bad result")
                        }
                        i += 1
                    }
                }
                c.send(true)
            }() }
            p += 1
        }
    }
    {
        let mutable p = 0
        while p < p_1 {
            c.receive()
            p += 1
        }
    }
}

// deferHeapAndStack(n) computes 2*n
function defer_heap_and_stack(n: integer) -> (mutable r: integer) {
    if n == 0 {
        return 0
    }
    if n % 2 == 0 {
        {
            let mutable i = 0
            while i < 2 {
                defer function() {
                    r += 1
                }()
                i += 1
            }
        }
    } else {
        defer function() {
            r += 1
        }()
        defer function() {
            r += 1
        }()
    }
    r = defer_heap_and_stack(n - 1)
    escape_me(&([byte; 1024])::zero())
    return
}

// Pass a value to escapeMe to force it to escape.
let escape_me = function(x: any) {
}

export function test_frame_pointer_adjust(mutable t: &testing::T) {
    when GOARCH is {
        "amd64", "arm64" => {
        }
        _ => {
            t.skipf("frame pointer is not supported on %s", GOARCH)
        }
    }
    if asan::ENABLED {
        t.skip("skipping test: ASAN forces heap allocation")
    }
    let output = run_test_prog(t, "testprog", "FramePointerAdjust")
    if output != "" {
        t.errorf("output:\n%s\n\nwant no output", output)
    }
}

// test_systemstack_frame_pointer_adjust is a regression test for issue 59692 that
// ensures that the frame pointer of systemstack is correctly adjusted. See CL
// 489015 for more details.
export function test_systemstack_frame_pointer_adjust(t: &testing::T) {
    grow_and_shrink_stack(512, ([byte; 1024])::zero())
}

// grow_and_shrink_stack grows the stack of the current task in order to
// shrink it again and verify that all frame pointers on the new stack have
// been correctly adjusted. stackBallast is used to ensure we're not depending
// on the current heuristics of stack shrinking too much.
function grow_and_shrink_stack(n: integer, stack_ballast: [byte; 1024]) {
    if n <= 0 {
        return
    }
    grow_and_shrink_stack(n - 1, stack_ballast)
    shrink_stack_and_verify_frame_pointers()
}
