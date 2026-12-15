// Copyright 2011 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/x/build/build_test.x
module build

import fmt
import internal.testenv
import io
import maps
import os
import path.filepath
import reflect
import runtime
import slices
import strings
import testing

export function test_main(mutable m: &testing::M) {
    default.goroot = testenv::goroot(nil)
    os::exit(m.run())
}

export function test_match(mutable t: &testing::T) {
    let mutable ctxt = default
    let mutable what = "default"
    let match = function(tag: string, want: {string: boolean}) {
        t.helper()
        let m = ({string: boolean})::new()
        if not ctxt.match_auto(tag, m) {
            t.errorf("%s context should match %s, does not", what, tag)
        }
        if not maps::equal(m, want) {
            t.errorf("%s tags = %v, want %v", tag, m, want)
        }
    }
    let nomatch = function(tag: string, want: {string: boolean}) {
        t.helper()
        let m = ({string: boolean})::new()
        if ctxt.match_auto(tag, m) {
            t.errorf("%s context should NOT match %s, does", what, tag)
        }
        if not maps::equal(m, want) {
            t.errorf("%s tags = %v, want %v", tag, m, want)
        }
    }
    match(runtime::GOOS + "," + runtime::GOARCH, { runtime::GOOS: true, runtime::GOARCH: true })
    match(runtime::GOOS + "," + runtime::GOARCH + ",!foo", { runtime::GOOS: true, runtime::GOARCH: true, "foo": true })
    nomatch(runtime::GOOS + "," + runtime::GOARCH + ",foo", { runtime::GOOS: true, runtime::GOARCH: true, "foo": true })
    what = "modified"
    ctxt.build_tags = ["foo"]
    match(runtime::GOOS + "," + runtime::GOARCH, { runtime::GOOS: true, runtime::GOARCH: true })
    match(runtime::GOOS + "," + runtime::GOARCH + ",foo", { runtime::GOOS: true, runtime::GOARCH: true, "foo": true })
    nomatch(runtime::GOOS + "," + runtime::GOARCH + ",!foo", { runtime::GOOS: true, runtime::GOARCH: true, "foo": true })
    match(runtime::GOOS + "," + runtime::GOARCH + ",!bar", { runtime::GOOS: true, runtime::GOARCH: true, "bar": true })
    nomatch(runtime::GOOS + "," + runtime::GOARCH + ",bar", { runtime::GOOS: true, runtime::GOARCH: true, "bar": true })
}

export function test_dot_slash_import(mutable t: &testing::T) {
    let (p, mutable err) = import_dir("testdata/other", 0)
    if err != nil {
        t.fatal(err)
    }
    if p.imports.length() != 1 or p.imports[0] != "./file" {
        t.fatalf("testdata/other: Imports=%v, want [./file]", p.imports)
    }
    let (p1, _re_0_1) = import_item("./file", "testdata/other", 0)
    err = _re_0_1
    if err != nil {
        t.fatal(err)
    }
    if p1.name != "file" {
        t.fatalf("./file: Name=%q, want %q", p1.name, "file")
    }
    let dir = filepath::clean("testdata/other/file")
    if p1.dir != dir {
        t.fatalf("./file: Dir=%q, want %q", p1.name, dir)
    }
}

export function test_empty_import(mutable t: &testing::T) {
    let (p, err) = import_item("", testenv::goroot(t), FIND_ONLY)
    if err == nil {
        t.fatal("Import(\"\") returned nil error.")
    }
    if p == nil {
        t.fatal("Import(\"\") returned nil package.")
    }
    if p.import_path != "" {
        t.fatalf("ImportPath=%q, want %q.", p.import_path, "")
    }
}

export function test_empty_folder_import(mutable t: &testing::T) {
    let (_, err) = import_item(".", "testdata/empty", 0)
    {
        let (_, ok) = try_as<&NoGoError>(err)
        if not ok {
            t.fatal("Import(\"testdata/empty\") did not return NoGoError.")
        }
    }
}

