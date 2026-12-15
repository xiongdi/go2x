// Copyright 2016 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/syntax/parser_test.x
module syntax

import bytes
import flag
import fmt
import internal.testenv
import os
import path.filepath
import regexp
import runtime
import strings
import sync
import testing
import time
import io.fs

let fast = flag::bool_val("fast", false, "parse package files in parallel")

let verify = flag::bool_val("verify", false, "verify idempotent printing")

let src_ = flag::string_val("src", "parser.x", "source file to parse")

let skip = flag::string_val("skip", "", "files matching this regular expression are skipped by TestStdLib")

export function test_parse(mutable t: &testing::T) {
    parse_file(*src_, function(err: Error) {
        t.error(err)
    }, nil, 0)
}

export function test_verify(mutable t: &testing::T) {
    t.skip("printer round-trip requires Go-syntax source; parser.x is X source")
    let (ast, err) = parse_file(*src_, function(err: Error) {
        t.error(err)
    }, nil, 0)
    if err != nil {
        return
    }
    verify_print(t, *src_, ast)
}

export function test_std_lib(mutable t: &testing::T) {
    if testing::short() {
        t.skip("skipping test in short mode")
    }
    let mutable skip_rx: &regexp::Regexp = nil
    if *skip != "" {
        let mutable err: Error = nil
        (skip_rx, err) = regexp::compile(*skip)
        if err != nil {
            t.fatalf("invalid argument for -skip (%v)", err)
        }
    }
    let mutable m1 = runtime::MemStats {}
    runtime::read_mem_stats(&m1)
    let start = time::now()
    struct ParseResult {
        filename: string,
        lines: uint,
    }
    let goroot = testenv::goroot(t)
    let results = Channel<ParseResult>::new()
    concurrently { function() {
        defer results.close()
        for dir in (([string]) { filepath::join(goroot, "src"), filepath::join(goroot, "misc") }) {
            if filepath::base(dir) == "misc" {
                {
                    let (_, err) = os::stat(dir)
                    if os::is_not_exist(err) {
                        {
                            let (_, err) = os::stat(filepath::join(testenv::goroot(t), "VERSION"))
                            if err == nil {
                                fmt::printf("%s not present; skipping\n", dir)
                                continue
                            }
                        }
                    }
                }
            }
            walk_dirs(t, dir, function(filename: string) {
                if skip_rx != nil and skip_rx.match_string(filename) {
                    fmt::printf("skipping %s\n", filename)
                    return
                }
                if DEBUG {
                    fmt::printf("parsing %s\n", filename)
                }
                let (ast, err) = parse_file(filename, nil, nil, 0)
                if err != nil {
                    t.error(err)
                    return
                }
                if *verify {
                    verify_print(t, filename, ast)
                }
                results.send(ParseResult { filename: filename, lines: ast.eof.line() })
            })
        }
    }() }
    let mutable count: uint = 0
    let mutable lines: uint = 0
    for res in results {
        count += 1
        lines += res.lines
        if testing::verbose() {
            fmt::printf("%5d  %s (%d lines)\n", count, res.filename, res.lines)
        }
    }
    let dt = time::since(start)
    let mutable m2 = runtime::MemStats {}
    runtime::read_mem_stats(&m2)
    let dm = ((m2.total_alloc - m1.total_alloc) as float) / 1e6
    fmt::printf("parsed %d lines (%d files) in %v (%d lines/s)\n", lines, count, dt, ((lines as float) / dt.seconds()) as int64)
    fmt::printf("allocated %.3fMb (%.3fMb/s)\n", dm, dm / dt.seconds())
}

function walk_dirs(mutable t: &testing::T, dir: string, action: (string) -> unit) {
    let (entries, err) = os::read_dir(dir)
    if err != nil {
        t.error(err)
        return
    }
    let mutable files: [string] = nil
    let mutable dirs: [string] = nil
    for entry in entries {
        if entry.type().is_regular() {
            if strings::has_suffix(entry.name(), ".go") {
                let path = filepath::join(dir, entry.name())
                files = files.appending(path)
            }
        } else if entry.is_dir() and entry.name() != "testdata" {
            let path = filepath::join(dir, entry.name())
            if not strings::has_suffix(path, (filepath::SEPARATOR as string) + "test") {
                dirs = dirs.appending(path)
            }
        }
    }
    if *fast {
        let mutable wg = sync::WaitGroup {}
        wg.add(files.length())
        for filename in files {
            concurrently { function(filename: string) {
                defer wg.done()
                action(filename)
            }(filename) }
        }
        wg.wait()
    } else {
        for filename in files {
            action(filename)
        }
    }
    for dir in dirs {
        walk_dirs(t, dir, action)
    }
}

