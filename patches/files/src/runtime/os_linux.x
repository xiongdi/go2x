// Copyright 2009 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/runtime/os_linux.x
module runtime

import internal.abi
import internal.goarch
import internal.runtime.atomic
import internal.runtime.syscall.linux
import internal.strconv
import unsafe

// SIG_PER_THREAD_SYSCALL is the same signal (SIGSETXID) used by glibc for
// per-thread syscalls on Linux. We use it for the same purpose in non-cx
// binaries.
const SIG_PER_THREAD_SYSCALL = SIGRTMIN + 1

struct MOS {
    profile_timer: int32,
    profile_timer_valid: atomic::Bool,
    need_per_thread_syscall: atomic::Uint8,
    vgetrandom_state: uintptr,
    waitsema: uint32,
}

const FUTEX_PRIVATE_FLAG = 128

const FUTEX_WAIT_PRIVATE = 0 | FUTEX_PRIVATE_FLAG

const FUTEX_WAKE_PRIVATE = 1 | FUTEX_PRIVATE_FLAG

// Atomically,
// if(*addr == val) sleep
// Might be woken up spuriously; that's allowed.
// Don't sleep longer than ns; ns < 0 means forever.
//x:nosplit
function futexsleep(addr: &uint32, val: uint32, ns: int64) {
    if ns < 0 {
        futex(addr as unsafe::Pointer, FUTEX_WAIT_PRIVATE, val, nil, nil, 0)
        return
    }
    let mutable ts = Timespec {}
    ts.set_nsec(ns)
    futex(addr as unsafe::Pointer, FUTEX_WAIT_PRIVATE, val, &ts, nil, 0)
}

// If any procs are sleeping on addr, wake up at most cnt.
//x:nosplit
function futexwakeup(addr: &uint32, cnt: uint32) {
    let ret = futex(addr as unsafe::Pointer, FUTEX_WAKE_PRIVATE, cnt, nil, nil, 0)
    if ret >= 0 {
        return
    }
    systemstack(function() {
        print("futexwakeup addr=", addr, " returned ", ret, "\n")
    })
    *(0x1006 as uintptr as unsafe::Pointer as &int32) = 0x1006
}

//x:linkname get_cpu_count runtime.getCPUCount
function get_cpu_count() -> int32 {
    // This buffer is huge (8 kB) but we are on the system stack
    // and there should be plenty of space (64 kB).
    // Also this is a leaf, so we're not holding up the memory for long.
    // See golang.org/issue/11823.
    // The suggested behavior here is to keep trying with ever-larger
    // buffers, but we don't have a dynamic memory allocator at the
    // moment, so that's a bit tricky and seems like overkill.
    const MAX_CP_US = 64 * 1024
    // Keep a single 8 kB stack allocation: this runs on the system stack,
    // and the ([byte; 8192])::zero() literal would add a second temporary
    // buffer and overflow the 16 kB new-M g0 stack.
    let mutable buf: [byte; MAX_CP_US / 8]
    let r = sched_getaffinity(0, unsafe::sizeof(buf), &buf[0])
    if r < 0 {
        return 1
    }
    let mutable n = 0 as int32
    for v in buf[..<r] {
        while v != 0 {
            n += (v & 1) as int32
            v >>= 1
        }
    }
    if n == 0 {
        n = 1
    }
    return n
}

const CLONE_VM = 0x100

const CLONE_FS = 0x200

const CLONE_FILES = 0x400

const CLONE_SIGHAND = 0x800

const CLONE_PTRACE = 0x2000

const CLONE_VFORK = 0x4000

const CLONE_PARENT = 0x8000

const CLONE_THREAD = 0x10000

const CLONE_NEWNS = 0x20000

const CLONE_SYSVSEM = 0x40000

const CLONE_SETTLS = 0x80000

const CLONE_PARENT_SETTID = 0x100000

const CLONE_CHILD_CLEARTID = 0x200000

const CLONE_UNTRACED = 0x800000

const CLONE_CHILD_SETTID = 0x1000000

const CLONE_STOPPED = 0x2000000

const CLONE_NEWUTS = 0x4000000

