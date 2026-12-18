// Copyright 2014 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/os/os_windows_test.x
module os_test

import bytes
import errors
import fmt
import internal.godebug
import internal.poll
import internal.syscall.windows
import internal.syscall.windows.registry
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
import sync.atomic
import syscall
import testing
import time
import unicode.utf16
import unsafe

let mutable winsymlink = godebug::new("winsymlink")

let mutable winreadlinkvolume = godebug::new("winreadlinkvolume")

// For TestRawConnReadWrite.
alias SyscallDescriptor = syscall::Handle

export function test_same_windows_file(mutable t: &testing::T) {
    t.chdir(t.temp_dir())
    let (mutable f, mutable err) = os::create("a")
    if err != nil {
        t.fatal(err)
    }
    f.close()
    let (ia1, _re_0_1) = os::stat("a")
    err = _re_0_1
    if err != nil {
        t.fatal(err)
    }
    let (path, _re_1_1) = filepath::abs("a")
    err = _re_1_1
    if err != nil {
        t.fatal(err)
    }
    let (ia2, _re_2_1) = os::stat(path)
    err = _re_2_1
    if err != nil {
        t.fatal(err)
    }
    if not os::same_file(ia1, ia2) {
        t.errorf("files should be same")
    }
    let p = filepath::volume_name(path) + filepath::base(path)
    let (ia3, _re_3_1) = os::stat(p)
    err = _re_3_1
    if err != nil {
        t.fatal(err)
    }
    if not os::same_file(ia1, ia3) {
        t.errorf("files should be same")
    }
}

struct DirLinkTest {
    name: string,
    mklink: (string, string) -> Error,
    is_mount_point: boolean,
}

function test_dir_links(mutable t: &testing::T, tests: [DirLinkTest]) {
    let tmpdir = t.temp_dir()
    t.chdir(tmpdir)
    let dir = filepath::join(tmpdir, "dir")
    let mutable err = os::mkdir(dir, 0o777)
    if err != nil {
        t.fatal(err)
    }
    let (fi, _re_4_1) = os::stat(dir)
    err = _re_4_1
    if err != nil {
        t.fatal(err)
    }
    err = os::write_file(filepath::join(dir, "abc"), "abc" as [byte], 0o644)
    if err != nil {
        t.fatal(err)
    }
    for test in tests {
        let link = filepath::join(tmpdir, test.name + "_link")
        let mutable err = test.mklink(link, dir)
        if err != nil {
            t.errorf("creating link for %q test failed: %v", test.name, err)
            continue
        }
        let (data, _re_5_1) = os::read_file(filepath::join(link, "abc"))
        err = _re_5_1
        if err != nil {
            t.errorf("failed to read abc file: %v", err)
            continue
        }
        if data as string != "abc" {
            t.errorf("abc file is expected to have \"abc\" in it, but has %v", data)
            continue
        }
        let (fi1, _re_6_1) = os::stat(link)
        err = _re_6_1
        if err != nil {
            t.errorf("failed to stat link %v: %v", link, err)
            continue
        }
        {
            let tp = fi1.mode().type()
            if tp != fs::MODE_DIR {
                t.errorf("Stat(%q) is type %v; want %v", link, tp, fs::MODE_DIR)
                continue
            }
        }
        if fi1.name() != filepath::base(link) {
            t.errorf("Stat(%q).Name() = %q, want %q", link, fi1.name(), filepath::base(link))
            continue
        }
        if not os::same_file(fi, fi1) {
            t.errorf("%q should point to %q", link, dir)
            continue
        }
        let (fi2, _re_7_1) = os::lstat(link)
        err = _re_7_1
        if err != nil {
            t.errorf("failed to lstat link %v: %v", link, err)
            continue
        }
        let mutable want_type: fs::FileMode = 0
        if test.is_mount_point and winsymlink.value() != "0" {
            want_type = fs::MODE_IRREGULAR
        } else {
            want_type = fs::MODE_SYMLINK
        }
        {
            let tp = fi2.mode().type()
            if tp != want_type {
                t.errorf("Lstat(%q) is type %v; want %v", link, tp, want_type)
            }
        }
    }
}

// ReparseData is used to build reparse buffer data required for tests.
struct ReparseData {
    substitute_name: NamePosition,
    print_name: NamePosition,
    path_buf: [uint16],
}

struct NamePosition {
    offset: uint16,
    length: uint16,
}

function (mutable rd: &ReparseData).add_utf16s(s: [uint16]) -> uint16 {
    let off = rd.path_buf.length() * 2
    rd.path_buf = rd.path_buf.extend(s)
    return off as uint16
}

function (mutable rd: &ReparseData).add_string(s: string) -> (uint16, uint16) {
    let p = syscall::string_to_utf16(s)
    return (rd.add_utf16s(p), ((p.length() - 1) as uint16) * 2)
}

function (mutable rd: &ReparseData).add_substitute_name(name: string) {
    (rd.substitute_name.offset, rd.substitute_name.length) = rd.add_string(name)
}

function (mutable rd: &ReparseData).add_print_name(name: string) {
    (rd.print_name.offset, rd.print_name.length) = rd.add_string(name)
}

function (mutable rd: &ReparseData).add_string_no_nul(s: string) -> (uint16, uint16) {
    let mutable p = syscall::string_to_utf16(s)
    p = p[..<p.length() - 1]
    return (rd.add_utf16s(p), (p.length() as uint16) * 2)
}

function (mutable rd: &ReparseData).add_substitute_name_no_nul(name: string) {
    (rd.substitute_name.offset, rd.substitute_name.length) = rd.add_string_no_nul(name)
}

function (mutable rd: &ReparseData).add_print_name_no_nul(name: string) {
    (rd.print_name.offset, rd.print_name.length) = rd.add_string_no_nul(name)
}

// ReparseData.path_buffe_len returns length of rd pathBuf in bytes.
function (rd: &ReparseData).path_buffe_len() -> uint16 {
    return (rd.path_buf.length() as uint16) * 2
}

// Windows REPARSE_DATA_BUFFER contains union member, and cannot be
// translated into Go directly. _REPARSE_DATA_BUFFER type is to help
// construct alternative versions of Windows REPARSE_DATA_BUFFER with
// union part of SymbolicLinkReparseBuffer or MountPointReparseBuffer type.
struct REPARSE_DATA_BUFFER {
    header: windows::REPARSE_DATA_BUFFER_HEADER,
    detail: [byte; syscall::MAXIMUM_REPARSE_DATA_BUFFER_SIZE],
}

function create_dir_link(link: string, mutable rdb: &REPARSE_DATA_BUFFER) -> Error {
    let mutable err = os::mkdir(link, 0o777)
    if err != nil {
        return err
    }
    let mutable linkp = syscall::string_to_utf16(link)
    let (fd, _re_8_1) = syscall::create_file(&linkp[0], syscall::GENERIC_WRITE, 0, nil, syscall::OPEN_EXISTING, syscall::FILE_FLAG_OPEN_REPARSE_POINT | syscall::FILE_FLAG_BACKUP_SEMANTICS, 0)
    err = _re_8_1
    if err != nil {
        return err
    }
    defer syscall::close_handle(fd)
    let buflen = (rdb.header.reparse_data_length as uint32) + (unsafe::sizeof(rdb.header) as uint32)
    let mutable bytes_returned: uint32 = 0
    return syscall::device_io_control(fd, windows::FSCTL_SET_REPARSE_POINT, (&rdb.header) as unsafe::Pointer as &byte, buflen, nil, 0, &bytes_returned, nil)
}

function create_mount_point(link: string, mutable target: &ReparseData) -> Error {
    let mutable buf: &windows::MountPointReparseBuffer = nil
    let buflen = (unsafe::offsetof(buf.path_buffer) as uint16) + target.path_buffe_len()
    let mutable byteblob = ([byte])::with_length(buflen)
    buf = (&byteblob[0]) as unsafe::Pointer as &windows::MountPointReparseBuffer
    buf.substitute_name_offset = target.substitute_name.offset
    buf.substitute_name_length = target.substitute_name.length
    buf.print_name_offset = target.print_name.offset
    buf.print_name_length = target.print_name.length
    let pbuflen = target.path_buf.length()
    ((&buf.path_buffer[0]) as unsafe::Pointer as &[uint16; 2048])[..<pbuflen].clip().copy_from(target.path_buf)
    let mutable rdb = REPARSE_DATA_BUFFER {}
    rdb.header.reparse_tag = windows::IO_REPARSE_TAG_MOUNT_POINT
    rdb.header.reparse_data_length = buflen
    rdb.detail[..].copy_from(byteblob)
    return create_dir_link(link, &rdb)
}

export function test_directory_junction(mutable t: &testing::T) {
    let mutable tests: [DirLinkTest] = [DirLinkTest { name: "standard", is_mount_point: true, mklink: function(link: string, target: string) -> Error {
        let mutable t = ReparseData {}
        t.add_substitute_name("\\??\\" + target)
        t.add_print_name(target)
        return create_mount_point(link, &t)
    } }, DirLinkTest { name: "have_blank_print_name", is_mount_point: true, mklink: function(link: string, target: string) -> Error {
        let mutable t = ReparseData {}
        t.add_substitute_name("\\??\\" + target)
        t.add_print_name("")
        return create_mount_point(link, &t)
    } }]
    let (output, _) = testenv::command(t, "cmd", "/c", "mklink", "/?").output()
    let mklink_supports_junction_links = strings::contains(output as string, " /J ")
    if mklink_supports_junction_links {
        tests = tests.appending(DirLinkTest { name: "use_mklink_cmd", is_mount_point: true, mklink: function(link: string, target: string) -> Error {
            let (output, err) = testenv::command(t, "cmd", "/c", "mklink", "/J", link, target).combined_output()
            if err != nil {
                t.errorf("failed to run mklink %v %v: %v %q", link, target, err, output)
            }
            return nil
        } })
    } else {
        t.log("skipping \"use_mklink_cmd\" test, mklink does not supports directory junctions")
    }
    test_dir_links(t, tests)
}

function enable_current_thread_privilege(privilege_name: string) -> Error {
    let (ct, mutable err) = windows::get_current_thread()
    if err != nil {
        return err
    }
    let mutable t: syscall::Token = 0
    err = windows::open_thread_token(ct, syscall::TOKEN_QUERY | windows::TOKEN_ADJUST_PRIVILEGES, false, &t)
    if err != nil {
        return err
    }
    defer syscall::close_handle(t as syscall::Handle)
    let mutable tp = windows::TOKEN_PRIVILEGES {}
    let (priv_str, _re_9_1) = syscall::utf16_ptr_from_string(privilege_name)
    err = _re_9_1
    if err != nil {
        return err
    }
    err = windows::lookup_privilege_value(nil, priv_str, &tp.privileges[0].luid)
    if err != nil {
        return err
    }
    tp.privilege_count = 1
    tp.privileges[0].attributes = windows::SE_PRIVILEGE_ENABLED
    return windows::adjust_token_privileges(t, false, &tp, 0, nil, nil)
}

