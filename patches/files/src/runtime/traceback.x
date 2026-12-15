// Copyright 2009 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/runtime/traceback.x
module runtime

import internal.abi
import internal.bytealg
import internal.goarch
import internal.runtime.pprof.label
import internal.runtime.sys
import internal.stringslite
import unsafe

const USES_LR = sys::MIN_FRAME_SIZE > 0

// TRACEBACK_INNER_FRAMES_inner is the number of innermost frames to print in a
// stack trace. The total maximum frames is tracebackInnerFrames +
// tracebackOuterFrames.
const TRACEBACK_INNER_FRAMES_inner = 50

// TRACEBACK_OUTER_FRAMES_inner is the number of outermost frames to print in a
// stack trace.
const TRACEBACK_OUTER_FRAMES_inner = 50

// UnwindFlags control the behavior of various unwinders.
type UnwindFlags = uint8

// UNWIND_PRINT_ERRORS indicates that if unwinding encounters an error, it
// should print a message and stop without throwing. This is used for things
// like stack printing, where it's better to get incomplete information than
// to crash. This is also used in situations where everything may not be
// stopped nicely and the stack walk may not be able to complete, such as
// during profiling signals or during a crash.
// If neither unwindPrintErrors or unwindSilentErrors are set, unwinding
// performs extra consistency checks and throws on any error.
// Note that there are a small number of fatal situations that will throw
// regardless of unwindPrintErrors or unwindSilentErrors.
const UNWIND_PRINT_ERRORS: UnwindFlags = 1

// UNWIND_SILENT_ERRORS silently ignores errors during unwinding.
const UNWIND_SILENT_ERRORS: UnwindFlags = 2

// UNWIND_TRAP indicates that the initial PC and SP are from a trap, not a
// return PC from a call.
// The unwindTrap flag is updated during unwinding. If set, frame.pc is the
// address of a faulting instruction instead of the return address of a
// call. It also means the liveness at pc may not be known.
// TODO: Distinguish frame.continpc, which is really the stack map PC, from
// the actual continuation PC, which is computed differently depending on
// this flag and a few other things.
const UNWIND_TRAP: UnwindFlags = 4

// UNWIND_JUMP_STACK indicates that, if the traceback is on a system stack, it
// should resume tracing at the user stack when the system stack is
// exhausted.
const UNWIND_JUMP_STACK: UnwindFlags = 8

// An unwinder iterates the physical stack frames of a Go sack.
// Typical use of an unwinder looks like:
// var u unwinder
// for u.init(gp, 0); u.valid(); u.next() {
// // ... use frame info in u ...
// }
// Implementation note: This is carefully structured to be pointer-free because
// tracebacks happen in places that disallow write barriers (e.g., signals).
// Even if this is stack-allocated, its pointer-receiver methods don't know that
// their receiver is on the stack, so they still emit write barriers. Here we
// address that by carefully avoiding any pointers in this type. Another
// approach would be to split this into a mutable part that's passed by pointer
// but contains no pointers itself and an immutable part that's passed and
// returned by value and can contain pointers. We could potentially hide that
// we're doing that in trivial methods that are inlined into the caller that has
// the stack allocation, but that's fragile.
struct Unwinder {
    frame: Stkframe,
    g: Guintptr,
    cx_ctxt: integer,
    callee_func_id: abi::FuncID,
    flags: UnwindFlags,
}

// Unwinder.init initializes u to start unwinding gp's stack and positions the
// iterator on gp's innermost frame. gp must not be the current G.
// A single unwinder can be reused for multiple unwinds.
function (mutable u: &Unwinder).init(gp: &G_inner, flags: UnwindFlags) {
    u.init_at(~(0 as uintptr), ~(0 as uintptr), ~(0 as uintptr), gp, flags)
}

function (mutable u: &Unwinder).init_at(mutable pc0: uintptr, mutable sp0: uintptr, mutable lr0: uintptr, mutable gp: &G_inner, flags: UnwindFlags) {
    {
        let ourg = getg_inner()
        if ourg == gp and ourg == ourg.m.curg {
            throw("cannot trace user goroutine on its own stack")
        }
    }
    if pc0 == ~(0 as uintptr) and sp0 == ~(0 as uintptr) {
        if gp.syscallsp != 0 {
            pc0 = gp.syscallpc
            sp0 = gp.syscallsp
            if USES_LR {
                lr0 = 0
            }
        } else {
            pc0 = gp.sched.pc
            sp0 = gp.sched.sp
            if USES_LR {
                lr0 = gp.sched.lr
            }
        }
    }
    let mutable frame = Stkframe {}
    frame.pc = pc0
    frame.sp = sp0
    if USES_LR {
        frame.lr = lr0
    }
    if frame.pc == 0 {
        if USES_LR {
            frame.pc = *(frame.sp as unsafe::Pointer as &uintptr)
            frame.lr = 0
        } else {
            frame.pc = *(frame.sp as unsafe::Pointer as &uintptr)
            frame.sp += goarch::PTR_SIZE
        }
    }
    if GOARCH == "arm" and goarm < 7 and GOOS == "linux" and frame.pc & 0xffff0000 == 0xffff0000 {
        frame.pc = frame.lr
        frame.lr = 0
    }
    let f = findfunc(frame.pc)
    if not f.valid() {
        if flags & UNWIND_SILENT_ERRORS == 0 {
            print("runtime: g ", gp.goid, " gp=", gp, ": unknown pc ", frame.pc as hex, "\n")
            traceback_hexdump(gp.stack, &frame, 0)
        }
        if flags & (UNWIND_PRINT_ERRORS | UNWIND_SILENT_ERRORS) == 0 {
            throw("unknown pc")
        }
        *u = Unwinder {}
        return
    }
    frame.fn = f
    *u = Unwinder {
        frame: frame,
        g: gp.guintptr(),
        cx_ctxt: gp.cx_ctxt.length() - 1,
        callee_func_id: abi::FUNC_ID_NORMAL,
        flags: flags,
    }
    let is_syscall = frame.pc == pc0 and frame.sp == sp0 and pc0 == gp.syscallpc and sp0 == gp.syscallsp
    u.resolve_internal(true, is_syscall)
}

function (u: &Unwinder).valid() -> boolean {
    return u.frame.pc != 0
}

