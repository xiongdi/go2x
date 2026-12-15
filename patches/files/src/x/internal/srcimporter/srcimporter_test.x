// Copyright 2017 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/x/internal/srcimporter/srcimporter_test.x
module srcimporter

import flag
import x.build
import x.token
import x.types
import internal.testenv
import os
import path
import path.filepath
import strings
import testing
import time

export function test_main(mutable m: &testing::M) {
    flag::parse()
    build::default.goroot = testenv::goroot(nil)
    os::exit(m.run())
}

const MAX_TIME = 2 * time::SECOND

let mutable importer = new(&build::default, token::new_file_set(), ({string: &types::Package})::new())

function do_import(mutable t: &testing::T, path: string, src_dir: string) {
    let t0 = time::now()
    {
        let (_, err) = importer.import_from(path, src_dir, 0)
        if err != nil {
            {
                let (_, nogo) = try_as<&build::NoGoError>(err)
                if not nogo {
                    t.errorf("import %q failed (%v)", path, err)
                }
            }
            return
        }
    }
    t.logf("import %q: %v", path, time::since(t0))
}

// walk_dir imports the all the packages with the given path
// prefix recursively. It returns the number of packages
// imported and whether importing was aborted because time
// has passed endTime.
function walk_dir(mutable t: &testing::T, path: string, end_time: time::Time) -> (integer, boolean) {
    if time::now().after(end_time) {
        t.log("testing time used up")
        return (0, true)
    }
    if path == "builtin" or path == "unsafe" or strings::has_suffix(path, "testdata") {
        return (0, false)
    }
    let (list, err) = os::read_dir(filepath::join(testenv::goroot(t), "src", path))
    if err != nil {
        t.fatalf("walkDir %s failed (%v)", path, err)
    }
    let mutable nimports = 0
    let mutable has_go_files = false
    for f in list {
        if f.is_dir() {
            let (n, abort) = walk_dir(t, filepath::join(path, f.name()), end_time)
            nimports += n
            if abort {
                return (nimports, true)
            }
        } else if strings::has_suffix(f.name(), ".go") {
            has_go_files = true
        }
    }
    if has_go_files {
        do_import(t, path, "")
        nimports += 1
    }
    return (nimports, false)
}

export function test_import_std_lib(mutable t: &testing::T) {
    t.skip("standard library sources are X; srcimporter parses Go syntax only")
    testenv::must_have_source(t)
    if testing::short() and testenv::builder() == "" {
        t.skip("skipping in -short mode")
    }
    let dt = MAX_TIME
    let (nimports, _) = walk_dir(t, "", time::now().add(dt))
    t.logf("tested %d imports", nimports)
}

let imported_object_tests: [struct { name: string, want: string }] = [
    struct { name: string, want: string } { name: "flag.Bool", want: "func Bool(name string, value bool, usage string) *bool" },
    struct { name: string, want: string } { name: "io.Reader", want: "type Reader interface{Read(p []byte) (n int, err error)}" },
    struct { name: string, want: string } { name: "io.ReadWriter", want: "type ReadWriter interface{Reader; Writer}" },
    struct { name: string, want: string } { name: "math.Pi", want: "const Pi untyped float" },
    struct { name: string, want: string } { name: "math.Sin", want: "func Sin(x float64) float64" },
    struct { name: string, want: string } { name: "math/big.Int", want: "type Int struct{neg bool; abs nat}" },
    struct { name: string, want: string } { name: "golang.org/x/text/unicode/norm.MaxSegmentSize", want: "const MaxSegmentSize untyped int" }
]

