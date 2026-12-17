// Copyright 2014 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module buildutil_test

import x.build
import os
import path.filepath
import runtime
import strings
import testing
import "golang.org/x/tools/x/buildutil"
import "golang.org/x/tools/internal/packagestest"

export function test_containing_package(t: &testing::T) {
    if runtime::COMPILER == "gccgo" {
        t.skip("gccgo has no GOROOT")
    }
    t.setenv("GO111MODULE", "off")
    let exported = packagestest::export_(t, packagestest::gopath, ([packagestest::Module]) { packagestest::Module { name: "golang.org/x/tools/go/buildutil", files: packagestest::must_copy_file_tree(".") } })
    defer exported.cleanup()
    let goroot = runtime::goroot()
    let mutable gopath: string = ""
    for env in exported.config.env {
        if not strings::has_prefix(env, "GOPATH=") {
            continue
        }
        gopath = strings::trim_prefix(env, "GOPATH=")
    }
    if gopath == "" {
        t.fatal("Failed to fish GOPATH out of env: ", exported.config.env)
    }
    let buildutildir = filepath::join(gopath, "golang.org", "x", "tools", "go", "buildutil")
    struct Test {
        gopath: string,
        filename: string,
        want_pkg: string,
    }
    let mutable tests = ([Test]) { Test { gopath: gopath, filename: goroot + "/src/fmt/print.go", want_pkg: "fmt" }, Test { gopath: gopath, filename: goroot + "/src/encoding/json/foo.go", want_pkg: "encoding/json" }, Test { gopath: gopath, filename: goroot + "/src/encoding/missing/foo.go", want_pkg: "(not found)" }, Test { gopath: gopath, filename: gopath + "/src/golang.org/x/tools/go/buildutil/util_test.go", want_pkg: "golang.org/x/tools/go/buildutil" } }
    if (runtime::GOOS != "windows") and (runtime::GOOS != "plan9") {
        let (tmp, err) = os::mkdir_temp(os::temp_dir(), "go")
        if err != nil {
            t.errorf("Unable to create a temporary directory in %s", os::temp_dir())
        }
        defer os::remove_all(tmp)
        {
            let err_1 = os::symlink(gopath + "/src", tmp + "/src")
            if err_1 != nil {
                t.fatal(err_1)
            }
        }
        tests = tests.extend(([Test]) { Test { gopath: gopath, filename: tmp + "/src/golang.org/x/tools/go/buildutil/util_test.go", want_pkg: "golang.org/x/tools/go/buildutil" }, Test { gopath: tmp, filename: gopath + "/src/golang.org/x/tools/go/buildutil/util_test.go", want_pkg: "golang.org/x/tools/go/buildutil" }, Test { gopath: tmp, filename: tmp + "/src/golang.org/x/tools/go/buildutil/util_test.go", want_pkg: "golang.org/x/tools/go/buildutil" } })
    }
    for test in tests {
        let mutable got: string = ""
        let mutable build_context = build::default
        build_context.gopath = test.gopath
        let (bp, err_2) = buildutil::containing_package(&build_context, buildutildir, test.filename)
        if err_2 != nil {
            got = "(not found)"
        } else {
            got = bp.import_path
        }
        if got != test.want_pkg {
            t.errorf("ContainingPackage(%q) = %s, want %s", test.filename, got, test.want_pkg)
        }
    }
}