export function test_multiple_package_import(mutable t: &testing::T) {
    let (pkg, err) = import_item(".", "testdata/multi", 0)
    let (mpe, ok) = try_as<&MultiplePackageError>(err)
    if not ok {
        t.fatal("Import(\"testdata/multi\") did not return MultiplePackageError.")
    }
    let want = &MultiplePackageError { dir: filepath::from_slash("testdata/multi"), packages: ["main", "test_package"], files: ["file.x", "file_appengine.x"] }
    if not reflect::deep_equal(mpe, want) {
        t.errorf("err = %#v; want %#v", mpe, want)
    }
    {
        let want_name = "main"
        if pkg.name != want_name {
            t.errorf("pkg.Name = %q; want %q", pkg.name, want_name)
        }
    }
    {
        let want_go_files = ["file.x", "file_appengine.x"]
        if not slices::equal(pkg.go_files, want_go_files) {
            t.errorf("pkg.GoFiles = %q; want %q", pkg.go_files, want_go_files)
        }
    }
    {
        let want_invalid_files = ["file_appengine.x"]
        if not slices::equal(pkg.invalid_go_files, want_invalid_files) {
            t.errorf("pkg.InvalidGoFiles = %q; want %q", pkg.invalid_go_files, want_invalid_files)
        }
    }
}

export function test_local_directory(mutable t: &testing::T) {
    if runtime::GOOS == "ios" {
        t.skipf("skipping on %s/%s, no valid GOROOT", runtime::GOOS, runtime::GOARCH)
    }
    let (cwd, mutable err) = os::getwd()
    if err != nil {
        t.fatal(err)
    }
    let (p, _re_1_1) = import_dir(cwd, 0)
    err = _re_1_1
    if err != nil {
        t.fatal(err)
    }
    if p.import_path != "x/build" {
        t.fatalf("ImportPath=%q, want %q", p.import_path, "x/build")
    }
}

