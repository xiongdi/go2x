// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module fmt_test

import fmt as gofmt
import io
import os
import path
import reflect
import regexp
import strconv
import strings
import testing
import "golang.org/x/exp/errors"
import "golang.org/x/exp/errors/fmt"

export function test_errorf(t_1: &testing::T) {
    let chained = &Wrapped { msg: "chained", err: nil }
    let chain = function(s_1: [string]...) -> [string] {
        let mutable a: [string] = nil
        _ = a
        for s_2 in s_1 {
            a = a.appending(clean_path(s_2))
        }
        return a
    }
    let test_cases = ([struct { got: Error, want: [string] }]) { struct { got: Error, want: [string] } { got: fmt::errorf("no args"), want: chain("no args/path.test_errorf/path.x:xxx") }, struct { got: Error, want: [string] } { got: fmt::errorf("no args: %s"), want: chain("no args: %!s(MISSING)/path.test_errorf/path.x:xxx") }, struct { got: Error, want: [string] } { got: fmt::errorf("nounwrap: %s", "simple"), want: chain("nounwrap: simple/path.test_errorf/path.x:xxx") }, struct { got: Error, want: [string] } { got: fmt::errorf("nounwrap: %v", "simple"), want: chain("nounwrap: simple/path.test_errorf/path.x:xxx") }, struct { got: Error, want: [string] } { got: fmt::errorf("%s failed: %v", "foo", chained), want: chain("foo failed/path.test_errorf/path.x:xxx", "chained/somefile.go:xxx") }, struct { got: Error, want: [string] } { got: fmt::errorf("no wrap: %s", chained), want: chain("no wrap/path.test_errorf/path.x:xxx", "chained/somefile.go:xxx") }, struct { got: Error, want: [string] } { got: fmt::errorf("%s failed: %w", "foo", chained), want: chain("wraps:foo failed/path.test_errorf/path.x:xxx", "chained/somefile.go:xxx") }, struct { got: Error, want: [string] } { got: fmt::errorf("nowrapv: %v", chained), want: chain("nowrapv/path.test_errorf/path.x:xxx", "chained/somefile.go:xxx") }, struct { got: Error, want: [string] } { got: fmt::errorf("wrapw: %w", chained), want: chain("wraps:wrapw/path.test_errorf/path.x:xxx", "chained/somefile.go:xxx") }, struct { got: Error, want: [string] } { got: fmt::errorf("not wrapped: %+v", chained), want: chain("not wrapped: chained: somefile.go:123/path.test_errorf/path.x:xxx") } }
    for (i_1, tc) in test_cases {
        t_1.run(strconv::itoa(i_1) + "/" + path::join(tc.want...), function(t_2: &testing::T) {
            let got = err_to_parts(tc.got)
            if not reflect::deep_equal(got, tc.want) {
                t_2.errorf("Format:\n got: %#v\nwant: %#v", got, tc.want)
            }
            let got_str = tc.got.error()
            let want_str = fmt::sprint(tc.got)
            if got_str != want_str {
                t_2.errorf("Error:\n got: %#v\nwant: %#v", got, tc.want)
            }
        })
    }
}

