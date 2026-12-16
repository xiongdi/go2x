// Copyright 2023 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/internal/syscall/unix/siginfo_linux_test.x
module unix_test

import internal.goarch
import internal.syscall.unix
import runtime
import strings
import testing
import unsafe

// test_siginfo_child_layout validates SiginfoChild layout. Modelled after
// static assertions in linux kernel's arch/*/kernel/signal*.c.
export function test_siginfo_child_layout(mutable t: &testing::T) {
    let si = unix::SiginfoChild {}
    const HOST64BIT = goarch::PTR_SIZE == 8
    {
        let v = unsafe::sizeof(si)
        if v != 128 {
            t.fatalf("sizeof: got %d, want 128", v)
        }
    }
    let of_signo = 0
    let mutable of_errno = 4
    let mutable of_code = 8
    if strings::has_prefix(runtime::GOARCH, "mips") {
        (of_errno, of_code) = (of_code, of_errno)
    }
    let mutable of_pid = 12
    if HOST64BIT {
        of_pid = 16
    }
    let of_uid = of_pid + 4
    let of_status = of_pid + 8
    let offsets: [struct { name: string, got: uintptr, want: integer }] = [
        struct { name: string, got: uintptr, want: integer } { name: "Signo", got: unsafe::offsetof(si.signo), want: of_signo },
        struct { name: string, got: uintptr, want: integer } { name: "Errno", got: unsafe::offsetof(si.si_errno_code) + unsafe::offsetof(si.si_errno_code.errno), want: of_errno },
        struct { name: string, got: uintptr, want: integer } { name: "Code", got: unsafe::offsetof(si.si_errno_code) + unsafe::offsetof(si.si_errno_code.code), want: of_code },
        struct { name: string, got: uintptr, want: integer } { name: "Pid", got: unsafe::offsetof(si.pid), want: of_pid },
        struct { name: string, got: uintptr, want: integer } { name: "Uid", got: unsafe::offsetof(si.uid), want: of_uid },
        struct { name: string, got: uintptr, want: integer } { name: "Status", got: unsafe::offsetof(si.status), want: of_status }
    ]
    for tc in offsets {
        if tc.got as integer != tc.want {
            t.errorf("offsetof %s: got %d, want %d", tc.name, tc.got, tc.want)
        }
    }
}
