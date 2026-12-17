// Copyright 2026 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module exportdata_test

import x.token
import x.types
import os
import runtime
import testing
import "golang.org/x/tools/x/gcexportdata"
import "golang.org/x/tools/internal/testenv"
import "golang.org/x/tools/txtar"

export function test_main(m: &testing::M) {
    testenv::exit_if_small_machine()
    os::exit(m.run())
}

// needsGoTool skips the test if the go command is not available.
function needs_go_tool(t: testing::TB) {
    testenv::needs_tool(t, "go")
}

// needsGoBuild skips the test if the go command cannot build packages.
function needs_go_build(t: testing::TB) {
    testenv::needs_go_build(t)
}

// needsGo1Point skips the test if the Go version is older than 1.x.
function needs_go1_point(t: testing::TB, x: integer) {
    testenv::needs_go1_point(t, x)
}

// needsGOROOTDir skips the test if GOROOT/dir does not exist.
function needs_goroot_dir(t: &testing::T, dir: string) {
    testenv::needs_goroot_dir(t, dir)
}

// goTool returns the name of the go command.
function go_tool() -> (string, Error) {
    return ("go", nil)
}

// parseTxtarFile parses the specified txtar archive.
function parse_txtar_file(filename: string) -> (&txtar::Archive, Error) {
    return txtar::parse_file(filename)
}

// stdTestPatterns returns the go list patterns of packages checked by
// TestStd, and the minimum expected number of packages.
function std_test_patterns() -> ([string], integer) {
    let mutable patterns = ([string]) { "std" }
    let mutable min_pkgs = 225
    when runtime::GOOS is {
        "android" | "ios" => {
        }
        _ => {
        }
    }
    return (patterns, min_pkgs)
}

// readExportFile reads the export data file produced by "go list
// -export" for the package of the specified path.
//
// It uses gcexportdata, which supports both the compiler's unified
// export data (produced by go list -export until go1.27) and indexed
// export data (since go1.28).
function read_export_file(t: &testing::T, fset: &token::FileSet, imports: {string: &types::Package}, path: string, filename: string) -> &types::Package {
    t.helper()
    if filename == "" {
        t.fatalf("no export data for %s", path)
    }
    let (f, mutable err) = os::open(filename)
    if err != nil {
        t.fatal(err)
    }
    defer f.close()
    let (r, _tmp) = gcexportdata::new_reader(f)
    err = _tmp
    if err != nil {
        t.fatalf("reading export data for %s: %v", path, err)
    }
    let (pkg, _tmp_1) = gcexportdata::read(r, fset, imports, path)
    err = _tmp_1
    if err != nil {
        t.fatalf("reading export data for %s: %v", path, err)
    }
    return pkg
}
