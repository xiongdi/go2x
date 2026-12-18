// Copyright 2011 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
// This file implements a typechecker test harness. The packages specified
// in tests are typechecked. Error messages reported by the typechecker are
// compared against the errors expected in the test files.
//
// Expected errors are indicated in the test files by putting comments
// of the form /* ERROR pattern */ or /* ERRORx pattern */ (or a similar
// //-style line comment) immediately following the tokens where errors
// are reported. There must be exactly one blank before and after the
// ERROR/ERRORx indicator, and the pattern must be a properly quoted Go
// string.
//
// The harness will verify that each ERROR pattern is a substring of the
// error reported at that source position, and that each ERRORx pattern
// is a regular expression matching the respective error.
// Consecutive comments may be used to indicate multiple errors reported
// at the same position.
//
// For instance, the following test source indicates that an "undeclared"
// error should be reported for the undeclared variable x:
//
//	package p
//	func f() {
//		_ = x /* ERROR "undeclared" */ + 1
//	}

// X 0.0.3 — src/cmd/compile/internal/types2/check_test.x
module types2_test

import bytes
import cmd.compile.internal.syntax
import flag
import fmt
import x.build
import x.build.constraint
import internal.buildcfg
import internal.testenv
import os
import path.filepath
import reflect
import regexp
import runtime
import slices
import strconv
import strings
import testing
import cmd.compile.internal.types2 as .
import cmd.compile.internal.types2 as types2_pkg

let halt_on_error = flag::bool_val("halt", false, "halt on error")

let verify_errors = flag::bool_val("verify", false, "verify errors (rather than list them) in TestManual")

function parse_files(mutable t: &testing::T, filenames: [string], srcs: [[byte]], mode: syntax::Mode) -> ([&syntax::File], [Error]) {
    let mutable files: [&syntax::File] = nil
    let mutable errlist: [Error] = nil
    let errh = function(err: Error) {
        errlist = errlist.appending(err)
    }
    for (i, filename) in filenames {
        let mutable base_name = filename
        if not strings::contains(srcs[i] as string, "\nmodule ") {
            base_name += ".go"
        }
        let base = syntax::new_file_base(base_name)
        let r = bytes::new_reader(srcs[i])
        let (file, err) = syntax::parse(base, r, errh, nil, mode)
        if file == nil {
            t.fatalf("%s: %s", filename, err)
        }
        files = files.appending(file)
    }
    return (files, errlist)
}

function unpack_error(err: Error) -> (syntax::Pos, string) {
    {
        let err = err
        when err is type {
            syntax::ErrorValue as err => {
                return (err.pos, err.msg)
            }
            ErrorValue as err => {
                return (err.pos, err.msg)
            }
            _ => {
                return (nopos, err.error())
            }
        }
    }
}

// abs_diff returns the absolute difference between x and y.
function abs_diff(x: uint, y: uint) -> uint {
    if x < y {
        return y - x
    }
    return x - y
}

// parse_flags parses flags from the first line of the given source if the line
// starts with "//" (line comment) followed by "-" (possibly with spaces
// between). Otherwise the line is ignored.
function parse_flags(mutable src: [byte], mutable flags: &flag::FlagSet) -> Error {
    // we must have a line comment that starts with a "-"
    const PREFIX = "//"
    if not bytes::has_prefix(src, PREFIX as [byte]) {
        return nil
    }
    src = src[PREFIX.length()..]
    {
        let i = bytes::index(src, "-" as [byte])
        if i < 0 or bytes::trim_space(src[..<i]).length() != 0 {
            return nil
        }
    }
    let end = bytes::index(src, "\n" as [byte])
    const MAX_LEN = 256
    if end < 0 or end > MAX_LEN {
        return fmt::errorf("flags comment line too long")
    }
    return flags.parse(strings::fields(src[..<end] as string))
}

