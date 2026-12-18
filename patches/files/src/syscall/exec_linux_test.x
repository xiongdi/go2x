// Copyright 2015 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
//x:build linux

// X 0.0.3 — src/syscall/exec_linux_test.x
module syscall_test

import bytes
import errors
import flag
import fmt
import internal.asan
import internal.platform
import internal.syscall.unix
import internal.testenv
import io
import os
import os.exec
import os.user
import path
import path.filepath
import runtime
import strconv
import strings
import syscall
import testing
import time
import unsafe

// whoami_newuser returns a command that runs "whoami" with CLONE_NEWUSER,
// mapping uid and gid 0 to the actual uid and gid of the test.
function whoami_newuser(mutable t: &testing::T, uid: integer, gid: integer, setgroups: boolean) -> &exec::Cmd {
    t.helper()
    testenv::must_have_exec_path(t, "whoami")
    let mutable cmd = testenv::command(t, "whoami")
    cmd.sys_proc_attr = &syscall::SysProcAttr {
        cloneflags: syscall::CLONE_NEWUSER,
        uid_mappings: [syscall::SysProcIDMap { container_id: 0, host_id: uid, size: 1 }],
        gid_mappings: [syscall::SysProcIDMap { container_id: 0, host_id: gid, size: 1 }],
        gid_mappings_enable_setgroups: setgroups,
    }
    return cmd
}

export function test_clone_newuser_and_remap(mutable t: &testing::T) {
    for setgroups in (([boolean]) { false, true }) {
        t.run(fmt::sprintf("setgroups=%v", setgroups), function(mutable t: &testing::T) {
            let uid = os::getuid()
            let gid = os::getgid()
            let mutable cmd = whoami_newuser(t, uid, gid, setgroups)
            let (out, err) = cmd.combined_output()
            t.logf("%v: %v", cmd, err)
            if uid != 0 and setgroups {
                t.logf("as non-root, expected permission error due to unprivileged gid_map")
                if not os::is_permission(err) {
                    if err == nil {
                        t.skipf("unexpected success: probably old kernel without security fix?")
                    }
                    if testenv::syscall_is_not_supported(err) {
                        t.skipf("skipping: CLONE_NEWUSER appears to be unsupported")
                    }
                    t.fatalf("got non-permission error")
                }
                return
            }
            if err != nil {
                if testenv::syscall_is_not_supported(err) {
                    t.skipf("skipping: CLONE_NEWUSER appears to be unsupported")
                }
                t.fatalf("unexpected command failure; output:\n%s", out)
            }
            let sout = strings::trim_space(out as string)
            let want = "root"
            if sout != want {
                t.fatalf("whoami = %q; want %q", out, want)
            }
        })
    }
}

export function test_empty_cred_groups_disable_setgroups(mutable t: &testing::T) {
    let mutable cmd = whoami_newuser(t, os::getuid(), os::getgid(), false)
    cmd.sys_proc_attr.credential = &syscall::Credential {}
    {
        let err = cmd.run()
        if err != nil {
            if testenv::syscall_is_not_supported(err) {
                t.skipf("skipping: %v: %v", cmd, err)
            }
            t.fatal(err)
        }
    }
}

export function test_unshare(mutable t: &testing::T) {
    let path = "/proc/net/dev"
    {
        let (_, err) = os::stat(path)
        if err != nil {
            if os::is_not_exist(err) {
                t.skip("kernel doesn't support proc filesystem")
            }
            if os::is_permission(err) {
                t.skip("unable to test proc filesystem due to permissions")
            }
            t.fatal(err)
        }
    }
    let (b, mutable err) = os::read_file(path)
    if err != nil {
        t.fatal(err)
    }
    let orig = strings::trim_space(b as string)
    if strings::contains(orig, "lo:") and strings::count(orig, ":") == 1 {
        t.skip("not enough network interfaces to test unshare with")
    }
    let mutable cmd = testenv::command(t, "cat", path)
    cmd.sys_proc_attr = &syscall::SysProcAttr { unshareflags: syscall::CLONE_NEWNET }
    let (out, _re_0_1) = cmd.combined_output()
    err = _re_0_1
    if err != nil {
        if testenv::syscall_is_not_supported(err) {
            t.skipf("skipping due to permission error: %v", err)
        }
        t.fatalf("Cmd failed with err %v, output: %s", err, out)
    }
    let sout = strings::trim_space(out as string)
    if not strings::contains(sout, "lo:") {
        t.fatalf("Expected lo network interface to exist, got %s", sout)
    }
    let orig_lines = strings::split(orig, "\n")
    let lines = strings::split(sout, "\n")
    if lines.length() >= orig_lines.length() {
        t.logf("%s before unshare:\n%s", path, orig)
        t.logf("%s after unshare:\n%s", path, sout)
        t.fatalf("Got %d lines of output, want < %d", lines.length(), orig_lines.length())
    }
}

