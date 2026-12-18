// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/syscall/export_linux_test.x
module syscall

import unsafe

//x:linkname raw_syscall_no_error_inner syscall.RawSyscallNoError
export let raw_syscall_no_error = raw_syscall_no_error_inner

//x:linkname force_clone3 syscall.ForceClone3
export let force_clone3 = &force_clone3_inner

//x:linkname prlimit_inner syscall.Prlimit
export let prlimit = prlimit_inner

export const SYS_GETEUID_TEST = SYS_GETEUID_inner

//x:linkname tcgetpgrp syscall.Tcgetpgrp
export function tcgetpgrp(fd: integer) -> (int32, Error) {
    let mutable pgid: int32 = 0
    let (_, _, errno) = syscall6(SYS_IOCTL, fd as uintptr, TIOCGPGRP as uintptr, (&pgid) as unsafe::Pointer as uintptr, 0, 0, 0)
    if errno != 0 {
        return (-1, errno)
    }
    return (pgid, nil)
}

//x:linkname tcsetpgrp syscall.Tcsetpgrp
export function tcsetpgrp(fd: integer, mutable pgid: int32) -> Error {
    let (_, _, errno) = syscall6(SYS_IOCTL, fd as uintptr, TIOCSPGRP as uintptr, (&pgid) as unsafe::Pointer as uintptr, 0, 0, 0)
    if errno != 0 {
        return errno
    }
    return nil
}
