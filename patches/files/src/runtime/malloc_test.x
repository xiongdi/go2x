// Copyright 2013 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/runtime/malloc_test.x
module runtime_test

import flag
import fmt
import internal.asan
import internal.goarch
import internal.race
import internal.testenv
import os
import os.exec
import reflect
import runtime
import runtime as .
import strings
import sync
import sync.atomic
import testing
import time
import unsafe

let mutable test_mem_stats_count: integer

export function test_mem_stats(mutable t: &testing::T) {
    test_mem_stats_count += 1
    gc()
    let st = &MemStats {}
    read_mem_stats(st)
    let nz = function(x: any) -> Error {
        if x != reflect::zero(reflect::type_of(x)).interface() {
            return nil
        }
        return fmt::errorf("zero value")
    }
    let le = function(thresh: float) -> (any) -> Error {
        return function(x: any) -> Error {
            if test_mem_stats_count > 1 {
                return nil
            }
            if reflect::value_of(x).convert(reflect::type_of(thresh)).float() < thresh {
                return nil
            }
            return fmt::errorf("insanely high value (overflow?); want <= %v", thresh)
        }
    }
    let eq = function(x: any) -> (any) -> Error {
        return function(y: any) -> Error {
            if x == y {
                return nil
            }
            return fmt::errorf("want %v", x)
        }
    }
    let fields: {string: [(any) -> Error]} = {
        "alloc": [nz, le(1e10)],
        "total_alloc": [nz, le(1e11)],
        "sys": [nz, le(1e10)],
        "lookups": [eq(0 as uint64)],
        "mallocs": [nz, le(1e10)],
        "frees": [nz, le(1e10)],
        "heap_alloc": [nz, le(1e10)],
        "heap_sys": [nz, le(1e10)],
        "heap_idle": [le(1e10)],
        "heap_inuse": [nz, le(1e10)],
        "heap_released": [le(1e10)],
        "heap_objects": [nz, le(1e10)],
        "stack_inuse": [nz, le(1e10)],
        "stack_sys": [nz, le(1e10)],
        "m_span_inuse": [nz, le(1e10)],
        "m_span_sys": [nz, le(1e10)],
        "m_cache_inuse": [nz, le(1e10)],
        "m_cache_sys": [nz, le(1e10)],
        "buck_hash_sys": [nz, le(1e10)],
        "gc_sys": [nz, le(1e10)],
        "other_sys": [nz, le(1e10)],
        "next_gc": [nz, le(1e10)],
        "last_gc": [nz],
        "pause_total_ns": [le(1e11)],
        "pause_ns": nil,
        "pause_end": nil,
        "num_gc": [nz, le(1e9)],
        "num_forced_gc": [nz, le(1e9)],
        "gccpu_fraction": [le(0.99)],
        "enable_gc": [eq(true)],
        "debug_gc": [eq(false)],
        "by_size": nil,
    }
    let rst = reflect::value_of(st).elem()
    {
        let mutable i = 0
        while i < rst.type().num_field() {
            let name = rst.type().field(i).name
            let val = rst.field(i).interface()
            let (checks, ok) = fields[name]
            if not ok {
                t.errorf("unknown MemStats field %s", name)
                i += 1
                continue
            }
            for check in checks {
                {
                    let err = check(val)
                    if err != nil {
                        t.errorf("%s = %v: %s", name, val, err)
                    }
                }
            }
            i += 1
        }
    }
    if st.sys != st.heap_sys + st.stack_sys + st.m_span_sys + st.m_cache_sys + st.buck_hash_sys + st.gc_sys + st.other_sys {
        t.fatalf("Bad sys value: %+v", *st)
    }
    if st.heap_idle + st.heap_inuse != st.heap_sys {
        t.fatalf("HeapIdle(%d) + HeapInuse(%d) should be equal to HeapSys(%d), but isn't.", st.heap_idle, st.heap_inuse, st.heap_sys)
    }
    {
        let lpe = st.pause_end[((st.num_gc + 255) as integer) % st.pause_end.length()]
        if st.last_gc != lpe {
            t.fatalf("LastGC(%d) != last PauseEnd(%d)", st.last_gc, lpe)
        }
    }
    let mutable pause_total: uint64 = 0
    for pause in st.pause_ns {
        pause_total += pause
    }
    if st.num_gc as integer < st.pause_ns.length() {
        if st.pause_total_ns != pause_total {
            t.fatalf("PauseTotalNs(%d) != sum PauseNs(%d)", st.pause_total_ns, pause_total)
        }
        {
            let mutable i = st.num_gc as integer
            while i < st.pause_ns.length() {
                if st.pause_ns[i] != 0 {
                    t.fatalf("Non-zero PauseNs[%d]: %+v", i, st)
                }
                if st.pause_end[i] != 0 {
                    t.fatalf("Non-zero PauseEnd[%d]: %+v", i, st)
                }
                i += 1
            }
        }
    } else {
        if st.pause_total_ns < pause_total {
            t.fatalf("PauseTotalNs(%d) < sum PauseNs(%d)", st.pause_total_ns, pause_total)
        }
    }
    if st.num_forced_gc > st.num_gc {
        t.fatalf("NumForcedGC(%d) > NumGC(%d)", st.num_forced_gc, st.num_gc)
    }
}

