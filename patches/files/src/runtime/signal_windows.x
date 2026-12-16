// Copyright 2011 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/runtime/signal_windows.x
module runtime

import internal.abi
import internal.runtime.sys
import internal.runtime.syscall.windows
import unsafe

//x:linkname prevent_error_dialogs runtime.preventErrorDialogs
function prevent_error_dialogs() {
    let errormode = stdcall(get_error_mode)
    stdcall(set_error_mode, errormode | windows::SEM_FAILCRITICALERRORS | windows::SEM_NOGPFAULTERRORBOX | windows::SEM_NOOPENFILEERRORBOX)
    let mutable werflags: uintptr = 0
    stdcall(wer_get_flags, windows::CURRENT_PROCESS, (&werflags) as unsafe::Pointer as uintptr)
    stdcall(wer_set_flags, werflags | windows::WER_FAULT_REPORTING_NO_UI)
}

//x:linkname enable_wer runtime.enableWER
// enable_wer re-enables Windows error reporting without fault reporting UI.
function enable_wer() {
    let errormode = stdcall(get_error_mode)
    if errormode & windows::SEM_NOGPFAULTERRORBOX != 0 {
        stdcall(set_error_mode, errormode ^ windows::SEM_NOGPFAULTERRORBOX)
    }
}

// in sys_windows_386.s, sys_windows_amd64.s, and sys_windows_arm64.s
extern function exceptiontramp()

extern function firstcontinuetramp()

extern function lastcontinuetramp()

extern function sehtramp()

extern function sigresume()

//x:linkname init_exception_handler runtime.initExceptionHandler
function init_exception_handler() {
    stdcall(add_vectored_exception_handler, 1, abi::func_pcabi0(exceptiontramp))
    if GOARCH == "386" {
        stdcall(set_unhandled_exception_filter, abi::func_pcabi0(lastcontinuetramp))
    } else {
        stdcall(add_vectored_continue_handler, 1, abi::func_pcabi0(firstcontinuetramp))
        stdcall(add_vectored_continue_handler, 0, abi::func_pcabi0(lastcontinuetramp))
    }
}

//x:linkname is_abort runtime.isAbort
// is_abort returns true, if context r describes exception raised
// by calling runtime.abort function.
//x:nosplit
function is_abort(mutable r: &windows::Context) -> boolean {
    let mutable pc = r.pc_inner()
    if GOARCH == "386" or GOARCH == "amd64" {
        pc -= 1
    }
    return is_abort_pc(pc)
}

// isgoexception reports whether this exception should be translated
// into a Go panic or throw.
// It is nosplit to avoid growing the stack in case we're aborting
// because of a stack overflow.
//x:nosplit
function isgoexception(info: &windows::ExceptionRecord, mutable r: &windows::Context) -> boolean {
    if r.pc_inner() < firstmoduledata.text or firstmoduledata.etext < r.pc_inner() {
        return false
    }
    when info.exception_code is {
        windows::EXCEPTION_ACCESS_VIOLATION => {
        }
        windows::EXCEPTION_IN_PAGE_ERROR => {
        }
        windows::EXCEPTION_INT_DIVIDE_BY_ZERO => {
        }
        windows::EXCEPTION_INT_OVERFLOW => {
        }
        windows::EXCEPTION_FLT_DENORMAL_OPERAND => {
        }
        windows::EXCEPTION_FLT_DIVIDE_BY_ZERO => {
        }
        windows::EXCEPTION_FLT_INEXACT_RESULT => {
        }
        windows::EXCEPTION_FLT_OVERFLOW => {
        }
        windows::EXCEPTION_FLT_UNDERFLOW => {
        }
        windows::EXCEPTION_BREAKPOINT => {
        }
        windows::EXCEPTION_ILLEGAL_INSTRUCTION => {
        }
        _ => {
            return false
        }
    }
    return true
}

const CALLBACK_VEH = 0

const CALLBACK_FIRST_VCH = 1

const CALLBACK_LAST_VCH = 2

//x:linkname sig_fetch_g_safe runtime.sigFetchGSafe
// sig_fetch_g_safe is like getg() but without panicking
// when TLS is not set.
// Only implemented on windows/386, which is the only
// arch that loads TLS when calling getg(). Others
// use a dedicated register.
extern function sig_fetch_g_safe() -> &G_inner

//x:linkname sig_fetch_g runtime.sigFetchG
function sig_fetch_g() -> &G_inner {
    if GOARCH == "386" {
        return sig_fetch_g_safe()
    }
    return getg_inner()
}