export function test_error_formatter(t_1: &testing::T) {
    let simple = &Wrapped { msg: "simple", err: nil }
    let elephant = &Wrapped { msg: "can't adumbrate elephant", err: Detailed {} }
    let nonascii = &Wrapped { msg: "café", err: nil }
    let newline = &Wrapped { msg: "msg with\nnewline", err: &Wrapped { msg: "and another\none", err: nil } }
    let fallback = &Wrapped { msg: "fallback", err: os::err_not_exist }
    let old_and_new = &Wrapped { msg: "new style", err: ("old style" as FormatError) }
    let framed = &WithFrameAndMore { frame: errors::caller(0) }
    let opaque = &Wrapped { msg: "outer", err: errors::opaque(&Wrapped { msg: "mid", err: &Wrapped { msg: "inner", err: nil } }) }
    let test_cases = ([struct { err: Error, fmt: string, want: string, regexp: boolean }]) { struct { err: Error, fmt: string, want: string, regexp: boolean } { err: simple, fmt: "%s", want: "simple" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: elephant, fmt: "%s", want: "can't adumbrate elephant: out of peanuts" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: &Wrapped { msg: "a", err: &Wrapped { msg: "b", err: &Wrapped { msg: "c", err: nil } } }, fmt: "%s", want: "a: b: c" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: simple, fmt: "%+v", want: "simple:" + "\n    somefile.go:123" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: elephant, fmt: "%+v", want: "can't adumbrate elephant:" + "\n    somefile.go:123" + "\n  - out of peanuts:" + "\n    the elephant is on strike" + "\n    and the 12 monkeys" + "\n    are laughing" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: simple, fmt: "%#v", want: "&fmt_test.Wrapped{msg:\"simple\", err:Error(nil)}" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: framed, fmt: "%+v", want: "something:" + "\n    golang.org/x/exp/errors/fmt_test.test_error_formatter" + "\n        .+/fmt/errors_test.x:52" + "\n    something more", regexp: true }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: fmt_twice("Hello World!"), fmt: "%#v", want: "2 times Hello World!" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: fallback, fmt: "%s", want: "fallback: file does not exist" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: fallback, fmt: "%+v", want: "fallback:" + "\n    somefile.go:123" + "\n  - file does not exist" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: opaque, fmt: "%s", want: "outer: mid: inner" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: opaque, fmt: "%+v", want: "outer:" + "\n    somefile.go:123" + "\n  - mid:" + "\n    somefile.go:123" + "\n  - inner:" + "\n    somefile.go:123" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: old_and_new, fmt: "%v", want: "new style: old style" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: old_and_new, fmt: "%q", want: "\"new style: old style\"" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: old_and_new, fmt: "%+v", want: "new style:" + "\n    somefile.go:123" + "\n  - old style:" + "\n    otherfile.go:456" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: simple, fmt: "%-12s", want: "simple      " }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: simple, fmt: "%+12v", want: "simple:" + "\n    somefile.go:123" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: elephant, fmt: "%+50s", want: "          can't adumbrate elephant: out of peanuts" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: nonascii, fmt: "%q", want: "\"café\"" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: nonascii, fmt: "%+q", want: "\"caf\\u00e9\"" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: simple, fmt: "% x", want: "73 69 6d 70 6c 65" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: newline, fmt: "%s", want: "msg with" + "\nnewline: and another" + "\none" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: newline, fmt: "%+v", want: "msg with" + "\n    newline:" + "\n    somefile.go:123" + "\n  - and another" + "\n    one:" + "\n    somefile.go:123" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: Wrapped { msg: "", err: Wrapped { msg: "inner message", err: nil } }, fmt: "%+v", want: "somefile.go:123" + "\n  - inner message:" + "\n    somefile.go:123" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: ("" as Spurious), fmt: "%s", want: "spurious" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: ("" as Spurious), fmt: "%+v", want: "spurious" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: ("extra" as Spurious), fmt: "%s", want: "spurious" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: ("extra" as Spurious), fmt: "%+v", want: "spurious:\n" + "    extra" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: nil, fmt: "%+v", want: "<nil>" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: (nil as (&Wrapped)), fmt: "%+v", want: "<nil>" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: simple, fmt: "%T", want: "*fmt_test.Wrapped" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: simple, fmt: "%🤪", want: "%!🤪(*fmt_test.Wrapped=&{simple <nil>})" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: ("use fmt.Formatter" as FormatError), fmt: "%#v", want: "use fmt.Formatter" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: Wrapped { msg: "using errors.Formatter", err: ("use fmt.Formatter" as FormatError) }, fmt: "%#v", want: "fmt_test.Wrapped{msg:\"using errors.Formatter\", err:\"use fmt.Formatter\"}" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: fmt_twice("%s %s", "ok", PanicValue {}), fmt: "%s", want: "ok %!s(PANIC=panic)/ok %!s(PANIC=panic)" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: fmt_twice("%o %s", PanicValue {}, "ok"), fmt: "%s", want: "{} ok/{} ok" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: Adapted { msg: "adapted", err: nil }, fmt: "%+v", want: "adapted:" + "\n    detail" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: Adapted { msg: "outer", err: Adapted { msg: "mid", err: Adapted { msg: "inner", err: nil } } }, fmt: "%+v", want: "outer:" + "\n    detail" + "\n  - mid:" + "\n    detail" + "\n  - inner:" + "\n    detail" } }
    for (i_1, tc) in test_cases {
        t_1.run(fmt::sprintf("%d/%s", i_1, tc.fmt), function(t_2: &testing::T) {
            let got = fmt::sprintf(tc.fmt, tc.err)
            let mutable ok: boolean = false
            if tc.regexp {
                let mutable err: Error = nil
                (ok, err) = regexp::match_string(tc.want, got)
                if err != nil {
                    t_2.fatal(err)
                }
            } else {
                ok = got == tc.want
            }
            if not ok {
                t_2.errorf("\n got: %q\nwant: %q", got, tc.want)
            }
        })
    }
}

export function test_adaptor(t_1: &testing::T) {
    let test_cases = ([struct { err: Error, fmt: string, want: string, regexp: boolean }]) { struct { err: Error, fmt: string, want: string, regexp: boolean } { err: Adapted { msg: "adapted", err: nil }, fmt: "%+v", want: "adapted:" + "\n    detail" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: Adapted { msg: "outer", err: Adapted { msg: "mid", err: Adapted { msg: "inner", err: nil } } }, fmt: "%+v", want: "outer:" + "\n    detail" + "\n  - mid:" + "\n    detail" + "\n  - inner:" + "\n    detail" } }
    for (i_1, tc) in test_cases {
        t_1.run(fmt::sprintf("%d/%s", i_1, tc.fmt), function(t_2: &testing::T) {
            let got = gofmt::sprintf(tc.fmt, tc.err)
            if got != tc.want {
                t_2.errorf("\n got: %q\nwant: %q", got, tc.want)
            }
        })
    }
}