// Unwinder.resolve_internal fills in u.frame based on u.frame.fn, pc, and sp.
// innermost indicates that this is the first resolve on this stack. If
// innermost is set, isSyscall indicates that the PC/SP was retrieved from
// gp.syscall*; this is otherwise ignored.
// On entry, u.frame contains:
// - fn is the running function.
// - pc is the PC in the running function.
// - sp is the stack pointer at that program counter.
// - For the innermost frame on LR machines, lr is the program counter that called fn.
// On return, u.frame contains:
// - fp is the stack pointer of the caller.
// - lr is the program counter that called fn.
// - varp, argp, and continpc are populated for the current frame.
// If fn is a stack-jumping function, resolveInternal can change the entire
// frame state to follow that stack jump.
// This is internal to unwinder.
// is_cx_callback reports whether f is the runtime.cxcallback trampoline.
// The bootstrap linker may classify it as FUNC_ID_NORMAL after the cgo->cx
// rename, so also match by name.
function is_cx_callback(f: FuncInfo) -> boolean {
    return f.func_field.func_id == abi::FUNC_ID_CXCALLBACK or funcname(f) == "runtime.cxcallback"
}

function (mutable u: &Unwinder).resolve_internal(innermost: boolean, is_syscall: boolean) {
    let mutable frame = &u.frame
    let mutable gp = u.g.ptr()
    let mutable f = frame.fn
    if f.func_field.pcsp == 0 {
        u.finish_internal()
        return
    }
    let mutable flag = f.func_field.flag
    if is_cx_callback(f) {
        flag &= ~(abi::FUNC_FLAG_SP_WRITE as abi::FuncFlag)
    }
    if is_syscall {
        flag &= ~(abi::FUNC_FLAG_SP_WRITE as abi::FuncFlag)
    }
    if frame.fp == 0 {
        if u.flags & UNWIND_JUMP_STACK != 0 and gp == gp.m.g0 and gp.m.curg != nil and gp.m.curg.m == gp.m {
            when f.func_field.func_id is {
                abi::FUNC_ID_MORESTACK => {
                    gp = gp.m.curg
                    u.g.set(gp)
                    frame.pc = gp.sched.pc
                    frame.fn = findfunc(frame.pc)
                    f = frame.fn
                    flag = f.func_field.flag
                    frame.lr = gp.sched.lr
                    frame.sp = gp.sched.sp
                    u.cx_ctxt = gp.cx_ctxt.length() - 1
                }
                abi::FUNC_ID_SYSTEMSTACK => {
                    if USES_LR and funcspdelta(f, frame.pc) == 0 {
                        flag &= ~(abi::FUNC_FLAG_SP_WRITE as abi::FuncFlag)
                        break
                    }
                    gp = gp.m.curg
                    u.g.set(gp)
                    frame.sp = gp.sched.sp
                    u.cx_ctxt = gp.cx_ctxt.length() - 1
                    flag &= ~(abi::FUNC_FLAG_SP_WRITE as abi::FuncFlag)
                }
            }
        }
        frame.fp = frame.sp + (funcspdelta(f, frame.pc) as uintptr)
        if not USES_LR {
            frame.fp += goarch::PTR_SIZE
        }
    }
    if flag & abi::FUNC_FLAG_TOP_FRAME != 0 {
        frame.lr = 0
    } else if flag & abi::FUNC_FLAG_SP_WRITE != 0 and (not innermost or u.flags & (UNWIND_PRINT_ERRORS | UNWIND_SILENT_ERRORS) != 0) {
        if u.flags & (UNWIND_PRINT_ERRORS | UNWIND_SILENT_ERRORS) == 0 and not innermost {
            println("traceback: unexpected SPWRITE function", funcname(f))
            throw("traceback")
        }
        frame.lr = 0
    } else {
        let mutable lr_ptr: uintptr = 0
        if USES_LR {
            if (innermost and frame.sp < frame.fp) or frame.lr == 0 {
                lr_ptr = frame.sp
                frame.lr = *(lr_ptr as unsafe::Pointer as &uintptr)
            }
        } else {
            if frame.lr == 0 {
                lr_ptr = frame.fp - goarch::PTR_SIZE
                frame.lr = *(lr_ptr as unsafe::Pointer as &uintptr)
            }
        }
    }
    frame.varp = frame.fp
    if not USES_LR {
        frame.varp -= goarch::PTR_SIZE
    }
    if frame.varp > frame.sp and FRAMEPOINTER_ENABLED {
        frame.varp -= goarch::PTR_SIZE
    }
    frame.argp = frame.fp + sys::MIN_FRAME_SIZE
    frame.continpc = frame.pc
    if u.callee_func_id == abi::FUNC_ID_SIGPANIC {
        if frame.fn.func_field.deferreturn != 0 {
            frame.continpc = frame.fn.entry() + (frame.fn.func_field.deferreturn as uintptr) + 1
        } else {
            frame.continpc = 0
        }
    }
}

//x:linkname is_injected_call runtime.isInjectedCall
function is_injected_call(id: abi::FuncID) -> boolean {
    return id == abi::FUNC_ID_SIGPANIC or id == abi::FUNC_ID_ASYNC_PREEMPT or id == abi::FUNC_ID_DEBUG_CALL_V2
}

function (mutable u: &Unwinder).next() {
    let mutable frame = &u.frame
    let mutable f = frame.fn
    let gp = u.g.ptr()
    if frame.lr == 0 {
        u.finish_internal()
        return
    }
    let flr = findfunc(frame.lr)
    if not flr.valid() {
        let fail = u.flags & (UNWIND_PRINT_ERRORS | UNWIND_SILENT_ERRORS) == 0
        let mutable do_print = u.flags & UNWIND_SILENT_ERRORS == 0
        if do_print and gp.m != nil and gp.m.incx and f.func_field.func_id == abi::FUNC_ID_SIGPANIC {
            do_print = false
        }
        if fail or do_print {
            print("runtime: g ", gp.goid, ": unexpected return pc for ", funcname(f), " called from ", frame.lr as hex, "\n")
            traceback_hexdump(gp.stack, frame, 0)
        }
        if fail {
            throw("unknown caller pc")
        }
        frame.lr = 0
        u.finish_internal()
        return
    }
    if frame.pc == frame.lr and frame.sp == frame.fp {
        print("runtime: traceback stuck. pc=", frame.pc as hex, " sp=", frame.sp as hex, "\n")
        traceback_hexdump(gp.stack, frame, frame.sp)
        throw("traceback stuck")
    }
    let injected_call = is_injected_call(f.func_field.func_id)
    if injected_call {
        u.flags |= UNWIND_TRAP
    } else {
        u.flags &= ~(UNWIND_TRAP as UnwindFlags)
    }
    u.callee_func_id = f.func_field.func_id
    frame.fn = flr
    frame.pc = frame.lr
    frame.lr = 0
    frame.sp = frame.fp
    frame.fp = 0
    if USES_LR and injected_call {
        let x = *(frame.sp as unsafe::Pointer as &uintptr)
        frame.sp += align_up_inner(sys::MIN_FRAME_SIZE, sys::STACK_ALIGN)
        f = findfunc(frame.pc)
        frame.fn = f
        if not f.valid() {
            frame.pc = x
        } else if funcspdelta(f, frame.pc) == 0 {
            frame.lr = x
        }
    }
    u.resolve_internal(false, false)
}