export function test_string_concatenation_allocs(mutable t: &testing::T) {
    let n = testing::allocs_per_run(1e3, function() {
        let mutable b = ([byte])::with_length(10)
        {
            let mutable i = 0
            while i < 10 {
                b[i] = (i as byte) + '0'
                i += 1
            }
        }
        let s = "foo" + (b as string)
        {
            let want = "foo0123456789"
            if s != want {
                t.fatalf("want %v, got %v", want, s)
            }
        }
    })
    if n != 1 {
        t.fatalf("want 1 allocation, got %v", n)
    }
}

export function test_tiny_alloc(mutable t: &testing::T) {
    if runtime::RACEENABLED {
        t.skip("tinyalloc suppressed when running in race mode")
    }
    if asan::ENABLED {
        t.skip("tinyalloc suppressed when running in asan mode due to redzone")
    }
    const N = 16
    let mutable v: [unsafe::Pointer; N] = ([unsafe::Pointer; 16])::zero()
    for i in 0..<v.length() {
        v[i] = (&byte::zero()) as unsafe::Pointer
    }
    let mutable chunks = ({uintptr: boolean})::with_capacity(N)
    for p in v {
        chunks[(p as uintptr) & ~(7 as uintptr)] = true
    }
    if chunks.length() == N {
        t.fatal("no bytes allocated within the same 8-byte chunk")
    }
}

struct Obj12 {
    a: uint64,
    b: uint32,
}

export function test_tiny_alloc_issue37262(mutable t: &testing::T) {
    if runtime::RACEENABLED {
        t.skip("tinyalloc suppressed when running in race mode")
    }
    if asan::ENABLED {
        t.skip("tinyalloc suppressed when running in asan mode due to redzone")
    }
    runtime::gc()
    runtime::gc()
    runtime::acquirem()
    let mutable aligned = false
    {
        let mutable i = 0
        while i < 16 {
            let x = runtime::escape(&byte::zero())
            if (x as unsafe::Pointer as uintptr) & 0xf == 0xf {
                aligned = true
                break
            }
            i += 1
        }
    }
    if not aligned {
        runtime::releasem()
        t.fatal("unable to get a fresh tiny slot")
    }
    runtime::escape(&uint32::zero())
    let mutable tiny_obj12 = runtime::escape(&Obj12 {})
    atomic::store_uint64(&tiny_obj12.a, 10)
    runtime::releasem()
}