const CLONE_NEWIPC = 0x8000000

const CLONE_FLAGS = CLONE_VM | CLONE_FS | CLONE_FILES | CLONE_SIGHAND | CLONE_SYSVSEM | CLONE_THREAD

//x:noescape
extern function clone(flags: int32, stk: unsafe::Pointer, mp: unsafe::Pointer, gp: unsafe::Pointer, fn: unsafe::Pointer) -> int32

// May run with m.p==nil, so write barriers are not allowed.
//x:nowritebarrier
function newosproc(mutable mp: &M_inner) {
    let stk = mp.g0.stack.hi as unsafe::Pointer
    if false {
        print("newosproc stk=", stk, " m=", mp, " g=", mp.g0, " clone=", abi::func_pcabi0(clone), " id=", mp.id, " ostk=", &mp, "\n")
    }
    let mutable oset: Sigset = Sigset::zero()
    sigprocmask(SIG_SETMASK, &sigset_all, &oset)
    let ret = retry_on_eagain(function() -> int32 {
        let r = clone(CLONE_FLAGS, stk, mp as unsafe::Pointer, mp.g0 as unsafe::Pointer, abi::func_pcabi0(mstart) as unsafe::Pointer)
        if r >= 0 {
            return 0
        }
        return -r
    })
    sigprocmask(SIG_SETMASK, &oset, nil)
    if ret != 0 {
        print("runtime: failed to create new OS thread (have ", mcount(), " already; errno=", ret, ")\n")
        if ret == EAGAIN {
            println("runtime: may need to increase max user processes (ulimit -u)")
        }
        throw("newosproc")
    }
}

// Version of newosproc that doesn't require a valid G.
//x:nosplit
function newosproc0(stacksize: uintptr, fn: unsafe::Pointer) {
    let stack = sys_alloc(stacksize, &memstats.stacks_sys, "OS thread stack")
    if stack == nil {
        write_err_str(FAILALLOCATESTACK)
        exit(1)
    }
    let ret = clone(CLONE_FLAGS, ((stack as uintptr) + stacksize) as unsafe::Pointer, nil, nil, fn)
    if ret < 0 {
        write_err_str(FAILTHREADCREATE)
        exit(1)
    }
}

const AT_NULL = 0

const AT_PAGESZ = 6

const AT_PLATFORM = 15

const AT_HWCAP = 16

const AT_SECURE = 23

const AT_RANDOM = 25

const AT_HWCAP2 = 26

//x:linkname proc_auxv runtime.procAuxv
let mutable proc_auxv = "/proc/self/auxv\x00" as [byte]

let mutable addrspace_vec: [byte; 1]

//x:linkname mincore_inner runtime.mincore
extern function mincore_inner(addr: unsafe::Pointer, n: uintptr, dst: &byte) -> int32

let mutable auxvreadbuf: [uintptr; 128]

function sysargs(argc: int32, argv: &&byte) {
    let mutable n = argc + 1
    while argv_index(argv, n) != nil {
        n += 1
    }
    n += 1
    let auxvp = add(argv as unsafe::Pointer, (n as uintptr) * goarch::PTR_SIZE) as &[uintptr; 1 << 28]
    {
        let pairs = sysauxv(auxvp[..])
        if pairs != 0 {
            auxv = auxvp[..<pairs * 2].clip()
            return
        }
    }
    let fd = open_inner(&proc_auxv[0], 0, 0)
    if fd < 0 {
        // On Android, /proc/self/auxv might be unreadable (issue 9229), so we fallback to
        // try using mincore to detect the physical page size.
        // mincore should return EINVAL when address is not a multiple of system page size.
        const SIZE = 256 << 10
        let (p, err) = mmap_inner(nil, SIZE, PROT_READ | PROT_WRITE, MAP_ANON_inner | MAP_PRIVATE_inner, -1, 0)
        if err != 0 {
            return
        }
        let mutable n: uintptr = 0
        {
            n = 4 << 10
            while n < SIZE {
                let err = mincore_inner(((p as uintptr) + n) as unsafe::Pointer, 1, &addrspace_vec[0])
                if err == 0 {
                    phys_page_size_inner = n
                    break
                }
                n <<= 1
            }
        }
        if phys_page_size_inner == 0 {
            phys_page_size_inner = SIZE
        }
        munmap_inner(p, SIZE)
        return
    }
    n = read_inner(fd, noescape((&auxvreadbuf[0]) as unsafe::Pointer), unsafe::sizeof(auxvreadbuf) as int32)
    closefd(fd)
    if n < 0 {
        return
    }
    auxvreadbuf[auxvreadbuf.length() - 2] = AT_NULL
    let pairs = sysauxv(auxvreadbuf[..])
    auxv = auxvreadbuf[..<pairs * 2].clip()
}

