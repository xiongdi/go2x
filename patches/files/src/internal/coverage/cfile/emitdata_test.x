// Copyright 2022 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/internal/coverage/cfile/emitdata_test.x
module cfile

import fmt
import internal.coverage
import internal.platform
import internal.testenv
import os
import os.exec
import path.filepath
import runtime
import strings
import testing

// Set to true for debugging (linux only).
const FIXED_TEST_DIR = false

export function test_coverage_apis(mutable t: &testing::T) {
    if testing::short() {
        t.skipf("skipping test: too long for short mode")
    }
    testenv::must_have_go_build(t)
    let mutable dir = t.temp_dir()
    if FIXED_TEST_DIR {
        dir = "/tmp/qqqzzz"
        os::remove_all(dir)
        mkdir(t, dir)
    }
    let bdir1 = mkdir(t, filepath::join(dir, "build1"))
    let hargs1 = ["-covermode=atomic", "-coverpkg=all"]
    let atomic_harness_path = build_harness(t, bdir1, hargs1)
    let mutable non_atomic_mode = testing::cover_mode()
    if testing::cover_mode() == "atomic" {
        non_atomic_mode = "set"
    }
    let bdir2 = mkdir(t, filepath::join(dir, "build2"))
    let hargs2 = ["-coverpkg=all", "-covermode=" + non_atomic_mode]
    let non_atomic_harness_path = build_harness(t, bdir2, hargs2)
    t.logf("atomic harness path is %s", atomic_harness_path)
    t.logf("non-atomic harness path is %s", non_atomic_harness_path)
    t.run("emitToDir", function(mutable t: &testing::T) {
        t.parallel()
        test_emit_to_dir(t, atomic_harness_path, dir)
    })
    t.run("emitToWriter", function(mutable t: &testing::T) {
        t.parallel()
        test_emit_to_writer(t, atomic_harness_path, dir)
    })
    t.run("emitToNonexistentDir", function(mutable t: &testing::T) {
        t.parallel()
        test_emit_to_nonexistent_dir(t, atomic_harness_path, dir)
    })
    t.run("emitToNilWriter", function(mutable t: &testing::T) {
        t.parallel()
        test_emit_to_nil_writer(t, atomic_harness_path, dir)
    })
    t.run("emitToFailingWriter", function(mutable t: &testing::T) {
        t.parallel()
        test_emit_to_failing_writer(t, atomic_harness_path, dir)
    })
    t.run("emitWithCounterClear", function(mutable t: &testing::T) {
        t.parallel()
        test_emit_with_counter_clear(t, atomic_harness_path, dir)
    })
    t.run("emitToDirNonAtomic", function(mutable t: &testing::T) {
        t.parallel()
        test_emit_to_dir_non_atomic(t, non_atomic_harness_path, non_atomic_mode, dir)
    })
    t.run("emitToWriterNonAtomic", function(mutable t: &testing::T) {
        t.parallel()
        test_emit_to_writer_non_atomic(t, non_atomic_harness_path, non_atomic_mode, dir)
    })
    t.run("emitWithCounterClearNonAtomic", function(mutable t: &testing::T) {
        t.parallel()
        test_emit_with_counter_clear_non_atomic(t, non_atomic_harness_path, non_atomic_mode, dir)
    })
}

// upmerge_cover_data helps improve coverage data for this package
// itself. If this test itself is being invoked with "-cover", then
// what we'd like is for package coverage data (that is, coverage for
// routines in "runtime/coverage") to be incorporated into the test
// run from the "harness.exe" runs we've just done. We can accomplish
// this by doing a merge from the harness gocoverdir's to the test
// gocoverdir.
function upmerge_cover_data(mutable t: &testing::T, gocoverdir: string, mode: string) {
    if testing::cover_mode() != mode {
        return
    }
    let test_go_cover_dir = os::getenv("GOCOVERDIR")
    if test_go_cover_dir == "" {
        return
    }
    let args = ["tool", "covdata", "merge", "-pkg=runtime/coverage", "-o", test_go_cover_dir, "-i", gocoverdir]
    t.logf("up-merge of covdata from %s to %s", gocoverdir, test_go_cover_dir)
    t.logf("executing: go %+v", args)
    let mutable cmd = exec::command(testenv::go_tool_path(t), args...)
    {
        let (b, err) = cmd.combined_output()
        if err != nil {
            t.fatalf("covdata merge failed (%v): %s", err, b)
        }
    }
}

