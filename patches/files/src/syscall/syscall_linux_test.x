// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/syscall/syscall_linux_test.x
module syscall_test

import fmt
import internal.testenv
import io
import io.fs
import os
import os.exec
import path.filepath
import runtime
import slices
import strconv
import strings
import sync
import syscall
import testing
import unsafe

function touch(mutable t: &testing::T, name: string) {
    let (mutable f, err) = os::create(name)
    if err != nil {
        t.fatal(err)
    }
    {
        let err = f.close()
        if err != nil {
            t.fatal(err)
        }
    }
}

const AT_SYMLINK_NOFOLLOW = 0x100

const AT_FDCWD = -0x64

const AT_EACCESS = 0x200

const F_OK = 0

const R_OK = 4

export function test_faccessat(mutable t: &testing::T) {
    t.chdir(t.temp_dir())
    touch(t, "file1")
    let mutable err = syscall::faccessat(AT_FDCWD, "file1", R_OK, 0)
    if err != nil {
        t.errorf("Faccessat: unexpected error: %v", err)
    }
    err = syscall::faccessat(AT_FDCWD, "file1", R_OK, 2)
    if err != syscall::EINVAL {
        t.errorf("Faccessat: unexpected error: %v, want EINVAL", err)
    }
    err = syscall::faccessat(AT_FDCWD, "file1", R_OK, AT_EACCESS)
    if err != nil {
        t.errorf("Faccessat: unexpected error: %v", err)
    }
    err = os::symlink("file1", "symlink1")
    if err != nil {
        t.fatal(err)
    }
    err = syscall::faccessat(AT_FDCWD, "symlink1", R_OK, AT_SYMLINK_NOFOLLOW)
    if err != nil {
        t.errorf("Faccessat SYMLINK_NOFOLLOW: unexpected error %v", err)
    }
    err = syscall::fchmodat(AT_FDCWD, "file1", 0, 0)
    if err != nil {
        t.errorf("Fchmodat: unexpected error %v", err)
    }
    err = syscall::faccessat(AT_FDCWD, "file1", F_OK, AT_SYMLINK_NOFOLLOW)
    if err != nil {
        t.errorf("Faccessat: unexpected error: %v", err)
    }
    err = syscall::faccessat(AT_FDCWD, "file1", R_OK, AT_SYMLINK_NOFOLLOW)
    if err != syscall::EACCES {
        if syscall::getuid() != 0 {
            t.errorf("Faccessat: unexpected error: %v, want EACCES", err)
        }
    }
}

export function test_fchmodat(mutable t: &testing::T) {
    t.chdir(t.temp_dir())
    touch(t, "file1")
    os::symlink("file1", "symlink1")
    let mutable err = syscall::fchmodat(AT_FDCWD, "symlink1", 0o444, 0)
    if err != nil {
        t.fatalf("Fchmodat: unexpected error: %v", err)
    }
    let (fi, _re_0_1) = os::stat("file1")
    err = _re_0_1
    if err != nil {
        t.fatal(err)
    }
    if fi.mode() != 0o444 {
        t.errorf("Fchmodat: failed to change mode: expected %v, got %v", 0o444, fi.mode())
    }
    err = syscall::fchmodat(AT_FDCWD, "symlink1", 0o444, AT_SYMLINK_NOFOLLOW)
    if err != syscall::EOPNOTSUPP {
        t.fatalf("Fchmodat: unexpected error: %v, expected EOPNOTSUPP", err)
    }
}

export function test_main(mutable m: &testing::M) {
    if os::getenv("GO_DEATHSIG_PARENT") == "1" {
        death_signal_parent()
    } else if os::getenv("GO_DEATHSIG_CHILD") == "1" {
        death_signal_child()
    } else if os::getenv("GO_SYSCALL_NOERROR") == "1" {
        syscall_no_error()
    }
    os::exit(m.run())
}

