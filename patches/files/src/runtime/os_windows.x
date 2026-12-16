// Copyright 2009 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/runtime/os_windows.x
module runtime

import internal.abi
import internal.runtime.atomic
import internal.runtime.sys
import internal.runtime.syscall.windows
import unsafe

// TODO(brainman): should not need those
const NSIG = 65

type StdFunction = unsafe::Pointer

//x:linkname add_vectored_continue_handler runtime._AddVectoredContinueHandler
// Following syscalls are available on every Windows PC.
// All these variables are set by the Windows executable
// loader before the Go program starts.
let mutable add_vectored_continue_handler: StdFunction

//x:linkname add_vectored_exception_handler runtime._AddVectoredExceptionHandler
let mutable add_vectored_exception_handler: StdFunction

//x:linkname close_handle runtime._CloseHandle
let mutable close_handle: StdFunction

//x:linkname create_event_a runtime._CreateEventA
let mutable create_event_a: StdFunction

//x:linkname create_io_completion_port runtime._CreateIoCompletionPort
let mutable create_io_completion_port: StdFunction

//x:linkname create_thread runtime._CreateThread
let mutable create_thread: StdFunction

//x:linkname create_waitable_timer_a runtime._CreateWaitableTimerA
let mutable create_waitable_timer_a: StdFunction

//x:linkname create_waitable_timer_ex_w runtime._CreateWaitableTimerExW
let mutable create_waitable_timer_ex_w: StdFunction

//x:linkname duplicate_handle runtime._DuplicateHandle
let mutable duplicate_handle: StdFunction

//x:linkname exit_process runtime._ExitProcess
let mutable exit_process: StdFunction

//x:linkname free_environment_strings_w runtime._FreeEnvironmentStringsW
let mutable free_environment_strings_w: StdFunction

//x:linkname get_console_mode runtime._GetConsoleMode
let mutable get_console_mode: StdFunction

//x:linkname get_current_thread_id runtime._GetCurrentThreadId
let mutable get_current_thread_id: StdFunction

//x:linkname get_environment_strings_w runtime._GetEnvironmentStringsW
let mutable get_environment_strings_w: StdFunction

//x:linkname get_error_mode runtime._GetErrorMode
let mutable get_error_mode: StdFunction

//x:linkname get_proc_address runtime._GetProcAddress
let mutable get_proc_address: StdFunction

//x:linkname get_process_affinity_mask runtime._GetProcessAffinityMask
let mutable get_process_affinity_mask: StdFunction

//x:linkname get_queued_completion_status_ex runtime._GetQueuedCompletionStatusEx
let mutable get_queued_completion_status_ex: StdFunction

//x:linkname get_std_handle runtime._GetStdHandle
let mutable get_std_handle: StdFunction

//x:linkname get_system_directory_a runtime._GetSystemDirectoryA
let mutable get_system_directory_a: StdFunction

//x:linkname get_system_info runtime._GetSystemInfo
let mutable get_system_info: StdFunction

//x:linkname get_thread_context runtime._GetThreadContext
let mutable get_thread_context: StdFunction

//x:linkname is_processor_feature_present runtime._IsProcessorFeaturePresent
let mutable is_processor_feature_present: StdFunction

//x:linkname set_thread_context runtime._SetThreadContext
let mutable set_thread_context: StdFunction

//x:linkname load_library_ex_w runtime._LoadLibraryExW
let mutable load_library_ex_w: StdFunction

//x:linkname post_queued_completion_status runtime._PostQueuedCompletionStatus
let mutable post_queued_completion_status: StdFunction

//x:linkname query_performance_counter runtime._QueryPerformanceCounter
let mutable query_performance_counter: StdFunction

//x:linkname query_performance_frequency runtime._QueryPerformanceFrequency
let mutable query_performance_frequency: StdFunction

//x:linkname raise_fail_fast_exception runtime._RaiseFailFastException
let mutable raise_fail_fast_exception: StdFunction

//x:linkname resume_thread runtime._ResumeThread
let mutable resume_thread: StdFunction

//x:linkname rtl_lookup_function_entry runtime._RtlLookupFunctionEntry
let mutable rtl_lookup_function_entry: StdFunction

//x:linkname rtl_virtual_unwind runtime._RtlVirtualUnwind
let mutable rtl_virtual_unwind: StdFunction

//x:linkname set_console_ctrl_handler runtime._SetConsoleCtrlHandler
let mutable set_console_ctrl_handler: StdFunction

//x:linkname set_error_mode runtime._SetErrorMode
let mutable set_error_mode: StdFunction

//x:linkname set_event runtime._SetEvent
let mutable set_event: StdFunction

//x:linkname set_process_priority_boost runtime._SetProcessPriorityBoost
let mutable set_process_priority_boost: StdFunction

//x:linkname set_thread_priority runtime._SetThreadPriority
let mutable set_thread_priority: StdFunction

//x:linkname set_unhandled_exception_filter runtime._SetUnhandledExceptionFilter
let mutable set_unhandled_exception_filter: StdFunction

//x:linkname set_waitable_timer runtime._SetWaitableTimer
let mutable set_waitable_timer: StdFunction

//x:linkname suspend_thread runtime._SuspendThread
let mutable suspend_thread: StdFunction

//x:linkname switch_to_thread runtime._SwitchToThread
let mutable switch_to_thread: StdFunction

//x:linkname tls_alloc runtime._TlsAlloc
let mutable tls_alloc: StdFunction

//x:linkname virtual_alloc runtime._VirtualAlloc
let mutable virtual_alloc: StdFunction

//x:linkname virtual_free runtime._VirtualFree
let mutable virtual_free: StdFunction

//x:linkname virtual_query runtime._VirtualQuery
let mutable virtual_query: StdFunction

//x:linkname wait_for_single_object runtime._WaitForSingleObject
let mutable wait_for_single_object: StdFunction

//x:linkname wait_for_multiple_objects runtime._WaitForMultipleObjects
let mutable wait_for_multiple_objects: StdFunction

//x:linkname wer_get_flags runtime._WerGetFlags
let mutable wer_get_flags: StdFunction

//x:linkname wer_set_flags runtime._WerSetFlags
let mutable wer_set_flags: StdFunction

//x:linkname write_console_w runtime._WriteConsoleW
let mutable write_console_w: StdFunction

//x:linkname write_file runtime._WriteFile
let mutable write_file: StdFunction

//x:linkname process_prng runtime._ProcessPrng
// Use ProcessPrng to generate cryptographically random data.
let mutable process_prng: StdFunction

//x:linkname nt_create_wait_completion_packet runtime._NtCreateWaitCompletionPacket
// Load ntdll.dll manually during startup, otherwise Mingw
// links wrong printf function to cx executable (see issue
// 12030 for details).
let mutable nt_create_wait_completion_packet: StdFunction

