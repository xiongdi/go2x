// Copyright 2010 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/runtime/syscall_windows_test.x
module runtime_test

import fmt
import internal.abi
import internal.race
import internal.syscall.windows
import internal.syscall.windows.sysdll
import internal.testenv
import io
import math
import os
import os.exec
import path.filepath
import reflect
import runtime
import strconv
import strings
import syscall
import testing
import unsafe

export struct DLL {
    export dll: &syscall::DLL,
    t: &testing::T,
}

export function (self_recv: DLL).find_proc(name: string) -> (&syscall::Proc, Error) {
    return self_recv.dll.find_proc(name)
}

export function (self_recv: DLL).must_find_proc(name: string) -> &syscall::Proc {
    return self_recv.dll.must_find_proc(name)
}

export function (self_recv: DLL).release() -> Error {
    return self_recv.dll.release()
}

export function get_dll(mutable t: &testing::T, name: string) -> &DLL {
    let (d, e) = syscall::load_dll(name)
    if e != nil {
        t.fatal(e)
    }
    return &DLL { dll: d, t: t }
}

export function (mutable d: &DLL).proc(name: string) -> &syscall::Proc {
    let (p, e) = d.dll.find_proc(name)
    if e != nil {
        d.t.fatal(e)
    }
    return p
}

export function test_std_call(mutable t: &testing::T) {
    struct Rect {
        left: int32,
        top: int32,
        right: int32,
        bottom: int32,
    }
    let mutable res = Rect {}
    let expected = Rect { left: 1, top: 1, right: 40, bottom: 60 }
    let (a, _, _) = get_dll(t, "user32.dll").proc("UnionRect").call((&res) as unsafe::Pointer as uintptr, (&Rect { left: 10, top: 1, right: 14, bottom: 60 }) as unsafe::Pointer as uintptr, (&Rect { left: 1, top: 2, right: 40, bottom: 50 }) as unsafe::Pointer as uintptr)
    if a != 1 or res.left != expected.left or res.top != expected.top or res.right != expected.right or res.bottom != expected.bottom {
        t.error("stdcall USER32.UnionRect returns", a, "res=", res)
    }
}

export function test64_bit_return_std_call(mutable t: &testing::T) {
    const VER_BUILDNUMBER = 0x0000004
    const VER_MAJORVERSION = 0x0000002
    const VER_MINORVERSION = 0x0000001
    const VER_PLATFORMID = 0x0000008
    const VER_PRODUCT_TYPE = 0x0000080
    const VER_SERVICEPACKMAJOR = 0x0000020
    const VER_SERVICEPACKMINOR = 0x0000010
    const VER_SUITENAME = 0x0000040
    const VER_EQUAL = 1
    const VER_GREATER = 2
    const VER_GREATER_EQUAL = 3
    const VER_LESS = 4
    const VER_LESS_EQUAL = 5
    const ERROR_OLD_WIN_VERSION: syscall::Errno = 1150
    struct OSVersionInfoEx {
        export os_version_info_size: uint32,
        export major_version: uint32,
        export minor_version: uint32,
        export build_number: uint32,
        export platform_id: uint32,
        export csd_version: [uint16; 128],
        export service_pack_major: uint16,
        export service_pack_minor: uint16,
        export suite_mask: uint16,
        export product_type: byte,
        export reserve: byte,
    }
    let mutable d = get_dll(t, "kernel32.dll")
    let mutable m1: uintptr = 0
    let mutable m2: uintptr = 0
    let mutable ver_set_condition_mask = d.proc("VerSetConditionMask")
    (m1, m2, _) = ver_set_condition_mask.call(m1, m2, VER_MAJORVERSION, VER_GREATER_EQUAL)
    (m1, m2, _) = ver_set_condition_mask.call(m1, m2, VER_MINORVERSION, VER_GREATER_EQUAL)
    (m1, m2, _) = ver_set_condition_mask.call(m1, m2, VER_SERVICEPACKMAJOR, VER_GREATER_EQUAL)
    (m1, m2, _) = ver_set_condition_mask.call(m1, m2, VER_SERVICEPACKMINOR, VER_GREATER_EQUAL)
    let mutable vi = OSVersionInfoEx { major_version: 5, minor_version: 1, service_pack_major: 2, service_pack_minor: 0 }
    vi.os_version_info_size = unsafe::sizeof(vi) as uint32
    let (r, _, e2) = d.proc("VerifyVersionInfoW").call((&vi) as unsafe::Pointer as uintptr, VER_MAJORVERSION | VER_MINORVERSION | VER_SERVICEPACKMAJOR | VER_SERVICEPACKMINOR, m1, m2)
    if r == 0 and e2 != ERROR_OLD_WIN_VERSION {
        t.errorf("VerifyVersionInfo failed: %s", e2)
    }
}

export function test_c_decl(mutable t: &testing::T) {
    let mutable buf: [byte; 50] = ([byte; 50])::zero()
    let (fmtp, _) = syscall::byte_ptr_from_string("%d %d %d")
    let (a, _, _) = get_dll(t, "user32.dll").proc("wsprintfA").call((&buf[0]) as unsafe::Pointer as uintptr, fmtp as unsafe::Pointer as uintptr, 1000, 2000, 3000)
    if buf[..<a] as string != "1000 2000 3000" {
        t.error("cdecl USER32.wsprintfA returns", a, "buf=", buf[..<a])
    }
}

export function test_enum_windows(mutable t: &testing::T) {
    let mutable d = get_dll(t, "user32.dll")
    let mutable is_windows = d.proc("IsWindow")
    let mutable counter = 0
    let cb = syscall::new_callback(function(hwnd: syscall::Handle, lparam: uintptr) -> uintptr {
        if lparam != 888 {
            t.error("lparam was not passed to callback")
        }
        let (b, _, _) = is_windows.call(hwnd as uintptr)
        if b == 0 {
            t.error("USER32.IsWindow returns FALSE")
        }
        counter += 1
        return 1
    })
    let (a, _, _) = d.proc("EnumWindows").call(cb, 888)
    if a == 0 {
        t.error("USER32.EnumWindows returns FALSE")
    }
    if counter == 0 {
        t.error("Callback has been never called or your have no windows")
    }
}

function callback(time_format_string: unsafe::Pointer, mutable lparam: uintptr) -> uintptr {
    (*((&lparam) as unsafe::Pointer as &() -> unit))()
    return 0
}