let should_build_tests: [struct { name: string, content: string, tags: {string: boolean}, binary_only: boolean, should_build: boolean, err: Error }] = [struct { name: string, content: string, tags: {string: boolean}, binary_only: boolean, should_build: boolean, err: Error } {
    name: "Yes",
    content: "// +build yes\n\n" + "package main\n",
    tags: { "yes": true },
    should_build: true,
}, struct { name: string, content: string, tags: {string: boolean}, binary_only: boolean, should_build: boolean, err: Error } {
    name: "Yes2",
    content: "//go:build yes\n" + "package main\n",
    tags: { "yes": true },
    should_build: true,
}, struct { name: string, content: string, tags: {string: boolean}, binary_only: boolean, should_build: boolean, err: Error } {
    name: "Or",
    content: "// +build no yes\n\n" + "package main\n",
    tags: { "yes": true, "no": true },
    should_build: true,
}, struct { name: string, content: string, tags: {string: boolean}, binary_only: boolean, should_build: boolean, err: Error } {
    name: "Or2",
    content: "//go:build no || yes\n" + "package main\n",
    tags: { "yes": true, "no": true },
    should_build: true,
}, struct { name: string, content: string, tags: {string: boolean}, binary_only: boolean, should_build: boolean, err: Error } {
    name: "And",
    content: "// +build no,yes\n\n" + "package main\n",
    tags: { "yes": true, "no": true },
    should_build: false,
}, struct { name: string, content: string, tags: {string: boolean}, binary_only: boolean, should_build: boolean, err: Error } {
    name: "And2",
    content: "//go:build no && yes\n" + "package main\n",
    tags: { "yes": true, "no": true },
    should_build: false,
}, struct { name: string, content: string, tags: {string: boolean}, binary_only: boolean, should_build: boolean, err: Error } {
    name: "Cx",
    content: "// +build cx\n\n" + "// Copyright The Go Authors.\n\n" + "// This package implements parsing of tags like\n" + "// +build tag1\n" + "package build",
    tags: { "cx": true },
    should_build: false,
}, struct { name: string, content: string, tags: {string: boolean}, binary_only: boolean, should_build: boolean, err: Error } {
    name: "Cx2",
    content: "//go:build cx\n" + "// Copyright The Go Authors.\n\n" + "// This package implements parsing of tags like\n" + "// +build tag1\n" + "package build",
    tags: { "cx": true },
    should_build: false,
}, struct { name: string, content: string, tags: {string: boolean}, binary_only: boolean, should_build: boolean, err: Error } {
    name: "AfterPackage",
    content: "// Copyright The Go Authors.\n\n" + "package build\n\n" + "// shouldBuild checks tags given by lines of the form\n" + "// +build tag\n" + "//go:build tag\n" + "func shouldBuild(content []byte)\n",
    tags: ({string: boolean})::new(),
    should_build: true,
}, struct { name: string, content: string, tags: {string: boolean}, binary_only: boolean, should_build: boolean, err: Error } {
    name: "TooClose",
    content: "// +build yes\n" + "package main\n",
    tags: ({string: boolean})::new(),
    should_build: true,
}, struct { name: string, content: string, tags: {string: boolean}, binary_only: boolean, should_build: boolean, err: Error } {
    name: "TooClose2",
    content: "//go:build yes\n" + "package main\n",
    tags: { "yes": true },
    should_build: true,
}, struct { name: string, content: string, tags: {string: boolean}, binary_only: boolean, should_build: boolean, err: Error } {
    name: "TooCloseNo",
    content: "// +build no\n" + "package main\n",
    tags: ({string: boolean})::new(),
    should_build: true,
}, struct { name: string, content: string, tags: {string: boolean}, binary_only: boolean, should_build: boolean, err: Error } {
    name: "TooCloseNo2",
    content: "//go:build no\n" + "package main\n",
    tags: { "no": true },
    should_build: false,
}, struct { name: string, content: string, tags: {string: boolean}, binary_only: boolean, should_build: boolean, err: Error } {
    name: "BinaryOnly",
    content: "//go:binary-only-package\n" + "// +build yes\n" + "package main\n",
    tags: ({string: boolean})::new(),
    binary_only: true,
    should_build: true,
}, struct { name: string, content: string, tags: {string: boolean}, binary_only: boolean, should_build: boolean, err: Error } {
    name: "BinaryOnly2",
    content: "//go:binary-only-package\n" + "//go:build no\n" + "package main\n",
    tags: { "no": true },
    binary_only: true,
    should_build: false,
}, struct { name: string, content: string, tags: {string: boolean}, binary_only: boolean, should_build: boolean, err: Error } {
    name: "ValidGoBuild",
    content: "// +build yes\n\n" + "//go:build no\n" + "package main\n",
    tags: { "no": true },
    should_build: false,
}, struct { name: string, content: string, tags: {string: boolean}, binary_only: boolean, should_build: boolean, err: Error } {
    name: "MissingBuild2",
    content: "/* */\n" + "// +build yes\n\n" + "//go:build no\n" + "package main\n",
    tags: { "no": true },
    should_build: false,
}, struct { name: string, content: string, tags: {string: boolean}, binary_only: boolean, should_build: boolean, err: Error } {
    name: "Comment1",
    content: "/*\n" + "//go:build no\n" + "*/\n\n" + "package main\n",
    tags: ({string: boolean})::new(),
    should_build: true,
}, struct { name: string, content: string, tags: {string: boolean}, binary_only: boolean, should_build: boolean, err: Error } {
    name: "Comment2",
    content: "/*\n" + "text\n" + "*/\n\n" + "//go:build no\n" + "package main\n",
    tags: { "no": true },
    should_build: false,
}, struct { name: string, content: string, tags: {string: boolean}, binary_only: boolean, should_build: boolean, err: Error } {
    name: "Comment3",
    content: "/*/*/ /* hi *//* \n" + "text\n" + "*/\n\n" + "//go:build no\n" + "package main\n",
    tags: { "no": true },
    should_build: false,
}, struct { name: string, content: string, tags: {string: boolean}, binary_only: boolean, should_build: boolean, err: Error } {
    name: "Comment4",
    content: "/**///go:build no\n" + "package main\n",
    tags: ({string: boolean})::new(),
    should_build: true,
}, struct { name: string, content: string, tags: {string: boolean}, binary_only: boolean, should_build: boolean, err: Error } {
    name: "Comment5",
    content: "/**/\n" + "//go:build no\n" + "package main\n",
    tags: { "no": true },
    should_build: false,
}]

export function test_should_build(mutable t: &testing::T) {
    for tt in should_build_tests {
        t.run(tt.name, function(mutable t: &testing::T) {
            let mutable ctx = &Context { build_tags: ["yes"] }
            let tags = ({string: boolean})::new()
            let (should_build, binary_only, err) = ctx.should_build(tt.content as [byte], tags)
            if should_build != tt.should_build or binary_only != tt.binary_only or not maps::equal(tags, tt.tags) or err != tt.err {
                t.errorf("mismatch:\n" + "have shouldBuild=%v, binaryOnly=%v, tags=%v, err=%v\n" + "want shouldBuild=%v, binaryOnly=%v, tags=%v, err=%v", should_build, binary_only, tags, err, tt.should_build, tt.binary_only, tt.tags, tt.err)
            }
        })
    }
}