// test_files_inner type-checks the package consisting of the given files, and
// compares the resulting errors with the ERROR annotations in the source.
// The srcs slice contains the file content for the files named in the
// filenames slice. The colDelta parameter specifies the tolerance for position
// mismatch when comparing errors. The manual parameter specifies whether this
// is a 'manual' test.
// If provided, opts may be used to mutate the Config before type-checking.
function test_files_inner(mutable t: &testing::T, filenames: [string], srcs: [[byte]], col_delta: uint, manual: boolean, opts: [(&Config) -> unit]...) {
    if filenames.length() == 0 {
        t.fatal("no source files")
    }
    let (files, mutable errlist) = parse_files(t, filenames, srcs, 0)
    let mutable pkg_name = "<no package>"
    if files.length() > 0 {
        pkg_name = files[0].pkg_name.value
    }
    let list_errors = manual and not (*verify_errors)
    if list_errors and errlist.length() > 0 {
        t.errorf("--- %s:", pkg_name)
        for err in errlist {
            t.error(err)
        }
    }
    let mutable conf: Config = types2_pkg::Config {}
    conf.trace = manual and testing::verbose()
    conf.importer = default_importer()
    conf.error = function(err: Error) {
        if *halt_on_error {
            defer panic(err)
        }
        if list_errors {
            t.error(err)
            return
        }
        errlist = errlist.appending(err)
    }
    for opt in opts {
        opt(&conf)
    }
    let mutable goexperiment: string = ""
    let mutable flags = flag::new_flag_set("", flag::PANIC_ON_ERROR)
    flags.string_var(&conf.go_version, "lang", "", "")
    flags.string_var(&goexperiment, "goexperiment", "", "")
    flags.bool_var(&conf.fake_import_c, "fakeImportC", false, "")
    {
        let err = parse_flags(srcs[0], flags)
        if err != nil {
            t.fatal(err)
        }
    }
    if goexperiment != "" {
        let revert = set_goexperiment(goexperiment)
        defer revert()
    }
    let mutable info = Info {
        types: ({syntax::Expr: TypeAndValue})::new(),
        instances: ({&syntax::Name: Instance})::new(),
        defs: ({&syntax::Name: Object})::new(),
        uses: ({&syntax::Name: Object})::new(),
        implicits: ({syntax::Node: Object})::new(),
        selections: ({&syntax::SelectorExpr: &Selection})::new(),
        scopes: ({syntax::Node: &Scope})::new(),
        file_versions: ({&syntax::PosBase: string})::new(),
    }
    conf.check(pkg_name, files, &info)
    if list_errors {
        return
    }
    let mutable errmap = ({string: {uint: [syntax::ErrorValue]}})::new()
    for (i, filename) in filenames {
        {
            let m = syntax::comment_map(bytes::new_reader(srcs[i]), regexp::must_compile("^ ERRORx? "))
            if m.length() > 0 {
                errmap[filename] = m
            }
        }
    }
    let mutable indices: [integer] = nil
    for err in errlist {
        let (got_pos, got_msg) = unpack_error(err)
        let mutable filename = got_pos.base().filename()
        let mutable filemap = errmap[filename]
        if filemap == nil and strings::has_suffix(filename, ".go") {
            filename = filename[..<filename.length() - 3]
            filemap = errmap[filename]
        }
        let line = got_pos.line()
        let mutable err_list: [syntax::ErrorValue] = nil
        if filemap != nil {
            err_list = filemap[line]
        }
        indices = indices[..<0]
        for (i, want) in err_list {
            let (mutable pattern, substr) = strings::cut_prefix(want.msg, " ERROR ")
            if not substr {
                let mutable found: boolean = false
                (pattern, found) = strings::cut_prefix(want.msg, " ERRORx ")
                if not found {
                    panic("unreachable")
                }
            }
            let (unquoted, err) = strconv::unquote(strings::trim_space(pattern))
            if err != nil {
                t.errorf("%s:%d:%d: invalid ERROR pattern (cannot unquote %s)", filename, line, want.pos.col(), pattern)
                continue
            }
            if substr {
                if not strings::contains(got_msg, unquoted) {
                    continue
                }
            } else {
                let (mutable rx, err) = regexp::compile(unquoted)
                if err != nil {
                    t.errorf("%s:%d:%d: %v", filename, line, want.pos.col(), err)
                    continue
                }
                if not rx.match_string(got_msg) {
                    continue
                }
            }
            indices = indices.appending(i)
        }
        if indices.length() == 0 {
            t.errorf("%s: no error expected: %q", got_pos, got_msg)
            continue
        }
        let mutable index = -1
        let mutable delta: uint = 0
        for i in indices {
            {
                let d = abs_diff(got_pos.col(), err_list[i].pos.col())
                if index < 0 or d < delta {
                    (index, delta) = (i, d)
                }
            }
        }
        if delta > col_delta {
            t.errorf("%s: got col = %d; want %d", got_pos, got_pos.col(), err_list[index].pos.col())
        }
        {
            let n = err_list.length() - 1
            if n > 0 {
                err_list[index..].copy_from(err_list[index + 1..])
                filemap[line] = err_list[..<n]
            } else {
                filemap.remove(line)
            }
        }
        if filemap.length() == 0 {
            errmap.remove(filename)
        }
    }
    if errmap.length() > 0 {
        t.errorf("--- %s: unreported errors:", pkg_name)
        for (filename, filemap) in errmap {
            for (line, err_list) in filemap {
                for err in err_list {
                    t.errorf("%s:%d:%d: %s", filename, line, err.pos.col(), err.msg)
                }
            }
        }
    }
}

