// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import fmt
import internal.abi
import runtime
import unsafe

function init() {
    register("SetCxTracebackNoCx", set_cx_traceback_no_cx)
}

function cx_traceback() {
    panic("unexpectedly reached cx traceback function")
}

function cx_context() {
    panic("unexpectedly reached cx context function")
}

function cx_symbolizer() {
    panic("unexpectedly reached cx symbolizer function")
}

// SetCxTraceback is a no-op in non-cx binaries.
export function set_cx_traceback_no_cx() {
    let mutable traceback = (abi::func_pcabi_internal(cx_traceback) as unsafe::Pointer)
    let mutable context = (abi::func_pcabi_internal(cx_context) as unsafe::Pointer)
    let mutable symbolizer = (abi::func_pcabi_internal(cx_symbolizer) as unsafe::Pointer)
    runtime::set_cx_traceback(0, traceback, context, symbolizer)
    let mutable frames = runtime::callers_frames(([uintptr]) { 0x12345678 })
    frames.next()
    fmt::println("OK")
}