export function test_good_os_arch_file(mutable t: &testing::T) {
    let mutable ctx = &Context { build_tags: ["linux"], goos: "darwin" }
    let m = ({string: boolean})::new()
    let want: {string: boolean} = { "linux": true }
    if not ctx.good_os_arch_file("hello_linux.go", m) {
        t.errorf("goodOSArchFile(hello_linux.go) = false, want true")
    }
    if not maps::equal(m, want) {
        t.errorf("goodOSArchFile(hello_linux.go) tags = %v, want %v", m, want)
    }
}

struct ReadNopCloser {
    export reader: io::Reader,
}

export function (self_recv: ReadNopCloser).read(p: [byte]) -> (integer, Error) {
    return self_recv.reader.read(p)
}

export function (r: ReadNopCloser).close() -> Error {
    return nil
}

let ctxt_p9 = Context { goarch: "arm", goos: "plan9" }

let ctxt_android = Context { goarch: "arm", goos: "android" }

let match_file_tests: [struct { ctxt: Context, name: string, data: string, match: boolean }] = [struct { ctxt: Context, name: string, data: string, match: boolean } {
    ctxt: ctxt_p9,
    name: "foo_arm.go",
    data: "",
    match: true,
}, struct { ctxt: Context, name: string, data: string, match: boolean } {
    ctxt: ctxt_p9,
    name: "foo1_arm.go",
    data: "// +build linux\n\npackage main\n",
    match: false,
}, struct { ctxt: Context, name: string, data: string, match: boolean } {
    ctxt: ctxt_p9,
    name: "foo_darwin.go",
    data: "",
    match: false,
}, struct { ctxt: Context, name: string, data: string, match: boolean } {
    ctxt: ctxt_p9,
    name: "foo.go",
    data: "",
    match: true,
}, struct { ctxt: Context, name: string, data: string, match: boolean } {
    ctxt: ctxt_p9,
    name: "foo1.go",
    data: "// +build linux\n\npackage main\n",
    match: false,
}, struct { ctxt: Context, name: string, data: string, match: boolean } {
    ctxt: ctxt_p9,
    name: "foo.badsuffix",
    data: "",
    match: false,
}, struct { ctxt: Context, name: string, data: string, match: boolean } {
    ctxt: ctxt_android,
    name: "foo_linux.go",
    data: "",
    match: true,
}, struct { ctxt: Context, name: string, data: string, match: boolean } {
    ctxt: ctxt_android,
    name: "foo_android.go",
    data: "",
    match: true,
}, struct { ctxt: Context, name: string, data: string, match: boolean } {
    ctxt: ctxt_android,
    name: "foo_plan9.go",
    data: "",
    match: false,
}, struct { ctxt: Context, name: string, data: string, match: boolean } {
    ctxt: ctxt_android,
    name: "android.go",
    data: "",
    match: true,
}, struct { ctxt: Context, name: string, data: string, match: boolean } {
    ctxt: ctxt_android,
    name: "plan9.go",
    data: "",
    match: true,
}, struct { ctxt: Context, name: string, data: string, match: boolean } {
    ctxt: ctxt_android,
    name: "plan9_test.go",
    data: "",
    match: true,
}, struct { ctxt: Context, name: string, data: string, match: boolean } {
    ctxt: ctxt_android,
    name: "arm.s",
    data: "",
    match: true,
}, struct { ctxt: Context, name: string, data: string, match: boolean } {
    ctxt: ctxt_android,
    name: "amd64.s",
    data: "",
    match: true,
}]

export function test_match_file(mutable t: &testing::T) {
    for tt in match_file_tests {
        let mutable ctxt = tt.ctxt
        ctxt.open_file = function(path: string) -> (io::ReadCloser, Error) {
            if path != "x+" + tt.name {
                t.fatalf("OpenFile asked for %q, expected %q", path, "x+" + tt.name)
            }
            return (&ReadNopCloser { reader: strings::new_reader(tt.data) }, nil)
        }
        ctxt.join_path = function(elem: [string]...) -> string {
            return strings::join(elem, "+")
        }
        let (match, err) = ctxt.match_file("x", tt.name)
        if match != tt.match or err != nil {
            t.fatalf("MatchFile(%q) = %v, %v, want %v, nil", tt.name, match, err, tt.match)
        }
    }
}

export function test_import_cmd(mutable t: &testing::T) {
    if runtime::GOOS == "ios" {
        t.skipf("skipping on %s/%s, no valid GOROOT", runtime::GOOS, runtime::GOARCH)
    }
    let (p, err) = import_item("cmd/internal/objfile", "", 0)
    if err != nil {
        t.fatal(err)
    }
    if not strings::has_suffix(filepath::to_slash(p.dir), "src/cmd/internal/objfile") {
        t.fatalf("Import cmd/internal/objfile returned Dir=%q, want %q", filepath::to_slash(p.dir), ".../src/cmd/internal/objfile")
    }
}