function create_symbolic_link(link: string, mutable target: &ReparseData, isrelative: boolean) -> Error {
    let mutable buf: &windows::SymbolicLinkReparseBuffer = nil
    let buflen = (unsafe::offsetof(buf.path_buffer) as uint16) + target.path_buffe_len()
    let mutable byteblob = ([byte])::with_length(buflen)
    buf = (&byteblob[0]) as unsafe::Pointer as &windows::SymbolicLinkReparseBuffer
    buf.substitute_name_offset = target.substitute_name.offset
    buf.substitute_name_length = target.substitute_name.length
    buf.print_name_offset = target.print_name.offset
    buf.print_name_length = target.print_name.length
    if isrelative {
        buf.flags = windows::SYMLINK_FLAG_RELATIVE
    }
    let pbuflen = target.path_buf.length()
    ((&buf.path_buffer[0]) as unsafe::Pointer as &[uint16; 2048])[..<pbuflen].clip().copy_from(target.path_buf)
    let mutable rdb = REPARSE_DATA_BUFFER {}
    rdb.header.reparse_tag = syscall::IO_REPARSE_TAG_SYMLINK
    rdb.header.reparse_data_length = buflen
    rdb.detail[..].copy_from(byteblob)
    return create_dir_link(link, &rdb)
}

export function test_directory_symbolic_link(mutable t: &testing::T) {
    let mutable tests: [DirLinkTest] = nil
    let (output, _) = testenv::command(t, "cmd", "/c", "mklink", "/?").output()
    let mklink_supports_directory_symbolic_links = strings::contains(output as string, " /D ")
    if mklink_supports_directory_symbolic_links {
        tests = tests.appending(DirLinkTest { name: "use_mklink_cmd", mklink: function(link: string, target: string) -> Error {
            let (output, err) = testenv::command(t, "cmd", "/c", "mklink", "/D", link, target).combined_output()
            if err != nil {
                t.errorf("failed to run mklink %v %v: %v %q", link, target, err, output)
            }
            return nil
        } })
    } else {
        t.log("skipping \"use_mklink_cmd\" test, mklink does not supports directory symbolic links")
    }
    runtime::lock_os_thread()
    defer runtime::unlock_os_thread()
    let mutable err = windows::impersonate_self(windows::SECURITY_IMPERSONATION)
    if err != nil {
        t.fatal(err)
    }
    defer windows::revert_to_self()
    err = enable_current_thread_privilege("SeCreateSymbolicLinkPrivilege")
    if err != nil {
        t.skipf("skipping some tests, could not enable \"SeCreateSymbolicLinkPrivilege\": %v", err)
    }
    tests = tests.appending_all([DirLinkTest { name: "use_os_pkg", mklink: function(link: string, target: string) -> Error {
        return os::symlink(target, link)
    } }, DirLinkTest { name: "standard", mklink: function(link: string, target: string) -> Error {
        let mutable t = ReparseData {}
        t.add_print_name(target)
        t.add_substitute_name("\\??\\" + target)
        return create_symbolic_link(link, &t, false)
    } }, DirLinkTest { name: "relative", mklink: function(link: string, target: string) -> Error {
        let mutable t = ReparseData {}
        t.add_substitute_name_no_nul(filepath::base(target))
        t.add_print_name_no_nul(filepath::base(target))
        return create_symbolic_link(link, &t, true)
    } }])
    test_dir_links(t, tests)
}

function must_have_workstation(mutable t: &testing::T) {
    let (mar, mutable err) = windows::open_sc_manager(nil, nil, windows::SERVICE_QUERY_STATUS)
    if err != nil {
        return
    }
    defer syscall::close_handle(mar)
    let (srv, _re_10_1) = windows::open_service(mar, syscall::string_to_utf16_ptr("LanmanWorkstation"), windows::SERVICE_QUERY_STATUS)
    err = _re_10_1
    if err != nil {
        return
    }
    defer syscall::close_handle(srv)
    let mutable state = windows::SERVICE_STATUS {}
    err = windows::query_service_status(srv, &state)
    if err != nil {
        return
    }
    if state.current_state != windows::SERVICE_RUNNING {
        t.skip("Requires the Windows service Workstation, but it is detected that it is not enabled.")
    }
}

export function test_network_symbolic_link(mutable t: &testing::T) {
    testenv::must_have_symlink(t)
    const NERR_SERVER_NOT_STARTED = 2114 as syscall::Errno
    let dir = t.temp_dir()
    t.chdir(dir)
    let pid = os::getpid()
    let share_name = fmt::sprintf("GoSymbolicLinkTestShare%d", pid)
    let share_path = filepath::join(dir, share_name)
    let test_dir = "TestDir"
    let mutable err = os::mkdir_all(filepath::join(share_path, test_dir), 0o777)
    if err != nil {
        t.fatal(err)
    }
    let (w_share_name, _re_11_1) = syscall::utf16_ptr_from_string(share_name)
    err = _re_11_1
    if err != nil {
        t.fatal(err)
    }
    let (w_share_path, _re_12_1) = syscall::utf16_ptr_from_string(share_path)
    err = _re_12_1
    if err != nil {
        t.fatal(err)
    }
    // Per https://learn.microsoft.com/en-us/windows/win32/api/lmshare/ns-lmshare-share_info_2:
    // “[The shi2_permissions field] indicates the shared resource's permissions
    // for servers running with share-level security. A server running user-level
    // security ignores this member.
    // …
    // Note that Windows does not support share-level security.”
    // So it shouldn't matter what permissions we set here.
    const PERMISSIONS = 0
    let mutable p = windows::SHARE_INFO_2 {
        netname: w_share_name,
        type: windows::STYPE_DISKTREE | windows::STYPE_TEMPORARY,
        remark: nil,
        permissions: PERMISSIONS,
        max_uses: 1,
        current_uses: 0,
        path: w_share_path,
        passwd: nil,
    }
    err = windows::net_share_add(nil, 2, (&p) as unsafe::Pointer as &byte, nil)
    if err != nil {
        if err == syscall::ERROR_ACCESS_DENIED or err == NERR_SERVER_NOT_STARTED {
            t.skipf("skipping: NetShareAdd: %v", err)
        }
        t.fatal(err)
    }
    defer function() {
        let err = windows::net_share_del(nil, w_share_name, 0)
        if err != nil {
            t.fatal(err)
        }
    }()
    let unc_path = "\\\\localhost\\" + share_name + "\\"
    let (fi1, _re_13_1) = os::stat(share_path)
    err = _re_13_1
    if err != nil {
        t.fatal(err)
    }
    let (fi2, _re_14_1) = os::stat(unc_path)
    err = _re_14_1
    if err != nil {
        must_have_workstation(t)
        t.fatal(err)
    }
    if not os::same_file(fi1, fi2) {
        t.fatalf("%q and %q should be the same directory, but not", share_path, unc_path)
    }
    let target = filepath::join(unc_path, test_dir)
    let link = "link"
    err = os::symlink(target, link)
    if err != nil {
        t.fatal(err)
    }
    defer os::remove(link)
    let (mutable got, _re_15_1) = os::readlink(link)
    err = _re_15_1
    if err != nil {
        t.fatal(err)
    }
    if got != target {
        t.errorf("os.Readlink(%#q): got %v, want %v", link, got, target)
    }
    (got, err) = filepath::eval_symlinks(link)
    if err != nil {
        t.fatal(err)
    }
    if got != target {
        t.errorf("filepath.EvalSymlinks(%#q): got %v, want %v", link, got, target)
    }
}

export function test_stat_lx_sym_link(mutable t: &testing::T) {
    {
        let (_, err) = exec::look_path("wsl")
        if err != nil {
            t.skip("skipping: WSL not detected")
        }
    }
    // Check that WSL actually runs before changing into the temporary
    // directory: a broken WSL can leave a process holding that directory
    // and make the TempDir cleanup fail.
    {
        let (_, err) = testenv::command(t, "wsl", "-e", "/bin/true").output()
        if err != nil {
            t.skipf("skipping: WSL is not correctly installed: %v", err)
        }
    }
    t.chdir(t.temp_dir())
    const TARGET = "target"
    const LINK = "link"
    let (_, mutable err) = testenv::command(t, "wsl", "/bin/mkdir", TARGET).output()
    if err != nil {
        t.skipf("skipping: WSL is not correctly installed: %v", err)
    }
    (_, err) = testenv::command(t, "wsl", "/bin/ln", "-s", TARGET, LINK).output()
    if err != nil {
        t.fatal(err)
    }
    let (fi, _re_16_1) = os::lstat(LINK)
    err = _re_16_1
    if err != nil {
        t.fatal(err)
    }
    {
        let m = fi.mode()
        if m & fs::MODE_SYMLINK != 0 {
            t.skip("skipping: WSL created reparse tag IO_REPARSE_TAG_SYMLINK instead of an IO_REPARSE_TAG_LX_SYMLINK")
        }
    }
    (_, err) = os::stat(LINK)
    const ERROR_CANT_ACCESS_FILE = 1920 as syscall::Errno
    if err == nil or not errors::is_(err, ERROR_CANT_ACCESS_FILE) {
        t.fatalf("os.Stat(%q): got %v, want ERROR_CANT_ACCESS_FILE", LINK, err)
    }
}

export function test_start_process_attr(mutable t: &testing::T) {
    t.parallel()
    let (mutable p, err) = os::start_process(os::getenv("COMSPEC"), ["/c", "cd"], &os::ProcAttr {})
    if err != nil {
        return
    }
    defer p.wait()
    t.fatalf("StartProcess expected to fail, but succeeded.")
}

export function test_share_not_exist_error(mutable t: &testing::T) {
    if testing::short() {
        t.skip("slow test that uses network; skipping")
    }
    t.parallel()
    let (_, err) = os::stat("\\\\no_such_server\\no_such_share\\no_such_file")
    if err == nil {
        t.fatal("stat succeeded, but expected to fail")
    }
    if not os::is_not_exist(err) {
        t.fatalf("os.Stat failed with %q, but os.IsNotExist(err) is false", err)
    }
}

export function test_bad_net_path_error(mutable t: &testing::T) {
    const ERROR_BAD_NETPATH = 53 as syscall::Errno
    if not os::is_not_exist(ERROR_BAD_NETPATH) {
        t.fatal("os.IsNotExist(syscall.Errno(53)) is false, but want true")
    }
}

export function test_stat_dir(mutable t: &testing::T) {
    t.chdir(t.temp_dir())
    let (mutable f, mutable err) = os::open(".")
    if err != nil {
        t.fatal(err)
    }
    defer f.close()
    let (fi, _re_17_1) = f.stat()
    err = _re_17_1
    if err != nil {
        t.fatal(err)
    }
    err = os::chdir("..")
    if err != nil {
        t.fatal(err)
    }
    let (fi2, _re_18_1) = f.stat()
    err = _re_18_1
    if err != nil {
        t.fatal(err)
    }
    if not os::same_file(fi, fi2) {
        t.fatal("race condition occurred")
    }
}