// build_harness builds the helper program "harness.exe".
function build_harness(mutable t: &testing::T, dir: string, opts: [string]) -> string {
    let harness_path = filepath::join(dir, "harness.exe")
    let harness_src = filepath::join("testdata", "harness.x")
    let mutable args = ["build", "-o", harness_path]
    args = args.extend(opts)
    args = args.appending(harness_src)
    let mutable cmd = exec::command(testenv::go_tool_path(t), args...)
    {
        let (b, err) = cmd.combined_output()
        if err != nil {
            t.fatalf("build failed (%v): %s", err, b)
        }
    }
    return harness_path
}

function mkdir(mutable t: &testing::T, d: string) -> string {
    t.helper()
    {
        let err = os::mkdir(d, 0o777)
        if err != nil {
            t.fatalf("mkdir failed: %v", err)
        }
    }
    return d
}

// update_go_cover_dir updates the specified environment 'env' to set
// GOCOVERDIR to 'gcd' (if setGoCoverDir is TRUE) or removes
// GOCOVERDIR from the environment (if setGoCoverDir is false).
function update_go_cover_dir(env: [string], gcd: string, set_go_cover_dir: boolean) -> [string] {
    let mutable rv = ([string])::with_length(0)
    let mutable found = false
    for v in env {
        if strings::has_prefix(v, "GOCOVERDIR=") {
            if not set_go_cover_dir {
                continue
            }
            v = "GOCOVERDIR=" + gcd
            found = true
        }
        rv = rv.appending(v)
    }
    if not found and set_go_cover_dir {
        rv = rv.appending("GOCOVERDIR=" + gcd)
    }
    return rv
}

function run_harness(mutable t: &testing::T, harness_path: string, tp: string, set_go_cover_dir: boolean, rdir: string, edir: string) -> (string, Error) {
    t.logf("running: %s -tp %s -o %s with rdir=%s and GOCOVERDIR=%v", harness_path, tp, edir, rdir, set_go_cover_dir)
    let mutable cmd = exec::command(harness_path, "-tp", tp, "-o", edir)
    cmd.dir = rdir
    cmd.env = update_go_cover_dir(os::environ(), rdir, set_go_cover_dir)
    let (b, err) = cmd.combined_output()
    return (b as string, err)
}

function test_for_specific_functions(mutable t: &testing::T, dir: string, want: [string], avoid: [string]) -> string {
    let args = ["tool", "covdata", "debugdump", "-live", "-pkg=command-line-arguments", "-i=" + dir]
    t.logf("running: go %v\n", args)
    let mutable cmd = exec::command(testenv::go_tool_path(t), args...)
    let (b, err) = cmd.combined_output()
    if err != nil {
        t.fatalf("'go tool covdata failed (%v): %s", err, b)
    }
    let output = b as string
    let mutable rval = ""
    for f in want {
        let wf = "Func: " + f + "\n"
        if strings::contains(output, wf) {
            continue
        }
        rval += fmt::sprintf("error: output should contain %q but does not\n", wf)
    }
    for f in avoid {
        let wf = "Func: " + f + "\n"
        if strings::contains(output, wf) {
            rval += fmt::sprintf("error: output should not contain %q but does\n", wf)
        }
    }
    if rval != "" {
        t.logf("=-= begin output:\n%s\n=-= end output\n", output)
    }
    return rval
}

function with_and_without_runner(f: (boolean, string) -> unit) {
    {
        let mutable i = 0
        while i < 2 {
            let mutable tag = "x"
            let mutable set_go_cover_dir = true
            if i == 0 {
                set_go_cover_dir = false
                tag = "y"
            }
            f(set_go_cover_dir, tag)
            i += 1
        }
    }
}