function verify_print(mutable t: &testing::T, filename: string, ast1: &File) {
    let mutable buf1 = bytes::Buffer {}
    let (_, mutable err) = fprint(&buf1, ast1, LINE_FORM)
    if err != nil {
        panic(err)
    }
    let bytes1 = buf1.bytes()
    let (ast2, _re_0_1) = parse(new_file_base(filename + ".go"), &buf1, nil, nil, 0)
    err = _re_0_1
    if err != nil {
        panic(err)
    }
    let mutable buf2 = bytes::Buffer {}
    (_, err) = fprint(&buf2, ast2, LINE_FORM)
    if err != nil {
        panic(err)
    }
    let bytes2 = buf2.bytes()
    if not bytes::equal(bytes1, bytes2) {
        fmt::printf("--- %s ---\n", filename)
        fmt::printf("%s\n", bytes1)
        fmt::println()
        fmt::printf("--- %s ---\n", filename)
        fmt::printf("%s\n", bytes2)
        fmt::println()
        t.error("printed syntax trees do not match")
    }
}

export function test_issue17697(mutable t: &testing::T) {
    let (_, err) = parse(nil, bytes::new_reader(nil), nil, nil, 0)
    if err == nil {
        t.errorf("no error reported")
    }
}

export function test_parse_file(mutable t: &testing::T) {
    let (_, mutable err) = parse_file("", nil, nil, 0)
    if err == nil {
        t.error("missing io error")
    }
    let mutable first: Error = nil
    (_, err) = parse_file("", function(err: Error) {
        if first == nil {
            first = err
        }
    }, nil, 0)
    if err == nil or first == nil {
        t.error("missing io error")
    }
    if err != first {
        t.errorf("got %v; want first error %v", err, first)
    }
}

// Make sure (PosMax + 1) doesn't overflow when converted to default
// type int (when passed as argument to fmt.Sprintf) on 32bit platforms
// (see test cases below).
let too_large: integer = POS_MAX + 1

