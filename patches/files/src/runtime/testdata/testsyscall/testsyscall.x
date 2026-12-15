// Copyright 2025 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import runtime.testdata.testsyscall.testsyscallc as _
import unsafe as _

//x:linkname syscall_syscall syscall.syscall
extern function syscall_syscall(mutable fn: uintptr, mutable a1: uintptr, mutable a2: uintptr, mutable a3: uintptr) -> (uintptr, uintptr, uintptr)

//x:linkname syscall_syscall6 syscall.syscall6
extern function syscall_syscall6(mutable fn: uintptr, mutable a1: uintptr, mutable a2: uintptr, mutable a3: uintptr, mutable a4: uintptr, mutable a5: uintptr, mutable a6: uintptr) -> (uintptr, uintptr, uintptr)

//x:linkname syscall_syscall9 syscall.syscall9
extern function syscall_syscall9(mutable fn: uintptr, mutable a1: uintptr, mutable a2: uintptr, mutable a3: uintptr, mutable a4: uintptr, mutable a5: uintptr, mutable a6: uintptr, mutable a7: uintptr, mutable a8: uintptr, mutable a9: uintptr) -> (uintptr, uintptr, uintptr)

let mutable syscall_check0_trampoline_addr: uintptr
let mutable syscall_check1_trampoline_addr: uintptr
let mutable syscall_check2_trampoline_addr: uintptr
let mutable syscall_check3_trampoline_addr: uintptr
let mutable syscall_check4_trampoline_addr: uintptr
let mutable syscall_check5_trampoline_addr: uintptr
let mutable syscall_check6_trampoline_addr: uintptr
let mutable syscall_check7_trampoline_addr: uintptr
let mutable syscall_check8_trampoline_addr: uintptr
let mutable syscall_check9_trampoline_addr: uintptr

function main() {
    {
        let (mutable ret, _, _) = syscall_syscall(syscall_check0_trampoline_addr, 0, 0, 0)
        if ret != 1 {
            panic("hello0")
        }
    }
    {
        let (mutable ret_1, _, _) = syscall_syscall(syscall_check1_trampoline_addr, 1, 0, 0)
        if ret_1 != 1 {
            panic("hello1")
        }
    }
    {
        let (mutable ret_2, _, _) = syscall_syscall(syscall_check2_trampoline_addr, 1, 2, 0)
        if ret_2 != 1 {
            panic("hello2")
        }
    }
    {
        let (mutable ret_3, _, _) = syscall_syscall(syscall_check3_trampoline_addr, 1, 2, 3)
        if ret_3 != 1 {
            panic("hello3")
        }
    }
    {
        let (mutable ret_4, _, _) = syscall_syscall6(syscall_check4_trampoline_addr, 1, 2, 3, 4, 0, 0)
        if ret_4 != 1 {
            panic("hello4")
        }
    }
    {
        let (mutable ret_5, _, _) = syscall_syscall6(syscall_check5_trampoline_addr, 1, 2, 3, 4, 5, 0)
        if ret_5 != 1 {
            panic("hello5")
        }
    }
    {
        let (mutable ret_6, _, _) = syscall_syscall6(syscall_check6_trampoline_addr, 1, 2, 3, 4, 5, 6)
        if ret_6 != 1 {
            panic("hello6")
        }
    }
    {
        let (mutable ret_7, _, _) = syscall_syscall9(syscall_check7_trampoline_addr, 1, 2, 3, 4, 5, 6, 7, 0, 0)
        if ret_7 != 1 {
            panic("hello7")
        }
    }
    {
        let (mutable ret_8, _, _) = syscall_syscall9(syscall_check8_trampoline_addr, 1, 2, 3, 4, 5, 6, 7, 8, 0)
        if ret_8 != 1 {
            panic("hello8")
        }
    }
    {
        let (mutable ret_9, _, _) = syscall_syscall9(syscall_check9_trampoline_addr, 1, 2, 3, 4, 5, 6, 7, 8, 9)
        if ret_9 != 1 {
            panic("hello9")
        }
    }
}