let expand_src_dir_path = filepath::join((filepath::SEPARATOR as string) + "projects", "src", "add")

let expand_src_dir_tests: [struct { input: string, expected: string }] = [
    struct { input: string, expected: string } { input: "-L ${SRCDIR}/libs -ladd", expected: "-L /projects/src/add/libs -ladd" },
    struct { input: string, expected: string } { input: "${SRCDIR}/add_linux_386.a -pthread -lstdc++", expected: "/projects/src/add/add_linux_386.a -pthread -lstdc++" },
    struct { input: string, expected: string } { input: "Nothing to expand here!", expected: "Nothing to expand here!" },
    struct { input: string, expected: string } { input: "$", expected: "$" },
    struct { input: string, expected: string } { input: "$$", expected: "$$" },
    struct { input: string, expected: string } { input: "${", expected: "${" },
    struct { input: string, expected: string } { input: "$}", expected: "$}" },
    struct { input: string, expected: string } { input: "$FOO ${BAR}", expected: "$FOO ${BAR}" },
    struct { input: string, expected: string } { input: "Find me the $SRCDIRECTORY.", expected: "Find me the $SRCDIRECTORY." },
    struct { input: string, expected: string } { input: "$SRCDIR is missing braces", expected: "$SRCDIR is missing braces" }
]

export function test_expand_src_dir(mutable t: &testing::T) {
    for test in expand_src_dir_tests {
        let (output, _) = expand_src_dir(test.input, expand_src_dir_path)
        if output != test.expected {
            t.errorf("%q expands to %q with SRCDIR=%q when %q is expected", test.input, output, expand_src_dir_path, test.expected)
        } else {
            t.logf("%q expands to %q with SRCDIR=%q", test.input, output, expand_src_dir_path)
        }
    }
}

export function test_shell_safety(mutable t: &testing::T) {
    let tests: [struct { input: string, srcdir: string, expected: string, result: boolean }] = [struct { input: string, srcdir: string, expected: string, result: boolean } {
        input: "-I${SRCDIR}/../include",
        srcdir: "/projects/src/issue 11868",
        expected: "-I/projects/src/issue 11868/../include",
        result: true,
    }, struct { input: string, srcdir: string, expected: string, result: boolean } {
        input: "-I${SRCDIR}",
        srcdir: "~wtf$@%^",
        expected: "-I~wtf$@%^",
        result: true,
    }, struct { input: string, srcdir: string, expected: string, result: boolean } {
        input: "-X${SRCDIR}/1,${SRCDIR}/2",
        srcdir: "/projects/src/issue 11868",
        expected: "-X/projects/src/issue 11868/1,/projects/src/issue 11868/2",
        result: true,
    }, struct { input: string, srcdir: string, expected: string, result: boolean } {
        input: "-I/tmp -I/tmp",
        srcdir: "/tmp2",
        expected: "-I/tmp -I/tmp",
        result: true,
    }, struct { input: string, srcdir: string, expected: string, result: boolean } {
        input: "-I/tmp",
        srcdir: "/tmp/[0]",
        expected: "-I/tmp",
        result: true,
    }, struct { input: string, srcdir: string, expected: string, result: boolean } {
        input: "-I${SRCDIR}/dir",
        srcdir: "/tmp/[0]",
        expected: "-I/tmp/[0]/dir",
        result: false,
    }, struct { input: string, srcdir: string, expected: string, result: boolean } {
        input: "-I${SRCDIR}/dir",
        srcdir: "/tmp/go go",
        expected: "-I/tmp/go go/dir",
        result: true,
    }, struct { input: string, srcdir: string, expected: string, result: boolean } {
        input: "-I${SRCDIR}/dir dir",
        srcdir: "/tmp/go",
        expected: "-I/tmp/go/dir dir",
        result: true,
    }]
    for test in tests {
        let (output, ok) = expand_src_dir(test.input, test.srcdir)
        if ok != test.result {
            t.errorf("Expected %t while %q expands to %q with SRCDIR=%q; got %t", test.result, test.input, output, test.srcdir, ok)
        }
        if output != test.expected {
            t.errorf("Expected %q while %q expands with SRCDIR=%q; got %q", test.expected, test.input, test.srcdir, output)
        }
    }
}