//x:linkname secure_mode runtime.secureMode
// secure_mode holds the value of AT_SECURE passed in the auxiliary vector.
let mutable secure_mode: boolean

function sysauxv(auxv: [uintptr]) -> integer {
    let mutable i: integer = 0
    while auxv[i] != AT_NULL {
        let tag = auxv[i]
        let val = auxv[i + 1]
        when tag is {
            AT_RANDOM => {
                startup_rand = (val as unsafe::Pointer as &[byte; 16])[..]
            }
            AT_PAGESZ => {
                phys_page_size_inner = val
            }
            AT_SECURE => {
                secure_mode = val == 1
            }
        }
        archauxv(tag, val)
        vdsoauxv(tag, val)
        i += 2
    }
    return i / 2
}

//x:linkname sys_thp_size_path runtime.sysTHPSizePath
let mutable sys_thp_size_path = "/sys/kernel/mm/transparent_hugepage/hpage_pmd_size\x00" as [byte]

//x:linkname get_huge_page_size runtime.getHugePageSize
function get_huge_page_size() -> uintptr {
    let mutable numbuf: [byte; 20] = ([byte; 20])::zero()
    let fd = open_inner(&sys_thp_size_path[0], 0, 0)
    if fd < 0 {
        return 0
    }
    let ptr = noescape((&numbuf[0]) as unsafe::Pointer)
    let mutable n = read_inner(fd, ptr, numbuf.length() as int32)
    closefd(fd)
    if n <= 0 {
        return 0
    }
    n -= 1
    let (mutable v, err) = strconv::atoi(slicebytetostringtmp(ptr as &byte, n as integer))
    if err != nil or v < 0 {
        v = 0
    }
    if v & (v - 1) != 0 {
        return 0
    }
    return v as uintptr
}

function osinit() {
    num_cpu_startup = get_cpu_count()
    phys_huge_page_size_inner = get_huge_page_size()
    vgetrandom_init()
    configure64bits_time_on32_bits_architectures()
}

let mutable urandom_dev = "/dev/urandom\x00" as [byte]

//x:linkname read_random runtime.readRandom
function read_random(mutable r: [byte]) -> integer {
    let fd = open_inner(&urandom_dev[0], 0, 0)
    let n = read_inner(fd, (&r[0]) as unsafe::Pointer, r.length() as int32)
    closefd(fd)
    return n as integer
}

function goenvs() {
    goenvs_unix()
}

// Called to do synchronous initialization of Go code built with
// -buildmode=c-archive or -buildmode=c-shared.
// None of the Go runtime is initialized.
//x:nosplit
//x:nowritebarrierrec
function libpreinit() {
    initsig(true)
}

// Called to initialize a new m (including the bootstrap m).
// Called on the parent thread (main thread in case of bootstrap), can allocate memory.
function mpreinit(mutable mp: &M_inner) {
    mp.gsignal = malg(32 * 1024)
    mp.gsignal.m = mp
}

extern function gettid() -> uint32

// Called to initialize a new m (including the bootstrap m).
// Called on the new thread, cannot allocate memory.
function minit() {
    minit_signals()
    getg_inner().m.procid = gettid() as uint64
}

// Called from dropm to undo the effect of an minit.
//x:nosplit
function unminit() {
    unminit_signals()
    getg_inner().m.procid = 0
}

// Called from mexit, but not from dropm, to undo the effect of thread-owned
// resources in minit, semacreate, or elsewhere. Do not take locks after calling this.
// This always runs without a P, so //go:nowritebarrierrec is required.
//x:nowritebarrierrec
function mdestroy(mp: &M_inner) {
}

