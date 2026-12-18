// Copyright 2018 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module xerrors_test

import fmt
import io
import os
import path
import reflect
import regexp
import strconv
import strings
import testing
import "golang.org/x/xerrors"

export function test_errorf(mutable t: &testing::T) {
    let mutable chained = &Wrapped { msg: "chained", err: nil }
    let mutable chain = function(mutable s: [string]...) -> [string] {
        let mutable a: [string] = nil
        for s_1 in s {
            a = a.appending(clean_path(s_1))
        }
        return a
    }
    let mutable test_cases = ([struct { got: Error, want: [string] }]) { struct { got: Error, want: [string] } { got: xerrors::errorf("no args"), want: chain("no args/path.test_errorf/path.x:xxx") }, struct { got: Error, want: [string] } { got: xerrors::errorf("no args: %s"), want: chain("no args: %!s(MISSING)/path.test_errorf/path.x:xxx") }, struct { got: Error, want: [string] } { got: xerrors::errorf("nounwrap: %s", "simple"), want: chain("nounwrap: simple/path.test_errorf/path.x:xxx") }, struct { got: Error, want: [string] } { got: xerrors::errorf("nounwrap: %v", "simple"), want: chain("nounwrap: simple/path.test_errorf/path.x:xxx") }, struct { got: Error, want: [string] } { got: xerrors::errorf("%s failed: %v", "foo", chained), want: chain("foo failed/path.test_errorf/path.x:xxx", "chained/somefile.go:xxx") }, struct { got: Error, want: [string] } { got: xerrors::errorf("no wrap: %s", chained), want: chain("no wrap/path.test_errorf/path.x:xxx", "chained/somefile.go:xxx") }, struct { got: Error, want: [string] } { got: xerrors::errorf("%s failed: %w", "foo", chained), want: chain("wraps:foo failed/path.test_errorf/path.x:xxx", "chained/somefile.go:xxx") }, struct { got: Error, want: [string] } { got: xerrors::errorf("nowrapv: %v", chained), want: chain("nowrapv/path.test_errorf/path.x:xxx", "chained/somefile.go:xxx") }, struct { got: Error, want: [string] } { got: xerrors::errorf("wrapw: %w", chained), want: chain("wraps:wrapw/path.test_errorf/path.x:xxx", "chained/somefile.go:xxx") }, struct { got: Error, want: [string] } { got: xerrors::errorf("wrapw %w middle", chained), want: chain("wraps:wrapw chained middle/path.test_errorf/path.x:xxx", "chained/somefile.go:xxx") }, struct { got: Error, want: [string] } { got: xerrors::errorf("not wrapped: %+v", chained), want: chain("not wrapped: chained: somefile.go:123/path.test_errorf/path.x:xxx") } }
    for (i, tc) in test_cases {
        t.run((strconv::itoa(i) + "/") + path::join(tc.want...), function(mutable t_1: &testing::T) {
            let mutable got = err_to_parts(tc.got)
            if not reflect::deep_equal(got, tc.want) {
                t_1.errorf("Format:\n got: %#v\nwant: %#v", got, tc.want)
            }
            let mutable got_str = tc.got.error()
            let mutable want_str = fmt::sprint(tc.got)
            if got_str != want_str {
                t_1.errorf("Error:\n got: %#v\nwant: %#v", got, tc.want)
            }
        })
    }
}