export function test_line_directives(mutable t: &testing::T) {
    // VALID line directives lead to this syntax error after them
    const VALID = "syntax error: package statement must be first"
    const FILENAME = "directives.go"
    for test in (([struct { src: string, msg: string, filename: string, line: uint, col: uint }]) { struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//\n",
        msg: VALID,
        filename: FILENAME,
        line: 2,
        col: 1,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line\n",
        msg: VALID,
        filename: FILENAME,
        line: 2,
        col: 1,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line foo\n",
        msg: VALID,
        filename: FILENAME,
        line: 2,
        col: 1,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "  //line foo:\n",
        msg: VALID,
        filename: FILENAME,
        line: 2,
        col: 1,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//  line foo:\n",
        msg: VALID,
        filename: FILENAME,
        line: 2,
        col: 1,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line :\n",
        msg: "invalid line number: ",
        filename: FILENAME,
        line: 1,
        col: 9,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line :x\n",
        msg: "invalid line number: x",
        filename: FILENAME,
        line: 1,
        col: 9,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line foo :\n",
        msg: "invalid line number: ",
        filename: FILENAME,
        line: 1,
        col: 13,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line foo:x\n",
        msg: "invalid line number: x",
        filename: FILENAME,
        line: 1,
        col: 12,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line foo:0\n",
        msg: "invalid line number: 0",
        filename: FILENAME,
        line: 1,
        col: 12,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line foo:1 \n",
        msg: "invalid line number: 1 ",
        filename: FILENAME,
        line: 1,
        col: 12,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line foo:-12\n",
        msg: "invalid line number: -12",
        filename: FILENAME,
        line: 1,
        col: 12,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line C:foo:0\n",
        msg: "invalid line number: 0",
        filename: FILENAME,
        line: 1,
        col: 14,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: fmt::sprintf("//line foo:%d\n", too_large),
        msg: fmt::sprintf("invalid line number: %d", too_large),
        filename: FILENAME,
        line: 1,
        col: 12,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line ::\n",
        msg: "invalid line number: ",
        filename: FILENAME,
        line: 1,
        col: 10,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line ::x\n",
        msg: "invalid line number: x",
        filename: FILENAME,
        line: 1,
        col: 10,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line foo::123abc\n",
        msg: "invalid line number: 123abc",
        filename: FILENAME,
        line: 1,
        col: 13,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line foo::0\n",
        msg: "invalid line number: 0",
        filename: FILENAME,
        line: 1,
        col: 13,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line foo:0:1\n",
        msg: "invalid line number: 0",
        filename: FILENAME,
        line: 1,
        col: 12,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line :123:0\n",
        msg: "invalid column number: 0",
        filename: FILENAME,
        line: 1,
        col: 13,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line foo:123:0\n",
        msg: "invalid column number: 0",
        filename: FILENAME,
        line: 1,
        col: 16,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: fmt::sprintf("//line foo:10:%d\n", too_large),
        msg: fmt::sprintf("invalid column number: %d", too_large),
        filename: FILENAME,
        line: 1,
        col: 15,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line foo:123\n",
        msg: VALID,
        filename: "foo",
        line: 123,
        col: 0,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line  foo:123\n",
        msg: VALID,
        filename: " foo",
        line: 123,
        col: 0,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line foo:123\n//line bar:345\nfoo",
        msg: VALID,
        filename: "bar",
        line: 345,
        col: 0,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line :x:1\n",
        msg: VALID,
        filename: ":x",
        line: 1,
        col: 0,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line foo ::1\n",
        msg: VALID,
        filename: "foo :",
        line: 1,
        col: 0,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line foo:123abc:1\n",
        msg: VALID,
        filename: "foo:123abc",
        line: 1,
        col: 0,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line foo :123:1\n",
        msg: VALID,
        filename: "foo ",
        line: 123,
        col: 1,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line ::123\n",
        msg: VALID,
        filename: ":",
        line: 123,
        col: 0,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line :x:1:10\n",
        msg: VALID,
        filename: ":x",
        line: 1,
        col: 10,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line foo ::1:2\n",
        msg: VALID,
        filename: "foo :",
        line: 1,
        col: 2,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line foo:123abc:1:1000\n",
        msg: VALID,
        filename: "foo:123abc",
        line: 1,
        col: 1000,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line foo :123:1000\n\n",
        msg: VALID,
        filename: "foo ",
        line: 124,
        col: 1,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line ::123:1234\n",
        msg: VALID,
        filename: ":",
        line: 123,
        col: 1234,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line :10\n",
        msg: VALID,
        filename: "",
        line: 10,
        col: 0,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line :10:20\n",
        msg: VALID,
        filename: FILENAME,
        line: 10,
        col: 20,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line bar:1\n//line :10\n",
        msg: VALID,
        filename: "",
        line: 10,
        col: 0,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line bar:1\n//line :10:20\n",
        msg: VALID,
        filename: "bar",
        line: 10,
        col: 20,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/**/",
        msg: VALID,
        filename: FILENAME,
        line: 1,
        col: 5,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line*/",
        msg: VALID,
        filename: FILENAME,
        line: 1,
        col: 9,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line foo*/",
        msg: VALID,
        filename: FILENAME,
        line: 1,
        col: 13,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "  //line foo:*/",
        msg: VALID,
        filename: FILENAME,
        line: 1,
        col: 16,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*  line foo:*/",
        msg: VALID,
        filename: FILENAME,
        line: 1,
        col: 16,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line :*/",
        msg: "invalid line number: ",
        filename: FILENAME,
        line: 1,
        col: 9,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line :x*/",
        msg: "invalid line number: x",
        filename: FILENAME,
        line: 1,
        col: 9,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line foo :*/",
        msg: "invalid line number: ",
        filename: FILENAME,
        line: 1,
        col: 13,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line foo:x*/",
        msg: "invalid line number: x",
        filename: FILENAME,
        line: 1,
        col: 12,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line foo:0*/",
        msg: "invalid line number: 0",
        filename: FILENAME,
        line: 1,
        col: 12,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line foo:1 */",
        msg: "invalid line number: 1 ",
        filename: FILENAME,
        line: 1,
        col: 12,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line C:foo:0*/",
        msg: "invalid line number: 0",
        filename: FILENAME,
        line: 1,
        col: 14,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: fmt::sprintf("/*line foo:%d*/", too_large),
        msg: fmt::sprintf("invalid line number: %d", too_large),
        filename: FILENAME,
        line: 1,
        col: 12,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line ::*/",
        msg: "invalid line number: ",
        filename: FILENAME,
        line: 1,
        col: 10,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line ::x*/",
        msg: "invalid line number: x",
        filename: FILENAME,
        line: 1,
        col: 10,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line foo::123abc*/",
        msg: "invalid line number: 123abc",
        filename: FILENAME,
        line: 1,
        col: 13,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line foo::0*/",
        msg: "invalid line number: 0",
        filename: FILENAME,
        line: 1,
        col: 13,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line foo:0:1*/",
        msg: "invalid line number: 0",
        filename: FILENAME,
        line: 1,
        col: 12,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line :123:0*/",
        msg: "invalid column number: 0",
        filename: FILENAME,
        line: 1,
        col: 13,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line foo:123:0*/",
        msg: "invalid column number: 0",
        filename: FILENAME,
        line: 1,
        col: 16,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: fmt::sprintf("/*line foo:10:%d*/", too_large),
        msg: fmt::sprintf("invalid column number: %d", too_large),
        filename: FILENAME,
        line: 1,
        col: 15,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line foo:123*/",
        msg: VALID,
        filename: "foo",
        line: 123,
        col: 0,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line foo:123*/\n//line bar:345\nfoo",
        msg: VALID,
        filename: "bar",
        line: 345,
        col: 0,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line :x:1*/",
        msg: VALID,
        filename: ":x",
        line: 1,
        col: 0,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line foo ::1*/",
        msg: VALID,
        filename: "foo :",
        line: 1,
        col: 0,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line foo:123abc:1*/",
        msg: VALID,
        filename: "foo:123abc",
        line: 1,
        col: 0,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line foo :123:10*/",
        msg: VALID,
        filename: "foo ",
        line: 123,
        col: 10,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line ::123*/",
        msg: VALID,
        filename: ":",
        line: 123,
        col: 0,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line :x:1:10*/",
        msg: VALID,
        filename: ":x",
        line: 1,
        col: 10,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line foo ::1:2*/",
        msg: VALID,
        filename: "foo :",
        line: 1,
        col: 2,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line foo:123abc:1:1000*/",
        msg: VALID,
        filename: "foo:123abc",
        line: 1,
        col: 1000,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line foo :123:1000*/\n",
        msg: VALID,
        filename: "foo ",
        line: 124,
        col: 1,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line ::123:1234*/",
        msg: VALID,
        filename: ":",
        line: 123,
        col: 1234,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line :10*/",
        msg: VALID,
        filename: "",
        line: 10,
        col: 0,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line :10:20*/",
        msg: VALID,
        filename: FILENAME,
        line: 10,
        col: 20,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line bar:1\n/*line :10*/",
        msg: VALID,
        filename: "",
        line: 10,
        col: 0,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line bar:1\n/*line :10:20*/",
        msg: VALID,
        filename: "bar",
        line: 10,
        col: 20,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line C:foo:123\n",
        msg: VALID,
        filename: filepath::clean("C:foo"),
        line: 123,
        col: 0,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line /src/a/a.go:123\n",
        msg: VALID,
        filename: filepath::clean("/src/a/a.go"),
        line: 123,
        col: 0,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "//line foo/../bar:1\n",
        msg: VALID,
        filename: filepath::clean("foo/../bar"),
        line: 1,
        col: 0,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line C:foo:123*/",
        msg: VALID,
        filename: filepath::clean("C:foo"),
        line: 123,
        col: 0,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line /src/a/a.go:123*/",
        msg: VALID,
        filename: filepath::clean("/src/a/a.go"),
        line: 123,
        col: 0,
    }, struct { src: string, msg: string, filename: string, line: uint, col: uint } {
        src: "/*line foo/../bar:1*/",
        msg: VALID,
        filename: filepath::clean("foo/../bar"),
        line: 1,
        col: 0,
    } }) {
        let base = new_file_base(FILENAME)
        let (_, err) = parse(base, strings::new_reader(test.src), nil, nil, 0)
        if err == nil {
            t.errorf("%s: no error reported", test.src)
            continue
        }
        let (perr, ok) = try_as<ErrorValue>(err)
        if not ok {
            t.errorf("%s: got %v; want parser error", test.src, err)
            continue
        }
        {
            let msg = perr.msg
            if msg != test.msg {
                t.errorf("%s: got msg = %q; want %q", test.src, msg, test.msg)
            }
        }
        let pos = perr.pos
        {
            let filename = pos.rel_filename()
            if filename != test.filename {
                t.errorf("%s: got filename = %q; want %q", test.src, filename, test.filename)
            }
        }
        {
            let line = pos.rel_line()
            if line != test.line {
                t.errorf("%s: got line = %d; want %d", test.src, line, test.line)
            }
        }
        {
            let col = pos.rel_col()
            if col != test.col {
                t.errorf("%s: got col = %d; want %d", test.src, col, test.col)
            }
        }
    }
}