// nested_call calls into Windows, back into Go, and finally to f.
function nested_call(t: &testing::T, mutable f: () -> unit) {
    let c = syscall::new_callback(callback)
    let mutable d = get_dll(t, "kernel32.dll")
    defer d.dll.release()
    const LOCALE_NAME_USER_DEFAULT = 0
    d.proc("EnumTimeFormatsEx").call(c, LOCALE_NAME_USER_DEFAULT, 0, (*((&f) as unsafe::Pointer as &unsafe::Pointer)) as uintptr)
}

export function test_callback(mutable t: &testing::T) {
    let mutable x = false
    nested_call(t, function() {
        x = true
    })
    if not x {
        t.fatal("nestedCall did not call func")
    }
}

export function test_callback_gc(t: &testing::T) {
    nested_call(t, runtime::gc)
}

export function test_callback_panic_locked(mutable t: &testing::T) {
    runtime::lock_os_thread()
    defer runtime::unlock_os_thread()
    if not runtime::locked_os_thread() {
        t.fatal("runtime.LockOSThread didn't")
    }
    defer function() {
        let s = recover()
        if s == nil {
            t.fatal("did not panic")
        }
        if assert_as<string>(s) != "callback panic" {
            t.fatal("wrong panic:", s)
        }
        if not runtime::locked_os_thread() {
            t.fatal("lost lock on OS thread after panic")
        }
    }()
    nested_call(t, function() {
        panic("callback panic")
    })
    panic("nestedCall returned")
}

export function test_callback_panic(mutable t: &testing::T) {
    if runtime::locked_os_thread() {
        t.fatal("locked OS thread on entry to TestCallbackPanic")
    }
    defer function() {
        let s = recover()
        if s == nil {
            t.fatal("did not panic")
        }
        if assert_as<string>(s) != "callback panic" {
            t.fatal("wrong panic:", s)
        }
        if runtime::locked_os_thread() {
            t.fatal("locked OS thread on exit from TestCallbackPanic")
        }
    }()
    nested_call(t, function() {
        panic("callback panic")
    })
    panic("nestedCall returned")
}

export function test_callback_panic_loop(t: &testing::T) {
    {
        let mutable i = 0
        while i < 100000 {
            test_callback_panic(t)
            i += 1
        }
    }
}

export function test_blocking_callback(mutable t: &testing::T) {
    let c = Channel<integer>::new()
    concurrently { function() {
        {
            let mutable i = 0
            while i < 10 {
                c.send(c.receive())
                i += 1
            }
        }
    }() }
    nested_call(t, function() {
        {
            let mutable i = 0
            while i < 10 {
                c.send(i)
                {
                    let j = c.receive()
                    if j != i {
                        t.errorf("out of sync %d != %d", j, i)
                    }
                }
                i += 1
            }
        }
    })
}

export function test_callback_in_another_thread(mutable t: &testing::T) {
    let mutable d = get_dll(t, "kernel32.dll")
    let f = function(p: uintptr) -> uintptr {
        return p
    }
    let (mutable r, _, mutable err) = d.proc("CreateThread").call(0, 0, syscall::new_callback(f), 123, 0, 0)
    if r == 0 {
        t.fatalf("CreateThread failed: %v", err)
    }
    let h = r as syscall::Handle
    defer syscall::close_handle(h)
    {
        let (s, err) = syscall::wait_for_single_object(h, syscall::INFINITE)
        when s is {
            syscall::WAIT_OBJECT_0 => {
                break
            }
            syscall::WAIT_FAILED => {
                t.fatalf("WaitForSingleObject failed: %v", err)
            }
            _ => {
                t.fatalf("WaitForSingleObject returns unexpected value %v", s)
            }
        }
    }
    let mutable ec: uint32 = 0
    (r, _, err) = d.proc("GetExitCodeThread").call(h as uintptr, (&ec) as unsafe::Pointer as uintptr)
    if r == 0 {
        t.fatalf("GetExitCodeThread failed: %v", err)
    }
    if ec != 123 {
        t.fatalf("expected 123, but got %d", ec)
    }
}

struct CbFunc {
    go_func: any,
}

function (f: CbFunc).c_name(cdecl: boolean) -> string {
    let mutable name = "stdcall"
    if cdecl {
        name = "cdecl"
    }
    let t = reflect::type_of(f.go_func)
    {
        let mutable i = 0
        while i < t.num_in() {
            name += "_" + t.in(i).name()
            i += 1
        }
    }
    return name
}

function (f: CbFunc).c_src(w: io::Writer, cdecl: boolean) {
    let funcname = f.c_name(cdecl)
    let mutable attr = "__stdcall"
    if cdecl {
        attr = "__cdecl"
    }
    let typename = "t" + funcname
    let t = reflect::type_of(f.go_func)
    let mutable c_types = ([string])::with_length(t.num_in())
    let mutable c_args = ([string])::with_length(t.num_in())
    for i in 0..<c_types.length() {
        c_types[i] = t.in(i).name() + "_t"
        if t.in(i).name() == "Uint8Pair" {
            c_args[i] = fmt::sprintf("(Uint8Pair_t){%d,1}", i)
        } else {
            c_args[i] = fmt::sprintf("%d", i + 1)
        }
    }
    fmt::fprintf(w, "\ntypedef uintptr_t %s (*%s)(%s);\nuintptr_t %s(%s f) {\n\treturn f(%s);\n}\n\t", attr, typename, strings::join(c_types, ","), funcname, typename, strings::join(c_args, ","))
}

function (f: CbFunc).test_one(mutable t: &testing::T, mutable dll: &syscall::DLL, cdecl: boolean, cb: uintptr) {
    let (r1, _, _) = dll.must_find_proc(f.c_name(cdecl)).call(cb)
    let mutable want = 0
    {
        let mutable i = 0
        while i < reflect::type_of(f.go_func).num_in() {
            want += i + 1
            i += 1
        }
    }
    if r1 as integer != want {
        t.errorf("wanted result %d; got %d", want, r1)
    }
}

struct Uint8Pair {
    x: uint8,
    y: uint8,
}