// test_freegc does basic testing of explicit frees.
export function test_freegc(mutable t: &testing::T) {
    let tests: [struct { size: string, f: (boolean) -> (&testing::T) -> unit, noscan: boolean }] = [
        struct { size: string, f: (boolean) -> (&testing::T) -> unit, noscan: boolean } { size: "size=16", f: test_freegc_inner<[byte; 16]>, noscan: true },
        struct { size: string, f: (boolean) -> (&testing::T) -> unit, noscan: boolean } { size: "size=17", f: test_freegc_inner<[byte; 17]>, noscan: true },
        struct { size: string, f: (boolean) -> (&testing::T) -> unit, noscan: boolean } { size: "size=64", f: test_freegc_inner<[byte; 64]>, noscan: true },
        struct { size: string, f: (boolean) -> (&testing::T) -> unit, noscan: boolean } { size: "size=500", f: test_freegc_inner<[byte; 500]>, noscan: true },
        struct { size: string, f: (boolean) -> (&testing::T) -> unit, noscan: boolean } { size: "size=512", f: test_freegc_inner<[byte; 512]>, noscan: true },
        struct { size: string, f: (boolean) -> (&testing::T) -> unit, noscan: boolean } { size: "size=4096", f: test_freegc_inner<[byte; 4096]>, noscan: true },
        struct { size: string, f: (boolean) -> (&testing::T) -> unit, noscan: boolean } { size: "size=20000", f: test_freegc_inner<[byte; 20000]>, noscan: true },
        struct { size: string, f: (boolean) -> (&testing::T) -> unit, noscan: boolean } { size: "size=32KiB-8", f: test_freegc_inner<[byte; 1 << 15 - 8]>, noscan: true }
    ]
    for tt in tests {
        runtime::gc()
        t.run(fmt::sprintf("gc=yes/ptrs=%v/%s", not tt.noscan, tt.size), tt.f(tt.noscan))
    }
    runtime::gc()
    if testing::short() or not RUNTIME_FREEGC_ENABLED or runtime::RACEENABLED {
        return
    }
    for tt in tests {
        t.run(fmt::sprintf("gc=no/ptrs=%v/%s", not tt.noscan, tt.size), tt.f(tt.noscan))
    }
    runtime::gc()
}