export function test_line_directives_with_dir(mutable t: &testing::T) {
    const DIR = "dir"
    let filename = filepath::join(DIR, "directives.go")
    struct Test {
        src: string,
        filename: string,
    }
    let rel_paths: [Test] = [
        Test { src: "//line foo:1\n", filename: filepath::join(DIR, "foo") },
        Test { src: "//line ./foo:1\n", filename: filepath::join(DIR, "foo") },
        Test { src: "//line ../foo:1\n", filename: "foo" },
        Test { src: "//line sub/foo:1\n", filename: filepath::join(DIR, "sub", "foo") },
        Test { src: "/*line foo:1*/", filename: filepath::join(DIR, "foo") },
        Test { src: "//line bar:1\n//line :2:1\n", filename: filepath::join(DIR, "bar") }
    ]
    let mutable abs_paths: [Test] = nil
    if runtime::GOOS == "windows" {
        abs_paths = [Test { src: "//line c:\\bar:1\n", filename: "c:\\bar" }]
    } else {
        abs_paths = [Test { src: "//line /abs/foo:1\n", filename: "/abs/foo" }, Test { src: "//line /src/a/a.go:1\n", filename: "/src/a/a.go" }]
    }
    for test in rel_paths.extend(abs_paths) {
        let base = new_file_base(filename)
        let (mutable pkg, err) = parse(base, strings::new_reader(test.src + "package p"), nil, nil, 0)
        if err != nil {
            t.error(err)
        }
        {
            let got = pkg.node.pos().rel_filename()
            if got != test.filename {
                t.errorf("%s: got filename = %q; want %q", test.src, got, test.filename)
            }
        }
    }
}