// Unwinder.finish_internal is an unwinder-internal helper called after the stack has been
// exhausted. It sets the unwinder to an invalid state and checks that it
// successfully unwound the entire stack.
function (mutable u: &Unwinder).finish_internal() {
    u.frame.pc = 0
    let gp = u.g.ptr()
    if u.flags & (UNWIND_PRINT_ERRORS | UNWIND_SILENT_ERRORS) == 0 and u.frame.sp != gp.stktopsp {
        print("runtime: g", gp.goid, ": frame.sp=", u.frame.sp as hex, " top=", gp.stktopsp as hex, "\n")
        print("\tstack=[", gp.stack.lo as hex, "-", gp.stack.hi as hex, "\n")
        throw("traceback did not unwind completely")
    }
}

// Unwinder.sym_pc returns the PC that should be used for symbolizing the current frame.
// Specifically, this is the PC of the last instruction executed in this frame.
// If this frame did a normal call, then frame.pc is a return PC, so this will
// return frame.pc-1, which points into the CALL instruction. If the frame was
// interrupted by a signal (e.g., profiler, segv, etc) then frame.pc is for the
// trapped instruction, so this returns frame.pc. See issue #34123. Finally,
// frame.pc can be at function entry when the frame is initialized without
// actually running code, like in runtime.mstart, in which case this returns
// frame.pc because that's the best we can do.
function (u: &Unwinder).sym_pc() -> uintptr {
    if u.flags & UNWIND_TRAP == 0 and u.frame.pc > u.frame.fn.entry() {
        return u.frame.pc - 1
    }
    return u.frame.pc
}

// Unwinder.cx_callers populates pcBuf with the cx callers of the current frame using
// the registered cx unwinder. It returns the number of PCs written to pcBuf.
// If the current frame is not a cx frame or if there's no registered cx
// unwinder, it returns 0.
function (mutable u: &Unwinder).cx_callers(pc_buf: [uintptr]) -> integer {
    if not cx_traceback_available() or not is_cx_callback(u.frame.fn) or u.cx_ctxt < 0 {
        return 0
    }
    let ctxt = u.g.ptr().cx_ctxt[u.cx_ctxt]
    u.cx_ctxt -= 1
    cx_context_p_cs(ctxt, pc_buf)
    for (i, pc) in pc_buf {
        if pc == 0 {
            return i
        }
    }
    return pc_buf.length()
}

//x:linkname traceback_p_cs runtime.tracebackPCs
// traceback_p_cs populates pcBuf with the return addresses for each frame from u
// and returns the number of PCs written to pcBuf. The returned PCs correspond
// to "logical frames" rather than "physical frames"; that is if A is inlined
// into B, this will still return a PCs for both A and B. This also includes PCs
// generated by the cx unwinder, if one is registered.
// If skip != 0, this skips this many logical frames.
// Callers should set the unwindSilentErrors flag on u.
function traceback_p_cs(mutable u: &Unwinder, mutable skip: integer, mutable pc_buf: [uintptr]) -> integer {
    let cx_buf: [uintptr; 32] = ([uintptr; 32])::zero()
    let mutable n = 0
    while n < pc_buf.length() and u.valid() {
        let f = u.frame.fn
        let cx_n = u.cx_callers(cx_buf[..])
        {
            let (mutable iu, mutable uf) = new_inline_unwinder(f, u.sym_pc())
            while n < pc_buf.length() and uf.valid() {
                let sf = iu.src_func(uf)
                if sf.func_id == abi::FUNC_ID_WRAPPER and elide_wrapper_calling(u.callee_func_id) {
                } else if skip > 0 {
                    skip -= 1
                } else {
                    pc_buf[n] = uf.pc + 1
                    n += 1
                }
                u.callee_func_id = sf.func_id
                uf = iu.next(uf)
            }
        }
        if skip == 0 {
            n += pc_buf[n..].copy_from(cx_buf[..<cx_n])
        }
        u.next()
    }
    return n
}

//x:linkname print_args runtime.printArgs
// print_args prints function arguments in traceback.
function print_args(f: FuncInfo, argp: unsafe::Pointer, pc: uintptr) {
    let p = funcdata(f, abi::FUNCDATA_ARG_INFO) as &[uint8; abi::TRACE_ARGS_MAX_LEN]
    if p == nil {
        return
    }
    let live_info = funcdata(f, abi::FUNCDATA_ARG_LIVE_INFO)
    let live_idx = pcdatavalue(f, abi::PCDATA_ARG_LIVE_INDEX, pc)
    let mutable start_offset = 0xff as uint8
    if live_info != nil {
        start_offset = *(live_info as &uint8)
    }
    let is_live = function(off: uint8, slot_idx: uint8) -> boolean {
        if live_info == nil or live_idx <= 0 {
            return true
        }
        if off < start_offset {
            return true
        }
        let bits = *(add(live_info, (live_idx as uintptr) + ((slot_idx / 8) as uintptr)) as &uint8)
        return bits & (1 << (slot_idx % 8)) != 0
    }
    let print1 = function(off: uint8, sz: uint8, slot_idx: uint8) {
        let mutable x = read_unaligned64_inner(add(argp, off as uintptr))
        if sz < 8 {
            let shift = 64 - sz * 8
            if goarch::BIG_ENDIAN {
                x = x >> shift
            } else {
                x = (x << shift) >> shift
            }
        }
        print(x as hex)
        if not is_live(off, slot_idx) {
            print("?")
        }
    }
    let mutable start = true
    let printcomma = function() {
        if not start {
            print(", ")
        }
    }
    let mutable pi = 0
    let mutable slot_idx = 0 as uint8
    label 'printloop:
    loop {
        let o = p[pi]
        pi += 1
        when o is {
            abi::TRACE_ARGS_END_SEQ => {
                break 'printloop
            }
            abi::TRACE_ARGS_START_AGG => {
                printcomma()
                print("{")
                start = true
                continue
            }
            abi::TRACE_ARGS_END_AGG => {
                print("}")
            }
            abi::TRACE_ARGS_DOTDOTDOT => {
                printcomma()
                print("...")
            }
            abi::TRACE_ARGS_OFFSET_TOO_LARGE => {
                printcomma()
                print("_")
            }
            _ => {
                printcomma()
                let sz = p[pi]
                pi += 1
                print1(o, sz, slot_idx)
                if o >= start_offset {
                    slot_idx += 1
                }
            }
        }
        start = false
    }
}