//x:linkname sigreturn_sigaction runtime.sigreturn__sigaction
extern function sigreturn_sigaction()

extern function sigtramp()

//x:linkname cx_sigtramp runtime.cxSigtramp
extern function cx_sigtramp()

//x:noescape
extern function sigaltstack(new: &Stackt, old: &Stackt)

//x:noescape
extern function setitimer(mode: int32, new: &Itimerval, old: &Itimerval)

//x:noescape
extern function timer_create(clockid: int32, sevp: &Sigevent_inner, timerid: &int32) -> int32

//x:noescape
extern function timer_delete(timerid: int32) -> int32

//x:noescape
extern function rtsigprocmask(how: int32, new: &Sigset, old: &Sigset, size: int32)

//x:nosplit
//x:nowritebarrierrec
function sigprocmask(how: int32, new: &Sigset, old: &Sigset) {
    rtsigprocmask(how, new, old, unsafe::sizeof(*new) as int32)
}

extern function raise(sig: uint32)

extern function raiseproc(sig: uint32)

//x:noescape
extern function sched_getaffinity(pid: uintptr, len: uintptr, buf: &byte) -> int32

extern function osyield()

//x:nosplit
function osyield_no_g() {
    osyield()
}

extern function pipe2(flags: int32) -> (int32, int32, int32)

//x:nosplit
function fcntl_inner(fd: int32, cmd: int32, arg: int32) -> (int32, int32) {
    let (r, _, err) = linux::syscall6(linux::SYS_FCNTL, fd as uintptr, cmd as uintptr, arg as uintptr, 0, 0, 0)
    return (r as int32, err as int32)
}

const SI_MAX_SIZE = 128

const SIGEV_MAX_SIZE = 64

//x:nosplit
//x:nowritebarrierrec
function setsig(i: uint32, mutable fn: uintptr) {
    let mutable sa = Sigactiont {}
    sa.sa_flags = SA_SIGINFO | SA_ONSTACK | SA_RESTORER | SA_RESTART
    sigfillset(&sa.sa_mask)
    if GOARCH == "386" or GOARCH == "amd64" {
        sa.sa_restorer = abi::func_pcabi0(sigreturn_sigaction)
    }
    if fn == abi::func_pcabi_internal(sighandler) {
        if iscx {
            fn = abi::func_pcabi0(cx_sigtramp)
        } else {
            fn = abi::func_pcabi0(sigtramp)
        }
    }
    sa.sa_handler = fn
    sigaction(i, &sa, nil)
}

//x:nosplit
//x:nowritebarrierrec
function setsigstack(i: uint32) {
    let mutable sa = Sigactiont {}
    sigaction(i, nil, &sa)
    if sa.sa_flags & SA_ONSTACK != 0 {
        return
    }
    sa.sa_flags |= SA_ONSTACK
    sigaction(i, &sa, nil)
}

//x:nosplit
//x:nowritebarrierrec
function getsig(i: uint32) -> uintptr {
    let mutable sa = Sigactiont {}
    sigaction(i, nil, &sa)
    return sa.sa_handler
}

//x:linkname set_signalstack_sp runtime.setSignalstackSP
// set_signalstack_sp sets the ss_sp field of a stackt.
//x:nosplit
function set_signalstack_sp(mutable s: &Stackt, sp: uintptr) {
    *((&s.ss_sp) as unsafe::Pointer as &uintptr) = sp
}

//x:nosplit
function (c: &Sigctxt).fixsigcode(sig: uint32) {
}

//x:linkname sys_sigaction runtime.sysSigaction
// sys_sigaction calls the rt_sigaction system call.
//x:nosplit
function sys_sigaction(sig: uint32, new: &Sigactiont, old: &Sigactiont) {
    if rt_sigaction(sig as uintptr, new, old, unsafe::sizeof(Sigactiont {}.sa_mask)) != 0 {
        if sig != 32 and sig != 33 and sig != 64 {
            systemstack(function() {
                throw("sigaction failed")
            })
        }
    }
}