export function test_open_volume_name(mutable t: &testing::T) {
    let tmpdir = t.temp_dir()
    t.chdir(tmpdir)
    let want = ["file1", "file2", "file3", "gopher.txt"]
    slices::sort(want)
    for name in want {
        let err = os::write_file(filepath::join(tmpdir, name), nil, 0o777)
        if err != nil {
            t.fatal(err)
        }
    }
    let (mutable f, mutable err) = os::open(filepath::volume_name(tmpdir))
    if err != nil {
        t.fatal(err)
    }
    defer f.close()
    let (have, _re_19_1) = f.readdirnames(-1)
    err = _re_19_1
    if err != nil {
        t.fatal(err)
    }
    slices::sort(have)
    if not slices::equal(want, have) {
        t.fatalf("unexpected file list %q, want %q", have, want)
    }
}

export function test_delete_read_only(mutable t: &testing::T) {
    t.parallel()
    let tmpdir = t.temp_dir()
    let p = filepath::join(tmpdir, "a")
    let (mutable f, mutable err) = os::open_file(p, os::O_CREATE, 0o400)
    if err != nil {
        t.fatal(err)
    }
    f.close()
    {
        err = os::chmod(p, 0o400)
        if err != nil {
            t.fatal(err)
        }
    }
    {
        err = os::remove(p)
        if err != nil {
            t.fatal(err)
        }
    }
}

export function test_read_stdin(mutable t: &testing::T) {
    let old = poll::read_console
    defer function() {
        poll::read_console = old
    }()
    let (p, mutable err) = syscall::get_current_process()
    if err != nil {
        t.fatalf("Unable to get handle to current process: %v", err)
    }
    let mutable stdin_duplicate: syscall::Handle = 0
    err = syscall::duplicate_handle(p, syscall::stdin as syscall::Handle, p, &stdin_duplicate, 0, false, syscall::DUPLICATE_SAME_ACCESS)
    if err != nil {
        t.fatalf("Unable to duplicate stdin: %v", err)
    }
    let mutable test_console = os::new_console_file(stdin_duplicate, "test")
    let tests = ["abc", "äöü", "\u3042", "“hi”™", "hello\x1aworld", "\U0001F648\U0001F649\U0001F64A"]
    for console_size in (([integer]) { 1, 2, 3, 10, 16, 100, 1000 }) {
        for read_size in (([integer]) { 1, 2, 3, 4, 5, 8, 10, 16, 20, 50, 100 }) {
            for s in tests {
                t.run(fmt::sprintf("c%d/r%d/%s", console_size, read_size, s), function(mutable t: &testing::T) {
                    let mutable s16 = utf16::encode(s as [character])
                    poll::read_console = function(h: syscall::Handle, buf: &uint16, toread: uint32, mutable read: &uint32, input_control: &byte) -> Error {
                        if input_control != nil {
                            t.fatalf("inputControl not nil")
                        }
                        let mutable n = toread as integer
                        if n > console_size {
                            n = console_size
                        }
                        n = (buf as unsafe::Pointer as &[uint16; 10000])[..<n].clip().copy_from(s16)
                        s16 = s16[n..]
                        *read = n as uint32
                        t.logf("read %d -> %d", toread, *read)
                        return nil
                    }
                    let mutable all: [string] = nil
                    let mutable buf: [byte] = nil
                    let chunk = ([byte])::with_length(read_size)
                    loop {
                        let (n, err) = test_console.read(chunk)
                        buf = buf.extend(chunk[..<n])
                        if err == io::eof {
                            all = all.appending(buf as string)
                            if all.length() >= 5 {
                                break
                            }
                            buf = buf[..<0]
                        } else if err != nil {
                            t.fatalf("reading %q: error: %v", s, err)
                        }
                        if buf.length() >= 2000 {
                            t.fatalf("reading %q: stuck in loop: %q", s, buf)
                        }
                    }
                    let mutable want = strings::split(s, "\x1a")
                    while want.length() < 5 {
                        want = want.appending("")
                    }
                    if not slices::equal(all, want) {
                        t.errorf("reading %q:\nhave %x\nwant %x", s, all, want)
                    }
                })
            }
        }
    }
}

export function test_stat_pagefile(mutable t: &testing::T) {
    t.parallel()
    const PATH = "c:\\pagefile.sys"
    let (fi, err) = os::stat(PATH)
    if err == nil {
        if fi.name() == "" {
            t.fatalf("Stat(%q).Name() is empty", PATH)
        }
        t.logf("Stat(%q).Size() = %v", PATH, fi.size())
        return
    }
    if os::is_not_exist(err) {
        t.skip("skipping because c:\\pagefile.sys is not found")
    }
    t.fatal(err)
}

// syscall_command_line_to_argv calls syscall.CommandLineToArgv
// and converts returned result into []string.
function syscall_command_line_to_argv(cmd: string) -> ([string], Error) {
    let mutable argc: int32 = 0
    let (argv, err) = syscall::command_line_to_argv(&syscall::string_to_utf16(cmd)[0], &argc)
    if err != nil {
        return (nil, err)
    }
    defer syscall::local_free(argv as unsafe::Pointer as uintptr as syscall::Handle)
    let mutable args: [string] = nil
    for v in (*argv)[..<argc] {
        args = args.appending(syscall::utf16_to_string((*v)[..]))
    }
    return (args, nil)
}

// compare_command_line_to_argv_with_syscall ensures that
// os.CommandLineToArgv(cmd) and syscall.CommandLineToArgv(cmd)
// return the same result.
function compare_command_line_to_argv_with_syscall(mutable t: &testing::T, cmd: string) {
    let (syscall_args, err) = syscall_command_line_to_argv(cmd)
    if err != nil {
        t.fatal(err)
    }
    let args = os::command_line_to_argv(cmd)
    {
        let want = fmt::sprintf("%q", syscall_args)
        let have = fmt::sprintf("%q", args)
        if want != have {
            t.errorf("testing os.commandLineToArgv(%q) failed: have %q want %q", cmd, args, syscall_args)
            return
        }
    }
}

export function test_cmd_args(mutable t: &testing::T) {
    if testing::short() {
        t.skipf("in short mode; skipping test that builds a binary")
    }
    t.parallel()
    let tmpdir = t.temp_dir()
    const PROG = "module main\n\nimport fmt\nimport os\n\nfunction main() {\n    fmt::printf(\"%q\", os::args)\n}\n"
    let src = filepath::join(tmpdir, "main.x")
    {
        let err = os::write_file(src, PROG as [byte], 0o666)
        if err != nil {
            t.fatal(err)
        }
    }
    let exe = filepath::join(tmpdir, "main.exe")
    let mutable cmd = testenv::command(t, testenv::go_tool_path(t), "build", "-o", exe, src)
    cmd.dir = tmpdir
    let (out, err) = cmd.combined_output()
    if err != nil {
        t.fatalf("building main.exe failed: %v\n%s", err, out)
    }
    let cmds = [
        "", " a b c", " \"", " \"\"", " \"\"\"", " \"\" a", " \"123\"", " \\\"123\\\"",
        " \\\"123 456\\\"", " \\\\\"", " \\\\\\\"", " \\\\\\\\\\\"", " \\\\\\\"x",
        " \"\"\"\"\\\"\"\\\\\\\"", " abc", " \\\\\\\\\\\"\"x\"\"\"y z", "\tb\t\"x\ty\"",
        " \"Брад\" d e", " \"abc\" d e", " a\\\\b d\"e f\"g h", " a\\\\\\\"b c d",
        " a\\\\\\\\\"b c\" d e", " CallMeIshmael", " \"Call Me Ishmael\"", " Cal\"l Me I\"shmael",
        " CallMe\\\"Ishmael", " \"CallMe\\\"Ishmael\"", " \"Call Me Ishmael\\\\\"",
        " \"CallMe\\\\\\\"Ishmael\"", " a\\\\\\b", " \"a\\\\\\b\"", " \"\\\"Call Me Ishmael\\\"\"",
        " \"C:\\TEST A\\\\\"", " \"\\\"C:\\TEST A\\\\\\\"\"", " \"a b c\"  d  e",
        " \"ab\\\"c\"  \"\\\\\"  d", " a\\\\\\b d\"e f\"g h", " a\\\\\\\"b c d",
        " a\\\\\\\\\"b c\" d e", " \"a b c\"\"", " \"\"\"CallMeIshmael\"\"\"  b  c",
        " \"\"\"Call Me Ishmael\"\"\"", " \"\"\"\"Call Me Ishmael\"\" b c"
    ]
    for cmd in cmds {
        compare_command_line_to_argv_with_syscall(t, "test" + cmd)
        compare_command_line_to_argv_with_syscall(t, "\"cmd line\"" + cmd)
        compare_command_line_to_argv_with_syscall(t, exe + cmd)
        let args = os::command_line_to_argv(exe + cmd)
        let (out, err) = testenv::command(t, args[0], args[1..]...).combined_output()
        if err != nil {
            t.fatalf("running %q failed: %v\n%v", args, err, out as string)
        }
        {
            let want = fmt::sprintf("%q", args)
            let have = out as string
            if want != have {
                t.errorf("wrong output of executing %q: have %q want %q", args, have, want)
                continue
            }
        }
    }
}

function find_one_drive_dir() -> (string, Error) {
    // as per https://stackoverflow.com/questions/42519624/how-to-determine-location-of-onedrive-on-windows-7-and-8-in-c
    const ONEDRIVEKEY = "SOFTWARE\\Microsoft\\OneDrive"
    let (k, mutable err) = registry::open_key(registry::CURRENT_USER, ONEDRIVEKEY, registry::READ)
    if err != nil {
        return ("", fmt::errorf("OpenKey(%q) failed: %v", ONEDRIVEKEY, err))
    }
    defer k.close()
    let (mutable path, valtype, _re_20_2) = k.get_string_value("UserFolder")
    err = _re_20_2
    if err != nil {
        return ("", fmt::errorf("reading UserFolder failed: %v", err))
    }
    if valtype == registry::EXPAND_SZ or valtype == registry::SZ {
        let (expanded, err) = registry::expand_string(path)
        if err != nil {
            return ("", fmt::errorf("expanding UserFolder failed: %v", err))
        }
        path = expanded
    }
    return (path, nil)
}

// test_one_drive verifies that OneDrive folder is a directory and not a symlink.
export function test_one_drive(mutable t: &testing::T) {
    t.parallel()
    let (dir, err) = find_one_drive_dir()
    if err != nil {
        t.skipf("Skipping, because we did not find OneDrive directory: %v", err)
    }
    test_dir_stats(t, dir)
}