export function test_group_cleanup(mutable t: &testing::T) {
    testenv::must_have_exec_path(t, "id")
    let mutable cmd = testenv::command(t, "id")
    cmd.sys_proc_attr = &syscall::SysProcAttr { credential: &syscall::Credential { uid: 0, gid: 0 } }
    let (out, err) = cmd.combined_output()
    if err != nil {
        if testenv::syscall_is_not_supported(err) {
            t.skipf("skipping: %v: %v", cmd, err)
        }
        t.fatalf("Cmd failed with err %v, output: %s", err, out)
    }
    let str_out = strings::trim_space(out as string)
    t.logf("id: %s", str_out)
    let expected = "uid=0(root) gid=0(root)"
    if not strings::has_prefix(str_out, expected) {
        t.errorf("expected prefix: %q", expected)
    }
}

export function test_group_cleanup_user_namespace(mutable t: &testing::T) {
    testenv::must_have_exec_path(t, "id")
    let mutable cmd = testenv::command(t, "id")
    let uid = os::getuid()
    let gid = os::getgid()
    cmd.sys_proc_attr = &syscall::SysProcAttr {
        cloneflags: syscall::CLONE_NEWUSER,
        credential: &syscall::Credential { uid: uid as uint32, gid: gid as uint32 },
        uid_mappings: [syscall::SysProcIDMap { container_id: 0, host_id: uid, size: 1 }],
        gid_mappings: [syscall::SysProcIDMap { container_id: 0, host_id: gid, size: 1 }],
    }
    let (out, err) = cmd.combined_output()
    if err != nil {
        if testenv::syscall_is_not_supported(err) {
            t.skipf("skipping: %v: %v", cmd, err)
        }
        t.fatalf("Cmd failed with err %v, output: %s", err, out)
    }
    let str_out = strings::trim_space(out as string)
    t.logf("id: %s", str_out)
    let expected = "uid=0(root) gid=0(root) groups=0(root)"
    if not strings::has_prefix(str_out, expected) {
        t.errorf("expected prefix: %q", expected)
    }
}

// Test for https://go.dev/issue/19661: unshare fails because systemd
// has forced / to be shared
export function test_unshare_mount_name_space(mutable t: &testing::T) {
    const MOUNT_NOT_SUPPORTED = "mount is not supported: "
    if os::getenv("GO_WANT_HELPER_PROCESS") == "1" {
        let dir = flag::args()[0]
        let err = syscall::mount("none", dir, "proc", 0, "")
        if testenv::syscall_is_not_supported(err) {
            fmt::print(MOUNT_NOT_SUPPORTED, err)
        } else if err != nil {
            fmt::fprintf(os::stderr, "unshare: mount %s: %v\n", dir, err)
            os::exit(2)
        }
        os::exit(0)
    }
    let exe = testenv::executable(t)
    let d = t.temp_dir()
    t.cleanup(function() {
        {
            let (_, err) = os::stat(d)
            if err == nil {
                syscall::unmount(d, syscall::MNT_FORCE)
            }
        }
    })
    let mutable cmd = testenv::command(t, exe, "-test.run=^test_unshare_mount_name_space$", d)
    cmd.env = cmd.environ().appending("GO_WANT_HELPER_PROCESS=1")
    cmd.sys_proc_attr = &syscall::SysProcAttr { unshareflags: syscall::CLONE_NEWNS }
    let (out, err) = cmd.combined_output()
    if err != nil {
        if testenv::syscall_is_not_supported(err) {
            t.skipf("skipping: could not start process with CLONE_NEWNS: %v", err)
        }
        t.fatalf("unshare failed: %v\n%s", err, out)
    } else if out.length() != 0 {
        if bytes::has_prefix(out, MOUNT_NOT_SUPPORTED as [byte]) {
            t.skipf("skipping: helper process reported %s", out)
        }
        t.fatalf("unexpected output from helper process: %s", out)
    }
    {
        let err = os::remove(d)
        if err != nil {
            t.errorf("rmdir failed on %v: %v", d, err)
        }
    }
}

