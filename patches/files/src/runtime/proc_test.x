// Copyright 2011 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/runtime/proc_test.x
module runtime_test

import bytes
import fmt
import internal.race
import internal.testenv
import internal.trace
import internal.trace.testtrace
import io
import math
import net
import runtime
import runtime.debug
import slices
import strings
import sync
import sync.atomic
import syscall
import testing
import time

let stop = Channel<boolean>::new(1)

function perpetuum_mobile() {
    wait race {
        stop.receive() => {
        }
        _ => {
            concurrently { perpetuum_mobile() }
        }
    }
}

export function test_stop_the_world_deadlock(mutable t: &testing::T) {
    if runtime::GOARCH == "wasm" {
        t.skip("no preemption on wasm yet")
    }
    if testing::short() {
        t.skip("skipping during short test")
    }
    let maxprocs = runtime::gomaxprocs(3)
    let compl = Channel<boolean>::new(2)
    concurrently { function() {
        {
            let mutable i = 0
            while i != 1000 {
                runtime::gc()
                i += 1
            }
        }
        compl.send(true)
    }() }
    concurrently { function() {
        {
            let mutable i = 0
            while i != 1000 {
                runtime::gomaxprocs(3)
                i += 1
            }
        }
        compl.send(true)
    }() }
    concurrently { perpetuum_mobile() }
    compl.receive()
    compl.receive()
    stop.send(true)
    runtime::gomaxprocs(maxprocs)
}

export function test_yield_progress(t: &testing::T) {
    test_yield_progress_inner(false)
}

export function test_yield_locked_progress(t: &testing::T) {
    test_yield_progress_inner(true)
}

function test_yield_progress_inner(locked: boolean) {
    let c = Channel<boolean>::new()
    let cack = Channel<boolean>::new()
    concurrently { function() {
        if locked {
            runtime::lock_os_thread()
        }
        loop {
            wait race {
                c.receive() => {
                    cack.send(true)
                    return
                }
                _ => {
                    runtime::gosched()
                }
            }
        }
    }() }
    time::sleep(10 * time::MILLISECOND)
    c.send(true)
    cack.receive()
}

export function test_yield_locked(t: &testing::T) {
    const N = 10
    let c = Channel<boolean>::new()
    concurrently { function() {
        runtime::lock_os_thread()
        {
            let mutable i = 0
            while i < N {
                runtime::gosched()
                time::sleep(time::MILLISECOND)
                i += 1
            }
        }
        c.send(true)
    }() }
    c.receive()
}

export function test_goroutine_parallelism(mutable t: &testing::T) {
    if runtime::num_cpu() == 1 {
        t.skip("skipping on uniprocessor")
    }
    let mutable p_1 = 4
    let mutable n = 10
    if testing::short() {
        p_1 = 3
        n = 3
    }
    defer runtime::gomaxprocs(runtime::gomaxprocs(p_1))
    defer debug::set_gc_percent(debug::set_gc_percent(-1))
    runtime::gc()
    {
        let mutable try = 0
        while try < n {
            let done = Channel<boolean>::new()
            let mutable x = 0 as uint32
            {
                let mutable p = 0
                while p < p_1 {
                    concurrently { function(p: integer) {
                        {
                            let mutable i = 0
                            while i < 3 {
                                let expected = (p_1 * i + p) as uint32
                                while atomic::load_uint32(&x) != expected {
                                }
                                atomic::store_uint32(&x, expected + 1)
                                i += 1
                            }
                        }
                        done.send(true)
                    }(p) }
                    p += 1
                }
            }
            {
                let mutable p = 0
                while p < p_1 {
                    done.receive()
                    p += 1
                }
            }
            try += 1
        }
    }
}

// Test that all runnable tasks are scheduled at the same time.
export function test_goroutine_parallelism2(t: &testing::T) {
    test_goroutine_parallelism2_inner(t, true, false)
    test_goroutine_parallelism2_inner(t, false, true)
    test_goroutine_parallelism2_inner(t, true, true)
}

function test_goroutine_parallelism2_inner(mutable t: &testing::T, load: boolean, netpoll: boolean) {
    if runtime::num_cpu() == 1 {
        t.skip("skipping on uniprocessor")
    }
    let p_1 = 4
    let mutable n = 10
    if testing::short() {
        n = 3
    }
    defer runtime::gomaxprocs(runtime::gomaxprocs(p_1))
    defer debug::set_gc_percent(debug::set_gc_percent(-1))
    runtime::gc()
    {
        let mutable try = 0
        while try < n {
            if load {
                let done = Channel<boolean>::new()
                let mutable x = 0 as uint32
                {
                    let mutable p = 0
                    while p < p_1 {
                        concurrently { function() {
                            if atomic::add_uint32(&x, 1) == p_1 as uint32 {
                                done.send(true)
                                return
                            }
                            while atomic::load_uint32(&x) != p_1 as uint32 {
                            }
                        }() }
                        p += 1
                    }
                }
                done.receive()
            }
            if netpoll {
                let mutable laddr = "localhost:0"
                if runtime::GOOS == "android" {
                    laddr = "127.0.0.1:0"
                }
                let (ln, err) = net::listen("tcp", laddr)
                if err == nil {
                    defer ln.close()
                }
            }
            let done = Channel<boolean>::new()
            let mutable x = 0 as uint32
            {
                let mutable p = 0
                while p < p_1 / 2 {
                    concurrently { function(p: integer) {
                        {
                            let mutable p2 = 0
                            while p2 < 2 {
                                concurrently { function(p2: integer) {
                                    {
                                        let mutable i = 0
                                        while i < 3 {
                                            let expected = (p_1 * i + p * 2 + p2) as uint32
                                            while atomic::load_uint32(&x) != expected {
                                            }
                                            atomic::store_uint32(&x, expected + 1)
                                            i += 1
                                        }
                                    }
                                    done.send(true)
                                }(p2) }
                                p2 += 1
                            }
                        }
                    }(p) }
                    p += 1
                }
            }
            {
                let mutable p = 0
                while p < p_1 {
                    done.receive()
                    p += 1
                }
            }
            try += 1
        }
    }
}