//x:linkname func_name_pieces_for_print_inner runtime.funcNamePiecesForPrint
// func_name_pieces_for_print_inner returns the function name for printing to the user.
// It returns five pieces so it doesn't need an allocation for string
// concatenation.
function func_name_pieces_for_print_inner(name: string) -> (string, string, string, string, string) {
    let i = bytealg::index_byte_string(name, '[')
    if i < 0 {
        return (name, "", "", "", "")
    }
    let mutable j = name.length() - 1
    while name[j] != ']' {
        j -= 1
    }
    if j <= i {
        return (name, "", "", "", "")
    }
    let interior = name[i + 1..<j]
    if bytealg::index_byte_string(interior, '[') < 0 {
        return (name[..<i], "[...]", name[j + 1..], "", "")
    }
    let mutable depth = 1
    let mutable rbr = -1
    let mutable lbr = -1
    for (k, c) in interior {
        if c == '[' {
            depth += 1
            if depth != 1 {
                continue
            }
            lbr = k
            break
        }
        if c == ']' {
            depth -= 1
            if depth < 0 {
                break
            }
            if depth != 0 {
                continue
            }
            rbr = k
        }
    }
    if depth == 1 {
        if rbr >= 0 and lbr > rbr {
            return (name[..<i], "[...]", interior[rbr + 1..<lbr], "[...]", name[j + 1..])
        }
        if rbr == -1 and lbr == -1 {
            return (name[..<i], "[...]", name[j + 1..], "", "")
        }
    }
    return (name, "", "", "", "")
}

//x:linkname func_name_for_print runtime.funcNameForPrint
// func_name_for_print returns the function name for printing to the user.
function func_name_for_print(name: string) -> string {
    let (a, b, c, d, e) = func_name_pieces_for_print_inner(name)
    return a + b + c + d + e
}

//x:linkname print_func_name runtime.printFuncName
// print_func_name prints a function name. name is the function name in
// the binary's func data table.
function print_func_name(name: string) {
    if name == "runtime.gopanic" {
        print("panic")
        return
    }
    let (a, b, c, d, e) = func_name_pieces_for_print_inner(name)
    print(a, b, c, d, e)
}

function printcreatedby(gp: &G_inner) {
    let pc = gp.gopc
    let f = findfunc(pc)
    if f.valid() and showframe(f.src_func(), gp, false, abi::FUNC_ID_NORMAL) and gp.goid != 1 {
        printcreatedby1(f, pc, gp.parent_goid)
    }
}

function printcreatedby1(f: FuncInfo, pc: uintptr, goid: uint64) {
    print("created by ")
    print_func_name(funcname(f))
    if goid != 0 {
        print(" in goroutine ", goid)
    }
    print("\n")
    let mutable tracepc = pc
    if pc > f.entry() {
        tracepc -= sys::PC_QUANTUM
    }
    let (file, line) = funcline(f, tracepc)
    print("\t", file, ":", line)
    if pc > f.entry() {
        print(" +", (pc - f.entry()) as hex)
    }
    print("\n")
}

function traceback(pc: uintptr, sp: uintptr, lr: uintptr, gp: &G_inner) {
    traceback1(pc, sp, lr, gp, 0)
}

// tracebacktrap is like traceback but expects that the PC and SP were obtained
// from a trap, not from gp->sched or gp->syscallpc/gp->syscallsp or GetCallerPC/GetCallerSP.
// Because they are from a trap instead of from a saved pair,
// the initial PC must not be rewound to the previous instruction.
// (All the saved pairs record a PC that is a return address, so we
// rewind it into the CALL instruction.)
// If gp.m.libcall{g,pc,sp} information is available, it uses that information in preference to
// the pc/sp/lr passed in.
function tracebacktrap(pc: uintptr, sp: uintptr, lr: uintptr, gp: &G_inner) {
    if gp.m.libcallsp != 0 {
        traceback1(gp.m.libcallpc, gp.m.libcallsp, 0, gp.m.libcallg.ptr(), 0)
        return
    }
    traceback1(pc, sp, lr, gp, UNWIND_TRAP)
}

function traceback1(mutable pc: uintptr, mutable sp: uintptr, lr: uintptr, mutable gp: &G_inner, mutable flags: UnwindFlags) {
    if iscx and gp.m != nil and gp.m.ncx > 0 and gp.syscallsp != 0 and gp.m.cx_callers != nil and gp.m.cx_callers[0] != 0 {
        gp.m.cx_callers_use.store(1)
        let mutable cx_callers = *gp.m.cx_callers
        gp.m.cx_callers[0] = 0
        gp.m.cx_callers_use.store(0)
        print_cx_traceback(&cx_callers)
    }
    if readgstatus(gp) & ~(GSCAN as uint32) == GSYSCALL {
        pc = gp.syscallpc
        sp = gp.syscallsp
        flags &= ~(UNWIND_TRAP as UnwindFlags)
    }
    if gp.m != nil and gp.m.vdso_sp != 0 {
        pc = gp.m.vdso_pc
        sp = gp.m.vdso_sp
        flags &= ~(UNWIND_TRAP as UnwindFlags)
    }
    flags |= UNWIND_PRINT_ERRORS
    let mutable u = Unwinder {}
    let traceback_with_runtime = function(show_runtime: boolean) -> integer {
        const MAX_INT: integer = 0x7fffffff
        u.init_at(pc, sp, lr, gp, flags)
        let (n, last_n) = traceback2(&u, show_runtime, 0, TRACEBACK_INNER_FRAMES_inner)
        if n < TRACEBACK_INNER_FRAMES_inner {
            return n
        }
        let mutable u2 = u
        let (remaining, _) = traceback2(&u, show_runtime, MAX_INT, 0)
        let elide = remaining - last_n - TRACEBACK_OUTER_FRAMES_inner
        if elide > 0 {
            print("...", elide, " frames elided...\n")
            traceback2(&u2, show_runtime, last_n + elide, TRACEBACK_OUTER_FRAMES_inner)
        } else if elide <= 0 {
            traceback2(&u2, show_runtime, last_n, TRACEBACK_OUTER_FRAMES_inner)
        }
        return n
    }
    if traceback_with_runtime(false) == 0 {
        traceback_with_runtime(true)
    }
    printcreatedby(gp)
    if gp.ancestors == nil {
        return
    }
    for ancestor in *gp.ancestors {
        print_ancestor_traceback(ancestor)
    }
}