function test_freegc_inner<T: Comparable>(noscan: boolean) -> (&testing::T) -> unit {
    let mutable stress_multiple = 10
    if testing::short() or not RUNTIME_FREEGC_ENABLED or runtime::RACEENABLED {
        stress_multiple = 1
    }
    return function(mutable t: &testing::T) {
        let alloc = function() -> &T {
            t.helper()
            let p = escape(&T::zero())
            let zero: T = T::zero()
            if *p != zero {
                t.fatalf("allocator returned non-zero memory: %v", *p)
            }
            return p
        }
        let free = function(p: &T) {
            t.helper()
            let zero: T = T::zero()
            if *p != zero {
                t.fatalf("found non-zero memory before freegc (tests do not modify memory): %v", *p)
            }
            runtime::freegc(p as unsafe::Pointer, unsafe::sizeof(*p), noscan)
        }
        t.run("basic-free", function(t: &testing::T) {
            for _ in 0..<100 {
                let p = alloc()
                free(p)
            }
        })
        t.run("stack-free", function(t: &testing::T) {
            for _ in 0..<100 {
                let mutable x: [byte; 32] = ([byte; 32])::zero()
                let mutable y: [&integer; 32] = ([&integer; 32])::zero()
                runtime::freegc((&x) as unsafe::Pointer, unsafe::sizeof(x), true)
                runtime::freegc((&y) as unsafe::Pointer, unsafe::sizeof(y), false)
            }
        })
        t.run("allocs-baseline", function(mutable t: &testing::T) {
            let allocs = testing::allocs_per_run(100, function() {
                for _ in 0..<100 {
                    let p = alloc()
                    _ = p
                }
            })
            if allocs < 100 {
                t.fatalf("expected >=100 allocations, got %v", allocs)
            }
        })
        t.run("allocs-with-free", function(mutable t: &testing::T) {
            if SIZE_SPECIALIZED_MALLOC_ENABLED and not noscan {
                t.skip("temporarily skipping alloc tests for GOEXPERIMENT=sizespecializedmalloc for pointer types")
            }
            if not RUNTIME_FREEGC_ENABLED {
                t.skip("skipping alloc tests with runtime.freegc disabled")
            }
            let allocs = testing::allocs_per_run(100, function() {
                for _ in 0..<100 {
                    let p = alloc()
                    free(p)
                }
            })
            if allocs != 0 {
                t.fatalf("expected 0 allocations, got %v", allocs)
            }
        })
        t.run("free-multiple", function(mutable t: &testing::T) {
            if SIZE_SPECIALIZED_MALLOC_ENABLED and not noscan {
                t.skip("temporarily skipping alloc tests for GOEXPERIMENT=sizespecializedmalloc for pointer types")
            }
            if not RUNTIME_FREEGC_ENABLED {
                t.skip("skipping alloc tests with runtime.freegc disabled")
            }
            const MAX_OUTSTANDING = 20
            let mutable s = ([&T])::with_capacity(MAX_OUTSTANDING)
            let allocs = testing::allocs_per_run(100 * stress_multiple, function() {
                s = s[..<0]
                for _ in 0..<MAX_OUTSTANDING {
                    let p = alloc()
                    s = s.appending(p)
                }
                for p in s {
                    free(p)
                }
            })
            if allocs != 0 {
                t.fatalf("expected 0 allocations, got %v", allocs)
            }
        })
        if runtime::GOARCH == "wasm" {
            t.skip("skipping remaining freegc tests, was timing out on wasm")
        }
        t.run("free-many", function(t: &testing::T) {
            let mutable s = ([&T])::with_capacity(1000)
            let iterations = stress_multiple * stress_multiple
            for _ in 0..<iterations {
                s = s[..<0]
                for _ in 0..<1000 {
                    let p = alloc()
                    s = s.appending(p)
                }
                for p in s {
                    free(p)
                }
            }
        })
        t.run("duplicate-check", function(mutable t: &testing::T) {
            let mutable live = ({uintptr: boolean})::new()
            for i in 0..<100 * stress_multiple {
                let mutable s: [&T] = nil
                for j in 0..<10 {
                    let p = alloc()
                    let uptr = p as unsafe::Pointer as uintptr
                    if live[uptr] {
                        t.fatalf("found duplicate pointer (0x%x). i: %d j: %d", uptr, i, j)
                    }
                    live[uptr] = true
                    s = s.appending(p)
                }
                for k in 0..<s.length() {
                    let p = s[k]
                    s[k] = nil
                    let uptr = p as unsafe::Pointer as uintptr
                    free(p)
                    live.remove(uptr)
                }
            }
        })
        t.run("free-other-goroutine", function(t: &testing::T) {
            let iterations = 10 * stress_multiple * stress_multiple
            for capacity in (([integer]) { 2 }) {
                for _ in 0..<iterations {
                    let ch = Channel<&T>::new(capacity)
                    let mutable wg = sync::WaitGroup {}
                    for _ in 0..<2 {
                        wg.add(1)
                        concurrently { function() {
                            defer wg.done()
                            for p in ch {
                                free(p)
                            }
                        }() }
                    }
                    for _ in 0..<100 {
                        let p = alloc()
                        ch.send(p)
                    }
                    ch.close()
                    wg.wait()
                }
            }
        })
        t.run("many-goroutines", function(t: &testing::T) {
            let counts = [1, 2, 4, 8, 10 * stress_multiple]
            for goroutines in counts {
                let mutable wg = sync::WaitGroup {}
                for _ in 0..<goroutines {
                    wg.add(1)
                    concurrently { function() {
                        defer wg.done()
                        let mutable live = ({uintptr: boolean})::new()
                        for _ in 0..<100 * stress_multiple {
                            let p = alloc()
                            let uptr = p as unsafe::Pointer as uintptr
                            if live[uptr] {
                                panic("TestFreeLive: found duplicate pointer")
                            }
                            live[uptr] = true
                            free(p)
                            live.remove(uptr)
                        }
                    }() }
                }
                wg.wait()
            }
        })
        t.run("assist-credit", function(mutable t: &testing::T) {
            if SIZE_SPECIALIZED_MALLOC_ENABLED and not noscan {
                t.skip("temporarily skip assist credit tests for GOEXPERIMENT=sizespecializedmalloc for pointer types")
            }
            if not RUNTIME_FREEGC_ENABLED {
                t.skip("skipping assist credit test with runtime.freegc disabled")
            }
            let done = Channel<struct {}>::new()
            defer done.close()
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
            let counts = [1, 2, 10, 100 * stress_multiple]
            defer gomaxprocs(gomaxprocs(1))
            let size = unsafe::sizeof(*(&T::zero())) as int64
            for count in counts {
                runtime::gc()
                for i in 0..<count {
                    acquirem()
                    let mutable p = alloc()
                    free(p)
                    let credit_start = assist_credit()
                    let blacken_start = gc_blacken_enable()
                    p = alloc()
                    let blacken_after_alloc = gc_blacken_enable()
                    let credit_after_alloc = assist_credit()
                    free(p)
                    let blacken_end = gc_blacken_enable()
                    let credit_end = assist_credit()
                    releasem()
                    gosched_if_busy()
                    let delta = credit_end - credit_start
                    if delta != 0 {
                        t.logf("assist credit non-zero delta: %d", delta)
                        t.logf("\t| size: %d i: %d count: %d", size, i, count)
                        t.logf("\t| credit before: %d credit after: %d", credit_start, credit_end)
                        t.logf("\t| alloc delta: %d free delta: %d", credit_after_alloc - credit_start, credit_end - credit_after_alloc)
                        t.logf("\t| gcBlackenEnable (start / after alloc / end): %v/%v/%v", blacken_start, blacken_after_alloc, blacken_end)
                        t.fail_now()
                    }
                }
            }
        })
    }
}

