// Copyright 2012 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

//x:build windows

module svc_test

import fmt
import math.rand
import os
import os.exec
import path.filepath
import strings
import testing
import time
import "golang.org/x/sys/windows/svc"
import "golang.org/x/sys/windows/svc/mgr"

function get_state(t: &testing::T, s: &mgr::Service) -> svc::State {
    let (status, err) = s.query()
    if err != nil {
        t.fatalf("Query(%s) failed: %s", s.name, err)
    }
    return status.state
}

function test_state(t: &testing::T, s: &mgr::Service, want: svc::State) {
    let have = get_state(t, s)
    if have != want {
        t.fatalf("%s state is=%d want=%d", s.name, have, want)
    }
}

function wait_state(t: &testing::T, s: &mgr::Service, want: svc::State) {
    {
        let mutable i = 0
        loop {
            let have = get_state(t, s)
            if have == want {
                return
            }
            if i > 10 {
                t.fatalf("%s state is=%d, waiting timeout", s.name, have)
            }
            time::sleep(300 * time::MILLISECOND)
            i += 1
        }
    }
}

// stopAndDeleteIfInstalled stops and deletes service name,
// if the service is running and / or installed.
function stop_and_delete_if_installed(t: &testing::T, m: &mgr::Mgr, name: string) {
    let (s, mutable err) = m.open_service(name)
    if err != nil {
        return
    }
    defer s.close()
    if get_state(t, s) == svc::RUNNING {
        (_, err) = s.control(svc::STOP)
        if err != nil {
            t.fatalf("Control(%s) failed: %s", s.name, err)
        }
        wait_state(t, s, svc::STOPPED)
    }
    err = s.delete()
    if err != nil {
        t.fatalf("Delete failed: %s", err)
    }
}

export function test_example(t: &testing::T) {
    if os::getenv("GO_BUILDER_NAME") == "" {
        t.skip("skipping test that modifies system services: GO_BUILDER_NAME not set")
    }
    if testing::short() {
        t.skip("skipping test in short mode that modifies system services")
    }
    const NAME = "svctestservice"
    let (m, mutable err) = mgr::connect()
    if err != nil {
        t.fatalf("SCM connection failed: %s", err)
    }
    defer m.disconnect()
    let exepath = filepath::join(t.temp_dir(), "a.exe")
    let (o, _tmp) = exec::command("go", "build", "-o", exepath, "golang.org/x/sys/windows/svc/example").combined_output()
    err = _tmp
    if err != nil {
        t.fatalf("failed to build service program: %v\n%v", err, (o as string))
    }
    stop_and_delete_if_installed(t, m, NAME)
    let (s, _tmp_1) = m.create_service(NAME, exepath, mgr::Config { display_name: "x-sys svc test service" }, "-name", NAME)
    err = _tmp_1
    if err != nil {
        t.fatalf("CreateService(%s) failed: %v", NAME, err)
    }
    defer s.close()
    let args = ([string]) { "is", "manual-started", fmt::sprintf("%d", rand::int_val()) }
    test_state(t, s, svc::STOPPED)
    err = s.start(args...)
    if err != nil {
        t.fatalf("Start(%s) failed: %s", s.name, err)
    }
    wait_state(t, s, svc::RUNNING)
    time::sleep(1 * time::SECOND)
    (_, err) = s.control(svc::INTERROGATE)
    if err != nil {
        t.fatalf("Control(%s) failed: %s", s.name, err)
    }
    (_, err) = s.control(svc::INTERROGATE)
    if err != nil {
        t.fatalf("Control(%s) failed: %s", s.name, err)
    }
    time::sleep(1 * time::SECOND)
    (_, err) = s.control(svc::STOP)
    if err != nil {
        t.fatalf("Control(%s) failed: %s", s.name, err)
    }
    wait_state(t, s, svc::STOPPED)
    err = s.delete()
    if err != nil {
        t.fatalf("Delete failed: %s", err)
    }
    let (out, _tmp_2) = exec::command("wevtutil.exe", "qe", "Application", "/q:*[System[Provider[@Name='" + NAME + "']]]", "/rd:true", "/c:10").combined_output()
    err = _tmp_2
    if err != nil {
        t.fatalf("wevtutil failed: %v\n%v", err, (out as string))
    }
    let mutable want = strings::join(([string]) { NAME }.extend(args), "-")
    want += "-123456"
    if not strings::contains((out as string), want) {
        t.errorf("%q string does not contain %q", out, want)
    }
}

export function test_is_an_interactive_session(t: &testing::T) {
    let (is_interactive, err) = svc::is_an_interactive_session()
    if err != nil {
        t.fatal(err)
    }
    if not is_interactive {
        t.error("IsAnInteractiveSession returns false when running interactively.")
    }
}

export function test_is_windows_service(t: &testing::T) {
    let (is_svc, err) = svc::is_windows_service()
    if err != nil {
        t.fatal(err)
    }
    if is_svc {
        t.error("IsWindowsService returns true when not running in a service.")
    }
}

export function test_is_windows_service_when_parent_exits(t: &testing::T) {
    if os::getenv("GO_WANT_HELPER_PROCESS") == "parent" {
        let mutable child = exec::command(os::args[0], "-test.run=^test_is_windows_service_when_parent_exits$")
        child.env = os::environ().appending("GO_WANT_HELPER_PROCESS=child")
        let mutable err = child.start()
        if err != nil {
            fmt::fprintf(os::stderr, "child start failed: %v", err)
            os::exit(1)
        }
        os::exit(0)
    }
    if os::getenv("GO_WANT_HELPER_PROCESS") == "child" {
        let dump_path = os::getenv("GO_WANT_HELPER_PROCESS_FILE")
        if dump_path == "" {
            os::exit(1)
        }
        let mutable msg: string = ""
        let (is_svc, mutable err_1) = svc::is_windows_service()
        if err_1 != nil {
            msg = err_1.error()
        }
        if is_svc {
            msg = "IsWindowsService returns true when not running in a service."
        }
        err_1 = os::write_file(dump_path, (msg as [byte]), 0644)
        if err_1 != nil {
            os::exit(2)
        }
        os::exit(0)
    }
    {
        let mutable i = 0
        while i < 10 {
            let child_dump_path = filepath::join(t.temp_dir(), "issvc.txt")
            let mutable parent = exec::command(os::args[0], "-test.run=^test_is_windows_service_when_parent_exits$")
            parent.env = os::environ().appending_all(["GO_WANT_HELPER_PROCESS=parent", "GO_WANT_HELPER_PROCESS_FILE=" + child_dump_path])
            let (parent_output, mutable err_2) = parent.combined_output()
            if err_2 != nil {
                t.errorf("parent failed: %v: %v", err_2, (parent_output as string))
            }
            {
                let mutable i_1 = 0
                loop {
                    {
                        let (_, mutable err_3) = os::stat(child_dump_path)
                        if err_3 == nil {
                            break
                        }
                    }
                    time::sleep(100 * time::MILLISECOND)
                    if i_1 > 10 {
                        t.fatal("timed out waiting for child output file to be created.")
                    }
                    i_1 += 1
                }
            }
            let (child_output, _tmp) = os::read_file(child_dump_path)
            err_2 = _tmp
            if err_2 != nil {
                t.fatalf("reading child output failed: %v", err_2)
            }
            {
                let (got, want) = ((child_output as string), "")
                if got != want {
                    t.fatalf("child output: want %q, got %q", want, got)
                }
            }
            i += 1
        }
    }
}