//x:linkname nt_associate_wait_completion_packet runtime._NtAssociateWaitCompletionPacket
let mutable nt_associate_wait_completion_packet: StdFunction

//x:linkname nt_cancel_wait_completion_packet runtime._NtCancelWaitCompletionPacket
let mutable nt_cancel_wait_completion_packet: StdFunction

//x:linkname rtl_get_current_peb runtime._RtlGetCurrentPeb
let mutable rtl_get_current_peb: StdFunction

//x:linkname rtl_get_version runtime._RtlGetVersion
let mutable rtl_get_version: StdFunction

//x:linkname time_begin_period runtime._timeBeginPeriod
// These are from non-kernel32.dll, so we prefer to LoadLibraryEx them.
let mutable time_begin_period: StdFunction

//x:linkname time_end_period runtime._timeEndPeriod
let mutable time_end_period: StdFunction

let bcryptprimitivesdll = ([uint16; 21]) { 'b', 'c', 'r', 'y', 'p', 't', 'p', 'r', 'i', 'm', 'i', 't', 'i', 'v', 'e', 's', '.', 'd', 'l', 'l', 0 }

let ntdlldll = ([uint16; 10]) { 'n', 't', 'd', 'l', 'l', '.', 'd', 'l', 'l', 0 }

let powrprofdll = ([uint16; 13]) { 'p', 'o', 'w', 'r', 'p', 'r', 'o', 'f', '.', 'd', 'l', 'l', 0 }

let winmmdll = ([uint16; 10]) { 'w', 'i', 'n', 'm', 'm', '.', 'd', 'l', 'l', 0 }

// Function to be called by windows CreateThread
// to start new os thread.
extern function tstart_stdcall(newm: &M_inner)

// Init-time helper
extern function wintls()

struct MOS {
    std_call_info: windows::StdCallInfo,
    thread_lock: Mutex_inner,
    thread: uintptr,
    waitsema: uintptr,
    resumesema: uintptr,
    high_res_timer: uintptr,
    wait_iocp_timer: uintptr,
    wait_iocp_handle: uintptr,
    preempt_ext_lock: uint32,
}

//x:linkname open_inner runtime.open
// Stubs so tests can link correctly. These should never be called.
function open_inner(name: &byte, mode: int32, perm: int32) -> int32 {
    throw("unimplemented")
    return -1
}

function closefd(fd: int32) -> int32 {
    throw("unimplemented")
    return -1
}

//x:linkname read_inner runtime.read
function read_inner(fd: int32, p: unsafe::Pointer, n: int32) -> int32 {
    throw("unimplemented")
    return -1
}

struct Sigset {}

//x:linkname asmstdcall_addr runtime.asmstdcallAddr
let mutable asmstdcall_addr: unsafe::Pointer

type Winlibcall = windows::StdCallInfo

//x:linkname windows_findfunc runtime.windowsFindfunc
function windows_findfunc(lib: uintptr, mutable name: [byte]) -> StdFunction {
    if name[name.length() - 1] != 0 {
        throw("usage")
    }
    let f = stdcall(get_proc_address, lib, (&name[0]) as unsafe::Pointer as uintptr)
    return f as unsafe::Pointer as StdFunction
}

const MAX_PATH = 260

//x:linkname sys_directory runtime.sysDirectory
let mutable sys_directory: [byte; MAX_PATH + 1]

//x:linkname sys_directory_len runtime.sysDirectoryLen
let mutable sys_directory_len: uintptr

//x:linkname init_sys_directory runtime.initSysDirectory
function init_sys_directory() {
    let l = stdcall(get_system_directory_a, (&sys_directory[0]) as unsafe::Pointer as uintptr, (sys_directory.length() - 1) as uintptr)
    if l == 0 or l > (sys_directory.length() - 1) as uintptr {
        throw("Unable to determine system directory")
    }
    sys_directory[l] = '\\'
    sys_directory_len = l + 1
}

//x:linkname windows_get_system_directory internal/syscall/windows.GetSystemDirectory
function windows_get_system_directory() -> string {
    return unsafe::string(&sys_directory[0], sys_directory_len)
}

//x:linkname windows_load_system_lib runtime.windowsLoadSystemLib
function windows_load_system_lib(mutable name: [uint16]) -> uintptr {
    const LOAD_LIBRARY_SEARCH_SYSTEM32 = 0x00000800
    return stdcall(load_library_ex_w, (&name[0]) as unsafe::Pointer as uintptr, 0, LOAD_LIBRARY_SEARCH_SYSTEM32)
}

//x:linkname windows_query_performance_counter internal/syscall/windows.QueryPerformanceCounter
function windows_query_performance_counter() -> int64 {
    let mutable counter: int64 = 0
    stdcall(query_performance_counter, (&counter) as unsafe::Pointer as uintptr)
    return counter
}

//x:linkname windows_query_performance_frequency internal/syscall/windows.QueryPerformanceFrequency
function windows_query_performance_frequency() -> int64 {
    let mutable frequency: int64 = 0
    stdcall(query_performance_frequency, (&frequency) as unsafe::Pointer as uintptr)
    return frequency
}

//x:linknamestd cpu_is_processor_feature_present internal/cpu.isProcessorFeaturePresent
function cpu_is_processor_feature_present(processor_feature: uint32) -> boolean {
    let ret = stdcall(is_processor_feature_present, processor_feature as uintptr)
    return ret != 0
}

//x:linkname load_optional_syscalls runtime.loadOptionalSyscalls
function load_optional_syscalls() {
    let bcrypt_primitives = windows_load_system_lib(bcryptprimitivesdll[..])
    if bcrypt_primitives == 0 {
        throw("bcryptprimitives.dll not found")
    }
    process_prng = windows_findfunc(bcrypt_primitives, "ProcessPrng\000" as [byte])
    let n32 = windows_load_system_lib(ntdlldll[..])
    if n32 == 0 {
        throw("ntdll.dll not found")
    }
    nt_create_wait_completion_packet = windows_findfunc(n32, "NtCreateWaitCompletionPacket\000" as [byte])
    if nt_create_wait_completion_packet != nil {
        nt_associate_wait_completion_packet = windows_findfunc(n32, "NtAssociateWaitCompletionPacket\000" as [byte])
        if nt_associate_wait_completion_packet == nil {
            throw("NtCreateWaitCompletionPacket exists but NtAssociateWaitCompletionPacket does not")
        }
        nt_cancel_wait_completion_packet = windows_findfunc(n32, "NtCancelWaitCompletionPacket\000" as [byte])
        if nt_cancel_wait_completion_packet == nil {
            throw("NtCreateWaitCompletionPacket exists but NtCancelWaitCompletionPacket does not")
        }
    }
    rtl_get_current_peb = windows_findfunc(n32, "RtlGetCurrentPeb\000" as [byte])
    rtl_get_version = windows_findfunc(n32, "RtlGetVersion\000" as [byte])
}