export function test_page_cache_leak(mutable t: &testing::T) {
    defer gomaxprocs(gomaxprocs(1))
    let leaked = page_cache_pages_leaked()
    if leaked != 0 {
        t.fatalf("found %d leaked pages in page caches", leaked)
    }
}

export function test_physical_memory_utilization(mutable t: &testing::T) {
    let got = run_test_prog(t, "testprog", "GCPhys")
    let want = "OK\n"
    if got != want {
        t.fatalf("expected %q, but got %q", want, got)
    }
}

export function test_scavenged_bits_cleared(mutable t: &testing::T) {
    let mismatches: [BitsMismatch; 128] = ([runtime::BitsMismatch; 128])::zero()
    {
        let (n, ok) = check_scavenged_bits_cleared(mismatches[..])
        if not ok {
            t.errorf("uncleared scavenged bits")
            for m in mismatches[..<n] {
                t.logf("\t@ address 0x%x", m.base)
                t.logf("\t|  got: %064b", m.got)
                t.logf("\t| want: %064b", m.want)
            }
            t.fail_now()
        }
    }
}

struct AcLink {
    x: [byte; 1 << 20],
}

let mutable arena_collision_sink: [&AcLink]

export function test_arena_collision(mutable t: &testing::T) {
    if os::getenv("TEST_ARENA_COLLISION") != "1" {
        let mutable cmd = testenv::clean_cmd_env(exec::command(testenv::executable(t), "-test.run=^test_arena_collision$", "-test.v"))
        cmd.env = cmd.env.appending("TEST_ARENA_COLLISION=1")
        let (out, err) = cmd.combined_output()
        if race::ENABLED {
            {
                let want = "too many address space collisions"
                if not strings::contains(out as string, want) {
                    t.fatalf("want %q, got:\n%s", want, out as string)
                }
            }
        } else if not strings::contains(out as string, "PASS\n") or err != nil {
            t.fatalf("%s\n(exit status %v)", out as string, err)
        }
        return
    }
    let mutable disallowed = ([[uintptr; 2]])::with_length(0)
    keep_n_arena_hints(3)
    {
        let mutable i = 0
        while i < 5 {
            let (start, end, mutable ok) = map_next_arena_hint()
            if not ok {
                t.skipf("failed to reserve memory at next arena hint [%#x, %#x)", start, end)
            }
            t.logf("reserved [%#x, %#x)", start, end)
            disallowed = disallowed.appending(([uintptr; 2]) { start, end })
            let (hint, _re_0_1) = next_arena_hint()
            ok = _re_0_1
            if not ok {
                t.skip("ran out of arena hints")
            }
            loop {
                {
                    let (next, ok) = next_arena_hint()
                    if not ok {
                        t.skip("ran out of arena hints")
                    } else if next != hint {
                        break
                    }
                }
                let ac = &AcLink {}
                arena_collision_sink = arena_collision_sink.appending(ac)
                let p = ac as unsafe::Pointer as uintptr
                for d in disallowed {
                    if d[0] <= p and p < d[1] {
                        t.fatalf("allocation %#x in reserved region [%#x, %#x)", p, d[0], d[1])
                    }
                }
            }
            i += 1
        }
    }
}