let cb_funcs: [CbFunc] = [CbFunc { go_func: function(i1: uintptr, i2: uintptr) -> uintptr {
    return i1 + i2
} }, CbFunc { go_func: function(i1: uintptr, i2: uintptr, i3: uintptr) -> uintptr {
    return i1 + i2 + i3
} }, CbFunc { go_func: function(i1: uintptr, i2: uintptr, i3: uintptr, i4: uintptr) -> uintptr {
    return i1 + i2 + i3 + i4
} }, CbFunc { go_func: function(i1: uintptr, i2: uintptr, i3: uintptr, i4: uintptr, i5: uintptr) -> uintptr {
    return i1 + i2 + i3 + i4 + i5
} }, CbFunc { go_func: function(i1: uintptr, i2: uintptr, i3: uintptr, i4: uintptr, i5: uintptr, i6: uintptr) -> uintptr {
    return i1 + i2 + i3 + i4 + i5 + i6
} }, CbFunc { go_func: function(i1: uintptr, i2: uintptr, i3: uintptr, i4: uintptr, i5: uintptr, i6: uintptr, i7: uintptr) -> uintptr {
    return i1 + i2 + i3 + i4 + i5 + i6 + i7
} }, CbFunc { go_func: function(i1: uintptr, i2: uintptr, i3: uintptr, i4: uintptr, i5: uintptr, i6: uintptr, i7: uintptr, i8: uintptr) -> uintptr {
    return i1 + i2 + i3 + i4 + i5 + i6 + i7 + i8
} }, CbFunc { go_func: function(i1: uintptr, i2: uintptr, i3: uintptr, i4: uintptr, i5: uintptr, i6: uintptr, i7: uintptr, i8: uintptr, i9: uintptr) -> uintptr {
    return i1 + i2 + i3 + i4 + i5 + i6 + i7 + i8 + i9
} }, CbFunc { go_func: function(i1: uint8, i2: uint8, i3: uint8, i4: uint8, i5: uint8, i6: uint8, i7: uint8, i8: uint8, i9: uint8) -> uintptr {
    return (i1 + i2 + i3 + i4 + i5 + i6 + i7 + i8 + i9) as uintptr
} }, CbFunc { go_func: function(i1: uint16, i2: uint16, i3: uint16, i4: uint16, i5: uint16, i6: uint16, i7: uint16, i8: uint16, i9: uint16) -> uintptr {
    return (i1 + i2 + i3 + i4 + i5 + i6 + i7 + i8 + i9) as uintptr
} }, CbFunc { go_func: function(i1: int8, i2: int8, i3: int8, i4: int8, i5: int8, i6: int8, i7: int8, i8: int8, i9: int8) -> uintptr {
    return (i1 + i2 + i3 + i4 + i5 + i6 + i7 + i8 + i9) as uintptr
} }, CbFunc { go_func: function(i1: int8, i2: int16, i3: int32, i4: uintptr, i5: uintptr) -> uintptr {
    return (i1 as uintptr) + (i2 as uintptr) + (i3 as uintptr) + i4 + i5
} }, CbFunc { go_func: function(i1: Uint8Pair, i2: Uint8Pair, i3: Uint8Pair, i4: Uint8Pair, i5: Uint8Pair) -> uintptr {
    return (i1.x + i1.y + i2.x + i2.y + i3.x + i3.y + i4.x + i4.y + i5.x + i5.y) as uintptr
} }, CbFunc { go_func: function(i1: uint32, i2: uint32, i3: uint32, i4: uint32, i5: uint32, i6: uint32, i7: uint32, i8: uint32, i9: uint32) -> uintptr {
    runtime::gc()
    return (i1 + i2 + i3 + i4 + i5 + i6 + i7 + i8 + i9) as uintptr
} }]

//x:registerparams
function sum2(i1: uintptr, i2: uintptr) -> uintptr {
    return i1 + i2
}

//x:registerparams
function sum3(i1: uintptr, i2: uintptr, i3: uintptr) -> uintptr {
    return i1 + i2 + i3
}

//x:registerparams
function sum4(i1: uintptr, i2: uintptr, i3: uintptr, i4: uintptr) -> uintptr {
    return i1 + i2 + i3 + i4
}

//x:registerparams
function sum5(i1: uintptr, i2: uintptr, i3: uintptr, i4: uintptr, i5: uintptr) -> uintptr {
    return i1 + i2 + i3 + i4 + i5
}

//x:registerparams
function sum6(i1: uintptr, i2: uintptr, i3: uintptr, i4: uintptr, i5: uintptr, i6: uintptr) -> uintptr {
    return i1 + i2 + i3 + i4 + i5 + i6
}

//x:registerparams
function sum7(i1: uintptr, i2: uintptr, i3: uintptr, i4: uintptr, i5: uintptr, i6: uintptr, i7: uintptr) -> uintptr {
    return i1 + i2 + i3 + i4 + i5 + i6 + i7
}

//x:registerparams
function sum8(i1: uintptr, i2: uintptr, i3: uintptr, i4: uintptr, i5: uintptr, i6: uintptr, i7: uintptr, i8: uintptr) -> uintptr {
    return i1 + i2 + i3 + i4 + i5 + i6 + i7 + i8
}

//x:registerparams
function sum9(i1: uintptr, i2: uintptr, i3: uintptr, i4: uintptr, i5: uintptr, i6: uintptr, i7: uintptr, i8: uintptr, i9: uintptr) -> uintptr {
    return i1 + i2 + i3 + i4 + i5 + i6 + i7 + i8 + i9
}

//x:registerparams
function sum10(i1: uintptr, i2: uintptr, i3: uintptr, i4: uintptr, i5: uintptr, i6: uintptr, i7: uintptr, i8: uintptr, i9: uintptr, i10: uintptr) -> uintptr {
    return i1 + i2 + i3 + i4 + i5 + i6 + i7 + i8 + i9 + i10
}

//x:registerparams
function sum9uint8(i1: uint8, i2: uint8, i3: uint8, i4: uint8, i5: uint8, i6: uint8, i7: uint8, i8: uint8, i9: uint8) -> uintptr {
    return (i1 + i2 + i3 + i4 + i5 + i6 + i7 + i8 + i9) as uintptr
}

//x:registerparams
function sum9uint16(i1: uint16, i2: uint16, i3: uint16, i4: uint16, i5: uint16, i6: uint16, i7: uint16, i8: uint16, i9: uint16) -> uintptr {
    return (i1 + i2 + i3 + i4 + i5 + i6 + i7 + i8 + i9) as uintptr
}

//x:registerparams
function sum9int8(i1: int8, i2: int8, i3: int8, i4: int8, i5: int8, i6: int8, i7: int8, i8: int8, i9: int8) -> uintptr {
    return (i1 + i2 + i3 + i4 + i5 + i6 + i7 + i8 + i9) as uintptr
}