export function test_windows_dev_null_file(mutable t: &testing::T) {
    t.parallel()
    let (mutable f1, mutable err) = os::open("NUL")
    if err != nil {
        t.fatal(err)
    }
    defer f1.close()
    let (fi1, _re_21_1) = f1.stat()
    err = _re_21_1
    if err != nil {
        t.fatal(err)
    }
    let (mutable f2, _re_22_1) = os::open("nul")
    err = _re_22_1
    if err != nil {
        t.fatal(err)
    }
    defer f2.close()
    let (fi2, _re_23_1) = f2.stat()
    err = _re_23_1
    if err != nil {
        t.fatal(err)
    }
    if not os::same_file(fi1, fi2) {
        t.errorf("\"NUL\" and \"nul\" are not the same file")
    }
}

export function test_file_stat_nul(mutable t: &testing::T) {
    t.parallel()
    let (mutable f, mutable err) = os::open("NUL")
    if err != nil {
        t.fatal(err)
    }
    defer f.close()
    let (fi, _re_24_1) = f.stat()
    err = _re_24_1
    if err != nil {
        t.fatal(err)
    }
    {
        let got = fi.mode()
        let want = os::MODE_DEVICE | os::MODE_CHAR_DEVICE | 0o666
        if got != want {
            t.errorf("Open(%q).Stat().Mode() = %v, want %v", "NUL", got, want)
        }
    }
}

export function test_stat_nul(mutable t: &testing::T) {
    t.parallel()
    let (fi, err) = os::stat("NUL")
    if err != nil {
        t.fatal(err)
    }
    {
        let got = fi.mode()
        let want = os::MODE_DEVICE | os::MODE_CHAR_DEVICE | 0o666
        if got != want {
            t.errorf("Stat(%q).Mode() = %v, want %v", "NUL", got, want)
        }
    }
}

// test_symlink_creation verifies that creating a symbolic link
// works on Windows when developer mode is active.
// This is supported starting Windows 10 (1703, v10.0.14972).
export function test_symlink_creation(mutable t: &testing::T) {
    if not testenv::has_symlink() {
        t.skip("skipping test; no symlink support")
    }
    t.parallel()
    let temp = t.temp_dir()
    let dummy_file = filepath::join(temp, "file")
    {
        let err = os::write_file(dummy_file, "" as [byte], 0o644)
        if err != nil {
            t.fatal(err)
        }
    }
    let link_file = filepath::join(temp, "link")
    {
        let err = os::symlink(dummy_file, link_file)
        if err != nil {
            t.fatal(err)
        }
    }
}

// test_root_relative_dir_symlink verifies that symlinks to paths relative to the
// drive root (beginning with "\" but no volume name) are created with the
// correct symlink type.
// (See https://golang.org/issue/39183#issuecomment-632175728.)
export function test_root_relative_dir_symlink(mutable t: &testing::T) {
    testenv::must_have_symlink(t)
    t.parallel()
    let temp = t.temp_dir()
    let dir = filepath::join(temp, "dir")
    {
        let err = os::mkdir(dir, 0o755)
        if err != nil {
            t.fatal(err)
        }
    }
    let volume_rel_dir = strings::trim_prefix(dir, filepath::volume_name(dir))
    let link = filepath::join(temp, "link")
    let mutable err = os::symlink(volume_rel_dir, link)
    if err != nil {
        t.fatal(err)
    }
    t.logf("Symlink(%#q, %#q)", volume_rel_dir, link)
    let (mutable f, _re_25_1) = os::open(link)
    err = _re_25_1
    if err != nil {
        t.fatal(err)
    }
    defer f.close()
    {
        let (fi, err) = f.stat()
        if err != nil {
            t.fatal(err)
        } else if not fi.is_dir() {
            t.errorf("Open(%#q).Stat().IsDir() = false; want true", f.name())
        }
    }
}

// test_working_directory_relative_symlink verifies that symlinks to paths relative
// to the current working directory for the drive, such as "C:File.txt", are
// correctly converted to absolute links of the correct symlink type (per
// https://docs.microsoft.com/en-us/windows/win32/fileio/creating-symbolic-links).
export function test_working_directory_relative_symlink(mutable t: &testing::T) {
    testenv::must_have_symlink(t)
    let temp = t.temp_dir()
    {
        let v = filepath::volume_name(temp)
        if v.length() < 2 or v[1] != ':' {
            t.skipf("Can't test relative symlinks: t.TempDir() (%#q) does not begin with a drive letter.", temp)
        }
    }
    let abs_dir = filepath::join(temp, "dir\\sub")
    {
        let err = os::mkdir_all(abs_dir, 0o755)
        if err != nil {
            t.fatal(err)
        }
    }
    let (oldwd, mutable err) = os::getwd()
    if err != nil {
        t.fatal(err)
    }
    t.chdir(temp)
    t.logf("Chdir(%#q)", temp)
    let wd_rel_dir = filepath::volume_name(temp) + "dir\\sub"
    let abs_link = filepath::join(temp, "link")
    err = os::symlink(wd_rel_dir, abs_link)
    if err != nil {
        t.fatal(err)
    }
    t.logf("Symlink(%#q, %#q)", wd_rel_dir, abs_link)
    {
        let err = os::chdir(oldwd)
        if err != nil {
            t.fatal(err)
        }
    }
    t.logf("Chdir(%#q)", oldwd)
    let (resolved, _re_26_1) = os::readlink(abs_link)
    err = _re_26_1
    if err != nil {
        t.errorf("Readlink(%#q): %v", abs_link, err)
    } else if resolved != abs_dir {
        t.errorf("Readlink(%#q) = %#q; want %#q", abs_link, resolved, abs_dir)
    }
    let (mutable link_file, _re_27_1) = os::open(abs_link)
    err = _re_27_1
    if err != nil {
        t.fatal(err)
    }
    defer link_file.close()
    let (link_info, _re_28_1) = link_file.stat()
    err = _re_28_1
    if err != nil {
        t.fatal(err)
    }
    if not link_info.is_dir() {
        t.errorf("Open(%#q).Stat().IsDir() = false; want true", abs_link)
    }
    let (abs_info, _re_29_1) = os::stat(abs_dir)
    err = _re_29_1
    if err != nil {
        t.fatal(err)
    }
    if not os::same_file(abs_info, link_info) {
        t.errorf("SameFile(Stat(%#q), Open(%#q).Stat()) = false; want true", abs_dir, abs_link)
    }
}

// test_stat_of_invalid_name is regression test for issue #24999.
export function test_stat_of_invalid_name(mutable t: &testing::T) {
    t.parallel()
    let (_, err) = os::stat("*.go")
    if err == nil {
        t.fatal("os.Stat(\"*.go\") unexpectedly succeeded")
    }
}

// find_unused_drive_letter searches mounted drive list on the system
// (starting from Z: and ending at D:) for unused drive letter.
// It returns path to the found drive root directory (like Z:\) or error.
function find_unused_drive_letter() -> (string, Error) {
    {
        let mutable l = 'Z'
        while l >= 'D' {
            let p = (l as string) + ":\\"
            let (_, err) = os::stat(p)
            if os::is_not_exist(err) {
                return (p, nil)
            }
            l -= 1
        }
    }
    return ("", errors::new("Could not find unused drive letter."))
}

export function test_root_dir_as_temp(mutable t: &testing::T) {
    if os::getenv("GO_WANT_HELPER_PROCESS") == "1" {
        fmt::print(os::temp_dir())
        os::exit(0)
    }
    testenv::must_have_exec(t)
    t.parallel()
    let exe = testenv::executable(t)
    let (newtmp, mutable err) = find_unused_drive_letter()
    if err != nil {
        t.skip(err)
    }
    let mutable cmd = testenv::command(t, exe, "-test.run=^test_root_dir_as_temp$")
    cmd.env = cmd.environ()
    cmd.env = cmd.env.appending("GO_WANT_HELPER_PROCESS=1")
    cmd.env = cmd.env.appending("TMP=" + newtmp)
    cmd.env = cmd.env.appending("TEMP=" + newtmp)
    let (output, _re_30_1) = cmd.combined_output()
    err = _re_30_1
    if err != nil {
        t.fatalf("Failed to spawn child process: %v %q", err, output as string)
    }
    {
        let want = newtmp
        let have = output as string
        if have != want {
            t.fatalf("unexpected child process output %q, want %q", have, want)
        }
    }
}

// replace_drive_with_volume_id returns path with its volume name replaced with
// the mounted volume ID. E.g. C:\foo -> \\?\Volume{GUID}\foo.
function replace_drive_with_volume_id(mutable t: &testing::T, path: string) -> string {
    t.helper()
    let mutable cmd = testenv::command(t, "cmd", "/c", "mountvol", filepath::volume_name(path), "/L")
    let (out, err) = cmd.combined_output()
    if err != nil {
        t.fatalf("%v: %v\n%s", cmd, err, out)
    }
    let vol = strings::trim(out as string, " \n\r")
    return filepath::join(vol, path[filepath::volume_name(path).length()..])
}

export function test_readlink(mutable t: &testing::T) {
    let tests: [struct { junction: boolean, dir: boolean, drive: boolean, relative: boolean }] = [struct { junction: boolean, dir: boolean, drive: boolean, relative: boolean } {
        junction: true,
        dir: true,
        drive: true,
        relative: false,
    }, struct { junction: boolean, dir: boolean, drive: boolean, relative: boolean } {
        junction: true,
        dir: true,
        drive: false,
        relative: false,
    }, struct { junction: boolean, dir: boolean, drive: boolean, relative: boolean } {
        junction: true,
        dir: true,
        drive: false,
        relative: true,
    }, struct { junction: boolean, dir: boolean, drive: boolean, relative: boolean } {
        junction: false,
        dir: true,
        drive: true,
        relative: false,
    }, struct { junction: boolean, dir: boolean, drive: boolean, relative: boolean } {
        junction: false,
        dir: true,
        drive: false,
        relative: false,
    }, struct { junction: boolean, dir: boolean, drive: boolean, relative: boolean } {
        junction: false,
        dir: true,
        drive: false,
        relative: true,
    }, struct { junction: boolean, dir: boolean, drive: boolean, relative: boolean } {
        junction: false,
        dir: false,
        drive: true,
        relative: false,
    }, struct { junction: boolean, dir: boolean, drive: boolean, relative: boolean } {
        junction: false,
        dir: false,
        drive: false,
        relative: false,
    }, struct { junction: boolean, dir: boolean, drive: boolean, relative: boolean } {
        junction: false,
        dir: false,
        drive: false,
        relative: true,
    }]
    for tt in tests {
        let tt = tt
        let mutable name: string = ""
        if tt.junction {
            name = "junction"
        } else {
            name = "symlink"
        }
        if tt.dir {
            name += "_dir"
        } else {
            name += "_file"
        }
        if tt.drive {
            name += "_drive"
        } else {
            name += "_volume"
        }
        if tt.relative {
            name += "_relative"
        } else {
            name += "_absolute"
        }
        t.run(name, function(mutable t: &testing::T) {
            if not tt.junction {
                testenv::must_have_symlink(t)
            }
            if not tt.relative {
                t.parallel()
            }
            let (tmpdir, mutable err) = filepath::eval_symlinks(t.temp_dir())
            if err != nil {
                t.fatal(err)
            }
            let mutable link = filepath::join(tmpdir, "link")
            let mutable target = filepath::join(tmpdir, "target")
            if tt.dir {
                {
                    let err = os::mkdir_all(target, 0o777)
                    if err != nil {
                        t.fatal(err)
                    }
                }
            } else {
                {
                    let err = os::write_file(target, nil, 0o666)
                    if err != nil {
                        t.fatal(err)
                    }
                }
            }
            let mutable want: string = ""
            if tt.relative {
                let rel_target = filepath::base(target)
                if tt.junction {
                    want = target
                } else {
                    want = rel_target
                }
                t.chdir(tmpdir)
                link = filepath::base(link)
                target = rel_target
            } else {
                if tt.drive {
                    want = target
                } else {
                    let vol_target = replace_drive_with_volume_id(t, target)
                    if winreadlinkvolume.value() == "0" {
                        want = target
                    } else {
                        want = vol_target
                    }
                    target = vol_target
                }
            }
            if tt.junction {
                let mutable cmd = testenv::command(t, "cmd", "/c", "mklink", "/J", link, target)
                {
                    let (out, err) = cmd.combined_output()
                    if err != nil {
                        t.fatalf("%v: %v\n%s", cmd, err, out)
                    }
                }
            } else {
                {
                    let err = os::symlink(target, link)
                    if err != nil {
                        t.fatalf("Symlink(%#q, %#q): %v", target, link, err)
                    }
                }
            }
            let (got, _re_31_1) = os::readlink(link)
            err = _re_31_1
            if err != nil {
                t.fatal(err)
            }
            if got != want {
                t.fatalf("Readlink(%#q) = %#q; want %#q", target, got, want)
            }
        })
    }
}