function mktestdirs(mutable t: &testing::T, tag: string, tp: string, dir: string) -> (string, string) {
    t.helper()
    let rdir = mkdir(t, filepath::join(dir, tp + "-rdir-" + tag))
    let edir = mkdir(t, filepath::join(dir, tp + "-edir-" + tag))
    return (rdir, edir)
}

function test_emit_to_dir(mutable t: &testing::T, harness_path: string, dir: string) {
    with_and_without_runner(function(set_go_cover_dir: boolean, tag: string) {
        let tp = "emitToDir"
        let (rdir, edir) = mktestdirs(t, tag, tp, dir)
        let (output, mutable err) = run_harness(t, harness_path, tp, set_go_cover_dir, rdir, edir)
        if err != nil {
            t.logf("%s", output)
            t.fatalf("running 'harness -tp emitDir': %v", err)
        }
        let (dents, _re_0_1) = os::read_dir(edir)
        err = _re_0_1
        if err != nil {
            t.fatalf("os.ReadDir(%s) failed: %v", edir, err)
        }
        let mutable mfc = 0
        let mutable cdc = 0
        for e in dents {
            if e.is_dir() {
                continue
            }
            if strings::has_prefix(e.name(), coverage::META_FILE_PREF) {
                mfc += 1
            } else if strings::has_prefix(e.name(), coverage::COUNTER_FILE_PREF) {
                cdc += 1
            }
        }
        let wantmf = 1
        let wantcf = 1
        if mfc != wantmf {
            t.errorf("EmitToDir: want %d meta-data files, got %d\n", wantmf, mfc)
        }
        if cdc != wantcf {
            t.errorf("EmitToDir: want %d counter-data files, got %d\n", wantcf, cdc)
        }
        upmerge_cover_data(t, edir, "atomic")
        upmerge_cover_data(t, rdir, "atomic")
    })
}

function test_emit_to_writer(mutable t: &testing::T, harness_path: string, dir: string) {
    with_and_without_runner(function(set_go_cover_dir: boolean, tag: string) {
        let tp = "emitToWriter"
        let (rdir, edir) = mktestdirs(t, tag, tp, dir)
        let (output, err) = run_harness(t, harness_path, tp, set_go_cover_dir, rdir, edir)
        if err != nil {
            t.logf("%s", output)
            t.fatalf("running 'harness -tp %s': %v", tp, err)
        }
        let want = ["main", tp]
        let avoid = ["final"]
        {
            let msg = test_for_specific_functions(t, edir, want, avoid)
            if msg != "" {
                t.errorf("coverage data from %q output match failed: %s", tp, msg)
            }
        }
        upmerge_cover_data(t, edir, "atomic")
        upmerge_cover_data(t, rdir, "atomic")
    })
}

function test_emit_to_nonexistent_dir(mutable t: &testing::T, harness_path: string, dir: string) {
    with_and_without_runner(function(set_go_cover_dir: boolean, tag: string) {
        let tp = "emitToNonexistentDir"
        let (rdir, edir) = mktestdirs(t, tag, tp, dir)
        let (output, err) = run_harness(t, harness_path, tp, set_go_cover_dir, rdir, edir)
        if err != nil {
            t.logf("%s", output)
            t.fatalf("running 'harness -tp %s': %v", tp, err)
        }
        upmerge_cover_data(t, edir, "atomic")
        upmerge_cover_data(t, rdir, "atomic")
    })
}

function test_emit_to_unwritable_dir(mutable t: &testing::T, harness_path: string, dir: string) {
    with_and_without_runner(function(set_go_cover_dir: boolean, tag: string) {
        let tp = "emitToUnwritableDir"
        let (rdir, edir) = mktestdirs(t, tag, tp, dir)
        {
            let err = os::chmod(edir, 0o555)
            if err != nil {
                t.fatalf("chmod failed: %v", err)
            }
        }
        defer os::chmod(edir, 0o777)
        let (output, err) = run_harness(t, harness_path, tp, set_go_cover_dir, rdir, edir)
        if err != nil {
            t.logf("%s", output)
            t.fatalf("running 'harness -tp %s': %v", tp, err)
        }
        upmerge_cover_data(t, edir, "atomic")
        upmerge_cover_data(t, rdir, "atomic")
    })
}