//x:registerparams
function sum5mix(i1: int8, i2: int16, i3: int32, i4: uintptr, i5: uintptr) -> uintptr {
    return (i1 as uintptr) + (i2 as uintptr) + (i3 as uintptr) + i4 + i5
}

//x:registerparams
function sum5and_pair(i1: Uint8Pair, i2: Uint8Pair, i3: Uint8Pair, i4: Uint8Pair, i5: Uint8Pair) -> uintptr {
    return (i1.x + i1.y + i2.x + i2.y + i3.x + i3.y + i4.x + i4.y + i5.x + i5.y) as uintptr
}

// This test forces a GC. The idea is to have enough arguments
// that insufficient spill slots allocated (according to the ABI)
// may cause compiler-generated spills to clobber the return PC.
// Then, the GC stack scanning will catch that.
//x:registerparams
function sum9and_gc(i1: uint32, i2: uint32, i3: uint32, i4: uint32, i5: uint32, i6: uint32, i7: uint32, i8: uint32, i9: uint32) -> uintptr {
    runtime::gc()
    return (i1 + i2 + i3 + i4 + i5 + i6 + i7 + i8 + i9) as uintptr
}

// TODO(register args): Remove this once we switch to using the register
// calling convention by default, since this is redundant with the existing
// tests.
let cb_funcs_reg_abi: [CbFunc] = [
    CbFunc { go_func: sum2 }, CbFunc { go_func: sum3 }, CbFunc { go_func: sum4 },
    CbFunc { go_func: sum5 }, CbFunc { go_func: sum6 }, CbFunc { go_func: sum7 },
    CbFunc { go_func: sum8 }, CbFunc { go_func: sum9 }, CbFunc { go_func: sum10 },
    CbFunc { go_func: sum9uint8 }, CbFunc { go_func: sum9uint16 },
    CbFunc { go_func: sum9int8 }, CbFunc { go_func: sum5mix },
    CbFunc { go_func: sum5and_pair }, CbFunc { go_func: sum9and_gc }
]

function get_callback_test_funcs() -> [CbFunc] {
    {
        let regs = runtime::set_int_arg_regs(-1)
        if regs > 0 {
            return cb_funcs_reg_abi
        }
    }
    return cb_funcs
}

struct CbDLL {
    name: string,
    build_args: (string, string) -> [string],
}

function (d: &CbDLL).make_src(mutable t: &testing::T, path: string) {
    let (mutable f, err) = os::create(path)
    if err != nil {
        t.fatalf("failed to create source file: %v", err)
    }
    defer f.close()
    fmt::fprint(f, "\n#include <stdint.h>\ntypedef struct { uint8_t x, y; } Uint8Pair_t;\n")
    for cbf in get_callback_test_funcs() {
        cbf.c_src(f, false)
        cbf.c_src(f, true)
    }
}

function (mutable d: &CbDLL).build(mutable t: &testing::T, dir: string) -> string {
    let srcname = d.name + ".c"
    d.make_src(t, filepath::join(dir, srcname))
    let outname = d.name + ".dll"
    let args = d.build_args(outname, srcname)
    let mutable cmd = exec::command(args[0], args[1..]...)
    cmd.dir = dir
    let (out, err) = cmd.combined_output()
    if err != nil {
        t.fatalf("failed to build dll: %v - %v", err, out as string)
    }
    return filepath::join(dir, outname)
}

// require_dll_gcc skips the test unless gcc can build DLLs for this process's
// architecture. On windows/arm64 the installed gcc is often an x86_64 build
// whose DLLs cannot be loaded by an arm64 process.
function require_dll_gcc(t: &testing::T) {
    {
        let (_, err) = exec::look_path("gcc")
        if err != nil {
            t.skip("skipping test: gcc is missing")
        }
    }
    if runtime::GOARCH == "arm64" {
        let (out, err) = exec::command("gcc", "-dumpmachine").output()
        if err != nil or not strings::contains(strings::to_lower(out as string), "aarch64") {
            t.skip("skipping test: gcc does not target windows/arm64")
        }
    }
}

let cb_dl_ls: [CbDLL] = [CbDLL { name: "test", build_args: function(out: string, src: string) -> [string] {
    return ["gcc", "-shared", "-s", "-Werror", "-o", out, src]
} }, CbDLL { name: "testO2", build_args: function(out: string, src: string) -> [string] {
    return ["gcc", "-shared", "-s", "-Werror", "-o", out, "-O2", src]
} }]

export function test_stdcall_and_c_decl_callbacks(mutable t: &testing::T) {
    require_dll_gcc(t)
    let tmp = t.temp_dir()
    let old_regs = runtime::set_int_arg_regs(abi::INT_ARG_REGS)
    defer runtime::set_int_arg_regs(old_regs)
    for dll in cb_dl_ls {
        t.run(dll.name, function(mutable t: &testing::T) {
            let dll_path = dll.build(t, tmp)
            let mutable dll = syscall::must_load_dll(dll_path)
            defer dll.release()
            for cbf in get_callback_test_funcs() {
                t.run(cbf.c_name(false), function(t: &testing::T) {
                    let stdcall = syscall::new_callback(cbf.go_func)
                    cbf.test_one(t, dll, false, stdcall)
                })
                t.run(cbf.c_name(true), function(t: &testing::T) {
                    let cdecl = syscall::new_callback_c_decl(cbf.go_func)
                    cbf.test_one(t, dll, true, cdecl)
                })
            }
        })
    }
}

export function test_register_class(mutable t: &testing::T) {
    let mutable kernel32 = get_dll(t, "kernel32.dll")
    let mutable user32 = get_dll(t, "user32.dll")
    let (mh, _, _) = kernel32.proc("GetModuleHandleW").call(0)
    let cb = syscall::new_callback(function(hwnd: syscall::Handle, msg: uint32, wparam: uintptr, lparam: uintptr) -> uintptr {
        t.fatal("callback should never get called")
        return 0
    })
    struct Wndclassex {
        export size: uint32,
        export style: uint32,
        export wnd_proc: uintptr,
        export cls_extra: int32,
        export wnd_extra: int32,
        export instance: syscall::Handle,
        export icon: syscall::Handle,
        export cursor: syscall::Handle,
        export background: syscall::Handle,
        export menu_name: &uint16,
        export class_name: &uint16,
        export icon_sm: syscall::Handle,
    }
    let name = syscall::string_to_utf16_ptr("test_window")
    let mutable wc = Wndclassex { wnd_proc: cb, instance: mh as syscall::Handle, class_name: name }
    wc.size = unsafe::sizeof(wc) as uint32
    let (a, _, mutable err) = user32.proc("RegisterClassExW").call((&wc) as unsafe::Pointer as uintptr)
    if a == 0 {
        t.fatalf("RegisterClassEx failed: %v", err)
    }
    let (r, _, _re_0_2) = user32.proc("UnregisterClassW").call(name as unsafe::Pointer as uintptr, 0)
    err = _re_0_2
    if r == 0 {
        t.fatalf("UnregisterClass failed: %v", err)
    }
}

