// Copyright 2017 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import bytes
import fmt
import internal.testenv
import io
import os
import syscall

function gettid() -> integer {
    return syscall::gettid()
}

function tid_exists(mutable tid: integer) -> (boolean, boolean, Error) {
    let mutable err: Error = nil
    let mutable status_file = fmt::sprintf("/proc/self/task/%d/status", tid)
    let (mutable fd, _tmp) = syscall::open(status_file, syscall::O_RDONLY, 0)
    err = _tmp
    {
        let (mutable errno, mutable ok) = try_as<syscall::Errno>(err)
        if ok {
            if (errno == syscall::ENOENT) or (errno == syscall::ESRCH) {
                return (false, true, nil)
            }
        }
    }
    if err != nil {
        return (false, false, err)
    }
    let (mutable status, _tmp_1) = io::read_all(os::new_file((fd as uintptr), status_file))
    err = _tmp_1
    if err != nil {
        return (false, false, err)
    }
    let mutable lines = bytes::split(status, ([byte]) { '\n' })
    let mutable state_line_idx = -1
    for (i, line) in lines {
        if bytes::has_prefix(line, ("State:" as [byte])) {
            state_line_idx = i
            break
        }
    }
    if state_line_idx < 0 {
        return (false, false, fmt::errorf("unexpected status file format: %s:\n%s", status_file, status))
    }
    let mutable state_line = bytes::split_n(lines[state_line_idx], ([byte]) { ':' }, 2)
    if state_line.length() != 2 {
        return (false, false, fmt::errorf("unexpected status file format: %s:\n%s", status_file, status))
    }
    return (not bytes::contains(state_line[1], ([byte]) { 'Z' }), true, nil)
}

function getcwd() -> (string, Error) {
    if not syscall::IMPLEMENTS_GETWD {
        return ("", nil)
    }
    let mutable buf: [byte; 4096] = ([byte; 4096])::zero()
    let (mutable n, mutable err) = syscall::getcwd(buf[..])
    if err != nil {
        return ("", err)
    }
    return ((buf[..<n - 1] as string), nil)
}

function unshare_fs() -> Error {
    let mutable err = syscall::unshare(syscall::CLONE_FS)
    if testenv::syscall_is_not_supported(err) {
        return err_not_permitted
    }
    return err
}

function chdir(mutable path: string) -> Error {
    return syscall::chdir(path)
}
