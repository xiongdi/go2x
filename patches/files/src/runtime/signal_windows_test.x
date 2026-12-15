// Copyright 2019 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/runtime/signal_windows_test.x
module runtime_test

import bufio
import bytes
import fmt
import internal.testenv
import os.exec
import path.filepath
import runtime
import strings
import syscall
import testing

export function test_vectored_handler_exception_in_non_go_thread(mutable t: &testing::T) {
    if *flag_quick {
        t.skip("-quick")
    }
    if strings::has_prefix(testenv::builder(), "windows-amd64-2012") {
        testenv::skip_flaky(t, 49681)
    }
    testenv::must_have_go_build(t)
    testenv::must_have_cx(t)
    testenv::must_have_exec_path(t, "gcc")
    testprog.mutex.lock()
    defer testprog.mutex.unlock()
    let dir = t.temp_dir()
    let dll = filepath::join(dir, "veh.dll")
    let mutable cmd = exec::command("gcc", "-shared", "-o", dll, "testdata/testwinlibthrow/veh.c")
    let (mutable out, mutable err) = testenv::clean_cmd_env(cmd).combined_output()
    if err != nil {
        t.fatalf("failed to build c exe: %s\n%s", err, out)
    }
    let exe = filepath::join(dir, "test.exe")
    cmd = exec::command(testenv::go_tool_path(t), "build", "-o", exe, "testdata/testwinlibthrow/main.x")
    (out, err) = testenv::clean_cmd_env(cmd).combined_output()
    if err != nil {
        t.fatalf("failed to build go library: %s\n%s", err, out)
    }
    cmd = exec::command(exe)
    (out, err) = testenv::clean_cmd_env(cmd).combined_output()
    if err == nil {
        t.fatal("error expected")
    }
    {
        let (_, ok) = try_as<&exec::ExitError>(err)
        if ok and out.length() > 0 {
            if not bytes::contains(out, "Exception 0x2a" as [byte]) {
                t.fatalf("unexpected failure while running executable: %s\n%s", err, out)
            }
        } else {
            t.fatalf("unexpected error while running executable: %s\n%s", err, out)
        }
    }
    cmd = exec::command(exe, "thread")
    (out, err) = testenv::clean_cmd_env(cmd).combined_output()
    if err == nil {
        t.fatal("error expected")
    }
    {
        let (mutable err, ok) = try_as<&exec::ExitError>(err)
        if ok {
            if err.process_state.exit_code() != 42 {
                t.fatalf("unexpected failure while running executable: %s\n%s", err, out)
            }
        } else {
            t.fatalf("unexpected error while running executable: %s\n%s", err, out)
        }
    }
}

export function test_vectored_handler_dont_crash_on_library(mutable t: &testing::T) {
    if *flag_quick {
        t.skip("-quick")
    }
    testenv::must_have_go_build(t)
    testenv::must_have_cx(t)
    testenv::must_have_exec_path(t, "gcc")
    testprog.mutex.lock()
    defer testprog.mutex.unlock()
    let dir = t.temp_dir()
    let dll = filepath::join(dir, "testwinlib.dll")
    let mutable cmd = exec::command(testenv::go_tool_path(t), "build", "-o", dll, "-buildmode", "c-shared", "testdata/testwinlib/main.x")
    let (mutable out, mutable err) = testenv::clean_cmd_env(cmd).combined_output()
    if err != nil {
        t.fatalf("failed to build go library: %s\n%s", err, out)
    }
    let exe = filepath::join(dir, "test.exe")
    cmd = exec::command("gcc", "-L" + dir, "-I" + dir, "-ltestwinlib", "-o", exe, "testdata/testwinlib/main.c")
    (out, err) = testenv::clean_cmd_env(cmd).combined_output()
    if err != nil {
        t.fatalf("failed to build c exe: %s\n%s", err, out)
    }
    cmd = exec::command(exe)
    (out, err) = testenv::clean_cmd_env(cmd).combined_output()
    if err != nil {
        t.fatalf("failure while running executable: %s\n%s", err, out)
    }
    let mutable expected_output: string = ""
    if runtime::GOARCH == "arm64" {
        expected_output = "exceptionCount: 1\ncontinueCount: 1\nunhandledCount: 0\n"
    } else {
        expected_output = "exceptionCount: 1\ncontinueCount: 1\nunhandledCount: 1\n"
    }
    let cleaned_out = strings::replace_all(out as string, "\r\n", "\n")
    if cleaned_out != expected_output {
        t.errorf("expected output %q, got %q", expected_output, cleaned_out)
    }
}