// Want to get a "cannot find package" error when directory for package does not exist.
// There should be valid partial information in the returned non-nil *Package.
export function test_import_dir_not_exist(mutable t: &testing::T) {
    testenv::must_have_go_build(t)
    let mutable ctxt = default
    let empty_dir = t.temp_dir()
    ctxt.gopath = empty_dir
    ctxt.dir = empty_dir
    let tests: [struct { label: string, path: string, src_dir: string, mode: ImportMode }] = [struct { label: string, path: string, src_dir: string, mode: ImportMode } {
        label: "Import(full, 0)",
        path: "x/build/doesnotexist",
        src_dir: "",
        mode: 0,
    }, struct { label: string, path: string, src_dir: string, mode: ImportMode } {
        label: "Import(local, 0)",
        path: "./doesnotexist",
        src_dir: filepath::join(ctxt.goroot, "src/x/build"),
        mode: 0,
    }, struct { label: string, path: string, src_dir: string, mode: ImportMode } {
        label: "Import(full, FindOnly)",
        path: "x/build/doesnotexist",
        src_dir: "",
        mode: FIND_ONLY,
    }, struct { label: string, path: string, src_dir: string, mode: ImportMode } {
        label: "Import(local, FindOnly)",
        path: "./doesnotexist",
        src_dir: filepath::join(ctxt.goroot, "src/x/build"),
        mode: FIND_ONLY,
    }]
    defer os::setenv("GO111MODULE", os::getenv("GO111MODULE"))
    for go111_module in (([string]) { "off", "on" }) {
        t.run("GO111MODULE=" + go111_module, function(mutable t: &testing::T) {
            os::setenv("GO111MODULE", go111_module)
            for test in tests {
                let (p, err) = ctxt.import(test.path, test.src_dir, test.mode)
                let mutable err_ok = err != nil and strings::has_prefix(err.error(), "cannot find package")
                let mutable want_err = "\"cannot find package\" error"
                if test.src_dir == "" {
                    if err != nil and strings::contains(err.error(), "is not in std") {
                        err_ok = true
                    }
                    want_err = "\"cannot find package\" or \"is not in std\" error"
                }
                if not err_ok {
                    t.errorf("%s got error: %q, want %s", test.label, err, want_err)
                }
                if p == nil {
                    t.fatalf("%s got nil p, want non-nil *Package", test.label)
                }
                if p.import_path != "x/build/doesnotexist" {
                    t.errorf("%s got p.ImportPath: %q, want \"x/build/doesnotexist\"", test.label, p.import_path)
                }
            }
        })
    }
}

export function test_import_vendor(mutable t: &testing::T) {
    testenv::must_have_source(t)
    t.setenv("GO111MODULE", "off")
    let mutable ctxt = default
    let (wd, mutable err) = os::getwd()
    if err != nil {
        t.fatal(err)
    }
    ctxt.gopath = filepath::join(wd, "testdata/withvendor")
    let (p, _re_2_1) = ctxt.import("c/d", filepath::join(ctxt.gopath, "src/a/b"), 0)
    err = _re_2_1
    if err != nil {
        t.fatalf("cannot find vendored c/d from testdata src/a/b directory: %v", err)
    }
    let want = "a/vendor/c/d"
    if p.import_path != want {
        t.fatalf("Import succeeded but found %q, want %q", p.import_path, want)
    }
}

export function benchmark_import_vendor(mutable b: &testing::B) {
    testenv::must_have_source(b)
    b.setenv("GO111MODULE", "off")
    let mutable ctxt = default
    let (wd, err) = os::getwd()
    if err != nil {
        b.fatal(err)
    }
    ctxt.gopath = filepath::join(wd, "testdata/withvendor")
    let dir = filepath::join(ctxt.gopath, "src/a/b")
    b.reset_timer()
    {
        let mutable i = 0
        while i < b.n {
            let (_, err) = ctxt.import("c/d", dir, 0)
            if err != nil {
                b.fatalf("cannot find vendored c/d from testdata src/a/b directory: %v", err)
            }
            i += 1
        }
    }
}

export function test_import_vendor_failure(mutable t: &testing::T) {
    testenv::must_have_source(t)
    t.setenv("GO111MODULE", "off")
    let mutable ctxt = default
    let (wd, mutable err) = os::getwd()
    if err != nil {
        t.fatal(err)
    }
    ctxt.gopath = filepath::join(wd, "testdata/withvendor")
    let (p, _re_3_1) = ctxt.import("x.com/y/z", filepath::join(ctxt.gopath, "src/a/b"), 0)
    err = _re_3_1
    if err == nil {
        t.fatalf("found made-up package x.com/y/z in %s", p.dir)
    }
    let e = err.error()
    if not strings::contains(e, " (vendor tree)") {
        t.fatalf("error on failed import does not mention GOROOT/src/vendor directory:\n%s", e)
    }
}