let _: errors::Formatter = Wrapped {}

struct Wrapped {
    msg: string,
    err: Error,
}

export function (e: Wrapped).error() -> string {
    return "should call Format"
}

export function (e: Wrapped).format_error(p: errors::Printer) -> Error {
    p.print(e.msg)
    p.detail()
    p.print("somefile.go:123")
    return e.err
}

let _: errors::Formatter = Detailed {}

struct Detailed {
}

export function (e: Detailed).error() -> string {
    return fmt::sprint(e)
}

export function (self_recv: Detailed).format_error(p: errors::Printer) -> Error {
    p.printf("out of %s", "peanuts")
    p.detail()
    p.print("the elephant is on strike\n")
    p.printf("and the %d monkeys\nare laughing", 12)
    return nil
}

struct WithFrameAndMore {
    frame: errors::Frame,
}

export function (e: &WithFrameAndMore).error() -> string {
    return fmt::sprint(e)
}

export function (e: &WithFrameAndMore).format_error(p: errors::Printer) -> Error {
    p.print("something")
    if p.detail() {
        e.frame.format(p)
        p.print("something more")
    }
    return nil
}

type Spurious = string

export function (e: Spurious).error() -> string {
    return fmt::sprint(e)
}

export function (e: Spurious).format(_: fmt::State, _: character) {
    panic("should never be called by one of the tests")
}

export function (e: Spurious).format_error(p: errors::Printer) -> Error {
    p.print("spurious")
    p.detail()
    if e == "" {
        p.print()
    } else {
        p.print("\n", (e as string))
    }
    return nil
}

struct Adapted {
    msg: string,
    err: Error,
}

export function (e: Adapted).error() -> string {
    return (e.msg as string)
}

export function (e: Adapted).format(s_1: fmt::State, verb: character) {
    fmt::format_error(s_1, verb, e)
}

export function (e: Adapted).format_error(p: errors::Printer) -> Error {
    p.print(e.msg)
    p.detail()
    p.print("detail")
    return e.err
}

// formatError is an error implementing Format instead of errors.Formatter.
// The implementation mimics the implementation of github.com/pkg/errors.
type FormatError = string

export function (e: FormatError).error() -> string {
    return (e as string)
}

export function (e: FormatError).format(s_1: fmt::State, verb: character) {
    when verb is {
        'v' => {
            if s_1.flag('+') {
                io::write_string(s_1, (e as string))
                fmt::fprintf(s_1, ":\n%s", "otherfile.go:456")
                return
            }
            {
                io::write_string(s_1, (e as string))
            }
        }
        's' => {
            io::write_string(s_1, (e as string))
        }
        'q' => {
            fmt::fprintf(s_1, "%q", (e as string))
        }
    }
}

export function (e: FormatError).go_string() -> string {
    panic("should never be called")
}

struct FmtTwiceErr {
    format: string,
    args: [any],
}

function fmt_twice(format: string, a: [any]...) -> Error {
    return FmtTwiceErr { format: format, args: a }
}

export function (e: FmtTwiceErr).error() -> string {
    return fmt::sprint(e)
}

export function (e: FmtTwiceErr).format_error(p: errors::Printer) -> Error {
    p.printf(e.format, e.args...)
    p.print("/")
    p.printf(e.format, e.args...)
    return nil
}

export function (e: FmtTwiceErr).go_string() -> string {
    return "2 times " + fmt::sprintf(e.format, e.args...)
}

struct PanicValue {
}

export function (self_recv: PanicValue).string() -> string {
    panic("panic")
}

let mutable re_path = regexp::must_compile("( [^ ]*)fmt.*test\\.")

let re_line = regexp::must_compile(":[0-9]*\n?$")

function clean_path(mutable s_1: string) -> string {
    s_1 = re_path.replace_all_string(s_1, "/path.")
    s_1 = re_line.replace_all_string(s_1, ":xxx")
    s_1 = strings::replace(s_1, "\n   ", "", -1)
    s_1 = strings::replace(s_1, " /", "/", -1)
    return s_1
}

function err_to_parts(mutable err: Error) -> [string] {
    let mutable a: [string] = nil
    _ = a
    while err != nil {
        let mutable p: TestPrinter = TestPrinter {}
        if errors::unwrap(err) != nil {
            p.str += "wraps:"
        }
        let (f_1, ok) = try_as<errors::Formatter>(err)
        if not ok {
            a = a.appending(err.error())
            break
        }
        err = f_1.format_error(&p)
        a = a.appending(clean_path(p.str))
    }
    return a
}

struct TestPrinter {
    str: string,
}

export function (mutable p: &TestPrinter).print(a: [any]...) {
    p.str += fmt::sprint(a...)
}

export function (mutable p: &TestPrinter).printf(format: string, a: [any]...) {
    p.str += fmt::sprintf(format, a...)
}

export function (mutable p: &TestPrinter).detail() -> boolean {
    p.str += " /"
    return true
}