// sigtrampgo is called from the exception handler function, sigtramp,
// written in assembly code.
// Return EXCEPTION_CONTINUE_EXECUTION if the exception is handled,
// else return EXCEPTION_CONTINUE_SEARCH.
// It is nosplit for the same reason as exceptionhandler.
//x:nosplit
function sigtrampgo(mutable ep: &windows::ExceptionPointers, kind: integer) -> int32 {
    let gp = sig_fetch_g()
    if gp == nil {
        return windows::EXCEPTION_CONTINUE_SEARCH
    }
    if gp != gp.m.g0 and gp.stack.lo != 0 and sys::get_caller_sp() < gp.stack.lo {
        throw("exception dispatched below goroutine stack bottom")
    }
    let mutable fn: (&windows::ExceptionRecord, &windows::Context, &G_inner) -> int32 = nil
    when kind is {
        CALLBACK_VEH => {
            fn = exceptionhandler
        }
        CALLBACK_FIRST_VCH => {
            fn = firstcontinuehandler
        }
        CALLBACK_LAST_VCH => {
            fn = lastcontinuehandler
        }
        _ => {
            throw("unknown sigtramp callback")
        }
    }
    let mutable ret: int32 = 0
    if gp != gp.m.g0 {
        systemstack(function() {
            ret = fn(ep.record, ep.context, gp)
        })
    } else {
        ret = fn(ep.record, ep.context, gp)
    }
    if ret == windows::EXCEPTION_CONTINUE_SEARCH {
        return ret
    }
    if ep.context.pc_inner() == abi::func_pcabi0(sigresume) {
        return ret
    }
    prepare_context_for_sig_resume(ep.context)
    ep.context.set_sp(gp.m.g0.sched.sp)
    ep.context.set_pc(abi::func_pcabi0(sigresume))
    return ret
}

// Called by sigtramp from Windows VEH handler.
// Return value signals whether the exception has been handled (EXCEPTION_CONTINUE_EXECUTION)
// or should be made available to other handlers in the chain (EXCEPTION_CONTINUE_SEARCH).
// This is nosplit to avoid growing the stack until we've checked for
// _EXCEPTION_BREAKPOINT, which is raised by abort() if we overflow the g0 stack.
//x:nosplit
function exceptionhandler(info: &windows::ExceptionRecord, mutable r: &windows::Context, mutable gp: &G_inner) -> int32 {
    if not isgoexception(info, r) {
        return windows::EXCEPTION_CONTINUE_SEARCH
    }
    if gp.throwsplit or is_abort(r) {
        winthrow(info, r, gp)
    }
    gp.sig = info.exception_code
    gp.sigcode0 = info.exception_information[0]
    gp.sigcode1 = info.exception_information[1]
    gp.sigpc = r.pc_inner()
    if r.pc_inner() != 0 and r.pc_inner() != abi::func_pcabi0(async_preempt) {
        r.push_call(abi::func_pcabi0(sigpanic0), r.pc_inner())
    } else {
        r.set_pc(abi::func_pcabi0(sigpanic0))
    }
    return windows::EXCEPTION_CONTINUE_EXECUTION
}

// sehhandler is reached as part of the SEH chain.
// It is nosplit for the same reason as exceptionhandler.
//x:nosplit
function sehhandler(_: &windows::ExceptionRecord, _: uint64, _: &windows::Context, mutable dctxt: &windows::DISPATCHER_CONTEXT) -> int32 {
    let g0 = getg_inner()
    if g0 == nil or g0.m.curg == nil {
        return windows::EXCEPTION_CONTINUE_SEARCH_SEH
    }
    let gp = g0.m.curg
    let mutable ctxt = dctxt.ctx()
    let mutable base: uintptr = 0
    let mutable sp: uintptr = 0
    loop {
        let entry = stdcall(rtl_lookup_function_entry, ctxt.pc_inner(), (&base) as unsafe::Pointer as uintptr, 0)
        if entry == 0 {
            break
        }
        stdcall(rtl_virtual_unwind, 0, base, ctxt.pc_inner(), entry, ctxt as unsafe::Pointer as uintptr, 0, (&sp) as unsafe::Pointer as uintptr, 0)
        if sp < gp.stack.lo or gp.stack.hi <= sp {
            break
        }
    }
    return windows::EXCEPTION_CONTINUE_SEARCH_SEH
}

// It seems Windows searches ContinueHandler's list even
// if ExceptionHandler returns EXCEPTION_CONTINUE_EXECUTION.
// firstcontinuehandler will stop that search,
// if exceptionhandler did the same earlier.
// It is nosplit for the same reason as exceptionhandler.
//x:nosplit
function firstcontinuehandler(info: &windows::ExceptionRecord, r: &windows::Context, gp: &G_inner) -> int32 {
    if not isgoexception(info, r) {
        return windows::EXCEPTION_CONTINUE_SEARCH
    }
    return windows::EXCEPTION_CONTINUE_EXECUTION
}