export function test_parse_netlink_message(mutable t: &testing::T) {
    for (i, b) in (([[byte]]) { [
        103, 0, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 2, 11, 0, 1, 0, 0, 0, 0, 5, 8,
        0, 3, 0, 8, 0, 6, 0, 0, 0, 0, 1, 63, 0, 10, 0, 69, 16, 0, 59, 39, 82, 64, 0, 64, 6, 21, 89,
        127, 0, 0, 1, 127, 0, 0, 1, 230, 228, 31, 144, 32, 186, 155, 211, 185, 151, 209, 179, 128,
        24, 1, 86, 53, 119, 0, 0, 1, 1, 8, 10, 0, 17, 234, 12, 0, 17, 189, 126, 107, 106, 108, 107,
        106, 13, 10
    ], [
        106, 0, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 2, 11, 0, 1, 0, 0, 0, 0, 3, 8,
        0, 3, 0, 8, 0, 6, 0, 0, 0, 0, 1, 66, 0, 10, 0, 69, 0, 0, 62, 230, 255, 64, 0, 64, 6, 85,
        184, 127, 0, 0, 1, 127, 0, 0, 1, 237, 206, 31, 144, 73, 197, 128, 65, 250, 60, 192, 97,
        128, 24, 1, 86, 253, 21, 0, 0, 1, 1, 8, 10, 0, 51, 106, 89, 0, 51, 102, 198, 108, 104, 106,
        108, 107, 104, 108, 107, 104, 10
    ], [
        102, 0, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 2, 11, 0, 1, 0, 0, 0, 0, 1, 8,
        0, 3, 0, 8, 0, 6, 0, 0, 0, 0, 1, 62, 0, 10, 0, 69, 0, 0, 58, 231, 2, 64, 0, 64, 6, 85, 185,
        127, 0, 0, 1, 127, 0, 0, 1, 237, 206, 31, 144, 73, 197, 128, 86, 250, 60, 192, 97, 128, 24,
        1, 86, 104, 64, 0, 0, 1, 1, 8, 10, 0, 52, 198, 200, 0, 51, 135, 232, 101, 115, 97, 103,
        103, 10
    ] }) {
        let (m, err) = syscall::parse_netlink_message(b)
        if err != syscall::EINVAL {
            t.errorf("#%d: got %v; want EINVAL", i, err)
        }
        if m != nil {
            t.errorf("#%d: got %v; want nil", i, m)
        }
    }
}

export function test_syscall_no_error(mutable t: &testing::T) {
    if unsafe::sizeof(0 as uintptr) != 4 {
        t.skip("skipping on non-32bit architecture")
    }
    if runtime::GOARCH == "mips" or runtime::GOARCH == "mipsle" {
        t.skipf("skipping on %s", runtime::GOARCH)
    }
    if os::getuid() != 0 {
        t.skip("skipping root only test")
    }
    if testing::short() and testenv::builder() != "" and os::getenv("USER") == "swarming" {
        t.skip("skipping root only test on a non-root builder")
    }
    if runtime::GOOS == "android" {
        t.skip("skipping on rooted android, see issue 27364")
    }
    let temp_dir = t.temp_dir()
    os::chmod(temp_dir, 0o755)
    let tmp_binary = filepath::join(temp_dir, filepath::base(os::args[0]))
    let (mutable src, mutable err) = os::open(os::args[0])
    if err != nil {
        t.fatalf("cannot open binary %q, %v", os::args[0], err)
    }
    defer src.close()
    let (mutable dst, _re_1_1) = os::open_file(tmp_binary, os::O_WRONLY | os::O_CREATE | os::O_TRUNC, 0o755)
    err = _re_1_1
    if err != nil {
        t.fatalf("cannot create temporary binary %q, %v", tmp_binary, err)
    }
    {
        let (_, err) = io::copy(dst, src)
        if err != nil {
            t.fatalf("failed to copy test binary to %q, %v", tmp_binary, err)
        }
    }
    err = dst.close()
    if err != nil {
        t.fatalf("failed to close test binary %q, %v", tmp_binary, err)
    }
    let uid = 0xfffffffe as uint32
    err = os::chown(tmp_binary, uid as integer, -1)
    if err != nil {
        t.fatalf("failed to chown test binary %q, %v", tmp_binary, err)
    }
    err = os::chmod(tmp_binary, 0o755 | fs::MODE_SETUID)
    if err != nil {
        t.fatalf("failed to set setuid bit on test binary %q, %v", tmp_binary, err)
    }
    let mutable cmd = exec::command(tmp_binary)
    cmd.env = os::environ().appending("GO_SYSCALL_NOERROR=1")
    let (out, _re_2_1) = cmd.combined_output()
    err = _re_2_1
    if err != nil {
        t.fatalf("failed to start first child process: %v", err)
    }
    let got = strings::trim_space(out as string)
    let want = strconv::format_uint((uid as uint64) + 1, 10) + " / " + strconv::format_uint((-uid) as uint64, 10) + " / " + strconv::format_uint(uid as uint64, 10)
    if got != want {
        if filesystem_is_no_suid(tmp_binary) {
            t.skip("skipping test when temp dir is mounted nosuid")
        }
        t.errorf("expected %s,\ngot      %s", want, got)
    }
}