export function test_error_formatter(mutable t: &testing::T) {
    let mutable simple = &Wrapped { msg: "simple", err: nil }
    let mutable elephant = &Wrapped { msg: "can't adumbrate elephant", err: Detailed {} }
    let mutable nonascii = &Wrapped { msg: "café", err: nil }
    let mutable newline = &Wrapped { msg: "msg with\nnewline", err: &Wrapped { msg: "and another\none", err: nil } }
    let mutable fallback = &Wrapped { msg: "fallback", err: os::err_not_exist }
    let mutable old_and_new = &Wrapped { msg: "new style", err: ("old style" as FormatError) }
    let mutable framed = &WithFrameAndMore { frame: xerrors::caller(0) }
    let mutable opaque = &Wrapped { msg: "outer", err: xerrors::opaque(&Wrapped { msg: "mid", err: &Wrapped { msg: "inner", err: nil } }) }
    let mutable test_cases = ([struct { err: Error, fmt: string, want: string, regexp: boolean }]) { struct { err: Error, fmt: string, want: string, regexp: boolean } { err: simple, fmt: "%s", want: "simple" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: elephant, fmt: "%s", want: "can't adumbrate elephant: out of peanuts" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: &Wrapped { msg: "a", err: &Wrapped { msg: "b", err: &Wrapped { msg: "c", err: nil } } }, fmt: "%s", want: "a: b: c" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: simple, fmt: "%+v", want: "simple:" + "\n    somefile.go:123" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: elephant, fmt: "%+v", want: (((("can't adumbrate elephant:" + "\n    somefile.go:123") + "\n  - out of peanuts:") + "\n    the elephant is on strike") + "\n    and the 12 monkeys") + "\n    are laughing" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: &OneNewline { next: nil }, fmt: "%+v", want: "123" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: &OneNewline { next: &OneNewline { next: nil } }, fmt: "%+v", want: "123:" + "\n  - 123" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: &NewlineAtEnd { next: nil }, fmt: "%+v", want: "newlineAtEnd:\n    detail" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: &NewlineAtEnd { next: &NewlineAtEnd { next: nil } }, fmt: "%+v", want: (("newlineAtEnd:" + "\n    detail") + "\n  - newlineAtEnd:") + "\n    detail" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: framed, fmt: "%+v", want: (("something:" + "\n    golang.org/x/xerrors_test.test_error_formatter") + "\n        .+/fmt_test.x:\\d+") + "\n    something more", regexp: true }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: fmt_twice("Hello World!"), fmt: "%#v", want: "2 times Hello World!" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: fallback, fmt: "%s", want: "fallback: file does not exist" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: fallback, fmt: "%+v", want: ("fallback:" + "\n    somefile.go:123") + "\n  - file does not exist" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: opaque, fmt: "%s", want: "outer: mid: inner" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: opaque, fmt: "%+v", want: (((("outer:" + "\n    somefile.go:123") + "\n  - mid:") + "\n    somefile.go:123") + "\n  - inner:") + "\n    somefile.go:123" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: old_and_new, fmt: "%v", want: "new style: old style" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: old_and_new, fmt: "%q", want: "\"new style: old style\"" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: old_and_new, fmt: "%+v", want: (("new style:" + "\n    somefile.go:123") + "\n  - old style:") + "\n    otherfile.go:456" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: simple, fmt: "%-12s", want: "simple      " }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: simple, fmt: "%+12v", want: "simple:" + "\n    somefile.go:123" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: elephant, fmt: "%+50s", want: "          can't adumbrate elephant: out of peanuts" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: nonascii, fmt: "%q", want: "\"café\"" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: nonascii, fmt: "%+q", want: "\"caf\\u00e9\"" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: simple, fmt: "% x", want: "73 69 6d 70 6c 65" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: newline, fmt: "%s", want: ("msg with" + "\nnewline: and another") + "\none" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: newline, fmt: "%+v", want: (((("msg with" + "\n    newline:") + "\n    somefile.go:123") + "\n  - and another") + "\n    one:") + "\n    somefile.go:123" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: &Wrapped { msg: "", err: &Wrapped { msg: "inner message", err: nil } }, fmt: "%+v", want: ("somefile.go:123" + "\n  - inner message:") + "\n    somefile.go:123" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: ("" as Spurious), fmt: "%s", want: "spurious" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: ("" as Spurious), fmt: "%+v", want: "spurious" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: ("extra" as Spurious), fmt: "%s", want: "spurious" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: ("extra" as Spurious), fmt: "%+v", want: "spurious:\n" + "    extra" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: nil, fmt: "%+v", want: "<nil>" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: (nil as (&Wrapped)), fmt: "%+v", want: "<nil>" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: simple, fmt: "%T", want: "*xerrors_test.Wrapped" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: simple, fmt: "%🤪", want: "%!🤪(*xerrors_test.Wrapped)" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: ("use fmt.Formatter" as FormatError), fmt: "%#v", want: "use fmt.Formatter" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: fmt_twice("%s %s", "ok", PanicValue {}), fmt: "%s", want: "ok %!s\\(PANIC=(String method: )?panic\\)/ok %!s\\(PANIC=(String method: )?panic\\)", regexp: true }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: fmt_twice("%o %s", PanicValue {}, "ok"), fmt: "%s", want: "{} ok/{} ok" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: Adapted { msg: "adapted", err: nil }, fmt: "%+v", want: "adapted:" + "\n    detail" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: Adapted { msg: "outer", err: Adapted { msg: "mid", err: Adapted { msg: "inner", err: nil } } }, fmt: "%+v", want: (((("outer:" + "\n    detail") + "\n  - mid:") + "\n    detail") + "\n  - inner:") + "\n    detail" } }
    for (i, tc) in test_cases {
        t.run(fmt::sprintf("%d/%s", i, tc.fmt), function(mutable t_1: &testing::T) {
            let mutable got = fmt::sprintf(tc.fmt, tc.err)
            let mutable ok: boolean = false
            if tc.regexp {
                let mutable err: Error = nil
                (ok, err) = regexp::match_string(tc.want + "$", got)
                if err != nil {
                    t_1.fatal(err)
                }
            } else {
                ok = got == tc.want
            }
            if not ok {
                t_1.errorf("\n got: %q\nwant: %q", got, tc.want)
            }
        })
    }
}