//x:linkname monitor_suspend_resume runtime.monitorSuspendResume
function monitor_suspend_resume() {
    const DEVICE_NOTIFY_CALLBACK = 2
    struct DEVICE_NOTIFY_SUBSCRIBE_PARAMETERS {
        callback: uintptr,
        context: uintptr,
    }
    let powrprof = windows_load_system_lib(powrprofdll[..])
    if powrprof == 0 {
        return
    }
    let power_register_suspend_resume_notification = windows_findfunc(powrprof, "PowerRegisterSuspendResumeNotification\000" as [byte])
    if power_register_suspend_resume_notification == nil {
        return
    }
    let mutable fn: any = function(context: uintptr, change_type: uint32, setting: uintptr) -> uintptr {
        {
            let mutable mp = atomic::loadp((&allm) as unsafe::Pointer) as &M_inner
            while mp != nil {
                if mp.m_os.resumesema != 0 {
                    stdcall(set_event, mp.m_os.resumesema)
                }
                mp = mp.alllink
            }
        }
        return 0
    }
    let mutable params = DEVICE_NOTIFY_SUBSCRIBE_PARAMETERS { callback: compile_callback(*eface_of(&fn), true) }
    let mutable handle = 0 as uintptr
    stdcall(power_register_suspend_resume_notification, DEVICE_NOTIFY_CALLBACK, (&params) as unsafe::Pointer as uintptr, (&handle) as unsafe::Pointer as uintptr)
}

//x:linkname get_cpu_count runtime.getCPUCount
function get_cpu_count() -> int32 {
    let mutable mask: uintptr = 0
    let mutable sysmask: uintptr = 0
    let ret = stdcall(get_process_affinity_mask, windows::CURRENT_PROCESS, (&mask) as unsafe::Pointer as uintptr, (&sysmask) as unsafe::Pointer as uintptr)
    if ret != 0 {
        let mutable n = 0
        let maskbits = (unsafe::sizeof(mask) * 8) as integer
        {
            let mutable i = 0
            while i < maskbits {
                if mask & (1 << (i as uint)) != 0 {
                    n += 1
                }
                i += 1
            }
        }
        if n != 0 {
            return n as int32
        }
    }
    let mutable info = windows::SystemInfo {}
    stdcall(get_system_info, (&info) as unsafe::Pointer as uintptr)
    return info.number_of_processors as int32
}

//x:linkname get_page_size runtime.getPageSize
function get_page_size() -> uintptr {
    let mutable info = windows::SystemInfo {}
    stdcall(get_system_info, (&info) as unsafe::Pointer as uintptr)
    return info.page_size as uintptr
}

// in sys_windows_386.s and sys_windows_amd64.s:
extern function getlasterror() -> uint32

//x:linkname time_begin_period_ret_value_inner runtime.timeBeginPeriodRetValue
let mutable time_begin_period_ret_value_inner: uint32

// OS_RELAX_MIN_NS indicates that sysmon shouldn't osRelax if the next
// timer is less than 60 ms from now. Since osRelaxing may reduce
// timer resolution to 15.6 ms, this keeps timer error under roughly 1
// part in 4.
const OS_RELAX_MIN_NS = 60 * 1e6

//x:linkname os_relax runtime.osRelax
// os_relax is called by the scheduler when transitioning to and from
// all Ps being idle.
// Some versions of Windows have high resolution timer. For those
// versions osRelax is noop.
// For Windows versions without high resolution timer, osRelax
// adjusts the system-wide timer resolution. Go needs a
// high resolution timer while running and there's little extra cost
// if we're already using the CPU, but if all Ps are idle there's no
// need to consume extra power to drive the high-res timer.
function os_relax(relax: boolean) -> uint32 {
    if have_high_res_timer {
        return 0
    }
    if relax {
        return stdcall(time_end_period, 1) as uint32
    } else {
        return stdcall(time_begin_period, 1) as uint32
    }
}

//x:linkname have_high_res_timer runtime.haveHighResTimer
// have_high_res_timer indicates that the CreateWaitableTimerEx
// CREATE_WAITABLE_TIMER_HIGH_RESOLUTION flag is available.
let mutable have_high_res_timer = false

// have_high_res_sleep indicates that NtCreateWaitCompletionPacket
// exists and haveHighResTimer is true.
// NtCreateWaitCompletionPacket has been available since Windows 10,
// but has just been publicly documented, so some platforms, like Wine,
// doesn't support it yet.
let mutable have_high_res_sleep = false

//x:linkname create_high_res_timer runtime.createHighResTimer
// create_high_res_timer calls CreateWaitableTimerEx with
// CREATE_WAITABLE_TIMER_HIGH_RESOLUTION flag to create high
// resolution timer. createHighResTimer returns new timer
// handle or 0, if CreateWaitableTimerEx failed.
function create_high_res_timer() -> uintptr {
    return stdcall(create_waitable_timer_ex_w, 0, 0, windows::CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, windows::SYNCHRONIZE | windows::TIMER_QUERY_STATE | windows::TIMER_MODIFY_STATE)
}

//x:linkname init_high_res_timer runtime.initHighResTimer
function init_high_res_timer() {
    let h = create_high_res_timer()
    if h != 0 {
        have_high_res_timer = true
        have_high_res_sleep = nt_create_wait_completion_packet != nil
        stdcall(close_handle, h)
    } else {
        let m32 = windows_load_system_lib(winmmdll[..])
        if m32 == 0 {
            print("runtime: LoadLibraryExW failed; errno=", getlasterror(), "\n")
            throw("winmm.dll not found")
        }
        time_begin_period = windows_findfunc(m32, "timeBeginPeriod\000" as [byte])
        time_end_period = windows_findfunc(m32, "timeEndPeriod\000" as [byte])
        if time_begin_period == nil or time_end_period == nil {
            print("runtime: GetProcAddress failed; errno=", getlasterror(), "\n")
            throw("timeBegin/EndPeriod not found")
        }
    }
}

//x:linkname can_use_long_paths internal/syscall/windows.CanUseLongPaths
let mutable can_use_long_paths: boolean

//x:linkname init_long_path_support runtime.initLongPathSupport
// init_long_path_support enables long path support.
function init_long_path_support() {
    const IS_LONG_PATH_AWARE_PROCESS = 0x80
    const PEB_BIT_FIELD_OFFSET = 3
    let mutable info = windows::OSVERSIONINFOW {}
    info.os_version_info_size = unsafe::sizeof(info) as uint32
    stdcall(rtl_get_version, (&info) as unsafe::Pointer as uintptr)
    if info.major_version < 10 or (info.major_version == 10 and info.minor_version == 0 and info.build_number < 15063) {
        return
    }
    let mutable bit_field = (stdcall(rtl_get_current_peb) + PEB_BIT_FIELD_OFFSET) as unsafe::Pointer as &byte
    *bit_field |= IS_LONG_PATH_AWARE_PROCESS
    can_use_long_paths = true
}

