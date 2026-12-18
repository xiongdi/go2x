// Copyright 2011 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/runtime/gc_test.x
module runtime_test

import fmt
import internal.asan
import internal.msan
import internal.race
import internal.testenv
import math.bits
import math.rand
import os
import reflect
import runtime
import runtime.debug
import slices
import strings
import sync
import sync.atomic
import testing
import time
import unsafe
import weak

export function test_gc_sys(mutable t: &testing::T) {
    t.skip("skipping known-flaky test; golang.org/issue/37331")
    if os::getenv("GOGC") == "off" {
        t.skip("skipping test; GOGC=off in environment")
    }
    let got = run_test_prog(t, "testprog", "GCSys")
    let want = "OK\n"
    if got != want {
        t.fatalf("expected %q, but got %q", want, got)
    }
}

export function test_gc_deep_nesting(mutable t: &testing::T) {
    newtype T = [[[[[[[[[[&integer; 2]; 2]; 2]; 2]; 2]; 2]; 2]; 2]; 2]; 2]
    let mutable a = &T::zero()
    t.logf("%p", a)
    a[0][0][0][0][0][0][0][0][0][0] = &integer::zero()
    *a[0][0][0][0][0][0][0][0][0][0] = 13
    runtime::gc()
    if *a[0][0][0][0][0][0][0][0][0][0] != 13 {
        t.fail()
    }
}

export function test_gc_map_indirection(t: &testing::T) {
    defer debug::set_gc_percent(debug::set_gc_percent(1))
    runtime::gc()
    struct T {
        a: [integer; 256],
    }
    let mutable m = ({T: T})::new()
    {
        let mutable i = 0
        while i < 2000 {
            let mutable a = T {}
            a.a[0] = i
            m[a] = T {}
            i += 1
        }
    }
}

export function test_gc_array_slice(mutable t: &testing::T) {
    struct X {
        buf: [byte; 1],
        nextbuf: [byte],
        next: &X,
    }
    let mutable head: &X = nil
    {
        let mutable i = 0
        while i < 10 {
            let mutable p = &X {}
            p.buf[0] = 42
            p.next = head
            if head != nil {
                p.nextbuf = head.buf[..]
            }
            head = p
            runtime::gc()
            i += 1
        }
    }
    {
        let mutable p = head
        while p != nil {
            if p.buf[0] != 42 {
                t.fatal("corrupted heap")
            }
            p = p.next
        }
    }
}

export function test_gc_rescan(mutable t: &testing::T) {
    struct X {
        c: Channel<Error>,
        nextx: &X,
    }
    struct Y {
        export x: X,
        nexty: &Y,
        p: &integer,
    }
    let mutable head: &Y = nil
    {
        let mutable i = 0
        while i < 10 {
            let mutable p = &Y {}
            p.x.c = Channel<Error>::new()
            if head != nil {
                p.x.nextx = &head.x
            }
            p.nexty = head
            p.p = &integer::zero()
            *p.p = 42
            head = p
            runtime::gc()
            i += 1
        }
    }
    {
        let mutable p = head
        while p != nil {
            if *p.p != 42 {
                t.fatal("corrupted heap")
            }
            p = p.nexty
        }
    }
}

export function test_gc_last_time(mutable t: &testing::T) {
    let ms = &runtime::MemStats {}
    let t0 = time::now().unix_nano()
    runtime::gc()
    let t1 = time::now().unix_nano()
    runtime::read_mem_stats(ms)
    let last = ms.last_gc as int64
    if t0 > last or last > t1 {
        t.fatalf("bad last GC time: got %v, want [%v, %v]", last, t0, t1)
    }
    let pause = ms.pause_ns[(ms.num_gc + 255) % 256]
    if pause == 0 {
        t.logf("last GC pause was 0")
    } else if pause > 10e9 {
        t.logf("bad last GC pause: got %v, want [0, 10e9]", pause)
    }
}

let mutable huge_sink: any