export function test_adaptor(mutable t: &testing::T) {
    let mutable test_cases = ([struct { err: Error, fmt: string, want: string, regexp: boolean }]) { struct { err: Error, fmt: string, want: string, regexp: boolean } { err: Adapted { msg: "adapted", err: nil }, fmt: "%+v", want: "adapted:" + "\n    detail" }, struct { err: Error, fmt: string, want: string, regexp: boolean } { err: Adapted { msg: "outer", err: Adapted { msg: "mid", err: Adapted { msg: "inner", err: nil } } }, fmt: "%+v", want: (((("outer:" + "\n    detail") + "\n  - mid:") + "\n    detail") + "\n  - inner:") + "\n    detail" } }
    for (i, tc) in test_cases {
        t.run(fmt::sprintf("%d/%s", i, tc.fmt), function(mutable t_1: &testing::T) {
            let mutable got = fmt::sprintf(tc.fmt, tc.err)
            if got != tc.want {
                t_1.errorf("\n got: %q\nwant: %q", got, tc.want)
            }
        })
    }
}

let mutable _: xerrors::Formatter = Wrapped {}

struct Wrapped {
    msg: string,
    err: Error,
}

export function (mutable e: Wrapped).error() -> string {
    return "should call Format"
}

export function (mutable e: Wrapped).format(mutable s: fmt::State, mutable verb: character) {
    xerrors::format_error(&e, s, verb)
}

export function (mutable e: Wrapped).format_error(mutable p: xerrors::Printer) -> Error {
    p.print(e.msg)
    p.detail()
    p.print("somefile.go:123")
    return e.err
}

let mutable _: xerrors::Formatter = Detailed {}

struct Detailed {
}

export function (mutable e: Detailed).error() -> string {
    panic("should have called FormatError")
}

export function (mutable self_recv: Detailed).format_error(mutable p: xerrors::Printer) -> Error {
    p.printf("out of %s", "peanuts")
    p.detail()
    p.print("the elephant is on strike\n")
    p.printf("and the %d monkeys\nare laughing", 12)
    return nil
}

struct WithFrameAndMore {
    frame: xerrors::Frame,
}

export function (mutable e: &WithFrameAndMore).error() -> string {
    return fmt::sprint(e)
}

export function (mutable e: &WithFrameAndMore).format(mutable s: fmt::State, mutable v: character) {
    xerrors::format_error(e, s, v)
}

export function (mutable e: &WithFrameAndMore).format_error(mutable p: xerrors::Printer) -> Error {
    p.print("something")
    if p.detail() {
        e.frame.format(p)
        p.print("something more")
    }
    return nil
}

newtype Spurious = string

export function (mutable e: Spurious).error() -> string {
    return fmt::sprint(e)
}

// move to 1_12 test file
export function (mutable e: Spurious).format(mutable s: fmt::State, mutable verb: character) {
    xerrors::format_error(e, s, verb)
}

export function (mutable e: Spurious).format_error(mutable p: xerrors::Printer) -> Error {
    p.print("spurious")
    p.detail()
    if e == "" {
        p.print()
    } else {
        p.print("\n", (e as string))
    }
    return nil
}

struct OneNewline {
    next: Error,
}

export function (mutable e: &OneNewline).error() -> string {
    return fmt::sprint(e)
}

export function (mutable e: &OneNewline).format(mutable s: fmt::State, mutable verb: character) {
    xerrors::format_error(e, s, verb)
}