export function test_output_debug_string(t: &testing::T) {
    let mutable d = get_dll(t, "kernel32.dll")
    let p = syscall::string_to_utf16_ptr("testing OutputDebugString")
    d.proc("OutputDebugStringW").call(p as unsafe::Pointer as uintptr)
}

export function test_raise_exception(mutable t: &testing::T) {
    if strings::has_prefix(testenv::builder(), "windows-amd64-2012") {
        testenv::skip_flaky(t, 49681)
    }
    let o = run_test_prog(t, "testprog", "RaiseException")
    if strings::contains(o, "RaiseException should not return") {
        t.fatalf("RaiseException did not crash program: %v", o)
    }
    if not strings::contains(o, "Exception 0xbad") {
        t.fatalf("No stack trace: %v", o)
    }
}

export function test_zero_division_exception(mutable t: &testing::T) {
    let o = run_test_prog(t, "testprog", "ZeroDivisionException")
    if not strings::contains(o, "panic: runtime error: integer divide by zero") {
        t.fatalf("No stack trace: %v", o)
    }
}

export function test_wer_dialogue(mutable t: &testing::T) {
    if os::getenv("TEST_WER_DIALOGUE") == "1" {
        const EXCEPTION_NONCONTINUABLE = 1
        let mutable mod = syscall::must_load_dll("kernel32.dll")
        let mutable proc = mod.must_find_proc("RaiseException")
        proc.call(0xbad, EXCEPTION_NONCONTINUABLE, 0, 0)
        t.fatal("RaiseException should not return")
    }
    let (exe, mutable err) = os::executable()
    if err != nil {
        t.fatal(err)
    }
    let mutable cmd = testenv::clean_cmd_env(testenv::command(t, exe, "-test.run=^test_wer_dialogue$"))
    cmd.env = cmd.env.appending_all(["TEST_WER_DIALOGUE=1", "GOTRACEBACK=wer"])
    (_, err) = cmd.combined_output()
    if err == nil {
        t.error("test program succeeded unexpectedly")
    }
}

export function test_windows_stack_memory(mutable t: &testing::T) {
    if race::ENABLED {
        t.skip("skipping test: race mode uses more stack memory")
    }
    let o = run_test_prog(t, "testprog", "StackMemory")
    let (stack_usage, err) = strconv::atoi(o)
    if err != nil {
        t.fatalf("Failed to read stack usage: %v", err)
    }
    {
        let expected = 128 << 10
        let got = stack_usage
        if got > expected {
            t.fatalf("expected < %d bytes of memory per thread, got %d", expected, got)
        }
    }
}

let mutable used: byte

function use(buf: [byte]) {
    for c in buf {
        used += c
    }
}

function force_stack_copy() -> integer {
    let mutable r: integer = 0
    let mutable f: (integer) -> integer = nil
    f = function(i: integer) -> integer {
        let buf: [byte; 256] = ([byte; 256])::zero()
        use(buf[..])
        if i == 0 {
            return 0
        }
        return i + f(i - 1)
    }
    r = f(128)
    return r
}

export function test_return_after_stack_grow_in_callback(mutable t: &testing::T) {
    require_dll_gcc(t)
    const SRC = "\n#include <stdint.h>\n#include <windows.h>\n\ntypedef uintptr_t __stdcall (*callback)(uintptr_t);\n\nuintptr_t cfunc(callback f, uintptr_t n) {\n   uintptr_t r;\n   r = f(n);\n   SetLastError(333);\n   return r;\n}\n"
    let tmpdir = t.temp_dir()
    let srcname = "mydll.c"
    let mutable err = os::write_file(filepath::join(tmpdir, srcname), SRC as [byte], 0)
    if err != nil {
        t.fatal(err)
    }
    let outname = "mydll.dll"
    let mutable cmd = exec::command("gcc", "-shared", "-s", "-Werror", "-o", outname, srcname)
    cmd.dir = tmpdir
    let (out, _re_1_1) = cmd.combined_output()
    err = _re_1_1
    if err != nil {
        t.fatalf("failed to build dll: %v - %v", err, out as string)
    }
    let dllpath = filepath::join(tmpdir, outname)
    let mutable dll = syscall::must_load_dll(dllpath)
    defer dll.release()
    let mutable proc = dll.must_find_proc("cfunc")
    let cb = syscall::new_callback(function(n: uintptr) -> uintptr {
        force_stack_copy()
        return n
    })
    // Use a new task so that we get a small stack.
    struct Result {
        r: uintptr,
        err: syscall::Errno,
    }
    let want = Result { r: ~(0 as uintptr) >> 24, err: 333 }
    let c = Channel<Result>::new()
    concurrently { function() {
        let (r, _, err) = proc.call(cb, want.r)
        c.send(Result { r: r, err: assert_as<syscall::Errno>(err) })
    }() }
    {
        let got = c.receive()
        if got != want {
            t.errorf("got %d want %d", got, want)
        }
    }
}