function test_emit_to_nil_writer(mutable t: &testing::T, harness_path: string, dir: string) {
    with_and_without_runner(function(set_go_cover_dir: boolean, tag: string) {
        let tp = "emitToNilWriter"
        let (rdir, edir) = mktestdirs(t, tag, tp, dir)
        let (output, err) = run_harness(t, harness_path, tp, set_go_cover_dir, rdir, edir)
        if err != nil {
            t.logf("%s", output)
            t.fatalf("running 'harness -tp %s': %v", tp, err)
        }
        upmerge_cover_data(t, edir, "atomic")
        upmerge_cover_data(t, rdir, "atomic")
    })
}

function test_emit_to_failing_writer(mutable t: &testing::T, harness_path: string, dir: string) {
    with_and_without_runner(function(set_go_cover_dir: boolean, tag: string) {
        let tp = "emitToFailingWriter"
        let (rdir, edir) = mktestdirs(t, tag, tp, dir)
        let (output, err) = run_harness(t, harness_path, tp, set_go_cover_dir, rdir, edir)
        if err != nil {
            t.logf("%s", output)
            t.fatalf("running 'harness -tp %s': %v", tp, err)
        }
        upmerge_cover_data(t, edir, "atomic")
        upmerge_cover_data(t, rdir, "atomic")
    })
}

function test_emit_with_counter_clear(mutable t: &testing::T, harness_path: string, dir: string) {
    with_and_without_runner(function(set_go_cover_dir: boolean, tag: string) {
        let tp = "emitWithCounterClear"
        let (rdir, edir) = mktestdirs(t, tag, tp, dir)
        let (output, err) = run_harness(t, harness_path, tp, set_go_cover_dir, rdir, edir)
        if err != nil {
            t.logf("%s", output)
            t.fatalf("running 'harness -tp %s': %v", tp, err)
        }
        let want = [tp, "postClear"]
        let avoid = ["preClear", "main", "final"]
        {
            let msg = test_for_specific_functions(t, edir, want, avoid)
            if msg != "" {
                t.logf("%s", output)
                t.errorf("coverage data from %q output match failed: %s", tp, msg)
            }
        }
        upmerge_cover_data(t, edir, "atomic")
        upmerge_cover_data(t, rdir, "atomic")
    })
}

function test_emit_to_dir_non_atomic(mutable t: &testing::T, harness_path: string, na_mode: string, dir: string) {
    let tp = "emitToDir"
    let tag = "nonatomdir"
    let (rdir, edir) = mktestdirs(t, tag, tp, dir)
    let (output, err) = run_harness(t, harness_path, tp, true, rdir, edir)
    if err == nil {
        t.logf("%s", output)
        t.fatalf("running 'harness -tp %s': did not get expected error", tp)
    }
    let got = strings::trim_space(output as string)
    let want = "WriteCountersDir invoked for program built"
    if not strings::contains(got, want) {
        t.errorf("running 'harness -tp %s': got:\n%s\nwant: %s", tp, got, want)
    }
    upmerge_cover_data(t, edir, na_mode)
    upmerge_cover_data(t, rdir, na_mode)
}

function test_emit_to_writer_non_atomic(mutable t: &testing::T, harness_path: string, na_mode: string, dir: string) {
    let tp = "emitToWriter"
    let tag = "nonatomw"
    let (rdir, edir) = mktestdirs(t, tag, tp, dir)
    let (output, err) = run_harness(t, harness_path, tp, true, rdir, edir)
    if err == nil {
        t.logf("%s", output)
        t.fatalf("running 'harness -tp %s': did not get expected error", tp)
    }
    let got = strings::trim_space(output as string)
    let want = "WriteCounters invoked for program built"
    if not strings::contains(got, want) {
        t.errorf("running 'harness -tp %s': got:\n%s\nwant: %s", tp, got, want)
    }
    upmerge_cover_data(t, edir, na_mode)
    upmerge_cover_data(t, rdir, na_mode)
}

