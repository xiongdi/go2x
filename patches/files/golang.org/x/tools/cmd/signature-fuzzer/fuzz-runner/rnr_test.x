// Copyright 2021 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module main

import fmt
import os
import os.exec
import path.filepath
import runtime
import strings
import testing
import "golang.org/x/tools/internal/testenv"

function can_race() -> boolean {
    let (_, err) = exec::command("go", "run", "-race", "./testdata/himom.go").combined_output()
    return err == nil
}

// buildRunner builds the fuzz-runner executable, returning its path.
function build_runner(t: &testing::T) -> string {
    let bindir = filepath::join(t.temp_dir(), "bin")
    let err = os::mkdir(bindir, os::MODE_PERM)
    if err != nil {
        t.fatal(err)
    }
    let mutable binary = filepath::join(bindir, "runner")
    if runtime::GOOS == "windows" {
        binary += ".exe"
    }
    let cmd = exec::command("x", "build", "-o", binary)
    {
        let err_1 = cmd.run()
        if err_1 != nil {
            t.fatalf("Building fuzz-runner: %v", err_1)
        }
    }
    return binary
}

// TestRunner builds the binary, then kicks off a collection of sub-tests that invoke it.
export function test_runner(t: &testing::T) {
    testenv::needs_tool(t, "go")
    if runtime::GOOS == "android" {
        t.skipf("the dependencies are not available on android")
    }
    let binary_path = build_runner(t)
    t.run("Basic", function(t_1: &testing::T) {
        test_basic(t_1, binary_path)
    })
    t.run("Race", function(t_2: &testing::T) {
        test_race(t_2, binary_path)
    })
    t.run("Minimization1", function(t_3: &testing::T) {
        test_minimization1(t_3, binary_path)
    })
    t.run("Minimization2", function(t_4: &testing::T) {
        test_minimization2(t_4, binary_path)
    })
}

function test_basic(t: &testing::T, binary_path: string) {
    t.parallel()
    let args = ([string]) { "-numit=1", "-numfcns=1", "-numpkgs=1", "-seed=103", "-cleancache=0" }
    let c = exec::command(binary_path, args...)
    let (b, err) = c.combined_output()
    t.logf("%s\n", b)
    if err != nil {
        t.fatalf("error invoking fuzz-runner: %v", err)
    }
}

function test_race(t: &testing::T, binary_path: string) {
    t.parallel()
    if not can_race() {
        t.skip("current platform does not appear to support the race detector")
    }
    let args = ([string]) { "-v=1", "-numit=1", "-race", "-numfcns=3", "-numpkgs=3", "-seed=987", "-cleancache=0" }
    let c = exec::command(binary_path, args...)
    let (b, err) = c.combined_output()
    t.logf("%s\n", b)
    if err != nil {
        t.fatalf("error invoking fuzz-runner: %v", err)
    }
}

function test_minimization1(t: &testing::T, binary_path: string) {
    if binary_path == "" {
        t.skipf("No runner binary")
    }
    t.parallel()
    let args = ([string]) { "-emitbad=1", "-badfcnidx=2", "-badpkgidx=2", "-forcetmpclean", "-cleancache=0", "-numit=1", "-numfcns=3", "-numpkgs=3", "-seed=909" }
    let invocation = fmt::sprintf("%s %v", binary_path, args)
    let c = exec::command(binary_path, args...)
    let (b, err) = c.combined_output()
    t.logf("%s\n", b)
    if err == nil {
        t.fatalf("unexpected pass of fuzz-runner (invocation %q): %v", invocation, err)
    }
    let result = (b as string)
    if not strings::contains(result, "syntax error") {
        t.fatalf("-emitbad=1 did not trigger syntax error (invocation %q): output: %s", invocation, result)
    }
    if not strings::contains(result, "package minimization succeeded: found bad pkg 2") {
        t.fatalf("failed to minimize package (invocation %q): output: %s", invocation, result)
    }
    if not strings::contains(result, "function minimization succeeded: found bad fcn 2") {
        t.fatalf("failed to minimize package (invocation %q): output: %s", invocation, result)
    }
}

function test_minimization2(t: &testing::T, binary_path: string) {
    if binary_path == "" {
        t.skipf("No runner binary")
    }
    t.parallel()
    let args = ([string]) { "-emitbad=2", "-badfcnidx=1", "-badpkgidx=1", "-forcetmpclean", "-cleancache=0", "-numit=1", "-numfcns=3", "-numpkgs=3", "-seed=55909" }
    let invocation = fmt::sprintf("%s %v", binary_path, args)
    let c = exec::command(binary_path, args...)
    let (b, err) = c.combined_output()
    t.logf("%s\n", b)
    if err == nil {
        t.fatalf("unexpected pass of fuzz-runner (invocation %q): %v", invocation, err)
    }
    let result = (b as string)
    if not strings::contains(result, "Error: fail") or not strings::contains(result, "Checker1.Test1") {
        t.fatalf("-emitbad=2 did not trigger runtime error (invocation %q): output: %s", invocation, result)
    }
    if not strings::contains(result, "package minimization succeeded: found bad pkg 1") {
        t.fatalf("failed to minimize package (invocation %q): output: %s", invocation, result)
    }
    if not strings::contains(result, "function minimization succeeded: found bad fcn 1") {
        t.fatalf("failed to minimize package (invocation %q): output: %s", invocation, result)
    }
}