export function (mutable e: &OneNewline).format_error(mutable p: xerrors::Printer) -> Error {
    p.print("1")
    p.print("2")
    p.print("3")
    p.detail()
    p.print("\n")
    return e.next
}

struct NewlineAtEnd {
    next: Error,
}

export function (mutable e: &NewlineAtEnd).error() -> string {
    return fmt::sprint(e)
}

export function (mutable e: &NewlineAtEnd).format(mutable s: fmt::State, mutable verb: character) {
    xerrors::format_error(e, s, verb)
}

export function (mutable e: &NewlineAtEnd).format_error(mutable p: xerrors::Printer) -> Error {
    p.print("newlineAtEnd")
    p.detail()
    p.print("detail\n")
    return e.next
}

struct Adapted {
    msg: string,
    err: Error,
}

export function (mutable e: Adapted).error() -> string {
    return e.msg
}

export function (mutable e: Adapted).format(mutable s: fmt::State, mutable verb: character) {
    xerrors::format_error(e, s, verb)
}

export function (mutable e: Adapted).format_error(mutable p: xerrors::Printer) -> Error {
    p.print(e.msg)
    p.detail()
    p.print("detail")
    return e.err
}

// formatError is an error implementing Format instead of xerrors.Formatter.
// The implementation mimics the implementation of github.com/pkg/errors.
newtype FormatError = string

export function (mutable e: FormatError).error() -> string {
    return (e as string)
}

export function (mutable e: FormatError).format(mutable s: fmt::State, mutable verb: character) {
    when verb is {
        'v' => {
            if s.flag('+') {
                io::write_string(s, (e as string))
                fmt::fprintf(s, ":\n%s", "otherfile.go:456")
                return
            }
            {
                io::write_string(s, (e as string))
            }
        }
        's' => {
            io::write_string(s, (e as string))
        }
        'q' => {
            fmt::fprintf(s, "%q", (e as string))
        }
    }
}

export function (mutable e: FormatError).go_string() -> string {
    panic("should never be called")
}

struct FmtTwiceErr {
    format_field: string,
    args: [any],
}

function fmt_twice(mutable format: string, mutable a: [any]...) -> Error {
    return FmtTwiceErr { format_field: format, args: a }
}

export function (mutable e: FmtTwiceErr).error() -> string {
    return fmt::sprint(e)
}

export function (mutable e: FmtTwiceErr).format(mutable s: fmt::State, mutable verb: character) {
    xerrors::format_error(e, s, verb)
}

export function (mutable e: FmtTwiceErr).format_error(mutable p: xerrors::Printer) -> Error {
    p.printf(e.format_field, e.args...)
    p.print("/")
    p.printf(e.format_field, e.args...)
    return nil
}

export function (mutable e: FmtTwiceErr).go_string() -> string {
    return "2 times " + fmt::sprintf(e.format_field, e.args...)
}

struct PanicValue {
}

export function (mutable self_recv: PanicValue).string() -> string {
    panic("panic")
}

let re_path = regexp::must_compile("( [^ ]+)\\/(xerrors_test|fmt_test)\\.")

let re_line = regexp::must_compile(":[0-9]+\n?$")

function clean_path(mutable s: string) -> string {
    s = re_path.replace_all_string(s, "/path.")
    s = re_line.replace_all_string(s, ":xxx")
    s = strings::replace_all(s, "\n   ", "")
    s = strings::replace_all(s, " /", "/")
    return s
}

function err_to_parts(mutable err: Error) -> [string] {
    let mutable a: [string] = nil
    while err != nil {
        let mutable p: TestPrinter = TestPrinter {}
        if xerrors::unwrap(err) != nil {
            p.str += "wraps:"
        }
        let (mutable f, mutable ok) = try_as<xerrors::Formatter>(err)
        if not ok {
            a = a.appending(err.error())
            break
        }
        err = f.format_error(&p)
        a = a.appending(clean_path(p.str))
    }
    return a
}

struct TestPrinter {
    str: string,
}

export function (mutable p: &TestPrinter).print(mutable a: [any]...) {
    p.str += fmt::sprint(a...)
}

export function (mutable p: &TestPrinter).printf(mutable format: string, mutable a: [any]...) {
    p.str += fmt::sprintf(format, a...)
}

export function (mutable p: &TestPrinter).detail() -> boolean {
    p.str += " /"
    return true
}