export function test_open_dir_toctou(mutable t: &testing::T) {
    t.parallel()
    let tmpdir = t.temp_dir()
    let dir = filepath::join(tmpdir, "dir")
    {
        let err = os::mkdir(dir, 0o777)
        if err != nil {
            t.fatal(err)
        }
    }
    let (mutable f, mutable err) = os::open(dir)
    if err != nil {
        t.fatal(err)
    }
    let newpath = filepath::join(tmpdir, "dir1")
    err = os::rename(dir, newpath)
    if err == nil or not errors::is_(err, windows::ERROR_SHARING_VIOLATION) {
        f.close()
        t.fatalf("Rename(%q, %q) = %v; want windows.ERROR_SHARING_VIOLATION", dir, newpath, err)
    }
    f.close()
    err = os::rename(dir, newpath)
    if err != nil {
        t.error(err)
    }
}

export function test_app_exec_link_stat(mutable t: &testing::T) {
    let appdata = os::getenv("LOCALAPPDATA")
    if appdata == "" {
        t.skipf("skipping: LOCALAPPDATA not set")
    }
    let python_exe_name = "python3.exe"
    let python_path = filepath::join(appdata, "Microsoft\\WindowsApps", python_exe_name)
    let (lfi, mutable err) = os::lstat(python_path)
    if err != nil {
        t.skip("skipping test, because Python 3 is not installed via the Windows App Store on this system; see https://golang.org/issue/42919")
    }
    let (link_name, _re_32_1) = os::readlink(python_path)
    err = _re_32_1
    if err == nil {
        t.errorf("os.Readlink(%q) = %q, but expected an error\n(should be an APPEXECLINK reparse point, not a symlink)", python_path, link_name)
    }
    let (sfi, _re_33_1) = os::stat(python_path)
    err = _re_33_1
    if err != nil {
        t.fatalf("Stat %s: %v", python_path, err)
    }
    if lfi.name() != sfi.name() {
        t.logf("os.Lstat(%q) = %+v", python_path, lfi)
        t.logf("os.Stat(%q)  = %+v", python_path, sfi)
        t.errorf("files should be same")
    }
    if lfi.name() != python_exe_name {
        t.errorf("Stat %s: got %q, but wanted %q", python_path, lfi.name(), python_exe_name)
    }
    {
        let tp = lfi.mode().type()
        if tp != fs::MODE_IRREGULAR {
            t.errorf("%q should not be a an irregular file (mode=0x%x)", python_path, tp as uint32)
        }
    }
    if sfi.name() != python_exe_name {
        t.errorf("Stat %s: got %q, but wanted %q", python_path, sfi.name(), python_exe_name)
    }
    {
        let m = sfi.mode()
        if m & fs::MODE_SYMLINK != 0 {
            t.errorf("%q should be a file, not a link (mode=0x%x)", python_path, m as uint32)
        }
    }
    {
        let m = sfi.mode()
        if m & fs::MODE_DIR != 0 {
            t.errorf("%q should be a file, not a directory (mode=0x%x)", python_path, m as uint32)
        }
    }
    {
        let m = sfi.mode()
        if m & fs::MODE_IRREGULAR == 0 {
            t.errorf("%q should not be a regular file (mode=0x%x)", python_path, m as uint32)
        }
    }
    let (p, _re_34_1) = exec::look_path(python_path)
    err = _re_34_1
    if err != nil {
        t.errorf("exec.LookPath(%q): %v", python_path, err)
    }
    if p != python_path {
        t.errorf("exec.LookPath(%q) = %q; want %q", python_path, p, python_path)
    }
}

export function test_illformed_utf16_file_name(mutable t: &testing::T) {
    let mutable dir = t.temp_dir()
    const SEP = os::PATH_SEPARATOR as string
    if not strings::has_suffix(dir, SEP) {
        dir += SEP
    }
    let namew: [uint16] = [0x2e, 0xdc6d, 0xdc73, 0xdc79, 0xdc73, 0x30, 0x30, 0x30, 0x31, 0]
    let dirw = utf16::encode(dir as [character])
    let mutable pathw = dirw.extend(namew)
    let (fd, mutable err) = syscall::create_file(&pathw[0], syscall::GENERIC_ALL, 0, nil, syscall::CREATE_NEW, 0, 0)
    if err != nil {
        t.fatal(err)
    }
    syscall::close_handle(fd)
    let name = syscall::utf16_to_string(namew)
    let path = filepath::join(dir, name)
    let (fi, _re_35_1) = os::lstat(path)
    err = _re_35_1
    if err != nil {
        t.fatal(err)
    }
    {
        let got = fi.name()
        if got != name {
            t.errorf("got %q, want %q", got, name)
        }
    }
    let (mutable f, _re_36_1) = os::open(dir)
    err = _re_36_1
    if err != nil {
        t.fatal(err)
    }
    let (files, _re_37_1) = f.readdirnames(0)
    err = _re_37_1
    f.close()
    if err != nil {
        t.fatal(err)
    }
    if not slices::contains(files, name) {
        t.error("file not listed")
    }
    err = os::remove_all(dir)
    if err != nil {
        t.error(err)
    }
}

export function test_utf16_alloc(mutable t: &testing::T) {
    let allows_per_run = function(want: integer, f: () -> unit) {
        t.helper()
        let got = testing::allocs_per_run(5, f) as integer
        if got != want {
            t.errorf("got %d allocs, want %d", got, want)
        }
    }
    allows_per_run(1, function() {
        syscall::utf16_to_string(['a', 'b', 'c'])
    })
    allows_per_run(1, function() {
        syscall::utf16_from_string("abc")
    })
}

export function test_new_file_invalid(mutable t: &testing::T) {
    t.parallel()
    {
        let f = os::new_file(syscall::INVALID_HANDLE as uintptr, "invalid")
        if f != nil {
            t.errorf("NewFile(InvalidHandle) got %v want nil", f)
        }
    }
}

export function test_read_dir_pipe(mutable t: &testing::T) {
    let dir = "\\\\.\\pipe\\"
    let (fi, mutable err) = os::stat(dir)
    if err != nil or not fi.is_dir() {
        t.skipf("%s is not a directory", dir)
    }
    (_, err) = os::read_dir(dir)
    if err != nil {
        t.errorf("ReadDir(%q) = %v", dir, err)
    }
}

export function test_read_dir_no_file_id(mutable t: &testing::T) {
    *os::allow_read_dir_file_id = false
    defer function() {
        *os::allow_read_dir_file_id = true
    }()
    let dir = t.temp_dir()
    let path_a = filepath::join(dir, "a")
    let path_b = filepath::join(dir, "b")
    {
        let err = os::write_file(path_a, nil, 0o666)
        if err != nil {
            t.fatal(err)
        }
    }
    {
        let err = os::write_file(path_b, nil, 0o666)
        if err != nil {
            t.fatal(err)
        }
    }
    let (files, mutable err) = os::read_dir(dir)
    if err != nil {
        t.fatal(err)
    }
    if files.length() != 2 {
        t.fatalf("ReadDir(%q) = %v; want 2 files", dir, files)
    }
    let (f1, _re_38_1) = files[0].info()
    err = _re_38_1
    if err != nil {
        t.fatal(err)
    }
    let (f2, _re_39_1) = files[1].info()
    err = _re_39_1
    if err != nil {
        t.fatal(err)
    }
    if not os::same_file(f1, f1) {
        t.errorf("SameFile(%v, %v) = false; want true", f1, f1)
    }
    if not os::same_file(f2, f2) {
        t.errorf("SameFile(%v, %v) = false; want true", f2, f2)
    }
    if os::same_file(f1, f2) {
        t.errorf("SameFile(%v, %v) = true; want false", f1, f2)
    }
    let (f1s, _re_40_1) = os::stat(path_a)
    err = _re_40_1
    if err != nil {
        t.fatal(err)
    }
    let (f2s, _re_41_1) = os::stat(path_b)
    err = _re_41_1
    if err != nil {
        t.fatal(err)
    }
    if not os::same_file(f1, f1s) {
        t.errorf("SameFile(%v, %v) = false; want true", f1, f1s)
    }
    if not os::same_file(f2, f2s) {
        t.errorf("SameFile(%v, %v) = false; want true", f2, f2s)
    }
}

export function test_read_write_file_overlapped(mutable t: &testing::T) {
    t.parallel()
    let name = filepath::join(t.temp_dir(), "test.txt")
    let (mutable f, mutable err) = os::open_file(name, os::O_RDWR | os::O_CREATE | windows::O_FILE_FLAG_OVERLAPPED, 0o666)
    if err != nil {
        t.fatal(err)
    }
    defer f.close()
    let data = "test" as [byte]
    let (n, _re_42_1) = f.write(data)
    err = _re_42_1
    if err != nil {
        t.fatal(err)
    }
    if n != data.length() {
        t.fatalf("Write = %d; want %d", n, data.length())
    }
    {
        let (_, err) = f.seek(0, io::SEEK_START)
        if err != nil {
            t.fatal(err)
        }
    }
    let (got, _re_43_1) = io::read_all(f)
    err = _re_43_1
    if err != nil {
        t.fatal(err)
    }
    if not bytes::equal(got, data) {
        t.fatalf("Read = %q; want %q", got, data)
    }
}