export function benchmark_malloc8(b: &testing::B) {
    {
        let mutable i = 0
        while i < b.n {
            let p = &int64::zero()
            escape(p)
            i += 1
        }
    }
}

export function benchmark_malloc16(b: &testing::B) {
    {
        let mutable i = 0
        while i < b.n {
            let p = &([int64; 2])::zero()
            escape(p)
            i += 1
        }
    }
}

export function benchmark_malloc32(b: &testing::B) {
    {
        let mutable i = 0
        while i < b.n {
            let p = &([int64; 4])::zero()
            escape(p)
            i += 1
        }
    }
}

export function benchmark_malloc_type_info8(b: &testing::B) {
    {
        let mutable i = 0
        while i < b.n {
            let p = &struct { p: [&integer; 8 / unsafe::sizeof(0 as uintptr)] } {}
            escape(p)
            i += 1
        }
    }
}

export function benchmark_malloc_type_info16(b: &testing::B) {
    {
        let mutable i = 0
        while i < b.n {
            let p = &struct { p: [&integer; 16 / unsafe::sizeof(0 as uintptr)] } {}
            escape(p)
            i += 1
        }
    }
}

export function benchmark_malloc_type_info32(b: &testing::B) {
    {
        let mutable i = 0
        while i < b.n {
            let p = &struct { p: [&integer; 32 / unsafe::sizeof(0 as uintptr)] } {}
            escape(p)
            i += 1
        }
    }
}

export struct LargeStruct {
    x: [[byte]; 16],
}

export function benchmark_malloc_large_struct(b: &testing::B) {
    {
        let mutable i = 0
        while i < b.n {
            let p = ([LargeStruct])::with_length(2)
            escape(p)
            i += 1
        }
    }
}

let n = flag::int_val("n", 1000, "number of goroutines")

export function benchmark_goroutine_select(b: &testing::B) {
    let quit = Channel<struct {}>::new()
    let read = function(ch: Channel<struct {}>) {
        loop {
            wait race {
                let (_, ok) = ch.receive() => {
                    if not ok {
                        return
                    }
                }
                quit.receive() => {
                    return
                }
            }
        }
    }
    bench_helper(b, *n, read)
}

export function benchmark_goroutine_blocking(b: &testing::B) {
    let read = function(ch: Channel<struct {}>) {
        loop {
            {
                let (_, ok) = ch.receive()
                if not ok {
                    return
                }
            }
        }
    }
    bench_helper(b, *n, read)
}