// Test for Issue 20103: unshare fails when chroot is used
export function test_unshare_mount_name_space_chroot(mutable t: &testing::T) {
    const MOUNT_NOT_SUPPORTED = "mount is not supported: "
    if os::getenv("GO_WANT_HELPER_PROCESS") == "1" {
        let dir = flag::args()[0]
        let err = syscall::mount("none", dir, "proc", 0, "")
        if testenv::syscall_is_not_supported(err) {
            fmt::print(MOUNT_NOT_SUPPORTED, err)
        } else if err != nil {
            fmt::fprintf(os::stderr, "unshare: mount %s: %v\n", dir, err)
            os::exit(2)
        }
        os::exit(0)
    }
    let d = t.temp_dir()
    testenv::must_have_go_build(t)
    if platform::must_link_external(runtime::GOOS, runtime::GOARCH, false) {
        t.skipf("skipping: can't build static binary because %s/%s requires external linking", runtime::GOOS, runtime::GOARCH)
    }
    let x = filepath::join(d, "syscall.test")
    t.cleanup(function() {
        {
            let (_, err) = os::stat(d)
            if err == nil {
                syscall::unmount(d, syscall::MNT_FORCE)
            }
        }
    })
    let mutable cmd = testenv::command(t, testenv::go_tool_path(t), "test", "-c", "-o", x, "syscall")
    cmd.env = cmd.environ().appending("CX_ENABLED=0")
    {
        let (o, err) = cmd.combined_output()
        if err != nil {
            t.fatalf("%v: %v\n%s", cmd, err, o)
        }
    }
    cmd = testenv::command(t, "/syscall.test", "-test.run=^test_unshare_mount_name_space_chroot$", "/")
    cmd.env = cmd.environ().appending("GO_WANT_HELPER_PROCESS=1")
    cmd.sys_proc_attr = &syscall::SysProcAttr { chroot: d, unshareflags: syscall::CLONE_NEWNS }
    let (out, err) = cmd.combined_output()
    if err != nil {
        if testenv::syscall_is_not_supported(err) {
            t.skipf("skipping: could not start process with CLONE_NEWNS and Chroot %q: %v", d, err)
        }
        t.fatalf("unshare failed: %v\n%s", err, out)
    } else if out.length() != 0 {
        if bytes::has_prefix(out, MOUNT_NOT_SUPPORTED as [byte]) {
            t.skipf("skipping: helper process reported %s", out)
        }
        t.fatalf("unexpected output from helper process: %s", out)
    }
    {
        let err = os::remove(x)
        if err != nil {
            t.errorf("rm failed on %v: %v", x, err)
        }
    }
    {
        let err = os::remove(d)
        if err != nil {
            t.errorf("rmdir failed on %v: %v", d, err)
        }
    }
}

// Test for Issue 29789: unshare fails when uid/gid mapping is specified
export function test_unshare_uid_gid_mapping(mutable t: &testing::T) {
    if asan::ENABLED {
        t.skip("test fails with ASAN beause the ASAN leak checker fails finding memory regions")
    }
    if os::getenv("GO_WANT_HELPER_PROCESS") == "1" {
        defer os::exit(0)
        {
            let err = syscall::chroot(os::temp_dir())
            if err != nil {
                fmt::fprintln(os::stderr, err)
                os::exit(2)
            }
        }
    }
    if os::getuid() == 0 {
        t.skip("test exercises unprivileged user namespace, fails with privileges")
    }
    let exe = testenv::executable(t)
    let mutable cmd = testenv::command(t, exe, "-test.run=^test_unshare_uid_gid_mapping$")
    cmd.env = cmd.environ().appending("GO_WANT_HELPER_PROCESS=1")
    cmd.sys_proc_attr = &syscall::SysProcAttr {
        unshareflags: syscall::CLONE_NEWNS | syscall::CLONE_NEWUSER,
        gid_mappings_enable_setgroups: false,
        uid_mappings: [syscall::SysProcIDMap { container_id: 0, host_id: syscall::getuid(), size: 1 }],
        gid_mappings: [syscall::SysProcIDMap { container_id: 0, host_id: syscall::getgid(), size: 1 }],
    }
    let (out, err) = cmd.combined_output()
    if err != nil {
        if testenv::syscall_is_not_supported(err) {
            t.skipf("skipping: could not start process with CLONE_NEWNS and CLONE_NEWUSER: %v", err)
        }
        t.fatalf("Cmd failed with err %v, output: %s", err, out)
    }
}

