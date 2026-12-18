// Copyright 2022 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

module slog

import strconv
import strings
import testing
import time as time_pkg
import "golang.org/x/exp/slices"

export function test_record_attrs(t: &testing::T) {
    let as_ = ([Attr]) { int_val("k1", 1), string_val("k2", "foo"), int_val("k3", 3), int64_val("k4", -1), float64_val("f", 3.1), uint64_val("u", 999) }
    let r = new_record_with_attrs(as_)
    {
        let (g, w) = (r.num_attrs(), as_.length())
        if g != w {
            t.errorf("NumAttrs: got %d, want %d", g, w)
        }
    }
    {
        let mutable got = attrs_slice(r)
        if not attrs_equal(got, as_) {
            t.errorf("got %v, want %v", got, as_)
        }
    }
    let mutable got_1: [Attr] = nil
    r.attrs(function(a: Attr) -> boolean {
        got_1 = got_1.appending(a)
        return got_1.length() < 2
    })
    let want = as_[..<2]
    if not attrs_equal(got_1, want) {
        t.errorf("got %v, want %v", got_1, want)
    }
}

export function test_record_source(t: &testing::T) {
    for test in ([struct { depth: integer, want_function: string, want_file: string, want_line_positive: boolean }]) { struct { depth: integer, want_function: string, want_file: string, want_line_positive: boolean } { depth: 0, want_function: "", want_file: "", want_line_positive: false }, struct { depth: integer, want_function: string, want_file: string, want_line_positive: boolean } { depth: -16, want_function: "", want_file: "", want_line_positive: false }, struct { depth: integer, want_function: string, want_file: string, want_line_positive: boolean } { depth: 1, want_function: "golang.org/x/exp/slog.test_record_source", want_file: "record_test.x", want_line_positive: true }, struct { depth: integer, want_function: string, want_file: string, want_line_positive: boolean } { depth: 2, want_function: "testing.tRunner", want_file: "testing.x", want_line_positive: true } } {
        let mutable pc: uintptr = 0
        if test.depth > 0 {
            pc = caller_pc(test.depth + 1)
        }
        let r = new_record(time_pkg::Time {}, 0, "", pc)
        let mutable got = r.source()
        {
            let i = strings::last_index_byte(got.file, '/')
            if i >= 0 {
                got.file = got.file[i + 1..]
            }
        }
        if (got.function != test.want_function) or (got.file != test.want_file) or ((got.line > 0) != test.want_line_positive) {
            t.errorf("depth %d: got (%q, %q, %d), want (%q, %q, %t)", test.depth, got.function, got.file, got.line, test.want_function, test.want_file, test.want_line_positive)
        }
    }
}

export function test_aliasing_and_clone(t: &testing::T) {
    let int_attrs = function(from: integer, to: integer) -> [Attr] {
        let mutable as_: [Attr] = nil
        {
            let mutable i = from
            while i < to {
                as_ = as_.appending(int_val("k", i))
                i += 1
            }
        }
        return as_
    }
    let check = function(r: Record, want: [Attr]) {
        t.helper()
        let got = attrs_slice(r)
        if not attrs_equal(got, want) {
            t.errorf("got %v, want %v", got, want)
        }
    }
    let mutable r1 = new_record(time_pkg::Time {}, 0, "", 0)
    r1.add_attrs(int_attrs(0, N_ATTRS_INLINE + 1)...)
    let b = ([Attr])::with_length_and_capacity(r1.back.length(), r1.back.length() + 1)
    b.copy_from(r1.back)
    r1.back = b
    let mutable r2 = r1
    r1.add_attrs(int_val("p", 0))
    if not panics(function() {
        r2.add_attrs(int_val("p", 1))
    }) {
        t.error("expected panic")
    }
    let r1_attrs = attrs_slice(r1)
    r2 = r1.clone()
    check(r2, r1_attrs)
    r2.add_attrs(int_val("p", 2))
    check(r1, r1_attrs)
    check(r2, slices::clip(r1_attrs).appending(int_val("p", 2)))
}

function new_record_with_attrs(as_: [Attr]) -> Record {
    let r = new_record(time_pkg::now(), LEVEL_INFO, "", 0)
    r.add_attrs(as_...)
    return r
}

function attrs_slice(r: Record) -> [Attr] {
    let mutable s = ([Attr])::with_capacity(r.num_attrs())
    r.attrs(function(a: Attr) -> boolean {
        s = s.appending(a)
        return true
    })
    return s
}

function attrs_equal(as1: [Attr], as2: [Attr]) -> boolean {
    return slices::equal_func(as1, as2, Attr.equal)
}

// Currently, pc(2) takes over 400ns, which is too expensive
// to call it for every log message.
export function benchmark_pc(b: &testing::B) {
    {
        let mutable depth = 0
        while depth < 5 {
            b.run(strconv::itoa(depth), function(b_1: &testing::B) {
                b_1.report_allocs()
                let mutable x: uintptr = 0
                {
                    let mutable i = 0
                    while i < b_1.n {
                        x = caller_pc(depth)
                        i += 1
                    }
                }
                _ = x
            })
            depth += 1
        }
    }
}

export function benchmark_record(b: &testing::B) {
    const N_ATTRS = N_ATTRS_INLINE * 10
    let mutable a: Attr = Attr {}
    {
        let mutable i = 0
        while i < b.n {
            let r = new_record(time_pkg::Time {}, LEVEL_INFO, "", 0)
            {
                let mutable j = 0
                while j < N_ATTRS {
                    r.add_attrs(int_val("k", j))
                    j += 1
                }
            }
            r.attrs(function(b_1: Attr) -> boolean {
                a = b_1
                return true
            })
            i += 1
        }
    }
    _ = a
}