export function benchmark_goroutine_for_range(b: &testing::B) {
    let read = function(ch: Channel<struct {}>) {
        for _ in ch {
        }
    }
    bench_helper(b, *n, read)
}

function bench_helper(mutable b: &testing::B, n: integer, read: (Channel<struct {}>) -> unit) {
    let mutable m = ([Channel<struct {}>])::with_length(n)
    for i in 0..<m.length() {
        m[i] = Channel<struct {}>::new(1)
        concurrently { read(m[i]) }
    }
    b.stop_timer()
    b.reset_timer()
    gc()
    {
        let mutable i = 0
        while i < b.n {
            for ch in m {
                if ch != nil {
                    ch.send(struct {})
                }
            }
            time::sleep(10 * time::MILLISECOND)
            b.start_timer()
            gc()
            b.stop_timer()
            i += 1
        }
    }
    for ch in m {
        ch.close()
    }
    time::sleep(10 * time::MILLISECOND)
}

export function benchmark_goroutine_idle(mutable b: &testing::B) {
    let quit = Channel<struct {}>::new()
    let fn = function() {
        quit.receive()
    }
    {
        let mutable i = 0
        while i < *n {
            concurrently { fn() }
            i += 1
        }
    }
    gc()
    b.reset_timer()
    {
        let mutable i = 0
        while i < b.n {
            gc()
            i += 1
        }
    }
    b.stop_timer()
    quit.close()
    time::sleep(10 * time::MILLISECOND)
}

export function test_mkmalloc(mutable t: &testing::T) {
    testenv::must_have_go_run(t)
    testenv::must_have_external_network(t)
    let (_, mutable go_err) = exec::look_path("go")
    if go_err != nil {
        t.skip("skipping: mkmalloc generator tests require the Go toolchain and Go-syntax generated files")
    }
    {
        let (_, stat_err) = os::stat("_mkmalloc/go.mod")
        if stat_err != nil {
            t.skip("skipping: mkmalloc generator tests require Go-syntax generated files")
        }
    }
    let (output, err) = exec::command("go", "-C", "_mkmalloc", "test").combined_output()
    t.logf("test output:\n%s", output)
    if err != nil {
        t.errorf("_mkmalloc tests failed: %v", err)
    }
}

export function test_scan_alloc_issue77573(mutable t: &testing::T) {
    if asan::ENABLED {
        t.skip("extra allocations with -asan causes this to fail")
    }
    let verify_scan_alloc = function(mutable t: &testing::T, f: () -> unit, expect_size: uintptr) {
        runtime::acquirem()
        defer runtime::releasem()
        {
            let mutable i = 0
            while i < 100 {
                let before = runtime::get_scan_alloc()
                f()
                let after = runtime::get_scan_alloc()
                if after > before {
                    let actual_size = after - before
                    if actual_size != expect_size {
                        t.errorf("wrong GC Scan Alloc Size:\nwant %+v\ngot  %+v", expect_size, actual_size)
                    }
                    return
                }
                i += 1
            }
        }
        t.error("always refill, it still fails after running multiple times")
    }
    t.run("heap slice ([]*int, 1)", function(t: &testing::T) {
        verify_scan_alloc(t, function() {
            runtime::escape(([&integer])::with_length(1))
        }, goarch::PTR_SIZE)
    })
    t.run("heap slice ([]*int, 2)", function(t: &testing::T) {
        verify_scan_alloc(t, function() {
            runtime::escape(([&integer])::with_length(2))
        }, 2 * goarch::PTR_SIZE)
    })
    t.run("heap slice ([]*int, 3)", function(t: &testing::T) {
        verify_scan_alloc(t, function() {
            runtime::escape(([&integer])::with_length(3))
        }, 3 * goarch::PTR_SIZE)
    })
}