export function test_huge_gc_info(t: &testing::T) {
    if huge_sink != nil {
        // 400MB on 32 bots, 4TB on 64-bits.
        const N = (400 << 20) + ((unsafe::sizeof(0 as uintptr) - 4) << 40)
        huge_sink = &([&byte; N])::zero()
        huge_sink = &([uintptr; N])::zero()
        huge_sink = &struct { x: float, y: [&byte; N], z: [string] } {}
        huge_sink = &struct { x: float, y: [uintptr; N], z: [string] } {}
    }
}

export function test_periodic_gc(mutable t: &testing::T) {
    if runtime::GOARCH == "wasm" {
        t.skip("no sysmon on wasm yet")
    }
    runtime::gc()
    let mutable ms1 = runtime::MemStats {}
    let mutable ms2 = runtime::MemStats {}
    runtime::read_mem_stats(&ms1)
    let orig = *runtime::force_gc_period
    *runtime::force_gc_period = 0
    let mutable num_g_cs: uint32 = 0
    const WANT = 2
    {
        let mutable i = 0
        while i < 200 and num_g_cs < WANT {
            time::sleep(5 * time::MILLISECOND)
            runtime::read_mem_stats(&ms2)
            num_g_cs = ms2.num_gc - ms1.num_gc
            i += 1
        }
    }
    *runtime::force_gc_period = orig
    if num_g_cs < WANT {
        t.fatalf("no periodic GC: got %v GCs, want >= 2", num_g_cs)
    }
}

export function test_gc_zombie_reporting(mutable t: &testing::T) {
    if asan::ENABLED or msan::ENABLED or race::ENABLED {
        t.skip("skipped test: checkptr mode catches the issue before getting to zombie reporting")
    }
    let got = run_test_prog(t, "testprog", "GCZombie", "GODEBUG=invalidptr=0")
    let want = "found pointer to free object"
    if not strings::contains(got, want) {
        t.fatalf("expected %q in output, but got %q", want, got)
    }
}

export function test_gc_test_move_stack_on_next_call(mutable t: &testing::T) {
    if asan::ENABLED {
        t.skip("extra allocations with -asan causes this to fail; see #70079")
    }
    t.parallel()
    let mutable on_stack: integer = 0
    {
        let mutable retry = 0
        while retry < 5 {
            runtime::gc_test_move_stack_on_next_call()
            if move_stack_check(t, &on_stack, (&on_stack) as unsafe::Pointer as uintptr) {
                return
            }
            retry += 1
        }
    }
    t.fatal("stack did not move")
}

// This must not be inlined because the point is to force a stack
// growth check and move the stack.
//x:noinline
function move_stack_check(mutable t: &testing::T, new: &integer, old: uintptr) -> boolean {
    let new2 = new as unsafe::Pointer as uintptr
    t.logf("old stack pointer %x, new stack pointer %x", old, new2)
    if new2 == old {
        {
            let cls = runtime::gc_test_pointer_class(new as unsafe::Pointer)
            if cls != "stack" {
                t.fatalf("test bug: new (%#x) should be a stack pointer, not %s", new2, cls)
            }
        }
        return false
    }
    return true
}

export function test_gc_test_move_stack_repeatedly(t: &testing::T) {
    {
        let mutable i = 0
        while i < 100 {
            runtime::gc_test_move_stack_on_next_call()
            move_stack1(false)
            i += 1
        }
    }
}

//x:noinline
function move_stack1(x: boolean) {
    if x {
        println("x")
    }
}

export function test_gc_test_is_reachable(mutable t: &testing::T) {
    let mutable all: [unsafe::Pointer] = nil
    let mutable half: [unsafe::Pointer] = nil
    let mutable want: uint64 = 0
    {
        let mutable i = 0
        while i < 16 {
            let p = (&(&integer)::zero()) as unsafe::Pointer
            all = all.appending(p)
            if i % 2 == 0 {
                half = half.appending(p)
                want |= 1 << i
            }
            i += 1
        }
    }
    let got = runtime::gc_test_is_reachable(all...)
    if got & want != want {
        t.fatalf("live object not in reachable set; want %b, got %b", want, got)
    }
    if bits::ones_count64(got & ~want) > 1 {
        t.fatalf("dead object in reachable set; want %b, got %b", want, got)
    }
    runtime::keep_alive(half)
}

let mutable pointer_class_bss: &integer

let mutable pointer_class_data = 42