export function test_block_locked(t: &testing::T) {
    const N = 10
    let c = Channel<boolean>::new()
    concurrently { function() {
        runtime::lock_os_thread()
        {
            let mutable i = 0
            while i < N {
                c.send(true)
                i += 1
            }
        }
        runtime::unlock_os_thread()
    }() }
    {
        let mutable i = 0
        while i < N {
            c.receive()
            i += 1
        }
    }
}

export function test_timer_fairness(mutable t: &testing::T) {
    if runtime::GOARCH == "wasm" {
        t.skip("no preemption on wasm yet")
    }
    let done = Channel<boolean>::new()
    let c = Channel<boolean>::new()
    {
        let mutable i = 0
        while i < 2 {
            concurrently { function() {
                loop {
                    wait race {
                        c.send(true) => {
                        }
                        done.receive() => {
                            return
                        }
                    }
                }
            }() }
            i += 1
        }
    }
    let timer = time::after(20 * time::MILLISECOND)
    loop {
        wait race {
            c.receive() => {
            }
            timer.receive() => {
                done.close()
                return
            }
        }
    }
}

export function test_timer_fairness2(mutable t: &testing::T) {
    if runtime::GOARCH == "wasm" {
        t.skip("no preemption on wasm yet")
    }
    let done = Channel<boolean>::new()
    let c = Channel<boolean>::new()
    {
        let mutable i = 0
        while i < 2 {
            concurrently { function() {
                let timer = time::after(20 * time::MILLISECOND)
                let buf: [byte; 1] = ([byte; 1])::zero()
                loop {
                    syscall::read(0, buf[0..<0])
                    wait race {
                        c.send(true) => {
                        }
                        c.receive() => {
                        }
                        timer.receive() => {
                            done.send(true)
                            return
                        }
                    }
                }
            }() }
            i += 1
        }
    }
    done.receive()
    done.receive()
}

// The function is used to test preemption at split stack checks.
// Declaring a var avoids inlining at the call site.
let preempt = function() -> integer {
    let a: [integer; 128] = ([integer; 128])::zero()
    let mutable sum = 0
    for v in a {
        sum += v
    }
    return sum
}

export function test_preemption(mutable t: &testing::T) {
    if runtime::GOARCH == "wasm" {
        t.skip("no preemption on wasm yet")
    }
    let mutable n = 5
    if testing::short() {
        n = 2
    }
    let c = Channel<boolean>::new()
    let mutable x: uint32 = 0
    {
        let mutable g = 0
        while g < 2 {
            concurrently { function(g: integer) {
                {
                    let mutable i = 0
                    while i < n {
                        while atomic::load_uint32(&x) != g as uint32 {
                            preempt()
                        }
                        atomic::store_uint32(&x, (1 - g) as uint32)
                        i += 1
                    }
                }
                c.send(true)
            }(g) }
            g += 1
        }
    }
    c.receive()
    c.receive()
}

export function test_preemption_gc(mutable t: &testing::T) {
    if runtime::GOARCH == "wasm" {
        t.skip("no preemption on wasm yet")
    }
    let mutable p = 5
    let mutable n = 10
    if testing::short() {
        p = 3
        n = 2
    }
    defer runtime::gomaxprocs(runtime::gomaxprocs(p + 1))
    let mutable stop: uint32 = 0
    {
        let mutable i = 0
        while i < p {
            concurrently { function() {
                while atomic::load_uint32(&stop) == 0 {
                    preempt()
                }
            }() }
            i += 1
        }
    }
    {
        let mutable i = 0
        while i < n {
            runtime::gosched()
            runtime::gc()
            i += 1
        }
    }
    atomic::store_uint32(&stop, 1)
}

export function test_async_preempt(mutable t: &testing::T) {
    if not runtime::PREEMPT_M_SUPPORTED {
        t.skip("asynchronous preemption not supported on this platform")
    }
    let output = run_test_prog(t, "testprog", "AsyncPreempt")
    let want = "OK\n"
    if output != want {
        t.fatalf("want %s, got %s\n", want, output)
    }
}