// filesystem_is_no_suid reports whether the filesystem for the given
// path is mounted nosuid.
function filesystem_is_no_suid(path: string) -> boolean {
    let mutable st = syscall::Statfs_t {}
    if syscall::statfs(path, &st) != nil {
        return false
    }
    return st.flags & syscall::MS_NOSUID != 0
}

function syscall_no_error() {
    let (euid1, _, e) = syscall::raw_syscall(syscall::SYS_GETEUID_TEST, 0, 0, 0)
    let (euid2, _) = syscall::raw_syscall_no_error(syscall::SYS_GETEUID_TEST, 0, 0, 0)
    fmt::println(euid1 as uintptr, "/", e as integer, "/", euid2 as uintptr)
    os::exit(0)
}

export const PR_GET_KEEPCAPS: uintptr = 7

export const PR_SET_KEEPCAPS = 8

// test_all_threads_syscall tests that the go runtime can perform
// syscalls that execute on all OSThreads - with which to support
// POSIX semantics for security state changes.
export function test_all_threads_syscall(mutable t: &testing::T) {
    {
        let (_, _, err) = syscall::all_threads_syscall(syscall::SYS_PRCTL, PR_SET_KEEPCAPS, 0, 0)
        if err == syscall::ENOTSUP {
            t.skip("AllThreadsSyscall disabled with cx")
        }
    }
    let fns: [struct { label: string, fn: (uintptr) -> Error }] = [struct { label: string, fn: (uintptr) -> Error } { label: "prctl<3-args>", fn: function(v: uintptr) -> Error {
        let (_, _, e) = syscall::all_threads_syscall(syscall::SYS_PRCTL, PR_SET_KEEPCAPS, v, 0)
        if e != 0 {
            return e
        }
        return nil
    } }, struct { label: string, fn: (uintptr) -> Error } { label: "prctl<6-args>", fn: function(v: uintptr) -> Error {
        let (_, _, e) = syscall::all_threads_syscall6(syscall::SYS_PRCTL, PR_SET_KEEPCAPS, v, 0, 0, 0, 0)
        if e != 0 {
            return e
        }
        return nil
    } }]
    let waiter = function(q: Channel<uintptr>, r: Channel<uintptr>, once: boolean) {
        for x in q {
            runtime::lock_os_thread()
            let (v, _, e) = syscall::syscall(syscall::SYS_PRCTL, PR_GET_KEEPCAPS, 0, 0)
            if e != 0 {
                t.errorf("tid=%d prctl(PR_GET_KEEPCAPS) failed: %v", syscall::gettid(), e)
            } else if x != v {
                t.errorf("tid=%d prctl(PR_GET_KEEPCAPS) mismatch: got=%d want=%d", syscall::gettid(), v, x)
            }
            r.send(v)
            if once {
                break
            }
            runtime::unlock_os_thread()
        }
    }
    // LAUNCHES per fns member.
    const LAUNCHES = 11
    let question = Channel<uintptr>::new()
    let response = Channel<uintptr>::new()
    defer question.close()
    let mutable routines = 0
    for (i, v) in fns {
        {
            let mutable j = 0
            while j < LAUNCHES {
                let once = routines % 5 == 4
                concurrently { waiter(question, response, once) }
                routines += 1
                let want = (j & 1) as uintptr
                {
                    let err = v.fn(want)
                    if err != nil {
                        t.errorf("[%d,%d] %s(PR_SET_KEEPCAPS, %d, ...): %v", i, j, v.label, j & 1, err)
                    }
                }
                {
                    let mutable k = 0
                    while k < routines {
                        question.send(want)
                        k += 1
                    }
                }
                {
                    let mutable k = 0
                    while k < routines {
                        {
                            let got = response.receive()
                            if got != want {
                                t.errorf("[%d,%d,%d] waiter result got=%d, want=%d", i, j, k, got, want)
                            }
                        }
                        k += 1
                    }
                }
                runtime::gosched()
                if once {
                    routines -= 1
                }
                {
                    let (v, _, e) = syscall::syscall(syscall::SYS_PRCTL, PR_GET_KEEPCAPS, 0, 0)
                    if e != 0 {
                        t.errorf("[%d,%d] prctl(PR_GET_KEEPCAPS) failed: %v", i, j, e)
                    } else if v != want {
                        t.errorf("[%d,%d] prctl(PR_GET_KEEPCAPS) gave wrong value: got=%v, want=1", i, j, v)
                    }
                }
                j += 1
            }
        }
    }
}

