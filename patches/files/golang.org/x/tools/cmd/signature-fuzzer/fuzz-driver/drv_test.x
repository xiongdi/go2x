// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import os
import os.exec
import path.filepath
import runtime
import testing
import "golang.org/x/tools/internal/testenv"

// buildDriver builds the fuzz-driver executable, returning its path.
function build_driver(t: &testing::T) -> string {
    t.helper()
    if runtime::GOOS == "android" {
        t.skipf("the dependencies are not available on android")
        return ""
    }
    let bindir = filepath::join(t.temp_dir(), "bin")
    let err = os::mkdir(bindir, os::MODE_PERM)
    if err != nil {
        t.fatal(err)
    }
    let mutable binary = filepath::join(bindir, "driver")
    if runtime::GOOS == "windows" {
        binary += ".exe"
    }
    let cmd = exec::command("x", "build", "-o", binary)
    {
        let err_1 = cmd.run()
        if err_1 != nil {
            t.fatalf("Building fuzz-driver: %v", err_1)
        }
    }
    return binary
}

export function test_end_to_end_integration(t: &testing::T) {
    testenv::needs_tool(t, "go")
    let td = t.temp_dir()
    let binary = build_driver(t)
    let gendir = filepath::join(td, "gen")
    let args = ([string]) { "-numfcns", "3", "-numpkgs", "1", "-seed", "101", "-outdir", gendir }
    let c = exec::command(binary, args...)
    let (b, err) = c.combined_output()
    if err != nil {
        t.fatalf("error invoking fuzz-driver: %v\n%s", err, b)
    }
    let mutable found = ""
    let walker = function(path: string, info: os::FileInfo, err_1: Error) -> Error {
        found = found + ":" + info.name()
        return nil
    }
    let err2 = filepath::walk(gendir, walker)
    if err2 != nil {
        t.fatalf("error from filepath.Walk: %v", err2)
    }
    const EXPECTED = ":gen:genCaller0:genCaller0.go:genChecker0:genChecker0.go:genMain.go:genUtils:genUtils.go:go.mod"
    if found != EXPECTED {
        t.errorf("walk of generated code: got %s want %s", found, EXPECTED)
    }
}