export function test_gc_fairness(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "GCFairness")
    let want = "OK\n"
    if output != want {
        t.fatalf("want %s, got %s\n", want, output)
    }
}

export function test_gc_fairness2(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "GCFairness2")
    let want = "OK\n"
    if output != want {
        t.fatalf("want %s, got %s\n", want, output)
    }
}

export function test_num_goroutine(mutable t: &testing::T) {
    let output = run_test_prog(t, "testprog", "NumGoroutine")
    let want = "1\n"
    if output != want {
        t.fatalf("want %q, got %q", want, output)
    }
    let mutable buf = ([byte])::with_length(1 << 20)
    {
        let mutable i = 0
        loop {
            runtime::gosched()
            let n = runtime::num_goroutine()
            buf = buf[..<runtime::stack(buf, true)]
            let output = strings::replace_all(buf as string, "in goroutine", "")
            let nstk = strings::count(output, "goroutine ")
            if n == nstk {
                break
            }
            if i >= 10 {
                t.fatalf("NumGoroutine=%d, but found %d goroutines in stack dump: %s", n, nstk, buf)
            }
            i += 1
        }
    }
}

export function test_ping_pong_hog(mutable t: &testing::T) {
    if runtime::GOARCH == "wasm" {
        t.skip("no preemption on wasm yet")
    }
    if testing::short() {
        t.skip("skipping in -short mode")
    }
    if race::ENABLED {
        t.skip("skipping in -race mode")
    }
    defer runtime::gomaxprocs(runtime::gomaxprocs(1))
    let done = Channel<boolean>::new()
    let hog_chan = Channel<boolean>::new()
    let light_chan = Channel<boolean>::new()
    let mutable hog_count = 0
    let mutable light_count = 0
    let run = function(limit: integer, mutable counter: &integer, wake: Channel<boolean>) {
        loop {
            wait race {
                done.receive() => {
                    return
                }
                wake.receive() => {
                    {
                        let mutable i = 0
                        while i < limit {
                            *counter += 1
                            i += 1
                        }
                    }
                    wake.send(true)
                }
            }
        }
    }
    {
        let mutable i = 0
        while i < 2 {
            concurrently { run(1e6, &hog_count, hog_chan) }
            i += 1
        }
    }
    {
        let mutable i = 0
        while i < 2 {
            concurrently { run(1e3, &light_count, light_chan) }
            i += 1
        }
    }
    hog_chan.send(true)
    light_chan.send(true)
    time::sleep(100 * time::MILLISECOND)
    done.close()
    hog_chan.receive()
    light_chan.receive()
    // Check that hogCount and lightCount are within a factor of
    // 20, which indicates that both pairs of tasks handed off
    // the P within a time-slice to their buddy. We can use a
    // fairly large factor here to make this robust: if the
    // scheduler isn't working right, the gap should be ~1000X
    // (was 5, increased to 20, see issue 52207).
    const FACTOR = 20
    if hog_count / FACTOR > light_count or light_count / FACTOR > hog_count {
        t.fatalf("want hogCount/lightCount in [%v, %v]; got %d/%d = %g", 1.0 / FACTOR, FACTOR, hog_count, light_count, (hog_count as float) / (light_count as float))
    }
}

export function benchmark_ping_pong_hog(mutable b: &testing::B) {
    if b.n == 0 {
        return
    }
    defer runtime::gomaxprocs(runtime::gomaxprocs(1))
    let stop = Channel<boolean>::new()
    let done = Channel<boolean>::new()
    concurrently { function() {
        loop {
            wait race {
                stop.receive() => {
                    done.send(true)
                    return
                }
                _ => {
                }
            }
        }
    }() }
    let ping = Channel<boolean>::new()
    let pong = Channel<boolean>::new()
    concurrently { function() {
        {
            let mutable j = 0
            while j < b.n {
                pong.send(ping.receive())
                j += 1
            }
        }
        stop.close()
        done.send(true)
    }() }
    concurrently { function() {
        {
            let mutable i = 0
            while i < b.n {
                ping.send(pong.receive())
                i += 1
            }
        }
        done.send(true)
    }() }
    b.reset_timer()
    ping.send(true)
    stop.receive()
    b.stop_timer()
    ping.receive()
    done.receive()
    done.receive()
    done.receive()
}

let mutable pad_data: [uint64; 128]

function stack_growth_recursive(i: integer) {
    let mutable pad: [uint64; 128] = ([uint64; 128])::zero()
    pad = pad_data
    for j in 0..<pad.length() {
        if pad[j] != 0 {
            return
        }
    }
    if i != 0 {
        stack_growth_recursive(i - 1)
    }
}

export function test_preempt_split_big(mutable t: &testing::T) {
    if testing::short() {
        t.skip("skipping in -short mode")
    }
    defer runtime::gomaxprocs(runtime::gomaxprocs(2))
    let stop = Channel<integer>::new()
    concurrently { big(stop) }
    {
        let mutable i = 0
        while i < 3 {
            time::sleep(10 * time::MICROSECOND)
            runtime::gc()
            i += 1
        }
    }
    stop.close()
}

