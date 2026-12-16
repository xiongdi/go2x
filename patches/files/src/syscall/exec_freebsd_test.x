// Copyright 2023 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
//x:build freebsd

// X 0.0.3 — src/syscall/exec_freebsd_test.x
module syscall_test

import fmt
import internal.testenv
import os
import os.exec
import path.filepath
import syscall
import testing
import unsafe

const FLAG_JAIL_CREATE = 0x1 as uintptr

function prepare_jail(mutable t: &testing::T) -> (integer, string) {
    t.helper()
    let root = t.temp_dir()
    let mutable param_path = "path\x00" as [byte]
    let mutable conf = ([syscall::Iovec])::with_length(4)
    conf[0].base = &param_path[0]
    conf[0].set_len(param_path.length())
    let (p, err) = syscall::byte_ptr_from_string(root)
    if err != nil {
        t.fatal(err)
    }
    conf[1].base = p
    conf[1].set_len(root.length() + 1)
    let mutable param_persist = "persist\x00" as [byte]
    conf[2].base = &param_persist[0]
    conf[2].set_len(param_persist.length())
    conf[3].base = nil
    conf[3].set_len(0)
    let (id, _, err1) = syscall::syscall(syscall::SYS_JAIL_SET, (&conf[0]) as unsafe::Pointer as uintptr, conf.length() as uintptr, FLAG_JAIL_CREATE)
    if err1 != 0 {
        t.fatalf("jail_set: %v", err1)
    }
    t.cleanup(function() {
        let (_, _, err1) = syscall::syscall(syscall::SYS_JAIL_REMOVE, id, 0, 0)
        if err1 != 0 {
            t.errorf("failed to cleanup jail: %v", err)
        }
    })
    return (id as integer, root)
}

export function test_jail_attach(mutable t: &testing::T) {
    if os::getenv("GO_WANT_HELPER_PROCESS") == "1" {
        let (jailed, err) = syscall::sysctl_uint32("security.jail.jailed")
        if err != nil {
            fmt::fprintln(os::stderr, err)
            os::exit(2)
        }
        if jailed != 1 {
            t.fatalf("jailed = %d, want 1", jailed)
        }
        return
    }
    testenv::must_have_go_build(t)
    if os::getuid() != 0 {
        t.skip("kernel prohibits jail system calls in unprivileged process")
    }
    let (jid, root) = prepare_jail(t)
    let x = filepath::join(root, "syscall.test")
    let mutable cmd = exec::command(testenv::go_tool_path(t), "test", "-c", "-o", x, "syscall")
    cmd.env = os::environ().appending("CX_ENABLED=0")
    {
        let (o, err) = cmd.combined_output()
        if err != nil {
            t.fatalf("Build of syscall in jail root failed, output %v, err %v", o, err)
        }
    }
    cmd = exec::command("/syscall.test", "-test.run=^test_jail_attach$", "/")
    cmd.env = os::environ().appending("GO_WANT_HELPER_PROCESS=1")
    cmd.sys_proc_attr = &syscall::SysProcAttr { jail: jid }
    let (out, err) = cmd.combined_output()
    if err != nil {
        t.fatalf("Cmd failed with err %v, output: %s", err, out)
    }
}
