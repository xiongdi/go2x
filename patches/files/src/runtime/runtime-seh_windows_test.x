// Copyright 2023 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/runtime/runtime-seh_windows_test.x
module runtime_test

import internal.abi
import internal.runtime.sys
import internal.syscall.windows
import runtime
import slices
import testing
import unsafe

function sehf1() -> integer {
    return sehf1()
}

function sehf2() {
}

export function test_seh_lookup_function_entry(mutable t: &testing::T) {
    if runtime::GOARCH != "amd64" {
        t.skip("skipping amd64-only test")
    }
    let sehf1pc = abi::func_pcabi_internal(sehf1)
    let mutable fnwithframe: () -> unit = nil
    fnwithframe = function() {
        fnwithframe()
    }
    let fnwithoutframe = function() {
    }
    let tests: [struct { name: string, pc: uintptr, hasframe: boolean }] = [
        struct { name: string, pc: uintptr, hasframe: boolean } { name: "no frame func", pc: abi::func_pcabi_internal(sehf2), hasframe: false },
        struct { name: string, pc: uintptr, hasframe: boolean } { name: "no func", pc: sehf1pc - 1, hasframe: false },
        struct { name: string, pc: uintptr, hasframe: boolean } { name: "func at entry", pc: sehf1pc, hasframe: true },
        struct { name: string, pc: uintptr, hasframe: boolean } { name: "func in prologue", pc: sehf1pc + 1, hasframe: true },
        struct { name: string, pc: uintptr, hasframe: boolean } { name: "anonymous func with frame", pc: abi::func_pcabi_internal(fnwithframe), hasframe: true },
        struct { name: string, pc: uintptr, hasframe: boolean } { name: "anonymous func without frame", pc: abi::func_pcabi_internal(fnwithoutframe), hasframe: false },
        struct { name: string, pc: uintptr, hasframe: boolean } { name: "pc at func body", pc: sys::get_caller_pc(), hasframe: true }
    ]
    for tt in tests {
        let mutable base: uintptr = 0
        let fn = windows::rtl_lookup_function_entry(tt.pc, &base, nil)
        if not tt.hasframe {
            if fn != nil {
                t.errorf("%s: unexpected frame", tt.name)
            }
            continue
        }
        if fn == nil {
            t.errorf("%s: missing frame", tt.name)
        }
    }
}

//x:noinline
function new_ctx() -> &windows::Context {
    let mutable ctx = windows::Context {}
    ctx.set_pc(sys::get_caller_pc())
    ctx.set_sp(sys::get_caller_sp())
    ctx.set_fp(runtime::get_caller_fp())
    return &ctx
}

function seh_callers() -> [uintptr] {
    let mutable ctx = new_ctx()
    let mutable pcs = ([uintptr])::with_length(15)
    let mutable base: uintptr = 0
    let mutable frame: uintptr = 0
    let mutable n: integer = 0
    {
        let mutable i = 0
        while i < pcs.length() {
            let fn = windows::rtl_lookup_function_entry(ctx.pc_inner(), &base, nil)
            if fn == nil {
                break
            }
            pcs[i] = ctx.pc_inner()
            n += 1
            windows::rtl_virtual_unwind(0, base, ctx.pc_inner(), fn, ctx as unsafe::Pointer, nil, &frame, nil)
            i += 1
        }
    }
    return pcs[..<n]
}

// SEH unwinding does not report inlined frames.
//x:noinline
function sehf3(pan: boolean) -> [uintptr] {
    return sehf4(pan)
}

//x:noinline
function sehf4(pan: boolean) -> [uintptr] {
    let mutable pcs: [uintptr] = nil
    if pan {
        panic("sehf4")
    }
    pcs = seh_callers()
    return pcs
}

function test_seh_callers_equal(mutable t: &testing::T, pcs: [uintptr], want: [string]) {
    t.helper()
    let mutable got = ([string])::with_capacity(want.length())
    for pc in pcs {
        let mutable fn = runtime::func_for_pc(pc)
        if fn == nil or got.length() >= want.length() {
            break
        }
        let name = fn.name()
        when name is {
            "runtime.panicmem" => {
                continue
            }
            "runtime_test.seh_callers" => {
                continue
            }
        }
        got = got.appending(name)
    }
    if not slices::equal(want, got) {
        t.fatalf("wanted %v, got %v", want, got)
    }
}

export function test_seh_unwind(mutable t: &testing::T) {
    if runtime::GOARCH != "amd64" {
        t.skip("skipping amd64-only test")
    }
    let pcs = sehf3(false)
    test_seh_callers_equal(t, pcs, ["runtime_test.sehf4", "runtime_test.sehf3", "runtime_test.test_seh_unwind"])
}

export function test_seh_unwind_panic(mutable t: &testing::T) {
    if runtime::GOARCH != "amd64" {
        t.skip("skipping amd64-only test")
    }
    let want = [
        "runtime_test.test_seh_unwind_panic.func1", "runtime.gopanic", "runtime_test.sehf4",
        "runtime_test.sehf3", "runtime_test.test_seh_unwind_panic"
    ]
    defer function() {
        {
            let r = recover()
            if r == nil {
                t.fatal("did not panic")
            }
        }
        let pcs = seh_callers()
        test_seh_callers_equal(t, pcs, want)
    }()
    sehf3(true)
}

export function test_seh_unwind_double_panic(mutable t: &testing::T) {
    if runtime::GOARCH != "amd64" {
        t.skip("skipping amd64-only test")
    }
    let want = [
        "runtime_test.test_seh_unwind_double_panic.func1.1", "runtime.gopanic",
        "runtime_test.test_seh_unwind_double_panic.func1", "runtime.gopanic",
        "runtime_test.test_seh_unwind_double_panic"
    ]
    defer function() {
        defer function() {
            if recover() == nil {
                t.fatal("did not panic")
            }
            let pcs = seh_callers()
            test_seh_callers_equal(t, pcs, want)
        }()
        if recover() == nil {
            t.fatal("did not panic")
        }
        panic(2)
    }()
    panic(1)
}

export function test_seh_unwind_nil_pointer_panic(mutable t: &testing::T) {
    if runtime::GOARCH != "amd64" {
        t.skip("skipping amd64-only test")
    }
    let want = ["runtime_test.test_seh_unwind_nil_pointer_panic.func1", "runtime.gopanic", "runtime.sigpanic", "runtime_test.test_seh_unwind_nil_pointer_panic"]
    defer function() {
        {
            let r = recover()
            if r == nil {
                t.fatal("did not panic")
            }
        }
        let pcs = seh_callers()
        test_seh_callers_equal(t, pcs, want)
    }()
    let p: &integer = nil
    if *p == 3 {
        t.fatal("did not see nil pointer panic")
    }
}