export function test_gc_test_pointer_class(mutable t: &testing::T) {
    if asan::ENABLED {
        t.skip("extra allocations cause this test to fail; see #70079")
    }
    t.parallel()
    let check = function(p: unsafe::Pointer, want: string) {
        t.helper()
        let got = runtime::gc_test_pointer_class(p)
        if got != want {
            t.errorf("for %#x, want class %s, got %s", p as uintptr, want, got)
        }
    }
    let mutable on_stack: integer = 0
    let mutable not_on_stack: integer = 0
    check((&on_stack) as unsafe::Pointer, "stack")
    check(runtime::escape(&not_on_stack) as unsafe::Pointer, "heap")
    check((&pointer_class_bss) as unsafe::Pointer, "bss")
    check((&pointer_class_data) as unsafe::Pointer, "data")
    check(nil, "other")
}

export function benchmark_allocation(b: &testing::B) {
    struct T {
        x: &byte,
        y: &byte,
    }
    let ngo = runtime::gomaxprocs(0)
    let work = Channel<boolean>::new(b.n + ngo)
    let result = Channel<&T>::new()
    {
        let mutable i = 0
        while i < b.n {
            work.send(true)
            i += 1
        }
    }
    {
        let mutable i = 0
        while i < ngo {
            work.send(false)
            i += 1
        }
    }
    {
        let mutable i = 0
        while i < ngo {
            concurrently { function() {
                let mutable x: &T = nil
                while work.receive() {
                    {
                        let mutable i = 0
                        while i < 1000 {
                            x = &T {}
                            i += 1
                        }
                    }
                }
                result.send(x)
            }() }
            i += 1
        }
    }
    {
        let mutable i = 0
        while i < ngo {
            result.receive()
            i += 1
        }
    }
}

export function test_print_gc(mutable t: &testing::T) {
    if testing::short() {
        t.skip("Skipping in short mode")
    }
    defer runtime::gomaxprocs(runtime::gomaxprocs(2))
    let done = Channel<boolean>::new()
    concurrently { function() {
        loop {
            wait race {
                done.receive() => {
                    return
                }
                _ => {
                    runtime::gc()
                }
            }
        }
    }() }
    {
        let mutable i = 0
        while i < 1e4 {
            function() {
                defer print("")
            }()
            i += 1
        }
    }
    done.close()
}

function test_type_switch(x: any) -> Error {
    when x is type {
        nil => {
        }
        Error as y => {
            return y
        }
    }
    return nil
}

function test_assert(x: any) -> Error {
    {
        let (y, ok) = try_as<Error>(x)
        if ok {
            return y
        }
    }
    return nil
}

function test_assert_var(x: any) -> Error {
    let (y, ok) = try_as<Error>(x)
    if ok {
        return y
    }
    return nil
}

let mutable a: boolean

//x:noinline
function test_iface_equal(x: any) {
    if x == "abc" {
        a = true
    }
}

export function test_page_accounting(mutable t: &testing::T) {
    // Grow the heap in small increments. This used to drop the
    // pages-in-use count below zero because of a rounding
    // mismatch (golang.org/issue/15022).
    const BLOCK_SIZE = 64 << 10
    let mutable blocks = ([&[byte; BLOCK_SIZE]])::with_length((64 << 20) / BLOCK_SIZE)
    for i in 0..<blocks.length() {
        blocks[i] = &([byte; BLOCK_SIZE])::zero()
    }
    let (pages_in_use, counted) = runtime::count_pages_in_use()
    if pages_in_use != counted {
        t.fatalf("mheap_.pagesInUse is %d, but direct count is %d", pages_in_use, counted)
    }
}

function init() {
    *runtime::double_check_read_mem_stats = true
}

export function test_read_mem_stats(mutable t: &testing::T) {
    let (base, slow) = runtime::read_mem_stats_slow()
    if base != slow {
        log_diff(t, "MemStats", reflect::value_of(base), reflect::value_of(slow))
        t.fatal("memstats mismatch")
    }
}