function osinit() {
    asmstdcall_addr = windows::asm_std_call_addr() as unsafe::Pointer
    load_optional_syscalls()
    prevent_error_dialogs()
    init_exception_handler()
    init_high_res_timer()
    time_begin_period_ret_value_inner = os_relax(false)
    init_sys_directory()
    init_long_path_support()
    num_cpu_startup = get_cpu_count()
    phys_page_size_inner = get_page_size()
    stdcall(set_process_priority_boost, windows::CURRENT_PROCESS, 1)
}

//x:linkname read_random runtime.readRandom
//x:nosplit
function read_random(mutable r: [byte]) -> integer {
    let mutable n = 0
    if stdcall(process_prng, (&r[0]) as unsafe::Pointer as uintptr, r.length() as uintptr) & 0xff != 0 {
        n = r.length()
    }
    return n
}

function goenvs() {
    let strings = stdcall(get_environment_strings_w) as unsafe::Pointer
    let mutable p = (strings as &[uint16; 1 << 24])[..]
    let mutable n = 0
    {
        let mutable from = 0
        let mutable i = 0
        loop {
            if p[i] == 0 {
                if i == from {
                    break
                }
                from = i + 1
                n += 1
            }
            i += 1
        }
    }
    envs_inner = ([string])::with_length(n)
    for i in 0..<envs_inner.length() {
        envs_inner[i] = gostringw(&p[0])
        while p[0] != 0 {
            p = p[1..]
        }
        p = p[1..]
    }
    stdcall(free_environment_strings_w, strings as uintptr)
    let mutable fn: any = ctrl_handler
    let ctrl_handler_pc = compile_callback(*eface_of(&fn), true)
    stdcall(set_console_ctrl_handler, ctrl_handler_pc, 1)
    monitor_suspend_resume()
}

// exiting is set to non-zero when the process is exiting.
let mutable exiting: uint32

//x:nosplit
function exit(code: int32) {
    lock_inner(&suspend_lock)
    atomic::store(&exiting, 1)
    stdcall(exit_process, code as uintptr)
}

// write1 must be nosplit because it's used as a last resort in
// functions like badmorestackg0. In such cases, we'll always take the
// ASCII path.
//x:nosplit
function write1(fd: uintptr, buf: unsafe::Pointer, n: int32) -> int32 {
    const STD_OUTPUT_HANDLE = ~(10 as uintptr)
    const STD_ERROR_HANDLE = ~(11 as uintptr)
    let mutable handle: uintptr = 0
    when fd is {
        1 => {
            handle = stdcall(get_std_handle, STD_OUTPUT_HANDLE)
        }
        2 => {
            handle = stdcall(get_std_handle, STD_ERROR_HANDLE)
        }
        _ => {
            handle = fd
        }
    }
    let mutable is_ascii = true
    let b = (buf as &[byte; 1 << 30])[..<n]
    for x in b {
        if x >= 0x80 {
            is_ascii = false
            break
        }
    }
    if not is_ascii {
        let mutable m: uint32 = 0
        let is_console = stdcall(get_console_mode, handle, (&m) as unsafe::Pointer as uintptr) != 0
        if is_console {
            return write_console(handle, buf, n) as int32
        }
    }
    let mutable written: uint32 = 0
    stdcall(write_file, handle, buf as uintptr, n as uintptr, (&written) as unsafe::Pointer as uintptr, 0)
    return written as int32
}

//x:linkname utf16_console_back runtime.utf16ConsoleBack
let mutable utf16_console_back: [uint16; 1000]

//x:linkname utf16_console_back_lock runtime.utf16ConsoleBackLock
let mutable utf16_console_back_lock: Mutex_inner

//x:linkname write_console runtime.writeConsole
// write_console writes bufLen bytes from buf to the console File.
// It returns the number of bytes written.
function write_console(handle: uintptr, buf: unsafe::Pointer, buf_len: int32) -> integer {
    const SURR2 = (SURROGATE_MIN + SURROGATE_MAX + 1) / 2
    lock_inner(&utf16_console_back_lock)
    let mutable b = (buf as &[byte; 1 << 30])[..<buf_len]
    let s = *((&b) as unsafe::Pointer as &string)
    let mutable utf16tmp = utf16_console_back[..]
    let total = s.length()
    let mutable w = 0
    for r in s {
        if w >= utf16tmp.length() - 2 {
            write_console_utf16(handle, utf16tmp[..<w])
            w = 0
        }
        if r < 0x10000 {
            utf16tmp[w] = r as uint16
            w += 1
        } else {
            r -= 0x10000
            utf16tmp[w] = SURROGATE_MIN + (((r >> 10) as uint16) & 0x3ff)
            utf16tmp[w + 1] = SURR2 + ((r as uint16) & 0x3ff)
            w += 2
        }
    }
    write_console_utf16(handle, utf16tmp[..<w])
    unlock_inner(&utf16_console_back_lock)
    return total
}

//x:linkname write_console_utf16 runtime.writeConsoleUTF16
// write_console_utf16 is the dedicated windows calls that correctly prints
// to the console regardless of the current code page. Input is utf-16 code points.
// The handle must be a console handle.
function write_console_utf16(handle: uintptr, mutable b: [uint16]) {
    let l = b.length() as uint32
    if l == 0 {
        return
    }
    let mutable written: uint32 = 0
    stdcall(write_console_w, handle, (&b[0]) as unsafe::Pointer as uintptr, l as uintptr, (&written) as unsafe::Pointer as uintptr, 0)
    return
}

//x:nosplit
function semasleep(ns: int64) -> int32 {
    const WAIT_ABANDONED = 0x00000080
    const WAIT_OBJECT_0 = 0x00000000
    const WAIT_TIMEOUT = 0x00000102
    const WAIT_FAILED = 0xFFFFFFFF
    let mutable result: uintptr = 0
    if ns < 0 {
        result = stdcall(wait_for_single_object, getg_inner().m.m_os.waitsema, windows::INFINITE as uintptr)
    } else {
        let start = nanotime_inner()
        let mutable elapsed = 0 as int64
        loop {
            let mutable ms = (ns - elapsed) / 1000000
            if ms == 0 {
                ms = 1
            }
            result = stdcall(wait_for_multiple_objects, 2, (&([uintptr; 2]) { getg_inner().m.m_os.waitsema, getg_inner().m.m_os.resumesema }) as unsafe::Pointer as uintptr, 0, ms as uintptr)
            if result != WAIT_OBJECT_0 + 1 {
                break
            }
            elapsed = nanotime_inner() - start
            if elapsed >= ns {
                return -1
            }
        }
    }
    when result is {
        WAIT_OBJECT_0 => {
            return 0
        }
        WAIT_TIMEOUT => {
            return -1
        }
        WAIT_ABANDONED => {
            systemstack(function() {
                throw("runtime.semasleep wait_abandoned")
            })
        }
        WAIT_FAILED => {
            systemstack(function() {
                print("runtime: waitforsingleobject wait_failed; errno=", getlasterror(), "\n")
                throw("runtime.semasleep wait_failed")
            })
        }
        _ => {
            systemstack(function() {
                print("runtime: waitforsingleobject unexpected; result=", result, "\n")
                throw("runtime.semasleep unexpected")
            })
        }
    }
    return -1
}