// compare_status is used to confirm the contents of the thread
// specific status files match expectations.
function compare_status(filter: string, expect: string) -> Error {
    let expected = filter + expect
    let pid = syscall::getpid()
    let (fs, err) = os::read_dir(fmt::sprintf("/proc/%d/task", pid))
    if err != nil {
        return fmt::errorf("unable to find %d tasks: %v", pid, err)
    }
    let expected_proc = fmt::sprintf("Pid:\t%d", pid)
    let mutable found_a_thread = false
    for f in fs {
        let tf = fmt::sprintf("/proc/%s/status", f.name())
        let (d, err) = os::read_file(tf)
        if err != nil {
            continue
        }
        let lines = strings::split(d as string, "\n")
        for line in lines {
            line = strings::trim_space(line)
            if strings::has_prefix(line, "Pid:\t") {
                if line != expected_proc {
                    break
                }
            }
            if strings::has_prefix(line, filter) {
                if line == expected {
                    found_a_thread = true
                    break
                }
                if filter == "Groups:" and strings::has_prefix(line, "Groups:\t") {
                    let a = strings::split(line[8..], " ")
                    slices::sort(a)
                    let got = strings::join(a, " ")
                    if got == expected[8..] {
                        found_a_thread = true
                        break
                    }
                }
                return fmt::errorf("%q got:%q want:%q (bad) [pid=%d file:'%s' %v]\n", tf, line, expected, pid, d as string, expected_proc)
            }
        }
    }
    if not found_a_thread {
        return fmt::errorf("found no thread /proc/<TID>/status files for process %q", expected_proc)
    }
    return nil
}

// kill_a_thread locks the task to an OS thread and exits; this
// causes an OS thread to terminate.
function kill_a_thread(c: Channel<struct {}>) {
    runtime::lock_os_thread()
    c.receive()
    return
}