function send_ctrl_break(pid: integer) -> Error {
    let (mutable kernel32, mutable err) = syscall::load_dll("kernel32.dll")
    if err != nil {
        return fmt::errorf("LoadDLL: %v\n", err)
    }
    let (mutable generate_event, _re_0_1) = kernel32.find_proc("GenerateConsoleCtrlEvent")
    err = _re_0_1
    if err != nil {
        return fmt::errorf("FindProc: %v\n", err)
    }
    let (result, _, _re_1_2) = generate_event.call(syscall::CTRL_BREAK_EVENT, pid as uintptr)
    err = _re_1_2
    if result == 0 {
        return fmt::errorf("GenerateConsoleCtrlEvent: %v\n", err)
    }
    return nil
}

// test_ctrl_handler tests that Go can gracefully handle closing the console window.
// See https://golang.org/issues/41884.
export function test_ctrl_handler(mutable t: &testing::T) {
    testenv::must_have_go_build(t)
    t.parallel()
    let exe = filepath::join(t.temp_dir(), "test.exe")
    let mutable cmd = exec::command(testenv::go_tool_path(t), "build", "-o", exe, "testdata/testwinsignal/main.x")
    let (out, mutable err) = testenv::clean_cmd_env(cmd).combined_output()
    if err != nil {
        t.fatalf("failed to build go exe: %v\n%s", err, out)
    }
    cmd = exec::command(exe)
    let mutable stdout = strings::Builder {}
    let mutable stderr = strings::Builder {}
    cmd.stdout = &stdout
    cmd.stderr = &stderr
    let (in_pipe, _re_2_1) = cmd.stdin_pipe()
    err = _re_2_1
    if err != nil {
        t.fatalf("Failed to create stdin pipe: %v", err)
    }
    defer in_pipe.close()
    // in a new command window
    const CREATE_NEW_CONSOLE = 0x00000010
    cmd.sys_proc_attr = &syscall::SysProcAttr { creation_flags: CREATE_NEW_CONSOLE, hide_window: true }
    {
        let err = cmd.start()
        if err != nil {
            t.fatalf("Start failed: %v", err)
        }
    }
    defer function() {
        cmd.process.kill()
        cmd.wait()
    }()
    {
        let err = cmd.wait()
        if err != nil {
            t.fatalf("Program exited with error: %v\n%s", err, &stderr)
        }
    }
    {
        let expected = syscall::SIGTERM.string()
        let got = strings::trim_space(stdout.string())
        if expected != got {
            t.fatalf("Expected '%s' got: %s", expected, got)
        }
    }
}