export function test_stdin_overlapped_pipe(mutable t: &testing::T) {
    if os::getenv("GO_WANT_HELPER_PROCESS") == "1" {
        let mutable buf: string = ""
        let (_, err) = fmt::scanln(&buf)
        if err != nil {
            fmt::print(err)
            os::exit(1)
        }
        fmt::println(buf)
        os::exit(0)
    }
    t.parallel()
    let name = pipe_name()
    let mutable r = new_pipe(t, name, 4096, false, true)
    defer r.close()
    let (mutable w, mutable err) = os::open_file(name, os::O_WRONLY, 0o666)
    if err != nil {
        t.fatal(err)
    }
    defer w.close()
    let want = "test\n" as [byte]
    {
        let (_, err) = w.write(want)
        if err != nil {
            t.fatal(err)
        }
    }
    let mutable cmd = testenv::command(t, testenv::executable(t), fmt::sprintf("-test.run=^%s$", t.name()), "-test.v")
    cmd = testenv::clean_cmd_env(cmd)
    cmd.env = cmd.env.appending("GO_WANT_HELPER_PROCESS=1")
    cmd.stdin = r
    let (got, _re_44_1) = cmd.combined_output()
    err = _re_44_1
    if err != nil {
        t.fatalf("running %q failed: %v\n%s", cmd, err, got)
    }
    if not bytes::contains(got, want) {
        t.fatalf("output %q does not contain %q", got, want)
    }
}

function new_file_overlapped(t: testing::TB, name: string, overlapped: boolean) -> &os::File {
    let mutable flags = os::O_RDWR | os::O_CREATE
    if overlapped {
        flags |= windows::O_FILE_FLAG_OVERLAPPED
    }
    let (mutable f, err) = os::open_file(name, flags, 0o666)
    if err != nil {
        t.fatal(err)
    }
    t.cleanup(function() {
        {
            let err = f.close()
            if err != nil and not errors::is_(err, os::err_closed) {
                t.fatal(err)
            }
        }
    })
    return f
}

let current_process = sync::once_value(function() -> string {
    return strconv::format_uint(os::getpid() as uint64, 10)
})

let mutable pipe_counter: atomic::Uint64

function new_byte_pipe(t: testing::TB, name: string, overlapped: boolean) -> &os::File {
    return new_pipe(t, name, 4096, false, overlapped)
}

function new_message_pipe(t: testing::TB, name: string, overlapped: boolean) -> &os::File {
    return new_pipe(t, name, 4096, true, overlapped)
}

function pipe_name() -> string {
    return "\\\\.\\pipe\\go-os-test-" + current_process() + "-" + strconv::format_uint(pipe_counter.add(1), 10)
}

function new_pipe(t: testing::TB, name: string, buf_size: uint32, message: boolean, overlapped: boolean) -> &os::File {
    let (wname, mutable err) = syscall::utf16_ptr_from_string(name)
    if err != nil {
        t.fatal(err)
    }
    let mutable flags = windows::PIPE_ACCESS_DUPLEX
    if overlapped {
        flags |= windows::O_FILE_FLAG_OVERLAPPED
    }
    let mutable typ = windows::PIPE_TYPE_BYTE | windows::PIPE_READMODE_BYTE
    if message {
        typ = windows::PIPE_TYPE_MESSAGE | windows::PIPE_READMODE_MESSAGE
    }
    let (h, _re_45_1) = windows::create_named_pipe(wname, flags as uint32, typ as uint32, 1, buf_size, buf_size, 0, nil)
    err = _re_45_1
    if err != nil {
        t.fatal(err)
    }
    let mutable f = os::new_file(h as uintptr, name)
    t.cleanup(function() {
        {
            let err = f.close()
            if err != nil and not errors::is_(err, os::err_closed) {
                t.fatal(err)
            }
        }
    })
    return f
}

function test_read_write(mutable t: &testing::T, fdr: &os::File, mutable fdw: &os::File) {
    let write = Channel<string>::new(1)
    let read = Channel<struct {}>::new(1)
    concurrently { function() {
        for s in write {
            let (n, err) = fdw.write(s as [byte])
            read.send(struct {})
            if err != nil {
                t.error(err)
            }
            if n != s.length() {
                t.errorf("expected to write %d bytes, got %d", s.length(), n)
            }
        }
    }() }
    for i in 0..<10 {
        let s = strconv::itoa(i)
        write.send(s)
        read.receive()
        let buf = ([byte])::with_length(s.length())
        let (_, err) = io::read_full(fdr, buf)
        if err != nil {
            t.fatalf("read failed: %v", err)
        }
        if not bytes::equal(buf, s as [byte]) {
            t.fatalf("expected %q, got %q", s, buf)
        }
    }
    read.close()
    write.close()
}

function test_pread_pwrite(mutable t: &testing::T, mutable fdr: &os::File, mutable fdw: &os::File) {
    struct Op {
        s: string,
        off: int64,
    }
    let write = Channel<Op>::new(1)
    let read = Channel<struct {}>::new(1)
    concurrently { function() {
        for o in write {
            let (n, err) = fdw.write_at(o.s as [byte], o.off)
            read.send(struct {})
            if err != nil {
                t.error(err)
            }
            if n != o.s.length() {
                t.errorf("expected to write %d bytes, got %d", o.s.length(), n)
            }
        }
    }() }
    for i in 0..<10 {
        let off = (i % 3) as int64
        let s = strconv::itoa(i)
        write.send(Op { s: s, off: off })
        read.receive()
        let buf = ([byte])::with_length(s.length())
        let (n, err) = fdr.read_at(buf, off)
        if err != nil {
            t.fatal(err)
        }
        if n != s.length() {
            t.fatalf("expected to read %d bytes, got %d", s.length(), n)
        }
        if not bytes::equal(buf, s as [byte]) {
            t.fatalf("expected %q, got %q", s, buf)
        }
    }
    read.close()
    write.close()
}

function test_file_read_eof(mutable t: &testing::T, mutable f: &os::File) {
    let (end, mutable err) = f.seek(0, io::SEEK_END)
    if err != nil {
        t.fatal(err)
    }
    let buf: [byte; 1] = ([byte; 1])::zero()
    let (mutable n, _re_46_1) = f.read(buf[..])
    err = _re_46_1
    if err != nil and err != io::eof {
        t.errorf("expected EOF, got %v", err)
    }
    if n != 0 {
        t.errorf("expected 0 bytes, got %d", n)
    }
    (n, err) = f.read_at(buf[..], end)
    if err != nil and err != io::eof {
        t.errorf("expected EOF, got %v", err)
    }
    if n != 0 {
        t.errorf("expected 0 bytes, got %d", n)
    }
}

export function test_file(mutable t: &testing::T) {
    t.parallel()
    let tests: [struct { name: string, overlapped_read: boolean, overlapped_write: boolean }] = [struct { name: string, overlapped_read: boolean, overlapped_write: boolean } { name: "overlapped", overlapped_read: true, overlapped_write: true }, struct { name: string, overlapped_read: boolean, overlapped_write: boolean } { name: "overlapped-read", overlapped_read: true, overlapped_write: false }, struct { name: string, overlapped_read: boolean, overlapped_write: boolean } { name: "overlapped-write", overlapped_read: false, overlapped_write: true }, struct { name: string, overlapped_read: boolean, overlapped_write: boolean } { name: "sync", overlapped_read: false, overlapped_write: false }]
    for tt in tests {
        t.run(tt.name, function(mutable t: &testing::T) {
            t.parallel()
            let name = filepath::join(t.temp_dir(), "foo")
            let rh = new_file_overlapped(t, name, tt.overlapped_read)
            let wh = new_file_overlapped(t, name, tt.overlapped_write)
            test_read_write(t, rh, wh)
            test_pread_pwrite(t, rh, wh)
            test_file_read_eof(t, rh)
        })
    }
}

export function test_file_overlapped_seek(mutable t: &testing::T) {
    t.parallel()
    let name = filepath::join(t.temp_dir(), "foo")
    let mutable f = new_file_overlapped(t, name, true)
    let content = "foo" as [byte]
    {
        let (_, err) = f.write(content)
        if err != nil {
            t.fatal(err)
        }
    }
    let (mutable n, mutable err) = f.seek(0, io::SEEK_CURRENT)
    if err != nil {
        t.fatal(err)
    }
    if n != content.length() as int64 {
        t.errorf("expected file pointer to be at offset %d, got %d", content.length(), n)
    }
    {
        let (_, err) = f.seek(0, io::SEEK_START)
        if err != nil {
            t.fatal(err)
        }
    }
    let buf: [byte; 1] = ([byte; 1])::zero()
    {
        let (_, err) = f.read(buf[..])
        if err != nil {
            t.fatal(err)
        }
    }
    if not bytes::equal(buf[..], content[..<buf.length()]) {
        t.errorf("expected %q, got %q", content[..<buf.length()], buf[..])
    }
    (n, err) = f.seek(0, io::SEEK_CURRENT)
    if err != nil {
        t.fatal(err)
    }
    if n != buf.length() as int64 {
        t.errorf("expected file pointer to be at offset %d, got %d", buf.length(), n)
    }
    {
        (n, err) = f.seek(1, io::SEEK_START)
        if err != nil {
            t.fatal(err)
        } else if n != 1 {
            t.errorf("expected file pointer to be at offset %d, got %d", 1, n)
        }
    }
    {
        (n, err) = f.seek(-1, io::SEEK_END)
        if err != nil {
            t.fatal(err)
        } else if n != (content.length() - 1) as int64 {
            t.errorf("expected file pointer to be at offset %d, got %d", content.length() - 1, n)
        }
    }
    {
        let (_, err) = f.seek(-1, io::SEEK_START)
        if not errors::is_(err, windows::ERROR_NEGATIVE_SEEK) {
            t.errorf("expected ERROR_NEGATIVE_SEEK, got %v", err)
        }
    }
    {
        let (_, err) = f.seek(0, -1)
        if not errors::is_(err, windows::ERROR_INVALID_PARAMETER) {
            t.errorf("expected ERROR_INVALID_PARAMETER, got %v", err)
        }
    }
}

export function test_file_overlapped_read_at_seek_volume(mutable t: &testing::T) {
    t.parallel()
    let name = "\\\\.\\" + filepath::volume_name(t.temp_dir())
    let (mutable f, err) = os::open_file(name, os::O_RDWR | os::O_CREATE | windows::O_FILE_FLAG_OVERLAPPED, 0o666)
    if err != nil {
        if errors::is_(err, syscall::ERROR_ACCESS_DENIED) {
            t.skip("skipping test: access denied")
        }
        t.fatal(err)
    }
    defer f.close()
    let buf: [byte; 0] = ([byte; 0])::zero()
    {
        let (_, err) = f.read_at(buf[..], 0)
        if err != nil {
            t.fatal(err)
        }
    }
    {
        let (_, err) = f.seek(0, io::SEEK_CURRENT)
        if err != nil {
            t.fatal(err)
        }
    }
}