export function test_import_vendor_parent_failure(mutable t: &testing::T) {
    testenv::must_have_source(t)
    t.setenv("GO111MODULE", "off")
    let mutable ctxt = default
    let (wd, mutable err) = os::getwd()
    if err != nil {
        t.fatal(err)
    }
    ctxt.gopath = filepath::join(wd, "testdata/withvendor")
    let (p, _re_4_1) = ctxt.import("c", filepath::join(ctxt.gopath, "src/a/b"), 0)
    err = _re_4_1
    if err == nil {
        t.fatalf("found empty parent in %s", p.dir)
    }
    if p != nil and p.dir != "" {
        t.fatalf("decided to use %s", p.dir)
    }
    let e = err.error()
    if not strings::contains(e, " (vendor tree)") {
        t.fatalf("error on failed import does not mention GOROOT/src/vendor directory:\n%s", e)
    }
}

// Check that a package is loaded in module mode if GO111MODULE=on, even when
// no go.mod file is present. It should fail to resolve packages outside std.
// Verifies golang.org/issue/34669.
export function test_import_package_outside_module(mutable t: &testing::T) {
    testenv::must_have_go_build(t)
    t.setenv("GOPROXY", "off")
    let gopath = t.temp_dir()
    {
        let err = os::mkdir_all(filepath::join(gopath, "src/example.com/p"), 0o777)
        if err != nil {
            t.fatal(err)
        }
    }
    {
        let err = os::write_file(filepath::join(gopath, "src/example.com/p/p.go"), "package p" as [byte], 0o666)
        if err != nil {
            t.fatal(err)
        }
    }
    t.setenv("GO111MODULE", "on")
    t.setenv("GOPATH", gopath)
    let mutable ctxt = default
    ctxt.gopath = gopath
    ctxt.dir = filepath::join(gopath, "src/example.com/p")
    let want = "go.mod file not found in current directory or any parent directory"
    {
        let (_, err) = ctxt.import("example.com/p", gopath, FIND_ONLY)
        if err == nil {
            t.fatal("importing package when no go.mod is present succeeded unexpectedly")
        } else {
            {
                let err_str = err.error()
                if not strings::contains(err_str, want) {
                    t.fatalf("error when importing package when no go.mod is present: got %q; want %q", err_str, want)
                } else {
                    t.logf("ctxt.Import(\"example.com/p\", _, FindOnly): %v", err)
                }
            }
        }
    }
}

// test_issue23594 prevents go/build from regressing and populating Package.Doc
// from comments in test files.
export function test_issue23594(mutable t: &testing::T) {
    let (p, err) = import_dir("testdata/doc", 0)
    if err != nil {
        t.fatalf("could not import testdata: %v", err)
    }
    if p.doc != "Correct" {
        t.fatalf("incorrectly set .Doc to %q", p.doc)
    }
}

// test_issue56509 tests that go/build does not add non-go files to InvalidGoFiles
// when they have unparsable comments.
export function test_issue56509(mutable t: &testing::T) {
    let (p, err) = import_dir("testdata/bads", 0)
    if err == nil {
        t.fatalf("could not import testdata/bads: %v", err)
    }
    if p.invalid_go_files.length() != 0 {
        t.fatalf("incorrectly added non-go file to InvalidGoFiles")
    }
}

// test_missing_import_error_repetition checks that when an unknown package is
// imported, the package path is only shown once in the error.
// Verifies golang.org/issue/34752.
export function test_missing_import_error_repetition(mutable t: &testing::T) {
    testenv::must_have_go_build(t)
    let tmp = t.temp_dir()
    {
        let err = os::write_file(filepath::join(tmp, "go.mod"), "module m" as [byte], 0o666)
        if err != nil {
            t.fatal(err)
        }
    }
    t.setenv("GO111MODULE", "on")
    t.setenv("GOPROXY", "off")
    t.setenv("GONOPROXY", "none")
    let mutable ctxt = default
    ctxt.dir = tmp
    let pkg_path = "example.com/hello"
    let (_, err) = ctxt.import(pkg_path, tmp, FIND_ONLY)
    if err == nil {
        t.fatal("unexpected success")
    }
    let mutable err_str = strings::replace_all(err.error(), "://" + pkg_path + "?go-get=1", "://...?go-get=1")
    (err_str, _, _) = strings::cut(err_str, ";")
    {
        let n = strings::count(err_str, pkg_path)
        if n != 1 {
            t.fatalf("package path %q appears in error %d times; should appear once\nerror: %v", pkg_path, n, err)
        }
    }
}