function prepare_cgroup_fd(mutable t: &testing::T) -> (integer, string) {
    t.helper()
    const O_PATH = 0x200000
    // Requires cgroup v2.
    const PREFIX = "/sys/fs/cgroup"
    let (self_cg, mutable err) = os::read_file("/proc/self/cgroup")
    if err != nil {
        if os::is_not_exist(err) or os::is_permission(err) {
            t.skip(err)
        }
        t.fatal(err)
    }
    if bytes::count(self_cg, "\n" as [byte]) > 1 {
        t.skip("cgroup v2 not available")
    }
    let cg = bytes::trim_prefix(self_cg, "0::" as [byte])
    if cg.length() == self_cg.length() {
        t.skipf("cgroup v2 not available (/proc/self/cgroup contents: %q)", self_cg)
    }
    let (sub_cgroup, _re_1_1) = os::mkdir_temp(PREFIX + (bytes::trim_space(cg) as string), "subcg-")
    err = _re_1_1
    if err != nil {
        if os::is_not_exist(err) or testenv::syscall_is_not_supported(err) {
            t.skipf("skipping: %v", err)
        }
        t.fatal(err)
    }
    t.cleanup(function() {
        syscall::rmdir(sub_cgroup)
    })
    let (cgroup_fd, _re_2_1) = syscall::open(sub_cgroup, O_PATH, 0)
    err = _re_2_1
    if err != nil {
        t.fatal(&os::PathError { op: "open", path: sub_cgroup, err: err })
    }
    t.cleanup(function() {
        syscall::close(cgroup_fd)
    })
    return (cgroup_fd, "/" + path::base(sub_cgroup))
}

export function test_use_cgroup_fd(mutable t: &testing::T) {
    if os::getenv("GO_WANT_HELPER_PROCESS") == "1" {
        let (self_cg, err) = os::read_file("/proc/self/cgroup")
        if err != nil {
            fmt::fprintln(os::stderr, err)
            os::exit(2)
        }
        fmt::print(self_cg as string)
        os::exit(0)
    }
    let exe = testenv::executable(t)
    let (fd, suffix) = prepare_cgroup_fd(t)
    let mutable cmd = testenv::command(t, exe, "-test.run=^test_use_cgroup_fd$")
    cmd.env = cmd.environ().appending("GO_WANT_HELPER_PROCESS=1")
    cmd.sys_proc_attr = &syscall::SysProcAttr { use_cgroup_fd: true, cgroup_fd: fd }
    let (out, err) = cmd.combined_output()
    if err != nil {
        if testenv::syscall_is_not_supported(err) and not errors::is_(err, syscall::EINVAL) {
            t.skipf("clone3 with CLONE_INTO_CGROUP not available: %v", err)
        }
        t.fatalf("Cmd failed with err %v, output: %s", err, out)
    }
    if not bytes::has_suffix(bytes::trim_space(out), suffix as [byte]) {
        t.fatalf("got: %q, want: a line that ends with %q", out, suffix)
    }
}