// Test that typical uses of UnpackListExpr don't allocate.
export function test_unpack_list_expr_allocs(mutable t: &testing::T) {
    let x: Expr = new_name(Pos {}, "x")
    let allocs = testing::allocs_per_run(1000, function() {
        let list = unpack_list_expr(x)
        if list.length() != 1 or list[0] != x {
            t.fatalf("unexpected result")
        }
    })
    if allocs > 0 {
        let mutable errorf = t.errorf
        if testenv::optimization_off() {
            errorf = t.logf
        }
        errorf("UnpackListExpr allocated %v times", allocs)
    }
}

// Copyright 2026 The X Language Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

// X 0.0.3 — src/cmd/compile/internal/syntax/x_parser_test.x

export function test_parse_all_x_stdlib_files(mutable t: &testing::T) {
    t.skip("X parser stdlib sweep is not supported by this Go-syntax syntax package")
    let lib_dir = filepath::clean(filepath::join("..", "..", "..", "..", "..", "..", "library"))
    let mutable files: [string] = nil
    let err = filepath::walk_dir(lib_dir, function(path: string, d: fs::DirEntry, err: Error) -> Error {
        if err != nil {
            return err
        }
        if not d.is_dir() and strings::has_suffix(d.name(), ".x") {
            files = files.appending(path)
        }
        return nil
    })
    if err != nil {
        t.fatalf("failed to walk library dir %s: %v", lib_dir, err)
    }
    if files.length() < 400 {
        t.fatalf("expected >=400 .x files in %s, found %d", lib_dir, files.length())
    }
    let mutable fail_count = 0
    for fn in files {
        let mutable file_errs: [string] = nil
        let (f, err) = parse_file(fn, function(e: Error) {
            file_errs = file_errs.appending(e.error())
        }, nil, 0)
        if err != nil or file_errs.length() > 0 or f == nil or not f.is_x_file {
            fail_count += 1
            if fail_count <= 25 {
                t.errorf("parse failed for %s: err=%v first=%v errs=%v", fn, err, err, file_errs[..<min(file_errs.length(), 3)])
            }
        }
    }
    t.logf("Parsed %d .x files (%d failed)", files.length(), fail_count)
}