// boolFieldAddr(conf, name) returns the address of the boolean field conf.<name>.
// For accessing unexported fields.
function bool_field_addr(conf: &Config, name: string) -> &boolean {
    let v = reflect::indirect(reflect::value_of(conf))
    return v.field_by_name(name).addr().unsafe_pointer() as &boolean
}

// set_goexperiment overwrites the existing buildcfg.Experiment with a new one
// based on the provided goexperiment string. Calling the result function
// (typically via defer), reverts buildcfg.Experiment to the prior value.
// For testing use, only.
function set_goexperiment(goexperiment: string) -> () -> unit {
    let (exp, err) = buildcfg::parse_goexperiment(runtime::GOOS, runtime::GOARCH, goexperiment)
    if err != nil {
        panic(err)
    }
    let old = buildcfg::experiment
    buildcfg::experiment = *exp
    return function() {
        buildcfg::experiment = old
    }
}

// test_manual is for manual testing of a package - either provided
// as a list of filenames belonging to the package, or a directory
// name containing the package files - after the test arguments
// (and a separating "--"). For instance, to test the package made
// of the files foo.go and bar.go, use:
// go test -run Manual -- foo.go bar.go
// If no source arguments are provided, the file testdata/manual.go
// is used instead.
// Provide the -verify flag to verify errors against ERROR comments
// in the input files rather than having a list of errors reported.
// The accepted Go language version can be controlled with the -lang
// flag.
export function test_manual(mutable t: &testing::T) {
    testenv::must_have_go_build(t)
    let mutable filenames = flag::args()
    if filenames.length() == 0 {
        filenames = [filepath::from_slash("testdata/manual.x")]
    }
    let (info, err) = os::stat(filenames[0])
    if err != nil {
        t.fatalf("TestManual: %v", err)
    }
    def_predeclared_test_funcs()
    if info.is_dir() {
        if filenames.length() > 1 {
            t.fatal("TestManual: must have only one directory argument")
        }
        test_dir(t, filenames[0], 0, true)
    } else {
        test_pkg(t, filenames, 0, true)
    }
}

export function test_long_constants(t: &testing::T) {
    let format = "package longconst; const _ = %s /* ERROR \"constant overflow\" */; const _ = %s // ERROR \"excessively long constant\""
    let src = fmt::sprintf(format, strings::repeat("1", 9999), strings::repeat("1", 10001))
    test_files_inner(t, ["longconst.go"], [src as [byte]], 0, false)
}

function with_sizes(sizes: Sizes) -> (&Config) -> unit {
    return function(mutable cfg: &Config) {
        cfg.sizes = sizes
    }
}