export function test_pipe(mutable t: &testing::T) {
    t.parallel()
    let (mutable r, mutable w, err) = os::pipe()
    if err != nil {
        t.fatal(err)
    }
    defer function() {
        {
            let err = r.close()
            if err != nil {
                t.fatal(err)
            }
        }
        {
            let err = w.close()
            if err != nil {
                t.fatal(err)
            }
        }
    }()
    test_read_write(t, r, w)
}

export function test_named_pipe(mutable t: &testing::T) {
    t.parallel()
    let tests: [struct { name: string, overlapped_read: boolean, overlapped_write: boolean }] = [struct { name: string, overlapped_read: boolean, overlapped_write: boolean } { name: "overlapped", overlapped_read: true, overlapped_write: true }, struct { name: string, overlapped_read: boolean, overlapped_write: boolean } { name: "overlapped-write", overlapped_read: false, overlapped_write: true }, struct { name: string, overlapped_read: boolean, overlapped_write: boolean } { name: "overlapped-read", overlapped_read: true, overlapped_write: false }, struct { name: string, overlapped_read: boolean, overlapped_write: boolean } { name: "sync", overlapped_read: false, overlapped_write: false }]
    for tt in tests {
        t.run(tt.name, function(mutable t: &testing::T) {
            t.parallel()
            let name = pipe_name()
            let pipe = new_byte_pipe(t, name, tt.overlapped_write)
            let file = new_file_overlapped(t, name, tt.overlapped_read)
            test_read_write(t, pipe, file)
        })
    }
}

export function test_pipe_message_read_eof(mutable t: &testing::T) {
    t.parallel()
    let name = pipe_name()
    let mutable pipe = new_message_pipe(t, name, true)
    let mutable file = new_file_overlapped(t, name, true)
    let (_, mutable err) = pipe.write(nil)
    if err != nil {
        t.error(err)
    }
    let buf: [byte; 10] = ([byte; 10])::zero()
    let (n, _re_47_1) = file.read(buf[..])
    err = _re_47_1
    if err != io::eof {
        t.errorf("expected EOF, got %v", err)
    }
    if n != 0 {
        t.errorf("expected 0 bytes, got %d", n)
    }
}

export function test_pipe_closed_eof(mutable t: &testing::T) {
    t.parallel()
    let name = pipe_name()
    let mutable pipe = new_byte_pipe(t, name, true)
    let mutable file = new_file_overlapped(t, name, true)
    pipe.close()
    let buf: [byte; 10] = ([byte; 10])::zero()
    let (n, err) = file.read(buf[..])
    if err != io::eof {
        t.errorf("expected EOF, got %v", err)
    }
    if n != 0 {
        t.errorf("expected 0 bytes, got %d", n)
    }
}

export function test_pipe_read_timeout(mutable t: &testing::T) {
    t.parallel()
    let name = pipe_name()
    _ = new_byte_pipe(t, name, true)
    let mutable file = new_file_overlapped(t, name, true)
    let mutable err = file.set_read_deadline(time::now().add(time::MILLISECOND))
    if err != nil {
        t.fatal(err)
    }
    let buf: [byte; 10] = ([byte; 10])::zero()
    (_, err) = file.read(buf[..])
    if not errors::is_(err, os::err_deadline_exceeded) {
        t.errorf("expected deadline exceeded, got %v", err)
    }
}

export function test_pipe_canceled(mutable t: &testing::T) {
    t.parallel()
    let name = pipe_name()
    _ = new_byte_pipe(t, name, true)
    let mutable file = new_file_overlapped(t, name, true)
    let ch = Channel<struct {}>::new(1)
    concurrently { function() {
        loop {
            wait race {
                ch.receive() => {
                    return
                }
                _ => {
                    let (sc, err) = file.syscall_conn()
                    if err != nil {
                        t.error(err)
                        return
                    }
                    {
                        let err = sc.control(function(fd: uintptr) {
                            syscall::cancel_io_ex(fd as syscall::Handle, nil)
                        })
                        if err != nil {
                            t.error(err)
                            return
                        }
                    }
                    time::sleep(100 * time::MILLISECOND)
                }
            }
        }
    }() }
    let tmp: [byte; 1] = ([byte; 1])::zero()
    let (_, err) = file.read(tmp[..])
    ch.send(struct {})
    if errors::is_(err, os::err_deadline_exceeded) {
        t.skip("took too long to cancel")
    }
    if not errors::is_(err, syscall::ERROR_OPERATION_ABORTED) {
        t.errorf("expected ERROR_OPERATION_ABORTED, got %v", err)
    }
}

function iocp_associate_file(mutable f: &os::File, iocp: syscall::Handle) -> Error {
    let (_, err) = windows::create_io_completion_port(f.fd() as syscall::Handle, iocp, 0, 0)
    return err
}

export function test_file_associated_with_external_iocp(mutable t: &testing::T) {
    t.parallel()
    let name = pipe_name()
    let mutable pipe = new_message_pipe(t, name, true)
    _ = new_file_overlapped(t, name, true)
    let mutable file = new_file_overlapped(t, filepath::join(t.temp_dir(), "a"), true)
    let (mutable iocp, mutable err) = windows::create_io_completion_port(syscall::INVALID_HANDLE, 0, 0, 0)
    if err != nil {
        t.fatal(err)
    }
    defer function() {
        if iocp == syscall::INVALID_HANDLE {
            return
        }
        {
            let err = syscall::close_handle(iocp)
            if err != nil {
                t.fatal(err)
            }
        }
    }()
    let ch = Channel<Error>::new(1)
    concurrently { function() {
        let mutable bytes: uint32 = 0
        let mutable key: uint32 = 0
        let mutable overlapped: &syscall::Overlapped = nil
        let err = syscall::get_queued_completion_status(iocp as syscall::Handle, &bytes, &key, &overlapped, syscall::INFINITE)
        ch.send(err)
    }() }
    {
        let err = iocp_associate_file(pipe, iocp)
        if err != nil {
            t.fatal(err)
        }
    }
    {
        let err = iocp_associate_file(file, iocp)
        if err != nil {
            t.fatal(err)
        }
    }
    {
        let (_, err) = pipe.write("hello" as [byte])
        if err != nil {
            t.fatal(err)
        }
    }
    {
        let (_, err) = file.write("hello" as [byte])
        if err != nil {
            t.fatal(err)
        }
    }
    {
        let (_, err) = file.write_at("hello" as [byte], 0)
        if err != nil {
            t.fatal(err)
        }
    }
    time::sleep(100 * time::MILLISECOND)
    {
        let err = syscall::close_handle(iocp)
        if err != nil {
            t.fatal(err)
        }
    }
    err = ch.receive()
    iocp = syscall::INVALID_HANDLE
    const ERROR_ABANDONED_WAIT_0 = 735 as syscall::Errno
    when err is {
        ERROR_ABANDONED_WAIT_0 => {
        }
        nil => {
            t.error("unexpected queued completion")
        }
        _ => {
            t.error(err)
        }
    }
}

export function test_file_write_fd_race(mutable t: &testing::T) {
    t.parallel()
    let mutable f = new_file_overlapped(t, filepath::join(t.temp_dir(), "a"), true)
    let mutable wg = sync::WaitGroup {}
    wg.add(2)
    concurrently { function() {
        defer wg.done()
        let (n, err) = f.write("hi" as [byte])
        if err != nil {
            when {
                errors::is_(err, windows::ERROR_INVALID_HANDLE) => {
                }
                _ => {
                    t.error(err)
                }
            }
            return
        }
        if n != 2 {
            t.errorf("wrote %d bytes, expected 2", n)
            return
        }
    }() }
    concurrently { function() {
        defer wg.done()
        f.fd()
    }() }
    wg.wait()
    let (iocp, err) = windows::create_io_completion_port(syscall::INVALID_HANDLE, 0, 0, 0)
    if err != nil {
        t.fatal(err)
    }
    defer syscall::close_handle(iocp)
    {
        let err = iocp_associate_file(f, iocp)
        if err != nil {
            t.fatal(err)
        }
    }
    {
        let (_, err) = f.write("hi" as [byte])
        if err != nil {
            t.error(err)
        }
    }
}

export function test_file_fd_with_concurrent_io(mutable t: &testing::T) {
    t.parallel()
    let name = pipe_name()
    let mutable pipe = new_pipe(t, name, 0, true, true)
    let mutable file = new_file_overlapped(t, name, true)
    const WRITE_SIZE = 2
    let mutable wg = sync::WaitGroup {}
    wg.go(function() {
        let tmp: [byte; WRITE_SIZE / 2] = ([byte; 1])::zero()
        {
            let (_, err) = file.read(tmp[..])
            if err != nil {
                t.error(err)
            }
        }
        pipe.fd()
        {
            let (_, err) = file.read(tmp[..])
            if err != nil {
                t.error(err)
            }
        }
    })
    let tmp: [byte; WRITE_SIZE] = ([byte; 2])::zero()
    let (n, mutable err) = pipe.write(tmp[..])
    if err != nil {
        t.fatal(err)
    }
    if n != WRITE_SIZE {
        t.fatalf("expected to write %d bytes, got %d", WRITE_SIZE, n)
    }
    wg.wait()
    let (iocp, _re_48_1) = windows::create_io_completion_port(syscall::INVALID_HANDLE, 0, 0, 0)
    err = _re_48_1
    if err != nil {
        t.fatal(err)
    }
    defer syscall::close_handle(iocp)
    let (sc, _re_49_1) = pipe.syscall_conn()
    err = _re_49_1
    if err != nil {
        t.fatal(err)
    }
    {
        let err = sc.control(function(fd: uintptr) {
            (_, err) = windows::create_io_completion_port(fd as syscall::Handle, iocp, 0, 0)
            if err == nil {
                t.fatal("pipe should still be associated with the Go runtime IOCP")
            }
        })
        if err != nil {
            t.fatal(err)
        }
    }
}