// traceback2 prints a stack trace starting at u. It skips the first "skip"
// logical frames, after which it prints at most "max" logical frames. It
// returns n, which is the number of logical frames skipped and printed, and
// lastN, which is the number of logical frames skipped or printed just in the
// physical frame that u references.
function traceback2(mutable u: &Unwinder, show_runtime: boolean, mutable skip: integer, mutable max: integer) -> (integer, integer) {
    let mutable n: integer = 0
    let mutable last_n: integer = 0
    let commit_frame = function() -> (boolean, boolean) {
        if skip == 0 and max == 0 {
            return (false, true)
        }
        n += 1
        last_n += 1
        if skip > 0 {
            skip -= 1
            return (false, false)
        }
        max -= 1
        return (true, false)
    }
    let gp = u.g.ptr()
    let (level, _, _) = gotraceback()
    let cx_buf: [uintptr; 32] = ([uintptr; 32])::zero()
    while u.valid() {
        last_n = 0
        let f = u.frame.fn
        {
            let (mutable iu, mutable uf) = new_inline_unwinder(f, u.sym_pc())
            while uf.valid() {
                let sf = iu.src_func(uf)
                let callee = u.callee_func_id
                u.callee_func_id = sf.func_id
                if not (show_runtime or showframe(sf, gp, n == 0, callee)) {
                    uf = iu.next(uf)
                    continue
                }
                {
                    let (pr, stop) = commit_frame()
                    if stop {
                        return (n, last_n)
                    } else if not pr {
                        uf = iu.next(uf)
                        continue
                    }
                }
                let name = sf.name()
                let (file, line) = iu.file_line(uf)
                print_func_name(name)
                print("(")
                if iu.is_inlined(uf) {
                    print("...")
                } else {
                    let argp = u.frame.argp as unsafe::Pointer
                    print_args(f, argp, u.sym_pc())
                }
                print(")\n")
                print("\t", file, ":", line)
                if not iu.is_inlined(uf) {
                    if u.frame.pc > f.entry() {
                        print(" +", (u.frame.pc - f.entry()) as hex)
                    }
                    if (gp.m != nil and gp.m.throwing >= THROW_TYPE_RUNTIME and gp == gp.m.curg) or level >= 2 {
                        print(" fp=", u.frame.fp as hex, " sp=", u.frame.sp as hex, " pc=", u.frame.pc as hex)
                    }
                }
                print("\n")
                uf = iu.next(uf)
            }
        }
        {
            let cx_n = u.cx_callers(cx_buf[..])
            if cx_n > 0 {
                let mutable arg = CxSymbolizerArg {}
                let mutable any_symbolized = false
                let mutable stop = false
                for pc in cx_buf[..<cx_n] {
                    if not cx_symbolizer_available() {
                        {
                            let (pr, stop) = commit_frame()
                            if stop {
                                break
                            } else if pr {
                                print("non-Go function at pc=", pc as hex, "\n")
                            }
                        }
                    } else {
                        stop = print_one_cx_traceback(pc, commit_frame, &arg)
                        any_symbolized = true
                        if stop {
                            break
                        }
                    }
                }
                if any_symbolized {
                    arg.pc = 0
                    call_cx_symbolizer(&arg)
                }
                if stop {
                    return (n, last_n)
                }
            }
        }
        u.next()
    }
    return (n, 0)
}

//x:linkname print_ancestor_traceback runtime.printAncestorTraceback
// print_ancestor_traceback prints the traceback of the given ancestor.
// TODO: Unify this with gentraceback and CallersFrames.
function print_ancestor_traceback(ancestor: AncestorInfo) {
    print("[originating from goroutine ", ancestor.goid, "]:\n")
    for (fidx, pc) in ancestor.pcs {
        let f = findfunc(pc)
        if showfuncinfo(f.src_func(), fidx == 0, abi::FUNC_ID_NORMAL) {
            print_ancestor_traceback_func_info(f, pc)
        }
    }
    if ancestor.pcs.length() == TRACEBACK_INNER_FRAMES_inner {
        print("...additional frames elided...\n")
    }
    let f = findfunc(ancestor.gopc)
    if f.valid() and showfuncinfo(f.src_func(), false, abi::FUNC_ID_NORMAL) and ancestor.goid != 1 {
        printcreatedby1(f, ancestor.gopc, 0)
    }
}

//x:linkname print_ancestor_traceback_func_info runtime.printAncestorTracebackFuncInfo
// print_ancestor_traceback_func_info prints the given function info at a given pc
// within an ancestor traceback. The precision of this info is reduced
// due to only have access to the pcs at the time of the caller
// task being created.
function print_ancestor_traceback_func_info(f: FuncInfo, pc: uintptr) {
    let (mutable u, uf) = new_inline_unwinder(f, pc)
    let (file, line) = u.file_line(uf)
    print_func_name(u.src_func(uf).name())
    print("(...)\n")
    print("\t", file, ":", line)
    if pc > f.entry() {
        print(" +", (pc - f.entry()) as hex)
    }
    print("\n")
}

// callers_inner should be an internal detail,
// (and is almost identical to Callers),
// but widely used packages access it using linkname.
// Notable members of the hall of shame include:
// - github.com/phuslu/log
// Do not remove or change the type signature.
// See go.dev/issue/67401.
//x:linkname callers_inner runtime.callers
function callers_inner(skip: integer, pcbuf: [uintptr]) -> integer {
    let sp = sys::get_caller_sp()
    let pc = sys::get_caller_pc()
    let gp = getg_inner()
    let mutable n: integer = 0
    systemstack(function() {
        let mutable u = Unwinder {}
        u.init_at(pc, sp, 0, gp, UNWIND_SILENT_ERRORS)
        n = traceback_p_cs(&u, skip, pcbuf)
    })
    return n
}

function gcallers(gp: &G_inner, skip: integer, pcbuf: [uintptr]) -> integer {
    let mutable u = Unwinder {}
    u.init(gp, UNWIND_SILENT_ERRORS)
    return traceback_p_cs(&u, skip, pcbuf)
}

// showframe reports whether the frame with the given characteristics should
// be printed during a traceback.
function showframe(sf: SrcFunc, gp: &G_inner, first_frame: boolean, callee_id: abi::FuncID) -> boolean {
    let mp = getg_inner().m
    if mp.throwing >= THROW_TYPE_RUNTIME and gp != nil and (gp == mp.curg or gp == mp.caughtsig.ptr()) {
        return true
    }
    return showfuncinfo(sf, first_frame, callee_id)
}

// showfuncinfo reports whether a function with the given characteristics should
// be printed during a traceback.
function showfuncinfo(sf: SrcFunc, first_frame: boolean, callee_id: abi::FuncID) -> boolean {
    let (level, _, _) = gotraceback()
    if level > 1 {
        return true
    }
    if sf.func_id == abi::FUNC_ID_WRAPPER and elide_wrapper_calling(callee_id) {
        return false
    }
    if sf.func_id == abi::FUNC_ID_RUN_FINALIZERS or sf.func_id == abi::FUNC_ID_RUN_CLEANUPS {
        return true
    }
    let name = sf.name()
    if name == "runtime.gopanic" and not first_frame {
        return true
    }
    return bytealg::index_byte_string(name, '.') >= 0 and (not stringslite::has_prefix(name, "runtime.") or is_exported_runtime(name))
}