function log_diff(mutable t: &testing::T, prefix: string, got: reflect::Value, want: reflect::Value) {
    let typ = got.type()
    when typ.kind() is {
        reflect::ARRAY, reflect::SLICE => {
            if got.len() != want.len() {
                t.logf("len(%s): got %v, want %v", prefix, got, want)
                return
            }
            {
                let mutable i = 0
                while i < got.len() {
                    log_diff(t, fmt::sprintf("%s[%d]", prefix, i), got.index(i), want.index(i))
                    i += 1
                }
            }
        }
        reflect::STRUCT => {
            {
                let mutable i = 0
                while i < typ.num_field() {
                    let gf = got.field(i)
                    let wf = want.field(i)
                    log_diff(t, prefix + "." + typ.field(i).name, gf, wf)
                    i += 1
                }
            }
        }
        reflect::MAP => {
            t.fatal("not implemented: logDiff for map")
        }
        _ => {
            if got.interface() != want.interface() {
                t.logf("%s: got %v, want %v", prefix, got, want)
            }
        }
    }
}

export function benchmark_read_mem_stats(mutable b: &testing::B) {
    let mutable ms = runtime::MemStats {}
    const HEAP_SIZE = 100 << 20
    let mutable x = ([&[byte; 1024]])::with_length(HEAP_SIZE / 1024)
    for i in 0..<x.length() {
        x[i] = &([byte; 1024])::zero()
    }
    b.reset_timer()
    {
        let mutable i = 0
        while i < b.n {
            runtime::read_mem_stats(&ms)
            i += 1
        }
    }
    runtime::keep_alive(x)
}

function apply_gc_load(mutable b: &testing::B) -> () -> unit {
    let max_procs = runtime::gomaxprocs(-1)
    if max_procs == 1 {
        b.skip("This benchmark can only be run with GOMAXPROCS > 1")
    }
    // Code to build a big tree with lots of pointers.
    struct Node {
        children: [&Node; 16],
    }
    let mutable build_tree: (integer) -> &Node = nil
    build_tree = function(depth: integer) -> &Node {
        let mutable tree = &Node {}
        if depth != 0 {
            for i in 0..<tree.children.length() {
                tree.children[i] = build_tree(depth - 1)
            }
        }
        return tree
    }
    let done = Channel<struct {}>::new()
    let mutable wg = sync::WaitGroup {}
    {
        let mutable i = 0
        while i < max_procs - 1 {
            wg.add(1)
            concurrently { function() {
                defer wg.done()
                let mutable hold: &Node = nil
                label loop_:
                loop {
                    hold = build_tree(5)
                    wait race {
                        done.receive() => {
                            break loop_
                        }
                        _ => {
                        }
                    }
                }
                runtime::keep_alive(hold)
            }() }
            i += 1
        }
    }
    return function() {
        done.close()
        wg.wait()
    }
}

export function benchmark_read_mem_stats_latency(mutable b: &testing::B) {
    let stop = apply_gc_load(b)
    let mutable latencies = ([time::Duration])::with_capacity(1024)
    b.reset_timer()
    let mutable ms = runtime::MemStats {}
    {
        let mutable i = 0
        while i < b.n {
            time::sleep(100 * time::MILLISECOND)
            let start = time::now()
            runtime::read_mem_stats(&ms)
            latencies = latencies.appending(time::since(start))
            i += 1
        }
    }
    b.stop_timer()
    stop()
    b.report_metric(0, "ns/op")
    b.report_metric(0, "B/op")
    b.report_metric(0, "allocs/op")
    slices::sort(latencies)
    b.report_metric(latencies[latencies.length() * 50 / 100] as float, "p50-ns")
    b.report_metric(latencies[latencies.length() * 90 / 100] as float, "p90-ns")
    b.report_metric(latencies[latencies.length() * 99 / 100] as float, "p99-ns")
}

export function test_user_forced_gc(mutable t: &testing::T) {
    defer debug::set_gc_percent(debug::set_gc_percent(-1))
    let mutable ms1 = runtime::MemStats {}
    let mutable ms2 = runtime::MemStats {}
    runtime::read_mem_stats(&ms1)
    runtime::gc()
    runtime::read_mem_stats(&ms2)
    if ms1.num_gc == ms2.num_gc {
        t.fatalf("runtime.GC() did not trigger GC")
    }
    if ms1.num_forced_gc == ms2.num_forced_gc {
        t.fatalf("runtime.GC() was not accounted in NumForcedGC")
    }
}