export function test_clone_time_namespace(mutable t: &testing::T) {
    if os::getenv("GO_WANT_HELPER_PROCESS") == "1" {
        let (timens, err) = os::readlink("/proc/self/ns/time")
        if err != nil {
            fmt::fprintln(os::stderr, err)
            os::exit(2)
        }
        fmt::print(timens as string)
        os::exit(0)
    }
    let exe = testenv::executable(t)
    let mutable cmd = testenv::command(t, exe, "-test.run=^test_clone_time_namespace$")
    cmd.env = cmd.environ().appending("GO_WANT_HELPER_PROCESS=1")
    cmd.sys_proc_attr = &syscall::SysProcAttr { cloneflags: syscall::CLONE_NEWTIME }
    let (out, mutable err) = cmd.combined_output()
    if err != nil {
        if testenv::syscall_is_not_supported(err) {
            t.skipf("skipping, CLONE_NEWTIME not supported: %v", err)
        }
        t.fatalf("Cmd failed with err %v, output: %s", err, out)
    }
    let (timens, _re_3_1) = os::readlink("/proc/self/ns/time")
    err = _re_3_1
    if err != nil {
        t.fatal(err)
    }
    let parent_time_ns = timens
    let child_time_ns = out as string
    if child_time_ns == parent_time_ns {
        t.fatalf("expected child time namespace to be different from parent time namespace: %s", parent_time_ns)
    }
}

function test_pid_fd_inner(mutable t: &testing::T, userns: boolean) -> Error {
    if os::getenv("GO_WANT_HELPER_PROCESS") == "1" {
        time::sleep(time::HOUR)
    }
    let exe = testenv::executable(t)
    let mutable pidfd: integer = 0
    let mutable cmd = testenv::command(t, exe, "-test.run=^test_pid_fd$")
    cmd.env = cmd.environ().appending("GO_WANT_HELPER_PROCESS=1")
    cmd.sys_proc_attr = &syscall::SysProcAttr { pid_fd: &pidfd }
    if userns {
        cmd.sys_proc_attr.cloneflags = syscall::CLONE_NEWUSER
    }
    {
        let err = cmd.start()
        if err != nil {
            return err
        }
    }
    defer function() {
        cmd.process.kill()
        cmd.wait()
    }()
    t.log("got pidfd:", pidfd)
    if pidfd == -1 {
        t.skip("pidfd not supported")
    }
    defer syscall::close(pidfd)
    let sig = syscall::SIGINT
    {
        let err = unix::pid_fd_send_signal(pidfd as uintptr, sig)
        if err != nil {
            if err != syscall::EINVAL and testenv::syscall_is_not_supported(err) {
                t.skip("pidfd_send_signal syscall not supported:", err)
            }
            t.fatal("pidfd_send_signal syscall failed:", err)
        }
    }
    let err = cmd.wait()
    if cmd.process_state == nil or (assert_as<syscall::WaitStatus>(cmd.process_state.sys())).signal() != sig {
        t.fatal("unexpected child error:", err)
    }
    return nil
}

export function test_pid_fd(mutable t: &testing::T) {
    {
        let err = test_pid_fd_inner(t, false)
        if err != nil {
            t.fatal("can't start a process:", err)
        }
    }
}

export function test_pid_fd_with_user_ns(mutable t: &testing::T) {
    {
        let err = test_pid_fd_inner(t, true)
        if err != nil {
            if testenv::syscall_is_not_supported(err) {
                t.skip("userns not supported:", err)
            }
            t.fatal("can't start a process:", err)
        }
    }
}

export function test_pid_fd_clone3(mutable t: &testing::T) {
    *syscall::force_clone3 = true
    defer function() {
        *syscall::force_clone3 = false
    }()
    {
        let err = test_pid_fd_inner(t, false)
        if err != nil {
            if testenv::syscall_is_not_supported(err) {
                t.skip("clone3 not supported:", err)
            }
            t.fatal("can't start a process:", err)
        }
    }
}

struct CapHeader {
    version: uint32,
    pid: int32,
}

struct CapData {
    effective: uint32,
    permitted: uint32,
    inheritable: uint32,
}

export const CAP_SYS_TIME = 25

export const CAP_SYSLOG = 34

struct Caps {
    hdr: CapHeader,
    data: [CapData; 2],
}

function get_caps() -> (Caps, Error) {
    let mutable c = Caps {}
    {
        let (_, _, errno) = syscall::syscall(syscall::SYS_CAPGET, (&c.hdr) as unsafe::Pointer as uintptr, nil as unsafe::Pointer as uintptr, 0)
        if errno != 0 {
            return (c, fmt::errorf("SYS_CAPGET: %v", errno))
        }
    }
    {
        let (_, _, errno) = syscall::syscall(syscall::SYS_CAPGET, (&c.hdr) as unsafe::Pointer as uintptr, (&c.data[0]) as unsafe::Pointer as uintptr, 0)
        if errno != 0 {
            return (c, fmt::errorf("SYS_CAPGET: %v", errno))
        }
    }
    return (c, nil)
}