function big(stop: Channel<integer>) -> integer {
    let mutable n = 0
    loop {
        {
            let mutable i = 0
            while i < 1e9 {
                n += 1
                i += 1
            }
        }
        bigframe(stop)
        wait race {
            stop.receive() => {
                return n
            }
        }
    }
}

function bigframe(stop: Channel<integer>) -> integer {
    let mutable x: [byte; 8192] = ([byte; 8192])::zero()
    return small(stop, &x)
}

function small(stop: Channel<integer>, mutable x: &[byte; 8192]) -> integer {
    for i in 0..<x.length() {
        x[i] = i as byte
    }
    let mutable sum = 0
    for i in 0..<x.length() {
        sum += x[i] as integer
    }
    nonleaf(stop)
    return sum
}

function nonleaf(stop: Channel<integer>) -> boolean {
    wait race {
        stop.receive() => {
            return true
        }
        _ => {
            return false
        }
    }
}

export function test_sched_local_queue(t: &testing::T) {
    runtime::run_sched_local_queue_test()
}

export function test_sched_local_queue_steal(t: &testing::T) {
    runtime::run_sched_local_queue_steal_test()
}

export function test_sched_local_queue_empty(mutable t: &testing::T) {
    if runtime::num_cpu() == 1 {
        t.skip("skipping on uniprocessor")
    }
    defer runtime::gomaxprocs(runtime::gomaxprocs(4))
    defer debug::set_gc_percent(debug::set_gc_percent(-1))
    runtime::gc()
    let mutable iters = 1e5 as integer
    if testing::short() {
        iters = 1e2
    }
    runtime::run_sched_local_queue_empty_test(iters)
}

function benchmark_stack_growth_inner(mutable b: &testing::B, rec: integer) {
    b.run_parallel(function(mutable pb: &testing::PB) {
        while pb.next() {
            stack_growth_recursive(rec)
        }
    })
}

export function benchmark_stack_growth(b: &testing::B) {
    benchmark_stack_growth_inner(b, 10)
}

export function benchmark_stack_growth_deep(b: &testing::B) {
    benchmark_stack_growth_inner(b, 1024)
}

export function benchmark_create_goroutines(b: &testing::B) {
    benchmark_create_goroutines_inner(b, 1)
}

export function benchmark_create_goroutines_parallel(b: &testing::B) {
    benchmark_create_goroutines_inner(b, runtime::gomaxprocs(-1))
}

function benchmark_create_goroutines_inner(b: &testing::B, procs: integer) {
    let c = Channel<boolean>::new()
    let mutable f: (integer) -> unit = nil
    f = function(n: integer) {
        if n == 0 {
            c.send(true)
            return
        }
        concurrently { f(n - 1) }
    }
    {
        let mutable i = 0
        while i < procs {
            concurrently { f(b.n / procs) }
            i += 1
        }
    }
    {
        let mutable i = 0
        while i < procs {
            c.receive()
            i += 1
        }
    }
}

export function benchmark_create_goroutines_capture(mutable b: &testing::B) {
    b.report_allocs()
    {
        let mutable i = 0
        while i < b.n {
            const N = 4
            let mutable wg = sync::WaitGroup {}
            wg.add(N)
            {
                let mutable i_iter_0 = 0
                while i_iter_0 < N {
                    let mutable i = i_iter_0
                    concurrently { function() {
                        if i >= N {
                            b.logf("bad")
                        }
                        wg.done()
                    }() }
                    i_iter_0 += 1
                }
            }
            wg.wait()
            i += 1
        }
    }
}

// warmup_scheduler ensures the scheduler has at least targetThreadCount threads
// in its thread pool.
function warmup_scheduler(target_thread_count: integer) {
    let mutable wg = sync::WaitGroup {}
    let mutable count: int32 = 0
    {
        let mutable i = 0
        while i < target_thread_count {
            wg.add(1)
            concurrently { function() {
                atomic::add_int32(&count, 1)
                while atomic::load_int32(&count) < target_thread_count as int32 {
                }
                do_work(time::MILLISECOND)
                wg.done()
            }() }
            i += 1
        }
    }
    wg.wait()
}

function do_work(dur: time::Duration) {
    let start = time::now()
    while time::since(start) < dur {
    }
}

// benchmark_create_goroutines_single creates many tasks, all from a single
// producer (the main benchmark task).
// Compared to BenchmarkCreateGoroutines, this causes different behavior in the
// scheduler because Ms are much more likely to need to steal work from the
// main P rather than having work in the local run queue.
export function benchmark_create_goroutines_single(mutable b: &testing::B) {
    warmup_scheduler(runtime::gomaxprocs(0))
    b.reset_timer()
    let mutable wg = sync::WaitGroup {}
    wg.add(b.n)
    {
        let mutable i = 0
        while i < b.n {
            concurrently { function() {
                wg.done()
            }() }
            i += 1
        }
    }
    wg.wait()
}

export function benchmark_closure_call(b: &testing::B) {
    let mutable sum = 0
    let off1 = 1
    {
        let mutable i_iter_1 = 0
        while i_iter_1 < b.n {
            let mutable i = i_iter_1
            let off2 = 2
            function() {
                sum += i + off1 + off2
            }()
            i_iter_1 += 1
        }
    }
    _ = sum
}