function write_barrier_benchmark(mutable b: &testing::B, f: () -> unit) {
    runtime::gc()
    let mutable ms = runtime::MemStats {}
    runtime::read_mem_stats(&ms)
    let mutable stop: uint32 = 0
    let done = Channel<boolean>::new()
    concurrently { function() {
        while atomic::load_uint32(&stop) == 0 {
            runtime::gc()
        }
        done.close()
    }() }
    defer function() {
        atomic::store_uint32(&stop, 1)
        done.receive()
    }()
    b.reset_timer()
    f()
    b.stop_timer()
}

export function benchmark_write_barrier(mutable b: &testing::B) {
    if runtime::gomaxprocs(-1) < 2 {
        b.skip("need GOMAXPROCS >= 2")
    }
    // Construct a large tree both so the GC runs for a while and
    // so we have a data structure to manipulate the pointers of.
    struct Node {
        l: &Node,
        r: &Node,
    }
    let mutable wb_roots: [&Node] = nil
    let mutable mk_tree: (integer) -> &Node = nil
    mk_tree = function(level: integer) -> &Node {
        if level == 0 {
            return nil
        }
        let n = &Node { l: mk_tree(level - 1), r: mk_tree(level - 1) }
        if level == 10 {
            wb_roots = wb_roots.appending(n)
        }
        return n
    }
    const DEPTH = 22
    let root = mk_tree(22)
    write_barrier_benchmark(b, function() {
        let mutable stack: [&Node; DEPTH] = ([&Node; 22])::zero()
        let mutable tos = -1
        {
            let mutable i = 0
            while i < b.n {
                if tos == -1 {
                    stack[0] = root
                    tos = 0
                }
                let mutable n = stack[tos]
                if n.l == nil {
                    tos -= 1
                } else {
                    (n.l, n.r) = (n.r, n.l)
                    stack[tos] = n.l
                    stack[tos + 1] = n.r
                    tos += 1
                }
                if i % (1 << 12) == 0 {
                    runtime::gosched()
                }
                i += 2
            }
        }
    })
    runtime::keep_alive(wb_roots)
}

export function benchmark_bulk_write_barrier(mutable b: &testing::B) {
    if runtime::gomaxprocs(-1) < 2 {
        b.skip("need GOMAXPROCS >= 2")
    }
    // Construct a large set of objects we can copy around.
    const HEAP_SIZE = 64 << 20
    newtype Obj = [&byte; 16]
    let mutable ptrs = ([&Obj])::with_length(HEAP_SIZE / unsafe::sizeof(Obj::zero()))
    for i in 0..<ptrs.length() {
        ptrs[i] = &Obj::zero()
    }
    write_barrier_benchmark(b, function() {
        const BLOCK_SIZE = 1024
        let mutable pos: integer = 0
        {
            let mutable i = 0
            while i < b.n {
                let mutable block = ptrs[pos..<pos + BLOCK_SIZE]
                let first = block[0]
                block.copy_from(block[1..])
                block[BLOCK_SIZE - 1] = first
                pos += BLOCK_SIZE
                if pos + BLOCK_SIZE > ptrs.length() {
                    pos = 0
                }
                runtime::gosched()
                i += BLOCK_SIZE
            }
        }
    })
    runtime::keep_alive(ptrs)
}

export function benchmark_scan_stack_no_locals(mutable b: &testing::B) {
    let mutable ready = sync::WaitGroup {}
    let teardown = Channel<boolean>::new()
    {
        let mutable j = 0
        while j < 10 {
            ready.add(1)
            concurrently { function() {
                let mutable x = 100000
                countpwg(&x, &ready, teardown)
            }() }
            j += 1
        }
    }
    ready.wait()
    b.reset_timer()
    {
        let mutable i = 0
        while i < b.n {
            b.start_timer()
            runtime::gc()
            runtime::gc()
            b.stop_timer()
            i += 1
        }
    }
    teardown.close()
}

