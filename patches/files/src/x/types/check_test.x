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

// X 0.0.3 — src/x/types/check_test.x
module types_test

import bytes
import flag
import fmt
import x.ast
import x.build
import x.build.constraint
import x.parser
import x.scanner
import x.token
import internal.buildcfg
import internal.testenv
import internal.types.errors
import os
import path.filepath
import reflect
import regexp
import runtime
import slices
import strconv
import strings
import testing
import x.types as .
import x.types as types_pkg

let halt_on_error = flag::bool_val("halt", false, "halt on error")

let verify_errors = flag::bool_val("verify", false, "verify errors (rather than list them) in TestManual")

let mutable fset = token::new_file_set()

function parse_files(mutable t: &testing::T, filenames: [string], srcs: [[byte]], mode: parser::Mode) -> ([&ast::File], [Error]) {
    let mutable files: [&ast::File] = nil
    let mutable errlist: [Error] = nil
    for (i, filename) in filenames {
        let (file, err) = parser::parse_file(fset, filename, srcs[i], mode)
        if file == nil {
            t.fatalf("%s: %s", filename, err)
        }
        files = files.appending(file)
        if err != nil {
            {
                let (list, _) = try_as<scanner::ErrorList>(err)
                if list.length() > 0 {
                    for err in list {
                        errlist = errlist.appending(err)
                    }
                } else {
                    errlist = errlist.appending(err)
                }
            }
        }
    }
    return (files, errlist)
}

function unpack_error(mutable fset: &token::FileSet, err: Error) -> (token::Position, string) {
    when err is type {
        &scanner::ErrorValue as err => {
            return (err.pos, err.msg)
        }
        ErrorValue as err => {
            return (fset.position(err.pos), err.msg)
        }
    }
    panic("unreachable")
}