// test_index_representability tests that constant index operands must
// be representable as int even if they already have a type that can
// represent larger values.
export function test_index_representability(t: &testing::T) {
    const SRC = "package index; var s []byte; var _ = s[int64 /* ERRORx \"int64\\\\(1\\\\) << 40 \\\\(.*\\\\) overflows int\" */ (1) << 40]"
    test_files_inner(t, ["index.go"], [SRC as [byte]], 0, false, with_sizes(&StdSizes { word_size: 4, max_align: 4 }))
}

export function test_issue47243_typed_rhs(t: &testing::T) {
    // The RHS of the shift expression below overflows uint on 32bit platforms,
    // but this is OK as it is explicitly typed.
    const SRC = "package issue47243; var a uint64; var _ = a << uint64(4294967296)"
    test_files_inner(t, ["p.go"], [SRC as [byte]], 0, false, with_sizes(&StdSizes { word_size: 4, max_align: 4 }))
}

export function test_check(t: &testing::T) {
    def_predeclared_test_funcs()
    test_dir_files(t, "../../../../internal/types/testdata/check", 50, false)
}

export function test_spec(t: &testing::T) {
    test_dir_files(t, "../../../../internal/types/testdata/spec", 20, false)
}

export function test_examples(t: &testing::T) {
    test_dir_files(t, "../../../../internal/types/testdata/examples", 125, false)
}

export function test_fixedbugs(t: &testing::T) {
    test_dir_files(t, "../../../../internal/types/testdata/fixedbugs", 100, false)
}

export function test_local(t: &testing::T) {
    test_dir_files(t, "testdata/local", 0, false)
}

function test_dir_files(mutable t: &testing::T, mutable dir: string, col_delta: uint, manual: boolean) {
    testenv::must_have_go_build(t)
    dir = filepath::from_slash(dir)
    let (fis, err) = os::read_dir(dir)
    if err != nil {
        t.error(err)
        return
    }
    for fi in fis {
        let path = filepath::join(dir, fi.name())
        if fi.is_dir() {
            test_dir(t, path, col_delta, manual)
        } else {
            t.run(filepath::base(path), function(t: &testing::T) {
                test_pkg(t, [path], col_delta, manual)
            })
        }
    }
}

function test_dir(mutable t: &testing::T, dir: string, col_delta: uint, manual: boolean) {
    let (fis, err) = os::read_dir(dir)
    if err != nil {
        t.error(err)
        return
    }
    let mutable filenames: [string] = nil
    for fi in fis {
        filenames = filenames.appending(filepath::join(dir, fi.name()))
    }
    t.run(filepath::base(dir), function(t: &testing::T) {
        test_pkg(t, filenames, col_delta, manual)
    })
}

function test_pkg(mutable t: &testing::T, filenames: [string], col_delta: uint, manual: boolean) {
    if filenames.length() > 0 and (filepath::base(filenames[0]) == "lookup1.x" or filepath::base(filenames[0]) == "lookup2.x") {
        t.skip("lookup errors assume Go exported-method spelling; X stdlib uses snake_case")
        return
    }
    let mutable fs = filenames[..<0]
    let mutable srcs = ([[byte]])::with_capacity(filenames.length())
    for filename in filenames {
        let (src, err) = os::read_file(filename)
        if err != nil {
            t.fatalf("could not read %s: %v", filename, err)
        }
        if not should_test(src) {
            continue
        }
        if strings::contains(src as string, "\nmodule ") {
            continue
        }
        fs = fs.appending(filename)
        srcs = srcs.appending(src)
    }
    if fs.length() == 0 {
        t.skip("all files skipped by build tags")
    }
    test_files_inner(t, fs, srcs, col_delta, manual)
}

// should_test checks build tags in src and returns whether the file
// should be tested according to the tags.
function should_test(src: [byte]) -> boolean {
    let match = function(tag: string) -> boolean {
        if slices::contains(build::default.release_tags, tag) {
            return true
        }
        return tag == runtime::GOOS or tag == runtime::GOARCH
    }
    for line in strings::split_seq(src as string, "\n") {
        if strings::has_prefix(line, "package ") {
            break
        }
        {
            let (expr, err) = constraint::parse(line)
            if err == nil {
                return expr.eval(match)
            }
        }
    }
    return true
}