export function benchmark_m_span_count_alloc(mutable b: &testing::B) {
    let s = runtime::alloc_m_span()
    defer runtime::free_m_span(s)
    for n in (([integer]) { 8, 16, 32, 64, 128 }) {
        b.run(fmt::sprintf("bits=%d", n * 8), function(mutable b: &testing::B) {
            let bits = ([byte])::with_length(n)
            rand::read(bits)
            b.reset_timer()
            {
                let mutable i = 0
                while i < b.n {
                    runtime::m_span_count_alloc(s, bits)
                    i += 1
                }
            }
        })
    }
}

function countpwg(mutable n: &integer, mutable ready: &sync::WaitGroup, teardown: Channel<boolean>) {
    if *n == 0 {
        ready.done()
        teardown.receive()
        return
    }
    *n -= 1
    countpwg(n, ready, teardown)
}

export function test_memory_limit(mutable t: &testing::T) {
    if testing::short() {
        t.skip("stress test that takes time to run")
    }
    if runtime::num_cpu() < 4 {
        t.skip("want at least 4 CPUs for this test")
    }
    let got = run_test_prog(t, "testprog", "GCMemoryLimit")
    let want = "OK\n"
    if got != want {
        t.fatalf("expected %q, but got %q", want, got)
    }
}

export function test_memory_limit_no_gc_percent(mutable t: &testing::T) {
    if testing::short() {
        t.skip("stress test that takes time to run")
    }
    if runtime::num_cpu() < 4 {
        t.skip("want at least 4 CPUs for this test")
    }
    let got = run_test_prog(t, "testprog", "GCMemoryLimitNoGCPercent")
    let want = "OK\n"
    if got != want {
        t.fatalf("expected %q, but got %q", want, got)
    }
}

export function test_my_generic_func(t: &testing::T) {
    runtime::my_generic_func<integer>()
}

export function test_weak_to_strong_mark_termination(mutable t: &testing::T) {
    testenv::must_have_parallelism(t)
    struct T {
        a: &integer,
        b: integer,
    }
    defer runtime::gomaxprocs(runtime::gomaxprocs(2))
    defer debug::set_gc_percent(debug::set_gc_percent(-1))
    let mutable w = ([weak::Pointer<T>])::with_length(2048)
    runtime::gc()
    for i in 0..<w.length() {
        let mutable x = &T {}
        x.a = &integer::zero()
        w[i] = weak::make(x)
    }
    runtime::gc_mark_done_reset_restart_flag()
    runtime::set_spin_in_gc_mark_done(true)
    let done = Channel<struct {}>::new()
    concurrently { function() {
        runtime::gc()
        done.send(struct {})
    }() }
    concurrently { function() {
        runtime::usleep(100000)
        runtime::set_spin_in_gc_mark_done(false)
    }() }
    time::sleep(10 * time::MILLISECOND)
    let mutable wg = sync::WaitGroup {}
    for wp in w {
        wg.add(1)
        concurrently { function() {
            defer wg.done()
            wp.value()
        }() }
    }
    done.receive()
    wg.wait()
    if runtime::gc_mark_done_restarted() {
        t.errorf("gcMarkDone restarted")
    }
}

export function test_detect_finalizer_and_cleanup_leaks(mutable t: &testing::T) {
    let got = run_test_prog(t, "testprog", "DetectFinalizerAndCleanupLeaks", "GODEBUG=checkfinalizers=1")
    let sp = strings::split_n(got, "detected possible issues with cleanups and/or finalizers", 2)
    if sp.length() != 2 {
        t.fatalf("expected the runtime to throw, got:\n%s", got)
    }
    if strings::count(sp[0], "is reachable from") != 2 {
        t.fatalf("expected exactly two leaked cleanups and/or finalizers, got:\n%s", got)
    }
    let mutable want_symbolized_locations = 2
    if not race::ENABLED and not asan::ENABLED {
        if strings::count(sp[0], "is in a tiny block") != 1 {
            t.fatalf("expected exactly one report for allocation in a tiny block, got:\n%s", got)
        }
        want_symbolized_locations += 1
    }
    if strings::count(sp[0], "main.detect_finalizer_and_cleanup_leaks()") != want_symbolized_locations {
        t.fatalf("expected %d symbolized locations, got:\n%s", want_symbolized_locations, got)
    }
}