export function test_syscall_n(mutable t: &testing::T) {
    require_dll_gcc(t)
    let mutable nargs = 64
    if testing::short() {
        nargs = 16
    }
    for arglen in 0..<nargs {
        t.run(fmt::sprintf("arg-%d", arglen), function(mutable t: &testing::T) {
            t.parallel()
            let mutable args = ([string])::with_length(arglen)
            let mutable rets = ([string])::with_length(arglen + 1)
            let mutable params = ([uintptr])::with_length(arglen)
            for i in 0..<args.length() {
                args[i] = fmt::sprintf("int a%d", i)
                rets[i] = fmt::sprintf("(a%d == %d)", i, i)
                params[i] = i as uintptr
            }
            rets[arglen] = "1"
            let src = fmt::sprintf("\n\t\t#include <stdint.h>\n\t\t#include <windows.h>\n\t\tint cfunc(%s) { return %s; }", strings::join(args, ", "), strings::join(rets, " && "))
            let tmpdir = t.temp_dir()
            let srcname = "mydll.c"
            let mutable err = os::write_file(filepath::join(tmpdir, srcname), src as [byte], 0)
            if err != nil {
                t.fatal(err)
            }
            let outname = "mydll.dll"
            let mutable cmd = exec::command("gcc", "-shared", "-s", "-Werror", "-o", outname, srcname)
            cmd.dir = tmpdir
            let (out, _re_2_1) = cmd.combined_output()
            err = _re_2_1
            if err != nil {
                t.fatalf("failed to build dll: %v\n%s", err, out)
            }
            let dllpath = filepath::join(tmpdir, outname)
            let mutable dll = syscall::must_load_dll(dllpath)
            defer dll.release()
            let mutable proc = dll.must_find_proc("cfunc")
            let (r, _, _re_3_2) = proc.call(params...)
            err = _re_3_2
            if r != 1 {
                t.errorf("got %d want 1 (err=%v)", r, err)
            }
        })
    }
}

export function test_float_args(mutable t: &testing::T) {
    require_dll_gcc(t)
    if runtime::GOARCH != "amd64" {
        t.skipf("skipping test: GOARCH=%s", runtime::GOARCH)
    }
    const SRC = "\n#include <stdint.h>\n#include <windows.h>\n\nuintptr_t cfunc(uintptr_t a, double b, float c, double d) {\n\tif (a == 1 && b == 2.2 && c == 3.3f && d == 4.4e44) {\n\t\treturn 1;\n\t}\n\treturn 0;\n}\n"
    let tmpdir = t.temp_dir()
    let srcname = "mydll.c"
    let mutable err = os::write_file(filepath::join(tmpdir, srcname), SRC as [byte], 0)
    if err != nil {
        t.fatal(err)
    }
    let outname = "mydll.dll"
    let mutable cmd = exec::command("gcc", "-shared", "-s", "-Werror", "-o", outname, srcname)
    cmd.dir = tmpdir
    let (out, _re_4_1) = cmd.combined_output()
    err = _re_4_1
    if err != nil {
        t.fatalf("failed to build dll: %v - %v", err, out as string)
    }
    let dllpath = filepath::join(tmpdir, outname)
    let mutable dll = syscall::must_load_dll(dllpath)
    defer dll.release()
    let mutable proc = dll.must_find_proc("cfunc")
    let (r, _, _re_5_2) = proc.call(1, math::float64bits(2.2) as uintptr, math::float32bits(3.3) as uintptr, math::float64bits(4.4e44) as uintptr)
    err = _re_5_2
    if r != 1 {
        t.errorf("got %d want 1 (err=%v)", r, err)
    }
}

export function test_float_return(mutable t: &testing::T) {
    require_dll_gcc(t)
    if runtime::GOARCH != "amd64" {
        t.skipf("skipping test: GOARCH=%s", runtime::GOARCH)
    }
    const SRC = "\n#include <stdint.h>\n#include <windows.h>\n\nfloat cfuncFloat(uintptr_t a, double b, float c, double d) {\n\tif (a == 1 && b == 2.2 && c == 3.3f && d == 4.4e44) {\n\t\treturn 1.5f;\n\t}\n\treturn 0;\n}\n\ndouble cfuncDouble(uintptr_t a, double b, float c, double d) {\n\tif (a == 1 && b == 2.2 && c == 3.3f && d == 4.4e44) {\n\t\treturn 2.5;\n\t}\n\treturn 0;\n}\n"
    let tmpdir = t.temp_dir()
    let srcname = "mydll.c"
    let mutable err = os::write_file(filepath::join(tmpdir, srcname), SRC as [byte], 0)
    if err != nil {
        t.fatal(err)
    }
    let outname = "mydll.dll"
    let mutable cmd = exec::command("gcc", "-shared", "-s", "-Werror", "-o", outname, srcname)
    cmd.dir = tmpdir
    let (out, _re_6_1) = cmd.combined_output()
    err = _re_6_1
    if err != nil {
        t.fatalf("failed to build dll: %v - %v", err, out as string)
    }
    let dllpath = filepath::join(tmpdir, outname)
    let mutable dll = syscall::must_load_dll(dllpath)
    defer dll.release()
    let mutable proc = dll.must_find_proc("cfuncFloat")
    let (_, mutable r, _re_7_2) = proc.call(1, math::float64bits(2.2) as uintptr, math::float32bits(3.3) as uintptr, math::float64bits(4.4e44) as uintptr)
    err = _re_7_2
    let fr = math::float32frombits(r as uint32)
    if fr != 1.5 {
        t.errorf("got %f want 1.5 (err=%v)", fr, err)
    }
    proc = dll.must_find_proc("cfuncDouble")
    (_, r, err) = proc.call(1, math::float64bits(2.2) as uintptr, math::float32bits(3.3) as uintptr, math::float64bits(4.4e44) as uintptr)
    let dr = math::float64frombits(r as uint64)
    if dr != 2.5 {
        t.errorf("got %f want 2.5 (err=%v)", dr, err)
    }
}

export function test_time_begin_period(mutable t: &testing::T) {
    const TIMERR_NOERROR = 0
    if *runtime::time_begin_period_ret_value != TIMERR_NOERROR {
        t.fatalf("timeBeginPeriod failed: it returned %d", *runtime::time_begin_period_ret_value)
    }
}

// remove_one_cpu removes one (any) cpu from affinity mask.
// It returns new affinity mask.
function remove_one_cpu(mask: uintptr) -> (uintptr, Error) {
    if mask == 0 {
        return (0, fmt::errorf("cpu affinity mask is empty"))
    }
    let maskbits = (unsafe::sizeof(mask) * 8) as integer
    {
        let mutable i = 0
        while i < maskbits {
            let newmask = mask & ~(1 << (i as uint))
            if newmask != mask {
                return (newmask, nil)
            }
            i += 1
        }
    }
    panic("not reached")
}

