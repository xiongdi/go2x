// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/internal/runtime/syscall/windows/defs_windows_amd64.x
module windows

import internal.goarch
import unsafe

export const CONTEXT_CONTROL = 0x100001

export struct M128 {
    export low: uint64,
    export high: int64,
}

export struct Context {
    export p1_home: uint64,
    export p2_home: uint64,
    export p3_home: uint64,
    export p4_home: uint64,
    export p5_home: uint64,
    export p6_home: uint64,
    export context_flags: uint32,
    export mx_csr: uint32,
    export seg_cs: uint16,
    export seg_ds: uint16,
    export seg_es: uint16,
    export seg_fs: uint16,
    export seg_gs: uint16,
    export seg_ss: uint16,
    export e_flags: uint32,
    export dr0: uint64,
    export dr1: uint64,
    export dr2: uint64,
    export dr3: uint64,
    export dr6: uint64,
    export dr7: uint64,
    export rax: uint64,
    export rcx: uint64,
    export rdx: uint64,
    export rbx: uint64,
    export rsp: uint64,
    export rbp: uint64,
    export rsi: uint64,
    export rdi: uint64,
    export r8: uint64,
    export r9: uint64,
    export r10: uint64,
    export r11: uint64,
    export r12: uint64,
    export r13: uint64,
    export r14: uint64,
    export r15: uint64,
    export rip: uint64,
    _: [byte; 512],
    export vector_register: [M128; 26],
    export vector_control: uint64,
    export debug_control: uint64,
    export last_branch_to_rip: uint64,
    export last_branch_from_rip: uint64,
    export last_exception_to_rip: uint64,
    export last_exception_from_rip: uint64,
}

export function (c: &Context).pc() -> uintptr {
    return c.rip as uintptr
}

// pc_inner is the name used by shared Windows code; on arm64 the pc field
// occupies the pc method name, so callers go through this method everywhere.
export function (c: &Context).pc_inner() -> uintptr {
    return c.pc()
}

export function (c: &Context).sp() -> uintptr {
    return c.rsp as uintptr
}

// AMD64 does not have link register, so this returns 0.
export function (c: &Context).lr() -> uintptr {
    return 0
}

export function (c: &Context).set_lr(x: uintptr) {
}

export function (mutable c: &Context).set_pc(x: uintptr) {
    c.rip = x as uint64
}

export function (mutable c: &Context).set_sp(x: uintptr) {
    c.rsp = x as uint64
}

export function (mutable c: &Context).set_fp(x: uintptr) {
    c.rbp = x as uint64
}

export function (mutable c: &Context).push_call(target_pc: uintptr, resume_pc: uintptr) {
    let sp = c.sp() - goarch::STACK_ALIGN
    *(sp as unsafe::Pointer as &uintptr) = resume_pc
    c.set_sp(sp)
    c.set_pc(target_pc)
}

export struct DISPATCHER_CONTEXT {
    export control_pc: uint64,
    export image_base: uint64,
    export function_entry: uintptr,
    export establisher_frame: uint64,
    export target_ip: uint64,
    export context: &Context,
    export language_handler: uintptr,
    export handler_data: uintptr,
}

export function (c: &DISPATCHER_CONTEXT).ctx() -> &Context {
    return c.context
}