//x:nosplit
function semawakeup(mp: &M_inner) {
    if stdcall(set_event, mp.m_os.waitsema) == 0 {
        systemstack(function() {
            print("runtime: setevent failed; errno=", getlasterror(), "\n")
            throw("runtime.semawakeup")
        })
    }
}

//x:nosplit
function semacreate(mutable mp: &M_inner) {
    if mp.m_os.waitsema != 0 {
        return
    }
    mp.m_os.waitsema = stdcall(create_event_a, 0, 0, 0, 0)
    if mp.m_os.waitsema == 0 {
        systemstack(function() {
            print("runtime: createevent failed; errno=", getlasterror(), "\n")
            throw("runtime.semacreate")
        })
    }
    mp.m_os.resumesema = stdcall(create_event_a, 0, 0, 0, 0)
    if mp.m_os.resumesema == 0 {
        systemstack(function() {
            print("runtime: createevent failed; errno=", getlasterror(), "\n")
            throw("runtime.semacreate")
        })
        stdcall(close_handle, mp.m_os.waitsema)
        mp.m_os.waitsema = 0
    }
}

// May run with m.p==nil, so write barriers are not allowed.
//x:nowritebarrierrec
function newosproc(mp: &M_inner) {
    let mutable thandle: uintptr = 0
    let mutable err: uint32 = 0
    systemstack(function() {
        (thandle, err) = create_thread_inner(0, abi::func_pcabi0(tstart_stdcall) as unsafe::Pointer, mp as unsafe::Pointer)
    })
    if thandle == 0 {
        if atomic::load(&exiting) != 0 {
            lock_inner(&deadlock)
            lock_inner(&deadlock)
        }
        print("runtime: failed to create new OS thread (have ", mcount(), " already; errno=", err, ")\n")
        throw("runtime.newosproc")
    }
    stdcall(close_handle, thandle)
}

// Used by the C library build mode. On Linux this function would allocate a
// stack, but that's not necessary for Windows. No stack guards are present
// and the GC has not been initialized, so write barriers will fail.
//x:nowritebarrierrec
//x:nosplit
function newosproc0(stacksize: uintptr, fn: unsafe::Pointer) {
    let (thandle, err) = create_thread_inner(stacksize, fn, nil)
    if thandle == 0 {
        print("runtime: failed to create new OS thread (errno=", err, ")\n")
        throw("runtime: failed to create new OS thread\n")
    }
    stdcall_no_g(close_handle, thandle)
}

//x:linkname create_thread_inner runtime.createThread
// create_thread_inner calls CreateThread to create a new thread.
//x:nowritebarrierrec
//x:nosplit
function create_thread_inner(stack_size: uintptr, fn: unsafe::Pointer, arg: unsafe::Pointer) -> (uintptr, uint32) {
    let mutable handle: uintptr = 0
    let mutable err: uint32 = 0
    for tries in 0..<20 {
        handle = stdcall_no_g(create_thread, 0, stack_size, fn as uintptr, arg as uintptr, 0, 0)
        if handle == 0 {
            err = getlasterror()
        }
        if handle == 0 and err == windows::ERROR_ACCESS_DENIED {
            usleep_no_g((tries as uint32) * 1000)
            continue
        }
        break
    }
    return (handle, err)
}

//x:nosplit
//x:nowritebarrierrec
function libpreinit() {
}

//x:linkname exit_thread runtime.exitThread
function exit_thread(wait: &atomic::Uint32) {
    throw("exitThread")
}

// Called to initialize a new m (including the bootstrap m).
// Called on the parent thread (main thread in case of bootstrap), can allocate memory.
function mpreinit(mp: &M_inner) {
}

//x:nosplit
function sigsave(p: &Sigset) {
}

//x:nosplit
function msigrestore(sigmask: Sigset) {
}

//x:linkname clear_signal_handlers runtime.clearSignalHandlers
//x:nosplit
//x:nowritebarrierrec
function clear_signal_handlers() {
}

//x:nosplit
function sigblock(exiting: boolean) {
}

// Called to initialize a new m (including the bootstrap m).
// Called on the new thread, cannot allocate Go memory.
function minit() {
    let mutable thandle: uintptr = 0
    if stdcall(duplicate_handle, windows::CURRENT_PROCESS, windows::CURRENT_THREAD, windows::CURRENT_PROCESS, (&thandle) as unsafe::Pointer as uintptr, 0, 0, windows::DUPLICATE_SAME_ACCESS) == 0 {
        print("runtime.minit: duplicatehandle failed; errno=", getlasterror(), "\n")
        throw("runtime.minit: duplicatehandle failed")
    }
    let mutable mp = getg_inner().m
    lock_inner(&mp.m_os.thread_lock)
    mp.m_os.thread = thandle
    mp.procid = stdcall(get_current_thread_id) as uint64
    if mp.m_os.high_res_timer == 0 and have_high_res_timer {
        mp.m_os.high_res_timer = create_high_res_timer()
        if mp.m_os.high_res_timer == 0 {
            print("runtime: CreateWaitableTimerEx failed; errno=", getlasterror(), "\n")
            throw("CreateWaitableTimerEx when creating timer failed")
        }
    }
    if mp.m_os.wait_iocp_handle == 0 and have_high_res_sleep {
        mp.m_os.wait_iocp_timer = create_high_res_timer()
        if mp.m_os.wait_iocp_timer == 0 {
            print("runtime: CreateWaitableTimerEx failed; errno=", getlasterror(), "\n")
            throw("CreateWaitableTimerEx when creating timer failed")
        }
        const GENERIC_ALL = 0x10000000
        let errno = stdcall(nt_create_wait_completion_packet, (&mp.m_os.wait_iocp_handle) as unsafe::Pointer as uintptr, GENERIC_ALL, 0)
        if mp.m_os.wait_iocp_handle == 0 {
            print("runtime: NtCreateWaitCompletionPacket failed; errno=", errno, "\n")
            throw("NtCreateWaitCompletionPacket failed")
        }
    }
    unlock_inner(&mp.m_os.thread_lock)
    let mutable mbi = windows::MemoryBasicInformation {}
    let res = stdcall(virtual_query, (&mbi) as unsafe::Pointer as uintptr, (&mbi) as unsafe::Pointer as uintptr, unsafe::sizeof(mbi))
    if res == 0 {
        print("runtime: VirtualQuery failed; errno=", getlasterror(), "\n")
        throw("VirtualQuery for stack base failed")
    }
    let base = mbi.allocation_base + (16 << 10)
    let mutable g0 = getg_inner()
    if base > g0.stack.hi or g0.stack.hi - base > 64 << 20 {
        print("runtime: g0 stack [", base as hex, ",", g0.stack.hi as hex, ")\n")
        throw("bad g0 stack")
    }
    g0.stack.lo = base
    g0.stackguard0 = g0.stack.lo + STACK_GUARD
    g0.stackguard1 = g0.stackguard0
    stackcheck()
}