export function test_imported_types(mutable t: &testing::T) {
    t.skip("standard library sources are X; srcimporter parses Go syntax only")
    testenv::must_have_source(t)
    for test in imported_object_tests {
        let i = strings::last_index(test.name, ".")
        if i < 0 {
            t.fatal("invalid test data format")
        }
        let import_path = test.name[..<i]
        let obj_name = test.name[i + 1..]
        let (mutable pkg, err) = importer.import_from(import_path, ".", 0)
        if err != nil {
            t.error(err)
            continue
        }
        let obj = pkg.scope().lookup(obj_name)
        if obj == nil {
            t.errorf("%s: object not found", test.name)
            continue
        }
        let got = types::object_string(obj, types::relative_to(pkg))
        if got != test.want {
            t.errorf("%s: got %q; want %q", test.name, got, test.want)
        }
        {
            let (named, _) = try_as<&types::Named>(obj.type())
            if named != nil {
                verify_interface_method_recvs(t, named, 0)
            }
        }
    }
}

// verify_interface_method_recvs verifies that method receiver types
// are named if the methods belong to a named interface type.
function verify_interface_method_recvs(mutable t: &testing::T, mutable named: &types::Named, level: integer) {
    if level > 10 {
        t.errorf("%s: embeds itself", named)
        return
    }
    let (mutable iface, _) = try_as<&types::Interface>(named.underlying())
    if iface == nil {
        return
    }
    {
        let mutable i = 0
        while i < iface.num_explicit_methods() {
            let mutable m = iface.explicit_method(i)
            let mutable recv = m.signature().recv()
            if recv == nil {
                t.errorf("%s: missing receiver type", m)
                i += 1
                continue
            }
            if recv.type() != named {
                t.errorf("%s: got recv type %s; want %s", m, recv.type(), named)
            }
            i += 1
        }
    }
    {
        let mutable i = 0
        while i < iface.num_embeddeds() {
            verify_interface_method_recvs(t, iface.embedded(i), level + 1)
            i += 1
        }
    }
}

export function test_reimport(mutable t: &testing::T) {
    testenv::must_have_source(t)
    let mutable math_pkg = types::new_package("math", "math")
    let mutable importer = new(&build::default, token::new_file_set(), { math_pkg.path(): math_pkg })
    let (_, err) = importer.import_from("math", ".", 0)
    if err == nil or not strings::has_prefix(err.error(), "reimport") {
        t.errorf("got %v; want reimport error", err)
    }
}

export function test_issue20855(mutable t: &testing::T) {
    testenv::must_have_source(t)
    let (pkg, err) = importer.import_from("x/internal/srcimporter/testdata/issue20855", ".", 0)
    if err == nil or not strings::contains(err.error(), "func init must have a body") {
        t.fatalf("got unexpected or no error: %v", err)
    }
    if pkg == nil {
        t.error("got no package despite no hard errors")
    }
}

function test_import_path(mutable t: &testing::T, pkg_path: string) {
    testenv::must_have_source(t)
    let pkg_name = path::base(pkg_path)
    let (mutable pkg, err) = importer.import(pkg_path)
    if err != nil {
        t.fatal(err)
    }
    if pkg.name() != pkg_name {
        t.errorf("got %q; want %q", pkg.name(), pkg_name)
    }
    if pkg.path() != pkg_path {
        t.errorf("got %q; want %q", pkg.path(), pkg_path)
    }
}

// test_issue23092 tests relative imports.
export function test_issue23092(t: &testing::T) {
    test_import_path(t, "./testdata/issue23092")
}

// test_issue24392 tests imports against a path containing 'testdata'.
export function test_issue24392(t: &testing::T) {
    test_import_path(t, "x/internal/srcimporter/testdata/issue24392")
}

export function test_cx(mutable t: &testing::T) {
    testenv::must_have_go_build(t)
    testenv::must_have_cx(t)
    let mutable build_ctx = build::default
    let mutable importer = new(&build_ctx, token::new_file_set(), ({string: &types::Package})::new())
    let (_, err) = importer.import_from("cmd/cx/internal/test", build_ctx.dir, 0)
    if err != nil {
        t.fatalf("Import failed: %v", err)
    }
}