function benchmark_wakeup_parallel(mutable b: &testing::B, spin: (time::Duration) -> unit) {
    if runtime::gomaxprocs(0) == 1 {
        b.skip("skipping: GOMAXPROCS=1")
    }
    let wake_delay = 5 * time::MICROSECOND
    for delay in (([time::Duration]) { 0, 1 * time::MICROSECOND, 2 * time::MICROSECOND, 5 * time::MICROSECOND, 10 * time::MICROSECOND, 20 * time::MICROSECOND, 50 * time::MICROSECOND, 100 * time::MICROSECOND }) {
        b.run(delay.string(), function(mutable b: &testing::B) {
            if b.n == 0 {
                return
            }
            let ping = Channel<struct {}>::new()
            let pong = Channel<struct {}>::new()
            let start = Channel<struct {}>::new()
            let done = Channel<struct {}>::new()
            concurrently { function() {
                start.receive()
                {
                    let mutable i = 0
                    while i < b.n {
                        spin(delay + wake_delay)
                        ping.send(struct {})
                        spin(delay)
                        pong.receive()
                        i += 1
                    }
                }
                done.send(struct {})
            }() }
            concurrently { function() {
                {
                    let mutable i = 0
                    while i < b.n {
                        spin(delay)
                        ping.receive()
                        spin(delay + wake_delay)
                        pong.send(struct {})
                        i += 1
                    }
                }
                done.send(struct {})
            }() }
            b.reset_timer()
            start.send(struct {})
            done.receive()
            done.receive()
        })
    }
}

export function benchmark_wakeup_parallel_spinning(b: &testing::B) {
    benchmark_wakeup_parallel(b, function(d: time::Duration) {
        let end = time::now().add(d)
        while time::now().before(end) {
        }
    })
}

// sys_nanosleep is defined by OS-specific files (such as runtime_linux_test.go)
// to sleep for the given duration. If nil, dependent tests are skipped.
// The implementation should invoke a blocking system call and not
// call time.Sleep, which would deschedule the task.
let mutable sys_nanosleep: (time::Duration) -> unit

export function benchmark_wakeup_parallel_syscall(mutable b: &testing::B) {
    if sys_nanosleep == nil {
        b.skipf("skipping on %v; sysNanosleep not defined", runtime::GOOS)
    }
    benchmark_wakeup_parallel(b, function(d: time::Duration) {
        sys_nanosleep(d)
    })
}

export type Matrix = [[float]]

export function benchmark_matmult(mutable b: &testing::B) {
    b.stop_timer()
    let n = (math::cbrt(b.n as float) as integer) + 1
    let a = make_matrix(n)
    let b_1 = make_matrix(n)
    let c = make_matrix(n)
    b.start_timer()
    matmult(nil, a, b_1, c, 0, n, 0, n, 0, n, 8)
}

function make_matrix(n: integer) -> Matrix {
    let mutable m = Matrix::with_length(n)
    {
        let mutable i = 0
        while i < n {
            m[i] = ([float])::with_length(n)
            {
                let mutable j = 0
                while j < n {
                    m[i][j] = (i * n + j) as float
                    j += 1
                }
            }
            i += 1
        }
    }
    return m
}

function matmult(done: Channel<struct {}>, a: Matrix, b: Matrix, mutable c: Matrix, i0: integer, i1: integer, j0: integer, j1: integer, k0: integer, k1: integer, threshold: integer) {
    let di = i1 - i0
    let dj = j1 - j0
    let dk = k1 - k0
    if di >= dj and di >= dk and di >= threshold {
        let mi = i0 + di / 2
        let done1 = Channel<struct {}>::new(1)
        concurrently { matmult(done1, a, b, c, i0, mi, j0, j1, k0, k1, threshold) }
        matmult(nil, a, b, c, mi, i1, j0, j1, k0, k1, threshold)
        done1.receive()
    } else if dj >= dk and dj >= threshold {
        let mj = j0 + dj / 2
        let done1 = Channel<struct {}>::new(1)
        concurrently { matmult(done1, a, b, c, i0, i1, j0, mj, k0, k1, threshold) }
        matmult(nil, a, b, c, i0, i1, mj, j1, k0, k1, threshold)
        done1.receive()
    } else if dk >= threshold {
        let mk = k0 + dk / 2
        matmult(nil, a, b, c, i0, i1, j0, j1, k0, mk, threshold)
        matmult(nil, a, b, c, i0, i1, j0, j1, mk, k1, threshold)
    } else {
        {
            let mutable i = i0
            while i < i1 {
                {
                    let mutable j = j0
                    while j < j1 {
                        {
                            let mutable k = k0
                            while k < k1 {
                                c[i][j] += a[i][k] * b[k][j]
                                k += 1
                            }
                        }
                        j += 1
                    }
                }
                i += 1
            }
        }
    }
    if done != nil {
        done.send(struct {})
    }
}

export function test_steal_order(t: &testing::T) {
    runtime::run_steal_order_test()
}