function resume_child_thread(mutable kernel32: &syscall::DLL, childpid: integer) -> Error {
    let mutable open_thread = kernel32.must_find_proc("OpenThread")
    let mutable resume_thread = kernel32.must_find_proc("ResumeThread")
    let mutable thread32_first = kernel32.must_find_proc("Thread32First")
    let mutable thread32_next = kernel32.must_find_proc("Thread32Next")
    let (snapshot, mutable err) = syscall::create_toolhelp32_snapshot(syscall::TH32_CS_SNAPTHREAD, 0)
    if err != nil {
        return err
    }
    defer syscall::close_handle(snapshot)
    const THREAD_SUSPEND_RESUME = 0x0002
    struct ThreadEntry32 {
        export size: uint32,
        t_usage: uint32,
        export thread_id: uint32,
        export owner_process_id: uint32,
        export base_pri: int32,
        export delta_pri: int32,
        export flags: uint32,
    }
    let mutable te = ThreadEntry32 {}
    te.size = unsafe::sizeof(te) as uint32
    let (mutable ret, _, _re_8_2) = thread32_first.call(snapshot as uintptr, (&te) as unsafe::Pointer as uintptr)
    err = _re_8_2
    if ret == 0 {
        return err
    }
    while te.owner_process_id != childpid as uint32 {
        (ret, _, err) = thread32_next.call(snapshot as uintptr, (&te) as unsafe::Pointer as uintptr)
        if ret == 0 {
            return err
        }
    }
    let (h, _, _re_9_2) = open_thread.call(THREAD_SUSPEND_RESUME, 1, te.thread_id as uintptr)
    err = _re_9_2
    if h == 0 {
        return err
    }
    defer syscall::close(h as syscall::Handle)
    (ret, _, err) = resume_thread.call(h)
    if ret == 0xffffffff {
        return err
    }
    return nil
}

export function test_num_cpu(mutable t: &testing::T) {
    if os::getenv("GO_WANT_HELPER_PROCESS") == "1" {
        fmt::fprintf(os::stderr, "%d", runtime::num_cpu())
        os::exit(0)
    }
    {
        let n = runtime::number_of_processors()
        when {
            n < 1 => {
                t.fatalf("system cannot have %d cpu(s)", n)
            }
            n == 1 => {
                if runtime::num_cpu() != 1 {
                    t.fatalf("runtime.NumCPU() returns %d on single cpu system", runtime::num_cpu())
                }
                return
            }
        }
    }
    const CREATE_SUSPENDED = 0x00000004
    const PROCESS_ALL_ACCESS = syscall::STANDARD_RIGHTS_REQUIRED | syscall::SYNCHRONIZE | 0xfff
    let mutable kernel32 = syscall::must_load_dll("kernel32.dll")
    let mutable get_process_affinity_mask = kernel32.must_find_proc("GetProcessAffinityMask")
    let mutable set_process_affinity_mask = kernel32.must_find_proc("SetProcessAffinityMask")
    let mutable cmd = exec::command(testenv::executable(t), "-test.run=^test_num_cpu$")
    cmd.env = os::environ().appending("GO_WANT_HELPER_PROCESS=1")
    let mutable buf = strings::Builder {}
    cmd.stdout = &buf
    cmd.stderr = &buf
    cmd.sys_proc_attr = &syscall::SysProcAttr { creation_flags: CREATE_SUSPENDED }
    let mutable err = cmd.start()
    if err != nil {
        t.fatal(err)
    }
    defer function() {
        err = cmd.wait()
        let child_output = buf.string()
        if err != nil {
            t.fatalf("child failed: %v: %v", err, child_output)
        }
        let want = fmt::sprintf("%d", runtime::num_cpu() - 1)
        if child_output != want {
            t.fatalf("child output: want %q, got %q", want, child_output)
        }
    }()
    defer function() {
        err = resume_child_thread(kernel32, cmd.process.pid)
        if err != nil {
            t.fatal(err)
        }
    }()
    let (ph, _re_10_1) = syscall::open_process(PROCESS_ALL_ACCESS, false, cmd.process.pid as uint32)
    err = _re_10_1
    if err != nil {
        t.fatal(err)
    }
    defer syscall::close_handle(ph)
    let mutable mask: uintptr = 0
    let mutable sysmask: uintptr = 0
    let (mutable ret, _, _re_11_2) = get_process_affinity_mask.call(ph as uintptr, (&mask) as unsafe::Pointer as uintptr, (&sysmask) as unsafe::Pointer as uintptr)
    err = _re_11_2
    if ret == 0 {
        t.fatal(err)
    }
    let (newmask, _re_12_1) = remove_one_cpu(mask)
    err = _re_12_1
    if err != nil {
        t.fatal(err)
    }
    (ret, _, err) = set_process_affinity_mask.call(ph as uintptr, newmask)
    if ret == 0 {
        t.fatal(err)
    }
    (ret, _, err) = get_process_affinity_mask.call(ph as uintptr, (&mask) as unsafe::Pointer as uintptr, (&sysmask) as unsafe::Pointer as uintptr)
    if ret == 0 {
        t.fatal(err)
    }
    if newmask != mask {
        t.fatalf("SetProcessAffinityMask didn't set newmask of 0x%x. Current mask is 0x%x.", newmask, mask)
    }
}

// See Issue 14959
export function test_dll_preload_mitigation(mutable t: &testing::T) {
    require_dll_gcc(t)
    let tmpdir = t.temp_dir()
    const SRC = "\n#include <stdint.h>\n#include <windows.h>\n\nuintptr_t cfunc(void) {\n   SetLastError(123);\n   return 0;\n}\n"
    let srcname = "nojack.c"
    let mutable err = os::write_file(filepath::join(tmpdir, srcname), SRC as [byte], 0)
    if err != nil {
        t.fatal(err)
    }
    let name = "nojack.dll"
    let mutable cmd = exec::command("gcc", "-shared", "-s", "-Werror", "-o", name, srcname)
    cmd.dir = tmpdir
    let (out, _re_13_1) = cmd.combined_output()
    err = _re_13_1
    if err != nil {
        t.fatalf("failed to build dll: %v - %v", err, out as string)
    }
    let dllpath = filepath::join(tmpdir, name)
    let mutable dll = syscall::must_load_dll(dllpath)
    dll.must_find_proc("cfunc")
    dll.release()
    t.chdir(tmpdir)
    sysdll::is_system_dll.remove(name)
    (dll, err) = syscall::load_dll(name)
    if err != nil {
        t.fatalf("failed to load %s by base name before sysdll registration: %v", name, err)
    }
    dll.release()
    sysdll::is_system_dll[name] = true
    (dll, err) = syscall::load_dll(name)
    if err == nil {
        dll.release()
        t.fatalf("Bad: insecure load of DLL by base name %q before sysdll registration: %v", name, err)
    }
}

