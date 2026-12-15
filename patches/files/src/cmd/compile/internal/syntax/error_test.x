// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
// This file implements a regression test harness for syntax errors.
// The files in the testdata directory are parsed and the reported
// errors are compared against the errors declared in those files.
//
// Errors are declared in place in the form of "error comments",
// just before (or on the same line as) the offending token.
//
// Error comments must be of the form // ERROR rx or /* ERROR rx */
// where rx is a regular expression that matches the reported error
// message. The rx text comprises the comment text after "ERROR ",
// with any white space around it stripped.
//
// If the line comment form is used, the reported error's line must
// match the line of the error comment.
//
// If the regular comment form is used, the reported error's position
// must match the position of the token immediately following the
// error comment. Thus, /* ERROR ... */ comments should appear
// immediately before the position where the error is reported.
//
// Currently, the test harness only supports one error comment per
// token. If multiple error comments appear before a token, only
// the last one is considered.

// X 0.0.3 — src/cmd/compile/internal/syntax/error_test.x
module syntax

import flag
import fmt
import internal.testenv
import os
import path.filepath
import regexp
import sort
import strings
import testing

const TESTDATA = "testdata"

let print = flag::bool_val("print", false, "only print errors")

// A position represents a source position in the current file.
struct Position {
    line: uint,
    col: uint,
}

export function (pos: Position).string() -> string {
    return fmt::sprintf("%d:%d", pos.line, pos.col)
}

function sorted_positions(m: {Position: string}) -> [Position] {
    let mutable list = ([Position])::with_length(m.length())
    let mutable i = 0
    for pos in m.keys() {
        list[i] = pos
        i += 1
    }
    sort::slice(list, function(i: integer, j: integer) -> boolean {
        let a = list[i]
        let b = list[j]
        return a.line < b.line or (a.line == b.line and a.col < b.col)
    })
    return list
}

// declared_errors returns a map of source positions to error
// patterns, extracted from error comments in the given file.
// Error comments in the form of line comments use col = 0
// in their position.
function declared_errors(mutable t: &testing::T, filename: string) -> {Position: string} {
    let (mutable f, err) = os::open(filename)
    if err != nil {
        t.fatal(err)
    }
    defer f.close()
    let mutable declared = ({Position: string})::new()
    let mutable s = Scanner {}
    let mutable pattern: string = ""
    s.init(f, function(line: uint, col: uint, msg: string) {
        when {
            strings::has_prefix(msg, "// ERROR ") => {
                declared[Position { line: s.line, col: 0 }] = strings::trim_space(msg[9..])
            }
            strings::has_prefix(msg, "/* ERROR ") => {
                pattern = strings::trim_space(msg[9..<msg.length() - 2])
            }
        }
    }, COMMENTS)
    loop {
        s.next()
        if pattern != "" {
            declared[Position { line: s.line, col: s.col }] = pattern
            pattern = ""
        }
        if s.tok == EOF {
            break
        }
    }
    return declared
}

function test_syntax_errors_inner(mutable t: &testing::T, filename: string) {
    let (src_data, rerr) = os::read_file(filename)
    if rerr != nil {
        t.fatal(rerr)
    }
    if strings::contains(src_data as string, "\nmodule ") {
        t.logf("skipping X-only syntax-error fixture %s", filename)
        return
    }
    let declared = declared_errors(t, filename)
    if *print {
        fmt::println("Declared errors:")
        for pos in sorted_positions(declared) {
            fmt::printf("%s:%s: %s\n", filename, pos, declared[pos])
        }
        fmt::println()
        fmt::println("Reported errors:")
    }
    let (mutable f, err) = os::open(filename)
    if err != nil {
        t.fatal(err)
    }
    defer f.close()
    parse(new_file_base(filename + ".go"), f, function(err: Error) {
        let (e, ok) = try_as<ErrorValue>(err)
        if not ok {
            return
        }
        if *print {
            fmt::println(err)
            return
        }
        let orig = Position { line: e.pos.line(), col: e.pos.col() }
        let mutable pos = orig
        let (mutable pattern, mutable found) = declared[pos]
        if not found {
            pos = Position { line: e.pos.line(), col: 0 }
            (pattern, found) = declared[pos]
        }
        if found {
            let (mutable rx, err) = regexp::compile(pattern)
            if err != nil {
                t.errorf("%s:%s: %v", filename, pos, err)
                return
            }
            {
                let match = rx.match_string(e.msg)
                if not match {
                    t.errorf("%s:%s: %q does not match %q", filename, pos, e.msg, pattern)
                    return
                }
            }
            declared.remove(pos)
        } else {
            t.errorf("%s:%s: unexpected error: %s", filename, orig, e.msg)
        }
    }, nil, CHECK_BRANCHES)
    if *print {
        fmt::println()
        return
    }
    for (pos, pattern) in declared {
        t.errorf("%s:%s: missing error: %s", filename, pos, pattern)
    }
}

export function test_syntax_errors(mutable t: &testing::T) {
    testenv::must_have_go_build(t)
    let (list, err) = os::read_dir(TESTDATA)
    if err != nil {
        t.fatal(err)
    }
    for fi in list {
        let name = fi.name()
        if not fi.is_dir() and not strings::has_prefix(name, ".") {
            test_syntax_errors_inner(t, filepath::join(TESTDATA, name))
        }
    }
}