export function test_lock_os_thread_nesting(mutable t: &testing::T) {
    if runtime::GOARCH == "wasm" {
        t.skip("no threads on wasm yet")
    }
    concurrently { function() {
        let (mutable e, mutable i) = runtime::lock_os_counts()
        if e != 0 or i != 0 {
            t.errorf("want locked counts 0, 0; got %d, %d", e, i)
            return
        }
        runtime::lock_os_thread()
        runtime::lock_os_thread()
        runtime::unlock_os_thread()
        (e, i) = runtime::lock_os_counts()
        if e != 1 or i != 0 {
            t.errorf("want locked counts 1, 0; got %d, %d", e, i)
            return
        }
        runtime::unlock_os_thread()
        (e, i) = runtime::lock_os_counts()
        if e != 0 or i != 0 {
            t.errorf("want locked counts 0, 0; got %d, %d", e, i)
            return
        }
    }() }
}

export function test_lock_os_thread_exit(t: &testing::T) {
    test_lock_os_thread_exit_inner(t, "testprog")
}

function test_lock_os_thread_exit_inner(mutable t: &testing::T, prog: string) {
    let mutable output = run_test_prog(t, prog, "LockOSThreadMain", "GOMAXPROCS=1")
    let want = "OK\n"
    if output != want {
        t.errorf("want %q, got %q", want, output)
    }
    output = run_test_prog(t, prog, "LockOSThreadAlt")
    if output != want {
        t.errorf("want %q, got %q", want, output)
    }
}

export function test_lock_os_thread_avoids_state_propagation(mutable t: &testing::T) {
    let want = "OK\n"
    let skip = "unshare not permitted\n"
    let output = run_test_prog(t, "testprog", "LockOSThreadAvoidsStatePropagation", "GOMAXPROCS=1")
    if output == skip {
        t.skip("unshare syscall not permitted on this system")
    } else if output != want {
        t.errorf("want %q, got %q", want, output)
    }
}

export function test_lock_os_thread_template_thread_race(mutable t: &testing::T) {
    testenv::must_have_go_run(t)
    let (exe, err) = build_test_prog(t, "testprog")
    if err != nil {
        t.fatal(err)
    }
    let mutable iterations = 100
    if testing::short() {
        iterations = 5
    }
    {
        let mutable i = 0
        while i < iterations {
            let want = "OK\n"
            let output = run_built_test_prog(t, exe, "LockOSThreadTemplateThreadRace")
            if output != want {
                t.fatalf("run %d: want %q, got %q", i, want, output)
            }
            i += 1
        }
    }
}

export function test_lock_os_thread_vgetrandom(mutable t: &testing::T) {
    if runtime::GOOS != "linux" {
        t.skipf("vgetrandom only relevant on Linux")
    }
    let output = run_test_prog(t, "testprog", "LockOSThreadVgetrandom")
    let want = "OK\n"
    if output != want {
        t.errorf("want %q, got %q", want, output)
    }
}

// fake_syscall emulates a system call.
//x:nosplit
function fake_syscall(duration: time::Duration) {
    runtime::entersyscall()
    {
        let start = runtime::nanotime()
        while runtime::nanotime() - start < duration as int64 {
        }
    }
    runtime::exitsyscall()
}

// Check that a task will be preempted if it is calling short system calls.
function test_preemption_after_syscall_inner(mutable t: &testing::T, syscall_duration: time::Duration) {
    if runtime::GOARCH == "wasm" {
        t.skip("no preemption on wasm yet")
    }
    defer runtime::gomaxprocs(runtime::gomaxprocs(2))
    let mutable iterations = 10
    if testing::short() {
        iterations = 1
    }
    const MAX_DURATION = 5 * time::SECOND
    const NROUTINES = 8
    {
        let mutable i = 0
        while i < iterations {
            let c = Channel<boolean>::new(NROUTINES)
            let mutable stop = 0 as uint32
            let start = time::now()
            {
                let mutable g = 0
                while g < NROUTINES {
                    concurrently { function(stop: &uint32) {
                        c.send(true)
                        while atomic::load_uint32(stop) == 0 {
                            fake_syscall(syscall_duration)
                        }
                        c.send(true)
                    }(&stop) }
                    g += 1
                }
            }
            {
                let mutable g = 0
                while g < NROUTINES {
                    c.receive()
                    g += 1
                }
            }
            atomic::store_uint32(&stop, 1)
            {
                let mutable g = 0
                while g < NROUTINES {
                    c.receive()
                    g += 1
                }
            }
            let duration = time::since(start)
            if duration > MAX_DURATION {
                t.errorf("timeout exceeded: %v (%v)", duration, MAX_DURATION)
            }
            i += 1
        }
    }
}

export function test_preemption_after_syscall(mutable t: &testing::T) {
    if runtime::GOOS == "plan9" {
        testenv::skip_flaky(t, 41015)
    }
    for i in (([time::Duration]) { 10, 100, 1000 }) {
        let d = i * time::MICROSECOND
        t.run(fmt::sprint(d), function(t: &testing::T) {
            test_preemption_after_syscall_inner(t, d)
        })
    }
}