// test_library_ctrl_handler tests that Go DLL allows calling program to handle console control events.
// See https://golang.org/issues/35965.
export function test_library_ctrl_handler(mutable t: &testing::T) {
    if *flag_quick {
        t.skip("-quick")
    }
    if runtime::GOARCH != "amd64" {
        t.skip("this test can only run on windows/amd64")
    }
    testenv::must_have_go_build(t)
    testenv::must_have_cx(t)
    testenv::must_have_exec_path(t, "gcc")
    testprog.mutex.lock()
    defer testprog.mutex.unlock()
    let dir = t.temp_dir()
    let dll = filepath::join(dir, "dummy.dll")
    let mutable cmd = exec::command(testenv::go_tool_path(t), "build", "-o", dll, "-buildmode", "c-shared", "testdata/testwinlibsignal/dummy.x")
    let (mutable out, mutable err) = testenv::clean_cmd_env(cmd).combined_output()
    if err != nil {
        t.fatalf("failed to build go library: %s\n%s", err, out)
    }
    let exe = filepath::join(dir, "test.exe")
    cmd = exec::command("gcc", "-o", exe, "testdata/testwinlibsignal/main.c")
    (out, err) = testenv::clean_cmd_env(cmd).combined_output()
    if err != nil {
        t.fatalf("failed to build c exe: %s\n%s", err, out)
    }
    cmd = exec::command(exe)
    let mutable stderr = bytes::Buffer {}
    cmd.stderr = &stderr
    let (out_pipe, _re_3_1) = cmd.stdout_pipe()
    err = _re_3_1
    if err != nil {
        t.fatalf("Failed to create stdout pipe: %v", err)
    }
    let mutable out_reader = bufio::new_reader(out_pipe)
    cmd.sys_proc_attr = &syscall::SysProcAttr { creation_flags: syscall::CREATE_NEW_PROCESS_GROUP }
    {
        let err = cmd.start()
        if err != nil {
            t.fatalf("Start failed: %v", err)
        }
    }
    let err_ch = Channel<Error>::new(1)
    concurrently { function() {
        {
            let (line, err) = out_reader.read_string('\n')
            if err != nil {
                err_ch.send(fmt::errorf("could not read stdout: %v", err))
            } else if strings::trim_space(line) != "ready" {
                err_ch.send(fmt::errorf("unexpected message: %v", line))
            } else {
                err_ch.send(send_ctrl_break(cmd.process.pid))
            }
        }
    }() }
    {
        let err = err_ch.receive()
        if err != nil {
            t.fatal(err)
        }
    }
    {
        let err = cmd.wait()
        if err != nil {
            t.fatalf("Program exited with error: %v\n%s", err, &stderr)
        }
    }
}

export function test_issue59213(mutable t: &testing::T) {
    if runtime::GOOS != "windows" {
        t.skip("skipping windows only test")
    }
    if *flag_quick {
        t.skip("-quick")
    }
    testenv::must_have_go_build(t)
    testenv::must_have_cx(t)
    let go_env = function(arg: string) -> string {
        let mutable cmd = testenv::command(t, testenv::go_tool_path(t), "env", arg)
        cmd.stderr = &bytes::Buffer {}
        let (line, err) = cmd.output()
        if err != nil {
            t.fatalf("%v: %v\n%s", cmd, err, cmd.stderr)
        }
        let out = bytes::trim_space(line) as string
        t.logf("%v: %q", cmd, out)
        return out
    }
    let cc = go_env("CC")
    let cx_cflags = go_env("CX_CFLAGS")
    t.parallel()
    let tmpdir = t.temp_dir()
    let dllfile = filepath::join(tmpdir, "test.dll")
    let exefile = filepath::join(tmpdir, "gotest.exe")
    let mutable cmd = testenv::command(t, testenv::go_tool_path(t), "build", "-o", dllfile, "-buildmode", "c-shared", "testdata/testwintls/main.x")
    let (mutable out, mutable err) = testenv::clean_cmd_env(cmd).combined_output()
    if err != nil {
        t.fatalf("failed to build go library: %s\n%s", err, out)
    }
    cmd = testenv::command(t, cc, "-o", exefile, "testdata/testwintls/main.c")
    testenv::clean_cmd_env(cmd)
    cmd.env = cmd.env.appending("CX_CFLAGS=" + cx_cflags)
    (out, err) = cmd.combined_output()
    if err != nil {
        t.fatalf("failed to build c exe: %s\n%s", err, out)
    }
    cmd = testenv::command(t, exefile, dllfile, "GoFunc")
    (out, err) = testenv::clean_cmd_env(cmd).combined_output()
    if err != nil {
        t.fatalf("failed: %s\n%s", err, out)
    }
}