function test_emit_with_counter_clear_non_atomic(mutable t: &testing::T, harness_path: string, na_mode: string, dir: string) {
    let tp = "emitWithCounterClear"
    let tag = "cclear"
    let (rdir, edir) = mktestdirs(t, tag, tp, dir)
    let (output, err) = run_harness(t, harness_path, tp, true, rdir, edir)
    if err == nil {
        t.logf("%s", output)
        t.fatalf("running 'harness -tp %s' nonatomic: did not get expected error", tp)
    }
    let got = strings::trim_space(output as string)
    let want = "ClearCounters invoked for program built"
    if not strings::contains(got, want) {
        t.errorf("running 'harness -tp %s': got:\n%s\nwant: %s", tp, got, want)
    }
    upmerge_cover_data(t, edir, na_mode)
    upmerge_cover_data(t, rdir, na_mode)
}

export function test_apis_on_nocover_binary(mutable t: &testing::T) {
    if testing::short() {
        t.skipf("skipping test: too long for short mode")
    }
    testenv::must_have_go_build(t)
    let dir = t.temp_dir()
    let bdir = mkdir(t, filepath::join(dir, "nocover"))
    let edir = mkdir(t, filepath::join(dir, "emitDirNo"))
    let harness_path = build_harness(t, bdir, nil)
    let (output, err) = run_harness(t, harness_path, "emitToDir", false, edir, edir)
    if err == nil {
        t.fatalf("expected error on TestApisOnNocoverBinary harness run")
    }
    const WANT = "not built with -cover"
    if not strings::contains(output, WANT) {
        t.errorf("error output does not contain %q: %s", WANT, output)
    }
}

export function test_issue56006_emit_data_race_cover_running_goroutine(mutable t: &testing::T) {
    if testing::short() {
        t.skipf("skipping test: too long for short mode")
    }
    testenv::must_have_go_run(t)
    if not platform::race_detector_supported(runtime::GOOS, runtime::GOARCH) or not testenv::has_cx() {
        t.skip("skipped due to lack of race detector support / CX")
    }
    let mutable cmd = exec::command(testenv::go_tool_path(t), "test", "-cover", "-race")
    cmd.dir = filepath::join("testdata", "issue56006")
    let (b, err) = cmd.combined_output()
    if err != nil {
        t.fatalf("go test -cover -race failed: %v\n%s", err, b)
    }
    let avoid = ["DATA RACE"]
    for no in avoid {
        if strings::contains(b as string, no) {
            t.logf("%s\n", b as string)
            t.fatalf("found %s in test output, not permitted", no)
        }
    }
}

export function test_issue59563_truncated_cover_pkg_all(mutable t: &testing::T) {
    if testing::short() {
        t.skipf("skipping test: too long for short mode")
    }
    testenv::must_have_go_run(t)
    let tmpdir = t.temp_dir()
    let ppath = filepath::join(tmpdir, "foo.cov")
    let mutable cmd = exec::command(testenv::go_tool_path(t), "test", "-coverpkg=all", "-coverprofile=" + ppath)
    cmd.dir = filepath::join("testdata", "issue59563")
    let (mutable b, mutable err) = cmd.combined_output()
    if err != nil {
        t.fatalf("go test -cover failed: %v\n%s", err, b)
    }
    cmd = exec::command(testenv::go_tool_path(t), "tool", "cover", "-func=" + ppath)
    (b, err) = cmd.combined_output()
    if err != nil {
        t.fatalf("go tool cover -func failed: %v", err)
    }
    let lines = strings::split(b as string, "\n")
    let mutable nfound = 0
    let mutable bad = false
    for line in lines {
        let f = strings::fields(line)
        if f.length() == 0 {
            continue
        }
        if not (strings::has_prefix(f[0], "internal/coverage/cfile/testdata/issue59563/repro.x") and strings::contains(line, "large")) {
            continue
        }
        nfound += 1
        let want = "100.0%"
        if f[f.length() - 1] != want {
            t.errorf("wanted %s got: %q\n", want, line)
            bad = true
        }
    }
    if nfound != 1 {
        t.errorf("wanted 1 found, got %d\n", nfound)
        bad = true
    }
    if bad {
        t.logf("func output:\n%s\n", b as string)
    }
}