export function test_getg_thread_switch(t: &testing::T) {
    runtime::run_getg_thread_switch_test()
}

// test_netpoll_break tests that netpollBreak can break a netpoll.
// This test is not particularly safe since the call to netpoll
// will pick up any stray files that are ready, but it should work
// OK as long it is not run in parallel.
export function test_netpoll_break(mutable t: &testing::T) {
    if runtime::gomaxprocs(0) == 1 {
        t.skip("skipping: GOMAXPROCS=1")
    }
    runtime::netpoll_generic_init()
    let start = time::now()
    let c = Channel<boolean>::new(2)
    concurrently { function() {
        c.send(true)
        runtime::netpoll(10 * time::SECOND.nanoseconds())
        c.send(true)
    }() }
    c.receive()
    label 'loop:
    loop {
        runtime::usleep(100)
        runtime::netpoll_break()
        runtime::netpoll_break()
        wait race {
            c.receive() => {
                break 'loop
            }
            _ => {
            }
        }
    }
    {
        let dur = time::since(start)
        if dur > 5 * time::SECOND {
            t.errorf("netpollBreak did not interrupt netpoll: slept for: %v", dur)
        }
    }
}

// test_big_gomaxprocs tests that setting GOMAXPROCS to a large value
// doesn't cause a crash at startup. See issue 38474.
export function test_big_gomaxprocs(mutable t: &testing::T) {
    t.parallel()
    let output = run_test_prog(t, "testprog", "NonexistentTest", "GOMAXPROCS=1024")
    for errstr in (([string]) { "failed to create new OS thread", "cannot allocate memory" }) {
        if strings::contains(output, errstr) {
            t.skipf("failed to create 1024 threads")
        }
    }
    if not strings::contains(output, "unknown function: NonexistentTest") {
        t.errorf("output:\n%s\nwanted:\nunknown function: NonexistentTest", output)
    }
}

struct GoroutineState {
    export g: trace::GoID,
    export p: trace::ProcID,
    export m: trace::ThreadID,
}

function new_goroutine_state(g: trace::GoID) -> &GoroutineState {
    return &GoroutineState { g: g, p: trace::NO_PROC, m: trace::NO_THREAD }
}

// test_trace_stw verifies that tasks continue running on the same M and P
// after a STW.
export function test_trace_stw(mutable t: &testing::T) {
    if testing::short() {
        t.skip("skipping in -short mode")
    }
    if runtime::num_cpu() < 4 {
        t.skip("This test sets GOMAXPROCS=4 and wants to avoid thread descheduling as much as possible. Skip on machines with less than 4 CPUs")
    }
    const RUNS = 50
    let mutable errors: integer = 0
    for i in 0..<RUNS {
        let err = run_test_traces_stw(t, i, "TraceSTW", "stop-the-world (read mem stats)")
        if err != nil {
            t.logf("Run %d failed: %v", i, err)
            errors += 1
        }
    }
    let pct = (errors as float) / (RUNS as float)
    t.logf("Errors: %d/%d = %f%%", errors, RUNS, 100 * pct)
    if pct > 0.25 {
        t.errorf("Error rate too high")
    }
}

// test_trace_gcstw verifies that tasks continue running on the same M and P
// after a GC STW.
export function test_trace_gcstw(mutable t: &testing::T) {
    if testing::short() {
        t.skip("skipping in -short mode")
    }
    if runtime::num_cpu() < 8 {
        t.skip("This test sets GOMAXPROCS=8 and wants to avoid thread descheduling as much as possible. Skip on machines with less than 8 CPUs")
    }
    const RUNS = 50
    let mutable errors: integer = 0
    for i in 0..<RUNS {
        let err = run_test_traces_stw(t, i, "TraceGCSTW", "stop-the-world (GC sweep termination)")
        if err != nil {
            t.logf("Run %d failed: %v", i, err)
            errors += 1
        }
    }
    let pct = (errors as float) / (RUNS as float)
    t.logf("Errors: %d/%d = %f%%", errors, RUNS, 100 * pct)
    if pct > 0.25 {
        t.errorf("Error rate too high")
    }
}