// Test that C code called via a DLL can use large Windows thread
// stacks and call back in to Go without crashing. See issue #20975.
// See also TestBigStackCallbackCx.
export function test_big_stack_callback_syscall(mutable t: &testing::T) {
    require_dll_gcc(t)
    let (srcname, mutable err) = filepath::abs("testdata/testprogcx/bigstack_windows.c")
    if err != nil {
        t.fatal("Abs failed: ", err)
    }
    let tmpdir = t.temp_dir()
    let outname = "mydll.dll"
    let mutable cmd = exec::command("gcc", "-shared", "-s", "-Werror", "-o", outname, srcname)
    cmd.dir = tmpdir
    let (out, _re_14_1) = cmd.combined_output()
    err = _re_14_1
    if err != nil {
        t.fatalf("failed to build dll: %v - %v", err, out as string)
    }
    let dllpath = filepath::join(tmpdir, outname)
    let mutable dll = syscall::must_load_dll(dllpath)
    defer dll.release()
    let mutable ok: boolean = false
    let mutable proc = dll.must_find_proc("bigStack")
    let cb = syscall::new_callback(function() -> uintptr {
        force_stack_copy()
        ok = true
        return 0
    })
    proc.call(cb)
    if not ok {
        t.fatalf("callback not called")
    }
}

export function test_syscall_stack_usage(t: &testing::T) {
    syscall::syscall15(proc_set_event.addr(), 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    syscall::syscall18(proc_set_event.addr(), 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
}

let modwinmm = syscall::new_lazy_dll("winmm.dll")

let mutable modkernel32 = syscall::new_lazy_dll("kernel32.dll")

let mutable proc_create_event = modkernel32.new_proc("CreateEventW")

let mutable proc_set_event = modkernel32.new_proc("SetEvent")

export function test_true_version(mutable t: &testing::T) {
    let (ver, err) = syscall::get_version()
    if err != nil {
        t.fatalf("GetVersion failed: %v", err)
    }
    let (want_major, want_minor, want_build) = windows::version()
    let major = ver as byte as uint32
    let minor = (ver >> 8) as uint8 as uint32
    let build = (ver >> 16) as uint16 as uint32
    if major != want_major or minor != want_minor or build != want_build {
        t.errorf("GetVersion = %d.%d (Build %d), want %d.%d (Build %d)", major, minor, build, want_major, want_minor, want_build)
    }
}

function create_event() -> (syscall::Handle, Error) {
    let (r0, _, e0) = syscall::syscall6(proc_create_event.addr(), 4, 0, 0, 0, 0, 0, 0)
    if r0 == 0 {
        return (0, e0 as syscall::Errno)
    }
    return (r0 as syscall::Handle, nil)
}

function set_event(h: syscall::Handle) -> Error {
    let (r0, _, e0) = syscall::syscall(proc_set_event.addr(), 1, h as uintptr, 0, 0)
    if r0 == 0 {
        return e0 as syscall::Errno
    }
    return nil
}

export function benchmark_chan_to_syscall_ping(mutable b: &testing::B) {
    let n = b.n
    let ch = Channel<integer>::new()
    let (event, err) = create_event()
    if err != nil {
        b.fatal(err)
    }
    concurrently { function() {
        {
            let mutable i = 0
            while i < n {
                syscall::wait_for_single_object(event, syscall::INFINITE)
                ch.send(1)
                i += 1
            }
        }
    }() }
    {
        let mutable i = 0
        while i < n {
            let err = set_event(event)
            if err != nil {
                b.fatal(err)
            }
            ch.receive()
            i += 1
        }
    }
}

export function benchmark_syscall_to_syscall_ping(mutable b: &testing::B) {
    let n = b.n
    let (event1, mutable err) = create_event()
    if err != nil {
        b.fatal(err)
    }
    let (event2, _re_15_1) = create_event()
    err = _re_15_1
    if err != nil {
        b.fatal(err)
    }
    concurrently { function() {
        {
            let mutable i = 0
            while i < n {
                syscall::wait_for_single_object(event1, syscall::INFINITE)
                {
                    let err = set_event(event2)
                    if err != nil {
                        b.errorf("Set event failed: %v", err)
                        return
                    }
                }
                i += 1
            }
        }
    }() }
    {
        let mutable i = 0
        while i < n {
            {
                let err = set_event(event1)
                if err != nil {
                    b.fatal(err)
                }
            }
            if b.failed() {
                break
            }
            syscall::wait_for_single_object(event2, syscall::INFINITE)
            i += 1
        }
    }
}

export function benchmark_chan_to_chan_ping(b: &testing::B) {
    let n = b.n
    let ch1 = Channel<integer>::new()
    let ch2 = Channel<integer>::new()
    concurrently { function() {
        {
            let mutable i = 0
            while i < n {
                ch1.receive()
                ch2.send(1)
                i += 1
            }
        }
    }() }
    {
        let mutable i = 0
        while i < n {
            ch1.send(1)
            ch2.receive()
            i += 1
        }
    }
}

export function benchmark_os_yield_inner(b: &testing::B) {
    {
        let mutable i = 0
        while i < b.n {
            runtime::os_yield_inner()
            i += 1
        }
    }
}

export function benchmark_running_go_program(mutable b: &testing::B) {
    let tmpdir = b.temp_dir()
    let src = filepath::join(tmpdir, "main.go")
    let mutable err = os::write_file(src, BENCHMARK_RUNNING_GO_PROGRAM as [byte], 0o666)
    if err != nil {
        b.fatal(err)
    }
    let exe = filepath::join(tmpdir, "main.exe")
    let mutable cmd = exec::command(testenv::go_tool_path(b), "build", "-o", exe, src)
    cmd.dir = tmpdir
    let (out, _re_16_1) = cmd.combined_output()
    err = _re_16_1
    if err != nil {
        b.fatalf("building main.exe failed: %v\n%s", err, out)
    }
    b.reset_timer()
    {
        let mutable i = 0
        while i < b.n {
            let mutable cmd = exec::command(exe)
            let (out, err) = cmd.combined_output()
            if err != nil {
                b.fatalf("running main.exe failed: %v\n%s", err, out)
            }
            i += 1
        }
    }
}

const BENCHMARK_RUNNING_GO_PROGRAM = "\npackage main\n\nimport _ \"os\" // average Go program will use \"os\" package, do the same here\n\nfunc main() {\n}\n"
