// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/internal/runtime/syscall/windows/defs_windows_386.x
module windows

import internal.goarch
import unsafe

export const CONTEXT_CONTROL = 0x10001

export struct FloatingSaveArea {
    export control_word: uint32,
    export status_word: uint32,
    export tag_word: uint32,
    export error_offset: uint32,
    export error_selector: uint32,
    export data_offset: uint32,
    export data_selector: uint32,
    export register_area: [uint8; 80],
    export cr0_npx_state: uint32,
}

export struct Context {
    export context_flags: uint32,
    export dr0: uint32,
    export dr1: uint32,
    export dr2: uint32,
    export dr3: uint32,
    export dr6: uint32,
    export dr7: uint32,
    export floating_save_area: FloatingSaveArea,
    export seg_gs: uint32,
    export seg_fs: uint32,
    export seg_es: uint32,
    export seg_ds: uint32,
    export edi: uint32,
    export esi: uint32,
    export ebx: uint32,
    export edx: uint32,
    export ecx: uint32,
    export eax: uint32,
    export ebp: uint32,
    export eip: uint32,
    export seg_cs: uint32,
    export e_flags: uint32,
    export esp: uint32,
    export seg_ss: uint32,
    export extended_registers: [uint8; 512],
}

export function (c: &Context).pc() -> uintptr {
    return c.eip as uintptr
}

// pc_inner is the name used by shared Windows code; see defs_windows_arm64.x.
export function (c: &Context).pc_inner() -> uintptr {
    return c.pc()
}

export function (c: &Context).sp() -> uintptr {
    return c.esp as uintptr
}

// 386 does not have link register, so this returns 0.
export function (c: &Context).lr() -> uintptr {
    return 0
}

export function (c: &Context).set_lr(x: uintptr) {
}

export function (mutable c: &Context).set_pc(x: uintptr) {
    c.eip = x as uint32
}

export function (mutable c: &Context).set_sp(x: uintptr) {
    c.esp = x as uint32
}

// 386 does not have frame pointer register.
export function (c: &Context).set_fp(x: uintptr) {
}

export function (mutable c: &Context).push_call(target_pc: uintptr, resume_pc: uintptr) {
    let sp = c.sp() - goarch::STACK_ALIGN
    *(sp as unsafe::Pointer as &uintptr) = resume_pc
    c.set_sp(sp)
    c.set_pc(target_pc)
}

// DISPATCHER_CONTEXT is not defined on 386.
export struct DISPATCHER_CONTEXT {}

export function (c: &DISPATCHER_CONTEXT).ctx() -> &Context {
    return nil
}