// test_cx_imports_ignored checks that imports in cx files are not included
// in the imports list when cx is disabled.
// Verifies golang.org/issue/35946.
export function test_cx_imports_ignored(mutable t: &testing::T) {
    let mutable ctxt = default
    ctxt.cx_enabled = false
    let (p, err) = ctxt.import_dir("testdata/cx_disabled", 0)
    if err != nil {
        t.fatal(err)
    }
    for path in p.imports {
        if path == "should/be/ignored" {
            t.errorf("found import %q in ignored cx file", path)
        }
    }
}

// Issue #52053. Check that if there is a file x_GOOS_GOARCH.go that both
// GOOS and GOARCH show up in the Package.AllTags field. We test both the
// case where the file matches and where the file does not match.
// The latter case used to fail, incorrectly omitting GOOS.
export function test_all_tags(mutable t: &testing::T) {
    let mutable ctxt = default
    ctxt.goarch = "arm"
    ctxt.goos = "netbsd"
    let (mutable p, mutable err) = ctxt.import_dir("testdata/alltags", 0)
    if err != nil {
        t.fatal(err)
    }
    let want = ["arm", "netbsd"]
    if not slices::equal(p.all_tags, want) {
        t.errorf("AllTags = %v, want %v", p.all_tags, want)
    }
    let mutable want_files = ["alltags.x", "x_netbsd_arm.x"]
    if not slices::equal(p.go_files, want_files) {
        t.errorf("GoFiles = %v, want %v", p.go_files, want_files)
    }
    ctxt.goarch = "amd64"
    ctxt.goos = "linux"
    (p, err) = ctxt.import_dir("testdata/alltags", 0)
    if err != nil {
        t.fatal(err)
    }
    if not slices::equal(p.all_tags, want) {
        t.errorf("AllTags = %v, want %v", p.all_tags, want)
    }
    want_files = ["alltags.x"]
    if not slices::equal(p.go_files, want_files) {
        t.errorf("GoFiles = %v, want %v", p.go_files, want_files)
    }
}

export function test_all_tags_non_source_file(mutable t: &testing::T) {
    let (p, err) = default.import_dir("testdata/non_source_tags", 0)
    if err != nil {
        t.fatal(err)
    }
    if p.all_tags.length() > 0 {
        t.errorf("AllTags = %v, want empty", p.all_tags)
    }
}

export function test_directives(mutable t: &testing::T) {
    let (p, err) = import_dir("testdata/directives", 0)
    if err != nil {
        t.fatalf("could not import testdata: %v", err)
    }
    let check = function(name: string, list: [Directive], mutable want: string) {
        if runtime::GOOS == "windows" {
            want = strings::replace_all(want, "testdata/directives/", "testdata\\\\directives\\\\")
        }
        t.helper()
        let s = fmt::sprintf("%q", list)
        if s != want {
            t.errorf("%s = %s, want %s", name, s, want)
        }
    }
    check("Directives", p.directives, "[{\"//go:main1\" \"testdata/directives/a.x:1:1\"} {\"//go:plant\" \"testdata/directives/eve.x:1:1\"}]")
    check("TestDirectives", p.test_directives, "[{\"//go:test1\" \"testdata/directives/a_test.x:1:1\"} {\"//go:test2\" \"testdata/directives/b_test.x:1:1\"}]")
    check("XTestDirectives", p.x_test_directives, "[{\"//go:xtest1\" \"testdata/directives/c_test.x:1:1\"} {\"//go:xtest2\" \"testdata/directives/d_test.x:1:1\"} {\"//go:xtest3\" \"testdata/directives/d_test.x:2:1\"}]")
}

// test_context_import_go_with_use_all_files ensures that when Context.UseAllFiles is set,
// that the Go command is not invoked
export function test_context_import_go_with_use_all_files(mutable t: &testing::T) {
    let mutable ctxt = &Context { use_all_files: true }
    let p = &Package {}
    let got = ctxt.import_go(p, "some/package", ".", 0)
    if got != err_no_modules {
        t.fatalf("Error mismatch:\n\tGot:  %v\n\tWant: %v", got, err_no_modules)
    }
}