//x:linkname is_exported_runtime runtime.isExportedRuntime
// is_exported_runtime reports whether name is an exported runtime function.
// It is only for runtime functions, so ASCII A-Z is fine.
function is_exported_runtime(mutable name: string) -> boolean {
    if name == "runtime.(*Func).name" or name == "runtime.(*Func).entry" or name == "runtime.(*Func).file_line" or name == "runtime.(*Frames).next" {
        return true
    }
    let (_re_0_0, found) = stringslite::cut_prefix(name, "runtime.")
    name = _re_0_0
    if not found {
        return false
    }
    let mutable rcvr = ""
    let mutable i = name.length() - 1
    while i >= 0 and name[i] != '.' {
        i -= 1
    }
    if i >= 0 {
        rcvr = name[..<i]
        name = name[i + 1..]
        if rcvr.length() >= 3 and rcvr[0] == '(' and rcvr[1] == '*' and rcvr[rcvr.length() - 1] == ')' {
            rcvr = rcvr[2..<rcvr.length() - 1]
        }
    }
    return name.length() > 0 and 'A' <= name[0] and name[0] <= 'Z' and (rcvr.length() == 0 or ('A' <= rcvr[0] and rcvr[0] <= 'Z'))
}

//x:linkname elide_wrapper_calling runtime.elideWrapperCalling
// elide_wrapper_calling reports whether a wrapper function that called
// function id should be elided from stack traces.
function elide_wrapper_calling(id: abi::FuncID) -> boolean {
    return not (id == abi::FUNC_ID_GOPANIC or id == abi::FUNC_ID_SIGPANIC or id == abi::FUNC_ID_PANICWRAP)
}

//x:linkname g_status_strings runtime.gStatusStrings
let g_status_strings = ([string; 12]) { "idle", "runnable", "running", "syscall", "waiting", "", "dead", "", "copystack", "preempted", "leaked", "waiting for cx callback" }

function goroutineheader(gp: &G_inner) {
    let (level, _, _) = gotraceback()
    let mutable gpstatus = readgstatus(gp)
    let is_scan = gpstatus & GSCAN != 0
    gpstatus &= ~(GSCAN as uint32)
    let mutable status: string = ""
    if 0 <= gpstatus and gpstatus < g_status_strings.length() as uint32 {
        status = g_status_strings[gpstatus]
    } else {
        status = "???"
    }
    if (gpstatus == GWAITING or gpstatus == GLEAKED) and gp.waitreason != WAIT_REASON_ZERO {
        status = gp.waitreason.string()
    }
    let mutable waitfor: int64 = 0
    if (gpstatus == GWAITING or gpstatus == GSYSCALL) and gp.waitsince != 0 {
        waitfor = (nanotime_inner() - gp.waitsince) / 60e9
    }
    print("goroutine ", gp.goid)
    if (gp.m != nil and gp.m.throwing >= THROW_TYPE_RUNTIME and gp == gp.m.curg) or level >= 2 {
        print(" gp=", gp)
        if gp.m != nil {
            print(" m=", gp.m.id, " mp=", gp.m)
        } else {
            print(" m=nil")
        }
    }
    print(" [", status)
    if gpstatus == GLEAKED {
        print(" (leaked)")
    }
    if is_scan {
        print(" (scan)")
    }
    {
        let bubble = gp.bubble
        if bubble != nil and gpstatus == GWAITING and gp.waitreason.is_idle_in_synctest() and not stringslite::has_suffix(status, "(durable)") {
            print(" (durable)")
        }
    }
    if waitfor >= 1 {
        print(", ", waitfor, " minutes")
    }
    if gp.lockedm != 0 {
        print(", locked to thread")
    }
    {
        let bubble = gp.bubble
        if bubble != nil {
            print(", synctest bubble ", bubble.id)
        }
    }
    print("]")
    if gp.labels != nil and debug.tracebacklabels.load() == 1 {
        let labels = (gp.labels as &label::Set).list
        if labels.length() > 0 {
            print(" {")
            for (i, kv) in labels {
                let printq = function(s: string) {
                    if traceback_string_needs_quoting(s) {
                        print(s as quoted)
                    } else {
                        print(s)
                    }
                }
                printq(kv.key)
                print(": ")
                printq(kv.value)
                if i < labels.length() - 1 {
                    print(", ")
                }
            }
            print("}")
        }
    }
    print(":\n")
}

//x:linkname traceback_string_needs_quoting runtime.tracebackStringNeedsQuoting
function traceback_string_needs_quoting(s: string) -> boolean {
    for r in s {
        if not (('a' <= r and r <= 'z') or ('A' <= r and r <= 'Z') or ('0' <= r and r <= '9') or r == '.' or r == '/' or r == '_') {
            return true
        }
    }
    return false
}

function tracebackothers(me: &G_inner) {
    tracebacksomeothers(me, function(_: &G_inner) -> boolean {
        return true
    })
}

function tracebacksomeothers(me: &G_inner, showf: (&G_inner) -> boolean) {
    let (level, _, _) = gotraceback()
    let curgp = getg_inner().m.curg
    if curgp != nil and curgp != me {
        print("\n")
        goroutineheader(curgp)
        traceback(~(0 as uintptr), ~(0 as uintptr), 0, curgp)
    }
    for_each_g_race(function(gp: &G_inner) {
        if gp == me or gp == curgp {
            return
        }
        {
            let status = readgstatus(gp)
            if status == GDEAD or status == GDEADEXTRA {
                return
            }
        }
        if not showf(gp) {
            return
        }
        if is_system_goroutine(gp, false) and level < 2 {
            return
        }
        print("\n")
        goroutineheader(gp)
        if gp.m != getg_inner().m and readgstatus(gp) & ~(GSCAN as uint32) == GRUNNING and gp.syscallsp == 0 {
            print("\tgoroutine running on other thread; stack unavailable\n")
            printcreatedby(gp)
        } else {
            traceback(~(0 as uintptr), ~(0 as uintptr), 0, gp)
        }
    })
}