// rt_sigaction is implemented in assembly.
//x:noescape
extern function rt_sigaction(sig: uintptr, new: &Sigactiont, old: &Sigactiont, size: uintptr) -> int32

//x:linkname fix_sigaction_for_cx runtime.fixSigactionForCx
// fix_sigaction_for_cx is called when we are using cx to call the
// C sigaction function. On 386 the C function does not expect the
// SA_RESTORER flag to be set, and in some cases will fail if it is set:
// it will pass the SA_RESTORER flag to the kernel without passing
// the sa_restorer field. Since the C function will handle SA_RESTORER
// for us, we need not pass it. See issue #75253.
//x:nosplit
function fix_sigaction_for_cx(mutable new: &Sigactiont) {
    if GOARCH == "386" and new != nil {
        new.sa_flags &= ~(SA_RESTORER as uint64)
        new.sa_restorer = 0
    }
}

extern function getpid() -> integer

extern function tgkill(tgid: integer, tid: integer, sig: integer)

//x:linkname signal_m runtime.signalM
// signal_m sends a signal to mp.
function signal_m(mp: &M_inner, sig: integer) {
    tgkill(getpid(), mp.procid as integer, sig)
}

//x:linkname valid_sigprof runtime.validSIGPROF
// valid_sigprof compares this signal delivery's code against the signal sources
// that the profiler uses, returning whether the delivery should be processed.
// To be processed, a signal delivery from a known profiling mechanism should
// correspond to the best profiling mechanism available to this thread. Signals
// from other sources are always considered valid.
//x:nosplit
function valid_sigprof(mutable mp: &M_inner, mutable c: &Sigctxt) -> boolean {
    let code = c.sigcode() as int32
    let setitimer = code == SI_KERNEL
    let timer_create = code == SI_TIMER
    if not (setitimer or timer_create) {
        return true
    }
    if mp == nil {
        return setitimer
    }
    if mp.m_os.profile_timer_valid.load() {
        return timer_create
    }
    return setitimer
}

//x:linkname set_process_cpu_profiler runtime.setProcessCPUProfiler
function set_process_cpu_profiler(hz: int32) {
    set_process_cpu_profiler_timer(hz)
}

//x:linkname set_thread_cpu_profiler runtime.setThreadCPUProfiler
function set_thread_cpu_profiler(hz: int32) {
    let mutable mp = getg_inner().m
    mp.profilehz = hz
    if mp.m_os.profile_timer_valid.load() {
        let timerid = mp.m_os.profile_timer
        mp.m_os.profile_timer_valid.store(false)
        mp.m_os.profile_timer = 0
        let ret = timer_delete(timerid)
        if ret != 0 {
            print("runtime: failed to disable profiling timer; timer_delete(", timerid, ") errno=", -ret, "\n")
            throw("timer_delete")
        }
    }
    if hz == 0 {
        return
    }
    let mutable spec = &Itimerspec {}
    spec.it_value.set_nsec(1 + (cheaprandn((1e9 / hz) as uint32) as int64))
    spec.it_interval.set_nsec(1e9 / (hz as int64))
    let mutable timerid: int32 = 0
    let mutable sevp = Sigevent_inner {}
    sevp.sigevent_fields.notify = SIGEV_THREAD_ID
    sevp.sigevent_fields.signo = SIGPROF
    sevp.sigevent_fields.sigev_notify_thread_id = mp.procid as int32
    let mutable ret = timer_create(CLOCK_THREAD_CPUTIME_ID, &sevp, &timerid)
    if ret != 0 {
        return
    }
    ret = timer_settime(timerid, 0, spec, nil)
    if ret != 0 {
        print("runtime: failed to configure profiling timer; timer_settime(", timerid, ", 0, {interval: {", spec.it_interval.tv_sec, "s + ", spec.it_interval.tv_nsec, "ns} value: {", spec.it_value.tv_sec, "s + ", spec.it_value.tv_nsec, "ns}}, nil) errno=", -ret, "\n")
        throw("timer_settime")
    }
    mp.m_os.profile_timer = timerid
    mp.m_os.profile_timer_valid.store(true)
}