function run_test_traces_stw(mutable t: &testing::T, run: integer, name: string, stw_type: string) -> (mutable err: Error) {
    t.logf("Run %d", run)
    let buf = run_test_prog(t, "testprog", name, "GORACE=atexit_sleep_ms=0") as [byte]
    defer function() {
        if err != nil or t.failed() {
            testtrace::dump(t, fmt::sprintf("Test%s-run%d", name, run), buf as [byte], false)
        }
    }()
    let (mutable br, _re_2_1) = trace::new_reader(bytes::new_reader(buf))
    err = _re_2_1
    if err != nil {
        t.fatalf("NewReader got err %v want nil", err)
    }
    let mutable target_goroutines: [&GoroutineState] = nil
    let find_goroutine = function(goid: trace::GoID) -> &GoroutineState {
        for gs in target_goroutines {
            if gs.g == goid {
                return gs
            }
        }
        return nil
    }
    let find_proc = function(pid: trace::ProcID) -> &GoroutineState {
        for gs in target_goroutines {
            if gs.p == pid {
                return gs
            }
        }
        return nil
    }
    let mutable start_log_seen: boolean = false
    let mutable stw_seen: boolean = false
    label 'find_start:
    loop {
        let (ev, err) = br.read_event()
        if err == io::eof {
            t.fatalf("Trace missing start log message")
        }
        if err != nil {
            t.fatalf("ReadEvent got err %v want nil", err)
        }
        t.logf("Event: %s", ev.string())
        when ev.kind() is {
            trace::EVENT_STATE_TRANSITION => {
                let st = ev.state_transition()
                if st.resource.kind != trace::RESOURCE_GOROUTINE {
                    continue
                }
                let goid = st.resource.goroutine()
                let (from, to) = st.goroutine()
                if from == trace::GO_NOT_EXIST {
                    for sf in st.stack.frames() {
                        if sf.func == "main.trace_stw_target" {
                            target_goroutines = target_goroutines.appending(new_goroutine_state(goid))
                            t.logf("Identified target goroutine id %d", goid)
                        }
                        break
                    }
                }
                if to == trace::GO_RUNNING {
                    let mutable gs = find_goroutine(goid)
                    if gs == nil {
                        continue
                    }
                    gs.p = ev.proc()
                    gs.m = ev.thread()
                    t.logf("G %d running on P %d M %d", gs.g, gs.p, gs.m)
                }
            }
            trace::EVENT_LOG => {
                let log = ev.log()
                if log.category != "TraceSTW" {
                    continue
                }
                if log.message != "start" {
                    t.fatalf("Log message got %s want start", log.message)
                }
                t.logf("Found start message")
                start_log_seen = true
            }
            trace::EVENT_RANGE_BEGIN => {
                if not start_log_seen {
                    continue
                }
                let r = ev.range()
                if r.name == stw_type {
                    t.logf("Found STW")
                    stw_seen = true
                    break 'find_start
                }
            }
        }
    }
    if not stw_seen {
        t.fatal("Can't find STW in the test trace")
    }
    t.log("Target goroutines:")
    for gs in target_goroutines {
        t.logf("%+v", gs)
    }
    if target_goroutines.length() != 2 {
        t.fatalf("len(targetGoroutines) got %d want 2", target_goroutines.length())
    }
    for gs in target_goroutines {
        if gs.p == trace::NO_PROC {
            t.fatalf("Goroutine %+v not running on a P", gs)
        }
        if gs.m == trace::NO_THREAD {
            t.fatalf("Goroutine %+v not running on an M", gs)
        }
    }
    let mutable p_running: [trace::ProcID] = nil
    let mutable g_running: [trace::GoID] = nil
    label 'find_end:
    loop {
        let (ev, err) = br.read_event()
        if err == io::eof {
            break
        }
        if err != nil {
            t.fatalf("ReadEvent got err %v want nil", err)
        }
        t.logf("Event: %s", ev.string())
        when ev.kind() is {
            trace::EVENT_STATE_TRANSITION => {
                let st = ev.state_transition()
                when st.resource.kind is {
                    trace::RESOURCE_PROC => {
                        let p = st.resource.proc()
                        let (_, to) = st.proc()
                        if to == trace::PROC_RUNNING {
                            let gs = find_proc(p)
                            if gs == nil {
                                continue
                            }
                            if slices::contains(p_running, p) {
                                continue
                            }
                            p_running = p_running.appending(p)
                            let m = ev.thread()
                            if m != gs.m {
                                t.logf("Proc %d running on M %d want M %d", p, m, gs.m)
                                return fmt::errorf("P did not remain on M")
                            }
                        }
                    }
                    trace::RESOURCE_GOROUTINE => {
                        let goid = st.resource.goroutine()
                        let (_, to) = st.goroutine()
                        if to == trace::GO_RUNNING {
                            let p = ev.proc()
                            let m = ev.thread()
                            let mutable gs = find_goroutine(goid)
                            if gs == nil {
                                gs = find_proc(p)
                                if gs == nil {
                                    continue
                                }
                                if slices::contains(g_running, gs.g) {
                                    continue
                                }
                                t.logf("Goroutine %d running on P %d M %d want this P to run G %d", goid, p, m, gs.g)
                                return fmt::errorf("P ran incorrect goroutine")
                            }
                            if not slices::contains(g_running, goid) {
                                g_running = g_running.appending(goid)
                            }
                            if p != gs.p or m != gs.m {
                                t.logf("Goroutine %d running on P %d M %d want P %d M %d", goid, p, m, gs.p, gs.m)
                            }
                        }
                    }
                }
            }
            trace::EVENT_LOG => {
                let log = ev.log()
                if log.category != "TraceSTW" {
                    continue
                }
                if log.message != "end" {
                    t.fatalf("Log message got %s want end", log.message)
                }
                t.logf("Found end message")
                break 'find_end
            }
        }
    }
    return nil
}

export function test_mexit_stw(mutable t: &testing::T) {
    let got = run_test_prog(t, "testprog", "mexitSTW")
    let want = "OK\n"
    if got != want {
        t.fatalf("expected %q, but got:\n%s", want, got)
    }
}