// lastcontinuehandler is reached, because runtime cannot handle
// current exception. lastcontinuehandler will print crash info and exit.
// It is nosplit for the same reason as exceptionhandler.
//x:nosplit
function lastcontinuehandler(info: &windows::ExceptionRecord, mutable r: &windows::Context, gp: &G_inner) -> int32 {
    if islibrary or isarchive {
        return windows::EXCEPTION_CONTINUE_SEARCH
    }
    if GOARCH == "arm64" and info.exception_code == windows::EXCEPTION_ILLEGAL_INSTRUCTION and (r.pc_inner() < firstmoduledata.text or firstmoduledata.etext < r.pc_inner()) {
        return windows::EXCEPTION_CONTINUE_SEARCH
    }
    winthrow(info, r, gp)
    return 0
}

// Always called on g0. gp is the G where the exception occurred.
//x:nosplit
function winthrow(info: &windows::ExceptionRecord, mutable r: &windows::Context, mutable gp: &G_inner) {
    let mutable g0 = getg_inner()
    if panicking.load() != 0 {
        exit(2)
    }
    panicking.store(1)
    g0.stack.lo = 0
    g0.stackguard0 = g0.stack.lo + STACK_GUARD
    g0.stackguard1 = g0.stackguard0
    print("Exception ", info.exception_code as hex, " ", info.exception_information[0] as hex, " ", info.exception_information[1] as hex, " ", r.pc_inner() as hex, "\n")
    print("PC=", r.pc_inner() as hex, "\n")
    if g0.m.incx and gp == g0.m.g0 and g0.m.curg != nil {
        if iscx {
            print("signal arrived during external code execution\n")
        }
        gp = g0.m.curg
    }
    print("\n")
    g0.m.throwing = THROW_TYPE_RUNTIME
    g0.m.caughtsig.set(gp)
    let (level, _, docrash) = gotraceback()
    if level > 0 {
        tracebacktrap(r.pc_inner(), r.sp(), r.lr(), gp)
        tracebackothers(gp)
        dumpregs(r)
    }
    if docrash {
        die_from_exception(info, r)
    }
    exit(2)
}

function sigpanic() {
    let gp = getg_inner()
    if not canpanic() {
        throw("unexpected signal during runtime execution")
    }
    when gp.sig is {
        windows::EXCEPTION_ACCESS_VIOLATION | windows::EXCEPTION_IN_PAGE_ERROR => {
            if gp.sigcode1 < 0x1000 {
                panicmem()
            }
            if gp.paniconfault {
                panicmem_addr(gp.sigcode1)
            }
            if in_user_arena_chunk(gp.sigcode1) {
                print("accessed data from freed user arena ", gp.sigcode1 as hex, "\n")
            } else {
                print("unexpected fault address ", gp.sigcode1 as hex, "\n")
            }
            throw("fault")
        }
        windows::EXCEPTION_INT_DIVIDE_BY_ZERO => {
            panicdivide()
        }
        windows::EXCEPTION_INT_OVERFLOW => {
            panicoverflow()
        }
        windows::EXCEPTION_FLT_DENORMAL_OPERAND | windows::EXCEPTION_FLT_DIVIDE_BY_ZERO | windows::EXCEPTION_FLT_INEXACT_RESULT | windows::EXCEPTION_FLT_OVERFLOW | windows::EXCEPTION_FLT_UNDERFLOW => {
            panicfloat()
        }
    }
    throw("fault")
}

function initsig(preinit: boolean) {
}

function sigenable(sig: uint32) {
}

function sigdisable(sig: uint32) {
}

function sigignore(sig: uint32) {
}

function signame(sig: uint32) -> string {
    return ""
}

//x:nosplit
function crash() {
    die_from_exception(nil, nil)
}

//x:linkname die_from_exception runtime.dieFromException
// die_from_exception raises an exception that bypasses all exception handlers.
// This provides the expected exit status for the shell.
//x:nosplit
function die_from_exception(mutable info: &windows::ExceptionRecord, r: &windows::Context) {
    if info == nil {
        let gp = getg_inner()
        if gp.sig != 0 {
            info = &windows::ExceptionRecord { exception_address: gp.sigpc, exception_code: gp.sig, number_parameters: 2 }
            info.exception_information[0] = gp.sigcode0
            info.exception_information[1] = gp.sigcode1
        } else {
            info = &windows::ExceptionRecord { exception_code: 2 }
        }
    }
    stdcall(raise_fail_fast_exception, info as unsafe::Pointer as uintptr, r as unsafe::Pointer as uintptr, windows::FAIL_FAST_GENERATE_EXCEPTION_ADDRESS)
}

// GsignalStack is unused on Windows.
struct GsignalStack {}