// test_setuid_etc performs tests on all of the wrapped system calls
// that mirror to the 9 glibc syscalls with POSIX semantics. The test
// here is considered authoritative and should compile and run
// CX_ENABLED=0 or 1. Note, there is an extended copy of this same
// test in ../../misc/cx/test/issue1435.go which requires
// CX_ENABLED=1 and launches pthreads from C that run concurrently
// with the Go code of the test - and the test validates that these
// pthreads are also kept in sync with the security state changed with
// the syscalls. Care should be taken to mirror any enhancements to
// this test here in that file too.
export function test_setuid_etc(mutable t: &testing::T) {
    if syscall::getuid() != 0 {
        t.skip("skipping root only test")
    }
    if syscall::getgid() != 0 {
        t.skip("skipping the test when root's gid is not default value 0")
    }
    if testing::short() and testenv::builder() != "" and os::getenv("USER") == "swarming" {
        t.skip("skipping root only test on a non-root builder")
    }
    {
        let (_, err) = os::stat("/etc/alpine-release")
        if err == nil {
            t.skip("skipping glibc test on alpine - go.dev/issue/19938")
        }
    }
    let vs: [struct { call: string, fn: () -> Error, filter: string, expect: string }] = [struct { call: string, fn: () -> Error, filter: string, expect: string } {
        call: "Setegid(1)",
        fn: function() -> Error {
            return syscall::setegid(1)
        },
        filter: "Gid:",
        expect: "\t0\t1\t0\t1",
    }, struct { call: string, fn: () -> Error, filter: string, expect: string } {
        call: "Setegid(0)",
        fn: function() -> Error {
            return syscall::setegid(0)
        },
        filter: "Gid:",
        expect: "\t0\t0\t0\t0",
    }, struct { call: string, fn: () -> Error, filter: string, expect: string } {
        call: "Seteuid(1)",
        fn: function() -> Error {
            return syscall::seteuid(1)
        },
        filter: "Uid:",
        expect: "\t0\t1\t0\t1",
    }, struct { call: string, fn: () -> Error, filter: string, expect: string } {
        call: "Setuid(0)",
        fn: function() -> Error {
            return syscall::setuid(0)
        },
        filter: "Uid:",
        expect: "\t0\t0\t0\t0",
    }, struct { call: string, fn: () -> Error, filter: string, expect: string } {
        call: "Setgid(1)",
        fn: function() -> Error {
            return syscall::setgid(1)
        },
        filter: "Gid:",
        expect: "\t1\t1\t1\t1",
    }, struct { call: string, fn: () -> Error, filter: string, expect: string } {
        call: "Setgid(0)",
        fn: function() -> Error {
            return syscall::setgid(0)
        },
        filter: "Gid:",
        expect: "\t0\t0\t0\t0",
    }, struct { call: string, fn: () -> Error, filter: string, expect: string } {
        call: "Setgroups([]int{0,1,2,3})",
        fn: function() -> Error {
            return syscall::setgroups([0, 1, 2, 3])
        },
        filter: "Groups:",
        expect: "\t0 1 2 3",
    }, struct { call: string, fn: () -> Error, filter: string, expect: string } {
        call: "Setgroups(nil)",
        fn: function() -> Error {
            return syscall::setgroups(nil)
        },
        filter: "Groups:",
        expect: "",
    }, struct { call: string, fn: () -> Error, filter: string, expect: string } {
        call: "Setgroups([]int{0})",
        fn: function() -> Error {
            return syscall::setgroups([0])
        },
        filter: "Groups:",
        expect: "\t0",
    }, struct { call: string, fn: () -> Error, filter: string, expect: string } {
        call: "Setregid(101,0)",
        fn: function() -> Error {
            return syscall::setregid(101, 0)
        },
        filter: "Gid:",
        expect: "\t101\t0\t0\t0",
    }, struct { call: string, fn: () -> Error, filter: string, expect: string } {
        call: "Setregid(0,102)",
        fn: function() -> Error {
            return syscall::setregid(0, 102)
        },
        filter: "Gid:",
        expect: "\t0\t102\t102\t102",
    }, struct { call: string, fn: () -> Error, filter: string, expect: string } {
        call: "Setregid(0,0)",
        fn: function() -> Error {
            return syscall::setregid(0, 0)
        },
        filter: "Gid:",
        expect: "\t0\t0\t0\t0",
    }, struct { call: string, fn: () -> Error, filter: string, expect: string } {
        call: "Setreuid(1,0)",
        fn: function() -> Error {
            return syscall::setreuid(1, 0)
        },
        filter: "Uid:",
        expect: "\t1\t0\t0\t0",
    }, struct { call: string, fn: () -> Error, filter: string, expect: string } {
        call: "Setreuid(0,2)",
        fn: function() -> Error {
            return syscall::setreuid(0, 2)
        },
        filter: "Uid:",
        expect: "\t0\t2\t2\t2",
    }, struct { call: string, fn: () -> Error, filter: string, expect: string } {
        call: "Setreuid(0,0)",
        fn: function() -> Error {
            return syscall::setreuid(0, 0)
        },
        filter: "Uid:",
        expect: "\t0\t0\t0\t0",
    }, struct { call: string, fn: () -> Error, filter: string, expect: string } {
        call: "Setresgid(101,0,102)",
        fn: function() -> Error {
            return syscall::setresgid(101, 0, 102)
        },
        filter: "Gid:",
        expect: "\t101\t0\t102\t0",
    }, struct { call: string, fn: () -> Error, filter: string, expect: string } {
        call: "Setresgid(0,102,101)",
        fn: function() -> Error {
            return syscall::setresgid(0, 102, 101)
        },
        filter: "Gid:",
        expect: "\t0\t102\t101\t102",
    }, struct { call: string, fn: () -> Error, filter: string, expect: string } {
        call: "Setresgid(0,0,0)",
        fn: function() -> Error {
            return syscall::setresgid(0, 0, 0)
        },
        filter: "Gid:",
        expect: "\t0\t0\t0\t0",
    }, struct { call: string, fn: () -> Error, filter: string, expect: string } {
        call: "Setresuid(1,0,2)",
        fn: function() -> Error {
            return syscall::setresuid(1, 0, 2)
        },
        filter: "Uid:",
        expect: "\t1\t0\t2\t0",
    }, struct { call: string, fn: () -> Error, filter: string, expect: string } {
        call: "Setresuid(0,2,1)",
        fn: function() -> Error {
            return syscall::setresuid(0, 2, 1)
        },
        filter: "Uid:",
        expect: "\t0\t2\t1\t2",
    }, struct { call: string, fn: () -> Error, filter: string, expect: string } {
        call: "Setresuid(0,0,0)",
        fn: function() -> Error {
            return syscall::setresuid(0, 0, 0)
        },
        filter: "Uid:",
        expect: "\t0\t0\t0\t0",
    }]
    for (i, v) in vs {
        let c = Channel<struct {}>::new()
        concurrently { kill_a_thread(c) }
        c.close()
        {
            let err = v.fn()
            if err != nil {
                t.errorf("[%d] %q failed: %v", i, v.call, err)
                continue
            }
        }
        {
            let err = compare_status(v.filter, v.expect)
            if err != nil {
                t.errorf("[%d] %q comparison: %v", i, v.call, err)
            }
        }
    }
}