export function test_split_path(mutable t: &testing::T) {
    t.parallel()
    for tt in (([struct { path: string, want_dir: string, want_base: string }]) { struct { path: string, want_dir: string, want_base: string } { path: "a", want_dir: ".", want_base: "a" }, struct { path: string, want_dir: string, want_base: string } { path: "a\\", want_dir: ".", want_base: "a" }, struct { path: string, want_dir: string, want_base: string } { path: "a\\\\", want_dir: ".", want_base: "a" }, struct { path: string, want_dir: string, want_base: string } { path: "a\\b", want_dir: "a", want_base: "b" }, struct { path: string, want_dir: string, want_base: string } { path: "a\\\\b", want_dir: "a", want_base: "b" }, struct { path: string, want_dir: string, want_base: string } { path: "a\\b\\", want_dir: "a", want_base: "b" }, struct { path: string, want_dir: string, want_base: string } { path: "a\\b\\c", want_dir: "a\\b", want_base: "c" }, struct { path: string, want_dir: string, want_base: string } { path: "\\a", want_dir: "\\", want_base: "a" }, struct { path: string, want_dir: string, want_base: string } { path: "\\a\\", want_dir: "\\", want_base: "a" }, struct { path: string, want_dir: string, want_base: string } { path: "\\a\\b", want_dir: "\\a", want_base: "b" }, struct { path: string, want_dir: string, want_base: string } { path: "\\a\\b\\", want_dir: "\\a", want_base: "b" }, struct { path: string, want_dir: string, want_base: string } { path: "\\a\\b\\c", want_dir: "\\a\\b", want_base: "c" }, struct { path: string, want_dir: string, want_base: string } { path: "\\\\a", want_dir: "\\\\a", want_base: "." }, struct { path: string, want_dir: string, want_base: string } { path: "\\\\a\\", want_dir: "\\\\a\\", want_base: "." }, struct { path: string, want_dir: string, want_base: string } { path: "\\\\\\a", want_dir: "\\\\\\a", want_base: "." }, struct { path: string, want_dir: string, want_base: string } { path: "\\\\\\a\\", want_dir: "\\\\\\a", want_base: "." }, struct { path: string, want_dir: string, want_base: string } { path: "\\\\a\\b\\c", want_dir: "\\\\a\\b", want_base: "c" }, struct { path: string, want_dir: string, want_base: string } { path: "c:", want_dir: "c:", want_base: "." }, struct { path: string, want_dir: string, want_base: string } { path: "c:\\", want_dir: "c:\\", want_base: "." }, struct { path: string, want_dir: string, want_base: string } { path: "c:\\a", want_dir: "c:\\", want_base: "a" }, struct { path: string, want_dir: string, want_base: string } { path: "c:a", want_dir: "c:", want_base: "a" }, struct { path: string, want_dir: string, want_base: string } { path: "c:a\\b\\", want_dir: "c:a", want_base: "b" }, struct { path: string, want_dir: string, want_base: string } { path: "c:base", want_dir: "c:", want_base: "base" }, struct { path: string, want_dir: string, want_base: string } { path: "a/b/c", want_dir: "a/b", want_base: "c" }, struct { path: string, want_dir: string, want_base: string } { path: "a/b/c/", want_dir: "a/b", want_base: "c" }, struct { path: string, want_dir: string, want_base: string } { path: "\\\\?\\c:\\a", want_dir: "\\\\?\\c:\\", want_base: "a" } }) {
        {
            let (dir, base) = os::split_path(tt.path)
            if dir != tt.want_dir or base != tt.want_base {
                t.errorf("splitPath(%q) = %q, %q, want %q, %q", tt.path, dir, base, tt.want_dir, tt.want_base)
            }
        }
    }
}

export function test_open_file_flags(mutable t: &testing::T) {
    t.parallel()
    let tests: [struct { flag: uint32, want_mode: uint32 }] = [
        struct { flag: uint32, want_mode: uint32 } { flag: 0, want_mode: windows::FILE_SYNCHRONOUS_IO_NONALERT },
        struct { flag: uint32, want_mode: uint32 } { flag: windows::O_FILE_FLAG_OVERLAPPED, want_mode: 0 },
        struct { flag: uint32, want_mode: uint32 } { flag: windows::O_FILE_FLAG_NO_BUFFERING, want_mode: windows::FILE_NO_INTERMEDIATE_BUFFERING | windows::FILE_SYNCHRONOUS_IO_NONALERT },
        struct { flag: uint32, want_mode: uint32 } { flag: windows::O_FILE_FLAG_NO_BUFFERING | windows::O_FILE_FLAG_OVERLAPPED, want_mode: windows::FILE_NO_INTERMEDIATE_BUFFERING },
        struct { flag: uint32, want_mode: uint32 } { flag: windows::O_FILE_FLAG_SEQUENTIAL_SCAN, want_mode: windows::FILE_SEQUENTIAL_ONLY | windows::FILE_SYNCHRONOUS_IO_NONALERT },
        struct { flag: uint32, want_mode: uint32 } { flag: windows::O_FILE_FLAG_WRITE_THROUGH, want_mode: windows::FILE_WRITE_THROUGH | windows::FILE_SYNCHRONOUS_IO_NONALERT }
    ]
    for (i, tt) in tests {
        t.run(strconv::itoa(i), function(mutable t: &testing::T) {
            t.parallel()
            let (mutable f, err) = os::open_file(filepath::join(t.temp_dir(), "test.txt"), syscall::O_RDWR | syscall::O_CREAT | (tt.flag as integer), 0o666)
            if err != nil {
                t.fatal(err)
            }
            defer f.close()
            let mutable info = windows::FILE_MODE_INFORMATION {}
            {
                let err = windows::nt_query_information_file(f.fd() as syscall::Handle, &windows::IO_STATUS_BLOCK {}, (&info) as unsafe::Pointer, unsafe::sizeof(info) as uint32, windows::FILE_MODE_INFORMATION_inner)
                if err != nil {
                    t.fatal(err)
                }
            }
            if info.mode != tt.want_mode {
                t.errorf("file mode = 0x%x; want 0x%x", info.mode, tt.want_mode)
            }
        })
    }
}

export function test_open_file_delete_on_close(mutable t: &testing::T) {
    t.parallel()
    let name = filepath::join(t.temp_dir(), "test.txt")
    let (mutable f, err) = os::open_file(name, syscall::O_RDWR | syscall::O_CREAT | windows::O_FILE_FLAG_DELETE_ON_CLOSE, 0o666)
    if err != nil {
        t.fatal(err)
    }
    {
        let err = f.close()
        if err != nil {
            t.fatal(err)
        }
    }
    {
        let (_, err) = os::stat(name)
        if not errors::is_(err, os::err_not_exist) {
            t.errorf("expected file to be deleted, got %v", err)
        }
    }
}

export function test_open_file_flag_invalid(mutable t: &testing::T) {
    t.parallel()
    // INVALID_FILE_FLAG is the only value in the file flag range that is not supported,
    // as it is not defined in the Windows API.
    const INVALID_FILE_FLAG = 0x00400000
    let (mutable f, err) = os::open_file(filepath::join(t.temp_dir(), "test.txt"), syscall::O_RDWR | syscall::O_CREAT | INVALID_FILE_FLAG, 0o666)
    if not errors::is_(err, os::err_invalid) {
        t.fatalf("expected os.ErrInvalid, got %v", err)
    }
    f.close()
}

export function test_open_file_truncate_named_pipe(mutable t: &testing::T) {
    t.parallel()
    let name = pipe_name()
    let mutable pipe = new_byte_pipe(t, name, false)
    defer pipe.close()
    let (mutable f, err) = os::open_file(name, os::O_TRUNC | os::O_RDWR | os::O_CREATE, 0o666)
    if err != nil {
        t.fatal(err)
    }
    f.close()
}

export function test_file_keeps_completion_notification_modes(mutable t: &testing::T) {
    t.parallel()
    for tt in (([struct { name: string, modes: uint8 }]) { struct { name: string, modes: byte } { name: "none", modes: 0 }, struct { name: string, modes: byte } { name: "skipSuccess", modes: syscall::FILE_SKIP_COMPLETION_PORT_ON_SUCCESS }, struct { name: string, modes: byte } { name: "skipEvent", modes: syscall::FILE_SKIP_SET_EVENT_ON_HANDLE }, struct { name: string, modes: byte } { name: "both", modes: syscall::FILE_SKIP_COMPLETION_PORT_ON_SUCCESS | syscall::FILE_SKIP_SET_EVENT_ON_HANDLE } }) {
        t.run(tt.name, function(mutable t: &testing::T) {
            t.parallel()
            let name = filepath::join(t.temp_dir(), "file")
            let (namep, mutable err) = syscall::utf16_ptr_from_string(name)
            if err != nil {
                t.fatal(err)
            }
            let (h, _re_50_1) = syscall::create_file(namep, syscall::GENERIC_READ | syscall::GENERIC_WRITE, 0, nil, syscall::CREATE_ALWAYS, syscall::FILE_FLAG_OVERLAPPED, 0)
            err = _re_50_1
            if err != nil {
                t.fatal(err)
            }
            {
                let err = syscall::set_file_completion_notification_modes(h, tt.modes)
                if err != nil {
                    syscall::close_handle(h)
                    t.fatal(err)
                }
            }
            let mutable f = os::new_file(h as uintptr, name)
            if f == nil {
                syscall::close_handle(h)
                t.fatal("NewFile returned nil")
            }
            defer f.close()
            let mutable info = windows::FILE_IO_COMPLETION_NOTIFICATION_INFORMATION {}
            {
                let err = windows::nt_query_information_file(h, &windows::IO_STATUS_BLOCK {}, (&info) as unsafe::Pointer, unsafe::sizeof(info) as uint32, windows::FILE_IO_COMPLETION_NOTIFICATION_INFORMATION_inner)
                if err != nil {
                    t.fatal(err)
                }
            }
            if info.flags != tt.modes as uint32 {
                t.fatalf("completion modes = %#x; want %#x", info.flags, tt.modes)
            }
            {
                let err = f.set_deadline(time::Time {})
                if err != nil {
                    t.fatal(err)
                }
            }
            const WANT = "hello"
            {
                let (n, err) = f.write(WANT as [byte])
                if err != nil or n != WANT.length() {
                    t.fatalf("Write = %d, %v; want %d, nil", n, err, WANT.length())
                }
            }
            let buf = ([byte])::with_length(WANT.length())
            {
                let (n, err) = f.read_at(buf, 0)
                if err != nil or n != WANT.length() {
                    t.fatalf("ReadAt = %d, %v; want %d, nil", n, err, WANT.length())
                }
            }
            if buf as string != WANT {
                t.fatalf("ReadAt returned %q; want %q", buf, WANT)
            }
        })
    }
}

export function test_new_file_stdin_blocked(mutable t: &testing::T) {
    t.parallel()
    if os::getenv("GO_WANT_HELPER_PROCESS") == "1" {
        os::exit(0)
    }
    let name = pipe_name()
    let mutable stdin = new_byte_pipe(t, name, false)
    let mutable file = new_file_overlapped(t, name, false)
    let mutable wg = sync::WaitGroup {}
    wg.go(function() {
        {
            let (_, err) = stdin.read(([byte])::with_length(1))
            if err != nil {
                t.error(err)
            }
        }
    })
    time::sleep(100 * time::MILLISECOND)
    let mutable cmd = testenv::command_context(t, t.context(), testenv::executable(t), fmt::sprintf("-test.run=^%s$", t.name()))
    cmd.env = cmd.environ()
    cmd.env = cmd.env.appending("GO_WANT_HELPER_PROCESS=1")
    cmd.stdin = stdin
    {
        let err = cmd.run()
        if err != nil {
            t.fatal(err)
        }
    }
    {
        let (_, err) = file.write(([byte])::with_length(1))
        if err != nil {
            t.fatal(err)
        }
    }
    wg.wait()
}