// Called from dropm to undo the effect of an minit.
//x:nosplit
function unminit() {
    let mutable mp = getg_inner().m
    lock_inner(&mp.m_os.thread_lock)
    if mp.m_os.thread != 0 {
        stdcall(close_handle, mp.m_os.thread)
        mp.m_os.thread = 0
    }
    unlock_inner(&mp.m_os.thread_lock)
    mp.procid = 0
}

// Called from mexit, but not from dropm, to undo the effect of thread-owned
// resources in minit, semacreate, or elsewhere. Do not take locks after calling this.
// This always runs without a P, so //go:nowritebarrierrec is required.
//x:nowritebarrierrec
//x:nosplit
function mdestroy(mutable mp: &M_inner) {
    if mp.m_os.high_res_timer != 0 {
        stdcall(close_handle, mp.m_os.high_res_timer)
        mp.m_os.high_res_timer = 0
    }
    if mp.m_os.wait_iocp_timer != 0 {
        stdcall(close_handle, mp.m_os.wait_iocp_timer)
        mp.m_os.wait_iocp_timer = 0
    }
    if mp.m_os.wait_iocp_handle != 0 {
        stdcall(close_handle, mp.m_os.wait_iocp_handle)
        mp.m_os.wait_iocp_handle = 0
    }
    if mp.m_os.waitsema != 0 {
        stdcall(close_handle, mp.m_os.waitsema)
        mp.m_os.waitsema = 0
    }
    if mp.m_os.resumesema != 0 {
        stdcall(close_handle, mp.m_os.resumesema)
        mp.m_os.resumesema = 0
    }
}

// stdcall_no_g is like `stdcall` but can be called without a G.
//x:nowritebarrier
//x:nosplit
//x:uintptrkeepalive
function stdcall_no_g(fn: StdFunction, mutable args: [uintptr]...) -> uintptr {
    let mutable call = windows::StdCallInfo { fn: fn as unsafe::Pointer as uintptr, n: args.length() as uintptr }
    if args.length() > 0 {
        call.args = abi::no_escape((&args[0]) as unsafe::Pointer) as uintptr
    }
    windows::std_call(&call)
    return call.r1
}

// stdcall calls fn with the given arguments using the stdcall calling convention.
// Must be called from the system stack.
// May run during STW, so write barriers are not allowed.
//x:nowritebarrier
//x:nosplit
//x:uintptrkeepalive
function stdcall(fn: StdFunction, mutable args: [uintptr]...) -> uintptr {
    let gp = getg_inner()
    let mutable mp = gp.m
    mp.m_os.std_call_info.fn = fn as unsafe::Pointer as uintptr
    mp.m_os.std_call_info.n = args.length() as uintptr
    if args.length() > 0 {
        mp.m_os.std_call_info.args = abi::no_escape((&args[0]) as unsafe::Pointer) as uintptr
    }
    let mutable reset_libcall = false
    if mp.profilehz != 0 and mp.libcallsp == 0 {
        mp.libcallg.set(gp)
        mp.libcallpc = sys::get_caller_pc()
        mp.libcallsp = sys::get_caller_sp()
        reset_libcall = true
    }
    asmcxcall(asmstdcall_addr, (&mp.m_os.std_call_info) as unsafe::Pointer)
    if reset_libcall {
        mp.libcallsp = 0
    }
    return mp.m_os.std_call_info.r1
}

//x:nosplit
function osyield_no_g() {
    stdcall_no_g(switch_to_thread)
}

//x:nosplit
function osyield() {
    systemstack(function() {
        stdcall(switch_to_thread)
    })
}

//x:nosplit
function usleep_no_g(us: uint32) {
    let timeout = (us as uintptr) / 1000
    stdcall_no_g(wait_for_single_object, windows::INVALID_HANDLE_VALUE, timeout)
}

//x:linkname usleep_inner runtime.usleep
//x:nosplit
function usleep_inner(us: uint32) {
    systemstack(function() {
        let mutable h: uintptr = 0
        let mutable timeout: uintptr = 0
        if have_high_res_timer and getg_inner().m.m_os.high_res_timer != 0 {
            h = getg_inner().m.m_os.high_res_timer
            let mutable dt = -10 * (us as int64)
            stdcall(set_waitable_timer, h, (&dt) as unsafe::Pointer as uintptr, 0, 0, 0, 0)
            timeout = windows::INFINITE
        } else {
            h = windows::INVALID_HANDLE_VALUE
            timeout = (us as uintptr) / 1000
        }
        stdcall(wait_for_single_object, h, timeout)
    })
}

//x:linkname ctrl_handler runtime.ctrlHandler
function ctrl_handler(type_val: uint32) -> uintptr {
    let mutable s: uint32 = 0
    when type_val is {
        windows::CTRL_C_EVENT | windows::CTRL_BREAK_EVENT => {
            s = windows::SIGINT
        }
        windows::CTRL_CLOSE_EVENT | windows::CTRL_LOGOFF_EVENT | windows::CTRL_SHUTDOWN_EVENT => {
            s = windows::SIGTERM
        }
        _ => {
            return 0
        }
    }
    if sigsend(s) {
        if s == windows::SIGTERM {
            block()
        }
        return 1
    }
    return 0
}

// called from zcallback_windows_*.s to sys_windows_*.s
extern function callbackasm1()

let mutable profiletimer: uintptr

function profilem(mp: &M_inner, thread: uintptr) {
    let mutable c: &windows::Context = nil
    let mutable cbuf: [byte; unsafe::sizeof(*c) + 15] = ([byte; unsafe::sizeof(*c) + 15])::zero()
    c = (((&cbuf[15]) as unsafe::Pointer as uintptr) & ~(15 as uintptr)) as unsafe::Pointer as &windows::Context
    c.context_flags = windows::CONTEXT_CONTROL
    stdcall(get_thread_context, thread, c as unsafe::Pointer as uintptr)
    let gp = g_from_sp(mp, c.sp())
    sigprof(c.pc_inner(), c.sp(), c.lr(), gp, mp)
}

//x:linkname g_from_sp runtime.gFromSP
function g_from_sp(mp: &M_inner, sp: uintptr) -> &G_inner {
    {
        let gp = mp.g0
        if gp != nil and gp.stack.lo < sp and sp < gp.stack.hi {
            return gp
        }
    }
    {
        let gp = mp.gsignal
        if gp != nil and gp.stack.lo < sp and sp < gp.stack.hi {
            return gp
        }
    }
    {
        let gp = mp.curg
        if gp != nil and gp.stack.lo < sp and sp < gp.stack.hi {
            return gp
        }
    }
    return nil
}