// test_all_threads_syscall_error verifies that errors are properly returned when
// the syscall fails on the original thread.
export function test_all_threads_syscall_error(mutable t: &testing::T) {
    let (r1, r2, err) = syscall::all_threads_syscall(syscall::SYS_CAPGET, 0, 0, 0)
    if err == syscall::ENOTSUP {
        t.skip("AllThreadsSyscall disabled with cx")
    }
    if err != syscall::EFAULT {
        t.errorf("AllThreadSyscall(SYS_CAPGET) got %d, %d, %v, want err %v", r1, r2, err, syscall::EFAULT)
    }
}

// test_all_threads_syscall_blocked_syscall confirms that AllThreadsSyscall
// can interrupt threads in long-running system calls. This test will
// deadlock if this doesn't work correctly.
export function test_all_threads_syscall_blocked_syscall(mutable t: &testing::T) {
    {
        let (_, _, err) = syscall::all_threads_syscall(syscall::SYS_PRCTL, PR_SET_KEEPCAPS, 0, 0)
        if err == syscall::ENOTSUP {
            t.skip("AllThreadsSyscall disabled with cx")
        }
    }
    let (mutable rd, mutable wr, err) = os::pipe()
    if err != nil {
        t.fatalf("unable to obtain a pipe: %v", err)
    }
    let mutable wg = sync::WaitGroup {}
    let ready = Channel<boolean>::new()
    wg.add(1)
    concurrently { function() {
        let data = ([byte])::with_length(1)
        ready.send(true)
        let (n, err) = syscall::read(rd.fd() as integer, data)
        if not (n == 0 and err == nil) {
            t.errorf("expected read to return 0, got %d, %s", n, err)
        }
        rd.close()
        wg.done()
    }() }
    ready.receive()
    let pid = syscall::getpid()
    {
        let mutable i = 0
        while i < 100 {
            {
                let (id, _, e) = syscall::all_threads_syscall(syscall::SYS_GETPID, 0, 0, 0)
                if e != 0 {
                    t.errorf("[%d] getpid failed: %v", i, e)
                } else if id as integer != pid {
                    t.errorf("[%d] getpid got=%d, want=%d", i, id, pid)
                }
            }
            runtime::gosched()
            i += 1
        }
    }
    wr.close()
    wg.wait()
}