//x:linkname traceback_hexdump runtime.tracebackHexdump
// traceback_hexdump hexdumps part of stk around frame.sp and frame.fp
// for debugging purposes. If the address bad is included in the
// hexdumped range, it will mark it as well.
function traceback_hexdump(stk: Stack, frame: &Stkframe, bad: uintptr) {
    const EXPAND = 32 * goarch::PTR_SIZE
    const MAX_EXPAND = 256 * goarch::PTR_SIZE
    let mutable lo = frame.sp
    let mutable hi = frame.sp
    if frame.fp != 0 and frame.fp < lo {
        lo = frame.fp
    }
    if frame.fp != 0 and frame.fp > hi {
        hi = frame.fp
    }
    (lo, hi) = (lo - EXPAND, hi + EXPAND)
    if lo < frame.sp - MAX_EXPAND {
        lo = frame.sp - MAX_EXPAND
    }
    if hi > frame.sp + MAX_EXPAND {
        hi = frame.sp + MAX_EXPAND
    }
    if lo < stk.lo {
        lo = stk.lo
    }
    if hi > stk.hi {
        hi = stk.hi
    }
    print("stack: frame={sp:", frame.sp as hex, ", fp:", frame.fp as hex, "} stack=[", stk.lo as hex, ",", stk.hi as hex, ")\n")
    hexdump_words_inner(lo, hi - lo, function(p: uintptr, m: HexdumpMarker) {
        if p == frame.fp {
            m.start()
            println("FP")
        }
        if p == frame.sp {
            m.start()
            println("SP")
        }
        if p == bad {
            m.start()
            println("bad")
        }
    })
}

//x:linkname is_system_goroutine runtime.isSystemGoroutine
// is_system_goroutine reports whether the task g must be omitted
// in stack dumps and deadlock detector. This is any task that
// starts at a runtime.* entry point, except for runtime.main,
// runtime.handleAsyncEvent (wasm only) and sometimes
// runtime.runFinalizers/runtime.runCleanups.
// If fixed is true, any task that can vary between user and
// system (that is, the finalizer task) is considered a user
// task.
function is_system_goroutine(mutable gp: &G_inner, fixed: boolean) -> boolean {
    let f = findfunc(gp.startpc)
    if not f.valid() {
        return false
    }
    if f.func_field.func_id == abi::FUNC_ID_RUNTIME_MAIN or f.func_field.func_id == abi::FUNC_ID_COROSTART or f.func_field.func_id == abi::FUNC_ID_HANDLE_ASYNC_EVENT {
        return false
    }
    if f.func_field.func_id == abi::FUNC_ID_RUN_FINALIZERS {
        if fixed {
            return false
        }
        return fing_status.load() & FING_RUNNING_FINALIZER == 0
    }
    if f.func_field.func_id == abi::FUNC_ID_RUN_CLEANUPS {
        if fixed {
            return false
        }
        return not gp.running_cleanups.load()
    }
    return stringslite::has_prefix(funcname(f), "runtime.")
}

//x:linkname set_cx_traceback runtime.SetCxTraceback
// set_cx_traceback records three C functions to use to gather
// traceback information from C code and to convert that traceback
// information into symbolic information. These are used when printing
// stack traces for a program that uses cx.
// The traceback and context functions may be called from a signal
// handler, and must therefore use only async-signal safe functions.
// The symbolizer function may be called while the program is
// crashing, and so must be cautious about using memory.  None of the
// functions may call back into Go.
// The context function will be called with a single argument, a
// pointer to a struct:
// struct {
// Context uintptr
// }
// In C syntax, this struct will be
// struct {
// uintptr_t Context;
// };
// If the Context field is 0, the context function is being called to
// record the current traceback context. It should record in the
// Context field whatever information is needed about the current
// point of execution to later produce a stack trace, probably the
// stack pointer and PC. In this case the context function will be
// called from C code.
// If the Context field is not 0, then it is a value returned by a
// previous call to the context function. This case is called when the
// context is no longer needed; that is, when the Go code is returning
// to its C code caller. This permits the context function to release
// any associated resources.
// While it would be correct for the context function to record a
// complete a stack trace whenever it is called, and simply copy that
// out in the traceback function, in a typical program the context
// function will be called many times without ever recording a
// traceback for that context. Recording a complete stack trace in a
// call to the context function is likely to be inefficient.
// The traceback function will be called with a single argument, a
// pointer to a struct:
// struct {
// Context    uintptr
// SigContext uintptr
// Buf        *uintptr
// Max        uintptr
// }
// In C syntax, this struct will be
// struct {
// uintptr_t  Context;
// uintptr_t  SigContext;
// uintptr_t* Buf;
// uintptr_t  Max;
// };
// The Context field will be zero to gather a traceback from the
// current program execution point. In this case, the traceback
// function will be called from C code.
// Otherwise Context will be a value previously returned by a call to
// the context function. The traceback function should gather a stack
// trace from that saved point in the program execution. The traceback
// function may be called from an execution thread other than the one
// that recorded the context, but only when the context is known to be
// valid and unchanging. The traceback function may also be called
// deeper in the call stack on the same thread that recorded the
// context. The traceback function may be called multiple times with
// the same Context value; it will usually be appropriate to cache the
// result, if possible, the first time this is called for a specific
// context value.
// If the traceback function is called from a signal handler on a Unix
// system, SigContext will be the signal context argument passed to
// the signal handler (a C ucontext_t* cast to uintptr_t). This may be
// used to start tracing at the point where the signal occurred. If
// the traceback function is not called from a signal handler,
// SigContext will be zero.
// Buf is where the traceback information should be stored. It should
// be PC values, such that Buf[0] is the PC of the caller, Buf[1] is
// the PC of that function's caller, and so on.  Max is the maximum
// number of entries to store.  The function should store a zero to
// indicate the top of the stack, or that the caller is on a different
// stack, presumably a Go stack.
// Unlike runtime.Callers, the PC values returned should, when passed
// to the symbolizer function, return the file/line of the call
// instruction.  No additional subtraction is required or appropriate.
// On all platforms, the traceback function is invoked when a call from
// Go to C to Go requests a stack trace. On linux/amd64, linux/ppc64le,
// linux/arm64, and freebsd/amd64, the traceback function is also invoked
// when a signal is received by a thread that is executing a cx call.
// The traceback function should not make assumptions about when it is
// called, as future versions of Go may make additional calls.
// The symbolizer function will be called with a single argument, a
// pointer to a struct:
// struct {
// PC      uintptr // program counter to fetch information for
// File    *byte   // file name (NUL terminated)
// Lineno  uintptr // line number
// Func    *byte   // function name (NUL terminated)
// Entry   uintptr // function entry point
// More    uintptr // set non-zero if more info for this PC
// Data    uintptr // unused by runtime, available for function
// }
// In C syntax, this struct will be
// struct {
// uintptr_t PC;
// char*     File;
// uintptr_t Lineno;
// char*     Func;
// uintptr_t Entry;
// uintptr_t More;
// uintptr_t Data;
// };
// The PC field will be a value returned by a call to the traceback
// function.
// The first time the function is called for a particular traceback,
// all the fields except PC will be 0. The function should fill in the
// other fields if possible, setting them to 0/nil if the information
// is not available. The Data field may be used to store any useful
// information across calls. The More field should be set to non-zero
// if there is more information for this PC, zero otherwise. If More
// is set non-zero, the function will be called again with the same
// PC, and may return different information (this is intended for use
// with inlined functions). If More is zero, the function will be
// called with the next PC value in the traceback. When the traceback
// is complete, the function will be called once more with PC set to
// zero; this may be used to free any information. Each call will
// leave the fields of the struct set to the same values they had upon
// return, except for the PC field when the More field is zero. The
// function must not keep a copy of the struct pointer between calls.
// When calling SetCxTraceback, the version argument is the version
// number of the structs that the functions expect to receive.
// Currently this must be zero.
// The symbolizer function may be nil, in which case the results of
// the traceback function will be displayed as numbers. If the
// traceback function is nil, the symbolizer function will never be
// called. The context function may be nil, in which case the
// traceback function will only be called with the context field set
// to zero.  If the context function is nil, then calls from Go to C
// to Go will not show a traceback for the C portion of the call stack.
// SetCxTraceback should be called only once, ideally from an init function.
export function set_cx_traceback(version: integer, traceback: unsafe::Pointer, context: unsafe::Pointer, symbolizer: unsafe::Pointer) {
    if version != 0 {
        panic("unsupported version")
    }
    if (cx_traceback != nil and cx_traceback != traceback) or (cx_context != nil and cx_context != context) or (cx_symbolizer != nil and cx_symbolizer != symbolizer) {
        panic("call SetCxTraceback only once")
    }
    cx_traceback = traceback
    cx_context = context
    cx_symbolizer = symbolizer
    if cx_set_traceback_functions != nil {
        struct CxSetTracebackFunctionsArg {
            traceback: unsafe::Pointer,
            context: unsafe::Pointer,
            symbolizer: unsafe::Pointer,
        }
        let mutable arg = CxSetTracebackFunctionsArg { traceback: traceback, context: context, symbolizer: symbolizer }
        cxcall(cx_set_traceback_functions, noescape((&arg) as unsafe::Pointer))
    }
}