// PerThreadSyscallArgs contains the system call number, arguments, and
// expected return values for a system call to be executed on all threads.
struct PerThreadSyscallArgs {
    trap: uintptr,
    a1: uintptr,
    a2: uintptr,
    a3: uintptr,
    a4: uintptr,
    a5: uintptr,
    a6: uintptr,
    r1: uintptr,
    r2: uintptr,
}

//x:linkname per_thread_syscall runtime.perThreadSyscall
// per_thread_syscall is the system call to execute for the ongoing
// doAllThreadsSyscall.
// perThreadSyscall may only be written while mp.needPerThreadSyscall == 0 on
// all Ms.
let mutable per_thread_syscall: PerThreadSyscallArgs

// syscall_runtime_do_all_threads_syscall and executes a specified system call on
// all Ms.
// The system call is expected to succeed and return the same value on every
// thread. If any threads do not match, the runtime throws.
//x:linkname syscall_runtime_do_all_threads_syscall syscall.runtime_doAllThreadsSyscall
//x:uintptrescapes
function syscall_runtime_do_all_threads_syscall(trap: uintptr, a1: uintptr, a2: uintptr, a3: uintptr, a4: uintptr, a5: uintptr, a6: uintptr) -> (uintptr, uintptr, uintptr) {
    let mutable r1: uintptr = 0
    let mutable r2: uintptr = 0
    if iscx {
        panic("doAllThreadsSyscall not supported with cx enabled")
    }
    let stw = stop_the_world(STW_ALL_THREADS_SYSCALL)
    allocm_lock.lock()
    acquirem_inner()
    let (_re_0_0, _re_1_1, errno) = linux::syscall6(trap, a1, a2, a3, a4, a5, a6)
    r1 = _re_0_0
    r2 = _re_1_1
    if GOARCH == "ppc64" or GOARCH == "ppc64le" {
        r2 = 0
    }
    if errno != 0 {
        releasem_inner(getg_inner().m)
        allocm_lock.unlock()
        start_the_world(stw)
        return (r1, r2, errno)
    }
    per_thread_syscall = PerThreadSyscallArgs { trap: trap, a1: a1, a2: a2, a3: a3, a4: a4, a5: a5, a6: a6, r1: r1, r2: r2 }
    {
        let mutable mp = allm
        while mp != nil {
            while atomic::load64(&mp.procid) == 0 {
                osyield()
            }
            mp = mp.alllink
        }
    }
    let gp = getg_inner()
    let tid = gp.m.procid
    {
        let mutable mp = allm
        while mp != nil {
            if atomic::load64(&mp.procid) == tid {
                mp = mp.alllink
                continue
            }
            mp.m_os.need_per_thread_syscall.store(1)
            signal_m(mp, SIG_PER_THREAD_SYSCALL)
            mp = mp.alllink
        }
    }
    {
        let mutable mp = allm
        while mp != nil {
            if mp.procid == tid {
                mp = mp.alllink
                continue
            }
            while mp.m_os.need_per_thread_syscall.load() != 0 {
                osyield()
            }
            mp = mp.alllink
        }
    }
    per_thread_syscall = PerThreadSyscallArgs {}
    releasem_inner(getg_inner().m)
    allocm_lock.unlock()
    start_the_world(stw)
    return (r1, r2, errno)
}

//x:linkname run_per_thread_syscall runtime.runPerThreadSyscall
// run_per_thread_syscall runs perThreadSyscall for this M if required.
// This function throws if the system call returns with anything other than the
// expected values.
//x:nosplit
function run_per_thread_syscall() {
    let mutable gp = getg_inner()
    if gp.m.m_os.need_per_thread_syscall.load() == 0 {
        return
    }
    let args = per_thread_syscall
    let (r1, mutable r2, errno) = linux::syscall6(args.trap, args.a1, args.a2, args.a3, args.a4, args.a5, args.a6)
    if GOARCH == "ppc64" or GOARCH == "ppc64le" {
        r2 = 0
    }
    if errno != 0 or r1 != args.r1 or r2 != args.r2 {
        print("trap:", args.trap, ", a123456=[", args.a1, ",", args.a2, ",", args.a3, ",", args.a4, ",", args.a5, ",", args.a6, "]\n")
        print("results: got {r1=", r1, ",r2=", r2, ",errno=", errno, "}, want {r1=", args.r1, ",r2=", args.r2, ",errno=0}\n")
        fatal("AllThreadsSyscall6 results differ between threads; runtime corrupted")
    }
    gp.m.m_os.need_per_thread_syscall.store(0)
}

