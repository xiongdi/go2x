// Copyright 2016 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/os/executable_test.x
module os_test

import fmt
import internal.testenv
import os
import path.filepath
import runtime
import testing

export function test_executable(mutable t: &testing::T) {
    const HELPER_ENV_VAR = "OSTEST_OUTPUT_EXECPATH"
    if os::getenv(HELPER_ENV_VAR) != "" {
        let mutable dir = "/"
        if runtime::GOOS == "windows" {
            let (cwd, err) = os::getwd()
            if err != nil {
                panic(err)
            }
            dir = filepath::volume_name(cwd)
        }
        os::chdir(dir)
        {
            let (ep, err) = os::executable()
            if err != nil {
                fmt::fprint(os::stderr, "ERROR: ", err)
            } else {
                fmt::fprint(os::stderr, ep)
            }
        }
        os::exit(0)
    }
    t.parallel()
    let ep = testenv::executable(t)
    let dir = filepath::dir(filepath::dir(ep))
    let (fn, mutable err) = filepath::rel(dir, ep)
    if err != nil {
        t.fatalf("filepath.Rel: %v", err)
    }
    let mutable cmd = testenv::command(t, fn, "-test.run=^" + t.name() + "$")
    cmd.dir = dir
    cmd.path = fn
    if runtime::GOOS == "openbsd" or runtime::GOOS == "aix" {
    } else {
        cmd.args[0] = "-"
    }
    cmd.env = cmd.environ().appending(fmt::sprintf("%s=1", HELPER_ENV_VAR))
    let (out, _re_0_1) = cmd.combined_output()
    err = _re_0_1
    if err != nil {
        t.fatalf("exec(self) failed: %v", err)
    }
    let outs = out as string
    if not filepath::is_abs(outs) {
        t.fatalf("Child returned %q, want an absolute path", out)
    }
    if not same_file_local(outs, ep) {
        t.fatalf("Child returned %q, not the same file as %q", out, ep)
    }
}

function same_file_local(fn1: string, fn2: string) -> boolean {
    let (fi1, mutable err) = os::stat(fn1)
    if err != nil {
        return false
    }
    let (fi2, _re_1_1) = os::stat(fn2)
    err = _re_1_1
    if err != nil {
        return false
    }
    return os::same_file(fi1, fi2)
}

export function test_executable_deleted(mutable t: &testing::T) {
    testenv::must_have_go_build(t)
    when runtime::GOOS is {
        "windows" | "plan9" => {
            t.skipf("%v does not support deleting running binary", runtime::GOOS)
        }
        "openbsd" | "freebsd" | "aix" => {
            t.skipf("%v does not support reading deleted binary name", runtime::GOOS)
        }
    }
    t.parallel()
    let dir = t.temp_dir()
    let src = filepath::join(dir, "testdel.x")
    let exe = filepath::join(dir, "testdel.exe")
    let mutable err = os::write_file(src, TEST_EXECUTABLE_DELETION as [byte], 0o666)
    if err != nil {
        t.fatal(err)
    }
    let (mutable out, _re_2_1) = testenv::command(t, testenv::go_tool_path(t), "build", "-o", exe, src).combined_output()
    err = _re_2_1
    t.logf("build output:\n%s", out)
    if err != nil {
        t.fatal(err)
    }
    (out, err) = testenv::command(t, exe).combined_output()
    t.logf("exec output:\n%s", out)
    if err != nil {
        t.fatal(err)
    }
}

const TEST_EXECUTABLE_DELETION = "module main\n\nimport fmt\nimport os\n\nfunction main() {\n    let (before, mutable err) = os::executable()\n    if err != nil {\n        fmt::fprintf(os::stderr, \"failed to read executable name before deletion: %v\\n\", err)\n        os::exit(1)\n    }\n    err = os::remove(before)\n    if err != nil {\n        fmt::fprintf(os::stderr, \"failed to remove executable: %v\\n\", err)\n        os::exit(1)\n    }\n    let (after, _re_0_1) = os::executable()\n    err = _re_0_1\n    if err != nil {\n        fmt::fprintf(os::stderr, \"failed to read executable name after deletion: %v\\n\", err)\n        os::exit(1)\n    }\n    if before != after {\n        fmt::fprintf(os::stderr, \"before and after do not match: %v != %v\\n\", before, after)\n        os::exit(1)\n    }\n}\n"