//x:linkname cx_traceback runtime.cxTraceback
let mutable cx_traceback: unsafe::Pointer

//x:linkname cx_context runtime.cxContext
let mutable cx_context: unsafe::Pointer

//x:linkname cx_symbolizer runtime.cxSymbolizer
let mutable cx_symbolizer: unsafe::Pointer

//x:linkname cx_traceback_available runtime.cxTracebackAvailable
function cx_traceback_available() -> boolean {
    return cx_traceback != nil and cx_call_traceback_function != nil
}

//x:linkname cx_symbolizer_available runtime.cxSymbolizerAvailable
function cx_symbolizer_available() -> boolean {
    return cx_symbolizer != nil and cx_call_symbolizer_function != nil
}

// CxTracebackArg is the type passed to cxTraceback.
struct CxTracebackArg {
    context: uintptr,
    sig_context: uintptr,
    buf: &uintptr,
    max: uintptr,
}

// CxContextArg is the type passed to the context function.
struct CxContextArg {
    context: uintptr,
}

// CxSymbolizerArg is the type passed to cxSymbolizer.
struct CxSymbolizerArg {
    pc: uintptr,
    file: &byte,
    lineno: uintptr,
    func_name: &byte,
    entry: uintptr,
    more: uintptr,
    data: uintptr,
}

//x:linkname print_cx_traceback runtime.printCxTraceback
// print_cx_traceback prints a traceback of callers.
function print_cx_traceback(callers: &CxCallers) {
    if not cx_symbolizer_available() {
        for c in callers {
            if c == 0 {
                break
            }
            print("non-Go function at pc=", c as hex, "\n")
        }
        return
    }
    let commit_frame = function() -> (boolean, boolean) {
        return (true, false)
    }
    let mutable arg = CxSymbolizerArg {}
    for c in callers {
        if c == 0 {
            break
        }
        print_one_cx_traceback(c, commit_frame, &arg)
    }
    arg.pc = 0
    call_cx_symbolizer(&arg)
}

//x:linkname print_one_cx_traceback runtime.printOneCxTraceback
// print_one_cx_traceback prints the traceback of a single cx caller.
// This can print more than one line because of inlining.
// It returns the "stop" result of commitFrame.
// Preconditions: cxSymbolizerAvailable returns true.
function print_one_cx_traceback(pc: uintptr, commit_frame: () -> (boolean, boolean), mutable arg: &CxSymbolizerArg) -> boolean {
    arg.pc = pc
    loop {
        {
            let (pr, stop) = commit_frame()
            if stop {
                return true
            } else if not pr {
                continue
            }
        }
        call_cx_symbolizer(arg)
        if arg.func_name != nil {
            println(gostringnocopy(arg.func_name))
        } else {
            println("non-Go function")
        }
        print("\t")
        if arg.file != nil {
            print(gostringnocopy(arg.file), ":", arg.lineno, " ")
        }
        print("pc=", pc as hex, "\n")
        if arg.more == 0 {
            return false
        }
    }
}

//x:linkname call_cx_symbolizer runtime.callCxSymbolizer
// call_cx_symbolizer calls the cxSymbolizer function.
// Preconditions: cxSymbolizerAvailable returns true.
function call_cx_symbolizer(arg: &CxSymbolizerArg) {
    let mutable call = cxcall
    if panicking.load() > 0 or getg_inner().m.curg != getg_inner() {
        call = asmcxcall
    }
    if MSANENABLED {
        msanwrite(arg as unsafe::Pointer, unsafe::sizeof(CxSymbolizerArg {}))
    }
    if ASANENABLED {
        asanwrite(arg as unsafe::Pointer, unsafe::sizeof(CxSymbolizerArg {}))
    }
    call(cx_call_symbolizer_function, noescape(arg as unsafe::Pointer))
}

//x:linkname cx_context_p_cs runtime.cxContextPCs
// cx_context_p_cs gets the PC values from a cx traceback.
// Preconditions: cxTracebackAvailable returns true.
function cx_context_p_cs(ctxt: uintptr, mutable buf: [uintptr]) {
    let mutable call = cxcall
    if panicking.load() > 0 or getg_inner().m.curg != getg_inner() {
        call = asmcxcall
    }
    let mutable arg = CxTracebackArg { context: ctxt, buf: noescape((&buf[0]) as unsafe::Pointer) as &uintptr, max: buf.length() as uintptr }
    if MSANENABLED {
        msanwrite((&arg) as unsafe::Pointer, unsafe::sizeof(arg))
    }
    if ASANENABLED {
        asanwrite((&arg) as unsafe::Pointer, unsafe::sizeof(arg))
    }
    call(cx_call_traceback_function, noescape((&arg) as unsafe::Pointer))
}