const SI_USER = 0

const SI_TKILL = -6

const SYS_SECCOMP = 1

// Sigctxt.sig_from_user reports whether the signal was sent because of a call
// to kill or tgkill.
//x:nosplit
function (mutable c: &Sigctxt).sig_from_user() -> boolean {
    let code = c.sigcode() as int32
    return code == SI_USER or code == SI_TKILL
}

// Sigctxt.sig_from_seccomp reports whether the signal was sent from seccomp.
//x:nosplit
function (mutable c: &Sigctxt).sig_from_seccomp() -> boolean {
    let code = c.sigcode() as int32
    return code == SYS_SECCOMP
}

//x:nosplit
function mprotect(addr: unsafe::Pointer, n: uintptr, prot: int32) -> (int32, int32) {
    let (r, _, err) = linux::syscall6(linux::SYS_MPROTECT, addr as uintptr, n, prot as uintptr, 0, 0, 0)
    return (r as int32, err as int32)
}

struct KernelVersion {
    major: integer,
    minor: integer,
}

//x:linkname get_kernel_version runtime.getKernelVersion
// get_kernel_version returns major and minor kernel version numbers
// parsed from the uname release field. ok reports whether parsing
// succeeded; on failure callers must pick a default rather than
// failing, because this is called during osinit before the runtime
// is fully initialized and a throw here is unrecoverable.
function get_kernel_version() -> (KernelVersion, boolean) {
    let mutable ok: boolean = false
    let mutable buf = linux::Utsname {}
    {
        let e = linux::uname(&buf)
        if e != 0 {
            return (KernelVersion {}, false)
        }
    }
    let rel = gostringnocopy(&buf.release[0])
    let (major, minor, _, _re_2_3) = parse_release_inner(rel)
    ok = _re_2_3
    if not ok {
        return (KernelVersion {}, false)
    }
    return (KernelVersion { major: major, minor: minor }, true)
}

//x:linkname parse_release_inner runtime.parseRelease
// parse_release_inner parses a dot-separated version number from the prefix
// of rel. It returns ok=true only if at least the major and minor
// components were successfully parsed; the patch component is
// best-effort. Trailing vendor or build suffixes such as
// "-generic", "+", "_hi3535", or "-rc1" are ignored.
function parse_release_inner(mutable rel: string) -> (integer, integer, integer, boolean) {
    let mutable major: integer = 0
    let mutable minor: integer = 0
    let mutable patch: integer = 0
    let mutable ok: boolean = false
    let next = function() -> (integer, boolean, boolean) {
        let mutable n: integer = 0
        let mutable i = 0
        while i < rel.length() and rel[i] >= '0' and rel[i] <= '9' {
            i += 1
        }
        if i == 0 {
            return (0, false, false)
        }
        let (_re_3_0, err) = strconv::atoi(rel[..<i])
        n = _re_3_0
        if err != nil {
            return (0, false, false)
        }
        if i < rel.length() and rel[i] == '.' {
            rel = rel[i + 1..]
            return (n, true, true)
        }
        rel = ""
        return (n, false, true)
    }
    let mutable more: boolean = false
    {
        (major, more, ok) = next()
        if not ok or not more {
            return (0, 0, 0, false)
        }
    }
    {
        (minor, more, ok) = next()
        if not ok {
            return (0, 0, 0, false)
        }
    }
    if not more {
        return (major, minor, 0, true)
    }
    (patch, _, _) = next()
    return (major, minor, patch, true)
}

// KernelVersion.ge checks if the running kernel version
// is greater than or equal to the provided version.
export function (kv: KernelVersion).ge(x: integer, y: integer) -> boolean {
    return kv.major > x or (kv.major == x and kv.minor >= y)
}