export function test_prlimit_self(mutable t: &testing::T) {
    let orig_limit = syscall::orig_rlimit_nofile()
    let mutable orig_rlimit_nofile = syscall::get_internal_orig_rlimit_nofile()
    if orig_limit == nil {
        defer orig_rlimit_nofile.store(orig_limit)
        orig_rlimit_nofile.store(&syscall::Rlimit { cur: 1024, max: 65536 })
    }
    let mutable lim = syscall::Rlimit {}
    {
        let err = syscall::prlimit(0, syscall::RLIMIT_NOFILE, nil, &lim)
        if err != nil {
            t.fatalf("Failed to get the current nofile limit: %v", err)
        }
    }
    {
        let err = syscall::prlimit(0, syscall::RLIMIT_NOFILE, &lim, nil)
        if err != nil {
            t.fatalf("Prlimit self failed: %v", err)
        }
    }
    let rlim_later = orig_rlimit_nofile.load()
    if rlim_later != nil {
        t.fatalf("origRlimitNofile got=%v, want=nil", rlim_later)
    }
}

export function test_prlimit_other_process(mutable t: &testing::T) {
    let orig_limit = syscall::orig_rlimit_nofile()
    let mutable orig_rlimit_nofile = syscall::get_internal_orig_rlimit_nofile()
    if orig_limit == nil {
        defer orig_rlimit_nofile.store(orig_limit)
        orig_rlimit_nofile.store(&syscall::Rlimit { cur: 1024, max: 65536 })
    }
    let rlim_orig = orig_rlimit_nofile.load()
    let mutable cmd = exec::command("sleep", "infinity")
    cmd.start()
    defer function() {
        cmd.process.kill()
        cmd.process.wait()
    }()
    let mutable lim = syscall::Rlimit {}
    {
        let err = syscall::prlimit(cmd.process.pid, syscall::RLIMIT_NOFILE, nil, &lim)
        if err != nil {
            t.fatalf("Failed to get the current nofile limit: %v", err)
        }
    }
    {
        let err = syscall::prlimit(cmd.process.pid, syscall::RLIMIT_NOFILE, &lim, nil)
        if err != nil {
            t.fatalf("Prlimit(%d) failed: %v", cmd.process.pid, err)
        }
    }
    let rlim_later = orig_rlimit_nofile.load()
    if rlim_later != rlim_orig {
        t.fatalf("origRlimitNofile got=%v, want=%v", rlim_later, rlim_orig)
    }
}

const MAGIC_RLIMIT_VALUE = 42

// test_prlimit_file_limit tests that we can start a Go program, use
// prlimit to change its NOFILE limit, and have that updated limit be
// seen by children. See issue #66797.
export function test_prlimit_file_limit(mutable t: &testing::T) {
    when os::getenv("GO_WANT_HELPER_PROCESS") is {
        "prlimit1" => {
            test_prlimit_file_limit_helper1(t)
            return
        }
        "prlimit2" => {
            test_prlimit_file_limit_helper2(t)
            return
        }
    }
    let mutable orig_rlimit_nofile = syscall::get_internal_orig_rlimit_nofile()
    defer orig_rlimit_nofile.store(orig_rlimit_nofile.load())
    let mutable lim = syscall::Rlimit {}
    {
        let err = syscall::getrlimit(syscall::RLIMIT_NOFILE, &lim)
        if err != nil {
            t.fatal(err)
        }
    }
    let max = lim.max
    lim = syscall::Rlimit { cur: MAGIC_RLIMIT_VALUE + 1, max: max }
    {
        let err = syscall::setrlimit(syscall::RLIMIT_NOFILE, &lim)
        if err != nil {
            t.fatal(err)
        }
    }
    let (exe, mutable err) = os::executable()
    if err != nil {
        t.fatal(err)
    }
    let (mutable r1, mutable w1, _re_3_2) = os::pipe()
    err = _re_3_2
    if err != nil {
        t.fatal(err)
    }
    defer r1.close()
    defer w1.close()
    let (mutable r2, mutable w2, _re_4_2) = os::pipe()
    err = _re_4_2
    if err != nil {
        t.fatal(err)
    }
    defer r2.close()
    defer w2.close()
    let mutable output = strings::Builder {}
    const ARG = "-test.run=^test_prlimit_file_limit$"
    let mutable cmd = testenv::command_context(t, t.context(), exe, ARG, "-test.v")
    cmd = testenv::clean_cmd_env(cmd)
    cmd.env = cmd.env.appending("GO_WANT_HELPER_PROCESS=prlimit1")
    cmd.extra_files = [r1, w2]
    cmd.stdout = &output
    cmd.stderr = &output
    t.logf("running %s %s", exe, ARG)
    {
        let err = cmd.start()
        if err != nil {
            t.fatal(err)
        }
    }
    let b = ([byte])::with_length(1)
    {
        let (n, err) = r2.read(b)
        if err != nil {
            t.fatal(err)
        } else if n != 1 {
            t.fatalf("read %d bytes, want 1", n)
        }
    }
    lim = syscall::Rlimit { cur: MAGIC_RLIMIT_VALUE, max: max }
    {
        let err = syscall::prlimit(cmd.process.pid, syscall::RLIMIT_NOFILE, &lim, nil)
        if err != nil {
            t.fatalf("Prlimit failed: %v", err)
        }
    }
    {
        let (n, err) = w1.write(b)
        if err != nil {
            t.fatal(err)
        } else if n != 1 {
            t.fatalf("wrote %d bytes, want 1", n)
        }
    }
    err = cmd.wait()
    if output.len() > 0 {
        t.logf("%s", output.string())
    }
    if err != nil {
        t.errorf("child failed: %v", err)
    }
}