//x:linkname profile_loop runtime.profileLoop
function profile_loop() {
    stdcall(set_thread_priority, windows::CURRENT_THREAD, windows::THREAD_PRIORITY_HIGHEST)
    loop {
        stdcall(wait_for_single_object, profiletimer, windows::INFINITE)
        let first = atomic::loadp((&allm) as unsafe::Pointer) as &M_inner
        {
            let mutable mp = first
            while mp != nil {
                if mp == getg_inner().m {
                    mp = mp.alllink
                    continue
                }
                lock_inner(&mp.m_os.thread_lock)
                if mp.m_os.thread == 0 or mp.profilehz == 0 or mp.blocked {
                    unlock_inner(&mp.m_os.thread_lock)
                    mp = mp.alllink
                    continue
                }
                let mutable thread: uintptr = 0
                if stdcall(duplicate_handle, windows::CURRENT_PROCESS, mp.m_os.thread, windows::CURRENT_PROCESS, (&thread) as unsafe::Pointer as uintptr, 0, 0, windows::DUPLICATE_SAME_ACCESS) == 0 {
                    print("runtime: duplicatehandle failed; errno=", getlasterror(), "\n")
                    throw("duplicatehandle failed")
                }
                unlock_inner(&mp.m_os.thread_lock)
                if stdcall(suspend_thread, thread) as int32 == -1 {
                    stdcall(close_handle, thread)
                    mp = mp.alllink
                    continue
                }
                if mp.profilehz != 0 and not mp.blocked {
                    profilem(mp, thread)
                }
                stdcall(resume_thread, thread)
                stdcall(close_handle, thread)
                mp = mp.alllink
            }
        }
    }
}

//x:linkname set_process_cpu_profiler runtime.setProcessCPUProfiler
function set_process_cpu_profiler(hz: int32) {
    if profiletimer == 0 {
        let mutable timer: uintptr = 0
        if have_high_res_timer {
            timer = create_high_res_timer()
        } else {
            timer = stdcall(create_waitable_timer_a, 0, 0, 0)
        }
        atomic::storeuintptr(&profiletimer, timer)
        newm(profile_loop, nil, -1)
    }
}

//x:linkname set_thread_cpu_profiler runtime.setThreadCPUProfiler
function set_thread_cpu_profiler(hz: int32) {
    let mutable ms = 0 as int32
    let mutable due = ~((~((1 << 63) as uint64)) as int64)
    if hz > 0 {
        ms = 1000 / hz
        if ms == 0 {
            ms = 1
        }
        due = (ms as int64) * -10000
    }
    stdcall(set_waitable_timer, profiletimer, (&due) as unsafe::Pointer as uintptr, ms as uintptr, 0, 0, 0)
    atomic::store((&getg_inner().m.profilehz) as unsafe::Pointer as &uint32, hz as uint32)
}

const PREEMPT_M_SUPPORTED_inner = true

//x:linkname suspend_lock runtime.suspendLock
// suspend_lock protects simultaneous SuspendThread operations from
// suspending each other.
let mutable suspend_lock: Mutex_inner

// THREAD_PAUSED_LOCK_RANK warns the runtime against acquiring new locks on this
// thread while it has another thread paused. The holder of this lock rank is
// effectively a signal handler for a paused thread, which may be holding
// arbitrary locks.
// The warning takes two concrete forms: First, unlock2 will see that this
// thread is holding other locks, so won't try to flush the mutex contention
// buffer (which can involve acquiring another lock). Second, builds with
// GOEXPERIMENT=staticlockranking (currently broken, https://go.dev/issue/76058)
// will report a rank violation.
// suspendLock serializes the transition into "suspended", but it's fine for
// multiple threads to be in the suspended state concurrently, with each of
// their sponsors independently using threadPausedLockRank to discourage
// themselves from acquiring new locks.
const THREAD_PAUSED_LOCK_RANK = LOCK_RANK_LEAF_RANK

//x:linkname preempt_m runtime.preemptM
function preempt_m(mutable mp: &M_inner) {
    if mp == getg_inner().m {
        throw("self-preempt")
    }
    if not atomic::cas(&mp.m_os.preempt_ext_lock, 0, 1) {
        mp.preempt_gen.add(1)
        return
    }
    lock_inner(&mp.m_os.thread_lock)
    if mp.m_os.thread == 0 {
        unlock_inner(&mp.m_os.thread_lock)
        atomic::store(&mp.m_os.preempt_ext_lock, 0)
        mp.preempt_gen.add(1)
        return
    }
    let mutable thread: uintptr = 0
    if stdcall(duplicate_handle, windows::CURRENT_PROCESS, mp.m_os.thread, windows::CURRENT_PROCESS, (&thread) as unsafe::Pointer as uintptr, 0, 0, windows::DUPLICATE_SAME_ACCESS) == 0 {
        print("runtime.preemptM: duplicatehandle failed; errno=", getlasterror(), "\n")
        throw("runtime.preemptM: duplicatehandle failed")
    }
    unlock_inner(&mp.m_os.thread_lock)
    let mutable c: &windows::Context = nil
    let mutable cbuf: [byte; unsafe::sizeof(*c) + 15] = ([byte; unsafe::sizeof(*c) + 15])::zero()
    c = (((&cbuf[15]) as unsafe::Pointer as uintptr) & ~(15 as uintptr)) as unsafe::Pointer as &windows::Context
    c.context_flags = windows::CONTEXT_CONTROL
    lock_inner(&suspend_lock)
    acquire_lock_rank_and_m(THREAD_PAUSED_LOCK_RANK)
    if stdcall(suspend_thread, thread) as int32 == -1 {
        unlock_inner(&suspend_lock)
        stdcall(close_handle, thread)
        atomic::store(&mp.m_os.preempt_ext_lock, 0)
        mp.preempt_gen.add(1)
        release_lock_rank_and_m(THREAD_PAUSED_LOCK_RANK)
        return
    }
    stdcall(get_thread_context, thread, c as unsafe::Pointer as uintptr)
    unlock_inner(&suspend_lock)
    let gp = g_from_sp(mp, c.sp())
    if gp != nil and want_async_preempt(gp) {
        {
            let (ok, resume_pc) = is_async_safe_point(gp, c.pc_inner(), c.sp(), c.lr())
            if ok {
                let target_pc = abi::func_pcabi0(async_preempt)
                c.push_call(target_pc, resume_pc)
                stdcall(set_thread_context, thread, c as unsafe::Pointer as uintptr)
            }
        }
    }
    atomic::store(&mp.m_os.preempt_ext_lock, 0)
    mp.preempt_gen.add(1)
    stdcall(resume_thread, thread)
    stdcall(close_handle, thread)
    release_lock_rank_and_m(THREAD_PAUSED_LOCK_RANK)
}