// abs_diff returns the absolute difference between x and y.
function abs_diff(x: integer, y: integer) -> integer {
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
function test_files_inner(mutable t: &testing::T, filenames: [string], srcs: [[byte]], manual: boolean, opts: [(&Config) -> unit]...) {
    if filenames.length() == 0 {
        t.fatal("no source files")
    }
    let (files, mutable errlist) = parse_files(t, filenames, srcs, parser::ALL_ERRORS | parser::SKIP_OBJECT_RESOLUTION)
    let mutable pkg_name = "<no package>"
    if files.length() > 0 {
        pkg_name = files[0].name.name
    }
    let list_errors = manual and not (*verify_errors)
    if list_errors and errlist.length() > 0 {
        t.errorf("--- %s:", pkg_name)
        for err in errlist {
            t.error(err)
        }
    }
    let mutable conf: Config = types_pkg::Config {}
    *bool_field_addr(&conf, "trace") = manual and testing::verbose()
    conf.importer = default_importer(fset)
    conf.error = function(err: Error) {
        if *halt_on_error {
            defer panic(err)
        }
        if list_errors {
            t.error(err)
            return
        }
        if not strings::contains(err.error(), ": \t") {
            errlist = errlist.appending(err)
        }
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
        types: ({ast::Expr: TypeAndValue})::new(),
        instances: ({&ast::Ident: Instance})::new(),
        defs: ({&ast::Ident: Object})::new(),
        uses: ({&ast::Ident: Object})::new(),
        implicits: ({ast::Node: Object})::new(),
        selections: ({&ast::SelectorExpr: &Selection})::new(),
        scopes: ({ast::Node: &Scope})::new(),
        file_versions: ({&ast::File: string})::new(),
    }
    conf.check(pkg_name, fset, files, &info)
    if list_errors {
        return
    }
    let mutable errmap = ({string: {integer: [Comment]}})::new()
    for (i, filename) in filenames {
        {
            let m = comment_map(srcs[i], regexp::must_compile("^ ERRORx? "))
            if m.length() > 0 {
                errmap[filename] = m
            }
        }
    }
    let mutable indices: [integer] = nil
    for err in errlist {
        let (got_pos, got_msg) = unpack_error(fset, err)
        let filename = got_pos.filename
        let mutable filemap = errmap[filename]
        let line = got_pos.line
        let mutable err_list: [Comment] = nil
        if filemap != nil {
            err_list = filemap[line]
        }
        indices = indices[..<0]
        for (i, want) in err_list {
            let (mutable pattern, substr) = strings::cut_prefix(want.text, " ERROR ")
            if not substr {
                let mutable found: boolean = false
                (pattern, found) = strings::cut_prefix(want.text, " ERRORx ")
                if not found {
                    panic("unreachable")
                }
            }
            let (unquoted, err) = strconv::unquote(strings::trim_space(pattern))
            if err != nil {
                t.errorf("%s:%d:%d: invalid ERROR pattern (cannot unquote %s)", filename, line, want.col, pattern)
                continue
            }
            if substr {
                if not strings::contains(got_msg, unquoted) {
                    continue
                }
            } else {
                let (mutable rx, err) = regexp::compile(unquoted)
                if err != nil {
                    t.errorf("%s:%d:%d: %v", filename, line, want.col, err)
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
        let mutable delta: integer = 0
        for i in indices {
            {
                let d = abs_diff(got_pos.column, err_list[i].col)
                if index < 0 or d < delta {
                    (index, delta) = (i, d)
                }
            }
        }
        // The closest column position must be within expected colDelta.
        const COL_DELTA = 0
        if delta > COL_DELTA {
            t.errorf("%s: got col = %d; want %d", got_pos, got_pos.column, err_list[index].col)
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
                    t.errorf("%s:%d:%d: %s", filename, line, err.col, err.text)
                }
            }
        }
    }
}

function read_code(err: ErrorValue) -> errors::Code {
    let v = reflect::value_of(err)
    return v.field_by_name("go116code").int() as errors::Code
}

// boolFieldAddr(conf, name) returns the address of the boolean field conf.<name>.
// For accessing unexported fields.
function bool_field_addr(conf: &Config, name: string) -> &boolean {
    let v = reflect::indirect(reflect::value_of(conf))
    return v.field_by_name(name).addr().unsafe_pointer() as &boolean
}

// stringFieldAddr(conf, name) returns the address of the string field conf.<name>.
// For accessing unexported fields.
function string_field_addr(conf: &Config, name: string) -> &string {
    let v = reflect::indirect(reflect::value_of(conf))
    return v.field_by_name(name).addr().unsafe_pointer() as &string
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
// If no source arguments are provided, the file testdata/manual.x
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
        test_dir(t, filenames[0], true)
    } else {
        test_pkg(t, filenames, true)
    }
}

export function test_long_constants(t: &testing::T) {
    let format = "package longconst; const _ = %s /* ERROR \"constant overflow\" */; const _ = %s // ERROR \"excessively long constant\""
    let src = fmt::sprintf(format, strings::repeat("1", 9999), strings::repeat("1", 10001))
    test_files_inner(t, ["longconst.go"], [src as [byte]], false)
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
    test_files_inner(t, ["index.go"], [SRC as [byte]], false, with_sizes(&StdSizes { word_size: 4, max_align: 4 }))
}

export function test_issue47243_typed_rhs(t: &testing::T) {
    // The RHS of the shift expression below overflows uint on 32bit platforms,
    // but this is OK as it is explicitly typed.
    const SRC = "package issue47243; var a uint64; var _ = a << uint64(4294967296)"
    test_files_inner(t, ["p.go"], [SRC as [byte]], false, with_sizes(&StdSizes { word_size: 4, max_align: 4 }))
}

export function test_check(t: &testing::T) {
    def_predeclared_test_funcs()
    test_dir_files(t, "../../internal/types/testdata/check", false)
}

export function test_spec(t: &testing::T) {
    test_dir_files(t, "../../internal/types/testdata/spec", false)
}

export function test_examples(t: &testing::T) {
    test_dir_files(t, "../../internal/types/testdata/examples", false)
}

export function test_fixedbugs(t: &testing::T) {
    test_dir_files(t, "../../internal/types/testdata/fixedbugs", false)
}

export function test_local(t: &testing::T) {
    test_dir_files(t, "testdata/local", false)
}

function test_dir_files(mutable t: &testing::T, mutable dir: string, manual: boolean) {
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
            test_dir(t, path, manual)
        } else {
            t.run(filepath::base(path), function(t: &testing::T) {
                test_pkg(t, [path], manual)
            })
        }
    }
}

function test_dir(mutable t: &testing::T, dir: string, manual: boolean) {
    testenv::must_have_go_build(t)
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
        test_pkg(t, filenames, manual)
    })
}

function test_pkg(mutable t: &testing::T, filenames: [string], manual: boolean) {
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
        {
            let text = src as string
            if strings::contains(text, "\nmodule ") and not strings::contains(text, "\npackage ") {
                continue
            }
        }
        fs = fs.appending(filename)
        srcs = srcs.appending(src)
    }
    if fs.length() == 0 {
        t.skip("all files skipped by build tags")
    }
    test_files_inner(t, fs, srcs, manual)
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