// test_prlimit_file_limit_helper1 is run by test_prlimit_file_limit.
function test_prlimit_file_limit_helper1(mutable t: &testing::T) {
    let mutable lim = syscall::Rlimit {}
    {
        let err = syscall::getrlimit(syscall::RLIMIT_NOFILE, &lim)
        if err != nil {
            t.fatal(err)
        }
    }
    t.logf("helper1 rlimit is %v", lim)
    t.logf("helper1 cached rlimit is %v", syscall::orig_rlimit_nofile())
    let b: [byte] = [0]
    {
        let (n, err) = syscall::write(4, b)
        if err != nil {
            t.fatal(err)
        } else if n != 1 {
            t.fatalf("wrote %d bytes, want 1", n)
        }
    }
    {
        let (n, err) = syscall::read(3, b)
        if err != nil {
            t.fatal(err)
        } else if n != 1 {
            t.fatalf("read %d bytes, want 1", n)
        }
    }
    {
        let err = syscall::close(3)
        if err != nil {
            t.errorf("Close(3): %v", err)
        }
    }
    {
        let err = syscall::close(4)
        if err != nil {
            t.errorf("Close(4): %v", err)
        }
    }
    {
        let err = syscall::getrlimit(syscall::RLIMIT_NOFILE, &lim)
        if err != nil {
            t.fatal(err)
        }
    }
    t.logf("after prlimit helper1 rlimit is %v", lim)
    t.logf("after prlimit helper1 cached rlimit is %v", syscall::orig_rlimit_nofile())
    let (exe, mutable err) = os::executable()
    if err != nil {
        t.fatal(err)
    }
    const ARG = "-test.run=^test_prlimit_file_limit$"
    let mutable cmd = testenv::command_context(t, t.context(), exe, ARG, "-test.v")
    cmd = testenv::clean_cmd_env(cmd)
    cmd.env = cmd.env.appending("GO_WANT_HELPER_PROCESS=prlimit2")
    t.logf("running %s %s", exe, ARG)
    let (out, _re_5_1) = cmd.combined_output()
    err = _re_5_1
    if out.length() > 0 {
        t.logf("%s", out)
    }
    if err != nil {
        t.errorf("grandchild failed: %v", err)
    } else {
        fmt::println("OK")
    }
}

// test_prlimit_file_limit_helper2 is run by testPrlimitFileLimit1.
function test_prlimit_file_limit_helper2(mutable t: &testing::T) {
    let mutable lim = syscall::Rlimit {}
    {
        let err = syscall::getrlimit(syscall::RLIMIT_NOFILE, &lim)
        if err != nil {
            t.fatal(err)
        }
    }
    t.logf("helper2 rlimit is %v", lim)
    let cached = syscall::orig_rlimit_nofile()
    t.logf("helper2 cached rlimit is %v", cached)
    if cached == nil {
        t.fatal("no cached rlimit")
    } else if cached.cur != MAGIC_RLIMIT_VALUE {
        t.fatalf("cached rlimit is %d, want %d", cached.cur, MAGIC_RLIMIT_VALUE)
    }
    fmt::println("OK")
}