export function test_ambient_caps(t: &testing::T) {
    test_ambient_caps_inner(t, false)
}

export function test_ambient_caps_userns(mutable t: &testing::T) {
    let (b, err) = os::read_file("/proc/sys/kernel/apparmor_restrict_unprivileged_userns")
    if err == nil and strings::trim_space(b as string) == "1" {
        t.skip("AppArmor restriction for unprivileged user namespaces is enabled")
    }
    test_ambient_caps_inner(t, true)
}

function test_ambient_caps_inner(mutable t: &testing::T, userns: boolean) {
    if os::getenv("GO_WANT_HELPER_PROCESS") == "1" {
        let (caps, err) = get_caps()
        if err != nil {
            fmt::fprintln(os::stderr, err)
            os::exit(2)
        }
        if caps.data[0].effective & (1 << (CAP_SYS_TIME as uint)) == 0 {
            fmt::fprintln(os::stderr, "CAP_SYS_TIME unexpectedly not in the effective capability mask")
            os::exit(2)
        }
        if caps.data[1].effective & (1 << ((CAP_SYSLOG & 31) as uint)) == 0 {
            fmt::fprintln(os::stderr, "CAP_SYSLOG unexpectedly not in the effective capability mask")
            os::exit(2)
        }
        os::exit(0)
    }
    if runtime::GOOS == "android" {
        t.skip("skipping test on android; see Issue 27327")
    }
    let (u, mutable err) = user::lookup("nobody")
    if err != nil {
        t.skip("skipping: the nobody user does not exist; see Issue 71644")
    }
    let (uid, _re_4_1) = strconv::parse_int(u.uid, 0, 32)
    err = _re_4_1
    if err != nil {
        t.fatal(err)
    }
    let (gid, _re_5_1) = strconv::parse_int(u.gid, 0, 32)
    err = _re_5_1
    if err != nil {
        t.fatal(err)
    }
    let (mutable f, _re_6_1) = os::create_temp("", "gotest")
    err = _re_6_1
    if err != nil {
        t.fatal(err)
    }
    t.cleanup(function() {
        f.close()
        os::remove(f.name())
    })
    let exe = testenv::executable(t)
    let (mutable e, _re_7_1) = os::open(exe)
    err = _re_7_1
    if err != nil {
        t.fatal(err)
    }
    defer e.close()
    {
        let (_, err) = io::copy(f, e)
        if err != nil {
            t.fatal(err)
        }
    }
    {
        let err = f.chmod(0o755)
        if err != nil {
            t.fatal(err)
        }
    }
    {
        let err = f.close()
        if err != nil {
            t.fatal(err)
        }
    }
    let mutable cmd = testenv::command(t, f.name(), "-test.run=^" + t.name() + "$")
    cmd.env = cmd.environ().appending("GO_WANT_HELPER_PROCESS=1")
    cmd.stdout = os::stdout
    cmd.stderr = os::stderr
    cmd.sys_proc_attr = &syscall::SysProcAttr { credential: &syscall::Credential { uid: uid as uint32, gid: gid as uint32 }, ambient_caps: [CAP_SYS_TIME, CAP_SYSLOG] }
    if userns {
        cmd.sys_proc_attr.cloneflags = syscall::CLONE_NEWUSER
        const NOBODY = 65534
        let uid = os::getuid()
        let gid = os::getgid()
        cmd.sys_proc_attr.uid_mappings = ([syscall::SysProcIDMap]) { syscall::SysProcIDMap { container_id: NOBODY as integer, host_id: uid, size: 1 as integer } }
        cmd.sys_proc_attr.gid_mappings = ([syscall::SysProcIDMap]) { syscall::SysProcIDMap { container_id: NOBODY as integer, host_id: gid, size: 1 as integer } }
        cmd.sys_proc_attr.credential = &syscall::Credential { uid: NOBODY, gid: NOBODY }
    }
    {
        let err = cmd.run()
        if err != nil {
            if testenv::syscall_is_not_supported(err) {
                t.skipf("skipping: %v: %v", cmd, err)
            }
            t.fatal(err.error())
        }
    }
}