//x:linkname os_preempt_ext_enter runtime.osPreemptExtEnter
// os_preempt_ext_enter is called before entering external code that may
// call ExitProcess.
// This must be nosplit because it may be called from a syscall with
// untyped stack slots, so the stack must not be grown or scanned.
//x:nosplit
function os_preempt_ext_enter(mutable mp: &M_inner) {
    while not atomic::cas(&mp.m_os.preempt_ext_lock, 0, 1) {
        osyield()
    }
}

//x:linkname os_preempt_ext_exit runtime.osPreemptExtExit
// os_preempt_ext_exit is called after returning from external code that
// may call ExitProcess.
// See osPreemptExtEnter for why this is nosplit.
//x:nosplit
function os_preempt_ext_exit(mutable mp: &M_inner) {
    atomic::store(&mp.m_os.preempt_ext_lock, 0)
}

//x:cx_import_dynamic runtime._AddVectoredContinueHandler AddVectoredContinueHandler%2 "kernel32.dll"
//x:cx_import_dynamic runtime._AddVectoredExceptionHandler AddVectoredExceptionHandler%2 "kernel32.dll"
//x:cx_import_dynamic runtime._CloseHandle CloseHandle%1 "kernel32.dll"
//x:cx_import_dynamic runtime._CreateEventA CreateEventA%4 "kernel32.dll"
//x:cx_import_dynamic runtime._CreateIoCompletionPort CreateIoCompletionPort%4 "kernel32.dll"
//x:cx_import_dynamic runtime._CreateThread CreateThread%6 "kernel32.dll"
//x:cx_import_dynamic runtime._CreateWaitableTimerA CreateWaitableTimerA%3 "kernel32.dll"
//x:cx_import_dynamic runtime._CreateWaitableTimerExW CreateWaitableTimerExW%4 "kernel32.dll"
//x:cx_import_dynamic runtime._DuplicateHandle DuplicateHandle%7 "kernel32.dll"
//x:cx_import_dynamic runtime._ExitProcess ExitProcess%1 "kernel32.dll"
//x:cx_import_dynamic runtime._FreeEnvironmentStringsW FreeEnvironmentStringsW%1 "kernel32.dll"
//x:cx_import_dynamic runtime._GetConsoleMode GetConsoleMode%2 "kernel32.dll"
//x:cx_import_dynamic runtime._GetCurrentThreadId GetCurrentThreadId%0 "kernel32.dll"
//x:cx_import_dynamic runtime._GetEnvironmentStringsW GetEnvironmentStringsW%0 "kernel32.dll"
//x:cx_import_dynamic runtime._GetErrorMode GetErrorMode%0 "kernel32.dll"
//x:cx_import_dynamic runtime._GetProcAddress GetProcAddress%2 "kernel32.dll"
//x:cx_import_dynamic runtime._GetProcessAffinityMask GetProcessAffinityMask%3 "kernel32.dll"
//x:cx_import_dynamic runtime._GetQueuedCompletionStatusEx GetQueuedCompletionStatusEx%6 "kernel32.dll"
//x:cx_import_dynamic runtime._GetStdHandle GetStdHandle%1 "kernel32.dll"
//x:cx_import_dynamic runtime._GetSystemDirectoryA GetSystemDirectoryA%2 "kernel32.dll"
//x:cx_import_dynamic runtime._GetSystemInfo GetSystemInfo%1 "kernel32.dll"
//x:cx_import_dynamic runtime._GetThreadContext GetThreadContext%2 "kernel32.dll"
//x:cx_import_dynamic runtime._IsProcessorFeaturePresent IsProcessorFeaturePresent%1 "kernel32.dll"
//x:cx_import_dynamic runtime._SetThreadContext SetThreadContext%2 "kernel32.dll"
//x:cx_import_dynamic runtime._LoadLibraryExW LoadLibraryExW%3 "kernel32.dll"
//x:cx_import_dynamic runtime._PostQueuedCompletionStatus PostQueuedCompletionStatus%4 "kernel32.dll"
//x:cx_import_dynamic runtime._QueryPerformanceCounter QueryPerformanceCounter%1 "kernel32.dll"
//x:cx_import_dynamic runtime._QueryPerformanceFrequency QueryPerformanceFrequency%1 "kernel32.dll"
//x:cx_import_dynamic runtime._RaiseFailFastException RaiseFailFastException%3 "kernel32.dll"
//x:cx_import_dynamic runtime._ResumeThread ResumeThread%1 "kernel32.dll"
//x:cx_import_dynamic runtime._RtlLookupFunctionEntry RtlLookupFunctionEntry%3 "kernel32.dll"
//x:cx_import_dynamic runtime._RtlVirtualUnwind  RtlVirtualUnwind%8 "kernel32.dll"
//x:cx_import_dynamic runtime._SetConsoleCtrlHandler SetConsoleCtrlHandler%2 "kernel32.dll"
//x:cx_import_dynamic runtime._SetErrorMode SetErrorMode%1 "kernel32.dll"
//x:cx_import_dynamic runtime._SetEvent SetEvent%1 "kernel32.dll"
//x:cx_import_dynamic runtime._SetProcessPriorityBoost SetProcessPriorityBoost%2 "kernel32.dll"
//x:cx_import_dynamic runtime._SetThreadPriority SetThreadPriority%2 "kernel32.dll"
//x:cx_import_dynamic runtime._SetUnhandledExceptionFilter SetUnhandledExceptionFilter%1 "kernel32.dll"
//x:cx_import_dynamic runtime._SetWaitableTimer SetWaitableTimer%6 "kernel32.dll"
//x:cx_import_dynamic runtime._SuspendThread SuspendThread%1 "kernel32.dll"
//x:cx_import_dynamic runtime._SwitchToThread SwitchToThread%0 "kernel32.dll"
//x:cx_import_dynamic runtime._TlsAlloc TlsAlloc%0 "kernel32.dll"
//x:cx_import_dynamic runtime._VirtualAlloc VirtualAlloc%4 "kernel32.dll"
//x:cx_import_dynamic runtime._VirtualFree VirtualFree%3 "kernel32.dll"
//x:cx_import_dynamic runtime._VirtualQuery VirtualQuery%3 "kernel32.dll"
//x:cx_import_dynamic runtime._WaitForSingleObject WaitForSingleObject%2 "kernel32.dll"
//x:cx_import_dynamic runtime._WaitForMultipleObjects WaitForMultipleObjects%4 "kernel32.dll"
//x:cx_import_dynamic runtime._WerGetFlags WerGetFlags%2 "kernel32.dll"
//x:cx_import_dynamic runtime._WerSetFlags WerSetFlags%1 "kernel32.dll"
//x:cx_import_dynamic runtime._WriteConsoleW WriteConsoleW%5 "kernel32.dll"
//x:cx_import_dynamic runtime._WriteFile WriteFile%5 "kernel32.dll"
